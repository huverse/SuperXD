import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/manga_maintenance_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_stats_page.dart';

import 'manga_ui_support.dart';
import 'toolbox_test_support.dart';

class _Workspace extends Fake implements MangaWorkspacePort {
  bool empty = false;
  bool failSummary = false;
  bool failActivity = false;
  int summaries = 0;
  int heatmaps = 0;
  DateTime last = DateTime.utc(2026, 12, 2);

  @override
  Future<MangaStatsSummary> statsSummary() async {
    summaries++;
    if (failSummary) throw StateError('summary');
    return const MangaStatsSummary(books: 4, finished: 1, chapters: 17, readChapters: 11);
  }

  @override
  Future<MangaReadingHeatmap> readingHeatmap({int days = 366, DateTime? now}) async {
    heatmaps++;
    if (failActivity) throw StateError('activity');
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

// 画笔复用，调用时就记录实际线宽和色值。
class _HeatmapCanvas extends TestRecordingCanvas {
  final fills = <Rect>[];
  final colors = <Color>[];
  final strokes = <(Rect, Color, double)>[];

  @override
  Rect getLocalClipBounds() => Rect.largest;

  @override
  void drawRRect(RRect rrect, Paint paint) {
    if (paint.style == PaintingStyle.fill) {
      fills.add(rrect.outerRect);
      colors.add(paint.color);
    } else {
      strokes.add((rrect.outerRect, paint.color, paint.strokeWidth));
    }
  }
}

void main() {
  late _Workspace workspace;
  late MangaService service;
  final overview = find.byKey(const ValueKey('manga-heatmap-overview'));
  final grid = find.byKey(const ValueKey('manga-heatmap'));

  setUp(() {
    workspace = _Workspace();
    service = MangaService(workspace: workspace, publisher: FakePublisher());
    addTearDown(service.dispose);
  });

  Future<void> open(WidgetTester tester, double width, double scale, {bool rtl = false}) async {
    tester.view.physicalSize = Size(width, 640);
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
        child: Directionality(textDirection: rtl ? TextDirection.rtl : TextDirection.ltr, child: child!),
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
    expect(overview, findsNothing);
    for (final (label, number) in [('在架', '4'), ('已读完', '1'), ('总章节', '17'), ('已读章节', '11')]) {
      expect(find.text(label), findsOneWidget);
      expect(find.text(number), findsOneWidget);
      expect(tester.getTopLeft(find.text(label)).dy, lessThan(tester.getTopLeft(find.text('近 366 天暂无阅读记录')).dy));
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('统计空态可直接切书架，退出统计路由后才交给主栏', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 740);
    addTearDown(tester.view.reset);
    workspace.empty = true;
    final navigator = GlobalKey<NavigatorState>();
    var switches = 0;
    await tester.pumpWidget(MaterialApp(
      navigatorKey: navigator,
      theme: campusTheme(),
      initialRoute: '/stats',
      home: const Scaffold(body: Text('漫画首页')),
      routes: {
        '/stats': (_) => MangaStatsPage(
          service: service,
          onLibrary: () {
            expect(navigator.currentState!.canPop(), isFalse);
            switches++;
          },
        ),
      },
    ));
    await tester.pumpAndSettle();
    await tester.checkMangaTarget(mangaActionButton('去书架'));
    await tester.tap(find.text('去书架'));
    await tester.pumpAndSettle();
    expect(switches, 1);
    expect(find.text('漫画首页'), findsOneWidget);
  });

  for (final summaryError in [true, false]) {
    testWidgets('藏书和日历分开加载，只重试失败的${summaryError ? '藏书' : '日历'}', (tester) async {
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      workspace.failSummary = summaryError;
      workspace.failActivity = !summaryError;
      await open(tester, 360, 1);
      expect(find.text('在架'), summaryError ? findsNothing : findsOneWidget);
      expect(grid, summaryError ? findsOneWidget : findsNothing);
      workspace.failActivity = workspace.failSummary = false;
      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect(find.text('在架'), findsOneWidget);
      expect(grid, findsOneWidget);
      expect(workspace.summaries, summaryError ? 2 : 1);
      expect(workspace.heatmaps, summaryError ? 1 : 2);
    });
  }

  testWidgets('全年概览窄屏 27+26 周、宽屏一排，点两端和跨排相邻周映射至同一逐日横滚节点', (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    // 从周日开始，首末周各包含周日，仍在同一个 53 列坐标系内。
    workspace.last = DateTime.utc(2027, 1, 4);
    for (final width in [320.0, 360.0, 720.0, 839.0, 840.0]) {
      for (final rtl in [false, true]) {
        await open(tester, width, width == 320 ? 2 : 1.3, rtl: rtl);
        final box = await tester.checkMangaTarget(overview);
        final columns = width < 720 ? 27 : 53;
        final step = box.width / columns;
        expect(box.height, (width < 720 ? step * 14 + 12 : step * 7).ceilToDouble());
        expect(tester.widget<CustomPaint>(overview).painter!.semanticsBuilder, isNull);
        final scrollable = Scrollable.of(tester.element(grid), axis: Axis.horizontal);
        final view = tester.getRect(find.byWidget(scrollable.widget));
        final cell = tester.getSize(grid).height / 7;
        for (final week in [0, 26, 27, 45, 52]) {
          final y = week < columns ? step * 3 : box.height - step * 3;
          await tester.tapAt(box.topLeft + Offset((week % columns + .5) * step, y));
          await tester.pumpAndSettle();
          final row = tester.getRect(grid);
          final x = row.left + (week + .5) * cell;
          expect(x, inInclusiveRange(view.left + cell / 2 - .1, view.right - cell / 2 + .1));
          if (week == 26 || week == 27) expect(x, closeTo(view.center.dx, .1));
          expect(Scrollable.of(tester.element(grid), axis: Axis.horizontal), same(scrollable));
        }
      }
    }
  });

  testWidgets('两套网格完整绘制 366 天，活跃日期 1dp 内描边，选中日期独立保留 2dp 外圈', (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await open(tester, 360, 1);
    final palette = CampusPalette.of(tester.element(grid));
    final accent = palette.accentText.toARGB32();
    final unread = Color.alphaBlend(palette.outlineSubtle.withValues(alpha: .4), palette.surface);
    for (final target in [overview, grid]) {
      final canvas = _HeatmapCanvas();
      final size = tester.getSize(target);
      tester.widget<CustomPaint>(target).painter!.paint(canvas, size);
      expect(canvas.fills.toSet(), hasLength(366));
      expect(canvas.colors.first.toARGB32(), unread.toARGB32());
      final bounds = Offset.zero & size;
      expect(canvas.fills.every((rect) => bounds.intersect(rect) == rect), isTrue);
      expect(canvas.strokes, hasLength(target == grid ? 2 : 1));
      final (active, color, stroke) = canvas.strokes.first;
      expect(active, canvas.fills[364].deflate(.5));
      expect(color.toARGB32(), accent);
      expect(stroke, 1);
      if (target == grid) {
        expect(canvas.strokes.last.$1, canvas.fills.last.inflate(3));
        expect(canvas.strokes.last.$3, 2);
      }
    }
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
