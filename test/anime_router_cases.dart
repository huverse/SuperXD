part of 'anime_extension_router_test.dart';

void animeRouterTests() {
  const deadline = Duration(seconds: 3);
  final cancelled = isA<AnimeGatewayException>().having((e) => e.code, 'code', AnimeGatewayError.cancelled);

  AnimeSourceRouter router({
    int concurrency = 2,
    int failureThreshold = 3,
    DateTime Function()? now,
    Duration timeout = deadline,
    AnimeBeforeRequest? guard,
    Future<http.Response> Function(http.Request)? serve,
    AnimeRequestWindow? window,
  }) {
    final instance = AnimeSourceRouter(
      concurrency: concurrency,
      failureThreshold: failureThreshold,
      now: now,
      onBeforeRequest: guard ?? () => true,
      client: MockClient(serve ?? (_) async => http.Response('', 200)),
      sourceTimeout: timeout,
      probeTimeout: timeout,
      window: window,
    );
    addTearDown(instance.close);
    return instance;
  }

  AnimePluginManifest manifest(int count, {String id = 'sample', int? requests = 16}) => AnimePluginManifest.decode({
    ...animeManifest(id: id),
    'routes': [
      for (var i = 0; i < count; i++) {'id': 'r$i', 'name': '线路$i', 'url': 'https://source.example.test/r$i'},
    ],
    if (requests != null) 'pacing': {'requests': requests, 'windowMs': 1000},
  });

  group('动漫多源搜索', () {
    test('订阅才调度，慢源未结束也能先拿到快源结果', () async {
      final slow = Completer<String>();
      var calls = 0;
      final stream = router().search<String>('合成', {
        'a': (_, _) {
          calls++;
          return slow.future;
        },
        'b': (query, _) async => query,
      });
      expect(calls, 0);
      final iterator = StreamIterator(stream);
      addTearDown(iterator.cancel);
      expect(await iterator.moveNext().timeout(deadline), isTrue);
      expect(calls, 1);
      expect(iterator.current.sourceId, 'b');
      expect(iterator.current.value, '合成');
      slow.complete('已完成');
      expect(await iterator.moveNext(), isTrue);
      expect(iterator.current.sourceId, 'a');
      expect(await iterator.moveNext(), isFalse);
    });

    test('多批搜索和单源重试共用并发上限，名额释放后依次取用', () async {
      final r = router();
      final started = Completer<void>();
      final release = Completer<void>();
      var active = 0, peak = 0, calls = 0;
      Future<String> fetch(String query, Future<void> cancel) async {
        calls++;
        active++;
        if (active > peak) peak = active;
        if (calls == 2) started.complete();
        await release.future;
        active--;
        return query;
      }

      final batch = r.search<String>('第一批', {'a': fetch, 'b': fetch, 'c': fetch}).toList();
      final retry = r.retrySource('d', '重试', fetch);
      final second = r.search<String>('第二批', {'e': fetch}).single;
      await started.future.timeout(deadline);
      expect(calls, 2);
      release.complete();
      expect(await batch, hasLength(3));
      expect((await retry).value, '重试');
      expect((await second).value, '第二批');
      expect((peak, calls, active), (2, 5, 0));
    });

    test('单源同步异常不打断其他来源，重试只执行失败源', () async {
      var good = 0, bad = 0;
      final r = router();
      Future<int> retry(String query, Future<void> cancel) {
        if (++bad == 1) throw const FormatException('合成错误');
        return Future.value(bad);
      }

      final results = await r.search<int>('合成', {'a': (_, _) async => ++good, 'b': retry}).toList();
      expect(results.singleWhere((hit) => hit.sourceId == 'a').status, AnimeSearchStatus.ok);
      expect(results.singleWhere((hit) => hit.sourceId == 'b').status, AnimeSearchStatus.failed);
      expect((await r.retrySource('b', '合成', retry)).value, 2);
      expect(good, 1);
    });

    test('单源超时触发底层取消，迟到异常不影响下一源', () async {
      final r = router(concurrency: 1, timeout: const Duration(milliseconds: 50));
      final slow = Completer<String>();
      late Future<void> stopped;
      final results = await r
          .search<String>('合成', {
            'a': (_, cancel) {
              stopped = cancel;
              return slow.future;
            },
            'b': (_, _) async => '继续',
          })
          .toList()
          .timeout(deadline);
      await stopped.timeout(deadline);
      slow.completeError(StateError('迟到'));
      expect(results.singleWhere((hit) => hit.sourceId == 'a').status, AnimeSearchStatus.timeout);
      expect(results.singleWhere((hit) => hit.sourceId == 'b').value, '继续');
    });

    test('取消一个在途源和一个排队源，另一排队源仍可运行', () async {
      final r = router(concurrency: 1);
      final entered = Completer<void>();
      var skipped = 0;
      final result = r.search<int>('合成', {
        'a': (_, cancel) async {
          entered.complete();
          await cancel;
          return 1;
        },
        'b': (_, _) async => ++skipped,
        'c': (_, _) async => 3,
      }).toList();
      await entered.future;
      r.cancelSource('b');
      r.cancelSource('a');
      final hits = await result.timeout(deadline);
      expect(skipped, 0);
      expect(hits.where((hit) => hit.status == AnimeSearchStatus.cancelled), hasLength(2));
      expect(hits.singleWhere((hit) => hit.sourceId == 'c').value, 3);
    });

    test('取消订阅立即中止传输并移除未开始的排队项', () async {
      final r = router(concurrency: 1);
      final entered = Completer<void>();
      late Future<void> stopped;
      var skipped = 0;
      final subscription = r
          .search<int>('合成', {
            'a': (_, cancel) async {
              stopped = cancel;
              entered.complete();
              await cancel;
              return 1;
            },
            'b': (_, _) async => ++skipped,
          })
          .listen((_) => fail('取消后不应继续送达'));
      await entered.future;
      await subscription.cancel().timeout(deadline);
      await stopped.timeout(deadline);
      expect(skipped, 0);
      expect((await r.retrySource('b', '合成', (_, _) async => 2)).value, 2);
    });

    test('连续失败冷却后只放一个探测，成功重置计数', () async {
      var now = DateTime.utc(2026, 12, 23);
      final r = router(now: () => now, failureThreshold: 2);
      var attempts = 0;
      Future<int> failSource(String query, Future<void> cancel) async {
        attempts++;
        throw StateError('合成错误');
      }

      expect((await r.retrySource('a', '合成', failSource)).retryAt, isNull);
      final until = (await r.retrySource('a', '合成', failSource)).retryAt!;
      now = until.subtract(const Duration(microseconds: 1));
      expect((await r.retrySource('a', '合成', failSource)).status, AnimeSearchStatus.coolingDown);
      expect((await r.retrySource('b', '合成', (_, _) async => 1)).value, 1);
      now = until;
      final probe = Completer<int>();
      final started = Completer<void>();
      final recovering = r.retrySource('a', '合成', (_, _) {
        started.complete();
        return probe.future;
      });
      await started.future.timeout(deadline);
      expect((await r.retrySource('a', '合成', failSource)).status, AnimeSearchStatus.coolingDown);
      probe.complete(5);
      expect((await recovering).value, 5);
      expect((await r.retrySource('a', '合成', failSource)).retryAt, isNull);
      expect(attempts, 3);
    });

    test('策略拦截、上游限流和主动取消不计入连续故障', () async {
      final r = router(failureThreshold: 1);
      for (final pair in [
        (AnimeGatewayError.denied, AnimeSearchStatus.denied),
        (AnimeGatewayError.rateLimited, AnimeSearchStatus.rateLimited),
        (AnimeGatewayError.cancelled, AnimeSearchStatus.cancelled),
      ]) {
        final hit = await r.retrySource<int>('a', '合成', (_, _) async => throw AnimeGatewayException(pair.$1));
        expect(hit.status, pair.$2);
      }
      expect((await r.retrySource('a', '合成', (_, _) async => 7)).value, 7);
    });

    test('规则结果标记验证码时，路由交付待验证状态与诊断', () async {
      const result = AnimeRuleSearchResult([], [], captchaDetected: true);
      final hit = await router().retrySource('样本', '测试', (_, _) async => result);
      expect(hit.status, AnimeSearchStatus.needVerify);
      expect(hit.value, same(result));
    });

    test('关闭收回全部在途和排队任务，关闭后不再启动请求', () async {
      final r = router(concurrency: 1);
      final started = Completer<void>();
      var calls = 0;
      final hits = r.search<int>('合成', {
        'a': (_, cancel) async {
          started.complete();
          await cancel;
          return 1;
        },
        'b': (_, _) async => ++calls,
      }).toList();
      await started.future;
      await r.close().timeout(deadline);
      expect((await hits).map((hit) => hit.status), everyElement(AnimeSearchStatus.cancelled));
      expect((await r.retrySource('c', '合成', (_, _) async => ++calls)).status, AnimeSearchStatus.cancelled);
      expect(calls, 0);
    });

    test('空检索或超量批次在排队前拒绝', () {
      final r = router();
      expect(() => r.search<int>('   ', {}), throwsArgumentError);
      expect(() => r.search<int>('合成', {for (var i = 0; i <= animePluginInstallLimit + animeKazumiRuleLimit; i++) '源$i': (_, _) async => i}), throwsArgumentError);
    });
  });

  group('动漫线路体检', () {
    test('默认窗口满后第五条线路等待下一窗口，前四条不会独占额度', () async {
      final paths = <String>[];
      final r = router(
        serve: (req) async {
          paths.add(req.url.path);
          return http.Response('', req.url.path == '/r4' ? 200 : 500);
        },
      );
      final report = await r.probeRoutes(manifest(5, requests: null));
      expect(paths, unorderedEquals([for (var i = 0; i < 5; i++) '/r$i']));
      expect(report.fastest?.id, 'r4');
    });

    test('两批测速共享四路上限，结果按清单顺序且只取最快可用项', () async {
      var active = 0, peak = 0, total = 0;
      final full = Completer<void>();
      final release = Completer<void>();
      final r = router(
        serve: (req) async {
          total++;
          active++;
          if (active > peak) peak = active;
          if (active == 4 && !full.isCompleted) full.complete();
          await release.future;
          active--;
          return http.Response('', req.url.path == '/r1' ? 500 : 204);
        },
      );
      final results = Future.wait([r.probeRoutes(manifest(3)), r.probeRoutes(manifest(5, id: 'other'))]);
      await full.future.timeout(deadline);
      expect(total, 4);
      release.complete();
      for (final report in await results) {
        expect(report.routes.map((line) => line.id), [for (var i = 0; i < report.routes.length; i++) 'r$i']);
        final best = report.fastest!;
        expect(best.health, AnimeRouteHealth.ok);
        expect(best.rttMs, greaterThanOrEqualTo(0));
        expect(
          report.routes.where((e) => e.health == AnimeRouteHealth.ok).map((e) => e.rttMs),
          everyElement(greaterThanOrEqualTo(best.rttMs!)),
        );
      }
      expect((peak, total), (4, 8));
    });

    test('验证头、403 与验证页前缀分开识别，普通 503 仍属不可用', () async {
      final r = router(
        serve: (req) async => switch (req.url.path) {
          '/r0' => http.Response('', 403),
          '/r1' => http.Response('', 200, headers: {'cf-mitigated': 'challenge'}),
          '/r2' => http.Response('<title>Just a Moment</title>', 503),
          _ => http.Response('overloaded', 503),
        },
      );
      final report = await r.probeRoutes(manifest(4));
      expect(report.routes.map((route) => route.health), [
        AnimeRouteHealth.needVerify,
        AnimeRouteHealth.needVerify,
        AnimeRouteHealth.needVerify,
        AnimeRouteHealth.unavailable,
      ]);
      expect(report.fastest, isNull);
    });

    test('线路体检按 UTF-8 读取搜索验证页，429 仍保留冷却', () async {
      for (final status in [200, 429]) {
        final r = router(
          serve: (_) async => http.Response.bytes(
            utf8.encode('<html><title>搜索验证</title></html>'),
            status,
            headers: {'content-type': 'text/html'},
          ),
        );
        final result = (await r.probeRoutes(manifest(1))).routes.single;
        expect(result.health, AnimeRouteHealth.needVerify);
        if (status == 429) {
          final second = (await r.probeRoutes(manifest(1))).routes.single;
          expect(second.health, AnimeRouteHealth.rateLimited);
          expect(second.restricted, isTrue);
        }
      }
    });

    test('429 单独标记并传播主机冷却，冷却内没有额外请求', () async {
      var now = DateTime.utc(2026, 12, 23);
      var requests = 0;
      final r = router(
        now: () => now,
        serve: (req) async =>
            ++requests == 1 ? http.Response('', 429, headers: {'retry-after': '10'}) : http.Response('', 200),
      );
      final remote = (await r.probeRoutes(manifest(1))).routes.single;
      expect(remote.health, AnimeRouteHealth.rateLimited);
      expect(remote.statusCode, 429);
      expect(remote.restricted, isFalse);
      final local = (await r.probeRoutes(manifest(1, id: 'other'))).routes.single;
      expect(local.health, AnimeRouteHealth.rateLimited);
      expect(local.restricted, isTrue);
      expect(requests, 1);
      now = now.add(const Duration(seconds: 10));
      expect((await r.probeRoutes(manifest(1))).fastest?.id, 'r0');
      expect(requests, 2);
    });

    test('体检与脚本共用清单预算，本机限流没有伪造响应头和 RTT', () async {
      final window = AnimeRequestWindow(now: () => DateTime.utc(2026));
      final m = manifest(1, requests: 1);
      window.reserve(m, m.routes.first.url);
      final r = router(window: window, timeout: const Duration(milliseconds: 300));
      final hit = (await r.probeRoutes(m)).routes.single;
      expect(hit.health, AnimeRouteHealth.rateLimited);
      expect(hit.restricted, isTrue);
      expect(hit.rttMs, isNull);
      expect(hit.statusCode, isNull);
    });

    test('只探测声明路径，不跟随重定向也不把跳转当作成功', () async {
      final requests = <http.Request>[];
      final r = router(
        serve: (req) async {
          requests.add(req);
          return http.Response('', 302, headers: {'location': 'https://other.example.test/'});
        },
      );
      final report = await r.probeRoutes(manifest(1));
      expect(requests.single.url, manifest(1).routes.single.url);
      expect(requests.single.followRedirects, isFalse);
      expect(report.fastest, isNull);
      expect(report.routes.single.health, AnimeRouteHealth.unavailable);
    });

    test('未通过联网门禁不触发传输', () async {
      var calls = 0;
      final r = router(
        guard: () => false,
        serve: (req) async {
          calls++;
          return http.Response('', 200);
        },
      );
      final report = await r.probeRoutes(manifest(2));
      expect(calls, 0);
      expect(report.routes.every((item) => item.restricted), isTrue);
      expect(report.fastest, isNull);
    });

    test('请求不响应时到期报告超时，其他线路仍可推荐', () async {
      final slow = Completer<http.Response>();
      final r = router(
        timeout: const Duration(milliseconds: 120),
        serve: (req) async => req.url.path == '/r0' ? await slow.future : http.Response('', 200),
      );
      final report = await r.probeRoutes(manifest(2)).timeout(deadline);
      slow.complete(http.Response('', 200));
      expect(report.routes.first.health, AnimeRouteHealth.timeout);
      expect(report.fastest?.id, 'r1');
    });

    for (final action in ['外部取消', '关闭', '按源取消']) {
      test('$action 终止等待门禁和排队中的所有测速项', () async {
        final entered = Completer<void>();
        final access = Completer<bool>();
        final stop = Completer<void>();
        var calls = 0;
        final r = router(
          guard: () {
            if (!entered.isCompleted) entered.complete();
            return access.future;
          },
          serve: (req) async {
            calls++;
            return http.Response('', 200);
          },
        );
        final checked = expectLater(r.probeRoutes(manifest(6), cancel: stop.future), throwsA(cancelled));
        await entered.future.timeout(deadline);
        switch (action) {
          case '外部取消':
            stop.complete();
          case '关闭':
            await r.close();
          default:
            r.cancelSource('sample');
        }
        await checked.timeout(deadline);
        access.complete(true);
        await Future<void>.delayed(Duration.zero);
        expect(calls, 0);
      });
    }
  });

  group('动漫历史择优与自动切线', () {
    test('同分保留手排，实测延迟较小者优先，故障置后，手动锁定仍优先', () {
      final r = router();
      const matches = {'c': 1.0, 'b': 1.0, 'a': 1.0};
      const rtt = {'a': 250, 'b': 100, 'c': 400};
      expect(r.rankSources(matches), ['c', 'b', 'a']);
      expect(r.rankSources(matches, rttMs: rtt), ['b', 'a', 'c']);
      expect(r.rankSources(matches, rttMs: rtt, unavailable: {'b'}), ['a', 'c', 'b']);
      expect(r.rankSources(matches, lockedSourceId: 'b', unavailable: {'b'}).first, 'b');
    });

    test('匹配度决定同历史顺序，手动锁定始终排第一', () {
      final r = router();
      expect(r.rankSources({'a': .3, 'b': .8}), ['b', 'a']);
      r.recordPlayback('a', success: false);
      r.recordPlayback('b', success: true, firstFrameMs: 10);
      expect(r.rankSources({'a': .1, 'b': 1}, lockedSourceId: 'a'), ['a', 'b']);
      expect(r.rankSources({'a': .1, 'b': 1}, lockedSourceId: 'c'), ['b', 'a']);
    });

    for (final factor in ['成功率', '首帧', '重缓冲']) {
      test('其余维度相同时按$factor择优', () {
        final r = router();
        r.recordPlayback(
          'a',
          success: true,
          firstFrameMs: factor == '首帧' ? 500 : 100,
          rebufferRatio: factor == '重缓冲' ? .3 : 0,
        );
        r.recordPlayback('b', success: true, firstFrameMs: 100);
        if (factor == '成功率') r.recordPlayback('a', success: false);
        expect(r.rankSources({'a': 1, 'b': 1}), ['b', 'a']);
      });
    }

    test('错误统计在写入前拦截，不改变已有排序', () {
      final r = router();
      expect(() => r.rankSources({'a': double.nan}), throwsArgumentError);
      expect(() => r.recordPlayback('a', success: true, firstFrameMs: -1), throwsArgumentError);
      expect(() => r.recordPlayback('a', success: true, firstFrameMs: 1, rebufferRatio: 1.1), throwsArgumentError);
      expect(r.rankSources({'a': 1, 'b': 1}), ['a', 'b']);
    });

    AnimeRouteReport report(
      int before,
      int after, {
      AnimeRouteHealth health = AnimeRouteHealth.ok,
      bool restricted = false,
    }) => AnimeRouteReport(manifest(2), [
      AnimeRouteResult('r0', health, rttMs: before, restricted: restricted),
      AnimeRouteResult('r1', AnimeRouteHealth.ok, rttMs: after),
    ]);
    final choose = AnimeSourceRouter.maybeAutoFailover;

    test('默认关闭、手动锁定和缺少当前线路时不切换', () {
      final health = report(800, 80);
      expect(choose(health, current: 'r0'), isNull);
      expect(choose(health, current: 'r0', enabled: true, locked: true), isNull);
      expect(choose(health, current: 'unknown', enabled: true), isNull);
    });

    test('两个提速门槛同时达标才推荐，等号包含在内', () {
      expect(choose(report(400, 320), current: 'r0', enabled: true)?.selected, 'r1');
      expect(choose(report(401, 321), current: 'r0', enabled: true), isNull);
      expect(choose(report(300, 221), current: 'r0', enabled: true), isNull);
      expect(choose(report(300, 300), current: 'r0', enabled: true), isNull);
    });

    test('真实故障可选择较慢备线，本机策略拦截不误切', () {
      final remote = report(0, 900, health: AnimeRouteHealth.timeout);
      final local = report(0, 900, health: AnimeRouteHealth.rateLimited, restricted: true);
      expect(choose(remote, current: 'r0', enabled: true)?.selected, 'r1');
      expect(choose(local, current: 'r0', enabled: true), isNull);
    });

    test('撤销绑定来源、清单版本和现行线路，最多成功一次', () {
      final change = choose(report(400, 320), current: 'r0', enabled: true)!;
      expect(change.undo(sourceId: 'other', version: 1, current: 'r1'), isNull);
      expect(change.undo(sourceId: 'sample', version: 2, current: 'r1'), isNull);
      expect(change.undo(sourceId: 'sample', version: 1, current: 'r0'), isNull);
      expect(change.undo(sourceId: 'sample', version: 1, current: 'r1'), 'r0');
      expect(change.undo(sourceId: 'sample', version: 1, current: 'r1'), isNull);
    });
  });
}
