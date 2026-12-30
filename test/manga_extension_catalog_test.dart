import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show ChangeNotifier;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:superxd/device/manga_signed_verifier.dart';
import 'package:superxd/device/signed_content.dart';
import 'package:superxd/domain/endpoint_route.dart';
import 'package:superxd/domain/manga_challenge.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/gateway/endpoint_route_hub.dart';
import 'package:superxd/gateway/manga/manga_gateway_workspace.dart';
import 'package:superxd/local/manga_database.dart';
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

// 镜像测试用合成载荷替代中心私钥。真实验签、错钥与域隔离见下方 Ed25519 组。
final class _CenterVerifier implements MangaSignedEnvelopeVerifier {
  _CenterVerifier(this.pin);
  final MangaRepoSigningKey pin;
  @override
  Future<Uint8List> verify(Object? envelope) => throw UnimplementedError();
  @override
  Future<MangaVerifiedEnvelope> inspect(Object? envelope) async =>
      (payload: utf8.encode(jsonEncode(envelope)), signer: pin, official: false);
  @override
  Future<Uint8List> verifyPinned(Object? envelope, MangaRepoSigningKey pinnedKey) async {
    expect(pinnedKey, pin);
    return utf8.encode(jsonEncode(envelope));
  }
}

class _Policy extends ChangeNotifier implements NetworkPolicy {
  NetworkService? denied;
  void toggle(NetworkService? service) {
    denied = service;
    notifyListeners();
  }

  void Function()? onExtensions;

  @override
  bool allows(NetworkService service) {
    if (service == NetworkService.mangaExtensions) onExtensions?.call();
    return service != denied && networkModeAllows(NetworkMode.local, service);
  }
}

final class _SessionStorage extends MapView<String, String> {
  _SessionStorage() : super(<String, String>{});

  final failure = StateError('会话删除失败');
  final attempts = <Object?>[];
  String? blocked;
  void Function(Object?)? onRemove;

  @override
  String? remove(Object? key) {
    onRemove?.call(key);
    if (blocked != null) {
      attempts.add(key);
      if (key == blocked) throw failure;
    }
    return super.remove(key);
  }
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  test('仓库公钥的指纹按原始 32 字节计算，标识和公钥共同决定绑定', () {
    const publicKey = 'AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8';
    const fingerprint = '630DCD2966C4336691125448BBB25B4FF412A49C732DB2C8ABC1B8581BD710DD';
    final key = MangaRepoSigningKey(keyId: 'repo-1.0_a', publicKey: publicKey);
    expect(key.fingerprint, fingerprint);
    expect(key.formattedFingerprint, '630DCD29 66C43366 91125448 BBB25B4F F412A49C 732DB2C8 ABC1B858 1BD710DD');
    final normalize = MangaRepoSigningKey.normalizeFingerprint;
    expect(normalize(key.formattedFingerprint.toLowerCase().replaceAll(' ', ':\n-')), fingerprint);
    expect(normalize(fingerprint), fingerprint);
    for (final invalid in ['', 'FF', 'A' * 63, 'A' * 65, 'G' * 64]) {
      expect(normalize(invalid), isNull);
    }
    final same = MangaRepoSigningKey(keyId: key.keyId, publicKey: publicKey);
    expect(key, same);
    expect(key.hashCode, same.hashCode);
    expect(key, isNot(MangaRepoSigningKey(keyId: 'other', publicKey: publicKey)));
    expect(key, isNot(MangaRepoSigningKey(keyId: key.keyId, publicKey: 'A' * 43)));
    for (final id in ['', 'Repo', 'a' * 33, '_repo', 'repo key']) {
      expect(() => MangaRepoSigningKey(keyId: id, publicKey: publicKey), throwsFormatException);
    }
    for (final encoded in ['A' * 42, 'A' * 44, '$publicKey=', publicKey.replaceFirst('8', '9')]) {
      expect(() => MangaRepoSigningKey(keyId: 'repo', publicKey: encoded), throwsFormatException);
    }
  });

  test('旧目录可省略仓库资料，新增名称和网站要通过清单的文本与公网地址校验', () {
    const catalog = {'format': 1, 'version': 1, 'publishedAt': '2026-01-01T00:00:00Z', 'plugins': <Object>[]};
    final old = MangaExtensionCatalog.decode(catalog);
    expect(old.name, isNull);
    expect(old.website, isNull);
    final current = MangaExtensionCatalog.decode({...catalog, 'name': '示例仓库', 'website': 'https://example.com'});
    expect(current.name, '示例仓库');
    expect(current.website, Uri.https('example.com'));
    for (final invalid in [
      {'name': 'a' * 81},
      {'name': '示例\u202e仓库'},
      {'name': '\n'},
      {'website': 'http://example.com'},
      {'website': 'https://user@example.com'},
      {'website': 'https://repo.example.com/%2e%2e'},
    ]) {
      expect(() => MangaExtensionCatalog.decode({...catalog, ...invalid}), throwsFormatException);
    }
  });

  group('签名者归属', () {
    late TestSigning keys;
    late DeviceMangaSignedVerifier verifier;
    const content = SignedContent.mangaPlugin;
    const payload = {'version': 1};
    final malformed = throwsA(isA<SignedEnvelopeException>().having((e) => e.reason, 'reason', 'malformed'));
    final unverified = throwsA(isA<SignedEnvelopeException>().having((e) => e.reason, 'reason', 'unverified'));
    Map<String, String> declare(TrustedSigningKey key) => {'keyId': key.keyId, 'publicKey': key.publicKey};
    MangaRepoSigningKey pin(TrustedSigningKey key) => MangaRepoSigningKey(keyId: key.keyId, publicKey: key.publicKey);

    setUpAll(() async {
      keys = await TestSigning.create();
      verifier = DeviceMangaSignedVerifier(keys: keys.keys);
    });

    test('多签跳过未验过的同名公钥，官方验过后忽略 signers，第三方也必须返回实际签名者', () async {
      final first = keys.release.trusted;
      final second = keys.offline.trusted;
      final envelope = await keys.seal(payload, content, [keys.stranger, keys.offline]);
      expect(keys.stranger.trusted.keyId, first.keyId);
      final official = DeviceMangaSignedVerifier(keys: [
        TrustedSigningKey(first.keyId, first.publicKey, {content}),
        second,
      ]);
      final withInvalidSigners = {...envelope, 'signers': false};
      final result = await official.inspect(withInvalidSigners);
      expect(result.official, isTrue);
      expect(result.signer, pin(second));
      MangaRepoSigningKey? reported;
      expect(await official.verify(withInvalidSigners, onVerified: (key) => reported = key), result.payload);
      expect(reported, pin(second));
      final declared = {...envelope, 'signers': [declare(first), declare(second)]};
      final preview = await const DeviceMangaSignedVerifier(keys: []).inspect(declared);
      expect(preview.official, isFalse);
      expect(preview.signer, pin(second));
    });

    test('第三方自声明不授信，固定后不读取声明，错误域与冒名公钥仍然拒绝', () async {
      final signer = keys.stranger.trusted;
      final sealed = await keys.seal(payload, content, [keys.stranger]);
      final envelope = {...sealed, 'signers': [declare(signer)]};
      final preview = await verifier.inspect(envelope);
      expect(preview.official, isFalse);
      expect(preview.signer, pin(signer));
      expect(utf8.decode(preview.payload), jsonEncode(payload));
      await expectLater(verifier.verify(envelope), unverified);
      await expectLater(verifier.verifyPinned(envelope, pin(keys.release.trusted)), unverified);
      expect(await verifier.verifyPinned({...sealed, 'signers': false}, pin(signer)), preview.payload);
      await expectLater(verifier.inspect(sealed), unverified);
      await expectLater(verifier.inspect({...sealed, 'signers': [declare(keys.release.trusted)]}), unverified);
      final wrongDomain = await keys.seal(payload, SignedContent.eduPlugin, [keys.stranger]);
      await expectLater(verifier.inspect({...wrongDomain, 'signers': [declare(signer)]}), unverified);
      await expectLater(verifier.verifyPinned(wrongDomain, pin(signer)), unverified);
    });

    test('登记为别名的内置漫画公钥仍归官方，其他签名域的内置公钥仅作第三方', () async {
      final sealed = await keys.seal(payload, content, [keys.offline]);
      final signature = (sealed['signatures']! as List<Map<String, String>>).single;
      const alias = 'alias';
      final renamed = {
        ...sealed,
        'signatures': [{...signature, 'keyId': alias}],
        'signers': [{...declare(keys.offline.trusted), 'keyId': alias}],
      };
      final result = await verifier.inspect(renamed);
      expect(result.official, isTrue);
      expect(result.signer.keyId, alias);
      expect(result.signer.publicKey, keys.offline.trusted.publicKey);
      await expectLater(verifier.verify(renamed), unverified);
      final other = await keys.seal(payload, content, [keys.release]);
      final preview = await verifier.inspect({...other, 'signers': [declare(keys.release.trusted)]});
      expect(preview.official, isFalse);
    });

    test('声明列表必须完整有效，不允许重复标识、过多密钥、非规范编码或部分错误', () async {
      final sealed = await keys.seal(payload, content, [keys.stranger]);
      final key = declare(keys.stranger.trusted);
      for (final signers in [
        null,
        key,
        <Object>[],
        [key, null],
        [key, declare(keys.release.trusted)],
        [key, {...key, 'keyId': 'invalid!'}],
        [key, {...key, 'keyId': 'second', 'publicKey': 'AA'}],
        [for (var i = 0; i <= signedEnvelopeSignatureMax; i++) {...key, 'keyId': 'id$i'}],
      ]) {
        await expectLater(verifier.inspect({...sealed, 'signers': signers}), malformed);
      }
      await expectLater(verifier.inspect({...sealed, 'signed': '!', 'signers': [key]}), malformed);
    });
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

  test('扩展包接受原许可列表以外的 SPDX 标识', () {
    for (final license in ['CC0-1.0', 'Unlicense', 'AGPL-3.0', 'GPL-2.0']) {
      final bytes = _zip('1.0.0', overrides: {'license': license});
      expect(parseMangaPluginPackage(bytes).manifest.license, license);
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
    for (var i = 0; i < 50; i++) {
      await store.writeCatalog('repo.$i', Uint8List.fromList([i]));
    }
    await expectLater(store.writeCatalog('repo.50', Uint8List(1)), throwsStateError);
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
    Future<http.Response> Function(http.Request)? distribution;
    late Uint8List envelope;
    late Uint8List package;
    final restricted = throwsA(isA<MangaRemoteException>().having((e) => e.code, 'code', MangaErrorCode.restricted));
    Future<void> publish(
      int serial,
      String version, {
      bool expand = false,
      List<String> withdrawn = const [],
      bool onlyWithdrawn = false,
      SignedContent content = SignedContent.mangaPlugin,
      bool expired = false,
      Map<String, Object?>? overrides,
      Map<String, int> catalogRequirements = const {},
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
          for (final item in [if (!onlyWithdrawn) version, ...withdrawn])
            {
              'id': overrides?['id'] ?? _id,
              'name': _name,
              'version': item,
              'url': 'https://repo.example.org/plugin.sxdmanga',
              'sha256': sha256.convert(package).toString(),
              'size': package.length,
              'withdrawn': withdrawn.contains(item),
              ...catalogRequirements,
            },
        ],
      };
      envelope = utf8.encode(jsonEncode(await keys.seal(payload, content, [keys.offline])));
    }

    Future<void> open({int appBuild = 1, bool background = false}) async {
      workspace = await openMangaGatewayWorkspace(
        root,
        network: policy,
        appBuild: appBuild,
        background: background,
        vault: MemoryMangaRemoteVault(),
        sourceVault: vault,
        envelopeVerifier: DeviceMangaSignedVerifier(keys: keys.keys),
        client: MockClient((request) async {
          calls.add(request.url);
          if (request.url.host == 'a.cdn.example.com' && image != null) return image!(request);
          if (distribution != null) return distribution!(request);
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
      distribution = null;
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

    test('预览官方仓库不会写库，添加后详情显示实际签名者，不能就地改成第三方仓库', () async {
      final key = keys.offline.trusted;
      final signer = MangaRepoSigningKey(keyId: key.keyId, publicKey: key.publicKey);
      final preview = await workspace.inspectExtensionRepo(_repo, expectedFingerprint: signer.formattedFingerprint);
      expect(preview.official, isTrue);
      expect(preview.trustedRepoId, isNull);
      expect(preview.signingKey, signer);
      expect(preview.name, isNull);
      expect(preview.pluginCount, 1);
      expect(await workspace.extensionRepos(), isEmpty);
      await add();
      final repo = (await workspace.extensionRepos()).single;
      expect(repo.official, isTrue);
      expect(repo.signingKey, isNull);
      expect(repo.verifiedSigner, signer);
      expect((await workspace.inspectExtensionRepo(_repo)).trustedRepoId, repo.id);
      calls.clear();
      await expectLater(
        workspace.addExtensionRepo(_repo, consent: true, pinnedKey: signer),
        throwsA(isA<MangaRemoteException>().having((e) => e.code, 'code', MangaErrorCode.conflict)),
      );
      expect(calls, isEmpty);
      expect((await workspace.extensionRepos()).single.official, isTrue);
    });

    test('禁用扩展联网和未同意均零请求，签名不可跨域，过期拒绝，重开后仍防回退', () async {
      expect(SignedContent.mangaPlugin.domain, 'SXD1-mangaplugin\n');
      expect(await workspace.installedPlugins(), isEmpty);
      await expectLater(workspace.addExtensionRepo(_repo, consent: false), throwsA(isA<MangaRemoteException>()));
      policy.denied = NetworkService.mangaExtensions;
      await expectLater(add(), throwsA(isA<MangaRemoteException>()));
      expect(calls, isEmpty);
      policy.denied = null;
      await publish(1, '1.0.0', content: SignedContent.eduPlugin);
      await expectLater(add(), throwsA(isA<MangaRemoteException>()));
      await publish(1, '1.0.0', expired: true);
      await expectLater(workspace.inspectExtensionRepo(_repo), throwsA(MangaRepoErrors.expired));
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

    final conflict = throwsA(isA<MangaRemoteException>().having((e) => e.code, 'code', MangaErrorCode.conflict));
    MangaDatabase database() => MangaDatabase(p.join(root.path, 'manga.db'), baseDirectory: root.path);

    for (final proof in ['缺失目录', '未列出安装', '摘要不同', '版本不同']) {
      test('v12 原仓保留安装后同址换钥，$proof时不得认领或继承权限升级', () async {
        final id = await add();
        await workspace.installPlugin(id, _id);
        final instance = (await state()).manifest.sources.single.instanceId;
        await workspace.saveSourcePreferences(instance, {'token': 'fixture-old'});
        await workspace.removeExtensionRepo(id);
        await workspace.close();
        final db = database();
        await db.open();
        final signer = keys.stranger.trusted;
        final key = MangaRepoSigningKey(keyId: signer.keyId, publicKey: signer.publicKey);
        await db.savePluginRepo(MangaExtensionRepoSummary(id: id, url: _repo, signingKey: key, version: 2));
        await db.raw.update('manga_plugin_source', {'repo_identity_key': null});
        await db.raw.delete('manga_repo_watermark');
        await db.raw.delete('manga_plugin_watermark');
        await db.raw.setVersion(12);
        await db.close();

        Future<Uint8List> signed(int serial, String version, Uint8List bytes, {bool empty = false}) async =>
            utf8.encode(jsonEncode(await keys.seal({
              'format': 1, 'version': serial, 'publishedAt': '2026-01-01T00:00:00Z',
              'plugins': [
                if (!empty) {
                  'id': _id, 'version': version, 'size': bytes.length, 'sha256': sha256.convert(bytes).toString(),
                  'url': 'https://repo.example.org/plugin.sxdmanga',
                },
              ],
            }, SignedContent.mangaPlugin, [keys.stranger])));
        if (proof != '缺失目录') {
          await MangaPluginStore(root).writeCatalog(id, await signed(2,
              proof == '版本不同' ? '1.0.1' : '1.0.0', proof == '摘要不同' ? _zip('1.0.0', expand: true) : package,
              empty: proof == '未列出安装'));
        }
        await open();
        expect((await state()).repoId, isNull);
        expect((await (workspace as MangaExtensionUpdatePort).checkExtensionUpdates(automatic: true)).total, 0);
        package = _zip('2.0.0');
        envelope = await signed(3, '2.0.0', package);
        await workspace.refreshExtensionRepo(id);
        calls.clear();
        await expectLater(workspace.installPlugin(id, _id), conflict);
        expect(calls, isEmpty);
        expect((await state()).manifest.version.toString(), '1.0.0');
        expect(await vault.read(instance), {'token': 'fixture-old'});
        await workspace.close();
        await db.open();
        expect((await db.pluginSources()).single.repoIdentityKey, isNull);
        await db.close();
        await open();
        await workspace.uninstallPlugin(_id);
        await workspace.installPlugin(id, _id);
        expect((await state()).repoId, id);
        expect(await vault.read(instance), isEmpty);
      });
    }

    for (final slash in ['', '/']) {
      test('仓库尾斜杠双向重加仍拒异钥，同钥撤回并重绑原安装 ($slash)', () async {
        final first = Uri.parse('https://repo.example$slash');
        final second = first.replace(path: slash.isEmpty ? '/' : '');
        distribution = (request) async => http.Response.bytes(request.url.host == first.host ? envelope : package, 200);
        await workspace.addExtensionRepo(first, consent: true);
        final old = (await workspace.extensionRepos()).single.id;
        await workspace.installPlugin(old, _id);
        await workspace.removeExtensionRepo(old);
        final signer = keys.stranger.trusted;
        final key = MangaRepoSigningKey(keyId: signer.keyId, publicKey: signer.publicKey);
        envelope = utf8.encode(jsonEncode(await keys.seal({
          'format': 1, 'version': 2, 'publishedAt': '2026-01-01T00:00:00Z', 'plugins': <Object>[],
        }, SignedContent.mangaPlugin, [keys.stranger])));
        await expectLater(workspace.addExtensionRepo(second, consent: true, pinnedKey: key), conflict);
        expect((await state()).enabled, isTrue);
        await publish(2, '2.0.0', withdrawn: ['1.0.0']);
        await workspace.addExtensionRepo(second, consent: true);
        final current = (await workspace.extensionRepos()).single.id;
        expect(current, isNot(old));
        expect((await state()).repoId, current);
        expect((await state()).revoked, isTrue);
        expect((await state()).enabled, isFalse);
        await workspace.close();
        await open();
        expect((await (workspace as MangaExtensionUpdatePort).checkExtensionUpdates(automatic: true)).total, 1);
        expect((await state()).revoked, isTrue);
        await workspace.installPlugin(current, _id);
        expect((await state()).manifest.version.toString(), '2.0.0');
      });
    }

    test('v12 满额目录升级后可以开库、保留水位并安全移除仓库', () async {
      await workspace.close();
      final db = database();
      await db.open();
      final store = MangaPluginStore(root);
      final digest = sha256.convert(package).toString();
      final bytes = utf8.encode(jsonEncode(await keys.seal({
        'format': 1, 'version': 3, 'publishedAt': '2026-01-01T00:00:00Z',
        'plugins': [
          for (var i = 0; i < 200; i++) {
            'id': 'org.example.fixture$i', 'version': '2.0.0', 'size': package.length, 'sha256': digest,
            'url': 'https://repo.example.org/plugin.sxdmanga',
          },
        ],
      }, SignedContent.mangaPlugin, [keys.offline])));
      for (var i = 0; i < mangaRepositoryLimit; i++) {
        final url = Uri.https('repo.example.org', '/$i/catalog.json');
        final id = sha256.convert(utf8.encode(url.toString())).toString();
        await db.savePluginRepo(MangaExtensionRepoSummary(id: id, url: url, version: 3));
        await store.writeCatalog(id, bytes);
      }
      await db.raw.setVersion(12);
      await db.close();
      await open();
      final repos = await workspace.extensionRepos();
      expect(repos, hasLength(mangaRepositoryLimit));
      expect(repos.every((r) => r.plugins.length == 200), isTrue);
      await workspace.removeExtensionRepo(repos.last.id);
      await workspace.close();
      await db.open();
      expect(await db.pluginRepos(), hasLength(mangaRepositoryLimit - 1));
      expect((await db.raw.rawQuery('SELECT COUNT(*) AS n FROM manga_plugin_watermark')).single['n'],
          mangaRepositoryLimit * 200);
      expect((await db.raw.rawQuery('SELECT MIN(max_catalog_version) AS floor FROM manga_repo_watermark')).single['floor'], 3);
      await db.close();
      await open();
      distribution = (request) async => http.Response.bytes(envelope, 200);
      await expectLater(workspace.addExtensionRepo(repos.last.url, consent: true), conflict);
    });

    test('预览 v10 后拒绝 v8 和换信封的 v10，已有绑定刷新也复核预览版本', () async {
      await publish(10, '1.0.0');
      final original = envelope;
      final preview = await workspace.inspectExtensionRepo(_repo);
      expect(preview.version, 10);
      await publish(8, '1.0.0');
      await expectLater(add(), conflict);
      envelope = utf8.encode(' ${utf8.decode(original)}');
      await expectLater(workspace.addExtensionRepo(_repo, consent: true, preview: preview), conflict);
      expect(await workspace.extensionRepos(), isEmpty);

      envelope = original;
      final id = await add();
      await publish(12, '1.1.0');
      final trusted = await workspace.inspectExtensionRepo(_repo);
      expect(trusted.trustedRepoId, id);
      await publish(11, '1.1.0');
      await expectLater(workspace.addExtensionRepo(_repo, consent: true, preview: trusted), conflict);
      expect((await workspace.extensionRepos()).single.version, 10);
      await workspace.removeExtensionRepo(id);
      await expectLater(workspace.addExtensionRepo(_repo, consent: true, preview: trusted), conflict);
      expect(await workspace.extensionRepos(), isEmpty);
    });

    test('连续预览同一地址，旧确认不能借用新预览，撤销再恢复联网也必须重新确认', () async {
      await publish(10, '1.0.0');
      final old = await workspace.inspectExtensionRepo(_repo);
      await publish(8, '1.0.0');
      final latest = await workspace.inspectExtensionRepo(_repo);
      calls.clear();
      await expectLater(workspace.addExtensionRepo(_repo, consent: true, preview: old), conflict);
      policy.toggle(NetworkService.mangaExtensions);
      policy.toggle(null);
      await expectLater(
        workspace.addExtensionRepo(_repo, consent: true, preview: latest),
        throwsA(isA<MangaRemoteException>().having((e) => e.code, 'code', MangaErrorCode.cancelled)),
      );
      expect(calls, isEmpty);
      expect(await workspace.extensionRepos(), isEmpty);
      final current = await workspace.inspectExtensionRepo(_repo);
      await publish(11, '1.1.0');
      await workspace.addExtensionRepo(_repo, consent: true, preview: current);
      expect((await workspace.extensionRepos()).single.version, 11);
    });

    test('确认预览时镜像版本低但图标冒充包，必须先拒绝用途错误', () async {
      await workspace.close();
      final center = Uri.parse(kOfficialPluginHubMangaCatalogUrl);
      final pin = MangaRepoSigningKey(keyId: kOfficialPluginHubKeyId, publicKey: kOfficialPluginHubPublicKey);
      final digest = sha256.convert(package).toString();
      workspace = await openMangaGatewayWorkspace(
        root, network: policy, vault: MemoryMangaRemoteVault(), envelopeVerifier: _CenterVerifier(pin),
        client: MockClient((request) async {
          calls.add(request.url);
          return http.Response(jsonEncode({
            'format': 1, 'version': calls.length == 1 ? 10 : 9, 'publishedAt': '2020-01-01T00:00:00Z',
            'plugins': [
              if (calls.length > 1) {
                'id': _id, 'version': '1.0.0', 'size': package.length, 'sha256': digest,
                'url': '${kOfficialPluginHubCanonicalBase}icons/$digest.png',
              },
            ],
          }), 200);
        }),
      );
      final preview = await workspace.inspectExtensionRepo(center);
      await expectLater(workspace.addExtensionRepo(center, consent: true, pinnedKey: pin, preview: preview),
          throwsA(isA<MangaRemoteException>().having((e) => e.code, 'code', MangaErrorCode.corrupt)));
      expect(calls.map((u) => u.host), ['testingcf.jsdelivr.net', 'testingcf.jsdelivr.net']);
      expect(await workspace.extensionRepos(), isEmpty);
    });

    test('签名目录过期且低于水位才可换镜像，预览和刷新均不提交过期内容', () async {
      await workspace.close();
      final center = Uri.parse(kOfficialPluginHubMangaCatalogUrl);
      final pin = MangaRepoSigningKey(keyId: kOfficialPluginHubKeyId, publicKey: kOfficialPluginHubPublicKey);
      var firstVersion = 10, nextVersion = 10;
      var expired = false;
      workspace = await openMangaGatewayWorkspace(
        root, network: policy, vault: MemoryMangaRemoteVault(), envelopeVerifier: _CenterVerifier(pin),
        client: MockClient((request) async {
          calls.add(request.url);
          final first = request.url.host == 'testingcf.jsdelivr.net';
          return http.Response(jsonEncode({
            'format': 1, 'version': first ? firstVersion : nextVersion,
            'publishedAt': '2020-01-01T00:00:00Z',
            if (expired && first) 'expiresAt': '2020-01-02T00:00:00Z',
            'plugins': <Object>[],
          }), 200);
        }),
      );
      await workspace.addExtensionRepo(center, consent: true, pinnedKey: pin);
      final id = (await workspace.extensionRepos()).single.id;
      calls.clear();
      firstVersion = 9;
      nextVersion = 11;
      expired = true;
      expect((await workspace.inspectExtensionRepo(center)).version, 11);
      await workspace.refreshExtensionRepo(id);
      expect((await workspace.extensionRepos()).single.version, 11);
      expect(calls.map((u) => u.host), [
        for (var i = 0; i < 2; i++) ...['testingcf.jsdelivr.net', 'cdn.jsdelivr.net'],
      ]);
      calls.clear();
      firstVersion = 12;
      nextVersion = 13;
      await expectLater(workspace.inspectExtensionRepo(center), throwsA(MangaRepoErrors.expired));
      await expectLater(workspace.refreshExtensionRepo(id), throwsA(MangaRepoErrors.expired));
      expect(calls.map((u) => u.host), ['testingcf.jsdelivr.net', 'testingcf.jsdelivr.net']);
      expect((await workspace.extensionRepos()).single.version, 11);
    });

    test('丢失或损坏的缓存只接受同版同信封，卸载重加仍拒绝降包与同优先级换包', () async {
      await publish(3, '2.0.0+one');
      final valid = envelope;
      final id = await add();
      final store = MangaPluginStore(root);
      await store.writeCatalog(id, Uint8List(1));
      await workspace.refreshExtensionRepo(id);
      expect(await store.readCatalog(id), valid);
      await workspace.installPlugin(id, _id);
      await workspace.uninstallPlugin(_id);
      await store.removeCatalog(id);
      await publish(3, '3.0.0');
      await expectLater(workspace.refreshExtensionRepo(id), conflict);
      envelope = valid;
      await workspace.refreshExtensionRepo(id);
      await workspace.removeExtensionRepo(id);
      await workspace.close();
      await open();
      for (final version in ['1.9.0', '2.0.0+two']) {
        await publish(4, version);
        await expectLater(add(), conflict);
      }
      await publish(5, '2.0.1');
      expect(await add(), id);
    });

    test('手动回滚不降低水位，撤回忽略构建标记，撤回后不可重发原版', () async {
      final id = await add();
      await workspace.installPlugin(id, _id);
      await publish(2, '2.0.0');
      await workspace.refreshExtensionRepo(id);
      await workspace.installPlugin(id, _id);
      await workspace.rollbackPlugin(_id);
      await publish(3, '1.1.0');
      await expectLater(workspace.refreshExtensionRepo(id), conflict);
      await publish(3, '2.0.0', withdrawn: ['1.0.0+build']);
      await workspace.refreshExtensionRepo(id);
      expect((await state()).revoked, isTrue);
      await publish(4, '2.0.0', withdrawn: ['2.0.0+gone'], onlyWithdrawn: true);
      await workspace.refreshExtensionRepo(id);
      await publish(5, '2.0.0');
      await expectLater(workspace.refreshExtensionRepo(id), conflict);
    });

    test('同址异钥不能接管已有安装，卸载后两把钥各有独立水位', () async {
      await publish(4, '1.0.0');
      final id = await add();
      await workspace.installPlugin(id, _id);
      await workspace.removeExtensionRepo(id);
      final signer = keys.stranger.trusted;
      final key = MangaRepoSigningKey(keyId: signer.keyId, publicKey: signer.publicKey);
      envelope = utf8.encode(jsonEncode(await keys.seal({
        'format': 1, 'version': 1, 'publishedAt': '2026-01-01T00:00:00Z', 'plugins': <Object>[],
      }, SignedContent.mangaPlugin, [keys.stranger])));
      await expectLater(workspace.addExtensionRepo(_repo, consent: true, pinnedKey: key), conflict);
      expect((await state()).enabled, isTrue);
      await workspace.uninstallPlugin(_id);
      await workspace.addExtensionRepo(_repo, consent: true, pinnedKey: key);
      await workspace.removeExtensionRepo(id);
      await publish(3, '1.1.0');
      await expectLater(add(), conflict);
    });

    for (final cache in ['valid', 'corrupt', 'mismatched']) {
      test('旧库只给重验通过且版本匹配的信封补摘要，异常时保留版本下限 $cache', () async {
        final id = sha256.convert(utf8.encode(_repo.toString())).toString();
        await workspace.close();
        final db = database();
        await db.open();
        await db.savePluginRepo(MangaExtensionRepoSummary(id: id, url: _repo, version: 3));
        await db.raw.setVersion(12);
        await db.close();
        await publish(cache == 'mismatched' ? 4 : 3, '2.0.0');
        if (cache == 'corrupt') envelope[12] ^= 1;
        await MangaPluginStore(root).writeCatalog(id, envelope);
        await open();
        expect((await workspace.extensionRepos()).single.plugins, hasLength(cache == 'valid' ? 1 : 0));
        await workspace.close();
        await db.open();
        final row = (await db.raw.query('manga_repo_watermark')).single;
        expect(row['max_catalog_version'], 3);
        expect(row['envelope_sha256'], cache == 'valid' ? sha256.convert(envelope).toString() : isNull);
        await db.close();
        await open();
        await publish(2, '3.0.0');
        await expectLater(workspace.refreshExtensionRepo(id), conflict);
        await publish(5, '3.0.0');
        await workspace.refreshExtensionRepo(id);
      });
    }

    test('目录事务已提交而缓存与撤回未执行时，启动重放后才允许运行', () async {
      final id = await add();
      await workspace.installPlugin(id, _id);
      final instance = (await state()).manifest.sources.single.instanceId;
      await publish(2, '2.0.0', withdrawn: ['1.0.0']);
      await workspace.close();
      final db = database();
      await db.open();
      final signed = await DeviceMangaSignedVerifier(keys: keys.keys).inspect(jsonDecode(utf8.decode(envelope)));
      final catalog = MangaExtensionCatalog.decode(signed.payload);
      final repo = MangaExtensionRepoSummary(id: id, url: _repo, version: catalog.version);
      await db.acceptPluginCatalog(repo, SignedContent.mangaPlugin.domain, signed.signer, catalog, envelope, commit: true);
      expect(await db.pendingPluginCatalog(), isNotNull);
      expect((await db.pluginSources()).single.enabled, isTrue);
      await db.close();
      calls.clear();
      await open();
      await expectLater(workspace.browseSource(instance), restricted);
      expect((await state()).revoked, isTrue);
      await expectLater(workspace.setPluginEnabled(_id, true), restricted);
      expect(await MangaPluginStore(root).readCatalog(id), envelope);
      expect(calls, isEmpty);
      await workspace.close();
      await db.open();
      expect(await db.pendingPluginCatalog(), isNull);
      await db.close();
      await open();
      expect((await state()).enabled, isFalse);
    });

    test('撤回上版已清数据库摘要但磁盘槽尚存，开库重放只移除废槽', () async {
      final id = await add();
      await workspace.installPlugin(id, _id);
      await publish(2, '2.0.0');
      await workspace.refreshExtensionRepo(id);
      await workspace.installPlugin(id, _id);
      await publish(3, '2.0.0', withdrawn: ['1.0.0']);
      await workspace.close();
      final db = database();
      await db.open();
      final signed = await DeviceMangaSignedVerifier(keys: keys.keys).inspect(jsonDecode(utf8.decode(envelope)));
      final catalog = MangaExtensionCatalog.decode(signed.payload);
      final repo = MangaExtensionRepoSummary(id: id, url: _repo, version: catalog.version);
      await db.acceptPluginCatalog(repo, SignedContent.mangaPlugin.domain, signed.signer, catalog, envelope, commit: true);
      await db.raw.update('manga_plugin_source', {'previous_sha256': null}, where: 'plugin_id=?', whereArgs: [_id]);
      await db.close();
      final store = MangaPluginStore(root);
      expect(await store.read(_id, slot: 'previous'), isNotNull);
      await open();
      expect((await state()).manifest.version.toString(), '2.0.0');
      expect((await state()).enabled, isTrue);
      expect(await store.read(_id, slot: 'previous'), isNull);
    });

    test('可信仓库和插件记录满后拒绝新增，原水位不淘汰', () async {
      await workspace.close();
      final db = database();
      await db.open();
      final full = throwsA(isA<MangaRemoteException>().having((e) => e.code, 'code', MangaErrorCode.budgetExceeded));
      final signed = await DeviceMangaSignedVerifier(keys: keys.keys).inspect(jsonDecode(utf8.decode(envelope)));
      final catalog = MangaExtensionCatalog.decode(signed.payload);
      final repo = MangaExtensionRepoSummary(id: 'fixture', url: _repo, version: catalog.version);
      Future<bool> commit() => db.acceptPluginCatalog(repo, SignedContent.mangaPlugin.domain, signed.signer,
          catalog, envelope, commit: true);
      await db.raw.execute('''
        WITH RECURSIVE ids(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM ids WHERE i<512)
        INSERT INTO manga_repo_watermark SELECT i,'url','domain','key','public',7,NULL,'now' FROM ids''');
      await expectLater(commit(), full);
      expect(await db.raw.delete('manga_repo_watermark'), 512);
      await db.raw.execute('''
        WITH RECURSIVE ids(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM ids WHERE i<$mangaPluginWatermarkLimit)
        INSERT INTO manga_plugin_watermark SELECT 'id',i,'2.0.0','digest',0,NULL,'now' FROM ids''');
      await expectLater(commit(), full);
      expect((await db.raw.rawQuery('SELECT COUNT(*) AS n FROM manga_plugin_watermark')).single['n'], mangaPluginWatermarkLimit);
      expect(await db.pluginRepos(), isEmpty);
      expect(await db.pendingPluginCatalog(), isNull);
      await db.close();
      await open();
    });

    test('后台迁移仅依据包身份处理撤回，构建号未知时不隔离，队列启动前回收待下载暂存', () async {
      await publish(1, '1.0.0', overrides: {'minAppBuild': 1});
      final id = await add();
      await workspace.installPlugin(id, _id);
      final instance = (await state()).manifest.sources.single.instanceId;
      await workspace.close();
      final db = database();
      await db.open();
      final book = await db.syncPluginManga(instance, const MangaRemoteMangaItem(id: 'b', title: '合成书'),
          [const MangaRemoteChapterItem(id: 'c', name: '合成章')]);
      final chapter = (await db.chapters(book)).single.id;
      final staging = Directory(p.join(root.path, 'staging', '$chapter'));
      await staging.create(recursive: true);
      await db.saveDownloadTasks([
        MangaDownloadTask(chapterId: chapter, mangaId: book, instanceId: instance, title: '合成书',
          chapterName: '合成章', updatedAt: DateTime.utc(2026), status: MangaDownloadStatus.paused),
      ]);
      Future<void> simulateV12(int version) async {
        await db.raw.update('manga_plugin_repo', {'repo_identity_key': null, 'version': version});
        await db.raw.update('manga_plugin_source', {'repo_identity_key': null});
        await db.raw.delete('manga_repo_watermark');
        await db.raw.delete('manga_plugin_watermark');
        await db.raw.setVersion(12);
        await db.close();
        await open(appBuild: 0, background: true);
        await workspace.close();
        await db.open();
      }
      await simulateV12(1);
      expect((await db.pluginSources()).single.enabled, isTrue);
      expect((await db.pluginSources()).single.revoked, isFalse);
      expect((await db.pluginSources()).single.repoIdentityKey, isNotNull);
      // 旧安装只可由明确包含原版本与原包摘要的已验签目录认领。
      await publish(2, '1.0.0', withdrawn: ['1.0.0'], onlyWithdrawn: true, overrides: {'minAppBuild': 1});
      await MangaPluginStore(root).writeCatalog(id, envelope);
      await simulateV12(2);
      expect((await db.pluginSources()).single.revoked, isTrue);
      expect((await db.downloads()).single.status, MangaDownloadStatus.cancelled);
      expect(await staging.exists(), isFalse);
      await db.close();
      await open();
      expect((await state()).revoked, isTrue);
    });

    test('分级已收紧时先摘除全部绑定，首个图源取消失败仍清理其他图源', () async {
      final source = (_manifest('1.0.0')['sources']! as List).single as Map<String, Object?>;
      await publish(1, '1.0.0', overrides: {
        'sources': [source, {...source, 'stableId': 'second', 'name': '合成图源乙'}],
      });
      await workspace.installPlugin(await add(), _id);
      final ids = (await state()).manifest.sources.map((s) => s.instanceId).toList();
      await workspace.close();
      final db = database();
      await db.open();
      final tasks = <MangaDownloadTask>[];
      for (final id in ids) {
        final book = await db.syncPluginManga(id, const MangaRemoteMangaItem(id: 'b', title: '合成书'),
            [const MangaRemoteChapterItem(id: 'c', name: '合成章')]);
        tasks.add(MangaDownloadTask(chapterId: (await db.chapters(book)).single.id, mangaId: book, instanceId: id,
            title: '合成书', chapterName: '合成章', updatedAt: DateTime.utc(2026), status: MangaDownloadStatus.paused));
      }
      await db.saveDownloadTasks(tasks);
      await db.raw.execute('''CREATE TRIGGER reject_first_cancel BEFORE INSERT ON download_task
        WHEN NEW.chapter_id=${tasks.first.chapterId} AND NEW.status='cancelled'
        BEGIN SELECT RAISE(ABORT, 'synthetic error'); END''');
      await db.close();
      await open();
      for (final id in ids) {
        await workspace.browseSource(id);
      }
      await expectLater(workspace.saveUpdatePreferences(
        const MangaUpdatePreferences(maxContentRating: ContentRating.everyone),
      ), throwsA(isA<DatabaseException>()));
      expect((await workspace.updatePreferences()).maxContentRating, ContentRating.everyone);
      final statuses = {for (final t in await workspace.downloads()) t.instanceId: t.status};
      expect(statuses, {ids.first: MangaDownloadStatus.paused, ids.last: MangaDownloadStatus.cancelled});
      for (final id in ids) {
        await expectLater(workspace.browseSource(id), restricted);
      }
    });

    test('收紧分级写入失败保留下载任务，写入成功才取消', () async {
      await workspace.installPlugin(await add(), _id);
      final instance = (await state()).manifest.sources.single.instanceId;
      await workspace.close();
      final db = database();
      await db.open();
      final book = await db.syncPluginManga(instance, const MangaRemoteMangaItem(id: 'b', title: '合成书'),
          [const MangaRemoteChapterItem(id: 'c', name: '合成章')]);
      await db.saveDownloadTasks([
        MangaDownloadTask(chapterId: (await db.chapters(book)).single.id, mangaId: book, instanceId: instance,
            title: '合成书', chapterName: '合成章', updatedAt: DateTime.utc(2026), status: MangaDownloadStatus.paused),
      ]);
      await db.close();
      await open();
      const next = MangaUpdatePreferences(maxContentRating: ContentRating.everyone);
      final oversized = next.copyWith(excludedCategoryIds: {for (var i = 100000; i < 120000; i++) i});
      await expectLater(workspace.saveUpdatePreferences(oversized), throwsFormatException);
      expect((await workspace.updatePreferences()).maxContentRating, ContentRating.teen);
      expect((await workspace.downloads()).single.status, MangaDownloadStatus.paused);
      await workspace.saveUpdatePreferences(next);
      expect((await workspace.downloads()).single.status, MangaDownloadStatus.cancelled);
    });

    test('撤回下载中的扩展时，同队列下一图源仍能取图并发布', () async {
      const other = 'org.example.next';
      const cdn = 'https://a.cdn.example.com';
      await workspace.saveModuleSettings((await workspace.moduleSettings()).copyWith(downloadConcurrency: 1));
      late String repo;
      final chapters = <int>[];
      for (final (index, plugin) in [_id, other].indexed) {
        await publish(index + 1, '1.0.0', overrides: {
          'id': plugin,
          'network': [{'origin': cdn, 'methods': ['GET'], 'purpose': 'image', 'pathPrefix': '/p'}],
        }, script: """
defineMangaSource({
  chapters: () => ({type:'Done',value:[{key:'c',title:'合成章'}]}),
  pages: () => ({type:'Done',value:[{url:'$cdn/p/$index'}]})
})
""");
        repo = await add();
        await workspace.installPlugin(repo, plugin);
        final installed = (await workspace.installedPlugins()).singleWhere((p) => p.id == plugin);
        final instance = installed.manifest.sources.single.instanceId;
        final book = await workspace.syncSourceManga(instance, const MangaRemoteMangaItem(id: 'k', title: '合成书'));
        chapters.add((await workspace.chapters(book)).single.id);
      }
      final started = Completer<void>(), release = Completer<void>();
      final png = await File('test/fixtures/manga_native/page.png').readAsBytes();
      distribution = (request) async {
        if (request.url == _repo) return http.Response.bytes(envelope, 200);
        if (request.url.path == '/p/0') {
          if (!started.isCompleted) started.complete();
          await release.future;
        }
        return http.Response.bytes(png, 200);
      };
      final next = workspace.watchDownloads().firstWhere((rows) =>
          rows.any((task) => task.chapterId == chapters.last && !task.running));
      await workspace.enqueueDownloads(chapters);
      try {
        await started.future.timeout(const Duration(seconds: 5));
        await publish(3, '1.1.0', withdrawn: ['1.0.0']);
        await workspace.refreshExtensionRepo(repo).timeout(const Duration(seconds: 5));
        final done = await next.timeout(const Duration(seconds: 5));
        expect(done.singleWhere((task) => task.chapterId == chapters.last).status, MangaDownloadStatus.published);
      } finally {
        release.complete();
      }
    });

    test('写入撤回后会话清理中断，重放再次清理并阻止旧版启用', () async {
      await workspace.close();
      final storage = _SessionStorage();
      vault = MemoryMangaSourceVault(storage);
      await open();
      final id = await add();
      await workspace.installPlugin(id, _id);
      final instance = (await state()).manifest.sources.single.instanceId;
      await vault.saveSession(instance, MangaChallengeSession.sanitize(
        rawCookies: {'books.example.org': 'fixture=session'},
        allowedHosts: {'books.example.org'},
      )!);
      storage.blocked = storage.keys.single;
      await publish(2, '1.1.0', withdrawn: ['1.0.0']);
      await expectLater(workspace.refreshExtensionRepo(id), throwsA(same(storage.failure)));
      await workspace.close();
      final db = database();
      await db.open();
      expect(await db.pendingPluginCatalog(), isNotNull);
      expect((await db.pluginSources()).single.revoked, isTrue);
      await db.close();
      storage.blocked = null;
      await open();
      expect(await workspace.hasSourceSession(instance), isFalse);
      await expectLater(workspace.setPluginEnabled(_id, true), restricted);
    });

    test('插件中心错误正文断流仍保留拒绝、验证、限流和非瞬态状态，首镜像即停止', () async {
      await workspace.close();
      final hub = EndpointRouteHub();
      addTearDown(hub.dispose);
      final center = Uri.parse(kOfficialPluginHubMangaCatalogUrl);
      late int status;
      late Map<String, String> headers;
      late String prefix;
      Stream<List<int>> broken() async* {
        if (prefix.isNotEmpty) yield prefix.codeUnits;
        throw const SocketException('断流');
      }
      workspace = await openMangaGatewayWorkspace(
        root, network: policy, vault: MemoryMangaRemoteVault(), routeHub: hub,
        envelopeVerifier: DeviceMangaSignedVerifier(keys: keys.keys),
        client: MockClient.streaming((request, _) async {
          calls.add(request.url);
          return http.StreamedResponse(broken(), status, headers: headers, contentLength: prefix.isEmpty ? null : 8 << 20);
        }),
      );
      for (final (code, responseHeaders, body, failure) in [
        (401, const <String, String>{}, '', EndpointFailureClass.authRejected),
        (403, const <String, String>{}, '', EndpointFailureClass.authRejected),
        (503, {'cf-mitigated': 'challenge'}, '', EndpointFailureClass.challengeRequired),
        (503, const <String, String>{}, '<title>Just a moment</title>', EndpointFailureClass.challengeRequired),
        (501, const <String, String>{}, '', EndpointFailureClass.httpRejected),
        (429, {'retry-after': '30'}, '', EndpointFailureClass.rateLimited),
      ]) {
        calls.clear();
        status = code;
        headers = responseHeaders;
        prefix = body;
        await expectLater(workspace.inspectExtensionRepo(center),
            throwsA(isA<MangaRemoteException>().having((e) => e.statusCode, 'status', code)));
        expect(calls.single.host, 'testingcf.jsdelivr.net');
        final result = hub.mirrorSnapshot.candidates.first;
        expect((result.statusCode, result.failureClass), (code, failure));
        expect(result.retryAfter != null, code == 429);
      }
    });

    test('同批撤回先停全部租约和下载，首包会话清理失败仍撤回次包，重开重放', () async {
      await workspace.close();
      final storage = _SessionStorage();
      vault = MemoryMangaSourceVault(storage);
      await open();
      final repo = await add();
      await workspace.installPlugin(repo, _id);
      final first = (await state()).manifest.sources.single.instanceId;
      final firstPackage = package;
      const other = 'org.example.next';
      const cdn = 'https://a.cdn.example.com';
      await publish(2, '1.0.0', overrides: {
        'id': other,
        'network': [{'origin': cdn, 'methods': ['GET'], 'purpose': 'image', 'pathPrefix': '/p'}],
      }, script: """
defineMangaSource({
  chapters: () => ({type:'Done',value:[{key:'c',title:'合成章'}]}),
  pages: () => ({type:'Done',value:[{url:'$cdn/p/0'},{url:'$cdn/p/1'}]})
})
""");
      await workspace.refreshExtensionRepo(repo);
      await workspace.installPlugin(repo, other);
      final second = (await workspace.installedPlugins()).singleWhere((s) => s.id == other).manifest.sources.single.instanceId;
      final session = MangaChallengeSession.sanitize(
        rawCookies: {'books.example.org': 'fixture=session'},
        allowedHosts: {'books.example.org'},
      )!;
      await vault.saveSession(first, session);
      storage.blocked = storage.keys.single;
      await vault.saveSession(second, session);
      final sessionKeys = storage.keys.toList();
      final book = await workspace.syncSourceManga(second, const MangaRemoteMangaItem(id: 'k', title: '合成书'));
      final chapter = (await workspace.chapters(book)).single.id;
      final reader = await workspace.openChapter(chapter);
      final started = Completer<void>(), release = Completer<void>();
      final png = await File('test/fixtures/manga_native/page.png').readAsBytes();
      // 在线和下载各取第 0 页，下载还并行取第 1 页。响应全部卡住，直至撤回操作返回。
      final images = <String>[];
      distribution = (request) async {
        if (request.url == _repo) return http.Response.bytes(envelope, 200);
        images.add(request.url.path);
        if (images.length == 3) started.complete();
        await release.future;
        return http.Response.bytes(png, 200);
      };
      envelope = utf8.encode(jsonEncode(await keys.seal({
        'format': 1,
        'version': 3,
        'publishedAt': '2026-01-01T00:00:00Z',
        'plugins': [
          for (final (id, bytes) in [(_id, firstPackage), (other, package)])
            {
              'id': id, 'name': _name, 'version': '1.0.0', 'withdrawn': true,
              'url': 'https://repo.example.org/plugin.sxdmanga',
              'sha256': sha256.convert(bytes).toString(), 'size': bytes.length,
            },
        ],
      }, SignedContent.mangaPlugin, [keys.offline])));
      const limit = Duration(seconds: 5);
      final cancelled = throwsA(isA<MangaRemoteException>().having((e) => e.code, 'code', MangaErrorCode.cancelled));
      final reading = expectLater(workspace.openReaderPage(chapter, 0, mangaLocalRequest(MangaPurpose.read)), cancelled);
      try {
        await workspace.enqueueDownloads([chapter]);
        await started.future.timeout(limit);
        expect(images, unorderedEquals(['/p/0', '/p/0', '/p/1']));
        await expectLater(workspace.refreshExtensionRepo(repo).timeout(limit), throwsA(same(storage.failure)));
        expect(storage.attempts, sessionKeys);
        await reading.timeout(limit);
        expect((await workspace.downloads()).single.status, MangaDownloadStatus.cancelled);
        expect(await workspace.hasSourceSession(second), isFalse);
        // 即使持有撤回前打开的章节，下一页也不得再访问网络。
        await expectLater(workspace.openReaderPage(chapter, 1, mangaLocalRequest(MangaPurpose.read)).timeout(limit), cancelled);
        expect(images, hasLength(3));
      } finally {
        release.complete();
        await reader.onClose!();
      }
      await workspace.close();
      final db = database();
      await db.open();
      expect(await db.pendingPluginCatalog(), isNotNull);
      expect((await db.pluginSources()).map((s) => s.revoked), [true, true]);
      expect(await db.offlineChapter(chapter), isNull);
      await db.close();
      storage.blocked = null;
      calls.clear();
      await open();
      expect(await workspace.hasSourceSession(first), isFalse);
      await expectLater(workspace.browseSource(second), restricted);
      expect((await workspace.downloads()).single.status, MangaDownloadStatus.cancelled);
      expect(calls, isEmpty);
      await workspace.close();
      await db.open();
      expect(await db.pendingPluginCatalog(), isNull);
      expect(await db.offlineChapter(chapter), isNull);
      await db.close();
      await open();
    });

    test('插件中心预览、登记与安装共用固定身份，目录过旧和内容寻址 404 才换线', () async {
      await workspace.close();
      final center = Uri.parse(kOfficialPluginHubMangaCatalogUrl);
      final hub = EndpointRouteHub();
      addTearDown(hub.dispose);
      final pin = MangaRepoSigningKey(keyId: kOfficialPluginHubKeyId, publicKey: kOfficialPluginHubPublicKey);
      final digest = sha256.convert(package).toString();
      final png = await File('test/fixtures/manga_native/page.png').readAsBytes();
      final iconDigest = sha256.convert(png).toString();
      final catalog = {
        'format': 1, 'version': kOfficialPluginHubMangaFloor, 'publishedAt': '2026-01-01T00:00:00Z',
        'plugins': [{
          'id': _id, 'version': '1.0.0', 'size': package.length, 'sha256': digest,
          'url': '${kOfficialPluginHubCanonicalBase}plugins/$digest.sxdmanga',
          'iconUrl': '${kOfficialPluginHubCanonicalBase}icons/$iconDigest.png', 'iconSha256': iconDigest,
        }],
      };
      var tamper = false;
      workspace = await openMangaGatewayWorkspace(
        root, network: policy, vault: MemoryMangaRemoteVault(), routeHub: hub,
        envelopeVerifier: _CenterVerifier(pin),
        client: MockClient((request) async {
          final uri = request.url;
          calls.add(uri);
          final first = uri.host == 'testingcf.jsdelivr.net';
          if (uri.path.endsWith('catalog.json')) {
            return http.Response(jsonEncode({
              ...catalog,
              if (first) 'version': kOfficialPluginHubMangaFloor - 1,
            }), 200);
          }
          if (tamper) return http.Response('bad', 200);
          if (first) {
            return http.Response('<html>${'x' * mangaPluginByteLimit}</html>', 404,
                headers: {'content-type': 'text/html'});
          }
          return http.Response.bytes(uri.path.endsWith('.png') ? png : package, 200);
        }),
      );
      expect((await workspace.inspectExtensionRepo(center)).version, kOfficialPluginHubMangaFloor);
      await workspace.addExtensionRepo(center, pinnedKey: pin, consent: true);
      final repo = (await workspace.extensionRepos()).single;
      expect(repo.url, center);
      expect(repo.id, sha256.convert(utf8.encode(center.toString())).toString());
      expect(await workspace.resolvePluginIcon(repo.id, repo.plugins.single), isNotNull);
      await workspace.installPlugin(repo.id, _id);
      expect(calls.map((url) => url.host), [
        for (var i = 0; i < 4; i++) ...['testingcf.jsdelivr.net', 'cdn.jsdelivr.net'],
      ]);
      expect(calls.every((url) => url.path.contains('/dist/')), isTrue);
      final before = hub.catalogStatus(center);
      calls.clear();
      final probe = workspace as PluginCatalogProbe;
      await probe.probeCatalog(repo.id, EndpointHubMirrorId.pages, Future<void>.value());
      expect(calls, isEmpty);
      await probe.probeCatalog(repo.id, EndpointHubMirrorId.testingCf, Completer<void>().future);
      expect(calls.single.host, 'testingcf.jsdelivr.net');
      expect(hub.mirrorSnapshot.candidates.first.status, EndpointHealthStatus.rollbackRejected);
      expect(hub.catalogStatus(center), before);
      expect((await workspace.extensionRepos()).single.version, kOfficialPluginHubMangaFloor);
      await workspace.uninstallPlugin(_id);
      calls.clear();
      tamper = true;
      await expectLater(workspace.installPlugin(repo.id, _id), throwsA(isA<MangaRemoteException>()));
      expect(calls, hasLength(1));
      expect(hub.mirrorSnapshot.lastFailureClass, EndpointFailureClass.signatureOrHashInvalid);
    });

    test('安装包传输中移除仓库，迟到的包不得登记或启用', () async {
      final id = await add();
      final started = Completer<void>(), resume = Completer<void>();
      distribution = (_) async {
        started.complete();
        await resume.future;
        return http.Response.bytes(package, 200);
      };
      final installing = expectLater(workspace.installPlugin(id, _id), throwsA(isA<MangaRemoteException>()));
      await started.future;
      final removing = workspace.removeExtensionRepo(id);
      resume.complete();
      await Future.wait([installing, removing]);
      expect(await workspace.installedPlugins(), isEmpty);
      expect(await workspace.extensionRepos(), isEmpty);
    });

    test('第三方漫画仓库同版本有效签名换摘要，保留冲突码、旧目录和固定公钥', () async {
      final signer = keys.stranger.trusted;
      final pin = MangaRepoSigningKey(keyId: signer.keyId, publicKey: signer.publicKey);
      Future<Uint8List> signed(String name, int serial) async => utf8.encode(jsonEncode(await keys.seal({
        'format': 1, 'version': serial, 'name': name, 'publishedAt': '2026-01-01T00:00:00Z', 'plugins': <Object>[],
      }, SignedContent.mangaPlugin, [keys.stranger])));
      envelope = await signed('合成甲', 2);
      await workspace.addExtensionRepo(_repo, consent: true, pinnedKey: pin);
      final repo = (await workspace.extensionRepos()).single;
      calls.clear();
      envelope = await signed('合成乙', 2);
      await expectLater(workspace.refreshExtensionRepo(repo.id), throwsA(
          isA<MangaPluginDigestMismatch>().having((e) => e.code, 'code', MangaErrorCode.conflict)));
      expect(calls, [_repo]);
      final saved = (await workspace.extensionRepos()).single;
      expect((saved.name, saved.verifiedSigner), ('合成甲', pin));
      envelope = await signed('合成乙', 1);
      await expectLater(workspace.refreshExtensionRepo(repo.id), throwsA(allOf(
          isA<MangaRemoteException>().having((e) => e.code, 'code', MangaErrorCode.conflict),
          isNot(isA<MangaPluginDigestMismatch>()))));
    });

    test('第三方预览只复用同一地址和公钥的既有信任', () async {
      final signer = keys.stranger.trusted;
      final sealed = await keys.seal({
        'format': 1, 'version': 1, 'publishedAt': '2026-01-01T00:00:00Z', 'plugins': <Object>[],
      }, SignedContent.mangaPlugin, [keys.stranger]);
      envelope = utf8.encode(jsonEncode({
        ...sealed,
        'signers': [{'keyId': signer.keyId, 'publicKey': signer.publicKey}],
      }));
      distribution = (_) async => http.Response.bytes(envelope, 200);
      final first = await workspace.inspectExtensionRepo(_repo);
      expect(first.official, isFalse);
      expect(first.trustedRepoId, isNull);
      await workspace.addExtensionRepo(_repo, consent: true, pinnedKey: first.signingKey);
      final repo = (await workspace.extensionRepos()).single;
      expect((await workspace.inspectExtensionRepo(_repo)).trustedRepoId, repo.id);
      expect((await workspace.inspectExtensionRepo(_repo.resolve('other.json'))).trustedRepoId, isNull);
      await publish(2, '1.1.0');
      expect((await workspace.inspectExtensionRepo(_repo)).trustedRepoId, isNull);
      await expectLater(workspace.refreshExtensionRepo(repo.id), throwsA(MangaRepoErrors.invalidCatalog));
    });

    test('目录和包允许公网 CDN 签名跳转，首次启用，更新保留停用状态', () async {
      distribution = (request) async {
        expect(request.headers.containsKey('cookie'), isFalse);
        expect(request.headers.containsKey('authorization'), isFalse);
        final uri = request.url;
        if (uri.host == _repo.host) {
          return http.Response('', 302, headers: {'location': 'https://cdn.example.org${uri.path}?part=1'});
        }
        expect(uri.host, 'cdn.example.org');
        expect(uri.query, 'part=1');
        return http.Response.bytes(uri.path == _repo.path ? envelope : package, 200);
      };
      final repo = await add();
      await workspace.installPlugin(repo, _id);
      expect(calls, hasLength(4));
      expect((await state()).enabled, isTrue);
      await workspace.setPluginEnabled(_id, false);
      await publish(2, '1.0.1');
      await workspace.refreshExtensionRepo(repo);
      await workspace.installPlugin(repo, _id);
      expect((await state()).manifest.version.toString(), '1.0.1');
      expect((await state()).enabled, isFalse);
    });

    test('目录跳转拒绝私网、非 HTTPS、认证字段及循环', () async {
      for (final target in ['https://192.168.1.99', 'http://cdn.example.org', 'https://x@y.example.org']) {
        distribution = (_) async => http.Response('', 307, headers: {'location': target});
        calls.clear();
        await expectLater(add(), restricted);
        expect(calls, [_repo]);
      }
      distribution = (_) async => http.Response('', 302, headers: {'location': '/loop'});
      calls.clear();
      await expectLater(add(), restricted);
      expect(calls.length, inInclusiveRange(2, 5));
    });

    test('启动只检查已安装扩展所属仓库，手动可检查全部，单仓失败仍更新其余目录', () async {
      final updates = workspace as MangaExtensionUpdatePort;
      final repo = await add();
      final other = Uri.https('second.example.org', '/catalog');
      distribution = (_) async => http.Response.bytes(envelope, 200);
      await workspace.addExtensionRepo(other, consent: true);
      distribution = null;
      await workspace.installPlugin(repo, _id);
      calls.clear();
      policy.denied = NetworkService.mangaAuto;
      expect(await updates.checkExtensionUpdates(automatic: true), (total: 0, failed: 0, changed: false));
      expect(calls, isEmpty);
      policy.denied = null;
      expect(await updates.checkExtensionUpdates(automatic: true), (total: 1, failed: 0, changed: false));
      expect(calls, [_repo]);
      await publish(2, '1.1.0', withdrawn: ['1.0.0']);
      calls.clear();
      distribution = (request) async =>
          request.url == other ? http.Response('', 404) : http.Response.bytes(envelope, 200);
      expect(await updates.checkExtensionUpdates(), (total: 2, failed: 1, changed: true));
      expect(calls, unorderedEquals([_repo, other]));
      expect((await workspace.extensionRepos()).map((repo) => repo.version), [2, 1]);
      expect((await state()).revoked, isTrue);
      expect((await state()).manifest.version.toString(), '1.0.0');
    });

    test('检查目录排队时移除仓库，空出并发名额后不再联系该仓库', () async {
      distribution = (_) async => http.Response.bytes(envelope, 200);
      for (var i = 0; i < 5; i++) {
        await workspace.addExtensionRepo(Uri.https('repo$i.example.org', '/catalog'), consent: true);
      }
      final queued = (await workspace.extensionRepos()).last;
      calls.clear();
      final busy = Completer<void>(), finish = Completer<void>();
      distribution = (_) async {
        if (calls.length == 4 && !busy.isCompleted) busy.complete();
        await finish.future;
        return http.Response.bytes(envelope, 200);
      };
      final pending = (workspace as MangaExtensionUpdatePort).checkExtensionUpdates();
      try {
        await busy.future.timeout(const Duration(seconds: 3));
        await workspace.removeExtensionRepo(queued.id).timeout(const Duration(seconds: 2));
      } finally {
        finish.complete();
      }
      expect(await pending, (total: 5, failed: 1, changed: false));
      expect(calls, hasLength(4));
      expect(calls, isNot(contains(queued.url)));
    });

    test('检查目录期间可移除仓库，迟到的更新不得恢复信任', () async {
      final repo = await add();
      await publish(2, '1.1.0');
      final started = Completer<void>(), finish = Completer<void>();
      distribution = (_) async {
        started.complete();
        await finish.future;
        return http.Response.bytes(envelope, 200);
      };
      final check = (workspace as MangaExtensionUpdatePort).checkExtensionUpdates();
      await started.future;
      try {
        await workspace.removeExtensionRepo(repo).timeout(const Duration(seconds: 2));
      } finally {
        finish.complete();
      }
      expect(await check, (total: 1, failed: 1, changed: false));
      expect(await workspace.extensionRepos(), isEmpty);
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
  chapters: () => done([{key:'c', title:'第一话', scanlator:' 单行本 '}]),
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
      expect(record.scanlators, {'单行本'});
      expect((await workspace.chapters(id)).single.data.scanlator, '单行本');
      await workspace.setExcludedScanlators(id, {'单行本'});
      expect(await workspace.chapters(id), isEmpty);
      await workspace.setExcludedScanlators(id, {});
      expect(record.coverPath, isNot(cached));
      await workspace.clearCoverCache();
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

    for (final resolve in [false, true]) {
      test('${resolve ? 'resolveImage' : 'pages'} 的 AES-CBC 页与明文页在线可读，离线 CBZ 不依赖扩展', () async {
        // OpenSSL enc -aes-256-cbc 加密合成的 page.png。UTF-8「合成测试」补零至 32 字节，前缀 IV 为 00 至 0f。
        final encrypted = base64Decode(
          'AAECAwQFBgcICQoLDA0ODxaJlIKUCrk0B6tHBqBJIBcQ4n8rgbJklTfnlLsOo8eG'
          'OaLJ5QBuC3smJbNDInl3d4v2JVkENmodBRIcmUo2l6l7g2FvyWdxtKH4ySOv5Lf/'
          'l0Yive51pcAk9aOrH0kTqNswXnqVAKQHE7BL/ezXTQMqRLMyN9NzvJNWzRWbJAn4',
        );
        final png = await File('test/fixtures/manga_native/page.png').readAsBytes();
        const cdn = 'https://a.cdn.example.com';
        const resolver = '''
  resolveImage: input => done(input.uri.endsWith('/1')
    ? {url:input.uri, decrypt:{algorithm:'aes-cbc', ivPrefixBytes:16,
       keyBase64:'5ZCI5oiQ5rWL6K+VAAAAAAAAAAAAAAAAAAAAAAAAAAA='}}
    : input.uri)
''';
        await publish(2, '1.1.0', script: '''
const done = value => ({type:'Done', value})
const decrypt = {algorithm:'aes-cbc', ivPrefixBytes:16, key:'合成测试'}
defineMangaSource({
  chapters: () => done([{key:'c', title:'第一话'}]),
  pages: () => done([
    {url:'$cdn/p/1', decrypt:${resolve ? "{...decrypt, key:'待解析'}" : 'decrypt'}},
    {url:'$cdn/p/2', decrypt},
    {url:'$cdn/p/3', decrypt}
  ]),
  ${resolve ? resolver : ''}
})
''', overrides: {
          'pacing': {'requests': 30, 'windowMs': 10000},
          'network': [
            {'origin': cdn, 'methods': ['GET'], 'purpose': 'image', 'pathPrefix': '/p'},
          ],
          'sources': [
            {'stableId': 'main', 'name': _name, 'language': 'zh', 'rating': 'teen',
              'capabilities': ['chapters', 'pages', if (resolve) 'resolveImage']},
          ],
        });
        final requests = <String>[];
        image = (request) {
          requests.add(request.url.path);
          return http.Response.bytes(request.url.path == '/p/3' ? png : encrypted, 200);
        };
        await workspace.installPlugin(await add(), _id);
        await workspace.setPluginEnabled(_id, true);
        final source = (await state()).manifest.sources.single.instanceId;
        final id = await workspace.syncSourceManga(source, const MangaRemoteMangaItem(id: 'k', title: '合成示例'));
        final chapter = (await workspace.chapters(id)).single.id;
        Future<void> read() async {
          final session = await workspace.openChapter(chapter);
          try {
            expect(session.pages, hasLength(3));
            for (var index = 0; index < 3; index++) {
              final request = mangaLocalRequest(MangaPurpose.read);
              final page = await workspace.openReaderPage(chapter, index, request);
              try {
                const corner = MangaReaderTileSpec(source: (x: 31, y: 0, width: 1, height: 1));
                expect((await page.decodeTile(corner, request)).pixels, [10, 200, 80, 255]);
              } finally {
                await page.close();
              }
            }
          } finally {
            await session.onClose!();
          }
        }

        await read();
        const paths = ['/p/1', '/p/2', '/p/3'];
        expect(requests, paths);
        final cached = await Directory.fromUri(root.uri.resolve('cache/pages/')).list().toList();
        expect(cached, hasLength(3));
        for (final file in cached) {
          expect(await File(file.path).readAsBytes(), png);
        }
        await read();
        expect(requests, paths, reason: '再次打开复用已经验图的明文缓存');
        final published = workspace.watchDownloads().firstWhere(
          (tasks) => tasks.any((task) => task.chapterId == chapter && !task.running),
        );
        await workspace.enqueueDownloads([chapter]);
        expect((await published.timeout(const Duration(seconds: 10))).single.status, MangaDownloadStatus.published);
        expect(requests.skip(paths.length), unorderedEquals(paths));
        final beforeOffline = [...requests];
        final offline = Directory.fromUri(root.uri.resolve('offline/'));
        final cbz = await offline.list().single;
        expect(cbz.path, endsWith('.cbz'));
        final archive = ZipDecoder().decodeBytes(await File(cbz.path).readAsBytes(), verify: true);
        final metadata = archive.files.where((entry) => !entry.name.endsWith('.png')).single;
        expect(metadata.name, 'ComicInfo.xml');
        expect(utf8.decode(metadata.content), isNot(contains('合成测试')));
        final images = archive.files.where((entry) => entry.name.endsWith('.png'));
        expect(images, hasLength(3));
        for (final entry in images) {
          expect(entry.content, png);
        }
        await workspace.uninstallPlugin(_id);
        await workspace.clearPageCache();
        await read();
        expect(requests, beforeOffline);
      });
    }

    test('AES-CBC 加密封面与明文封面浏览、缓存与入架均不保存密钥，跳过 resolveImage', () async {
      final encrypted = base64Decode(
        'AAECAwQFBgcICQoLDA0ODxaJlIKUCrk0B6tHBqBJIBcQ4n8rgbJklTfnlLsOo8eG'
        'OaLJ5QBuC3smJbNDInl3d4v2JVkENmodBRIcmUo2l6l7g2FvyWdxtKH4ySOv5Lf/'
        'l0Yive51pcAk9aOrH0kTqNswXnqVAKQHE7BL/ezXTQMqRLMyN9NzvJNWzRWbJAn4',
      );
      final png = await File('test/fixtures/manga_native/page.png').readAsBytes();
      const cdn = 'https://a.cdn.example.com';
      await publish(2, '1.1.0', script: '''
const done = value => ({type:'Done', value})
const decrypt = {algorithm:'aes-cbc', ivPrefixBytes:16, key:'合成测试'}
defineMangaSource({
  popular: () => done({items:[
    {key:'k1', title:'加密封面', cover:{url:'$cdn/c/enc', decrypt}},
    {key:'k2', title:'明文透传', cover:{url:'$cdn/c/plain', decrypt}},
    {key:'k3', title:'错误密钥', cover:{url:'$cdn/c/enc', decrypt:{...decrypt, key:'错误密钥'}}}
  ]}),
  details: input => done({key:input.mangaKey, title:'加密封面', cover:{url:'$cdn/c/enc', decrypt}}),
  chapters: () => done([{key:'c', title:'第一话'}]),
  resolveImage: () => ({type:'Fail', code:'corrupt'})
})
''', overrides: {
        'pacing': {'requests': 30, 'windowMs': 10000},
        'network': [
          {'origin': cdn, 'methods': ['GET'], 'purpose': 'image', 'pathPrefix': '/c'},
        ],
        'sources': [
          {'stableId': 'main', 'name': _name, 'language': 'zh', 'rating': 'teen',
            'capabilities': ['popular', 'details', 'chapters', 'resolveImage']},
        ],
      });
      final requests = <String>[];
      image = (request) {
        requests.add(request.url.path);
        return http.Response.bytes(request.url.path == '/c/plain' ? png : encrypted, 200);
      };
      await workspace.installPlugin(await add(), _id);
      await workspace.setPluginEnabled(_id, true);
      final source = (await state()).manifest.sources.single.instanceId;
      final items = (await workspace.browseSource(source)).items;
      expect(items, hasLength(3));
      final encCover = await workspace.resolveRemoteCover(source, items[0].cover!);
      final plainCover = await workspace.resolveRemoteCover(source, items[1].cover!);
      final wrongCover = await workspace.resolveRemoteCover(source, items[2].cover!);
      expect(encCover, isNotNull);
      expect(plainCover, isNotNull);
      expect(wrongCover, isNull);
      expect(requests, ['/c/enc', '/c/plain', '/c/enc']);
      // 再次解析同一加密封面命中磁盘明文缓存，不重复联网。
      expect(await workspace.resolveRemoteCover(source, items[0].cover!), encCover);
      expect(requests, ['/c/enc', '/c/plain', '/c/enc']);
      for (final filePath in [encCover!, plainCover!]) {
        final bytes = await File(filePath).readAsBytes();
        expect(bytes.take(8), [0x89, 0x50, 0x4e, 0x47, 13, 10, 26, 10]);
        expect(filePath, isNot(contains('合成测试')));
      }
      final id = await workspace.syncSourceManga(source, items[0]);
      final record = (await workspace.manga(id))!;
      expect(record.coverPath, isNotNull);
      expect(record.coverPath, isNot(encCover));
      await workspace.clearCoverCache();
      expect(await File(encCover).exists(), isFalse);
      expect(await File(record.coverPath!).exists(), isTrue);
      expect(requests, ['/c/enc', '/c/plain', '/c/enc']);
    });

    test('构建不足时目录保留扩展但禁止下载，升级到最低构建后重新判断缓存目录', () async {
      await publish(1, '1.0.0', catalogRequirements: {'minAppBuild': 2});
      final id = await add();
      final before = (await workspace.extensionRepos()).single;
      expect(before.isCompatible(before.plugins.single), isFalse);
      calls.clear();
      await expectLater(workspace.installPlugin(id, _id), restricted);
      expect(calls, isEmpty);

      await workspace.close();
      await open(appBuild: 2);
      final after = (await workspace.extensionRepos()).single;
      expect(after.isCompatible(after.plugins.single), isTrue);
      final unknownBuild = MangaExtensionRepoSummary(id: id, url: _repo, plugins: after.plugins);
      expect(unknownBuild.isCompatible(unknownBuild.plugins.single), isFalse);
      expect(calls, isEmpty);
      await workspace.installPlugin(id, _id);
      expect((await state()).manifest.version.toString(), '1.0.0');
    });

    test('同一待审包的目录改为不支持的 API 时禁止下载和批准，保留当前版本', () async {
      final id = await add();
      await workspace.installPlugin(id, _id);
      await publish(2, '1.1.0', expand: true);
      await workspace.refreshExtensionRepo(id);
      await workspace.installPlugin(id, _id);
      expect((await state()).pendingUpgrade?.version.toString(), '1.1.0');

      await publish(3, '1.1.0', expand: true, catalogRequirements: {'apiVersion': 2});
      await workspace.refreshExtensionRepo(id);
      final repo = (await workspace.extensionRepos()).single;
      expect(repo.isCompatible(repo.plugins.single), isFalse);
      calls.clear();
      await expectLater(workspace.installPlugin(id, _id), restricted);
      await expectLater(workspace.approvePluginUpgrade(_id), restricted);
      expect(calls, isEmpty);
      expect((await state()).manifest.version.toString(), '1.0.0');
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
      expect(await workspace.installedPlugins(), isEmpty);
    });

    test('停用落库后首个会话删除失败，仍清理同包其他图源并传回原错误', () async {
      await workspace.close();
      final storage = _SessionStorage();
      vault = MemoryMangaSourceVault(storage);
      await open();
      final source = (_manifest('1.0.0')['sources'] as List<Object?>).single as Map<String, Object?>;
      await publish(1, '1.0.0', overrides: {
        'sources': [
          source,
          {...source, 'stableId': 'second', 'name': '合成图源乙'},
        ],
      });
      await workspace.installPlugin(await add(), _id);
      await workspace.setPluginEnabled(_id, true);
      final sources = (await state()).manifest.sources;
      final session = MangaChallengeSession.sanitize(
        rawCookies: {'books.example.org': 'fixture=session'},
        allowedHosts: {'books.example.org'},
      )!;
      await workspace.saveSourceSession(sources.first.instanceId, session);
      storage.blocked = storage.keys.single;
      await workspace.saveSourceSession(sources.last.instanceId, session);
      final sessionKeys = storage.keys.toList();

      await expectLater(workspace.setPluginEnabled(_id, false), throwsA(same(storage.failure)));
      expect((await state()).enabled, isFalse);
      expect(storage.attempts, sessionKeys);
      expect(await workspace.hasSourceSession(sources.first.instanceId), isTrue);
      expect(await workspace.hasSourceSession(sources.last.instanceId), isFalse);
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

    test('仅新增授权请求头也须重审，移除仓库后不能批准升级，已安装的版本仍可用', () async {
      final id = await add();
      await workspace.installPlugin(id, _id);
      await workspace.setPluginEnabled(_id, true);
      final schema = _manifest('1.1.0');
      final rule = (schema['network'] as List<Object?>).single as Map<String, Object?>;
      rule['allowedHeaders'] = ['authorization'];
      await publish(2, '1.1.0', overrides: schema);
      await workspace.refreshExtensionRepo(id);
      await workspace.installPlugin(id, _id);
      final pending = await state();
      expect(pending.pendingUpgrade, isNotNull);
      expect(pending.pendingExpandedScope!.entries.single, endsWith('请求头 authorization'));
      expect(pending.manifest.network.single.allowedHeaders, isEmpty);
      await workspace.removeExtensionRepo(id);
      await expectLater(workspace.approvePluginUpgrade(_id), throwsA(isA<MangaRemoteException>()));
      final kept = await state();
      expect(kept.pendingUpgrade, isNull);
      expect(kept.enabled, isTrue);
      expect(kept.manifest.version.toString(), '1.0.0');
      await workspace.uninstallPlugin(_id);
    });

    test('扩权待审期间仍运行旧版，敏感偏好不传 JS，确认、回滚、撤销和清空', () async {
      final id = await add();
      await workspace.installPlugin(id, _id);
      expect((await state()).enabled, isTrue);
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

    for (final enabled in [true, false]) {
      test('旧库升级清理已退役内置参考源（enabled=$enabled），零损坏隔离且保留书架书目与章节', () async {
        const retiredId = 'superxd.builtin.json_catalog';
        final sourceId = MihonSourceId.computeDefaultId('superxd.js.$retiredId.feed', 'all', 1);
        final instanceId = 'js_${sourceId.decimal}';
        await workspace.close();

        // 模拟旧版 v2.0.0-spring.2 遗留记录：DB 含 manga_plugin_source / 偏好 / 图源状态 / 书架书目，磁盘无合法 .sxdmanga。
        final db = MangaDatabase(p.join(root.path, 'manga.db'), baseDirectory: root.path);
        await db.open();
        final bookId = await db.raw.transaction((tx) async {
          await tx.insert('source', {
            'id': sourceId.decimal,
            'name': '公开漫画目录（JSON Feed 参考源）',
            'search_name': '公开漫画目录',
            'language': 'all',
          });
          await tx.insert('manga_plugin_source', {
            'instance_id': instanceId,
            'source_id': sourceId.decimal,
            'plugin_id': retiredId,
            'repo_id': '',
            'enabled': enabled ? 1 : 0,
            'revoked': 0,
            'sha256': '0' * 64,
          });
          await tx.insert('manga_plugin_pref', {
            'instance_id': instanceId,
            'prefs': jsonEncode({'basePath': 'owner/repo/main', 'language': 'zh'}),
          });
          await tx.insert('manga_source_state', {
            'instance_id': instanceId,
            'pinned': 1,
            'last_used': 1700000000000,
          });
          final id = await tx.insert('manga', {
            'source_id': sourceId.decimal,
            'remote_url': 'legacy-book',
            'title': '遗留书架漫画',
            'favorite': 1,
            'initialized': 1,
          });
          await tx.insert('chapter', {
            'manga_id': id,
            'remote_url': 'legacy-ch-1',
            'name': '第1话',
            'chapter_number': 1.0,
          });
          await MangaDatabase.recompute(tx, id);
          return id;
        });
        await db.close();

        await vault.save(instanceId, {'secret': 'legacy-token'});
        await vault.saveSession(
          instanceId,
          MangaChallengeSession.sanitize(
            rawCookies: {'raw.githubusercontent.com': 'sid=legacy'},
            allowedHosts: {'raw.githubusercontent.com'},
          )!,
        );
        await MangaPluginStore(root).write(retiredId, Uint8List.fromList([1, 2, 3]));

        await open();
        expect(await workspace.installedPlugins(), isEmpty);
        expect((await workspace.allSources()).single.kind, MangaRuntimeKind.local);
        final overview = await workspace.overview();
        expect(overview.pinnedSourceIds, isEmpty);
        expect(overview.recentSourceIds, isEmpty);
        expect(await vault.read(instanceId), isEmpty);
        expect(await vault.hasSession(instanceId), isFalse);
        expect(await MangaPluginStore(root).read(retiredId), isNull);

        // 书架书目与章节必须保留，原图源标记为「已移除图源」。
        final books = await workspace.library();
        expect(books.single.id, bookId);
        expect(books.single.title, '遗留书架漫画');
        final detail = (await workspace.manga(bookId))!;
        expect(detail.sourceName, '已移除图源');
        expect((await workspace.chapters(bookId)).single.name, '第1话');

        await workspace.close();
        final verifyDb = MangaDatabase(p.join(root.path, 'manga.db'), baseDirectory: root.path);
        await verifyDb.open();
        try {
          expect(await verifyDb.raw.query('manga_plugin_source', where: 'plugin_id=?', whereArgs: [retiredId]), isEmpty);
          expect(await verifyDb.raw.query('manga_plugin_pref', where: 'instance_id=?', whereArgs: [instanceId]), isEmpty);
          expect(await verifyDb.raw.query('manga_source_state', where: 'instance_id=?', whereArgs: [instanceId]), isEmpty);
        } finally {
          await verifyDb.close();
        }

        // 幂等性：再次打开与读取仍为空且不报错。
        await open();
        expect(await workspace.installedPlugins(), isEmpty);
      });
    }

    test('仅遗留旧内置参考源偏好行（无插件源行）也能幂等清理，并保留 superxd.builtin. 保留前缀防线', () async {
      const retiredId = 'superxd.builtin.json_catalog';
      final sourceId = MihonSourceId.computeDefaultId('superxd.js.$retiredId.feed', 'all', 1);
      final instanceId = 'js_${sourceId.decimal}';
      await workspace.close();

      final db = MangaDatabase(p.join(root.path, 'manga.db'), baseDirectory: root.path);
      await db.open();
      await db.raw.insert('manga_plugin_pref', {
        'instance_id': instanceId,
        'prefs': jsonEncode({'basePath': 'owner/repo/main'}),
      });
      await db.close();
      await vault.save(instanceId, {'secret': 'orphan'});

      await open();
      expect(await workspace.installedPlugins(), isEmpty);
      expect(await vault.read(instanceId), isEmpty);

      // 纵深防御：installPlugin 与 MangaExtensionCatalog.decode 均拒绝 superxd.builtin.* 保留前缀。
      final repo = await add();
      calls.clear();
      await expectLater(workspace.installPlugin(repo, retiredId), restricted);
      await expectLater(workspace.installPlugin(repo, 'superxd.builtin.other'), restricted);
      expect(calls, isEmpty);
      expect(
        () => MangaExtensionCatalog.decode({
          'format': 1,
          'version': 1,
          'publishedAt': '2026-01-01T00:00:00Z',
          'plugins': [
            {
              'id': 'superxd.builtin.other',
              'version': '1.0.0',
              'url': 'https://repo.example.org/p.sxdmanga',
              'sha256': '0' * 64,
              'size': 10,
            },
          ],
        }),
        throwsFormatException,
      );
    });

    for (final fault in ['pref', 'session', 'package']) {
      test('R1-X2 退役内置源清理遇到 $fault 失败时不毒化网关：其他扩展与离线章节继续可用，故障恢复后自动续清且保留书架数据', () async {
        const retiredId = 'superxd.builtin.json_catalog';
        final retiredSourceId = MihonSourceId.computeDefaultId('superxd.js.$retiredId.feed', 'all', 1);
        final retiredInstanceId = 'js_${retiredSourceId.decimal}';

        // 1) 安装另一个正常签名扩展，并真实下载发布一话离线章节，验证故障期间其他扩展和离线阅读完全可用。
        const cdn = 'https://a.cdn.example.com';
        final png = await File('test/fixtures/manga_native/page.png').readAsBytes();
        await publish(2, '1.1.0', script: '''
const done = value => ({type:'Done', value})
defineMangaSource({
  popular: () => done({items:[{key:'normal-k', title:'正常扩展漫画'}]}),
  details: () => done({key:'normal-k', title:'正常扩展漫画'}),
  chapters: () => done([{key:'normal-c1', title:'正常第一话'}]),
  pages: () => done([{url:'$cdn/p/1'}]),
})
''', overrides: {
          'pacing': {'requests': 30, 'windowMs': 10000},
          'network': [
            {'origin': cdn, 'methods': ['GET'], 'purpose': 'image', 'pathPrefix': '/p'},
          ],
          'sources': [
            {'stableId': 'main', 'name': _name, 'language': 'zh', 'rating': 'teen',
              'capabilities': ['popular', 'details', 'chapters', 'pages']},
          ],
        });
        image = (_) => http.Response.bytes(png, 200, headers: {'content-type': 'image/png'});
        final repo = await add();
        await workspace.installPlugin(repo, _id);
        final normalSource = (await state()).manifest.sources.single.instanceId;
        final normalBookId = await workspace.syncSourceManga(
          normalSource,
          const MangaRemoteMangaItem(id: 'normal-k', title: '正常扩展漫画'),
        );
        final normalChapterId = (await workspace.chapters(normalBookId)).single.id;
        final publishedNormal = workspace.watchDownloads().firstWhere(
          (tasks) => tasks.any((task) => task.chapterId == normalChapterId && !task.running),
        );
        await workspace.enqueueDownloads([normalChapterId]);
        expect((await publishedNormal.timeout(const Duration(seconds: 10))).single.status, MangaDownloadStatus.published);
        await workspace.close();

        // 2) 注入旧版内置源遗留记录（含书架、章节、阅读进度、已发布离线章节记录与文件、偏好/会话及磁盘包文件）。
        final db = MangaDatabase(p.join(root.path, 'manga.db'), baseDirectory: root.path);
        await db.open();
        final (legacyBookId, legacyChapterId) = await db.raw.transaction((tx) async {
          await tx.insert('source', {
            'id': retiredSourceId.decimal,
            'name': '公开漫画目录（JSON Feed 参考源）',
            'search_name': '公开漫画目录',
            'language': 'all',
          });
          await tx.insert('manga_plugin_source', {
            'instance_id': retiredInstanceId,
            'source_id': retiredSourceId.decimal,
            'plugin_id': retiredId,
            'repo_id': '',
            'enabled': 1,
            'revoked': 0,
            'sha256': '0' * 64,
          });
          await tx.insert('manga_plugin_pref', {
            'instance_id': retiredInstanceId,
            'prefs': jsonEncode({'basePath': 'owner/repo/main'}),
          });
          await tx.insert('manga_source_state', {
            'instance_id': retiredInstanceId,
            'pinned': 1,
            'last_used': 1700000000000,
          });
          final bId = await tx.insert('manga', {
            'source_id': retiredSourceId.decimal,
            'remote_url': 'legacy-book-fault',
            'title': '遗留书架漫画',
            'favorite': 1,
            'initialized': 1,
          });
          final cId = await tx.insert('chapter', {
            'manga_id': bId,
            'remote_url': 'legacy-ch-fault',
            'name': '第1话',
            'chapter_number': 1.0,
            'last_page_read': 5,
          });
          await tx.insert('offline_chapter', {
            'chapter_id': cId,
            'manga_id': bId,
            'page_count': 1,
            'bytes': 22,
            'as_cbz': 1,
            'pinned': 0,
            'revision': 'legacy-rev-1',
            'published_at': DateTime.now().toUtc().toIso8601String(),
          });
          await MangaDatabase.recompute(tx, bId);
          return (bId, cId);
        });
        await db.close();

        final storage = _SessionStorage();
        vault = MemoryMangaSourceVault(storage);
        await vault.save(retiredInstanceId, {'secret': 'legacy-secret'});
        await vault.saveSession(
          retiredInstanceId,
          MangaChallengeSession.sanitize(
            rawCookies: {'raw.githubusercontent.com': 'sid=legacy'},
            allowedHosts: {'raw.githubusercontent.com'},
          )!,
        );
        final legacyCbz = File(p.join(root.path, 'offline', '$legacyChapterId.cbz'));
        await legacyCbz.parent.create(recursive: true);
        await legacyCbz.writeAsBytes(Uint8List.fromList([80, 75, 5, 6, ...List.filled(18, 0)]));
        await MangaPluginStore(root).write(retiredId, Uint8List.fromList([1, 2, 3]));

        final pluginsDir = Directory(p.join(root.path, 'plugins'));
        if (fault == 'pref') {
          storage.blocked = 'prefs.$retiredInstanceId';
        } else if (fault == 'session') {
          storage.blocked = 'session.$retiredInstanceId';
        } else {
          await Process.run('chmod', ['0500', pluginsDir.path]);
        }

        try {
          // 3) 故障存在时开库必须成功且零毒化：旧源不可见不可运行，其他扩展与真实离线章节继续正常使用！
          await open();
          expect((await workspace.installedPlugins()).map((item) => item.id), [_id]);
          expect((await workspace.allSources()).any((s) => s.instanceId == retiredInstanceId), isFalse);
          await expectLater(
            workspace.browseSource(retiredInstanceId),
            throwsA(isA<MangaRemoteException>().having((e) => e.code, 'code', MangaErrorCode.sourceMissing)),
          );

          // 其他扩展仍可浏览，其真实已下载离线章节仍可打开并解码页面。
          expect((await workspace.browseSource(normalSource)).items.single.title, '正常扩展漫画');
          final session = await workspace.openChapter(normalChapterId, requireDownload: true);
          try {
            final req = mangaLocalRequest(MangaPurpose.read);
            final page = await workspace.openReaderPage(normalChapterId, 0, req);
            try {
              const corner = MangaReaderTileSpec(source: (x: 0, y: 0, width: 1, height: 1));
              expect((await page.decodeTile(corner, req)).pixels, hasLength(4));
            } finally {
              await page.close();
            }
          } finally {
            await session.onClose!();
          }

          // 书架书目、章节、阅读进度及离线文件完全保留。
          expect((await workspace.manga(legacyBookId))?.title, '遗留书架漫画');
          expect((await workspace.chapters(legacyBookId)).single.data.lastPageRead, 5);
          expect(await legacyCbz.exists(), isTrue);

          // 4) 解除故障后重开：待办清理自动补完，再次打开保持幂等。
          await workspace.close();
          storage.blocked = null;
          if (fault == 'package') {
            await Process.run('chmod', ['0700', pluginsDir.path]);
          }
          await open();
          expect(await vault.read(retiredInstanceId), isEmpty);
          expect(await vault.hasSession(retiredInstanceId), isFalse);
          expect(await MangaPluginStore(root).read(retiredId), isNull);
          expect(await MangaPluginStore(root).readMarker('.retire_builtin_pending'), isNull);

          // 再次重开保持幂等且其他扩展与遗留书架不受影响。
          await workspace.close();
          await open();
          expect((await workspace.installedPlugins()).map((item) => item.id), [_id]);
          expect((await workspace.manga(legacyBookId))?.title, '遗留书架漫画');
          expect((await workspace.chapters(legacyBookId)).single.data.lastPageRead, 5);
          expect(await legacyCbz.exists(), isTrue);
        } finally {
          if (fault == 'package') {
            await Process.run('chmod', ['0700', pluginsDir.path]);
          }
        }
      });
    }

    test('R1-X9 后台维护首次开库（未启动队列）仍持久化取消旧内置源未完成任务并清理暂存，同时保留已发布离线章节', () async {
      const retiredId = 'superxd.builtin.json_catalog';
      final retiredSourceId = MihonSourceId.computeDefaultId('superxd.js.$retiredId.feed', 'all', 1);
      final retiredInstanceId = 'js_${retiredSourceId.decimal}';
      await workspace.close();

      final db = MangaDatabase(p.join(root.path, 'manga.db'), baseDirectory: root.path);
      await db.open();
      final (pausedChapterId, publishedChapterId) = await db.raw.transaction((tx) async {
        await tx.insert('source', {
          'id': retiredSourceId.decimal,
          'name': '公开漫画目录（JSON Feed 参考源）',
          'search_name': '公开漫画目录',
          'language': 'all',
        });
        await tx.insert('manga_plugin_source', {
          'instance_id': retiredInstanceId,
          'source_id': retiredSourceId.decimal,
          'plugin_id': retiredId,
          'repo_id': '',
          'enabled': 1,
          'revoked': 0,
          'sha256': '0' * 64,
        });
        final bookId = await tx.insert('manga', {
          'source_id': retiredSourceId.decimal,
          'remote_url': 'legacy-dl-book',
          'title': '遗留下载漫画',
          'favorite': 1,
          'initialized': 1,
        });
        final pausedCh = await tx.insert('chapter', {
          'manga_id': bookId,
          'remote_url': 'ch-paused',
          'name': '第1话',
          'chapter_number': 1.0,
        });
        final publishedCh = await tx.insert('chapter', {
          'manga_id': bookId,
          'remote_url': 'ch-published',
          'name': '第2话',
          'chapter_number': 2.0,
        });
        final nowIso = DateTime.now().toUtc().toIso8601String();
        await tx.insert('download_task', {
          'chapter_id': pausedCh,
          'instance_id': retiredInstanceId,
          'status': MangaDownloadStatus.paused.name,
          'position': 0,
          'completed_pages': 1,
          'total_pages': 10,
          'bytes': 4096,
          'updated_at': nowIso,
        });
        await tx.insert('download_task', {
          'chapter_id': publishedCh,
          'instance_id': retiredInstanceId,
          'status': MangaDownloadStatus.published.name,
          'position': 1,
          'completed_pages': 1,
          'total_pages': 1,
          'bytes': 22,
          'updated_at': nowIso,
        });
        await tx.insert('offline_chapter', {
          'chapter_id': publishedCh,
          'manga_id': bookId,
          'page_count': 1,
          'bytes': 22,
          'as_cbz': 1,
          'pinned': 0,
          'revision': 'rev-1',
          'published_at': nowIso,
        });
        await MangaDatabase.recompute(tx, bookId);
        return (pausedCh, publishedCh);
      });
      await db.close();

      final stagingDir = Directory(p.join(root.path, 'staging', '$pausedChapterId'));
      await stagingDir.create(recursive: true);
      await File(p.join(stagingDir.path, '0001.jpg.part')).writeAsBytes(List.filled(4096, 7));
      final publishedCbz = File(p.join(root.path, 'offline', '$publishedChapterId.cbz'));
      await publishedCbz.parent.create(recursive: true);
      await publishedCbz.writeAsBytes(Uint8List.fromList([80, 75, 5, 6, ...List.filled(18, 0)]));

      // 模拟后台维护模式开库（background: true，不调用 _queue.start()）。
      final bgWorkspace = await openMangaGatewayWorkspace(
        root,
        network: policy,
        vault: MemoryMangaRemoteVault(),
        sourceVault: vault,
        envelopeVerifier: DeviceMangaSignedVerifier(keys: keys.keys),
        background: true,
      );
      await bgWorkspace.close();

      // 未完成暂存目录已被删除，已发布 CBZ 完好保留。
      expect(await stagingDir.exists(), isFalse);
      expect(await publishedCbz.exists(), isTrue);

      // 前台正常开库后，暂停任务已为 cancelled、暂存配额为 0，已发布章节仍在离线索引中。
      await open();
      final tasks = await workspace.downloads();
      final pausedTask = tasks.singleWhere((t) => t.chapterId == pausedChapterId);
      final publishedTask = tasks.singleWhere((t) => t.chapterId == publishedChapterId);
      expect(pausedTask.status, MangaDownloadStatus.cancelled);
      expect(publishedTask.status, MangaDownloadStatus.published);
      expect((await workspace.downloadQuota()).stagingBytes, 0);
      expect(await publishedCbz.exists(), isTrue);
    });

    Future<({String id, String instance})> prepareUpgrade() async {
      final id = await add();
      await workspace.installPlugin(id, _id);
      await publish(2, '2.0.0');
      await workspace.refreshExtensionRepo(id);
      await workspace.installPlugin(id, _id);
      final instance = (await state()).manifest.sources.single.instanceId;
      await workspace.saveSourcePreferences(instance, {'token': 'fixture-secret', 'label': '旧标记'});
      final schema = _manifest('3.0.0');
      final source = (schema['sources'] as List<Object?>).single as Map<String, Object?>;
      source['preferences'] = <Object>[];
      await publish(3, '3.0.0', overrides: schema);
      await workspace.refreshExtensionRepo(id);
      return (id: id, instance: instance);
    }

    for (final phase in ['暂存', '注册事务']) {
      test('安装$phase期间移除仓库，旧版、回退槽和凭据均不变', () async {
        final (:id, :instance) = await prepareUpgrade();
        final store = MangaPluginStore(root);
        final previous = await store.read(_id, slot: 'previous');
        final current = await store.read(_id);
        final staging = File(p.join(root.path, 'plugins', '.registration'));
        final zone = Zone.current;
        Future<void>? removing;
        if (phase == '注册事务') {
          // 在进入事务之前的最后一次授权通过后排入微任务，事务收尾必须再检查一次。
          policy.onExtensions = () {
            if (!staging.existsSync()) return;
            policy.onExtensions = null;
            scheduleMicrotask(() {
              removing = workspace.removeExtensionRepo(id);
            });
          };
        }
        final installing = IOOverrides.runZoned(
          () => workspace.installPlugin(id, _id),
          createFile: (path) {
            if (phase == '暂存' && path == staging.path) removing ??= workspace.removeExtensionRepo(id);
            return zone.run(() => File(path));
          },
        );
        await expectLater(installing, throwsA(isA<MangaRemoteException>()
            .having((e) => e.code, 'code', MangaErrorCode.cancelled)));
        expect(removing, isNotNull);
        await removing;
        expect(await workspace.extensionRepos(), isEmpty);
        expect(await store.read(_id), current);
        expect(await store.read(_id, slot: 'previous'), previous);
        expect(await staging.exists(), isFalse);
        await workspace.close();
        await open();
        expect((await state()).manifest.version.toString(), '2.0.0');
        expect((await state()).previousVersion.toString(), '1.0.0');
        expect(await workspace.sourcePreferences(instance), {'token': 'fixture-secret', 'label': '旧标记'});
        await workspace.rollbackPlugin(_id);
        expect((await state()).manifest.version.toString(), '1.0.0');
      });
    }

    for (final interrupt in [false, true]) {
      test('安装已提交后清理凭据期间${interrupt ? '中断并重启' : '移除仓库'}，注册与清理保持一致', () async {
        await workspace.close();
        final storage = _SessionStorage();
        vault = MemoryMangaSourceVault(storage);
        await open();
        final (:id, :instance) = await prepareUpgrade();
        final key = storage.keys.single;
        final db = database();
        if (interrupt) {
          storage.blocked = key;
          await expectLater(workspace.installPlugin(id, _id), throwsA(same(storage.failure)));
          await expectLater(workspace.browseSource(instance), restricted);
          await workspace.close();
          await db.open();
          final op = await db.pendingPluginRegistration();
          expect(op!.row.sha256, sha256.convert(package).toString());
          expect(op.cleanup.secret, {instance});
          expect(op.cleanup.plain, {instance});
          expect((await db.pluginPreferences(instance))['label'], '旧标记');
          await db.close();
          storage.blocked = null;
          await open();
        } else {
          Future<void>? removing;
          storage.onRemove = (removed) {
            if (removed == key) removing ??= workspace.removeExtensionRepo(id);
          };
          await workspace.installPlugin(id, _id);
          expect(removing, isNotNull);
          await removing;
          expect(await workspace.extensionRepos(), isEmpty);
        }
        expect((await state()).manifest.version.toString(), '3.0.0');
        expect((await state()).previousVersion.toString(), '2.0.0');
        expect(await vault.read(instance), isEmpty);
        await workspace.close();
        await db.open();
        expect(await db.pendingPluginRegistration(), isNull);
        expect(await db.pluginPreferences(instance), isEmpty);
        await db.close();
        await open();
        await workspace.rollbackPlugin(_id);
        expect((await state()).manifest.version.toString(), '2.0.0');
      });
    }
  });
}
