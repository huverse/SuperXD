import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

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
import 'package:superxd/domain/campus_log.dart';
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
import 'package:superxd/toolbox/manga/manga_ui.dart';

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
  NetworkService? blocked;
  final checked = <NetworkService>{};

  @override
  bool allows(NetworkService service) {
    checked.add(service);
    return service != blocked;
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

// 白底主体与黑色投影都写入 PNG，阈值由真实解码后的 alpha 判定。
Uint8List _iconPng(int side, int Function(int x, int y) alpha) => mangaTestPng(side, side, (sink) {
  for (var y = 0; y < side; y++) {
    final row = Uint8List(1 + 4 * side);
    for (var x = 0; x < side; x++) {
      final a = alpha(x, y);
      final offset = 1 + x * 4;
      if (a >= 128) row.fillRange(offset, offset + 3, 255);
      row[offset + 3] = a;
    }
    sink.add(row);
  }
});

Uint8List _circlePng() => _iconPng(48, (x, y) {
  final dx = x - 23.5, dy = y - 23.5;
  return dx * dx + dy * dy <= 24 * 24 ? 255 : 0;
});

// 只控制开始时刻，仍由真正的探测器解码、缓存并释放像素。
class _DelayedProbe extends MangaIconProbe {
  final pending = <String, Completer<void>>{};

  @override
  Future<MangaIconMetrics> read(String path) async {
    final start = pending[path] = Completer<void>();
    await start.future;
    return super.read(path);
  }
}

List<ui.Image> _watchImages({void Function(int live)? onCreate}) {
  final images = <ui.Image>[];
  final previous = ui.Image.onCreate;
  ui.Image.onCreate = (image) {
    previous?.call(image);
    images.add(image);
    onCreate?.call(images.where((item) => !item.debugDisposed).length);
  };
  addTearDown(() => ui.Image.onCreate = previous);
  return images;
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

  test('缓存按浏览和扩展策略取图，命中只读磁盘，清理返回实际字节数', () async {
    final cache = MangaPluginIconCache(await _temporaryDirectory());
    final policy = _Policy()..blocked = NetworkService.mangaExtensions;
    final plugin = _plugin({'iconUrl': _icon, 'iconSha256': sha256.convert(_png).toString()});
    final calls = <Uri>[];
    Future<String?> resolve() => cache.resolve(plugin, network: policy, fetch: (url, cancel) async {
      calls.add(url);
      return _png;
    });
    expect(await resolve(), isNull);
    expect(policy.checked, containsAll([NetworkService.mangaBrowse, NetworkService.mangaExtensions]));
    expect(calls, isEmpty);
    policy.blocked = NetworkService.mangaBrowse;
    expect(await resolve(), isNull);
    expect(calls, isEmpty);
    policy.blocked = NetworkService.mangaAuto;
    final file = File((await resolve())!);
    expect(await file.readAsBytes(), _png);
    expect(await resolve(), file.path);
    policy.blocked = NetworkService.mangaExtensions;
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

  test('停用扩展联网后仍复核已签摘要，磁盘图标等长替换且时间未变时拒绝展示', () async {
    final cache = MangaPluginIconCache(await _temporaryDirectory());
    final policy = _Policy();
    final plugin = _plugin({'iconUrl': _icon, 'iconSha256': sha256.convert(_png).toString()});
    Future<String?> resolve() => cache.resolve(plugin, network: policy, fetch: (_, _) async => _png);
    final file = File((await resolve())!);
    final modified = await file.lastModified();
    await file.writeAsBytes(Uint8List.fromList(_png)..[16] ^= 1);
    await file.setLastModified(modified);
    policy.blocked = NetworkService.mangaExtensions;
    expect(await resolve(), isNull);
    expect(await cache.size(), 0);
    expect(await file.exists(), isFalse);
  });

  test('取图期间清缓存或停用扩展联网，迟到响应不会写回', () async {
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
        policy.blocked = NetworkService.mangaExtensions;
      }
      response.complete(_png);
      expect(await result, isNull);
      expect(await cache.size(), 0);
    }
  });

  test('目录取图只跟随公网 HTTPS 跳转，不传会话和凭据，传输不超过 128 KiB', () async {
    final url = Uri.parse(_icon);
    final policy = _Policy()..blocked = NetworkService.mangaExtensions;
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
        if (calls.length == 1) return http.Response('', 302, headers: {'location': 'https://cdn.example.org/icon?id=4'});
        if (calls.length == 2) return http.Response.bytes(_png, 200);
        if (calls.length == 3) return http.Response('', 302, headers: {'location': 'https://nas.local/icon.png'});
        return http.Response.bytes(Uint8List((128 << 10) + 1), 200);
      }),
    );
    addTearDown(transport.close);
    final restricted = throwsA(isA<MangaRemoteException>().having((e) => e.code, 'code', MangaErrorCode.restricted));
    await expectLater(transport.pluginIcon(url, null), restricted);
    expect(calls, isEmpty);
    policy.blocked = NetworkService.mangaAuto;
    expect(await transport.pluginIcon(url, null), _png);
    expect(calls.map((r) => r.url), [url, Uri.parse('https://cdn.example.org/icon?id=4')]);
    for (final request in calls) {
      expect(request.followRedirects, isFalse);
      for (final name in ['authorization', 'cookie', 'x-api-key']) {
        expect(request.headers.containsKey(name), isFalse);
      }
    }
    await expectLater(transport.pluginIcon(url, null), restricted);
    await expectLater(
      transport.pluginIcon(url, null),
      throwsA(isA<MangaRemoteException>().having((e) => e.code, 'code', MangaErrorCode.budgetExceeded)),
    );
    expect(calls, hasLength(4));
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
    policy.blocked = NetworkService.mangaExtensions;
    expect(await workspace.resolvePluginIcon(repo.id, plugin), isNull);
    expect(calls, isEmpty);
    policy.blocked = NetworkService.mangaAuto;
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

  group('MangaIconProbe', () {
    late Directory root;
    setUp(() async {
      root = await _temporaryDirectory();
      MangaIconProbe.reset();
    });
    tearDown(MangaIconProbe.reset);

    String write(String name, Uint8List bytes) {
      final file = File('${root.path}/$name.png')..writeAsBytesSync(bytes);
      return file.path;
    }

    test('白底满幅不缩小，淡投影不计入主体，alpha 128 计入而 127 不计入', () async {
      final full = await MangaIconProbe.measure(write('full', _iconPng(48, (_, _) => 255)));
      expect(full.scale, 1.0);
      expect(full.shift, Offset.zero);
      expect(full.content, const Size.square(1));
      expect(full.hairline, isTrue);

      final shadow = await MangaIconProbe.measure(write('shadow', _iconPng(48, (x, y) => x < 47 && y < 46 ? 255 : 24)));
      expect(shadow.scale, closeTo(48 / 47, 1e-9));
      expect(shadow.shift.dx, closeTo(.5 / 47, 1e-9));
      expect(shadow.shift.dy, closeTo(1 / 47, 1e-9));
      expect(shadow.content.height, closeTo(46 / 47, 1e-9));
      expect(shadow.hairline, isTrue);

      // 主体占边长的 83.33%，且左、上留白分别是 1、3 像素。
      final inset = _iconPng(48, (x, y) => x >= 1 && x <= 40 && y >= 3 && y <= 42 ? 128 : 127);
      final measured = await MangaIconProbe.measure(write('inset', inset));
      expect(measured.scale, 1.2);
      expect(measured.shift.dx, closeTo(3 / 40, 1e-9));
      expect(measured.shift.dy, closeTo(1 / 40, 1e-9));
      expect(measured.hairline, isTrue);

      final tiny = await MangaIconProbe.measure(write('tiny', _iconPng(48, (x, y) => x < 12 && y < 8 ? 255 : 0)));
      expect(tiny.scale, 1.22);
      expect(tiny.content.width, closeTo(12 * 1.22 / 48, 1e-9));
      expect(tiny.content.height, closeTo(8 * 1.22 / 48, 1e-9));
    });

    test('按主体包围盒计算覆盖率，88% 画线，87% 与圆形不画线', () async {
      for (final holes in [12, 13]) {
        // 只掏空内部，不改变 10×10 包围盒。
        final bytes = _iconPng(20, (x, y) {
          if (x >= 10 || y >= 10) return 0;
          return x >= 1 && x <= 8 && y >= 1 && (y - 1) * 8 + x <= holes ? 0 : 255;
        });
        final result = await MangaIconProbe.measure(write('coverage-$holes', bytes));
        expect(result.hairline, holes == 12);
      }
      final circle = await MangaIconProbe.measure(write('circle', _circlePng()));
      expect(circle.scale, 1);
      expect(circle.hairline, isFalse);
    });

    test('超大图等比缩至最长边 48，小图不放大，透明图提前返回也释放像素', () async {
      final images = _watchImages();
      final wide = await MangaIconProbe.measure(write('wide', mangaStrip(3072, 1536)));
      expect(wide.content, const Size(1, .5));
      final blank = await MangaIconProbe.measure(write('blank', _iconPng(13, (_, _) => 0)));
      expect(blank.scale, 1);
      expect(blank.hairline, isFalse);
      expect(images.map((image) => (image.width, image.height)), [(48, 24), (13, 13)]);
      expect(images.every((image) => image.debugDisposed), isTrue);
    });

    test('损坏 PNG 和缺失文件静默按原样展示，不污染缓存或占住队列', () async {
      final previous = campusLog;
      final logs = <String>[];
      campusLog = logs.add;
      addTearDown(() => campusLog = previous);
      final broken = write('broken', _png.sublist(0, 12));
      final probe = MangaIconProbe.instance;
      for (final path in [broken, '${root.path}/missing.png']) {
        final result = await probe.read(path);
        expect(result.scale, 1.0);
        expect(result.shift, Offset.zero);
        expect(result.content, const Size.square(1));
        expect(result.hairline, isFalse);
        expect(probe.peek(path), isNull);
      }
      expect(logs, everyElement(contains('action=measureIcon')));
      expect(logs, hasLength(2));
      write('broken', _iconPng(24, (_, _) => 255));
      expect((await probe.read(broken)).hairline, isTrue);
      expect(probe.cached, 1);
    });

    test('同路径复用进行中和排队的任务，九条路径只放行四条，完成后回收所有像素', () async {
      final probe = MangaIconProbe.instance;
      final bytes = _iconPng(16, (_, _) => 255);
      final paths = [for (var i = 0; i < 9; i++) write('job-$i', bytes)];
      final counts = <int>[];
      final images = _watchImages(onCreate: counts.add);
      // 同一轮内提交，不在断言队列深度前让出事件循环。
      final jobs = paths.map(probe.read).toList();
      expect(probe.read(paths.first), same(jobs.first));
      expect(probe.read(paths.last), same(jobs.last));
      expect(probe.queued, 5);
      final results = await Future.wait(jobs);
      expect(results.every((metrics) => metrics.hairline), isTrue);
      expect(probe.queued, 0);
      expect(probe.cached, 9);
      expect(await probe.read(paths.first), same(results.first));
      expect(images, hasLength(9));
      expect(counts, everyElement(inInclusiveRange(1, 4)));
      expect(images.every((image) => image.debugDisposed), isTrue);
    });

    test('LRU 保留最近访问的 128 条，第 129 条挤掉最久未使用的一条', () async {
      final probe = MangaIconProbe.instance;
      final bytes = _iconPng(4, (_, _) => 255);
      final paths = [for (var i = 0; i < 129; i++) write('lru-$i', bytes)];
      final first = await probe.read(paths.first);
      await probe.read(paths[1]);
      await Future.wait(paths.skip(2).take(126).map(probe.read));
      expect(probe.cached, 128);
      expect(probe.peek(paths.first), same(first));
      final last = await probe.read(paths.last);
      expect(probe.cached, 128);
      expect(probe.peek(paths[1]), isNull);
      expect(probe.peek(paths.first), same(first));
      expect(probe.peek(paths.last), same(last));
    });

    testWidgets('扩展图标只给矩形主体一条内发丝线，圆图无框，留白图放大后居中', (tester) async {
      final white = write('white', _iconPng(48, (_, _) => 255));
      final inset = write('inset', _iconPng(48, (x, y) => x < 40 && y < 36 ? 255 : 0));
      final circle = write('circle', _circlePng());
      final paths = [white, inset, circle];
      final probe = MangaIconProbe.instance;
      // 留白图首帧命中缓存，另两张等待组件异步应用度量。
      await tester.resolve(probe.read(inset));
      await tester.pumpWidget(MaterialApp(
        theme: campusTheme(),
        home: Center(child: Row(children: [
          for (final path in paths) MangaPluginIcon(key: ValueKey(path), iconPath: path),
        ])),
      ));
      await tester.until(
        () => probe.cached == 3 &&
            tester.widgetList<RawImage>(find.byType(RawImage)).where((w) => w.image != null).length == 3,
        '等待三张合成扩展图标',
      );
      await tester.pump();
      expect(find.byType(MangaIconFrame), findsNothing);
      for (final path in paths) {
        final icon = find.byKey(ValueKey(path));
        final frame = find.descendant(of: icon, matching: find.byType(DecoratedBox));
        if (path == circle) {
          expect(frame, findsNothing);
          continue;
        }
        expect(frame, findsOneWidget);
        final decoration = tester.widget<DecoratedBox>(frame).decoration as ShapeDecoration;
        final border = decoration.shape as RoundedSuperellipseBorder;
        expect(border.side.width, .75);
        expect(border.side.color, CampusPalette.values.first.onSurface.withValues(alpha: .09));
        expect(tester.getCenter(frame), tester.getCenter(icon));
        expect(tester.getSize(frame).width, closeTo(40, 1e-9));
        expect(tester.getSize(frame).height, closeTo(path == inset ? 36 : 40, 1e-9));
        if (path == inset) {
          final cover = find.descendant(of: icon, matching: find.byType(MangaCover));
          expect(tester.getSize(cover), const Size.square(48));
          expect(tester.getCenter(cover) - tester.getCenter(icon), const Offset(4, 6));
        }
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('命中度量缓存后文件失效，占位图原位显示且不继承放大、平移和描边', (tester) async {
      final path = write('expired', _iconPng(48, (x, y) => x < 40 && y < 36 ? 255 : 0));
      final probe = MangaIconProbe.instance;
      // 只预热数值，确保 ImageCache 没有可复用的成功帧。
      final metrics = await tester.resolve(probe.read(path));
      expect(metrics.scale, greaterThan(1));
      expect(metrics.shift, isNot(Offset.zero));
      expect(metrics.hairline, isTrue);
      write('expired', Uint8List(0));

      Future<void> show(String file) => tester.pumpWidget(MaterialApp(
        theme: campusTheme(),
        home: Center(child: MangaPluginIcon(iconPath: file)),
      ));
      await show(path);
      final icon = find.byType(MangaPluginIcon);
      final fallback = find.byIcon(CampusIcons.image);
      await tester.until(() => fallback.evaluate().isNotEmpty, '等待失效文件回退到占位图');
      expect(probe.peek(path), same(metrics));
      expect(tester.getCenter(fallback), tester.getCenter(icon));
      final background = find.descendant(of: icon, matching: find.byType(ColoredBox));
      expect(tester.getRect(background), tester.getRect(icon));
      expect(find.descendant(of: icon, matching: find.byType(DecoratedBox)), findsNothing);

      final replacement = write('replacement', _circlePng());
      await show(replacement);
      await tester.until(
        () => probe.peek(replacement) != null &&
            tester.widgetList<RawImage>(find.byType(RawImage)).any((w) => w.image != null),
        '等待换图恢复显示',
      );
      expect(fallback, findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('换路径后旧结果不覆盖圆图，销毁后迟到的度量释放图片且不再刷新', (tester) async {
      final probe = _DelayedProbe();
      MangaIconProbe.instance = probe;
      final old = write('old', _iconPng(32, (x, y) => x < 16 && y < 16 ? 255 : 0));
      final circle = write('circle', _circlePng());
      final last = write('last', _iconPng(19, (_, _) => 255));
      Future<void> show(String path) async {
        await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: Center(child: MangaPluginIcon(iconPath: path))));
        await tester.until(
          () => tester.widgetList<RawImage>(find.byType(RawImage)).any((w) => w.image != null),
          '等待本机文件解码',
        );
      }

      Future<void> release(String path) async {
        probe.pending.remove(path)!.complete();
        await tester.until(() => probe.peek(path) != null, '等待迟到的度量');
        await tester.pump();
      }

      await show(old);
      await show(circle);
      await release(circle);
      await release(old);
      expect(probe.peek(old)!.hairline, isTrue);
      expect(tester.getSize(find.byType(MangaCover)), const Size.square(40));
      expect(find.descendant(of: find.byType(MangaPluginIcon), matching: find.byType(DecoratedBox)), findsNothing);
      await show(last);
      await tester.pumpWidget(const SizedBox.shrink());
      final images = _watchImages();
      await release(last);
      expect(images.single.debugDisposed, isTrue);
      expect(tester.takeException(), isNull);
    });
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
      final frames = find.byType(MangaIconFrame);
      final count = MangaTrackerProvider.values.length + MangaRemoteKind.values.length;
      expect(frames, findsNWidgets(count));
      final borders = find.descendant(of: frames, matching: find.byType(DecoratedBox));
      expect(borders, findsNWidgets(count));
      for (final box in tester.widgetList<DecoratedBox>(borders)) {
        expect(box.position, DecorationPosition.foreground);
        final shape = (box.decoration as ShapeDecoration).shape as RoundedSuperellipseBorder;
        expect(shape.side, BorderSide(color: palette.outlineSubtle, width: .75));
      }
      expect(find.byIcon(CampusIcons.course), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
