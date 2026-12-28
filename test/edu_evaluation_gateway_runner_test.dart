import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:superxd/application/campus_evaluation.dart';
import 'package:superxd/domain/campus_gateway.dart' show CaptchaView;
import 'package:superxd/domain/edu_adapter.dart';
import 'package:superxd/domain/evaluation.dart';
import 'package:superxd/domain/gateway_code.dart';
import 'package:superxd/domain/schedule_store.dart';
import 'package:superxd/domain/school_profile.dart';
import 'package:superxd/edu/edu_adapters.dart';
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
  int roundCalls = 0;
  int submitCalls = 0;
  bool expireNextRead = false;
  bool expireNextSubmit = false;
  String session = '{"cookie":"v1"}';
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
  void cancelRequests() {}
  @override
  void dispose() {}

  @override
  Future<EduLogin> login(String account, String password, {String captcha = ''}) async {
    loginCalls++;
    session = '{"cookie":"recovered-$loginCalls"}';
    return EduLogin(loginId: account, terms: [term(_term)], current: term(_term));
  }

  @override
  Future<CaptchaView> refreshCaptcha() => throw const EduAdapterException(EduFailure.unsupported, 'unsupported');
  @override
  Future<EduProfile> fetchProfile() async => EduProfile(loginId: 'A', current: term(_term));
  @override
  Future<EduTerms> listTerms() async => EduTerms(terms: [term(_term)], current: term(_term));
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
  @override
  Future<RememberedCredential?> read(String key) async => _items[key];
  @override
  Future<void> write(String key, RememberedCredential credential) async => _items[key] = credential;
  @override
  Future<void> delete(String key) async => _items.remove(key);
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
          'C2' => const EvaluationWriteOutcome(status: EvaluationWriteStatus.rejected, message: '校验失败'),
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
  });
}
