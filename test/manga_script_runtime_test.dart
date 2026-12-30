import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:superxd_qjs/superxd_qjs.dart';
import 'package:superxd/device/manga_signed_verifier.dart';
import 'package:superxd/device/signed_content.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_challenge.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/gateway/manga/manga_gateway_workspace.dart';
import 'package:superxd/gateway/manga/manga_remote_http.dart';
import 'package:superxd/gateway/manga/manga_script_arbiter.dart';
import 'package:superxd/local/manga_native_adapter.dart';
import 'package:superxd/local/manga_remote_vault.dart';

import 'content_signing_support.dart';
import 'edu_script_runtime_test.dart' as edu show run, source;
import 'manga_test_plugin_support.dart';

MangaSourceKey _key([int id = 0]) => MangaSourceKey(
  runtimeKind: MangaRuntimeKind.javascript,
  issuerOrInstance: 'test',
  packageId: 'example.test',
  stableKey: 'feed$id',
);
const _plan = '''
defineMangaSource({popular:(input,state)=>state ? {type:"Done",value:input.response.body} :
  {type:"NeedHttp",plan:input.plan,continuation:{next:true}}});
''';

MangaPluginPackage _package({
  int requests = 30,
  String stableId = 'feed',
  String pluginId = 'example.test',
  bool verifiedPluginHub = false,
  int windowMs = 10000,
  List<String> capabilities = const ['popular', 'pages', 'resolveImage', 'resolveLink'],
  String script = _plan,
  bool subdomains = false,
  String origin = 'https://example.com',
  List<Map<String, Object>>? network,
  List<Map<String, Object>> filters = const [],
  List<Map<String, Object>> preferences = const [],
  List<Map<String, Object>> extraRules = const [],
}) => MangaPluginPackage(
  manifest: MangaPluginManifest.decode({
    'id': pluginId,
    'name': '合成源',
    'version': '1.0.0',
    'apiVersion': 1,
    'license': 'MIT',
    'pacing': {'requests': requests, 'windowMs': windowMs},
    'network': network ?? [
      {
        'origin': origin,
        if (subdomains) 'includeSubdomains': true,
        'pathPrefix': '/feed',
        'methods': ['GET'],
        'purpose': 'metadata',
      },
      {
        'origin': origin,
        if (subdomains) 'includeSubdomains': true,
        'pathPrefix': '/pics',
        'methods': ['GET'],
        'purpose': 'image',
      },
      ...extraRules,
    ],
    'sources': [
      {
        'stableId': stableId,
        'name': '合成源',
        'language': 'zh',
        'rating': 'teen',
        'capabilities': capabilities,
        'filters': filters,
        'preferences': preferences,
      },
    ],
  }, verifiedPluginHubDigest: verifiedPluginHub ? 'a' * 64 : null),
  script: script,
  license: 'MIT',
  sha256: '',
  bytes: utf8.encode(script),
);

// 经签名目录安装，走工作区真实的绑定、授权、同步和释放路径。只替换传输。
Future<(MangaWorkspacePort, String)> _install({
  required String script,
  required List<String> capabilities,
  MockClientHandler? handler,
  DateTime Function()? now,
  int requests = 30,
  int windowMs = 10000,
  List<Map<String, Object>> filters = const [],
  List<Map<String, Object>> preferences = const [],
  List<Map<String, Object>> network = const [
    {'origin': 'https://api.example.com', 'pathPrefix': '/', 'methods': ['GET', 'POST'], 'purpose': 'metadata'},
  ],
}) async {
  final manifest = _package(
    capabilities: capabilities, script: script, network: network, requests: requests,
    windowMs: windowMs, filters: filters, preferences: preferences,
  ).manifest;
  final archive = Archive()
    ..add(ArchiveFile.string('manifest.json', jsonEncode(manifest.toJson())))
    ..add(ArchiveFile.string('index.js', script))
    ..add(ArchiveFile.string('LICENSE', manifest.license));
  final bytes = ZipEncoder().encode(archive);
  final repo = Uri.https('repo.example.com', '/catalog.json');
  final package = repo.resolve('plugin.sxdmanga');
  final keys = await TestSigning.create();
  final envelope = await keys.seal({
    'format': 1,
    'version': 1,
    'publishedAt': '2025-01-01T00:00:00Z',
    'plugins': [{
      'id': manifest.id, 'name': manifest.name, 'version': manifest.version.toString(),
      'url': package.toString(), 'sha256': sha256.convert(bytes).toString(), 'size': bytes.length,
    }],
  }, SignedContent.mangaPlugin, [keys.offline]);
  final root = await Directory.systemTemp.createTemp('manga-script-');
  addTearDown(() => root.delete(recursive: true));
  final workspace = await openMangaGatewayWorkspace(
    root,
    now: now,
    network: const OnlineNetworkPolicy(),
    vault: MemoryMangaRemoteVault(),
    envelopeVerifier: DeviceMangaSignedVerifier(keys: keys.keys),
    client: MockClient((request) async {
      if (request.url == repo) return http.Response.bytes(utf8.encode(jsonEncode(envelope)), 200);
      if (request.url == package) return http.Response.bytes(bytes, 200);
      if (handler == null) fail('不应请求图源');
      return handler(request);
    }),
  );
  addTearDown(workspace.close);
  await workspace.addExtensionRepo(repo, consent: true);
  await workspace.installPlugin((await workspace.extensionRepos()).single.id, manifest.id);
  await workspace.setPluginEnabled(manifest.id, true);
  return (workspace, manifest.sources.single.instanceId);
}

class _Local implements NetworkPolicy {
  _Local({this.denied});
  final NetworkService? denied;
  @override
  bool allows(NetworkService service) => service != denied && networkModeAllows(NetworkMode.local, service);
}

Matcher _error(MangaErrorCode code) => throwsA(isA<MangaRemoteException>().having((e) => e.code, 'code', code));

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  test('粘贴链接仅交给授权元数据站点，回传书键后核对详情，关键词照常搜索', () async {
    final (workspace, id) = await _install(
      network: [
        {
          'origin': 'https://books.example.com', 'includeSubdomains': true,
          'pathPrefix': '/api', 'methods': ['GET'], 'purpose': 'metadata',
        },
        {'origin': 'https://cdn.example.com', 'pathPrefix': '/', 'methods': ['GET'], 'purpose': 'image'},
      ],
      preferences: [
        {'id': 'language', 'type': 'text', 'label': '语言', 'defaultValue': '中文'},
      ],
      capabilities: ['search', 'details', 'resolveLink'],
      script: '''
const done = value => ({type:'Done', value});
defineMangaSource({
  resolveLink: input => {
    const key = input.url.split('/').pop();
    if (key === 'missing') return done(null);
    if (key === 'invalid') return done({mangaKey:'invalid/key'});
    if (key === 'ambiguous') return done({key:'a', mangaKey:'b'});
    if (key === 'author') return done({items:[{key:'42', title:input.cursor || '作品'}], nextCursor:'p2'});
    if (key === 'alias') return done({key:'42'});
    if (key === 'string') return done('42');
    return done({mangaKey:key});
  },
  details: input => done({key:input.mangaKey === 'mismatch' ? 'other' : input.mangaKey,
                          title:input.preferences.language + input.mangaKey}),
  search: input => done({items:[{key:'search', title:'关键词'}]}),
});
''',
    );
    const base = 'https://books.example.com/comic';
    Future<MangaRemoteCatalogPage> browse(String query) => workspace.browseSource(id, query: query);
    for (final query in [
      '  $base/42  ', '$base/alias', '$base/string', 'HTTPS://a.books.example.com:443/comic/42',
    ]) {
      final page = await browse(query);
      expect(page.items.single.id, '42');
      expect(page.items.single.title, '中文42');
      expect(page.nextCursor, isNull);
    }
    expect((await browse('合成')).items.single.id, 'search');
    final catalog = await browse('$base/author');
    expect(catalog.nextCursor, 'p2');
    expect(catalog.items.single.title, '作品');
    expect((await workspace.browseSource(id, query: '$base/author', cursor: 'p2')).items.single.title, 'p2');
    for (final value in ['invalid', 'ambiguous', 'mismatch']) {
      await expectLater(browse('$base/$value'), _error(MangaErrorCode.corrupt));
    }
    for (final query in [
      '$base/missing', 'https://example.invalid/42', 'http://books.example.com/42',
      'https://reader@books.example.com/42', 'https://@books.example.com/42',
      'https://books.example.com:8443/42', 'https://badbooks.example.com/42',
      'https://cdn.example.com/42', 'https://books.example.com.example.invalid/42',
      'https://[example.invalid', 'https:///example.invalid',
    ]) {
      final hit = (await workspace.aggregateSearch(query, instanceIds: {id})).single;
      expect(hit.error, isNull);
      expect(hit.items, isEmpty);
    }
  });

  test('未声明链接解析不降级到搜索，未声明详情时使用书键', () async {
    const url = 'https://api.example.com/comic/42';
    final (searchOnly, searchId) = await _install(
      capabilities: ['search'],
      script: "defineMangaSource({search: () => ({type:'Fail', code:'corrupt'})});",
    );
    expect((await searchOnly.browseSource(searchId, query: url)).items, isEmpty);
    final (links, id) = await _install(
      capabilities: ['resolveLink'],
      script: "defineMangaSource({resolveLink: input => ({type:'Done', value:input.url.split('/').pop()})});",
    );
    await links.saveRemoteServer(MangaRemoteServerConfig(
      instanceId: 'library', kind: MangaRemoteKind.komga, displayName: '合成书库',
      origin: Uri.https('library.example.com'),
    ));
    final hits = await links.aggregateSearch(url);
    expect(hits.map((hit) => hit.source.kind), containsAll(MangaRuntimeKind.values));
    for (final hit in hits) {
      expect(hit.error, isNull);
      expect(hit.items, hit.source.instanceId == id ? hasLength(1) : isEmpty);
    }
    final item = (await links.browseSource(id, query: url)).items.single;
    expect(item.id, '42');
    expect(item.title, '42');
    expect((await links.browseSource(id, query: 'https://sub.api.example.com/42')).items, isEmpty);
  });

  test('单书同步在详情与章节间只取一次同一 GET，下一次同步重新获取', () async {
    const url = 'https://api.example.com/comic/42';
    var calls = 0;
    final (workspace, id) = await _install(
      capabilities: ['details', 'chapters'],
      requests: 2,
      windowMs: 60000,
      handler: (request) async {
        expect(request.method, 'GET');
        expect(request.url.toString(), url);
        return http.Response('v${++calls}', 200);
      },
      script: '''
const get = headers => ({type:'NeedHttp',plan:{method:'GET',uri:'$url',headers},continuation:true});
defineMangaSource({
  details:(input,state) => state ? {type:'Done',value:{key:input.mangaKey,title:'书'+input.response.body}}
    : get({Accept:'text/plain','Accept-Language':'zh'}),
  chapters:(input,state) => state ? {type:'Done',value:[{key:'first',title:'章'+input.response.body}]}
    : get({'accept-language':'zh',accept:'text/plain'})
});
''',
    );
    const item = MangaRemoteMangaItem(id: '42', title: '书');
    for (var revision = 1; revision <= 2; revision++) {
      final mangaId = await workspace.syncSourceManga(id, item);
      expect(calls, revision);
      expect((await workspace.manga(mangaId))!.title, '书v$revision');
      expect((await workspace.chapters(mangaId)).single.name, '章v$revision');
    }
    await expectLater(workspace.syncSourceManga(id, item), _error(MangaErrorCode.rateLimited));
    expect(calls, 2);
  });

  test('单书缓存区分地址、请求头值和响应编码，拒绝越权与错误请求，不复用 POST 或跳转', () async {
    const url = 'https://example.com/feed/42';
    final pkg = _package(
      capabilities: ['chapters'],
      script: _plan.replaceFirst('popular', 'chapters'),
      extraRules: const [
        {'origin': 'https://example.com', 'pathPrefix': '/feed', 'methods': ['POST'], 'purpose': 'metadata'},
      ],
    );
    var calls = 0;
    final exec = MangaScriptExecutor(
      network: _Local(),
      client: MockClient((request) async {
        calls++;
        if (request.url.path.endsWith('/jump')) return http.Response('', 302, headers: {'location': url});
        return http.Response('v$calls', 200);
      }),
    );
    addTearDown(exec.close);
    final source = pkg.manifest.sources.single;
    final request = mangaLocalRequest(MangaPurpose.browse);
    final cache = MangaSnapshotCache(request, source.instanceId);
    addTearDown(cache.dispose);
    Future<Object?> run({
      String uri = url,
      String method = 'GET',
      String encoding = 'utf-8',
      Map<String, String> headers = const {'Accept-Language': 'zh'},
      String? body,
      MangaPluginPackage? package,
    }) {
      final target = package ?? pkg;
      return exec.execute(request, target, target.manifest.sources.single, 'chapters', {
        'plan': {'method': method, 'uri': uri, 'headers': headers, 'responseEncoding': encoding, 'body': body},
      }, cache: cache);
    }
    expect(await run(), 'v1');
    expect(await run(headers: {'accept-language': 'zh'}), 'v1');
    expect(await run(headers: {'accept-language': 'ZH'}), 'v2');
    expect(await run(encoding: 'latin1'), 'v3');
    expect(await run(uri: '$url?lang=zh'), 'v4');
    expect(await run(method: 'POST'), 'v5');
    expect(await run(method: 'POST'), 'v6');
    expect(await run(uri: '$url/jump'), 'v8');
    expect(await run(uri: '$url/jump'), 'v10');
    await expectLater(run(body: 'unexpected'), _error(MangaErrorCode.restricted));
    await expectLater(run(headers: {'Accept-Language': 'zh', 'accept-language': 'zh'}), _error(MangaErrorCode.restricted));
    final other = _package(origin: 'https://api.example.com', capabilities: ['chapters'], script: pkg.script);
    await expectLater(run(package: other), _error(MangaErrorCode.restricted));
    expect(calls, 10);
  });

  test('脚本可从超过 2 MiB 的目录响应中提取小结果', () async {
    final pkg = _package(script: _plan.replaceFirst('input.response.body', 'input.response.body.length'));
    const size = (2 << 20) + 1;
    final exec = MangaScriptExecutor(
      network: const OnlineNetworkPolicy(),
      client: MockClient((_) async => http.Response('a' * size, 200)),
    );
    addTearDown(exec.close);
    expect(await exec.execute(mangaLocalRequest(MangaPurpose.browse), pkg, pkg.manifest.sources.single, 'popular', {
      'plan': {'method': 'GET', 'uri': 'https://example.com/feed/42'},
    }), size);
  });

  test('单书 GET 失败、验证页、过大和限流响应不进缓存，成功后仅同一请求可复用', () async {
    final pkg = _package();
    final source = pkg.manifest.sources.single;
    var now = DateTime.utc(2026);
    var calls = 0;
    final exec = MangaScriptExecutor(
      network: const OnlineNetworkPolicy(),
      now: () => now,
      client: MockClient((_) async => switch (++calls) {
        1 => http.Response('', 500),
        2 => http.Response('', 200, headers: {'cf-mitigated': 'challenge'}),
        3 => http.Response.bytes(Uint8List(MangaRemoteHttp.metadataLimit + 1), 200),
        4 => http.Response('', 429, headers: {'retry-after': '5'}),
        _ => http.Response('v$calls', 200),
      }),
    );
    addTearDown(exec.close);
    final request = mangaLocalRequest(MangaPurpose.browse);
    final cache = MangaSnapshotCache(request, source.instanceId);
    addTearDown(cache.dispose);
    Future<Object?> run(MangaRequest current) => exec.execute(current, pkg, source, 'popular', {
      'plan': {'method': 'GET', 'uri': 'https://example.com/feed/42'},
    }, cache: cache);
    await expectLater(run(request), _error(MangaErrorCode.network));
    await expectLater(run(request), _error(MangaErrorCode.challengeRequired));
    await expectLater(run(request), _error(MangaErrorCode.budgetExceeded));
    await expectLater(run(request), _error(MangaErrorCode.rateLimited));
    now = now.add(const Duration(seconds: 5));
    expect(await run(request), 'v5');
    expect(await run(request), 'v5');
    expect(await run(mangaLocalRequest(MangaPurpose.browse)), 'v6');
    expect(calls, 6);
  });

  group('动态筛选', () {
    const manifestFilters = [
      {'id': 'genre', 'label': '题材', 'type': 'select', 'options': ['all']},
    ];
    const script = '''
defineMangaSource({
  filters: (input, state) => state
    ? {type: 'Done', value: JSON.parse(input.response.body)}
    : {type: 'NeedHttp', continuation: true,
       plan: {method: 'GET', uri: 'https://api.example.com/filters/' + (input.preferences.region || 'default')}},
  search: input => ({type: 'Done', value: {items: [{key: 'book', title: input.filters.genre || 'none'}]}}),
});
''';
    http.Response success(String code) => http.Response.bytes(utf8.encode(jsonEncode([
      {
        'id': 'genre', 'type': 'select', 'options': [code],
        'optionLabels': {code: '冒险'}, 'hint': '选择题材',
      },
      {'id': 'extra', 'type': 'toggle'},
    ])), 200);

    test('仅主动打开才取，按偏好隔离并合并并发，六小时整刷新，校验兼容清单', () async {
      var now = DateTime.utc(2026);
      final paths = <String>[];
      final (workspace, id) = await _install(
        script: script,
        capabilities: ['filters', 'search'],
        now: () => now,
        filters: manifestFilters,
        preferences: [
          {'id': 'region', 'label': '分区', 'type': 'text', 'defaultValue': 'a'},
        ],
        handler: (request) async {
          paths.add(request.url.path);
          return success('g${paths.length}');
        },
      );
      final hit = (await workspace.aggregateSearch('合成', instanceIds: {id})).single;
      expect(hit.items.single.title, 'none');
      expect(hit.source.dynamicFilters, isTrue);
      Future<MangaRemoteCatalogPage> search(String value) =>
          workspace.browseSource(id, query: '合成', filters: {'genre': value});
      await expectLater(search('g1'), _error(MangaErrorCode.corrupt));
      expect(paths, isEmpty);
      final opened = await Future.wait([workspace.sourceFilters(id), workspace.sourceFilters(id)]);
      expect(opened.first.first.label, '题材');
      expect(opened.first.first.labelOf('g1'), '冒险');
      expect(opened.first.first.hint, '选择题材');
      expect(opened.last.last.label, 'extra');
      expect((await search('g1')).items.single.title, 'g1');
      expect((await search('all')).items.single.title, 'all');
      await expectLater(search('冒险'), _error(MangaErrorCode.corrupt));
      await expectLater(workspace.browseSource(id, filters: {'unknown': 'all'}), _error(MangaErrorCode.corrupt));
      now = now.add(const Duration(hours: 6) - const Duration(seconds: 1));
      expect((await workspace.sourceFilters(id)).first.options, ['g1']);
      expect(paths, ['/filters/a']);
      now = now.add(const Duration(seconds: 1));
      expect((await workspace.sourceFilters(id)).first.options, ['g2']);
      await expectLater(search('g1'), _error(MangaErrorCode.corrupt));
      await workspace.saveSourcePreferences(id, {'region': 'b'});
      await expectLater(search('g2'), _error(MangaErrorCode.corrupt));
      expect((await workspace.sourceFilters(id)).first.options, ['g3']);
      expect(paths, ['/filters/a', '/filters/a', '/filters/b']);
    });

    test('非法返回回退清单或保留旧值，分别遵守三十秒和 Retry-After', () async {
      var now = DateTime.utc(2026);
      var calls = 0;
      final (workspace, id) = await _install(
        script: script,
        capabilities: ['filters', 'search'],
        now: () => now,
        filters: manifestFilters,
        handler: (_) async => switch (++calls) {
          1 => http.Response('[{"id":"genre","type":"select","options":["g"],"optionLabels":{"x":"X"}}]', 200),
          3 => http.Response(jsonEncode(List.generate(17, (i) => {'id': 'f$i', 'type': 'toggle'})), 200),
          4 => http.Response('', 429, headers: {'retry-after': '55'}),
          _ => success('g$calls'),
        },
      );
      Future<String> code(Duration elapsed) async {
        now = now.add(elapsed);
        return (await workspace.sourceFilters(id)).first.options.single;
      }
      expect(await code(Duration.zero), 'all');
      expect(await code(const Duration(seconds: 29)), 'all');
      expect(calls, 1);
      expect(await code(const Duration(seconds: 1)), 'g2');
      expect(await code(const Duration(hours: 6)), 'g2');
      expect(calls, 3);
      expect(await code(const Duration(seconds: 30)), 'g2');
      expect(calls, 4);
      expect(await code(const Duration(seconds: 54)), 'g2');
      final page = await workspace.browseSource(id, query: '合成', filters: {'genre': 'g2'});
      expect(page.items.single.title, 'g2');
      expect(await code(const Duration(seconds: 1)), 'g5');
      expect(calls, 5);
    });

    test('取消在途请求不触发退避，下次打开可以立即取回', () async {
      final cancel = Completer<void>();
      final started = Completer<void>();
      var calls = 0;
      final (workspace, id) = await _install(
        script: script,
        capabilities: ['filters'],
        handler: (_) async {
          if (++calls == 1) {
            started.complete();
            await cancel.future;
            await Future<void>.delayed(Duration.zero);
          }
          return success('g$calls');
        },
      );
      final pending = expectLater(workspace.sourceFilters(id, cancel: cancel.future), _error(MangaErrorCode.cancelled));
      await started.future;
      cancel.complete();
      await pending;
      expect((await workspace.sourceFilters(id)).first.options, ['g2']);
    });
  });

  test('宿主读取 Next.js 页面数据与跨块 Flight 字符串，保留转义和嵌套结构', () async {
    final arbiter = QuickJsMangaScriptArbiter(r'''
defineMangaSource({popular: input => ({type:'Done', value:__extractNextJs(input.html)})});
''');
    addTearDown(arbiter.close);
    Future<Object?> extract(String html) async {
      final result = await arbiter.step(
        mangaLocalRequest(MangaPurpose.browse), _key(), 'popular', inputJson: jsonEncode({'html': html}),
      );
      return jsonDecode((result as Done).value);
    }

    expect(await extract(r'''
<script data-id="__NEXT_DATA__">{"unexpected":1}</script>
<script type="application/json" id = '__NEXT_DATA__'>
  {"props":{"data":[1,{"title":"\u76ee\u5f55"}]}}
</script>
<script>self.__next_f.push([0]);self.__next_f.push([1,"a1:{\"key\":\"a\\\"b]}\",\"data\":[1,"]);
self.__next_f.push([1, "{\"title\":\"\u5408\u6210\"}]}\n2:[\"B\",{\"items\":[]}]\n"])</script>
<script>self.__next_f.push([1,'{"raw":"it\'s ok"}'])</script>
'''), [
      {'props': {'data': [1, {'title': '目录'}]}},
      {'key': 'a"b]}', 'data': [1, {'title': '合成'}]},
      ['B', {'items': <Object?>[]}],
      {'raw': "it's ok"},
    ]);
    expect(await extract('<script id="__NEXT_DATA__">[]</script>'), isEmpty);
    expect(await extract(r'''
<script id="__NEXT_DATA__">{"bad":}</script>
<script>
  self.__next_f.push([1,"bad\q"]);
  self.__next_f.push([1,"1:{bad}\n2:{\"broken\":\n3:{\x22ok\x22:true}\n"]);
  self.__next_f.push([1,"{}" + "never evaluate"]);
</script>
'''), [{'ok': true}]);
  });

  test('Next.js 提取限制结果数量、嵌套深度和单次输入字节数', () async {
    final arbiter = QuickJsMangaScriptArbiter(r'''
defineMangaSource({
  popular: () => {
    const text = '['.repeat(65) + ']'.repeat(65) + '{"ok":1}'.repeat(200);
    const chunks = __extractNextJs('self.__next_f.push([1,' + JSON.stringify(text) + '])');
    return {type:'Done', value:[chunks.length, chunks[0]]};
  },
  latest: () => {
    try { __extractNextJs('图'.repeat(700000)); } catch {}
    return {type:'Done', value:1};
  }
});
''');
    addTearDown(arbiter.close);
    Future<MangaScriptStepResult> run(String method) =>
        arbiter.step(mangaLocalRequest(MangaPurpose.browse), _key(), method, inputJson: '{}');
    expect(jsonDecode((await run('popular') as Done).value), [128, {'ok': 1}]);
    expect((await run('latest') as Fail).code, MangaErrorCode.budgetExceeded);
  });

  test('getPageList 和 pages 共用权限，旧地址与逐页重组声明可混排', () async {
    final exec = MangaScriptExecutor(network: _Local());
    addTearDown(exec.close);
    const url = 'https://example.com/pics/p';
    const script = '''
defineMangaSource({getPageList:() => ({type:'Done', value:[
  '$url',
  {url:'$url', descramble:{mode:'grid', rows:2, cols:2, order:[1,2,0,3], mapping:'srcToDest',
    transform:['none','flipH','rot90','rot180'], remainder:'includeInLast'}},
  {uri:'$url', descramble:{mode:'stripHorizontal', seedShuffle:{algorithm:'md5Strip',seed:'sample',sliceCount:3}}}
]})});
''';
    final package = _package(script: script);
    final manifest = package.manifest;
    final result = await exec.execute(mangaLocalRequest(MangaPurpose.read), package, manifest.sources.single, 'pages', {});
    final pages = (result as List<Object?>).map(manifest.decodePage).toList();
    expect(pages.map((item) => item.uri), everyElement(Uri.parse(url)));
    expect(pages.first.descramble, isNull);
    final grid = pages[1].descramble!;
    expect(grid.order, [1, 2, 0, 3]);
    expect(grid.mapping, MangaImageMapping.srcToDest);
    expect(grid.remainder, MangaImageRemainder.includeInLast);
    expect(grid.transforms[2], MangaImageTransform.rot90);
    expect(() => grid.order![0] = 0, throwsUnsupportedError);
    expect(() => grid.transforms.clear(), throwsUnsupportedError);
    final strip = pages[2].descramble!;
    expect(strip.slices, 3);
    expect(strip.seedShuffle!.algorithm, MangaShuffleAlgorithm.md5Strip);
    expect(jsonEncode(strip.toJson(forStorage: true)), isNot(contains('sample')));
    for (final layout in [grid, strip]) {
      expect(MangaImageDescrambleSpec.fromJson(jsonDecode(jsonEncode(layout))).toJson(), layout.toJson());
    }
    String revision(MangaRemotePageItem item) => mangaRemoteRevision('a', 'b', 'c', [item]);
    expect(pages.map(revision).toSet(), hasLength(3));
    expect(revision(manifest.decodePage('$url?signature=short')), revision(pages.first));
    expect(() => manifest.decodePage({'url': 'https://example.com/feed/p', 'descramble': grid.toJson()}),
        _error(MangaErrorCode.restricted));
  });

  test('包子图床从首图核对书、卷和章号，动态解析和后续各页不可换目录', () async {
    const cdn = 'https://s2.bzcdn.net';
    const page = '$cdn/scomic/demo/0/12-a/1.jpg';
    const other = '$cdn/scomic/other/0/12-a/1.jpg';
    final executor = MangaScriptExecutor(network: const OnlineNetworkPolicy());
    addTearDown(executor.close);
    final indirect = _package(extraRules: [
      {'origin': cdn, 'pathPrefix': '/', 'methods': ['GET'], 'purpose': 'image'},
    ]).manifest;
    final pageRef = decodeMangaScriptPages(indirect, ['https://example.com/pics/ref'],
        source: indirect.sources.single, mangaKey: 'demo', chapterKey: '123').single;
    expect(pageRef.guardRevision, isNotEmpty);
    expect(() => indirect.decodePage(other, owner: pageRef.owner), _error(MangaErrorCode.corrupt));
    for (final verified in [false, true]) {
      final package = _package(
        stableId: 'baozimanhua',
        pluginId: 'community.zh.baozimanhua',
        verifiedPluginHub: verified,
        extraRules: [
          {'origin': cdn, 'pathPrefix': '/', 'methods': ['GET'], 'purpose': 'image'},
        ],
        script: "defineMangaSource({resolveImage:()=>({type:'Done',value:'$other'})});",
      );
      final manifest = package.manifest;
      final source = manifest.sources.single;
      List<MangaRemotePageItem> pages(List<Object> raw) => decodeMangaScriptPages(
        manifest, raw, source: source, mangaKey: 'demo', chapterKey: '0_11',
      );
      final valid = pages([page, page.replaceFirst('1.jpg', '2.jpg')]);
      expect(valid.every((item) => item.guarded), isTrue);
      for (final invalid in [
        [other], [page, other], ['$cdn/cover/demo.jpg'], [page.replaceFirst('/demo/', '/demo-next/')],
        [page.replaceFirst('12-a', '13-b')], [page.replaceFirst('12-a', '120-a')],
        [page.replaceFirst('/0/', '/1/')], [page, page.replaceFirst('12-a', '12-b')],
        [page, page.replaceFirst('12-a', '13-b')], [{'url': page, 'chapterKey': '0_12'}],
        [{'url': page.replaceFirst('12-a', '13-b'), 'mangaKey': 'demo', 'chapterKey': '0_11'}],
      ]) {
        expect(() => pages(invalid), _error(MangaErrorCode.corrupt));
      }
      expect(() => decodeMangaScriptPages(manifest, [page], source: source, mangaKey: 'demo', chapterKey: '123'),
          _error(MangaErrorCode.corrupt));
      await expectLater(executor.resolveImage(mangaLocalRequest(MangaPurpose.read), package, source, valid.first),
          _error(MangaErrorCode.corrupt));
    }
  });

  test('未核验的同名扩展和其他包内同名图源不套用漫画之家或包子的规则', () {
    for (final stableId in ['manhuazhijia', 'baozimanhua']) {
      for (final (pluginId, verified) in [('community.zh.$stableId', false), ('example.test', true)]) {
        final manifest = _package(pluginId: pluginId, stableId: stableId, verifiedPluginHub: verified).manifest;
        final page = decodeMangaScriptPages(manifest, ['https://example.com/pics/1.jpg'],
            source: manifest.sources.single, mangaKey: 'demo', chapterKey: '123').single;
        expect(page.guarded, isFalse);
        expect(page.guardRevision, isEmpty);
      }
    }
  });

  group('漫画之家', () {
    const origin = 'https://www.manhuazhijia.cc';
    const cdn = 'https://s2.bzcdn.net';
    const page = '$cdn/scomic/tide-demo/0/0-abc/10.jpg';
    const other = '$cdn/scomic/tide-demo/0/1-xyz/10.jpg';
    const cover = '<img src="https://static-tw.baozimh.com/cover/tide-demo.jpg">';
    const valid = '<a href="/comic/tide-1">$cover</a>'
        '<div id="reader-container"><img class="manga-img" data-src="$page"></div>';
    late String body;
    late MangaScriptExecutor executor;
    setUp(() {
      body = valid;
      executor = MangaScriptExecutor(
        network: const OnlineNetworkPolicy(),
        client: MockClient((request) async => http.Response(body, 200)),
      );
      addTearDown(executor.close);
    });
    MangaPluginPackage plugin(String address, {String chapter = '1'}) => _package(
      pluginId: 'community.zh.manhuazhijia',
      stableId: 'manhuazhijia',
      verifiedPluginHub: true,
      network: [
        {'origin': origin, 'pathPrefix': '/chapter', 'methods': ['GET'], 'purpose': 'metadata'},
        {'origin': cdn, 'pathPrefix': '/', 'methods': ['GET'], 'purpose': 'image'},
      ],
      script: '''
defineMangaSource({
  pages: (input, state) => state ? {type:'Done', value:['$address']}
    : {type:'NeedHttp', plan:{method:'GET',uri:'$origin/chapter/$chapter'}, continuation:{ok:true}},
  resolveImage: () => ({type:'Done',value:'$other'})
});
''',
    );
    Future<List<MangaRemotePageItem>> load(MangaPluginPackage package, {String book = 'tide-1', String chapter = '1'}) =>
        executor.pages(mangaLocalRequest(MangaPurpose.read), package, package.manifest.sources.single, book, chapter);

    test('仅采信实际章节 GET 的书章、同书回链别名与正文目录，拒绝脚本首图自证', () async {
      final package = plugin(page);
      final manifest = package.manifest;
      final source = manifest.sources.single;
      final verified = (await load(package)).single;
      expect(verified.uri.toString(), page);
      body = valid.replaceFirst('tide-demo.jpg', 'tide-demo.jpg?w=180&h=270&q=90');
      expect((await load(package)).single.uri.toString(), page);
      await expectLater(executor.resolveImage(mangaLocalRequest(MangaPurpose.read), package, source, verified),
          _error(MangaErrorCode.corrupt));
      expect(() => decodeMangaScriptPages(manifest, [page], source: source, mangaKey: 'tide-1', chapterKey: '1'),
          _error(MangaErrorCode.corrupt));
      await expectLater(load(plugin(other)), _error(MangaErrorCode.corrupt));
      await expectLater(load(plugin(page, chapter: '2')), _error(MangaErrorCode.corrupt));
      for (final invalid in [
        valid.replaceFirst(cover, '') + cover,
        valid.replaceFirst('/comic/tide-1', '/comic/other'),
        valid.replaceFirst('id="reader-container"', 'id="reader-container" data-chapter-id="2"'),
        valid.replaceFirst('tide-demo.jpg', 'tide.jpg'),
        valid.replaceFirst('tide-demo.jpg', 'tide-demo.jpg?bogus=1'),
        valid.replaceFirst('tide-demo.jpg', 'tide-demo.jpg?w=180&h=270&q=9999'),
        valid.replaceFirst('</div>', '<img class="manga-img" src="$other"></div>'),
      ]) {
        body = invalid;
        await expectLater(load(package), _error(MangaErrorCode.corrupt));
      }

      const exact = '$cdn/scomic/light/0/6-demo/1.jpg';
      const numeric = '<a href="/comic/42"></a><div id="reader-container" data-chapter-id="59">'
          '<img class="manga-img" src="$exact"></div>';
      Future<List<MangaRemotePageItem>> read(String address) =>
          load(plugin(address, chapter: '59'), book: 'light', chapter: '59');
      body = numeric;
      expect((await read(exact)).single.uri.toString(), exact);
      for (final invalid in [
        numeric.replaceFirst('/comic/42', '/comic/166026'),
        numeric.replaceFirst('data-chapter-id="59"', ''),
        numeric.replaceFirst('/light/', '/light-unknown/'),
      ]) {
        body = invalid;
        final address = invalid.contains('light-unknown') ? exact.replaceFirst('/light/', '/light-unknown/') : exact;
        await expectLater(read(address), _error(MangaErrorCode.corrupt));
      }
    });

    Future<void> checkReader(
      String book,
      String back, {
      String? chapter = '59',
      List<String> covers = const [],
      String? directory,
      required bool accepted,
    }) async {
      final address = '$cdn/scomic/${directory ?? book}/0/6-demo/1.jpg';
      final images = covers.map((slug) => '<img src="https://static-tw.baozimh.com/cover/$slug.jpg">').join();
      final attribute = chapter == null ? '' : ' data-chapter-id="$chapter"';
      body = '<a href="/comic/$back">$images</a><div id="reader-container"$attribute>'
          '<img class="manga-img" src="$address"></div>';
      final result = load(plugin(address, chapter: '59'), book: book, chapter: '59');
      final reason = 'book=$book back=$back chapter=$chapter covers=$covers directory=$directory';
      if (accepted) {
        expect((await result).single.uri.toString(), address, reason: reason);
      } else {
        await expectLater(result, _error(MangaErrorCode.corrupt), reason: reason);
      }
    }

    test('未绑定的纯数字同键都须同章，跨键只接受非数字书键到规范正整数回链', () async {
      for (final digits in ['42', '0', '0042', '12345678901234567890']) {
        await checkReader(digits, digits, chapter: null, accepted: false);
        await checkReader(digits, digits, accepted: true);
        await checkReader(digits, '7', accepted: false);
        if (digits != '42') await checkReader('light', digits, accepted: false);
      }
      await checkReader('light', '1234567890123456789', accepted: true);
      await checkReader('light', '42', chapter: '60', accepted: false);
      await checkReader('42', '42', chapter: null, covers: ['light'], directory: 'light', accepted: false);
      await checkReader('42', '42', covers: ['light'], directory: 'light', accepted: true);
      await checkReader('light', '42', covers: ['light-demo'], directory: 'light-demo', accepted: false);
    });

    const id = '166026';
    const key = 'zaichaoshihoumenxiyandeerren';
    const slug = '$key-dizhu';

    test('已绑定的数字、书键和完整别名可相互回链，仍拒绝错章与其他目录', () async {
      for (final (book, back, directory) in [(id, key, slug), (key, slug, key), (slug, id, key)]) {
        await checkReader(book, back, chapter: null, covers: [slug], directory: directory, accepted: true);
        await checkReader(book, back, chapter: '60', directory: directory, accepted: false);
        await checkReader(book, back, directory: '$slug-other', accepted: false);
      }
      await checkReader(slug, '42', accepted: false);
      await checkReader('light', slug, accepted: false);
    });

    test('未绑定书不能借已知作品的封面，跨键与多图也须检查回链内全部封面', () async {
      for (final known in [id, key, slug]) {
        await checkReader('42', '42', covers: [known], directory: known, accepted: false);
        await checkReader('light', '42', covers: [known], accepted: false);
        await checkReader('light', 'light', covers: [known, 'light'], accepted: false);
        await checkReader('light', '42', covers: ['light', known], accepted: false);
      }
      await checkReader('light', '42', covers: ['light', 'demo'], accepted: true);
      await checkReader('light', 'light', covers: ['demo', 'light'], directory: 'demo', accepted: false);
    });
  });

  test('正文跳转串书或同书换章即拒绝，不缓存、不重试或发布离线章', () async {
    const host = 'https://s1.baozicdn.com';
    var reads = 0;
    final (workspace, id) = await _install(
      capabilities: ['chapters', 'pages'],
      network: [
        {'origin': host, 'pathPrefix': '/', 'methods': ['GET'], 'purpose': 'image'},
      ],
      script: '''
defineMangaSource({
  chapters: () => ({type:'Done', value:[{key:'0_0',title:'第一话'}]}),
  pages: () => ({type:'Done',value:['$host/scomic/demo/0/1/1.jpg']})
});
''',
      handler: (request) async {
        expect(request.url.path, '/scomic/demo/0/1/1.jpg');
        reads++;
        return http.Response('', 302, headers: {
          'location': reads == 1 ? '$host/scomic/other/0/1/1.jpg' : '$host/scomic/demo/0/2/1.jpg',
        });
      },
    );
    final book = await workspace.syncSourceManga(id, const MangaRemoteMangaItem(id: 'demo', title: '合成漫画'));
    final chapter = (await workspace.chapters(book)).single.id;
    for (var i = 0; i < 2; i++) {
      await expectLater(workspace.openReaderPage(chapter, 0, mangaLocalRequest(MangaPurpose.read)),
          _error(MangaErrorCode.corrupt));
    }
    final failed = workspace.watchDownloads().firstWhere((tasks) => tasks.any((t) => !t.running));
    await workspace.enqueueDownloads([chapter]);
    final result = (await failed.timeout(const Duration(seconds: 10))).single;
    expect(result.failureReason, MangaDownloadFailureReason.corrupt);
    expect(result.completedPages, 0);
    expect(await workspace.offlineChapterIds(book), isEmpty);
    expect(reads, 3);
  });

  test('脚本页声明拒绝超界、非双射、混用种子、非法变换和非整数', () async {
    const url = 'https://example.com/pics/p';
    const valid = {'mode': 'grid', 'rows': 1, 'cols': 2, 'order': [1, 0]};
    const seed = {'algorithm': 'mulberry32', 'seed': 0};
    final invalid = [
      null,
      {...valid, 'order': [0, 0]},
      {...valid, 'order': [0, 2]},
      {...valid, 'order': [-1, 0]},
      {...valid, 'order': [0]},
      {...valid, 'order': [0, '1']},
      {...valid, 'mapping': 'foo'},
      {...valid, 'transform': ['rot270']},
      {...valid, 'transform': 'skew'},
      {...valid, 'seedShuffle': seed},
      {...valid, 'rows': 0},
      {...valid, 'cols': 1.5},
      {...valid, 'unknown': 'ignored'},
      {'mode': 'grid', 'rows': 64, 'cols': 65, 'seedShuffle': seed},
      {'mode': 'grid', 'rows': 1, 'cols': 1, 'seedShuffle': {...seed, 'algorithm': 'bad'}},
      {'mode': 'stripHorizontal', 'slices': 0, 'seedShuffle': seed},
      {'mode': 'stripVertical', 'slices': 1, 'seedShuffle': {...seed, 'sliceCount': 2}},
      {'mode': 'fixedTile', 'tileWidth': 0, 'tileHeight': 2, 'seedShuffle': seed},
    ];
    final package = _package(script: '''
defineMangaSource({pages:() => ({type:'Done', value:${jsonEncode(invalid)}.map(descramble => ({url:'$url', descramble}))})});
''');
    final manifest = package.manifest;
    final exec = MangaScriptExecutor(network: _Local());
    addTearDown(exec.close);
    final result = await exec.execute(mangaLocalRequest(MangaPurpose.read), package, manifest.sources.single, 'pages', {});
    for (final item in result as List<Object?>) {
      expect(() => manifest.decodePage(item), _error(MangaErrorCode.corrupt));
    }
    final max = List.generate(4096, (index) => index);
    final accepted = MangaImageDescrambleSpec.fromJson({'mode': 'grid', 'rows': 64, 'cols': 64, 'order': max});
    max[0] = 1;
    expect(accepted.order!.first, 0);
    accepted.validateDimensions(64, 64);
    expect(() => accepted.validateDimensions(63, 64), throwsFormatException);
    final fixed = MangaImageDescrambleSpec.fromJson({'mode': 'fixedTile', 'tileWidth': 2, 'tileHeight': 2, 'order': [0, 1]});
    fixed.validateDimensions(4, 3);
    expect(() => fixed.validateDimensions(4, 4), throwsFormatException);
  });

  test('独立纯计算步、受限宿主、DOM 与加密、交互和失败', () async {
    const script = r'''
defineMangaSource({
  popular:()=>({type:'NeedHttp',plan:{uri:'https://example.com/feed',method:'GET'},continuation:{page:1}}),
  latest:()=>({type:'NeedInteraction',handle:'confirm'}),
  search:()=>({type:'Fail',code:'unsupported'}),
  pages:()=>{for(let i=0;i<9;i++) __domParse('<b>ok</b>');return {type:'Done',value:1};},
  details:(input,state)=>{
    const root = __domParse('<main><b id="mark">测试</b></main>');
    const item = __domSelect(root,'b')[0];
    return {type:'Done',value:[
      __domText(item), __domAttr(item,'id'), __sha256('a'), __hmacSha256('key','data'),
      __base64Decode(__base64Encode('目录')), __urlResolve('https://example.com','/feed'),
      typeof eval,typeof Function,typeof (()=>{}).constructor,typeof __bridge,typeof fetch,
      typeof sxd,typeof require,typeof document,Object.isFrozen(globalThis),state.page,root
    ]};
  }
});
''';
    final arbiter = QuickJsMangaScriptArbiter(script);
    addTearDown(arbiter.close);
    Future<MangaScriptStepResult> run(String method, [String? state]) =>
        arbiter.step(mangaLocalRequest(MangaPurpose.browse), _key(), method, inputJson: '{}', continuation: state);
    final first = await run('popular');
    expect(first, isA<NeedHttp>());
    expect(await run('latest'), isA<NeedInteraction>());
    expect((await run('search') as Fail).code, MangaErrorCode.unsupported);
    for (var i = 0; i < 2; i++) {
      final result = await run('details', (first as NeedHttp).continuation);
      expect(result, isA<Done>());
      expect(jsonDecode((result as Done).value), [
        '测试',
        'mark',
        sha256.convert(utf8.encode('a')).toString(),
        Hmac(sha256, utf8.encode('key')).convert(utf8.encode('data')).toString(),
        '目录',
        'https://example.com/feed',
        ...List.filled(8, 'undefined'),
        true,
        1,
        0,
      ]);
    }
    expect((await run('pages') as Fail).code, MangaErrorCode.budgetExceeded);
  });

  test('宿主支持 DOM 单选和片段、摘要、编码、AES 与限量解压', () async {
    const script = r'''
defineMangaSource({
  popular: input => {
    const root = __domParse('<main><b>目录</b></main>');
    const node = __domSelectOne(root, 'main');
    const key = '0123456789abcdef';
    const cipher = 'cnJ+iB7c/QEApxhoeQm1ZQ==';
    return {type:'Done', value:[
      __domInnerHtml(node), __domOuterHtml(node), __domSelectOne(root, 'i'),
      __md5('abc'), __sha1('abc'), __hmacSha1('key','data'),
      __hexEncode('目录'), __hexDecode('E79BAEE5BD95'), __base64EncodeHex('00ff'), __base64DecodeHex('AP8='),
      __urlEncode(' +'), __urlDecode('a+b%2Bc'),
      __aesDecrypt('z9/zycPgwCv32Zh1ZZacUw==','utf8:'+key,'hex:'+__hexEncode(key)),
      __aesDecrypt(cipher, 'base64:'+__base64Encode(key), null, 'ecb', 'none', 'hex'),
      __aesDecrypt(cipher, key, '', 'ecb', 'zero', 'base64'),
      __inflateRaw(input.deflate), __gzipDecompress(input.gzip)
    ]};
  },
  pages: input => {
    try { if (input.raw) __inflateRaw(input.data); else __gzipDecompress(input.data); } catch {}
    return {type:'Done', value:1};
  },
  latest: input => ({type:'Done', value:__hexDecode(input.value)})
});
''';
    final arbiter = QuickJsMangaScriptArbiter(script);
    addTearDown(arbiter.close);
    Future<MangaScriptStepResult> run(String entry, Map<String, Object> input) =>
        arbiter.step(mangaLocalRequest(MangaPurpose.browse), _key(), entry, inputJson: jsonEncode(input));
    final raw = ZLibCodec(raw: true);
    final text = utf8.encode('测试');
    final result = await run('popular', {
      'deflate': base64Encode(raw.encode(text)),
      'gzip': base64Encode(gzip.encode(text)),
    });
    expect(jsonDecode((result as Done).value), [
      '<b>目录</b>', '<main><b>目录</b></main>', null,
      md5.convert(utf8.encode('abc')).toString(), sha1.convert(utf8.encode('abc')).toString(),
      Hmac(sha1, utf8.encode('key')).convert(utf8.encode('data')).toString(),
      'e79baee5bd95', '目录', 'AP8=', '00ff', '+%2B', 'a b+c',
      '合成目录', '30313233343536373839616263646566', 'MDEyMzQ1Njc4OWFiY2RlZg==', '测试', '测试',
    ]);
    for (final invalid in ['f', 'gg', '+1', 'ff']) {
      expect((await run('latest', {'value': invalid}) as Fail).code, MangaErrorCode.corrupt);
    }
    final large = Uint8List((4 << 20) + 1);
    for (final codec in [raw, gzip]) {
      final failure = await run('pages', {'raw': codec == raw, 'data': base64Encode(codec.encode(large))});
      expect((failure as Fail).code, MangaErrorCode.budgetExceeded);
    }
  });

  test('JSON 目录脚本真实分步，未配置不联网，每次网络等待期间教务可直接取槽', () async {
    var calls = 0;
    final exec = MangaScriptExecutor(
      network: _Local(),
      client: MockClient((request) async {
        final lease = FlutterQjs.acquireHostLease(priority: HostPriority.edu);
        if (lease == null) throw StateError('槽未释放');
        lease.release();
        calls++;
        expect(request.url.path, '/sample/catalog/main/catalog.json');
        final query = request.url.queryParameters['q'];
        final item = {
          'key': 'k',
          'title': '龍珠',
          'status': 'ongoing',
          'chapters': [
            {
              'key': 'one',
              'title': '章节',
              'number': '1',
              'scanlator': '官方汉化',
              'pages': ['https://raw.githubusercontent.com/sample/catalog/main/p.png'],
            },
          ],
        };
        return http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'items': [if (query == null || query.isEmpty || (item['title'] as String).contains(query)) item],
            }),
          ),
          200,
        );
      }),
    );
    addTearDown(exec.close);
    final pkg = MangaTestFeedPlugin.buildPackage();
    final source = pkg.manifest.sources.single;
    Future<Object?> read(String method, {String path = 'sample/catalog/main', String query = '龍珠'}) =>
        exec.execute(mangaLocalRequest(MangaPurpose.browse), pkg, source, method, {
          'preferences': {'basePath': path},
          'mangaKey': 'k',
          'chapterKey': 'one',
          'query': query,
        });
    await expectLater(read('popular', path: ''), _error(MangaErrorCode.restricted));
    final filters = MangaPluginFilterDef.parseList(await read('filters'), fallback: source.filters);
    expect(filters.single.labelOf('ongoing'), '连载中');
    expect(filters.single.toJson(), source.filters.single.toJson());
    expect(calls, 0);
    for (final method in ['popular', 'latest', 'search']) {
      expect((await read(method) as Map<String, dynamic>)['items'], hasLength(1));
    }
    expect((await read('search', query: '其他') as Map<String, dynamic>)['items'], isEmpty);
    expect((await read('details') as Map<String, dynamic>)['title'], '龍珠');
    expect(decodeMangaScriptChapters(pkg.manifest, await read('chapters')).single.scanlator, '官方汉化');
    expect(await read('pages'), hasLength(1));
    expect(calls, 7);
  });

  test('逐跳精确校验协议、路径段、方法、用途和公网，拒绝敏感头，日志不含链接或响应', () async {
    final logs = <String>[];
    final saved = campusLog;
    final diagnostics = campusDiagnostics;
    campusLog = logs.add;
    campusDiagnostics = true;
    addTearDown(() {
      campusLog = saved;
      campusDiagnostics = diagnostics;
    });
    final requests = <http.Request>[];
    final exec = MangaScriptExecutor(
      network: _Local(denied: NetworkService.mangaAuto),
      client: MockClient((request) async {
        requests.add(request);
        if (request.url.path == '/pics/p') return http.Response.bytes([255, 216, 255], 200);
        if (request.url.path.endsWith('redirect')) {
          return http.Response('', 302, headers: {'location': 'https://cdn.example.com/feed'});
        }
        if (request.url.path.endsWith('loop')) return http.Response('', 302, headers: {'location': '/feed/loop'});
        return http.Response('<html>private-body</html>', 200);
      }),
    );
    addTearDown(exec.close);
    final pkg = _package();
    final source = pkg.manifest.sources.single;
    Future<Object?> get(String url, {String method = 'GET', String purpose = 'metadata', String? forbidden}) =>
        exec.execute(mangaLocalRequest(MangaPurpose.browse), pkg, source, 'popular', {
          'plan': {
            'uri': url,
            'method': method,
            'purpose': purpose,
            'headers': {
              ?forbidden: 'private-key',
              'accept': 'text/html',
            },
          },
        });
    const root = 'https://example.com';
    for (final key in ['Authorization', 'Cookie', 'proxy-authorization', 'Host', 'connection', 'x-forwarded-for']) {
      await expectLater(get('$root/feed', forbidden: key), _error(MangaErrorCode.restricted));
    }
    for (final uri in [
      'http://example.com/feed',
      'https://127.0.0.1/feed',
      'https://10.0.0.1/feed',
      'https://cdn.example.com/feed',
      '$root/feed2',
      '$root/feed/%252e%252e/secret',
      '$root/feed/../secret',
      '$root/pics/item',
    ]) {
      await expectLater(get(uri), _error(MangaErrorCode.restricted));
    }
    await expectLater(get('$root/feed', method: 'POST'), _error(MangaErrorCode.restricted));
    await expectLater(get('$root/feed', purpose: 'image'), _error(MangaErrorCode.restricted));
    await expectLater(
      exec.image(mangaLocalRequest(MangaPurpose.maintenance), pkg, source, Uri.parse('$root/pics/p')),
      _error(MangaErrorCode.restricted),
    );
    expect(requests, isEmpty);
    await expectLater(get('$root/feed/redirect'), _error(MangaErrorCode.restricted));
    expect(requests, hasLength(1));
    await expectLater(get('$root/feed/loop'), _error(MangaErrorCode.restricted));
    expect(requests, hasLength(6));
    expect(await get('$root/feed/private-path?key=private-query'), contains('private-body'));
    final headers = requests.last.headers;
    expect(headers['accept'], 'text/html');
    for (final key in ['authorization', 'host', 'cookie', 'connection', 'proxy-authorization']) {
      expect(headers.containsKey(key), isFalse);
    }
    await exec.image(mangaLocalRequest(MangaPurpose.download), pkg, source, Uri.parse('$root/pics/p'));
    expect(await exec.image(mangaLocalRequest(MangaPurpose.prefetch), pkg, source, Uri.parse('$root/pics/p')),
        [255, 216, 255]);
    expect(logs.join(), contains('/manga/script/metadata'));
    expect(logs.join(), contains('/manga/script/page'));
    expect(logs.join(), isNot(matches(RegExp('private-|example.com|<html>'))));
  });

  test('授权子域可跳转，跨源去会话，脚本只见最终地址、指定编码与安全响应头', () async {
    const origin = 'https://example.com';
    const cdn = 'https://cdn.example.com';
    const allowed = {
      'content-type': 'application/octet-stream', 'etag': '"1"', 'last-modified': 'sample',
      'x-total-count': '9', 'x-page': '1', 'x-pages': '3',
      'date': 'Sun, 20 Dec 2026 12:00:00 GMT', 'retry-after': '30',
    };
    final requests = <http.Request>[];
    final transport = MangaRemoteHttp(
      network: const OnlineNetworkPolicy(),
      readSession: (_) async => MangaChallengeSession.sanitize(
        rawCookies: const {'example.com': 'session=sample'}, rawUserAgent: 'sample-agent', allowedHosts: {'example.com'},
      ),
      client: MockClient((request) async {
        requests.add(request);
        if (request.url.host == 'example.com') {
          return http.Response('', 302, headers: {'location': '$cdn${request.url.path}'});
        }
        if (request.url.path.startsWith('/pics')) return http.Response.bytes([255, 216, 255], 200);
        return http.Response.bytes([0xff], 200, headers: {...allowed, 'set-cookie': 'session=sample', 'x-other': 'hidden'});
      }),
    );
    addTearDown(transport.close);
    final exec = MangaScriptExecutor.shared(transport);
    addTearDown(exec.close);
    final pkg = _package(
      subdomains: true,
      script: _plan.replaceFirst('input.response.body', 'input.response'),
    );
    final source = pkg.manifest.sources.single;
    const headers = {'Referer': '$origin/view', 'Origin': cdn, 'X-Requested-With': 'XMLHttpRequest'};
    Future<Object?> run(Object encoding, {Object? requestHeaders = headers}) =>
        exec.execute(mangaLocalRequest(MangaPurpose.browse), pkg, source, 'popular', {
          'plan': {'method': 'GET', 'uri': '$origin/feed', 'responseEncoding': encoding, 'headers': requestHeaders},
        });
    for (final encoding in ['unknown', 1]) {
      await expectLater(run(encoding), _error(MangaErrorCode.restricted));
    }
    for (final invalid in [
      {'Referer': '$origin:444/'}, {'Origin': 'http://example.com'}, {'Accept': 1}, ['invalid'],
    ]) {
      await expectLater(run('base64', requestHeaders: invalid), _error(MangaErrorCode.restricted));
    }
    Future<Uint8List> image(Map<String, String> fields) => exec.image(
      mangaLocalRequest(MangaPurpose.read), pkg, source, Uri.parse('$origin/pics/1'), headers: fields,
    );
    await expectLater(image({'cookie': 'blocked'}), _error(MangaErrorCode.restricted));
    expect(requests, isEmpty);
    await expectLater(run('utf-8'), _error(MangaErrorCode.corrupt));
    for (final entry in const {'base64': '/w==', 'latin1': 'ÿ', 'utf-8-lossy': '�'}.entries) {
      expect(await run(entry.key), {'status': 200, 'uri': '$cdn/feed', 'body': entry.value, 'headers': allowed});
    }
    expect(await image(headers), [255, 216, 255]);
    expect(requests, hasLength(10));
    for (final request in requests) {
      final first = request.url.host == 'example.com';
      expect(request.headers['cookie'], first ? 'session=sample' : null);
      expect(request.headers['user-agent'], first ? 'sample-agent' : null);
      for (final entry in headers.entries) {
        expect(request.headers[entry.key.toLowerCase()], first ? entry.value : null);
      }
    }
  });

  test('脚本请求头按用途、路径与方法授权，跳转改用 GET、跨源时逐跳缩减', () async {
    const api = 'https://api.example.com';
    const cdn = 'https://cdn.example.com';
    const safe = {'accept': 'application/json', 'accept-language': 'zh', 'user-agent': 'sample-agent'};
    const custom = {
      'platform': 'app', 'version': '1', 'webp': '1', 'region': 'cn', 'source': 'reader',
      'sec-fetch-dest': 'empty', 'authorization': 'Bearer sample',
    };
    final pkg = _package(
      subdomains: true,
      extraRules: [
        {
          'origin': api, 'pathPrefix': '/feed/private', 'methods': ['POST'], 'purpose': 'metadata',
          'allowedHeaders': custom.keys.toList(),
        },
        {
          'origin': api, 'pathPrefix': '/feed/private', 'methods': ['GET'], 'purpose': 'metadata',
          'allowedHeaders': ['authorization', 'platform', 'webp'],
        },
        {
          'origin': cdn, 'pathPrefix': '/feed', 'methods': ['GET'], 'purpose': 'metadata',
          'allowedHeaders': ['webp'],
        },
        {
          'origin': api, 'pathPrefix': '/pics', 'methods': ['GET'], 'purpose': 'image',
          'allowedHeaders': ['platform'],
        },
      ],
    );
    final source = pkg.manifest.sources.single;
    final requests = <http.Request>[];
    final exec = MangaScriptExecutor(
      network: const OnlineNetworkPolicy(),
      client: MockClient((request) async {
        requests.add(request);
        if (request.method == 'POST') return http.Response('', 303, headers: {'location': '/feed/private/next'});
        if (request.url.path == '/feed/private/move') {
          return http.Response('', 302, headers: {'location': '/feed/public'});
        }
        if (request.url.path == '/feed/public') {
          return http.Response('', 302, headers: {'location': '/feed/private/return'});
        }
        if (request.url.path == '/feed/private/return') return http.Response('ok', 200);
        if (request.url.origin == api) {
          return http.Response('', 302, headers: {'location': '$cdn${request.url.path}'});
        }
        if (request.url.path == '/pics/cover') return http.Response.bytes([255, 216, 255], 200);
        return http.Response('ok', 200);
      }),
    );
    addTearDown(exec.close);
    Future<Object?> run(String uri, String method, Map<String, String> headers) =>
        exec.execute(mangaLocalRequest(MangaPurpose.browse), pkg, source, 'popular', {
          'plan': {'uri': uri, 'method': method, 'headers': headers},
        });
    Future<Uint8List> cover(Map<String, String> headers) => exec.image(
      mangaLocalRequest(MangaPurpose.browse), pkg, source, Uri.parse('$api/pics/cover'), headers: headers,
    );
    await expectLater(run('$api/feed/private', 'GET', {'version': '1'}), _error(MangaErrorCode.restricted));
    await expectLater(run('$api/feed/public', 'GET', {'platform': 'app'}), _error(MangaErrorCode.restricted));
    await expectLater(run('$cdn/feed', 'GET', {'authorization': 'sample'}), _error(MangaErrorCode.restricted));
    await expectLater(cover({'authorization': 'sample'}), _error(MangaErrorCode.restricted));
    expect(requests, isEmpty);
    expect(await run('$api/feed/private', 'POST', {...safe, ...custom}), 'ok');
    expect(requests.map((request) => request.method), ['POST', 'GET', 'GET']);
    for (final request in requests) {
      expect(request.headers['accept-encoding'], 'identity');
      for (final entry in safe.entries) {
        expect(request.headers[entry.key], entry.value);
      }
    }
    Map<String, String> sentCustom(int index) =>
        Map.of(requests[index].headers)..removeWhere((key, _) => !custom.containsKey(key));
    expect(sentCustom(0), custom);
    expect(sentCustom(1), {'authorization': 'Bearer sample', 'platform': 'app', 'webp': '1'});
    expect(sentCustom(2), {'webp': '1'});
    expect(await cover({'platform': 'app'}), [255, 216, 255]);
    expect(sentCustom(3), {'platform': 'app'});
    expect(sentCustom(4), isEmpty);
    // 同站点换路径也撤销授权，跳回原路径不能恢复。
    requests.clear();
    expect(await run('$api/feed/private/move', 'GET', {'authorization': 'sample'}), 'ok');
    expect(sentCustom(0), {'authorization': 'sample'});
    expect(sentCustom(1), isEmpty);
    expect(sentCustom(2), isEmpty);
  });

  test('通配子域验证打开失败页完整地址，重试读取该主机会话', () async {
    const cdn = 'https://cdn.example.com:8443';
    final pkg = _package(subdomains: true, origin: 'https://example.com:8443');
    MangaChallengeSession? session;
    final transport = MangaRemoteHttp(
      network: const OnlineNetworkPolicy(),
      readSession: (_) async => session,
      client: MockClient((request) async => request.headers['cookie'] == 'session=sample'
          ? http.Response.bytes([255, 216, 255], 200)
          : http.Response('', 403, headers: {'cf-mitigated': 'challenge'})),
    );
    addTearDown(transport.close);
    final exec = MangaScriptExecutor.shared(transport);
    addTearDown(exec.close);
    Future<Uint8List> image() => exec.image(
      mangaLocalRequest(MangaPurpose.read), pkg, pkg.manifest.sources.single, Uri.parse('$cdn/pics/book?key=sample#page'),
    );
    try {
      await image();
      fail('缺少验证会话时应报错');
    } on MangaRemoteException catch (error) {
      expect(error.code, MangaErrorCode.challengeRequired);
      final challenge = error.challenge!;
      expect(challenge.targetUrl, Uri.parse('$cdn/pics/book?key=sample#page'));
      expect(challenge.allowedHosts.toList(), ['cdn.example.com', 'example.com']);
      session = MangaChallengeSession.sanitize(
        rawCookies: const {'cdn.example.com': 'session=sample'}, allowedHosts: challenge.allowedHosts,
      );
    }
    expect(await image(), [255, 216, 255]);
  });

  test('仅本机主动浏览后脚本提出交互，打开最后取得的完整页面，锚点不交给服务端', () async {
    final uri = Uri.parse('https://sub.example.com/feed/check?verify=1#step');
    final requests = <Uri>[];
    final exec = MangaScriptExecutor(network: _Local(), client: MockClient((request) async {
      requests.add(request.url);
      return http.Response('verify', 200);
    }));
    addTearDown(exec.close);
    final pkg = _package(subdomains: true, script: '''
defineMangaSource({popular:(input,state)=>state ? {type:"NeedInteraction",handle:"confirm"} :
  {type:"NeedHttp",plan:input.plan,continuation:{next:true}}});
''');
    await expectLater(exec.execute(mangaLocalRequest(MangaPurpose.browse), pkg, pkg.manifest.sources.single, 'popular', {
      'plan': {'method': 'GET', 'uri': uri.toString()},
    }), throwsA(isA<MangaRemoteException>().having((e) => e.challenge?.targetUrl, 'targetUrl', uri)));
    expect(requests, [uri.removeFragment()]);
  });

  test('仅获准的 HTTP 图床可用来源请求头，验证会话不进入明文传输', () async {
    final pkg = _package(extraRules: [
      {
        'origin': 'http://img.example.org', 'pathPrefix': '/pics', 'methods': ['GET'],
        'purpose': 'image', 'allowedHeaders': ['referer', 'origin'],
      },
    ]);
    final page = pkg.manifest.decodePage({
      'url': 'http://img.example.org/pics/1',
      'headers': {'Referer': 'https://example.com/feed/1', 'Origin': 'https://example.com'},
    });
    final requests = <http.Request>[];
    final transport = MangaRemoteHttp(
      network: const OnlineNetworkPolicy(),
      readSession: (_) async => MangaChallengeSession.sanitize(
        rawCookies: const {'img.example.org': 'session=sample'}, allowedHosts: {'img.example.org'},
      ),
      client: MockClient((request) async {
        requests.add(request);
        return http.Response.bytes([255, 216, 255], 200);
      }),
    );
    addTearDown(transport.close);
    final exec = MangaScriptExecutor.shared(transport);
    addTearDown(exec.close);
    Future<Uint8List> image(Uri uri) => exec.image(
      mangaLocalRequest(MangaPurpose.read), pkg, pkg.manifest.sources.single, uri, headers: page.headers,
    );
    await expectLater(image(Uri.parse('http://img.example.org/other')), _error(MangaErrorCode.restricted));
    expect(await image(page.uri), [255, 216, 255]);
    expect(requests.single.url, page.uri);
    expect(requests.single.headers['referer'], 'https://example.com/feed/1');
    expect(requests.single.headers['origin'], 'https://example.com');
    expect(requests.single.headers['cookie'], isNull);
  });

  test('默认每秒十六次，显式设置仍按扩展约定', () {
    final json = _package().manifest.toJson()..remove('pacing');
    final rate = MangaPluginManifest.decode(json).pacing;
    expect(rate.requests, 16);
    expect(rate.window, const Duration(seconds: 1));
    expect(const MangaPluginPacingRule().requests, rate.requests);
    expect(_package(requests: 1).manifest.pacing.requests, 1);
  });

  test('仅目录能力可取封面，可用全部窗口，超出部分让出 HTTP 槽位再等待', () async {
    final pkg = _package(requests: 3, windowMs: 100, capabilities: const ['popular']);
    final source = pkg.manifest.sources.single;
    var now = DateTime.utc(2026);
    final paths = <String>[];
    final exec = MangaScriptExecutor(
      network: _Local(),
      now: () => now,
      client: MockClient((request) async {
        paths.add(request.url.path);
        return request.url.path == '/feed' ? http.Response('ok', 200) : http.Response.bytes([255, 216, 255], 200);
      }),
    );
    addTearDown(exec.close);
    Future<Uint8List> image(int id, {MangaPurpose purpose = MangaPurpose.browse}) =>
        exec.image(mangaLocalRequest(purpose), pkg, source, Uri.parse('https://example.com/pics/$id'));
    await expectLater(image(0, purpose: MangaPurpose.read), _error(MangaErrorCode.restricted));
    expect(await image(1), [255, 216, 255]);
    await Future.wait([image(2), image(3)]).timeout(const Duration(seconds: 2));
    final waiting = Future.wait([image(4), image(5)]);
    await Future<void>.delayed(Duration.zero);
    expect(paths, unorderedEquals(['/pics/1', '/pics/2', '/pics/3']));
    now = now.add(const Duration(milliseconds: 100));
    await waiting.timeout(const Duration(seconds: 2));
    expect(paths.skip(3), unorderedEquals(['/pics/4', '/pics/5']));
    final links = _package(capabilities: const ['resolveLink']);
    final uri = Uri.parse('https://example.com/pics/link');
    Future<Uint8List> linkImage(MangaPurpose purpose) =>
        exec.image(mangaLocalRequest(purpose), links, links.manifest.sources.single, uri);
    expect(await linkImage(MangaPurpose.browse), [255, 216, 255]);
    await expectLater(linkImage(MangaPurpose.read), _error(MangaErrorCode.restricted));
  });

  test('封面占满本机窗口后打开详情，等待下一窗口再发送一次', () async {
    final pkg = _package(
      requests: 1, windowMs: 100, capabilities: const ['details'], script: _plan.replaceFirst('popular', 'details'),
    );
    final paths = <String>[];
    final exec = MangaScriptExecutor(
      network: _Local(),
      client: MockClient((request) async {
        paths.add(request.url.path);
        if (request.url.path == '/feed') return http.Response('ok', 200);
        return http.Response.bytes([255, 216, 255], 200);
      }),
    );
    addTearDown(exec.close);
    final source = pkg.manifest.sources.single;
    await exec.image(mangaLocalRequest(MangaPurpose.browse), pkg, source, Uri.parse('https://example.com/pics/1'));
    expect(await exec.execute(mangaLocalRequest(MangaPurpose.browse), pkg, source, 'details', {
      'plan': {'method': 'GET', 'uri': 'https://example.com/feed'},
    }), 'ok');
    expect(paths, ['/pics/1', '/feed']);
  });

  test('四页并发下载遇到两次本机窗口只等待未发出的页', () async {
    final pkg = _package(requests: 2, windowMs: 100);
    final paths = <String>[];
    var now = DateTime.utc(2026);
    final exec = MangaScriptExecutor(
      network: const OnlineNetworkPolicy(),
      now: () => now,
      client: MockClient((request) async {
        paths.add(request.url.path);
        return http.Response.bytes([255, 216, 255], 200);
      }),
    );
    addTearDown(exec.close);
    final tasks = Future.wait([
      for (var id = 1; id <= 4; id++)
        exec.image(mangaLocalRequest(MangaPurpose.download), pkg, pkg.manifest.sources.single,
            Uri.parse('https://example.com/pics/$id')),
    ]);
    await Future<void>.delayed(Duration.zero);
    expect(paths, hasLength(2));
    now = now.add(const Duration(milliseconds: 100));
    await tasks.timeout(const Duration(seconds: 2));
    expect(paths, unorderedEquals(['/pics/1', '/pics/2', '/pics/3', '/pics/4']));
  });

  test('滑动限频、429 冷却和过期，禁自动重试，热门目录连续 NeedHttp 最多八次', () async {
    var now = DateTime.utc(2026);
    var count = 0;
    final exec = MangaScriptExecutor(
      network: _Local(),
      now: () => now,
      client: MockClient((request) async {
        count++;
        if (count == 2) return http.Response('', 429, headers: {'retry-after': '20'});
        return http.Response('ok', 200);
      }),
    );
    addTearDown(exec.close);
    final pkg = _package(requests: 1);
    Future<Object?> run(MangaPluginPackage plugin) =>
        exec.execute(mangaLocalRequest(MangaPurpose.browse), plugin, plugin.manifest.sources.single, 'popular', {
          'plan': {'method': 'GET', 'uri': 'https://example.com/feed'},
        });
    expect(await run(pkg), 'ok');
    await expectLater(run(pkg), _error(MangaErrorCode.rateLimited));
    expect(count, 1);
    now = now.add(const Duration(seconds: 11));
    await expectLater(run(pkg), _error(MangaErrorCode.rateLimited));
    now = now.add(const Duration(seconds: 11));
    await expectLater(run(pkg), _error(MangaErrorCode.rateLimited));
    expect(count, 2);
    now = now.add(const Duration(seconds: 11));
    await expectLater(
      run(_package(script: _plan.replaceFirst('state ?', 'false ?'))),
      _error(MangaErrorCode.budgetExceeded),
    );
    expect(count, 10);
    expect(await run(_package(script: '''
defineMangaSource({popular: (input, state) => state === 8 ? {type:'Done',value:state} :
  {type:'NeedHttp',plan:input.plan,continuation:(state ?? 0) + 1}});
''')), 8);
    expect(count, 18);
  });

  test('章节续页只在发送前等清单窗口开放，每页一次，遇到上游 429 立即停止', () async {
    final pkg = _package(
      requests: 1,
      windowMs: 200,
      capabilities: const ['chapters'],
      script: '''
defineMangaSource({chapters: (input, state) => {
  const page = (state || 0) + 1;
  return {type:'NeedHttp', plan:{method:'GET',uri:'https://example.com/feed/' + page}, continuation:page};
}});
''',
    );
    final pages = <String>[];
    final watch = Stopwatch();
    final exec = MangaScriptExecutor(
      network: _Local(),
      client: MockClient((request) async {
        pages.add(request.url.path);
        return http.Response('', pages.length == 3 ? 429 : 200);
      }),
    );
    addTearDown(exec.close);
    watch.start();
    await expectLater(exec.execute(
      mangaLocalRequest(MangaPurpose.browse), pkg, pkg.manifest.sources.single, 'chapters', {},
    ), _error(MangaErrorCode.rateLimited));
    expect(pages, ['/feed/1', '/feed/2', '/feed/3']);
    expect(watch.elapsedMilliseconds, greaterThanOrEqualTo(390));
  });

  test('章节分页可累计二十次请求读完千章，第 21 次在发出前被拒绝', () async {
    final pkg = _package(
      requests: 100,
      capabilities: const ['chapters'],
      script: '''
defineMangaSource({chapters: (input, state) => {
  const numbers = state ? state.concat(JSON.parse(input.response.body)) : [];
  const page = numbers.length / 50 + 1;
  if (page > input.pages) {
    return {type: 'Done', value: numbers.map(number => ({
      key: String(number), title: '第' + number + '章', number, scanlator: ' 默认 ', group: '番外'
    }))};
  }
  return {type: 'NeedHttp', plan: {method: 'GET', uri: 'https://example.com/feed/' + page}, continuation: numbers};
}});
''',
    );
    final pages = <int>[];
    final exec = MangaScriptExecutor(
      network: _Local(),
      client: MockClient((request) async {
        final page = int.parse(request.url.pathSegments.last);
        pages.add(page);
        return http.Response(jsonEncode(List.generate(50, (index) => (page - 1) * 50 + index + 1)), 200);
      }),
    );
    addTearDown(exec.close);
    Future<Object?> read(int count) => exec.execute(
      mangaLocalRequest(MangaPurpose.browse), pkg, pkg.manifest.sources.single, 'chapters', {'pages': count},
    );
    final chapters = decodeMangaScriptChapters(pkg.manifest, await read(20));
    expect(chapters, hasLength(1000));
    expect(chapters.last.id, '1000');
    expect(chapters.last.scanlator, '默认');
    final expected = List.generate(20, (index) => index + 1);
    expect(pages, expected);
    pages.clear();
    await expectLater(read(21), _error(MangaErrorCode.budgetExceeded));
    expect(pages, expected);
  });

  test('脚本章节分组兼容 group，空白不分组，拒绝无效文本', () {
    final manifest = _package().manifest;
    String? group(Map<String, Object?> fields) => decodeMangaScriptChapters(manifest, [
      {'key': 'one', 'title': '第一章', ...fields},
    ]).single.scanlator;
    expect(group({}), isNull);
    expect(group({'scanlator': '   '}), isNull);
    expect(group({'scanlator': null, 'group': ' 单行本 '}), '单行本');
    expect(group({'group': '番外'}), '番外');
    expect(group({'scanlator': '字' * 120}), '字' * 120);
    for (final invalid in [1, '字' * 121, '不\u0000安全', '<b>分组</b>']) {
      for (final key in ['scanlator', 'group']) {
        expect(() => group({key: invalid}), _error(MangaErrorCode.corrupt));
      }
    }
  });

  test('目录解析封面与简介，resolveImage 对象覆盖同名请求头和重组声明', () async {
    const origin = 'https://example.com';
    const cdn = 'https://cdn.example.com';
    final pkg = _package(
      subdomains: true,
      extraRules: const [
        {
          'origin': origin, 'pathPrefix': '/pics', 'methods': ['GET'], 'purpose': 'image',
          'allowedHeaders': ['authorization'],
        },
      ],
      script: '''
defineMangaSource({resolveImage: input => ({type:'Done',value:{
  uri:'$cdn/pics/direct',headers:{'referer':'$origin/reader'},
  descramble:{mode:'grid',rows:1,cols:2,order:[1,0]}
}})});
''',
    );
    final manifest = pkg.manifest;
    final catalog = decodeMangaScriptCatalog(manifest, {
      'items': [
        {'key': 'book', 'title': '样例', 'coverUrl': '$cdn/pics/book', 'synopsis': '第一行\r\n第二行'},
      ],
      'nextCursor': 'next',
    });
    expect(catalog.nextCursor, 'next');
    final book = catalog.items.single;
    expect(book.cover!.uri, Uri.parse('$cdn/pics/book'));
    expect(book.description, '第一行\n第二行');
    for (final invalid in [
      '$origin/feed/book',
      {'url': '$cdn/pics/book', 'headers': {'Authorization': 'blocked'}},
    ]) {
      expect(() => decodeMangaScriptItem(manifest, {
        'key': 'book', 'title': '样例', 'cover': invalid,
      }), _error(MangaErrorCode.restricted));
    }
    final page = manifest.decodePage({
      'url': '$origin/pics/initial',
      'headers': {'Referer': '$origin/first', 'Accept': 'image/*', 'Authorization': 'sample'},
      'descramble': {'mode': 'grid', 'rows': 1, 'cols': 2, 'order': [0, 1]},
    });
    final requests = <http.Request>[];
    final exec = MangaScriptExecutor(
      network: const OnlineNetworkPolicy(),
      client: MockClient((request) async {
        requests.add(request);
        return http.Response.bytes([255, 216, 255], 200);
      }),
    );
    addTearDown(exec.close);
    final resolved = await exec.resolveImage(mangaLocalRequest(MangaPurpose.read), pkg, manifest.sources.single, page);
    expect(resolved.uri, Uri.parse('$cdn/pics/direct'));
    expect(resolved.headers, {'accept': 'image/*', 'referer': '$origin/reader', 'authorization': 'sample'});
    expect(resolved.descramble!.order, [1, 0]);
    // 原图的凭据不能借 resolveImage 发往未声明授权头的子域。
    await expectLater(
      exec.image(mangaLocalRequest(MangaPurpose.read), pkg, manifest.sources.single, resolved.uri,
          headers: resolved.headers),
      _error(MangaErrorCode.restricted),
    );
    expect(requests, isEmpty);
  });

  test('图片解析和分享链接只返回计划，交互与异常均无隐式请求', () async {
    final exec = MangaScriptExecutor(network: _Local(), client: MockClient((_) async => throw StateError('不应联网')));
    addTearDown(exec.close);
    final pkg = _package(
      script: r'''
defineMangaSource({
  resolveImage: input => ({type:'Done', value:__urlResolve(input.uri,'/pics/p')}),
  resolveLink: input => ({type:'Done', value:input.uri.split('/').pop()}),
  popular: () => ({type:'NeedInteraction',handle:'challenge'}),
  pages: () => {throw Error('private-error');},
});
''',
    );
    Future<Object?> run(String entry) => exec.execute(
      mangaLocalRequest(MangaPurpose.browse),
      pkg,
      pkg.manifest.sources.single,
      entry,
      {'uri': 'https://example.com/feed/first'},
    );
    expect(await run('resolveImage'), 'https://example.com/pics/p');
    expect(await run('resolveLink'), 'first');
    await expectLater(run('popular'), _error(MangaErrorCode.challengeRequired));
    await expectLater(run('pages'), _error(MangaErrorCode.corrupt));
    await expectLater(run('search'), _error(MangaErrorCode.restricted));
  });

  test('排队取消和过期不影响教务，发现弃置工作线程时立即熔断', () async {
    final arbiter = QuickJsMangaScriptArbiter(_plan);
    addTearDown(arbiter.close);
    final eduLease = FlutterQjs.acquireHostLease(priority: HostPriority.edu)!;
    final engine = FlutterQjs(hostSlotId: eduLease.id, timeout: 1000);
    try {
      final request = mangaLocalRequest(MangaPurpose.browse);
      final task = arbiter.step(request, _key(), 'popular', inputJson: '{}');
      await arbiter.cancel(request.requestId);
      expect((await task as Fail).code, MangaErrorCode.cancelled);
      final expired = mangaLocalRequest(MangaPurpose.browse, timeout: Duration.zero);
      final failure = await arbiter.step(expired, _key(), 'popular', inputJson: '{}');
      expect((failure as Fail).code, MangaErrorCode.timeout);
      expect(engine.evaluate<int>('for(let i=0;i<200000;i++){}; 42'), 42);
    } finally {
      engine.close();
      eduLease.release();
    }
    final worker = FlutterQjs.createHostWorker();
    final lease = FlutterQjs.acquireHostLease(priority: HostPriority.manga)!;
    try {
      lease.armWorker(worker.id);
      lease.abandon();
      expect(FlutterQjs.abandonedHostExecutions, 1);
      final result = await arbiter.step(mangaLocalRequest(MangaPurpose.browse), _key(), 'popular', inputJson: '{}');
      expect((result as Fail).code, MangaErrorCode.hostExited);
    } finally {
      FlutterQjs.finishHostSlotJob(lease.id);
      lease.release();
      worker.dispose();
    }
    expect(FlutterQjs.abandonedHostExecutions, 0);
  });

  test('真实八路漫画计算同时排队，教务 ScriptRuntime 在每个 120ms 等待窗口内取得槽位', () async {
    final arbiter = QuickJsMangaScriptArbiter('defineMangaSource({popular:()=>{while(true){}}});');
    addTearDown(arbiter.close);
    final tasks = List.generate(
      8,
      (id) => arbiter.step(mangaLocalRequest(MangaPurpose.browse), _key(id), 'popular', inputJson: '{}'),
    );
    for (var i = 0; i < tasks.length; i++) {
      final wait = Stopwatch()..start();
      while (true) {
        final probe = FlutterQjs.acquireHostLease(priority: HostPriority.manga);
        if (probe == null) break;
        probe.release();
        if (wait.elapsed > const Duration(seconds: 2)) fail('未进入计算');
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      final result = await edu.run(edu.source('return 42;'));
      expect(result.output['value'], 42);
      expect((await tasks[i] as Fail).code, MangaErrorCode.budgetExceeded);
    }
    expect(FlutterQjs.abandonedHostExecutions, 0);
  });

  test('同步 FFI 宿主助手耗时超过步骤预算时安全退栈不触发段错误', () async {
    final htmlDoc = '<div>${'<span><a href="/c/1">x</a></span>' * 3500}</div>';
    final arbiter = QuickJsMangaScriptArbiter('''
      defineMangaSource({
        popular: (input) => {
          const doc = __domParse(input.html);
          let total = 0;
          for (let i = 0; i < 4000; i++) {
            total += __domSelect(doc, 'a').length;
          }
          return {type: 'Done', value: {items: [], nextCursor: String(total)}};
        }
      });
    ''');
    addTearDown(arbiter.close);
    final result = await arbiter.step(
      mangaLocalRequest(MangaPurpose.browse),
      _key(),
      'popular',
      inputJson: jsonEncode({'html': htmlDoc}),
    );
    expect((result as Fail).code, anyOf(MangaErrorCode.budgetExceeded, MangaErrorCode.hostExited));
    await Future<void>.delayed(const Duration(milliseconds: 250));
    expect(FlutterQjs.abandonedHostExecutions, 0);
  });
}
