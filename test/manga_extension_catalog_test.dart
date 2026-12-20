import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:superxd/device/manga_signed_verifier.dart';
import 'package:superxd/device/signed_content.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/gateway/manga/manga_gateway_workspace.dart';
import 'package:superxd/local/manga_native_adapter.dart';
import 'package:superxd/local/manga_plugin_package.dart';
import 'package:superxd/local/manga_plugin_store.dart';
import 'package:superxd/local/manga_remote_vault.dart';
import 'package:superxd/local/manga_source_vault.dart';

import 'content_signing_support.dart';

const _id = 'org.example.fixture';
const _name = '合成测试图源';
final _repo = Uri.https('repo.example.org', '/private/catalog.json');
const _script = '''
defineMangaSource({popular:input=>({type:"Done",value:{items:[{key:"k",title:input.preferences.token||input.preferences.label}]}})});
''';

Map<String, Object?> _manifest(String version, {bool expand = false}) => {
  'id': _id,
  'name': _name,
  'version': version,
  'apiVersion': 1,
  'license': 'MIT',
  'network': [
    {
      'origin': 'https://books.example.org',
      'pathPrefix': expand ? '/' : '/feed',
      'methods': ['GET'],
      'purpose': 'metadata',
    },
  ],
  'sources': [
    {
      'stableId': 'main',
      'name': _name,
      'language': 'zh',
      'rating': 'teen',
      'capabilities': ['popular', 'search', 'chapters', 'pages'],
      'preferences': [
        {'id': 'token', 'type': 'text', 'label': '访问码', 'sensitive': true},
        {'id': 'label', 'type': 'text', 'label': '标记', 'defaultValue': '初始值'},
      ],
    },
  ],
};

Uint8List _zip(
  String version, {
  bool expand = false,
  ArchiveFile? extra,
  ArchiveFile? code,
  Map<String, Object?>? overrides,
}) {
  final archive = Archive()
    ..add(ArchiveFile.string('manifest.json', jsonEncode({..._manifest(version, expand: expand), ...?overrides})))
    ..add(code ?? ArchiveFile.string('index.js', _script))
    ..add(ArchiveFile.string('LICENSE', 'MIT'));
  if (extra != null) archive.add(extra);
  for (final file in archive.files) {
    file.lastModTime = 1700000000;
  }
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

class _Policy implements NetworkPolicy {
  NetworkMode mode = NetworkMode.online;
  @override
  bool allows(NetworkService service) => networkModeAllows(mode, service);
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  test('ZIP 按原字节校验，拒绝重复、越界路径、链接、加密、未知压缩、非 UTF-8、大小和契约越界', () {
    final good = _zip('1.0.0');
    expect(good, _zip('1.0.0'));
    final package = parseMangaPluginPackage(good);
    expect(package.sha256, sha256.convert(good).toString());
    expect(package.script, _script);
    expect(package.license, 'MIT');
    final duplicate = _zip('1.0.0', extra: ArchiveFile.string('other.js', 'a'));
    for (var i = 0; i <= duplicate.length - 8; i++) {
      if (ascii.decode(duplicate.sublist(i, i + 8), allowInvalid: true) == 'other.js') {
        duplicate.setAll(i, ascii.encode('index.js'));
      }
    }
    // 同时伪造中央目录和本地文件头里的原始长度，实际 Deflate 展开有 4 MiB。
    final bomb = _zip('1.0.0', code: ArchiveFile.string('index.js', 'a' * (4 << 20)));
    final header = ByteData.sublistView(bomb);
    var patched = 0;
    for (var i = 0; i < bomb.length - 28; i++) {
      final signature = header.getUint32(i, Endian.little);
      final offset = switch (signature) {
        0x04034b50 => 22,
        0x02014b50 => 24,
        _ => 0,
      };
      if (offset != 0 && header.getUint32(i + offset, Endian.little) == 4 << 20) {
        header.setUint32(i + offset, 1, Endian.little);
        patched++;
      }
    }
    expect(patched, 2);
    for (final bytes in [
      bomb,
      duplicate,
      Uint8List(1 + (1 << 20)),
      Uint8List(0),
      Uint8List.fromList(good)..[6] = 1,
      Uint8List.fromList(good)..[8] = 19,
      _zip('1.0.0', code: ArchiveFile.string('../index.js', 'a')),
      _zip('1.0.0', code: ArchiveFile.symlink('index.js', 'LICENSE')),
      _zip('1.0.0', code: ArchiveFile.bytes('index.js', [0xff])),
      _zip('1.0.0', code: ArchiveFile.string('index.js', 'x' * ((1 << 20) + 1))),
      _zip('1.0.0', overrides: {'padding': 'x' * (64 << 10)}),
      _zip('1.0.0', overrides: {'apiVersion': 2}),
      _zip('1.0.0', overrides: {'license': 'unknown'}),
    ]) {
      expect(() => parseMangaPluginPackage(bytes), throwsFormatException);
    }
  });

  test('语义版本、网络授权只认完整路径段，权限收窄免重审', () {
    final parse = MangaPluginVersion.parse;
    expect(parse('1.1.0-beta.11').compareTo(parse('1.1.0-beta.2')), greaterThan(0));
    expect(parse('1.1.0-beta.11').compareTo(parse('1.1.0')), lessThan(0));
    for (final version in ['1.0', '01.0.0', '1.0.0-01']) {
      expect(() => parse(version), throwsFormatException);
    }
    final base = MangaPluginManifest.decode(_manifest('1.0.0'));
    final wide = MangaPluginManifest.decode(_manifest('2.0.0', expand: true));
    expect(base.scope.difference(wide.scope).isEmpty, isTrue);
    expect(wide.scope.difference(base.scope).entries, hasLength(1));
    expect(base.sources.single.sourceId, wide.sources.single.sourceId);
    final rule = base.network.single;
    expect(rule.allows(Uri.https('books.example.org', '/feed/sub'), 'GET', 'metadata'), isTrue);
    expect(rule.allows(Uri.https('books.example.org', '/feed2'), 'GET', 'metadata'), isFalse);
    for (final origin in [
      'http://books.example.org',
      'https://localhost',
      'https://127.0.0.1',
      'https://192.168.0.1',
      'https://a:b@books.example.org',
    ]) {
      expect(
        () => MangaPluginManifest.decode({
          ..._manifest('1.0.0'),
          'network': [
            {
              'origin': origin,
              'methods': ['GET'],
              'pathPrefix': '/',
              'purpose': 'metadata',
            },
          ],
        }),
        throwsFormatException,
      );
    }
    expect(
      () => MangaPluginManifest.decode({..._manifest('1.0.0'), 'minAppBuild': 20}, appBuild: 19),
      throwsFormatException,
    );
  });

  test('敏感偏好分源隔离，损坏时保留原值，文件槽上限及清除', () async {
    final storage = <String, String>{};
    final vault = MemoryMangaSourceVault(storage);
    await vault.save('js_12345', {'token': 'secret'});
    expect(await vault.read('js_23456'), isEmpty);
    expect(await vault.read('js_12345'), {'token': 'secret'});
    final key = storage.keys.single;
    storage[key] = '{';
    await expectLater(
      vault.read('js_12345'),
      throwsA(isA<MangaRemoteException>().having((e) => e.code, 'code', MangaErrorCode.corrupt)),
    );
    expect(storage[key], '{');
    final base = await Directory.systemTemp.createTemp('manga-store-');
    addTearDown(() => base.delete(recursive: true));
    final store = MangaPluginStore(base);
    for (var i = 0; i < 20; i++) {
      await store.write('fixture.$i', Uint8List.fromList([i]));
    }
    await expectLater(store.write('fixture.20', Uint8List(1)), throwsStateError);
    await expectLater(store.read('../fixture.0'), throwsFormatException);
    expect(await store.read('fixture.19'), [19]);
    await store.deleteAll();
    expect(await base.list().isEmpty, isTrue);
  });

  group('真实 Ed25519 扩展目录', () {
    late TestSigning keys;
    late MangaWorkspacePort workspace;
    late MemoryMangaSourceVault vault;
    late Directory root;
    late _Policy policy;
    late List<Uri> calls;
    http.Response Function(http.Request)? image;
    late Uint8List envelope;
    late Uint8List package;
    Future<void> publish(
      int serial,
      String version, {
      bool expand = false,
      List<String> withdrawn = const [],
      SignedContent content = SignedContent.mangaPlugin,
      bool expired = false,
      Map<String, Object?>? overrides,
      String? script,
    }) async {
      package = _zip(version, expand: expand, overrides: overrides,
          code: script == null ? null : ArchiveFile.string('index.js', script));
      final published = DateTime.now().toUtc().subtract(const Duration(days: 2));
      final payload = {
        'format': 1,
        'version': serial,
        'publishedAt': published.toIso8601String(),
        if (expired) 'expiresAt': published.add(const Duration(days: 1)).toIso8601String(),
        'plugins': [
          for (final item in [version, ...withdrawn])
            {
              'id': overrides?['id'] ?? _id,
              'name': _name,
              'version': item,
              'url': 'https://repo.example.org/plugin.sxdmanga',
              'sha256': sha256.convert(package).toString(),
              'size': package.length,
              'withdrawn': withdrawn.contains(item),
            },
        ],
      };
      envelope = utf8.encode(jsonEncode(await keys.seal(payload, content, [keys.offline])));
    }

    Future<void> open() async {
      workspace = await openMangaGatewayWorkspace(
        root,
        network: policy,
        vault: MemoryMangaRemoteVault(),
        sourceVault: vault,
        envelopeVerifier: DeviceMangaSignedVerifier(keys: keys.keys),
        client: MockClient((request) async {
          calls.add(request.url);
          if (request.url.host == 'a.cdn.example.com') return image!(request);
          return http.Response.bytes(request.url == _repo ? envelope : package, 200);
        }),
      );
    }

    Future<String> add() async {
      await workspace.addExtensionRepo(_repo, consent: true);
      return (await workspace.extensionRepos()).single.id;
    }

    Future<MangaInstalledPluginSummary> state() async =>
        (await workspace.installedPlugins()).singleWhere((item) => item.id == _id);

    setUp(() async {
      calls = [];
      image = null;
      vault = MemoryMangaSourceVault();
      policy = _Policy();
      root = await Directory.systemTemp.createTemp('manga-catalog-');
      addTearDown(() async {
        if (await root.exists()) await root.delete(recursive: true);
      });
      keys = await TestSigning.create();
      await open();
      addTearDown(() => workspace.close());
      await publish(1, '1.0.0');
    });

    test('仅本机和未同意均零请求，签名不可跨域，过期拒绝，重开后仍防回退', () async {
      expect(SignedContent.mangaPlugin.domain, 'SXD1-mangaplugin\n');
      expect((await workspace.installedPlugins()).single.enabled, isFalse);
      await expectLater(workspace.addExtensionRepo(_repo, consent: false), throwsA(isA<MangaRemoteException>()));
      policy.mode = NetworkMode.local;
      await expectLater(add(), throwsA(isA<MangaRemoteException>()));
      expect(calls, isEmpty);
      policy.mode = NetworkMode.online;
      await publish(1, '1.0.0', content: SignedContent.eduPlugin);
      await expectLater(add(), throwsA(isA<MangaRemoteException>()));
      await publish(1, '1.0.0', expired: true);
      await expectLater(add(), throwsA(isA<MangaRemoteException>()));
      expect(await workspace.extensionRepos(), isEmpty);
      await publish(3, '1.0.0');
      final id = await add();
      await workspace.close();
      await open();
      await publish(2, '1.0.0');
      await expectLater(workspace.refreshExtensionRepo(id), throwsA(isA<MangaRemoteException>()));
      expect((await workspace.extensionRepos()).single.version, 3);
    });

    test('签名扩展从游标到入架保留简介和封面，读图使用解析后的请求头和分块', () async {
      const origin = 'https://catalog.example.com';
      const cdn = 'https://a.cdn.example.com';
      const script = r'''
const done = value => ({type:'Done', value})
const book = {key:'k', title:'合成示例'}
const headers = {Referer:'https://catalog.example.com/books'}
defineMangaSource({
  popular: input => done(input.cursor === 'next'
    ? {items:[{...book, synopsis:'第一行\r\n第二行', cover:{url:'https://a.cdn.example.com/p/cover', headers}}]}
    : {items:[], nextCursor:'next'}),
  details: () => done(book),
  chapters: () => done([{key:'c', title:'第一话'}]),
  pages: () => done([{uri:'https://a.cdn.example.com/p/1', headers:{...headers, Accept:'image/jpeg'}}]),
  resolveImage: () => done({url:'https://a.cdn.example.com/p/final', headers:{accept:'image/png'},
    descramble:{mode:'grid', rows:1, cols:2, order:[1,0]}})
})
''';
      await publish(2, '1.1.0', script: script, overrides: {
        'pacing': {'requests': 30, 'windowMs': 10000},
        'network': [
          {'origin': origin, 'methods': ['GET'], 'purpose': 'metadata', 'pathPrefix': '/books'},
          {'origin': 'https://cdn.example.com', 'includeSubdomains': true,
            'methods': ['GET'], 'purpose': 'image', 'pathPrefix': '/p'},
        ],
        'sources': [
          {'stableId': 'main', 'name': _name, 'language': 'zh', 'rating': 'teen',
            'capabilities': ['popular', 'details', 'chapters', 'pages', 'resolveImage']},
        ],
      });
      final png = await File('test/fixtures/manga_native/page.png').readAsBytes();
      final images = <http.Request>[];
      image = (request) {
        images.add(request);
        return http.Response.bytes(png, 200, headers: {'content-type': 'image/png'});
      };
      await workspace.installPlugin(await add(), _id);
      await workspace.setPluginEnabled(_id, true);
      final source = (await state()).manifest.sources.single.instanceId;
      final first = await workspace.browseSource(source);
      expect(first.nextCursor, 'next');
      final item = (await workspace.browseSource(source, cursor: first.nextCursor)).items.single;
      expect(item.description, '第一行\n第二行');
      final cached = await workspace.resolveRemoteCover(source, item.cover!);
      expect(cached, isNotNull);
      final id = await workspace.syncSourceManga(source, item);
      final record = (await workspace.manga(id))!;
      expect(record.data.description, item.description);
      expect(record.coverPath, isNot(cached));
      await workspace.clearPageCache();
      expect(await File(cached!).exists(), isFalse);
      expect(await File(record.coverPath!).exists(), isTrue);
      final chapter = (await workspace.chapters(id)).single.id;
      Future<void> read() async {
        final session = await workspace.openChapter(chapter);
        final request = mangaLocalRequest(MangaPurpose.read);
        final page = await workspace.openReaderPage(chapter, 0, request);
        try {
          const corner = MangaReaderTileSpec(source: (x: 0, y: 0, width: 1, height: 1));
          // 原图右半的绿色应被换到左上角。
          expect((await page.decodeTile(corner, request)).pixels, [10, 200, 80, 255]);
        } finally {
          await page.close();
          await session.onClose!();
        }
      }
      await read();
      final published = workspace.watchDownloads().firstWhere(
        (tasks) => tasks.any((task) => task.chapterId == chapter && !task.running),
      );
      await workspace.enqueueDownloads([chapter]);
      expect((await published.timeout(const Duration(seconds: 10))).single.status, MangaDownloadStatus.published);
      await read();
      expect(images.map((request) => request.url.toString()), ['$cdn/p/cover', '$cdn/p/final', '$cdn/p/final']);
      expect(images.map((request) => request.headers['referer']), everyElement('$origin/books'));
      expect(images.last.headers['accept'], 'image/png');
    });

    test('篡改、长度不符或最低构建不满足均不能安装', () async {
      final id = await add();
      package[12] ^= 1;
      await expectLater(workspace.installPlugin(id, _id), throwsA(isA<MangaRemoteException>()));
      package = Uint8List.sublistView(package, 1);
      await expectLater(workspace.installPlugin(id, _id), throwsA(isA<MangaRemoteException>()));
      await publish(2, '1.1.0', overrides: {'minAppBuild': 999999});
      await workspace.refreshExtensionRepo(id);
      await expectLater(workspace.installPlugin(id, _id), throwsA(isA<MangaRemoteException>()));
      expect(await workspace.installedPlugins(), hasLength(1));
    });

    test('损坏文件隔离到单包，不阻塞同仓库其他扩展撤回及管理', () async {
      final repo = await add();
      await workspace.installPlugin(repo, _id);
      await workspace.setPluginEnabled(_id, true);
      final source = (await state()).manifest.sources.single.instanceId;
      expect((await state()).repoId, repo);
      await workspace.setSourcePinned(source, true);
      await workspace.touchSource(source);
      await workspace.browseSource(source);
      const other = 'org.example.other';
      await publish(2, '1.0.0', overrides: {'id': other});
      await workspace.refreshExtensionRepo(repo);
      await workspace.installPlugin(repo, other);
      await workspace.setPluginEnabled(other, true);
      await MangaPluginStore(root).write(_id, Uint8List.fromList([0, 1]));
      await publish(3, '2.0.0', overrides: {'id': other}, withdrawn: ['1.0.0']);
      await workspace.refreshExtensionRepo(repo);
      expect((await state()).corrupted, isTrue);
      final revoked = (await workspace.installedPlugins()).singleWhere((p) => p.id == other);
      expect(revoked.revoked, isTrue);
      expect(revoked.enabled, isFalse);
      expect((await workspace.aggregateSearch('漫画')).single.source.kind, MangaRuntimeKind.local);
      await expectLater(workspace.browseSource(source), throwsA(isA<MangaRemoteException>()));
      await workspace.uninstallPlugin(_id);
      final overview = await workspace.overview();
      expect(overview.pinnedSourceIds, isEmpty);
      expect(overview.recentSourceIds, isEmpty);
      expect(await MangaPluginStore(root).read(_id), isNull);
    });

    test('敏感标识切换后隔离旧值，过期确认与表单不得写入新版', () async {
      final repo = await add();
      await workspace.installPlugin(repo, _id);
      await workspace.setPluginEnabled(_id, true);
      final v1 = (await state()).manifest;
      final source = v1.sources.single.instanceId;
      await workspace.setSourcePinned(source, true);
      await workspace.touchSource(source);
      await workspace.saveSourcePreferences(source, {'token': 'synthetic-secret', 'label': '旧标记'});
      final schema = _manifest('2.0.0');
      final spec = (schema['sources'] as List<Object?>).single as Map<String, Object?>;
      spec['preferences'] = [
        {'id': 'token', 'type': 'text', 'label': '标记', 'defaultValue': '新标记'},
        {'id': 'label', 'type': 'text', 'label': '访问码', 'sensitive': true},
      ];
      await publish(2, '2.0.0', overrides: schema);
      await workspace.refreshExtensionRepo(repo);
      final conflict = throwsA(isA<MangaRemoteException>().having((e) => e.code, 'code', MangaErrorCode.conflict));
      await expectLater(workspace.installPlugin(repo, _id, expectedVersion: v1.version), conflict);
      await workspace.installPlugin(repo, _id);
      await expectLater(workspace.approvePluginUpgrade(_id, expectedVersion: v1.version), conflict);
      await workspace.approvePluginUpgrade(_id, expectedVersion: const MangaPluginVersion(2, 0, 0));
      await expectLater(
        workspace.saveSourcePreferences(source, {'token': 'synthetic-secret'}, expectedVersion: v1.version),
        conflict,
      );
      await expectLater(workspace.setPluginEnabled(_id, true, expectedVersion: v1.version), conflict);
      expect(await vault.read(source), isEmpty);
      expect(await workspace.sourcePreferences(source), {'token': '新标记', 'label': ''});
      expect((await workspace.browseSource(source)).items.single.title, '新标记');
      await workspace.saveSourcePreferences(source, {'label': 'secret-v2'});
      await workspace.rollbackPlugin(_id);
      final overview = await workspace.overview();
      expect(overview.pinnedSourceIds, {source});
      expect(overview.recentSourceIds, [source]);
      expect(await vault.read(source), isEmpty);
      expect((await workspace.browseSource(source)).items.single.title, '初始值');
    });

    test('扩权待审期间仍运行旧版，敏感偏好不传 JS，确认、回滚、撤销和清空', () async {
      final id = await add();
      await workspace.installPlugin(id, _id);
      expect((await state()).enabled, isFalse);
      await workspace.setPluginEnabled(_id, true);
      final source = (await state()).manifest.sources.single.instanceId;
      await workspace.saveSourcePreferences(source, {'token': 'synthetic-secret', 'label': '普通偏好'});
      expect(await vault.read(source), {'token': 'synthetic-secret'});
      expect((await workspace.browseSource(source)).items.single.title, '普通偏好');
      await publish(2, '1.1.0', expand: true);
      await workspace.refreshExtensionRepo(id);
      await workspace.installPlugin(id, _id);
      final pending = await state();
      expect(pending.repoId, id);
      expect(pending.pendingExpandedScope!.entries.single, contains('https://books.example.org/'));
      expect(pending.manifest.version.toString(), '1.0.0');
      expect((await workspace.browseSource(source)).items.single.title, '普通偏好');
      await workspace.approvePluginUpgrade(_id);
      expect((await state()).manifest.version.toString(), '1.1.0');
      await workspace.rollbackPlugin(_id);
      expect((await state()).manifest.version.toString(), '1.0.0');
      await publish(3, '1.2.0');
      await workspace.refreshExtensionRepo(id);
      await workspace.installPlugin(id, _id);
      expect((await state()).previousVersion.toString(), '1.0.0');
      await publish(4, '1.3.0', withdrawn: ['1.0.0', '1.2.0']);
      await workspace.refreshExtensionRepo(id);
      expect((await state()).revoked, isTrue);
      expect((await state()).enabled, isFalse);
      await expectLater(workspace.rollbackPlugin(_id), throwsA(isA<MangaRemoteException>()));
      await expectLater(workspace.setPluginEnabled(_id, true), throwsA(isA<MangaRemoteException>()));
      await expectLater(workspace.browseSource(source), throwsA(isA<MangaRemoteException>()));
      await workspace.clearData();
      expect(await vault.read(source), isEmpty);
      expect(await Directory('${root.path}/plugins').exists(), isFalse);
    });
  });
}
