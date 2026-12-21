import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:superxd/device/manga_signed_verifier.dart';
import 'package:superxd/device/signed_content.dart';
import 'package:superxd/domain/manga_challenge.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_tracker_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/gateway/manga/manga_gateway_workspace.dart';
import 'package:superxd/gateway/manga/manga_remote_http.dart';
import 'package:superxd/local/manga_plugin_icon_cache.dart';
import 'package:superxd/local/manga_plugin_package.dart';
import 'package:superxd/local/manga_plugin_store.dart';
import 'package:superxd/local/manga_remote_vault.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/manga/manga_brand_icons.dart';
import 'package:superxd/toolbox/manga/manga_plugin_icon.dart';

import 'content_signing_support.dart';
import 'manga_native_image_support.dart';
import 'manga_ui_support.dart';

const _id = 'org.example.fixture';
const _icon = 'https://repo.example.org/icons/sample.png';
final _png = File('test/fixtures/manga_native/page.png').readAsBytesSync();
final _webp = File('test/fixtures/manga_native/page.webp').readAsBytesSync();

Uint8List _zip({Uint8List? png, Uint8List? webp, int version = 1}) {
  final manifest = {
    'id': _id,
    'name': '合成图源',
    'version': '$version.0.0',
    'apiVersion': 1,
    'license': 'MIT',
    'network': <Object>[],
    'sources': [
      {
        'stableId': 'main',
        'name': '合成图源',
        'language': 'zh',
        'rating': 'teen',
        'capabilities': ['popular', if (version > 1) 'search'],
      },
    ],
  };
  final archive = Archive()
    ..add(ArchiveFile.string('manifest.json', jsonEncode(manifest)))
    ..add(ArchiveFile.string('index.js', 'defineMangaSource({});'))
    ..add(ArchiveFile.string('LICENSE', 'MIT'));
  if (png != null) archive.add(ArchiveFile.bytes('icon.png', png)..compression = CompressionType.none);
  if (webp != null) archive.add(ArchiveFile.bytes('icon.webp', webp));
  return ZipEncoder().encodeBytes(archive);
}

Map<String, Object?> _catalog(Map<String, Object?> fields, {int version = 1}) => {
  'format': 1,
  'version': version,
  'publishedAt': '2026-01-01T00:00:00Z',
  'plugins': [
    {
      'id': _id,
      'version': '$version.0.0',
      'url': 'https://repo.example.org/plugins/sample.sxdmanga',
      'size': 128,
      'sha256': 'a' * 64,
      ...fields,
    },
  ],
};

MangaCatalogPlugin _plugin(Map<String, Object?> fields) =>
    MangaExtensionCatalog.decode(_catalog(fields)).plugins.single;

class _Policy implements NetworkPolicy {
  NetworkMode mode = NetworkMode.online;
  final checked = <NetworkService>{};

  @override
  bool allows(NetworkService service) {
    checked.add(service);
    return networkModeAllows(mode, service);
  }
}

class _Icons extends Fake implements MangaWorkspacePort {
  final pending = <Completer<String?>>[];
  final cancelled = <int>[];

  @override
  Future<String?> resolvePluginIcon(String repoId, MangaCatalogPlugin plugin, {Future<void>? cancel}) {
    final index = pending.length;
    unawaited(cancel?.then((_) => cancelled.add(index)));
    final request = Completer<String?>();
    pending.add(request);
    return request.future;
  }
}

Future<Directory> _temporaryDirectory() async {
  final root = await Directory.systemTemp.createTemp('manga-icon-');
  addTearDown(() => root.delete(recursive: true));
  return root;
}

void main() {
  test('旧扩展和单张 PNG、WebP 都能解包，图标不经文本解码', () {
    final old = parseMangaPluginPackage(_zip());
    expect(old.iconBytes, isNull);
    expect(old.iconExtension, isNull);
    for (final (ext, bytes, zip) in [('png', _png, _zip(png: _png)), ('webp', _webp, _zip(webp: _webp))]) {
      final package = parseMangaPluginPackage(zip);
      expect(package.iconExtension, ext);
      expect(package.iconBytes, bytes);
      expect(package.sha256, sha256.convert(zip).toString());
    }
  });

  test('扩展拒收双图标、扩展名冒用、伪造文件头、截断和超限图标', () {
    final oversized = Uint8List((128 << 10) + 1)
      ..setAll(0, _png)
      ..setAll((128 << 10) + 1 - 12, _png.sublist(_png.length - 12));
    for (final bytes in [
      _zip(png: _png, webp: _webp),
      _zip(png: _webp),
      _zip(png: Uint8List.fromList(_png)..[0] = 0),
      _zip(png: _png.sublist(0, _png.length - 1)),
      _zip(webp: Uint8List.fromList(_webp)..[8] = 0),
      _zip(webp: Uint8List.fromList(_webp)..[4] = 0),
      _zip(png: oversized),
    ]) {
      expect(() => parseMangaPluginPackage(bytes), throwsFormatException);
    }
  });

  test('图标同样检查 ZIP 本地文件头和内容 CRC', () {
    final zip = _zip(png: _png);
    final header = ZipDirectory().headers(InputMemoryStream(zip)).singleWhere((h) => h.filename == 'icon.png');
    final offset = header.localHeaderOffset;
    final data = ByteData.sublistView(zip);
    final start = offset + 30 + data.getUint16(offset + 26, Endian.little) + data.getUint16(offset + 28, Endian.little);
    expect(zip.sublist(start, start + _png.length), _png);
    for (final position in [offset + 8, offset + 14, offset + 18, offset + 22, offset + 30, start + 16]) {
      final changed = Uint8List.fromList(zip)..[position] ^= 1;
      expect(() => parseMangaPluginPackage(changed), throwsFormatException);
    }
  });

  test('旧目录可省略图标，提供地址时可附带小写 SHA-256', () {
    for (var version = 1; version <= 6; version++) {
      final old = MangaExtensionCatalog.decode(_catalog({}, version: version)).plugins.single;
      expect(old.iconUrl, isNull);
      expect(old.iconSha256, isNull);
    }
    final hash = sha256.convert(_png).toString();
    final item = _plugin({'iconUrl': _icon, 'iconSha256': hash});
    expect(item.iconUrl, Uri.parse(_icon));
    expect(item.iconSha256, hash);
    expect(_plugin({'iconUrl': _icon}).iconSha256, isNull);
  });

  test('目录拒绝跨源、私网、非 HTTPS、额外凭据或参数和非法摘要', () {
    for (final url in [
      'http://repo.example.org/icon.png',
      'https://127.0.0.1/icon.png',
      'https://192.168.1.1/icon.png',
      'https://other.example.org/icon.png',
      'https://repo.example.org:8443/icon.png',
      'https://user@repo.example.org/icon.png',
      '$_icon?x=1',
      '$_icon#part',
    ]) {
      expect(() => _plugin({'iconUrl': url}), throwsFormatException);
    }
    for (final host in ['127.0.0.1', '192.168.1.1', 'repo.local', 'repo.internal', 'repo.lan']) {
      expect(
        () => _plugin({'url': 'https://$host/plugin.sxdmanga', 'iconUrl': 'https://$host/icon.png'}),
        throwsFormatException,
      );
    }
    for (final hash in ['A' * 64, 'g' * 64, 'f' * 63, '0' * 65]) {
      expect(() => _plugin({'iconUrl': _icon, 'iconSha256': hash}), throwsFormatException);
    }
    expect(() => _plugin({'iconSha256': 'a' * 64}), throwsFormatException);
  });

  test('缓存按漫画自动联网策略取图，命中只读磁盘，清理返回实际字节数', () async {
    final cache = MangaPluginIconCache(await _temporaryDirectory());
    final policy = _Policy()..mode = NetworkMode.local;
    final plugin = _plugin({'iconUrl': _icon, 'iconSha256': sha256.convert(_png).toString()});
    final calls = <Uri>[];
    Future<String?> resolve() => cache.resolve(plugin, network: policy, fetch: (url, cancel) async {
      calls.add(url);
      return _png;
    });
    expect(await resolve(), isNull);
    expect(policy.checked, contains(NetworkService.mangaAuto));
    expect(calls, isEmpty);
    policy.mode = NetworkMode.online;
    final file = File((await resolve())!);
    expect(await file.readAsBytes(), _png);
    expect(await resolve(), file.path);
    policy.mode = NetworkMode.local;
    expect(await resolve(), file.path);
    expect(calls, [plugin.iconUrl]);
    expect(await cache.size(), _png.length);
    expect(await cache.clear(), _png.length);
    expect(await cache.size(), 0);
    expect(await file.exists(), isFalse);
    expect(await resolve(), isNull);
    expect(calls, hasLength(1));
  });

  test('缓存拒绝摘要不符、损坏、动画或任一边超过 1024 的图标', () async {
    final cache = MangaPluginIconCache(await _temporaryDirectory());
    final malformed = Uint8List.fromList([..._png.take(8), ..._png.skip(_png.length - 12)]);
    final animated = await File('test/fixtures/manga_native/animated.png').readAsBytes();
    for (final bytes in [_png, malformed, animated, mangaStrip(1025, 1), mangaStrip(1, 1025)]) {
      final digest = identical(bytes, _png) ? '0' * 64 : sha256.convert(bytes).toString();
      await expectLater(
        cache.resolve(
          _plugin({'iconUrl': _icon, 'iconSha256': digest}),
          network: const OnlineNetworkPolicy(),
          fetch: (_, _) async => bytes,
        ),
        throwsFormatException,
      );
      expect(await cache.size(), 0);
    }
  });

  test('仅本机也复核已签摘要，磁盘图标等长替换且时间未变时拒绝展示', () async {
    final cache = MangaPluginIconCache(await _temporaryDirectory());
    final policy = _Policy();
    final plugin = _plugin({'iconUrl': _icon, 'iconSha256': sha256.convert(_png).toString()});
    Future<String?> resolve() => cache.resolve(plugin, network: policy, fetch: (_, _) async => _png);
    final file = File((await resolve())!);
    final modified = await file.lastModified();
    await file.writeAsBytes(Uint8List.fromList(_png)..[16] ^= 1);
    await file.setLastModified(modified);
    policy.mode = NetworkMode.local;
    expect(await resolve(), isNull);
    expect(await cache.size(), 0);
    expect(await file.exists(), isFalse);
  });

  test('取图期间清缓存或切到仅本机，迟到响应不会写回', () async {
    final cache = MangaPluginIconCache(await _temporaryDirectory());
    final policy = _Policy();
    final plugin = _plugin({'iconUrl': _icon});
    for (final clear in [true, false]) {
      final started = Completer<void>();
      final response = Completer<Uint8List>();
      final result = cache.resolve(plugin, network: policy, fetch: (_, _) {
        started.complete();
        return response.future;
      });
      await started.future.timeout(const Duration(seconds: 5));
      if (clear) {
        await cache.clear();
      } else {
        policy.mode = NetworkMode.local;
      }
      response.complete(_png);
      expect(await result, isNull);
      expect(await cache.size(), 0);
    }
  });

  test('目录取图不读取图源会话、不携带凭据、禁跳转且传输不超过 128 KiB', () async {
    final url = Uri.parse(_icon);
    final policy = _Policy()..mode = NetworkMode.local;
    final calls = <http.Request>[];
    var sessionReads = 0;
    final transport = MangaRemoteHttp(
      network: policy,
      readSession: (_) async {
        sessionReads++;
        return MangaChallengeSession.sanitize(rawCookies: {url.host: 'session=fixture'}, allowedHosts: {url.host});
      },
      client: MockClient((request) async {
        calls.add(request);
        if (calls.length == 1) return http.Response('', 302, headers: {'location': '/other.png'});
        return http.Response.bytes(Uint8List((128 << 10) + 1), 200);
      }),
    );
    addTearDown(transport.close);
    final restricted = throwsA(isA<MangaRemoteException>().having((e) => e.code, 'code', MangaErrorCode.restricted));
    await expectLater(transport.pluginIcon(url, null), restricted);
    expect(calls, isEmpty);
    policy.mode = NetworkMode.online;
    await expectLater(transport.pluginIcon(url, null), restricted);
    expect(calls.single.followRedirects, isFalse);
    expect(calls.single.url, url);
    for (final name in ['authorization', 'cookie', 'x-api-key']) {
      expect(calls.single.headers.containsKey(name), isFalse);
    }
    await expectLater(
      transport.pluginIcon(url, null),
      throwsA(isA<MangaRemoteException>().having((e) => e.code, 'code', MangaErrorCode.budgetExceeded)),
    );
    expect(calls, hasLength(2));
    expect(sessionReads, 0);
  });

  test('缓存按总字节数淘汰，重开仍能统计和清除 WebP', () async {
    final dir = await _temporaryDirectory();
    final cache = MangaPluginIconCache(dir, limit: _png.length);
    expect(MangaPluginIconCache.maxBytes, 8 << 20);
    Future<String?> put(String ext, Uint8List bytes) => cache.resolve(
      _plugin({'iconUrl': 'https://repo.example.org/icon.$ext', 'iconSha256': sha256.convert(bytes).toString()}),
      network: const OnlineNetworkPolicy(),
      fetch: (_, _) async => bytes,
    );
    final png = File((await put('png', _png))!);
    final webp = File((await put('webp', _webp))!);
    expect(await png.exists(), isFalse);
    expect(await webp.readAsBytes(), _webp);
    final reopened = MangaPluginIconCache(dir);
    expect(await reopened.size(), _webp.length);
    expect(await reopened.clear(), _webp.length);
  });

  test('安装前探图失败保留旧包，升级到无图版本后清理原图', () async {
    final store = MangaPluginStore(await _temporaryDirectory());
    final old = parseMangaPluginPackage(_zip(png: _png));
    await store.writePackage(old);
    final icon = File((await store.iconPath(old))!);
    final huge = parseMangaPluginPackage(_zip(png: mangaStrip(1, 1025), version: 2));
    await expectLater(store.writePackage(huge), throwsFormatException);
    expect(await store.read(_id), old.bytes);
    expect(await icon.readAsBytes(), _png);
    final update = parseMangaPluginPackage(_zip(version: 2));
    await store.writePackage(update);
    expect(await store.iconPath(update), isNull);
    expect(await icon.exists(), isFalse);
  });

  test('工作区只取已绑定目录的图标，待审、回滚与卸载跟随各自的包', () async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final root = await _temporaryDirectory();
    final policy = _Policy();
    final keys = await TestSigning.create();
    final repoUrl = Uri.https('repo.example.org', '/catalog.json');
    final calls = <Uri>[];
    late Uint8List envelope;
    late Uint8List package;
    Future<void> publish(int version) async {
      package = version == 1 ? _zip(png: _png) : _zip(webp: _webp, version: version);
      final payload = _catalog({
        'size': package.length,
        'sha256': sha256.convert(package).toString(),
        'iconUrl': version == 1 ? _icon : 'https://repo.example.org/icons/sample.webp',
        'iconSha256': sha256.convert(version == 1 ? _png : _webp).toString(),
      }, version: version);
      envelope = utf8.encode(jsonEncode(await keys.seal(payload, SignedContent.mangaPlugin, [keys.offline])));
    }

    await publish(1);
    final workspace = await openMangaGatewayWorkspace(
      root,
      network: policy,
      vault: MemoryMangaRemoteVault(),
      envelopeVerifier: DeviceMangaSignedVerifier(keys: keys.keys),
      client: MockClient((request) async {
        calls.add(request.url);
        if (request.url == repoUrl) return http.Response.bytes(envelope, 200);
        if (request.url.toString() == _icon) {
          return http.Response.bytes(_png, 200, headers: {'content-type': 'image/png'});
        }
        return http.Response.bytes(package, 200);
      }),
    );
    addTearDown(workspace.close);
    Future<MangaInstalledPluginSummary> state() async =>
        (await workspace.installedPlugins()).singleWhere((item) => item.id == _id);
    await workspace.addExtensionRepo(repoUrl, consent: true);
    final repo = (await workspace.extensionRepos()).single;
    final plugin = repo.plugins.single;
    final spoof = _plugin({
      'size': plugin.size,
      'sha256': plugin.sha256,
      'iconUrl': 'https://repo.example.org/other.png',
      'iconSha256': plugin.iconSha256,
    });
    calls.clear();
    expect(await workspace.resolvePluginIcon(repo.id, spoof), isNull);
    policy.mode = NetworkMode.local;
    expect(await workspace.resolvePluginIcon(repo.id, plugin), isNull);
    expect(calls, isEmpty);
    policy.mode = NetworkMode.online;
    final cached = File((await workspace.resolvePluginIcon(repo.id, plugin))!);
    expect(await cached.readAsBytes(), _png);
    expect(calls, [plugin.iconUrl]);
    expect((await workspace.storageBreakdown()).coverCacheBytes, _png.length);
    await workspace.installPlugin(repo.id, _id);
    await workspace.setPluginEnabled(_id, true);
    final installed = File((await state()).iconPath!);
    final source = (await workspace.allSources()).singleWhere((item) => item.pluginId == _id);
    expect(source.iconPath, installed.path);
    await workspace.clearPageCache();
    expect(await cached.exists(), isTrue);
    await workspace.clearCoverCache();
    expect(await cached.exists(), isFalse);
    expect(await installed.readAsBytes(), _png);
    await publish(2);
    await workspace.refreshExtensionRepo(repo.id);
    calls.clear();
    expect(await workspace.resolvePluginIcon(repo.id, plugin), isNull);
    expect(calls, isEmpty);
    final newPlugin = (await workspace.extensionRepos()).single.plugins.single;
    await workspace.installPlugin(repo.id, _id);
    final pending = await state();
    expect(pending.iconPath, installed.path);
    expect(await File(pending.pendingIconPath!).readAsBytes(), _webp);
    await workspace.approvePluginUpgrade(_id);
    expect(await File(pending.pendingIconPath!).exists(), isFalse);
    final updated = File((await state()).iconPath!);
    expect(await updated.readAsBytes(), _webp);
    await workspace.rollbackPlugin(_id);
    final rolledBack = File((await state()).iconPath!);
    expect(await rolledBack.readAsBytes(), _png);
    expect(await updated.exists(), isFalse);
    await workspace.uninstallPlugin(_id);
    expect(await rolledBack.exists(), isFalse);
    await workspace.removeExtensionRepo(repo.id);
    calls.clear();
    expect(await workspace.resolvePluginIcon(repo.id, newPlugin), isNull);
    expect(calls, isEmpty);
  });

  testWidgets('扩展图标显示本机文件，无图标的旧包保留拼图', (tester) async {
    final path = File('test/fixtures/manga_native/page.png').absolute.path;
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      home: Center(child: Row(children: [const MangaPluginIcon(), MangaPluginIcon(iconPath: path, size: 32)])),
    ));
    await tester.until(() => tester.widgetList<RawImage>(find.byType(RawImage)).any((w) => w.image != null), '图标解码');
    expect(find.byIcon(CampusIcons.puzzle), findsOneWidget);
    expect(tester.getSize(find.byType(MangaPluginIcon).first), const Size.square(40));
    expect(tester.getSize(find.byType(MangaPluginIcon).last), const Size.square(32));
    expect(tester.takeException(), isNull);
  });

  testWidgets('隐藏目录不取图，切换仓库取消旧请求且忽略迟到结果', (tester) async {
    final workspace = _Icons();
    final plugin = _plugin({'iconUrl': _icon, 'iconSha256': sha256.convert(_png).toString()});
    Future<void> show(String id, {bool active = true}) => tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      home: Center(child: MangaPluginIcon.catalog(workspace: workspace, repoId: id, plugin: plugin, active: active)),
    ));
    await show('one', active: false);
    expect(workspace.pending, isEmpty);
    expect(find.byIcon(CampusIcons.image), findsOneWidget);
    await show('one');
    await show('two');
    expect(workspace.pending, hasLength(2));
    expect(workspace.cancelled, [0]);
    workspace.pending.first.complete('test/fixtures/manga_native/page.webp');
    await tester.pump();
    expect(find.byType(Image), findsNothing);
    workspace.pending.last.complete('test/fixtures/manga_native/page.png');
    await tester.until(() => tester.widgetList<RawImage>(find.byType(RawImage)).any((w) => w.image != null), '目录图标解码');
    expect(tester.takeException(), isNull);
  });

  for (final palette in [CampusPalette.values.first, CampusPalette.darkValues.first]) {
    testWidgets('追踪与自托管图标在 ${palette.brightness.name} 主题全部解码且尺寸正确', (tester) async {
      await tester.pumpWidget(MaterialApp(
        theme: campusTheme(palette: palette),
        home: Center(
          child: Wrap(spacing: 8, runSpacing: 8, children: [
            for (final provider in MangaTrackerProvider.values)
              MangaTrackerBrandIcon(provider, key: ValueKey(provider)),
            for (final kind in MangaRemoteKind.values) MangaServerBrandIcon(kind, key: ValueKey(kind)),
          ]),
        ),
      ));
      final rendered = find.descendant(of: find.byType(SvgPicture), matching: find.byType(FittedBox));
      await tester.until(
        () => rendered.evaluate().length == 13 &&
            tester.widgetList<RawImage>(find.byType(RawImage)).where((w) => w.image != null).length == 2,
        '等待 10 张追踪矢量图、3 张自托管矢量图和 2 张 WebP 绘制',
      );
      for (final provider in MangaTrackerProvider.values) {
        expect(tester.getSize(find.byKey(ValueKey(provider))), const Size.square(36));
      }
      for (final kind in MangaRemoteKind.values) {
        expect(tester.getSize(find.byKey(ValueKey(kind))), const Size.square(36));
      }
      expect(find.byIcon(CampusIcons.course), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
