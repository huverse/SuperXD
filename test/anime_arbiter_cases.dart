part of 'anime_extension_router_test.dart';

const _scriptOrigin = 'https://source.example.test';
const _secondOrigin = 'https://mirror.example.test';

const _readPage = '''
defineAnimeSource({
  search(input, state) {
    if (!state) return {type:'NeedHttp', plan:input.plan, continuation:{page:2}};
    const {status, uri, body} = input.response;
    return {type:'Done', value:[state.page, status, uri, body]};
  }
});
''';

const _computePage = '''
defineAnimeSource({
  search({delay, value}) {
    if (delay < 0) while (true) {}
    const end = Date.now() + delay;
    while (Date.now() < end) {}
    return {type:'Done', value};
  }
});
''';

AnimePluginPackage _scriptPackage(
  String source, {
  bool mirror = false,
  Map<String, Object?>? manifest,
}) {
  final spec = manifest ?? animeManifest();
  if (mirror) {
    final rules = spec['network']! as List<Object?>;
    spec['network'] = [
      ...rules,
      {...rules.first! as Map<String, Object?>, 'origin': _secondOrigin},
    ];
  }
  return parseAnimePluginPackage(
    packAnimePlugin(manifest: spec, license: 'MIT', script: source),
  );
}

Future<void> _waitForAnimeComputation() async {
  final watch = Stopwatch()..start();
  while (true) {
    final probe = FlutterQjs.acquireHostLease(priority: HostPriority.manga);
    if (probe == null) break;
    probe.release();
    if (watch.elapsed > const Duration(seconds: 3)) {
      fail('动漫脚本未进入计算');
    }
    await Future<void>.delayed(const Duration(milliseconds: 2));
  }
  // 先让已启动的 worker 进入脚本，避免只测到取槽后、求值前的中断。
  await Future<void>.delayed(const Duration(milliseconds: 15));
}

void animeArbiterTests() {
  group('动漫 QuickJS', () {
    final requests = <http.Request>[];
    late AnimeScriptArbiter arbiter;
    late FutureOr<http.Response> Function(http.Request) respond;
    late FutureOr<bool> Function() allow;
    late DateTime now;

    setUp(() {
      now = DateTime.utc(2026, 1, 1);
      allow = () => true;
      respond = (_) => http.Response('ok', 200);
      requests.clear();
      arbiter = AnimeScriptArbiter(
        client: MockClient((request) async {
          requests.add(request);
          return respond(request);
        }),
        onBeforeRequest: () => allow(),
        now: () => now,
      );
      addTearDown(arbiter.close);
    });

    Matcher fails(AnimeScriptError code) => throwsA(
      isA<AnimeScriptException>().having((e) => e.code, 'code', code),
    );

    Future<Object?> readPage({
      String uri = '$_scriptOrigin/list',
      String method = 'GET',
      Map<String, String> headers = const {},
      String? body,
      AnimePluginPackage? package,
      Future<void>? cancel,
    }) => arbiter.execute(package ?? _scriptPackage(_readPage), 'search', {
      'plan': {'uri': uri, 'method': method, 'headers': headers, 'body': ?body},
    }, cancel: cancel);

    test('冻结全局，移除直接和原型链动态构造入口，不暴露宿主桥', () async {
      final source = _scriptPackage('''
defineAnimeSource({search: () => ({
  type:'Done',
  value:[Object.isFrozen(globalThis), typeof eval, typeof Function,
    typeof (() => {}).constructor, typeof (function*(){}).constructor,
    typeof Promise, typeof Array.fromAsync, typeof Error.prepareStackTrace,
    typeof AsyncDisposableStack,
    typeof __bridge, typeof Atomics, typeof SharedArrayBuffer]
})});
''');
      expect(await arbiter.execute(source, 'search', const {}), [
        true,
        ...List.filled(11, 'undefined'),
      ]);
      expect(requests, isEmpty);
    });

    test('跨桥前截住过大输出并核对 UTF-8 字节上限', () async {
      final source = _scriptPackage('''
defineAnimeSource({search({text, size}) {
  return {type:'Done', value:text.repeat(size)};
}});
''');
      for (final (text, size) in [('a', 2 << 20), ('番', 1 << 20)]) {
        await expectLater(
          arbiter.execute(source, 'search', {'text': text, 'size': size}),
          fails(AnimeScriptError.budgetExceeded),
        );
      }
    });

    test('注释、字符串、模板文本和正则内的 async 和 import 不影响同步入口', () async {
      final source = _scriptPackage(r'''
// async
/* import('module') */
defineAnimeSource({search: () => ({
  type: 'Done',
  value: ['async', "import", `async ${'import'}`, /import/.test('import')]
})});
''');
      expect(await arbiter.execute(source, 'search', const {}), [
        'async',
        'import',
        'async import',
        true,
      ]);
    });

    test('模板表达式内动态导入仍在执行前被拒绝', () async {
      final source = _scriptPackage(r'''
defineAnimeSource({search: () => ({
  type: 'Done',
  value: `async ${import('./helper.js')}`
})});
''');
      await expectLater(
        arbiter.execute(source, 'search', const {}),
        fails(AnimeScriptError.restricted),
      );
    });

    test('执行前拒绝异步入口', () async {
      final source = _scriptPackage('''
defineAnimeSource({async search() { return {type:'Done', value:1}; }});
''');
      await expectLater(
        arbiter.execute(source, 'search', const {}),
        fails(AnimeScriptError.restricted),
      );
      expect(requests, isEmpty);
    });

    test('执行前拒绝动态导入模块', () async {
      final source = _scriptPackage('''
defineAnimeSource({search() {
  import('./helper.js');
  return {type:'Done', value:1};
}});
''');
      await expectLater(
        arbiter.execute(source, 'search', const {}),
        fails(AnimeScriptError.restricted),
      );
      expect(requests, isEmpty);
    });

    test('脚本抛出对象时不在宿主侧转换或触发 getter', () async {
      final source = _scriptPackage('''
defineAnimeSource({search() {
  throw {get payload() { while (true) {} }};
}});
''');
      await expectLater(
        arbiter.execute(source, 'search', const {}),
        fails(AnimeScriptError.invalid),
      );
    });

    test('受限 XPath、摘要和编解码只返回数据', () async {
      final source = _scriptPackage('''
defineAnimeSource({search: ({html, text}) => ({type:'Done', value:[
  __domText(html, '//a'), __domAttr(html, '//a', 'href'), __domSelect(html, '//a'),
  __sha256(text), __hmacSha256('k', text), __base64Decode(__base64Encode(text)),
  __urlResolve('$_scriptOrigin/t/', '../a')
]})});
''');
      const text = '动漫🎞';
      final result = await arbiter.execute(source, 'search', {
        'html': '<a href="/a">甲</a><a href="/b">乙</a>',
        'text': text,
      });
      expect(result, [
        '甲',
        '/a',
        ['甲', '乙'],
        sha256.convert(utf8.encode(text)).toString(),
        Hmac(sha256, utf8.encode('k')).convert(utf8.encode(text)).toString(),
        text,
        '$_scriptOrigin/a',
      ]);
    });

    test('有界 DOM 拒绝超长 XPath', () async {
      final source = _scriptPackage('''
defineAnimeSource({search: () => ({
  type:'Done', value:__domText('<a>1</a>', 'a'.repeat(513))
})});
''');
      await expectLater(
        arbiter.execute(source, 'search', const {}),
        throwsA(isA<AnimeScriptException>()),
      );
    });

    test('脚本定义了未在清单声明的能力也不可调用', () async {
      final source = _scriptPackage(
        "defineAnimeSource({detail: () => ({type:'Done', value:true})});",
        manifest: animeManifest()..['capabilities'] = ['search'],
      );
      await expectLater(
        arbiter.execute(source, 'detail', const {}),
        fails(AnimeScriptError.restricted),
      );
    });

    test('死循环触发单步计算预算，后续请求仍可运行', () async {
      final source = _scriptPackage(_computePage);
      await expectLater(
        arbiter.execute(source, 'search', {'delay': -1}),
        fails(AnimeScriptError.budgetExceeded),
      );
      expect(
        await arbiter.execute(source, 'search', {'delay': 0, 'value': 1}),
        1,
      );
    });

    test('八次 HTTP 续跑不重置计算预算，普通入口限两秒，选集可超过两秒', () async {
      // 九步都在单步预算内，累计超过两秒。请求窗口够容纳两轮调用。
      final source = _scriptPackage(
        '''
function page(input, state) {
  const end = Date.now() + 235;
  while (Date.now() < end) {}
  return state === 8
    ? {type:'Done', value:state}
    : {type:'NeedHttp', plan:{method:'GET', uri:'$_scriptOrigin/list'},
       continuation:(state || 0) + 1};
}
defineAnimeSource({search:page, episodes:page});
''',
        manifest: animeManifest()
          ..['pacing'] = {'requests': 20, 'windowMs': 1000},
      );
      await expectLater(
        arbiter.execute(source, 'search', const {}),
        fails(AnimeScriptError.budgetExceeded),
      );
      expect(requests, hasLength(8));
      expect(await arbiter.execute(source, 'episodes', const {}), 8);
      expect(requests, hasLength(16));
    });

    test('教务 120ms 内抢占，续跑沿用 HTTP 回复和状态，不重放请求', () async {
      final source = _scriptPackage('''
defineAnimeSource({search(input, state) {
  if (!state) return {type:'NeedHttp', plan:input.plan, continuation:{page:2}};
  const end = Date.now() + 200;
  while (Date.now() < end) {}
  return {type:'Done', value:[state.page, input.response.body]};
}});
''');
      final received = Completer<void>();
      respond = (_) {
        if (!received.isCompleted) received.complete();
        return http.Response('ok', 200);
      };
      final result = readPage(package: source);
      await received.future.timeout(const Duration(seconds: 3));
      await _waitForAnimeComputation();
      const window = Duration(milliseconds: 120);
      final watch = Stopwatch()..start();
      final wait = FlutterQjs.beginPriorityWait(HostPriority.edu);
      HostExecutionLease? lease;
      try {
        while (watch.elapsed < window) {
          lease = FlutterQjs.acquireHostLease(priority: HostPriority.edu);
          if (lease != null) break;
          await Future<void>.delayed(const Duration(milliseconds: 2));
        }
        watch.stop();
        expect(lease, isNotNull);
        expect(watch.elapsed, lessThan(window));
      } finally {
        lease?.release();
        wait.end();
      }
      expect(await result, [2, 'ok']);
      expect(requests, hasLength(1));
    });

    test('运行中取消精确中断当前任务', () async {
      final source = _scriptPackage(_computePage);
      final cancel = Completer<void>();
      final outcome = expectLater(
        arbiter.execute(source, 'search', {'delay': -1}, cancel: cancel.future),
        fails(AnimeScriptError.cancelled),
      );
      await _waitForAnimeComputation();
      cancel.complete();
      await outcome;
      expect(
        await arbiter.execute(source, 'search', {'delay': 0, 'value': 1}),
        1,
      );
    });

    test('等待 HTTP 时教务立即取槽，回复后仅续算一次', () async {
      final received = Completer<void>();
      final reply = Completer<http.Response>();
      respond = (_) {
        received.complete();
        return reply.future;
      };
      final result = readPage();
      await received.future.timeout(const Duration(seconds: 3));
      final lease = FlutterQjs.acquireHostLease(priority: HostPriority.edu);
      try {
        expect(lease, isNotNull);
      } finally {
        lease?.release();
        reply.complete(http.Response.bytes(utf8.encode('合成'), 200));
      }
      expect(await result, [2, 200, '$_scriptOrigin/list', '合成']);
      expect(requests, hasLength(1));
    });

    test('HTTP 回复保留公开响应头并过滤密钥，调用方不能注入预置回复', () async {
      respond = (_) => http.Response(
        'ok',
        200,
        headers: {
          'set-cookie': 'private',
          'X-Custom': 'extra',
          'content-range': 'bytes 1-2/3',
          'X-Api-Key': 'private',
          'X-Access-Token': 'private',
          'Authorization': 'private',
          'etag': '"revision"',
        },
      );
      final source = _scriptPackage('''
defineAnimeSource({search(input, state) {
  if (state) return {type:'Done', value:input.response.headers};
  if (input.response) throw Error();
  return {type:'NeedHttp', plan:{uri:'$_scriptOrigin/list', method:'GET'}, continuation:1};
}});
''');
      expect(await arbiter.execute(source, 'search', {'response': 'fake'}), {
        'x-custom': 'extra',
        'content-range': 'bytes 1-2/3',
        'etag': '"revision"',
      });
    });

    test('手动验证后由宿主逐跳注入 Cookie 和 UA，在另一站点停止转发', () async {
      final challenges = <(String, Uri)>[];
      var verified = false;
      final session = AnimeScriptArbiter(
        client: MockClient((request) async {
          requests.add(request);
          if (!verified) {
            return http.Response('<title>Just a moment...</title>', 503);
          }
          return request.url.origin == _scriptOrigin
              ? http.Response(
                  '',
                  302,
                  headers: {'location': '$_secondOrigin/list'},
                )
              : http.Response('ok', 200);
        }),
        onBeforeRequest: () => true,
        sourceHeaders: (id, url) =>
            verified && id == 'sample' && url.origin == _scriptOrigin
            ? {'cookie': 'theme=dark', 'user-agent': 'sample-user-agent'}
            : {},
        onChallenge: (id, url) => challenges.add((id, url)),
      );
      addTearDown(session.close);
      final plugin = _scriptPackage(_readPage, mirror: true);
      const input = {
        'plan': {'uri': '$_scriptOrigin/list', 'method': 'GET'},
      };
      await expectLater(
        session.execute(plugin, 'search', input),
        fails(AnimeScriptError.needVerify),
      );
      expect(challenges, [('sample', Uri.parse('$_scriptOrigin/list'))]);
      expect(requests, hasLength(1));
      verified = true;
      expect(await session.execute(plugin, 'search', input), [
        2,
        200,
        '$_secondOrigin/list',
        'ok',
      ]);
      expect(requests.map((request) => request.headers['cookie']), [
        null,
        'theme=dark',
        null,
      ]);
      expect(requests[1].headers['user-agent'], 'sample-user-agent');
      expect(requests.last.headers['user-agent'], isNot('sample-user-agent'));
    });

    test('等待策略时取消，迟到放行不会发出请求', () async {
      final cancel = Completer<void>();
      final entered = Completer<void>();
      final permission = Completer<bool>();
      allow = () {
        entered.complete();
        return permission.future;
      };
      final outcome = expectLater(
        readPage(cancel: cancel.future),
        fails(AnimeScriptError.cancelled),
      );
      await entered.future.timeout(const Duration(seconds: 3));
      cancel.complete();
      try {
        await outcome.timeout(const Duration(seconds: 2));
      } finally {
        permission.complete(true);
      }
      await arbiter.close();
      expect(requests, isEmpty);
    });

    test('未授权来源、端口、明文和内网地址在发出前拦截', () async {
      for (final uri in [
        'https://other.example.test/list',
        'https://sub.source.example.test/list',
        'https://source.example.test:8443/list',
        'http://source.example.test/list',
        'https://127.0.0.1/list',
        'https://@source.example.test/list',
      ]) {
        await expectLater(
          readPage(uri: uri),
          fails(AnimeScriptError.restricted),
        );
      }
      expect(requests, isEmpty);
    });

    test('授权路径不能越界，重定向也要校验路径', () async {
      final spec = animeManifest();
      final rules = spec['network']! as List<Map<String, Object?>>;
      rules.single['pathPrefix'] = '/allowed/';
      final source = _scriptPackage(_readPage, manifest: spec);
      await expectLater(
        readPage(uri: '$_scriptOrigin/allowed/../other', package: source),
        fails(AnimeScriptError.restricted),
      );
      expect(requests, isEmpty);
      respond = (_) =>
          http.Response('', 302, headers: {'location': '/../other'});
      await expectLater(
        readPage(uri: '$_scriptOrigin/allowed/a', package: source),
        fails(AnimeScriptError.restricted),
      );
      expect(requests, hasLength(1));
    });

    test('未授权方法、额外头和换行不触发请求', () async {
      await expectLater(
        readPage(method: 'DELETE'),
        fails(AnimeScriptError.restricted),
      );
      for (final headers in [
        {'Authorization': 'test'},
        {'X-Other': 'test'},
        {'x-sample': 'one\r\nx-other: two'},
      ]) {
        await expectLater(
          readPage(headers: headers),
          fails(AnimeScriptError.restricted),
        );
      }
      expect(requests, isEmpty);
    });

    test('逐跳重验联网权限，下一跳拒绝时不自动跟随', () async {
      var checked = 0;
      allow = () => ++checked == 1;
      respond = (_) => http.Response('', 302, headers: {'location': '/next'});
      await expectLater(readPage(), fails(AnimeScriptError.restricted));
      expect(checked, 2);
      expect(requests.single.followRedirects, isFalse);
    });

    test('重定向指向未授权主机时拒绝第二跳', () async {
      respond = (_) =>
          http.Response('', 302, headers: {'location': '$_secondOrigin/list'});
      await expectLater(readPage(), fails(AnimeScriptError.restricted));
      expect(requests, hasLength(1));
    });

    test('跨源永久剥离自定义头，跳回原站也不恢复', () async {
      final source = _scriptPackage(_readPage, mirror: true);
      respond = (_) => switch (requests.length) {
        1 => http.Response(
          '',
          302,
          headers: {'location': '$_secondOrigin/list'},
        ),
        2 => http.Response(
          '',
          307,
          headers: {'location': '$_scriptOrigin/back'},
        ),
        _ => http.Response('done', 200),
      };
      expect(
        await readPage(package: source, headers: {'x-sample': 'synthetic'}),
        [2, 200, '$_scriptOrigin/back', 'done'],
      );
      expect(requests.map((r) => r.headers['x-sample']), [
        'synthetic',
        null,
        null,
      ]);
      expect(requests.every((r) => !r.followRedirects), isTrue);
    });

    test('POST 仅在 303 后改用 GET，不带原请求体和自定义头', () async {
      respond = (_) => requests.length == 1
          ? http.Response('', 303, headers: {'location': '/read'})
          : http.Response('ok', 200);
      expect(
        await readPage(
          method: 'POST',
          body: 'query',
          headers: {'x-sample': 'synthetic'},
        ),
        [2, 200, '$_scriptOrigin/read', 'ok'],
      );
      expect(requests.map((r) => r.method), ['POST', 'GET']);
      expect(requests.map((r) => r.body), ['query', '']);
      expect(requests.last.headers['x-sample'], isNull);
    });

    test('307 不重放 POST', () async {
      respond = (_) => http.Response('', 307, headers: {'location': '/repeat'});
      await expectLater(
        readPage(method: 'POST', body: 'query'),
        fails(AnimeScriptError.restricted),
      );
      expect(requests, hasLength(1));
    });

    test('429 超大响应提前拒收并保留冷却期，同主机其他扩展不能抢跑', () async {
      respond = (_) => http.Response.bytes(
        Uint8List((2 << 20) + 1),
        429,
        headers: {'retry-after': '5'},
      );
      Matcher limited(int seconds) => throwsA(
        isA<AnimeScriptException>()
            .having((e) => e.code, 'code', AnimeScriptError.rateLimited)
            .having(
              (e) => e.retryAfter,
              'retryAfter',
              Duration(seconds: seconds),
            ),
      );
      await expectLater(readPage(), limited(5));
      final other = _scriptPackage(
        _readPage,
        manifest: animeManifest(id: 'other'),
      );
      respond = (_) => http.Response('ok', 200);
      now = now.add(const Duration(seconds: 4));
      await expectLater(readPage(package: other), limited(1));
      expect(requests, hasLength(1));
      now = now.add(const Duration(seconds: 1));
      expect(await readPage(package: other), [
        2,
        200,
        '$_scriptOrigin/list',
        'ok',
      ]);
      expect(requests, hasLength(2));
    });

    test('同一扩展跨调用共享滑动窗口，重定向分跳计费', () async {
      respond = (_) => requests.length.isOdd
          ? http.Response('', 302, headers: {'location': '/next'})
          : http.Response('ok', 200);
      await readPage();
      now = now.add(const Duration(milliseconds: 500));
      await readPage();
      now = now.add(const Duration(milliseconds: 499));
      await expectLater(readPage(), fails(AnimeScriptError.rateLimited));
      expect(requests, hasLength(4));
      now = now.add(const Duration(milliseconds: 2));
      await readPage();
      await expectLater(readPage(), fails(AnimeScriptError.rateLimited));
      expect(requests, hasLength(6));
    });
  });
}
