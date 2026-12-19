import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart' as crypt;
import 'package:cryptography/helpers.dart' show constantTimeBytesEquality;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'package:superxd/domain/campus_crypto.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_sync_models.dart';

const _invalid = MangaException(MangaErrorCode.corrupt, '漫画同步安全存储损坏');

final class MangaSyncKey {
  MangaSyncKey._(Uint8List bytes, this.createdAt)
    : key = bytes.asUnmodifiableView(),
      fingerprint = _digest('fp', bytes).toString().substring(0, 16);

  factory MangaSyncKey.generate() => MangaSyncKey._(secureRandomBytes(32), DateTime.now().toUtc());

  final Uint8List key;
  final DateTime createdAt;
  final String fingerprint;

  static Digest _digest(String purpose, Uint8List key) => sha256.convert([...ascii.encode('SXD1-manga-key-$purpose\n'), ...key]);

  String get recoveryCode {
    final checksum = _digest('check', key).bytes.take(4);
    final text = base64UrlNoPad([...key, ...checksum]);
    return 'SXDM${[for (var i = 0; i < text.length; i += 4) '-${text.substring(i, i + 4)}'].join()}';
  }

  factory MangaSyncKey.parse(String recoveryCode) {
    const error = MangaException(MangaErrorCode.unauthorized, '恢复码格式错误或校验失败');
    final code = recoveryCode.trim();
    // base64url 本身允许连字符，只能移除固定位置的分隔符。
    if (code.length != 64 || !code.startsWith('SXDM-')) throw error;
    final raw = [for (var i = 5; i < code.length; i += 5) code.substring(i, i + 4)].join();
    final bytes = tryDecodeBase64UrlNoPad(raw, length: 36);
    if (bytes == null) throw error;
    final result = MangaSyncKey._(Uint8List.sublistView(bytes, 0, 32), DateTime.now().toUtc());
    if (code != result.recoveryCode) throw error;
    return result;
  }
}

/// 同步记录统一使用 record。读取或校验失败时保留原件，不生成新密钥或重置凭据。
abstract base class _Vault<T> {
  _Vault.secure(this._storage) : _memory = null;
  _Vault.memory(Map<String, String>? values) : _storage = null, _memory = values ?? {};

  static const _id = 'record';
  final FlutterSecureStorage? _storage;
  final Map<String, String>? _memory;

  T _decode(Map<String, Object?> data);
  Map<String, Object?> _encode(T value);

  Future<T?> read() async {
    final storage = _storage;
    final text = storage == null ? _memory![_id] : await storage.read(key: _id);
    if (text == null) return null;
    try {
      if (text.length > 128 << 10) throw _invalid;
      final data = jsonDecode(text) as Map<String, Object?>;
      if (data['version'] != 1) throw _invalid;
      return _decode(data);
    } catch (_) {
      throw _invalid;
    }
  }

  Future<void> write(T value) async {
    final text = jsonEncode({'version': 1, ..._encode(value)});
    await _put(_id, text);
  }

  Future<void> _put(String id, String text) async {
    if (_storage case final storage?) {
      await storage.write(key: id, value: text);
    } else {
      _memory![id] = text;
    }
  }

  Future<void> _remove(String id) async {
    if (_storage case final storage?) {
      await storage.delete(key: id);
    } else {
      _memory!.remove(id);
    }
  }

  Future<void> deleteAll() async {
    if (_storage case final storage?) {
      await storage.deleteAll();
    } else {
      _memory!.clear();
    }
  }
}

abstract base class MangaSyncCredentialVault extends _Vault<MangaWebDavConfig> {
  MangaSyncCredentialVault._secure()
    : super.secure(
        const FlutterSecureStorage(
          aOptions: AndroidOptions(storageNamespace: 'superxd_manga_sync', resetOnError: false),
          iOptions: IOSOptions(accountName: 'superxd_manga_sync', accessibility: KeychainAccessibility.first_unlock_this_device),
        ),
      );
  MangaSyncCredentialVault._memory(super.values) : super.memory();

  @override
  MangaWebDavConfig _decode(Map<String, Object?> data) => MangaWebDavConfig(
    serverUrl: data['serverUrl'] as String,
    remotePath: data['remotePath'] as String,
    username: data['username'] as String,
    password: data['password'] as String,
    allowPrivateNetwork: data['allowPrivateNetwork'] as bool,
    autoSyncEnabled: data['autoSyncEnabled'] as bool,
    allowWeakEtagCompat: data['allowWeakEtagCompat'] as bool? ?? false,
  )..validate();

  @override
  Map<String, Object?> _encode(MangaWebDavConfig value) {
    value.validate();
    return {
      'serverUrl': value.serverUrl,
      'remotePath': value.remotePath,
      'username': value.username,
      'password': value.password,
      'allowPrivateNetwork': value.allowPrivateNetwork,
      'autoSyncEnabled': value.autoSyncEnabled,
      'allowWeakEtagCompat': value.allowWeakEtagCompat,
    };
  }
}

final class SecureMangaSyncCredentialVault extends MangaSyncCredentialVault {
  SecureMangaSyncCredentialVault() : super._secure();
}

final class MemoryMangaSyncCredentialVault extends MangaSyncCredentialVault {
  MemoryMangaSyncCredentialVault({Map<String, String>? values}) : super._memory(values);
}

abstract base class MangaSyncKeyVault extends _Vault<MangaSyncKey> {
  MangaSyncKeyVault._secure()
    : super.secure(
        const FlutterSecureStorage(
          aOptions: AndroidOptions(storageNamespace: 'superxd_manga_keys', resetOnError: false),
          iOptions: IOSOptions(accountName: 'superxd_manga_keys', accessibility: KeychainAccessibility.first_unlock_this_device),
        ),
      );
  MangaSyncKeyVault._memory(super.values) : super.memory();

  /// 密钥轮换、重置仅操作同步记录。只有清空工作区才允许删除整个命名空间。
  Future<void> deleteKey() => _remove(_Vault._id);

  static const _pinId = 'manga_pin';
  static final _digits = RegExp(r'^[0-9]{4,6}$');
  static const _badPin = MangaException(MangaErrorCode.corrupt, '漫画密码记录损坏');

  Future<String?> _readPin() async {
    final storage = _storage;
    return storage == null ? _memory![_pinId] : await storage.read(key: _pinId);
  }

  // 记录存在即加锁，不能把损坏的记录当作密码未设置。
  Future<bool> hasMangaPin() async => await _readPin() != null;

  static Future<List<int>> _derivePin(String pin, Uint8List salt) => Isolate.run(() async {
    final key = await crypt.Pbkdf2(
      macAlgorithm: crypt.Hmac.sha256(),
      iterations: 100000,
      bits: 256,
    ).deriveKey(secretKey: crypt.SecretKey(ascii.encode(pin)), nonce: salt);
    return key.extractBytes();
  });

  Future<void> setMangaPin(String pin) async {
    if (!_digits.hasMatch(pin)) throw const FormatException('密码须为 4 至 6 位数字');
    final salt = secureRandomBytes(16);
    final digest = await _derivePin(pin, salt);
    await _put(_pinId, jsonEncode({'version': 1, 'salt': base64UrlNoPad(salt), 'hash': base64UrlNoPad(digest)}));
  }

  Future<bool> verifyMangaPin(String pin) async {
    if (!_digits.hasMatch(pin)) return false;
    final text = await _readPin();
    if (text == null) return false;
    if (text.length > 256) throw _badPin;
    try {
      if (jsonDecode(text) case {'version': 1, 'salt': String salt, 'hash': String hash}) {
        final nonce = tryDecodeBase64UrlNoPad(salt, length: 16);
        final digest = tryDecodeBase64UrlNoPad(hash, length: 32);
        if (nonce != null && digest != null) {
          return constantTimeBytesEquality.equals(digest, await _derivePin(pin, nonce));
        }
      }
    } on FormatException {
      throw _badPin;
    }
    throw _badPin;
  }

  Future<void> clearMangaPin() => _remove(_pinId);

  @override
  MangaSyncKey _decode(Map<String, Object?> data) {
    final key = tryDecodeBase64UrlNoPad(data['key'] as String, length: 32);
    final date = DateTime.parse(data['createdAt'] as String);
    if (key == null || !date.isUtc) throw _invalid;
    final result = MangaSyncKey._(key, date);
    if (result.fingerprint != data['fingerprint']) throw _invalid;
    return result;
  }

  @override
  Map<String, Object?> _encode(MangaSyncKey value) => {
    'key': base64UrlNoPad(value.key),
    'createdAt': value.createdAt.toUtc().toIso8601String(),
    'fingerprint': value.fingerprint,
  };
}

final class SecureMangaSyncKeyVault extends MangaSyncKeyVault {
  SecureMangaSyncKeyVault() : super._secure();
}

final class MemoryMangaSyncKeyVault extends MangaSyncKeyVault {
  MemoryMangaSyncKeyVault({Map<String, String>? values}) : super._memory(values);
}
