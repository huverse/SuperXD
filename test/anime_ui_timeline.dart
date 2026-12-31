import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/anime_catalog.dart' show AnimeGatewayError;
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_workspace_port.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_refresh.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/cinema/anime/anime_airing_card.dart';
import 'package:superxd/toolbox/cinema/anime/anime_browse_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_follow_sheet.dart';
import 'package:superxd/toolbox/cinema/anime/anime_poster_card.dart';
import 'package:superxd/toolbox/cinema/anime/anime_section_host.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_timeline_view.dart';
import 'package:superxd/toolbox/cinema/anime/anime_ui_kit.dart';
import 'package:superxd/toolbox/cinema/anime/anime_week_strip.dart';

import 'anime_ui_support.dart';
import 'text_fit_support.dart';

final _monday = DateTime.utc(2026, 5, 3, 17);
AnimeSubject _entry(int id, String title, {double score = 0, int votes = 0, String? time}) => AnimeSubject(
  subjectId: 'bgm:$id',
  title: title,
  bangumiId: id,
  updatedAt: _monday,
  ratingScore: score,
  votes: votes,
  airTime: time,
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
  Future<AnimeFollowRecord?> loadFollow(String subjectId) async =>
      AnimeFollowRecord(subjectId: subjectId, status: AnimeFollowStatus.watching, subject: subject, updatedAt: _monday);

  @override
  Future<List<AnimeFollowRecord>> listFollows([AnimeFollowQuery query = const AnimeFollowQuery()]) async => [
    (await loadFollow(subject.subjectId))!,
  ];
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
  bool calendarCancelled = false;
  bool holdSeason = false;
  Completer<void>? holdRefresh;
  bool partial = false;
  bool? manualCalendar;
  bool? refreshCalendar;
  AnimeCatalogFailure? failure;
  final heldSeason = Completer<AnimeCatalogCalendar<AnimeSubject>>();
  bool recent = false;
  final week = <int, List<AnimeSubject>>{
    1: [_flower, _stars, _lake],
    7: [_entry(7, '周末番剧')],
  };
  final calendars = <(int?, int?)>[];
  final follows = {
    _stars.subjectId: AnimeFollowStatus.watched,
    _lake.subjectId: AnimeFollowStatus.dropped,
    _flower.subjectId: AnimeFollowStatus.watching,
  };
  AnimePlayLaunchRequest? launch;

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
        episodeNumber: 12,
        positionMs: 30000,
        durationMs: 120000,
      ),
  ];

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
    if (refresh) await holdRefresh?.future;
    if (failure case final error?) throw error;
    if (year != null && holdSeason) {
      unawaited(cancel?.then<void>((_) => calendarCancelled = true));
      return heldSeason.future;
    }
    if (year != null) {
      return AnimeCatalogCalendar(
        {
          1: [_entry(6, '季度番剧')],
        },
        source: AnimeCatalogSource.api,
        partial: partial,
        failure: partial ? const AnimeCatalogFailure(AnimeGatewayError.timeout) : null,
      );
    }
    return AnimeCatalogCalendar(week, source: AnimeCatalogSource.next);
  }
}

/// 这部番不在摘要或历史首页里。只有批查工作区才能拿到真实进度。
class _DeepHistory extends _Browse {
  final reads = <Set<String>>[];
  final deep = _entry(91, '海风');
  final unseen = _entry(92, '清晨');
  bool changeRoad = false;
  Completer<void>? holdRead;

  _DeepHistory() {
    week[1] = [deep, unseen, _flower];
  }

  @override
  Future<Map<String, AnimeTimelineProgress>> loadTimelineProgress(Set<String> subjectIds) async {
    reads.add(subjectIds);
    if (!subjectIds.contains(deep.subjectId)) return const {};
    final latest = AnimeWatchProgress(
      subject: deep, subjectId: deep.subjectId, seasonId: 'first', episodeId: 'ep:4',
      sourceId: 'source', roadKey: 'road:3', episodeNumber: 4,
      updatedAt: _monday.subtract(const Duration(days: 60)), completed: true,
      nextEpisode: AnimeEpisode(
        subjectId: deep.subjectId, seasonId: 'first', episodeId: 'ep:5', episodeNumber: 5,
      ),
    );
    final target = AnimeWatchProgress(
      subject: deep, subjectId: deep.subjectId, seasonId: 'first', episodeId: 'ep:5',
      sourceId: latest.sourceId, roadKey: changeRoad ? 'road:2' : latest.roadKey,
      episodeNumber: 5, updatedAt: latest.updatedAt,
    );
    final pending = holdRead;
    if (pending != null) await pending.future;
    return {deep.subjectId: (latest: latest, resume: target)};
  }
}

Future<AnimeService> _pump(
  WidgetTester tester,
  FakeAnimeWorkspace workspace, {
  double width = 360,
  double scale = 1.3,
}) async {
  final service = AnimeService(
    workspace: workspace,
    onOpenPlayer: (request) async {
      if (workspace is _Browse) workspace.launch = request;
    },
  );
  addTearDown(service.dispose);
  expect(await service.load(), isTrue);
  await animePump(
    tester,
    AnimeTimelineView(service: service, now: _monday, onShowWatching: () {}),
    width: width,
    scale: scale,
  );
  return service;
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Future<void> _season(WidgetTester tester, String label) async {
  await _tap(tester, find.byTooltip('选择季度'));
  await _tap(tester, find.text(label).last);
}

Finder _day(int day) => find.byKey(ValueKey('anime-day-$day'));

void _checkLayout(WidgetTester tester) {
  expect(tester.takeException(), isNull);
  expect(scanTexts(tester).where((issue) => issue.kind.contains('clip')), isEmpty);
}

void main() {
  testWidgets('深浅八套主题的选中星期与计数对实色胶囊对比度均不低于 4.5', (tester) async {
    final pages = PageController();
    addTearDown(pages.dispose);
    for (final palette in [...CampusPalette.values, ...CampusPalette.darkValues]) {
      await tester.pumpWidget(
        MaterialApp(
          theme: campusTheme(palette: palette),
          home: Scaffold(
            body: AnimeWeekStrip(
              controller: pages,
              day: 1,
              today: DateTime.utc(2026, 5, 4),
              counts: const [11, 0, 1, 0, 2, 0, 1],
              watching: const {1},
              onSelected: (_) {},
              currentWeek: true,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final texts = tester.widgetList<Text>(find.descendant(of: _day(1), matching: find.byType(Text)));
      expect(texts.map((item) => item.data), ['今天', '11部']);
      for (final text in texts) {
        final light = text.style!.color!.computeLuminance();
        final dark = palette.accent.computeLuminance();
        expect((light + .05) / (dark + .05), greaterThanOrEqualTo(4.5), reason: '${palette.id} ${palette.brightness}');
      }
    }
  });

  testWidgets('星期条扣除两侧留白，359dp 仍能横滚，未选今天两行均用导航强调色', (tester) async {
    await _pump(tester, _Browse(), width: 320, scale: 1);
    await _tap(tester, _day(2));
    final strip = find.byType(AnimeWeekStrip);
    for (final width in [320.0, 336.0, 359.0, 360.0]) {
      tester.view.physicalSize = Size(width, 800);
      await tester.pumpAndSettle();
      final scroll = find.descendant(of: strip, matching: find.byType(SingleChildScrollView));
      expect(scroll, width < 360 ? findsOneWidget : findsNothing, reason: '$width');
      for (var i = 1; i <= 7; i++) {
        expect(tester.getSize(_day(i)).width, 48, reason: '$width / $i');
      }
      final texts = tester.widgetList<Text>(find.descendant(of: _day(1), matching: find.byType(Text)));
      final palette = CampusPalette.of(tester.element(strip));
      expect(texts.map((text) => text.style!.color), [palette.navAccent, palette.navAccent]);
      _checkLayout(tester);
    }
  });

  testWidgets('未注入浏览端口时标明本机在看，按校园首播季度筛选，不联网取海报', (tester) async {
    await _pump(tester, _Local());
    expect(find.textContaining('本机在看'), findsWidgets);
    expect(find.text('衣橱历险记'), findsOneWidget);
    expect(tester.widget<AnimePosterImage>(find.byType(AnimePosterImage)).url, isEmpty);
    expect(tester.widget<AnimePosterImage>(find.byType(AnimePosterImage)).title, '衣橱历险记');
    await _season(tester, '2026 年冬季');
    expect(find.text('衣橱历险记'), findsNothing);
    await _season(tester, '当季');
    expect(find.text('衣橱历险记'), findsOneWidget);
    _checkLayout(tester);
  });

  testWidgets('时间表本机预览读取推荐摘要第八条以后的在看', (tester) async {
    final workspace = _ManyWatching();
    final service = await _pump(tester, workspace);
    expect(service.watching, hasLength(8));
    expect(service.watching.any((row) => row.subjectId == workspace.subject.subjectId), isFalse);
    expect(find.text('衣橱历险记'), findsOneWidget);
    expect(find.bySemanticsLabel('星期一，5 月 4 日，今天，1 部，有在看的番'), findsOneWidget);
  });

  testWidgets('按校园日进入周一，显示放送数量和在看标记，换日不重取', (tester) async {
    final workspace = _Browse();
    final service = await _pump(tester, workspace, scale: 1);
    final strip = find.byType(AnimeWeekStrip);
    expect(tester.getSize(strip).height, 56);
    expect(tester.getSize(_day(1)).width, 48);
    expect(tester.getTopLeft(find.byKey(const ValueKey('anime-week-indicator'))).dx, 16);
    expect(find.descendant(of: strip, matching: find.byType(CampusIcon)), findsNothing);
    expect(find.bySemanticsLabel('星期一，5 月 4 日，今天，3 部，有在看的番'), findsOneWidget);
    expect(await service.deleteFollow(_flower.subjectId), isTrue);
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('星期一，5 月 4 日，今天，3 部'), findsOneWidget);
    await _tap(tester, _day(7));
    expect(find.text('周末番剧'), findsOneWidget);
    expect(find.text('星轨'), findsNothing);
    expect(workspace.calendars, [(null, null)]);
    _checkLayout(tester);
  });

  testWidgets('时间表 320dp 两倍字号可横滚到周日，宽屏限制为列表宽度', (tester) async {
    await _pump(tester, _Browse(), width: 320, scale: 2);
    await _tap(tester, _day(7));
    expect(find.text('周末番剧'), findsOneWidget);
    _checkLayout(tester);
    tester.view.physicalSize = const Size(900, 800);
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(_day(1)).dx, closeTo((900 - AnimeWidth.list) / 2 + 12, .01));
    expect(tester.getTopRight(_day(7)).dx, closeTo((900 + AnimeWidth.list) / 2 - 12, .01));
    _checkLayout(tester);
  });

  testWidgets('拖动切天时星期胶囊按页偏移量插值，松手落定后显示对应日期', (tester) async {
    await _pump(tester, _Browse());
    final indicator = find.byKey(const ValueKey('anime-week-indicator'));
    final pages = find.byType(PageView);
    final drag = await tester.startGesture(tester.getCenter(pages));
    await drag.moveBy(const Offset(-28, 0));
    await tester.pump();
    await drag.moveBy(const Offset(-160, 0));
    await tester.pump();
    final page = tester.widget<PageView>(pages).controller!.page!;
    expect(page, inInclusiveRange(.35, .65));
    expect(tester.getCenter(indicator).dx, closeTo(tester.getCenter(_day(1)).dx + 48 * page, .01));
    await drag.moveBy(const Offset(-110, 0));
    await drag.up();
    await tester.pumpAndSettle();
    expect(tester.getCenter(indicator).dx, tester.getCenter(_day(2)).dx);
    expect(find.text('这天没有放送'), findsOneWidget);
    expect(tester.widget<CampusActivityEmpty>(find.byType(CampusActivityEmpty)).action, isNull);
    await _tap(tester, _day(1));
    expect(tester.getCenter(indicator).dx, tester.getCenter(_day(1)).dx);
    expect(find.text('星轨'), findsOneWidget);
  });

  testWidgets('各天保留独立滚动位置，回顶只影响当前日期且不刷新', (tester) async {
    final workspace = _Browse();
    for (var day = 1; day <= 2; day++) {
      workspace.week[day] = [for (var j = 1; j < 20; j++) _entry(day * 100 + j, '放送样本 $day-$j')];
    }
    await _pump(tester, workspace);
    final pages = find.byType(PageView);
    ScrollController controller() => tester
        .widget<CustomScrollView>(find.descendant(of: pages, matching: find.byType(CustomScrollView)))
        .controller!;
    await tester.drag(pages, const Offset(0, -480));
    await tester.pumpAndSettle();
    final monday = controller().offset;
    expect(monday, greaterThan(200));
    await _tap(tester, _day(2));
    expect(controller().offset, 0);
    await tester.drag(pages, const Offset(0, -240));
    await tester.pumpAndSettle();
    final tuesday = controller().offset;
    expect(tuesday, greaterThan(100));
    await _tap(tester, _day(1));
    expect(controller().offset, closeTo(monday, .1));
    final handle = tester.state(find.byType(AnimeTimelineView)) as AnimeSectionHandle;
    handle.scrollToTop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(controller().offset, inExclusiveRange(0, monday));
    await tester.pumpAndSettle();
    expect(controller().offset, 0);
    handle.scrollToTop();
    await _tap(tester, _day(2));
    expect(controller().offset, closeTo(tuesday, .1));
    expect(workspace.calendars, hasLength(1));
  });

  testWidgets('T5 星期数量、筛选预览、列表均按整周相同规则计算，退出弹层不应用', (tester) async {
    final workspace = _Browse();
    for (var day = 2; day <= 7; day++) {
      workspace.week[day] = [_entry(day * 10, '待评分 $day'), if (day.isOdd) _entry(day * 10 + 1, '有评分 $day', score: 7)];
    }
    await _pump(tester, workspace);
    final strip = find.byType(AnimeWeekStrip);
    expect(tester.widget<AnimeWeekStrip>(strip).counts, [3, 1, 2, 1, 2, 1, 2]);
    await _tap(tester, find.byTooltip('排序与筛选'));
    expect(find.text('查看 12 部'), findsOneWidget);
    await _tap(tester, find.text('只看在追的番'));
    expect(find.text('查看 1 部'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(tester.widget<AnimeWeekStrip>(strip).counts, [3, 1, 2, 1, 2, 1, 2]);

    await _tap(tester, find.byTooltip('排序与筛选'));
    await _tap(tester, find.text('隐藏已抛弃的番'));
    expect(find.text('查看 11 部'), findsOneWidget);
    await _tap(tester, find.text('只看有评分的番'));
    await _tap(tester, find.text('查看 5 部'));
    final counts = [2, 0, 1, 0, 1, 0, 1];
    expect(tester.widget<AnimeWeekStrip>(strip).counts, counts);
    expect(find.byTooltip('排序与筛选，已选 2 项'), findsOneWidget);
    for (final (index, count) in counts.indexed) {
      final day = _day(index + 1);
      expect(find.descendant(of: day, matching: find.text('$count部')), findsOneWidget);
      await _tap(tester, day);
      expect(find.byType(AnimeAiringCard), findsNWidgets(count));
      if (count == 0) {
        expect(find.text('没有符合条件的番'), findsOneWidget);
        expect(tester.widget<CampusActivityEmpty>(find.byType(CampusActivityEmpty)).action, isA<TextButton>());
        expect(find.text('清除筛选'), findsOneWidget);
      }
    }
    await _tap(tester, find.byTooltip('排序与筛选，已选 2 项'));
    await _tap(tester, find.text('只看在追的番'));
    await _tap(tester, find.text('查看 1 部'));
    expect(tester.widget<AnimeWeekStrip>(strip).counts, [1, 0, 0, 0, 0, 0, 0]);
    await _tap(tester, _day(1));
    expect(tester.widget<AnimeAiringCard>(find.byType(AnimeAiringCard)).subject, _flower);
    await _tap(tester, find.text('清除'));
    expect(tester.widget<AnimeWeekStrip>(strip).counts, [3, 1, 2, 1, 2, 1, 2]);
    expect(workspace.calendars, hasLength(1));
    _checkLayout(tester);
  });

  testWidgets('无钟点禁用放送时间排序，切换网格后可按评分再按热度排序', (tester) async {
    final workspace = _Browse();
    await _pump(tester, workspace);
    expect(tester.widget<AnimeAiringCard>(find.byType(AnimeAiringCard).first).subject, _lake);
    await _tap(tester, find.byTooltip('排序与筛选'));
    expect(find.text('当前数据没有放送时间'), findsOneWidget);
    expect(tester.widget<CampusGlassChip>(find.widgetWithText(CampusGlassChip, '放送时间')).unavailable, isTrue);
    await _tap(tester, find.text('评分'));
    await _tap(tester, find.text('网格'));
    await _tap(tester, find.text('查看 4 部'));
    expect(tester.widget<AnimePosterGrid>(find.byType(AnimePosterGrid)).subjects, [_stars, _flower, _lake]);
    await _tap(tester, find.byTooltip('排序与筛选'));
    await _tap(tester, find.text('热度'));
    await _tap(tester, find.text('查看 4 部'));
    expect(tester.widget<AnimePosterGrid>(find.byType(AnimePosterGrid)).subjects, [_lake, _stars, _flower]);
    expect(workspace.calendars, hasLength(1));
    _checkLayout(tester);
  });

  testWidgets('按真实放送时间排序，缺失时排最后，卡片可续播到原线路', (tester) async {
    final workspace = _Browse()..recent = true;
    workspace.week[1] = [_flower, _entry(8, '夜航', time: '23:00'), _entry(9, '晨光', time: '07:30')];
    await _pump(tester, workspace);
    expect(findDotted('23:00'), findsOneWidget);
    expect(findDotted('07:30'), findsOneWidget);
    await _tap(tester, find.byTooltip('排序与筛选'));
    await _tap(tester, find.text('放送时间'));
    await _tap(tester, find.text('查看 4 部'));
    final cards = tester.widgetList<AnimeAiringCard>(find.byType(AnimeAiringCard));
    expect(cards.map((card) => card.subject.title), ['晨光', '夜航', '花开']);
    expect(tester.getSize(find.byType(AnimePosterImage).first), const Size(72, 108));
    final surface = find.descendant(of: find.byType(AnimeAiringCard).first, matching: find.byType(CampusSurface));
    expect(tester.widget<CampusSurface>(surface).radius, 24);
    expect(tester.getSize(surface).height, animeAiringHeight(tester.element(surface)));
    await _tap(tester, find.byKey(ValueKey(('play', _flower.subjectId))));
    expect(workspace.launch?.episodeId, 'ep:12');
    expect(workspace.launch?.roadKey, 'road:3');
    expect(workspace.launch?.resumeMs, 30000);
    _checkLayout(tester);
  });

  testWidgets('D5 时间表按整周批查深页历史，已追或已播可播放，未追未播可加入追番', (tester) async {
    final workspace = _DeepHistory();
    final service = await _pump(tester, workspace, scale: 1);
    expect(service.recentHistory, isEmpty);
    expect(service.history, isEmpty);
    expect(workspace.reads, [
      {workspace.deep.subjectId, workspace.unseen.subjectId, _flower.subjectId, 'bgm:7'},
    ]);
    Finder action(String name, AnimeSubject subject) => find.byKey(ValueKey((name, subject.subjectId)));
    expect(action('play', _flower), findsOneWidget);
    expect(action('follow', workspace.unseen), findsOneWidget);
    expect(find.text('可看第5集'), findsOneWidget);
    await _tap(tester, action('follow', workspace.unseen));
    expect(tester.widget<AnimeFollowSheet>(find.byType(AnimeFollowSheet)).subject, workspace.unseen);
    final wish = find.descendant(of: find.byType(AnimeFollowSheet), matching: find.widgetWithText(CampusGlassChip, '想看'));
    expect(tester.widget<CampusGlassChip>(wish).selected, isTrue);
    expect(workspace.launch, isNull);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await _tap(tester, action('play', workspace.deep));
    expect(workspace.launch?.episodeId, 'ep:5');
    expect(workspace.launch?.roadKey, 'road:3');
    expect(workspace.launch?.sourceId, 'source');
    expect(workspace.launch?.seasonId, 'first');
    final previous = workspace.reads.length;
    expect(await service.setIncognito(true), isTrue);
    await tester.pumpAndSettle();
    expect(workspace.reads, hasLength(previous));
    expect(action('follow', workspace.deep), findsOneWidget);
    expect(action('play', _flower), findsOneWidget);
    expect(find.text('可看第5集'), findsNothing);
    workspace.changeRoad = true;
    expect(await service.setIncognito(false), isTrue);
    await tester.pumpAndSettle();
    expect(workspace.reads, hasLength(previous + 1));
    expect(action('play', workspace.deep), findsOneWidget);
    expect(find.text('可看第5集'), findsNothing);
    expect(find.text('看到第4集'), findsOneWidget);
    expect(workspace.calendars, hasLength(1));
  });

  testWidgets('D5 目录刷新失败后旧周补读期间关闭无痕的本机进度', (tester) async {
    final workspace = _DeepHistory();
    final service = await _pump(tester, workspace, scale: 1);
    expect(await service.setIncognito(true), isTrue);
    await tester.pumpAndSettle();
    expect(find.byKey(ValueKey(('follow', workspace.deep.subjectId))), findsOneWidget);
    final pending = workspace.holdRefresh = Completer<void>();
    final refresh = tester.widget<CampusRefreshControl>(find.byType(CampusRefreshControl, skipOffstage: false).first).onRefresh();
    await tester.pump();
    expect(await service.setIncognito(false), isTrue);
    workspace.failure = const AnimeCatalogFailure(AnimeGatewayError.timeout);
    pending.complete();
    await refresh;
    await tester.pumpAndSettle();
    expect(find.byType(AnimeStaleBar), findsOneWidget);
    expect(find.text('可看第5集'), findsOneWidget);
    expect(workspace.calendars, hasLength(2));
  });

  testWidgets('D5 追番变化触发的进度回读跨越无痕开关，先发后到不能覆写新结果', (tester) async {
    final workspace = _DeepHistory();
    final service = await _pump(tester, workspace, scale: 1);
    final pending = workspace.holdRead = Completer<void>();
    expect(await service.deleteFollow(_flower.subjectId), isTrue);
    await tester.pump();
    expect(workspace.reads, hasLength(2));
    expect(await service.setIncognito(true), isTrue);
    await tester.pumpAndSettle();
    expect(find.text('可看第5集'), findsNothing);
    workspace.holdRead = null;
    workspace.changeRoad = true;
    expect(await service.setIncognito(false), isTrue);
    await tester.pumpAndSettle();
    expect(find.text('看到第4集'), findsOneWidget);
    pending.complete();
    await tester.pumpAndSettle();
    expect(find.text('看到第4集'), findsOneWidget);
    expect(find.text('可看第5集'), findsNothing);
    expect(workspace.calendars, hasLength(1));
  });

  testWidgets('放送卡同字号等高，840dp 起两列且每行净宽上限 900dp', (tester) async {
    final workspace = _Browse();
    workspace.week[1] = [_flower, _entry(8, '放送表测试片名需要占用两行才可放下', time: '00:10'), _stars];
    await _pump(tester, workspace, width: 839, scale: 1);
    final cards = find.byType(AnimeAiringCard);
    addTearDown(tester.view.resetPadding);
    addTearDown(tester.view.resetViewPadding);
    for (final (width, inset) in [(839.0, 0.0), (840.0, 0.0), (900.0, 0.0), (839.0, 61.0), (840.0, 60.0), (1024.0, 0.0)]) {
      tester.view.physicalSize = Size(width + inset, 800);
      tester.view.viewPadding = FakeViewPadding(right: inset);
      tester.view.padding = FakeViewPadding(right: inset);
      await tester.pumpAndSettle();
      expect(cards, findsNWidgets(3));
      final boxes = [for (var i = 0; i < 3; i++) tester.getRect(cards.at(i))];
      expect(boxes.map((r) => r.height), everyElement(132), reason: '$width');
      if (width < 840) {
        expect(boxes[1].left, boxes[0].left);
        expect(boxes[1].top - boxes[0].bottom, 12);
      } else {
        expect(boxes[0].width, width == 840 ? 398 : 428);
        expect(boxes[0].top, boxes[1].top);
        expect(boxes[1].left - boxes[0].right, 12);
        expect(boxes[2].top - boxes[0].bottom, 12);
      }
      expect(findDotted('00:10'), findsOneWidget);
      _checkLayout(tester);
    }
  });

  testWidgets('选择年份覆盖 1990 年至下季，切回本周复位', (tester) async {
    final workspace = _Browse();
    await _pump(tester, workspace);
    await _season(tester, '选择年份…');
    expect(find.text('1990 年'), findsOneWidget);
    expect(find.text('1989 年'), findsNothing);
    expect(find.text('2027 年'), findsNothing);
    expect(find.text('秋'), findsNothing);
    await _tap(tester, find.text('夏'));
    expect(find.text('查看 2026 年夏季'), findsOneWidget);
    await _tap(tester, find.text('1990 年'));
    await _tap(tester, find.text('秋'));
    await _tap(tester, find.text('查看 1990 年秋季'));
    expect(workspace.calendars.last, (1990, 4));
    expect(find.text('季度番剧'), findsOneWidget);
    expect(find.text('90 秋'), findsOneWidget);
    await _tap(tester, _day(2));
    await _season(tester, '本周');
    expect(workspace.calendars.last, (null, null));
    expect(find.text('季度番剧'), findsNothing);
    expect(find.text('星轨'), findsOneWidget);
    _checkLayout(tester);
  });

  testWidgets('季表加载中显示居中骨架，切回本周取消旧请求并拒收迟到结果', (tester) async {
    final workspace = _Browse()..holdSeason = true;
    await _pump(tester, workspace, width: 900);
    expect(workspace.manualCalendar, isFalse);
    await _tap(tester, find.byTooltip('选择季度'));
    await tester.tap(find.text('当季'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));
    expect(workspace.manualCalendar, isTrue);
    expect(find.bySemanticsLabel('正在加载放送表'), findsOneWidget);
    expect(find.descendant(of: find.byType(AnimeWeekStrip), matching: find.text('…')), findsNWidgets(7));
    final covers = find.byWidgetPredicate((widget) => widget is CampusSkeletonBox && widget.width == 72);
    expect(tester.getSize(covers.first), const Size(72, 108));
    final first = tester.getTopLeft(covers.first);
    expect(first.dx, 16 + 12);
    expect(tester.getTopLeft(covers.at(1)) - first, const Offset(428 + 12, 0));
    expect(tester.getTopLeft(covers.at(2)) - first, Offset(0, animeAiringHeight(tester.element(covers.first)) + 12));
    await tester.tap(find.byTooltip('选择季度'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(find.text('本周').last);
    await tester.pumpAndSettle();
    expect(workspace.calendarCancelled, isTrue);
    workspace.heldSeason.complete(
      AnimeCatalogCalendar({
        1: [_entry(9, '过期季度')],
      }, source: AnimeCatalogSource.api),
    );
    await tester.pumpAndSettle();
    expect(find.text('过期季度'), findsNothing);
    expect(find.text('花开'), findsOneWidget);
  });

  testWidgets('保留部分季度，刷新失败保留旧内容，重试继续绕过缓存', (tester) async {
    final workspace = _Browse()..partial = true;
    await _pump(tester, workspace);
    await _season(tester, '当季');
    expect(find.text('季度番剧'), findsOneWidget);
    expect(find.text('只取到部分放送'), findsOneWidget);
    expect(find.text('番剧库响应太慢'), findsOneWidget);
    expect(tester.widget<AnimeWeekStrip>(find.byType(AnimeWeekStrip)).counts, isNull);
    expect(find.descendant(of: find.byType(AnimeWeekStrip), matching: find.text('—')), findsNWidgets(7));
    workspace.failure = const AnimeCatalogFailure(AnimeGatewayError.timeout);
    await _tap(tester, find.text('重试'));
    expect(workspace.refreshCalendar, isTrue);
    expect(find.byType(AnimeStaleBar), findsOneWidget);
    expect(find.text('季度番剧'), findsOneWidget);
    workspace.partial = false;
    workspace.failure = null;
    workspace.refreshCalendar = null;
    await _tap(tester, find.text('重试'));
    expect(workspace.refreshCalendar, isTrue);
    expect(find.text('重试'), findsNothing);
    expect(find.text('季度番剧'), findsOneWidget);
  });

  testWidgets('前台打开放送表自动读取，网络失败可重试且不冒充本机在看', (tester) async {
    final workspace = _Browse()..failure = const AnimeCatalogFailure(AnimeGatewayError.network);
    await _pump(tester, workspace);
    expect(workspace.calendars, hasLength(1));
    expect(find.byType(AnimeAiringCard), findsNothing);
    expect(find.text('加载'), findsNothing);
    expect(workspace.manualCalendar, isFalse);
    expect(find.text('连不上番剧库'), findsOneWidget);
    workspace.failure = null;
    await _tap(tester, find.text('重试'));
    expect(find.text('花开'), findsOneWidget);
    expect(workspace.calendars, hasLength(2));
    expect(workspace.refreshCalendar, isTrue);
  });

  testWidgets('本周和当季首次失败时互相分流', (tester) async {
    final workspace = _Browse()..failure = const AnimeCatalogFailure(AnimeGatewayError.timeout);
    await _pump(tester, workspace);
    expect(find.text('番剧库响应太慢'), findsOneWidget);
    await _tap(tester, find.text('看当季番剧'));
    expect(workspace.calendars.last, (2026, 2));
    workspace.failure = null;
    await _tap(tester, find.text('看本周'));
    expect(workspace.calendars.last, (null, null));
    expect(find.text('湖畔'), findsOneWidget);
  });
}
