import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:superxd/application/auto_sync.dart';
import 'package:superxd/application/campus_evaluation.dart';
import 'package:superxd/domain/account.dart';
import 'package:superxd/domain/auto_sync.dart';
import 'package:superxd/domain/campus_gateway.dart' show CaptchaView, GatewayResult, GradesView;
import 'package:superxd/domain/edu_adapter.dart';
import 'package:superxd/domain/evaluation.dart';
import 'package:superxd/domain/gateway_code.dart';
import 'package:superxd/domain/schedule_store.dart';
import 'package:superxd/domain/school_profile.dart';
import 'package:superxd/edu/edu_adapters.dart';
import 'package:superxd/edu/kingo_adapter.dart';
import 'package:superxd/edu/kingo_client.dart';
import 'package:superxd/gateway/account_gateway.dart';
import 'package:superxd/gateway/edu_campus_gateway.dart';
import 'package:superxd/local/account_store.dart';
import 'package:superxd/local/app_database.dart';
import 'package:superxd/local/credential_store.dart';

const _school = SchoolProfile(
  id: 'synthetic.eval',
  name: '合成学院',
  adapterId: 'builtin.kingo',
  origin: 'https://eval.synthetic.example',
  options: {'dataQuota': 6, 'dataWindowMs': 10000, 'supportsEvaluation': true},
);

const _term = TermRef(xn: '2026', xq: '0', label: '2026-2027学年第一学期');

EvaluationRound _round() => const EvaluationRound(
  xn: '2026',
  xq: '0',
  roundCode: '2026001',
  shortName: '学生评教',
  fullName: '2026-2027学年第一学期学生评教',
  label: '2026-2027学年第一学期学生评教',
  startTime: '2026-12-25 00:00',
  endTime: '2027-01-08 20:00',
  open: true,
  hasIndicator: true,
  hasQuestionnaire: true,
);

EvaluationCourse _course(String code, {bool evaluated = false, bool tempSaved = false}) => EvaluationCourse(
  roundCode: '2026001',
  xn: '2026',
  xq: '0',
  courseCode: code,
  displayCode: code,
  courseName: '合成课程 $code',
  teacherId: 'T-$code',
  teacherWorkNo: 'T-$code',
  teacherName: '合成教师 $code',
  classCode: 'CLS-$code',
  credit: '2',
  categoryCode: '01',
  categoryName: '讲解',
  isLeadTeacher: '1',
  subjectCode: '20',
  templateCode: '001',
  evaluated: evaluated,
  tempSaved: tempSaved,
);

EvaluationForm _form(EvaluationCourse course, {bool forbidAllTop = false}) => EvaluationForm(
  round: _round(),
  course: course,
  zbTemplateCode: '001',
  wjTemplateCode: '003',
  indicators: const [
    EvaluationIndicator(
      index: 0,
      code: '0001',
      gradeCode: ' ',
      pjfs: '01',
      title: '教学态度',
      inputName: 'sel_scorecj0',
      type: EvaluationIndicatorType.score,
      minScore: 0,
      maxScore: 5,
    ),
    EvaluationIndicator(
      index: 1,
      code: '0002',
      gradeCode: ' ',
      pjfs: '01',
      title: '讲授清晰',
      inputName: 'sel_scorecj1',
      type: EvaluationIndicatorType.score,
      minScore: 0,
      maxScore: 5,
    ),
  ],
  questions: const [],
  hiddenFields: const [MapEntry('xn', '2026')],
  formReferer: '/pj',
  forbidAllTop: forbidAllTop,
);

class _FakeEvalAdapter implements EduAdapter, EduEvaluationAdapter {
  bool supports = true;
  int loginCalls = 0;
  int termsCalls = 0;
  int roundCalls = 0;
  int submitCalls = 0;
  int cancelCalls = 0;
  bool expireNextTerms = false;
  bool expireNextRead = false;
  bool expireNextSubmit = false;
  String session = '{"cookie":"v1"}';
  Completer<void>? loginStarted;
  Completer<void>? loginGate;
  Completer<List<EvaluationRound>>? roundsGate;
  Completer<EduGrades>? gradesGate;
  Completer<EvaluationWriteOutcome>? submitGate;
  EvaluationWriteOutcome Function(EvaluationForm form, bool tempSave, EduCancelToken? cancel)? onSubmit;
  EvaluationForm Function(EvaluationCourse course)? onFetchForm;

  @override
  SchoolProfile get school => _school;
  @override
  String get version => '1';
  @override
  Set<EduCapability> get capabilities => EduCapability.values.toSet();
  @override
  bool get canRefreshCaptcha => false;
  @override
  bool get supportsEvaluation => supports;

  @override
  String exportSession() => session;
  @override
  void restoreSession(String snapshot) => session = snapshot;
  @override
  void clearSession() => session = '';
  @override
  void cancelRequests() => cancelCalls++;
  @override
  void dispose() {}

  @override
  Future<EduLogin> login(String account, String password, {String captcha = ''}) async {
    loginCalls++;
    final cancelsAtStart = cancelCalls;
    if (loginStarted != null && !loginStarted!.isCompleted) loginStarted!.complete();
    if (loginGate != null) {
      await loginGate!.future;
      if (cancelCalls > cancelsAtStart) throw http.RequestAbortedException(Uri.parse(_school.origin));
    }
    session = '{"cookie":"recovered-$loginCalls"}';
    return EduLogin(loginId: account, terms: [term(_term)], current: term(_term));
  }

  @override
  Future<CaptchaView> refreshCaptcha() => throw const EduAdapterException(EduFailure.unsupported, 'unsupported');
  @override
  Future<EduProfile> fetchProfile() async => EduProfile(loginId: 'A', current: term(_term));
  @override
  Future<EduTerms> listTerms() async {
    termsCalls++;
    if (expireNextTerms) {
      expireNextTerms = false;
      throw const EduAdapterException(EduFailure.sessionExpired, '已失效');
    }
    return EduTerms(terms: [term(_term)], current: term(_term));
  }
  @override
  Future<EduSchedule> fetchSchedule(EduTerm term) async => const EduSchedule(courses: [], empty: true);
  @override
  Future<EduGrades> fetchGrades(EduTerm term) async {
    if (gradesGate != null) return gradesGate!.future;
    return const EduGrades(effective: EduGradePage(courses: [], empty: true, loginId: 'A', termLabel: '2026-2027学年第一学期'));
  }

  @override
  Future<EduBells> fetchBells(EduTerm term) async => const EduBells(periods: [], empty: true);
  @override
  EduTerm term(TermRef ref) => EduTerm(id: '${ref.xn}-${ref.xq}', name: ref.label, storage: ref);
  @override
  bool matchesGradeTerm(String headerTerm, EduTerm requested) => true;

  @override
  Future<List<EvaluationRound>> listEvaluationRounds({EduCancelToken? cancel}) async {
    roundCalls++;
    if (expireNextRead) {
      expireNextRead = false;
      throw const EduAdapterException(EduFailure.sessionExpired, '已失效');
    }
    if (roundsGate != null) return roundsGate!.future;
    return [_round()];
  }

  @override
  Future<List<EvaluationCourse>> listEvaluationCourses(EvaluationRound round, {EduCancelToken? cancel}) async => [_course('C1'), _course('C2')];

  @override
  Future<EvaluationForm> fetchEvaluationForm(EvaluationRound round, EvaluationCourse course, {EduCancelToken? cancel}) async =>
      onFetchForm?.call(course) ?? _form(course);

  @override
  Future<EvaluationWriteOutcome> submitEvaluation(EvaluationForm form, EvaluationDraft draft, {bool tempSave = false, EduCancelToken? cancel}) async {
    submitCalls++;
    if (expireNextSubmit) {
      expireNextSubmit = false;
      return EvaluationWriteOutcome(status: EvaluationWriteStatus.rejected, message: '会话已过期', gatewayCode: GatewayCode.sessionExpired, tempSave: tempSave);
    }
    if (submitGate != null) return submitGate!.future;
    if (onSubmit != null) return onSubmit!(form, tempSave, cancel);
    return EvaluationWriteOutcome(status: EvaluationWriteStatus.confirmed, message: '操作成功!', tempSave: tempSave);
  }
}

class _MemoryCredentials implements CredentialStore {
  final Map<String, RememberedCredential> _items = {};
  Completer<void>? deleteGate;
  bool failNextDelete = false;
  @override
  Future<RememberedCredential?> read(String key) async => _items[key];
  @override
  Future<void> write(String key, RememberedCredential credential) async => _items[key] = credential;
  @override
  Future<void> delete(String key) async {
    final gate = deleteGate;
    if (gate != null) {
      deleteGate = null;
      await gate.future;
    }
    if (failNextDelete) {
      failNextDelete = false;
      throw StateError('模拟删除凭据失败');
    }
    _items.remove(key);
  }
}

class _FakeAdapters extends EduAdapters {
  _FakeAdapters(this.factory);
  final EduAdapter Function() factory;
  @override
  EduAdapter create({String? source, String? schoolId, AccountAdapterBinding? binding}) => factory();
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  group('EduCampusGateway 评教互斥与容错', () {
    late AppDatabase db;
    late _FakeEvalAdapter adapter;
    late EduCampusGateway gateway;

    setUp(() async {
      db = await AppDatabase.openMemory();
      adapter = _FakeEvalAdapter();
      gateway = EduCampusGateway(database: db, adapter: adapter);
      await db.writeSession(const SavedSession(loginId: 'A', displayName: '林同学', className: '', cookieJson: '{"cookie":"v1"}', savedAt: '2026-12-28T00:00:00Z'));
    });

    tearDown(() async {
      adapter.dispose();
      await db.close();
    });

    test('评教与教务同步双向互斥，冲突返回 SYNC_BUSY；不支持时返 ADAPTER_UNSUPPORTED', () async {
      final roundsGate = Completer<List<EvaluationRound>>();
      adapter.roundsGate = roundsGate;
      final evalPending = gateway.listEvaluationRounds();
      await Future<void>.delayed(Duration.zero);
      expect((await gateway.syncGrades(_term)).error!.code, GatewayCode.syncBusy);
      expect((await gateway.syncSchedule(_term)).error!.code, GatewayCode.syncBusy);
      roundsGate.complete([_round()]);
      expect((await evalPending).ok, isTrue);
      adapter.roundsGate = null;

      final gradesGate = Completer<EduGrades>();
      adapter.gradesGate = gradesGate;
      final gradesPending = gateway.syncGrades(_term);
      await Future<void>.delayed(Duration.zero);
      expect((await gateway.listEvaluationRounds()).error!.code, GatewayCode.syncBusy);
      gradesGate.complete(const EduGrades(effective: EduGradePage(courses: [], empty: true, loginId: 'A', termLabel: '2026-2027学年第一学期')));
      await gradesPending;
      adapter.gradesGate = null;

      adapter.supports = false;
      expect(gateway.canEvaluate, isFalse);
      expect((await gateway.listEvaluationRounds()).error!.code, GatewayCode.adapterUnsupported);
    });

    test('评教写入遇到会话失效清本机会话；远端确认成功后本地快照失败仍保留 confirmed', () async {
      final form = _form(_course('C1'));
      final draft = buildEvaluationDraft(form, EvaluationPreset.full).draft!;
      adapter.expireNextSubmit = true;
      final expired = await gateway.submitEvaluation(form, draft, tempSave: false);
      expect(expired.ok, isFalse);
      expect(expired.error!.code, GatewayCode.sessionExpired);
      expect(await db.readSession(), isNull);

      // 重新写入会话并在确认写入后人为触发快照写盘失败（关闭数据库模拟写盘异常）。
      await db.writeSession(const SavedSession(loginId: 'A', displayName: '林同学', className: '', cookieJson: '{"cookie":"v1"}', savedAt: '2026-12-28T00:00:00Z'));
      adapter.onSubmit = (f, tmp, _) {
        adapter.session = '{"cookie":"changed"}';
        // 同步关闭 db 会让紧随其后的 _saveSnapshot 抛异常，验证外层吞掉并保住 confirmed。
        unawaited(db.close());
        return EvaluationWriteOutcome(status: EvaluationWriteStatus.confirmed, message: '操作成功!', tempSave: tmp);
      };
      final confirmed = await gateway.submitEvaluation(form, draft, tempSave: false);
      expect(confirmed.ok, isTrue);
      expect(confirmed.data!.status, EvaluationWriteStatus.confirmed);
    });
  });

  group('AccountGateway 恢复隔离与会话修订绑定', () {
    test('读取失效自动恢复一次并绑定代次/修订；写操作永不自动重发且拒绝旧修订表单', () async {
      final dir = await Directory.systemTemp.createTemp('eval-account-');
      addTearDown(() => dir.delete(recursive: true));
      final store = await AccountStore.open(directory: dir.path);
      final creds = _MemoryCredentials();
      final adapters = <_FakeEvalAdapter>[];
      final account = AccountGateway(
        store: store,
        credentials: creds,
        adapters: _FakeAdapters(() {
          final a = _FakeEvalAdapter();
          adapters.add(a);
          return a;
        }),
      );
      addTearDown(account.close);

      final logged = await account.loginRemembered('A', 'secret', remember: true, schoolId: _school.id);
      expect(logged.ok, isTrue);
      expect(account.canEvaluate, isTrue);

      // 1) 获取表单并绑定 generation + sessionRevision(0)。
      final oldFormRes = await account.fetchEvaluationForm(_round(), _course('C1'));
      expect(oldFormRes.ok, isTrue);
      final oldForm = oldFormRes.data!;
      expect(oldForm.accountGeneration, account.generation);
      expect(oldForm.sessionRevision, 0);

      // 2) 读操作遇会话失效自动恢复一次（sessionRevision -> 1）。
      adapters.last.expireNextRead = true;
      final roundsRes = await account.listEvaluationRounds();
      expect(roundsRes.ok, isTrue);
      expect(adapters.length, greaterThanOrEqualTo(2));

      // 3) 提交旧修订的表单被直接拦下（零发包）。
      final draft = buildEvaluationDraft(oldForm, EvaluationPreset.full).draft!;
      final staleRes = await account.submitEvaluation(oldForm, draft, tempSave: false);
      expect(staleRes.ok, isTrue);
      expect(staleRes.data!.status, EvaluationWriteStatus.rejected);
      expect(staleRes.data!.message, contains('重新读取'));
      expect(adapters.last.submitCalls, 0);

      // 4) 重新读取拿到 sessionRevision(1) 表单，但写入遇会话失效绝不自动重放。
      final freshForm = (await account.fetchEvaluationForm(_round(), _course('C1'))).data!;
      expect(freshForm.sessionRevision, 1);
      adapters.last.expireNextSubmit = true;
      final submitExpired = await account.submitEvaluation(freshForm, draft, tempSave: false);
      expect(submitExpired.ok, isFalse);
      expect(submitExpired.error!.code, GatewayCode.sessionExpired);
      expect(adapters.last.submitCalls, 1);

      // 5) 过时代次表单被拦截返回 ACCOUNT_CHANGED。
      final wrongGenForm = freshForm.bindContext(accountGeneration: account.generation + 99, sessionRevision: 1);
      final wrongGen = await account.submitEvaluation(wrongGenForm, draft, tempSave: false);
      expect(wrongGen.ok, isFalse);
      expect(wrongGen.error!.code, GatewayCode.accountChanged);
    });
  });

  group('CampusEvaluationRunner 编排与四态重试安全', () {
    test('区分优雅停止、uncertain 不进重试集、限流停止与跳过项', () async {
      final db = await AppDatabase.openMemory();
      final adapter = _FakeEvalAdapter();
      final gateway = EduCampusGateway(database: db, adapter: adapter);
      await db.writeSession(const SavedSession(loginId: 'A', displayName: '林同学', className: '', cookieJson: '{"cookie":"v1"}', savedAt: '2026-12-28T00:00:00Z'));
      addTearDown(() async {
        adapter.dispose();
        await db.close();
      });

      final c1 = _course('C1');
      final c2 = _course('C2');
      final c3 = _course('C3');
      final c4 = _course('C4');
      adapter.onFetchForm = (c) => _form(c, forbidAllTop: c.courseCode == 'C4');
      adapter.onSubmit = (form, _, _) {
        return switch (form.course.courseCode) {
          'C1' => const EvaluationWriteOutcome(status: EvaluationWriteStatus.confirmed, message: 'ok'),
          'C2' => const EvaluationWriteOutcome(status: EvaluationWriteStatus.rejected, message: '校验失败', retryable: true),
          'C3' => const EvaluationWriteOutcome(status: EvaluationWriteStatus.uncertain, message: '超时未确认'),
          _ => const EvaluationWriteOutcome(status: EvaluationWriteStatus.confirmed, message: 'ok'),
        };
      };

      final runner = CampusEvaluationRunner(gateway);
      final outcome = await runner.run(
        round: _round(),
        courses: [c1, c2, c3, c4],
        preset: EvaluationPreset.full,
      );
      expect(outcome.confirmedCount, 1);
      expect(outcome.rejectedCount, 1);
      expect(outcome.uncertainCount, 1);
      expect(outcome.skippedCount, 1);
      // 关键安全不变量：uncertain（C3）绝对不能进入 retryableCourses，只重试明确 rejected（C2）。
      expect(outcome.retryableCourses.map((c) => c.courseCode), ['C2']);

      // 优雅停止：等待正在提交的一门自然完成，不制造 uncertain，剩余标 notRun。
      final gate = Completer<EvaluationWriteOutcome>();
      adapter.onFetchForm = (c) => _form(c);
      adapter.onSubmit = null;
      adapter.submitGate = gate;
      final stopRun = runner.run(round: _round(), courses: [c1, c2], preset: EvaluationPreset.full);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      runner.requestGracefulStop();
      gate.complete(const EvaluationWriteOutcome(status: EvaluationWriteStatus.confirmed, message: 'ok'));
      final stopOutcome = await stopRun;
      expect(stopOutcome.stopped, isTrue);
      expect(stopOutcome.confirmedCount, 1);
      expect(stopOutcome.uncertainCount, 0);
      expect(stopOutcome.notRunCount, 1);
      adapter.submitGate = null;

      // 限流立即停止，不把后续课程送进重试集。
      adapter.onSubmit = (_, _, _) => const EvaluationWriteOutcome(
        status: EvaluationWriteStatus.rejected,
        message: '请求太过频繁',
        gatewayCode: GatewayCode.rateLimited,
      );
      final rateOutcome = await runner.run(round: _round(), courses: [c1, c2], preset: EvaluationPreset.full);
      expect(rateOutcome.rateLimited, isTrue);
      expect(rateOutcome.notRunCount, 2);
      expect(rateOutcome.retryableCourses, isEmpty);
    });

    test('R1-01/05/11/12：真实 Kingo 栈贯通未知回执禁重试、读写串行互斥、校端草稿保护与 AutoSync 让路', () async {
      String formHtml({bool tempEcho = false}) => '''
        <form id="ActionForm">
          <input type="hidden" name="xn" value="2026">
          <input type="hidden" name="xq" value="0">
          <input type="hidden" name="pjlc" value="2026001">
          <input type="hidden" id="zbSize" name="zbSize" value="1">
          <input type="hidden" id="zbmb" name="zbmb" value="001">
          <input type="hidden" id="wjSize" name="wjSize" value="0">
          <input type="hidden" id="wjmb" name="wjmb" value="">
          <table><tbody>
            <tr><td>1. 教学态度</td></tr>
            <tr><td id="pjxx0"><input type="text" id="sel_scorecj0" name="sel_scorecj0" pjfs="01" zbdm="0001" djdm=" " mf="5" value="${tempEcho ? '4.5' : ''}"></td></tr>
          </tbody></table>
          <input type="button" id="butSave" value="提交">
        </form>
      ''';

      // R1-01 端到端真实 KingoClient -> KingoAdapter -> EduCampusGateway -> Runner（全部严格 UTF-8 字节响应，杜绝 Latin1 假阳性）。
      var saveIndex = 0;
      http.Response jsonUtf8(String body, {Map<String, String>? extraHeaders}) => http.Response.bytes(
        utf8.encode(body),
        200,
        headers: {'content-type': 'application/json; charset=utf-8', ...?extraHeaders},
      );
      final responses = <Future<http.Response> Function()>[
        () async => jsonUtf8('{}', extraHeaders: {'set-cookie': 'JSESSIONID=rotated-uncertain; Path=/'}),
        () async => jsonUtf8('{"status":"999","message":"未知"}'),
        () async => http.Response.bytes(List<int>.filled(KingoClient.pageLimit + 512, 0x20), 200),
        () async => jsonUtf8('{"status":"500","message":"已保存，返回结果超时"}'),
        () async => jsonUtf8('{"status":"500","message":"评价已入库，返回参数异常"}'),
        () async => jsonUtf8('{"status":"500","message":{"state":"unknown"}}'),
        () async => jsonUtf8('{"status":"200","message":null}'),
        () async => jsonUtf8('{"status":"500","message":"已评过"}'),
        () async => jsonUtf8('{"status":"400","message":"参数异常"}', extraHeaders: {'set-cookie': 'JSESSIONID=rotated-reject; Path=/'}),
      ];
      final db = await AppDatabase.openMemory();
      await db.writeSession(const SavedSession(loginId: 'A', displayName: '林同学', className: '', cookieJson: '{"cookies":{"JSESSIONID":"s1"},"pageSession":"","userCode":"u1"}', savedAt: '2026-12-28T00:00:00Z'));
      final seenCookiesOnFormGet = <String>[];
      var simNow = Duration.zero;
      final client = KingoClient(
        school: _school,
        elapsed: () => simNow,
        waitForPacing: (d) async => simNow += d,
        client: MockClient((req) async {
          if (req.url.path.contains('wspj_tjzbpj_wjdcb_pj.jsp')) {
            seenCookiesOnFormGet.add(req.headers['Cookie'] ?? '');
            final isEcho = req.url.queryParameters['kcdm'] == 'ECHO';
            return http.Response.bytes(utf8.encode(formHtml(tempEcho: isEcho)), 200, headers: {'content-type': 'text/html; charset=utf-8'});
          }
          if (req.url.path.contains('save.action')) {
            return responses[saveIndex++]();
          }
          return jsonUtf8('{}');
        }),
      );
      final adapter = KingoAdapter(school: _school, client: client);
      final gateway = EduCampusGateway(database: db, adapter: adapter);
      addTearDown(() async {
        adapter.dispose();
        await db.close();
      });

      final runner = CampusEvaluationRunner(gateway);
      final c1 = _course('E1');
      final c2 = _course('E2');
      final c3 = _course('E3');
      final c4 = _course('E4');
      final c5 = _course('E5');
      final c6 = _course('E6');
      final c7 = _course('E7');
      final c8 = _course('E8');
      final c9 = _course('E9');
      final cEcho = _course('ECHO', tempSaved: false);
      final out = await runner.run(
        round: _round(),
        courses: [c1, c2, c3, c4, c5, c6, c7, c8, c9, cEcho],
        preset: EvaluationPreset.full,
      );
      // 逐门断言 E1..E9 + ECHO：杜绝汇总计数掩盖单门状态。
      final byCode = {for (final item in out.items) item.course.courseCode: item};
      for (final code in ['E1', 'E2', 'E3', 'E4', 'E5', 'E6', 'E7']) {
        expect(
          (byCode[code]!.status, byCode[code]!.terminal, byCode[code]!.retryable),
          (EvaluationBatchItemStatus.uncertain, false, false),
          reason: code,
        );
      }
      expect(
        (byCode['E8']!.status, byCode['E8']!.terminal, byCode['E8']!.terminalReason, byCode['E8']!.retryable),
        (EvaluationBatchItemStatus.rejected, true, EvaluationTerminalReason.alreadyEvaluated, false),
      );
      expect(
        (byCode['E9']!.status, byCode['E9']!.terminal, byCode['E9']!.retryable),
        (EvaluationBatchItemStatus.rejected, false, true),
      );
      expect(
        (byCode['ECHO']!.status, byCode['ECHO']!.terminal, byCode['ECHO']!.retryable),
        (EvaluationBatchItemStatus.skipped, false, false),
      );
      expect(out.uncertainCount, 7);
      expect(out.rejectedCount, 2);
      expect(out.skippedCount, 1);
      expect(out.retryableCourses.map((c) => c.courseCode), ['E9']);
      // R1-11：uncertain({}) 与 rejected(400) 回执中轮换的 Set-Cookie 均持久化，下一次取表使用新 Cookie。
      expect(seenCookiesOnFormGet[1], contains('JSESSIONID=rotated-uncertain'));
      expect(seenCookiesOnFormGet.last, contains('JSESSIONID=rotated-reject'));

      // 显式授权 overwriteDraftKeys 后允许覆盖 ECHO 校端草稿。
      responses.add(() async => jsonUtf8('{"status":"200","message":"ok"}'));
      final overwriteOut = await runner.run(
        round: _round(),
        courses: [cEcho],
        preset: EvaluationPreset.full,
        overwriteDraftKeys: {cEcho.key},
      );
      expect(overwriteOut.confirmedCount, 1);

      // R1-11 & R1-12：评教读写互斥 + 评教占用期间 AutoSync 主动让路（不推进 lastAttemptAt、不写失败记录）。
      final db2 = await AppDatabase.openMemory();
      final fake = _FakeEvalAdapter();
      final gw2 = EduCampusGateway(database: db2, adapter: fake);
      await db2.writeSession(const SavedSession(loginId: 'A', displayName: '林同学', className: '', cookieJson: '{"cookie":"v1"}', savedAt: '2026-12-28T00:00:00Z'));
      await db2.saveTerms([_term], currentXn: '2026', currentXq: '0');
      await db2.saveAutoSyncSetting(const AutoSyncSetting(enabled: true, interval: Duration(hours: 6), contents: {SyncContent.schedule}), now: '2026-12-28T00:00:00Z');
      addTearDown(() async {
        fake.dispose();
        await db2.close();
      });

      final submitGate = Completer<EvaluationWriteOutcome>();
      fake.submitGate = submitGate;
      final form = _form(_course('S1'));
      final draft = buildEvaluationDraft(form, EvaluationPreset.full).draft!;
      final writeFuture = gw2.submitEvaluation(form, draft, tempSave: false);
      await Future<void>.delayed(Duration.zero);
      expect(gw2.evaluationBusy, isTrue);
      // 评教写进行中，同账号评教读必须被互斥阻断（R1-11）。
      expect((await gw2.fetchEvaluationForm(_round(), _course('S2'))).error?.code, GatewayCode.syncBusy);

      // AutoSync 在评教占用期间到期触发：不发请求、不推进 lastAttemptAt、不写失败状态（R1-12）。
      final autoSync = AutoSync(gateway: gw2, clock: () => DateTime.utc(2026, 12, 28, 12));
      addTearDown(autoSync.dispose);
      await autoSync.runIfDue(foreground: true);
      final afterAuto = (await gw2.readAutoSync()).data!;
      expect(afterAuto.status.lastAttemptAt, isNull);
      expect(afterAuto.status.state, isNull);

      submitGate.complete(const EvaluationWriteOutcome(status: EvaluationWriteStatus.confirmed, message: 'ok'));
      expect((await writeFuture).data?.confirmed, isTrue);
      expect(gw2.evaluationBusy, isFalse);
    });

    test('R1-02/12/13：无绑定表单拒发、排队与在途切号/退出保护、cancelSyncRequests 不误伤评教与重登继承限流窗', () async {
      final dir = await Directory.systemTemp.createTemp('eval-account-r1-');
      addTearDown(() => dir.delete(recursive: true));
      final store = await AccountStore.open(directory: dir.path);
      final creds = _MemoryCredentials();
      var now = Duration.zero;
      final pacingWaits = <Duration>[];
      Completer<void>? pacingHold;
      Completer<http.Response>? postHold;
      var postHits = 0;
      var dataHits = 0;
      var expireOnSixthData = false;
      var syncRequestAborted = false;

      KingoClient makeClient() => KingoClient(
        school: _school,
        elapsed: () => now,
        waitForPacing: (d) async {
          pacingWaits.add(d);
          if (pacingHold != null) {
            final gate = pacingHold!;
            pacingHold = null;
            return gate.future;
          }
          now += d;
        },
        client: MockClient((req) async {
          if (req.url.path.contains('save.action')) {
            postHits++;
            if (postHold != null) {
              final gate = postHold!;
              postHold = null;
              return gate.future;
            }
            return http.Response('{"status":"200","message":"ok"}', 200);
          }
          if (req.url.path.contains('wspj_tjzbpj_wjdcb_pj.jsp')) {
            dataHits++;
            if (expireOnSixthData && dataHits == 6) {
              expireOnSixthData = false;
              return http.Response.bytes(
                utf8.encode("<html><script>alert('请重新登录');location.href='/cas/login';</script></html>"),
                200,
                headers: {'content-type': 'text/html; charset=utf-8'},
              );
            }
            return http.Response.bytes(
              utf8.encode('''
                <form id="ActionForm">
                  <input type="hidden" name="xn" value="2026">
                  <input type="hidden" name="xq" value="0">
                  <input type="hidden" name="pjlc" value="2026001">
                  <input type="hidden" id="zbSize" name="zbSize" value="1">
                  <input type="hidden" id="zbmb" name="zbmb" value="001">
                  <input type="hidden" id="wjSize" name="wjSize" value="0">
                  <input type="hidden" id="wjmb" name="wjmb" value="">
                  <table><tbody>
                    <tr><td>1. 教学态度</td></tr>
                    <tr><td id="pjxx0"><input type="text" id="sel_scorecj0" name="sel_scorecj0" pjfs="01" zbdm="0001" djdm=" " mf="5" value=""></td></tr>
                  </tbody></table>
                  <input type="button" id="butSave" value="提交">
                </form>
              '''),
              200,
              headers: {'content-type': 'text/html; charset=utf-8'},
            );
          }
          if (req.url.path.contains('logon.action') || req.url.path.contains('Logon.do') || req.url.path.contains('login')) {
            return http.Response('{"status":"200"}', 200);
          }
          if (req.url.path.contains('xnxq')) {
            syncRequestAborted = true;
          }
          return http.Response('{}', 200);
        }),
      );

      // 用真实 _FakeEvalAdapter 配合登录 + 真实 KingoAdapter 测试。
      final account = AccountGateway(
        store: store,
        credentials: creds,
        clientFactory: makeClient,
      );
      addTearDown(account.close);

      // 直接写入本机会话并恢复登录态（绕过青果 DES 登录 HTML 样板，聚焦真实 KingoClient 评教请求）。
      final identity = AccountIdentity(source: _school.origin, loginId: '20260001');
      final accDb = await store.openAccount(identity);
      await accDb.writeSession(const SavedSession(
        loginId: '20260001',
        displayName: '林同学',
        className: '',
        cookieJson: '{"cookies":{"JSESSIONID":"s1"},"pageSession":"","userCode":"u1"}',
        savedAt: '2026-12-28T00:00:00Z',
      ));
      await store.activate(identity, displayName: '林同学', binding: const AccountAdapterBinding(schoolId: 'synthetic.eval', adapterId: 'builtin.kingo', adapterVersion: '1'));
      await accDb.close();
      expect((await account.restoreSession()).ok, isTrue);

      // 1) R1-02：无代次/修订绑定的表单直接拒绝，零 POST。
      final unbound = _form(_course('U1'));
      final draft = buildEvaluationDraft(unbound, EvaluationPreset.full).draft!;
      final unboundRes = await account.submitEvaluation(unbound, draft, tempSave: false);
      expect(unboundRes.ok, isFalse);
      expect(postHits, 0);

      // 2) R1-12：cancelSyncRequests 不中断独立在途评教请求。
      final boundForm = (await account.fetchEvaluationForm(_round(), _course('B1'))).data!;
      final boundDraft = buildEvaluationDraft(boundForm, EvaluationPreset.full).draft!;
      final hold1 = Completer<http.Response>();
      postHold = hold1;
      final evalSubmit = account.submitEvaluation(boundForm, boundDraft, tempSave: true);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      account.cancelSyncRequests();
      hold1.complete(http.Response('{"status":"200","message":"ok"}', 200));
      final evalSubmitRes = await evalSubmit;
      expect(evalSubmitRes.ok, isTrue);
      expect(evalSubmitRes.data?.confirmed, isTrue);
      expect(syncRequestAborted, isFalse);

      // 3) R1-02：发送在途时触发 logout，结果必须保留 uncertain 且 gatewayCode == ACCOUNT_CHANGED（绝不误报明确未生效）。
      final hold2 = Completer<http.Response>();
      postHold = hold2;
      final inflightSubmit = account.submitEvaluation(boundForm, boundDraft, tempSave: false);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final logoutFuture = account.logout();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final inflightRes = await inflightSubmit;
      await logoutFuture;
      expect(inflightRes.ok, isTrue);
      expect(inflightRes.data?.status, EvaluationWriteStatus.uncertain);
      expect(inflightRes.data?.gatewayCode, GatewayCode.accountChanged);

      // 4) R1-02：限流排队中触发 logout，零 POST！
      final accDb2 = await store.openAccount(identity);
      await accDb2.writeSession(const SavedSession(
        loginId: '20260001',
        displayName: '林同学',
        className: '',
        cookieJson: '{"cookies":{"JSESSIONID":"s2"},"pageSession":"","userCode":"u1"}',
        savedAt: '2026-12-28T00:00:00Z',
      ));
      await store.activate(identity, displayName: '林同学', binding: const AccountAdapterBinding(schoolId: 'synthetic.eval', adapterId: 'builtin.kingo', adapterVersion: '1'));
      await accDb2.close();
      expect((await account.restoreSession()).ok, isTrue);
      now = Duration.zero;
      // 填满 6 次数据配额。
      late EvaluationForm latestForm;
      for (var i = 0; i < 6; i++) {
        latestForm = (await account.fetchEvaluationForm(_round(), _course('Q$i'))).data!;
        now += const Duration(milliseconds: 500);
      }
      final postsBeforeQueued = postHits;
      pacingHold = Completer<void>();
      final queuedWrite = account.submitEvaluation(latestForm, buildEvaluationDraft(latestForm, EvaluationPreset.full).draft!, tempSave: false);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await account.logout();
      final queuedRes = await queuedWrite;
      expect(queuedRes.ok, isFalse);
      expect(queuedRes.error?.code, GatewayCode.accountChanged);
      expect(postHits, postsBeforeQueued);

      // 5) R1-13：同源滑动窗口在 KingoAdapter 导出/导入后精确保留剩余冷却时间，第 7 次请求必须等待而非立刻发出。
      final cA = makeClient();
      final cB = makeClient();
      addTearDown(cA.dispose);
      addTearDown(cB.dispose);
      final aA = KingoAdapter(school: _school, client: cA);
      final aB = KingoAdapter(school: _school, client: cB);
      now = Duration.zero;
      pacingWaits.clear();
      for (var i = 0; i < 6; i++) {
        await aA.fetchEvaluationForm(_round(), _course('W$i'));
        now += const Duration(seconds: 1);
      }
      // 第 6 次刚结束（t=6s，首个槽在 t=0s），导出剩余槽给恢复后的新客户端 aB。
      aB.importDataSlotOffsets(aA.exportDataSlotOffsets());
      await aB.fetchEvaluationForm(_round(), _course('W6'));
      expect(pacingWaits, [const Duration(seconds: 4)]);
    });

    test('R1-02/10：读库阻塞窗口取消零发包、切号/同号重登零错投、暂存不重放与评语含登录词不清库会话', () async {
      // 1) 读库（_openSession）阻塞期间触发取消（模拟 _pause 同步取消 contextCancel）：恢复后零发包！
      final readGate = Completer<void>();
      final innerDb = await AppDatabase.openMemory();
      await innerDb.writeSession(const SavedSession(loginId: 'A', displayName: '林同学', className: '', cookieJson: '{"cookie":"v1"}', savedAt: '2026-12-28T00:00:00Z'));
      final delayedDb = _DelayedReadDatabase(innerDb, readGate);
      final fake = _FakeEvalAdapter();
      final gw = EduCampusGateway(database: delayedDb, adapter: fake);
      addTearDown(() async {
        fake.dispose();
        await innerDb.close();
      });

      final form = _form(_course('D1'));
      final draft = buildEvaluationDraft(form, EvaluationPreset.full).draft!;
      final cancelToken = EduCancelToken();
      final pendingWrite = gw.submitEvaluation(form, draft, tempSave: false, cancel: cancelToken);
      await Future<void>.delayed(Duration.zero);
      cancelToken.cancel();
      readGate.complete();
      final cancelledRes = await pendingWrite;
      expect(cancelledRes.ok, isTrue);
      expect(cancelledRes.data?.status, EvaluationWriteStatus.notRun);
      expect(fake.submitCalls, 0);

      // 2) AccountGateway 切号与同账号重登：旧表单均零发包，暂存遇会话失效绝不自动重放。
      final dir = await Directory.systemTemp.createTemp('eval-switch-r1-');
      addTearDown(() => dir.delete(recursive: true));
      final store = await AccountStore.open(directory: dir.path);
      final creds = _MemoryCredentials();
      final adapters = <_FakeEvalAdapter>[];
      final account = AccountGateway(
        store: store,
        credentials: creds,
        adapters: _FakeAdapters(() {
          final a = _FakeEvalAdapter();
          adapters.add(a);
          return a;
        }),
      );
      addTearDown(account.close);

      await account.loginRemembered('A', 'p1', remember: true, schoolId: _school.id);
      final formA = (await account.fetchEvaluationForm(_round(), _course('SW1'))).data!;
      final draftA = buildEvaluationDraft(formA, EvaluationPreset.full).draft!;
      // 暂存遇会话失效不自动重放。
      adapters.last.expireNextSubmit = true;
      final tempExpired = await account.submitEvaluation(formA, draftA, tempSave: true);
      expect(tempExpired.error?.code, GatewayCode.sessionExpired);
      expect(adapters.last.submitCalls, 1);

      // 同账号重新登录 -> generation 递增 -> 旧表单零发包。
      await account.loginRemembered('A', 'p1', remember: true, schoolId: _school.id);
      final afterRelogin = await account.submitEvaluation(formA, draftA, tempSave: false);
      expect(afterRelogin.error?.code, GatewayCode.accountChanged);
      expect(adapters.last.submitCalls, 0);

      // 切换到账号 B -> 账号 A 表单零发包。
      final formA2 = (await account.fetchEvaluationForm(_round(), _course('SW2'))).data!;
      await account.loginRemembered('B', 'p2', remember: false, schoolId: _school.id);
      final afterSwitch = await account.submitEvaluation(formA2, draftA, tempSave: false);
      expect(afterSwitch.error?.code, GatewayCode.accountChanged);
      expect(adapters.last.submitCalls, 0);

      // 3) R1-10：真实 KingoAdapter + EduCampusGateway 读取含「请重新登录」暂存评语的合法表，不清空本机会话。
      final db3 = await AppDatabase.openMemory();
      await db3.writeSession(const SavedSession(
        loginId: 'A',
        displayName: '林同学',
        className: '',
        cookieJson: '{"cookies":{"JSESSIONID":"keep-me"},"pageSession":"","userCode":"u1"}',
        savedAt: '2026-12-28T00:00:00Z',
      ));
      final kClient = KingoClient(
        school: _school,
        client: MockClient((_) async => http.Response.bytes(
          utf8.encode('''
            <form id="ActionForm">
              <input type="hidden" name="xn" value="2026">
              <input type="hidden" name="xq" value="0">
              <input type="hidden" name="pjlc" value="2026001">
              <input type="hidden" id="zbSize" name="zbSize" value="1">
              <input type="hidden" id="zbmb" name="zbmb" value="001">
              <input type="hidden" id="wjSize" name="wjSize" value="1">
              <input type="hidden" id="wjmb" name="wjmb" value="003">
              <table><tbody>
                <tr><td>1. 教学态度</td></tr>
                <tr><td id="pjxx0"><input type="text" id="sel_scorecj0" name="sel_scorecj0" pjfs="01" zbdm="0001" djdm=" " mf="5" value="5"></td></tr>
              </tbody></table>
              <table><tbody>
                <tr id="tr0"><td>1. 建议</td></tr>
                <tr><td id="td0" type="area"><textarea id="area0" name="area0" tmbh="0012" btflag="0" maxlength="200">请重新登录核对一下</textarea></td></tr>
              </tbody></table>
              <input type="button" id="butSave" value="提交">
            </form>
          '''),
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        )),
      );
      final kAdapter = KingoAdapter(school: _school, client: kClient);
      final gw3 = EduCampusGateway(database: db3, adapter: kAdapter);
      addTearDown(() async {
        kAdapter.dispose();
        await db3.close();
      });
      final echoRes = await gw3.fetchEvaluationForm(_round(), _course('ECHO_LOGIN'));
      expect(echoRes.ok, isTrue);
      expect(echoRes.data!.questions.first.initialText, '请重新登录核对一下');
      expect(await db3.readSession(), isNotNull);

      // 4) R1-02 同步取消传播 + R2-01 可解除监听（无微任务竞态，释放后父令牌不滞留引用）。
      final parent = EduCancelToken();
      final child = EduCancelToken();
      final linked = EduCancelToken.link(parent, child);
      expect(linked.isCancelled, isFalse);
      linked.dispose();
      parent.cancel();
      // 已 dispose 的 linked 不再被父令牌引用或触发。
      expect(linked.isCancelled, isFalse);

      final parent2 = EduCancelToken();
      final linked2 = EduCancelToken.link(parent2, null);
      parent2.cancel();
      // 同一调用栈同步立即可见，无微任务竞态。
      expect(linked2.isCancelled, isTrue);

      // 5) R1-12 反向竞争：AutoSync 先进入并等待本地读成绩，期间评教进入并在记账前结束 -> 零失败记录、不推进 lastAttemptAt。
      final readGradesGate = Completer<void>();
      final db4 = await AppDatabase.openMemory();
      final fake4 = _FakeEvalAdapter();
      await db4.writeSession(const SavedSession(loginId: 'A', displayName: '林同学', className: '', cookieJson: '{"cookie":"v1"}', savedAt: '2026-12-28T00:00:00Z'));
      await db4.saveTerms([_term], currentXn: '2026', currentXq: '0');
      await db4.saveAutoSyncSetting(const AutoSyncSetting(enabled: true, interval: Duration(hours: 6), contents: {SyncContent.grades}), now: '2026-12-28T00:00:00Z');
      final gw4 = _DelayedGradesGateway(readGradesGate, database: db4, adapter: fake4);
      addTearDown(() async {
        fake4.dispose();
        await db4.close();
      });
      final autoSync4 = AutoSync(gateway: gw4, clock: () => DateTime.utc(2026, 12, 28, 12));
      addTearDown(autoSync4.dispose);
      final autoFuture = autoSync4.runIfDue(foreground: true);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      // 在 AutoSync 等待本地读成绩时启动评教写入并挂起。
      final evalHold = Completer<EvaluationWriteOutcome>();
      fake4.submitGate = evalHold;
      final evalWrite = gw4.submitEvaluation(_form(_course('REV1')), buildEvaluationDraft(_form(_course('REV1')), EvaluationPreset.full).draft!, tempSave: false);
      await Future<void>.delayed(Duration.zero);
      // 放行本地读成绩，AutoSync 检查到 evaluationBusy 后立即让路；随即评教完成（早于 AutoSync 记账）。
      readGradesGate.complete();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      evalHold.complete(const EvaluationWriteOutcome(status: EvaluationWriteStatus.confirmed, message: 'ok'));
      await evalWrite;
      await autoFuture;
      final autoView4 = (await db4.readAutoSync()).status;
      expect(autoView4.lastAttemptAt, isNull);
      expect(autoView4.state, isNull);
      expect(await db4.syncRecords(), isEmpty);
    });

    test('R1-02/12/R2-01：同栈与锁竞争退出零发包、评教重登抗 cancelSyncRequests 与 WeakReference 回收验证', () async {
      // 1) R1-02 时序2：先放行读库，在同一调用栈立即取消父令牌 -> 合并令牌同步生效，零发包（无微任务竞态）。
      final sameStackGate = Completer<void>();
      final dbSameStack = await AppDatabase.openMemory();
      await dbSameStack.writeSession(const SavedSession(loginId: 'A', displayName: '林同学', className: '', cookieJson: '{"cookie":"v1"}', savedAt: '2026-12-28T00:00:00Z'));
      final fakeSameStack = _FakeEvalAdapter();
      final gwSameStack = EduCampusGateway(database: _DelayedReadDatabase(dbSameStack, sameStackGate), adapter: fakeSameStack);
      addTearDown(() async {
        fakeSameStack.dispose();
        await dbSameStack.close();
      });
      final parentSameStack = EduCancelToken();
      final linkedSameStack = EduCancelToken.link(parentSameStack, null);
      final formSame = _form(_course('SS1'));
      final draftSame = buildEvaluationDraft(formSame, EvaluationPreset.full).draft!;
      final pendingSame = gwSameStack.submitEvaluation(formSame, draftSame, tempSave: false, cancel: linkedSameStack);
      await Future<void>.delayed(Duration.zero);
      // 先放行读库、同调用栈立刻取消父令牌，不能靠微任务才看见取消。
      sameStackGate.complete();
      parentSameStack.cancel();
      final sameRes = await pendingSame;
      linkedSameStack.dispose();
      expect(sameRes.ok, isTrue);
      expect(sameRes.data?.status, EvaluationWriteStatus.notRun);
      expect(fakeSameStack.submitCalls, 0);

      // 2) R1-02 时序3：_transition 切换锁被占用时调用 logout()，仍须同步撤销评教派发资格并保证零 POST。
      final dirLock = await Directory.systemTemp.createTemp('eval-lock-r102-');
      addTearDown(() => dirLock.delete(recursive: true));
      final storeLock = await AccountStore.open(directory: dirLock.path);
      final credsLock = _MemoryCredentials();
      var simNowLock = Duration.zero;
      Completer<void>? lockPacingHold;
      var lockPostHits = 0;
      KingoClient makeLockClient() => KingoClient(
        school: _school,
        elapsed: () => simNowLock,
        waitForPacing: (d) async {
          if (lockPacingHold != null) {
            final g = lockPacingHold!;
            lockPacingHold = null;
            return g.future;
          }
          simNowLock += d;
        },
        client: MockClient((req) async {
          if (req.url.path.contains('save.action')) {
            lockPostHits++;
            return http.Response('{"status":"200","message":"ok"}', 200);
          }
          return http.Response.bytes(
            utf8.encode('''
              <form id="ActionForm">
                <input type="hidden" name="xn" value="2026">
                <input type="hidden" name="xq" value="0">
                <input type="hidden" name="pjlc" value="2026001">
                <input type="hidden" id="zbSize" name="zbSize" value="1">
                <input type="hidden" id="zbmb" name="zbmb" value="001">
                <input type="hidden" id="wjSize" name="wjSize" value="0">
                <input type="hidden" id="wjmb" name="wjmb" value="">
                <table><tbody>
                  <tr><td>1. 教学态度</td></tr>
                  <tr><td id="pjxx0"><input type="text" id="sel_scorecj0" name="sel_scorecj0" pjfs="01" zbdm="0001" djdm=" " mf="5" value=""></td></tr>
                </tbody></table>
                <input type="button" id="butSave" value="提交">
              </form>
            '''),
            200,
            headers: {'content-type': 'text/html; charset=utf-8'},
          );
        }),
      );
      final accLock = AccountGateway(store: storeLock, credentials: credsLock, clientFactory: makeLockClient);
      addTearDown(accLock.close);
      final idLock = AccountIdentity(source: _school.origin, loginId: '20260009');
      final dbLock = await storeLock.openAccount(idLock);
      await dbLock.writeSession(const SavedSession(
        loginId: '20260009',
        displayName: '林同学',
        className: '',
        cookieJson: '{"cookies":{"JSESSIONID":"s1"},"pageSession":"","userCode":"u1"}',
        savedAt: '2026-12-28T00:00:00Z',
      ));
      await storeLock.activate(idLock, displayName: '林同学', binding: const AccountAdapterBinding(schoolId: 'synthetic.eval', adapterId: 'builtin.kingo', adapterVersion: '1'));
      await dbLock.close();
      expect((await accLock.restoreSession()).ok, isTrue);
      // 填满 6 次配额让后续提交进入限流等待窗口。
      late EvaluationForm lockForm;
      for (var i = 0; i < 6; i++) {
        lockForm = (await accLock.fetchEvaluationForm(_round(), _course('LC$i'))).data!;
        simNowLock += const Duration(milliseconds: 200);
      }
      // 占用 _transition 锁（通过 forgetCredential 阻塞在 credentials.delete）。
      final deleteHold = Completer<void>();
      credsLock.deleteGate = deleteHold;
      final forgetFuture = accLock.forgetCredential();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      lockPacingHold = Completer<void>();
      final queuedWhileLocked = accLock.submitEvaluation(lockForm, buildEvaluationDraft(lockForm, EvaluationPreset.full).draft!, tempSave: false);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      // 此时 _transition 仍被占用，但 logout() 同步调用 pauseEvaluation() 立即撤销旧账号资格。
      final logoutWhileLocked = accLock.logout();
      final queuedLockedRes = await queuedWhileLocked;
      expect(lockPostHits, 0);
      expect(queuedLockedRes.ok, isFalse);
      expect(queuedLockedRes.error?.code, GatewayCode.accountChanged);
      deleteHold.complete();
      await forgetFuture;
      await logoutWhileLocked;

      // 3) R1-12：评教读取触发自动重登（_recover）期间，evaluationBusy 保持为真，且 cancelSyncRequests() 不得中断评教重登。
      final dirRec = await Directory.systemTemp.createTemp('eval-recover-r112-');
      addTearDown(() => dirRec.delete(recursive: true));
      final storeRec = await AccountStore.open(directory: dirRec.path);
      final credsRec = _MemoryCredentials();
      final loginStarted = Completer<void>();
      final loginHold = Completer<void>();
      final createdAdapters = <_FakeEvalAdapter>[];
      final accRec = AccountGateway(
        store: storeRec,
        credentials: credsRec,
        adapters: _FakeAdapters(() {
          final a = _FakeEvalAdapter();
          // 第 2 个 adapter 用于 _recover 期间的重登客户端，挂起在 loginHold。
          if (createdAdapters.length == 1) {
            a.loginStarted = loginStarted;
            a.loginGate = loginHold;
          }
          createdAdapters.add(a);
          return a;
        }),
      );
      addTearDown(accRec.close);
      expect((await accRec.loginRemembered('A', 'p1', remember: true, schoolId: _school.id)).ok, isTrue);
      createdAdapters.first.expireNextRead = true;
      final evalRecoverRead = accRec.listEvaluationRounds();
      await loginStarted.future;
      expect(createdAdapters.length, 2);
      expect(accRec.evaluationBusy, isTrue);
      // 后台同步被系统叫停触发 cancelSyncRequests：不得误伤正在进行的评教会话恢复！
      final cancelsBefore = createdAdapters.last.cancelCalls;
      accRec.cancelSyncRequests();
      expect(createdAdapters.last.cancelCalls, cancelsBefore);
      loginHold.complete();
      final recoveredRounds = await evalRecoverRead;
      expect(recoveredRounds.ok, isTrue);
      expect(recoveredRounds.data, hasLength(1));
      expect(accRec.evaluationBusy, isFalse);

      // 4) R2-01：15 门完整批次 + 拒收/未知/取消/复跑后不登出账号，WeakReference 观测请求与响应字节可被 GC 回收。
      final dirGc = await Directory.systemTemp.createTemp('eval-gc-r201-');
      addTearDown(() => dirGc.delete(recursive: true));
      final storeGc = await AccountStore.open(directory: dirGc.path);
      var simNowGc = Duration.zero;
      final weakResponses = <WeakReference<Uint8List>>[];
      final weakTokens = <WeakReference<EduCancelToken>>[];
      var saveCounter = 0;

      KingoClient makeGcClient() => KingoClient(
        school: _school,
        elapsed: () => simNowGc,
        waitForPacing: (d) async => simNowGc += d,
        client: MockClient((req) async {
          if (req.url.path.contains('wspj_tjzbpj_wjdcb_pj.jsp')) {
            final bytes = Uint8List.fromList(utf8.encode('''
              <form id="ActionForm">
                <input type="hidden" name="xn" value="2026">
                <input type="hidden" name="xq" value="0">
                <input type="hidden" name="pjlc" value="2026001">
                <input type="hidden" id="zbSize" name="zbSize" value="1">
                <input type="hidden" id="zbmb" name="zbmb" value="001">
                <input type="hidden" id="wjSize" name="wjSize" value="0">
                <input type="hidden" id="wjmb" name="wjmb" value="">
                <table><tbody>
                  <tr><td>1. 教学态度</td></tr>
                  <tr><td id="pjxx0"><input type="text" id="sel_scorecj0" name="sel_scorecj0" pjfs="01" zbdm="0001" djdm=" " mf="5" value=""></td></tr>
                </tbody></table>
                <input type="button" id="butSave" value="提交">
              </form>
            '''));
            weakResponses.add(WeakReference(bytes));
            return http.Response.bytes(bytes, 200, headers: {'content-type': 'text/html; charset=utf-8'});
          }
          saveCounter++;
          final payload = saveCounter == 13
              ? '{"status":"400","message":"参数异常"}'
              : saveCounter == 14
                  ? '{}'
                  : '{"status":"200","message":"ok"}';
          final bytes = Uint8List.fromList(utf8.encode(payload));
          weakResponses.add(WeakReference(bytes));
          return http.Response.bytes(bytes, 200, headers: {'content-type': 'application/json; charset=utf-8'});
        }),
      );

      final accGc = AccountGateway(store: storeGc, clientFactory: makeGcClient);
      addTearDown(accGc.close);
      final idGc = AccountIdentity(source: _school.origin, loginId: '20260015');
      final dbGc = await storeGc.openAccount(idGc);
      await dbGc.writeSession(const SavedSession(
        loginId: '20260015',
        displayName: '林同学',
        className: '',
        cookieJson: '{"cookies":{"JSESSIONID":"gc1"},"pageSession":"","userCode":"u1"}',
        savedAt: '2026-12-28T00:00:00Z',
      ));
      await storeGc.activate(idGc, displayName: '林同学', binding: const AccountAdapterBinding(schoolId: 'synthetic.eval', adapterId: 'builtin.kingo', adapterVersion: '1'));
      await dbGc.close();
      expect((await accGc.restoreSession()).ok, isTrue);

      Future<void> runTransientWork() async {
        // 15 门批次（覆盖 confirmed、rejected、uncertain）+ 重复进入 + 预取消令牌。
        final runner1 = CampusEvaluationRunner(accGc);
        final out1 = await runner1.run(
          round: _round(),
          courses: [for (var i = 0; i < 15; i++) _course('GC$i')],
          preset: EvaluationPreset.full,
        );
        expect(out1.confirmedCount, 13);
        expect(out1.rejectedCount, 1);
        expect(out1.uncertainCount, 1);

        for (var i = 0; i < 4; i++) {
          final tok = EduCancelToken();
          weakTokens.add(WeakReference(tok));
          if (i == 3) tok.cancel();
          await accGc.fetchEvaluationForm(_round(), _course('RE$i'), cancel: tok);
        }
      }

      await runTransientWork();
      expect(weakResponses.length, greaterThanOrEqualTo(30));
      expect(weakTokens.length, 4);

      // 不登出当前账号，施加内存分配压力触发 GC；若长生命周期 contextCancel 未滞留监听，响应字节与单次令牌均归零。
      for (var round = 0; round < 30; round++) {
        final aliveResp = weakResponses.where((w) => w.target != null).length;
        final aliveTok = weakTokens.where((w) => w.target != null).length;
        if (aliveResp == 0 && aliveTok == 0) break;
        final pressure = List<Uint8List>.generate(1024, (_) => Uint8List(8192));
        expect(pressure.length, 1024);
        await Future<void>.delayed(Duration.zero);
      }
      expect(weakResponses.where((w) => w.target != null).length, 0);
      expect(weakTokens.where((w) => w.target != null).length, 0);

      // 5) R1-02 重叠退出回滚：logout #1 阻塞于删凭据并抛错回滚，同时 logout #2 已排队暂停 -> 旧账号仍维持暂停，暂存/提交均零 POST。
      final dirOverlap = await Directory.systemTemp.createTemp('eval-overlap-r102-');
      addTearDown(() => dirOverlap.delete(recursive: true));
      final storeOverlap = await AccountStore.open(directory: dirOverlap.path);
      final credsOverlap = _MemoryCredentials();
      final overlapAdapters = <_FakeEvalAdapter>[];
      final accOverlap = AccountGateway(
        store: storeOverlap,
        credentials: credsOverlap,
        adapters: _FakeAdapters(() {
          final a = _FakeEvalAdapter();
          overlapAdapters.add(a);
          return a;
        }),
      );
      addTearDown(accOverlap.close);
      expect((await accOverlap.loginRemembered('A', 'p1', remember: true, schoolId: _school.id)).ok, isTrue);
      final formOverlap = (await accOverlap.fetchEvaluationForm(_round(), _course('OV1'))).data!;
      final draftOverlap = buildEvaluationDraft(formOverlap, EvaluationPreset.full).draft!;
      final delGate1 = Completer<void>();
      credsOverlap.deleteGate = delGate1;
      credsOverlap.failNextDelete = true;
      final logout1 = accOverlap.logout();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      // 排队 forgetCredential 继续占锁，再发 logout #2 拿到独立暂停令牌。
      final delGate2 = Completer<void>();
      final forgetQueued = accOverlap.forgetCredential();
      final logout2 = accOverlap.logout();
      // 放行 logout #1 让其抛错回滚；随后 forgetCredential 占锁阻塞在 delGate2。
      credsOverlap.deleteGate = delGate2;
      delGate1.complete();
      await expectLater(logout1, throwsStateError);
      // 此时 logout #2 仍在等待切换锁，旧账号绝不能被 logout #1 的回滚重新开放！
      final tempWhilePaused = await accOverlap.submitEvaluation(formOverlap, draftOverlap, tempSave: true);
      final submitWhilePaused = await accOverlap.submitEvaluation(formOverlap, draftOverlap, tempSave: false);
      expect(tempWhilePaused.error?.code, GatewayCode.accountChanged);
      expect(submitWhilePaused.error?.code, GatewayCode.accountChanged);
      expect(overlapAdapters.first.submitCalls, 0);
      delGate2.complete();
      await forgetQueued;
      await logout2;

      // 6) R1-12 共享重登隔离：后台 syncTerms 先触发 _recover，评教共享同一重登，随后系统叫停 cancelSyncRequests ->
      // 共享重登完成后，被叫停的 syncTerms 不得重放，评教读正常成功。
      final dirShare = await Directory.systemTemp.createTemp('eval-share-r112-');
      addTearDown(() => dirShare.delete(recursive: true));
      final storeShare = await AccountStore.open(directory: dirShare.path);
      final credsShare = _MemoryCredentials();
      final shareLoginStarted = Completer<void>();
      final shareLoginHold = Completer<void>();
      final shareAdapters = <_FakeEvalAdapter>[];
      final accShare = AccountGateway(
        store: storeShare,
        credentials: credsShare,
        adapters: _FakeAdapters(() {
          final a = _FakeEvalAdapter();
          if (shareAdapters.length == 1) {
            a.loginStarted = shareLoginStarted;
            a.loginGate = shareLoginHold;
          }
          shareAdapters.add(a);
          return a;
        }),
      );
      addTearDown(accShare.close);
      expect((await accShare.loginRemembered('A', 'p1', remember: true, schoolId: _school.id)).ok, isTrue);
      shareAdapters.first.expireNextTerms = true;
      final syncTermsFuture = accShare.syncTerms();
      await shareLoginStarted.future;
      final evalSharedFuture = accShare.listEvaluationRounds();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      // 后台同步被叫停：递增 _syncCancelEpoch 且不取消共享重登。
      accShare.cancelSyncRequests();
      shareLoginHold.complete();
      final syncTermsRes = await syncTermsFuture;
      final evalSharedRes = await evalSharedFuture;
      expect(syncTermsRes.ok, isFalse);
      expect(syncTermsRes.error?.code, GatewayCode.networkFailed);
      // 新 adapter 上 syncTerms 零重放！
      expect(shareAdapters.last.termsCalls, 0);
      expect(evalSharedRes.ok, isTrue);
      expect(evalSharedRes.data, hasLength(1));

      // 7) R1-02 回归验证：切换登录乙时写入新会话与回滚旧会话连续失败（只读 SQLite 库），finally 仍须归还 activatePauseToken，旧账号甲恢复可用。
      final dirDbl = await Directory.systemTemp.createTemp('eval-dblfail-r102-');
      final readonlyFiles = <File>[];
      addTearDown(() async {
        for (final f in readonlyFiles) {
          if (f.existsSync()) await Process.run('chmod', ['0644', f.path]);
        }
        if (dirDbl.existsSync()) await dirDbl.delete(recursive: true);
      });
      final storeDbl = await AccountStore.open(directory: dirDbl.path);
      final accDbl = AccountGateway(
        store: storeDbl,
        credentials: _MemoryCredentials(),
        adapters: _FakeAdapters(_FakeEvalAdapter.new),
      );
      addTearDown(accDbl.close);
      expect((await accDbl.loginRemembered('B', 'p2', remember: false, schoolId: _school.id)).ok, isTrue);
      final bKey = storeDbl.keyOf(AccountIdentity(source: _school.origin, loginId: 'B'));
      expect((await accDbl.loginRemembered('A', 'p1', remember: false, schoolId: _school.id)).ok, isTrue);
      // 把已关闭的账号乙库文件设为只读，使 _activateLogin 的 persistSession 与 catch 内回滚写会话连续抛错。
      for (final entity in dirDbl.listSync(recursive: true)) {
        if (entity is File && entity.path.contains(bKey)) {
          readonlyFiles.add(entity);
          await Process.run('chmod', ['0444', entity.path]);
        }
      }
      expect(readonlyFiles, isNotEmpty);
      final failedSwitch = await accDbl.loginRemembered('B', 'p2', remember: false, schoolId: _school.id);
      expect(failedSwitch.ok, isFalse);
      // 连续补偿失败后，原活动账号甲不得因令牌泄漏而被永久冻结。
      expect((await accDbl.listTerms()).ok, isTrue);
      expect((await accDbl.listEvaluationRounds()).ok, isTrue);
    });
  });
}

class _DelayedReadDatabase implements AppDatabase {
  _DelayedReadDatabase(this._inner, this._gate);
  final AppDatabase _inner;
  final Completer<void> _gate;

  @override
  Future<SavedSession?> readSession() async {
    await _gate.future;
    return _inner.readSession();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => _inner.noSuchMethod(invocation);
}

class _DelayedGradesGateway extends EduCampusGateway {
  _DelayedGradesGateway(this._gate, {required super.database, required super.adapter});
  final Completer<void> _gate;

  @override
  Future<GatewayResult<GradesView>> readGrades(TermRef term) async {
    await _gate.future;
    return super.readGrades(term);
  }
}
