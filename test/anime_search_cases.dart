part of 'anime_extension_router_test.dart';

final class _InteractiveSource implements AnimeSourceVerificationPort {
  final opened = Completer<Uri>();
  final completed = Completer<AnimeSourceVerification?>();
  String? session;
  bool cancelled = false;

  @override
  bool get isSupported => true;

  @override
  Future<AnimeSourceVerification?> verifySource(Uri url, {String? sessionId, void Function()? onBackground}) {
    session = sessionId;
    opened.complete(url);
    return completed.future;
  }

  @override
  Future<AnimeMediaResolveOutcome> resolve(AnimeMediaResolveRequest request) =>
      throw StateError('手动验证不可启动嗅探');

  @override
  Future<void> cancel(String sessionId) async {
    expect(sessionId, session);
    cancelled = true;
  }
}

String _busyParser(SendPort started) {
  started.send(true);
  final watch = Stopwatch()..start();
  while (watch.elapsed < const Duration(seconds: 5)) {
    // 模拟停在同步解析中的隔离线程，不通过异步检查点自行退出。
  }
  return 'late';
}

void animeSearchTests() {
  group('扩展服务实际搜索', () {
    const origin = 'https://source.example.test';
    const sample = 'sample';
    const pageRule = {
      'name': '合成动画',
      'api': 10,
      'baseURL': origin,
      'searchURL': '/search?q=@keyword',
      'searchList': '//a',
      'chapterRoads': '//section',
      'chapterResult': './/a',
    };
    late cryptography.SimpleKeyPair signer;
    late AnimeExtensionService service;
    late AnimeExtensionSearch adapter;
    late AnimeRequestWindow window;
    late DateTime now;
    late FutureOr<bool> Function() allow;
    late FutureOr<http.Response> Function(http.Request) respond;
    final sent = <http.Request>[];

    setUpAll(() async {
      signer = await cryptography.Ed25519().newKeyPair();
    });

    setUp(() async {
      final root = await Directory.systemTemp.createTemp('anime-search-');
      addTearDown(() => root.delete(recursive: true));
      service = AnimeExtensionService(
        store: AnimePluginStore(root),
        appBuild: 42,
        verify: AnimeEd25519Verifier({
          'official': base64UrlNoPad((await signer.extractPublicKey()).bytes),
        }).call,
      );
      addTearDown(service.close);
      sent.clear();
      now = DateTime.utc(2026, 12, 23);
      window = AnimeRequestWindow(now: () => now);
      allow = () => true;
      respond = (_) =>
          http.Response.bytes(utf8.encode('<a href="/show/2">合成剧集</a>'), 200);
      adapter = AnimeExtensionSearch(
        service: service,
        window: window,
        onBeforeRequest: () => allow(),
        createClient: () => MockClient((request) async {
          sent.add(request);
          return respond(request);
        }),
      );
      addTearDown(adapter.close);
    });

    Future<String> enableRule(Map<String, Object?> rule) async {
      final id = (await service.importKazumi(jsonEncode(rule))).single;
      await service.setEnabled(id, true);
      return id;
    }

    Future<void> enablePackage(Uint8List bytes) async {
      await installAnimeExample(service, bytes, signer: signer);
      await service.setEnabled(sample, true);
    }

    Future<AnimeRuleSearchResult> search(String id) =>
        adapter.source(id)('合成 & 例', Completer<void>().future);

    Matcher rejected(AnimeGatewayError code) => throwsA(
      isA<AnimeGatewayException>().having((e) => e.code, 'code', code),
    );

    test('同一回调重试先复核授权，启用后请求并解析相对地址', () async {
      final id = (await service.importKazumi(jsonEncode(pageRule))).single;
      expect((await service.requireEnabled(id)).enabled, isTrue);
      await service.setEnabled(id, false);
      final lookup = adapter.source(id);
      final cancel = Completer<void>();
      await expectLater(
        lookup('样本', cancel.future),
        rejected(AnimeGatewayError.denied),
      );
      expect(sent, isEmpty);
      await service.setEnabled(id, true);
      final result = await lookup('合成 & 例', cancel.future);
      expect(sent.single.url.queryParameters, {'q': '合成 & 例'});
      expect(sent.single.headers['user-agent'], startsWith('Mozilla/5.0'));
      expect(sent.single.headers['accept-language'], contains('zh'));
      expect(sent.single.headers['referer'], '$origin/');
      expect(result.items.single.name, '合成剧集');
      expect(result.items.single.sourceRef, '$origin/show/2');
    });

    test('无签名 API 以 UTF-8 发 JSON，返回不透明来源标识', () async {
      final id = await enableRule({
        ...pageRule,
        'searchMode': 'api',
        'chapterMode': 'api',
        'searchApiConfig': {
          'request': {
            'method': 'POST',
            'url': '$origin/api',
            'headers': {
              'Accept': 'application/json',
              'Referer': '$origin/client',
              'Origin': origin,
              'X-Requested-With': 'XMLHttpRequest',
              'X-Public': 'local',
            },
            'bodyType': 'json',
            'body': {'name': '@keyword'},
          },
        },
      });
      respond = (_) => http.Response('{"data":[{"name":"ok","url":17}]}', 200);
      final result = await search(id);
      expect(sent.single.method, 'POST');
      expect(sent.single.headers['accept'], 'application/json');
      expect(sent.single.headers['referer'], '$origin/client');
      expect(sent.single.headers['origin'], origin);
      expect(sent.single.headers['x-requested-with'], 'XMLHttpRequest');
      expect(sent.single.headers['x-public'], 'local');
      expect(jsonDecode(utf8.decode(sent.single.bodyBytes)), {
        'name': '合成 & 例',
      });
      expect(result.items.single.sourceRef, '17');
    });

    test('导入的 API Cookie 只供当前工作区原站原阶段使用，跨站、分享、停用均不带出', () async {
      final rule = {
        ...pageRule,
        'searchMode': 'api',
        'searchApiConfig': {
          'request': {
            'url': '$origin/api',
            'headers': {'Cookie': 'site=sample'},
          },
        },
      };
      final id = (await service.importKazumi(jsonEncode(rule))).single;
      final safe = (await service.installed()).single.rule!;
      expect(safe.searchApiConfig.request.headers, isEmpty);
      expect(exportRuleForShare(safe).json, isNot(contains('site=sample')));
      respond = (request) => request.url.host == 'source.example.test'
          ? http.Response('', 302, headers: {'location': 'https://cdn.example.test/find'})
          : http.Response('{"data":[{"name":"ok","url":17}]}', 200);
      await search(id);
      expect(sent.first.headers['cookie'], 'site=sample');
      expect(sent.last.headers['cookie'], isNull);
      expect(adapter.cookieJar.headersFor(id, Uri.parse(origin)), isEmpty);
      respond = (_) => http.Response('<section><a href="/play">ep1</a></section>', 200);
      await adapter.chapters(id, '$origin/item', Completer<void>().future);
      expect(sent.last.headers['cookie'], isNull);
      await service.setEnabled(id, false);
      await service.setEnabled(id, true);
      respond = (_) => http.Response('{"data":[]}', 200);
      await search(id);
      expect(sent.last.headers['cookie'], isNull);
    });

    test('仅手动打开实际验证页，验证后的会话仅交回原番源和站点，停用后撤销', () async {
      final id = await enableRule(pageRule);
      final second = await enableRule({...pageRule, 'name': '另一个番源'});
      final bridge = _InteractiveSource();
      const other = 'https://site.example.test:8443';
      respond = (req) {
        if (req.url.host == 'source.example.test') {
          return http.Response(
            '',
            302,
            headers: {'location': '$other/show/find?q=sample'},
          );
        }
        if (req.headers['cookie'] == 'verified=demo') {
          return http.Response('<a href="detail">OK</a>', 200);
        }
        return http.Response(
          '<html><title>Just a moment...</title></html>',
          503,
        );
      };
      final hit = await search(id);
      expect(hit.captchaDetected, isTrue);
      expect(bridge.opened.isCompleted, isFalse);
      final verification = adapter.verifySource(
        id,
        bridge,
        cancel: Completer<void>().future,
      );
      final target = await bridge.opened.future.timeout(
        const Duration(seconds: 2),
      );
      expect(target.toString(), '$other/show/find?q=sample');
      expect(bridge.session, isNotEmpty);
      bridge.completed.complete(
        const AnimeSourceVerification(
          cookie: 'verified=demo',
          userAgent: 'TestWebView',
        ),
      );
      expect(await verification, isTrue);
      expect(sent, hasLength(2));
      final verified = await search(id);
      expect(verified.items.single.sourceRef, '$other/show/detail');
      expect(sent.last.headers['user-agent'], 'TestWebView');
      expect(sent[2].headers['cookie'], isNull);
      expect((await search(second)).captchaDetected, isTrue);
      expect(sent.last.headers['cookie'], isNull);
      await service.setEnabled(id, false);
      expect(adapter.cookieJar.headersFor(id, target), isEmpty);
      await service.setEnabled(id, true);
      await expectLater(
        adapter.verifySource(id, bridge, cancel: Completer<void>().future),
        rejected(AnimeGatewayError.denied),
      );
    });

    test('取消验证关闭窗口，迟到的 Cookie 不生效，普通 503 不是验证码', () async {
      final id = await enableRule(pageRule);
      final bridge = _InteractiveSource();
      respond = (_) => http.Response('<html>captcha</html>', 403);
      expect((await search(id)).captchaDetected, isTrue);
      final stop = Completer<void>();
      final verification = expectLater(
        adapter.verifySource(id, bridge, cancel: stop.future),
        rejected(AnimeGatewayError.cancelled),
      );
      final target = await bridge.opened.future.timeout(
        const Duration(seconds: 2),
      );
      stop.complete();
      await verification;
      expect(bridge.cancelled, isTrue);
      bridge.completed.complete(
        const AnimeSourceVerification(
          cookie: 'late=demo',
          userAgent: 'TestWebView',
        ),
      );
      respond = (_) => http.Response('overloaded', 503);
      await expectLater(search(id), rejected(AnimeGatewayError.http));
      expect(adapter.cookieJar.headersFor(id, target), isEmpty);
    });

    test('规则特有的验证码检测也保留查询参数供用户打开', () async {
      final id = await enableRule({
        ...pageRule,
        'antiCrawlerConfig': {
          'enabled': true,
          'captchaDetectType': 2,
          'captchaDetectValue': 'SITE_CHECK',
        },
      });
      respond = (_) => http.Response('<div>SITE_CHECK</div>', 200);
      expect((await search(id)).captchaDetected, isTrue);
      final bridge = _InteractiveSource()..completed.complete(null);
      expect(
        await adapter.verifySource(
          id,
          bridge,
          cancel: Completer<void>().future,
        ),
        isFalse,
      );
      expect((await bridge.opened.future).queryParameters['q'], '合成 & 例');
      expect(sent, hasLength(1));
    });

    test('自定义验证标记在 503 正文与分集空页上均可识别', () async {
      final id = await enableRule({
        ...pageRule,
        'antiCrawlerConfig': {
          'enabled': true,
          'captchaDetectType': 2,
          'captchaDetectValue': 'SITE_CHECK',
        },
      });
      respond = (_) => http.Response('<div>SITE_CHECK</div>', 503);
      expect((await search(id)).captchaDetected, isTrue);
      respond = (_) => http.Response('<div>SITE_CHECK</div>', 200);
      await expectLater(
        adapter.chapters(id, '$origin/show', Completer<void>().future),
        throwsA(
          isA<AnimeGatewayException>().having(
            (e) => e.requiresVerification,
            'verification',
            isTrue,
          ),
        ),
      );
      final bridge = _InteractiveSource()..completed.complete(null);
      await adapter.verifySource(id, bridge, cancel: Completer<void>().future);
      expect((await bridge.opened.future).path, '/show');
    });

    test('搜索验证页交给手动验证，草稿诊断可识别且不借用已安装会话', () async {
      final id = await enableRule(pageRule);
      final draft = AnimeKazumiRule.fromJson(pageRule);
      final cancel = Completer<void>().future;
      final router = AnimeSourceRouter(onBeforeRequest: () => true);
      addTearDown(router.close);
      for (final status in [200, 403, 503]) {
        respond = (_) => http.Response.bytes(
          utf8.encode('<html><title>搜索验证</title><input placeholder="请输入验证码"></html>'),
          status,
        );
        final hit = await router.retrySource(id, '查询', adapter.source(id));
        expect(hit.status, AnimeSearchStatus.needVerify, reason: 'HTTP $status');
        final diagnostic = await adapter.testSearch(draft, '草稿', cancel);
        expect(diagnostic.captchaDetected, isTrue);
        expect(diagnostic.trace.last.step, 'captcha');
      }
      final bridge = _InteractiveSource()..completed.complete(null);
      await adapter.verifySource(id, bridge, cancel: cancel);
      expect((await bridge.opened.future).queryParameters['q'], '查询');
      respond = (_) => http.Response.bytes(utf8.encode('<a href="/show">验证码的秘密</a>'), 200);
      final hit = await router.retrySource(id, '验证码', adapter.source(id));
      expect(hit.status, AnimeSearchStatus.ok);
      expect(hit.value!.items.single.name, '验证码的秘密');
    });

    test('503 验证页的异常等待头不阻断其他来源，也不让验证入口进入限流', () async {
      final id = await enableRule(pageRule);
      final router = AnimeSourceRouter(onBeforeRequest: () => true, now: () => now);
      addTearDown(router.close);
      respond = (_) => http.Response.bytes(utf8.encode('<title>搜索验证</title>'), 503,
          headers: {'Retry-After': '9000000000000'});
      final hits = await router.search<AnimeRuleSearchResult>('合成', {
        id: adapter.source(id),
        '正常': (_, _) async => const AnimeRuleSearchResult([], []),
      }).toList();
      expect(hits.map((hit) => hit.status), unorderedEquals([AnimeSearchStatus.needVerify, AnimeSearchStatus.ok]));
      expect(hits.every((hit) => hit.retryAt == null), isTrue);
    });

    test('429 长冷却结束后仍可手动验证，保留时间到期即拒绝', () async {
      final id = await enableRule(pageRule);
      final router = AnimeSourceRouter(onBeforeRequest: () => true, now: () => now);
      addTearDown(router.close);
      respond = (_) => http.Response.bytes(utf8.encode('<title>搜索验证</title>'), 429,
          headers: {'Retry-After': '7200'});
      final hit = await router.retrySource(id, '查询', adapter.source(id));
      expect(hit.status, AnimeSearchStatus.needVerify);
      expect(hit.retryAt, now.add(const Duration(hours: 1)));
      now = hit.retryAt!;
      final bridge = _InteractiveSource()..completed.complete(null);
      final cancel = Completer<void>().future;
      await adapter.verifySource(id, bridge, cancel: cancel);
      expect(bridge.opened.isCompleted, isTrue);
      now = now.add(const Duration(minutes: 15));
      await expectLater(adapter.verifySource(id, bridge, cancel: cancel), rejected(AnimeGatewayError.denied));
    });

    test('API 搜索配 XPath 选集，验证检测不依赖搜索结果格式或安装状态', () async {
      final rule = {
        ...pageRule,
        'searchMode': 'api',
        'chapterMode': 'xpath',
        'searchApiConfig': {
          'request': {'url': '$origin/api'},
        },
        'antiCrawlerConfig': {
          'enabled': true,
          'captchaDetectType': 2,
          'captchaDetectValue': 'SITE_CHECK',
        },
      };
      final id = await enableRule(rule);
      final draft = AnimeKazumiRule.fromJson(rule);
      final cancel = Completer<void>().future;
      for (final status in [200, 503]) {
        respond = (_) => http.Response('<div>SITE_CHECK</div>', status);
        expect((await adapter.testSearch(draft, '草稿', cancel)).captchaDetected, isTrue);
        await expectLater(
          adapter.chapters(id, '$origin/show', cancel),
          throwsA(isA<AnimeGatewayException>().having((e) => e.requiresVerification, '验证', isTrue)),
        );
      }
      final bridge = _InteractiveSource()..completed.complete(null);
      await adapter.verifySource(id, bridge, cancel: cancel);
      expect((await bridge.opened.future).path, '/show');
      respond = (_) => http.Response(
        '<script>var SITE_CHECK = false;</script><section><a href="/play">EP1</a></section>',
        200,
      );
      final chapters = await adapter.chapters(id, '$origin/show', cancel);
      expect(chapters.roads.single.episodes.single.number, 1);
    });

    for (final body in ['<div>SITE_CHECK</div>', '<div>输入验证码</div>']) {
      test('429 验证页保留重试时间与跨源冷却 $body', () async {
        final id = await enableRule({
          ...pageRule,
          'antiCrawlerConfig': {
            'enabled': true,
            'captchaDetectType': 2,
            'captchaDetectValue': 'SITE_CHECK',
          },
        });
        final router = AnimeSourceRouter(onBeforeRequest: () => true, now: () => now);
        addTearDown(router.close);
        respond = (_) => http.Response.bytes(utf8.encode(body), 429, headers: {'Retry-After': '7'});
        final hit = await router.retrySource(id, '查询', adapter.source(id));
        expect(hit.status, AnimeSearchStatus.needVerify);
        expect(hit.retryAt, now.add(const Duration(seconds: 7)));
        final bridge = _InteractiveSource()..completed.complete(null);
        await adapter.verifySource(id, bridge, cancel: Completer<void>().future);
        expect((await bridge.opened.future).queryParameters['q'], '查询');
        final other = await enableRule({...pageRule, 'name': '另一来源'});
        await expectLater(search(other), rejected(AnimeGatewayError.rateLimited));
        expect(sent, hasLength(1));
      });
    }

    test('草稿可联测搜索和分集，不安装规则，每步重新检查联网权限', () async {
      final draft = AnimeKazumiRule.fromJson(pageRule);
      final cancel = Completer<void>().future;
      final hits = await adapter.testSearch(draft, '合成', cancel);
      final ref = hits.items.single.sourceRef;
      allow = () => false;
      await expectLater(
        adapter.testChapters(draft, ref, cancel),
        rejected(AnimeGatewayError.denied),
      );
      expect(sent, hasLength(1));
      allow = () => true;
      respond = (_) => http.Response(
        '<section><a href="/media/2.mp4">EP2</a></section>',
        200,
      );
      final result = await adapter.testChapters(draft, ref, cancel);
      final episode = result.roads.single.episodes.single;
      expect(sent.last.url.toString(), ref);
      expect(episode.number, 2);
      expect(episode.url, '$origin/media/2.mp4');
      expect(result.trace.last.count, 1);
      expect(await service.installed(), isEmpty);
    });

    test('分集 POST 把原始来源同时交给 JSON 正文和播放页模板', () async {
      final id = await enableRule({
        ...pageRule,
        'chapterMode': 'api',
        'chapterApiConfig': {
          'request': {
            'method': 'POST',
            'url': '$origin/episodes',
            'bodyType': 'json',
            'body': {'ref': '@source'},
          },
          'episodePage': {'url': '$origin/play/@source/@episodeUrl'},
        },
      });
      respond = (_) => http.Response(
        '{"data":{"roads":[{"episodes":[{"name":"SP1","url":"a"}]}]}}',
        200,
      );
      final result = await adapter.chapters(id, '42', Completer<void>().future);
      expect(sent.single.method, 'POST');
      expect(jsonDecode(utf8.decode(sent.single.bodyBytes)), {'ref': '42'});
      final episode = result.roads.single.episodes.single;
      expect(episode.url, '$origin/play/42/a');
      expect(episode.kind, AnimeEpisodeKind.special);
    });

    test('分集入口不能用搜索结果扩权到其他域名', () async {
      final id = await enableRule(pageRule);
      final cancel = Completer<void>().future;
      const ref = 'https://other.example.test/show/2';
      await expectLater(
        adapter.chapters(id, ref, cancel),
        rejected(AnimeGatewayError.denied),
      );
      await expectLater(
        adapter.testChapters(AnimeKazumiRule.fromJson(pageRule), ref, cancel),
        rejected(AnimeGatewayError.denied),
      );
      expect(sent, isEmpty);
    });

    test('签名脚本跨线路允许长篇，按单路拒绝超长结果', () async {
      await enablePackage(
        packAnimePlugin(
          manifest: animeManifest(),
          license: 'MIT',
          script: '''
defineAnimeSource({
  episodes: ({sourceRef}) => ({
    type: 'Done',
    value: ['a', 'b'].map(name => ({
      name,
      episodes: Array.from({length:Number(sourceRef)}, (_,i) => ({name:'EP'+i,url:String(i)}))
    }))
  })
});
''',
        ),
      );
      final stop = Completer<void>();
      final result = await adapter.chapters(sample, '6000', stop.future);
      expect(result.roads.map((r) => r.episodes.length), [6000, 6000]);
      await expectLater(
        adapter.chapters(sample, '10001', stop.future),
        rejected(AnimeGatewayError.invalidResponse),
      );
    });

    test('签名脚本验证由宿主持有且不会把响应头凭据交回脚本', () async {
      await enablePackage(
        packAnimePlugin(
          manifest: animeManifest(),
          license: 'MIT',
          script:
              '''
defineAnimeSource({
  search(input, state) {
    if (!state) return {
      type: 'NeedHttp',
      plan: {method:'GET', uri:'$origin/list?query=sample'},
      continuation:1
    };
    if (input.response.headers['set-cookie'] || input.response.headers.cookie) throw Error();
    return {type:'Done', value:[{name:input.response.body,sourceRef:'ok'}]};
  }
});
''',
        ),
      );
      respond = (req) => req.headers['cookie'] == 'verified=demo'
          ? http.Response(
              'catalog',
              200,
              headers: {'set-cookie': 'session=sample'},
            )
          : http.Response('<title>Just a moment...</title>', 200);
      expect((await search(sample)).captchaDetected, isTrue);
      final bridge = _InteractiveSource();
      bridge.completed.complete(
        const AnimeSourceVerification(
          cookie: 'verified=demo',
          userAgent: 'TestWebView',
        ),
      );
      expect(
        await adapter.verifySource(
          sample,
          bridge,
          cancel: Completer<void>().future,
        ),
        isTrue,
      );
      expect((await bridge.opened.future).query, 'query=sample');
      expect((await search(sample)).items.single.name, 'catalog');
      expect(sent.last.headers['user-agent'], 'TestWebView');
    });

    test('签名脚本取得 429 验证页，由宿主保存入口并保留冷却', () async {
      await enablePackage(
        packAnimePlugin(
          manifest: animeManifest(),
          license: 'MIT',
          script: '''
defineAnimeSource({
  search() {
    return {type:'NeedHttp',plan:{method:'GET',uri:'$origin/list'},continuation:1};
  }
});
''',
        ),
      );
      final router = AnimeSourceRouter(onBeforeRequest: () => true, now: () => now);
      addTearDown(router.close);
      respond = (_) => http.Response.bytes(
        utf8.encode('<title>搜索验证</title>'),
        429,
        headers: {'Retry-After': '11'},
      );
      final hit = await router.retrySource(sample, '查询', adapter.source(sample));
      expect(hit.status, AnimeSearchStatus.needVerify);
      expect(hit.retryAt, now.add(const Duration(seconds: 11)));
      final bridge = _InteractiveSource()..completed.complete(null);
      await adapter.verifySource(sample, bridge, cancel: Completer<void>().future);
      expect((await bridge.opened.future).path, '/list');
      await expectLater(search(sample), rejected(AnimeGatewayError.rateLimited));
      expect(sent, hasLength(1));
    });

    test('签名脚本分集与解析共用内部标识，拒收坏分集和停用后的请求', () async {
      await enablePackage(
        packAnimePlugin(
          manifest: animeManifest(),
          license: 'MIT',
          script:
              '''
defineAnimeSource({
  episodes: ({sourceRef}) => ({
    type: 'Done',
    value: [{name:'main', episodes: [
      {name:'EP2', url:sourceRef === 'bad' ? null : sourceRef + '-2', number:2, kind:'regular'}
    ]}]
  }),
  resolve: ({url}) => ({type:'Done', value:{url:'$origin/' + url + '.mp4'}})
});
''',
        ),
      );
      final cancel = Completer<void>().future;
      final result = await adapter.chapters(sample, 'show', cancel);
      final episode = result.roads.single.episodes.single;
      expect(episode.url, 'show-2');
      expect(episode.kind, AnimeEpisodeKind.regular);
      expect(episode.number, 2);
      final input = {'url': episode.url};
      expect(await adapter.resolve(sample, input, cancel), {
        'url': '$origin/show-2.mp4',
      });
      await expectLater(
        adapter.chapters(sample, 'bad', cancel),
        rejected(AnimeGatewayError.invalidResponse),
      );
      await service.setEnabled(sample, false);
      await expectLater(
        adapter.resolve(sample, input, cancel),
        rejected(AnimeGatewayError.denied),
      );
      expect(sent, isEmpty);
    });

    test('无签名规则的 Host 覆写、回环与主机模板均不触网', () async {
      for (final config in [
        {
          'url': '$origin/search',
          'headers': {'Host': 'internal.example.test'},
        },
        {'url': 'https://127.0.0.1/search'},
        {'url': 'https://@keyword.example.test/search'},
      ]) {
        final id = await enableRule({
          ...pageRule,
          'searchMode': 'api',
          'searchApiConfig': {'request': config},
        });
        await expectLater(
          adapter.source(id)('test', Completer<void>().future),
          rejected(AnimeGatewayError.denied),
        );
      }
      expect(sent, isEmpty);
    });

    for (final chapters in [false, true]) {
      test('规则停用打断在途${chapters ? '分集' : '搜索'}，迟到的结果不会重新生效', () async {
        Future<Object> request(String id) => chapters
            ? adapter.chapters(id, '$origin/show/2', Completer<void>().future)
            : search(id);
        final id = await enableRule(pageRule);
        final pending = Completer<http.Response>();
        final started = Completer<void>();
        respond = (_) {
          started.complete();
          return pending.future;
        };
        final result = expectLater(
          request(id),
          rejected(AnimeGatewayError.cancelled),
        );
        await started.future.timeout(const Duration(seconds: 3));
        try {
          await service.setEnabled(id, false);
          await result.timeout(const Duration(seconds: 2));
        } finally {
          pending.complete(http.Response('late', 200));
        }
        await expectLater(request(id), rejected(AnimeGatewayError.denied));
        expect(sent, hasLength(1));
      });
    }

    test('签名声明式仍逐次检查联网策略，并与体检共享配额', () async {
      final bytes = packAnimePlugin(
        manifest: animeManifest(mode: 'declarative')
          ..['pacing'] = {'requests': 1, 'windowMs': 60000},
        license: 'MIT',
        rule: pageRule,
      );
      await enablePackage(bytes);
      allow = () => false;
      await expectLater(search(sample), rejected(AnimeGatewayError.denied));
      expect(sent, isEmpty);
      allow = () => true;
      expect((await search(sample)).items.single.name, '合成剧集');
      expect(
        () => window.reserve(
          parseAnimePluginPackage(bytes).manifest,
          Uri.parse(origin),
        ),
        rejected(AnimeGatewayError.rateLimited),
      );
      await expectLater(
        search(sample),
        rejected(AnimeGatewayError.rateLimited),
      );
      expect(sent, hasLength(1));
    });

    test('无签名搜索收到 429，同主机跨轨冷却并在届满后放行', () async {
      final id = await enableRule(pageRule);
      await enablePackage(
        packAnimePlugin(
          manifest: animeManifest(mode: 'declarative'),
          license: 'MIT',
          rule: pageRule,
        ),
      );
      respond = (_) => http.Response('', 429, headers: {'Retry-After': '7'});
      await expectLater(search(id), rejected(AnimeGatewayError.rateLimited));
      now = now.add(const Duration(seconds: 6));
      await expectLater(search(id), rejected(AnimeGatewayError.rateLimited));
      await expectLater(
        search(sample),
        rejected(AnimeGatewayError.rateLimited),
      );
      expect(sent, hasLength(1));
      now = now.add(const Duration(seconds: 1));
      respond = (_) => http.Response('<a href="/show/1">ok</a>', 200);
      expect((await search(sample)).items.single.name, 'ok');
      window.coolDown(Uri.parse(origin), const Duration(seconds: 10));
      await expectLater(search(id), rejected(AnimeGatewayError.rateLimited));
      expect(sent, hasLength(2));
    });

    test('分块 429 正文超过上限仍按响应头冷却，不向解析器交付截断内容', () async {
      final gateway = AnimeGatewayHttp(
        'Test',
        client: MockClient.streaming((_, _) async => http.StreamedResponse(
          Stream.fromIterable([utf8.encode('<div>captcha</div>'), Uint8List(100)]),
          429,
          headers: {'retry-after': '13'},
        )),
      );
      addTearDown(gateway.close);
      await expectLater(
        gateway.send('GET', Uri.parse(origin), action: 'search', limit: 64),
        throwsA(
          isA<AnimeGatewayException>()
              .having((e) => e.requiresVerification, '验证', isFalse)
              .having((e) => e.code, '分类', AnimeGatewayError.rateLimited)
              .having((e) => e.retryAfter, '等待', const Duration(seconds: 13)),
        ),
      );
    });

    test('429 等待分块验证页期间，同主机已经进入冷却', () async {
      final id = await enableRule(pageRule);
      final reading = Completer<void>();
      final body = StreamController<List<int>>(onListen: reading.complete);
      final delayed = AnimeExtensionSearch(
        service: service,
        window: window,
        onBeforeRequest: () => true,
        createClient: () => MockClient.streaming((_, _) async => http.StreamedResponse(
          body.stream,
          429,
          headers: {'retry-after': '13'},
        )),
      );
      addTearDown(delayed.close);
      final result = expectLater(delayed.source(id)('合成', Completer<void>().future), rejected(AnimeGatewayError.rateLimited));
      await reading.future.timeout(const Duration(seconds: 2));
      try {
        expect(() => window.reserve(null, Uri.parse(origin)), rejected(AnimeGatewayError.rateLimited));
      } finally {
        await body.close();
        await result;
      }
    });

    test('体检只接受已启用的签名来源，停用中断该源的在途请求', () async {
      final started = Completer<void>();
      final response = Completer<http.Response>();
      final router = AnimeSourceRouter(
        onBeforeRequest: () => true,
        window: window,
        client: MockClient((request) async {
          started.complete();
          return response.future;
        }),
      );
      addTearDown(router.close);
      final rule = await enableRule(pageRule);
      await expectLater(
        adapter.probeEnabled(rule, router),
        rejected(AnimeGatewayError.denied),
      );
      await installAnimeExample(
        service,
        packAnimePlugin(
          manifest: {
            ...animeManifest(),
            'routes': [
              {'id': 'main', 'name': '默认', 'url': '$origin/health'},
            ],
          },
          license: 'MIT',
          script: 'defineAnimeSource({});',
        ),
        signer: signer,
      );
      await service.setEnabled(sample, false);
      await expectLater(
        adapter.probeEnabled(sample, router),
        rejected(AnimeGatewayError.denied),
      );
      expect(started.isCompleted, isFalse);
      await service.setEnabled(sample, true);
      final stopped = expectLater(
        adapter.probeEnabled(sample, router),
        rejected(AnimeGatewayError.cancelled),
      );
      await started.future.timeout(const Duration(seconds: 3));
      await service.setEnabled(sample, false);
      await stopped.timeout(const Duration(seconds: 2));
      response.complete(http.Response('', 200));
    });

    test('共享解析器在同步计算中取消并等待隔离线程退出', () async {
      final started = ReceivePort();
      addTearDown(started.close);
      final stop = Completer<void>();
      final outcome = expectLater(
        runAnimeParser(
          started.sendPort,
          _busyParser,
          cancel: stop,
          timeout: const Duration(seconds: 6),
        ),
        throwsA(
          isA<AnimeScriptException>().having(
            (e) => e.code,
            'code',
            AnimeScriptError.cancelled,
          ),
        ),
      );
      await started.first.timeout(const Duration(seconds: 3));
      stop.complete();
      await outcome.timeout(const Duration(seconds: 2));
    });

    test('共享解析器到达预算后中断同步解析，不再返回迟到结果', () async {
      final started = ReceivePort();
      addTearDown(started.close);
      await expectLater(
        runAnimeParser(
          started.sendPort,
          _busyParser,
          cancel: Completer<void>(),
          timeout: const Duration(milliseconds: 100),
        ).timeout(const Duration(seconds: 2)),
        throwsA(
          isA<AnimeScriptException>().having(
            (e) => e.code,
            'code',
            AnimeScriptError.budgetExceeded,
          ),
        ),
      );
    });

    test('签名声明式规则的请求路径不能超出清单', () async {
      final manifest = animeManifest(mode: 'declarative');
      final network = manifest['network']! as List<Map<String, Object?>>;
      network.single['pathPrefix'] = '/allowed/';
      await enablePackage(
        packAnimePlugin(manifest: manifest, license: 'MIT', rule: pageRule),
      );
      await expectLater(search(sample), rejected(AnimeGatewayError.denied));
      await expectLater(
        adapter.chapters(sample, '$origin/show/2', Completer<void>().future),
        rejected(AnimeGatewayError.denied),
      );
      expect(sent, isEmpty);
    });

    test('签名扩展只获搜索能力时拒绝调用分集和解析入口', () async {
      await enablePackage(
        packAnimePlugin(
          manifest: animeManifest()..['capabilities'] = ['search'],
          license: 'MIT',
          script: '''
const done = () => ({type:'Done', value:[]});
defineAnimeSource({search:done, episodes:done, resolve:done});
''',
        ),
      );
      final cancel = Completer<void>().future;
      await expectLater(
        adapter.chapters(sample, 'show', cancel),
        rejected(AnimeGatewayError.denied),
      );
      await expectLater(
        adapter.resolve(sample, const <String, Object?>{}, cancel),
        rejected(AnimeGatewayError.denied),
      );
      expect(sent, isEmpty);
    });

    test('签名脚本在真实 QuickJS 执行并归一化名称与内部标识', () async {
      await enablePackage(
        packAnimePlugin(
          manifest: animeManifest(),
          license: 'MIT',
          script: '''
defineAnimeSource({search: ({keyword}) => ({
  type: 'Done',
  value: keyword === 'bad' ? [{name:'bad'}] : [{name:keyword, sourceRef:'id-2'}]
})});
''',
        ),
      );
      final result = await search(sample);
      expect(result.items.single.name, '合成 & 例');
      expect(result.items.single.sourceRef, 'id-2');
      await expectLater(
        adapter.source(sample)('bad', Completer<void>().future),
        rejected(AnimeGatewayError.invalidResponse),
      );
      expect(sent, isEmpty);
    });

    test('单源取消打断门禁等待，迟到放行不触发请求', () async {
      final id = await enableRule(pageRule);
      final gate = Completer<bool>();
      final started = Completer<void>();
      allow = () {
        started.complete();
        return gate.future;
      };
      final stop = Completer<void>();
      final result = expectLater(
        adapter.source(id)('合成', stop.future),
        rejected(AnimeGatewayError.cancelled),
      );
      await started.future.timeout(const Duration(seconds: 3));
      try {
        stop.complete();
        await result.timeout(const Duration(seconds: 2));
      } finally {
        gate.complete(true);
      }
      await adapter.close();
      expect(sent, isEmpty);
    });
  });
}
