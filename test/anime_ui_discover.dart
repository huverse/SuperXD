import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/anime_catalog.dart' show AnimeGatewayError;
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/toolbox/cinema/anime/anime_browse_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_continue_strip.dart';
import 'package:superxd/toolbox/cinema/anime/anime_detail_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_discover_view.dart';
import 'package:superxd/toolbox/cinema/anime/anime_extensions_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_poster_card.dart';
import 'package:superxd/toolbox/cinema/anime/anime_search_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_source_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_ui_kit.dart';
import 'package:superxd/toolbox/endpoint_route_sheet.dart';

import 'anime_ui_support.dart';
import 'anime_ui_timeline.dart' as timeline;
import 'form_layout_support.dart';
import 'text_fit_support.dart';

final _now = DateTime.utc(2026, 9, 30, 16);
AnimeSubject _entry(int id, String title, {double score = 0, int votes = 0}) =>
    AnimeSubject(subjectId: 'bgm:$id', title: title, bangumiId: id, updatedAt: _now, ratingScore: score, votes: votes);

final _stars = _entry(1, '星轨', score: 9.1, votes: 20);
final _lake = _entry(2, '湖畔', score: 7.5, votes: 40);
final _flower = AnimeSubject(
  subjectId: 'bgm:3',
  bangumiId: 3,
  title: '花开',
  coverUrl: 'https://poster.example.test/3.jpg',
  updatedAt: _now,
  ratingScore: 8.3,
  votes: 3,
);

class _Browse extends FakeAnimeWorkspace implements AnimeBrowsePort {
  @override
  bool autoBrowseAllowed = true;
  bool fail = false;
  bool discoverCancelled = false;
  bool recent = false;
  bool searchFail = false;
  bool failSave = false;
  bool completed = false;
  bool emptyPages = false;
  final pending = Completer<AnimeSubjectsPage>();
  final requests = <(String?, int, bool)>[];
  final searches = <AnimeBangumiSearchQuery>[];
  final searchRefreshes = <bool>[];
  final sources = <AnimeCatalogSource?>[];
  final manual = <bool>[];
  int calendars = 0;
  final follows = {
    _stars.subjectId: AnimeFollowStatus.watched,
    _lake.subjectId: AnimeFollowStatus.dropped,
    _flower.subjectId: AnimeFollowStatus.watching,
  };
  AnimePlayLaunchRequest? launch;

  @override
  Future<void> saveSettings(AnimeSettings settings) async {
    if (failSave) throw StateError('保存失败');
    await super.saveSettings(settings);
  }

  @override
  Future<List<AnimeSearchHistoryItem>> listSearchHistory() async => const [];

  @override
  Future<AnimeWorkspaceStats> stats() async => AnimeWorkspaceStats(followCount: follows.length, watchingCount: 1);

  @override
  Future<List<AnimeFollowRecord>> listFollows([AnimeFollowQuery query = const AnimeFollowQuery()]) async => [
    for (final item in follows.entries)
      if (query.status == null || query.status == item.value)
        AnimeFollowRecord(subjectId: item.key, status: item.value, updatedAt: _now),
  ];

  @override
  Future<AnimeFollowRecord?> loadFollow(String subjectId) async {
    final status = follows[subjectId];
    return status == null ? null : AnimeFollowRecord(subjectId: subjectId, status: status, updatedAt: _now);
  }

  @override
  Future<void> deleteFollow(String subjectId) async => follows.remove(subjectId);

  @override
  Future<List<AnimeWatchProgress>> listHistory({String keyword = '', int offset = 0, int limit = 50}) async => [
    if (recent)
      AnimeWatchProgress(
        subject: _flower,
        subjectId: _flower.subjectId,
        updatedAt: _now,
        episodeId: 'ep:12',
        episodeTitle: '山海相逢',
        episodeNumber: 12,
        sourceId: 'source',
        roadKey: 'road:3',
        completed: completed,
        positionMs: completed ? 0 : 30000,
        durationMs: completed ? 0 : 120000,
      ),
  ];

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
    requests.add((tag, offset, refresh));
    sources.add(source);
    manual.add(userInitiated);
    if (emptyPages && offset < 36) {
      return AnimeSubjectsPage(items: const [], hasMore: true, nextOffset: offset + 18, source: AnimeCatalogSource.api);
    }
    if (emptyPages) return AnimeSubjectsPage(items: [_lake], hasMore: false, nextOffset: 37);
    if (ranked) {
      return AnimeSubjectsPage(
        items: [for (var i = 1; i <= 4; i++) _entry(10 + i, '榜单第$i')],
        hasMore: false,
        nextOffset: 4,
      );
    }
    if (fail) throw const AnimeCatalogFailure(AnimeGatewayError.http, statusCode: 503);
    if (tag == '日常') {
      unawaited(cancel?.then<void>((_) => discoverCancelled = true));
      return pending.future;
    }
    if (tag == '校园') return const AnimeSubjectsPage(items: [], hasMore: false, nextOffset: 0);
    if (tag == '奇幻' && offset == 0) {
      return AnimeSubjectsPage(
        items: [_entry(5, '奇幻 番剧'), for (var i = 1; i < 39; i++) _entry(20 + i, '长列表第$i部')],
        hasMore: true,
        nextOffset: 40,
      );
    }
    if (tag != null) return AnimeSubjectsPage(items: [_entry(5, '$tag 番剧')], hasMore: false, nextOffset: 1);
    if (refresh) return AnimeSubjectsPage(items: [_entry(4, '更新推荐')], hasMore: false, nextOffset: 1);
    if (offset > 0) return AnimeSubjectsPage(items: [_stars, _flower], hasMore: false, nextOffset: 21);
    return AnimeSubjectsPage(items: [_stars, _lake], source: AnimeCatalogSource.next, hasMore: true, nextOffset: 18);
  }

  @override
  Future<AnimeSubjectsPage> searchSubjects(
    String query, {
    int offset = 0,
    bool refresh = false,
    AnimeBangumiSearchQuery? structured,
    Future<void>? cancel,
  }) async {
    searches.add(structured!);
    searchRefreshes.add(refresh);
    if (searchFail) throw const AnimeCatalogFailure(AnimeGatewayError.timeout);
    return AnimeSubjectsPage(
      items: [
        AnimeSubject(
          subjectId: 'bgm:7', bangumiId: 7, title: structured.sort == 'rank' ? '经典番剧' : '当季番剧',
          airDate: DateTime.utc(2025, 12, 31, 16), airWeekday: DateTime.thursday, updatedAt: _now,
        ),
      ],
      hasMore: false,
      nextOffset: 1,
    );
  }

  @override
  Future<AnimeCatalogCalendar<AnimeSubject>> calendar({
    int? year,
    int? quarter,
    bool refresh = false,
    bool userInitiated = true,
    Future<void>? cancel,
  }) async {
    calendars++;
    throw StateError('推荐不应调用时间表');
  }
}

class _WithSources extends _Browse implements AnimeSourcePort, AnimeExtensionsPort {}

Future<void> _withBrowse(
  WidgetTester tester,
  Future<void> Function(_Browse workspace, AnimeService service) body, {
  bool fail = false,
  bool denyBrowse = false,
  bool recent = false,
  bool completed = false,
  bool incognito = false,
  _Browse? store,
  VoidCallback? onShowHistory,
  double width = 360,
  double scale = 1.3,
}) async {
  final workspace = (store ?? _Browse())
    ..autoBrowseAllowed = !denyBrowse
    ..fail = fail
    ..recent = recent
    ..completed = completed;
  await workspace.saveSettings(AnimeSettings(incognito: incognito));
  final service = AnimeService(
    workspace: workspace,
    onOpenPlayer: (request) async {
      workspace.launch = request;
    },
  );
  try {
    expect(await service.load(), isTrue);
    await animePump(
      tester,
      AnimeDiscoverView(service: service, now: _now, onShowWatching: () {}, onShowHistory: onShowHistory),
      width: width,
      scale: scale,
    );
    await body(workspace, service);
    expect(tester.takeException(), isNull);
    expect(scanTexts(tester).where((issue) => issue.kind.contains('clip')), isEmpty);
  } finally {
    await tester.pumpWidget(const SizedBox.shrink());
    await service.close();
  }
}

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

// 汇总测试沿用原入口，按文件单跑时只注册本文件的推荐用例。
void discoverTests() {
  group('时间表', timeline.main);
  main();
}

void main() {
  testWidgets('未接入番剧库时不主动联网取海报', (tester) async {
    final service = AnimeService(workspace: FakeAnimeWorkspace());
    try {
      expect(await service.load(), isTrue);
      await animePump(
        tester,
        Scaffold(
          body: AnimeDiscoverView(service: service, onShowWatching: () {}),
        ),
      );
      expect(find.text('暂无推荐'), findsOneWidget);
      expect(find.text('当前版本尚未接入番剧库'), findsOneWidget);
      expect(find.byType(AnimePosterImage), findsNothing);
      expect(find.byTooltip('海报版式'), findsNothing);
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await service.close();
    }
  });

  testWidgets('推荐 360dp 放大 1.3 倍，海报按 3、5、6 列排布且比例为二比三', (tester) async {
    await _withBrowse(tester, (workspace, service) async {
      expect(find.text('继续观看'), findsNothing);
      expect(find.text('热门趋势'), findsOneWidget);
      expect(find.text('9.1'), findsOneWidget);
      expect(tester.widget<AnimeEdgeStrip>(find.byType(AnimeEdgeStrip)).itemCount, kAnimeSuggestedTags.length + 2);
      expect(
        tester.widgetList<CampusGlassChip>(find.byType(CampusGlassChip)).every((item) => item.leading == null),
        isTrue,
      );
      for (final (width, columns) in [(360.0, 3), (768.0, 5), (1024.0, 6)]) {
        tester.view.physicalSize = Size(width, 800);
        await tester.pumpAndSettle();
        final grid = tester.widget<SliverGrid>(find.byType(SliverGrid));
        expect((grid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount).crossAxisCount, columns);
        final cover = tester.getSize(find.byType(AnimePosterImage).first);
        expect(cover.aspectRatio, closeTo(2 / 3, 0.001));
        expect(scanTexts(tester).where((issue) => issue.kind.contains('clip')), isEmpty);
      }
    });
  });

  testWidgets('392dp 翻页中途相邻筛选条各自裁剪，未访问栏有骨架且不发请求', (tester) async {
    await _withBrowse(tester, width: 392, scale: 1, (workspace, service) async {
      final pages = find.byType(PageView);
      final controller = tester.widget<PageView>(pages).controller!;
      final drag = await tester.startGesture(tester.getCenter(pages));
      await drag.moveBy(const Offset(-28, 0));
      await tester.pump();
      await drag.moveBy(Offset(controller.offset - 190, 0));
      await tester.pump();
      // 快速滑切经过的时间可能短于通用骨架的 150ms 延迟。
      expect(find.byType(CampusSkeletonBox), findsWidgets);
      await tester.pump(const Duration(milliseconds: 160));
      expect(controller.page, closeTo(.485, .01));
      expect(workspace.searches, isEmpty);
      expect(find.byType(CampusSkeletonBox), findsWidgets);
      expect(find.bySemanticsLabel('正在加载本季新番'), findsOneWidget);
      final strips = find.byType(AnimeEdgeStrip);
      expect(strips, findsNWidgets(2));
      final left = tester.getRect(strips.first);
      final right = tester.getRect(strips.last);
      expect(left.right, closeTo(right.left, .01));
      expect(left.width, 392);
      for (final strip in [strips.first, strips.last]) {
        final clip = find.descendant(of: strip, matching: find.byType(ClipRect)).first;
        expect(tester.getRect(clip), tester.getRect(strip));
        expect(tester.widget<ClipRect>(clip).clipBehavior, Clip.hardEdge);
        final list = find.descendant(of: strip, matching: find.byType(ListView));
        expect(tester.widget<ListView>(list).clipBehavior, Clip.none);
      }
      await drag.moveBy(const Offset(-96, 0));
      await drag.up();
      await tester.pumpAndSettle();
      expect(workspace.searches, hasLength(1));
      expect(find.text('当季番剧'), findsOneWidget);
    });
  });

  testWidgets('推荐无匹配标签时用小按钮恢复全部', (tester) async {
    await _withBrowse(tester, (workspace, service) async {
      await _tap(tester, find.text('校园'));
      final empty = tester.widget<CampusActivityEmpty>(find.byType(CampusActivityEmpty));
      expect(empty.action, isA<TextButton>());
      await _tap(tester, find.text('看全部'));
      expect(find.text('星轨'), findsOneWidget);
    });
  });

  testWidgets('推荐海报可打开详情并保留标签与分页位置', (tester) async {
    await _withBrowse(tester, (workspace, service) async {
      await _tap(tester, find.byKey(ValueKey(_flower.subjectId)));
      final detail = find.byType(AnimeDetailPage);
      expect(tester.widget<AnimeDetailPage>(detail).subject, _flower);
      Navigator.pop(tester.element(detail));
      await tester.pumpAndSettle();
      expect(find.text('花开'), findsOneWidget);
      expect(workspace.requests, hasLength(2));
    });
  });

  testWidgets('推荐在 320dp 两倍字号仍可阅读', (tester) async {
    await loadCampusFonts(tester);
    await _withBrowse(tester, recent: true, width: 320, scale: 2, (workspace, service) async {
      expect(find.text('继续观看'), findsOneWidget);
      await tester.ensureVisible(find.text('星轨'));
      await tester.pumpAndSettle();
    });
  });

  testWidgets('推荐保留本地续播集号、线路与进度', (tester) async {
    var visits = 0;
    await _withBrowse(tester, recent: true, onShowHistory: () => visits++, (workspace, service) async {
      expect(find.text('继续观看'), findsOneWidget);
      expect(tester.widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator)).value, .25);
      final card = find.byKey(ValueKey(('continue', _flower.subjectId)));
      final cover = find.descendant(of: card, matching: find.byType(AnimePosterImage));
      expect(tester.widget<AnimePosterImage>(cover).url, _flower.coverUrl);
      expect(tester.getSize(cover), const Size(40, 60));
      await _tap(tester, find.descendant(of: find.byType(AnimeContinueStrip), matching: find.text('全部')));
      expect(visits, 1);
      await _tap(tester, card);
      expect(workspace.launch?.episodeId, 'ep:12');
      expect(workspace.launch?.resumeMs, 30000);
      expect(workspace.launch?.roadKey, 'road:3');
      expect(workspace.launch?.sourceId, 'source');
      await tester.longPress(card);
      await tester.pumpAndSettle();
      await _tap(tester, find.text('移出继续观看'));
      expect(find.byType(AnimeContinueStrip), findsNothing);
      expect(service.history.single.episodeId, 'ep:12');
      expect(service.history.single.positionMs, 30000);
    });
  });

  testWidgets('已完播即使没有总时长也不再进入继续观看', (tester) async {
    await _withBrowse(tester, recent: true, completed: true, (workspace, service) async {
      expect(service.history.single.playbackCompleted, isTrue);
      expect(find.byType(AnimeContinueStrip), findsNothing);
      expect(find.byType(LinearProgressIndicator), findsNothing);
    });
  });

  testWidgets('前台进入各栏直接加载，无痕仍隐藏历史', (tester) async {
    await _withBrowse(tester, recent: true, incognito: true, (workspace, service) async {
      expect(find.byType(AnimeContinueStrip), findsNothing);
      expect(find.byTooltip('关闭无痕模式'), findsOneWidget);
      expect(find.text('加载'), findsNothing);
      expect(find.text('星轨'), findsOneWidget);
      await _tap(tester, find.text('本季新番'));
      expect(workspace.searches, hasLength(1));
      expect(find.text('当季番剧'), findsOneWidget);
      expect(find.text('周四'), findsOneWidget);
      expect(find.text('2026'), findsNothing);
      await _tap(tester, find.text('历年经典'));
      expect(workspace.searches, hasLength(2));
      expect(find.text('2026'), findsOneWidget);
      expect(find.text('周四'), findsNothing);
    });
  });

  testWidgets('明确关闭动漫浏览后不请求推荐和跨栏检索', (tester) async {
    await _withBrowse(tester, denyBrowse: true, (workspace, service) async {
      expect(workspace.requests, isEmpty);
      await _tap(tester, find.text('本季新番'));
      expect(workspace.searches, isEmpty);
      expect(find.text('联网设置已关闭动漫浏览'), findsOneWidget);
    });
  });

  testWidgets('首屏不足时推荐预取沿用上游偏移与来源，合并重复结果', (tester) async {
    await _withBrowse(tester, (workspace, service) async {
      expect(workspace.requests, [(null, 0, false), (null, 18, false)]);
      expect(workspace.sources, [null, AnimeCatalogSource.next]);
      expect(workspace.manual, [false, false]);
      expect(find.text('星轨'), findsOneWidget);
      expect(find.text('花开'), findsOneWidget);
    });
  });

  testWidgets('连续整页被过滤时首屏只自动补一页，再上拖按原始偏移续取', (tester) async {
    await _withBrowse(tester, store: _Browse()..emptyPages = true, (workspace, service) async {
      expect(workspace.requests, [(null, 0, false), (null, 18, false)]);
      expect(find.text('加载更多'), findsNothing);
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -160));
      await tester.pumpAndSettle();
      expect(workspace.requests, [(null, 0, false), (null, 18, false), (null, 36, false)]);
      expect(workspace.sources, [null, AnimeCatalogSource.api, AnimeCatalogSource.api]);
      expect(find.text('湖畔'), findsOneWidget);
    });
  });

  testWidgets('滚至剩余 1.5 屏才预取下一页，回来仍保留当前分栏的滚动位置', (tester) async {
    await _withBrowse(tester, (workspace, service) async {
      await _tap(tester, find.text('奇幻'));
      final scroll = tester.widget<CustomScrollView>(find.byType(CustomScrollView)).controller!;
      final threshold = scroll.position.maxScrollExtent - 1.5 * scroll.position.viewportDimension;
      expect(threshold, greaterThan(10));
      scroll.jumpTo(threshold - 2);
      await tester.pumpAndSettle();
      expect(workspace.requests.last, ('奇幻', 0, false));
      scroll.jumpTo(threshold + 2);
      scroll.jumpTo(threshold + 8);
      await tester.pumpAndSettle();
      expect(workspace.requests.where((request) => request.$1 == '奇幻'), [('奇幻', 0, false), ('奇幻', 40, false)]);
      final position = scroll.offset;
      await _tap(tester, find.text('排行榜'));
      await _tap(tester, find.text('热门趋势'));
      expect(scroll.offset, closeTo(position, .01));
      final view = tester.getRect(find.byType(CustomScrollView));
      final grid = tester.widget<AnimePosterGrid>(find.byType(AnimePosterGrid));
      final item = grid.subjects
          .map((s) => find.byKey(ValueKey(s.subjectId)))
          .firstWhere((row) => row.evaluate().isNotEmpty && tester.getRect(row).overlaps(view));
      await _tap(tester, find.byTooltip('海报版式'));
      await _tap(tester, find.text('宽松'));
      expect(tester.getRect(item).overlaps(view), isTrue);
      expect(workspace.requests.where((request) => request.$1 == '奇幻'), hasLength(2));
    });
  });

  testWidgets('T7 结构化首播日期检索刷新失败后保留旧番剧和标签', (tester) async {
    await _withBrowse(tester, (workspace, service) async {
      await _tap(tester, find.text('本季新番'));
      await _tap(tester, find.text('奇幻'));
      workspace.searchFail = true;
      await tester.drag(find.byKey(const ValueKey('bgm:7')), const Offset(0, 450));
      await tester.pumpAndSettle();
      expect(find.text('当季番剧'), findsOneWidget);
      expect(find.byType(AnimeStaleBar), findsOneWidget);
      workspace.searchFail = false;
      await _tap(tester, find.text('重试'));
      expect(workspace.searches, hasLength(4));
      expect(workspace.searchRefreshes, [false, false, true, true]);
      expect(workspace.searches.last.tags, ['奇幻']);
      expect(workspace.searches.last.airDate, ['>=2026-10-01', '<2027-01-01']);
      expect(find.byType(AnimeStaleBar), findsNothing);
    });
  });

  testWidgets('互换标签后忽略旧响应，再点当前标签恢复热门', (tester) async {
    await _withBrowse(tester, recent: true, (workspace, service) async {
      await tester.tap(find.text('日常'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 180));
      expect(find.byType(CampusSkeletonBox), findsWidgets);
      expect(find.byType(AnimeContinueStrip), findsOneWidget);
      await tester.ensureVisible(find.text('奇幻'));
      await tester.pump();
      await tester.tap(find.text('奇幻'));
      await tester.pumpAndSettle();
      expect(workspace.discoverCancelled, isTrue);
      workspace.pending.complete(AnimeSubjectsPage(items: [_stars], hasMore: false, nextOffset: 1));
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      expect(find.text('奇幻 番剧'), findsOneWidget);
      expect(find.text('星轨'), findsNothing);
      await _tap(tester, find.text('奇幻'));
      expect(find.text('星轨'), findsOneWidget);
    });
  });

  testWidgets('推荐分页失败后原位重试，保留已有海报', (tester) async {
    await _withBrowse(tester, (workspace, service) async {
      await _tap(tester, find.text('奇幻'));
      workspace.fail = true;
      final scroll = tester.widget<CustomScrollView>(find.byType(CustomScrollView)).controller!;
      scroll.jumpTo(scroll.position.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(find.text('长列表第38部'), findsOneWidget);
      expect(find.byType(AnimeStaleBar), findsNothing);
      scroll.jumpTo(scroll.position.maxScrollExtent - 2);
      await tester.pumpAndSettle();
      expect(workspace.requests.where((r) => r.$2 == 40), hasLength(1));
      workspace.fail = false;
      await _tap(tester, find.text('加载失败，点按重试'));
      expect(workspace.requests.last, ('奇幻', 40, true));
      expect(workspace.requests.where((r) => r.$1 == '奇幻' && r.$2 == 0), hasLength(1));
      expect(find.text('加载失败，点按重试'), findsNothing);
    });
  });

  testWidgets('推荐的搜索按钮和标签尾部「更多标签」均打开搜索页', (tester) async {
    await _withBrowse(tester, (workspace, service) async {
      await _tap(tester, find.byTooltip('搜索番剧'));
      expect(find.byType(AnimeSearchPage), findsOneWidget);
      Navigator.pop(tester.element(find.byType(AnimeSearchPage)));
      await tester.pumpAndSettle();
      await tester.fling(find.text('日常'), const Offset(-1000, 0), 6000);
      await tester.pumpAndSettle();
      await _tap(tester, find.text('更多标签'));
      expect(find.byType(AnimeSearchPage), findsOneWidget);
    });
  });

  testWidgets('隐藏栏目不自动加载，离开动漫模式取消在途请求，重新激活后加载', (tester) async {
    final workspace = _Browse();
    final service = AnimeService(workspace: workspace);
    addTearDown(service.dispose);
    final active = ValueNotifier(false);
    addTearDown(active.dispose);
    await animePump(
      tester,
      Scaffold(
        body: ValueListenableBuilder(
          valueListenable: active,
          builder: (_, value, _) => AnimeDiscoverView(service: service, active: value, onShowWatching: () {}),
        ),
      ),
    );
    expect(workspace.requests, isEmpty);
    active.value = true;
    await tester.pumpAndSettle();
    expect(workspace.requests, hasLength(2));
    await tester.tap(find.text('日常'));
    await tester.pump();
    active.value = false;
    await tester.pumpAndSettle();
    expect(workspace.discoverCancelled, isTrue);
    active.value = true;
    await tester.pump();
    workspace.pending.complete(AnimeSubjectsPage(items: [_stars], hasMore: false, nextOffset: 1));
    await tester.pumpAndSettle();
    expect(workspace.requests, hasLength(4));
    expect(find.text('星轨'), findsOneWidget);
  });

  testWidgets('推荐各栏独立保留标签，排行榜显示名次，历年经典按首播满十年检索', (tester) async {
    await _withBrowse(tester, (workspace, service) async {
      await _tap(tester, find.text('原创'));
      expect(tester.getCenter(find.text('原创')).dx, closeTo(180, 1));
      await _tap(tester, find.text('排行榜'));
      expect(workspace.searches, isEmpty);
      expect(find.text('榜单第1'), findsOneWidget);
      for (var i = 1; i <= 4; i++) {
        expect(find.text('#$i'), findsOneWidget);
      }
      expect(tester.widget<CampusGlassChip>(find.widgetWithText(CampusGlassChip, '全部')).selected, isTrue);
      await tester.drag(find.byKey(const ValueKey('bgm:11')), const Offset(-300, 0));
      await tester.pumpAndSettle();
      expect(find.text('首播满 10 年，按番剧库排名'), findsOneWidget);
      expect(workspace.searches.single.sort, 'rank');
      expect(workspace.searches.single.rank, ['>=1']);
      expect(workspace.searches.single.airDate.last, '<=2016-10-01');
      await _tap(tester, find.text('热门趋势'));
      expect(find.text('原创 番剧'), findsOneWidget);
      expect(tester.widget<CampusGlassChip>(find.widgetWithText(CampusGlassChip, '原创')).selected, isTrue);
    });
  });

  testWidgets('T6 热门失效可分流至本季，按校园时区自然季度检索且不请求时间表', (tester) async {
    await _withBrowse(tester, fail: true, recent: true, (workspace, service) async {
      expect(find.byType(AnimeErrorCard), findsOneWidget);
      expect(find.byType(AnimeContinueStrip), findsOneWidget);
      expect(find.text('排行榜'), findsOneWidget);
      expect(find.text('官方 next'), findsOneWidget);
      final pill = tester.widget<EndpointHealthPill>(find.byType(EndpointHealthPill));
      expect(pill.onTap, isNull);
      expect(pill.snapshot.probedAt, isNull);
      expect(find.text('未测速'), findsOneWidget);
      await _tap(tester, find.text('线路与测速'));
      expect(tester.widget<EndpointRouteSheet>(find.byType(EndpointRouteSheet)).subtitle, 'Bangumi');
      expect(workspace.requests, hasLength(1));
      service.dismissPages();
      await tester.pumpAndSettle();
      expect(find.byType(EndpointRouteSheet), findsNothing);
      await _tap(tester, find.text('本季新番'));
      expect(find.byType(AnimeContinueStrip), findsNothing);
      expect(find.text('2026 年 10 月新番'), findsOneWidget);
      expect(find.text('当季番剧'), findsOneWidget);
      expect(workspace.searches.single.sort, 'heat');
      expect(workspace.searches.single.airDate, ['>=2026-10-01', '<2027-01-01']);
      await _tap(tester, find.text('奇幻'));
      expect(workspace.searches.last.tags, ['奇幻']);
      expect(workspace.calendars, 0);
      expect(workspace.requests, hasLength(1));
    });
  });

  testWidgets('T7 刷新失败时保留旧推荐，横条重试仍绕过缓存', (tester) async {
    await _withBrowse(tester, (workspace, service) async {
      workspace.fail = true;
      await tester.drag(find.byKey(ValueKey(_stars.subjectId)), const Offset(0, 450));
      await tester.pumpAndSettle();
      expect(workspace.requests.last, (null, 0, true));
      expect(find.text('星轨'), findsOneWidget);
      expect(find.byType(AnimeStaleBar), findsOneWidget);
      await _tap(tester, find.text('切线'));
      expect(find.byType(EndpointRouteSheet), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      workspace.fail = false;
      await _tap(tester, find.text('重试'));
      expect(workspace.requests.sublist(2), [(null, 0, true), (null, 0, true)]);
      expect(find.byType(AnimeStaleBar), findsNothing);
      expect(find.text('更新推荐'), findsOneWidget);
      expect(find.text('星轨'), findsNothing);
    });
  });

  testWidgets('推荐密度保存失败不改版式或滚动位置', (tester) async {
    await _withBrowse(tester, (workspace, service) async {
      await _tap(tester, find.text('奇幻'));
      final scroll = tester.widget<CustomScrollView>(find.byType(CustomScrollView)).controller!;
      scroll.jumpTo(700);
      await tester.pumpAndSettle();
      workspace.failSave = true;
      await _tap(tester, find.byTooltip('海报版式'));
      await _tap(tester, find.text('宽松'));
      expect(find.text('保存海报版式失败'), findsOneWidget);
      expect(scroll.offset, closeTo(700, .01));
      expect(service.discoverDensity, AnimePosterDensity.grid);
    });
  });

  testWidgets('三种版式共享长按菜单，切栏保持纯封面及缺图片名', (tester) async {
    await _withBrowse(tester, store: _WithSources(), (workspace, service) async {
      for (final item in kAnimeDensityItems) {
        if (item.value != service.discoverDensity) {
          await _tap(tester, find.byTooltip('海报版式'));
          await _tap(tester, find.text(item.label));
        }
        expect(tester.widget<AnimePosterGrid>(find.byType(AnimePosterGrid)).density, item.value);
        final tile = find.byKey(ValueKey(_stars.subjectId));
        final poster = find.descendant(of: tile, matching: find.byType(AnimePosterImage));
        expect(tester.widget<AnimePosterImage>(poster).fullTitle, item.value == AnimePosterDensity.cover);
        expect(find.descendant(of: tile, matching: find.text('星轨')), findsOneWidget);
        await tester.longPress(tile);
        await tester.pumpAndSettle();
        for (final label in ['加入想看', '搜源观看', '复制番名']) {
          expect(find.text(label), findsOneWidget, reason: item.label);
        }
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
      }
      await _tap(tester, find.text('排行榜'));
      expect(tester.widget<AnimePosterGrid>(find.byType(AnimePosterGrid)).density, AnimePosterDensity.cover);
      await tester.longPress(find.byKey(const ValueKey('bgm:11')));
      await tester.pumpAndSettle();
      expect(find.descendant(of: find.byType(CampusSheetPanel), matching: find.text('榜单第1')), findsOneWidget);
      expect(find.text('加入想看'), findsOneWidget);
      expect(find.text('番剧详情'), findsNothing);
    });
  });

  testWidgets('未接入番源时长按不展示无效操作，也不会覆盖已有追番状态', (tester) async {
    await _withBrowse(tester, (workspace, service) async {
      await tester.longPress(find.byKey(ValueKey(_stars.subjectId)));
      await tester.pumpAndSettle();
      expect(find.text('搜源观看'), findsNothing);
      await _tap(tester, find.text('加入想看'));
      expect(find.text('已在「${AnimeFollowStatus.watched.label}」中'), findsOneWidget);
      expect(workspace.follows[_stars.subjectId], AnimeFollowStatus.watched);
    });
  });
}
