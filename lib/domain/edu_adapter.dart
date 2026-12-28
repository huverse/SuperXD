import 'package:superxd/domain/campus_gateway.dart';
import 'package:superxd/domain/evaluation.dart';
import 'package:superxd/domain/schedule_store.dart';
import 'package:superxd/domain/school_profile.dart';

// 协议能力；宿主先核对能力，不能让未支持的方法退化为空数据。
enum EduCapability { password, captcha, profile, terms, schedule, bells, grades }

// 前九项对应公开脚本契约；其余是内置适配保留现有行为所需的宿主分类。
enum EduFailure { invalidCredentials, accountLocked, captchaRequired, captchaWrong, sessionExpired, rateLimited, pageChanged, notAvailable, unsupported, unavailable, failed, passwordWrongCount, smsRequired, accountState, loginFailed, upstreamHttp, networkTimeout, networkFailed, consentRequired, passwordChangeRequired, passwordPolicyInvalid }

class EduAdapterException implements Exception {
  const EduAdapterException(this.failure, this.message, {this.cause});
  final EduFailure failure;
  final String message;
  final Object? cause;
}

// id 是协议的不透明标识；storage 仅是本机库定位，旧青果的 xn/xq 不改写。
class EduTerm {
  const EduTerm({required this.id, required this.name, required this.storage});
  final String id;
  final String name;
  final TermRef storage;
}

class EduTerms {
  const EduTerms({required this.terms, this.current});
  final List<EduTerm> terms;
  final EduTerm? current;
}

class EduProfile {
  const EduProfile({required this.loginId, this.current});
  final String loginId;
  final EduTerm? current;
}

class EduLogin {
  const EduLogin({this.loginId, this.captcha, this.passwordChange, this.terms = const [], this.current});
  final String? loginId;
  final CaptchaView? captcha;
  final PasswordChangeView? passwordChange;
  final List<EduTerm> terms;
  final EduTerm? current;
}

class EduSchedule {
  const EduSchedule({required this.courses, required this.empty, this.termLabel = '', this.loginId = '', this.name = '', this.className = ''});
  final List<CourseRecord> courses;
  final bool empty;
  final String termLabel;
  final String loginId;
  final String name;
  final String className;
}

class EduGradePage {
  const EduGradePage({required this.courses, required this.empty, this.loginId = '', this.termLabel = '', this.termId, this.name = '', this.className = '', this.summaries = const []});
  final List<GradeCourse> courses;
  final bool empty;
  final String loginId;
  final String termLabel;
  // 脚本适配传抬头中的 id（无字段时为空串）；原生适配仍按其教务学期名称核对。
  final String? termId;
  final String name;
  final String className;
  final List<GradeSummary> summaries;
}

class EduGrades {
  const EduGrades({required this.effective, this.original});
  final EduGradePage effective;
  final EduGradePage? original;
}

class EduBells {
  const EduBells({required this.periods, required this.empty, this.message = '', this.termLabel = ''});
  final List<BellPeriod> periods;
  final bool empty;
  final String message;
  final String termLabel;
}

// 会话快照是适配拥有的 JSON 字符串，宿主只保存、取回，不解析字段。
abstract interface class EduAdapter {
  SchoolProfile get school;
  String get version;
  Set<EduCapability> get capabilities;
  bool get canRefreshCaptcha;
  String exportSession();
  void restoreSession(String snapshot);
  void clearSession();
  void cancelRequests();
  void dispose();
  EduTerm term(TermRef stored);
  bool matchesGradeTerm(String label, EduTerm requested);
  Future<EduLogin> login(String account, String password, {String captcha = ''});
  Future<CaptchaView> refreshCaptcha();
  Future<EduProfile> fetchProfile();
  Future<EduTerms> listTerms();
  Future<EduSchedule> fetchSchedule(EduTerm term);
  Future<EduGrades> fetchGrades(EduTerm term);
  Future<EduBells> fetchBells(EduTerm term);
}

void requireEduCapability(EduAdapter adapter, EduCapability capability) {
  if (!adapter.capabilities.contains(capability)) throw const EduAdapterException(EduFailure.unsupported, '此教务适配不支持这项功能');
}

// 仅供支持教务改密的适配实现，不扩展公开脚本契约。
abstract interface class EduPasswordAdapter {
  PasswordPolicy get defaultPasswordPolicy;
  Future<EduLogin> submitForcedPasswordChange(String newPassword);
  Future<PasswordChangeView?> startPasswordChange({required String account, required String oldPassword, required String newPassword});
  Future<PasswordChangeView?> submitPasswordChangeCaptcha(String code);
  Future<CaptchaView> refreshPasswordChangeCaptcha();
  void cancelPasswordChange();
}

// 仅供支持教学评价（青果 S902）的适配实现，不修改 EduCapability，不扩展外部脚本契约 v1。
abstract interface class EduEvaluationAdapter {
  bool get supportsEvaluation;
  Future<List<EvaluationRound>> listEvaluationRounds({EduCancelToken? cancel});
  Future<List<EvaluationCourse>> listEvaluationCourses(EvaluationRound round, {EduCancelToken? cancel});
  Future<EvaluationForm> fetchEvaluationForm(EvaluationRound round, EvaluationCourse course, {EduCancelToken? cancel});
  Future<EvaluationWriteOutcome> submitEvaluation(EvaluationForm form, EvaluationDraft draft, {bool tempSave = false, EduCancelToken? cancel});
}
