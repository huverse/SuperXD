import 'dart:typed_data';

import 'package:superxd/device/signed_content.dart';
import 'package:superxd/domain/campus_crypto.dart';
import 'package:superxd/domain/manga_plugin_models.dart';

// [人工决策-2026-12-20 18:10:27] 第三方仓库仅在首次预览时采用自声明公钥，用户确认后逐仓固定。
// 内置公钥表不接纳第三方公钥。官方仓库和已固定公钥的仓库刷新时都忽略 signers。
final class DeviceMangaSignedVerifier implements MangaOfficialSignerVerifier {
  const DeviceMangaSignedVerifier({this.keys = trustedSigningKeys});

  final List<TrustedSigningKey> keys;
  static const _content = SignedContent.mangaPlugin;

  @override
  Future<Uint8List> verify(Object? envelope, {void Function(MangaRepoSigningKey signer)? onVerified}) async {
    final payload = await openSignedEnvelope(envelope, _content, keys: keys);
    if (onVerified != null) onVerified(await _matchedSigner(envelope, keys));
    return payload;
  }

  @override
  Future<MangaVerifiedEnvelope> inspect(Object? envelope) async {
    try {
      late MangaRepoSigningKey signer;
      final payload = await verify(envelope, onVerified: (key) => signer = key);
      return (payload: payload, signer: signer, official: true);
    } on SignedEnvelopeException catch (error) {
      if (error.reason != 'unverified' || envelope is! Map || !envelope.containsKey('signers')) rethrow;
    }
    final declared = _declaredKeys(envelope['signers']);
    final payload = await openSignedEnvelope(envelope, _content, keys: declared);
    final signer = await _matchedSigner(envelope, declared);
    final official = keys.any((key) => key.contents.contains(_content) && key.publicKey == signer.publicKey);
    return (payload: payload, signer: signer, official: official);
  }

  @override
  Future<Uint8List> verifyPinned(Object? envelope, MangaRepoSigningKey pinnedKey) => openSignedEnvelope(
    envelope,
    _content,
    keys: [TrustedSigningKey(pinnedKey.keyId, pinnedKey.publicKey, const {_content})],
  );

  static List<TrustedSigningKey> _declaredKeys(Object? signers) {
    const malformed = SignedEnvelopeException('malformed');
    if (signers is! List<Object?> || signers.isEmpty || signers.length > signedEnvelopeSignatureMax) {
      throw malformed;
    }
    final seen = <String>{};
    final declared = <TrustedSigningKey>[];
    for (final item in signers) {
      if (item case {'keyId': final String id, 'publicKey': final String key}
          when keyIdPattern.hasMatch(id) && seen.add(id) && tryDecodeBase64UrlNoPad(key, length: 32) != null) {
        declared.add(TrustedSigningKey(id, key, const {_content}));
      } else {
        throw malformed;
      }
    }
    return declared;
  }

  // openSignedEnvelope 只返回验过的载荷。多把候选钥时按信封顺序逐签核实，不能仅凭 keyId 认定签名者。
  static Future<MangaRepoSigningKey> _matchedSigner(Object? envelope, List<TrustedSigningKey> candidates) async {
    MangaRepoSigningKey signer(TrustedSigningKey key) =>
        MangaRepoSigningKey(keyId: key.keyId, publicKey: key.publicKey);
    final allowed = candidates.where((key) => key.contents.contains(_content));
    if (allowed.singleOrNull case final key?) return signer(key);
    if (envelope case {'signed': final String signed, 'signatures': final List<Object?> signatures}) {
      for (final signature in signatures) {
        if (signature case {'keyId': final String id}) {
          for (final key in allowed.where((key) => key.keyId == id)) {
            try {
              await openSignedEnvelope({'signed': signed, 'signatures': [signature]}, _content, keys: [key]);
              return signer(key);
            } on SignedEnvelopeException catch (error) {
              if (error.reason != 'unverified') rethrow;
            }
          }
        }
      }
    }
    throw const SignedEnvelopeException('unverified');
  }
}
