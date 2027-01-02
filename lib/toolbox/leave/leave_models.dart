import 'package:superxd/domain/campus_clock.dart';

enum LeaveFailureCode { invalidInput, authExpired, network, server, cancelled }

class LeaveException implements Exception {
  const LeaveException(this.code, this.message);
  final LeaveFailureCode code;
  final String message;

  @override
  String toString() => 'LeaveException($code): $message';
}

const leaveTypeOptions = ['事假', '病假', '公假'];
const leaveHistoryLimit = 30;
const leaveDefaultContact = '1012';
const leaveDefaultPhotoName = 'photo.jpg';

final leaveObjectIdPattern = RegExp(r'^[0-9a-fA-F]{32}$');

/// 默认请假时间（按北京时间，与 Leave/leave.sh 完全一致）：
/// 计算距本周四的天数，若当天已是周四且 18:00 及以后则顺延至下周四；
/// 开始为周五 12:00，结束为周日 18:00，申请日期为周四，时长 2.2 天（54/24 保留 1 位小数）。
typedef LeaveSchedule = ({
  String startTime,
  String endTime,
  String applyDate,
  String duration,
});

String _two(int value) => value.toString().padLeft(2, '0');

String formatLeaveDate(DateTime date) =>
    '${date.year}-${_two(date.month)}-${_two(date.day)}';

String formatLeaveDateTime(DateTime dateTime) =>
    '${formatLeaveDate(dateTime)} ${_two(dateTime.hour)}:${_two(dateTime.minute)}';

DateTime? parseLeaveDateTime(String raw) {
  final match = RegExp(r'^(\d{4})-(\d{2})-(\d{2})[ T](\d{2}):(\d{2})$')
      .firstMatch(raw.trim());
  if (match == null) return null;
  final year = int.parse(match[1]!);
  final month = int.parse(match[2]!);
  final day = int.parse(match[3]!);
  final hour = int.parse(match[4]!);
  final minute = int.parse(match[5]!);
  if (month < 1 || month > 12 || day < 1 || day > 31 || hour > 23 || minute > 59) {
    return null;
  }
  final parsed = DateTime(year, month, day, hour, minute);
  if (parsed.year != year || parsed.month != month || parsed.day != day) {
    return null;
  }
  return parsed;
}

bool isValidLeaveDate(String raw) {
  final match = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(raw.trim());
  if (match == null) return false;
  final year = int.parse(match[1]!);
  final month = int.parse(match[2]!);
  final day = int.parse(match[3]!);
  if (month < 1 || month > 12 || day < 1 || day > 31) return false;
  final parsed = DateTime(year, month, day);
  return parsed.year == year && parsed.month == month && parsed.day == day;
}

String formatLeaveDuration(DateTime start, DateTime end) {
  final minutes = end.difference(start).inMinutes;
  if (minutes <= 0) return '0.0';
  final days = minutes / 1440.0;
  // 对齐 Python round(54/24, 1) -> 2.2（银行家舍入）
  final scaled = days * 10;
  final floored = scaled.floor();
  final frac = scaled - floored;
  final rounded = (frac - 0.5).abs() < 1e-9
      ? (floored.isEven ? floored : floored + 1)
      : scaled.round();
  return '${rounded ~/ 10}.${rounded % 10}';
}

LeaveSchedule defaultLeaveSchedule([DateTime? now]) {
  final local = campusInstant(now);
  var daysUntilThu = (DateTime.thursday - local.weekday) % 7;
  if (daysUntilThu == 0 && local.hour >= 18) {
    daysUntilThu = 7;
  }
  final thu = DateTime(local.year, local.month, local.day).add(Duration(days: daysUntilThu));
  final fri = thu.add(const Duration(days: 1));
  final sun = thu.add(const Duration(days: 3));
  final start = DateTime(fri.year, fri.month, fri.day, 12, 0);
  final end = DateTime(sun.year, sun.month, sun.day, 18, 0);
  return (
    startTime: formatLeaveDateTime(start),
    endTime: formatLeaveDateTime(end),
    applyDate: formatLeaveDate(thu),
    duration: formatLeaveDuration(start, end),
  );
}

String currentBeijingDateTime([DateTime? now]) {
  final local = campusInstant(now);
  return formatLeaveDateTime(DateTime(local.year, local.month, local.day, local.hour, local.minute));
}

class LeaveDraft {
  const LeaveDraft({
    required this.startTime,
    required this.endTime,
    required this.applyDate,
    required this.duration,
    this.leaveType = '事假',
    this.outOfCampus = true,
    this.outOfCity = true,
    this.outOfProvince = false,
    this.contact = leaveDefaultContact,
    required this.photoObjectId,
    this.photoFileName = leaveDefaultPhotoName,
  });

  final String startTime;
  final String endTime;
  final String applyDate;
  final String duration;
  final String leaveType;
  final bool outOfCampus;
  final bool outOfCity;
  final bool outOfProvince;
  final String contact;
  final String photoObjectId;
  final String photoFileName;
}

class LeaveCancelDraft {
  const LeaveCancelDraft({
    required this.cancelTime,
    required this.lat,
    required this.lng,
    required this.address,
  });

  final String cancelTime;
  final String lat;
  final String lng;
  final String address;
}

class LeaveAccountInfo {
  const LeaveAccountInfo({
    required this.uid,
    required this.uname,
    required this.oaUidEnc,
    this.studentNo = '',
    this.grade = '',
    this.department = '',
    this.major = '',
    this.className = '',
    this.counselorName = '',
    this.counselorId = '',
  });

  final int uid;
  final String uname;
  final String oaUidEnc;
  final String studentNo;
  final String grade;
  final String department;
  final String major;
  final String className;
  final String counselorName;
  final String counselorId;
}

/// 从同层注册表注入的本机已登录学习通会话快照（只读，不跨子模块直接导入 chaoxing）。
typedef LeaveLocalChaoxingSession = ({
  String cookies,
  String uid,
  String name,
  String phoneNumber,
  String encryptedPassword,
});

enum LeaveAutoFillStatus { full, degraded, loginRequired }

class LeaveAutoFillResult {
  const LeaveAutoFillResult({
    required this.status,
    this.profile = const LeaveSimulationProfile(),
    this.notice,
  });

  final LeaveAutoFillStatus status;
  final LeaveSimulationProfile profile;
  final String? notice;
}

/// 模拟请假页面的基础个人信息（仅含可从学习通/OA 自动获取的 8 项学籍与辅导员字段，
/// 不包含照片、签名、宿舍号、头像及请假选项与时间）。
class LeaveSimulationProfile {
  const LeaveSimulationProfile({
    this.name = '',
    this.studentNo = '',
    this.grade = '',
    this.department = '',
    this.major = '',
    this.className = '',
    this.counselorName = '',
    this.counselorId = '',
  });

  factory LeaveSimulationProfile.fromAccount(LeaveAccountInfo info) => LeaveSimulationProfile(
    name: info.uname.trim(),
    studentNo: info.studentNo.trim(),
    grade: info.grade.trim(),
    department: info.department.trim(),
    major: info.major.trim(),
    className: info.className.trim(),
    counselorName: info.counselorName.trim(),
    counselorId: info.counselorId.trim(),
  );

  final String name;
  final String studentNo;
  final String grade;
  final String department;
  final String major;
  final String className;
  final String counselorName;
  final String counselorId;

  bool get hasAcademicFields =>
      studentNo.isNotEmpty ||
      grade.isNotEmpty ||
      department.isNotEmpty ||
      major.isNotEmpty ||
      className.isNotEmpty ||
      counselorName.isNotEmpty ||
      counselorId.isNotEmpty;

  bool get hasAnyField => name.isNotEmpty || hasAcademicFields;

  int get filledCount => toJsPayload().length;

  /// 使用缓存值补齐当前为空的字段，保留当前非空字段。
  LeaveSimulationProfile mergeFallback(LeaveSimulationProfile fallback) => LeaveSimulationProfile(
    name: name.isNotEmpty ? name : fallback.name,
    studentNo: studentNo.isNotEmpty ? studentNo : fallback.studentNo,
    grade: grade.isNotEmpty ? grade : fallback.grade,
    department: department.isNotEmpty ? department : fallback.department,
    major: major.isNotEmpty ? major : fallback.major,
    className: className.isNotEmpty ? className : fallback.className,
    counselorName: counselorName.isNotEmpty ? counselorName : fallback.counselorName,
    counselorId: counselorId.isNotEmpty ? counselorId : fallback.counselorId,
  );

  Map<String, Object?> toJson() => {
    'name': name,
    'studentNo': studentNo,
    'grade': grade,
    'department': department,
    'major': major,
    'className': className,
    'counselorName': counselorName,
    'counselorId': counselorId,
  };

  static LeaveSimulationProfile fromJson(Object? raw) {
    if (raw is! Map) return const LeaveSimulationProfile();
    String read(String key) => raw[key]?.toString().trim() ?? '';
    return LeaveSimulationProfile(
      name: read('name'),
      studentNo: read('studentNo'),
      grade: read('grade'),
      department: read('department'),
      major: read('major'),
      className: read('className'),
      counselorName: read('counselorName'),
      counselorId: read('counselorId'),
    );
  }

  /// 转换为模拟页面表单输入框 ID -> 值的映射（严格仅包含 8 项非空学籍与辅导员字段）。
  Map<String, String> toJsPayload() => {
    if (name.isNotEmpty) 'studentNameInput': name,
    if (studentNo.isNotEmpty) 'studentIdInput': studentNo,
    if (grade.isNotEmpty) 'gradeInput': grade,
    if (department.isNotEmpty) 'deptInput': department,
    if (major.isNotEmpty) 'majorInput': major,
    if (className.isNotEmpty) 'classNameInput': className,
    if (counselorName.isNotEmpty) 'counselorNameInput': counselorName,
    if (counselorId.isNotEmpty) 'counselorIdInput': counselorId,
  };
}

class LeaveSettings {
  const LeaveSettings({
    this.photoObjectId = '',
    this.photoFileName = leaveDefaultPhotoName,
    this.leaveType = '事假',
    this.outOfCampus = true,
    this.outOfCity = true,
    this.outOfProvince = false,
    this.contact = leaveDefaultContact,
    this.cancelLat = '',
    this.cancelLng = '',
    this.cancelAddress = '',
    this.manualUid = '',
    this.manualName = '',
    this.secretsMode = false,
  });

  final String photoObjectId;
  final String photoFileName;
  final String leaveType;
  final bool outOfCampus;
  final bool outOfCity;
  final bool outOfProvince;
  final String contact;
  final String cancelLat;
  final String cancelLng;
  final String cancelAddress;
  final String manualUid;
  final String manualName;
  final bool secretsMode;

  LeaveSettings copyWith({
    String? photoObjectId,
    String? photoFileName,
    String? leaveType,
    bool? outOfCampus,
    bool? outOfCity,
    bool? outOfProvince,
    String? contact,
    String? cancelLat,
    String? cancelLng,
    String? cancelAddress,
    String? manualUid,
    String? manualName,
    bool? secretsMode,
  }) => LeaveSettings(
    photoObjectId: photoObjectId ?? this.photoObjectId,
    photoFileName: photoFileName ?? this.photoFileName,
    leaveType: leaveType ?? this.leaveType,
    outOfCampus: outOfCampus ?? this.outOfCampus,
    outOfCity: outOfCity ?? this.outOfCity,
    outOfProvince: outOfProvince ?? this.outOfProvince,
    contact: contact ?? this.contact,
    cancelLat: cancelLat ?? this.cancelLat,
    cancelLng: cancelLng ?? this.cancelLng,
    cancelAddress: cancelAddress ?? this.cancelAddress,
    manualUid: manualUid ?? this.manualUid,
    manualName: manualName ?? this.manualName,
    secretsMode: secretsMode ?? this.secretsMode,
  );

  Map<String, Object?> toJson() => {
    'photoObjectId': photoObjectId,
    'photoFileName': photoFileName,
    'leaveType': leaveType,
    'outOfCampus': outOfCampus,
    'outOfCity': outOfCity,
    'outOfProvince': outOfProvince,
    'contact': contact,
    'cancelLat': cancelLat,
    'cancelLng': cancelLng,
    'cancelAddress': cancelAddress,
    'manualUid': manualUid,
    'manualName': manualName,
    'secretsMode': secretsMode,
  };

  factory LeaveSettings.fromJson(Object? raw) {
    if (raw is! Map) return const LeaveSettings();
    String str(String key, [String fallback = '']) => raw[key] is String ? raw[key] as String : fallback;
    bool flag(String key, bool fallback) => raw[key] is bool ? raw[key] as bool : fallback;
    final leaveType = str('leaveType', '事假');
    return LeaveSettings(
      photoObjectId: str('photoObjectId'),
      photoFileName: str('photoFileName', leaveDefaultPhotoName).isEmpty ? leaveDefaultPhotoName : str('photoFileName', leaveDefaultPhotoName),
      leaveType: leaveTypeOptions.contains(leaveType) ? leaveType : '事假',
      outOfCampus: flag('outOfCampus', true),
      outOfCity: flag('outOfCity', true),
      outOfProvince: flag('outOfProvince', false),
      contact: str('contact', leaveDefaultContact),
      cancelLat: str('cancelLat'),
      cancelLng: str('cancelLng'),
      cancelAddress: str('cancelAddress'),
      manualUid: str('manualUid'),
      manualName: str('manualName'),
      secretsMode: flag('secretsMode', false),
    );
  }
}

enum LeaveRecordKind { leave, cancel }

class LeaveHistoryRecord {
  const LeaveHistoryRecord({
    required this.kind,
    required this.timestamp,
    required this.summary,
    required this.success,
    this.aprvId,
  });

  final LeaveRecordKind kind;
  final String timestamp;
  final String summary;
  final bool success;
  final String? aprvId;

  Map<String, Object?> toJson() => {
    'kind': kind.name,
    'timestamp': timestamp,
    'summary': summary,
    'success': success,
    if (aprvId != null && aprvId!.isNotEmpty) 'aprvId': aprvId,
  };

  static LeaveHistoryRecord? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final kindRaw = raw['kind'];
    final timestamp = raw['timestamp'];
    final summary = raw['summary'];
    final success = raw['success'];
    if (kindRaw is! String || timestamp is! String || summary is! String || success is! bool) {
      return null;
    }
    final kind = kindRaw == 'cancel' ? LeaveRecordKind.cancel : LeaveRecordKind.leave;
    final aprvId = raw['aprvId'];
    return LeaveHistoryRecord(
      kind: kind,
      timestamp: timestamp,
      summary: summary,
      success: success,
      aprvId: aprvId is String && aprvId.isNotEmpty ? aprvId : null,
    );
  }
}

class LeaveSubmitResult {
  const LeaveSubmitResult({
    required this.success,
    required this.message,
    this.aprvId,
    this.logs = const [],
    this.httpStatus,
  });

  final bool success;
  final String message;
  final String? aprvId;
  final List<String> logs;
  final int? httpStatus;
}
