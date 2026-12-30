import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/device/signed_content.dart';
import 'package:superxd/domain/anime_catalog.dart';
import 'package:superxd/domain/anime_plugin_models.dart';
import 'package:superxd/domain/endpoint_route.dart';
import 'package:superxd/gateway/endpoint_route_hub.dart';
import 'package:superxd/gateway/plugin_hub_distribution.dart';
import 'package:superxd/local/plugin_hub_preference.dart';

void main() {
  const base = kOfficialPluginHubCanonicalBase;
  const manga = kOfficialPluginHubMangaCatalogUrl, anime = kOfficialPluginHubAnimeCatalogUrl;
  const key = kOfficialPluginHubPublicKey, id = kOfficialPluginHubKeyId;
  final bytes = Uint8List.fromList([1, 2, 3]);
  final hash = sha256.convert(bytes).toString();
  final paths = <Uri>[];
  late EndpointRouteHub hub;
  late PluginHubPreference store;
  late PluginHubDistribution books, shows;

  setUp(() async {
    final root = await Directory.systemTemp.createTemp('plugin-hub-');
    addTearDown(() => root.delete(recursive: true));
    store = PluginHubPreference(() async => root);
    hub = EndpointRouteHub(readMirror: store.read, writeMirror: store.write);
    addTearDown(hub.dispose);
    paths.clear();
    books = PluginHubDistribution.manga(hub, Uri.parse(manga), keyId: id, publicKey: key);
    shows = PluginHubDistribution.anime(hub, Uri.parse(anime), keyId: id, publicKey: key, repoId: 'superxd-anime');
  });

  Future<Uint8List> read(PluginHubDistribution repo, String raw, {
    String? digest, Object? fetchError, Object? verifyError, Uint8List? body,
  }) => repo.run(raw, sha256: digest, fetch: (uri, remaining) async {
    paths.add(uri);
    expect(remaining, greaterThan(Duration.zero));
    expect(remaining, lessThanOrEqualTo(const Duration(seconds: 30)));
    if (fetchError != null && paths.length == 1) throw fetchError;
    return body ?? bytes;
  }, verify: (data) {
    if (verifyError != null && paths.length == 1) throw verifyError;
    return data;
  }, classify: (error) => error is EndpointFailureClass ? error : EndpointFailureClass.transportError);

  test('规范身份绑定签名域、目录类型、仓库 ID 和公钥，首次预览也有最低版本', () async {
    expect(books.signatureDomain, SignedContent.mangaPlugin.domain);
    expect(shows.signatureDomain, SignedContent.animePlugin.domain);
    expect((books.minimumVersion, shows.minimumVersion), (8, 1));
    expect(PluginHubDistribution.manga(hub, Uri.parse(manga), preview: true).minimumVersion, 8);
    expect(() => PluginHubDistribution.manga(hub, Uri.parse(manga)), throwsFormatException);
    expect(() => PluginHubDistribution.manga(hub, Uri.parse(manga), keyId: 'other', publicKey: key), throwsFormatException);
    expect(() => PluginHubDistribution.anime(hub, Uri.parse(anime), keyId: id, publicKey: key, repoId: 'other'), throwsFormatException);
    expect(() => PluginHubDistribution.manga(hub, Uri.parse(manga), keyId: id, publicKey: 'other'), throwsFormatException);
    expect(await read(books, manga), same(bytes));
    expect(paths.single.toString(), 'https://testingcf.jsdelivr.net/gh/huverse/superxd-plugins-hub@main/dist/catalog.json');
  });

  test('检查原始首跳地址，包和图标按完整摘要、目录和类型限界', () async {
    for (final raw in [
      '${base}a/../catalog.json', '$base%63atalog.json', '${base}a%2fb', '$manga?', '$manga#x',
      manga.replaceFirst('.io/', '.io:443/'), manga.replaceFirst('https://', 'https://x@'),
    ]) {
      expect(() => parsePluginCatalogUrl(raw), throwsFormatException);
      final link = Uri(scheme: 'superxd-plugins', host: 'add-repo', queryParameters: {'module': 'anime', 'url': raw});
      expect(parseAnimeAddRepoLink(link), isNull);
    }
    for (final raw in [
      '${base}anime/plugins/$hash.sxdanime', '${base}plugins/$hash.sxdanime', '${base}icons/$hash.gif',
      '${base}icons/$hash.png?v=1', '${base}icons/$hash%2fp.png', '${base}plugins/ab.sxdmanga',
      'https://other.example/plugins/$hash.sxdmanga', '${base}x/../plugins/$hash.sxdmanga',
    ]) {
      await expectLater(read(books, raw, digest: hash), throwsFormatException);
    }
    expect(paths, isEmpty);
    final other = PluginHubDistribution.manga(hub, Uri.parse('https://repo.example/catalog'), keyId: id, publicKey: key);
    final package = '${base}plugins/$hash.sxdmanga';
    expect(other.minimumVersion, 0);
    await read(other, package, digest: hash);
    expect(paths.single.toString(), package);
    expect(hub.mirrorSnapshot.activeMirrorId, isNull);
  });

  test('有效旧签名和内容寻址 404 可以换线，双端共用成功与失败快照', () async {
    await read(shows, anime, verifyError: PluginHubRollback(StateError('目录过旧')));
    expect(paths.map((u) => u.host), ['testingcf.jsdelivr.net', 'cdn.jsdelivr.net']);
    expect(paths.last.path, '/gh/huverse/superxd-plugins-hub@main/dist/anime/catalog.json');
    final state = hub.mirrorSnapshot;
    expect(state.candidates.first.status, EndpointHealthStatus.rollbackRejected);
    expect(state.lastFailureMirrorId, EndpointHubMirrorId.testingCf);
    expect(state.activeMirrorId, EndpointHubMirrorId.cdn);
    expect(state.lastSuccessAt, isNotNull);
    for (final (repo, file) in [(books, 'icons/$hash.webp'), (shows, 'anime/plugins/$hash.sxdanime')]) {
      paths.clear();
      await read(repo, '$base$file', digest: hash, fetchError: EndpointFailureClass.notFound);
      expect(paths.length, 2);
      expect(paths.last.path, endsWith('/dist/$file'));
    }
  });

  test('验签、错钥、同版异摘要、资源摘要和拒绝联网立即停止', () async {
    for (final error in [const FormatException('验签失败'), StateError('错钥'), StateError('同版异摘要'),
        EndpointFailureClass.cancelled, EndpointFailureClass.policyDenied]) {
      paths.clear();
      await expectLater(read(books, manga, verifyError: error), throwsA(same(error)));
      expect(paths.length, 1);
    }
    paths.clear();
    await expectLater(read(books, '${base}plugins/$hash.sxdmanga', digest: hash, body: Uint8List(2)), throwsFormatException);
    expect(paths.length, 1);
    expect(hub.mirrorSnapshot.candidates.first.status, EndpointHealthStatus.verificationFailed);
    await expectLater(hub.selectMirror(EndpointHubMirrorId.testingCf), throwsStateError);
    paths.clear();
    await expectLater(read(shows, anime, fetchError: EndpointFailureClass.notFound), throwsA(EndpointFailureClass.notFound));
    expect(paths.length, 1);
  });

  test('429 保留状态码和冷却时间，不换线重发本次操作', () async {
    const failure = AnimeCatalogFailure(AnimeGatewayError.rateLimited, statusCode: 429, retryAfter: Duration(seconds: 54));
    await expectLater(shows.run<void>(anime, fetch: (url, _) async {
      paths.add(url);
      throw failure;
    }, verify: (_) {}, classify: (_) => EndpointFailureClass.rateLimited), throwsA(same(failure)));
    expect(paths, hasLength(1));
    final first = hub.mirrorSnapshot.candidates.first;
    expect(first.statusCode, 429);
    expect(first.retryAfter!.difference(first.probedAt!).inSeconds, inInclusiveRange(53, 54));
    expect(hub.tryBegin(hub.mirrorKey(EndpointHubMirrorId.testingCf, 'anime/catalog')), isFalse);
  });

  test('漫画、动漫共用手选与自动顺序，持久化后重开仍生效', () async {
    await hub.selectMirror(EndpointHubMirrorId.pages);
    final reopened = EndpointRouteHub(readMirror: store.read);
    addTearDown(reopened.dispose);
    await reopened.ready;
    expect(reopened.preferredMirror, EndpointHubMirrorId.pages);
    await read(books, manga);
    await read(shows, anime);
    expect(paths.map((u) => u.toString()), [manga, anime]);
    await hub.selectMirror(null);
    paths.clear();
    await read(shows, anime, fetchError: EndpointFailureClass.serverTransient);
    expect(paths.map((u) => u.host), ['testingcf.jsdelivr.net', 'cdn.jsdelivr.net']);
  });
}
