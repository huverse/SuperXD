import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:superxd/gateway/anime/anime_bangumi_client.dart';

import 'anime_gateway_bangumi_graph.dart' show registerBangumiGraphTests;
import 'anime_gateway_bangumi_people.dart' show registerBangumiPeopleTests;
import 'anime_gateway_bangumi_query.dart' show registerBangumiQueryTests;

http.Response _reply(Object data) =>
    http.Response.bytes(utf8.encode(jsonEncode(data)), 200);

AnimeBangumiClient _client(
  FutureOr<http.Response> Function(http.Request request) handle, {
  DateTime Function()? now,
  String? token,
  FutureOr<bool> Function()? before,
}) {
  final client = AnimeBangumiClient(
    client: MockClient((request) async => handle(request)),
    accessToken: token,
    now: now,
    onBeforeRequest: before,
  );
  addTearDown(client.close);
  return client;
}

Matcher _failure(AnimeGatewayError code) =>
    throwsA(isA<AnimeGatewayException>().having((e) => e.code, '分类', code));

void registerBangumiTests() {
  registerBangumiQueryTests();
  registerBangumiPeopleTests();
  registerBangumiGraphTests();

  group('Bangumi 发现', () {
    test('SuperXD UA、p1 趋势、去重并排除其他类型和受限条目', () async {
      final client = _client((request) {
        expect(request.method, 'GET');
        expect(request.headers['Authorization'], isNull);
        expect(
          request.headers['User-Agent'],
          'SuperXD/2.0 (https://github.com/huverse/SuperXD)',
        );
        expect(request.url.host, 'next.bgm.tv');
        expect(request.url.path, '/p1/trending/subjects');
        expect(request.url.queryParameters, {
          'type': '2',
          'limit': '5',
          'offset': '10',
        });
        return _reply({
          'total': 20,
          'data': [
            for (final id in [3, 1, 3])
              {
                'subject': {'id': id},
              },
            {
              'subject': {'id': 4, 'nsfw': true},
            },
            {
              'subject': {'id': 5, 'type': 1},
            },
          ],
        });
      });
      final page = await client.fetchTrending(limit: 5, offset: 10);
      expect(page.map((item) => item.id), [3, 1]);
      expect(page.rawCount, 5);
      expect(page.nextOffset, 15);
      expect(page.hasMore, isTrue);
      expect(() => page.clear(), throwsUnsupportedError);
    });
    test('精确定位请求详情，传入凭据只放请求头，不继续分页', () async {
      var requests = 0;
      final client = _client((request) {
        requests++;
        expect(request.url.toString(), 'https://next.bgm.tv/p1/subjects/123');
        expect(request.headers['authorization'], 'Bearer test-token');
        return _reply({'id': 123});
      }, token: 'test-token');
      final query = AnimeBangumiSearchQuery.parse('id:123');
      final page = await client.searchSubjects(query);
      expect(page.single.id, 123);
      expect(page.hasMore, isFalse);
      expect(await client.searchSubjects(query, offset: 1), isEmpty);
      expect(requests, 1);
    });

    test('搜索向 v0 提交 JSON，按放送日筛选且不误判下一页', () async {
      final query = AnimeBangumiSearchQuery.parse(
        '星海 weekday:2,7 tag:校园 sort:score',
      );
      final client = _client((request) {
        expect(request.method, 'POST');
        expect(request.url.host, 'api.bgm.tv');
        expect(request.url.path, '/v0/search/subjects');
        expect(jsonDecode(request.body), query.toBody());
        return _reply({
          'data': [
            {'id': 1, 'date': '2026-01-01'},
            {'id': 2, 'date': '2026-01-04'},
            {
              'id': 3,
              'airtime': {'weekday': 2},
            },
            {'id': 4},
          ],
        });
      });
      final page = await client.searchSubjects(query, limit: 4);
      expect(page.map((item) => item.id), [2, 3]);
      expect(page.nextOffset, 4);
      expect(page.hasMore, isTrue);
    });

    test('标签换一批按原始偏移推进，跨页去重且不改变排名下界', () async {
      final bodies = <String>[];
      final client = _client((request) {
        bodies.add(request.body);
        final offset = request.url.queryParameters['offset'];
        expect(offset, anyOf('0', '2'));
        return _reply({
          'total': 4,
          'data': [
            for (final id in offset == '0' ? [3, 3] : [3, 4]) {'id': id},
          ],
        });
      });
      final first = await client.fetchByTag('校园', limit: 2, sort: 'rank');
      final next = await client.fetchByTag(
        '校园',
        limit: 2,
        sort: 'rank',
        offset: first.nextOffset,
        excludeIds: {first.single.id},
      );
      expect(next.single.id, 4);
      expect(next.hasMore, isFalse);
      expect(bodies.first, bodies.last);
      expect(jsonDecode(bodies.first), {
        'keyword': '',
        'sort': 'rank',
        'filter': {
          'type': [2],
          'tag': ['校园'],
          'nsfw': false,
        },
      });
    });

    test('p1 当前放送按上游星期归类，保留星期一至日的空位', () async {
      final client = _client((request) {
        expect(request.url.path, '/p1/calendar');
        return _reply({
          '1': [
            {
              'subject': {'id': 1, 'date': '2026-01-01'},
            },
            {
              'subject': {'id': 1},
            },
          ],
          '7': [
            {
              'subject': {'id': 2},
            },
          ],
        });
      });
      final week = await client.fetchCurrentCalendar();
      expect(week.keys, [1, 2, 3, 4, 5, 6, 7]);
      expect(week[1]!.single.weekday, 1);
      expect(week[2], isEmpty);
      expect(week[7]!.single.id, 2);
    });

    test('季度跨页超过 80 条、消除跨页重复、缺失日期不虚构星期', () async {
      final offsets = <String>[];
      final client = _client((request) {
        final offset = request.url.queryParameters['offset']!;
        offsets.add(offset);
        expect(request.url.queryParameters['limit'], '100');
        expect(jsonDecode(request.body)['filter']['air_date'], [
          '>=2026-01-01',
          '<2026-04-01',
        ]);
        return _reply({
          'total': 103,
          'data': [
            if (offset == '0')
              for (var i = 1; i <= 100; i++) {'id': i, 'date': '2026-01-01'}
            else ...[
              {'id': 100, 'date': '2026-01-01'},
              {'id': 101, 'date': '2026-01-04'},
              {'id': 102, 'date': '2026-02-30'},
            ],
          ],
        });
      });
      final week = await client.fetchSeasonCalendar(2026, 1);
      expect(offsets, ['0', '100']);
      expect(week[4], hasLength(100));
      expect(week[7]!.single.id, 101);
      expect(week.values.expand((day) => day), hasLength(101));
    });

    test('季度热度、评分、ID 排序及 maxPages，排序不重复联网', () async {
      var calls = 0;
      final client = _client((request) {
        calls++;
        return _reply({
          'total': 1000,
          'data': [
            for (final (id, votes, score) in [
              (3, 100, 7),
              (2, 12, 9),
              (1, 12, 8),
            ])
              {
                'id': id,
                'date': '2026-01-04',
                'rating': {'total': votes, 'score': score},
              },
          ],
        });
      });
      for (final (sort, ids) in [
        ('heat', [3, 1, 2]),
        ('score', [2, 1, 3]),
        ('id', [1, 2, 3]),
      ]) {
        final week = await client.fetchSeasonCalendar(
          2026,
          1,
          maxPages: 1,
          sort: sort,
        );
        expect(week[7]!.map((s) => s.id), ids);
      }
      expect(calls, 1);
    });

    test('详情兼容新旧字段、去重别名与对象评分分布', () async {
      final client = _client(
        (request) => _reply({
          'id': 1,
          'name': '原名',
          'name_cn': '中文名',
          'nameCN': '备用名',
          'date': '2026-01-04',
          'airtime': {'date': '2026-01-01'},
          'rating': {
            'rank': 2,
            'score': '8.5',
            'count': {'1': 5, '7': 2, '10': 3},
          },
          'infobox': [
            {
              'key': '别名',
              'value': [
                {'v': '旧别名'},
                '旧别名',
              ],
            },
            {
              'key': '别名',
              'values': [
                {'v': '新别名'},
              ],
            },
          ],
          'tags': [
            {'name': '青春'},
          ],
          'metaTags': ['青春', '音乐'],
        }),
      );
      final item = await client.fetchSubjectDetail(1);
      expect(item.title, '中文名');
      expect(item.date, '2026-01-04');
      expect(item.weekday, 7);
      expect(item.rank, 2);
      expect(item.score, 8.5);
      expect(item.votes, 10);
      expect(item.ratingCounts, [5, 0, 0, 0, 0, 0, 2, 0, 0, 3]);
      expect(item.aliases, ['旧别名', '新别名']);
      expect(item.tags, ['青春', '音乐']);
    });

    test('p1 详情新字段、数组评分缺档补零', () async {
      final client = _client(
        (request) => _reply({
          'id': 2,
          'name_cn': '',
          'nameCN': '新名',
          'date': '',
          'airtime': {'date': '2026-01-03'},
          'rating': {
            'count': [1, 2, -1, 3],
            'total': 7,
          },
        }),
      );
      final item = await client.fetchSubjectDetail(2);
      expect(item.title, '新名');
      expect(item.weekday, 6);
      expect(item.votes, 7);
      expect(item.ratingCounts, [1, 2, 0, 3, 0, 0, 0, 0, 0, 0]);
      expect(() => item.ratingCounts.add(0), throwsUnsupportedError);
    });
  });

  group('Bangumi 传输与缓存', () {
    test('缓存十分钟后过期，标签请求按正文区分，只在联网前查策略', () async {
      var now = DateTime.utc(2026);
      var guards = 0;
      final client = _client(
        (request) => _reply({'data': <Object>[]}),
        now: () => now,
        before: () {
          guards++;
          return true;
        },
      );
      await client.fetchByTag('暮色');
      await client.fetchByTag('星空');
      now = now.add(const Duration(minutes: 9));
      await client.fetchByTag('暮色');
      expect(guards, 2);
      now = now.add(const Duration(minutes: 1));
      await client.fetchByTag('暮色');
      expect(guards, 3);
    });

    test('缓存最多 128 条，最近使用的保留', () async {
      var calls = 0;
      final client = _client((request) {
        calls++;
        return _reply({'id': int.parse(request.url.pathSegments.last)});
      });
      for (var id = 1; id <= 128; id++) {
        await client.fetchSubjectDetail(id);
      }
      await client.fetchSubjectDetail(1);
      await client.fetchSubjectDetail(129);
      await client.fetchSubjectDetail(1);
      await client.fetchSubjectDetail(2);
      expect(calls, 130);
    });

    test('限流保留 Retry-After，不重试也不缓存失败', () async {
      var calls = 0;
      var now = DateTime.utc(2026);
      final client = _client((request) {
        calls++;
        return calls == 1
            ? http.Response('', 429, headers: {'retry-after': '20'})
            : _reply({'id': 1});
      }, now: () => now);
      await expectLater(
        client.fetchSubjectDetail(1),
        throwsA(
          isA<AnimeGatewayException>()
              .having((e) => e.code, 'code', AnimeGatewayError.rateLimited)
              .having(
                (e) => e.retryAfter,
                'retryAfter',
                const Duration(seconds: 20),
              ),
        ),
      );
      await expectLater(client.fetchSubjectDetail(1), _failure(AnimeGatewayError.rateLimited));
      expect(calls, 1);
      now = now.add(const Duration(seconds: 20));
      expect((await client.fetchSubjectDetail(1)).id, 1);
      expect(calls, 2);
    });

    test('网络故障、非 JSON 和条目身份不符各自分类，坏响应不污染缓存', () async {
      var calls = 0;
      final client = _client(
        (request) => switch (++calls) {
          1 => throw http.ClientException('断开'),
          2 => http.Response('<html>', 200),
          3 => _reply({'id': 2}),
          _ => _reply({'id': 1}),
        },
      );
      for (final code in [
        AnimeGatewayError.network,
        AnimeGatewayError.invalidResponse,
        AnimeGatewayError.invalidResponse,
      ]) {
        await expectLater(client.fetchSubjectDetail(1), _failure(code));
      }
      expect((await client.fetchSubjectDetail(1)).id, 1);
    });

    test('取消挂起的旧季度请求，旧代次不继续翻页或覆盖新结果', () async {
      var calls = 0;
      final first = Completer<http.Response>();
      final started = Completer<void>();
      final client = _client((request) {
        if (++calls == 1) {
          started.complete();
          return first.future;
        }
        return _reply({
          'data': [
            {'id': 2, 'date': '2026-01-04'},
          ],
        });
      });
      final old = client.fetchSeasonCalendar(2026, 1);
      await started.future;
      client.cancelPending();
      await expectLater(old, _failure(AnimeGatewayError.cancelled));
      final current = await client.fetchSeasonCalendar(2026, 1);
      expect(current[7]!.single.id, 2);
      first.complete(
        _reply({
          'total': 200,
          'data': [
            {'id': 1, 'date': '2026-01-04'},
          ],
        }),
      );
      await Future<void>.delayed(Duration.zero);
      final cached = await client.fetchSeasonCalendar(2026, 1);
      expect(cached[7]!.single.id, 2);
      expect(calls, 2);
    });
  });
}
