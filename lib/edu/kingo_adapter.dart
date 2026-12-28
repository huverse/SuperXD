import 'dart:convert';

import 'package:superxd/domain/campus_gateway.dart';
import 'package:superxd/domain/edu_adapter.dart';
import 'package:superxd/domain/evaluation.dart';
import 'package:superxd/domain/gateway_code.dart';
import 'package:superxd/domain/schedule_store.dart';
import 'package:superxd/domain/school_profile.dart';
import 'package:superxd/edu/builtin_schools.dart';
import 'package:superxd/edu/kingo_client.dart';
import 'package:superxd/edu/login_rules.dart';
import 'package:superxd/edu/parse_grades.dart';

// 青果协议的语义边界；原客户端里的网络顺序和解析 isolate 保持不变。
class KingoAdapter implements EduAdapter, EduPasswordAdapter, EduEvaluationAdapter {
  KingoAdapter({SchoolProfile school = builtinKingoSchool, KingoClient? client})
      : client = client ?? KingoClient(school: school), school = client == null ? school : school.withOrigin(client.base);
  final KingoClient client;
  @override
  final SchoolProfile school;
  @override
  String get version => '1';
  @override
  Set<EduCapability> get capabilities => EduCapability.values.toSet();
  String _userCode = '';
  @override
  bool get canRefreshCaptcha => client.canRefreshCaptcha;
  @override
  String exportSession() => jsonEncode({'cookies': client.jar, 'pageSession': client.pageSession, 'userCode': _userCode});
  @override
  void restoreSession(String snapshot) {
    final decoded = jsonDecode(snapshot);
    if (decoded is! Map) return;
    final map = decoded.cast<String, Object?>();
    final cookies = map['cookies'];
    client.jar..clear()..addAll(cookies is Map ? cookies.map((key, value) => MapEntry('$key', '$value')) : const {});
    client.pageSession = map['pageSession'] as String? ?? '';
    _userCode = map['userCode'] as String? ?? '';
  }
  @override
  void clearSession() { client.clearSession(); _userCode = ''; }
  @override
  void cancelRequests() => client.cancelRequests();
  void cancelSyncRequests() => client.cancelSyncRequests();
  List<Duration> exportDataSlotOffsets() => client.exportRemainingDataSlots();
  void importDataSlotOffsets(List<Duration> offsets) => client.importRemainingDataSlots(offsets);
  @override
  void dispose() => client.dispose();
  @override
  EduTerm term(TermRef stored) => EduTerm(id: stored.key, name: stored.label, storage: stored);
  EduTerm _term(String xn, String xq, [String? label]) => term(TermRef(xn: xn, xq: xq, label: label ?? '$xn-${int.parse(xn) + 1}学年第${xq == '0' ? '一' : '二'}学期'));
  @override
  bool matchesGradeTerm(String label, EduTerm requested) {
    final stored = requested.storage;
    final normalized = label.replaceAll(RegExp(r'\s+'), '').replaceAll('–', '-');
    final semester = stored.xq == '0' ? r'(?:第一|第1|一|1)' : r'(?:第二|第2|二|2)';
    return RegExp('^${stored.xn}-${int.parse(stored.xn) + 1}学年$semester学期\$').hasMatch(normalized);
  }
  @override
  Future<EduLogin> login(String account, String password, {String captcha = ''}) =>
      _call(() async => _loginResult(await client.login(account, password, captcha: captcha)));

  EduLogin _loginResult(KingoLoginResult result) {
    if (result.passwordChange != null) return EduLogin(passwordChange: result.passwordChange);
    if (result.needsCaptcha && result.captcha != null) return EduLogin(captcha: _captcha(result.captcha!));
    if (!result.ok) throw _failure(result.failure ?? const LoginFailure(code: GatewayCode.loginFailed, message: '登录失败'));
    if ((result.loginId?.trim() ?? '').isEmpty || result.userCode.trim().isEmpty) throw const EduAdapterException(EduFailure.pageChanged, '教务未返回有效账号身份，未切换账号');
    _userCode = result.userCode;
    final terms = result.terms.map((value) => _term(value.xn, value.xq, value.label)).toList();
    final current = result.currentXn.isEmpty ? null : _term(result.currentXn, result.currentXq, '');
    if (terms.isEmpty && current != null) terms.add(current);
    return EduLogin(loginId: result.loginId, terms: terms, current: current);
  }

  @override
  PasswordPolicy get defaultPasswordPolicy => client.casLoginUrl == null ? PasswordPolicy.kingoDefault : PasswordPolicy.casDefault;
  @override
  Future<EduLogin> submitForcedPasswordChange(String newPassword) =>
      _call(() async => _loginResult(await client.completeForcedPasswordChange(newPassword)));
  @override
  Future<PasswordChangeView?> startPasswordChange({required String account, required String oldPassword, required String newPassword}) =>
      _call(() => client.changePassword(account: account, oldPassword: oldPassword, newPassword: newPassword));
  @override
  Future<PasswordChangeView?> submitPasswordChangeCaptcha(String code) => _call(() => client.submitPasswordChangeCaptcha(code));
  @override
  Future<CaptchaView> refreshPasswordChangeCaptcha() => _call(client.refreshPasswordChangeCaptcha);
  @override
  void cancelPasswordChange() => client.cancelPasswordChange();
  @override
  bool get supportsEvaluation => school.options['supportsEvaluation'] == true;
  @override
  Future<List<EvaluationRound>> listEvaluationRounds({EduCancelToken? cancel}) =>
      _call(() => client.fetchEvaluationRounds(cancel: cancel));
  @override
  Future<List<EvaluationCourse>> listEvaluationCourses(EvaluationRound round, {EduCancelToken? cancel}) =>
      _call(() => client.fetchEvaluationCourses(round, cancel: cancel));
  @override
  Future<EvaluationForm> fetchEvaluationForm(EvaluationRound round, EvaluationCourse course, {EduCancelToken? cancel}) =>
      _call(() => client.fetchEvaluationForm(round, course, cancel: cancel));
  @override
  Future<EvaluationWriteOutcome> submitEvaluation(EvaluationForm form, EvaluationDraft draft, {bool tempSave = false, EduCancelToken? cancel}) =>
      _call(() => client.submitEvaluation(form, draft, tempSave: tempSave, cancel: cancel));
  @override
  Future<CaptchaView> refreshCaptcha() => _call(() async => _captcha(await client.fetchCaptcha()));
  CaptchaView _captcha(CaptchaViewData value) => CaptchaView(prompt: value.prompt, hint: value.hint, contentType: value.contentType, imageBase64: value.imageBase64);
  @override
  Future<EduProfile> fetchProfile() => _call(() async {
    final profile = await client.fetchProfile();
    _userCode = profile.userCode;
    return EduProfile(loginId: profile.loginId, current: profile.xn.isEmpty ? null : _term(profile.xn, profile.xq));
  });
  @override
  Future<EduTerms> listTerms() => _call(() async {
    final listed = await client.listTerms();
    return EduTerms(terms: listed.terms.map((value) => _term(value.xn, value.xq, value.label)).toList(), current: listed.published == null ? null : _term(listed.published!.xn, listed.published!.xq));
  });
  @override
  Future<EduSchedule> fetchSchedule(EduTerm term) => _call(() async {
    if (_userCode.isEmpty) throw const EduAdapterException(EduFailure.sessionExpired, '教务登录已失效，需要重新登录');
    final value = await client.fetchSchedule(xn: term.storage.xn, xq: term.storage.xq, userCode: _userCode);
    // 解析器只在明确无课时返回空列表；未识别页面已经抛错。
    return EduSchedule(courses: value.courses, empty: value.courses.isEmpty, termLabel: value.termLabel, loginId: value.loginId, name: value.name, className: value.className);
  });
  @override
  Future<EduGrades> fetchGrades(EduTerm term) => _call(() async {
    final form = await client.fetchGradeForm();
    final pages = await client.fetchGrades(xn: term.storage.xn, xq: term.storage.xq, rxnj: form.rxnj, nj: form.nj);
    return EduGrades(effective: _grades(pages.effective), original: _grades(pages.original));
  });
  EduGradePage _grades(ParsedGrades value) => EduGradePage(
    courses: value.courses.map((course) => GradeCourse(courseCode: course.courseCode, courseName: course.courseName, credit: course.credit, attributes: course.attributes, score: course.score, earnedCredit: course.earnedCredit, gradePoint: course.gradePoint, usualScore: course.usualScore, midtermScore: course.midtermScore, finalScore: course.finalScore, skillScore: course.skillScore, totalScore: course.totalScore)).toList(),
    empty: value.courses.isEmpty, loginId: value.loginId, name: value.name, className: value.className, termLabel: value.termLabel,
    summaries: value.summary.map((row) => GradeSummary(category: row.category, earnedCredit: row.earnedCredit, gpa: row.gpa, averageScore: row.averageScore, weightedAverage: row.weightedAverage)).toList(),
  );
  @override
  Future<EduBells> fetchBells(EduTerm term) => _call(() async {
    final value = await client.fetchBells(xn: term.storage.xn, xq: term.storage.xq);
    return EduBells(empty: value.empty, message: value.message, termLabel: value.termLabel, periods: value.periods.map((period) => BellPeriod(period: period.period, dayPart: period.dayPart, dayPartCode: period.dayPartCode, start: period.start, end: period.end)).toList());
  });
  Future<T> _call<T>(Future<T> Function() action) async {
    try { return await action(); } on KingoCallException catch (error) { throw _failure(error.failure, cause: error); }
  }
  EduAdapterException _failure(LoginFailure failure, {Object? cause}) => EduAdapterException(switch (failure.code) {
    GatewayCode.passwordPolicyInvalid => EduFailure.passwordPolicyInvalid,
    GatewayCode.passwordChangeRequired => EduFailure.passwordChangeRequired,
    GatewayCode.operationFailed => EduFailure.failed,
    GatewayCode.passwordWrong => EduFailure.invalidCredentials,
    GatewayCode.passwordWrongCount => EduFailure.passwordWrongCount,
    GatewayCode.accountLocked => EduFailure.accountLocked,
    GatewayCode.captchaRequired => EduFailure.captchaRequired,
    GatewayCode.smsRequired => EduFailure.smsRequired,
    GatewayCode.accountState => EduFailure.accountState,
    GatewayCode.sessionExpired => EduFailure.sessionExpired,
    GatewayCode.rateLimited => EduFailure.rateLimited,
    GatewayCode.upstreamFormat => EduFailure.pageChanged,
    GatewayCode.upstreamHttp => EduFailure.upstreamHttp,
    GatewayCode.networkTimeout => EduFailure.networkTimeout,
    GatewayCode.networkFailed => EduFailure.networkFailed,
    GatewayCode.serverUnavailable => EduFailure.notAvailable,
    _ => EduFailure.loginFailed,
  }, failure.message, cause: cause);
}
