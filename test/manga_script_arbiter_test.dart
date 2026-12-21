import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/gateway/manga/manga_bundled_plugins.dart';
import 'package:superxd/gateway/manga/manga_script_arbiter.dart';
import 'package:superxd/local/manga_native_adapter.dart';

void main() {
  final decrypt = MangaImageDecryptSpec.fromJson({'algorithm': 'aes-cbc', 'key': '合成测试', 'ivPrefixBytes': 16});
  final manifest = bundledMangaPlugin.manifest;
  final target = manifest.network.singleWhere((rule) => rule.purpose == 'image').origin.resolve('/page');

  Future<Uint8List> read(http.Response response, {bool declared = true}) async {
    final executor = MangaScriptExecutor(
      network: const OnlineNetworkPolicy(),
      client: MockClient((request) async {
        expect(request.url, target);
        expect(request.headers.toString(), isNot(contains('合成测试')));
        return response;
      }),
    );
    try {
      return await executor.image(
        mangaLocalRequest(MangaPurpose.read),
        bundledMangaPlugin,
        manifest.sources.single,
        target,
        decrypt: declared ? decrypt : null,
      );
    } finally {
      await executor.close();
    }
  }

  final corrupt = throwsA(isA<MangaRemoteException>().having((e) => e.code, 'code', MangaErrorCode.corrupt));

  test('带解密声明时 CDN 返回的 JPEG、PNG、WebP、GIF 在网关逐字节透传', () async {
    final gif = base64Decode('R0lGODlhAQABAIAAAAAAAP///ywAAAAAAQABAAACAUwAOw==');
    for (final data in [
      for (final type in ['jpg', 'png', 'webp']) await File('test/fixtures/manga_native/page.$type').readAsBytes(),
      gif,
    ]) {
      expect(await read(http.Response.bytes(data, 200)), data);
    }
    await expectLater(read(http.Response.bytes(gif, 200), declared: false), corrupt);
  });

  test('拒绝截断密文、错误填充和解密后的非图片，保留验证页及授权错误', () async {
    // OpenSSL AES-256-CBC，IV 为 00 至 0f，明文为 synthetic text。
    final text = base64Decode('AAECAwQFBgcICQoLDA0ODytq30Pl9b/M7UiN9vWq1pM=');
    for (final (response, code) in [
      (http.Response.bytes(text.sublist(1), 200), MangaErrorCode.corrupt),
      (http.Response.bytes(text, 200), MangaErrorCode.corrupt),
      (http.Response.bytes(Uint8List(32), 200), MangaErrorCode.corrupt),
      (http.Response('<html>challenge</html>', 200), MangaErrorCode.challengeRequired),
      (http.Response('', 401), MangaErrorCode.unauthorized),
    ]) {
      await expectLater(read(response), throwsA(isA<MangaRemoteException>().having((e) => e.code, 'code', code)));
    }
  });
}
