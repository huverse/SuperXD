import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/anime_catalog.dart' show AnimeGatewayError;
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_progress_ring.dart';
import 'package:superxd/toolbox/cinema/anime/anime_browse_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_detail_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_discover_view.dart';
import 'package:superxd/toolbox/cinema/anime/anime_image_search_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_poster_card.dart';
import 'package:superxd/toolbox/cinema/anime/anime_search_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_timeline_view.dart';

import 'anime_ui_support.dart';
import 'text_fit_support.dart';

final _monday = DateTime.utc(2026, 5, 3, 17);
AnimeSubject _entry(int id, String title, {double score = 0, int votes = 0}) => AnimeSubject(
  subjectId: 'bgm:$id',
  title: title,
  bangumiId: id,
  updatedAt: _monday,
  ratingScore: score,
  votes: votes,
);

final _stars = _entry(1, '星轨', score: 9.1, votes: 20);
final _lake = _entry(2, '湖畔', score: 7.5, votes: 40);
final _flower = _entry(3, '花开', score: 8.3, votes: 3);

class _Local extends FakeAnimeWorkspace {
  final subject = AnimeSubject(
    subjectId: 'local:1',
    updatedAt: _monday,
    title: '衣橱历险记',
    airDate: DateTime.utc(2026, 3, 31, 17),
    airWeekday: DateTime.monday,
    tags: const ['日常'],
    coverUrl: 'https://images.example.invalid/a.jpg',
  );

  @override
  Future<AnimeWorkspaceStats> stats() async => const AnimeWorkspaceStats(followCount: 1, watchingCount: 1);

  @override
  Future<AnimeFollowRecord?> loadFollow(String subjectId) async => AnimeFollowRecord(
    subjectId: subjectId,
    status: AnimeFollowStatus.watching,
    subject: subject,
    updatedAt: _monday,
  );

  @override
  Future<List<AnimeFollowRecord>> listFollows([AnimeFollowQuery query = const AnimeFollowQuery()]) async =>
      [(await loadFollow(subject.subjectId))!];
}

class _ManyWatching extends _Local {
  @override
  Future<AnimeWorkspaceStats> stats() async => const AnimeWorkspaceStats(followCount: 9, watchingCount: 9);

  @override
  Future<List<AnimeFollowRecord>> listWatchingForTimeline() async => [
    for (var i = 0; i < 8; i++)
      AnimeFollowRecord(subjectId: 'local:${i + 2}', status: AnimeFollowStatus.watching, updatedAt: _monday),
    (await loadFollow(subject.subjectId))!,
  ];

  @override
  Future<List<AnimeFollowRecord>> listFollows([AnimeFollowQuery query = const AnimeFollowQuery()]) async =>
      (await listWatchingForTimeline()).take(query.limit).toList();
}

class _Browse extends FakeAnimeWorkspace implements AnimeBrowsePort {
  @override
  bool autoBrowseAllowed = true;
  bool fail = false;
  bool discoverCancelled = false;
  bool calendarCancelled = false;
  bool holdSeason = false;
  bool partial = false;
  bool? manualCalendar;
  bool? refreshCalendar;
  AnimeCatalogFailure? failure;
  final heldSeason = Completer<AnimeCatalogCalendar<AnimeSubject>>();
  bool recent = false;
  bool completed = false;
  final pending = Completer<AnimeSubjectsPage>();
  final requests = <(String?, int, bool)>[];
  final calendars = <(int?, int?)>[];
  final follows = {
    _stars.subjectId: AnimeFollowStatus.watched,
    _lake.subjectId: AnimeFollowStatus.dropped,
    _flower.subjectId: AnimeFollowStatus.watching,
  };
  AnimePlayLaunchRequest? launch;

  @override
  Future<List<AnimeSearchHistoryItem>> listSearchHistory() async => const [];

  @override
  Future<AnimeWorkspaceStats> stats() async => AnimeWorkspaceStats(followCount: follows.length, watchingCount: 1);

  @override
  Future<List<AnimeFollowRecord>> listFollows([AnimeFollowQuery query = const AnimeFollowQuery()]) async => [
    for (final item in follows.entries)
      if (query.status == null || query.status == item.value)
        AnimeFollowRecord(subjectId: item.key, status: item.value, updatedAt: _monday),
  ];

  @override
  Future<AnimeFollowRecord?> loadFollow(String subjectId) async {
    final status = follows[subjectId];
    return status == null ? null : AnimeFollowRecord(subjectId: subjectId, status: status, updatedAt: _monday);
  }

  @override
  Future<void> deleteFollow(String subjectId) async => follows.remove(subjectId);

  @override
  Future<List<AnimeWatchProgress>> listHistory({String keyword = '', int offset = 0, int limit = 50}) async => [
    if (recent)
      AnimeWatchProgress(
        subject: _flower,
        subjectId: _flower.subjectId,
        updatedAt: _monday,
        episodeId: 'ep:12',
        episodeTitle: '山海相逢',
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
    if (ranked) return AnimeSubjectsPage(items: [_entry(6, '榜单第一')], hasMore: false, nextOffset: 1);
    if (fail) throw StateError('合成故障');
    if (tag == '日常') {
      unawaited(cancel?.then<void>((_) => discoverCancelled = true));
      return pending.future;
    }
    if (tag != null) return AnimeSubjectsPage(items: [_entry(5, '$tag 番剧')], hasMore: false, nextOffset: 1);
    if (refresh) return AnimeSubjectsPage(items: [_entry(4, '更新推荐')], hasMore: false, nextOffset: 1);
    if (offset > 0) return AnimeSubjectsPage(items: [_stars, _flower], hasMore: false, nextOffset: 21);
    return AnimeSubjectsPage(items: [_stars, _lake], hasMore: true, nextOffset: 18);
  }

  @override
  Future<AnimeCatalogCalendar<AnimeSubject>> calendar({
    int? year,
    int? quarter,
    bool refresh = false,
    bool userInitiated = true,
    Future<void>? cancel,
  }) async {
    calendars.add((year, quarter));
    manualCalendar = userInitiated;
    refreshCalendar = refresh;
    if (failure case final error?) throw error;
    if (year != null && holdSeason) {
      unawaited(cancel?.then<void>((_) => calendarCancelled = true));
      return heldSeason.future;
    }
    if (fail) throw StateError('合成故障');
    if (year != null) {
      return AnimeCatalogCalendar(
        {1: [_entry(6, '季度番剧')]},
        source: AnimeCatalogSource.api,
        partial: partial,
        failure: partial ? const AnimeCatalogFailure(AnimeGatewayError.timeout) : null,
      );
    }
    return AnimeCatalogCalendar({1: [_flower, _stars, _lake], 7: [_entry(7, '周末番剧')]}, source: AnimeCatalogSource.next);
  }
}

Future<void> _withBrowse(
  WidgetTester tester,
  Future<void> Function(_Browse workspace, AnimeService service) body, {
  bool timeline = false,
  bool manual = false,
  bool recent = false,
  bool completed = false,
  bool incognito = false,
  double width = 360,
  double scale = 1.3,
}) async {
  final workspace = _Browse()
    ..autoBrowseAllowed = !manual
    ..recent = recent
    ..completed = completed;
  await workspace.saveSettings(AnimeSettings(incognito: incognito));
  final service = AnimeService(workspace: workspace, onOpenPlayer: (request) async { workspace.launch = request; });
  try {
    expect(await service.load(), isTrue);
    await animePump(
      tester,
      Scaffold(
        body: timeline
            ? AnimeTimelineView(service: service, now: _monday, onShowWatching: () {})
            : AnimeDiscoverView(service: service, onShowWatching: () {}),
      ),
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

void main() => discoverTests();

void discoverTests() {
  testWidgets('本机推荐按已有标签过滤，不主动联网取海报', (tester) async {
    final service = AnimeService(workspace: _Local());
    try {
      expect(await service.load(), isTrue);
      await animePump(tester, Scaffold(body: AnimeDiscoverView(service: service, onShowWatching: () {})));
      expect(find.text('查看在看'), findsOneWidget);
      expect(tester.widget<AnimePosterImage>(find.byType(AnimePosterImage)).url, isEmpty);
      await _tap(tester, find.text('原创'));
      expect(find.text('暂无推荐'), findsOneWidget);
      await _tap(tester, find.text('日常'));
      expect(find.text('衣橱历险记'), findsOneWidget);
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await service.close();
    }
  });

  testWidgets('推荐 360dp 放大 1.3 倍，海报按 3、5、6 列排布且比例为二比三', (tester) async {
    await _withBrowse(tester, (workspace, service) async {
      expect(find.text('继续观看'), findsNothing);
      expect(find.text('热门新番'), findsOneWidget);
      expect(find.text('9.1'), findsOneWidget);
      expect(find.byType(CampusGlassChip), findsNWidgets(16));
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

  testWidgets('推荐可按需切到排行榜并返回热门新番', (tester) async {
    await _withBrowse(tester, (workspace, service) async {
      await _tap(tester, find.byTooltip('查看排行榜'));
      expect(find.text('榜单第一'), findsOneWidget);
      expect(find.text('星轨'), findsNothing);
      await _tap(tester, find.byTooltip('查看热门新番'));
      expect(find.text('星轨'), findsOneWidget);
      expect(find.text('榜单第一'), findsNothing);
    });
  });

  testWidgets('推荐海报可打开详情并保留标签与分页位置', (tester) async {
    await _withBrowse(tester, (workspace, service) async {
      await _tap(tester, find.text('加载更多'));
      await _tap(tester, find.byKey(ValueKey(_flower.subjectId)));
      final detail = find.byType(AnimeDetailPage);
      expect(tester.widget<AnimeDetailPage>(detail).subject, _flower);
      Navigator.pop(tester.element(detail));
      await tester.pumpAndSettle();
      expect(find.text('花开'), findsOneWidget);
      expect(workspace.requests, hasLength(2));
    });
  });

  testWidgets('推荐和时间表在 320dp 两倍字号仍可阅读', (tester) async {
    await _withBrowse(tester, recent: true, width: 320, scale: 2, (workspace, service) async {
      expect(find.text('继续观看'), findsOneWidget);
      await tester.ensureVisible(find.text('星轨'));
      await tester.pumpAndSettle();
    });
    await _withBrowse(tester, timeline: true, width: 320, scale: 2, (workspace, service) async {
      await _tap(tester, find.byKey(const ValueKey('anime-day-7')));
      await tester.ensureVisible(find.text('周末番剧'));
      await tester.pumpAndSettle();
    });
  });

  testWidgets('推荐保留本地续播集号、线路与进度', (tester) async {
    await _withBrowse(tester, recent: true, (workspace, service) async {
      expect(find.text('继续观看'), findsOneWidget);
      expect(tester.widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator)).value, .25);
      await _tap(tester, find.byKey(ValueKey(_flower.subjectId)));
      expect(workspace.launch?.episodeId, 'ep:12');
      expect(workspace.launch?.resumeMs, 30000);
      expect(workspace.launch?.roadKey, 'road:3');
      expect(workspace.launch?.sourceId, 'source');
    });
  });

  testWidgets('本机已看分集无时长时显示满格，读屏提示重播并从头播放', (tester) async {
    await _withBrowse(tester, recent: true, completed: true, (workspace, service) async {
      expect(tester.widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator)).value, 1.0);
      expect(find.bySemanticsLabel('重新播放，花开，山海相逢'), findsOneWidget);
      expect(find.bySemanticsLabel(RegExp('已看 0%')), findsNothing);
      await _tap(tester, find.byKey(ValueKey(_flower.subjectId)));
      expect(workspace.launch?.episodeId, 'ep:12');
      expect(workspace.launch?.resumeMs, 0);
    });
  });

  testWidgets('仅本机不自动请求，无痕隐藏历史，点按仍能浏览', (tester) async {
    await _withBrowse(tester, manual: true, recent: true, incognito: true, (workspace, service) async {
      expect(workspace.requests, isEmpty);
      expect(find.text('山海相逢'), findsNothing);
      await _tap(tester, find.text('加载热门新番'));
      expect(workspace.requests, [(null, 0, false)]);
      expect(tester.widget<AnimePosterGrid>(find.byType(AnimePosterGrid)).manualFrom, 0);
      expect(find.text('星轨'), findsOneWidget);
    });
  });

  testWidgets('推荐分页沿用上游偏移，合并重复结果并支持下拉刷新', (tester) async {
    await _withBrowse(tester, (workspace, service) async {
      expect(tester.widget<AnimePosterGrid>(find.byType(AnimePosterGrid)).manualFrom, isNull);
      await _tap(tester, find.text('加载更多'));
      expect(workspace.requests.last, (null, 18, false));
      expect(tester.widget<AnimePosterGrid>(find.byType(AnimePosterGrid)).manualFrom, 2);
      expect(find.text('星轨'), findsOneWidget);
      expect(find.text('花开'), findsOneWidget);
      await tester.drag(find.text('热门新番'), const Offset(0, 450));
      await tester.pumpAndSettle();
      expect(workspace.requests.last, (null, 0, true));
      expect(tester.widget<AnimePosterGrid>(find.byType(AnimePosterGrid)).manualFrom, 0);
      expect(find.text('更新推荐'), findsOneWidget);
      expect(find.text('星轨'), findsNothing);
    });
  });

  testWidgets('互换标签后忽略旧响应，再点当前标签恢复热门', (tester) async {
    await _withBrowse(tester, (workspace, service) async {
      await tester.tap(find.text('日常'));
      await tester.pump();
      expect(find.byType(CampusProgressRing), findsOneWidget);
      await tester.ensureVisible(find.text('原创'));
      await tester.pump();
      await tester.tap(find.text('原创'));
      await tester.pumpAndSettle();
      expect(workspace.discoverCancelled, isTrue);
      workspace.pending.complete(AnimeSubjectsPage(items: [_stars], hasMore: false, nextOffset: 1));
      await tester.pumpAndSettle();
      expect(find.text('原创 番剧'), findsOneWidget);
      expect(find.text('星轨'), findsNothing);
      await _tap(tester, find.text('原创'));
      expect(find.text('星轨'), findsOneWidget);
    });
  });

  testWidgets('推荐分页失败后原位重试，保留已有海报', (tester) async {
    await _withBrowse(tester, (workspace, service) async {
      workspace.fail = true;
      await _tap(tester, find.text('加载更多'));
      expect(find.text('星轨'), findsOneWidget);
      workspace.fail = false;
      await _tap(tester, find.text('重试'));
      expect(workspace.requests.last, (null, 18, false));
      expect(find.text('花开'), findsOneWidget);
    });
  });

  testWidgets('推荐入口打开图搜与高级搜索', (tester) async {
    await _withBrowse(tester, (workspace, service) async {
      await _tap(tester, find.byTooltip('以图搜番'));
      expect(find.byType(AnimeImageSearchPage), findsOneWidget);
      Navigator.pop(tester.element(find.byType(AnimeImageSearchPage)));
      await tester.pumpAndSettle();
      await _tap(tester, find.text('搜索番剧'));
      expect(find.byType(AnimeSearchPage), findsOneWidget);
    });
  });

  testWidgets('未注入浏览端口也可按校园首播季度筛选在看', (tester) async {
    final service = AnimeService(workspace: _Local());
    try {
      expect(await service.load(), isTrue);
      await animePump(tester, Scaffold(body: AnimeTimelineView(service: service, now: _monday, onShowWatching: () {})));
      expect(find.text('衣橱历险记'), findsOneWidget);
      expect(tester.widget<AnimePosterImage>(find.byType(AnimePosterImage)).url, isEmpty);
      await _tap(tester, find.byTooltip('选择季度'));
      await _tap(tester, find.text('1 月'));
      expect(find.text('衣橱历险记'), findsNothing);
      await _tap(tester, find.byTooltip('选择季度'));
      await _tap(tester, find.text('4 月'));
      expect(find.text('衣橱历险记'), findsOneWidget);
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await service.close();
    }
  });

  testWidgets('时间表本机降级展示排在推荐摘要第八条以后的在看', (tester) async {
    final workspace = _ManyWatching();
    final service = AnimeService(workspace: workspace);
    addTearDown(service.dispose);
    expect(await service.load(), isTrue);
    expect(service.watching, hasLength(8));
    expect(service.watching.any((row) => row.subjectId == workspace.subject.subjectId), isFalse);
    await animePump(tester, Scaffold(body: AnimeTimelineView(service: service, now: _monday, onShowWatching: () {})));
    expect(find.text('衣橱历险记'), findsOneWidget);
    expect(find.bySemanticsLabel('星期一，放送 1 部，有在看'), findsOneWidget);
  });

  testWidgets('隐藏栏目不自动加载，离开动漫模式取消在途请求，重新激活后加载', (tester) async {
    final workspace = _Browse();
    final service = AnimeService(workspace: workspace);
    addTearDown(service.dispose);
    final active = ValueNotifier(false);
    addTearDown(active.dispose);
    await animePump(tester, Scaffold(
      body: ValueListenableBuilder(
        valueListenable: active,
        builder: (_, value, _) => AnimeDiscoverView(service: service, active: value, onShowWatching: () {}),
      ),
    ));
    expect(workspace.requests, isEmpty);
    active.value = true;
    await tester.pumpAndSettle();
    expect(workspace.requests, hasLength(1));
    await tester.tap(find.text('日常'));
    await tester.pump();
    active.value = false;
    await tester.pumpAndSettle();
    expect(workspace.discoverCancelled, isTrue);
    active.value = true;
    await tester.pump();
    workspace.pending.complete(AnimeSubjectsPage(items: [_stars], hasMore: false, nextOffset: 1));
    await tester.pumpAndSettle();
    expect(workspace.requests, hasLength(3));
    expect(find.text('星轨'), findsOneWidget);
  });

  testWidgets('按校园日进入周一，显示放送数量和在看标记，换日不重取', (tester) async {
    await _withBrowse(tester, timeline: true, (workspace, service) async {
      expect(findDotted('周一 · 3 部放送'), findsOneWidget);
      expect(find.bySemanticsLabel('星期一，放送 3 部，有在看'), findsOneWidget);
      expect(await service.deleteFollow(_flower.subjectId), isTrue);
      await tester.pumpAndSettle();
      expect(find.bySemanticsLabel('星期一，放送 3 部'), findsOneWidget);
      await _tap(tester, find.byKey(const ValueKey('anime-day-7')));
      expect(find.text('周末番剧'), findsOneWidget);
      expect(find.text('星轨'), findsNothing);
      expect(workspace.calendars, [(null, null)]);
    });
  });

  testWidgets('时间表按热度、评分和默认切换，不受追番更新时间影响', (tester) async {
    await _withBrowse(tester, timeline: true, (workspace, service) async {
      for (final (sort, first) in [('热度', '湖畔'), ('评分', '星轨'), ('默认', '花开')]) {
        await _tap(tester, find.byTooltip('放送排序'));
        await _tap(tester, find.text(sort).last);
        expect(tester.widget<AnimePosterGrid>(find.byType(AnimePosterGrid)).subjects.first.title, first);
      }
      expect(workspace.calendars, hasLength(1));
    });
  });

  testWidgets('时间表组合过滤看过与抛弃，并可单独只看在看', (tester) async {
    await _withBrowse(tester, timeline: true, (workspace, service) async {
      await _tap(tester, find.text('隐藏看过'));
      expect(find.text('星轨'), findsNothing);
      expect(find.text('湖畔'), findsOneWidget);
      await _tap(tester, find.text('隐藏抛弃'));
      expect(find.text('湖畔'), findsNothing);
      expect(find.text('花开'), findsOneWidget);
      await _tap(tester, find.text('隐藏看过'));
      await _tap(tester, find.text('隐藏抛弃'));
      await _tap(tester, find.text('仅看在看'));
      expect(tester.widget<AnimePosterGrid>(find.byType(AnimePosterGrid)).subjects.single, _flower);
    });
  });

  testWidgets('时间表选择近 20 年季度，禁止未来季度，返回本周复位', (tester) async {
    await _withBrowse(tester, timeline: true, (workspace, service) async {
      await _tap(tester, find.byTooltip('选择季度'));
      expect(find.text('2007 年'), findsOneWidget);
      expect(find.text('2006 年'), findsNothing);
      final july = find.widgetWithText(CampusGlassChip, '7 月');
      expect(tester.widget<CampusGlassChip>(july).unavailable, isTrue);
      await _tap(tester, july);
      expect(workspace.calendars, hasLength(1));
      await _tap(tester, find.text('2025 年'));
      expect(tester.widget<CampusGlassChip>(july).unavailable, isFalse);
      await _tap(tester, july);
      expect(workspace.calendars.last, (2025, 3));
      expect(find.text('季度番剧'), findsOneWidget);
      await _tap(tester, find.text('本周'));
      expect(workspace.calendars.last, (null, null));
      expect(find.text('季度番剧'), findsNothing);
    });
  });

  testWidgets('时间表切回本周时取消旧季度，并拒收迟到结果', (tester) async {
    await _withBrowse(tester, timeline: true, (workspace, service) async {
      expect(workspace.manualCalendar, isFalse);
      workspace.holdSeason = true;
      await _tap(tester, find.byTooltip('选择季度'));
      await tester.tap(find.text('1 月'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(workspace.manualCalendar, isTrue);
      await tester.tap(find.text('本周'));
      await tester.pumpAndSettle();
      expect(workspace.calendarCancelled, isTrue);
      workspace.heldSeason.complete(AnimeCatalogCalendar({1: [_entry(9, '过期季度')]}, source: AnimeCatalogSource.api));
      await tester.pumpAndSettle();
      expect(find.text('过期季度'), findsNothing);
      expect(find.text('花开'), findsOneWidget);
    });
  });

  testWidgets('时间表保留部分季度，分类提示重试，重试绕过旧缓存', (tester) async {
    await _withBrowse(tester, timeline: true, (workspace, service) async {
      workspace.partial = true;
      await _tap(tester, find.byTooltip('选择季度'));
      await _tap(tester, find.text('1 月'));
      expect(find.text('季度番剧'), findsOneWidget);
      expect(find.text('连接 Bangumi 超时'), findsOneWidget);
      workspace.failure = const AnimeCatalogFailure(AnimeGatewayError.rateLimited, retryAfter: Duration(seconds: 8));
      await _tap(tester, find.text('重新加载放送'));
      expect(workspace.refreshCalendar, isTrue);
      expect(find.text('请求过于频繁，请在 8 秒后重试'), findsOneWidget);
      expect(find.text('季度番剧'), findsOneWidget);
      workspace.partial = false;
      workspace.failure = null;
      await _tap(tester, find.text('重新加载放送'));
      expect(workspace.refreshCalendar, isTrue);
      expect(find.text('重新加载放送'), findsNothing);
      expect(find.text('季度番剧'), findsOneWidget);
    });
  });

  testWidgets('时间表仅本机手动加载和失败重试', (tester) async {
    await _withBrowse(tester, manual: true, timeline: true, (workspace, service) async {
      expect(workspace.calendars, isEmpty);
      workspace.fail = true;
      await _tap(tester, find.text('加载本周放送'));
      expect(find.text('未能读取放送时间'), findsOneWidget);
      workspace.fail = false;
      await _tap(tester, find.text('重新加载放送'));
      expect(find.text('花开'), findsOneWidget);
      expect(workspace.calendars, hasLength(2));
    });
  });
}
