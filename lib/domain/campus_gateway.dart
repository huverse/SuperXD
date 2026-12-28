import 'package:superxd/domain/auto_sync.dart';
import 'package:superxd/domain/evaluation.dart';
import 'package:superxd/domain/gateway_code.dart';
import 'package:superxd/domain/schedule_store.dart';
import 'package:superxd/domain/sync_record.dart';

class GatewayError {
  const GatewayError({required this.code, required this.message, this.detail});
  final String code;
  final String message;
  final String? detail;
}

class GatewayResult<T> {
  const GatewayResult({
    required this.ok,
    required this.source,
    required this.fetchedAt,
    this.error,
    this.needsInput,
    this.data,
  });

  final int schemaVersion = 1;
  final bool ok;
  final GatewayError? error;
  final String? needsInput;
  final String source;
  final String fetchedAt;
  final T? data;
}

class SessionView {
  const SessionView({required this.loginId, required this.name, required this.className});
  final String loginId;
  final String name;
  final String className;
}

class CaptchaView {
  const CaptchaView({
    required this.prompt,
    required this.hint,
    required this.contentType,
    required this.imageBase64,
  });
  final String prompt;
  final String hint;
  final String contentType;
  final String imageBase64;
}

class PasswordPolicy {
  const PasswordPolicy({
    this.minLength = 6, this.maxLength = 20, this.minDigits = 0,
    this.minLetters = 0, this.minSpecialChars = 0, this.forbidSameAsOld = true,
    this.forbidSpaces = true, this.asciiSafeOnly = false,
  });
  static const casDefault = PasswordPolicy(minLength: 8, minDigits: 2, minLetters: 1, asciiSafeOnly: true);
  static const kingoDefault = PasswordPolicy();
  final int minLength, maxLength, minDigits, minLetters, minSpecialChars;
  final bool forbidSameAsOld, forbidSpaces, asciiSafeOnly;
  static final _safe = RegExp(r'''^[.~!@#$%^+*&\\/?|:{}()';="<>a-zA-Z0-9]+$''');

  String get summary => [
    '$minLength 至 $maxLength 位',
    if (minDigits > 0) '至少 $minDigits 个数字',
    if (minLetters > 0) '至少 $minLetters 个字母',
    if (minSpecialChars > 0) '至少 $minSpecialChars 个特殊字符',
    if (forbidSpaces) '不能含空格',
    if (forbidSameAsOld) '不能与原密码相同',
  ].join('，');

  String? validate(String newPassword, {String? oldPassword, String? username}) {
    if (newPassword.length < minLength || newPassword.length > maxLength) return '新密码应为 $minLength 至 $maxLength 位';
    if (forbidSameAsOld && newPassword == oldPassword) return '新密码不能与原密码相同';
    if (forbidSpaces && RegExp(r'\s').hasMatch(newPassword)) return '新密码不能包含空格';
    if (asciiSafeOnly && !_safe.hasMatch(newPassword)) return '新密码含有不支持的字符';
    final digits = RegExp('[0-9]').allMatches(newPassword).length;
    final letters = RegExp('[a-zA-Z]').allMatches(newPassword).length;
    if (digits < minDigits) return '新密码至少需要 $minDigits 个数字';
    if (letters < minLetters) return '新密码至少需要 $minLetters 个字母';
    if (newPassword.length - digits - letters < minSpecialChars) return '新密码至少需要 $minSpecialChars 个特殊字符';
    return null;
  }
}

class PasswordChangeView {
  const PasswordChangeView({required this.forced, required this.prompt, required this.policy, this.captcha});
  final bool forced;
  final String prompt;
  final PasswordPolicy policy;
  final CaptchaView? captcha;
}

class LoginView {
  const LoginView({this.session, this.captcha, this.passwordChange});
  final SessionView? session;
  final CaptchaView? captcha;
  final PasswordChangeView? passwordChange;
}

class ScheduleView {
  const ScheduleView({
    required this.term,
    required this.student,
    required this.courses,
    this.empty = false,
    this.message = '',
    this.termStartDate,
    this.revisionId,
    this.termLastPeriod,
  });
  final int? termLastPeriod;
  final TermRef term;
  final SessionView student;
  final List<CourseRecord> courses;
  final bool empty;
  final String message;
  final String? termStartDate;
  final String? revisionId;
}

class GradeSummary {
  const GradeSummary({
    required this.earnedCredit,
    required this.gpa,
    required this.averageScore,
    required this.weightedAverage,
    this.category = '合计',
  });
  final String category;
  final Object? earnedCredit;
  final Object? gpa;
  final Object? averageScore;
  final Object? weightedAverage;
}

class GradeCourse {
  const GradeCourse({
    required this.courseCode,
    required this.courseName,
    required this.credit,
    this.score,
    this.earnedCredit,
    this.gradePoint,
    this.usualScore,
    this.midtermScore,
    this.finalScore,
    this.skillScore,
    this.totalScore,
    this.attributes = const {},
  });
  final Map<String, String> attributes;
  final String courseCode;
  final String courseName;
  final Object? credit;
  final Object? score;
  final Object? earnedCredit;
  final Object? gradePoint;
  final Object? usualScore;
  final Object? midtermScore;
  final Object? finalScore;
  final Object? skillScore;
  final Object? totalScore;
}

class GradesView {
  const GradesView({
    required this.empty,
    required this.message,
    required this.term,
    required this.student,
    required this.summary,
    required this.effective,
    required this.original,
    this.cached = true,
    this.summaryScope = 'term',
    this.summaries = const [],
  });
  final bool cached;
  final String summaryScope;
  final List<GradeSummary> summaries;
  final bool empty;
  final String message;
  final TermRef term;
  final SessionView student;
  final GradeSummary? summary;
  final List<GradeCourse> effective;
  final List<GradeCourse> original;
}

class GradeTermOverview {
  const GradeTermOverview({required this.term, required this.cached, this.empty = false, this.fetchedAt, this.summary, this.summaryScope = 'unknown', this.effectiveCount = 0, this.originalCount = 0, this.error});
  final TermRef term;
  final bool cached;
  final bool empty;
  final String? fetchedAt;
  final GradeSummary? summary;
  final String summaryScope;
  final int effectiveCount;
  final int originalCount;
  final String? error;
}

class BellPeriod {
  const BellPeriod({
    required this.period,
    required this.dayPart,
    required this.dayPartCode,
    required this.start,
    required this.end,
  });
  final int period;
  final String dayPart;
  final String dayPartCode;
  final String start;
  final String end;
}

class BellsView {
  const BellsView({
    required this.empty,
    required this.message,
    required this.term,
    required this.periods,
    this.sourceTerm,
  });
  final bool empty;
  final String message;
  final TermRef term;
  final List<BellPeriod> periods;
  final TermRef? sourceTerm;
}

// 课前提醒设置，按学期一条；默认关闭，提前 15 分钟。live 为在状态栏胶囊（OPPO 流体云）显示倒计时，默认关闭。
class ReminderSetting {
  const ReminderSetting({required this.enabled, required this.leadMinutes, required this.live});
  final bool enabled;
  final int leadMinutes;
  final bool live;
  static const leads = [5, 10, 15, 30];
  static const initial = ReminderSetting(enabled: false, leadMinutes: 15, live: false);
}

class RevisionView {
  const RevisionView({
    required this.id,
    required this.source,
    required this.createdAt,
    required this.summary,
    this.sequence = 0,
    this.operation = 'edit',
    this.restoredFromId,
    this.current = false,
  });
  final int sequence;
  final String operation;
  final String? restoredFromId;
  final bool current;
  final String id;
  final String source;
  final String createdAt;
  final String summary;
}

// 教务业务端口按功能拆成几个窄接口（[人工决策-2026-11-16 17:26:21] 学业模块化，用户选定架构推荐方案）：同步步骤与页面只依赖自己用到的那一块，
// 加一类教务数据时新加一个接口（及网关里的实现），不往一个大接口里堆；CampusGateway 是全部的合集，网关实现照旧实现它。
// 会话与登录。
abstract interface class CampusSessionPort {
  Future<GatewayResult<SessionView>> restoreSession();
  Future<GatewayResult<LoginView>> login(String account, String password);
  Future<GatewayResult<LoginView>> submitLoginCaptcha(String code);
  Future<GatewayResult<CaptchaView>> refreshLoginCaptcha();
  // 自动同步用（登录过期时不打断、只暂停，人工决策见 domain/auto_sync.dart）：body 期间教务说会话失效也不丢本机会话，
  // 用户照常看本机数据、下次冷启动不被挡在登录页，手动操作时才按原规则重新登录。body 期间恢复成新会话的照新的。
  Future<T> keepSessionDuring<T>(Future<T> Function() body);
}

// 学期与开学日。
abstract interface class CampusTermPort {
  Future<GatewayResult<List<TermRef>>> listTerms();
  Future<GatewayResult<List<TermRef>>> syncTerms();
  Future<GatewayResult<TermRef>> setTermStart(TermRef term, String date);
}

// 课表、课表版本、课前提醒设置与等用户来选的教务课表。
abstract interface class SchedulePort {
  Future<GatewayResult<ScheduleView>> syncSchedule(TermRef term);
  Future<GatewayResult<ScheduleView>> readSchedule(ScheduleScope scope);
  Future<GatewayResult<RevisionView>> saveScheduleRevision(TermRef term, List<CourseRecord> courses, String summary, {required String? expectedRevisionId});
  Future<GatewayResult<SyncPlan>> planScheduleSync(TermRef term, List<CourseRecord> courses);
  Future<GatewayResult<RevisionView>> commitScheduleSync(TermRef term, List<CourseRecord> courses, {required bool confirm, String? expectedRevisionId});
  Future<GatewayResult<List<RevisionView>>> listScheduleRevisions(TermRef term, {int? beforeSequence, int limit = 20});
  Future<GatewayResult<ScheduleRevision>> readScheduleRevision(TermRef term, String id);
  Future<GatewayResult<RevisionView>> restoreScheduleRevision(TermRef term, String id, {required String? expectedRevisionId});
  // 只读写本机账号库；未设置过时返回 ReminderSetting.initial。
  Future<GatewayResult<ReminderSetting>> readReminderSetting(TermRef term);
  Future<GatewayResult<ReminderSetting>> saveReminderSetting(TermRef term, ReminderSetting setting);
  // 逐项合并教务课表（人工决策见 domain/auto_sync.dart）：同一事务里核对 head，先记一版教务同步（下次的基准），合并结果不同时再记一版我的修改。
  Future<GatewayResult<RevisionView>> commitScheduleMerge(TermRef term, List<CourseRecord> courses, List<CourseRecord> merged, String summary, {required String? expectedRevisionId});
  // 和本地改过的课表冲突的教务课表：dismissed 为真是用户选了保留本地（同一份教务课表不再提醒），为假是留到打扰时机再问；
  // 返回之后还等不等用户来选（选过保留本地的同一份仍是 false）。教务课表落成新版本时同一学期的这一条随之删掉。
  Future<GatewayResult<bool>> holdScheduleSync(TermRef term, List<CourseRecord> courses, {required bool dismissed});
  Future<GatewayResult<List<HeldScheduleSync>>> readHeldScheduleSyncs();
}

// 成绩。
abstract interface class GradesPort {
  Future<GatewayResult<GradesView>> syncGrades(TermRef term);
  Future<GatewayResult<GradesView>> readGrades(TermRef term);
  Future<GatewayResult<List<GradeTermOverview>>> readGradeYear(String year);
}

// 作息与作息的采用来源。
abstract interface class BellsPort {
  Future<GatewayResult<BellsView>> syncBells(TermRef term);
  Future<GatewayResult<BellsView>> readBells(TermRef term);
  Future<GatewayResult<TermRef?>> readBellsSource(TermRef term);
  Future<GatewayResult<TermRef>> useBellsSource(TermRef target, TermRef source);
}

// 自动同步的设置与上次结果、同步记录：只读写本机账号库。
abstract interface class SyncLedgerPort {
  // 没设置过时是关着的默认值。
  Future<GatewayResult<AutoSyncView>> readAutoSync();
  Future<GatewayResult<AutoSyncSetting>> saveAutoSyncSetting(AutoSyncSetting setting);
  Future<GatewayResult<AutoSyncStatus>> recordAutoSync(AutoSyncStatus status);
  // 同步记录（人工决策见 domain/sync_record.dart）：最多 syncRecordLimit 条，新的挤掉最旧的；读出来从新到旧。
  Future<GatewayResult<SyncRecord>> recordSync(SyncRecord record);
  Future<GatewayResult<List<SyncRecord>>> readSyncRecords();
}

abstract class CampusGateway implements CampusSessionPort, CampusTermPort, SchedulePort, GradesPort, BellsPort, SyncLedgerPort {}

// 本机已热身的数据只读快取：不改动 CampusGateway 接口签名（测试替身无需补齐），支持快取的网关实现它后，
// 页面可在 initState 首帧同步拿到已读过的学期、课表、作息、成绩与最近同步记录，省去推入首帧的空白占位与二次重排。
abstract interface class WarmCampusGateway {
  List<TermRef>? peekTerms();
  ScheduleView? peekSchedule(ScheduleScope scope);
  BellsView? peekBells(TermRef term);
  ({GradesView view, String fetchedAt})? peekGrades(TermRef term);
  List<GradeTermOverview>? peekGradeYear(String year);
  (bool, SyncRecord?) peekLatestSyncRecord();
  Future<GatewayResult<SyncRecord?>> readLatestSyncRecord();
}

extension CampusGatewayWarm on CampusGateway {
  List<TermRef>? peekTerms() => switch (this) {
    final WarmCampusGateway warm => warm.peekTerms(),
    _ => null,
  };

  ScheduleView? peekSchedule(ScheduleScope scope) => switch (this) {
    final WarmCampusGateway warm => warm.peekSchedule(scope),
    _ => null,
  };

  BellsView? peekBells(TermRef term) => switch (this) {
    final WarmCampusGateway warm => warm.peekBells(term),
    _ => null,
  };

  ({GradesView view, String fetchedAt})? peekGrades(TermRef term) => switch (this) {
    final WarmCampusGateway warm => warm.peekGrades(term),
    _ => null,
  };

  List<GradeTermOverview>? peekGradeYear(String year) => switch (this) {
    final WarmCampusGateway warm => warm.peekGradeYear(year),
    _ => null,
  };

  (bool, SyncRecord?) peekLatestSyncRecord() => switch (this) {
    final WarmCampusGateway warm => warm.peekLatestSyncRecord(),
    _ => (false, null),
  };

  Future<GatewayResult<SyncRecord?>> readLatestSyncRecord() async {
    if (this case final WarmCampusGateway warm) return warm.readLatestSyncRecord();
    final all = await readSyncRecords();
    return GatewayResult(ok: all.ok, source: all.source, fetchedAt: all.fetchedAt, error: all.error, needsInput: all.needsInput, data: all.data?.firstOrNull);
  }
}

// 一轮同步中所有教务请求共用开始时的适配版本。
abstract interface class EduSyncLease {
  Future<T> withSyncAdapter<T>(Future<T> Function() run);
}

// 可选的教学评价能力端口（同 WarmCampusGateway 模式，不改动 CampusGateway 接口签名与旧测试替身）。
abstract interface class EvaluationPort {
  bool get canEvaluate;
  bool get evaluationBusy;
  Future<GatewayResult<List<EvaluationRound>>> listEvaluationRounds({EduCancelToken? cancel});
  Future<GatewayResult<List<EvaluationCourse>>> listEvaluationCourses(EvaluationRound round, {EduCancelToken? cancel});
  Future<GatewayResult<EvaluationForm>> fetchEvaluationForm(EvaluationRound round, EvaluationCourse course, {EduCancelToken? cancel});
  Future<GatewayResult<EvaluationWriteOutcome>> submitEvaluation(EvaluationForm form, EvaluationDraft draft, {bool tempSave = false, EduCancelToken? cancel});
}

extension CampusGatewayEvaluation on CampusGateway {
  bool get canEvaluate => switch (this) {
    final EvaluationPort port => port.canEvaluate,
    _ => false,
  };

  bool get evaluationBusy => switch (this) {
    final EvaluationPort port => port.evaluationBusy,
    _ => false,
  };

  GatewayResult<T> _unsupportedEvaluation<T>() => const GatewayResult(
    ok: false,
    source: 'local',
    fetchedAt: '',
    error: GatewayError(code: GatewayCode.adapterUnsupported, message: '当前学校暂不支持教学评价'),
  );

  Future<GatewayResult<List<EvaluationRound>>> listEvaluationRounds({EduCancelToken? cancel}) => switch (this) {
    final EvaluationPort port => port.listEvaluationRounds(cancel: cancel),
    _ => Future.value(_unsupportedEvaluation()),
  };

  Future<GatewayResult<List<EvaluationCourse>>> listEvaluationCourses(EvaluationRound round, {EduCancelToken? cancel}) => switch (this) {
    final EvaluationPort port => port.listEvaluationCourses(round, cancel: cancel),
    _ => Future.value(_unsupportedEvaluation()),
  };

  Future<GatewayResult<EvaluationForm>> fetchEvaluationForm(EvaluationRound round, EvaluationCourse course, {EduCancelToken? cancel}) => switch (this) {
    final EvaluationPort port => port.fetchEvaluationForm(round, course, cancel: cancel),
    _ => Future.value(_unsupportedEvaluation()),
  };

  Future<GatewayResult<EvaluationWriteOutcome>> submitEvaluation(EvaluationForm form, EvaluationDraft draft, {bool tempSave = false, EduCancelToken? cancel}) => switch (this) {
    final EvaluationPort port => port.submitEvaluation(form, draft, tempSave: tempSave, cancel: cancel),
    _ => Future.value(_unsupportedEvaluation()),
  };
}
