part of 'anime_extension_router_test.dart';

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
      expect(sent.single.followRedirects, isFalse);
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
            'headers': {'Accept': 'application/json'},
            'bodyType': 'json',
            'body': {'name': '@keyword'},
          },
        },
      });
      respond = (_) => http.Response('{"data":[{"name":"ok","url":17}]}', 200);
      final result = await search(id);
      expect(sent.single.method, 'POST');
      expect(sent.single.headers['accept'], 'application/json');
      expect(jsonDecode(utf8.decode(sent.single.bodyBytes)), {
        'name': '合成 & 例',
      });
      expect(result.items.single.sourceRef, '17');
    });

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
