import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;

import 'package:superxd/domain/campus_crypto.dart';
import 'package:superxd/domain/compact_storage.dart';
import 'package:superxd/domain/manga_backup.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_sidecar_models.dart';

const _corrupt = MangaException(MangaErrorCode.corrupt, '漫画加密文件损坏或过大');
const _unauthorized = MangaException(MangaErrorCode.unauthorized, '口令或密钥不正确，或文件认证失败');

/// 复用本机存储逐块限量解压。侧车和 WebDAV 的密文内只接受 gzip。
Future<Uint8List> decompressMangaPayload(Uint8List compressed, {int limit = 16 << 20}) async {
  if (compressed.length < 18 || compressed[0] != 0x1f || compressed[1] != 0x8b) throw _corrupt;
  try {
    return decodeCompactFileBytes(compressed, maxExpandedBytes: limit);
  } catch (_) {
    throw _corrupt;
  }
}

typedef MangaDecodedSidecar = ({MangaSidecarPayload payload, MangaSidecarInspectReport report});

/// SXDS1 的 AAD 是完整前缀，包括长度和原始头。只按本机固定参数派生密钥。
final class MangaSidecarCodec {
  const MangaSidecarCodec({this.pbkdf2Iterations = 310000});

  @visibleForTesting
  final int pbkdf2Iterations;

  static const maxExpandedBytes = 16 << 20;
  static const maxFileBytes = maxExpandedBytes + (64 << 10);
  static const _magic = 'SXDS1';
  static const _suite = 'AES-256-GCM';
  static const _hkdf = 'HKDF-SHA256';
  static final _aes = AesGcm.with256bits();
  static final _digest = RegExp(r'^[a-f0-9]{64}$');
  String get _pbkdf => 'PBKDF2-HMAC-SHA256-$pbkdf2Iterations';

  Future<SecretKey> _derive(Uint8List salt, String? passphrase, Uint8List? syncKey) {
    if (syncKey != null) {
      if (syncKey.length != 32 || passphrase != null) throw _unauthorized;
      return Hkdf(
        hmac: Hmac.sha256(),
        outputLength: 32,
      ).deriveKey(secretKey: SecretKey(syncKey), nonce: salt, info: ascii.encode('SXD1-manga-sidecar-v1'));
    }
    if (passphrase == null || passphrase.trim().isEmpty || passphrase.length > 4096) throw _unauthorized;
    return Pbkdf2(
      macAlgorithm: Hmac.sha256(),
      iterations: pbkdf2Iterations,
      bits: 256,
    ).deriveKey(secretKey: SecretKey(utf8.encode(passphrase)), nonce: salt);
  }

  static Uint8List _header({
    required String backupSha256,
    required int ciphertextBytes,
    required String keyDerivation,
    required DateTime createdAt,
    required List<int> nonce,
    required List<int> salt,
  }) => utf8.encode(
    jsonEncode({
      'backupSha256': backupSha256,
      'cipherSuite': _suite,
      'ciphertextBytes': ciphertextBytes,
      'createdAtUtc': createdAt.toUtc().toIso8601String(),
      'keyDerivation': keyDerivation,
      'nonce': base64UrlNoPad(nonce),
      'salt': base64UrlNoPad(salt),
      'version': 1,
    }),
  );

  Future<Uint8List> encode(
    MangaSidecarPayload payload, {
    required String backupSha256,
    String? passphrase,
    Uint8List? syncKey,
  }) => Isolate.run(() async {
    if (!_digest.hasMatch(backupSha256)) throw _corrupt;
    final json = utf8.encode(jsonEncode(payload.toJson()));
    if (json.length > maxExpandedBytes) throw _corrupt;
    final compressed = gzip.encode(json);
    final salt = secureRandomBytes(32);
    final nonce = secureRandomBytes(12);
    final header = _header(
      backupSha256: backupSha256,
      ciphertextBytes: compressed.length,
      createdAt: DateTime.now().toUtc(),
      keyDerivation: syncKey == null ? _pbkdf : _hkdf,
      nonce: nonce,
      salt: salt,
    );
    final offset = 9 + header.length;
    final bytes = Uint8List(offset + compressed.length + 16)
      ..setAll(0, _magic.codeUnits)
      ..setAll(9, header);
    ByteData.sublistView(bytes).setUint32(5, header.length);
    final box = await _aes.encrypt(
      compressed,
      secretKey: await _derive(salt, passphrase, syncKey),
      nonce: nonce,
      aad: Uint8List.sublistView(bytes, 0, offset),
    );
    return bytes
      ..setAll(offset, box.cipherText)
      ..setAll(bytes.length - 16, box.mac.bytes);
  });

  Future<MangaDecodedSidecar> decode(
    Uint8List bytes, {
    String? passphrase,
    Uint8List? syncKey,
    String? expectedBackupSha256,
  }) => Isolate.run(() async {
    try {
      if (bytes.length > maxFileBytes || bytes.length < 25 || ascii.decode(bytes.sublist(0, 5)) != _magic) {
        throw _corrupt;
      }
      final size = ByteData.sublistView(bytes).getUint32(5);
      final offset = 9 + size;
      final end = bytes.length - 16;
      if (size > 4096 || offset >= end) throw _corrupt;
      final header = utf8.decode(Uint8List.sublistView(bytes, 9, offset));
      final data = jsonDecode(header) as Map<String, Object?>;
      final hash = data['backupSha256'] as String;
      final derivation = data['keyDerivation'] as String;
      final salt = tryDecodeBase64UrlNoPad(data['salt'] as String, length: 32);
      final nonce = tryDecodeBase64UrlNoPad(data['nonce'] as String, length: 12);
      final date = DateTime.parse(data['createdAtUtc'] as String);
      if (!_digest.hasMatch(hash) ||
          !date.isUtc ||
          salt == null ||
          nonce == null ||
          derivation != _hkdf && derivation != _pbkdf ||
          utf8.decode(
                _header(
                  backupSha256: hash,
                  ciphertextBytes: end - offset,
                  keyDerivation: derivation,
                  createdAt: date,
                  nonce: nonce,
                  salt: salt,
                ),
              ) !=
              header) {
        throw _corrupt;
      }
      if ((derivation == _hkdf) != (syncKey != null)) throw _unauthorized;
      final tag = Uint8List.sublistView(bytes, end);
      final clear = await _aes.decrypt(
        SecretBox(Uint8List.sublistView(bytes, offset, end), nonce: nonce, mac: Mac(tag)),
        secretKey: await _derive(salt, passphrase, syncKey),
        aad: Uint8List.sublistView(bytes, 0, offset),
      );
      final json = await decompressMangaPayload(clear is Uint8List ? clear : Uint8List.fromList(clear));
      final payload = MangaSidecarPayload.fromJson(jsonDecode(utf8.decode(json)) as Map<String, Object?>);
      final report = MangaSidecarInspectReport(
        meta: MangaSidecarMeta(
          version: 1,
          backupSha256: hash,
          cipherSuite: _suite,
          keyDerivation: derivation,
          salt: salt,
          nonce: nonce,
          authenticationTag: tag,
          createdAt: date,
        ),
        backupSha256Matches: expectedBackupSha256 == null || expectedBackupSha256.toLowerCase() == hash,
        bookSettingCount: payload.bookReaderSettings.length +
            payload.chapterFilterOverrides.keys.where((key) => !payload.bookReaderSettings.containsKey(key)).length,
        anchorCount: payload.chapterAnchors.length,
        readingDayCount: payload.readingDaily.length,
        keyMode: syncKey == null ? MangaSidecarKeyMode.passphrase : MangaSidecarKeyMode.recoveryKey,
      );
      return (payload: payload, report: report);
    } on SecretBoxAuthenticationError {
      // 认证失败不能可靠区分错误口令和被篡改的密文。
      throw _unauthorized;
    } on MangaException {
      rethrow;
    } catch (_) {
      throw _corrupt;
    }
  });
}
