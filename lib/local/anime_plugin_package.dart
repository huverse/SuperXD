// [人工决策-2026-12-23 19:05:06] 签名扩展允许脚本或声明式规则，二者互斥。
import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:superxd/domain/anime_kazumi_rule.dart';
import 'package:superxd/domain/manga_remote_models.dart' show validMangaDnsHost, validMangaHttpAuthority;
import 'package:superxd/local/anime_public_suffixes.dart';

const animePluginByteLimit = 1 << 20;
const animePluginIconByteLimit = 128 << 10;
const _expandedLimit = 2 << 20;
const _limits = {
  'manifest.json': 64 << 10,
  'LICENSE': _expandedLimit,
  'index.js': animePluginByteLimit,
  'rule.json': 256 << 10,
  'icon.png': animePluginIconByteLimit,
  'icon.webp': animePluginIconByteLimit,
};
const _invalid = FormatException('动漫扩展包无效');
const _ratings = ['everyone', 'teen', 'mature', 'adults'];
const _capabilities = {'search', 'detail', 'episodes', 'resolve', 'danmaku', 'routes'};
final _id = RegExp(r'^[a-zA-Z0-9_-]+(?:\.[a-zA-Z0-9_-]+)*$');
final _lang = RegExp(r'^[a-zA-Z]{2,8}(?:-[a-zA-Z0-9]{1,8})*$');
final _unsafe = RegExp(r'[\x00-\x1f\x7f-\x9f\u2028-\u202e\u2066-\u2069]');
final _unsafePath = RegExp(
  r'%(?![a-f0-9]{2})|%(?:0[\da-f]|1[\da-f]|25|2e|2f|3b|3f|5c|7f)|(?:^|/)\.{1,2}(?:/|$)|[;\\]|//',
  caseSensitive: false,
);
final _headerName = RegExp(r'^[a-z0-9][a-z0-9_-]{0,47}$');
const _overrides = {
  '_method',
  'x-http-method-override',
  'x-http-method',
  'x-method-override',
  'x-original-url',
  'x-rewrite-url',
};

bool _safeQuery(Uri uri, {bool probe = false}) {
  if (!uri.hasQuery) return true;
  try {
    for (final key in uri.queryParameters.keys) {
      final field = key.toLowerCase();
      if (_overrides.contains(field) || probe && animeSensitiveHeader(field)) return false;
    }
    return true;
  } on FormatException {
    return false;
  }
}

const _forbiddenHeaders = {
  ..._overrides,
  'host',
  'connection',
  'keep-alive',
  'te',
  'trailer',
  'transfer-encoding',
  'upgrade',
  'content-length',
  'expect',
  'forwarded',
  'via',
  'accept-encoding',
  'x-real-ip',
  'true-client-ip',
  'cf-connecting-ip',
};

/// [人工决策-2026-12-24 17:20:00] 两轨允许公开头与本站 Cookie。
/// 入参为小写头名，签名扩展还须逐跳命中清单声明的头、方法和路径。
bool animePluginHeaderAllowed(String name, [Object? value]) =>
    animePublishableHeader(name, value) ||
    _headerName.hasMatch(name) &&
        (name == 'cookie' || !animeSensitiveHeader(name)) &&
        !_forbiddenHeaders.contains(name) &&
        !name.startsWith('proxy-') &&
        !name.startsWith('sec-') &&
        !name.startsWith('x-forwarded-');

bool validAnimePluginId(String id) => id.length <= 96 && _id.hasMatch(id);

String _text(Object? value, int limit) {
  if (value is! String || value.isEmpty || value.length > limit || value.trim() != value || _unsafe.hasMatch(value)) {
    throw _invalid;
  }
  return value;
}

int _integer(Object? value, {int min = 1, int max = 0x7fffffff}) {
  if (value is! int || value < min || value > max) throw _invalid;
  return value;
}

Map<String, Object?> _map(Object? value, Set<String> fields) {
  if (value is! Map<String, Object?> || !fields.containsAll(value.keys)) {
    throw _invalid;
  }
  return value;
}

List<Object?> _list(Object? value, int max, {int min = 0}) {
  if (value is! List<Object?> || value.length < min || value.length > max) {
    throw _invalid;
  }
  return value;
}

Set<String> _set(Object? value, int max, {int min = 1}) {
  final values = _list(value, max, min: min);
  final items = {for (final item in values) _text(item, 48)};
  if (items.length != values.length) throw _invalid;
  return Set.unmodifiable(items);
}

// [人工决策-2026-12-24 17:20:00] 按实际公共后缀和共享平台判定通配根，
// 允许 example.tv 等单段国家及地区顶级域下的独立站点。
bool _wildcardHost(String host) {
  const shared = {'amazonaws.com', 'wordpress.com', 'windows.net', 'tumblr.com', 'readthedocs.org', 'railway.app'};
  return !shared.contains(host) && !shared.contains(host.substring(host.indexOf('.') + 1)) && !animeSharedDomain(host);
}

bool _validHost(String host) =>
    validMangaDnsHost(host) &&
    host.contains('.') &&
    !const {'local', 'lan', 'localhost', 'internal', 'localdomain', 'home', 'arpa'}.contains(host.split('.').last);

final class AnimePluginNetworkRule {
  const AnimePluginNetworkRule._(
    this.origin,
    this.pathPrefix,
    this.methods,
    this.allowedHeaders,
    this.includeSubdomains,
  );

  final Uri origin;
  final String pathPrefix;
  final Set<String> methods, allowedHeaders;
  final bool includeSubdomains;

  factory AnimePluginNetworkRule._parse(Object? raw) {
    final data = _map(raw, const {'origin', 'pathPrefix', 'methods', 'allowedHeaders', 'includeSubdomains'});
    final address = _text(data['origin'], 320);
    final origin = Uri.tryParse(address);
    final wildcard = data['includeSubdomains'] ?? false;
    final prefix = _text(data['pathPrefix'], 512);
    final methods = _set(data['methods'], 2);
    final declared = _set(data['allowedHeaders'] ?? const [], 16, min: 0);
    final headers = Set<String>.unmodifiable(declared.map((name) => name.toLowerCase()));
    if (origin == null ||
        !origin.isScheme('https') ||
        !_validHost(origin.host) ||
        origin.port < 1 ||
        origin.port > 65535 ||
        !RegExp(r'^https://[A-Za-z0-9.-]+(?::\d{1,5})?/?$').hasMatch(address) ||
        wildcard is! bool ||
        wildcard && !_wildcardHost(origin.host) ||
        !prefix.startsWith('/') ||
        _unsafePath.hasMatch(prefix) ||
        Uri(path: prefix).path != prefix ||
        !const {'GET', 'POST'}.containsAll(methods)) {
      throw _invalid;
    }
    if (headers.length != declared.length || !headers.every(animePluginHeaderAllowed)) throw _invalid;
    return AnimePluginNetworkRule._(Uri.parse(origin.origin), prefix, methods, headers, wildcard);
  }

  bool _coversPath(String path) =>
      path == pathPrefix || path.startsWith(pathPrefix.endsWith('/') ? pathPrefix : '$pathPrefix/');

  bool _coversOrigin(Uri uri) =>
      uri.port == origin.port &&
      (uri.host == origin.host || includeSubdomains && _validHost(uri.host) && uri.host.endsWith('.${origin.host}'));

  bool allows(Uri uri, String method) =>
      uri.isScheme('https') &&
      uri.hasAuthority &&
      uri.userInfo.isEmpty &&
      !uri.hasFragment &&
      methods.contains(method) &&
      _coversOrigin(uri) &&
      _safeQuery(uri) &&
      !_unsafePath.hasMatch(uri.path) &&
      _coversPath(uri.path.isEmpty ? '/' : uri.path);

  bool _covers(AnimePluginNetworkRule other) =>
      _coversOrigin(other.origin) &&
      (includeSubdomains || !other.includeSubdomains) &&
      _coversPath(other.pathPrefix) &&
      methods.containsAll(other.methods) &&
      allowedHeaders.containsAll(other.allowedHeaders);
}

final class AnimePluginRoute {
  const AnimePluginRoute._(this.id, this.name, this.url);
  final String id, name;
  final Uri url;
}

final class AnimePluginManifest {
  const AnimePluginManifest._({
    required this.id,
    required this.name,
    required this.version,
    required this.minAppBuild,
    required this.lang,
    required this.mode,
    required this.maxContentRating,
    required this.network,
    required this.capabilities,
    required this.routes,
    required this.changelog,
    required this.pacing,
  });

  final String id, name, lang, mode, maxContentRating, changelog;
  final int version, minAppBuild;
  final List<AnimePluginNetworkRule> network;
  final Set<String> capabilities;
  final List<AnimePluginRoute> routes;
  final ({int requests, Duration window}) pacing;

  factory AnimePluginManifest.decode(Object? value) {
    final data = _map(value, const {
      'id',
      'name',
      'version',
      'minAppBuild',
      'lang',
      'mode',
      'maxContentRating',
      'network',
      'capabilities',
      'routes',
      'changelog',
      'pacing',
    });
    final id = _text(data['id'], 96);
    final lang = _text(data['lang'], 32);
    final mode = _text(data['mode'], 16);
    final rating = _text(data['maxContentRating'], 16);
    final capabilities = _set(data['capabilities'], _capabilities.length);
    final network = _list(data['network'], 32, min: 1).map(AnimePluginNetworkRule._parse).toList();
    final changes = data['changelog'] ?? '';
    final pace = _map(data['pacing'] ?? const <String, Object?>{}, const {'requests', 'windowMs'});
    if (!validAnimePluginId(id) ||
        !_lang.hasMatch(lang) ||
        !const {'script', 'declarative'}.contains(mode) ||
        !_ratings.contains(rating) ||
        !_capabilities.containsAll(capabilities) ||
        changes is! String ||
        changes.length > 4096 ||
        _unsafe.hasMatch(changes.replaceAll('\n', ''))) {
      throw _invalid;
    }
    final routes = <AnimePluginRoute>[];
    final seen = <String>{};
    for (final raw in _list(data['routes'] ?? const [], 16)) {
      final item = _map(raw, const {'id', 'name', 'url'});
      final key = _text(item['id'], 96);
      final address = _text(item['url'], 2048);
      final url = Uri.tryParse(address);
      if (!capabilities.contains('routes') ||
          !validAnimePluginId(key) ||
          !seen.add(key) ||
          url == null ||
          !validMangaHttpAuthority(address) ||
          !_safeQuery(url, probe: true) ||
          address.contains(RegExp(r'[\\\s]')) ||
          !network.any((rule) => rule.allows(url, 'GET'))) {
        throw _invalid;
      }
      routes.add(AnimePluginRoute._(key, _text(item['name'], 80), url));
    }
    return AnimePluginManifest._(
      id: id,
      name: _text(data['name'], 80),
      version: _integer(data['version']),
      minAppBuild: _integer(data['minAppBuild'], min: 0),
      lang: lang,
      mode: mode,
      maxContentRating: rating,
      network: List.unmodifiable(network),
      capabilities: capabilities,
      routes: List.unmodifiable(routes),
      changelog: changes,
      pacing: (
        requests: _integer(pace['requests'] ?? 4, max: 20),
        window: Duration(milliseconds: _integer(pace['windowMs'] ?? 1000, min: 1000, max: 60000)),
      ),
    );
  }

  /// 每跳只合并同一地址和方法命中的请求头，不继承其他路径或上个重定向的授权。
  bool allows(Uri uri, String method, [Map<String, String> headers = const {}]) {
    if (headers.length > 20 || uri.toString().length > 8192) return false;
    final rules = network.where((rule) => rule.allows(uri, method)).toList();
    if (rules.isEmpty) return false;
    final seen = <String>{};
    for (final entry in headers.entries) {
      final key = entry.key.toLowerCase();
      if (!seen.add(key) ||
          !rules.any((rule) => rule.allowedHeaders.contains(key)) ||
          entry.value.length > (key == 'cookie' ? 8192 : 2048) ||
          _unsafe.hasMatch(entry.value)) {
        return false;
      }
    }
    return true;
  }

  bool expandsPermissions(AnimePluginManifest previous) =>
      id != previous.id ||
      mode != previous.mode ||
      _ratings.indexOf(maxContentRating) > _ratings.indexOf(previous.maxContentRating) ||
      pacing.requests > previous.pacing.requests ||
      pacing.window < previous.pacing.window ||
      !previous.capabilities.containsAll(capabilities) ||
      network.any((next) => !previous.network.any((old) => old._covers(next)));
}

final class AnimePluginPackage {
  const AnimePluginPackage._({
    required this.manifest,
    required this.script,
    required this.rule,
    required this.license,
    required this.sha256,
    required this.bytes,
    required this.iconBytes,
    required this.iconExtension,
  });

  final AnimePluginManifest manifest;
  final String? script, iconExtension;
  final AnimeKazumiRule? rule;
  final String license, sha256;
  final Uint8List bytes;
  final Uint8List? iconBytes;
}

/// 只接受 PNG 或 WebP 的静态容器。与漫画图标限制相同，单边最多 1024 像素。
String? animePluginIconExtension(Uint8List bytes) {
  final length = bytes.length;
  if (length < 20 || length > animePluginIconByteLimit) return null;
  final data = ByteData.sublistView(bytes);
  bool validSize(int width, int height) => width > 0 && width <= 1024 && height > 0 && height <= 1024;
  if (data.getUint32(0) == 0x89504e47 && data.getUint32(4) == 0x0d0a1a0a) {
    var image = false;
    for (var offset = 8; offset + 12 <= length;) {
      final size = data.getUint32(offset);
      final end = offset + 12 + size;
      final type = data.getUint32(offset + 4);
      if (end > length || getCrc32(Uint8List.sublistView(bytes, offset + 4, end - 4)) != data.getUint32(end - 4)) {
        return null;
      }
      if (type == 0x49484452) {
        if (offset != 8 || size != 13 || !validSize(data.getUint32(16), data.getUint32(20))) return null;
      } else if (offset == 8) {
        return null;
      }
      if (type == 0x6163544c || type == 0x6663544c || type == 0x66644154) {
        return null; // acTL、fcTL、fdAT
      }
      if (type == 0x49444154 && size != 0) image = true; // IDAT
      if (type == 0x49454e44) {
        return image && size == 0 && end == length ? 'png' : null; // IEND
      }
      offset = end;
    }
  }
  if (data.getUint32(0) == 0x52494646 &&
      data.getUint32(4, Endian.little) + 8 == length &&
      data.getUint32(8) == 0x57454250) {
    var image = false;
    for (var offset = 12; offset + 8 <= length;) {
      final type = data.getUint32(offset);
      final size = data.getUint32(offset + 4, Endian.little);
      final end = offset + 8 + size + (size & 1);
      if (end > length || type == 0x414e494d || type == 0x414e4d46) {
        return null; // ANIM、ANMF
      }
      if (type == 0x56503858) {
        // VP8X
        if (offset != 12 || size != 10 || bytes[offset + 8] & 2 != 0) return null;
        final width = (data.getUint32(offset + 12, Endian.little) & 0xffffff) + 1;
        final height = (data.getUint32(offset + 14, Endian.little) >> 8) + 1;
        if (!validSize(width, height)) return null;
      }
      if (type == 0x56503820 || type == 0x5650384c) {
        if (image) return null;
        if (type == 0x56503820) {
          if (size <= 10 || data.getUint32(offset + 10) & 0xffffff != 0x9d012a) return null;
          image = validSize(
            data.getUint16(offset + 14, Endian.little) & 0x3fff,
            data.getUint16(offset + 16, Endian.little) & 0x3fff,
          );
        } else {
          if (size <= 5 || bytes[offset + 8] != 0x2f) return null;
          final dimensions = data.getUint32(offset + 9, Endian.little);
          image = validSize((dimensions & 0x3fff) + 1, ((dimensions >> 14) & 0x3fff) + 1);
        }
        if (!image) return null;
      }
      if (end == length && image) return 'webp';
      offset = end;
    }
  }
  return null;
}

// 扩展只有 3 或 4 个固定名字的小文件。先按原始字节限制单卷目录，拒绝
// ZIP64、改写文件名的额外字段、重叠/隐形条目，再有界展开 STORE 或 DEFLATE。
Map<String, Uint8List> _unpack(Uint8List bytes) {
  final data = ByteData.sublistView(bytes);
  int short(int offset) => data.getUint16(offset, Endian.little);
  int word(int offset) => data.getUint32(offset, Endian.little);
  String name(int start, int size) => ascii.decode(Uint8List.sublistView(bytes, start, start + size));
  void checkExtras(int start, int size) {
    final end = start + size;
    while (start < end) {
      // 扩展时间戳不改变内容语义，其他扩展字段没有授权用途。
      if (short(start) != 0x5455) throw _invalid;
      start += 4 + short(start + 2);
    }
    if (start != end) throw _invalid;
  }

  final end = bytes.length - 22;
  final count = short(end + 10);
  final directory = word(end + 16);
  if (word(end) != 0x06054b50 ||
      word(end + 4) != 0 ||
      short(end + 8) != count ||
      count < 3 ||
      count > 4 ||
      directory + word(end + 12) != end ||
      short(end + 20) != 0) {
    throw _invalid;
  }
  var cursor = directory;
  var remaining = _expandedLimit;
  final files = <String, Uint8List>{};
  final ranges = <({int start, int end})>[];
  for (var i = 0; i < count; i++) {
    final flags = short(cursor + 8);
    final method = short(cursor + 10);
    final crc = word(cursor + 16);
    final packed = word(cursor + 20);
    final size = word(cursor + 24);
    final nameLength = short(cursor + 28);
    final extra = short(cursor + 30);
    final attributes = word(cursor + 38);
    final offset = word(cursor + 42);
    final key = name(cursor + 46, nameLength);
    final limit = _limits[key];
    if (word(cursor) != 0x02014b50 ||
        flags & ~0x080e != 0 ||
        !(method == 0 || method == 8) ||
        method == 0 && size != packed ||
        limit == null ||
        size == 0 ||
        size > limit ||
        size > remaining ||
        packed == 0 ||
        files.containsKey(key) ||
        short(cursor + 32) != 0 ||
        short(cursor + 34) != 0 ||
        attributes & 0x10 != 0 ||
        !const {0, 0x8000}.contains((attributes >> 16) & 0xf000) ||
        word(offset) != 0x04034b50 ||
        short(offset + 6) != flags ||
        short(offset + 8) != method ||
        short(offset + 26) != nameLength ||
        name(offset + 30, nameLength) != key) {
      throw _invalid;
    }
    final localExtra = short(offset + 28);
    checkExtras(cursor + 46 + nameLength, extra);
    checkExtras(offset + 30 + nameLength, localExtra);
    final start = offset + 30 + nameLength + localExtra;
    var stop = start + packed;
    bool matches(int at) => word(at) == crc && word(at + 4) == packed && word(at + 8) == size;
    if (flags & 8 == 0) {
      if (!matches(offset + 14)) throw _invalid;
    } else {
      if (word(offset + 14) != 0 || word(offset + 18) != 0 || word(offset + 22) != 0) {
        throw _invalid;
      }
      if (word(stop) == 0x08074b50) stop += 4;
      if (!matches(stop)) throw _invalid;
      stop += 12;
    }
    if (stop > directory) throw _invalid;
    ranges.add((start: offset, end: stop));
    final body = Uint8List.sublistView(bytes, start, start + packed);
    final content = method == 0
        ? body
        : const ZLibDecoder().decodeBytes(body, raw: true, verify: true, maxOutputSize: size);
    if (content.length != size || getCrc32(content) != crc) throw _invalid;
    files[key] = content;
    remaining -= size;
    cursor += 46 + nameLength + extra;
  }
  if (cursor != end) throw _invalid;
  ranges.sort((a, b) => a.start.compareTo(b.start));
  var next = 0;
  for (final range in ranges) {
    if (range.start != next) throw _invalid;
    next = range.end;
  }
  if (next != directory) throw _invalid;
  return files;
}

AnimePluginPackage parseAnimePluginPackage(List<int> input) {
  if (input.length < 22 || input.length > animePluginByteLimit) throw _invalid;
  final bytes = Uint8List.fromList(input).asUnmodifiableView();
  try {
    final files = _unpack(bytes);
    String read(String name) {
      final content = utf8.decode(files.remove(name)!);
      if (content.trim().isEmpty || content.contains('\x00')) throw _invalid;
      return content;
    }

    final manifest = AnimePluginManifest.decode(jsonDecode(read('manifest.json')));
    final license = read('LICENSE');
    String? script;
    AnimeKazumiRule? rule;
    if (manifest.mode == 'script') {
      script = read('index.js');
    } else {
      rule = AnimeKazumiRule.fromJson(jsonDecode(read('rule.json')) as Map<String, Object?>);
      if (rule.requiresNewerEngine || rule.type != 'anime') throw _invalid;
    }
    Uint8List? icon;
    String? extension;
    if (files.isNotEmpty) {
      final entry = files.entries.single;
      extension = animePluginIconExtension(entry.value);
      if (extension == null || entry.key != 'icon.$extension') throw _invalid;
      icon = Uint8List.fromList(entry.value).asUnmodifiableView();
    }
    return AnimePluginPackage._(
      manifest: manifest,
      script: script,
      rule: rule,
      license: license,
      sha256: sha256.convert(bytes).toString(),
      bytes: bytes,
      iconBytes: icon,
      iconExtension: extension,
    );
  } catch (_) {
    // 解析异常可能带有清单原文、脚本或地址。
    throw _invalid;
  }
}

Object? _ordered(Object? value) => switch (value) {
  Map<String, Object?> map => {for (final key in map.keys.toList()..sort()) key: _ordered(map[key])},
  List<Object?> list => list.map(_ordered).toList(),
  _ => value,
};

/// 固定条目顺序、JSON 键序、时间、权限和存储方式。签名前与设备端走同一个校验入口。
Uint8List packAnimePlugin({
  required Map<String, Object?> manifest,
  required String license,
  String? script,
  Map<String, Object?>? rule,
  Uint8List? icon,
}) {
  final archive = Archive();
  void add(String name, Uint8List data) {
    if (!_limits.containsKey(name) || data.length > _limits[name]!) {
      throw _invalid;
    }
    archive.add(
      ArchiveFile.bytes(name, data)
        ..mode = 0x81a4
        ..compression = CompressionType.none,
    );
  }

  add('manifest.json', utf8.encode(jsonEncode(_ordered(manifest))));
  add('LICENSE', utf8.encode(license));
  if (script != null) add('index.js', utf8.encode(script));
  if (rule != null) add('rule.json', utf8.encode(jsonEncode(_ordered(rule))));
  if (icon != null) add('icon.${animePluginIconExtension(icon)}', icon);
  final bytes = ZipEncoder().encodeBytes(archive, level: 0, modified: DateTime.utc(1980));
  // archive 将 DOS 字段换算成本机时区。与漫画打包器一致，两处都重置为 1980 年元旦。
  final data = ByteData.sublistView(bytes);
  final directory = ZipDirectory()..read(InputMemoryStream(bytes));
  var central = directory.centralDirectoryOffset;
  for (final header in directory.fileHeaders) {
    data.setUint32(header.localHeaderOffset + 10, 0x00210000, Endian.little);
    data.setUint32(central + 12, 0x00210000, Endian.little);
    central += 46 + header.filename.length + (header.extraField?.length ?? 0);
  }
  return parseAnimePluginPackage(bytes).bytes;
}
