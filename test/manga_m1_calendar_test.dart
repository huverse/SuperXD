import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/theme/campus_glass_surface.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/toolbox/manga/manga_cover.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_upcoming_page.dart';

import 'form_layout_support.dart';
import 'manga_ui_support.dart';
import 'text_fit_support.dart';
import 'toolbox_test_support.dart';

// 周二开始，窗口跨年，需要三行才能在周一开头的日历里排完。
DateTime _date(int index) => DateTime.utc(2026, 12, 29 + index);
Finder _day(int index) => find.byKey(ValueKey('manga-upcoming-day-$index'));
Finder _count(int index) => find.byKey(ValueKey('manga-upcoming-count-$index'));
final _highlight = find.byKey(const ValueKey('manga-upcoming-highlight'));
final _calendar = find.byKey(const ValueKey('manga-upcoming-calendar'));
final _books = find.byKey(const ValueKey('manga-upcoming-books'));

class _Workspace extends Fake implements MangaWorkspacePort, MangaActivityWorkspacePort {
  final counts = <DateTime, int>{};
  final anchors = <DateTime>[];
  final requests = <(DateTime, MangaUpcomingCursor?)>[];
  var title = '雾港拾遗';
  bool numberTitles = true;
  bool failSummary = false;

  @override
  Future<List<MangaUpcomingDaySummary>> upcomingDaySummaries({int days = 14, DateTime? now}) async {
    final first = campusInstant(now);
    final start = DateTime.utc(first.year, first.month, first.day);
    anchors.add(start);
    expect(days, 14);
    if (failSummary) throw StateError('摘要不可用');
    return List.generate(days, (i) {
      final day = start.add(Duration(days: i));
      return MangaUpcomingDaySummary(day: day, count: counts[day] ?? 0);
    });
  }

  @override
  Future<MangaUpcomingDayPage> upcomingBooksForDay(DateTime day, {MangaUpcomingCursor? after, int limit = 60}) async {
    requests.add((day, after));
    final count = counts[day] ?? 0;
    final end = math.min((after?.mangaId ?? 0) + limit, count);
    final instant = campusMoment(formatCampusDate(day), 30);
    return MangaUpcomingDayPage(
      day: day,
      items: [
        for (var id = (after?.mangaId ?? 0) + 1; id <= end; id++)
          MangaUpcomingEntry(
            day: day,
            nextUpdate: instant,
            mangaId: id,
            title: numberTitles ? '$title$id' : title,
            intervalDays: id.isOdd ? 7 : null,
            sourceName: id.isOdd ? '图源甲' : '图源乙',
          ),
      ],
      hasMore: end < count,
      nextCursor: end < count ? MangaUpcomingCursor(nextUpdate: instant.millisecondsSinceEpoch, mangaId: end) : null,
    );
  }
}

void main() {
  late _Workspace workspace;
  late MangaService service;
  late DateTime now;
  var fontsLoaded = false;

  setUp(() {
    now = campusMoment('2026-12-29', 600);
    workspace = _Workspace();
    service = MangaService(workspace: workspace, publisher: FakePublisher());
    addTearDown(service.dispose);
  });

  Future<void> open(
    WidgetTester tester, {
    double width = 360,
    double scale = 1,
    CampusPalette? palette,
    VoidCallback? onCheck,
  }) async {
    if (!fontsLoaded) {
      await loadCampusFonts(tester);
      fontsLoaded = true;
    }
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = Size(width, 730);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(palette: palette),
      themeAnimationDuration: Duration.zero,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      home: MangaUpcomingPage(
        service: service,
        runtime: MangaTestRuntime(service),
        now: () => now,
        onCheck: onCheck,
      ),
    ));
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, Finder target) async {
    await tester.tap(target);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }

  void selected(WidgetTester tester, int index) {
    expect(tester.widget<Semantics>(_day(index)).properties.selected, isTrue);
    expect(tester.getRect(_highlight), tester.getRect(_day(index)));
  }

  for (final scale in [1.0, 1.3]) {
    testWidgets('预计日历 360dp × $scale 等宽日期条固定，千本计数不截断，书目按游标续页', (tester) async {
      workspace.counts[_date(0)] = 1001;
      await open(tester, scale: scale);
      selected(tester, 0);
      final today = tester.getRect(_day(0));
      final date = find.text('12/29');
      final style = tester.widget<Text>(date).style!;
      final measured = campusTextWidth(tester.element(date), '12/29', style: style);
      expect(today.width, closeTo(math.max(60.0, measured + 16), .01));
      expect(today.height, 80);
      expect(today.left, 16);
      expect(today.top, tester.getBottomLeft(find.byType(AppBar)).dy + 4);
      expect(tester.getTopLeft(_books).dy, today.bottom + 12);
      for (var i = 0; i < 14; i++) {
        final rect = tester.getRect(_day(i));
        expect(rect.size, today.size);
        expect(rect.left, closeTo(today.left + i * (today.width + 8), .01));
        expect(rect.top, today.top);
      }
      expect(_day(14), findsNothing);
      expect(find.descendant(of: _count(0), matching: find.text('1001')), findsOneWidget);
      expect(tester.getSize(_count(0)).height, greaterThanOrEqualTo(20));
      expect(_count(1), findsNothing);
      expect(tester.getTopLeft(find.text('明天')).dy, tester.getTopLeft(find.text('今天')).dy);
      final row = find.ancestor(of: find.text('雾港拾遗1'), matching: find.byType(InkWell));
      final rowRect = tester.getRect(row);
      expect(rowRect.height, greaterThanOrEqualTo(84));
      final cover = find.descendant(of: row, matching: find.byType(MangaCoverTile));
      expect(tester.getSize(cover), const Size(40, 60));
      expect(tester.getTopLeft(cover).dx, rowRect.left + 12);
      expect(tester.getTopLeft(find.text('雾港拾遗1')).dx, rowRect.left + 68);
      expect(find.descendant(of: cover, matching: find.byType(MangaBookSeal)), findsOneWidget);
      expect(find.descendant(of: row, matching: find.byIcon(CampusIcons.manga)), findsNothing);
      expect(tester.getSize(find.descendant(of: row, matching: find.byIcon(CampusIcons.next))), const Size.square(20));
      expect(findDotted('约每7天更新 · 图源甲'), findsWidgets);
      expect(find.text('图源乙'), findsWidgets);
      expect(findDotted('约每7天更新 · 图源乙'), findsNothing);
      expect(find.descendant(of: _books, matching: find.byType(CampusOverlayGlass)), findsNothing);
      expect(scanTexts(tester), isEmpty);
      expect(workspace.requests, [(_date(0), null)]);
      await tester.scrollUntilVisible(
        find.text('雾港拾遗61'), 500,
        scrollable: find.descendant(of: _books, matching: find.byType(Scrollable)),
      );
      await tester.pumpAndSettle();
      expect(workspace.requests.last, (_date(0), MangaUpcomingCursor(
        nextUpdate: campusMoment('2026-12-29', 30).millisecondsSinceEpoch, mangaId: 60,
      )));
      expect(find.text('雾港拾遗61').hitTestable(), findsOneWidget);
      expect(tester.getRect(_day(0)), today);
    });
  }

  testWidgets('空日优先跳下一次，末端回跳最近一次，选中格居中并可回到今天', (tester) async {
    workspace.counts.addAll({_date(0): 1, _date(3): 3});
    final palette = CampusPalette.darkValues.first;
    await open(tester, palette: palette, scale: 1.3);
    expect(find.byTooltip('回到今天'), findsNothing);
    await tap(tester, _day(1));
    selected(tester, 1);
    expect(find.text('当天暂无预计更新'), findsOneWidget);
    final today = tester.widget<DecoratedBox>(find.byKey(const ValueKey('manga-upcoming-outline-0')));
    final border = (today.decoration as BoxDecoration).border! as Border;
    expect(border.top.width, 1.5);
    expect(border.top.color, palette.accentText);
    expect(tester.widget<Text>(find.text('今天')).style!.color, palette.accentText);
    final jump = findDotted('看周五 1/1 · 3本');
    await tester.checkMangaTarget(find.ancestor(of: jump, matching: find.bySubtype<ButtonStyleButton>()));
    await tap(tester, jump);
    selected(tester, 3);
    expect(tester.getCenter(_day(3)).dx, closeTo(180, .01));
    expect(workspace.requests.last.$1, _date(3));
    expect(find.byType(MangaCoverTile), findsNWidgets(3));
    await tap(tester, _day(4));
    await tap(tester, jump);
    selected(tester, 3);
    await tap(tester, find.byTooltip('回到今天'));
    selected(tester, 0);
    expect(find.byTooltip('回到今天'), findsNothing);
    expect(workspace.requests.last.$1, _date(0));
  });

  testWidgets('日期条横拖后重选同一天重新居中，不重复查询书目', (tester) async {
    workspace.counts[_date(7)] = 1;
    await open(tester);
    await tap(tester, findDotted('看周二 1/5 · 1本'));
    selected(tester, 7);
    expect(tester.getCenter(_day(7)).dx, closeTo(180, .01));
    final requests = workspace.requests.length;
    await tester.drag(_day(7), const Offset(-80, 0));
    await tester.pumpAndSettle();
    expect(tester.getCenter(_day(7)).dx, lessThan(150));
    await tap(tester, _day(7));
    selected(tester, 7);
    expect(tester.getCenter(_day(7)).dx, closeTo(180, .01));
    expect(workspace.requests, hasLength(requests));
  });

  testWidgets('两周都空时提供检查更新，服务刷新后显示真实数量和本日书目', (tester) async {
    var checks = 0;
    await open(tester, onCheck: () => checks++);
    expect(find.text('未来两周暂无预计更新'), findsOneWidget);
    expect(find.text('当天暂无预计更新'), findsNothing);
    await tap(tester, mangaActionButton('检查更新'));
    expect(checks, 1);
    workspace.counts[_date(0)] = 2;
    service.refresh();
    await tester.pumpAndSettle();
    expect(find.descendant(of: _count(0), matching: find.text('2')), findsOneWidget);
    expect(find.text('雾港拾遗2'), findsOneWidget);
    expect(find.text('未来两周暂无预计更新'), findsNothing);
  });

  testWidgets('预计日历放大字号时均衡折行，不遗留单字', (tester) async {
    workspace.title = '雾港拾遗与长夜漫游';
    workspace.numberTitles = false;
    workspace.counts[_date(0)] = 1;
    await open(tester, scale: 1.3);
    expect(scanTexts(tester), isEmpty);
  });

  testWidgets('摘要失败后重试重新挂载日期条，继续居中选中的下周日期', (tester) async {
    workspace.counts[_date(7)] = 1;
    await open(tester);
    await tap(tester, findDotted('看周二 1/5 · 1本'));
    selected(tester, 7);
    expect(tester.getCenter(_day(7)).dx, closeTo(180, .01));
    workspace.failSummary = true;
    service.refresh();
    await tester.pumpAndSettle();
    expect(_books, findsNothing);
    expect(_day(7), findsNothing);
    workspace.failSummary = false;
    await tap(tester, mangaActionButton('重试'));
    selected(tester, 7);
    expect(tester.getCenter(_day(7)).dx, closeTo(180, .01));
    expect(find.text('雾港拾遗1'), findsOneWidget);
  });

  testWidgets('校园午夜和前台唤醒保留选中的绝对日期，过期后才切换至今天', (tester) async {
    now = campusMoment('2026-12-29', 1439);
    workspace.counts[_date(2)] = 1;
    await open(tester);
    await tap(tester, _day(2));
    selected(tester, 2);
    expect(workspace.requests.last.$1, _date(2));
    now = campusMoment('2026-12-30', 0);
    await tester.pump(const Duration(minutes: 1));
    await tester.pumpAndSettle();
    expect(workspace.anchors.last, _date(1));
    selected(tester, 1);
    expect(workspace.requests.last.$1, _date(2));
    final lifecycle = tester.binding.handleAppLifecycleStateChanged;
    lifecycle(AppLifecycleState.inactive);
    now = campusMoment('2026-12-31', 0);
    workspace.title = '星河旅途';
    lifecycle(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    selected(tester, 0);
    expect(workspace.anchors.last, _date(2));
    expect(workspace.requests.last.$1, _date(2));
    expect(find.text('星河旅途1'), findsOneWidget);
    lifecycle(AppLifecycleState.inactive);
    now = campusMoment('2027-01-01', 1);
    lifecycle(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    selected(tester, 0);
    expect(workspace.anchors.last, _date(3));
    expect(find.text('星河旅途1'), findsNothing);
    expect(find.text('未来两周暂无预计更新'), findsOneWidget);
  });

  testWidgets('839dp 单栏限宽，840dp 起切换周一开头的七列日历，右侧书目限宽', (tester) async {
    workspace.counts[_date(0)] = 1;
    await open(tester, width: 839);
    expect(_calendar, findsNothing);
    expect(tester.getSize(_books).width, 720);
    for (final width in [840.0, 1024.0]) {
      tester.view.physicalSize = Size(width, 720);
      await tester.pumpAndSettle();
      final left = tester.getRect(_calendar), right = tester.getRect(_books);
      expect(left.width, 360);
      expect(right.left - left.right, 24);
      expect(right.width, math.min(560, width - 32 - 360 - 24));
      final cells = [for (var i = 0; i < 14; i++) tester.getRect(_day(i))];
      expect(cells.map((cell) => cell.size).toSet(), {const Size(48, 64)});
      expect(cells.map((cell) => cell.left).toSet(), hasLength(7));
      expect(cells.map((cell) => cell.top).toSet(), hasLength(3));
      expect(cells[6].left, left.left);
      expect(cells[0].left, cells[7].left);
      expect(cells[0].left, greaterThan(cells[6].left));
      expect(cells[6].top, greaterThan(cells[0].top));
      expect(cells[13].top, greaterThan(cells[6].top));
      selected(tester, 0);
      tester.checkMangaLayout('预计日历 $width dp');
    }
  });

  testWidgets('四配色深浅模式核对日历实绘底色与选中计数白字的合成对比度', (tester) async {
    workspace.counts.addAll({_date(0): 3, _date(1): 1});
    for (final palette in [...CampusPalette.values, ...CampusPalette.darkValues]) {
      await open(tester, palette: palette);
      final cell = tester.widget<DecoratedBox>(_highlight).decoration as BoxDecoration;
      expect(cell.color, palette.accent);
      expect(cell.borderRadius, BorderRadius.circular(16));
      final pill = tester.widget<Container>(_count(0)).decoration! as BoxDecoration;
      expect(pill.color, Colors.black.withValues(alpha: .22));
      expect(tester.getSize(_count(0)).width, greaterThanOrEqualTo(24));
      final number = find.descendant(of: _count(0), matching: find.text('3'));
      final style = tester.widget<Text>(number).style!;
      expect(style.color, Colors.white);
      expect(style.fontSize, 14);
      expect(style.fontWeight, FontWeight.w600);
      final background = Color.alphaBlend(pill.color!, cell.color!);
      final ratio = (style.color!.computeLuminance() + .05) / (background.computeLuminance() + .05);
      expect(ratio, greaterThanOrEqualTo(4.5), reason: '${palette.id} ${palette.brightness.name}');
      final unselected = tester.widget<Container>(_count(1)).decoration! as BoxDecoration;
      expect(unselected.color, palette.selectedFill);
      await tap(tester, _day(1));
      final outline = tester.widget<DecoratedBox>(find.byKey(const ValueKey('manga-upcoming-outline-0'))).decoration as BoxDecoration;
      final today = tester.widget<Text>(find.descendant(of: _day(0), matching: find.text('今天')));
      expect(today.style!.color, palette.accentText);
      for (final base in [palette.backgroundTop, palette.backgroundBottom]) {
        final a = today.style!.color!.computeLuminance() + .05;
        final b = (outline.color ?? base).computeLuminance() + .05;
        expect(math.max(a, b) / math.min(a, b), greaterThanOrEqualTo(4.5));
      }
      await tap(tester, _day(0));
    }
  });
}
