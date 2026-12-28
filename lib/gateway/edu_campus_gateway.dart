import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:sqflite/sqflite.dart';

import 'package:superxd/gateway/edu_auth.dart';
import 'package:superxd/gateway/edu_errors.dart';
import 'package:superxd/domain/edu_adapter.dart';
import 'package:superxd/edu/edu_adapters.dart';
import 'package:superxd/edu/script_adapter.dart';
import 'package:superxd/domain/auto_sync.dart';
import 'package:superxd/domain/campus_gateway.dart';
import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/evaluation.dart';
import 'package:superxd/local/app_database.dart';
import 'package:superxd/domain/schedule_store.dart';
import 'package:superxd/domain/sync_record.dart';
import 'package:superxd/domain/period_spans.dart';
import 'package:superxd/domain/schedule_edit.dart';
import 'package:superxd/domain/grades.dart' as grades;
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/gateway_code.dart';

class EduCampusGateway implements CampusGateway, WarmCampusGateway, EvaluationPort {
  EduCampusGateway({required this.database, EduAdapter? adapter, DateTime Function()? now})
      : adapter = adapter ?? const EduAdapters().create(),
        _now = now ?? DateTime.now;

  final AppDatabase database;
  final EduAdapter adapter;
  final DateTime Function() _now;
  int _networkCalls = 0;
  int _evaluationCalls = 0;
  Future<GatewayResult<GradesView>>? _gradesInFlight;
  String? _gradesTerm;

  int _cachedWriteRevision = -1;
  List<TermRef>? _termsCache;
  bool _sessionCached = false;
  SavedSession? _sessionCache;
  final _storeCache = <String, ScheduleStore>{};
  final _bellsCache = <String, BellsView>{};
  final _gradesCache = <String, ({GradesView view, String fetchedAt})>{};
  final _gradeYearCache = <String, List<GradeTermOverview>>{};
  bool _latestSyncCached = false;
  SyncRecord? _latestSyncCache;
  final _reminderSettingCache = <String, ReminderSetting>{};

  void _syncCacheEpoch() {
    if (_cachedWriteRevision == database.writeRevision) return;
    _cachedWriteRevision = database.writeRevision;
    _termsCache = null;
    _sessionCached = false;
    _sessionCache = null;
    _storeCache.clear();
    _bellsCache.clear();
    _gradesCache.clear();
    _gradeYearCache.clear();
    _latestSyncCached = false;
    _latestSyncCache = null;
    _reminderSettingCache.clear();
  }

  Future<SavedSession?> _readSessionCached() async {
    _syncCacheEpoch();
    if (_sessionCached) return _sessionCache;
    final saved = await database.readSession();
    if (_cachedWriteRevision == database.writeRevision) {
      _sessionCache = saved;
      _sessionCached = true;
    }
    return saved;
  }

  Future<ScheduleStore> _readStoreCached(TermRef term) async {
    _syncCacheEpoch();
    final cached = _storeCache[term.key];
    if (cached != null) return cached;
    final store = await database.loadTermStore(term);
    if (_cachedWriteRevision == database.writeRevision) _storeCache[term.key] = store;
    return store;
  }

  // 启动恢复或切账号后顺带热身当前学期：首屏（今天页）与接着点开的学业、课表首帧就能同步读到完整数据。
  Future<void> warmPrimary() async {
    try {
      final terms = await listTerms();
      final current = terms.data?.firstOrNull;
      await Future.wait<Object?>([
        readLatestSyncRecord(),
        if (current != null) readSchedule(ScheduleScope.term(current)),
        if (current != null) readBells(current),
      ]);
    } catch (error, stack) {
      campusLog('[EduGateway] action=warm_primary errorType=${error.runtimeType}\n$stack');
    }
  }

  @override
  List<TermRef>? peekTerms() {
    _syncCacheEpoch();
    return _termsCache;
  }

  @override
  ScheduleView? peekSchedule(ScheduleScope scope) {
    _syncCacheEpoch();
    final store = _storeCache[scope.term.key];
    if (store == null || !_sessionCached) return null;
    return _buildScheduleView(scope, store, _sessionCache).data;
  }

  @override
  BellsView? peekBells(TermRef term) {
    _syncCacheEpoch();
    return _bellsCache[term.key];
  }

  @override
  ({GradesView view, String fetchedAt})? peekGrades(TermRef term) {
    _syncCacheEpoch();
    return _gradesCache[term.key];
  }

  @override
  List<GradeTermOverview>? peekGradeYear(String year) {
    _syncCacheEpoch();
    return _gradeYearCache[year];
  }

  @override
  (bool, SyncRecord?) peekLatestSyncRecord() {
    _syncCacheEpoch();
    return (_latestSyncCached, _latestSyncCache);
  }

  Future<GatewayResult<T>> _networkGuard<T>(Future<GatewayResult<T>> Function(SavedSession?) body, {bool publicBells = false}) async {
    if (_gradesInFlight != null) return _fail(GatewayCode.syncBusy, '成绩同步进行中，请稍后重试');
    if (_evaluationCalls > 0) return _fail(GatewayCode.syncBusy, '教学评价进行中，请稍后重试');
    // 脚本的每次方法都从快照恢复。前一次从读取到提交之间不能交错恢复同一个适配。
    if (adapter is ScriptAdapter && _networkCalls > 0) return _fail(GatewayCode.syncBusy, '其他教务同步进行中，请稍后重试');
    _networkCalls++;
    try { return await _syncGuard(body, publicBells: publicBells); } finally { _networkCalls--; }
  }

  // 同账号全部评教网络操作统一互斥（覆盖开会话到快照收尾），避免评教读写并发互相覆盖 Cookie 快照（R1-11）；
  // 并在异步 _openSession() 前后检查取消令牌，阻断切号/退出窗口内旧账号发包（R1-02）。
  Future<GatewayResult<T>> _evaluationGuard<T>(
    Future<GatewayResult<T>> Function(SavedSession?, EduEvaluationAdapter) body, {
    EduCancelToken? cancel,
    GatewayResult<T> Function()? onCancelledBeforeDispatch,
  }) async {
    final evalAdapter = adapter is EduEvaluationAdapter ? adapter as EduEvaluationAdapter : null;
    if (evalAdapter == null || !evalAdapter.supportsEvaluation) {
      return _fail(GatewayCode.adapterUnsupported, '当前学校暂不支持教学评价');
    }
    if (cancel?.isCancelled == true) {
      return onCancelledBeforeDispatch?.call() ?? _fail(GatewayCode.operationFailed, '操作已取消');
    }
    if (_gradesInFlight != null || _networkCalls > 0) {
      return _fail(GatewayCode.syncBusy, '其他教务同步进行中，请稍后重试');
    }
    if (_evaluationCalls > 0) {
      return _fail(GatewayCode.syncBusy, '教学评价进行中，请稍后重试');
    }
    _evaluationCalls++;
    try {
      return await _syncGuard((saved) async {
        if (cancel?.isCancelled == true) {
          return onCancelledBeforeDispatch?.call() ?? _fail(GatewayCode.operationFailed, '操作已取消');
        }
        return body(saved, evalAdapter);
      });
    } finally {
      _evaluationCalls--;
    }
  }
  late final EduAuth _auth = EduAuth(adapter: adapter, now: _now);

  @override
  Future<GatewayResult<SessionView>> restoreSession() => _guard(() async {
    final saved = await _readSessionCached();
    if (saved == null) return _fail(GatewayCode.sessionExpired, '教务登录已失效，需要重新登录');
    _applyCookie(saved.cookieJson);
    return _ok(_sessionOf(saved), source: 'local', fetchedAt: saved.savedAt);
  });

  @override
  Future<GatewayResult<LoginView>> login(String account, String password) => _guard(() async => _saveLogin(await _auth.login(account, password)));

  @override
  Future<GatewayResult<LoginView>> submitLoginCaptcha(String code) => _guard(() async => _saveLogin(await _auth.submitLoginCaptcha(code)));

  @override
  Future<GatewayResult<CaptchaView>> refreshLoginCaptcha() => _auth.refreshLoginCaptcha();

  @override
  Future<GatewayResult<List<TermRef>>> listTerms() {
    return _guard(() async {
      _syncCacheEpoch();
      final cached = _termsCache;
      if (cached != null) return _ok(cached, source: 'local', fetchedAt: _stamp());
      final local = List<TermRef>.unmodifiable(await database.terms());
      if (_cachedWriteRevision == database.writeRevision) _termsCache = local;
      return _ok(local, source: 'local', fetchedAt: _stamp());
    });
  }

  @override
  Future<GatewayResult<List<TermRef>>> syncTerms() {
    return _networkGuard((session) async {
      // 先取公开的学期列表，再取身份信息：学校整个连不上时在第一个请求就报错；只有身份页没回应或被断开时（11-16 用户诊断包里是身份页 25 秒无响应），
      // 照样用公开列表与它标注的当前学期，这次只是不刷新会话里的身份。会话失效照旧抛出、交给上层自动重登。
      requireEduCapability(adapter, EduCapability.terms);
      final listed = await adapter.listTerms();
      final profile = session == null || !adapter.capabilities.contains(EduCapability.profile) ? null : await _profileOrSkip();
      final terms = listed.terms.map((term) => term.storage).toList();
      final current = profile?.current ?? listed.current;
      final xn = current?.storage.xn;
      final xq = current?.storage.xq;
      if (current != null && !terms.any((term) => term.key == current.storage.key)) terms.add(current.storage);
      if (terms.isEmpty) return _fail(GatewayCode.upstreamFormat, '教务未返回学期列表');
      if (!await _saveSnapshot(session, refresh: profile != null)) return _sessionChanged();
      await database.saveTerms(terms, currentXn: xn, currentXq: xq);
      final ordered = (await database.terms()).where((term) => terms.any((remote) => remote.key == term.key)).toList();
      return _ok(ordered, source: 'edu', fetchedAt: _stamp());
    });
  }

  Future<EduProfile?> _profileOrSkip() async {
    try {
      requireEduCapability(adapter, EduCapability.profile);
      return await adapter.fetchProfile();
    } on TimeoutException catch (error, stack) {
      campusLog('[KingoCampusGateway] action=profile skipped=true errorType=${error.runtimeType}\n$stack');
    } on SocketException catch (error, stack) {
      campusLog('[KingoCampusGateway] action=profile skipped=true errorType=${error.runtimeType}\n$stack');
    } on http.ClientException catch (error, stack) {
      campusLog('[KingoCampusGateway] action=profile skipped=true errorType=${error.runtimeType}\n$stack');
    }
    return null;
  }

  @override
  Future<GatewayResult<ScheduleView>> syncSchedule(TermRef term) {
    return _networkGuard((saved) async {
      if (saved == null) return _fail(GatewayCode.sessionExpired, '教务登录已失效，需要重新登录');
      requireEduCapability(adapter, EduCapability.schedule);
      final parsed = await adapter.fetchSchedule(adapter.term(term));
      if (parsed.loginId.isNotEmpty && parsed.loginId != saved.loginId) {
        return _fail(GatewayCode.upstreamFormat, '课表学号与当前账号不一致，已保留本地课表');
      }
      // [人工决策-2026-09-24 20:10:21] 仅明确无课提示视为空；权限或维护错误不得生成空版本覆盖本地课表。
      // [人工决策-2026-12-02 13:24:50] 用户确认仍有效，从青果推广到所有教务适配。
      if (parsed.courses.isEmpty != parsed.empty) throw const FormatException('课表缺少明确为空语义');
      // [人工决策-2026-09-24 21:39:35] 同课程可拆成多个教学班；课程门数核对唯一课程代码，保留全部教学班。
      // [人工决策-2026-12-02 13:24:50] 用户确认仍有效，从青果推广到所有教务适配。
      if (!await _saveSnapshot(saved)) return _sessionChanged();
      final courses = parsed.courses;
      var conflict = false;
      try {
        await database.syncSchedule(term, courses, confirm: false, now: _stamp());
      } on ScheduleConflict catch (error, stack) {
        campusLog('[Schedule] action=sync confirmation=required code=${error.code}\n$stack');
        conflict = true;
      }
      if (parsed.name.isNotEmpty) await database.updateSessionNames(parsed.name, parsed.className);
      final student = SessionView(
        loginId: parsed.loginId.isEmpty ? saved.loginId : parsed.loginId,
        name: parsed.name,
        className: parsed.className,
      );
      return _ok(
        ScheduleView(
          term: TermRef(xn: term.xn, xq: term.xq, label: parsed.termLabel.isEmpty ? term.label : parsed.termLabel),
          student: student,
          courses: courses,
          empty: courses.isEmpty,
          message: conflict ? syncOverwriteMessage : courses.isEmpty ? '教务系统没有课表' : '',
        ),
        source: 'edu',
        fetchedAt: _stamp(),
      );
    });
  }

  GatewayResult<ScheduleView> _buildScheduleView(ScheduleScope scope, ScheduleStore store, SavedSession? session) {
    final head = store.head(scope.term);
    final courses = head?.courses ?? const <CourseRecord>[];
    final student = session == null
        ? const SessionView(loginId: '', name: '', className: '')
        : _sessionOf(session);
    if (head == null) {
      return _ok(
        ScheduleView(term: scope.term, student: student, courses: const [], empty: true, message: '还没有课表', termStartDate: store.termStart(scope.term)),
        source: 'local',
        fetchedAt: _stamp(),
      );
    }
    final given = scope.termStartDate;
    final start = (given != null && given.isNotEmpty) ? given : store.termStart(scope.term);
    final resolved = scope.kind == 'day'
        ? ScheduleScope.day(term: scope.term, date: scope.date ?? '', termStartDate: start ?? '')
        : scope;
    try {
      return _ok(
        ScheduleView(term: scope.term, student: student, courses: visibleCourses(courses, resolved), termStartDate: store.termStart(scope.term), revisionId: head.id, termLastPeriod: maxCoursePeriod(courses)),
        source: head.source,
        fetchedAt: head.createdAt,
      );
    } on StateError catch (error) {
      return _fail(GatewayCode.termStartRequired, error.message);
    }
  }

  @override
  Future<GatewayResult<ScheduleView>> readSchedule(ScheduleScope scope) async {
    final store = await _readStoreCached(scope.term);
    final session = await _readSessionCached();
    return _buildScheduleView(scope, store, session);
  }

  @override
  Future<GatewayResult<GradesView>> syncGrades(TermRef term) {
    final pending = _gradesInFlight;
    if (pending != null) return _gradesTerm == term.key ? pending : Future.value(_fail(GatewayCode.syncBusy, '另一个学期正在同步，请稍后重试'));
    if (_networkCalls > 0 || _evaluationCalls > 0) return Future.value(_fail(GatewayCode.syncBusy, '其他教务同步进行中，请稍后重试'));
    _gradesTerm = term.key;
    final future = _syncGrades(term);
    _gradesInFlight = future;
    return future.whenComplete(() { _gradesInFlight = null; _gradesTerm = null; });
  }

  Future<GatewayResult<GradesView>> _syncGrades(TermRef term) => _syncGuard((saved) async {
    if (saved == null) return _fail(GatewayCode.sessionExpired, '教务登录已失效，需要重新登录');
    campusLog('[Grades] action=sync term=${term.key} state=start');
    requireEduCapability(adapter, EduCapability.grades);
    final pages = await adapter.fetchGrades(adapter.term(term));
    final allPages = [pages.effective, if (pages.original != null) pages.original!];
    final bothEmpty = allPages.every((page) => page.empty && page.courses.isEmpty);
    var missingEmptyHeader = false;
    // [人工决策-2026-09-25 01:48:56] 只有明确无成绩语义才写空缓存；未知、维护、权限和截断页面不得清空已同步成绩。
    // [人工决策-2026-12-02 13:24:50] 用户确认仍有效，从青果推广到所有教务适配。
    for (final page in allPages) {
      if (page.courses.isEmpty != page.empty) throw const grades.GradeDataException('成绩缺少明确为空语义，保留原成绩');
      final headerTerm = page.termId ?? page.termLabel;
      if (page.loginId.isEmpty || headerTerm.isEmpty) {
        if (!bothEmpty) throw const grades.GradeDataException('成绩单归属信息不完整，保留原成绩');
        missingEmptyHeader = true;
      }
      if (page.loginId.isNotEmpty && page.loginId != saved.loginId) throw const grades.GradeDataException('成绩单身份与当前账号不一致，保留原成绩');
      if (headerTerm.isNotEmpty && !adapter.matchesGradeTerm(headerTerm, adapter.term(term))) throw const grades.GradeDataException('成绩单学期与查询不一致，保留原成绩');
    }
    if (missingEmptyHeader) {
      if (pages.original == null) throw const grades.GradeDataException('空成绩响应缺少第二份明确结果，保留原成绩');
      requireEduCapability(adapter, EduCapability.profile);
      // [人工决策-2026-09-25 02:27:38] 学校空页无抬头：双份明确空+重新核对会话身份才接收，已有非空缓存绝不自动清空。
      // [人工决策-2026-12-02 13:24:50] 用户确认仍有效，从青果推广到所有教务适配。
      final profile = await adapter.fetchProfile();
      if (profile.loginId != saved.loginId) throw const grades.GradeDataException('空成绩响应的会话身份无法确认，保留原成绩');
      final previous = await database.gradesRow(term);
      if (previous != null && !grades.gradesFromJson(grades.decodeGradeJson(previous['payload_json'] as String), term).empty) throw const grades.GradeDataException('教务返回无抬头空结果，已保留此前非空成绩，请核对教务');
    }
    final effective = pages.effective.courses;
    final original = pages.original?.courses ?? const <GradeCourse>[];
    final summaries = pages.effective.summaries;
    // [人工决策-2026-09-25 01:48:56] 只展示明确教务合计；分类不能冒充总计，不自行推算、换算或合并重修成绩。
    // [人工决策-2026-12-02 13:24:50] 用户确认仍有效，从青果推广到所有教务适配。
    final totals = summaries.where((row) => row.category == '合计').toList();
    if (totals.length > 1) throw const grades.GradeDataException('教务合计不唯一，保留原成绩');
    final view = GradesView(empty: effective.isEmpty && original.isEmpty, message: effective.isEmpty && original.isEmpty ? '教务明确暂无成绩记录' : '',
      term: TermRef(xn: term.xn, xq: term.xq, label: pages.effective.termLabel.isEmpty ? term.label : pages.effective.termLabel), student: SessionView(loginId: saved.loginId, name: pages.effective.name, className: pages.effective.className),
      summary: totals.firstOrNull, effective: effective, original: original, summaries: summaries);
    final payload = jsonEncode(grades.gradesJson(view));
    grades.gradesFromJson(grades.decodeGradeJson(payload), term);
    final fetchedAt = _stamp();
    if (!await _saveSnapshot(saved)) return _sessionChanged();
    await database.writeGrades(term.xn, term.xq, fetchedAt, payload, summaryJson: jsonEncode(grades.gradeOverviewJson(view)));
    campusLog('[Grades] action=sync term=${term.key} state=done effective=${effective.length} original=${original.length}');
    return _ok(view, source: 'edu', fetchedAt: fetchedAt);
  });

  @override
  Future<GatewayResult<GradesView>> readGrades(TermRef term) => _guard(() async {
    _syncCacheEpoch();
    if (_gradesCache[term.key] case final cached?) return _ok(cached.view, source: 'local', fetchedAt: cached.fetchedAt);
    final row = await database.gradesRow(term);
    if (row == null) {
      final empty = GradesView(empty: true, cached: false, message: '尚未同步此学期', term: term, student: const SessionView(loginId: '', name: '', className: ''), summary: null, effective: const [], original: const []);
      if (_cachedWriteRevision == database.writeRevision) _gradesCache[term.key] = (view: empty, fetchedAt: '');
      return _ok(empty, source: 'local', fetchedAt: '');
    }
    final view = grades.gradesFromJson(grades.decodeGradeJson(row['payload_json'] as String), term);
    final fetchedAt = row['fetched_at'] as String;
    if (row['summary_json'] == null) await database.backfillGradeSummaries([(term: term, payload: row['payload_json'] as String, fetchedAt: fetchedAt, summary: jsonEncode(grades.gradeOverviewJson(view)))]);
    _syncCacheEpoch();
    _gradesCache[term.key] = (view: view, fetchedAt: fetchedAt);
    return _ok(view, source: 'local', fetchedAt: fetchedAt);
  });

  @override
  Future<GatewayResult<List<GradeTermOverview>>> readGradeYear(String year) => _guard(() async {
    _syncCacheEpoch();
    if (_gradeYearCache[year] case final cached?) return _ok(cached, source: 'local', fetchedAt: _stamp());
    final rows = await database.gradeYearRows(year);
    final result = <GradeTermOverview>[];
    final backfill = <({TermRef term, String payload, String fetchedAt, String summary})>[];
    for (final row in rows) {
      final term = TermRef(xn: row['xn'] as String, xq: row['xq'] as String, label: row['label'] as String);
      if (row['fetched_at'] == null) { result.add(GradeTermOverview(term: term, cached: false)); continue; }
      final fetchedAt = row['fetched_at'] as String;
      try {
        Map<String, Object?> summary;
        if (row['summary_json'] == null) {
          final payload = row['legacy_payload'] as String;
          final view = grades.gradesFromJson(grades.decodeGradeJson(payload), term);
          summary = grades.gradeOverviewJson(view);
          backfill.add((term: term, payload: payload, fetchedAt: fetchedAt, summary: jsonEncode(summary)));
        } else { summary = grades.decodeGradeJson(row['summary_json'] as String); }
        result.add(grades.gradeOverviewFromJson(summary, term, fetchedAt));
      } on grades.GradeDataException catch (error, stack) {
        campusLog('[Grades] action=overview term=${term.key} invalid=true\n$stack');
        result.add(GradeTermOverview(term: term, cached: true, fetchedAt: fetchedAt, error: error.message));
      }
    }
    await database.backfillGradeSummaries(backfill);
    final frozen = List<GradeTermOverview>.unmodifiable(result);
    _syncCacheEpoch();
    _gradeYearCache[year] = frozen;
    return _ok(frozen, source: 'local', fetchedAt: _stamp());
  });

  @override
  Future<GatewayResult<BellsView>> readBells(TermRef term) async {
    _syncCacheEpoch();
    if (_bellsCache[term.key] case final cached?) return _ok(cached, source: 'local', fetchedAt: _stamp());
    final adopted = await database.bellsSource(term.xn, term.xq);
    final resolved = adopted ?? term;
    final row = await database.bellsRow(resolved.xn, resolved.xq);
    if (row == null) {
      final empty = BellsView(empty: true, message: '还没有作息', term: term, periods: const []);
      if (_cachedWriteRevision == database.writeRevision) _bellsCache[term.key] = empty;
      return _ok(empty, source: 'local', fetchedAt: _stamp());
    }
    final periods = List<BellPeriod>.unmodifiable((jsonDecode(row['periods_json'] as String) as List<dynamic>).map((item) {
      final period = (item as Map).cast<String, Object?>();
      return BellPeriod(
        period: period['period'] as int,
        dayPart: period['dayPart'] as String? ?? '',
        dayPartCode: period['dayPartCode'] as String? ?? '',
        start: period['start'] as String? ?? '',
        end: period['end'] as String? ?? '',
      );
    }));
    final view = BellsView(empty: row['empty'] == 1, message: row['message'] as String? ?? '', term: term, periods: periods, sourceTerm: resolved);
    if (_cachedWriteRevision == database.writeRevision) _bellsCache[term.key] = view;
    return _ok(
      view,
      source: 'local',
      fetchedAt: row['fetched_at'] as String? ?? _stamp(),
    );
  }

  @override
  Future<GatewayResult<TermRef?>> readBellsSource(TermRef term) async {
    final source = await database.bellsSource(term.xn, term.xq);
    return _ok(source, source: 'local', fetchedAt: _stamp());
  }

  @override
  Future<GatewayResult<TermRef>> useBellsSource(TermRef target, TermRef source) async {
    // [人工决策-2026-09-24 19:22:21] 采用来源只引用原始缓存；确认后持久化，普通同步不改绑定。
    // [人工决策-2026-12-02 13:24:50] 用户确认仍有效，从青果推广到所有教务适配。
    final row = await database.bellsRow(source.xn, source.xq);
    if (row == null || row['empty'] == 1) return _fail(GatewayCode.bellsSourceInvalid, '这套作息没有可用时间，原选择保持不变');
    final periods = jsonDecode(row['periods_json'] as String) as List<dynamic>;
    if (!_validBellPeriods(periods)) return _fail(GatewayCode.bellsSourceInvalid, '这套作息时间不完整，原选择保持不变');
    await database.setBellsSource(targetXn: target.xn, targetXq: target.xq, sourceXn: source.xn, sourceXq: source.xq);
    return _ok(source, source: 'user', fetchedAt: _stamp());
  }

  @override
  Future<GatewayResult<BellsView>> syncBells(TermRef term) {
    return _networkGuard((saved) async {
      requireEduCapability(adapter, EduCapability.bells);
      final parsed = await adapter.fetchBells(adapter.term(term));
      final periods = parsed.periods
          .map((period) => BellPeriod(
                period: period.period,
                dayPart: period.dayPart,
                dayPartCode: period.dayPartCode,
                start: period.start,
                end: period.end,
              ))
          .toList();
      final payload = periods.map((period) => <String, Object?>{
        'period': period.period, 'dayPart': period.dayPart, 'dayPartCode': period.dayPartCode,
        'start': period.start, 'end': period.end,
      }).toList();
      if ((parsed.empty && payload.isNotEmpty) || (!parsed.empty && !_validBellPeriods(payload))) {
        return _fail(GatewayCode.upstreamFormat, '作息时间数据异常，保留已有缓存');
      }
      final fetchedAt = _stamp();
      if (!await _saveSnapshot(saved)) return _sessionChanged();
      await database.writeBells(
        xn: term.xn,
        xq: term.xq,
        fetchedAt: fetchedAt,
        empty: parsed.empty,
        message: parsed.message,
        periodsJson: jsonEncode(payload),
      );
      return _ok(
        BellsView(
          empty: parsed.empty,
          message: parsed.message,
          term: TermRef(xn: term.xn, xq: term.xq, label: parsed.termLabel.isEmpty ? term.label : parsed.termLabel),
          periods: periods,
        ),
        source: 'edu',
        fetchedAt: fetchedAt,
      );
    }, publicBells: true);
  }

  @override
  Future<GatewayResult<TermRef>> setTermStart(TermRef term, String date) async {
    try {
      final store = await _rules(term);
      final saved = store.setTermStart(term, date);
      await database.setTermStart(term, date);
      return _ok(saved, source: 'user', fetchedAt: _stamp());
    } on FormatException catch (error) {
      return _fail(GatewayCode.invalidDate, error.message);
    }
  }

  @override
  Future<GatewayResult<RevisionView>> saveScheduleRevision(TermRef term, List<CourseRecord> courses, String summary, {required String? expectedRevisionId}) => _guard(() async {
    final row = await database.saveSchedule(term, courses, summary, expectedRevisionId: expectedRevisionId, now: _stamp());
    return _ok(_revision(row), source: row.source, fetchedAt: row.createdAt);
  });

  // 冲突时带上三方合并的基准（最近一次教务同步的版本），不冲突时不多读。
  @override
  Future<GatewayResult<SyncPlan>> planScheduleSync(TermRef term, List<CourseRecord> courses) => _guard(() async {
    final plan = (await _rules(term)).planSync(term, courses);
    if (!plan.conflict) return _ok(plan, source: 'local', fetchedAt: _stamp());
    return _ok(SyncPlan(conflict: true, action: plan.action, message: plan.message, revisionId: plan.revisionId, base: await database.latestEduCourses(term)), source: 'local', fetchedAt: _stamp());
  });

  @override
  Future<GatewayResult<RevisionView>> commitScheduleMerge(TermRef term, List<CourseRecord> courses, List<CourseRecord> merged, String summary, {required String? expectedRevisionId}) => _guard(() async {
    final row = await database.mergeSchedule(term, courses, merged, summary, expectedRevisionId: expectedRevisionId, now: _stamp());
    return _ok(_revision(row), source: row.source, fetchedAt: row.createdAt);
  });

  @override
  Future<GatewayResult<bool>> holdScheduleSync(TermRef term, List<CourseRecord> courses, {required bool dismissed}) => _guard(() async {
    return _ok(await database.holdSchedule(term, courses, dismissed: dismissed, now: _stamp()), source: 'local', fetchedAt: _stamp());
  });

  @override
  Future<GatewayResult<List<HeldScheduleSync>>> readHeldScheduleSyncs() => _guard(() async => _ok(await database.heldSchedules(), source: 'local', fetchedAt: _stamp()));

  @override
  Future<T> keepSessionDuring<T>(Future<T> Function() body) async {
    final saved = await database.readSession();
    try {
      return await body();
    } finally {
      await restoreSessionIfCleared(saved);
    }
  }

  // 会话行被这段时间的失效清掉了才写回；写回失败只记日志，不盖住 body 的结果。
  Future<void> restoreSessionIfCleared(SavedSession? saved) async {
    try {
      if (saved != null && await database.readSession() == null) await database.writeSession(saved);
    } catch (error, stack) {
      campusLog('[KingoCampusGateway] action=keep_session errorType=${error.runtimeType}\n$stack');
    }
  }

  @override
  Future<GatewayResult<AutoSyncView>> readAutoSync() => _guard(() async => _ok(await database.readAutoSync(), source: 'local', fetchedAt: _stamp()));

  @override
  Future<GatewayResult<AutoSyncSetting>> saveAutoSyncSetting(AutoSyncSetting setting) => _guard(() async {
    final years = setting.years;
    if (!autoSyncIntervals.contains(setting.interval) || setting.contents.isEmpty || (years != null && years.isEmpty)) {
      return _fail(GatewayCode.invalidAutoSync, '自动同步的间隔、学年或内容不在可选范围内');
    }
    await database.saveAutoSyncSetting(setting, now: _stamp());
    return _ok(setting, source: 'user', fetchedAt: _stamp());
  });

  @override
  Future<GatewayResult<AutoSyncStatus>> recordAutoSync(AutoSyncStatus status) => _guard(() async {
    await database.recordAutoSync(status, now: _stamp());
    return _ok(status, source: 'local', fetchedAt: _stamp());
  });

  @override
  Future<GatewayResult<SyncRecord>> recordSync(SyncRecord record) => _guard(() async {
    final saved = await database.insertSyncRecord(record);
    _syncCacheEpoch();
    _latestSyncCache = saved;
    _latestSyncCached = true;
    return _ok(saved, source: 'local', fetchedAt: _stamp());
  });

  @override
  Future<GatewayResult<List<SyncRecord>>> readSyncRecords() => _guard(() async {
    final records = await database.syncRecords();
    if (_cachedWriteRevision == database.writeRevision) {
      _latestSyncCache = records.firstOrNull;
      _latestSyncCached = true;
    }
    return _ok(records, source: 'local', fetchedAt: _stamp());
  });

  @override
  Future<GatewayResult<SyncRecord?>> readLatestSyncRecord() => _guard(() async {
    _syncCacheEpoch();
    if (_latestSyncCached) return _ok(_latestSyncCache, source: 'local', fetchedAt: _stamp());
    final latest = await database.latestSyncRecord();
    if (_cachedWriteRevision == database.writeRevision) {
      _latestSyncCache = latest;
      _latestSyncCached = true;
    }
    return _ok(latest, source: 'local', fetchedAt: _stamp());
  });

  @override
  Future<GatewayResult<RevisionView>> commitScheduleSync(TermRef term, List<CourseRecord> courses, {required bool confirm, String? expectedRevisionId}) => _guard(() async {
    final row = await database.syncSchedule(term, courses, confirm: confirm, expectedRevisionId: expectedRevisionId, now: _stamp());
    return _ok(_revision(row), source: row.source, fetchedAt: row.createdAt);
  });

  @override
  Future<GatewayResult<List<RevisionView>>> listScheduleRevisions(TermRef term, {int? beforeSequence, int limit = 20}) => _guard(() async {
    final head = await database.headRevisionId(term);
    final page = await database.revisionPage(term, beforeSequence: beforeSequence, limit: limit);
    final rows = page.map((row) => RevisionView(id: row['id'] as String, source: row['source'] as String, createdAt: row['created_at'] as String,
      summary: row['summary'] as String, sequence: row['sequence'] as int, operation: row['operation'] as String,
      restoredFromId: row['restored_from_id'] as String?, current: row['id'] == head)).toList();
    return _ok(rows, source: 'local', fetchedAt: _stamp());
  });

  @override
  Future<GatewayResult<ScheduleRevision>> readScheduleRevision(TermRef term, String id) => _guard(() async {
    final row = await database.readRevision(term, id);
    return row == null ? _fail(GatewayCode.revisionMissing, '版本已清理或不属于此学期') : _ok(row, source: row.source, fetchedAt: row.createdAt);
  });

  @override
  Future<GatewayResult<RevisionView>> restoreScheduleRevision(TermRef term, String id, {required String? expectedRevisionId}) => _guard(() async {
    final target = await database.readRevision(term, id);
    if (target == null) return _fail(GatewayCode.revisionMissing, '版本已清理或不属于此学期');
    final row = await database.restoreRevision(term, id, expectedRevisionId: expectedRevisionId, now: _stamp());
    return _ok(_revision(row), source: row.source, fetchedAt: row.createdAt);
  });

  @override
  Future<GatewayResult<ReminderSetting>> readReminderSetting(TermRef term) => _guard(() async {
    _syncCacheEpoch();
    if (_reminderSettingCache[term.key] case final cached?) return _ok(cached, source: 'local', fetchedAt: _stamp());
    final setting = await database.readReminderSetting(term) ?? ReminderSetting.initial;
    if (_cachedWriteRevision == database.writeRevision) _reminderSettingCache[term.key] = setting;
    return _ok(setting, source: 'local', fetchedAt: _stamp());
  });

  @override
  bool get canEvaluate => switch (adapter) {
    final EduEvaluationAdapter eval => eval.supportsEvaluation,
    _ => false,
  };

  @override
  bool get evaluationBusy => _evaluationCalls > 0;

  @override
  Future<GatewayResult<List<EvaluationRound>>> listEvaluationRounds({EduCancelToken? cancel}) =>
      _evaluationGuard((saved, eval) async {
        if (saved == null) return _fail(GatewayCode.sessionExpired, '教务登录已失效，需要重新登录');
        final rounds = await eval.listEvaluationRounds(cancel: cancel);
        if (!await _saveSnapshot(saved)) return _sessionChanged();
        campusLog('[Evaluation] action=rounds count=${rounds.length}');
        return _ok(rounds, source: 'edu', fetchedAt: _stamp());
      }, cancel: cancel);

  @override
  Future<GatewayResult<List<EvaluationCourse>>> listEvaluationCourses(EvaluationRound round, {EduCancelToken? cancel}) =>
      _evaluationGuard((saved, eval) async {
        if (saved == null) return _fail(GatewayCode.sessionExpired, '教务登录已失效，需要重新登录');
        final courses = await eval.listEvaluationCourses(round, cancel: cancel);
        if (!await _saveSnapshot(saved)) return _sessionChanged();
        final pendingCount = courses.where((c) => !c.evaluated).length;
        campusLog('[Evaluation] action=courses total=${courses.length} pending=$pendingCount');
        return _ok(courses, source: 'edu', fetchedAt: _stamp());
      }, cancel: cancel);

  @override
  Future<GatewayResult<EvaluationForm>> fetchEvaluationForm(EvaluationRound round, EvaluationCourse course, {EduCancelToken? cancel}) =>
      _evaluationGuard((saved, eval) async {
        if (saved == null) return _fail(GatewayCode.sessionExpired, '教务登录已失效，需要重新登录');
        final form = await eval.fetchEvaluationForm(round, course, cancel: cancel);
        if (!await _saveSnapshot(saved)) return _sessionChanged();
        campusLog('[Evaluation] action=form indicators=${form.indicators.length} questions=${form.questions.length} readOnly=${form.readOnly}');
        return _ok(form, source: 'edu', fetchedAt: _stamp());
      }, cancel: cancel);

  @override
  Future<GatewayResult<EvaluationWriteOutcome>> submitEvaluation(
    EvaluationForm form,
    EvaluationDraft draft, {
    bool tempSave = false,
    EduCancelToken? cancel,
  }) => _evaluationGuard(
    (saved, eval) async {
      if (saved == null) return _fail(GatewayCode.sessionExpired, '教务登录已失效，需要重新登录');
      final check = validateEvaluationDraft(form, draft, tempSave: tempSave);
      if (!check.valid) {
        return _ok(
          EvaluationWriteOutcome(
            status: EvaluationWriteStatus.rejected,
            message: check.firstMessage ?? '评价表校验未通过',
            tempSave: tempSave,
            retryable: false,
          ),
          source: 'local',
          fetchedAt: _stamp(),
        );
      }
      final outcome = await eval.submitEvaluation(form, draft, tempSave: tempSave, cancel: cancel);
      campusLog('[Evaluation] action=${tempSave ? 'tmpsave' : 'submit'} status=${outcome.status.name}');
      if (outcome.status == EvaluationWriteStatus.rejected && outcome.gatewayCode == GatewayCode.sessionExpired) {
        await database.clearSessionIfCurrent(saved);
        adapter.clearSession();
        return _fail(GatewayCode.sessionExpired, outcome.message.isEmpty ? '教务登录已失效，需要重新登录' : outcome.message);
      }
      if (outcome.status == EvaluationWriteStatus.rejected && outcome.gatewayCode == GatewayCode.rateLimited) {
        return _fail(GatewayCode.rateLimited, outcome.message.isEmpty ? '教务提示请求太过频繁，请稍后再试' : outcome.message);
      }
      if (outcome.status != EvaluationWriteStatus.notRun) {
        // 只要收到可信服务端回执（含 confirmed、业务 rejected、uncertain），同步条件持久化可能轮换的会话 Cookie，
        // 避免后续核对拉表恢复旧 Cookie；快照冲突或写盘失败绝不覆盖原写入结果（Stage 01 P0-3 + R1-11）。
        try {
          final updated = await _saveSnapshot(saved);
          if (!updated) {
            campusLog('[Evaluation] action=save_snapshot updated=false reason=session_changed');
          }
        } catch (error, stack) {
          campusLog('[Evaluation] action=save_snapshot errorType=${error.runtimeType}\n$stack');
        }
      }
      return _ok(outcome, source: 'edu', fetchedAt: _stamp());
    },
    cancel: cancel,
    onCancelledBeforeDispatch: () => _ok(
      EvaluationWriteOutcome(status: EvaluationWriteStatus.notRun, message: '已取消', tempSave: tempSave),
      source: 'local',
      fetchedAt: _stamp(),
    ),
  );

  @override
  Future<GatewayResult<ReminderSetting>> saveReminderSetting(TermRef term, ReminderSetting setting) => _guard(() async {
    if (!ReminderSetting.leads.contains(setting.leadMinutes)) return _fail(GatewayCode.invalidReminder, '提前时间只能选5、10、15或30分钟');
    await database.saveReminderSetting(term, setting, now: _stamp());
    return _ok(setting, source: 'user', fetchedAt: _stamp());
  });

  Future<GatewayResult<LoginView>> _saveLogin(GatewayResult<LoginView> result) async {
    if (result.ok && result.data?.session != null) await _auth.persistSession(database);
    return result;
  }

  Future<GatewayResult<T>> _syncGuard<T>(Future<GatewayResult<T>> Function(SavedSession?) body, {bool publicBells = false}) {
    return _guard(() async {
      // 青果可以匿名查作息。脚本需要恢复自己的 Cookie 和跨方法状态。
      final script = adapter is ScriptAdapter;
      final saved = publicBells && !script ? null : await _openSession();
      try {
        return await body(saved);
      } on EduAdapterException catch (error, stack) {
        if (!script || error.failure != EduFailure.sessionExpired) rethrow;
        if (saved != null && !await database.clearSessionIfCurrent(saved)) return _sessionChanged();
        adapter.clearSession();
        campusLog('[EduCampusGateway] code=SESSION_EXPIRED errorType=${error.runtimeType}\n$stack');
        return _fail(GatewayCode.sessionExpired, error.message);
      }
    });
  }

  Future<bool> _saveSnapshot(SavedSession? expected, {bool refresh = false}) async {
    if (expected == null) return true;
    final snapshot = adapter.exportSession();
    if (!refresh && adapter is! ScriptAdapter && snapshot == expected.cookieJson) return true;
    return database.updateSessionSnapshot(expected, snapshot, _stamp());
  }

  GatewayResult<T> _sessionChanged<T>() => _fail(GatewayCode.accountChanged, '账号会话已变化，请重试');

  Future<SavedSession?> _openSession() async {
    final saved = await database.readSession();
    if (saved == null) {
      if (adapter is ScriptAdapter) adapter.clearSession();
      return null;
    }
    _applyCookie(saved.cookieJson);
    return saved;
  }

  bool _validBellPeriods(List<dynamic> periods) {
    final seen = <int>{};
    return periods.isNotEmpty && periods.every((value) {
      if (value is! Map) return false;
      final period = value['period'];
      final start = value['start'];
      final end = value['end'];
      if (period is! int || period < 1 || !seen.add(period) || start is! String || end is! String) return false;
      final startMinute = clockMinutes(start);
      final endMinute = clockMinutes(end);
      return startMinute != null && endMinute != null && endMinute > startMinute;
    });
  }

  void _applyCookie(String cookieJson) => adapter.restoreSession(cookieJson);

  SessionView _sessionOf(SavedSession saved) {
    return SessionView(loginId: saved.loginId, name: saved.displayName, className: saved.className);
  }

  Future<ScheduleStore> _rules(TermRef term, {String? revisionId}) => database.loadTermStore(term, revisionId: revisionId);

  RevisionView _revision(ScheduleRevision row) {
    return RevisionView(id: row.id, source: row.source, createdAt: row.createdAt, summary: row.summary, sequence: row.sequence, operation: row.operation, restoredFromId: row.restoredFromId, current: true);
  }

  String _stamp() => _now().toUtc().toIso8601String();

  GatewayResult<T> _ok<T>(T data, {required String source, required String fetchedAt}) {
    return GatewayResult(ok: true, source: source, fetchedAt: fetchedAt, data: data);
  }

  GatewayResult<T> _fail<T>(String code, String message) {
    return GatewayResult(ok: false, source: 'local', fetchedAt: _stamp(), error: GatewayError(code: code, message: message));
  }

  Future<GatewayResult<T>> _guard<T>(Future<GatewayResult<T>> Function() body) async {
    try {
      return await body();
    } on grades.GradeDataException catch (error, stack) {
      campusLog('[Grades] action=boundary invalid=true\n$stack');
      return _fail(GatewayCode.gradeDataInvalid, error.message);
    } on RevisionConflict catch (error, stack) {
      campusLog('[Schedule] action=commit conflict=true\n$stack');
      return _fail(GatewayCode.revisionConflict, error.message);
    } on ScheduleConflict catch (error, stack) {
      campusLog('[Schedule] action=sync confirmation=required\n$stack');
      return _fail(error.code, error.toString());
    } on ScheduleValidation catch (error, stack) {
      campusLog('[Schedule] action=validate failed=true\n$stack');
      return _fail(GatewayCode.invalidSchedule, error.message);
    } on EduAdapterException catch (error, stack) {
      campusLog('[KingoCampusGateway] code=${eduGatewayCode(error.failure)}\n$stack');
      if (eduGatewayCode(error.failure) == GatewayCode.sessionExpired) {
        await database.clearSession();
        adapter.clearSession();
      }
      return _fail(eduGatewayCode(error.failure), error.message);
    } on TimeoutException catch (error, stack) {
      campusLog('[KingoCampusGateway] $error\n$stack');
      return _fail(GatewayCode.networkTimeout, eduTimeoutMessage);
    } on FormatException catch (error, stack) {
      campusLog('[KingoCampusGateway] code=UPSTREAM_FORMAT errorType=${error.runtimeType}\n$stack');
      return _fail(GatewayCode.upstreamFormat, '教务返回的数据格式异常，未覆盖已有缓存');
    } on SocketException catch (error, stack) {
      campusLog('[KingoCampusGateway] code=NETWORK_FAILED errorType=${error.runtimeType}\n$stack');
      return _fail(GatewayCode.networkFailed, eduUnreachableMessage);
    } on http.ClientException catch (error, stack) {
      campusLog('[KingoCampusGateway] code=NETWORK_FAILED errorType=${error.runtimeType}\n$stack');
      return _fail(GatewayCode.networkFailed, eduUnreachableMessage);
    } on DatabaseException catch (error, stack) {
      campusLog('[KingoCampusGateway] code=LOCAL_STORAGE_FAILED errorType=${error.runtimeType} sqliteCode=${error.getResultCode()}\n$stack');
      return _fail(GatewayCode.localStorageFailed, '本地数据保存失败');
    } catch (error, stack) {
      campusLog('[KingoCampusGateway] code=OPERATION_FAILED errorType=${error.runtimeType}\n$stack');
      return _fail(GatewayCode.operationFailed, '操作未完成，请重试');
    }
  }
}
