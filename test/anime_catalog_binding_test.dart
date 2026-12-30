import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:superxd/app_anime_binding.dart';
import 'package:superxd/app_background_sync.dart' show HeadlessClaim;
import 'package:superxd/domain/anime_bangumi_routes.dart';
import 'package:superxd/domain/anime_maintenance_models.dart';
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/course_occurrence.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/gateway/anime/anime_background_runner.dart';
import 'package:superxd/gateway/anime/anime_gateway_http.dart';
import 'package:superxd/gateway/anime/anime_gateway_workspace.dart';
import 'package:superxd/local/anime_maintenance_store.dart';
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
  late Directory support;
  late _Policy policy;
  late List<http.Request> requests;
  late Object Function(Uri uri) reply;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    support = await Directory.systemTemp.createTemp('anime-catalog-');
    addTearDown(() => support.delete(recursive: true));
    requests = [];
    policy = _Policy();
    final workspace = await openAnimeGatewayWorkspace(
      support,
      network: policy,
      createClient: () => MockClient((request) async {
        requests.add(request);
        return http.Response.bytes(utf8.encode(jsonEncode(reply(request.url))), 200);
      }),
    );
    addTearDown(workspace.close);
    catalog = AnimeCatalogBinding(workspace);
  });

  test('前缀镜像由工作区规范化，自动分集对齐撤权后不再切换地址', () async {
    final workspace = catalog.workspace;
    const base = 'https://proxy.example/bgm';
    expect(AnimeDefaultsBinding(workspace).normalizeBangumiMirror('$base/'), base);
    await workspace.updateSettings((s) => s.copyWith(
      bangumiHostMode: AnimeBangumiHostMode.apiFirst,
      bangumiMirror: '$base/',
    ));
    expect(workspace.currentSettings.bangumiMirror, base);
    reply = (uri) {
      policy.denied.add(NetworkService.animeAuto);
      throw http.ClientException('断开', uri);
    };
    await expectLater(
      catalog.catalogEpisodes(42, userInitiated: false),
      throwsA(isA<AnimeGatewayException>().having((e) => e.code, '联网', AnimeGatewayError.denied)),
    );
    expect(requests.single.url.path, '/bgm/v0/episodes');
    reply = (_) => [_subject];
    final page = await catalog.searchSubjects('星');
    expect(page.items.single.subjectId, 'bgm:42');
    expect(requests.last.url.path, '/bgm/v0/search/subjects');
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
      expect(body['filter']['rank'], ['>=1']);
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

  testWidgets('前台海报不依赖后台自动联网，实时检查当前栏目、浏览授权和页面生命周期', (tester) async {
    late ToolboxRemoteImage automatic;
    Widget scope(bool active) => MaterialApp(
      home: AnimePosterScope(
        detail: catalog,
        automatic: catalog,
        active: active,
        child: Builder(builder: (context) {
          const url = 'https://poster.example.test/1';
          automatic = animePosterProvider(context, url: url, width: 40, height: 60);
          return const SizedBox();
        }),
      ),
    );
    await tester.pumpWidget(scope(true));
    expect(automatic.publicOnly, isTrue);
    final auto = automatic.canRequest!;
    expect(auto(), isTrue);
    policy.denied.add(NetworkService.animeAuto);
    expect(auto(), isTrue);
    policy.denied.add(NetworkService.animeBrowse);
    expect(auto(), isFalse);
    policy.denied.clear();
    await tester.pumpWidget(scope(false));
    expect(auto(), isFalse);
    await tester.pumpWidget(scope(true));
    expect(auto(), isTrue);
    await tester.pumpWidget(const SizedBox());
    expect(auto(), isFalse);
  });

  test('详情保留放送、标签、别名与大小图，只回填本机仍引用的占位条目', () async {
    const medium = 'https://example.org/m.jpg';
    const large = 'https://example.org/l.jpg';
    reply = (_) => {
      ..._subject,
      'air_time': '7:05',
      'images': {'medium': medium, 'large': large},
      'tags': [
        {'name': '校园', 'count': 42},
      ],
      'metaTags': ['TV'],
      'infobox': [
        {'key': '别名', 'value': ['星轨']},
      ],
    };
    final item = await catalog.fetchSubjectDetail(42);
    final workspace = catalog.workspace;
    expect(await workspace.loadSubject(item.subjectId), isNull);
    await workspace.saveFollow(AnimeFollowRecord(
      subjectId: item.subjectId,
      subject: AnimeSubject(
        subjectId: item.subjectId, bangumiId: 42, title: item.subjectId, updatedAt: DateTime.utc(1970),
      ),
      status: AnimeFollowStatus.watching,
      updatedAt: DateTime.utc(2026),
    ));
    await catalog.fetchSubjectDetail(42);
    final saved = (await workspace.loadFollow(item.subjectId))!.subject!;
    expect((saved.displayTitle, saved.airTime), ('云端之星', '07:05'));
    expect(saved.tagCounts, {'校园': 42});
    expect(saved.metaTags, ['TV']);
    expect(saved.aliases, ['星轨']);
    expect((saved.coverMediumUrl, saved.coverLargeUrl), (medium, large));
    final tile = AnimePosterImage.cover(saved);
    final hero = AnimePosterImage.cover(saved, large: true);
    expect((tile.url, tile.fallbackUrl), (medium, large));
    expect((hero.url, hero.fallbackUrl), (large, medium));
    final legacy = saved.toJson()..removeWhere((k, _) =>
        const {'airTime', 'coverMediumUrl', 'coverLargeUrl', 'tagCounts', 'metaTags'}.contains(k));
    final old = AnimeSubject.fromJson(legacy);
    expect(old.airTime, isNull);
    expect(old.tagCounts, isEmpty);
    expect(old.metaTags, isEmpty);
    expect(AnimePosterImage.cover(old).url, large);
  });

  test('单集原始资料、章节类型和分集评论通过真实 ID 接到详情并可持久化', () async {
    reply = (uri) => switch (uri.path) {
      '/v0/episodes' => {
        'data': [
          {
            'id': 201,
            'type': 2,
            'ep': 1,
            'airdate': '2026-02-01',
            'duration': '00:01:30',
            'desc': '片头简介',
            'comment': 9,
          },
          {'id': 202, 'type': 3, 'ep': 1},
          {'id': 203, 'type': 4, 'ep': 1},
          {'id': 204, 'type': 5, 'ep': 1},
          {'id': 205, 'type': 1, 'name': '剧场版'},
          {'id': 206, 'type': 1, 'name': '总集篇'},
        ],
      },
      '/p1/episodes/201/comments' => [
        {'content': '评论甲', 'replies': [{'content': '评论乙'}]},
      ],
      _ => throw StateError('未预期的请求'),
    };
    final detail = bindAnimeGatewayUi(catalog.workspace).detail!;
    final page = await detail.fetchSubjectEpisodes(42);
    expect(page.items.map((e) => e.kind), [
      AnimeEpisodeKind.op, AnimeEpisodeKind.ed, AnimeEpisodeKind.pv, AnimeEpisodeKind.mad,
      AnimeEpisodeKind.movie, AnimeEpisodeKind.recap,
    ]);
    final workspace = catalog.workspace;
    await workspace.upsertEpisode(page.items.first);
    final row = (await workspace.listEpisodes('bgm:42')).single;
    expect(row.kind, AnimeEpisodeKind.op);
    expect(row.airDate, campusMoment('2026-02-01', 0));
    expect((row.duration, row.summary, row.commentCount), ('00:01:30', '片头简介', 9));
    final comments = await detail.fetchEpisodeComments(row.bangumiEpisodeId!);
    expect(comments.single.replies.single.content, '评论乙');
    final all = await catalog.catalogEpisodes(42);
    expect(all.take(4).map((e) => e.episodeId), ['bgmep:201', 'bgmep:202', 'ep:preview:1', 'bgmep:204']);
    final legacy = all[2].toJson()..removeWhere((k, _) =>
        const {'airDate', 'duration', 'summary', 'commentCount'}.contains(k));
    expect(legacy['kind'], 'preview');
    expect(AnimeEpisode.fromJson(legacy).kind, AnimeEpisodeKind.pv);
  });

  test('图搜只转交安全预览地址和独立 AniList 编号，取消不发送请求', () async {
    final images = bindAnimeGatewayUi(catalog.workspace).images!;
    const source = 'https://poster.example.test/query';
    const video = 'https://poster.example.test/video';
    reply = (_) => {
      'result': [
        {'similarity': .98, 'anilist': 19, 'video': video},
        {'similarity': .97, 'anilist': 20, 'video': 'https://127.0.0.1/no'},
      ],
    };
    await expectLater(
      images.searchByImageUrl(source, cancel: Future<void>.value()),
      throwsA(isA<AnimeGatewayException>().having((e) => e.code, '分类', AnimeGatewayError.cancelled)),
    );
    expect(requests, isEmpty);
    final matches = await images.searchByImageUrl(source);
    expect((matches.first.videoUrl, matches.first.anilistId), (Uri.parse(video), 19));
    expect((matches.last.videoUrl, matches.last.anilistId), (null, 20));
  });

  test('详情已有本篇时不依赖 p1 再请求，错番身份拒收', () async {
    reply = (_) => [
      {'id': 77, 'type': 1, 'relation': '原作', 'name': '合成原作'},
    ];
    final root = AnimeSubject(subjectId: 'bgm:42', bangumiId: 42, title: '本篇甲', updatedAt: DateTime.utc(2026));
    final graph = await catalog.fetchRelationGraph(42, root: root);
    expect(graph.watchOrder.single, same(root));
    expect(graph.books.single.bangumiId, 77);
    await expectLater(catalog.fetchRelationGraph(99, root: root), throwsA(isA<AnimeGatewayException>()));
    expect(requests.single.url.path, '/v0/subjects/42/subjects');
  });

  test('关联图补本篇，书籍仅按明确类型分类，合并岗位与声优，评论转换 UTC', () async {
    reply = (uri) => switch (uri.path) {
      '/p1/subjects/42' => _subject,
      '/v0/subjects/42/subjects' => [
        {'id': 41, 'relation': '前传', 'name': '序曲'},
        {'id': 43, 'relation': '续集', 'name': '终章'},
        {'id': 44, 'relation': '番外篇', 'name': '番外甲'},
        {'id': 45, 'relation': '剧场版', 'name': '电影甲'},
        {'id': 46, 'relation': '不同演绎', 'name': '平行篇'},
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
    expect(graph.prequels.single.bangumiId, 41);
    expect(graph.sequels.single.bangumiId, 43);
    expect(graph.successors[42], {43});
    expect(graph.sideStories.single.bangumiId, 44);
    expect(graph.moviesOva.single.bangumiId, 45);
    expect(graph.otherAnime.single.bangumiId, 46);
    expect(graph.books.map((b) => b.bangumiId), [70, 71, 72]);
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

  test('手选目录能清空，绑定只向页面提供当前许可的封面', () async {
    const native = 'https://lain.bgm.tv/pic/cover/m/42.jpg';
    final relay = animeCoverRelayUri(Uri.parse(native))!.toString();
    reply = (_) => {
      ..._subject,
      'images': {'large': relay, 'medium': native},
    };
    final workspace = catalog.workspace;
    await workspace.updateSettings((s) => s.copyWith(
      bangumiPinnedApiCandidate: BangumiCandidate.builtin, coverRelayEnabled: true,
    ));
    Future<AnimeSubject> detail() => catalog.fetchSubjectDetail(42, refresh: true);
    expect((await detail()).coverLargeUrl, isNot(relay));
    expect(requests.last.url.host, 'api.bgmapi.com');
    await workspace.updateSettings((s) => s.copyWith(
      bangumiPinnedApiCandidate: '', coverRelayEnabled: true, coverRelayConsentGiven: true,
      bangumiPinnedCoverCandidate: BangumiCandidate.wsrv,
    ));
    expect((await detail()).coverLargeUrl, relay);
    expect(requests.last.url.host, 'next.bgm.tv');
    expect(catalog.relayFirst, isTrue);
    final revoked = catalog.coverCancel;
    await workspace.updateSettings((s) => s.copyWith(bangumiHostMode: AnimeBangumiHostMode.official));
    await revoked.timeout(const Duration(seconds: 2));
    final item = await detail();
    expect(item.coverLargeUrl, isNot(relay));
    expect(item.coverMediumUrl, native);
    expect(catalog.relayFirst, isFalse);
  });

  for (final (mode, pin) in [
    for (final mode in AnimeBangumiHostMode.values) (mode, ''),
    (AnimeBangumiHostMode.mainlandFirst, BangumiCandidate.custom),
    (AnimeBangumiHostMode.official, BangumiCandidate.custom),
  ]) {
    test('后台追番遵循 ${mode.name} 和手选「$pin」，切回仅官方后停止回退', () async {
      final now = DateTime.utc(2026, 12, 24, 4);
      final workspace = catalog.workspace;
      await workspace.updateSettings((s) => s.copyWith(
        bangumiHostMode: mode, bangumiMirror: 'https://proxy.example/bgm/', bangumiPinnedApiCandidate: pin,
      ));
      await workspace.saveFollow(AnimeFollowRecord(
        subjectId: 'bgm:42', updatedAt: now, status: AnimeFollowStatus.watching,
      ));
      final store = AnimeMaintenanceStore(support);
      await store.save(const AnimeMaintenancePreferences(enabled: true));
      final claim = HeadlessClaim();
      addTearDown(claim.close);
      addTearDown(claim.release);
      final runner = AnimeBackgroundRunner(
        support: support,
        network: policy,
        now: () => now,
        enabled: () => true,
        timetable: () async => const CampusTimetable([]),
        onWifi: () async => true,
        notify: (_, {keepGoing}) async => fail('首轮只记录已播水位'),
        client: MockClient((request) async {
          requests.add(request);
          if (mode == AnimeBangumiHostMode.auto && requests.length == 1) {
            await workspace.updateSettings((s) => s.copyWith(bangumiHostMode: AnimeBangumiHostMode.official));
          }
          if (mode == AnimeBangumiHostMode.mainlandFirst && pin.isEmpty) {
            return switch (request.url.path) {
              '/v0/episodes' => http.Response('{"data":[{"id":1,"type":0,"airdate":"2026-12-24"}]}', 200),
              '/p1/calendar' => http.Response('{"4":[{"id":42,"air_time":"01:00"}]}', 200),
              _ => http.Response('', 503),
            };
          }
          return switch (request.url.path) {
            '/bgm/v0/episodes' => http.Response('{"data":[{"id":1,"type":0,"airdate":"2026-12-24"}]}', 200),
            '/bgm/calendar' => http.Response('[{"weekday":{"id":4},"items":[{"id":42,"air_time":"01:00"}]}]', 200),
            _ => http.Response('', 503),
          };
        }),
      );
      await runner.runIfDue(
        deadline: now.add(const Duration(seconds: 30)), keepGoing: () => true, ownership: claim,
      );
      final endpoints = requests.map((r) => '${r.url.origin}${r.url.path}');
      final expected = switch (mode) {
        AnimeBangumiHostMode.official || AnimeBangumiHostMode.auto => ['https://api.bgm.tv/v0/episodes'],
        // 已核验的大陆条目查询不能推断出分集和日历可用。
        AnimeBangumiHostMode.mainlandFirst when pin.isEmpty => [
          'https://api.bgm.tv/v0/episodes', 'https://next.bgm.tv/p1/calendar',
        ],
        AnimeBangumiHostMode.apiFirst || AnimeBangumiHostMode.mainlandFirst => [
          'https://proxy.example/bgm/v0/episodes', 'https://proxy.example/bgm/calendar',
        ],
      };
      expect(endpoints, expected);
      if (expected.length > 1) {
        expect((await store.snapshot()).aired['bgm:42'], greaterThan(0));
      }
      expect(requests.first.url.queryParameters['subject_id'], '42');
      expect(requests.every((r) => !r.headers.containsKey('authorization') && !r.headers.containsKey('cookie')), isTrue);
    });
  }
}
