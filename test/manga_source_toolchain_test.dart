import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:superxd/device/manga_signed_verifier.dart';
import 'package:superxd/device/signed_content.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/gateway/manga/manga_gateway_workspace.dart';
import 'package:superxd/local/manga_plugin_package.dart';
import 'package:superxd/local/manga_plugin_store.dart';
import 'package:superxd/local/manga_remote_vault.dart';

import '../tool/content_signing.dart';
import '../tool/manga_catalog.dart';
import '../tool/manga_plugin_pack.dart';
import '../tool/manga_runner.dart';

void main() {
  _sampleTests();
  _catalogTests();
  group('第三方漫画目录', _thirdPartyTests);
}

const _feed = 'https://api.example.com/feed';
const _image = 'https://cdn.example.com/images/1.png';
const _headers = {'Referer': _feed, 'webp': '1'};
const _chapter = {'key': 'c', 'title': '第一话', 'number': 1, 'scanlator': '单行本'};
const _page = {
  'uri': _image,
  'headers': _headers,
  'descramble': {'mode': 'grid', 'rows': 2, 'cols': 2, 'order': [1, 2, 0, 3]},
};
const _item = {
  'key': 'book',
  'title': '星空',
  'cover': {'url': _image, 'headers': _headers},
  'description': '合成简介',
};

// 对合成数据做分步处理。压缩正文来自 MockClient，AES-CBC 向量由 OpenSSL 对 feed 生成。
const _script = '''
const done = value => ({type: 'Done', value})
const headers = {Referer: '$_feed', webp: '1'}
const requestHeaders = {Referer: '$_feed', platform: 'app'}
const book = {
  key: 'book', title: '星空', cover: {url: '$_image', headers}, description: '合成简介'
}
const popular = (input, state) => {
  if (input.cursor === 'p2') return done({items: []})
  if (!state) return {
    type: 'NeedHttp',
    plan: {method: 'GET', uri: '$_feed', headers: requestHeaders, responseEncoding: 'base64'},
    continuation: 'loaded'
  }
  const key = 'hex:000102030405060708090a0b0c0d0e0f'
  const label = __aesDecrypt('nxDgch+WmnvokfE/6tkYMg==', key, key)
  const node = __domSelectOne(__domParse(__inflateRaw(input.response.body)), 'h1')
  if (state !== 'loaded' || __md5(label) !== '09353387931db36c8af0e1b3658ddffe' ||
      Date.now() !== 1790000000000 || Math.random() !== 0.5) return {type: 'Fail', code: 'corrupt'}
  return done({items: [{...book, title: __domInnerHtml(node)}], nextCursor: input.response.headers['x-page']})
}
defineMangaSource({
  popular,
  latest: () => done({items: [book]}),
  search: input => input.query === '验证' ? {type: 'NeedInteraction', handle: 'check'} :
    done({items: input.query === book.title && input.filters.status === 'open' ? [book] : []}),
  filters: () => done([{id: 'status', type: 'select', options: ['open']}]),
  details: () => done(book),
  chapters: input => done([{
    key: 'c', title: '第一话', number: 1, scanlator: input.mangaKey === 'bad' ? '<b>组</b>' : '单行本'
  }]),
  pages: input => input.chapterKey === 'bad' ?
    done([{url: '$_image', descramble: {mode: 'grid', rows: 1, cols: 2, order: [1, 1]}}]) :
    done([{uri: '$_image', headers, descramble: {mode: 'grid', rows: 2, cols: 2, order: [1, 2, 0, 3]}}]),
  resolveImage: input => done({uri: input.uri, headers: {Accept: 'image/png'}})
})
''';

Future<Directory> _sample(Directory parent, {String version = '1.0.0', List<String> languages = const ['zh']}) async {
  final dir = await parent.createTemp('source-');
  final manifest = {
    'id': 'example.catalog', 'name': '合成书目', 'version': version, 'license': 'MIT', 'apiVersion': 1,
    'network': [
      {
        'origin': 'https://api.example.com', 'pathPrefix': '/feed', 'methods': ['GET'],
        'purpose': 'metadata', 'allowedHeaders': ['platform'],
      },
      {
        'origin': 'https://example.com', 'pathPrefix': '/images', 'includeSubdomains': true,
        'methods': ['GET'], 'purpose': 'image', 'allowedHeaders': ['webp'],
      },
    ],
    'sources': [
      for (final (index, language) in languages.indexed) {
        'stableId': index == 0 ? 'main' : 'main$index', 'name': '合成图源', 'language': language, 'rating': 'everyone',
        'capabilities': ['popular', 'latest', 'search', 'filters', 'details', 'chapters', 'pages', 'resolveImage'],
        'filters': [
          {'id': 'status', 'type': 'select', 'label': '状态', 'options': ['open']},
        ],
      },
    ],
  };
  await File('${dir.path}/manifest.json').writeAsString(jsonEncode(manifest));
  await File('${dir.path}/index.js').writeAsString(_script);
  await File('${dir.path}/LICENSE').writeAsString('MIT');
  final samples = await Directory('${dir.path}/samples').create();
  final image = await File('test/fixtures/manga_native/page.png').readAsBytes();
  final payload = ZLibEncoder(raw: true).convert(utf8.encode('<h1>星空</h1>'));
  final listing = {'items': [_item]};
  final scenario = {
    'source': 'main',
    'requests': [
      {
        'method': 'GET', 'url': _feed, 'headers': {'Referer': _feed, 'platform': 'app'},
        'response': {'status': 302, 'headers': {'Location': '/feed/data'}},
      },
      {
        'method': 'GET', 'url': '$_feed/data', 'headers': {'platform': 'app'},
        'response': {'status': 200, 'headers': {'X-Page': 'p2'}, 'bodyBase64': base64Encode(payload)},
      },
      {
        'method': 'GET', 'url': _image, 'headers': {..._headers, 'accept': 'image/png'},
        'response': {'status': 200, 'bodyBase64': base64Encode(image)},
      },
    ],
    'calls': [
      {'method': 'popular', 'expect': {...listing, 'nextCursor': 'p2'}},
      {'method': 'popular', 'input': {'cursor': 'p2'}, 'expect': {'items': <Object?>[]}},
      {'method': 'latest', 'expect': listing},
      {
        'method': 'search', 'input': {'query': '星空', 'filters': {'status': 'open'}}, 'expect': listing,
      },
      {'method': 'search', 'input': {'query': '验证'}, 'failure': 'NeedInteraction'},
      {
        'method': 'filters',
        'expect': [
          {'id': 'status', 'type': 'select', 'options': ['open']},
        ],
      },
      {'method': 'details', 'input': {'mangaKey': 'book'}, 'expect': _item},
      {'method': 'chapters', 'input': {'mangaKey': 'book'}, 'expect': [_chapter]},
      {'method': 'chapters', 'input': {'mangaKey': 'bad'}, 'failure': 'corrupt'},
      {'method': 'pages', 'input': {'mangaKey': 'book', 'chapterKey': 'c'}, 'expect': [_page]},
      {'method': 'pages', 'input': {'mangaKey': 'book', 'chapterKey': 'bad'}, 'failure': 'corrupt'},
      {'method': 'image', 'input': _page, 'expect': {'bytes': image.length, 'sha256': sha256.convert(image).toString()}},
      {'method': 'image', 'input': {'uri': 'https://cdn.example.com/other'}, 'failure': 'restricted'},
    ],
  };
  await File('${samples.path}/suite.json').writeAsString(jsonEncode({'format': 1, 'scenarios': [scenario]}));
  return dir;
}

void _sampleTests() {
  test('真实脚本逐步回放和校验页面，重复打包结果相同，样本不进包', () async {
    final root = await Directory.systemTemp.createTemp('manga-source-');
    addTearDown(() => root.delete(recursive: true));
    final dir = await _sample(root);
    await runMangaSamples(dir);
    final first = File('${root.path}/first.sxdmanga');
    final second = File('${root.path}/second.sxdmanga');
    final package = await packMangaPlugin(dir, first);
    await File('${dir.path}/samples/new.json').writeAsString('{}');
    await packMangaPlugin(dir, second);
    expect(await second.readAsBytes(), await first.readAsBytes());
    expect(parseMangaPluginPackage(await second.readAsBytes()).sha256, package.sha256);
    expect(package.manifest.network.first.allowedHeaders, {'platform'});
    expect(package.manifest.network.last.allowedHeaders, {'webp'});
    expect(package.script, _script);
    await File('${dir.path}/extra').writeAsString('unexpected');
    await expectLater(packMangaPlugin(dir, second), throwsFormatException);
  });

  test('打包拒绝覆盖源码或跟随输出链接，替换已有包后只保留完整文件', () async {
    final root = await Directory.systemTemp.createTemp('manga-pack-');
    addTearDown(() => root.delete(recursive: true));
    final dir = await _sample(root);
    final source = File('${dir.path}/index.js');
    final output = await Directory('${root.path}/out').create();
    final alias = await Link('${root.path}/alias').create(dir.path);
    final link = await Link('${root.path}/link.sxdmanga').create(source.path);
    final missing = await Link('${root.path}/missing.sxdmanga').create('${root.path}/missing');
    for (final target in [
      source, File(link.path), File(missing.path), File('${dir.path}/build.sxdmanga'),
      File('${alias.path}/samples/build.sxdmanga'), File('${output.path}/bundle.zip'),
    ]) {
      await expectLater(packMangaPlugin(dir, target), throwsFormatException);
    }
    expect(await source.readAsString(), _script);
    expect(await link.target(), source.path);
    expect(await File('${root.path}/missing').exists(), isFalse);
    final bundle = await File('${output.path}/demo.sxdmanga').writeAsString('old');
    final package = await packMangaPlugin(dir, bundle);
    expect((await output.list().toList()).single.path, bundle.path);
    expect(await bundle.readAsBytes(), package.bytes);
  });

  test('回放请求不匹配时保留错误位置，禁止将错误当预期请求失败', () async {
    final root = await Directory.systemTemp.createTemp('manga-mismatch-');
    addTearDown(() => root.delete(recursive: true));
    final dir = await _sample(root);
    await File('${dir.path}/samples/suite.json').writeAsString(jsonEncode({
      'format': 1,
      'scenarios': [
        {
          'requests': [{'method': 'POST', 'url': _feed}],
          'calls': [{'method': 'popular', 'failure': 'restricted'}],
        },
      ],
    }));
    await expectLater(runMangaSamples(dir), throwsA(isA<FormatException>().having(
      (error) => error.message, 'message', contains('requests[0].method'),
    )));
    await Link('${dir.path}/broken').create('${dir.path}/missing');
    await expectLater(loadMangaPlugin(dir), throwsFormatException);
  });

  test('单步命令支持包、源码、筛选和页诊断，默认禁止联网', () async {
    final root = await Directory.systemTemp.createTemp('manga-command-');
    addTearDown(() => root.delete(recursive: true));
    final dir = await _sample(root);
    final file = File('${root.path}/demo.sxdmanga');
    await packMangaPlugin(dir, file);
    final suite = File('${dir.path}/samples/suite.json');
    expect((await runMangaCommand(['--suite', suite.path]))['result'], 'ok');
    final chapters = await runMangaCommand(['--pkg', file.path, '--op', 'chapters', '--manga-key', 'book']);
    expect(chapters['result'], [_chapter]);
    final pages = await runMangaCommand([
      '--pkg', file.path, '--source', 'main', '--op', 'pages', '--manga-key', 'book', '--chapter-key', 'c',
    ]);
    expect(pages['result'], [_page]);
    expect(pages['pages'], 1);
    expect(pages['descramble'], 1);
    expect(pages['elapsedMs'], greaterThanOrEqualTo(0));
    final command = ['--dir', dir.path, '--op'];
    final search = await runMangaCommand([...command, 'search', '--filter', 'status=open', '--query', '星空']);
    expect(search['result'], {'items': [_item]});
    final png = await File('test/fixtures/manga_native/page.png').readAsBytes();
    final fixture = await File('${root.path}/fixture.json').writeAsString(jsonEncode({
      'requests': [
        {
          'method': 'GET', 'url': _image, 'headers': {'accept': 'image/png'},
          'response': {'status': 200, 'bodyBase64': base64Encode(png)},
        },
      ],
    }));
    final image = [...command, 'image', '--image-url', _image, '--fixture', fixture.path];
    expect((await runMangaCommand(image))['result'], {
      'bytes': png.length, 'sha256': sha256.convert(png).toString(),
    });
    await expectLater(runMangaCommand([...command, 'popular']), throwsFormatException);
    await expectLater(runMangaCommand([...image, '--live']), throwsFormatException);
    await expectLater(runMangaCommand([...command, 'popular', '--pref', 'unknown=value']), throwsFormatException);
  });
}

// 目录签名
void _catalogTests() {
  test('旧目录可省略语言，新目录规范化标签并限制长度和数量', () {
    final row = <String, Object?>{
      'id': 'example.catalog', 'version': '1.0.0', 'url': 'https://repo.example.com/plugin.sxdmanga',
      'sha256': 'a' * 64, 'size': 1,
    };
    List<String> languages() => MangaExtensionCatalog.decode({
      'format': 1, 'version': 1, 'publishedAt': '2026-12-20T00:00:00Z', 'plugins': [row],
    }).plugins.single.languages;
    expect(languages(), isEmpty);
    row['languages'] = ['EN', 'en', 'zh-Hant'];
    expect(languages(), ['en', 'zh-hant']);
    for (final invalid in [null, 'zh', [''], ['a' * 25], ['bad tag'], [1], List.filled(17, 'zh')]) {
      row['languages'] = invalid;
      expect(languages, throwsFormatException);
    }
  });

  test('漫画目录复核 Ed25519 签名，拒绝篡改、同版换包和回退，保留已下架版本', () async {
    final root = await Directory.systemTemp.createTemp('manga-catalog-');
    addTearDown(() => root.delete(recursive: true));
    final packages = await Directory('${root.path}/packages').create();
    final output = Directory('${root.path}/output');
    final file = File('${output.path}/catalog.json');
    final random = Random.secure();
    final seed = List.generate(32, (_) => random.nextInt(256));
    const content = SignedContent.mangaPlugin;
    final keys = [TrustedSigningKey('test-manga', await publicKeyOfSeed(seed), {content})];
    final signer = await SigningKey.fromSeed(seed, content, keys: keys);
    const config = {
      'publishedAt': '2026-12-20T00:00:00Z',
      'expiresAt': '2027-01-01T00:00:00Z',
      'baseUrl': 'https://catalog.example.com/manga/',
    };
    Future<MangaExtensionCatalog> build(int version, {Uint8List? previous, bool withdraw = false, String? baseUrl}) =>
        buildMangaCatalog(
          config: {
            ...config, 'version': version,
            if (withdraw) 'withdrawn': [{'id': 'example.catalog', 'version': '1.0.0'}],
          },
          packages: packages,
          output: output,
          signers: [signer],
          keys: keys,
          previous: previous,
          baseUrl: baseUrl,
        );

    final dir = await _sample(root, languages: ['zh', 'EN', 'en']);
    final first = File('${packages.path}/one.sxdmanga');
    await first.writeAsBytes(Uint8List(mangaPluginByteLimit + 1));
    await expectLater(build(1), throwsFormatException);
    final plugin = await packMangaPlugin(dir, first);
    await expectLater(build(1, withdraw: true), throwsFormatException);
    await expectLater(build(1, baseUrl: 'http://example.com'), throwsFormatException);
    await build(1);
    final v1 = await file.readAsBytes();
    final catalog = await checkMangaCatalog(v1, keys: keys);
    expect(catalog.version, 1);
    expect(catalog.expiresAt, DateTime.utc(2027));
    final entry = catalog.current['example.catalog']!;
    expect(entry.name, '合成书目');
    expect(entry.languages, ['en', 'zh']);
    expect(entry.url.toString(), 'https://catalog.example.com/manga/plugins/${plugin.sha256}.sxdmanga');
    expect(entry.size, plugin.bytes.length);
    expect(entry.sha256, plugin.sha256);
    final copy = File('${output.path}/plugins/${plugin.sha256}.sxdmanga');
    expect(await copy.readAsBytes(), plugin.bytes);
    await expectLater(build(1, previous: v1), throwsFormatException);

    final envelope = jsonDecode(utf8.decode(v1)) as Map<String, Object?>;
    final signed = envelope['signed'] as String;
    envelope['signed'] = '${signed.startsWith('A') ? 'B' : 'A'}${signed.substring(1)}';
    final tampered = utf8.encode(jsonEncode(envelope));
    final unverified = throwsA(isA<SignedEnvelopeException>());
    await expectLater(checkMangaCatalog(tampered, keys: keys), unverified);
    await expectLater(build(2, previous: tampered), unverified);
    await expectLater(checkMangaCatalog(v1), unverified);

    await File('${dir.path}/index.js').writeAsString('\n', mode: FileMode.append);
    await packMangaPlugin(dir, first);
    await expectLater(build(2, previous: v1), throwsFormatException);
    expect(await file.readAsBytes(), v1);
    final upgraded = await _sample(root, version: '2.0.0');
    await packMangaPlugin(upgraded, first);
    final ordinary = await build(2, previous: v1);
    expect(ordinary.plugins.single.version.toString(), '2.0.0');
    expect(ordinary.withdrawn(entry.id, entry.version), isFalse);
    final ordinaryV2 = await file.readAsBytes();
    await packMangaPlugin(dir, first);
    await expectLater(build(3, previous: ordinaryV2), throwsFormatException);
    await packMangaPlugin(await _sample(root, version: '2.0.0+patched'), first);
    await expectLater(build(3, previous: ordinaryV2), throwsFormatException);
    expect(await file.readAsBytes(), ordinaryV2);

    await first.writeAsBytes(plugin.bytes);
    await packMangaPlugin(upgraded, File('${packages.path}/two.sxdmanga'));
    await build(2, previous: v1, withdraw: true);
    final v2 = await file.readAsBytes();
    final next = await checkMangaCatalog(v2, keys: keys);
    expect(next.version, 2);
    expect(next.current[entry.id]!.version.toString(), '2.0.0');
    expect(next.withdrawn(entry.id, entry.version), isTrue);
    final third = await build(3, previous: v2, baseUrl: 'https://cdn.example.com');
    expect(third.plugins, hasLength(2));
    expect(third.withdrawn(entry.id, entry.version), isTrue);
    expect(third.plugins.singleWhere((p) => p.withdrawn).sha256, plugin.sha256);
    expect(third.plugins.singleWhere((p) => p.withdrawn).languages, entry.languages);
    expect(third.current[entry.id]!.languages, ['zh']);
    expect(third.current[entry.id]!.url.host, 'cdn.example.com');
  });
}

void _thirdPartyTests() {
  const keyId = 'example-key';
  const base = 'https://repo.example.com';
  const name = '合成扩展仓库';
  const website = 'https://example.com/about';
  const verifier = DeviceMangaSignedVerifier();
  final url = Uri.parse('$base/catalog.json');
  final rejected = throwsA(isA<SignedEnvelopeException>());
  Matcher failure(MangaErrorCode code) => throwsA(isA<MangaRemoteException>().having((e) => e.code, 'code', code));

  late Directory root;
  late Directory packages;
  late Directory output;
  late MangaPluginPackage plugin;
  late SigningKey signer;
  late Uint8List envelope;
  late MangaWorkspacePort workspace;
  late MangaPluginStore store;
  late List<Uri> requests;

  List<int> newSeed() {
    final random = Random.secure();
    return List.generate(32, (_) => random.nextInt(256));
  }

  Future<SigningKey> generate() async {
    final seed = newSeed();
    const content = SignedContent.mangaPlugin;
    final key = TrustedSigningKey(keyId, await publicKeyOfSeed(seed), {content});
    return SigningKey.fromSeed(seed, content, keys: [key]);
  }

  Future<Uint8List> publish(SigningKey key, int version, {Uint8List? previous, String? label = name}) async {
    await buildMangaCatalog(
      config: {
        'version': version,
        'name': ?label,
        'website': website,
        'baseUrl': base,
        'publishedAt': DateTime.now().toUtc().subtract(const Duration(hours: 1)).toIso8601String(),
      },
      packages: packages,
      output: output,
      signers: [key],
      thirdParty: true,
      previous: previous,
    );
    return File('${output.path}/catalog.json').readAsBytes();
  }

  Future<void> open() async {
    final data = Directory('${root.path}/workspace');
    store = MangaPluginStore(data);
    workspace = await openMangaGatewayWorkspace(
      data,
      network: null,
      vault: MemoryMangaRemoteVault(),
      envelopeVerifier: verifier,
      client: MockClient((request) async {
        requests.add(request.url);
        if (request.url == url || request.url == Uri.parse(base)) return http.Response.bytes(envelope, 200);
        final path = '/plugins/${plugin.sha256}.sxdmanga';
        if (request.url.toString() != '$base$path') return http.Response('', 404);
        return http.Response.bytes(await File('${output.path}$path').readAsBytes(), 200);
      }),
    );
  }

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    root = await Directory.systemTemp.createTemp('manga-repo-');
    addTearDown(() => root.delete(recursive: true));
    packages = await Directory('${root.path}/packages').create();
    output = Directory('${root.path}/output');
    plugin = await packMangaPlugin(await _sample(root), File('${packages.path}/example.sxdmanga'));
  });

  Future<void> startRepo() async {
    signer = await generate();
    envelope = await publish(signer, 1);
    requests = [];
    await open();
    addTearDown(() => workspace.close());
  }

  test('命令行第三方模式需要有效 keyId，PEM 导出公钥的指纹与客户端一致', () async {
    final seed = newSeed();
    const prefix = [0x30, 0x2e, 0x02, 0x01, 0x00, 0x30, 0x05, 0x06, 0x03, 0x2b, 0x65, 0x70, 0x04, 0x22, 0x04, 0x20];
    final key = await File('${root.path}/test.pem').writeAsString(
      '-----BEGIN PRIVATE KEY-----\n${base64Encode([...prefix, ...seed])}\n-----END PRIVATE KEY-----\n',
    );
    final config = await File('${root.path}/config.json').writeAsString(jsonEncode({
      'version': 1, 'publishedAt': '2026-01-01T00:00:00Z', 'baseUrl': base, 'name': name, 'website': website,
    }));
    final args = [
      '--first', '--input', config.path, '--packages', packages.path, '--output', output.path, '--signing-key', key.path,
    ];
    await expectLater(runMangaCatalogCommand(args), throwsFormatException);
    await expectLater(runMangaCatalogCommand([...args, '--third-party']), throwsFormatException);
    await expectLater(runMangaCatalogCommand([...args, '--third-party', '--key-id', 'Bad ID']), throwsFormatException);
    final status = await runMangaCatalogCommand([...args, '--third-party', '--key-id', keyId]);
    final checked = await inspectMangaCatalog(await readMangaEnvelope(File('${output.path}/catalog.json')));
    expect(checked.signer.publicKey, await publicKeyOfSeed(seed));
    expect(
      status,
      '[MangaCatalog] result=ok mode=third_party version=1 plugins=1 keyId=$keyId '
      'fingerprint=${checked.signer.formattedFingerprint}',
    );
  });

  test('仅第三方模式识别声明的公钥，检查指纹不授信，确认前换钥不能写入', () async {
    await startRepo();
    final json = jsonDecode(utf8.decode(envelope));
    final verified = await verifier.inspect(json);
    final key = MangaRepoSigningKey(keyId: keyId, publicKey: signer.trusted.publicKey);
    expect(verified.signer, key);
    expect(verified.official, isFalse);
    final checked = await inspectMangaCatalog(envelope);
    expect(checked.signer, key);
    expect(checked.official, isFalse);
    expect(checked.catalog.name, name);
    expect(checked.catalog.website, Uri.parse(website));
    await expectLater(checkMangaCatalog(envelope), rejected);
    final other = await generate();
    await expectLater(publish(other, 2, previous: envelope), rejected);

    await expectLater(
      workspace.inspectExtensionRepo(url, expectedFingerprint: 'AB:CD'),
      failure(MangaErrorCode.restricted),
    );
    expect(requests, isEmpty);
    final wrong = MangaRepoSigningKey(keyId: keyId, publicKey: other.trusted.publicKey);
    await expectLater(
      workspace.inspectExtensionRepo(url, expectedFingerprint: wrong.fingerprint),
      failure(MangaErrorCode.corrupt),
    );
    final preview = await workspace.inspectExtensionRepo(
      url,
      expectedFingerprint: key.formattedFingerprint.toLowerCase(),
    );
    expect(preview.signingKey, key);
    expect(preview.official, isFalse);
    expect(preview.url, url);
    expect(preview.name, name);
    expect(preview.website, Uri.parse(website));
    expect(preview.pluginCount, 1);
    expect(preview.version, 1);
    expect(await workspace.extensionRepos(), isEmpty);
    await expectLater(workspace.addExtensionRepo(url, consent: true), failure(MangaErrorCode.corrupt));
    envelope = await publish(other, 1);
    await expectLater(
      workspace.addExtensionRepo(url, consent: true, pinnedKey: preview.signingKey),
      failure(MangaErrorCode.corrupt),
    );
    expect(await workspace.extensionRepos(), isEmpty);
  });

  test('同一主机的空路径和根路径共用绑定，禁止以另一种写法替换公钥', () async {
    await startRepo();
    final key = MangaRepoSigningKey(keyId: keyId, publicKey: signer.trusted.publicKey);
    await workspace.addExtensionRepo(Uri.parse(base), consent: true, pinnedKey: key);
    requests.clear();
    await expectLater(workspace.addExtensionRepo(Uri.parse('$base/'), consent: true), failure(MangaErrorCode.conflict));
    expect(requests, isEmpty);
    expect((await workspace.extensionRepos()).single.signingKey, key);
  });

  test('同主机两份目录可使用同名不同公钥，不能互相替代', () async {
    await startRepo();
    final first = (await workspace.inspectExtensionRepo(url)).signingKey;
    await workspace.addExtensionRepo(url, consent: true, pinnedKey: first);
    final secondUrl = Uri.parse(base);
    envelope = await publish(await generate(), 2);
    final second = (await workspace.inspectExtensionRepo(secondUrl)).signingKey;
    await workspace.addExtensionRepo(secondUrl, consent: true, pinnedKey: second);
    final repos = await workspace.extensionRepos();
    expect(repos.map((repo) => repo.verifiedSigner), [first, second]);
    await expectLater(workspace.refreshExtensionRepo(repos.first.id), throwsA(MangaRepoErrors.invalidCatalog));
    await workspace.removeExtensionRepo(repos.first.id);
    await workspace.refreshExtensionRepo(repos.last.id);
    expect((await workspace.extensionRepos()).single.signingKey, second);
  });

  test('固定公钥跨重启约束缓存和刷新，移除仓库保留可运行、可卸载的本地包', () async {
    await startRepo();
    final preview = await workspace.inspectExtensionRepo(url);
    final pinned = preview.signingKey;
    await workspace.addExtensionRepo(url, consent: true, pinnedKey: pinned);
    final id = (await workspace.extensionRepos()).single.id;
    final pluginId = plugin.manifest.id;
    final original = envelope;
    final other = await generate();
    // 缓存与原目录同版本、同 keyId 且签名有效，但来自另一把公钥。
    await workspace.close();
    await store.writeCatalog(id, await publish(other, 1));
    await open();
    final damaged = (await workspace.extensionRepos()).single;
    expect(damaged.signingKey, pinned);
    expect(damaged.official, isFalse);
    expect(damaged.plugins, isEmpty);
    await expectLater(workspace.installPlugin(id, pluginId), failure(MangaErrorCode.corrupt));

    envelope = await publish(signer, 2, previous: original, label: null);
    await workspace.refreshExtensionRepo(id);
    final valid = envelope;
    await workspace.close();
    await open();
    final refreshed = (await workspace.extensionRepos()).single;
    expect(refreshed.name, name);
    expect(refreshed.signingKey, pinned);
    expect(refreshed.version, 2);
    expect(refreshed.plugins.single.id, pluginId);
    await workspace.installPlugin(id, pluginId);
    await workspace.setPluginEnabled(pluginId, true);
    final source = plugin.manifest.sources.single.instanceId;
    Future<String> latest() async => (await workspace.browseSource(source, latest: true)).items.single.title;
    expect(await latest(), '星空');

    final tampered = jsonDecode(utf8.decode(valid)) as Map<String, Object?>;
    tampered['signatures'] = (jsonDecode(utf8.decode(original)) as Map<String, Object?>)['signatures'];
    envelope = utf8.encode(jsonEncode(tampered));
    await expectLater(workspace.refreshExtensionRepo(id), failure(MangaErrorCode.corrupt));
    envelope = await publish(other, 3);
    final changed = (await workspace.inspectExtensionRepo(url)).signingKey;
    expect(changed, isNot(pinned));
    await expectLater(workspace.refreshExtensionRepo(id), failure(MangaErrorCode.corrupt));
    requests.clear();
    await expectLater(
      workspace.addExtensionRepo(url, consent: true, pinnedKey: changed),
      failure(MangaErrorCode.conflict),
    );
    await expectLater(workspace.addExtensionRepo(url, consent: true), failure(MangaErrorCode.conflict));
    expect(await store.readCatalog(id), valid);
    expect((await workspace.extensionRepos()).single.signingKey, pinned);
    await workspace.removeExtensionRepo(id);
    await workspace.close();
    await open();
    expect(await workspace.extensionRepos(), isEmpty);
    expect(await store.readCatalog(id), isNull);
    await expectLater(workspace.refreshExtensionRepo(id), failure(MangaErrorCode.sourceMissing));
    await expectLater(workspace.installPlugin(id, pluginId), failure(MangaErrorCode.sourceMissing));
    expect(await store.read(pluginId), plugin.bytes);
    expect(await latest(), '星空');
    await workspace.uninstallPlugin(pluginId);
    expect(await store.read(pluginId), isNull);
    expect((await workspace.installedPlugins()).map((p) => p.id), isNot(contains(pluginId)));
    expect(requests, isEmpty);
    await workspace.addExtensionRepo(url, consent: true, pinnedKey: changed);
    expect((await workspace.extensionRepos()).single.signingKey, changed);
  });
}
