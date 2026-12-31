import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_workspace_port.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/gateway/anime/anime_bangumi_client.dart';
import 'package:superxd/theme/campus_hero_backdrop.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_progress_ring.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/toolbox/cinema/anime/anime_browse_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_character_sheet.dart';
import 'package:superxd/toolbox/cinema/anime/anime_detail_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_detail_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_detail_tabs.dart';
import 'package:superxd/toolbox/cinema/anime/anime_downloads_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_section_host.dart';
import 'package:superxd/toolbox/cinema/anime/anime_source_sheet.dart';
import 'package:superxd/toolbox/cinema/anime/anime_timeline_view.dart';
import 'package:superxd/toolbox/cinema/anime/anime_ui_kit.dart';
import 'package:superxd/toolbox/cinema/anime/anime_search_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/toolbox_cover_seal.dart';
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
  @override
  bool autoBrowseAllowed = true;
  final subjects = <int>[];
  bool failComments = false;
  bool failedProfile = false;
  String? search;
  String? literalTag;
  final save = Completer<void>();
  final progress = <String, AnimeWatchProgress>{};
  final pendingComments = <int, Completer<List<AnimeDetailComment>>>{};
  List<AnimeEpisode>? catalog;
  Completer<void>? heldProgress;

  @override
  Future<List<AnimeEpisode>> listEpisodes(String subjectId, {String? seasonId}) async => [];

  @override
  Future<Map<String, AnimeWatchProgress?>> loadTrackingProgress(String subjectId, Set<String> episodeIds) async {
    final rows = {for (final id in episodeIds) if (progress.containsKey(id)) id: progress[id]};
    await heldProgress?.future;
    return rows;
  }

  @override
  Future<void> saveProgress(AnimeWatchProgress row) async => progress[row.episodeId] = row;

  @override
  Future<AnimeWatchProgress?> loadProgress(String subjectId, String episodeId) async => progress[episodeId];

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
    return AnimeSubjectsPage(items: [_title(4)], hasMore: false, nextOffset: 1);
  }

  @override
  Future<AnimeSubject> fetchSubjectDetail(int subjectId, {bool refresh = false}) async {
    subjects.add(subjectId);
    return _title(subjectId);
  }

  @override
  Future<AnimeEpisodesPage> fetchSubjectEpisodes(int subjectId, {int offset = 0}) async {
    episodeRequests.add(offset);
    if (catalog case final items?) return (items: items, hasMore: false, nextOffset: items.length);
    return (
      items: [
        AnimeEpisode(
          subjectId: 'bgm:$subjectId',
          seasonId: 's1',
          episodeId: 'bgmep:$offset',
          episodeNumber: offset + 1.0,
          titleCn: '合成分集 $offset',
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
    if (pendingComments[episodeId] case final pending?) return pending.future;
    if (failComments) throw StateError('模拟失败');
    return [AnimeDetailComment(content: '本集讨论 $episodeId')];
  }

  @override
  Future<List<AnimeDetailComment>> fetchSubjectComments(int subjectId, {int limit = 20, int offset = 0}) async {
    commentRequests.add(offset);
    if (failComments) throw StateError('模拟失败');
    return [
      for (var i = offset; i < offset + limit && i < 21; i++) AnimeDetailComment(content: '番剧吐槽 $i', nickname: '观众甲'),
    ];
  }

  @override
  Future<List<AnimeCharacterProfile>> fetchSubjectCharacters(int subjectId) async => const [
    AnimeCharacterProfile(
      id: 12,
      name: '主角甲',
      relation: '主角',
      actors: [
        (id: 51, name: '声优甲', image: '', positions: ['配音']),
      ],
    ),
  ];

  @override
  Future<AnimeCharacterProfile> fetchCharacterDetail(int characterId) async {
    if (failedProfile) throw StateError('模拟失败');
    return AnimeCharacterProfile(id: characterId, name: '主角甲', summary: '生日：1 月 2 日\n黄昏来访的角色');
  }

  @override
  Future<List<AnimeDetailComment>> fetchCharacterComments(int characterId) async => const [
    AnimeDetailComment(
      content: '角色评论甲',
      replies: [AnimeDetailComment(content: '楼中楼')],
    ),
  ];

  @override
  Future<List<AnimePerson>> fetchSubjectStaff(int subjectId) async => staff;

  @override
  Future<AnimeSeries> fetchRelationGraph(int subjectId, {AnimeSubject? root}) async =>
      graph ??
      AnimeSeries(
        watchOrder: [for (var i = 1; i <= 3; i++) _title(i)],
        prequels: [_title(1)],
        sequels: [_title(3)],
        successors: const {
          1: {2},
          2: {3},
        },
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
    bool refresh = false,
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

class _PlaybackWorkspace extends _Workspace {
  final history = Completer<void>();
  int historyReads = 0;

  @override
  Future<List<AnimeWatchProgress>> listContinueWatching(int limit) async => progress.values.take(limit).toList();

  @override
  Future<List<AnimeWatchProgress>> listHistory({String keyword = '', int offset = 0, int limit = 50}) async {
    if (++historyReads == 1) await history.future;
    return progress.values.skip(offset).take(limit).toList();
  }
}

class _NextEpisode extends _Workspace {
  final next = AnimeWatchProgress(
    subjectId: 'bgm:2', episodeId: 'ep:main:5', episodeNumber: 5, seasonId: 's1',
    sourceId: 'source', roadKey: 'road', updatedAt: DateTime.utc(2026),
  );

  @override
  Future<AnimeCatalogCalendar<AnimeSubject>> calendar({
    int? year, int? quarter, bool refresh = false, bool userInitiated = true, Future<void>? cancel,
  }) async => AnimeCatalogCalendar({1: [_title(2)]}, source: AnimeCatalogSource.next);

  @override
  Future<List<AnimeWatchProgress>> listContinueWatching(int limit) async => [
    if (progress[next.episodeId]?.lastPlayedAt == null && progress[next.episodeId]?.completed != true) next,
  ];

  @override
  Future<Map<String, AnimeTimelineProgress>> loadTimelineProgress(Set<String> subjectIds) async => {
    next.subjectId: (
      latest: AnimeWatchProgress(
        subjectId: next.subjectId, episodeId: 'ep:main:4', episodeNumber: 4, seasonId: 's1',
        completed: true, sourceId: 'source', roadKey: 'road', updatedAt: next.updatedAt,
        nextEpisode: const AnimeEpisode(subjectId: 'bgm:2', episodeId: 'ep:main:5', seasonId: 's1'),
      ),
      resume: (await listContinueWatching(1)).singleOrNull,
    ),
  };
}

class _OfflineWorkspace extends _Workspace implements AnimeDownloadsPort {
  final changes = StreamController<void>.broadcast();
  final checked = <String>[];

  @override
  List<AnimeDownloadItem> downloadTasks = [];

  @override
  Future<void> downloadsReady({bool retry = false}) async {}

  @override
  Stream<void> get downloadChanges => changes.stream;

  @override
  Future<String?> offlinePath(String taskKey) async {
    checked.add(taskKey);
    return 'offline.mp4';
  }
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
      subjectId: item.subjectId,
      subject: item,
      status: AnimeFollowStatus.watching,
      updatedAt: item.updatedAt,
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

Future<void> _show(WidgetTester tester, String label) async {
  final item = find.text(label);
  if (item.evaluate().isEmpty) {
    final pane = find.descendant(of: find.byType(AnimeDetailTabs), matching: find.byType(CustomScrollView)).first;
    await tester.scrollUntilVisible(
      item,
      250,
      scrollable: find.descendant(of: pane, matching: find.byType(Scrollable)).first,
    );
  }
  await Scrollable.ensureVisible(tester.element(item), alignment: .5);
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, String label) async {
  final finder = label == '番外'
      ? find.ancestor(of: find.text(label), matching: find.byType(ToolboxImageButton))
      : find.text(label);
  if (finder.hitTestable().evaluate().isEmpty) {
    await Scrollable.ensureVisible(tester.element(finder), alignment: .5);
  }
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Future<void> _episodeMenu(WidgetTester tester) async {
  final button = find.byTooltip('分集操作').first;
  expect(tester.getSize(button).height, greaterThanOrEqualTo(48));
  expect(tester.getSize(button).width, greaterThanOrEqualTo(48));
  await tester.tap(button);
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

AnimeEpisode _episode(int id, {int? number, AnimeEpisodeKind kind = AnimeEpisodeKind.main, DateTime? airDate}) =>
    AnimeEpisode(
      subjectId: 'bgm:2',
      seasonId: 's1',
      episodeId: 'bgmep:$id',
      bangumiEpisodeId: id,
      episodeNumber: (number ?? id).toDouble(),
      title: '测试集 $id',
      kind: kind,
      airDate: airDate,
    );

void main() => detailTests();

void detailTests() {
  detailFollowTests();

  testWidgets('392dp 详情滑到相邻页前立即显示裁剪骨架，未选中不请求分集', (tester) async {
    final workspace = _Workspace()..catalog = [];
    final service = AnimeService(workspace: workspace);
    addTearDown(service.dispose);
    await animePump(tester, AnimeDetailPage(service: service, subject: _title(2)), width: 392);
    final pages = tester.widget<AnimeDetailTabs>(find.byType(AnimeDetailTabs)).controller;
    pages.jumpTo(180);
    await tester.pump();
    final overview = find.byKey(const ValueKey(('bgm:2', 0)));
    final preview = find.byKey(const ValueKey(('bgm:2', 1)));
    for (final page in [overview, preview]) {
      expect(tester.widget<ClipRect>(page).clipBehavior, Clip.hardEdge);
      expect(tester.getSize(page).width, 392);
    }
    expect(tester.getRect(overview).right, tester.getRect(preview).left);
    final skeleton = find.descendant(of: preview, matching: find.byType(CampusSkeletonBox));
    expect(tester.getRect(skeleton.first).left, lessThan(392));
    expect(workspace.episodeRequests, isEmpty);
    pages.jumpToPage(1);
    await tester.pumpAndSettle();
    expect(workspace.episodeRequests, [0]);
    expect(skeleton, findsNothing);
    expect(find.descendant(of: preview, matching: find.byType(CampusActivityEmpty)), findsOneWidget);
    expect(find.text('暂无分集'), findsOneWidget);
  });

  testWidgets('D8 切栏动画中跨 839 与 840 后正文和选中页对齐', (tester) async {
    final workspace = _Workspace()..catalog = [_episode(4)];
    final service = AnimeService(workspace: workspace);
    addTearDown(service.dispose);
    await animePump(tester, AnimeDetailPage(service: service, subject: _title(2)), width: 839, scale: 1);
    final tabs = find.byType(AnimeDetailTabs);
    for (final (label, tab, width) in [('分集', 1, 840.0), ('吐槽', 2, 839.0)]) {
      await tester.tap(find.text(label));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      final pages = tester.widget<AnimeDetailTabs>(tabs).controller;
      expect(pages.page, inExclusiveRange(tab - 1, tab));
      tester.view.physicalSize = Size(width, 800);
      await tester.pumpAndSettle();
      expect(pages.page, tab);
      expect(tester.widget<AnimeDetailTabs>(tabs).animatingTo!(), isNull);
      expect(find.text(tab == 1 ? '测试集 4' : '番剧吐槽 0').hitTestable(), findsOneWidget);
    }
    expect(workspace.episodeRequests, [0]);
    expect(workspace.commentRequests, [0]);
  });

  testWidgets('839、840 和 900 往返保留详情分栏、分页、纵向偏移与首访请求', (tester) async {
    final workspace = _Workspace();
    final service = AnimeService(workspace: workspace);
    addTearDown(service.dispose);
    addTearDown(tester.view.resetPadding);
    addTearDown(tester.view.resetViewPadding);
    await animePump(
      tester,
      AnimeDetailPage(service: service, subject: _title(2), initialTab: AnimeDetailTab.reviews),
      width: 839,
      scale: 1,
    );
    final tabs = find.byType(AnimeDetailTabs);
    final pages = tester.widget<AnimeDetailTabs>(tabs).controller;
    final nested = find.byType(NestedScrollView);
    final state = tester.state<NestedScrollViewState>(nested);
    expect(pages.page, AnimeDetailTab.reviews.index);
    expect(workspace.episodeRequests, isEmpty);
    expect(workspace.commentRequests, [0]);
    await tester.scrollUntilVisible(
      find.text('加载更多吐槽'),
      450,
      scrollable: find.descendant(of: tabs, matching: find.byType(Scrollable)).last,
    );
    await _tap(tester, '加载更多吐槽');
    expect(workspace.commentRequests, [0, 20]);
    expect(find.text('番剧吐槽 20'), findsOneWidget);
    state.innerController.jumpTo(260);
    await tester.pumpAndSettle();
    final offset = state.innerController.offset;
    expect(offset, 260);
    for (final (width, inset) in [(840.0, 0.0), (900.0, 0.0), (839.0, 0.0), (840.0, 1.0), (840.0, 0.0)]) {
      tester.view.physicalSize = Size(width, 800);
      tester.view.padding = FakeViewPadding(right: inset);
      tester.view.viewPadding = FakeViewPadding(right: inset);
      await tester.pumpAndSettle();
      expect(tester.state<NestedScrollViewState>(nested), same(state));
      expect(tester.widget<AnimeDetailTabs>(tabs).controller, same(pages));
      expect(pages.page, AnimeDetailTab.reviews.index);
      expect(state.innerController.offset, closeTo(offset, .01));
      expect(workspace.commentRequests, [0, 20]);
      expect(workspace.episodeRequests, isEmpty);
      expect(workspace.subjects, [2]);
      final wide = width - inset >= 840;
      expect(tester.getRect(nested).left, wide ? greaterThan(0) : equals(0));
      final extent = state.outerController.position.maxScrollExtent;
      expect(extent, wide ? equals(0) : greaterThan(0));
      expect(state.outerController.offset, closeTo(extent, .01));
      expect(tester.takeException(), isNull);
    }
    await _tap(tester, '概览');
    expect(workspace.episodeRequests, isEmpty, reason: '经过的分集页仍是骨架');
    await _tap(tester, '分集');
    await _tap(tester, '加载更多分集');
    await _tap(tester, '吐槽');
    expect(state.innerController.offset, closeTo(offset, .01));
    tester.view.physicalSize = const Size(839, 800);
    await tester.pumpAndSettle();
    await _tap(tester, '分集');
    expect(find.text('合成分集 3'), findsOneWidget);
    expect(workspace.episodeRequests, [0, 3]);
    expect(workspace.commentRequests, [0, 20]);
  });

  testWidgets('双栏左右独立滚动，右侧主按钮固定避让提示条', (tester) async {
    final workspace = _Workspace();
    final service = AnimeService(workspace: workspace);
    addTearDown(service.dispose);
    await animePump(
      tester,
      AnimeDetailPage(service: service, subject: _title(2), initialTab: AnimeDetailTab.reviews),
      width: 900,
      height: 260,
    );
    final hero = find.byType(AnimeDetailHero);
    final primary = find.byType(AnimeDetailPrimary);
    final nested = find.byType(NestedScrollView);
    final state = tester.state<NestedScrollViewState>(nested);
    final start = tester.getRect(primary);
    expect(start.bottomRight, const Offset(884, 244));
    expect(start.left, greaterThan(tester.getRect(nested).left));
    final top = tester.getTopLeft(hero).dy;
    await tester.dragFrom(Offset(tester.getCenter(hero).dx, 174), const Offset(0, -110));
    await tester.pumpAndSettle();
    final left = tester.getTopLeft(hero).dy;
    expect(left, lessThan(top));
    expect(state.innerController.offset, 0);
    expect(tester.getRect(primary), start);
    await tester.drag(nested, const Offset(0, -100));
    await tester.pumpAndSettle();
    expect(state.innerController.offset, greaterThan(0));
    expect(tester.getTopLeft(hero).dy, left);
    expect(tester.getSize(primary), const Size.square(52));
    expect(tester.getRect(primary).bottomRight, start.bottomRight);
    showCampusToast(tester.element(primary), '提示条避让');
    await tester.pumpAndSettle();
    expect(tester.getRect(find.text('提示条避让')).bottom, lessThan(start.top));
    await tester.tap(find.text('提示条避让'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('详情分享只保留顶栏入口，关联作品为空显示统一插画', (tester) async {
    final workspace = await _pump(tester);
    workspace.graph = const AnimeSeries(watchOrder: [], books: [], truncated: false);
    final original = find.text(_title(2).title);
    expect(tester.widget<Text>(original).maxLines, 1);
    expect(find.ancestor(of: original, matching: find.byType(TextButton)), findsNothing);
    await _tap(tester, '关联');
    expect(find.descendant(of: find.byType(CampusActivityEmpty), matching: find.text('暂无关联作品')), findsOneWidget);
    expect(find.byTooltip('分享番剧'), findsOneWidget);
    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    expect(find.text('复制番名'), findsOneWidget);
    expect(find.text('复制原名'), findsOneWidget);
    expect(find.text('分享'), findsNothing);
  });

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
    expect(findDotted('24分', containing: true), findsOneWidget);
    expect(findDotted('6条评论', containing: true), findsOneWidget);
    workspace.failComments = true;
    await _episodeMenu(tester);
    expect(workspace.discussions, isEmpty);
    await _tap(tester, '看评论');
    expect(find.text('评论加载失败'), findsOneWidget);
    expect(errors.single, contains('action=episode_comments errorType=StateError'));
    workspace.failComments = false;
    await _tap(tester, '重试');
    expect(find.text('本集讨论 100'), findsNothing);
    expect(find.text('评论可能剧透'), findsOneWidget);
    await _tap(tester, '先折叠内容');
    expect(find.text('本集讨论 100'), findsOneWidget);
    expect(workspace.discussions, [100, 100]);
    expect(workspace.commentRequests, isEmpty);
    expect(workspace.episodeRequests, [0]);
    _layout(tester);
  });

  testWidgets('初始分集保持吸顶，未播出集不播放仍能看评论，特别篇与 OP 单列', (tester) async {
    final workspace = _Workspace()
      ..catalog = [
        _episode(11, airDate: DateTime.now().toUtc().add(const Duration(days: 2))),
        _episode(12, kind: AnimeEpisodeKind.sp),
        _episode(13, kind: AnimeEpisodeKind.op),
      ];
    final opened = <AnimePlayLaunchRequest>[];
    final service = AnimeService(workspace: workspace, onOpenPlayer: (request) async => opened.add(request));
    addTearDown(service.dispose);
    await animePump(tester, AnimeDetailPage(service: service, subject: _title(2), initialTab: AnimeDetailTab.episodes));
    expect(workspace.episodeRequests, [0]);
    expect(findDotted('未播出', containing: true), findsOneWidget);
    expect(find.text('正片'), findsOneWidget);
    expect(find.text('特别篇'), findsOneWidget);
    await tester.tap(find.text('测试集 11'));
    await tester.pumpAndSettle();
    expect(opened, isEmpty);
    expect(find.byType(AnimeSourceSheet), findsNothing);
    await _episodeMenu(tester);
    expect(find.text('换番源看'), findsNothing);
    expect(find.text('下载这一集'), findsNothing);
    await _tap(tester, '看评论');
    expect(workspace.discussions, [11]);
    expect(find.text('评论可能剧透'), findsOneWidget);
    expect(find.text('本集讨论 11'), findsNothing);
    await tester.tap(find.byTooltip('关闭').first);
    await tester.pumpAndSettle();
    await _show(tester, 'OP / ED');
    expect(find.text('OP / ED'), findsOneWidget);
  });

  for (final fail in [false, true]) {
    testWidgets('概览续播返回，首个历史回读${fail ? '失败' : '延迟'}时保活分集不再提交旧进度', (tester) async {
      final workspace = _PlaybackWorkspace()..catalog = [_episode(4)];
      void save(int seconds) {
        workspace.progress['ep:main:4'] = AnimeWatchProgress(
          subjectId: 'bgm:2', episodeId: 'ep:main:4', seasonId: 's1', episodeNumber: 4,
          sourceId: 'source-$seconds', roadKey: 'road', positionMs: seconds * 1000,
          durationMs: 1200000, updatedAt: DateTime.utc(2026),
        );
      }
      save(60);
      final opened = <AnimePlayLaunchRequest>[];
      final service = AnimeService(workspace: workspace, onOpenPlayer: (request) async {
        opened.add(request);
        save(600);
      });
      addTearDown(service.dispose);
      await animePump(tester, AnimeDetailPage(service: service, subject: _title(2)));
      await _tap(tester, '分集');
      expect(find.text('看到 01:00'), findsOneWidget);
      await _tap(tester, '概览');
      await tester.tap(find.byType(AnimeDetailPrimary));
      await tester.pump();
      expect(opened.single.resumeMs, 60000);
      expect(workspace.historyReads, 1);
      if (fail) workspace.history.completeError(StateError('合成历史回读失败'));
      await tester.tap(find.text('分集'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump();
      if (!fail) {
        expect(find.text('看到 10:00'), findsOneWidget);
        await tester.tap(find.text('测试集 4'));
        await tester.pump();
        expect(opened, hasLength(1));
        workspace.history.complete();
      }
      await tester.pumpAndSettle();
      expect(find.text('看到 10:00'), findsOneWidget);
      await _tap(tester, '测试集 4');
      expect(opened, hasLength(2));
      expect(opened.last.sourceId, 'source-600');
      expect(opened.last.resumeMs, 600000);
    });
  }

  testWidgets('保活分集等待新进度，拒绝旧来源与迟到回执', (tester) async {
    final workspace = _Workspace()..catalog = [_episode(4)];
    final opened = <AnimePlayLaunchRequest>[];
    final service = AnimeService(workspace: workspace, onOpenPlayer: (request) async => opened.add(request));
    addTearDown(service.dispose);
    void save(int seconds) {
      workspace.progress['ep:main:4'] = AnimeWatchProgress(
        subjectId: 'bgm:2', episodeId: 'ep:main:4', seasonId: 's1', episodeNumber: 4,
        sourceId: 'source-$seconds', roadKey: 'road', positionMs: seconds * 1000,
        durationMs: 1200000, updatedAt: DateTime.utc(2026),
      );
    }
    save(60);
    await animePump(tester, AnimeDetailPage(service: service, subject: _title(2)));
    await _tap(tester, '分集');
    expect(find.text('看到 01:00'), findsOneWidget);
    await _tap(tester, '概览');
    final pending = workspace.heldProgress = Completer<void>();
    save(300);
    final context = tester.element(find.byType(AnimeDetailPage));
    await service.resume(context, workspace.progress.values.single);
    await _tap(tester, '分集');
    await _tap(tester, '测试集 4');
    expect(opened, hasLength(1));
    workspace.heldProgress = null;
    save(600);
    await service.resume(context, workspace.progress.values.single);
    await tester.pumpAndSettle();
    pending.complete();
    await tester.pumpAndSettle();
    expect(find.text('看到 10:00'), findsOneWidget);
    await _tap(tester, '测试集 4');
    expect(opened.last.sourceId, 'source-600');
    expect(opened.last.resumeMs, 600000);
    expect(opened, hasLength(3));
    expect(workspace.episodeRequests, [0]);
  });

  testWidgets('D5 手动标记看过和取消后详情与时间表同步更新下一集', (tester) async {
    final workspace = _NextEpisode()..catalog = [_episode(5)];
    final service = AnimeService(workspace: workspace);
    addTearDown(service.dispose);
    await animePump(tester, AnimeTimelineView(
      service: service, now: DateTime.utc(2026, 5, 4), onShowWatching: () {},
    ), scale: 1);
    for (final watched in [true, false]) {
      expect(find.text('可看第5集'), watched ? findsOneWidget : findsNothing);
      await _tap(tester, _title(2).titleCn);
      await _tap(tester, '分集');
      await tester.longPress(find.text('测试集 5'));
      await tester.pumpAndSettle();
      await _tap(tester, watched ? '标为看过' : '标为没看');
      final primary = tester.widget<AnimeDetailPrimary>(find.byType(AnimeDetailPrimary));
      expect(primary.progress?.episodeId, watched ? null : 'ep:main:5');
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('可看第5集'), watched ? findsNothing : findsOneWidget);
    }
  });

  testWidgets('分集标记看过和没看不写播放时间，保留已有进度和线路', (tester) async {
    final workspace = await _pump(tester);
    final playedAt = DateTime.utc(2025);
    workspace.catalog = [_episode(1), _episode(2)];
    workspace.progress['ep:main:2'] = AnimeWatchProgress(
      subjectId: 'bgm:2',
      episodeId: 'ep:main:2',
      sourceId: 'source',
      sourceDigest: animeSourceRefDigest('show-42'),
      sourceRef: 'show-42',
      roadKey: 'road',
      seasonId: 's1',
      positionMs: 65000,
      durationMs: 120000,
      updatedAt: playedAt,
    );
    await _tap(tester, '分集');
    expect(find.text('看到 01:05'), findsOneWidget);
    Future<void> mark(int id, String label) async {
      await tester.longPress(find.text('测试集 $id'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }

    await mark(1, '标为看过');
    expect(workspace.progress['ep:main:1']!.completed, isTrue);
    expect(workspace.progress['ep:main:1']!.lastPlayedAt, isNull);
    await _episodeMenu(tester);
    await _tap(tester, '看评论');
    expect(find.text('本集讨论 1'), findsOneWidget);
    await tester.tap(find.byTooltip('关闭').first);
    await tester.pumpAndSettle();
    await mark(1, '标为没看');
    expect(workspace.progress['ep:main:1']!.completed, isFalse);
    expect(workspace.progress['ep:main:1']!.lastPlayedAt, isNull);
    await mark(2, '标为看过');
    final saved = workspace.progress['ep:main:2']!;
    expect(saved.lastPlayedAt, playedAt);
    expect(saved.positionMs, 65000);
    expect(saved.playbackCompleted, isFalse);
    expect(saved.completed, isTrue);
    expect(saved.roadKey, 'road');
    expect(saved.sourceId, 'source');
    expect(saved.sourceRef, 'show-42');
  });

  testWidgets('分集行按唯一类型集号续播，重号只带真实集号进搜源', (tester) async {
    final workspace = _Workspace()..catalog = [_episode(3), _episode(4), _episode(5, number: 4)];
    final opened = <AnimePlayLaunchRequest>[];
    final service = AnimeService(workspace: workspace, onOpenPlayer: (request) async => opened.add(request));
    addTearDown(service.dispose);
    for (final id in [3, 4]) {
      workspace.progress['ep:main:$id'] = AnimeWatchProgress(
        subjectId: 'bgm:2',
        episodeId: 'ep:main:$id',
        sourceId: 'source',
        roadKey: 'road',
        seasonId: 's1',
        positionMs: 65000,
        durationMs: 120000,
        updatedAt: DateTime.utc(2026),
      );
    }
    await animePump(tester, AnimeDetailPage(service: service, subject: _title(2)));
    await _tap(tester, '分集');
    await _tap(tester, '测试集 3');
    expect(opened.single.episodeId, 'ep:main:3');
    expect(opened.single.resumeMs, 65000);
    await _tap(tester, '测试集 5');
    expect(opened, hasLength(1));
    final sheet = tester.widget<AnimeSourceSheet>(find.byType(AnimeSourceSheet));
    expect(sheet.target?.episodeId, 'bgmep:5');
    expect(sheet.target?.bangumiEpisodeId, 5);
  });

  testWidgets('分集下载完成后在原位显示，已下载优先复核成品并保留原播放位置', (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final workspace = _OfflineWorkspace()..catalog = [_episode(3)];
    workspace.progress['ep:main:3'] = AnimeWatchProgress(
      subjectId: 'bgm:2',
      episodeId: 'ep:main:3',
      sourceId: 'source',
      roadKey: 'road',
      seasonId: 's1',
      positionMs: 65000,
      durationMs: 120000,
      updatedAt: DateTime.utc(2026),
    );
    final opened = <AnimePlayLaunchRequest>[];
    final service = AnimeService(workspace: workspace, onOpenPlayer: (request) async => opened.add(request));
    addTearDown(service.dispose);
    addTearDown(workspace.changes.close);
    await animePump(tester, AnimeDetailPage(service: service, subject: _title(2)));
    await _tap(tester, '分集');
    expect(find.byTooltip('已下载'), findsNothing);
    await tester.longPress(find.text('测试集 3'));
    await tester.pumpAndSettle();
    expect(find.text('换番源看'), findsOneWidget);
    expect(find.text('下载这一集'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    workspace.downloadTasks.add(
      AnimeDownloadItem(
        taskKey: 'saved',
        subject: _title(2),
        episodeId: 'ep:main:3',
        episodeTitle: '测试集 3',
        sourceId: 'source',
        roadKey: 'road',
        state: AnimeDownloadState.completed,
        episode: AnimeEpisode.fromJson({..._episode(3).toJson(), 'episodeId': 'ep:main:3'}),
      ),
    );
    workspace.changes.add(null);
    await tester.pumpAndSettle();
    expect(find.byTooltip('已下载'), findsOneWidget);
    await _episodeMenu(tester);
    expect(find.text('下载这一集'), findsNothing);
    await _tap(tester, '换番源看');
    final target = tester.widget<AnimeSourceSheet>(find.byType(AnimeSourceSheet)).target!;
    expect(target.episodeId, 'ep:main:3');
    expect(target.bangumiEpisodeId, 3);
    expect(target.seasonId, 's1');
    expect(opened, isEmpty);
    expect(workspace.checked, isEmpty);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await _tap(tester, '测试集 3');
    expect(workspace.checked, ['saved']);
    expect(opened.single.offlinePath, 'offline.mp4');
    expect(opened.single.resumeMs, 65000);
    expect(opened.single.episode.bangumiEpisodeId, 3);
  });

  testWidgets('播放器评论换集丢弃旧响应，缺编号和端口时不假装可以读取', (tester) async {
    final workspace = _Workspace();
    final service = AnimeService(workspace: workspace);
    addTearDown(service.dispose);
    final previous = workspace.pendingComments[1] = Completer<List<AnimeDetailComment>>();
    Future<void> change(AnimeEpisode episode, {bool available = true}) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: campusTheme(),
          home: Scaffold(
            body: AnimePlayerCommentsPanel(service: available ? service : null, episode: episode, completed: true),
          ),
        ),
      );
      await tester.pump();
    }

    await change(_episode(1));
    expect(workspace.discussions, [1]);
    await change(_episode(2));
    previous.complete(const [AnimeDetailComment(content: '迟到的评论')]);
    await tester.pumpAndSettle();
    expect(find.text('本集讨论 2'), findsOneWidget);
    expect(find.text('迟到的评论'), findsNothing);
    await change(_episode(3), available: false);
    expect(find.text('这一集没有对应的讨论'), findsOneWidget);
    await change(const AnimeEpisode(subjectId: 'bgm:2', seasonId: 's1', episodeId: 'local'));
    expect(find.text('这一集没有对应的讨论'), findsOneWidget);
    expect(workspace.discussions, [1, 2]);
  });

  testWidgets('分集评论随当前集加载，撤销动漫浏览后不再访问', (tester) async {
    final workspace = _Workspace()..autoBrowseAllowed = false;
    final service = AnimeService(workspace: workspace);
    addTearDown(service.dispose);
    Future<void> change(int id) => tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        home: Scaffold(
          body: AnimePlayerCommentsPanel(service: service, episode: _episode(id), completed: true),
        ),
      ),
    );
    await change(1);
    await tester.pumpAndSettle();
    expect(find.text('联网查看本集评论'), findsNothing);
    expect(workspace.discussions, [1]);
    expect(find.text('本集讨论 1'), findsOneWidget);
    await change(2);
    await tester.pumpAndSettle();
    expect(find.text('本集讨论 1'), findsNothing);
    expect(workspace.discussions, [1, 2]);
    expect(find.text('本集讨论 2'), findsOneWidget);
    workspace.browseAllowed = false;
    await change(3);
    await tester.pumpAndSettle();
    expect(workspace.discussions, [1, 2]);
    expect(find.text('联网设置已关闭动漫浏览'), findsOneWidget);
  });

  testWidgets('平行分支位于观看顺序之后也不标续集，番外单独分组', (tester) async {
    final workspace = await _pump(tester);
    workspace.graph = AnimeSeries(
      watchOrder: [_title(1), _title(2), _title(3)],
      prequels: [_title(1)],
      sideStories: [_title(4)],
      successors: const {
        1: {2, 3},
      },
      books: const [],
      truncated: false,
    );
    await _tap(tester, '关联');
    expect(find.text('观看顺序'), findsOneWidget);
    expect(find.text('前传与续集'), findsNothing);
    expect(find.text(_title(1).displayTitle), findsOneWidget);
    expect(find.text(_title(3).displayTitle), findsNothing);
    await _show(tester, '番外');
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
    final chip = find.text('加入追番');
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
    expect(find.descendant(of: find.byType(CampusModuleBar), matching: find.text('蓝色星轨第 2 部')), findsNothing);
    _layout(tester);
    final summary = find.text(_title(2).summary);
    expect(find.byTooltip('展开简介'), findsOneWidget);
    expect(tester.widget<Text>(summary).maxLines, 3);
    await tester.tap(summary);
    await tester.pumpAndSettle();
    expect(find.byTooltip('收起简介'), findsOneWidget);
    expect(tester.widget<Text>(summary).maxLines, isNull);
    await tester.drag(find.byType(CustomScrollView).last, const Offset(0, -260));
    await tester.pumpAndSettle();
    expect(find.descendant(of: find.byType(CampusModuleBar), matching: find.text('蓝色星轨第 2 部')), findsOneWidget);
    _layout(tester);
    final collapse = find.byTooltip('收起简介');
    await Scrollable.ensureVisible(tester.element(collapse), alignment: .5);
    await tester.pumpAndSettle();
    await tester.tap(collapse);
    await tester.pumpAndSettle();
    expect(find.byTooltip('展开简介'), findsOneWidget);
    expect(tester.widget<Text>(summary).maxLines, 3);
  });

  testWidgets('概览点标签进入搜索，点结果打开对应番剧', (tester) async {
    final workspace = await _pump(tester);
    await _tap(tester, '校园');
    expect(find.byType(AnimeSearchPage), findsOneWidget);
    expect(workspace.literalTag, '校园');
    expect(workspace.search, isNull);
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
      scrollable: find.descendant(of: find.byType(AnimeDetailTabs), matching: find.byType(Scrollable)).last,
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
    expect(
      find.descendant(
        of: find.byType(AnimePortrait),
        matching: find.byWidgetPredicate((widget) => widget is CampusIcon && widget.icon == CampusIcons.account),
      ),
      findsOneWidget,
    );
    await _tap(tester, '主角甲');
    expect(find.byType(AnimeCharacterSheet), findsOneWidget);
    expect(find.text('角色资料加载失败'), findsOneWidget);
    expect(errors.single, contains('action=character errorType=StateError'));
    workspace.failedProfile = false;
    await _tap(tester, '重试');
    expect(find.text('生日'), findsOneWidget);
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
    expect(find.text('观看顺序'), findsOneWidget);
    expect(find.text('当前'), findsOneWidget);
    expect(find.text('前传与续集'), findsNothing);
    expect(find.text('暂无关联作品'), findsNothing);
    for (final id in [1, 2, 3]) {
      final title = find.descendant(of: find.byType(AnimeDetailTabs), matching: find.text(_title(id).displayTitle));
      expect(title, findsOneWidget);
    }
    final ys = [1, 2, 3].map(
      (id) => tester
          .getCenter(
            find.descendant(of: find.byType(AnimeDetailTabs), matching: find.text(_title(id).displayTitle)).first,
          )
          .dy,
    );
    expect(ys, orderedEquals(ys.toList()..sort()));
    _layout(tester);
    await _tap(tester, _title(3).displayTitle);
    expect(workspace.subjects, [2, 3]);
  });

  testWidgets('观看顺序未展示时不误删前传，展示时保留未排入顺序的续集并跨分区去重', (tester) async {
    for (final showOrder in [false, true]) {
      final workspace = _Workspace()
        ..graph = AnimeSeries(
          watchOrder: [_title(1), if (showOrder) _title(2)],
          prequels: [_title(1)],
          sequels: [_title(3)],
          moviesOva: [_title(3), _title(4)],
          sideStories: [_title(4)],
          books: const [],
          truncated: true,
        );
      final service = AnimeService(workspace: workspace);
      addTearDown(service.dispose);
      await animePump(
        tester,
        AnimeDetailPage(key: UniqueKey(), service: service, subject: _title(2), initialTab: AnimeDetailTab.relations),
        height: 1500,
        scale: 1,
      );
      expect(find.text('观看顺序'), showOrder ? findsOneWidget : findsNothing);
      expect(find.text('前传与续集'), findsOneWidget);
      expect(find.text('系列较长，只显示一部分'), findsOneWidget);
      expect(find.text('前传'), showOrder ? findsNothing : findsOneWidget);
      expect(find.text('续集'), findsOneWidget);
      expect(find.text('番外与其他'), findsNothing);
      for (final id in [1, 3, 4]) {
        expect(find.text(_title(id).displayTitle), findsOneWidget);
      }
    }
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
    expect(find.text('打开漫画'), findsNothing);
    await _show(tester, '原作漫画');
    expect(find.text('原作漫画'), findsOneWidget);
    await tester.ensureVisible(find.text('复制书名').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('复制书名').first);
    await tester.pumpAndSettle();
    expect(copied, '合成漫画');
    expect(find.text('原作轻小说'), findsOneWidget);
    _layout(tester);
  });

  testWidgets('漫画入口开放时媒介不明仍只可复制书名', (tester) async {
    final workspace = _Workspace()
      ..graph = const AnimeSeries(
        watchOrder: [],
        truncated: false,
        books: [(bangumiId: 55, title: '媒介待确认', kind: AnimeBookKind.unknown, image: '', relation: '原作')],
      );
    final service = AnimeService(workspace: workspace, mangaAvailable: true);
    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) => AnimeDetailPage(service: service, subject: _title(2)),
        ),
      ],
    );
    addTearDown(service.dispose);
    addTearDown(router.dispose);
    await tester.pumpWidget(MaterialApp.router(theme: campusTheme(), routerConfig: router));
    await tester.pumpAndSettle();
    await _tap(tester, '关联');
    expect(find.text('媒介待确认'), findsOneWidget);
    expect(find.text('复制书名'), findsOneWidget);
    expect(find.text('打开漫画'), findsNothing);
  });

  for (final revoke in [false, true]) {
    testWidgets(revoke ? '关联页已显示时关闭漫画门禁，跳转前重查并提供复制提示' : '漫画可用时通过公开路由直达漫画，轻小说不误跳', (tester) async {
      var enabled = true;
      Object? target;
      final service = AnimeService(workspace: _Workspace(), mangaAvailable: true, mangaEnabled: () => enabled);
      final router = GoRouter(
        routes: [
          GoRoute(
            path: '/',
            builder: (_, _) => AnimeDetailPage(service: service, subject: _title(2)),
          ),
          GoRoute(
            path: '/toolbox/manga',
            builder: (_, state) {
              target = state.extra;
              return const Scaffold(body: Text('漫画已打开'));
            },
          ),
        ],
      );
      addTearDown(service.dispose);
      addTearDown(router.dispose);
      await tester.pumpWidget(MaterialApp.router(theme: campusTheme(), routerConfig: router));
      await tester.pumpAndSettle();
      await _tap(tester, '关联');
      await _show(tester, '打开漫画');
      expect(find.text('打开漫画'), findsOneWidget);
      await tester.ensureVisible(find.text('打开漫画'));
      await tester.pumpAndSettle();
      enabled = !revoke;
      await tester.tap(find.text('打开漫画'));
      await tester.pumpAndSettle();
      expect(find.text('漫画已打开'), revoke ? findsNothing : findsOneWidget);
      if (revoke) {
        expect(find.text('漫画入口暂不可用，请复制书名搜索'), findsOneWidget);
        expect(target, isNull);
      } else {
        expect(target, {'initialQuery': '合成漫画', 'bangumiBookId': 55});
      }
    });
  }

  testWidgets('Bangumi 关系图跨多部前传还原观看顺序，同人多岗位可单独筛选', (tester) async {
    final workspace = await _pump(tester);
    final client = AnimeBangumiClient(
      client: MockClient((request) async {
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
      }),
    );
    addTearDown(client.close);
    await tester.runAsync(() async {
      final staff = await client.fetchSubjectStaff(2);
      workspace.staff = [
        for (final entry in staff) (id: entry.id, name: entry.name, image: entry.image, positions: entry.positions),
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
            (
              bangumiId: book.id,
              title: book.title,
              image: book.image,
              relation: book.relation,
              kind: AnimeBookKind.unknown,
            ),
        ],
      );
    });
    await _tap(tester, '关联');
    expect(find.text('观看顺序'), findsOneWidget);
    expect(find.text('前传与续集'), findsNothing);
    for (final id in [4, 1, 3]) {
      expect(find.text(_title(id).displayTitle), findsOneWidget);
    }
    await _show(tester, '原作');
    expect(find.text('原作'), findsOneWidget);
    expect(find.text('合成原作'), findsOneWidget);
    expect(
      find.byWidgetPredicate((widget) => widget is ToolboxCoverSeal && widget.title == '合成原作'),
      findsOneWidget,
    );
    await _tap(tester, '制作人员');
    expect(find.text('制作甲'), findsNWidgets(2));
    expect(find.text('导演'), findsOneWidget);
    expect(find.text('脚本'), findsOneWidget);
    await _tap(tester, '全部岗位');
    await tester.tap(find.text('导演').last);
    await tester.pumpAndSettle();
    expect(find.text('制作甲'), findsOneWidget);
    expect(find.text('脚本'), findsNothing);
    _layout(tester);
  });

  testWidgets('详情选源入口未接入片源时展示明确提示', (tester) async {
    await _pump(tester);
    await _tap(tester, '搜源观看');
    expect(find.text('当前工作区未接入番源服务'), findsOneWidget);
  });
}
