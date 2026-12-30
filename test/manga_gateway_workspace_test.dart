import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image/image.dart' as image;
import 'package:path/path.dart' as path;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:superxd/device/manga_signed_verifier.dart';
import 'package:superxd/device/signed_content.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/endpoint_route.dart';
import 'package:superxd/domain/manga_challenge.dart';
import 'package:superxd/domain/manga_maintenance_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_settings_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/gateway/manga/manga_gateway_workspace.dart';
import 'package:superxd/gateway/manga/manga_remote_http.dart';
import 'package:superxd/local/manga_cover_cache.dart';
import 'package:superxd/local/manga_database.dart';
import 'package:superxd/local/manga_library_query.dart' show mangaCoverPath;
import 'package:superxd/local/manga_native_adapter.dart';
import 'package:superxd/local/manga_remote_vault.dart';
import 'package:superxd/local/manga_source_vault.dart';

import 'content_signing_support.dart';

const _instance = 'opds-test';
const _origin = 'books.example.org';
const _secret = 'synthetic-reader-token';

class _TruncatedChallenge extends http.Response {
  _TruncatedChallenge() : super('partial', 200, headers: const {'cf-mitigated': 'challenge'});

  @override
  int get contentLength => 9999;
}

// 公网插件中心私钥不进测试。固定公钥入口仍需传入中心公钥，合成信封用测试密钥核验。
class _HubVerifier implements MangaSignedEnvelopeVerifier {
  _HubVerifier(this.verifier);
  final DeviceMangaSignedVerifier verifier;

  @override
  Future<Uint8List> verifyPinned(Object? envelope, MangaRepoSigningKey pinnedKey) {
    expect(pinnedKey.keyId, kOfficialPluginHubKeyId);
    expect(pinnedKey.fingerprint, kOfficialPluginHubPinnedKeyHex);
    return verifier.verify(envelope);
  }

  @override
  Future<Uint8List> verify(Object? envelope) => throw UnimplementedError();

  @override
  Future<MangaVerifiedEnvelope> inspect(Object? envelope) => throw UnimplementedError();
}

MangaRemoteServerConfig _config({
  String name = '图册',
  String host = _origin,
  String secret = _secret,
  bool useRest = false,
}) => MangaRemoteServerConfig(
  instanceId: _instance,
  displayName: name,
  origin: Uri.https(host, '/feed'),
  kind: MangaRemoteKind.opds,
  authKind: MangaRemoteAuthKind.bearer,
  secret: secret,
  useRest: useRest,
);

// 每次申请网络槽位前读取会话，可观察尚未到达模拟服务端的书架请求。
class _SessionStorage extends MapView<String, String> {
  _SessionStorage() : super({});
  void Function()? onRead;

  @override
  String? operator [](Object? key) {
    if (key == 'session.books') onRead?.call();
    return super[key];
  }
}

class _Policy extends ChangeNotifier implements NetworkPolicy {
  NetworkMode _mode = NetworkMode.local;
  NetworkService? _denied;

  set mode(NetworkMode mode) {
    _mode = mode;
    notifyListeners();
  }

  set denied(NetworkService? value) {
    _denied = value;
    notifyListeners();
  }

  @override
  bool allows(NetworkService service) => service != _denied && networkModeAllows(_mode, service);
}

void main() {
  cacheTests();
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late MangaWorkspacePort workspace;
  late MemoryMangaRemoteVault vault;
  late Directory root;
  late List<http.Request> requests;
  late bool archive;
  late Future<void> Function()? beforeResponse;

  Future<http.Response> handle(http.Request request) async {
    requests.add(request);
    await beforeResponse?.call();
    final url = request.url;
    if (url.path == '/feed') {
      return http.Response.bytes(
        utf8.encode(
          '<feed xmlns="http://www.w3.org/2005/Atom">'
          '<entry><id>urn:example:book</id><title>图册</title>'
          '<link rel="http://opds-spec.org/acquisition" '
          'type="${archive ? "application/vnd.comicbook+zip" : "image/png"}" '
          'href="/book?signature=synthetic" /></entry></feed>',
        ),
        200,
        headers: {'content-type': 'application/atom+xml'},
      );
    }
    if (url.path != '/book') return http.Response('', 404);
    return http.Response.bytes(
      await File('test/fixtures/manga_native/page.${archive ? "zip" : "png"}').readAsBytes(),
      200,
      headers: {'content-type': archive ? 'application/vnd.comicbook+zip' : 'image/png'},
    );
  }

  Future<void> open([_Policy? policy]) async {
    workspace = await openMangaGatewayWorkspace(root, network: policy ?? _Policy(), client: MockClient(handle), vault: vault);
    addTearDown(workspace.close);
  }

  setUp(() async {
    requests = [];
    beforeResponse = null;
    archive = false;
    root = await Directory.systemTemp.createTemp('manga-gateway-workspace-');
    addTearDown(() async {
      if (await root.exists()) await root.delete(recursive: true);
    });
    vault = MemoryMangaRemoteVault();
    await open();
  });

  Future<({int chapter, int manga, String key})> seed() async {
    await workspace.saveRemoteServer(_config());
    final item = (await workspace.browseRemote(_instance)).items.single;
    final manga = await workspace.syncRemoteManga(_instance, item);
    return (chapter: (await workspace.chapters(manga)).single.id, manga: manga, key: item.id);
  }

  Future<void> readPage(int id) async {
    final handle = await workspace.openReaderPage(id, 0, mangaLocalRequest(MangaPurpose.read));
    try {
      expect(handle.probe.width, greaterThan(0));
    } finally {
      await handle.close();
    }
  }

  Future<List<File>> transient() async => root
      .list(recursive: true, followLinks: false)
      .where((entry) => entry is File && !path.basename(entry.path).startsWith('manga.db'))
      .cast<File>()
      .toList();

  group('工作区封面', () {
    const host = 'example.com';
    final cover = MangaRemoteCoverRef(uri: Uri.https(host, '/book'));
    late _Policy policy;

    setUp(() async {
      await workspace.close();
      policy = _Policy()..mode = NetworkMode.online;
      await open(policy);
      await workspace.saveRemoteServer(_config(host: host));
    });

    test('合并并发请求，取消一个订阅者不影响其他订阅者，离线可重开，换凭据隔离', () async {
      final start = Completer<void>(), release = Completer<void>(), cancel = Completer<void>();
      beforeResponse = () {
        if (!start.isCompleted) start.complete();
        return release.future;
      };
      final first = workspace.resolveRemoteCover(_instance, cover, cancel: cancel.future);
      await start.future;
      final second = workspace.resolveRemoteCover(_instance, cover);
      cancel.complete();
      expect(await first, isNull);
      release.complete();
      final cached = File((await second)!);
      final size = await cached.length();
      expect(requests.single.headers['authorization'], 'Bearer $_secret');
      expect((await workspace.storageBreakdown()).coverCacheBytes, size);
      expect(await workspace.clearPageCache(), 0);
      expect(await cached.length(), size);
      await workspace.savePreferences((await workspace.preferences()).copyWith(downloadedOnly: true));
      await workspace.close();
      await open(policy);
      expect(await workspace.resolveRemoteCover(_instance, cover), cached.path);
      final other = MangaRemoteCoverRef(uri: Uri.https(host, '/other'));
      expect(await workspace.resolveRemoteCover(_instance, other), isNull);
      await workspace.saveRemoteServer(_config(host: host, secret: 'new-example-token'));
      expect(await workspace.resolveRemoteCover(_instance, cover), isNull);
      await workspace.savePreferences((await workspace.preferences()).copyWith(downloadedOnly: false));
      policy.mode = NetworkMode.local;
      final replacement = await workspace.resolveRemoteCover(_instance, cover);
      expect(replacement, isNotNull);
      expect(replacement, isNot(cached.path));
      expect(requests, hasLength(2));
      policy.mode = NetworkMode.online;
      expect(await workspace.resolveRemoteCover(_instance, cover), replacement);
      expect(requests, hasLength(2));
      expect(requests.last.headers['authorization'], 'Bearer new-example-token');
      expect(await workspace.clearOrphanCovers(), size * 2);
      expect((await workspace.storageBreakdown()).coverCacheBytes, 0);
      expect(await cached.exists(), isFalse);
    });

    test('无痕共用内存缩略图，不落盘，命中已有缓存不修改时间或写入书库', () async {
      final prefs = await workspace.readerPreferences();
      await workspace.saveReaderPreferences(prefs.copyWith(incognito: true));
      final previews = <Uint8List>[];
      await Future.wait([
        for (var i = 0; i < 2; i++)
          workspace.resolveRemoteCover(_instance, cover, onPreview: previews.add),
      ]);
      expect(previews, hasLength(2));
      expect(previews.first, same(previews.last));
      expect(image.decodeImage(previews.first), isNotNull);
      expect(requests, hasLength(1));
      expect((await workspace.storageBreakdown()).coverCacheBytes, 0);
      expect(await transient(), isEmpty);
      await workspace.saveReaderPreferences(prefs);
      final cached = File((await workspace.resolveRemoteCover(_instance, cover))!);
      final before = DateTime.utc(2000);
      await cached.setLastModified(before);
      await workspace.saveReaderPreferences(prefs.copyWith(incognito: true));
      expect(await workspace.resolveRemoteCover(_instance, cover), cached.path);
      expect((await cached.lastModified()).toUtc(), before);
      expect(requests, hasLength(2));
      final book = (await workspace.browseSource(_instance)).items.single;
      final id = await workspace.syncSourceManga(
        _instance, MangaRemoteMangaItem(id: book.id, title: book.title, cover: cover), favorite: false,
      );
      expect((await workspace.manga(id))!.coverPath, isNull);
    });

    test('清缓存时中止正在下载的封面并拒绝迟到的响应', () async {
      final start = Completer<void>(), release = Completer<void>();
      beforeResponse = () {
        start.complete();
        return release.future;
      };
      final pending = workspace.resolveRemoteCover(_instance, cover);
      await start.future;
      expect(await workspace.clearCoverCache(), 0);
      release.complete();
      expect(await pending, isNull);
      expect((await workspace.storageBreakdown()).coverCacheBytes, 0);
      beforeResponse = null;
      final path = await workspace.resolveRemoteCover(_instance, cover);
      expect(path, isNotNull);
      await workspace.clearData();
      expect(await File(path!).exists(), isFalse);
    });

    test('详情封面获取失败不影响同步，未收藏书也能补齐并复用持久封面', () async {
      final book = (await workspace.browseSource(_instance)).items.single;
      Future<int> sync(MangaRemoteCoverRef ref) => workspace.syncSourceManga(
        _instance, MangaRemoteMangaItem(id: book.id, title: book.title, cover: ref), favorite: false,
      );
      final id = await sync(MangaRemoteCoverRef(uri: Uri.https(host, '/unavailable')));
      expect((await workspace.manga(id))!.coverPath, isNull);
      expect(await workspace.chapters(id), hasLength(1));
      expect(await sync(cover), id);
      final stored = (await workspace.manga(id))!.coverPath;
      expect(stored, isNotNull);
      expect(await workspace.clearCoverCache(), greaterThan(0));
      final local = (await workspace.browseSource(_instance)).items.single;
      expect(local.inLibrary, isFalse);
      expect(local.coverPath, stored);
      expect(await File(stored!).exists(), isTrue);
      expect(await sync(cover), id);
      expect(requests.where((r) => r.url.path == '/book'), hasLength(1));
    });

    test('书库封面遗失后只在允许时补取，保留仍可读的用户封面', () async {
      final book = (await workspace.browseSource(_instance)).items.single;
      final item = MangaRemoteMangaItem(id: book.id, title: book.title, cover: cover);
      Future<int> sync() => workspace.syncSourceManga(_instance, item);
      final id = await sync();
      final stored = File((await workspace.manga(id))!.coverPath!);
      await workspace.clearCoverCache();
      await stored.delete();
      await workspace.setCover(id, File('test/fixtures/manga_native/page.png').absolute);
      final custom = File((await workspace.manga(id))!.coverPath!);
      expect(await sync(), id);
      expect((await workspace.manga(id))!.coverPath, custom.path);
      await custom.delete();
      final reader = await workspace.readerPreferences();
      await workspace.saveReaderPreferences(reader.copyWith(incognito: true));
      expect(await sync(), id);
      await workspace.saveReaderPreferences(reader);
      final prefs = await workspace.preferences();
      await workspace.savePreferences(prefs.copyWith(downloadedOnly: true));
      expect(await sync(), id);
      expect((await workspace.manga(id))!.coverPath, isNull);
      expect(requests.where((r) => r.url.path == '/book'), hasLength(1));
      await workspace.savePreferences(prefs);
      expect(await sync(), id);
      expect(await stored.exists(), isTrue);
      expect((await workspace.manga(id))!.coverPath, stored.path);
      expect(requests.where((r) => r.url.path == '/book'), hasLength(2));
    });
  });

  group('公开封面候选', () {
    const plugin = 'community.zh.komiic', host = 'public.komiic.cc', backup = 'public.komiic.com';
    const imagePath = '/comics/0123456789abcdef0123456789abcdef/cover.jpg';
    final native = Uri.https(host, imagePath), alternate = Uri.https(backup, imagePath);
    late MangaRemoteCoverRef cover;
    late MangaPluginManifest manifest;
    final definition = MangaPluginManifest.decode({
      'id': plugin, 'name': '合成图源', 'version': '1.0.0', 'apiVersion': 1, 'license': 'MIT',
      'network': [
        for (final domain in [host, backup, 'cdn.example.org'])
          {'origin': 'https://$domain', 'pathPrefix': '/', 'purpose': 'image', 'methods': ['GET']},
      ],
      'sources': [
        {'stableId': 'komiic', 'language': 'zh', 'name': '样本', 'rating': 'teen',
          'preferences': [
            {'id': 'coverHost', 'label': '封面图床', 'type': 'choice', 'options': ['auto', host, backup]},
          ],
          'capabilities': ['popular', 'details', 'chapters']},
      ],
    });
    final id = definition.sources.single.instanceId;
    final package = ZipEncoder().encode(Archive()
      ..add(ArchiveFile.string('manifest.json', jsonEncode(definition.toJson())))
      ..add(ArchiveFile.string('LICENSE', 'MIT'))
      ..add(ArchiveFile.string('index.js', '''
const done = value => ({type:'Done', value});
const book = {key:'book',title:'漫画',cover:'$alternate'};
defineMangaSource({
  popular:() => done({items:[book]}),
  details:() => done({...book,cover:'$native'}),
  chapters:() => done([{key:'chapter',title:'第1话'}])
});
''')));
    late _Policy policy;
    late Future<http.Response> Function(Uri) respond;
    Future<http.Response> ok() async => http.Response.bytes(
      await File('test/fixtures/manga_native/page.png').readAsBytes(), 200, headers: {'content-type': 'image/png'},
    );
    Future<void> relay(bool enabled) => workspace.saveModuleSettings(
      MangaModuleSettings(coverRelayEnabled: enabled, coverRelayConsentGiven: true),
    );
    Future<void> install({bool thirdParty = false, bool sameSigner = false}) async {
      await workspace.close();
      policy = _Policy();
      final keys = await TestSigning.create();
      final verifier = DeviceMangaSignedVerifier(keys: keys.keys);
      final center = !thirdParty || sameSigner;
      final pin = center
          ? MangaRepoSigningKey(keyId: kOfficialPluginHubKeyId, publicKey: kOfficialPluginHubPublicKey)
          : MangaRepoSigningKey(keyId: keys.offline.trusted.keyId, publicKey: keys.offline.trusted.publicKey);
      final repo = thirdParty ? Uri.https('repo.example.org', '/catalog.json') : Uri.parse(kOfficialPluginHubMangaCatalogUrl);
      final digest = sha256.convert(package).toString();
      final catalog = await keys.seal({
        'format': 1, 'version': kOfficialPluginHubMangaFloor, 'publishedAt': '2025-01-01T00:00:00Z',
        'plugins': [
          {'id': plugin, 'version': '1.0.0', 'url': repo.resolve('plugins/$digest.sxdmanga').toString(),
            'sha256': digest, 'size': package.length},
        ],
      }, SignedContent.mangaPlugin, [keys.offline]);
      respond = (_) async => http.Response('', 404);
      workspace = await openMangaGatewayWorkspace(root, network: policy, vault: vault,
        envelopeVerifier: center ? _HubVerifier(verifier) : verifier, client: MockClient((request) async {
          if (request.url.path.endsWith('/catalog.json')) return http.Response.bytes(utf8.encode(jsonEncode(catalog)), 200);
          if (request.url.path.endsWith('/plugins/$digest.sxdmanga')) return http.Response.bytes(package, 200);
          requests.add(request);
          return respond(request.url);
        }));
      addTearDown(workspace.close);
      await workspace.addExtensionRepo(repo, consent: true, pinnedKey: pin);
      await workspace.installPlugin((await workspace.extensionRepos()).single.id, plugin);
      manifest = (await workspace.installedPlugins()).single.manifest;
      cover = manifest.decodeCover(native.toString())!;
    }

    for (final sameSigner in [false, true]) {
      test('第三方仓库首次安装同 ID 同摘要的 komiic 不获得中继、开关或提示资格，同签名者=$sameSigner', () async {
        await install(thirdParty: true, sameSigner: sameSigner);
        expect((await workspace.sourceRoutes(id)).source.allowsCoverRelay, isFalse);
        expect(manifest.sources.single.allowsCoverRelay, isFalse);
        expect(manifest.allowsPublicCover(id, native), isFalse);
        var prompts = 0;
        for (final enabled in [false, true]) {
          await relay(enabled);
          expect(await workspace.resolveRemoteCover(id, cover, onRelayAvailable: () => prompts++), isNull);
        }
        expect(prompts, 0);
        expect(requests.map((r) => r.url), [native, native]);
      });
    }

    test('卸载第三方再安装同名同摘要的插件中心包，旧目录引用不得借用中继权限或合并提示', () async {
      await install(thirdParty: true);
      final old = (await workspace.browseSource(id)).items.single.cover!;
      await workspace.uninstallPlugin(plugin);
      await workspace.removeExtensionRepo((await workspace.extensionRepos()).single.id);
      await install();
      final current = (await workspace.browseSource(id)).items.single.cover!;
      expect(current.uri, old.uri);
      expect(current.cacheKey(id), isNot(old.cacheKey(id)));
      await workspace.saveSourcePreferences(id, const {'coverHost': host});
      var fresh = 0, stale = 0;
      await Future.wait([
        workspace.resolveRemoteCover(id, current, onRelayAvailable: () => fresh++),
        workspace.resolveRemoteCover(id, old, onRelayAvailable: () => stale++),
      ]);
      expect(fresh, 1);
      expect(stale, 0);
      await relay(true);
      requests.clear();
      await workspace.resolveRemoteCover(id, old);
      expect(requests.map((r) => r.url), [native, alternate]);
      await workspace.resolveRemoteCover(id, current);
      expect(requests.last.url.host, 'wsrv.nl');
      expect(requests.last.url.queryParameters, {'url': native.toString()});
    });

    test('关闭中继时单张公开原图独享剩余的 45 秒，不预留第二个传输槽', () async {
      await install();
      final timers = <Duration>[];
      await runZoned(() => workspace.resolveRemoteCover(id, cover), zoneSpecification: ZoneSpecification(
        createTimer: (self, parent, zone, duration, callback) {
          // 整组计时器为 45 秒，空闲超时为 10 秒。这里只观察扣除本机排队后的原图请求时限。
          if (duration > const Duration(seconds: 10) && duration < MangaRemoteCoverRef.timeout) timers.add(duration);
          return parent.createTimer(zone, duration, callback);
        },
      ));
      expect(requests.single.url, native);
      expect(timers, isNotEmpty);
      expect(timers.last, greaterThan(const Duration(seconds: 30)));
    });

    test('备选逐一校验，只用于封面，原图损坏时优先原生备选', () async {
      await install();
      final data = {'url': native.toString(), 'alternates': [alternate.toString()]};
      final ref = manifest.decodeCover(data)!;
      expect(ref.alternates.single.uri, alternate);
      expect(ref.cacheKey(id), isNot(cover.cacheKey(id)));
      for (final invalid in [
        ['http://$backup$imagePath'], ['https://unlisted.example.org/a'], List.filled(3, alternate.toString()),
      ]) {
        final bad = {...data, 'alternates': invalid};
        expect(() => manifest.decodeCover(bad), throwsA(isA<MangaRemoteException>()));
        expect(manifest.decodePage(bad).uri, native);
      }
      await relay(true);
      respond = (uri) async => uri == alternate ? await ok() : http.Response('bad image', 200);
      expect(await workspace.resolveRemoteCover(id, ref), isNotNull);
      expect(requests.map((r) => r.url), [native, alternate]);
    });

    test('切换图床后旧目录引用走新线路，授权拒绝或限流均不转发给中继', () async {
      await install();
      await relay(true);
      respond = (_) => ok();
      expect(await workspace.resolveRemoteCover(id, cover), isNotNull);
      await workspace.saveSourcePreferences(id, const {'coverHost': backup});
      for (final status in [401, 403, 429]) {
        respond = (_) async => http.Response('', status);
        expect(await workspace.resolveRemoteCover(id, cover), isNull);
      }
      expect(requests.map((r) => r.url), [native, alternate, alternate, alternate]);
    });

    test('手选 B 后 B、C 均失败仍回到原图 A，备图使用原路径且不重复请求', () async {
      await install();
      await relay(true);
      final b = Uri.https(backup, '/other.jpg'), c = Uri.https('cdn.example.org', '/third.jpg');
      final ref = manifest.decodeCover({'url': native.toString(), 'alternates': [b.toString(), c.toString()]})!;
      await workspace.saveSourcePreferences(id, const {'coverHost': backup});
      respond = (uri) async => uri == native ? await ok() : http.Response('', 404);
      expect(await workspace.resolveRemoteCover(id, ref), isNotNull);
      expect(requests.map((r) => r.url), [b, c, native]);
    });

    test('200 挑战响应头后正文截断，禁止尝试备图、中继和提示', () async {
      await install();
      final ref = manifest.decodeCover({'url': native.toString(), 'alternates': [alternate.toString()]})!;
      respond = (_) async => _TruncatedChallenge();
      var prompts = 0;
      for (final enabled in [false, true]) {
        await relay(enabled);
        expect(await workspace.resolveRemoteCover(id, ref, onRelayAvailable: () => prompts++), isNull);
      }
      expect(requests.map((r) => r.url), [native, native]);
      expect(prompts, 0);
    });

    test('详情 404 后复用同书搜索封面，手动刷新可修补遗失封面', () async {
      await install();
      final book = (await workspace.browseSource(id)).items.single;
      respond = (uri) async => uri == alternate ? await ok() : http.Response('', 404);
      final manga = await workspace.syncSourceManga(id, book);
      expect(requests.map((r) => r.url), [native, alternate]);
      await File((await workspace.manga(manga))!.coverPath!).delete();
      await workspace.clearCoverCache();
      respond = (_) => ok();
      await workspace.refreshRemoteManga(manga);
      expect(requests.last.url, native);
      expect((await workspace.manga(manga))!.coverPath, isNotNull);
    });

    test('默认关闭只提示，确认后只向 wsrv.nl 提交公开地址，不带凭据也不跟随跳转', () async {
      await install();
      expect((await workspace.sourceRoutes(id)).source.allowsCoverRelay, isTrue);
      expect(manifest.allowsPublicCover(id, native), isTrue);
      final fake = MangaPluginManifest.decode({...manifest.toJson(), 'verifiedPluginHubDigest': sha256.convert(package).toString()});
      expect(fake.allowsPublicCover(id, native), isFalse);
      var prompts = 0;
      expect(await workspace.resolveRemoteCover(id, cover, onRelayAvailable: () => prompts++), isNull);
      expect(prompts, 1);
      expect(requests.single.url, native);
      await relay(true);
      respond = (uri) async => uri.host == 'wsrv.nl' ? await ok() : http.Response('', 404);
      expect(await workspace.resolveRemoteCover(id, cover), isNotNull);
      expect(requests.map((r) => r.url.host), [host, host, 'wsrv.nl']);
      final sent = requests.last;
      expect(sent.url.scheme, 'https');
      expect(sent.url.queryParameters, {'url': native.toString()});
      expect(sent.followRedirects, isFalse);
      const forbidden = {'cookie', 'authorization', 'user-agent', 'referer'};
      expect(sent.headers.keys.where((name) => forbidden.contains(name.toLowerCase())), isEmpty);
      await workspace.clearCoverCache();
      await relay(false);
      requests.clear();
      respond = (_) async => http.Response('', 302, headers: {'location': 'https://wsrv.nl/'});
      expect(await workspace.resolveRemoteCover(id, cover), isNull);
      expect(requests.single.url, native);
    });

    test('私服、正文、非授权图床、带参数或凭据的图片、无痕和联网受限均不送中继', () async {
      await install();
      await relay(true);
      await workspace.saveRemoteServer(_config(host: host));
      await workspace.resolveRemoteCover(_instance, cover);
      MangaRemoteCoverRef bound(Uri uri, {Map<String, String> headers = const {}, MangaImageDecryptSpec? decrypt}) =>
          MangaRemoteCoverRef(uri: uri, headers: headers, decrypt: decrypt, verifiedPluginHubDigest: cover.verifiedPluginHubDigest);
      for (final ref in [
        MangaRemoteCoverRef(uri: native),
        bound(native.replace(scheme: 'http')),
        bound(native.replace(userInfo: 'synthetic')),
        bound(native.replace(path: '/comics/page.jpg')),
        bound(native.replace(host: 'cdn.example.org')),
        bound(native.replace(query: 'size=1')),
        bound(native.replace(fragment: 'test')),
        bound(native, headers: const {'accept': 'image/jpeg'}),
        bound(native, headers: {'referer': 'https://$host/'}),
        bound(native, decrypt: MangaImageDecryptSpec.fromJson(
          {'algorithm': 'aes-cbc', 'ivPrefixBytes': 16, 'key': 'fixture'},
        )),
      ]) {
        expect(await workspace.resolveRemoteCover(id, ref), isNull);
      }
      await workspace.saveSourceSession(id, MangaChallengeSession.sanitize(
        rawCookies: {host: 'fixture=test'}, allowedHosts: {host}, rawUserAgent: 'fixture-browser',
      )!);
      await workspace.resolveRemoteCover(id, cover);
      expect(requests.last.headers['cookie'], 'fixture=test');
      await workspace.clearSourceSession(id);
      await workspace.saveReaderPreferences((await workspace.readerPreferences()).copyWith(incognito: true));
      await workspace.resolveRemoteCover(id, cover);
      expect(requests.every((r) => r.url.host != 'wsrv.nl'), isTrue);
      await workspace.saveReaderPreferences((await workspace.readerPreferences()).copyWith(incognito: false));
      requests.clear();
      await workspace.savePreferences((await workspace.preferences()).copyWith(downloadedOnly: true));
      await workspace.resolveRemoteCover(id, cover);
      await workspace.savePreferences((await workspace.preferences()).copyWith(downloadedOnly: false));
      for (final denied in [NetworkService.mangaBrowse, NetworkService.mangaRemote]) {
        policy.denied = denied;
        await workspace.resolveRemoteCover(id, cover);
      }
      expect(requests, isEmpty);
    });

    test('关闭中继再开启，迟到的一次响应仍不可发布', () async {
      await install();
      await relay(true);
      final sent = Completer<void>(), done = Completer<void>();
      respond = (uri) async {
        if (uri == native) return http.Response('', 404);
        sent.complete();
        await done.future;
        return ok();
      };
      final pending = workspace.resolveRemoteCover(id, cover);
      await sent.future.timeout(const Duration(seconds: 8));
      await relay(false);
      await relay(true);
      done.complete();
      expect(await pending, isNull);
      expect((await workspace.storageBreakdown()).coverCacheBytes, 0);
    });
  });

  group('到期书架更新', () {
    late _Policy policy;
    late bool wifi;
    late bool foreground;
    late Set<String> booksWithNewChapters;
    late List<String> updated;
    late int imageRequests;
    Future<void> Function()? onImage;

    Future<http.Response> komga(http.Request request) async {
      final segments = request.url.pathSegments;
      if (segments.last == 'books') {
        final book = segments[3];
        updated.add(book);
        await beforeResponse?.call();
        return http.Response(
          jsonEncode({
            'content': [
              {'id': '${book}a', 'name': 'old', 'number': 1},
              if (booksWithNewChapters.contains(book)) {'id': '${book}b', 'name': 'new', 'number': 2},
            ],
            'last': true,
          }),
          200,
        );
      }
      if (segments.last == 'pages') return http.Response('[{"number":1}]', 200);
      // 维护占槽测试的手动刷新会按需补图，模拟私服没有可补的元数据。
      if (segments.length == 4 && segments[2] == 'series') return http.Response('', 404);
      imageRequests++;
      await onImage?.call();
      return http.Response.bytes(
        await File('test/fixtures/manga_native/page.png').readAsBytes(),
        200,
        headers: {'content-type': 'image/png'},
      );
    }

    Future<void> prepare(int books, {_SessionStorage? sessions, bool Function()? isForeground}) async {
      await workspace.close();
      policy = _Policy()..mode = NetworkMode.online;
      wifi = true;
      foreground = true;
      onImage = null;
      booksWithNewChapters = {};
      imageRequests = 0;
      updated = [];
      workspace = await openMangaGatewayWorkspace(
        root,
        network: policy,
        client: MockClient(komga),
        vault: vault,
        sourceVault: MemoryMangaSourceVault(sessions),
        wifiConnected: () async => wifi,
        isForeground: isForeground ?? () => foreground,
      );
      addTearDown(workspace.close);
      await workspace.saveRemoteServer(
        MangaRemoteServerConfig(
          instanceId: 'books',
          displayName: '图册',
          origin: Uri.https(_origin),
          kind: MangaRemoteKind.komga,
          authKind: MangaRemoteAuthKind.apiKey,
          secret: _secret,
        ),
      );
      for (var i = 1; i <= books; i++) {
        await workspace.syncRemoteManga('books', MangaRemoteMangaItem(id: 'b$i', title: '图册$i'));
      }
      await workspace.saveMaintenancePreferences(
        const MangaMaintenancePreferences(autoUpdate: true, autoDownloadNewChapters: true),
      );
      updated.clear();
    }

    test('Wi-Fi 不可用跳过，按游标轮转 20 本，只有新章入队并在预算内发布', () async {
      await prepare(21);
      wifi = false;
      booksWithNewChapters.add('b1');
      expect((await workspace.runMaintenanceNow()).lastUpdateAt, isNull);
      expect(updated, isEmpty);
      wifi = true;
      await workspace
          .runMaintenanceNow(deadline: DateTime.now().add(const Duration(seconds: 18)))
          .timeout(const Duration(seconds: 10));
      expect(updated, [for (var i = 1; i <= 20; i++) 'b$i']);
      expect(imageRequests, 1);
      final task = (await workspace.downloads()).single;
      expect(task.chapterName, 'new');
      expect(task.status, MangaDownloadStatus.published);
      updated.clear();
      await workspace.runMaintenanceNow();
      expect(updated, ['b21']);
      expect(imageRequests, 1);
    });

    for (final queued in [true, false]) {
      test('维护等待${queued ? '网络槽位' : '章节响应'}时移出书架，跳过自动下载并轮转游标', () async {
        const timeout = Duration(seconds: 5);
        final sessions = _SessionStorage();
        await prepare(21, sessions: sessions);
        final books = await workspace.library();
        final id = books.singleWhere((book) => book.title == '图册1').id;
        booksWithNewChapters.add('b1');
        final started = Completer<void>(), next = Completer<void>(), release = Completer<void>();
        final blockers = <Future<void>>[];
        if (queued) {
          final full = Completer<void>();
          beforeResponse = () {
            if (updated.length == MangaRemoteHttp.perSourceLimit) full.complete();
            return release.future;
          };
          final last = books.singleWhere((book) => book.title == '图册21').id;
          for (var i = 0; i < MangaRemoteHttp.perSourceLimit; i++) {
            blockers.add(workspace.refreshRemoteManga(last));
          }
          await full.future.timeout(timeout);
          updated.clear();
          beforeResponse = null;
        } else {
          beforeResponse = () async {
            if (updated.last != 'b1') return;
            started.complete();
            await release.future;
          };
        }
        var reads = 0;
        sessions.onRead = () {
          reads++;
          // 内存会话读取在微任务内完成，下一事件到来时第一本已排队。
          if (queued && reads == 1) Timer.run(started.complete);
          if (reads == 2) next.complete();
        };
        final pending = workspace.runMaintenanceNow();
        try {
          await started.future.timeout(timeout);
          await workspace.setFavorite({id}, false);
          // 无需腾出槽位或等迟到响应，维护就应开始处理下一本。
          await next.future.timeout(timeout);
        } finally {
          release.complete();
          await Future.wait(blockers);
          await pending;
        }
        expect(updated, [if (!queued) 'b1', for (var i = 2; i <= 20; i++) 'b$i']);
        expect((await pending).lastSummary, contains('更新 19 本，失败 0 本'));
        expect(await workspace.chapters(id), hasLength(1));
        expect(await workspace.downloads(), isEmpty);
        expect(await workspace.offlineChapterIds(id), isEmpty);
        expect(imageRequests, 0);
        expect((await transient()).where((file) => file.path.endsWith('.cbz')), isEmpty);
        updated.clear();
        await workspace.runMaintenanceNow();
        expect(updated, ['b21']);
      });
    }

    test('维护已选出新章后移出书架，入队落库前复核收藏，仍允许手动下载', () async {
      final previous = debugCampusOsOverride;
      debugCampusOsOverride = CampusOs.ios;
      addTearDown(() => debugCampusOsOverride = previous);
      late int id;
      Future<void>? removed;
      var checks = 0;
      await prepare(1, isForeground: () {
        // iOS 在记录章节上界、挑选新章和提交队列前分别核对前台状态。
        if (++checks == 3) removed = workspace.setFavorite({id}, false);
        return true;
      });
      id = (await workspace.library()).single.id;
      booksWithNewChapters.add('b1');
      await workspace.runMaintenanceNow();
      await removed;
      expect((await workspace.manga(id))!.favorite, isFalse);
      final chapter = (await workspace.chapters(id)).singleWhere((c) => c.chapterNumber == 2);
      expect(await workspace.downloads(), isEmpty);
      expect(await workspace.offlineChapterIds(id), isEmpty);
      expect(imageRequests, 0);
      await workspace.enqueueDownloads([chapter.id]);
      await workspace.watchDownloads().firstWhere((tasks) => tasks.single.status == MangaDownloadStatus.published)
          .timeout(const Duration(seconds: 5));
      expect(await workspace.offlineChapterIds(id), {chapter.id});
    });

    test('排除分类仍收录新章，同轮未排除的书正常自动下载', () async {
      await prepare(2);
      final entries = await workspace.library();
      final excluded = entries.singleWhere((book) => book.title == '图册1');
      final included = entries.singleWhere((book) => book.title == '图册2');
      final category = await workspace.createCategory('免下载');
      await workspace.assignCategories({excluded.id}, add: {category});
      await workspace.saveModuleSettings(MangaModuleSettings(autoDownloadExcludedCategories: {category}));
      booksWithNewChapters.addAll(['b1', 'b2']);
      await workspace.runMaintenanceNow(deadline: DateTime.now().add(const Duration(seconds: 18)));
      expect(updated, ['b1', 'b2']);
      expect(await workspace.chapters(excluded.id), hasLength(2));
      expect(await workspace.offlineChapterIds(excluded.id), isEmpty);
      final task = (await workspace.downloads()).single;
      expect(task.mangaId, included.id);
      expect(task.status, MangaDownloadStatus.published);
      expect(imageRequests, 1);
    });

    test('iOS 前台接到维护后在书架响应前转后台，更新书架但不入队', () async {
      await prepare(1);
      final previous = debugCampusOsOverride;
      debugCampusOsOverride = CampusOs.ios;
      addTearDown(() => debugCampusOsOverride = previous);
      beforeResponse = () async {
        foreground = false;
      };
      booksWithNewChapters.add('b1');
      await workspace.runMaintenanceNow(deadline: DateTime.now().add(const Duration(seconds: 22)));
      expect(updated, ['b1']);
      expect(await workspace.chapters((await workspace.library()).single.id), hasLength(2));
      expect(await workspace.downloads(), isEmpty);
      expect(imageRequests, 0);
    });

    test('禁用自动维护时中止自动下载，不影响本地备份，迟到响应不能发布', () async {
      await prepare(1);
      await workspace.saveMaintenancePreferences(
        const MangaMaintenancePreferences(autoUpdate: true, autoDownloadNewChapters: true, autoBackup: true),
      );
      final started = Completer<void>();
      final late = Completer<void>();
      onImage = () {
        started.complete();
        return late.future;
      };
      booksWithNewChapters.add('b1');
      final pending = workspace.runMaintenanceNow(deadline: DateTime.now().add(const Duration(minutes: 2)));
      await started.future.timeout(const Duration(seconds: 5));
      policy.denied = NetworkService.mangaAuto;
      final result = await pending.timeout(const Duration(seconds: 3));
      expect(result.lastBackupAt, isNotNull);
      expect((await workspace.downloads()).single.status, MangaDownloadStatus.paused);
      late.complete();
      expect(await workspace.offlineChapterIds((await workspace.library()).single.id), isEmpty);
    });

    test('中途索回打断网络，迟到章节不入库，后续禁用自动维护禁止联网', () async {
      await prepare(2);
      final started = Completer<void>();
      final late = Completer<void>();
      beforeResponse = () {
        started.complete();
        return late.future;
      };
      booksWithNewChapters.add('b1');
      final pending = workspace.runMaintenanceNow(deadline: DateTime.now().add(const Duration(minutes: 2)));
      await started.future.timeout(const Duration(seconds: 5));
      workspace.cancelMaintenance();
      expect((await pending.timeout(const Duration(seconds: 2))).lastUpdateAt, isNull);
      late.complete();
      policy.denied = NetworkService.mangaAuto;
      await workspace.runMaintenanceNow();
      expect(updated, ['b1']);
      expect(await workspace.downloads(), isEmpty);
      for (final book in await workspace.library()) {
        expect(await workspace.chapters(book.id), hasLength(1));
      }
    });
  });

  test('测试连接不留授权，任一存储单独存在都不能授权访问', () async {
    await workspace.testRemoteServer(_config());
    expect(requests, hasLength(1));
    expect(await vault.list(), isEmpty);
    expect(await workspace.remoteServers(), isEmpty);
    await vault.save(_config());
    await expectLater(workspace.browseRemote(_instance), throwsA(isA<MangaRemoteException>()));
    await workspace.saveRemoteServer(_config());
    await vault.remove(_instance);
    await expectLater(workspace.browseRemote(_instance), throwsA(isA<MangaRemoteException>()));
    await expectLater(
      workspace.saveRemoteServer(_config(host: 'other.example.org')),
      throwsA(isA<MangaRemoteException>()),
    );
    expect(requests, hasLength(1));
  });

  test('同实例不可换地址或接口，改名保留目录和缓存，换凭据丢弃旧授权会话', () async {
    final book = await seed();
    final initial = (await workspace.editRemoteServer(_instance))!;
    await expectLater(
      workspace.saveRemoteServer(_config(host: 'other.example.org')),
      throwsA(isA<MangaRemoteException>()),
    );
    await expectLater(workspace.saveRemoteServer(_config(useRest: true)), throwsA(isA<MangaRemoteException>()));
    expect((await vault.read(_instance))?.origin, initial.origin);
    final session = await workspace.openChapter(book.chapter);
    await readPage(book.chapter);
    final count = requests.length;
    await workspace.saveRemoteServer(_config(name: '新名称'));
    expect((await workspace.remoteServers()).single.displayName, '新名称');
    expect((await vault.read(_instance))?.cacheId, initial.cacheId);
    expect(await vault.readLink(_instance, book.key, cacheId: initial.cacheId), initial.origin);
    await readPage(book.chapter);
    expect(requests, hasLength(count));
    await workspace.saveRemoteServer(_config(secret: 'replacement-token'));
    final replacement = (await vault.read(_instance))!;
    expect(replacement.cacheId, isNot(initial.cacheId));
    expect(await vault.readLink(_instance, book.key, cacheId: replacement.cacheId), isNull);
    await expectLater(readPage(book.chapter), throwsA(isA<MangaRemoteException>()));
    await session.onClose!();
    await readPage(book.chapter);
    expect(requests.last.headers['authorization'], 'Bearer replacement-token');
    expect(requests.last.url.path, '/book');
  });

  test('禁用自动刷新时不自动更新，手动阅读可预取，删除后解绑且无法复用旧编号', () async {
    await workspace.close();
    await open(_Policy()..denied = NetworkService.mangaAuto);
    final book = await seed();
    final blocked = throwsA(isA<MangaRemoteException>().having((e) => e.code, 'code', MangaErrorCode.restricted));
    final count = requests.length;
    await expectLater(workspace.browseRemote(_instance, query: '书' * 513), throwsA(isA<MangaRemoteException>()));
    await expectLater(workspace.refreshRemoteManga(book.manga, automatic: true), blocked);
    expect(requests, hasLength(count));
    final page = await workspace.openReaderPage(book.chapter, 0, mangaLocalRequest(MangaPurpose.prefetch));
    expect(page.probe.width, greaterThan(0));
    await page.close();
    final afterRead = requests.length;
    expect(afterRead, greaterThan(count));
    await workspace.refreshRemoteManga(book.manga);
    expect(requests.length, greaterThan(afterRead));
    await workspace.removeRemoteServer(_instance);
    expect(await vault.list(), isEmpty);
    expect(await workspace.remoteServers(), isEmpty);
    expect(await workspace.chapters(book.manga), hasLength(1));
    await expectLater(workspace.saveRemoteServer(_config()), throwsStateError);
    expect(await vault.list(), isEmpty);
  });

  test('删除图源并重开后，离线章保留在线页序与修订号，阅读不访问私服', () async {
    final book = await seed();
    final online = await workspace.openChapter(book.chapter);
    await online.onClose!();
    await workspace.enqueueDownloads([book.chapter]);
    await workspace
        .watchDownloads()
        .firstWhere((tasks) => tasks.singleOrNull?.status == MangaDownloadStatus.published)
        .timeout(const Duration(seconds: 10));
    await workspace.removeRemoteServer(_instance);
    await workspace.close();
    requests.clear();
    await open();
    final offline = await workspace.openChapter(book.chapter);
    expect(offline.revision, online.revision);
    expect(offline.pages, hasLength(online.pages.length));
    await readPage(book.chapter);
    await offline.onClose!();
    expect(requests, isEmpty);
    expect(await vault.list(), isEmpty);
  });

  test('清除漫画数据时取消请求并拒绝迟到的目录', () async {
    await workspace.saveRemoteServer(_config());
    final inFlight = Completer<void>();
    final lateResponse = Completer<void>();
    beforeResponse = () {
      inFlight.complete();
      return lateResponse.future;
    };
    final pending = expectLater(workspace.browseRemote(_instance), throwsA(isA<MangaRemoteException>()));
    await inFlight.future;
    final clearing = workspace.clearData();
    await Future<void>.delayed(Duration.zero);
    lateResponse.complete();
    await clearing;
    await pending;
    expect(await vault.list(), isEmpty);
    expect(await root.exists(), isFalse);
  });

  test('OPDS 归档直接开页、越界、隐身会话逐次归还临时副本，重开可按授权目录继续读', () async {
    archive = true;
    final book = await seed();
    await workspace.close();
    await open();
    final handle = await workspace.openReaderPage(
      book.chapter,
      0,
      mangaLocalRequest(MangaPurpose.read, incognito: true),
    );
    await handle.close();
    expect(await transient(), isEmpty);
    await expectLater(
      workspace.openReaderPage(book.chapter, 100, mangaLocalRequest(MangaPurpose.read)),
      throwsRangeError,
    );
    expect(await transient(), isEmpty);
    final session = await workspace.openChapter(book.chapter, incognito: true);
    expect(await transient(), isNotEmpty);
    await readPage(book.chapter);
    await session.onClose!();
    expect(await transient(), isEmpty);
  });
}

void cacheTests() {
  test('封面排队占用整组预算，原生慢图给备选与中继保留时间，快速失败不浪费余量', () {
    const second = Duration(seconds: 1);
    expect(MangaRemoteCoverRef.requestBudget(second * 3, 3), second * 14);
    expect(MangaRemoteCoverRef.requestBudget(second * 5, 2), second * 20);
    expect(MangaRemoteCoverRef.requestBudget(second * 25, 1), second * 20);
    expect(MangaRemoteCoverRef.requestBudget(second * 46, 1), Duration.zero);
  });
  group('远端封面缓存', () {
    late Directory root;
    late MangaCoverCache cache;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('manga-cover-cache-');
      addTearDown(() => root.delete(recursive: true));
      cache = MangaCoverCache(root);
    });

    final key = 'a' * 64;
    Future<Uint8List> fixture(String name) => File('test/fixtures/manga_native/$name').readAsBytes();

    test('先核验用户封面，缺失、越界或链接均回退到安全的探测封面', () async {
      final covers = await Directory(path.join(root.path, 'covers')).create();
      final normal = 'covers/$key.png', custom = 'covers/${'b' * 64}.jpg';
      final fallback = await File(path.join(root.path, normal)).writeAsBytes(await fixture('page.png'));
      final user = File(path.join(root.path, custom));
      Future<String?> read(Object? preferred) => mangaCoverPath(root.path, {
        'custom_cover_path': preferred, 'cover_path': normal,
      });
      final invalid = await File(path.join(covers.path, 'other.png')).writeAsBytes(await fixture('page.png'));
      for (final bad in [null, 1, '../other', invalid.path, 'covers/other.png', custom]) {
        expect(await read(bad), fallback.path);
      }
      await Link(user.path).create(fallback.path);
      expect(await read(custom), fallback.path);
      await fallback.delete();
      expect(await read(custom), isNull);
      await Link(user.path).delete();
      await user.writeAsBytes(await fixture('page.jpg'));
      await fallback.writeAsBytes(await fixture('page.png'));
      expect(await read(custom), user.path);
      await covers.rename(path.join(root.path, 'moved'));
      await Link(covers.path).create(path.join(root.path, 'moved'));
      expect(await read(custom), isNull);
    });

    test('补图逐列核对两条旧路径，竞态或落库失败时回收无引用文件', () async {
      final db = MangaDatabase(inMemoryDatabasePath, baseDirectory: root.path);
      await db.open();
      addTearDown(db.close);
      final covers = await Directory(path.join(root.path, 'covers')).create();
      final cached = await cache.store(key, await fixture('page.png'));
      final dead = 'covers/${'d' * 64}.png', chosen = 'covers/${'b' * 64}.jpg';
      final user = await File(path.join(root.path, chosen)).writeAsBytes(await fixture('page.jpg'));
      final id = await db.raw.insert('manga', {'source_id': '1', 'remote_url': 'book', 'cover_path': dead});
      final outer = Zone.current;
      for (final field in ['custom_cover_path', 'cover_path']) {
        await db.raw.update('manga', {'cover_path': dead, 'custom_cover_path': null});
        // 在读取旧行后、写入新封面前换图，不依赖解码与数据库的相对速度。
        var changed = false;
        await IOOverrides.runZoned(() => cache.saveToLibrary(db, id, cached), fseGetType: (file, follow) async {
          if (!changed && file == path.join(root.path, dead)) {
            changed = true;
            await db.raw.update('manga', {field: chosen});
          }
          return outer.run(() => FileSystemEntity.type(file, followLinks: follow));
        });
        expect(changed, isTrue);
        final row = (await db.raw.query('manga')).single;
        expect(row[field], chosen);
        if (field == 'custom_cover_path') expect(row['cover_path'], dead);
        expect(await covers.list().map((entry) => entry.path).toList(), [user.path]);
      }
      await db.raw.update('manga', {'cover_path': '../bad', 'custom_cover_path': dead});
      await db.raw.execute('''CREATE TRIGGER reject_cover BEFORE UPDATE OF cover_path ON manga
        BEGIN SELECT RAISE(ABORT,'test'); END''');
      await expectLater(cache.saveToLibrary(db, id, cached), throwsA(isA<DatabaseException>()));
      expect(await covers.list().map((entry) => entry.path).toList(), [user.path]);
      await db.raw.execute('DROP TRIGGER reject_cover');
      await cache.saveToLibrary(db, id, cached);
      final healed = (await db.raw.query('manga')).single;
      expect(healed['custom_cover_path'], dead);
      final restored = await mangaCoverPath(root.path, healed);
      expect(await File(restored!).readAsBytes(), await File(cached).readAsBytes());
      await cache.saveToLibrary(db, id, await cache.store('c' * 64, await fixture('page.jpg')));
      expect((await db.raw.query('manga')).single['cover_path'], healed['cover_path']);
    });

    test('缓存键隔离实例和地址，规范化请求头名称和顺序', () {
      String id(String instance, String path, Map<String, String> headers) =>
          MangaRemoteCoverRef(uri: Uri.https('example.com', path), headers: headers).cacheKey(instance);
      const headers = {'Accept': 'image/png', 'User-Agent': 'SuperXD'};
      final first = id('a', '/cover', headers);
      expect(first, id('a', '/cover', const {'user-agent': 'SuperXD', 'accept': 'image/png'}));
      expect(first, isNot(id('b', '/cover', headers)));
      expect(first, isNot(id('a', '/image', headers)));
      expect(first, isNot(id('a', '/cover', const {'Accept': 'image/jpeg'})));
    });

    test('五种输入按编码尺寸有界缩略，文件名和编码一致', () async {
      for (final name in ['page.jpg', 'page.png', 'page.webp', 'page.avif', 'page.jxl', 'long.png']) {
        final cached = await cache.store(key, await fixture(name));
        final bytes = await File(cached).readAsBytes();
        final decoded = image.decodeImage(bytes)!;
        expect(cached, endsWith(decoded.hasAlpha ? '.png' : '.jpg'), reason: name);
        expect(decoded.width, inInclusiveRange(1, 512));
        expect(decoded.height, inInclusiveRange(1, 512));
        expect(await cache.clear(), bytes.length);
        expect(await File(cached).exists(), isFalse);
      }
    });

    test('全不透明 RGBA 封面按 JPEG 85 编码，比同图旧 PNG 至少节省七成，重开兼容旧缓存', () async {
      final painting = image.decodeJpg(await File('assets/paintings/starry_night.jpg').readAsBytes())!;
      final frame = image.copyCrop(painting, x: 0, y: 0, width: 512, height: 512).convert(numChannels: 4);
      final png = image.encodePng(frame, level: 1);
      final cached = File(await cache.store(key, png));
      final jpeg = await cached.readAsBytes();
      expect(cached.path, endsWith('.jpg'));
      expect(sha256.convert(jpeg), sha256.convert(image.encodeJpg(frame, quality: 85)));
      expect(jpeg.length * 10, lessThan(png.length * 3));
      final oldKey = 'b' * 64;
      final old = File(path.join(cached.parent.path, '$oldKey.${sha256.convert(png)}.png'));
      await old.writeAsBytes(png);
      cache = MangaCoverCache(root);
      expect(await cache.lookup(oldKey), old.path);
      expect(await cache.lookup(key), cached.path);
      expect(await cache.clear(), jpeg.length + png.length);
      expect(await old.exists(), isFalse);
      expect(await cached.exists(), isFalse);
    });

    test('仅最后一个像素带透明度也保留 PNG 与原 alpha', () async {
      final frame = image.Image(width: 6, height: 4, numChannels: 4)..clear(image.ColorRgba8(60, 80, 100, 255));
      for (final alpha in [0, 128, 254]) {
        frame.setPixelRgba(5, 3, 60, 80, 100, alpha);
        final cached = await cache.store(key, image.encodePng(frame, level: 1));
        expect(cached, endsWith('.png'));
        final bytes = await File(cached).readAsBytes();
        expect(bytes, image.encodePng(frame, level: 6));
        expect(image.decodePng(bytes)!.getPixel(5, 3).a, alpha);
        await cache.clear();
      }
    });

    test('无痕只读不改变封面淘汰顺序', () async {
      final bytes = await fixture('page.png');
      final first = File(await cache.store(key, bytes));
      final size = await first.length();
      await first.setLastModified(DateTime.utc(2000));
      final second = File(await cache.store('b' * 64, bytes));
      cache = MangaCoverCache(root, limit: 2 * size);
      expect(await cache.lookup(key, readOnly: true), first.path);
      await cache.store('c' * 64, bytes);
      expect(await first.exists(), isFalse);
      expect(await second.exists(), isTrue);
    });

    test('重开后恢复磁盘 LRU，命中续期，驱逐最久未使用的文件，拒绝复用损坏文件', () async {
      final bytes = await fixture('page.png');
      final file = File(await cache.store(key, bytes));
      final size = await file.length();
      await file.setLastModified(DateTime.utc(2000));
      final other = File(await cache.store('b' * 64, bytes));
      cache = MangaCoverCache(root, limit: 2 * size);
      expect(await cache.lookup(key), file.path);
      expect((await file.lastModified()).isAfter(DateTime.utc(2000)), isTrue);
      await cache.store('c' * 64, bytes);
      expect(await cache.size(), 2 * size);
      expect(await other.exists(), isFalse);
      expect(await cache.lookup('b' * 64), isNull);
      await file.writeAsBytes(Uint8List(size));
      await file.setLastModified(DateTime.utc(2001));
      expect(await cache.lookup(key), isNull);
      expect(await file.exists(), isFalse);
      expect(await cache.clear(), size);
      expect(await cache.size(), 0);
    });

    test('清理时仍在解码的请求不能回填缓存，目录链接不能越过缓存边界', () async {
      final bytes = await fixture('page.png');
      final pending = expectLater(cache.store(key, bytes), throwsA(isA<Exception>()));
      await cache.clear();
      await pending;
      expect(await cache.size(), 0);
      final folder = Directory(path.join(root.path, 'manga_cover_cache'));
      await File(path.join(folder.path, '.interrupted.tmp')).writeAsString('sample');
      expect(await cache.clear(), 6);
      await folder.delete();
      final target = await root.createTemp('link-');
      final keep = await File(path.join(target.path, 'sample')).writeAsString('sample');
      await Link(folder.path).create(target.path);
      await expectLater(cache.clear(), throwsA(isA<FileSystemException>()));
      expect(await keep.readAsString(), 'sample');
    });

    test('JPEG、PNG、WebP 允许尾部填充，原生解码后的缩略图相同', () async {
      expect(MangaCoverCache.maxBytes, 128 << 20);
      for (final name in ['page.jpg', 'page.png', 'page.webp']) {
        final bytes = await fixture(name);
        final padded = Uint8List.fromList([...bytes, 0, 0, 13, 10]);
        final stored = await cache.store(key, padded);
        expect(await File(stored).readAsBytes(), await cache.preview(bytes), reason: name);
        await cache.clear();
      }
    });

    test('拒绝越界、巨图、伪图、不支持格式与截断图片，缓存不留临时文件', () async {
      final png = await fixture('page.png');
      for (final bytes in [
        Uint8List(MangaCoverCache.maxCoverBytes + 1),
        image.encodePng(image.Image(width: 17000, height: 1)),
        utf8.encode('<html>error</html>'),
        utf8.encode('<svg width="200" />'),
        await fixture('page.jp2'),
        Uint8List.sublistView(png, 0, 24),
      ]) {
        await expectLater(cache.store(key, bytes), throwsA(isA<Exception>()));
      }
      await expectLater(cache.store('../escape', png), throwsFormatException);
      expect(await cache.size(), 0);
      expect(await root.list(recursive: true).where((file) => file is File).isEmpty, isTrue);
    });
  });
}
