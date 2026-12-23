import 'dart:convert';
import 'dart:typed_data';

import 'package:superxd/device/signed_content.dart';
import 'package:superxd/domain/campus_crypto.dart';

/// 官方目录只认内置受信表。第三方仓库由扩展服务核对固定的 keyId，验签只用该仓库的公钥。
final class DeviceAnimeSignedVerifier {
  const DeviceAnimeSignedVerifier({this.keys = trustedSigningKeys});

  final List<TrustedSigningKey> keys;

  Future<Uint8List> verify(Object? envelope, {String? pinnedPublicKeyBase64}) async {
    final Object? data = envelope is Uint8List ? jsonDecode(utf8.decode(envelope)) : envelope;
    if (pinnedPublicKeyBase64 == null) {
      return openSignedEnvelope(data, SignedContent.animePlugin, keys: keys);
    }
    if (data case {'signatures': [{'keyId': final String id}]}
        when tryDecodeBase64UrlNoPad(pinnedPublicKeyBase64, length: 32) != null) {
      return openSignedEnvelope(
        data,
        SignedContent.animePlugin,
        keys: [TrustedSigningKey(id, pinnedPublicKeyBase64, const {SignedContent.animePlugin})],
      );
    }
    throw const SignedEnvelopeException('malformed');
  }
}
