import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:cryptography/helpers.dart' show constantTimeBytesEquality;
import 'package:flutter/foundation.dart' show ChangeNotifier;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'package:superxd/domain/anime_sync_models.dart';
import 'package:superxd/domain/campus_crypto.dart';
import 'package:superxd/domain/campus_http.dart' show campusPublicAddress;
import 'package:superxd/domain/manga_remote_models.dart' show validMangaDnsHost, validMangaHttpAuthority;

const _invalid = FormatException('动漫同步安全存储损坏');
const _badConfig = FormatException('请检查 WebDAV 地址、局域网授权和登录信息');

/// 仅把 RFC 1918 或 IPv6 本地分配的 ULA 字面量作为可授权的局域网。
/// 排除回环、链路本地、代理 fake-ip 段（见 campusPublicPeer）与可重新解析的主机名。
bool _lanAddress(InternetAddress address) {
  final bytes = address.rawAddress;
  if (bytes.length == 16) return bytes[0] == 0xfd;
  return bytes[0] == 10 || bytes[0] == 172 && bytes[1] >= 16 && bytes[1] <= 31 || bytes[0] == 192 && bytes[1] == 168;
}

final class AnimeWebDavConfig {
  const AnimeWebDavConfig({
    required this.endpointUrl,
    this.username = '',
    this.password = '',
    this.allowWeakEtag = false,
    this.lanConsentOrigin,
  });

  final String endpointUrl;
  final String username;
  final String password;
  final bool allowWeakEtag;
  final String? lanConsentOrigin;

  void validate() {
    endpointUri;
  }

  bool get isLan {
    validate();
    return lanConsentOrigin != null;
  }

  Uri get collectionUri => endpointUri.resolve('SuperXD/anime/');

  /// 禁止 Uri 先把穿越、反斜线或空用户归一化。基址可包含反向代理的目录。
  Uri get endpointUri {
    try {
      final raw = endpointUrl;
      if (raw.length > 2048 ||
          RegExp(r'[\s\\?#\x00-\x1f\x7f]|%(?:25|2f|5c)', caseSensitive: false).hasMatch(raw) ||
          !validMangaHttpAuthority(raw) ||
          username.length > 1024 ||
          username.contains(':') ||
          username.trim().isEmpty && (username.isNotEmpty || password.isNotEmpty) ||
          password.length > 16384 ||
          RegExp(r'[\x00-\x1f\x7f]').hasMatch(username + password)) {
        throw _badConfig;
      }
      final path = Uri.decodeComponent(raw.substring(raw.indexOf('://') + 3));
      if (path.contains('//') ||
          path.split('/').any((part) => part == '.' || part == '..') ||
          RegExp(r'[\\?#\x00-\x1f\x7f]').hasMatch(path)) {
        throw _badConfig;
      }
      final uri = Uri.parse(raw);
      if (uri.port < 1 || uri.port > 65535 || uri.userInfo.isNotEmpty || uri.hasQuery || uri.hasFragment) {
        throw _badConfig;
      }
      final host = uri.host;
      final address = InternetAddress.tryParse(host);
      if (address != null && _lanAddress(address)) {
        if (lanConsentOrigin != uri.origin) throw _badConfig;
      } else {
        if (uri.scheme != 'https' || lanConsentOrigin != null) throw _badConfig;
        if (address != null) {
          if (!campusPublicAddress(address)) throw _badConfig;
        } else if (!host.contains('.') ||
            !validMangaDnsHost(host) ||
            const {'localhost', 'local', 'localdomain', 'internal', 'lan', 'home', 'arpa'}.contains(host.split('.').last)) {
          throw _badConfig;
        }
      }
      return uri.path.endsWith('/') ? uri : uri.replace(path: '${uri.path}/');
    } catch (_, stack) {
      Error.throwWithStackTrace(_badConfig, stack);
    }
  }
}

/// 恢复码可从密钥无损重建，安全存储只需一份秘密。指纹与校验和独立分域。
final class AnimeSyncKey {
  AnimeSyncKey._(Uint8List bytes, this.createdAt)
    : key = bytes.asUnmodifiableView(),
      fingerprint = _digest('fp', bytes).toString().substring(0, 16);

  factory AnimeSyncKey.generate() => AnimeSyncKey._(secureRandomBytes(32), DateTime.now().toUtc());

  factory AnimeSyncKey.fromBytes(Uint8List bytes, DateTime createdAt) {
    if (bytes.length != 32 || !createdAt.isUtc) throw const FormatException('动漫同步密钥格式错误');
    return AnimeSyncKey._(Uint8List.fromList(bytes), createdAt);
  }

  final Uint8List key;
  final DateTime createdAt;
  final String fingerprint;

  static Digest _digest(String purpose, Uint8List bytes) => sha256.convert([...ascii.encode('SXD1-anime-key-$purpose\n'), ...bytes]);

  String get recoveryCode {
    final text = base64UrlNoPad([...key, ..._digest('check', key).bytes.take(4)]);
    return 'SXDA${[for (var i = 0; i < text.length; i += 4) '-${text.substring(i, i + 4)}'].join()}';
  }

  factory AnimeSyncKey.parse(String recoveryCode) {
    const error = FormatException('恢复码格式错误或校验失败');
    if (recoveryCode.length != 64 || !recoveryCode.startsWith('SXDA-')) throw error;
    // base64url 自身也包含连字符，分隔符只能按固定位置识别。
    final text = StringBuffer();
    for (var i = 4; i < recoveryCode.length; i += 5) {
      if (recoveryCode[i] != '-') throw error;
      text.write(recoveryCode.substring(i + 1, i + 5));
    }
    final bytes = tryDecodeBase64UrlNoPad(text.toString(), length: 36);
    if (bytes == null) throw error;
    final key = bytes.sublist(0, 32);
    final checksum = _digest('check', key).bytes.sublist(0, 4);
    if (!constantTimeBytesEquality.equals(checksum, bytes.sublist(32))) throw error;
    return AnimeSyncKey._(key, DateTime.now().toUtc());
  }
}

/// 同一进程的多个入口也要串行完成读取、核对和替换。存储报错或内容损坏
/// 一律向上传递，只有用户明确清除时可以跳过读取。
abstract base class _Vault<T> extends ChangeNotifier {
  _Vault.secure(this._storage) : _memory = null;
  _Vault.memory(Map<String, String>? values) : _storage = null, _memory = values ?? {};

  static final _lock = AnimeSyncLock();
  final FlutterSecureStorage? _storage;
  final Map<String, String>? _memory;

  Map<String, Object?> _fields(T value);
  T _decode(Map<String, Object?> data);

  String _encode(T value) => jsonEncode({'version': 1, ..._fields(value)});

  Future<T?> _load() async {
    final storage = _storage;
    final raw = storage == null ? _memory!['record'] : await storage.read(key: 'record');
    if (raw == null) return null;
    try {
      if (raw.length > 128 << 10) throw _invalid;
      final value = _decode(jsonDecode(raw) as Map<String, Object?>);
      if (_encode(value) != raw) throw _invalid;
      return value;
    } catch (_, stack) {
      Error.throwWithStackTrace(_invalid, stack);
    }
  }

  Future<void> _store(T value) async {
    final raw = _encode(value);
    // 写入结果未知时也不得再用旧密钥或旧凭据发送快照。
    notifyListeners();
    if (_storage case final storage?) {
      await storage.write(key: 'record', value: raw);
    } else {
      _memory!['record'] = raw;
    }
  }

  Future<T?> read() => _lock.synchronized(_load);

  Future<void> deleteAll({bool Function(T?)? matches}) => _lock.synchronized(() async {
    if (matches != null && !matches(await _load())) throw StateError('当前配置已变更，请重新确认');
    notifyListeners();
    if (_storage case final storage?) {
      await storage.deleteAll();
    } else {
      _memory!.clear();
    }
  });
}

// [人工决策-2026-12-23 19:05:06] 登录凭据和同步密钥独立命名空间。
// 删除网盘账号不会丢失恢复码，轮换密钥也不会改动网盘登录。
abstract base class AnimeSyncCredentialVault extends _Vault<AnimeWebDavConfig> {
  AnimeSyncCredentialVault._secure()
    : super.secure(
        const FlutterSecureStorage(
          aOptions: AndroidOptions(storageNamespace: 'superxd_anime_sync', resetOnError: false),
          iOptions: IOSOptions(accountName: 'superxd_anime_sync', accessibility: KeychainAccessibility.first_unlock_this_device),
        ),
      );
  AnimeSyncCredentialVault._memory(super.values) : super.memory();

  @override
  AnimeWebDavConfig _decode(Map<String, Object?> data) => AnimeWebDavConfig(
    endpointUrl: data['endpointUrl'] as String,
    username: data['username'] as String,
    password: data['password'] as String,
    allowWeakEtag: data['allowWeakEtag'] as bool,
    lanConsentOrigin: data['lanConsentOrigin'] as String?,
  );

  @override
  Map<String, Object?> _fields(AnimeWebDavConfig value) {
    value.validate();
    return {
      'endpointUrl': value.endpointUrl,
      'username': value.username,
      'password': value.password,
      'allowWeakEtag': value.allowWeakEtag,
      'lanConsentOrigin': ?value.lanConsentOrigin,
    };
  }

  Future<void> write(
    AnimeWebDavConfig config, {
    bool reusePassword = false,
    (String, String)? expectedAccount,
  }) => _Vault._lock.synchronized(() async {
    final current = await _load();
    if (expectedAccount != null && expectedAccount != (current?.endpointUrl ?? '', current?.username ?? '')) {
      throw StateError('当前配置已变更，请重新确认');
    }
    if (reusePassword) {
      if (current == null || current.endpointUrl != config.endpointUrl || current.username != config.username) {
        throw _badConfig;
      }
      return _store(AnimeWebDavConfig(
        endpointUrl: config.endpointUrl,
        username: config.username,
        password: current.password,
        allowWeakEtag: config.allowWeakEtag,
        lanConsentOrigin: config.lanConsentOrigin,
      ));
    }
    await _store(config);
  });
}

final class SecureAnimeSyncCredentialVault extends AnimeSyncCredentialVault {
  SecureAnimeSyncCredentialVault() : super._secure();
}

final class MemoryAnimeSyncCredentialVault extends AnimeSyncCredentialVault {
  MemoryAnimeSyncCredentialVault({Map<String, String>? values}) : super._memory(values);
}

abstract base class AnimeSyncKeyVault extends _Vault<AnimeSyncKey> {
  AnimeSyncKeyVault._secure()
    : super.secure(
        const FlutterSecureStorage(
          aOptions: AndroidOptions(storageNamespace: 'superxd_anime_keys', resetOnError: false),
          iOptions: IOSOptions(accountName: 'superxd_anime_keys', accessibility: KeychainAccessibility.first_unlock_this_device),
        ),
      );
  AnimeSyncKeyVault._memory(super.values) : super.memory();

  @override
  AnimeSyncKey _decode(Map<String, Object?> data) {
    final bytes = tryDecodeBase64UrlNoPad(data['key'] as String, length: 32);
    if (bytes == null) throw _invalid;
    return AnimeSyncKey.fromBytes(bytes, DateTime.parse(data['createdAt'] as String));
  }

  @override
  Map<String, Object?> _fields(AnimeSyncKey value) => {
    'key': base64UrlNoPad(value.key),
    'createdAt': value.createdAt.toIso8601String(),
    'fingerprint': value.fingerprint,
  };

  Future<AnimeSyncKey> _install(AnimeSyncKey value) async {
    await _store(value);
    return value;
  }

  Future<AnimeSyncKey> generate() => _Vault._lock.synchronized(() async {
    final current = await _load();
    if (current != null) return current;
    return _install(AnimeSyncKey.generate());
  });

  Future<AnimeSyncKey> importRecoveryCode(
    String code, {
    bool replaceExisting = false,
    String? expectedFingerprint,
  }) => _Vault._lock.synchronized(() async {
    final imported = AnimeSyncKey.parse(code);
    final current = await _load();
    if (expectedFingerprint != null && (current?.fingerprint ?? '') != expectedFingerprint) {
      throw StateError('当前密钥已变更，请重新确认');
    }
    if (current != null) {
      if (constantTimeBytesEquality.equals(current.key, imported.key)) return current;
      if (!replaceExisting) throw StateError('替换现有密钥前请确认');
    }
    return _install(imported);
  });

  Future<AnimeSyncKey> rotate() => _Vault._lock.synchronized(() async {
    if (await _load() == null) throw StateError('当前没有可轮换的密钥');
    return _install(AnimeSyncKey.generate());
  });

  Future<void> deleteKey() => deleteAll();
}

final class SecureAnimeSyncKeyVault extends AnimeSyncKeyVault {
  SecureAnimeSyncKeyVault() : super._secure();
}

final class MemoryAnimeSyncKeyVault extends AnimeSyncKeyVault {
  MemoryAnimeSyncKeyVault({Map<String, String>? values}) : super._memory(values);
}
