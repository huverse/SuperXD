import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:superxd_qjs/superxd_qjs.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_challenge.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/gateway/manga/manga_bundled_plugins.dart';
import 'package:superxd/gateway/manga/manga_remote_http.dart';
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

MangaPluginPackage _package({
  int requests = 30,
  int windowMs = 10000,
  List<String> capabilities = const ['popular', 'pages', 'resolveImage', 'resolveLink'],
  String script = _plan,
  bool subdomains = false,
  String origin = 'https://example.com',
  List<Map<String, Object>> extraRules = const [],
}) => MangaPluginPackage(
  manifest: MangaPluginManifest.decode({
    'id': 'example.test',
    'name': '合成源',
    'version': '1.0.0',
    'apiVersion': 1,
    'license': 'MIT',
    'pacing': {'requests': requests, 'windowMs': windowMs},
    'network': [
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
        'stableId': 'feed',
        'name': '合成源',
        'language': 'zh',
        'rating': 'teen',
        'capabilities': capabilities,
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
                      'scanlator': '官方汉化',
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
      network: _Local(),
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

  test('通配子域验证保留实际主机和端口，只打开清单路径，重试读取该主机会话', () async {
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
      mangaLocalRequest(MangaPurpose.read), pkg, pkg.manifest.sources.single, Uri.parse('$cdn/pics/book?key=sample'),
    );
    try {
      await image();
      fail('缺少验证会话时应报错');
    } on MangaRemoteException catch (error) {
      expect(error.code, MangaErrorCode.challengeRequired);
      final challenge = error.challenge!;
      expect(challenge.targetUrl, Uri.parse('$cdn/pics'));
      expect(challenge.allowedHosts.toList(), ['cdn.example.com', 'example.com']);
      session = MangaChallengeSession.sanitize(
        rawCookies: const {'cdn.example.com': 'session=sample'}, allowedHosts: challenge.allowedHosts,
      );
    }
    expect(await image(), [255, 216, 255]);
  });

  test('仅目录能力可取封面，窗口为手动请求预留次数，等待不占用 HTTP 槽位', () async {
    final pkg = _package(requests: 3, windowMs: 100, capabilities: const ['popular']);
    final source = pkg.manifest.sources.single;
    var now = DateTime.utc(2026);
    final paths = <String>[];
    final exec = MangaScriptExecutor(
      network: const OnlineNetworkPolicy(),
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
    final second = image(2);
    final third = image(3);
    for (var i = 0; i < 2; i++) {
      final result = await exec.execute(mangaLocalRequest(MangaPurpose.browse), pkg, source, 'popular', {
        'plan': {'method': 'GET', 'uri': 'https://example.com/feed'},
      });
      expect(result, 'ok');
    }
    expect(paths, ['/pics/1', '/feed', '/feed']);
    now = now.add(const Duration(milliseconds: 100));
    expect(await Future.any([second, third]), [255, 216, 255]);
    expect(paths, hasLength(4));
    now = now.add(const Duration(milliseconds: 100));
    await Future.wait([second, third]);
    expect(paths.skip(3), unorderedEquals(['/pics/2', '/pics/3']));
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
