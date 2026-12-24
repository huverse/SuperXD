import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:superxd/gateway/anime/anime_bangumi_client.dart';

http.Response _reply(Object value) =>
    http.Response.bytes(utf8.encode(jsonEncode(value)), 200);

AnimeBangumiClient _client(
  FutureOr<http.Response> Function(http.Request) respond, {
  FutureOr<bool> Function()? guard,
  AnimeBangumiHostMode hostMode = AnimeBangumiHostMode.auto,
  String mirror = '',
  String? token,
}) {
  final client = AnimeBangumiClient(
    client: MockClient((req) async => respond(req)),
    onBeforeRequest: guard,
    hostMode: hostMode,
    mirror: mirror,
    accessToken: token,
    now: () => DateTime.utc(2026, 9, 30, 20),
  );
  addTearDown(client.close);
  return client;
}

Matcher _error(AnimeGatewayError code) =>
    throwsA(isA<AnimeCatalogFailure>().having((e) => e.code, '分类', code));

void main() {
  test('本机分级同时控制检索请求、热门和放送表，切换时刷新缓存且保留普通条目', () async {
    final seen = <Object?>[];
    const rows = [
      {'id': 1, 'type': 2, 'nsfw': false},
      {'id': 2, 'type': 2, 'nsfw': true},
      {'id': 3, 'type': 1, 'nsfw': true},
    ];
    final client = _client((request) {
      if (request.method == 'POST') {
        seen.add(jsonDecode(request.body)['filter']['nsfw']);
      }
      if (request.url.path == '/p1/calendar') return _reply({'1': rows});
      return _reply({'data': rows});
    });
    final query = AnimeBangumiSearchQuery.parse('nsfw:true');
    for (final show in [false, true, false]) {
      client.configure(
        hostMode: AnimeBangumiHostMode.auto,
        mirror: '',
        showNsfw: show,
      );
      final expected = [1, if (show) 2];
      final search = await client.searchSubjects(query);
      expect(search.map((item) => item.id), expected);
      expect(search.nextOffset, 3);
      expect((await client.fetchTrending()).map((item) => item.id), expected);
      final days = await client.fetchCurrentCalendar();
      expect(days[1]!.map((item) => item.id), expected);
    }
    expect(seen, [false, true, false]);
  });

  test('关闭分级展示时撤回旧请求，晚到的响应不进入新目录缓存', () async {
    final sent = Completer<void>();
    final pending = Completer<http.Response>();
    var calls = 0;
    final client = _client((request) {
      if (++calls == 1) {
        sent.complete();
        return pending.future;
      }
      return _reply([
        {'id': 1},
      ]);
    });
    client.configure(
      hostMode: AnimeBangumiHostMode.auto,
      mirror: '',
      showNsfw: true,
    );
    final stale = client.fetchTrending();
    await sent.future;
    client.configure(
      hostMode: AnimeBangumiHostMode.auto,
      mirror: '',
      showNsfw: false,
    );
    pending.complete(
      _reply([
        {'id': 2, 'nsfw': true},
      ]),
    );
    await expectLater(stale, _error(AnimeGatewayError.cancelled));
    expect((await client.fetchTrending()).single.id, 1);
    expect(calls, 2);
  });

  test('本周日历在 HTTP 失败后切换协议，保留一至七日、旧放送资料与新旧字段', () async {
    final calls = <String>[];
    var guards = 0;
    final client = _client((request) {
      calls.add(request.url.toString());
      if (request.url.host == 'next.bgm.tv') return http.Response('', 403);
      return _reply([
        {
          'weekday': {'id': 1},
          'items': [
            'broken',
            {
              'id': 8,
              'air_weekday': 5,
              'air_time': '9:00',
              'air_date': '2026-04-06',
            },
            {'id': 8},
          ],
        },
        null,
        {
          'weekday': {'id': 7},
          'items': [
            {'id': 9, 'nsfw': true},
            {'id': 7, 'name_cn': '周末'},
          ],
        },
      ]);
    }, guard: () => ++guards <= 2);
    final days = await client.fetchCurrentCalendar();
    expect(calls, [
      'https://next.bgm.tv/p1/calendar',
      'https://api.bgm.tv/calendar',
    ]);
    expect(days.source, AnimeCatalogSource.api);
    expect(days.partial, isFalse);
    expect(days.keys, [1, 2, 3, 4, 5, 6, 7]);
    final item = days[1]!.single;
    expect((item.weekday, item.date, item.airTime), (1, '2026-04-06', '09:00'));
    expect(days[7]!.single.nameCn, '周末');
    expect(guards, 2);
  });

  test('热门超时后走近半年热度搜索，以校园日期跨季，继续翻页保持路径', () async {
    final calls = <http.Request>[];
    final client = _client((req) {
      calls.add(req);
      if (req.url.host == 'next.bgm.tv') throw TimeoutException('超时');
      return _reply({
        'total': 12,
        'data': [
          null,
          {'id': 3},
          {'id': 3},
          {'id': 0},
        ],
      });
    });
    final page = await client.fetchTrending(limit: 4);
    expect(page.map((s) => s.id), [3]);
    expect((page.rawCount, page.hasMore, page.nextOffset), (4, true, 4));
    expect(page.source, AnimeCatalogSource.api);
    final fallback = calls.last;
    expect(
      (fallback.method, fallback.url.host, fallback.url.path),
      ('POST', 'api.bgm.tv', '/v0/search/subjects'),
    );
    expect(jsonDecode(fallback.body), {
      'keyword': '',
      'sort': 'heat',
      'filter': {
        'type': [2],
        'nsfw': false,
        'air_date': ['>=2026-04-01', '<=2026-10-01'],
      },
    });
    await client.fetchTrending(offset: page.nextOffset, source: page.source);
    expect(calls.length, 3);
    expect(calls.last.url.host, 'api.bgm.tv');
    expect(calls.last.url.queryParameters['offset'], '4');
  });

  test('网络异常才降级，取消和联网拒绝不走旁路，备用请求再次核对策略', () async {
    var calls = 0;
    var checks = 0;
    final client = _client((request) {
      calls++;
      throw http.ClientException('断开');
    }, guard: () => ++checks == 1);
    await expectLater(client.fetchTrending(), _error(AnimeGatewayError.denied));
    expect((checks, calls), (2, 1));
    await expectLater(
      client.fetchCurrentCalendar(),
      _error(AnimeGatewayError.denied),
    );
    expect((checks, calls), (3, 1));
    await expectLater(
      client.fetchTrending(cancel: Future<void>.value()),
      _error(AnimeGatewayError.cancelled),
    );
    expect((checks, calls), (3, 1));
  });

  test('订阅者只中断自己的请求，撤销自动联网时不影响手动访问', () async {
    final pending = <Completer<http.Response>>[];
    final ready = Completer<void>();
    final client = _client((_) {
      pending.add(Completer<http.Response>());
      if (pending.length == 3) ready.complete();
      return pending.last.future;
    });
    final cancel = Completer<void>();
    final old = client.fetchTrending(cancel: cancel.future);
    final automatic = client.fetchCurrentCalendar(allowed: () => true);
    final current = client.fetchTrending();
    await ready.future;
    cancel.complete();
    await expectLater(old, _error(AnimeGatewayError.cancelled));
    client.cancelAutomatic();
    await expectLater(automatic, _error(AnimeGatewayError.cancelled));
    expect(pending.length, 3);
    for (final response in pending) {
      response.complete(
        _reply([
          {'id': 4},
        ]),
      );
    }
    expect((await current).single.id, 4);
  });

  test('配置镜像只转交已选择的公开目录，认证只走官方，切换官方后绕过镜像', () async {
    final calls = <http.Request>[];
    final client = _client(
      (req) {
        calls.add(req);
        if (req.url.path.contains('calendar')) {
          return _reply(
            req.url.host == 'next.bgm.tv'
                ? {'1': <Object>[]}
                : [
                    {
                      'weekday': {'id': 2},
                      'items': <Object>[],
                    },
                  ],
          );
        }
        return _reply(
          req.url.path.endsWith('/4')
              ? {'id': 4}
              : [
                  {'id': 4},
                ],
        );
      },
      hostMode: AnimeBangumiHostMode.apiFirst,
      mirror: 'https://mirror.example/',
      token: 'sample',
    );
    expect(
      (await client.fetchCurrentCalendar()).source,
      AnimeCatalogSource.mirror,
    );
    expect((await client.fetchTrending()).source, AnimeCatalogSource.mirror);
    await client.fetchByTag('春');
    await client.fetchSubjectDetail(4);
    expect(
      calls
          .take(3)
          .every(
            (r) =>
                r.url.host == 'mirror.example' &&
                !r.headers.containsKey('Authorization'),
          ),
      isTrue,
    );
    expect(calls.last.url.host, 'next.bgm.tv');
    expect(calls.last.headers['authorization'], 'Bearer sample');
    client.configure(
      hostMode: AnimeBangumiHostMode.official,
      mirror: 'https://mirror.example',
    );
    expect(
      (await client.fetchCurrentCalendar()).source,
      AnimeCatalogSource.next,
    );
    expect(calls.last.url.host, 'next.bgm.tv');
    for (final bad in [
      'https://localhost',
      'https://10.0.0.1',
      'https://u@host.example',
      'http://bad.example',
      'https://x.example/?k=1',
      'https://x.example/path',
    ]) {
      expect(
        () => AnimeBangumiClient.validateMirror(bad),
        _error(AnimeGatewayError.invalidInput),
      );
    }
  });

  test('官方 API 优先时不先访问 p1，失败可改用 p1，限流与 403 明确分类', () async {
    final hosts = <String>[];
    final client = _client((req) {
      hosts.add(req.url.host);
      return http.Response(
        '',
        req.url.host == 'api.bgm.tv' ? 403 : 429,
        headers: {'retry-after': '23'},
      );
    }, hostMode: AnimeBangumiHostMode.apiFirst);
    await expectLater(
      client.fetchTrending(),
      throwsA(
        isA<AnimeCatalogFailure>()
            .having((e) => e.statusCode, 'HTTP', 429)
            .having((e) => e.retryAfter, '重试', const Duration(seconds: 23))
            .having((e) => e.message, '提示', contains('23')),
      ),
    );
    expect(hosts, ['api.bgm.tv', 'next.bgm.tv']);
    await expectLater(
      client.fetchByTag('夏'),
      throwsA(
        isA<AnimeCatalogFailure>()
            .having((e) => e.statusCode, 'HTTP', 403)
            .having((e) => e.message, '提示', contains('受限')),
      ),
    );
  });

  test('异常行不拖垮 p1 日历或推荐，所有行畸形不降级也不伪造空页', () async {
    var malformed = false;
    var calls = 0;
    final client = _client((req) {
      calls++;
      final rows = [
        null,
        <String, Object>{},
        {'subject': 'bad'},
        if (!malformed)
          {
            'subject': {'id': 7},
          },
      ];
      return _reply(
        req.url.path.contains('calendar')
            ? {'4': rows, '5': 'bad'}
            : {'data': rows},
      );
    });
    expect((await client.fetchCurrentCalendar())[4]!.single.id, 7);
    final page = await client.fetchTrending();
    expect(page.single.id, 7);
    expect(page.rawCount, 4);
    malformed = true;
    await expectLater(
      client.fetchCurrentCalendar(refresh: true),
      _error(AnimeGatewayError.invalidResponse),
    );
    await expectLater(
      client.fetchTrending(refresh: true),
      _error(AnimeGatewayError.invalidResponse),
    );
    expect((await client.fetchTrending()).single.id, 7);
    expect(calls, 4);
  });

  test('季度翻页保留成功部分和失败原因，有界页数与总预算', () async {
    for (final mode in ['late', 'limit', 'http']) {
      final late = Completer<http.Response>();
      var calls = 0;
      final client = _client((_) {
        if (++calls == 1) {
          return _reply({
            'total': 2,
            'data': [
              {'id': 4, 'air_weekday': 1},
            ],
          });
        }
        if (mode == 'late') return late.future;
        return http.Response('', 503);
      });
      final page = await client.fetchSeasonCalendar(
        2026,
        1,
        maxPages: mode == 'limit' ? 1 : 8,
        budget: mode == 'late'
            ? const Duration(milliseconds: 100)
            : const Duration(seconds: 3),
      );
      expect(page[1]!.single.id, 4);
      expect(page.partial, isTrue);
      expect(page.failure?.code, switch (mode) {
        'late' => AnimeGatewayError.timeout,
        'limit' => null,
        _ => AnimeGatewayError.http,
      });
      expect(calls, mode == 'limit' ? 1 : 2);
      if (mode == 'late') late.complete(_reply(<Object>[]));
    }
  });

  test('季度取消与拒绝不返回部分结果，旧分页也不继续请求', () async {
    var allowed = true;
    var calls = 0;
    final client = _client((req) {
      calls++;
      allowed = false;
      return _reply({
        'total': 2,
        'data': [
          {'id': 4, 'air_weekday': 1},
        ],
      });
    });
    await expectLater(
      client.fetchSeasonCalendar(2026, 1, allowed: () => allowed),
      _error(AnimeGatewayError.denied),
    );
    expect(calls, 1);
    await expectLater(
      client.fetchSeasonCalendar(2026, 2, cancel: Future<void>.value()),
      _error(AnimeGatewayError.cancelled),
    );
    expect(calls, 1);
  });

  test('结构化标签按字面传入，ID、关键词、标签、日期、排名、评分取交集', () async {
    const tag = '青春,春季 id:1';
    final query = AnimeBangumiSearchQuery.structured(
      keyword: 'id:3 夜空',
      tags: [tag],
      weekdays: [3, 3],
      date: '2026-01-01..2026-01-31',
      season: '2026Q1',
      rank: '2..10',
      score: '7..8',
    );
    expect(query.keyword, 'id:3 夜空');
    expect(query.tags, [tag]);
    expect(query.id, isNull);
    expect(query.weekdays, [3]);
    expect(query.airDate, [
      '>=2026-01-01',
      '<2026-04-01',
      '>=2026-01-01',
      '<=2026-01-31',
    ]);
    final client = _client(
      (req) => _reply({
        'id': 3,
        'name': '星空',
        'date': '2026-01-07',
        'rating': {'score': 7.5, 'rank': 2},
        'tags': [
          {'name': tag, 'count': 5},
        ],
        'aliases': ['夜空'],
        'meta_tags': ['春季'],
        'images': {'medium': 'medium', 'large': 'large'},
      }),
    );
    final matched = AnimeBangumiSearchQuery.parse(
      'id:3 夜空 season:2026Q1 rank:2..10 score:7..8',
    ).withAdditionalTags([tag]);
    final item = (await client.searchSubjects(matched)).single;
    expect((item.coverMediumUrl, item.coverLargeUrl), ('medium', 'large'));
    expect(item.tagCounts, {tag: 5});
    expect(item.metaTags, ['春季']);
    for (final condition in [
      '星海',
      'tag:科幻',
      'season:2026Q2',
      'date:2026-01-01..2026-01-06',
      'rank:3..',
      'score:..7',
      'weekday:1',
    ]) {
      expect(
        await client.searchSubjects(
          AnimeBangumiSearchQuery.parse('id:3 $condition'),
        ),
        isEmpty,
        reason: condition,
      );
    }
  });

  test('关联图真实路径区分旁支、剧场版与番外，分集类型保留明确的电影和总集篇', () async {
    final client = _client(
      (req) => _reply(switch (req.url.path) {
        '/v0/subjects/2/subjects' => [
          {'id': 1, 'relation': '前传'},
          {'id': 3, 'relation': '续集'},
          {'id': 4, 'relation': '番外篇'},
          {'id': 5, 'relation': '剧场版'},
          {'id': 6, 'relation': 'OVA'},
          {'id': 7, 'relation': '其他'},
        ],
        '/v0/subjects/1/subjects' => [
          {'id': 8, 'relation': '续集'},
        ],
        '/v0/episodes' => [
          {'id': 1, 'type': 0, 'name': '剧场版 动画'},
          {'id': 2, 'type': 1, 'name_cn': '总集篇'},
        ],
        _ => [],
      }),
    );
    final graph = await client.fetchRelationGraph(2);
    expect(graph.prequels.map((s) => s.id), [1]);
    expect(graph.sequels.map((s) => s.id), [3]);
    expect(graph.moviesOva.map((s) => s.id), [5, 6]);
    expect(graph.sideStories.map((s) => s.id), [4]);
    expect(graph.otherAnime.map((s) => s.id), unorderedEquals([7, 8]));
    expect(graph.successors[1], {2, 8});
    expect((await client.fetchEpisodes(2)).map((e) => e.kind), [
      AnimeBangumiEpisodeKind.movie,
      AnimeBangumiEpisodeKind.recap,
    ]);
  });

  test('目录行拒绝非布尔分级、无效类型和超出跨设备身份范围的编号', () async {
    final client = _client(
      (_) => _reply([
        {'id': 12, 'type': 'wrong'},
        {'id': 11, 'type': 2, 'nsfw': 'true'},
        {'id': 42949672960},
      ]),
    );
    await expectLater(
      client.fetchTrending(),
      _error(AnimeGatewayError.invalidResponse),
    );
  });

  test('用户已取消时缓存命中也不得交付，缓存原文保留', () async {
    var calls = 0;
    final client = _client((_) => _reply({'id': ++calls}));
    await client.fetchSubjectDetail(1);
    await expectLater(
      client.fetchSubjectDetail(1, cancel: Future<void>.value()),
      _error(AnimeGatewayError.cancelled),
    );
    expect((await client.fetchSubjectDetail(1)).id, 1);
    expect(calls, 1);
  });

  test('次层关联传输失败保留根的漫画和已取到的邻居，标记截断', () async {
    final client = _client((request) {
      if (request.url.path == '/v0/subjects/3/subjects') {
        throw TimeoutException('超时');
      }
      return _reply([
        {'id': 3, 'relation': '续集'},
        {'id': 9, 'relation': '原作', 'type': 1},
      ]);
    });
    final graph = await client.fetchRelationGraph(2);
    expect(graph.truncated, isTrue);
    expect(graph.relatedBooks.single.id, 9);
    expect(graph.sequels.single.id, 3);
  });
}
