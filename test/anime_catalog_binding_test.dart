import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:superxd/app_anime_binding.dart';
import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/gateway/anime/anime_gateway_http.dart';
import 'package:superxd/gateway/anime/anime_gateway_workspace.dart';
import 'package:superxd/toolbox/cinema/anime/anime_detail_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_poster_card.dart';
import 'package:superxd/toolbox/toolbox_image.dart';

class _Policy implements NetworkPolicy {
  final denied = <NetworkService>{};
  @override
  bool allows(NetworkService service) => !denied.contains(service);
}

const _subject = {
  'id': 42,
  'name': 'Star',
  'name_cn': '云端之星',
  'date': '2026-01-04',
  'rating': {
    'score': 8.6,
    'count': {'9': 2},
  },
  'image': 'https://localhost/cover.png',
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AnimeCatalogBinding catalog;
  late _Policy policy;
  late List<http.Request> requests;
  late Object Function(Uri uri) reply;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    final root = await Directory.systemTemp.createTemp('anime-catalog-');
    addTearDown(() => root.delete(recursive: true));
    requests = [];
    policy = _Policy();
    final workspace = await openAnimeGatewayWorkspace(
      root,
      network: policy,
      createClient: () => MockClient((request) async {
        requests.add(request);
        return http.Response.bytes(utf8.encode(jsonEncode(reply(request.url))), 200);
      }),
    );
    addTearDown(workspace.close);
    catalog = AnimeCatalogBinding(workspace);
  });

  test('推荐榜单由上游按排名分页，标签仍按字面值发送', () async {
    reply = (uri) => {'total': 30, 'data': [_subject]};
    for (final tag in [null, '日常']) {
      final page = await catalog.discover(tag: tag, ranked: true, offset: 24);
      expect(page.nextOffset, 25);
      final request = requests.last;
      expect(request.url.path, '/v0/search/subjects');
      expect(request.url.queryParameters['offset'], '24');
      final body = jsonDecode(utf8.decode(request.bodyBytes));
      expect(body['sort'], 'rank');
      expect(body['filter']['tag'], tag == null ? null : [tag]);
    }
  });

  test('标签按原样请求，时间表和详情用同一身份，主动刷新绕过目录缓存', () async {
    reply = (uri) => switch (uri.path) {
      '/v0/search/subjects' => {
        'total': 3,
        'data': [_subject, _subject],
      },
      '/p1/calendar' => {
        '7': [_subject],
      },
      '/p1/subjects/42' => _subject,
      _ => throw StateError('未预期的请求'),
    };
    final tag = await catalog.discover(tag: '校园 id:1,春');
    expect((tag.hasMore, tag.nextOffset), (true, 2));
    expect(jsonDecode(requests.single.body)['filter']['tag'], ['校园 id:1,春']);
    final item = tag.items.single;
    expect((item.subjectId, item.title, item.displayTitle), ('bgm:42', 'Star', '云端之星'));
    expect(item.coverUrl, isEmpty);
    expect(item.votesCount['9'], 2);
    expect(formatCampusDate(campusInstant(item.airDate)), '2026-01-04');
    for (final refresh in [false, false, true]) {
      expect((await catalog.calendar(refresh: refresh))[7]!.single.subjectId, item.subjectId);
      expect((await catalog.fetchSubjectDetail(42, refresh: refresh)).subjectId, item.subjectId);
    }
    expect(requests, hasLength(5));
    await expectLater(catalog.calendar(year: 2026), throwsFormatException);
  });

  testWidgets('动漫海报按主动性、当前栏目、策略和页面生命周期实时核对授权', (tester) async {
    late ToolboxRemoteImage manual;
    late ToolboxRemoteImage automatic;
    Widget scope(bool active) => MaterialApp(
      home: AnimePosterScope(
        detail: catalog,
        automatic: catalog,
        active: active,
        child: Builder(builder: (context) {
          const url = 'https://poster.example.test/1';
          automatic = animePosterProvider(context, url: url, width: 40, height: 60);
          manual = animePosterProvider(context, url: url, width: 40, height: 60, manual: true);
          return const SizedBox();
        }),
      ),
    );
    await tester.pumpWidget(scope(true));
    expect(automatic.publicOnly, isTrue);
    expect(manual.publicOnly, isTrue);
    final auto = automatic.canRequest!;
    final user = manual.canRequest!;
    expect((auto(), user()), (true, true));
    policy.denied.add(NetworkService.animeAuto);
    expect((auto(), user()), (false, true));
    policy.denied.add(NetworkService.animeBrowse);
    expect((auto(), user()), (false, false));
    policy.denied.clear();
    await tester.pumpWidget(scope(false));
    expect((auto(), user()), (false, false));
    await tester.pumpWidget(scope(true));
    expect((auto(), user()), (true, true));
    await tester.pumpWidget(const SizedBox());
    expect((auto(), user()), (false, false));
  });

  test('关联图补本篇，书籍仅按明确类型分类，合并岗位与声优，评论转换 UTC', () async {
    reply = (uri) => switch (uri.path) {
      '/p1/subjects/42' => _subject,
      '/v0/subjects/42/subjects' => [
        {'id': 41, 'relation': '前传', 'name': '序曲'},
        {'id': 43, 'relation': '续集', 'name': '终章'},
        {
          'id': 70,
          'type': 1,
          'name': '书甲',
          'relation': '原作',
          'tags': ['漫画'],
        },
        {
          'id': 71,
          'type': 1,
          'name': '书乙',
          'relation': '原作',
          'tags': ['轻小说'],
        },
        {'id': 72, 'type': 1, 'name': '书丙', 'relation': '改编'},
      ],
      '/v0/subjects/41/subjects' || '/v0/subjects/43/subjects' => <Object>[],
      '/v0/subjects/42/persons' => [
        {'id': 1, 'name_cn': '演员甲', 'relation': '脚本'},
        {'id': 1, 'name_cn': '演员甲', 'relation': '导演'},
      ],
      '/v0/subjects/42/characters' => [
        {
          'id': 2,
          'name': '角色甲',
          'actors': [
            {'id': 3, 'name_cn': '声优甲'},
          ],
        },
      ],
      '/p1/characters/2' => {'id': 2, 'name': 'A', 'nameCN': '角色甲'},
      '/p1/subjects/42/comments' || '/p1/characters/2/comments' => [
        {
          'comment': '评论',
          'updatedAt': 1,
          'replies': [
            {'content': '回复'},
          ],
        },
      ],
      _ => throw StateError('未预期的请求'),
    };
    final graph = await catalog.fetchRelationGraph(42);
    expect(graph.watchOrder.map((item) => item.subjectId), ['bgm:41', 'bgm:42', 'bgm:43']);
    expect(graph.books.map((b) => b.kind), [AnimeBookKind.manga, AnimeBookKind.novel, AnimeBookKind.unknown]);
    expect((await catalog.fetchSubjectStaff(42)).single.positions, ['导演', '脚本']);
    expect((await catalog.fetchSubjectCharacters(42)).single.actors.single.name, '声优甲');
    expect((await catalog.fetchCharacterDetail(2)).name, '角色甲');
    expect((await catalog.fetchCharacterComments(2)).single.replies.single.content, '回复');
    expect((await catalog.fetchSubjectComments(42)).single.createdAt, DateTime.utc(1970, 1, 1, 0, 0, 1));
  });

  test('分集只对齐完整目录里的唯一集号，跨页重号、片头和缺号保留真实 ID', () async {
    reply = (uri) => {
      'total': 5,
      'data': uri.queryParameters['offset'] == '0'
          ? [
              {'id': 101, 'type': 0, 'ep': 1},
              {'id': 102, 'type': 1, 'sort': 1},
            ]
          : [
              {'id': 103, 'type': 1, 'sort': 1},
              {'id': 104, 'type': 2, 'sort': 1},
              {'id': 105, 'type': 0},
            ],
    };
    final page = await catalog.fetchSubjectEpisodes(42);
    expect((page.hasMore, page.nextOffset), (true, 2));
    final all = await catalog.catalogEpisodes(42);
    expect(all.map((e) => e.episodeId), ['ep:main:1', 'bgmep:102', 'bgmep:103', 'bgmep:104', 'bgmep:105']);
    expect(all.first.bangumiEpisodeId, 101);
    expect(requests.map((r) => r.url.queryParameters['offset']), ['0', '2']);
  });

  test('分集翻页逐次检查自动联网，拒绝串番响应', () async {
    reply = (_) {
      policy.denied.add(NetworkService.animeAuto);
      return {
        'total': 2,
        'data': [
          {'id': 1, 'type': 0, 'ep': 1},
        ],
      };
    };
    await expectLater(
      catalog.catalogEpisodes(42, userInitiated: false),
      throwsA(isA<AnimeGatewayException>().having((e) => e.code, '联网', AnimeGatewayError.denied)),
    );
    expect(requests, hasLength(1));
    reply = (_) => {
      'data': [
        {'id': 1, 'subject_id': 77, 'type': 0, 'ep': 1},
      ],
    };
    await expectLater(
      catalog.fetchSubjectEpisodes(42, offset: 1),
      throwsA(isA<AnimeGatewayException>().having((e) => e.code, '响应', AnimeGatewayError.invalidResponse)),
    );
  });
}
