import 'dart:typed_data';

import 'package:superxd/device/signed_content.dart';
import 'package:superxd/domain/manga_plugin_models.dart';

final class DeviceMangaSignedVerifier implements MangaSignedEnvelopeVerifier {
  const DeviceMangaSignedVerifier({this.keys = trustedSigningKeys});

  final List<TrustedSigningKey> keys;

  @override
  Future<Uint8List> verify(Object? envelope) =>
      openSignedEnvelope(envelope, SignedContent.mangaPlugin, keys: keys);
}
