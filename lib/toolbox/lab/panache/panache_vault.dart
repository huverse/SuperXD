import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'package:superxd/domain/campus_http.dart';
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

  String get originHeader => origin.hasPort &&
          !((origin.scheme == 'https' && origin.port == 443) || (origin.scheme == 'http' && origin.port == 80))
      ? '${origin.scheme}://${origin.host}:${origin.port}'
      : '${origin.scheme}://${origin.host}';

  Uri resolve(String apiPath) => origin.replace(path: apiPath, query: null, fragment: null);
}

// 校验并规范化 Panache 服务地址：公网只接受 HTTPS（可带非标准端口，如 8443）；
// 本机回环 127.0.0.1/localhost 放行 HTTP（供开发调试或 SSH 隧道使用），拒绝内网其他地址、凭据与路径。
Uri parsePanacheOrigin(String raw) {
  final trimmed = raw.trim().replaceFirst(RegExp(r'/+$'), '');
  if (trimmed.isEmpty || trimmed.length > 512) {
    throw const PanacheException(PanacheFailure.invalidParameter, '请填写完整的服务地址');
  }
  final uri = Uri.tryParse(trimmed);
  if (uri == null || !uri.hasAuthority || uri.host.isEmpty || uri.userInfo.isNotEmpty) {
    throw const PanacheException(PanacheFailure.invalidParameter, '服务地址格式不正确');
  }
  if (uri.path.isNotEmpty || uri.hasQuery || uri.hasFragment) {
    throw const PanacheException(PanacheFailure.invalidParameter, '服务地址只需写到域名或端口，不要带路径');
  }
  final host = uri.host.toLowerCase().replaceFirst(RegExp(r'\.$'), '');
  final loopback = host == '127.0.0.1' || host == 'localhost';
  if (loopback) {
    if (uri.scheme != 'http' && uri.scheme != 'https') {
      throw const PanacheException(PanacheFailure.invalidParameter, '服务地址须以 https:// 开头');
    }
    return uri;
  }
  if (uri.scheme != 'https') {
    throw const PanacheException(PanacheFailure.invalidParameter, '远程服务须使用 https:// 地址');
  }
  final address = InternetAddress.tryParse(host);
  if ((address == null && !host.contains('.')) ||
      host.endsWith('.localhost') ||
      host.endsWith('.local') ||
      host.endsWith('.internal') ||
      (address != null && !campusPublicAddress(address))) {
    throw const PanacheException(PanacheFailure.invalidParameter, '不支持内网地址');
  }
  return uri;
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
