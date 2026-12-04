part of 'edu_plugin.dart';

const eduCatalogPayloadLimit = 1024 * 1024;
const eduCatalogEnvelopeLimit = (eduCatalogPayloadLimit * 4 + 2) ~/ 3 + 4096;
const eduCatalogPluginLimit = 200;
const eduCatalogSchoolLimit = 3000;
const eduSignedInstallLimit = 20;
final eduPackageFileName = RegExp(r'^[a-z0-9][a-z0-9._-]{0,99}\.sxdedu$');

class EduCatalogPlugin {
  EduCatalogPlugin._(
    this.id,
    this.version,
    this.apiVersion,
    this.minAppBuild,
    this.name,
    this.systemName,
    this.description,
    this.file,
    this.size,
    this.sha256,
    this.maintainers,
    this.withdrawn,
  );
  final String id, name, systemName, description, file, sha256;
  final EduPluginVersion version;
  final int apiVersion, minAppBuild, size;
  final List<String> maintainers;
  final bool withdrawn;
  bool compatible(int build) => apiVersion == 1 && minAppBuild <= build;

  static EduCatalogPlugin parse(Object? value, String path) {
    final map = _object(value, path, {
      'id',
      'version',
      'apiVersion',
      'minAppBuild',
      'name',
      'systemName',
      'description',
      'file',
      'size',
      'sha256',
      'maintainers',
      'withdrawn',
    });
    String text(String key, int max, {int min = 1, RegExp? pattern}) =>
        _text(map[key], '$path.$key', max, min: min, pattern: pattern);
    final id = text(
      'id',
      64,
      pattern: RegExp(r'^[a-z][a-z0-9]*(\.[a-z][a-z0-9-]*){1,4}$'),
    );
    if (id.startsWith('builtin.')) {
      throw EduPluginInvalid('$path.id', '不能使用 builtin. 前缀');
    }
    if (map.containsKey('withdrawn') && map['withdrawn'] is! bool) {
      throw EduPluginInvalid('$path.withdrawn', '必须是布尔值');
    }
    final names = _list(map['maintainers'], '$path.maintainers', 5, min: 1);
    return EduCatalogPlugin._(
      id,
      EduPluginVersion.parse(map['version'], '$path.version'),
      _integer(map['apiVersion'], '$path.apiVersion', min: 1),
      _integer(map['minAppBuild'], '$path.minAppBuild'),
      text('name', 40),
      text('systemName', 20),
      text('description', 200, min: 0),
      text('file', 107, pattern: eduPackageFileName),
      _integer(map['size'], '$path.size', min: 1, max: eduPluginPackageLimit),
      text('sha256', 64, pattern: RegExp(r'^[0-9a-f]{64}$')),
      List.unmodifiable([
        for (final (i, name) in names.indexed)
          _text(name, '$path.maintainers[$i]', eduPluginManifestLimit),
      ]),
      map['withdrawn'] == true,
    );
  }
}

class EduCatalogSchool {
  const EduCatalogSchool(this.profile, this.initials);
  final SchoolProfile profile;
  final String? initials;

  Map<String, Object?> toJson() => {
    'id': profile.id,
    'name': profile.name,
    'adapterId': profile.adapterId,
    'origin': profile.origin,
    'options': profile.options.map(
      (key, value) => MapEntry(key, value.toString()),
    ),
    'aliases': profile.aliases,
    if (initials != null) 'initials': initials,
  };

  static EduCatalogSchool parse(
    Object? value,
    String path,
    Set<String> currentPlugins,
  ) {
    final map = _object(value, path, {
      'id',
      'name',
      'aliases',
      'initials',
      'adapterId',
      'origin',
      'options',
    });
    final adapter = _text(map['adapterId'], '$path.adapterId', 64);
    final builtin = adapter == 'builtin.kingo';
    if (!builtin && !currentPlugins.contains(adapter)) {
      throw EduPluginInvalid('$path.adapterId', '找不到当前适配');
    }
    final prefix = builtin ? 'catalog:' : '$adapter:';
    final id = _text(map['id'], '$path.id', 105);
    if (!id.startsWith(prefix) ||
        !RegExp(r'^[a-z0-9-]{1,40}$').hasMatch(id.substring(prefix.length))) {
      throw EduPluginInvalid('$path.id', '学校编号不符合规范');
    }
    final aliases = _list(map['aliases'], '$path.aliases', 10);
    final raw = _stringMap(map['options'], '$path.options', 32, 200);
    final options = <String, Object?>{...raw};
    if (builtin) {
      for (final entry in raw.entries) {
        final field = '$path.options.${entry.key}';
        switch (entry.key) {
          case 'dataQuota':
          case 'dataWindowMs':
            final number = int.tryParse(entry.value);
            final quota = entry.key == 'dataQuota';
            if (number == null ||
                number.toString() != entry.value ||
                number < (quota ? 1 : 1000) ||
                number > (quota ? 100 : 600000)) {
              throw EduPluginInvalid(field, '配额或窗口超出范围');
            }
            options[entry.key] = number;
          case 'userAgent':
          case 'bellsSchoolName':
            if (entry.value.trim().isEmpty ||
                RegExp(r'[\x00-\x1f\x7f]').hasMatch(entry.value)) {
              throw EduPluginInvalid(field, '内容为空或含有控制字符');
            }
          default:
            throw EduPluginInvalid(field, '青果不认识这个选项');
        }
      }
    }
    return EduCatalogSchool(
      SchoolProfile(
        id: id,
        adapterId: adapter,
        name: _text(map['name'], '$path.name', 40),
        aliases: List.unmodifiable([
          for (final (i, alias) in aliases.indexed)
            _text(alias, '$path.aliases[$i]', 40),
        ]),
        origin: _origin(map['origin'], '$path.origin'),
        options: Map.unmodifiable(options),
      ),
      map.containsKey('initials')
          ? _text(
              map['initials'],
              '$path.initials',
              40,
              pattern: RegExp(r'^[a-z]+$'),
            )
          : null,
    );
  }
}

class EduCatalog {
  EduCatalog._(
    this.version,
    this.publishedAt,
    this.plugins,
    this.schools,
    this.current,
  );
  final int version;
  final DateTime publishedAt;
  final List<EduCatalogPlugin> plugins;
  final List<EduCatalogSchool> schools;
  final Map<String, EduCatalogPlugin> current;
  late final Set<String> _withdrawn = {
    for (final item in plugins)
      if (item.withdrawn) '${item.id}:${item.version}',
  };
  bool withdrawn(String id, EduPluginVersion version) =>
      _withdrawn.contains('$id:$version');

  static EduCatalog decode(List<int> bytes) {
    if (bytes.length > eduCatalogPayloadLimit) {
      throw const EduPluginInvalid('catalog', '超过1MiB');
    }
    final Object? json;
    try {
      json = jsonDecode(utf8.decode(bytes));
    } on FormatException {
      throw const EduPluginInvalid('catalog', '必须是有效的 UTF-8 JSON');
    }
    final map = _object(json, 'catalog', {
      'format',
      'version',
      'publishedAt',
      'plugins',
      'schools',
    });
    _integer(map['format'], 'format', min: 1, max: 1);
    final version = _integer(map['version'], 'version', min: 1);
    final time = _text(map['publishedAt'], 'publishedAt', 40);
    final date = DateTime.tryParse(time);
    if (date == null ||
        !RegExp(r'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?Z$')
            .hasMatch(time) ||
        !time.startsWith(date.toIso8601String().substring(0, 19))) {
      throw const EduPluginInvalid('publishedAt', '必须是 UTC 的 ISO 时刻');
    }
    final plugins = <EduCatalogPlugin>[],
        current = <String, EduCatalogPlugin>{},
        versions = <String>{};
    for (final (i, value) in _list(
      map['plugins'],
      'plugins',
      eduCatalogPluginLimit,
    ).indexed) {
      final item = EduCatalogPlugin.parse(value, 'plugins[$i]');
      if (!versions.add('${item.id}:${item.version}')) {
        throw EduPluginInvalid('plugins[$i].version', '插件版本重复');
      }
      if (!item.withdrawn) {
        if (current.containsKey(item.id)) {
          throw EduPluginInvalid('plugins[$i].id', '插件有多个当前版本');
        }
        current[item.id] = item;
      }
      plugins.add(item);
    }
    final schools = <EduCatalogSchool>[],
        ids = <String>{},
        active = current.keys.toSet();
    for (final (i, value) in _list(
      map['schools'],
      'schools',
      eduCatalogSchoolLimit,
    ).indexed) {
      final school = EduCatalogSchool.parse(value, 'schools[$i]', active);
      if (!ids.add(school.profile.id)) {
        throw EduPluginInvalid('schools[$i].id', '学校编号重复');
      }
      schools.add(school);
    }
    return EduCatalog._(
      version,
      date,
      List.unmodifiable(plugins),
      List.unmodifiable(schools),
      Map.unmodifiable(current),
    );
  }
}

class EduCatalogCopy {
  const EduCatalogCopy(this.catalog, this.envelope);
  final EduCatalog catalog;
  final Uint8List envelope;
}

abstract interface class EduDistributionSource {
  Future<EduCatalogCopy> verify(Uint8List envelope);
  Future<({EduCatalogCopy? copy, String? etag})> refresh(String? etag);
  Future<Uint8List> download(
    EduCatalogPlugin plugin, {
    required Future<void> cancel,
    required void Function(int) progress,
  });
}

class EduPluginScope {
  const EduPluginScope(this.addresses, this.cookies);
  factory EduPluginScope.of(EduPluginManifest manifest) => EduPluginScope({
    for (final rule in manifest.network) (rule.origin, rule.pathPrefix),
  }, manifest.readCookies);
  final Set<(String, String)> addresses;
  final Set<String> cookies;
  EduPluginScope difference(EduPluginScope allowed) => EduPluginScope({
    for (final address in addresses)
      if (!allowed.addresses.any(
        (a) => a.$1 == address.$1 && matchesEduPathPrefix(address.$2, a.$2),
      ))
        address,
  }, cookies.difference(allowed.cookies));
  bool get isEmpty => addresses.isEmpty && cookies.isEmpty;
  Map<String, Object?> toJson() => {
    'addresses': [
      for (final a in addresses) [a.$1, a.$2],
    ],
    'cookies': cookies.toList(),
  };
  factory EduPluginScope.fromJson(Object? json) {
    if (json
        case {
          'addresses': final List<Object?> addresses,
          'cookies': final List<Object?> cookies,
        }
        when addresses.length <= 32 && cookies.length <= 8) {
      final set = <(String, String)>{};
      for (final a in addresses) {
        if (a case [final String origin, final String prefix]) {
          set.add((origin, prefix));
        } else {
          throw const FormatException('scope');
        }
      }
      return EduPluginScope(set, cookies.cast<String>().toSet());
    }
    throw const FormatException('scope');
  }
}

class EduPluginNotice {
  const EduPluginNotice(
    this.id,
    this.digest,
    this.scope,
    this.added,
    this.maintainers,
    this.reviewed,
  );
  final String id, digest;
  final EduPluginScope scope, added;
  final List<String> maintainers;
  final bool reviewed;
}

class EduSignedVersions {
  const EduSignedVersions(this.current, this.previous);
  final InstalledEduPlugin current;
  final InstalledEduPlugin? previous;
}

typedef EduCachedCatalog = ({
  Uint8List? bytes,
  String? etag,
  DateTime? checkedAt,
});

abstract interface class EduDistributionStorage {
  Future<EduCachedCatalog> catalog();
  Future<void> saveCatalog(EduCachedCatalog catalog);
  Future<Uint8List?> snapshot();
  Future<List<EduCatalogSchool>> retainedSchools(
    Set<String> bound, {
    required bool prune,
  });
  Future<void> retainSchool(EduCatalogSchool school);
  Future<EduPluginNotice?> candidate(String id);
  Future<void> saveCandidate(String id, EduPluginNotice? notice);
  Future<List<EduSignedVersions>> versions(EduPluginReader read);
  Future<void> saveVersions(EduSignedVersions versions);
  Future<void> removeVersions(String id);
  Future<EduPluginScope?> consent(String id);
  Future<void> saveConsent(String id, EduPluginScope? scope);
}
