import 'dart:convert';
import 'dart:typed_data';

import 'package:superxd/domain/account.dart';
import 'package:superxd/domain/edu_adapter.dart';
import 'package:superxd/domain/school_profile.dart';

part 'edu_catalog.dart';

// [人工决策-2026-12-24 17:20:00] 教务清单只校验单个 SPDX 标识符格式。
// 原名单仍由漫画插件的 mangaPluginLicenses 引用。
const eduPluginLicenses = {
  'GPL-3.0-only',
  'GPL-3.0-or-later',
  'LGPL-3.0-only',
  'LGPL-3.0-or-later',
  'MIT',
  'BSD-2-Clause',
  'BSD-3-Clause',
  'Apache-2.0',
  'ISC',
  'MPL-2.0',
};
const eduPluginPackageLimit = 1024 * 1024;
const eduPluginExpandedLimit = 2 * 1024 * 1024;
const eduPluginManifestLimit = 64 * 1024;
const eduPluginInstallLimit = 10;
const eduPluginLogLimit = 200;

enum EduPluginSource { local, catalog }

class EduPluginInvalid implements Exception {
  const EduPluginInvalid(this.field, this.reason);
  final String field;
  final String reason;
  String get message => '$field：$reason';
}

class EduPluginVersion implements Comparable<EduPluginVersion> {
  const EduPluginVersion(this.major, this.minor, this.patch);
  final int major;
  final int minor;
  final int patch;
  static EduPluginVersion parse(Object? value, [String field = 'version']) {
    if (value is! String ||
        !RegExp(r'^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$')
            .hasMatch(value)) {
      throw EduPluginInvalid(field, '请填写 MAJOR.MINOR.PATCH 版本号');
    }
    final parts = value.split('.').map(int.tryParse).toList();
    if (parts.any((part) => part == null)) {
      throw EduPluginInvalid(field, '版本号超出范围');
    }
    return EduPluginVersion(parts[0]!, parts[1]!, parts[2]!);
  }

  @override
  int compareTo(EduPluginVersion other) {
    for (final pair in [
      (major, other.major),
      (minor, other.minor),
      (patch, other.patch),
    ]) {
      final result = pair.$1.compareTo(pair.$2);
      if (result != 0) return result;
    }
    return 0;
  }

  @override
  String toString() => '$major.$minor.$patch';
}

class EduPluginNetwork {
  const EduPluginNetwork(
    this.origin,
    this.pathPrefix,
    this.methods,
    this.purposes,
  );
  final String origin;
  final String pathPrefix;
  final Set<String> methods;
  final Set<String> purposes;
}

class EduPluginPacing {
  const EduPluginPacing(this.pathPrefixes, this.max, this.windowMs);
  final List<String> pathPrefixes;
  final int max;
  final int windowMs;
}

// [人工决策-2026-12-04 19:57:41] 发往 $school 的请求先去掉学校地址的基础路径再比；
// 以 / 结尾的前缀按字符串前缀，不以 / 结尾的只认相等或后面紧接 / 的路径段。
bool matchesEduPathPrefix(String path, String prefix) =>
    prefix.endsWith('/')
        ? path.startsWith(prefix)
        : path == prefix || path.startsWith('$prefix/');

String? relativeEduSchoolPath(Uri schoolBase, Uri target) {
  if (target.origin != schoolBase.origin) return null;
  final fullPath = target.path.isEmpty ? '/' : target.path;
  final basePath = schoolBase.path.endsWith('/')
      ? schoolBase.path.substring(0, schoolBase.path.length - 1)
      : schoolBase.path;
  if (basePath.isEmpty) return fullPath;
  if (fullPath == basePath) return '/';
  if (fullPath.startsWith('$basePath/')) {
    return fullPath.substring(basePath.length);
  }
  return null;
}

class EduPluginManifest {
  EduPluginManifest._(
    this.json,
    this.id,
    this.name,
    this.version,
    this.capabilities,
    this.schools,
    this.network,
    this.pacing,
    this.readCookies,
  );
  final Map<String, Object?> json;
  final String id;
  final String name;
  final EduPluginVersion version;
  final Set<EduCapability> capabilities;
  final List<SchoolProfile> schools;
  final List<EduPluginNetwork> network;
  final List<EduPluginPacing> pacing;
  final Set<String> readCookies;
  String get systemName => json['systemName'] as String;
  bool get customAddress => json['customAddress'] as bool;
  int get minAppBuild => json['minAppBuild'] as int;
  String get charset => json['charset'] as String? ?? 'auto';
  String? get userAgent => json['userAgent'] as String?;
  EduSystemInfo get system => EduSystemInfo(
    adapterId: id,
    displayName: systemName,
    fullName: systemName,
    supportsCustomAddress: customAddress,
    addressExample: json['addressExample'] as String,
  );

  static EduPluginManifest decode(List<int> bytes, {required int appBuild}) {
    if (bytes.length > eduPluginManifestLimit) {
      throw const EduPluginInvalid('manifest.json', '超过64KiB');
    }
    final Object? value;
    try {
      value = jsonDecode(utf8.decode(bytes));
    } on FormatException {
      throw const EduPluginInvalid('manifest.json', '必须是有效的 UTF-8 JSON');
    }
    final map = _object(value, '', {
      'id',
      'name',
      'description',
      'version',
      'apiVersion',
      'kind',
      'minAppBuild',
      'system',
      'systemName',
      'capabilities',
      'schools',
      'customAddress',
      'addressExample',
      'network',
      'pacing',
      'userAgent',
      'charset',
      'license',
      'repository',
      'maintainers',
      'verified',
      'changelog',
      'readCookies',
    });
    final id = _text(
      map['id'],
      'id',
      64,
      pattern: RegExp(r'^[a-z][a-z0-9]*(\.[a-z][a-z0-9-]*){1,4}$'),
    );
    if (id.startsWith('builtin.')) {
      throw const EduPluginInvalid('id', '不能使用 builtin. 前缀');
    }
    final name = _text(map['name'], 'name', 40);
    _text(map['description'], 'description', 200, min: 0);
    final version = EduPluginVersion.parse(map['version']);
    if (map['apiVersion'] != 1 || map['apiVersion'] is! int) {
      throw const EduPluginInvalid('apiVersion', '只支持版本1');
    }
    if (map['kind'] != 'script') {
      throw const EduPluginInvalid('kind', '只支持 script');
    }
    final minimum = _integer(map['minAppBuild'], 'minAppBuild');
    if (minimum > appBuild) {
      throw const EduPluginInvalid('minAppBuild', '请先更新应用');
    }
    _text(map['system'], 'system', 32, pattern: RegExp(r'^[a-z0-9_]{2,32}$'));
    _text(map['systemName'], 'systemName', 20);
    final capabilityNames = _choices(
      map['capabilities'],
      'capabilities',
      EduCapability.values.map((value) => value.name).toSet(),
    );
    if (!capabilityNames.containsAll({'password', 'profile', 'terms'})) {
      throw const EduPluginInvalid(
        'capabilities',
        '必须包含 password、profile、terms',
      );
    }
    if (map['customAddress'] is! bool) {
      throw const EduPluginInvalid('customAddress', '必须是布尔值');
    }
    _origin(map['addressExample'], 'addressExample');
    final schools = <SchoolProfile>[];
    final schoolIds = <String>{};
    final rawSchools = _list(map['schools'], 'schools', 500);
    for (var index = 0; index < rawSchools.length; index++) {
      final field = 'schools[$index]';
      final school = _object(rawSchools[index], field, {
        'id',
        'name',
        'aliases',
        'origin',
        'options',
      });
      final schoolId = _text(
        school['id'],
        '$field.id',
        40,
        pattern: RegExp(r'^[a-z0-9-]{1,40}$'),
      );
      if (!schoolIds.add(schoolId)) throw EduPluginInvalid('$field.id', '不能重复');
      final aliases = _list(school['aliases'], '$field.aliases', 10).indexed
          .map((item) => _text(item.$2, '$field.aliases[${item.$1}]', 40))
          .toList();
      final options = _stringMap(school['options'], '$field.options', 32, 200);
      schools.add(
        SchoolProfile(
          id: '$id:$schoolId',
          name: _text(school['name'], '$field.name', 40),
          adapterId: id,
          origin: _origin(school['origin'], '$field.origin'),
          aliases: List.unmodifiable(aliases),
          options: options,
        ),
      );
    }
    final network = <EduPluginNetwork>[];
    final rawNetwork = _list(map['network'], 'network', 32, min: 1);
    for (var index = 0; index < rawNetwork.length; index++) {
      final field = 'network[$index]';
      final rule = _object(rawNetwork[index], field, {
        'origin',
        'pathPrefix',
        'methods',
        'purposes',
      });
      final origin = rule['origin'] == r'$school'
          ? r'$school'
          : _origin(rule['origin'], '$field.origin');
      network.add(
        EduPluginNetwork(
          origin,
          _prefix(rule['pathPrefix'], '$field.pathPrefix'),
          _choices(rule['methods'], '$field.methods', {'GET', 'POST'}),
          _choices(rule['purposes'], '$field.purposes', {'auth', 'query'}),
        ),
      );
    }
    final pacing = <EduPluginPacing>[];
    final rawPacing = _list(map['pacing'], 'pacing', 16);
    for (var index = 0; index < rawPacing.length; index++) {
      final field = 'pacing[$index]';
      final rule = _object(rawPacing[index], field, {
        'pathPrefixes',
        'max',
        'windowMs',
      });
      pacing.add(
        EduPluginPacing(
          List.unmodifiable(
            _list(
              rule['pathPrefixes'],
              '$field.pathPrefixes',
              8,
              min: 1,
            ).indexed.map(
              (item) => _prefix(item.$2, '$field.pathPrefixes[${item.$1}]'),
            ),
          ),
          _integer(rule['max'], '$field.max', min: 1, max: 100),
          _integer(rule['windowMs'], '$field.windowMs', min: 1000, max: 600000),
        ),
      );
    }
    if (map.containsKey('userAgent')) {
      _text(map['userAgent'], 'userAgent', 300, min: 0);
    }
    if (map.containsKey('charset') &&
        !{'auto', 'utf-8', 'gbk'}.contains(map['charset'])) {
      throw const EduPluginInvalid('charset', '只支持 auto、utf-8、gbk');
    }
    final license = map['license'];
    if (license is! String ||
        !RegExp(r'^[A-Za-z0-9][A-Za-z0-9.-]*\+?$').hasMatch(license)) {
      throw const EduPluginInvalid('license', '请填写单个 SPDX 许可标识符');
    }
    _https(map['repository'], 'repository');
    final maintainers = _list(map['maintainers'], 'maintainers', 5, min: 1);
    for (var index = 0; index < maintainers.length; index++) {
      final field = 'maintainers[$index]';
      final maintainer = _object(maintainers[index], field, {
        'name',
        'contact',
      });
      _text(maintainer['name'], '$field.name', eduPluginManifestLimit);
      if (maintainer.containsKey('contact')) {
        final contact = _text(
          maintainer['contact'],
          '$field.contact',
          eduPluginManifestLimit,
        );
        if (!RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$').hasMatch(contact)) {
          _https(contact, '$field.contact');
        }
      }
    }
    for (final pair in [('verified', 200), ('changelog', 500)]) {
      if (map.containsKey(pair.$1)) {
        _text(map[pair.$1], pair.$1, pair.$2, min: 0);
      }
    }
    final cookies = <String>{};
    final rawCookies = map.containsKey('readCookies')
        ? _list(map['readCookies'], 'readCookies', 8)
        : <Object?>[];
    for (var index = 0; index < rawCookies.length; index++) {
      cookies.add(
        _text(
          rawCookies[index],
          'readCookies[$index]',
          64,
          pattern: RegExp(r'^[A-Za-z0-9_.-]{1,64}$'),
        ),
      );
    }
    return EduPluginManifest._(
      Map.unmodifiable(map),
      id,
      name,
      version,
      Set.unmodifiable(
        capabilityNames.map((name) => EduCapability.values.byName(name)),
      ),
      List.unmodifiable(schools),
      List.unmodifiable(network),
      List.unmodifiable(pacing),
      Set.unmodifiable(cookies),
    );
  }
}

Map<String, Object?> _object(Object? value, String field, Set<String> keys) {
  if (value is! Map<String, dynamic>) {
    throw EduPluginInvalid(field.isEmpty ? 'manifest.json' : field, '必须是对象');
  }
  for (final key in value.keys) {
    if (!keys.contains(key)) {
      throw EduPluginInvalid(field.isEmpty ? key : '$field.$key', '不认识这个字段');
    }
  }
  return Map<String, Object?>.from(value);
}

String _text(
  Object? value,
  String field,
  int max, {
  int min = 1,
  RegExp? pattern,
}) {
  if (value is! String ||
      value.runes.length < min ||
      value.runes.length > max ||
      (min > 0 && value.trim().isEmpty) ||
      (pattern != null && !pattern.hasMatch(value))) {
    throw EduPluginInvalid(field, '格式或长度不符合规范');
  }
  return value;
}

List<Object?> _list(Object? value, String field, int max, {int min = 0}) {
  if (value is! List || value.length < min || value.length > max) {
    throw EduPluginInvalid(field, '列表项数必须在$min至$max之间');
  }
  return List<Object?>.from(value);
}

int _integer(Object? value, String field, {int? min, int? max}) {
  if (value is! int ||
      (min != null && value < min) ||
      (max != null && value > max)) {
    throw EduPluginInvalid(field, '整数超出允许范围');
  }
  return value;
}

Set<String> _choices(Object? value, String field, Set<String> choices) {
  final list = _list(value, field, choices.length, min: 1);
  if (list.any((item) => !choices.contains(item)) ||
      list.toSet().length != list.length) {
    throw EduPluginInvalid(field, '有不支持或重复的取值');
  }
  return Set.unmodifiable(list.cast<String>());
}

String _origin(Object? value, String field) {
  final text = _text(value, field, eduPluginManifestLimit);
  try {
    final uri = Uri.parse(text);
    if (RegExp(r'[\s\\]').hasMatch(text) ||
        uri.port < 1 ||
        uri.port > 65535 ||
        uri.host.contains('%') ||
        RegExp(r'^https?://[^/?#]*@').hasMatch(text)) {
      throw const FormatException();
    }
    return normalizeEduOrigin(text);
  } on FormatException {
    throw EduPluginInvalid(field, '必须是无凭据、查询参数或片段的 HTTP(S) 地址');
  } on ArgumentError {
    throw EduPluginInvalid(field, '必须是无凭据、查询参数或片段的 HTTP(S) 地址');
  }
}

String _prefix(Object? value, String field) {
  final text = _text(value, field, eduPluginManifestLimit);
  if (!text.startsWith('/')) throw EduPluginInvalid(field, '必须以 / 开头');
  return text;
}

String _https(Object? value, String field) {
  final text = _text(value, field, eduPluginManifestLimit);
  final uri = Uri.tryParse(text);
  if (uri == null ||
      uri.scheme != 'https' ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty) {
    throw EduPluginInvalid(field, '必须是 https 地址');
  }
  return text;
}

Map<String, String> _stringMap(
  Object? value,
  String field,
  int max,
  int length,
) {
  if (value is! Map<String, dynamic> || value.length > max) {
    throw EduPluginInvalid(field, '键值项数不能超过$max');
  }
  return Map.unmodifiable(
    value.map(
      (key, value) => MapEntry(
        _text(key, field, length, min: 0),
        _text(value, '$field.$key', length, min: 0),
      ),
    ),
  );
}

class EduPluginPackage {
  const EduPluginPackage({
    required this.manifest,
    required this.script,
    required this.digest,
    required this.bytes,
  });
  final EduPluginManifest manifest;
  final String script;
  final String digest;
  final Uint8List bytes;
}

class InstalledEduPlugin {
  const InstalledEduPlugin({
    required this.package,
    required this.installedAt,
    this.source = EduPluginSource.local,
  });
  final EduPluginPackage package;
  final DateTime installedAt;
  final EduPluginSource source;
  bool get unreviewed => source == EduPluginSource.local;
}

class EduPluginStoredFile {
  const EduPluginStoredFile(this.bytes, this.installedAt);
  final List<int> bytes;
  final DateTime installedAt;
}

abstract interface class EduPluginStorage {
  Future<List<EduPluginStoredFile>> load();
  Future<void> save(InstalledEduPlugin plugin);
  Future<void> remove(String id);
}

typedef EduPluginReader = EduPluginPackage Function(List<int> bytes);
typedef EduPluginChecker = Future<void> Function(EduPluginPackage plugin);

class EduPluginAction {
  const EduPluginAction({this.plugin, this.error, this.accountsUsing = 0});
  final InstalledEduPlugin? plugin;
  final String? error;
  final int accountsUsing;
  bool get ok => error == null;
}

class EduPluginLog {
  const EduPluginLog(this.at, this.level, this.message);
  final DateTime at;
  final String level;
  final String message;
}
