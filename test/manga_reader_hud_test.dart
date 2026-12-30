import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/cupertino.dart' show CupertinoSlider;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart' show GlassSlider;

import 'package:superxd/domain/manga_backup.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/theme/campus_glass_material.dart';
import 'package:superxd/theme/campus_glass_tier.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/glass_panel.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_controller.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_overlay.dart';

import 'form_layout_support.dart';
import 'manga_ui_support.dart';

class _Service extends Fake implements MangaService {
  @override
  int get readerRevision => 0;
}

class _Reader extends MangaReaderController {
  _Reader(MangaService service) : super(service: service, chapterId: 1, incognito: true);

  bool _error = false;

  @override
  bool pageFailed(int index) => _error;

  void failPage(bool error) {
    _error = error;
    notifyListeners();
  }
}

const _book = '星云列车与消失的车站';
const _chapter = '合成第壹仟零一章 远方星际旅行的起点与终点与旅途中遇到的同行者';

void main() {
  late MangaService service;
  late _Reader reader;
  late ValueNotifier<String> book;
  final progress = find.byKey(const ValueKey('manga-reader-progress'));
  final rail = find.ancestor(of: progress, matching: find.byType(RotatedBox));
  final preview = find.byKey(const ValueKey('manga-reader-scrub-preview'));
  final footer = find.byType(CampusToastAnchor);
  var fontsLoaded = false;

  setUp(() {
    service = _Service();
    reader = _Reader(service)..loading = false;
    book = ValueNotifier(_book);
    addTearDown(reader.dispose);
    addTearDown(book.dispose);
  });

  Future<void> open(
    WidgetTester tester, {
    int count = 2,
    double width = 320,
    double height = 640,
    double scale = 2,
    EdgeInsets viewPadding = const EdgeInsets.only(top: 32, bottom: 24),
    String chapter = _chapter,
    MangaProgressPosition position = MangaProgressPosition.horizontal,
    MangaReadingMode mode = MangaReadingMode.rtl,
    CampusPalette? palette,
  }) async {
    if (!fontsLoaded) {
      await loadCampusFonts(tester);
      fontsLoaded = true;
    }
    tester.view.physicalSize = Size(width, height);
    reader.preferences = reader.preferences.copyWith(progressPosition: position, mode: mode);
    reader.session = MangaReaderChapterSession(
      chapter: MangaChapterRecord(id: 1, mangaId: 1, data: BackupChapter(url: 'book/1', name: chapter)),
      pages: List.generate(count, (index) => MangaReaderPageDescriptor(pageIndex: index)),
      revision: 'r1',
    );
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(palette: palette),
      themeAnimationDuration: Duration.zero,
      builder: campusGlassReady.value
          ? (context, child) => CampusGlassScope(mode: CampusGlassMode.reduced, capped: false, child: child!)
          : null,
      home: Builder(builder: (context) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: TextScaler.linear(scale),
          viewPadding: viewPadding,
        ),
        child: Material(
          child: MangaReaderOverlay(
            controller: reader,
            service: service,
            bookTitle: book,
            onBack: () {},
            onSettings: () {},
          ),
        ),
      )),
    ));
  }

  // 实色档 Material 滑杆的触点行程要扣除两端光圈，横向从右读到左。
  Offset pointOnTrack(Rect track, int page, {required bool vertical}) {
    final radius = const RoundSliderOverlayShape().overlayRadius;
    final fraction = (page - 1) / (reader.pageCount - 1);
    return vertical
        ? Offset(track.center.dx, track.top + radius + (track.height - 2 * radius) * fraction)
        : Offset(track.right - radius - (track.width - 2 * radius) * fraction, track.center.dy);
  }

  Future<TestGesture> pressMiddle(WidgetTester tester, Rect track) async {
    final drag = await tester.startGesture(track.center);
    // 等待按下生效再送移动事件，首帧也要能按轨道中点准确预览。
    await tester.pump();
    expect(find.text('第 501 / 1001 页'), findsOneWidget);
    return drag;
  }

  for (final position in MangaProgressPosition.values) {
    testWidgets('${position.name} 读屏按原始页序逐页增减，首尾不越界，单页不提供动作', (tester) async {
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final slider = find.bySemanticsLabel('阅读进度');
      for (final count in [2, 1000, 1]) {
        await open(tester, count: count, position: position);
        expect(slider, findsOneWidget);
        final first = tester.getSemantics(slider);
        expect(first, isSemantics(
          value: '第 1 页，共 $count 页',
          isSlider: true,
          isEnabled: count > 1,
          hasIncreaseAction: count > 1,
          hasDecreaseAction: false,
        ));
        if (count == 1) continue;
        first.owner!.performAction(first.id, ui.SemanticsAction.increase);
        await tester.pump();
        expect(reader.pageIndex, 1);
        final second = tester.getSemantics(slider);
        expect(second, isSemantics(
          value: '第 2 页，共 $count 页',
          hasIncreaseAction: count > 2,
          hasDecreaseAction: true,
        ));
        second.owner!.performAction(second.id, ui.SemanticsAction.decrease);
        await tester.pump();
        expect(reader.pageIndex, 0);
      }
    });
  }

  testWidgets('末章末页或同页加载失败禁用自动滚动，恢复后重新可用', (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await open(tester);
    final auto = find.byWidgetPredicate((w) => w is IconButton && w.tooltip == '自动滚动');
    bool enabled() => tester.widget<IconButton>(auto).onPressed != null;
    expect(enabled(), isTrue);
    reader.jumpToPage(1);
    await tester.pump();
    expect(enabled(), isFalse);
    reader.showPage(1, completed: false);
    await tester.pump();
    expect(enabled(), isTrue);
    reader.showPage(1, completed: true);
    await tester.pump();
    expect(enabled(), isFalse);
    reader.jumpToPage(0);
    await tester.pump();
    expect(enabled(), isTrue);
    reader.failPage(true);
    await tester.pump();
    expect(enabled(), isFalse);
    reader.failPage(false);
    await tester.pump();
    expect(enabled(), isTrue);
  });

  testWidgets('322dp 两倍字号四位页码仍能水平拖动到中间页并提交', (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await open(tester, count: 1001, width: 322);
    expect(find.byType(Slider), findsOneWidget);
    final track = tester.getRect(progress);
    expect(track.width, greaterThanOrEqualTo(kMinInteractiveDimension * 2));
    final drag = await tester.startGesture(pointOnTrack(track, 1, vertical: false));
    await tester.pump();
    for (final page in [251, 501]) {
      await drag.moveTo(pointOnTrack(track, page, vertical: false));
      await tester.pump();
      expect(find.text('第 $page / 1001 页'), findsOneWidget);
      expect(tester.getRect(progress), track);
      expect(reader.pageIndex, 0);
      tester.checkMangaLayout('322dp 第 $page 页');
    }
    await drag.up();
    await tester.pump();
    expect(reader.pageIndex, 500);
    expect(preview, findsNothing);
  });

  for (final position in MangaProgressPosition.values) {
    testWidgets('${position.name} 长标题、四位页码和拖动预览在各宽度字号下保留触区与完整内容', (tester) async {
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final vertical = position != MangaProgressPosition.horizontal;
      final slider = vertical ? rail : progress;
      for (final width in mangaLayoutWidths) {
        for (final scale in mangaLayoutScales) {
          await open(tester, count: 1001, width: width, scale: scale, position: position);
          final reason = '$width dp × $scale';
          expect(find.text(_chapter), findsOneWidget);
          expect(find.text(_book), findsOneWidget);
          for (final tip in ['返回', '章节目录', '添加书签', '阅读设置', '屏幕方向']) {
            final control = find.byTooltip(tip).hitTestable();
            expect(control, findsOneWidget, reason: '$reason $tip');
            final rect = tester.getRect(control);
            expect(rect.width, greaterThanOrEqualTo(48 - 1e-6), reason: '$reason $tip');
            expect(rect.height, greaterThanOrEqualTo(48 - 1e-6), reason: '$reason $tip');
            expect(rect.top, greaterThanOrEqualTo(32));
            expect(rect.bottom, lessThanOrEqualTo(616));
          }
          final before = tester.getRect(slider);
          final drag = await pressMiddle(tester, before);
          await drag.moveTo(pointOnTrack(before, 1000, vertical: vertical));
          await tester.pump();
          expect(find.text('第 1000 / 1001 页'), findsOneWidget, reason: reason);
          expect(tester.getRect(slider), before, reason: reason);
          tester.checkMangaLayout(reason);
          await drag.cancel();
          await tester.pump();
        }
      }
    });

    testWidgets('${position.name} 320×448 及更矮分屏两倍字号拖到四位页码时气泡不裁字', (tester) async {
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final vertical = position != MangaProgressPosition.horizontal;
      for (final height in [448.0, 360.0, 340.0]) {
        await open(tester, count: 1001, height: height, position: position);
        final track = tester.getRect(vertical ? rail : progress);
        final drag = await pressMiddle(tester, track);
        await drag.moveTo(pointOnTrack(track, 1000, vertical: vertical));
        await tester.pump();
        final label = find.descendant(of: preview, matching: find.text('第 1000 / 1001 页'));
        expect(label, findsOneWidget);
        final bubble = tester.getRect(preview);
        final rect = tester.getRect(label);
        expect(rect.isEmpty, isFalse);
        expect(bubble.intersect(rect), rect);
        expect(bubble.top, greaterThanOrEqualTo(32));
        expect(bubble.bottom, lessThanOrEqualTo(tester.getRect(footer).top));
        tester.checkMangaLayout('320×$height dp × 2');
        await drag.cancel();
        await tester.pump();
      }
    });
  }

  for (final (height, top, bottom) in const [
    (340.0, 32.0, 24.0),
    (340.0, 40.0, 32.0),
    (340.0, 48.0, 40.0),
    (340.0, 48.0, 48.0),
    (380.0, 48.0, 48.0),
  ]) {
    testWidgets('320×$height 两倍字号、安全区 $top/$bottom 时按余高显示气泡，端点同步拖动页码', (tester) async {
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      book.value = '$_book $_book';
      await open(tester, count: 1001, height: height, viewPadding: EdgeInsets.only(top: top, bottom: bottom));
      final track = tester.getRect(progress);
      final drag = await tester.startGesture(track.center);
      for (final page in [501, 1000]) {
        if (page != 501) await drag.moveTo(pointOnTrack(track, page, vertical: false));
        await tester.pump();
        final counter = find.descendant(of: footer, matching: find.text('$page'));
        expect(counter, findsOneWidget);
        expect(find.text('$page / 1001'), findsNothing);
        expect(tester.getRect(footer).intersect(tester.getRect(counter)), tester.getRect(counter));
        expect(tester.getRect(progress), track);
        expect(tester.getRect(footer).bottom, lessThanOrEqualTo(height - bottom));
        expect(preview, findsOneWidget);
        expect(find.text('第 $page / 1001 页'), findsOneWidget);
        expect(reader.pageIndex, 0);
        tester.checkMangaLayout('第 $page 页');
      }
      await drag.up();
      await tester.pump();
      expect(reader.pageIndex, 999);
      expect(preview, findsNothing);
    });
  }

  for (final (count, side) in const [(1001, 8.0), (10000, 0.0)]) {
    testWidgets('320×340 两倍字号、左右安全区 $side 的 $count 页横轨省略分行端点，拖动时顶栏同步', (tester) async {
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      book.value = '$_book $_book';
      await open(tester, count: count, height: 340, viewPadding: EdgeInsets.symmetric(horizontal: side, vertical: 48));
      final end = find.descendant(of: footer, matching: find.text('$count'));
      expect(end, findsNothing);
      expect(find.text(book.value), findsOneWidget);
      expect(find.text(_chapter), findsOneWidget);
      expect(find.byTooltip('阅读设置').hitTestable(), findsOneWidget);
      final track = tester.getRect(progress.hitTestable());
      expect(track.height, greaterThanOrEqualTo(kMinInteractiveDimension));
      expect(track.width, greaterThanOrEqualTo(kMinInteractiveDimension * 2));
      tester.checkMangaLayout('初始 $count 页');

      final drag = await tester.startGesture(pointOnTrack(track, 1, vertical: false));
      await tester.pump();
      for (final page in [count ~/ 4 + 1, count ~/ 2 + 1]) {
        await drag.moveTo(pointOnTrack(track, page, vertical: false));
        await tester.pump();
        final counter = tester.getRect(find.text('$page / $count'));
        final bar = tester.getRect(footer);
        expect(counter.top, greaterThanOrEqualTo(48));
        expect(counter.bottom, lessThanOrEqualTo(bar.top));
        expect(bar.bottom, lessThanOrEqualTo(340 - 48));
        expect(bar.intersect(track), track);
        expect(tester.getRect(progress), track);
        expect(end, findsNothing);
        expect(reader.pageIndex, 0);
        tester.checkMangaLayout('拖动第 $page / $count 页');
      }
      await drag.up();
      await tester.pump();
      expect(reader.pageIndex, count ~/ 2);
      tester.checkMangaLayout('提交 $count 页中点');

      tester.view.physicalSize = const Size(320, 380);
      await tester.pump();
      expect(end, findsOneWidget);
      expect(tester.getSize(progress), track.size);
      tester.checkMangaLayout('余高充足时恢复 $count 页端点');
    });
  }

  for (final (control, platform, inset) in const [
    (Slider, TargetPlatform.android, 24.0),
    (CupertinoSlider, TargetPlatform.iOS, 22.0),
    (GlassSlider, TargetPlatform.android, 15.0),
  ]) {
    for (final (height, mode) in const [(300.0, MangaReadingMode.ltr), (340.0, MangaReadingMode.rtl)]) {
      testWidgets('$control 320×$height ${mode.name} 横轨上下边缘均可点按与拖动', (tester) async {
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final ready = campusGlassReady.value;
        addTearDown(() => campusGlassReady.value = ready);
        campusGlassReady.value = control != Slider;
        final spread = height == 340;
        if (spread) reader.preferences = reader.preferences.copyWith(doublePageMode: MangaDoublePageMode.always);
        await open(
          tester,
          count: 1001,
          height: height,
          mode: mode,
          viewPadding: EdgeInsets.symmetric(horizontal: spread ? 32 : 0, vertical: 48),
        );
        expect(find.byType(control), findsOneWidget);
        if (spread) expect(find.byTooltip('双页纠偏'), findsOneWidget);
        final track = tester.getRect(progress.hitTestable());
        expect(track.height, kMinInteractiveDimension);
        expect(track.width, greaterThanOrEqualTo(kMinInteractiveDimension * 2));
        Offset at(int page, double y) {
          final fraction = (page - 1) / 1000;
          final distance = inset + fraction * (track.width - 2 * inset);
          return Offset(mode == MangaReadingMode.rtl ? track.right - distance : track.left + distance, y);
        }

        for (final y in [track.top + .5, track.bottom - .5]) {
          await tester.tapAt(at(251, y));
          await tester.pump();
          expect(reader.pageIndex, 250);
          final drag = await tester.startGesture(at(251, y));
          await tester.pump();
          for (final page in [501, 751]) {
            await drag.moveTo(at(page, y));
            await tester.pump();
            expect(find.text('$page / 1001'), findsOneWidget);
            expect(tester.getRect(progress), track);
            expect(reader.pageIndex, 250);
          }
          await drag.up();
          await tester.pump();
          expect(reader.pageIndex, 750);
          expect(preview, findsNothing);
          tester.checkMangaLayout('$control ${mode.name} y=$y');
        }
        final center = track.center.dy;
        final thumb = await tester.startGesture(at(751, center));
        await tester.pump();
        await thumb.moveTo(at(501, center));
        await tester.pump();
        await thumb.moveTo(at(251, center));
        await tester.pump();
        expect(find.text('251 / 1001'), findsOneWidget);
        expect(reader.pageIndex, 750);
        await thumb.up();
        await tester.pump();
        expect(reader.pageIndex, 250);
        final cancelled = await tester.startGesture(at(251, track.top + .5));
        await tester.pump();
        await cancelled.moveTo(at(751, center));
        await tester.pump();
        expect(find.text('751 / 1001'), findsOneWidget);
        await cancelled.cancel();
        await tester.pump();
        expect(reader.pageIndex, 250);
        expect(find.text('251 / 1001'), findsOneWidget);
      }, variant: TargetPlatformVariant.only(platform));
    }
  }

  testWidgets('320×300 两倍字号、上下安全区各 48 时单行顶栏可横拖，横轨保留完整触区并提交中间页', (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    book.value = '$_book $_book';
    await open(tester, count: 1001, height: 300, viewPadding: const EdgeInsets.symmetric(vertical: 48));
    final back = await tester.checkMangaTarget(find.byTooltip('返回'));
    final title = tester.getRect(find.ancestor(of: find.text(_chapter), matching: find.byType(Scrollable)));
    final bookmark = await tester.checkMangaTarget(find.byTooltip('添加书签'));
    expect(title.height, lessThanOrEqualTo(kMinInteractiveDimension));
    expect(title.top, greaterThanOrEqualTo(48));
    expect(back.center.dy, title.center.dy);
    expect(bookmark.center.dy, title.center.dy);
    final scroll = find.ancestor(of: find.text(_chapter), matching: find.byType(Scrollable));
    expect(find.descendant(of: scroll, matching: find.text(book.value)), findsOneWidget);
    final position = tester.state<ScrollableState>(scroll).position;
    expect(position.axis, Axis.horizontal);
    expect(position.maxScrollExtent, greaterThan(0));
    position.jumpTo(position.maxScrollExtent);
    await tester.pump();
    expect(tester.getRect(find.text(_chapter)).right, closeTo(tester.getRect(scroll).right, .5));
    tester.checkMangaLayout('320×300 横拖至章名末尾');

    final track = tester.getRect(progress.hitTestable());
    expect(track.height, greaterThanOrEqualTo(kMinInteractiveDimension));
    expect(track.width, greaterThanOrEqualTo(kMinInteractiveDimension * 2));
    final bar = tester.getRect(footer);
    expect(bar.top, greaterThanOrEqualTo(title.bottom));
    expect(bar.bottom, lessThanOrEqualTo(300 - 48));
    expect(bar.intersect(track), track);
    final drag = await tester.startGesture(pointOnTrack(track, 1, vertical: false));
    await tester.pump();
    for (final page in [1000, 501]) {
      await drag.moveTo(pointOnTrack(track, page, vertical: false));
      await tester.pump();
      final counter = tester.getRect(find.text('$page / 1001'));
      expect(tester.getRect(scroll).intersect(counter), counter);
      expect(tester.getRect(progress), track);
      expect(reader.pageIndex, 0);
      tester.checkMangaLayout('320×300 横轨拖动第 $page 页');
    }
    await drag.up();
    await tester.pump();
    expect(reader.pageIndex, 500);
    expect(preview, findsNothing);
    tester.checkMangaLayout('320×300 提交中间页');
  });

  testWidgets('320×340 两倍字号、上下安全区各 48 左右各 32 时双页七按钮单行横滚，不挤压横轨', (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    book.value = '$_book $_book';
    reader.preferences = reader.preferences.copyWith(doublePageMode: MangaDoublePageMode.always);
    await open(tester, count: 1001, height: 340, viewPadding: const EdgeInsets.symmetric(horizontal: 32, vertical: 48));
    final track = tester.getRect(progress.hitTestable());
    expect(track.height, greaterThanOrEqualTo(kMinInteractiveDimension));
    expect(track.width, greaterThanOrEqualTo(kMinInteractiveDimension * 2));
    final bar = tester.getRect(footer);
    expect(bar.bottom, lessThanOrEqualTo(340 - 48));
    expect(bar.intersect(track), track);
    final scroll = find.ancestor(of: find.byTooltip('阅读设置'), matching: find.byType(Scrollable));
    final position = tester.state<ScrollableState>(scroll).position;
    expect(position.axis, Axis.horizontal);
    expect(position.maxScrollExtent, greaterThan(0));
    final row = tester.getRect(scroll);
    expect(row.height, kMinInteractiveDimension);
    expect(row.top, greaterThanOrEqualTo(track.bottom));
    for (final tip in ['章节目录', '阅读模式', '屏幕方向', '自动裁边', '双页纠偏', '自动滚动', '阅读设置']) {
      final button = find.byWidgetPredicate((w) => w is IconButton && w.tooltip == tip);
      expect(tester.widget<IconButton>(button).onPressed, isNotNull, reason: tip);
      final rect = await tester.checkMangaTarget(button);
      expect(rect.shortestSide, greaterThanOrEqualTo(kMinInteractiveDimension), reason: tip);
      expect(rect.center.dy, row.center.dy, reason: tip);
      expect(row.intersect(rect), rect, reason: tip);
      expect(tester.getRect(progress), track);
      tester.checkMangaLayout('320×340 双页 $tip');
    }
    expect(position.pixels, greaterThan(0));
    final drag = await tester.startGesture(pointOnTrack(track, 1, vertical: false));
    await tester.pump();
    await drag.moveTo(track.center);
    await tester.pump();
    expect(find.text('501 / 1001'), findsOneWidget);
    expect(tester.getRect(progress), track);
    expect(reader.pageIndex, 0);
    tester.checkMangaLayout('320×340 双页中点预览');
    await drag.up();
    await tester.pump();
    expect(reader.pageIndex, 500);
    tester.checkMangaLayout('320×340 双页提交中间页');
  });

  testWidgets('书名和章名的 Unicode 硬换行合并为空格，紧凑顶栏各占一行并保留底栏', (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    book.value = List.filled(5, '星\u2028云\u2029列\u0085车\u000B出\u000C发').join('\r\n');
    final chapter = List.filled(5, '旅\u0085途\u2028终\u2029章\u000C上\u000B篇').join('\r\n');
    await open(tester, count: 1001, height: 340, chapter: chapter);
    for (final title in ['星 云 列 车 出 发', '旅 途 终 章 上 篇']) {
      final normalized = List.filled(5, title).join(' ');
      final label = find.text(normalized);
      expect(label, findsOneWidget);
      final style = tester.widget<Text>(label).style;
      final lineHeight = campusTextHeight(tester.element(label), normalized, style: style);
      expect(tester.getSize(label).height, closeTo(lineHeight, .5));
      expect(find.ancestor(of: label, matching: find.byType(Scrollable)), findsOneWidget);
    }
    expect(progress.hitTestable(), findsOneWidget);
    expect(find.byTooltip('阅读设置').hitTestable(), findsOneWidget);
    expect(tester.getRect(footer).bottom, lessThanOrEqualTo(340 - 24));
    tester.checkMangaLayout('Unicode 硬换行');
  });

  for (final side in [MangaProgressPosition.verticalLeft, MangaProgressPosition.verticalRight]) {
    testWidgets('${side.name} Maple 两倍字号连续跨十、百、千位，底栏和竖轨始终不动', (tester) async {
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await open(tester, count: 1001, width: 600, height: 640, position: side);
      final track = tester.getRect(rail);
      final bar = tester.getRect(footer);
      expect(MediaQuery.textScalerOf(tester.element(footer)).scale(14), 28);
      final firstHeight = tester.getSize(find.text('1 / 1001')).height;
      final drag = await pressMiddle(tester, track);
      for (final page in [9, 10, 99, 100, 999, 1000]) {
        await drag.moveTo(pointOnTrack(track, page, vertical: true));
        await tester.pump();
        expect(find.text('第 $page / 1001 页'), findsOneWidget);
        final counter = find.descendant(of: footer, matching: find.text('$page / 1001'));
        expect(counter, findsOneWidget);
        expect(tester.getSize(counter).height, firstHeight);
        expect(tester.getRect(rail), track, reason: '第 $page 页');
        expect(tester.getRect(footer), bar, reason: '第 $page 页');
        tester.checkMangaLayout('600×640 dp 第 $page 页');
      }
      await drag.up();
      await tester.pump();
      expect(reader.pageIndex, 999);
      expect(tester.getRect(rail), track);
      expect(tester.getRect(footer), bar);
    });

    testWidgets('${side.name} 320dp 两倍字号的四位页码预览与滑轨、拇指间隔至少 48dp', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.systemGestureInsets = const FakeViewPadding(left: 20, right: 28);
      addTearDown(tester.view.reset);
      await open(tester, count: 9999, position: side);
      final track = tester.getRect(rail);
      expect(track.width, greaterThanOrEqualTo(kMinInteractiveDimension));
      final drag = await tester.startGesture(track.center);
      await drag.moveTo(track.bottomCenter - const Offset(0, 24));
      await tester.pump();
      final bubble = tester.getRect(preview);
      expect(tester.getRect(rail), track);
      expect(bubble.isEmpty, isFalse);
      expect(bubble.left, greaterThanOrEqualTo(0));
      expect(bubble.right, lessThanOrEqualTo(320));
      expect(bubble.overlaps(track), isFalse);
      final gap = side == MangaProgressPosition.verticalLeft ? bubble.left - track.right : track.left - bubble.right;
      expect(gap, greaterThanOrEqualTo(kMinInteractiveDimension));
      tester.checkMangaLayout('${side.name} 320dp × 2');
      await drag.cancel();
      await tester.pump();
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('横屏高度受限时仍可横拖读完长章名，系统栏与进度条互不遮挡', (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    for (final position in MangaProgressPosition.values) {
      await open(tester, count: 1001, width: 568, height: 320, position: position);
      final scroll = find.ancestor(of: find.text(_chapter), matching: find.byType(Scrollable));
      final offset = tester.state<ScrollableState>(scroll).position;
      expect(offset.maxScrollExtent, greaterThan(0));
      offset.jumpTo(offset.maxScrollExtent);
      await tester.pump();
      expect(tester.getRect(find.text(_chapter)).right, lessThanOrEqualTo(tester.getRect(scroll).right + .5));
      await tester.checkMangaTarget(find.byTooltip('阅读设置'));
      expect(find.byTooltip('返回').hitTestable(), findsOneWidget);
      expect(progress.hitTestable(), findsOneWidget);
      tester.checkMangaLayout('${position.name} 568×320 dp');
    }
  });

  testWidgets('八套配色的玻璃栏书名、章名、页码和拖动气泡在黑白原画与最强微面光下满足 AA', (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    for (final palette in [...CampusPalette.values, ...CampusPalette.darkValues]) {
      await open(tester, count: 1001, palette: palette);
      final track = tester.getRect(progress);
      final drag = await pressMiddle(tester, track);
      await drag.moveTo(pointOnTrack(track, 751, vertical: false));
      await tester.pump();
      const bubbleText = '第 751 / 1001 页';
      expect(find.descendant(of: preview, matching: find.text(bubbleText)), findsOneWidget);
      final glass = campusLightGlassSpec(palette, CampusGlassRole.overlay, CampusGlassTier.full, floating: true);
      final sheen = palette.isDark ? glass.sheen!.$1 : glass.sheen!.$3;
      for (final image in [Colors.white, Colors.black]) {
        final background = Color.alphaBlend(sheen, Color.alphaBlend(glass.fill, image));
        final base = Color(background.toARGB32()).computeLuminance();
        for (final value in [_book, _chapter, '751', '1001', bubbleText]) {
          final ink = tester.widget<Text>(find.text(value)).style!.color!.computeLuminance();
          final contrast = (math.max(ink, base) + .05) / (math.min(ink, base) + .05);
          expect(contrast, greaterThanOrEqualTo(4.5), reason: '${palette.id} ${palette.brightness} $value');
        }
      }
      await drag.cancel();
      await tester.pump();
    }
  });
}
