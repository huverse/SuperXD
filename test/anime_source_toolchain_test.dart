import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:superxd/device/anime_signed_verifier.dart';
import 'package:superxd/device/signed_content.dart';
import 'package:superxd/gateway/anime/anime_extension_service.dart';
import 'package:superxd/local/anime_plugin_package.dart' as client;
import 'package:superxd/local/anime_plugin_store.dart';

import '../tool/anime_catalog.dart';
import '../tool/anime_plugin_pack.dart';
import '../tool/anime_runner.dart';
import '../tool/content_signing.dart';

const _id = 'demo.anime';
const _origin = 'https://anime.example.invalid';
const _base = 'https://example.invalid/anime';
const _repo = 'demo-repo';
const _published = '2025-01-01T00:00:00Z';
const _script =
    '''
const done = value => ({type: 'Done', value})
const search = (input, state) => {
  if (state === null) return {
    type: 'NeedHttp',
    plan: {method: 'GET', uri: '$_origin/api/search?q=' + __urlEncode(input.keyword),
           headers: {'x-format': 'full'}},
    continuation: {keyword: input.keyword}
  }
  if (state.keyword !== input.keyword || input.response.status !== 200) throw Error()
  return done([{name: input.response.body, sourceRef: 'show'}])
}
defineAnimeSource({
  search,
  episodes: input => done([{id: input.sourceRef + '-1'}]),
  resolve: input => input.id === 'show-1'
    ? done({url: '$_origin/api/show-1.mp4?preview=1'})
    : {type: 'NeedHttp', plan: {method: 'GET', uri: '$_origin/other'}}
})
''';

const _request = {
  'method': 'GET',
  'url': '$_origin/api/search?q=star',
  'headers': {'X-Format': 'full'},
  'response': {'status': 200, 'body': '星空'},
};
const _search = {
  'method': 'search',
  'input': {'keyword': 'star'},
  'expect': [
    {'name': '星空', 'sourceRef': 'show'},
  ],
};
const _calls = [
  _search,
  {
    'method': 'episodes',
    'input': {'sourceRef': 'show'},
    'expect': [
      {'id': 'show-1'},
    ],
  },
  {
    'method': 'resolve',
    'input': {'id': 'show-1'},
    'expect': {'url': '$_origin/api/show-1.mp4?preview=1'},
  },
  {
    'method': 'resolve',
    'input': {'id': 'outside'},
    'failure': 'restricted',
  },
];

Future<Directory> _source(Directory root, {String id = _id, int version = 1}) async {
  final source = await root.createTemp('source-');
  await File('${source.path}/manifest.json').writeAsString(
    jsonEncode({
      'id': id,
      'name': '合成动画',
      'version': version,
      'lang': 'zh',
      'mode': 'script',
      'minAppBuild': 1,
      'maxContentRating': 'everyone',
      'capabilities': ['search', 'episodes', 'resolve'],
      'network': [
        {
          'origin': _origin,
          'pathPrefix': '/api',
          'methods': ['GET'],
          'allowedHeaders': ['x-format'],
        },
      ],
    }),
  );
  await File('${source.path}/LICENSE').writeAsString('MIT');
  await File('${source.path}/index.js').writeAsString(_script);
  await File('${source.path}/changelog.md').writeAsString('> Info\r\n合成简介\r\n\r\n> Update\r\n搜索\r\n选集\r\n');
  await File('test/fixtures/manga_native/page.png').copy('${source.path}/icon.png');
  return source;
}

void main() {
  late Directory root, source, packages;
  late File file, metadata;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('anime-toolchain-');
    addTearDown(() => root.delete(recursive: true));
    source = await _source(root);
    packages = await Directory('${root.path}/packages').create();
    file = File('${packages.path}/demo.v1.sxdanime');
    metadata = File('${packages.path}/demo.v1.meta.json');
  });

  test('打包复用客户端校验，固定 ZIP 时间与存储方式，样本和说明不改变包摘要', () async {
    final first = await packAnimePlugin(source, file);
    expect(jsonDecode(await metadata.readAsString()), {
      'sha256': sha256.convert(first.bytes).toString(),
      'summary': '合成简介',
      'changelog': '搜索\n选集',
    });
    await Directory('${source.path}/samples').create();
    await File('${source.path}/samples/suite.json').writeAsString('{}');
    await File('${source.path}/changelog.md').delete();
    await packAnimePlugin(source, file);
    final bytes = await file.readAsBytes();
    expect(bytes, first.bytes);
    expect(client.parseAnimePluginPackage(bytes).script, _script);
    expect(await readAnimePluginMetadata(file), {'sha256': first.sha256});
    final directory = ZipDirectory()..read(InputMemoryStream(bytes));
    expect(directory.fileHeaders.map((item) => item.filename), ['manifest.json', 'LICENSE', 'index.js', 'icon.png']);
    final data = ByteData.sublistView(bytes);
    for (final header in directory.fileHeaders) {
      expect(header.compressionMethod, 0);
      expect(header.lastModifiedFileDate, 0x21);
      expect(header.lastModifiedFileTime, 0);
      expect(data.getUint32(header.localHeaderOffset + 10, Endian.little), 0x00210000);
    }
  });

  test('说明分节、纯文本和长度均在替换前校验，失败保留原包与旁文件', () async {
    final notes = File('${source.path}/changelog.md');
    await notes.writeAsString('> Info\n${'甲' * 160}\n> Update\n${'乙' * 1200}');
    final first = await packAnimePlugin(source, file);
    final original = await metadata.readAsBytes();
    await File('${source.path}/index.js').writeAsString('\n', mode: FileMode.append);
    for (final text in [
      '> Info\n摘要',
      '> Info\n摘要\n> Info\n重复\n> Update\n更新',
      '> Info\n\n> Update\n更新',
      '> Info\n多\n行\n> Update\n更新',
      '> Info\n${'甲' * 161}\n> Update\n更新',
      '> Info\n摘要\n> Update\n${'乙' * 1201}',
      '> Info\n摘要\n> Update\n<b>更新</b>',
    ]) {
      await notes.writeAsString(text);
      await expectLater(packAnimePlugin(source, file), throwsFormatException);
    }
    expect(await file.readAsBytes(), first.bytes);
    expect(await metadata.readAsBytes(), original);
  });

  test('拒绝额外文件、重复或错误图标、超限和符号链接，输出不得落入源码', () async {
    Future<void> reject() => expectLater(packAnimePlugin(source, file), throwsFormatException);
    final first = await packAnimePlugin(source, file);
    await expectLater(packAnimePlugin(source, File('${source.path}/bad.sxdanime')), throwsFormatException);
    final extra = await File('${source.path}/rule.json').writeAsString('{}');
    await reject();
    await extra.delete();
    final icon = File('${source.path}/icon.png');
    final webp = await File('test/fixtures/manga_native/page.webp').copy('${source.path}/icon.webp');
    await reject();
    await webp.delete();
    await icon.writeAsBytes([1, 2, 3]);
    await reject();
    await icon.writeAsBytes(Uint8List(client.animePluginIconByteLimit + 1));
    await reject();
    await icon.delete();
    final link = await Link(icon.path).create(File('test/fixtures/manga_native/page.png').absolute.path);
    await reject();
    await link.delete();
    await metadata.delete();
    await Link(metadata.path).create(file.path);
    await reject();
    expect(await file.readAsBytes(), first.bytes);
  });

  test('可不带图标或携带单张静态 WebP，拒绝扩展名与内容不符', () async {
    final icon = File('${source.path}/icon.png');
    await icon.delete();
    expect((await packAnimePlugin(source, file)).iconBytes, isNull);
    final webp = await File('test/fixtures/manga_native/page.webp').copy(icon.path);
    await expectLater(packAnimePlugin(source, file), throwsFormatException);
    final renamed = await webp.rename('${source.path}/icon.webp');
    final packaged = await packAnimePlugin(source, file);
    expect(packaged.iconExtension, 'webp');
    expect(packaged.iconBytes, await renamed.readAsBytes());
  });

  group('动漫离线调试', () {
    late File suite;
    Future<void> writeSuite(List<Object?> requests, {List<Object?> calls = _calls}) async {
      await suite.writeAsString(
        jsonEncode({
          'format': 1,
          'scenarios': [
            {'requests': requests, 'calls': calls},
          ],
        }),
      );
    }

    setUp(() async {
      final samples = await Directory('${source.path}/samples').create();
      suite = File('${samples.path}/suite.json');
      await writeSuite([_request]);
    });

    test('真实 QuickJS 回放搜索、选集、解析和越权拒绝，支持源码与包', () async {
      await runAnimeSamples(source);
      await packAnimePlugin(source, file);
      expect((await runAnimeCommand(['--pkg', file.path, '--suite', suite.path]))['result'], 'ok');
    });

    test('预期失败不能掩盖请求差异，未消费请求也拒绝', () async {
      final failure = [
        {'method': 'search', 'input': _search['input'], 'failure': 'restricted'},
      ];
      for (final (field, wrong) in <(String, Object)>[
        ('url', '$_origin/api/wrong'),
        ('method', 'POST'),
        ('body', 'extra'),
        ('headers', {'X-Format': 'short'}),
      ]) {
        await writeSuite([
          {..._request, field: wrong},
        ], calls: failure);
        await expectLater(
          runAnimeSamples(source),
          throwsA(isA<FormatException>().having((error) => error.message, 'message', contains('requests[0].$field'))),
        );
      }
      await writeSuite([_request, _request]);
      await expectLater(runAnimeSamples(source), throwsFormatException);
    });

    test('搜索结果即使与样本一致，缺少客户端要求的 sourceRef 也必须拒绝', () async {
      await File('${source.path}/index.js')
          .writeAsString("defineAnimeSource({search: () => ({type: 'Done', value: [{name: '星空'}]})})");
      await writeSuite(
        [],
        calls: [
          {
            ..._search,
            'expect': [
              {'name': '星空'},
            ],
          },
        ],
      );
      await expectLater(runAnimeSamples(source), throwsFormatException);
      await writeSuite(
        [],
        calls: [
          {'method': 'search', 'input': _search['input'], 'failure': 'invalid'},
        ],
      );
      await runAnimeSamples(source);
    });

    test('单步必须显式给出请求样本，禁止混用实网参数，解析结果不暴露临时地址', () async {
      final fixture = await File('${root.path}/fixture.json').writeAsString(
        jsonEncode({
          'requests': [_request],
        }),
      );
      final search = ['--dir', source.path, '--op', 'search', '--query', 'star'];
      await expectLater(runAnimeCommand(search), throwsFormatException);
      final offline = [...search, '--fixture', fixture.path];
      expect((await runAnimeCommand(offline))['result'], {'type': 'array', 'count': 1});
      await expectLater(runAnimeCommand([...offline, '--live']), throwsFormatException);
      await expectLater(runAnimeCommand(['--dir', source.path, '--live']), throwsFormatException);
      await packAnimePlugin(source, file);
      final result = await runAnimeCommand(['--pkg', file.path, '--op', 'resolve', '--input', '{"id":"show-1"}']);
      expect(result['op'], 'resolve');
      expect(jsonEncode(result), isNot(contains('show-1.mp4')));
    });

    test('Kazumi Level 10 数据规则独立校验，拒绝高版本和非法字段类型', () async {
      final rule = File('${root.path}/rule.json');
      Future<Map<String, Object?>> check(Map<String, Object?> changes) async {
        await rule.writeAsString(
          jsonEncode({
            'name': '合成规则',
            'api': 10,
            'baseURL': _origin,
            'searchURL': '/api/search?q=@keyword',
            'searchList': '//article',
            'searchName': '//a',
            'searchResult': '//a',
            'chapterRoads': '//section',
            'chapterResult': '//a',
            ...changes,
          }),
        );
        return runAnimeCommand(['--kazumi-rule', rule.path]);
      }

      expect((await check({}))['result'], 'ok');
      await expectLater(check({'api': 11}), throwsFormatException);
      await expectLater(check({'usePost': 'true'}), throwsFormatException);
      await expectLater(check({'searchURL': 'http://anime.example.invalid/api'}), throwsFormatException);
    });
  });

  group('动漫签名目录', () {
    late Directory output;
    late File catalog;
    late SigningKey signer;
    late client.AnimePluginPackage plugin;
    final unverified = throwsA(isA<SignedEnvelopeException>());
    Future<SigningKey> generate() async {
      final random = Random.secure();
      final seed = List.generate(32, (_) => random.nextInt(256));
      const permissions = {SignedContent.animePlugin, SignedContent.mangaPlugin};
      final key = TrustedSigningKey('test-key', await publicKeyOfSeed(seed), permissions);
      return SigningKey.fromSeed(seed, SignedContent.animePlugin, keys: [key]);
    }

    Future<Uint8List> publish(
      int serial, {
      bool thirdParty = false,
      SigningKey? signingKey,
      Uint8List? previous,
      Map<String, Object?> config = const {},
      Map<String, Object?>? notes,
    }) async {
      await buildAnimeCatalog(
        config: {
          'repoId': _repo,
          'version': serial,
          'baseUrl': _base,
          'publishedAt': _published,
          if (notes != null) 'pluginMetadata': {_id: notes},
          ...config,
        },
        packages: packages,
        output: output,
        signers: [signingKey ?? signer],
        keys: thirdParty ? trustedSigningKeys : [signer.trusted],
        thirdParty: thirdParty,
        previous: previous,
      );
      return readAnimeEnvelope(catalog);
    }

    setUp(() async {
      output = Directory('${root.path}/publish');
      catalog = File('${output.path}/catalog.json');
      signer = await generate();
      plugin = await packAnimePlugin(source, file);
    });

    test('签发入口强制选择首签或续签，第三方模式必须有合法 keyId', () async {
      final options = [
        '--input',
        '${root.path}/config.json',
        '--packages',
        packages.path,
        '--output',
        output.path,
        '--signing-key',
        '${root.path}/unused',
      ];
      for (final invalid in [
        <String>[],
        ['--first', '--previous', catalog.path],
        ['--first', '--third-party'],
        ['--first', '--key-id', 'unwanted'],
        ['--first', '--third-party', '--key-id', 'Bad ID'],
      ]) {
        // 参数冲突必须在尝试读取配置和私钥之前报告。
        await expectLater(
          runAnimeCatalogCommand([...options, ...invalid]),
          throwsA(isA<FormatException>().having((error) => error.message, 'message', contains('--key-id'))),
        );
      }
    });

    test('官方模式只信任指定公钥，配置按字段覆盖旁文件，按摘要分发并去重图标', () async {
      final second = await _source(root, id: 'demo.second');
      await packAnimePlugin(second, File('${packages.path}/second.sxdanime'));
      final first = await publish(1, notes: {'summary': '目录简介'});
      await expectLater(checkAnimeCatalog(first), unverified);
      final checked = await checkAnimeCatalog(first, keys: [signer.trusted]);
      expect(checked.repoId, _repo);
      expect(checked.version, 1);
      expect(checked.current.keys, unorderedEquals([_id, 'demo.second']));
      final item = checked.current[_id]!;
      expect(item['version'], 1);
      expect(item['semver'], '1.0.0');
      expect(item['summary'], '目录简介');
      expect(item['changelog'], '搜索\n选集');
      expect(item['size'], plugin.bytes.length);
      expect(item['sha256'], plugin.sha256);
      final path = 'plugins/${plugin.sha256}.sxdanime';
      expect(item['url'], '$_base/$path');
      expect(await File('${output.path}/$path').readAsBytes(), plugin.bytes);
      final icon = sha256.convert(plugin.iconBytes!).toString();
      expect(item['iconSha256'], icon);
      expect(item['iconUrl'], '$_base/icons/$icon.png');
      expect(checked.current['demo.second']!['iconSha256'], icon);
      final copy = await Directory('${output.path}/icons').list().single;
      expect(await File(copy.path).readAsBytes(), plugin.iconBytes);
      final next = await publish(2, previous: first, notes: {'changelog': '替换更新说明'});
      final renewed = await checkAnimeCatalog(next, keys: [signer.trusted]);
      expect(renewed.current[_id]!['summary'], '合成简介');
      expect(renewed.current[_id]!['changelog'], '替换更新说明');
    });

    test('同一公钥同时授权两类用途，漫画签名与动漫签名仍不可互用', () async {
      final keys = [signer.trusted];
      final original = await publish(1);
      final payload = await DeviceAnimeSignedVerifier(keys: keys).verify(original);
      final swapped = await sealSignedEnvelope(payload, SignedContent.mangaPlugin, [signer]);
      await expectLater(checkAnimeCatalog(utf8.encode(jsonEncode(swapped)), keys: keys), unverified);
      swapped['signers'] = [
        {'keyId': signer.trusted.keyId, 'publicKey': signer.trusted.publicKey},
      ];
      await expectLater(inspectAnimeCatalog(utf8.encode(jsonEncode(swapped))), unverified);
      await expectLater(checkMangaCatalog(original, keys: keys), unverified);
      final mangaPayload = utf8.encode(
        jsonEncode({'format': 1, 'version': 1, 'publishedAt': _published, 'plugins': <Object?>[]}),
      );
      Future<Uint8List> seal(SignedContent content) async =>
          utf8.encode(jsonEncode(await sealSignedEnvelope(mangaPayload, content, [signer])));
      expect((await checkMangaCatalog(await seal(SignedContent.mangaPlugin), keys: keys)).version, 1);
      await expectLater(checkMangaCatalog(await seal(SignedContent.animePlugin), keys: keys), unverified);
    });

    test('签发前拒绝无效发布地址、时间、旁文件摘要和错误说明', () async {
      for (final config in [
        {'baseUrl': 'http://example.invalid/anime'},
        {'publishedAt': '2025-02-29T00:00:00Z'},
        {'expiresAt': '2025-01-01T00:00:00Z'},
      ]) {
        await expectLater(publish(1, config: config), throwsFormatException);
      }
      await expectLater(publish(1, notes: {'summary': '多\n行'}), throwsFormatException);
      await metadata.writeAsString(jsonEncode({'sha256': '0' * 64}));
      await expectLater(publish(1), throwsFormatException);
      expect(await catalog.exists(), isFalse);
    });

    test('续签拒绝回退、同版换包和伪升级，失败保留原目录', () async {
      final first = await publish(1, notes: {'semver': '2.0.0-rc.9'});
      Future<Uint8List> next(String version) => publish(2, previous: first, notes: {'semver': version});
      await expectLater(publish(1, previous: first, notes: {'semver': '2.0.0-rc.9'}), throwsFormatException);
      await expectLater(next('2.0.0'), throwsFormatException);
      await File('${source.path}/index.js').writeAsString('\n', mode: FileMode.append);
      await packAnimePlugin(source, file);
      await expectLater(next('2.0.0-rc.9'), throwsFormatException);
      await packAnimePlugin(await _source(root, version: 2), file);
      for (final version in ['2.0', '2.0.0-rc.8', '2.0.0-rc.9+build']) {
        await expectLater(next(version), throwsFormatException);
      }
      expect(await catalog.readAsBytes(), first);
      final updated = await next('2.0.0-rc.10');
      expect((await checkAnimeCatalog(updated, keys: [signer.trusted])).current[_id]!['version'], 2);
      await packAnimePlugin(await _source(root), file);
      await expectLater(publish(3, previous: updated, notes: {'semver': '3.0.0'}), throwsFormatException);
      expect(await catalog.readAsBytes(), updated);
    });

    test('暂时缺席仍保留最高版，早期吊销记录不能掩盖后来版本', () async {
      final first = await publish(1);
      final secondSource = await _source(root, version: 2);
      final second = await packAnimePlugin(secondSource, file);
      const notes = {'semver': '3.0.0'};
      final upgraded = await publish(
        2,
        previous: first,
        notes: notes,
        config: {
          'withdrawn': [
            {'id': _id, 'version': 1},
          ],
        },
      );
      await file.delete();
      await metadata.delete();
      final absent = await publish(3, previous: upgraded);
      final previous = await publish(4, previous: absent);
      expect((await checkAnimeCatalog(previous, keys: [signer.trusted])).current, isEmpty);
      await packAnimePlugin(await _source(root, version: 3), file);
      await expectLater(publish(5, previous: previous, notes: notes), throwsFormatException);
      final other = await _source(root, version: 2);
      await File('${other.path}/index.js').writeAsString('\n', mode: FileMode.append);
      await packAnimePlugin(other, file);
      await expectLater(publish(5, previous: previous, notes: notes), throwsFormatException);
      await packAnimePlugin(secondSource, file);
      final restored = await publish(5, previous: previous, notes: notes);
      final verified = await checkAnimeCatalog(restored, keys: [signer.trusted]);
      expect(verified.current[_id]!['sha256'], second.sha256);
    });

    test('已过期目录不可安装，但可作为同仓库续签的版本依据', () async {
      final keys = [signer.trusted];
      final previous = await publish(1);
      final original = await DeviceAnimeSignedVerifier(keys: keys).verify(previous);
      final data = jsonDecode(utf8.decode(original)) as Map<String, Object?>;
      data['expiresAt'] = '2025-01-02T00:00:00Z';
      final envelope = await sealSignedEnvelope(utf8.encode(jsonEncode(data)), SignedContent.animePlugin, [signer]);
      final expired = utf8.encode(jsonEncode(envelope));
      await catalog.writeAsBytes(expired);
      await expectLater(checkAnimeCatalog(expired, keys: keys), throwsFormatException);
      await expectLater(publish(2, previous: expired, config: {'repoId': 'other'}), throwsFormatException);
      final renewed = await publish(2, previous: expired);
      expect((await checkAnimeCatalog(renewed, keys: keys)).version, 2);
    });

    test('输出已有新版时拒绝首签或误用历史目录，撤回记录不回退', () async {
      final first = await publish(1);
      final latest = await publish(
        3,
        previous: first,
        config: {
          'withdrawn': [
            {'id': _id, 'version': 1},
          ],
        },
      );
      final other = await packAnimePlugin(await _source(root, version: 2), file);
      await expectLater(publish(4), throwsFormatException);
      await expectLater(publish(2, previous: first), throwsFormatException);
      await expectLater(publish(4, previous: first), throwsFormatException);
      expect(await catalog.readAsBytes(), latest);
      expect(await File('${output.path}/plugins/${other.sha256}.sxdanime').exists(), isFalse);
    });

    group('跨进程签发', () {
      late File key;

      setUp(() async {
        final random = Random.secure();
        final seed = List.generate(32, (_) => random.nextInt(256));
        const prefix = [0x30, 0x2e, 0x02, 0x01, 0x00, 0x30, 0x05, 0x06, 0x03, 0x2b, 0x65, 0x70, 0x04, 0x22, 0x04, 0x20];
        key = await File('${root.path}/test.pem').writeAsString(
          '-----BEGIN PRIVATE KEY-----\n${base64Encode([...prefix, ...seed])}\n-----END PRIVATE KEY-----\n',
        );
      });

      Future<List<String>> arguments(int version, {File? previous}) async {
        final config = await File('${root.path}/config-$version.json').writeAsString(
          jsonEncode({
            'repoId': _repo,
            'version': version,
            'baseUrl': _base,
            'publishedAt': _published,
            if (version == 3)
              'withdrawn': [
                {'id': _id, 'version': 1},
              ],
          }),
        );
        return [
          '--input',
          config.path,
          '--packages',
          packages.path,
          '--output',
          output.path,
          '--signing-key',
          key.path,
          '--third-party',
          '--key-id',
          'test-key',
          if (previous == null) '--first' else ...['--previous', previous.path],
        ];
      }

      Future<ProcessResult> sign(List<String> args) =>
          Process.run('dart', ['tool/anime_catalog.dart', ...args], environment: {'PUB_HOSTED_URL': 'https://pub.dev'});

      Future<void> expectBusy(List<String> args) async {
        final handle = await File('${output.path}/.catalog.lock').open(mode: FileMode.append);
        try {
          await handle.lock(FileLock.exclusive);
          final result = await sign(args);
          expect(result.exitCode, 1);
          expect(result.stderr, contains('无法独占签发目录'));
        } finally {
          await handle.close();
        }
      }

      test('另一进程持锁时首签和续签均不能落盘，释放后可签发', () async {
        final first = await arguments(1);
        await output.create();
        await expectBusy(first);
        expect(await catalog.exists(), isFalse);
        expect(await Directory('${output.path}/plugins').exists(), isFalse);
        await runAnimeCatalogCommand(first);
        final original = await catalog.readAsBytes();
        final second = await arguments(2, previous: catalog);
        await expectBusy(second);
        expect(await catalog.readAsBytes(), original);
        await runAnimeCatalogCommand(second);
        expect((await inspectAnimeCatalog(await catalog.readAsBytes())).catalog.version, 2);
      });

      test('同一快照并发续签只有一方提交，旧分支不能覆盖新版或丢失撤回', () async {
        await runAnimeCatalogCommand(await arguments(1));
        final first = await catalog.copy('${root.path}/previous.json');
        final second = await arguments(2, previous: first);
        final third = await arguments(3, previous: first);
        final results = await Future.wait([sign(second), sign(third)]);
        expect(results.map((result) => result.exitCode), unorderedEquals([0, 1]));
        final rejected = results.singleWhere((result) => result.exitCode == 1);
        expect(rejected.stderr, anyOf(contains('无法独占签发目录'), contains('--previous')));
        final winner = results.first.exitCode == 0 ? 2 : 3;
        final current = (await inspectAnimeCatalog(await catalog.readAsBytes())).catalog;
        expect(current.version, winner);
        if (winner == 2) await runAnimeCatalogCommand(await arguments(3, previous: catalog));
        final latest = await catalog.readAsBytes();
        expect((await inspectAnimeCatalog(latest)).catalog.plugins.single['withdrawn'], isTrue);
        await expectLater(runAnimeCatalogCommand(second), throwsFormatException);
        expect(await catalog.readAsBytes(), latest);
      });
    });

    test('仅含客户端整数版本的目录可以暂时省略扩展并重新收录', () async {
      final first = await publish(1);
      final payload = await DeviceAnimeSignedVerifier(keys: [signer.trusted]).verify(first);
      final data = jsonDecode(utf8.decode(payload)) as Map<String, Object?>;
      ((data['plugins'] as List<Object?>).single as Map<String, Object?>).remove('semver');
      final envelope = await sealSignedEnvelope(utf8.encode(jsonEncode(data)), SignedContent.animePlugin, [signer]);
      final old = utf8.encode(jsonEncode(envelope));
      await catalog.writeAsBytes(old);
      await file.delete();
      final skipped = await publish(2, previous: old);
      await packAnimePlugin(source, file);
      final restored = await publish(3, previous: skipped);
      expect((await checkAnimeCatalog(restored, keys: [signer.trusted])).current[_id]!['semver'], '1.0.0');
    });

    test('第三方续签拒绝多签信封，即便首个签名有效', () async {
      final first = await publish(1, thirdParty: true);
      final envelope = jsonDecode(utf8.decode(first)) as Map<String, Object?>;
      final signatures = envelope['signatures'] as List<Object?>;
      signatures.add(signatures.single);
      final duplicate = utf8.encode(jsonEncode(envelope));
      await catalog.writeAsBytes(duplicate);
      await expectLater(publish(2, previous: duplicate, thirdParty: true), unverified);
      expect(await catalog.readAsBytes(), duplicate);
    });

    test('第三方公钥声明与签名必须使用同一个 keyId', () async {
      final raw = await publish(1, thirdParty: true);
      final envelope = jsonDecode(utf8.decode(raw)) as Map<String, Object?>;
      envelope['signers'] = [
        {'keyId': 'other', 'publicKey': signer.trusted.publicKey},
      ];
      final changed = utf8.encode(jsonEncode(envelope));
      await expectLater(inspectAnimeCatalog(changed), unverified);
    });

    test('第三方目录拒绝换钥续签与篡改，客户端固定公钥安装后按续签目录吊销', () async {
      final first = await publish(1, thirdParty: true);
      final verified = await inspectAnimeCatalog(first);
      expect(verified.official, isFalse);
      expect(verified.signer.keyId, signer.trusted.keyId);
      expect(verified.signer.publicKey, signer.trusted.publicKey);
      await expectLater(checkAnimeCatalog(first), unverified);
      await expectLater(publish(2, previous: first, thirdParty: true, signingKey: await generate()), unverified);
      final envelope = jsonDecode(utf8.decode(first)) as Map<String, Object?>;
      final signed = envelope['signed'] as String;
      envelope['signed'] = '${signed.startsWith('A') ? 'B' : 'A'}${signed.substring(1)}';
      final tampered = utf8.encode(jsonEncode(envelope));
      await expectLater(inspectAnimeCatalog(tampered), unverified);
      await expectLater(publish(2, thirdParty: true, previous: tampered), unverified);
      expect(await catalog.readAsBytes(), first);

      final service = AnimeExtensionService(
        store: AnimePluginStore(Directory('${root.path}/workspace')),
        appBuild: 1,
        verify: const DeviceAnimeSignedVerifier().verify,
      );
      addTearDown(service.close);
      final pin = AnimeRepoKey(keyId: verified.signer.keyId, publicKey: verified.signer.publicKey);
      await service.refreshRepository(_repo, first, pinnedKey: pin);
      final item = (await service.catalog(_repo)).single;
      expect(item.sha256, plugin.sha256);
      final copy = await File('${output.path}/plugins/${item.sha256}.sxdanime').readAsBytes();
      await service.install(_repo, _id, bytes: copy);
      await service.setEnabled(_id, true);
      expect((await service.requireEnabled(_id)).package!.script, _script);

      final second = await publish(
        2,
        thirdParty: true,
        previous: first,
        config: {
          'withdrawn': [
            {'id': _id, 'version': 1},
          ],
        },
      );
      await service.refreshRepository(_repo, second);
      expect(await service.catalog(_repo), isEmpty);
      expect((await service.installed()).single.revoked, isTrue);
      await expectLater(service.requireEnabled(_id), throwsStateError);
      await packAnimePlugin(await _source(root, version: 2), file);
      final third = await publish(3, thirdParty: true, previous: second);
      final renewed = (await inspectAnimeCatalog(third)).catalog;
      expect(renewed.plugins.singleWhere((entry) => entry['withdrawn'] == true)['version'], 1);
      await service.refreshRepository(_repo, third);
      expect((await service.catalog(_repo)).single.version, 2);
    });
  });
}
