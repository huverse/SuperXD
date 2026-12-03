import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'package:superxd/domain/account.dart';

// 学校配置只含数据；账号身份仍由来源与教务确认的学号决定。
class SchoolProfile {
  const SchoolProfile({
    required this.id,
    required this.name,
    required this.adapterId,
    required this.origin,
    this.aliases = const [],
    this.options = const {},
  });
  final String id;
  final String name;
  final List<String> aliases;
  final String adapterId;
  final String origin;
  final Map<String, Object?> options;

  SchoolProfile withOrigin(String origin) => SchoolProfile(
    id: id,
    name: name,
    adapterId: adapterId,
    origin: origin,
    aliases: aliases,
    options: options,
  );
}

class AccountAdapterBinding {
  const AccountAdapterBinding({
    required this.schoolId,
    required this.adapterId,
    required this.adapterVersion,
  });
  final String schoolId;
  final String adapterId;
  final String adapterVersion;
}

const customSchoolLimit = 20;
const schoolNameLimit = 40;
const schoolAddressLimit = 2048;

enum SchoolSource { builtin, custom, plugin }

class EduSystemInfo {
  const EduSystemInfo({
    required this.adapterId,
    required this.displayName,
    required this.fullName,
    required this.supportsCustomAddress,
    required this.addressExample,
  });
  final String adapterId;
  final String displayName;
  final String fullName;
  final bool supportsCustomAddress;
  final String addressExample;
}

const builtinEduSystems = [
  EduSystemInfo(
    adapterId: 'builtin.kingo',
    displayName: '青果教务',
    fullName: '青果教务（Kingo）',
    supportsCustomAddress: true,
    addressExample: 'https://jw.example.edu',
  ),
];

enum EduSchoolAvailability { available, downloadRequired, incompatible }
enum EduSchoolReview { builtin, reviewed, unreviewed, custom }
class EduSchoolEntry {
  const EduSchoolEntry({
    required this.profile,
    required this.source,
    required this.system,
    this.unreviewed = false,
    this.availability = EduSchoolAvailability.available,
    this.review = EduSchoolReview.builtin,
    this.maintainers = const [],
    this.initials,
    this.downloadName,
    this.downloadBytes,
    this.directoryMaintainer=false,
  });
  final SchoolProfile profile;
  final SchoolSource source;
  final EduSystemInfo system;
  final bool unreviewed;
  final EduSchoolAvailability availability;
  final EduSchoolReview review;
  final List<String> maintainers;
  final String? initials, downloadName;
  final int? downloadBytes;
  final bool directoryMaintainer;
  bool get isCustom => source == SchoolSource.custom;
  String get addressHostPort {
    if (!isCustom) return '';
    final uri = Uri.parse(profile.origin);
    final host = uri.host.contains(':') ? '[${uri.host}]' : uri.host;
    return '$host${uri.hasPort ? ':${uri.port}' : ''}';
  }
}

class EduSchoolMemoryState {
  const EduSchoolMemoryState({
    this.custom = const [],
    this.lastSelectedSchoolId,
  });
  final List<SchoolProfile> custom;
  final String? lastSelectedSchoolId;
}

abstract interface class EduSchoolMemory {
  Future<EduSchoolMemoryState> load();
  Future<void> save(EduSchoolMemoryState state);
}

class SchoolCheckResult {
  const SchoolCheckResult({this.normalized, this.errors = const {}});
  final SchoolProfile? normalized;
  // 字段名是 adapterId、name、address；界面原样用于对应输入框。
  final Map<String, String> errors;
  bool get ok => normalized != null && errors.isEmpty;
}

class SchoolAddResult {
  const SchoolAddResult({this.entry, this.errors = const {}, this.error});
  final EduSchoolEntry? entry;
  final Map<String, String> errors;
  final String? error;
  bool get ok => entry != null;
}

class SchoolRemoveResult {
  const SchoolRemoveResult({
    this.removed = false,
    this.accountsUsing = 0,
    this.error,
  });
  final bool removed;
  final int accountsUsing;
  final String? error;
}

String customSchoolId(String adapterId, String origin) =>
    'custom.${sha256.convert(utf8.encode(jsonEncode([adapterId, origin])))}';

// 文件与表单共用规则，不接受文件注入 UA、配额或其他适配参数。
SchoolCheckResult checkCustomSchool(
  String adapterId,
  String name,
  String address, {
  List<EduSystemInfo> systems = builtinEduSystems,
}) {
  final errors = <String, String>{};
  if (!systems.any(
    (system) => system.adapterId == adapterId && system.supportsCustomAddress,
  )) {
    errors['adapterId'] = '这个教务系统不支持自己添加学校';
  }
  final trimmedName = name.trim();
  if (trimmedName.isEmpty) {
    errors['name'] = '请输入学校名称';
  } else if (trimmedName.runes.length > schoolNameLimit) {
    errors['name'] = '学校名称不能超过40个字';
  }
  String? origin;
  try {
    if (address.length > schoolAddressLimit) {
      throw const FormatException('address too long');
    }
    final value = address.trim();
    if (RegExp(r'[\s\\]').hasMatch(value)) {
      throw const FormatException('invalid address characters');
    }
    final uri = Uri.parse(value);
    if ((RegExp(r'^[^:]+://([^/?#]*)')
                .firstMatch(value)
                ?.group(1)
                ?.contains('@') ??
            false) ||
        uri.port < 1 ||
        uri.port > 65535 ||
        uri.host.contains('%')) {
      throw const FormatException('invalid authority');
    }
    origin = normalizeEduOrigin(value);
  } on FormatException {
    errors['address'] = '请输入有效的 http 或 https 教务地址';
  } on ArgumentError {
    errors['address'] = '地址不能带账号密码、查询参数或片段';
  }
  if (errors.isNotEmpty) {
    return SchoolCheckResult(errors: Map.unmodifiable(errors));
  }
  return SchoolCheckResult(
    normalized: SchoolProfile(
      id: customSchoolId(adapterId, origin!),
      name: trimmedName,
      adapterId: adapterId,
      origin: origin,
      options: Map.unmodifiable({'bellsSchoolName': trimmedName}),
    ),
  );
}

// 在学校仍存在时提交账号绑定；实现方把存在性检查和action放在删除学校的同一把锁内。
// 锁内只处理本机落库，不包含教务登录请求。
typedef SchoolBindingGuard = Future<T> Function<T>(
  SchoolProfile school,
  Future<T> Function() action,
);

// 文件只验证自填配置形状；插件未启用时也保留配置，下次开启可恢复。
EduSystemInfo? storedSchoolSystem(String id) {
  for (final system in builtinEduSystems) {
    if (system.adapterId == id) return system;
  }
  if (!RegExp(r'^[a-z][a-z0-9]*(\.[a-z][a-z0-9-]*){1,4}$').hasMatch(id) ||
      id.length > 64 ||
      id.startsWith('builtin.')) {
    return null;
  }
  return EduSystemInfo(
    adapterId: id,
    displayName: '',
    fullName: '',
    supportsCustomAddress: true,
    addressExample: '',
  );
}
