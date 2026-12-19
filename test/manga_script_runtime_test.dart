import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:superxd_qjs/superxd_qjs.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/gateway/manga/manga_bundled_plugins.dart';
import 'package:superxd/gateway/manga/manga_script_arbiter.dart';
import 'package:superxd/local/manga_native_adapter.dart';

import 'edu_script_runtime_test.dart' as edu show run, source;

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

MangaPluginPackage _package({int requests = 30, String script = _plan}) => MangaPluginPackage(
  manifest: MangaPluginManifest.decode({
    'id': 'example.test',
    'name': '合成源',
    'version': '1.0.0',
    'apiVersion': 1,
    'license': 'MIT',
    'pacing': {'requests': requests, 'windowMs': 10000},
    'network': [
      {
        'origin': 'https://media.example.org',
        'pathPrefix': '/feed',
        'methods': ['GET'],
        'purpose': 'metadata',
      },
      {
        'origin': 'https://media.example.org',
        'pathPrefix': '/pics',
        'methods': ['GET'],
        'purpose': 'image',
      },
    ],
    'sources': [
      {
        'stableId': 'feed',
        'name': '合成源',
        'language': 'zh',
        'rating': 'teen',
        'capabilities': ['popular', 'pages', 'resolveImage', 'resolveLink'],
      },
    ],
  }),
  script: script,
  license: 'MIT',
  sha256: '',
  bytes: utf8.encode(script),
);

class _Local implements NetworkPolicy {
  @override
  bool allows(NetworkService service) => networkModeAllows(NetworkMode.local, service);
}

Matcher _error(MangaErrorCode code) => throwsA(isA<MangaRemoteException>().having((e) => e.code, 'code', code));

void main() {
  test('getPageList 和 pages 共用权限，旧地址与逐页重组声明可混排', () async {
    final exec = MangaScriptExecutor(network: _Local());
    addTearDown(exec.close);
    const url = 'https://media.example.org/pics/p';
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
    expect(() => manifest.decodePage({'url': 'https://media.example.org/feed/p', 'descramble': grid.toJson()}),
        _error(MangaErrorCode.restricted));
  });

  test('脚本页声明拒绝超界、非双射、混用种子、非法变换和非整数', () async {
    const url = 'https://media.example.org/pics/p';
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
  popular:()=>({type:'NeedHttp',plan:{uri:'https://media.example.org/feed',method:'GET'},continuation:{page:1}}),
  latest:()=>({type:'NeedInteraction',handle:'confirm'}),
  search:()=>({type:'Fail',code:'unsupported'}),
  pages:()=>{for(let i=0;i<9;i++) __domParse('<b>ok</b>');return {type:'Done',value:1};},
  details:(input,state)=>{
    const root = __domParse('<main><b id="mark">测试</b></main>');
    const item = __domSelect(root,'b')[0];
    return {type:'Done',value:[
      __domText(item), __domAttr(item,'id'), __sha256('a'), __hmacSha256('key','data'),
      __base64Decode(__base64Encode('目录')), __urlResolve('https://media.example.org','/feed'),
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
        'https://media.example.org/feed',
        ...List.filled(8, 'undefined'),
        true,
        1,
        0,
      ]);
    }
    expect((await run('pages') as Fail).code, MangaErrorCode.budgetExceeded);
  });

  test('内置参考源真实分步，未配置不联网，每次网络等待期间教务可直接取槽', () async {
    var calls = 0;
    final exec = MangaScriptExecutor(
      network: _Local(),
      client: MockClient((request) async {
        final lease = FlutterQjs.acquireHostLease(priority: HostPriority.edu);
        if (lease == null) throw StateError('槽未释放');
        lease.release();
        calls++;
        expect(request.url.path, '/sample/catalog/main/catalog.json');
        return http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'items': [
                {
                  'key': 'k',
                  'title': '龍珠',
                  'status': 'ongoing',
                  'chapters': [
                    {
                      'key': 'one',
                      'title': '章节',
                      'number': '1',
                      'pages': ['https://raw.githubusercontent.com/sample/catalog/main/p.png'],
                    },
                  ],
                },
              ],
            }),
          ),
          200,
        );
      }),
    );
    addTearDown(exec.close);
    final pkg = bundledMangaPlugin;
    final source = pkg.manifest.sources.single;
    Future<Object?> read(String method, {String path = 'sample/catalog/main', String query = 'lz'}) =>
        exec.execute(mangaLocalRequest(MangaPurpose.browse), pkg, source, method, {
          'preferences': {'basePath': path},
          'mangaKey': 'k',
          'chapterKey': 'one',
          'query': query,
        });
    await expectLater(read('popular', path: ''), _error(MangaErrorCode.restricted));
    expect(await read('filters'), isNotEmpty);
    expect(calls, 0);
    for (final method in ['popular', 'latest', 'search']) {
      expect((await read(method) as Map<String, dynamic>)['items'], hasLength(1));
    }
    expect((await read('search', query: '其他') as Map<String, dynamic>)['items'], isEmpty);
    expect((await read('details') as Map<String, dynamic>)['title'], '龍珠');
    expect(await read('chapters'), hasLength(1));
    expect(await read('pages'), hasLength(1));
    expect(calls, 7);
  });

  test('逐跳精确校验协议、路径段、方法、用途和公网，移除敏感头，日志不含链接或响应', () async {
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
      network: _Local(),
      client: MockClient((request) async {
        requests.add(request);
        if (request.url.path == '/pics/p') return http.Response.bytes([255, 216, 255], 200);
        if (request.url.path.endsWith('redirect')) {
          return http.Response('', 302, headers: {'location': 'https://other.example.org/feed'});
        }
        if (request.url.path.endsWith('loop')) return http.Response('', 302, headers: {'location': '/feed/loop'});
        return http.Response('<html>private-body</html>', 200);
      }),
    );
    addTearDown(exec.close);
    final pkg = _package();
    final source = pkg.manifest.sources.single;
    Future<Object?> get(String url, {String method = 'GET', String purpose = 'metadata'}) =>
        exec.execute(mangaLocalRequest(MangaPurpose.browse), pkg, source, 'popular', {
          'plan': {
            'uri': url,
            'method': method,
            'purpose': purpose,
            'headers': {
              'Authorization': 'private-key',
              'Cookie': 'private-key',
              'proxy-authorization': 'private-key',
              'Host': 'other.example.org',
              'connection': 'close',
              'accept': 'text/html',
            },
          },
        });
    const root = 'https://media.example.org';
    for (final uri in [
      'http://media.example.org/feed',
      'https://127.0.0.1/feed',
      'https://10.0.0.1/feed',
      'https://other.example.org/feed',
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
      exec.image(mangaLocalRequest(MangaPurpose.prefetch), pkg, source, Uri.parse('$root/pics/p')),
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
    expect(logs.join(), contains('/manga/script/metadata'));
    expect(logs.join(), contains('/manga/script/page'));
    expect(logs.join(), isNot(matches(RegExp('private-|media.example|<html>'))));
  });

  test('滑动限频、429 冷却和过期，禁自动重试，连续 NeedHttp 最多六次', () async {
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
          'plan': {'method': 'GET', 'uri': 'https://media.example.org/feed'},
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
    expect(count, 8);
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
      {'uri': 'https://media.example.org/feed/first'},
    );
    expect(await run('resolveImage'), 'https://media.example.org/pics/p');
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
}
