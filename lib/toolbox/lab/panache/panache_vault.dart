import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/toolbox/lab/panache/panache_models.dart';

// 默认的开发者自建 Panache 服务地址与令牌只在构建期经 --dart-define 注入（发版流水线取 release 环境机密），
// 不进公开仓库；未注入的开源自编译包可在模块「服务设置」里填入自己的 Panache 地址与令牌使用。
const panacheDefaultUrl = String.fromEnvironment('SUPERXD_PANACHE_URL');
const panacheDefaultToken = String.fromEnvironment('SUPERXD_PANACHE_TOKEN');

class PanacheEndpoint {
  const PanacheEndpoint({required this.origin, required this.token, required this.custom});
  final Uri origin;
  final String token;
  final bool custom;

  String get originHeader => origin.origin;

  Uri resolve(String apiPath) => origin.replace(path: apiPath, query: null, fragment: null);
}

// [人工决策-2026-12-24 17:20:00] 自托管可使用 HTTP 和局域网地址，只接受服务源站。
Uri parsePanacheOrigin(String raw) {
  final trimmed = raw.trim().replaceFirst(RegExp(r'/+$'), '');
  if (trimmed.isEmpty || trimmed.length > 512) {
    throw const PanacheException(PanacheFailure.invalidParameter, '请填写完整的服务地址');
  }
  final uri = Uri.tryParse(trimmed);
  if (uri == null || !uri.hasAuthority || uri.host.isEmpty || uri.userInfo.isNotEmpty ||
      trimmed.contains(RegExp(r'[\s@\\]'))) {
    throw const PanacheException(PanacheFailure.invalidParameter, '服务地址格式不正确');
  }
  if (uri.path.isNotEmpty || uri.hasQuery || uri.hasFragment) {
    throw const PanacheException(PanacheFailure.invalidParameter, '服务地址只需写到域名或端口，不要带路径');
  }
  if (!uri.isScheme('http') && !uri.isScheme('https')) {
    throw const PanacheException(PanacheFailure.invalidParameter, '服务地址须以 http:// 或 https:// 开头');
  }
  try {
    if (uri.port >= 1 && uri.port <= 65535) return uri;
  } on FormatException {
    // 超长数字可能在读取端口时才解析失败。
  }
  throw const PanacheException(PanacheFailure.invalidParameter, '服务端口须在 1 到 65535 之间');
}

PanacheEndpoint? buildDefaultPanacheEndpoint({
  String url = panacheDefaultUrl,
  String token = panacheDefaultToken,
}) {
  if (url.trim().isEmpty || token.trim().isEmpty) return null;
  try {
    return PanacheEndpoint(origin: parsePanacheOrigin(url), token: token.trim(), custom: false);
  } on PanacheException catch (error) {
    campusLog('[Panache] action=default_endpoint errorType=${error.failure}');
    return null;
  }
}

class PanacheCustomConfig {
  const PanacheCustomConfig({required this.url, required this.token});
  final String url;
  final String token;

  PanacheEndpoint toEndpoint() => PanacheEndpoint(
    origin: parsePanacheOrigin(url),
    token: token.trim(),
    custom: true,
  );
}

// 用户自定义的 Panache 服务器地址与访问令牌只进系统安全存储（命名空间 superxd_panache，排除出云备份与换机迁移）。
abstract interface class PanacheVault {
  Future<PanacheCustomConfig?> load();
  Future<void> save(PanacheCustomConfig config);
  Future<void> deleteAll();
}

String encodePanacheVault(PanacheCustomConfig config) => jsonEncode({
  'url': config.url,
  'token': config.token,
});

PanacheCustomConfig? decodePanacheVault(String? raw) {
  if (raw == null || raw.isEmpty) return null;
  try {
    final json = jsonDecode(raw);
    if (json is! Map || json['url'] is! String || json['token'] is! String) return null;
    final url = (json['url'] as String).trim();
    final token = (json['token'] as String).trim();
    if (url.isEmpty || token.isEmpty) return null;
    parsePanacheOrigin(url);
    return PanacheCustomConfig(url: url, token: token);
  } on Object catch (error, stack) {
    campusLog('[Panache] action=read_vault errorType=${error.runtimeType}\n$stack');
    return null;
  }
}

class SecurePanacheVault implements PanacheVault {
  SecurePanacheVault()
    : _storage = const FlutterSecureStorage(
        aOptions: AndroidOptions(storageNamespace: 'superxd_panache', resetOnError: false),
        iOptions: IOSOptions(accountName: 'superxd_panache', accessibility: KeychainAccessibility.first_unlock_this_device),
      );

  final FlutterSecureStorage _storage;
  static const _key = 'custom_server';

  @override
  Future<PanacheCustomConfig?> load() async => decodePanacheVault(await _storage.read(key: _key));

  @override
  Future<void> save(PanacheCustomConfig config) => _storage.write(key: _key, value: encodePanacheVault(config));

  @override
  Future<void> deleteAll() => _storage.deleteAll();
}

class MemoryPanacheVault implements PanacheVault {
  String? raw;

  @override
  Future<PanacheCustomConfig?> load() async => decodePanacheVault(raw);

  @override
  Future<void> save(PanacheCustomConfig config) async => raw = encodePanacheVault(config);

  @override
  Future<void> deleteAll() async => raw = null;
}
