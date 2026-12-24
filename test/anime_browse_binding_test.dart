import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:superxd/app_anime_binding.dart';
import 'package:superxd/domain/anime_catalog.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/gateway/anime/anime_gateway_workspace.dart';
import 'package:superxd/toolbox/cinema/anime/anime_browse_port.dart';

final class _Policy extends ChangeNotifier implements NetworkPolicy {
  bool _local = false;

  void useLocal() {
    _local = true;
    notifyListeners();
  }

  @override
  bool allows(NetworkService service) => !_local || service != NetworkService.animeAuto;
}

const _show = {'id': 21, 'name': '合成星球', 'air_weekday': 1};

http.Response _reply(Object data) => http.Response.bytes(utf8.encode(jsonEncode(data)), 200);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AnimeBrowsePort browse;
  late _Policy policy;
  late FutureOr<http.Response> Function(http.Request request) respond;
  late List<http.Request> requests;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    final root = await Directory.systemTemp.createTemp('anime-browse-');
    addTearDown(() => root.delete(recursive: true));
    policy = _Policy();
    addTearDown(policy.dispose);
    requests = [];
    final workspace = await openAnimeGatewayWorkspace(
      root,
      network: policy,
      createClient: () => MockClient((request) async {
        requests.add(request);
        return respond(request);
      }),
    );
    addTearDown(workspace.close);
    browse = bindAnimeGatewayUi(workspace).browse!;
  });

  test('首页降级后保留原始条数与来源，继续加载不混用趋势榜的偏移量', () async {
    respond = (request) {
      if (request.url.host == 'next.bgm.tv') return http.Response('', 503);
      return _reply({
        'total': 3,
        'data': [null, _show],
      });
    };
    final first = await browse.discover(userInitiated: false);
    expect(first.items.single.subjectId, 'bgm:21');
    expect((first.source, first.hasMore, first.nextOffset), (AnimeCatalogSource.api, true, 2));
    await browse.discover(offset: first.nextOffset, source: first.source);
    expect(requests.map((request) => request.url.host), ['next.bgm.tv', 'api.bgm.tv', 'api.bgm.tv']);
    expect(requests.last.url.queryParameters['offset'], '2');
  });

  test('旧版日历和季度局部失败保留可用结果与限流等待时间', () async {
    respond = (request) => switch (request.url.path) {
      '/p1/calendar' => http.Response('', 503),
      '/calendar' => _reply([
        {
          'weekday': {'id': 2},
          'items': [_show],
        },
      ]),
      _ when request.url.queryParameters['offset'] == '0' => _reply({
        'total': 2,
        'data': [_show],
      }),
      _ => http.Response('', 429, headers: {'Retry-After': '8'}),
    };
    final week = await browse.calendar(userInitiated: false);
    expect(week.source, AnimeCatalogSource.api);
    expect(week[2]!.single.airWeekday, 2);
    final season = await browse.calendar(year: 2026, quarter: 1);
    expect(season[1]!.single.bangumiId, 21);
    expect(season.partial, isTrue);
    expect(season.failure?.code, AnimeGatewayError.rateLimited);
    expect(season.failure?.retryAfter, const Duration(seconds: 8));
  });

  test('结构化搜索优先于展示文本，保留包含编号与空格的完整标签', () async {
    const tag = '校园,治愈 id:1';
    respond = (request) => request.method == 'GET'
        ? _reply(_show)
        : _reply({
            'data': [_show],
          });
    final query = AnimeBangumiSearchQuery.structured(tags: [tag], sort: 'rank', score: '8..');
    await browse.searchSubjects('tag:$tag', structured: query);
    expect(requests.single.method, 'POST');
    expect(jsonDecode(requests.single.body), query.toBody());
    await browse.searchSubjects('id:21 tag:缺失').then((page) => expect(page.items, isEmpty));
  });

  test('推荐、搜索和季度各自取消在途访问，取消后不尝试备用主机', () async {
    final cancelled = throwsA(isA<AnimeCatalogFailure>().having((e) => e.code, '错误分类', AnimeGatewayError.cancelled));
    for (final run in <Future<Object> Function(Future<void>)>[
      (cancel) => browse.discover(cancel: cancel),
      (cancel) => browse.searchSubjects('星球', cancel: cancel),
      (cancel) => browse.calendar(year: 2026, quarter: 1, cancel: cancel),
    ]) {
      final started = Completer<void>();
      final delayed = Completer<http.Response>();
      respond = (request) {
        started.complete();
        return delayed.future;
      };
      final stop = Completer<void>();
      final result = expectLater(run(stop.future), cancelled);
      await started.future;
      stop.complete();
      await result.timeout(const Duration(seconds: 2));
      delayed.complete(http.Response('', 503));
    }
    expect(requests, hasLength(3));
  });

  test('切到仅本机取消自动访问，保留用户主动发起的搜索', () async {
    final auto = Completer<http.Response>();
    final manual = Completer<http.Response>();
    final launched = Completer<void>();
    respond = (request) {
      if (requests.length == 2) launched.complete();
      return request.url.host == 'next.bgm.tv' ? auto.future : manual.future;
    };
    final cancelled = throwsA(isA<AnimeCatalogFailure>().having((e) => e.code, '错误分类', AnimeGatewayError.cancelled));
    final automatic = expectLater(browse.discover(userInitiated: false), cancelled);
    final search = browse.searchSubjects('星球');
    await launched.future;
    policy.useLocal();
    await automatic.timeout(const Duration(seconds: 2));
    auto.complete(http.Response('', 503));
    manual.complete(
      _reply({
        'data': [_show],
      }),
    );
    expect((await search).items.single.bangumiId, 21);
    await expectLater(
      browse.calendar(userInitiated: false),
      throwsA(isA<AnimeCatalogFailure>().having((e) => e.code, '错误分类', AnimeGatewayError.denied)),
    );
    expect(requests, hasLength(2));
  });
}
