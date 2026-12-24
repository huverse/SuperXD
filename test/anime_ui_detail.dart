import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/gateway/anime/anime_bangumi_client.dart';
import 'package:superxd/theme/campus_hero_backdrop.dart';
import 'package:superxd/theme/campus_progress_ring.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/cinema/anime/anime_browse_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_character_sheet.dart';
import 'package:superxd/toolbox/cinema/anime/anime_detail_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_detail_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_search_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/toolbox_image.dart';

import 'anime_ui_detail_follow.dart';
import 'anime_ui_support.dart';
import 'text_fit_support.dart';

AnimeSubject _title(int id) => AnimeSubject(
  subjectId: 'bgm:$id',
  bangumiId: id,
  title: '合成系列第 $id 部',
  titleCn: '蓝色星轨第 $id 部',
  updatedAt: DateTime.utc(2026),
  airDate: DateTime.utc(2025),
  totalEpisodes: 12,
  ratingScore: 8.9,
  rank: 325,
  tags: const ['校园', '治愈', '角色 id:123,春'],
  summary: '星辉与云海之间的轻快旅程。' * 12,
  votesCount: const {'9': 42},
);

class _Workspace extends FakeAnimeWorkspace implements AnimeDetailPort, AnimeBrowsePort {
  final commentRequests = <int>[];
  final discussions = <int>[];
  final episodeRequests = <int>[];
  @override
  bool browseAllowed = true;
  final subjects = <int>[];
  bool failComments = false;
  bool failedProfile = false;
  String? search;
  String? literalTag;
  final save = Completer<void>();
  List<AnimePerson> staff = const [];
  AnimeSeries? graph;

  @override
  Future<void> saveFollow(AnimeFollowRecord next) => save.future;

  @override
  Future<AnimeSubjectsPage> discover({
    String? tag,
    int offset = 0,
    bool refresh = false,
    bool ranked = false,
    bool userInitiated = true,
    AnimeCatalogSource? source,
    Future<void>? cancel,
  }) async {
    literalTag = tag;
    return AnimeSubjectsPage(items: <AnimeSubject>[], hasMore: false, nextOffset: 0);
  }

  @override
  Future<AnimeSubject> fetchSubjectDetail(int subjectId, {bool refresh = false}) async {
    subjects.add(subjectId);
    return _title(subjectId);
  }

  @override
  Future<AnimeEpisodesPage> fetchSubjectEpisodes(int subjectId, {int offset = 0}) async {
    episodeRequests.add(offset);
    return (
      items: [
        AnimeEpisode(
          subjectId: 'bgm:$subjectId', seasonId: 's1', episodeId: 'bgmep:$offset',
          episodeNumber: offset + 1.0, titleCn: '合成分集 $offset',
          bangumiEpisodeId: 100 + offset,
          commentCount: 6,
          summary: '合成简介 $offset',
          duration: '00:24:00',
        ),
      ],
      hasMore: offset == 0,
      nextOffset: offset + 3,
    );
  }

  @override
  Future<List<AnimeDetailComment>> fetchEpisodeComments(int episodeId) async {
    discussions.add(episodeId);
    if (failComments) throw StateError('模拟失败');
    return [AnimeDetailComment(content: '本集讨论 $episodeId')];
  }

  @override
  Future<List<AnimeDetailComment>> fetchSubjectComments(int subjectId, {int limit = 20, int offset = 0}) async {
    commentRequests.add(offset);
    if (failComments) throw StateError('模拟失败');
    return [
      for (var i = offset; i < offset + limit && i < 21; i++)
        AnimeDetailComment(content: '番剧吐槽 $i', nickname: '观众甲'),
    ];
  }

  @override
  Future<List<AnimeCharacterProfile>> fetchSubjectCharacters(int subjectId) async => const [
    AnimeCharacterProfile(
      id: 12,
      name: '主角甲',
      relation: '主角',
      actors: [(id: 51, name: '声优甲', image: '', positions: ['配音'])],
    ),
  ];

  @override
  Future<AnimeCharacterProfile> fetchCharacterDetail(int characterId) async {
    if (failedProfile) throw StateError('模拟失败');
    return AnimeCharacterProfile(id: characterId, name: '主角甲', summary: '黄昏来访的角色');
  }

  @override
  Future<List<AnimeDetailComment>> fetchCharacterComments(int characterId) async => const [
    AnimeDetailComment(content: '角色评论甲', replies: [AnimeDetailComment(content: '楼中楼')]),
  ];

  @override
  Future<List<AnimePerson>> fetchSubjectStaff(int subjectId) async => staff;

  @override
  Future<AnimeSeries> fetchRelationGraph(int subjectId, {AnimeSubject? root}) async => graph ?? AnimeSeries(
    watchOrder: [for (var i = 1; i <= 3; i++) _title(i)],
    prequels: [_title(1)],
    sequels: [_title(3)],
    successors: const {1: {2}, 2: {3}},
    books: const [
      (bangumiId: 55, title: '合成漫画', kind: AnimeBookKind.manga, image: '', relation: '原作'),
      (bangumiId: 56, title: '合成轻小说', kind: AnimeBookKind.novel, image: '', relation: '原作'),
    ],
    truncated: false,
  );

  @override
  Future<AnimeSubjectsPage> searchSubjects(
    String query, {
    int offset = 0,
    AnimeBangumiSearchQuery? structured,
    Future<void>? cancel,
  }) async {
    search = query;
    return AnimeSubjectsPage(items: [_title(4)], hasMore: false, nextOffset: 1);
  }

  @override
  Future<void> saveSearchHistory(AnimeSearchHistoryItem item) async {}

  @override
  Future<List<AnimeSearchHistoryItem>> listSearchHistory() async => [];
}

class _RestoredWorkspace extends _Workspace {
  var item = AnimeSubject(subjectId: 'bgm:2', bangumiId: 2, title: 'bgm:2', updatedAt: DateTime.utc(2026));

  @override
  Future<AnimeSubjectHydration> hydrateMissingSubjects({
    String after = '',
    int limit = 24,
    Future<void>? cancel,
  }) async {
    item = _title(2);
    await cancel;
    throw const AnimeCatalogFailure(AnimeGatewayError.cancelled);
  }

  @override
  Future<AnimeSubject> fetchSubjectDetail(int subjectId, {bool refresh = false}) async =>
      item = await super.fetchSubjectDetail(subjectId, refresh: refresh);

  @override
  Future<List<AnimeFollowRecord>> listFollows([AnimeFollowQuery query = const AnimeFollowQuery()]) async => [
    AnimeFollowRecord(
      subjectId: item.subjectId, subject: item, status: AnimeFollowStatus.watching, updatedAt: item.updatedAt,
    ),
  ];

  @override
  Future<List<AnimeWatchProgress>> listHistory({String keyword = '', int offset = 0, int limit = 50}) async => [
    AnimeWatchProgress(subjectId: item.subjectId, subject: item, episodeId: 'ep:1', updatedAt: item.updatedAt),
  ];
}

Future<_Workspace> _pump(WidgetTester tester) async {
  final workspace = _Workspace();
  final service = AnimeService(workspace: workspace);
  addTearDown(service.dispose);
  await animePump(tester, AnimeDetailPage(service: service, subject: _title(2)));
  return workspace;
}

Future<void> _tap(WidgetTester tester, String label) async {
  final finder = find.text(label);
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

void _layout(WidgetTester tester) {
  expect(tester.takeException(), isNull);
  expect(scanTexts(tester).where((it) => it.kind.contains('clip')), isEmpty);
}

List<String> _captureErrors() {
  final previous = campusLog;
  final logs = <String>[];
  addTearDown(() => campusLog = previous);
  campusLog = logs.add;
  return logs;
}

void main() => detailTests();

void detailTests() {
  detailFollowTests();

  test('第二批取消时保留取消分类并刷新第一批已写入的占位资料', () async {
    final workspace = _RestoredWorkspace();
    final service = AnimeService(workspace: workspace);
    addTearDown(service.close);
    expect(await service.load(), isTrue);
    final cancel = Completer<void>();
    final pending = service.hydrateMissingSubjects(cancel: cancel.future);
    expect(service.follows.single.subject!.displayTitle, 'bgm:2');
    cancel.complete();
    await expectLater(
      pending,
      throwsA(isA<AnimeCatalogFailure>().having((e) => e.code, 'code', AnimeGatewayError.cancelled)),
    );
    expect(service.follows.single.subject!.displayTitle, _title(2).displayTitle);
    expect(service.recentHistory.single.subject!.displayTitle, _title(2).displayTitle);
  });

  testWidgets('详情补齐换机占位后追番、在看、历史和续播缓存同步刷新', (tester) async {
    final workspace = _RestoredWorkspace();
    final service = AnimeService(workspace: workspace);
    addTearDown(service.dispose);
    expect(await service.load(), isTrue);
    expect(service.follows.single.subject!.displayTitle, 'bgm:2');
    final revision = service.followRevision;
    await animePump(tester, AnimeDetailPage(service: service, subject: workspace.item));
    expect(service.followRevision, greaterThan(revision));
    for (final item in [
      service.follows.single.subject,
      service.watching.single.subject,
      service.history.single.subject,
      service.recentHistory.single.subject,
    ]) {
      expect(item!.displayTitle, _title(2).displayTitle);
    }
  });

  testWidgets('分集评论按真实编号点开才请求，失败后单独重试', (tester) async {
    final workspace = await _pump(tester);
    final errors = _captureErrors();
    await _tap(tester, '分集');
    expect(workspace.discussions, isEmpty);
    expect(find.text('合成简介 0'), findsOneWidget);
    expect(find.text('00:24:00'), findsOneWidget);
    workspace.failComments = true;
    await _tap(tester, '6 条评论');
    expect(find.text('评论加载失败'), findsOneWidget);
    expect(errors.single, contains('action=episode_comments errorType=StateError'));
    workspace.failComments = false;
    await _tap(tester, '重试');
    expect(find.text('本集讨论 100'), findsOneWidget);
    expect(workspace.discussions, [100, 100]);
    expect(workspace.commentRequests, isEmpty);
    expect(workspace.episodeRequests, [0]);
    _layout(tester);
  });

  testWidgets('平行分支位于观看顺序之后也不标续集，番外单独分组', (tester) async {
    final workspace = await _pump(tester);
    workspace.graph = AnimeSeries(
      watchOrder: [_title(1), _title(2), _title(3)],
      prequels: [_title(1)],
      sideStories: [_title(4)],
      successors: const {1: {2, 3}},
      books: const [],
      truncated: false,
    );
    await _tap(tester, '关联');
    expect(find.text('前传'), findsOneWidget);
    expect(find.text('续集'), findsNothing);
    expect(find.text('番外'), findsOneWidget);
    await _tap(tester, '番外');
    expect(workspace.subjects, [2, 4]);
  });

  testWidgets('详情分集按需请求，按原始响应偏移翻页，撤回浏览授权后不再读取', (tester) async {
    final workspace = await _pump(tester);
    expect(workspace.episodeRequests, isEmpty);
    await _tap(tester, '分集');
    expect(find.text('合成分集 0'), findsOneWidget);
    await _tap(tester, '加载更多分集');
    expect(workspace.episodeRequests, [0, 3]);
    expect(find.text('合成分集 3'), findsOneWidget);
    expect(find.text('加载更多分集'), findsNothing);
    _layout(tester);
    workspace.browseAllowed = false;
    await _tap(tester, '吐槽');
    expect(workspace.commentRequests, isEmpty);
    expect(find.text('联网设置已关闭动漫浏览'), findsOneWidget);
  });

  testWidgets('360dp 大字号下追番保存进度环留在当前胶囊上', (tester) async {
    final workspace = await _pump(tester);
    final chip = find.text('在看');
    await tester.tap(chip);
    await tester.pump(const Duration(milliseconds: 220));
    final ring = tester.getRect(find.byType(CampusProgressRing));
    expect(ring.left, greaterThanOrEqualTo(0));
    expect(ring.right, lessThan(tester.getRect(chip).left));
    _layout(tester);
    workspace.save.complete();
    await tester.pumpAndSettle();
    expect(find.byType(CampusProgressRing), findsNothing);
  });

  testWidgets('含分隔符的标签按字面值传入，不执行其中的搜索指令', (tester) async {
    final workspace = await _pump(tester);
    await _tap(tester, '角色 id:123,春');
    expect(workspace.literalTag, '角色 id:123,春');
    expect(workspace.search, isNull);
  });

  testWidgets('360dp 大字号详情复用头图，展开收起简介和顶栏吸顶', (tester) async {
    await _pump(tester);
    expect(find.byType(CampusHeroBackdrop), findsOneWidget);
    expect(find.descendant(of: find.byType(AppBar), matching: find.text('蓝色星轨第 2 部')), findsNothing);
    _layout(tester);
    await _tap(tester, '展开简介');
    expect(find.text('收起简介'), findsOneWidget);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -260));
    await tester.pumpAndSettle();
    expect(find.descendant(of: find.byType(AppBar), matching: find.text('蓝色星轨第 2 部')), findsOneWidget);
    _layout(tester);
    await _tap(tester, '收起简介');
    expect(find.text('展开简介'), findsOneWidget);
  });

  testWidgets('概览点标签进入搜索，点结果打开对应番剧', (tester) async {
    final workspace = await _pump(tester);
    await _tap(tester, '校园');
    expect(find.byType(AnimeSearchPage), findsOneWidget);
    expect(workspace.search, 'tag:校园');
    await tester.tap(find.byType(ToolboxImageButton));
    await tester.pumpAndSettle();
    expect(workspace.subjects, [2, 4]);
  });

  testWidgets('吐槽延迟加载并按上游页长翻页，保留已读内容', (tester) async {
    final workspace = await _pump(tester);
    expect(workspace.commentRequests, isEmpty);
    await _tap(tester, '吐槽');
    expect(find.text('番剧吐槽 0'), findsOneWidget);
    expect(workspace.commentRequests, [0]);
    await tester.scrollUntilVisible(
      find.text('加载更多吐槽'),
      450,
      scrollable: find.byType(Scrollable).first,
    );
    await _tap(tester, '加载更多吐槽');
    expect(workspace.commentRequests, [0, 20]);
    expect(find.text('番剧吐槽 20'), findsOneWidget);
    expect(find.text('加载更多吐槽'), findsNothing);
    _layout(tester);
  });

  testWidgets('吐槽失败只在原处重试，切回标签复用已有页', (tester) async {
    final workspace = await _pump(tester);
    final errors = _captureErrors();
    workspace.failComments = true;
    await _tap(tester, '吐槽');
    expect(find.text('吐槽加载失败'), findsOneWidget);
    expect(errors.single, contains('action=detail_comments errorType=StateError'));
    workspace.failComments = false;
    await _tap(tester, '重试');
    await _tap(tester, '概览');
    await _tap(tester, '吐槽');
    expect(workspace.commentRequests, [0, 0]);
    expect(find.text('番剧吐槽 0'), findsOneWidget);
  });

  testWidgets('角色弹层合并原声优和资料，评论与资料独立重试', (tester) async {
    final workspace = await _pump(tester);
    final errors = _captureErrors();
    workspace.failedProfile = true;
    await _tap(tester, '角色');
    await _tap(tester, '主角甲');
    expect(find.byType(AnimeCharacterSheet), findsOneWidget);
    expect(find.text('角色资料加载失败'), findsOneWidget);
    expect(errors.single, contains('action=character errorType=StateError'));
    workspace.failedProfile = false;
    await _tap(tester, '重试');
    expect(find.text('黄昏来访的角色'), findsOneWidget);
    expect(find.text('声优'), findsOneWidget);
    expect(find.descendant(of: find.byType(AnimeCharacterSheet), matching: find.text('声优甲')), findsOneWidget);
    await tester.ensureVisible(find.text('楼中楼'));
    await tester.pumpAndSettle();
    expect(find.text('角色评论甲'), findsOneWidget);
    _layout(tester);
  });

  testWidgets('系列顺序保留前传、本篇与续集，支持直达关联番剧', (tester) async {
    final workspace = await _pump(tester);
    await _tap(tester, '关联');
    expect(find.text('前传'), findsOneWidget);
    expect(find.text('本篇'), findsOneWidget);
    expect(find.text('续集'), findsOneWidget);
    final xs = ['前传', '本篇', '续集'].map((text) => tester.getCenter(find.text(text)).dx);
    expect(xs, orderedEquals(xs.toList()..sort()));
    _layout(tester);
    await _tap(tester, '续集');
    expect(workspace.subjects, [2, 3]);
  });

  testWidgets('漫画未开放时复制书名，原作轻小说独立展示', (tester) async {
    await _pump(tester);
    String? copied;
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map<Object?, Object?>)['text'] as String;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await _tap(tester, '关联');
    expect(find.text('前往漫画'), findsNothing);
    expect(find.text('原作漫画'), findsOneWidget);
    await tester.ensureVisible(find.text('复制书名').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('复制书名').first);
    await tester.pumpAndSettle();
    expect(copied, '合成漫画');
    expect(find.text('原作轻小说'), findsOneWidget);
    _layout(tester);
  });

  for (final revoke in [false, true]) {
    testWidgets(revoke ? '关联页已显示时关闭漫画门禁，跳转前重查并提供复制提示' : '漫画可用时通过公开路由直达漫画，轻小说不误跳', (tester) async {
      var enabled = true;
      final service = AnimeService(workspace: _Workspace(), mangaAvailable: true, mangaEnabled: () => enabled);
      final router = GoRouter(routes: [
        GoRoute(path: '/', builder: (_, _) => AnimeDetailPage(service: service, subject: _title(2))),
        GoRoute(path: '/toolbox/manga', builder: (_, _) => const Scaffold(body: Text('漫画已打开'))),
      ]);
      addTearDown(service.dispose);
      addTearDown(router.dispose);
      await tester.pumpWidget(MaterialApp.router(theme: campusTheme(), routerConfig: router));
      await tester.pumpAndSettle();
      await _tap(tester, '关联');
      expect(find.text('前往漫画'), findsOneWidget);
      await tester.ensureVisible(find.text('前往漫画'));
      await tester.pumpAndSettle();
      enabled = !revoke;
      await tester.tap(find.text('前往漫画'));
      await tester.pumpAndSettle();
      expect(find.text('漫画已打开'), revoke ? findsNothing : findsOneWidget);
      if (revoke) expect(find.text('漫画入口暂不可用，请复制书名搜索'), findsOneWidget);
    });
  }

  testWidgets('Bangumi 关系图跨多部前传还原观看顺序，同人多岗位合为一张卡', (tester) async {
    final workspace = await _pump(tester);
    final client = AnimeBangumiClient(client: MockClient((request) async {
      final response = switch (request.url.path) {
        '/v0/subjects/2/persons' => [
          {'id': 41, 'name': '制作甲', 'relation': '脚本'},
          {'id': 41, 'name': '制作甲', 'relation': '导演'},
        ],
        '/v0/subjects/2/subjects' => [
          {'id': 3, 'name': '合成终章', 'relation': '续集'},
          {'id': 1, 'name': '合成前传', 'relation': '前传'},
          {'id': 5, 'name': '合成原作', 'relation': '原作', 'type': 1},
        ],
        '/v0/subjects/1/subjects' => [
          {'id': 4, 'name': '合成起源', 'relation': '前传'},
          {'id': 2, 'name': '合成本篇', 'relation': '续集'},
        ],
        _ => <Object>[],
      };
      return http.Response.bytes(utf8.encode(jsonEncode(response)), 200);
    }));
    addTearDown(client.close);
    await tester.runAsync(() async {
      final staff = await client.fetchSubjectStaff(2);
      workspace.staff = [
        for (final entry in staff)
          (id: entry.id, name: entry.name, image: entry.image, positions: entry.positions),
      ];
      final graph = await client.fetchRelationGraph(2);
      expect(graph.watchOrder, [4, 1, 2, 3]);
      workspace.graph = AnimeSeries(
        watchOrder: graph.watchOrder.map(_title).toList(),
        prequels: graph.prequels.map((e) => _title(e.id)).toList(),
        sequels: graph.sequels.map((e) => _title(e.id)).toList(),
        successors: graph.successors,
        truncated: graph.truncated,
        books: [
          for (final book in graph.relatedBooks)
            (bangumiId: book.id, title: book.title, image: book.image, relation: book.relation, kind: AnimeBookKind.unknown),
        ],
      );
    });
    await _tap(tester, '关联');
    expect(find.text('前传'), findsNWidgets(2));
    expect(find.text('原作书籍'), findsOneWidget);
    expect(find.text('合成原作'), findsOneWidget);
    await _tap(tester, '制作人员');
    expect(find.text('制作甲'), findsOneWidget);
    expect(findDotted('导演 · 脚本'), findsOneWidget);
    _layout(tester);
  });

  testWidgets('详情选源入口未接入片源时展示明确提示', (tester) async {
    await _pump(tester);
    await _tap(tester, '搜源选集');
    expect(find.text('当前工作区未接入片源服务'), findsOneWidget);
  });
}
