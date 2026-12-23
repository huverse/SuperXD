import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/manga_maintenance_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_stats_page.dart';

import 'manga_ui_support.dart';
import 'toolbox_test_support.dart';

class _Workspace extends Fake implements MangaWorkspacePort {
  bool empty = false;

  @override
  Future<MangaReadingHeatmap> readingHeatmap({int days = 366, DateTime? now}) async {
    final last = DateTime.utc(2026, 12, 2);
    final rows = List.generate(days, (index) {
      final day = formatCampusDate(last.subtract(Duration(days: days - index - 1)));
      if (empty || index != days - 2) return MangaDailyReading(day: day);
      return MangaDailyReading(day: day, durationMs: 123000, pagesRead: 120, chaptersCompleted: 8, level: 4);
    });
    return MangaReadingHeatmap(
      days: rows,
      totalDurationMs: empty ? 0 : 123000,
      totalPagesRead: empty ? 0 : 120,
      totalChaptersCompleted: empty ? 0 : 8,
      activeDays: empty ? 0 : 1,
      currentStreak: 0,
      longestStreak: empty ? 0 : 1,
      generatedDay: rows.last.day,
    );
  }
}

void main() {
  late _Workspace workspace;
  late MangaService service;
  final grid = find.byKey(const ValueKey('manga-heatmap'));

  setUp(() {
    workspace = _Workspace();
    service = MangaService(workspace: workspace, publisher: FakePublisher());
    addTearDown(service.dispose);
  });

  Future<void> open(WidgetTester tester, double width, double scale) async {
    tester.view.physicalSize = Size(width, 640);
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      home: MangaStatsPage(service: service),
    ));
    await tester.pumpAndSettle();
  }

  Future<void> showGrid(WidgetTester tester) async {
    final vertical = find.byWidgetPredicate(
      (widget) => widget is Scrollable && widget.axisDirection == AxisDirection.down,
    );
    await tester.scrollUntilVisible(grid, 200, scrollable: vertical);
    await tester.pumpAndSettle();
  }

  testWidgets('补齐全年空日期后仍显示统计空态', (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    workspace.empty = true;
    await open(tester, 320, 2);
    expect(find.text('近 366 天暂无阅读记录'), findsOneWidget);
    expect(find.textContaining('无痕阅读不计入统计'), findsOneWidget);
    expect(grid, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('统计摘要与热力图随字号重排，末月仅有一周时月名完整，逐日触区互不覆盖', (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    for (final width in mangaLayoutWidths) {
      for (final scale in mangaLayoutScales) {
        await open(tester, width, scale);
        void checkText() => tester.checkMangaLayout('$width dp × $scale');

        checkText();
        expect(find.text('阅读页数'), findsOneWidget);
        final back = tester.getRect(find.byType(IconButton));
        expect(back.shortestSide, greaterThanOrEqualTo(kMinInteractiveDimension));
        expect(back.intersect(tester.getRect(find.byType(AppBar))), back);
        expect(back.overlaps(tester.getRect(find.text('阅读统计'))), isFalse);
        await showGrid(tester);
        final rect = tester.getRect(grid);
        final cell = rect.height / 7;
        expect(cell, greaterThanOrEqualTo(kMinInteractiveDimension));
        expect(rect.width, 53 * cell);
        expect(tester.getRect(find.text('12月')).right, lessThanOrEqualTo(rect.right + .5));
        checkText();
        // 当月从周二开始，跨过相邻日触区的边界 1dp 即选中下一天。
        final edge = rect.topRight + Offset(-cell / 2, cell * 2);
        await tester.tapAt(edge - const Offset(0, 1));
        await tester.pumpAndSettle();
        expect(find.text('2026-12-01'), findsOneWidget);
        expect(find.text('2 分 3 秒，120 页，完成 8 章'), findsOneWidget);
        checkText();
        await tester.tapAt(edge + const Offset(0, 1));
        await tester.pumpAndSettle();
        expect(find.text('2026-12-02'), findsOneWidget);
        Scrollable.of(tester.element(grid), axis: Axis.vertical).position.jumpTo(0);
        await tester.pumpAndSettle();
      }
    }
  });

  testWidgets('横滚后切换高对比度，日历保持同一滚动节点和偏移', (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await open(tester, 320, 2);
    await showGrid(tester);
    ScrollableState weeks() => Scrollable.of(tester.element(grid), axis: Axis.horizontal);
    final original = weeks();
    original.position.jumpTo(120);
    await tester.pumpAndSettle();
    for (final enabled in [true, false]) {
      tester.platformDispatcher.accessibilityFeaturesTestValue = FakeAccessibilityFeatures(highContrast: enabled);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(MediaQuery.highContrastOf(tester.element(grid)), enabled);
      expect(weeks(), same(original));
      expect(weeks().widget.controller!.positions, hasLength(1));
      expect(weeks().position.pixels, 120);
    }
  });

  testWidgets('从周日格内按下并越过底边抬起，不误选下一列的周一', (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await open(tester, 320, 2);
    await showGrid(tester);
    final rect = tester.getRect(grid);
    final down = rect.bottomRight - Offset(1.5 * rect.height / 7, 1);
    final gesture = await tester.startGesture(down);
    await gesture.moveBy(const Offset(0, 2));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(find.text('2026-12-02'), findsOneWidget);
    await tester.tapAt(down);
    await tester.pumpAndSettle();
    expect(find.text('2026-11-29'), findsOneWidget);
  });

  testWidgets('逐日读屏操作选择指定日期并更新选中状态', (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await open(tester, 320, 2);
    await showGrid(tester);
    final date = find.semantics.byLabel('2026-12-01 2 分 3 秒，120 页，完成 8 章');
    expect(date.evaluate().single, isSemantics(isButton: true, isSelected: false, hasTapAction: true));
    final first = date.evaluate().single.rect;
    final next = find.semantics.byLabel('2026-12-02 0 秒，0 页，完成 0 章').evaluate().single.rect;
    expect(first.shortestSide, greaterThanOrEqualTo(kMinInteractiveDimension));
    expect(next.shortestSide, greaterThanOrEqualTo(kMinInteractiveDimension));
    expect(first.overlaps(next), isFalse);
    tester.semantics.tap(date);
    await tester.pumpAndSettle();
    expect(find.text('2026-12-01'), findsOneWidget);
    expect(date.evaluate().single, isSemantics(isSelected: true));
  });
}
