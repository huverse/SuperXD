import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/theme/campus_glass_material.dart';
import 'package:superxd/theme/campus_glass_surface.dart';
import 'package:superxd/theme/campus_glass_tier.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_smart_reach.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/theme/glass_panel.dart';
import 'package:superxd/theme/native_glass.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_controller.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_overlay.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_page.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_painter.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_settings_sheet.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_viewport.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

import 'form_layout_support.dart';
import 'manga_reader_ui_test.dart' show ReaderAwake, ReaderDisplay, ReaderWorkspace, settleReader, verifyStationaryReader, waitForReaderClose;
import 'manga_ui_support.dart';
import 'toolbox_test_support.dart';

const _phone = Size(360, 800);
const _wide = Size(840, 900);
const _boundary = ValueKey('m4-reader-sample');
final _viewport = find.byType(MangaReaderViewport);
final _hud = find.byType(MangaReaderOverlay);
final _panel = find.byType(CampusSheetPanel);
Finder _key(String id) => find.byKey(ValueKey('manga-reader-$id'));
Finder _row(int n) => _key('chapter-${10000 + n}');
Finder get _rail => find.ancestor(of: _key('progress'), matching: find.byType(RotatedBox));
MangaReaderPainter _painter(WidgetTester tester) =>
    tester.widget<CustomPaint>(find.byKey(const ValueKey('reader-canvas'))).painter! as MangaReaderPainter;

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.tap(target.hitTestable());
  await settleReader(tester);
}

Future<Color> _pixel(WidgetTester tester, Offset point) async {
  final surface = tester.renderObject<RenderRepaintBoundary>(find.byKey(_boundary));
  return (await tester.runAsync(() async {
    final image = await surface.toImage(pixelRatio: 2);
    try {
      final data = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
      final offset = ((point.dy * 2).floor() * image.width + (point.dx * 2).floor()) * 4;
      return Color.fromARGB(255, data.getUint8(offset), data.getUint8(offset + 1), data.getUint8(offset + 2));
    } finally {
      image.dispose();
    }
  }))!;
}

void main() {
  late ReaderWorkspace workspace;
  late MangaService service;
  late ReaderAwake awake;
  late MangaReaderController reader;
  var loaded = false;
  setUp(() {
    workspace = ReaderWorkspace();
    service = MangaService(workspace: workspace, publisher: FakePublisher());
    final original = wakelockPlusPlatformInstance;
    awake = ReaderAwake();
    wakelockPlusPlatformInstance = awake;
    addTearDown(() {
      wakelockPlusPlatformInstance = original;
      service.dispose();
    });
  });

  Future<void> open(
    WidgetTester tester, {
    Size size = _phone,
    double scale = 1,
    int chapter = 1,
    Rect? hinge,
    bool reduced = false,
    EdgeInsets safe = EdgeInsets.zero,
  }) async {
    if (!loaded) {
      await loadCampusFonts(tester);
      loaded = true;
    }
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    if (hinge != null) {
      tester.view.displayFeatures = [
        ui.DisplayFeature(
          bounds: hinge,
          type: hinge.width == 0 ? ui.DisplayFeatureType.fold : ui.DisplayFeatureType.hinge,
          state: ui.DisplayFeatureState.postureFlat,
        ),
      ];
    }
    final runtime = ToolboxRuntime(catalog: (_) => const [], displayOrientation: ReaderDisplay());
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: TextScaler.linear(scale),
          viewPadding: safe,
          disableAnimations: reduced,
        ),
        child: RepaintBoundary(key: _boundary, child: child),
      ),
      home: MangaReaderPage(runtime: runtime, service: service, chapterId: chapter),
    ));
    await settleReader(tester);
    reader = tester.widget<MangaReaderViewport>(_viewport).controller;
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pump(kDoubleTapMinTime);
    await tester.pumpWidget(const SizedBox());
    await waitForReaderClose(tester, reader);
  }

  test('阅读器无握姿入口，保留独立隐身保护', () {
    final files = Directory('lib/toolbox/manga/reader').listSync().whereType<File>();
    for (final file in files) {
      expect(file.readAsStringSync(), isNot(contains('CampusSmartReach')), reason: file.path);
    }
    expect(File('lib/toolbox/manga/reader/manga_reader_page.dart').readAsStringSync(), contains('CampusPrivacyGuard('));
  });

  testWidgets('鸿蒙宽屏竖轨随三种握姿各推进 600ms，每帧玻璃栏与竖轨均零位移', (tester) async {
    debugCampusOsOverride = CampusOs.ohos;
    debugCampusOhosOverride = true;
    addTearDown(() {
      CampusSmartReach.resetForTest();
      debugCampusOsOverride = null;
      debugCampusOhosOverride = null;
    });
    workspace.prefs = workspace.prefs.copyWith(progressPosition: MangaProgressPosition.verticalRight);
    await open(tester, size: _wide);
    await verifyStationaryReader(tester);
    await close(tester);
  });

  test('八套配色、黑白原画与三档材质下的文字、图标和描边对比度', () {
    double ratio(Color ink, Color base) {
      final a = Color(Color.alphaBlend(ink, base).toARGB32()).computeLuminance() + .05;
      final b = Color(base.toARGB32()).computeLuminance() + .05;
      return a > b ? a / b : b / a;
    }

    final palettes = [...CampusPalette.values, ...CampusPalette.darkValues];
    expect(palettes, hasLength(8));
    for (final p in palettes) {
      for (final tier in CampusGlassTier.values) {
        final spec = campusLightGlassSpec(p, CampusGlassRole.overlay, tier, floating: true);
        for (final paper in [Colors.white, Colors.black]) {
          final reason = '${p.label} ${p.brightness} $tier $paper';
          // 实色直接铺 surface。满档取对文字最不利的微面光端点。
          var base = tier == CampusGlassTier.solid ? p.surface : Color.alphaBlend(spec.fill, paper);
          if (spec.sheen case final sheen?) base = Color.alphaBlend(p.isDark ? sheen.$1 : sheen.$3, base);
          expect(ratio(p.onSurface, base), greaterThanOrEqualTo(4.5), reason: '$reason 书名、章名、页码、气泡');
          expect(ratio(p.onSurfaceVariant, base), greaterThanOrEqualTo(3), reason: '$reason 图标和滑轨描边');
          expect(ratio(p.accentText, p.surfaceSelected), greaterThanOrEqualTo(3), reason: '$reason 书签和开关');
          if (tier == CampusGlassTier.solid) {
            expect(ratio(p.outline, base), greaterThanOrEqualTo(3), reason: '$reason 未读段');
          }
        }
      }
    }
    expect(ratio(Colors.black, const Color(0xFF777777)), closeTo(4.69, .001));
  });

  void thousand() {
    workspace
      ..chapterCount = 1000
      ..chapterIdBase = 10000
      ..duplicateNumber = 701
      ..pageCount = 20;
  }

  testWidgets('千章第 700 话首窗锚定，同号邻章双向可达，越过六百行后回滚与倒序', (tester) async {
    thousand();
    await open(tester, chapter: 10700);
    final gate = workspace.windowGate = Completer<void>();
    await tester.tap(find.byTooltip('章节目录'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(workspace.ranks, [(10700, false)]);
    expect(workspace.windows, [(679, 60, false)]);
    gate.complete();
    await tester.pump();
    await tester.pump();
    final list = find.descendant(of: _panel, matching: find.byType(CustomScrollView));
    final rect = tester.getRect(list);
    void checkCurrent() {
      expect(_row(700).hitTestable(), findsOneWidget);
      expect(tester.getTopLeft(_row(700)).dy, closeTo(rect.top + rect.height / 3, 1));
      expect(tester.widget<Semantics>(_row(700)).properties.selected, isTrue);
      expect(tester.getSize(_row(700)).height, greaterThanOrEqualTo(48));
      expect(_row(699).hitTestable(), findsOneWidget);
      expect(_row(701).hitTestable(), findsOneWidget);
    }
    checkCurrent();
    expect(tester.widget<DotSeparatedText>(find.descendant(of: _row(700), matching: find.byType(DotSeparatedText))).text,
        '甲组 · 读到第12页');
    expect(tester.widget<Semantics>(_row(699)).properties.label, '已读');
    expect(tester.widget<Semantics>(_row(701)).properties.label, '未读');
    final scrollable = find.descendant(of: list, matching: find.byType(Scrollable));
    Future<void> end(bool before) async {
      final pos = tester.state<ScrollableState>(scrollable).position;
      pos.jumpTo(before ? pos.minScrollExtent : pos.maxScrollExtent);
      await tester.pumpAndSettle();
    }

    await end(false);
    expect(workspace.windows.last, (738, 61, false));
    await end(true);
    expect(workspace.windows.last, (619, 61, false));
    for (var i = 0; i < 16 && workspace.windows.last.$1 > 0; i++) {
      await end(true);
    }
    expect(workspace.windows.last.$1, 0);
    await end(true);
    expect(_row(1).hitTestable(), findsOneWidget);
    final reads = workspace.windows.length;
    for (var i = 0; i < 14 && workspace.windows.length == reads; i++) {
      await end(false);
    }
    expect(workspace.windows.length, greaterThan(reads));
    expect(workspace.windows.every((w) => w.$2 <= 61), isTrue);
    await _tap(tester, find.byTooltip('回到当前'));
    checkCurrent();
    final pending = workspace.rankGate = Completer<void>();
    await tester.tap(find.byTooltip('倒序'));
    await tester.pump();
    expect(tester.getRect(list), rect);
    expect(_row(701).hitTestable(), findsNothing);
    pending.complete();
    await settleReader(tester);
    expect(workspace.windows.last, (280, 60, true));
    checkCurrent();
    expect(tester.getCenter(_row(699)).dy, greaterThan(tester.getCenter(_row(701)).dy));
    await close(tester);
  });

  testWidgets('首尾夹紧，错位重定位，旧排位不能覆盖当前目录', (tester) async {
    thousand();
    workspace.staleWindow = true;
    await open(tester, chapter: 11000);
    await _tap(tester, find.byTooltip('章节目录'));
    expect(workspace.ranks, hasLength(2));
    expect(_row(1000).hitTestable(), findsOneWidget);
    final rank = workspace.rankGate = Completer<void>();
    await tester.tap(find.byTooltip('倒序'));
    await tester.pump();
    await _tap(tester, find.byTooltip('正序'));
    rank.complete();
    await settleReader(tester);
    expect(workspace.windows.last, (940, 60, false));
    await _tap(tester, find.byTooltip('倒序'));
    expect(workspace.windows.last, (0, 60, true));
    expect(_row(1000).hitTestable(), findsOneWidget);
    await _tap(tester, _row(999));
    expect(reader.session!.chapter.id, 10999);
    await close(tester);
  });

  testWidgets('恢复换代关闭旧目录，迟到窗口、裁边防抖与旧锚点均失效', (tester) async {
    thousand();
    await open(tester, chapter: 11000);
    await _tap(tester, find.byTooltip('章节目录'));
    expect(_row(999).hitTestable(), findsOneWidget);
    final window = workspace.windowGate = Completer<void>();
    await tester.tap(find.byTooltip('回到当前'));
    await tester.pump();
    await reader.updatePreferences(reader.preferences.copyWith(cropBorders: true));
    final restored = workspace.prefs = workspace.prefs.copyWith(grayscale: true);
    final writes = workspace.commits.length;
    service.refresh(restored: true);
    await tester.pump();
    window.complete();
    await settleReader(tester);
    expect(_panel, findsNothing);
    expect(_viewport, findsNothing);
    expect(_row(999), findsNothing);
    await reader.updatePreferences(reader.preferences.copyWith(cropBorders: true));
    await reader.openChapter(10999);
    await tester.pump(const Duration(seconds: 3));
    expect(workspace.opened, [11000]);
    expect(workspace.prefs, same(restored));
    expect(workspace.commits, hasLength(writes));
    await close(tester);
  });

  testWidgets('选章交接期间恢复，迟到章节只归还且新会话按恢复偏好写进度', (tester) async {
    thousand();
    await open(tester, chapter: 11000);
    await _tap(tester, find.byTooltip('章节目录'));
    final check = workspace.chapterChecks[10999] = Completer<void>();
    await tester.tap(_row(999));
    await tester.pump();
    expect(workspace.opened.last, 10999);
    workspace.prefs = workspace.prefs.copyWith(grayscale: true);
    service.refresh(restored: true);
    check.complete();
    await settleReader(tester);
    await close(tester);
    expect(workspace.releasedChapters, unorderedEquals([11000, 10999]));
    expect(workspace.commits.any((c) => c.chapterId == 10999), isFalse);
    await open(tester, chapter: 10999);
    expect(reader.preferences.grayscale, isTrue);
    reader.jumpToPage(3);
    await settleReader(tester);
    await reader.flushProgress();
    expect(workspace.commits.last.chapterId, 10999);
    expect(workspace.commits.last.anchor.pageIndex, 3);
    await close(tester);
  });

  testWidgets('千章倒序插入第 1001 话，向前补页重排可见章且不漏第 721 话', (tester) async {
    thousand();
    await open(tester, chapter: 10700);
    await _tap(tester, find.byTooltip('章节目录'));
    await _tap(tester, find.byTooltip('倒序'));
    expect(workspace.windows.last, (280, 60, true));
    workspace.chapterCount++;
    service.refresh();
    final list = find.descendant(of: _panel, matching: find.byType(CustomScrollView));
    final scroll = find.descendant(of: list, matching: find.byType(Scrollable));
    final pos = tester.state<ScrollableState>(scroll).position;
    pos.jumpTo(pos.minScrollExtent);
    await tester.pumpAndSettle();
    expect(workspace.windows, contains((220, 61, true)));
    expect(workspace.ranks.last.$1, inInclusiveRange(10715, 10720));
    pos.jumpTo(pos.pixels - tester.getSize(_row(720)).height * 2.5);
    await tester.pumpAndSettle();
    for (final n in [720, 721, 722]) {
      expect(_row(n).hitTestable(), findsOneWidget);
    }
    expect(tester.getCenter(_row(721)).dy, lessThan(tester.getCenter(_row(720)).dy));
    await close(tester);
  });

  testWidgets('千章正序中段插入同号章后，向后补页不按旧总数截断且末章可达', (tester) async {
    thousand();
    await open(tester, chapter: 10700);
    await _tap(tester, find.byTooltip('章节目录'));
    expect(workspace.windows.last, (679, 60, false));
    workspace.insertedChapterNumber = 750;
    final list = find.descendant(of: _panel, matching: find.byType(CustomScrollView));
    final scroll = find.descendant(of: list, matching: find.byType(Scrollable));
    for (var i = 0; i < 12 && _row(1000).hitTestable().evaluate().isEmpty; i++) {
      final pos = tester.state<ScrollableState>(scroll).position;
      pos.jumpTo(pos.maxScrollExtent);
      await tester.pumpAndSettle();
    }
    expect(_row(1000).hitTestable(), findsOneWidget);
    expect(workspace.windows.every((w) => w.$2 <= 61), isTrue);
    await close(tester);
  });

  for (final side in [MangaProgressPosition.verticalLeft, MangaProgressPosition.verticalRight]) {
    testWidgets('${side.name} 宽屏双页四位页码 1.3 倍字号仍保持 640dp 单行', (tester) async {
      workspace
        ..pageCount = 1234
        ..prefs = workspace.prefs.copyWith(doublePageMode: MangaDoublePageMode.always, progressPosition: side);
      await open(tester, size: _wide, scale: 1.3);
      expect(_rail, findsOneWidget);
      expect(find.byTooltip('双页纠偏'), findsOneWidget);
      expect(tester.getSize(_key('footer')), const Size(640, 52));
      await close(tester);
    });
  }

  testWidgets('画布单击延迟派发前滑轨跳到第六页，不再额外翻页', (tester) async {
    await open(tester);
    final rail = tester.getRect(_key('progress'));
    await tester.tapAt(const Offset(330, 400));
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tapAt(Offset(rail.left + 24 + (rail.width - 48) * 5 / 6, rail.center.dy));
    await tester.pump();
    expect(reader.pageIndex, 5);
    await tester.pump(kDoubleTapTimeout);
    await settleReader(tester);
    expect(reader.pageIndex, 5);
    expect(workspace.commits.where((c) => c.completed), isEmpty);
    await close(tester);
  });

  testWidgets('360×20000 条漫续读瓦片失败，保留原图锚点原地重试且不完读', (tester) async {
    workspace
      ..prefs = workspace.prefs.copyWith(mode: MangaReadingMode.webtoon)
      ..pageCount = 2
      ..probe = const MangaReaderPageProbe(width: 360, height: 20000)
      ..delayedPartner = Future.value(const MangaReaderPageProbe(width: 360, height: 900))
      ..anchor = const MangaChapterAnchor(pageIndex: 0, revision: 'revision-1', sequence: 1, y: .07)
      ..decodeFailures.add(0);
    await open(tester);
    void checkPosition() {
      expect(reader.pageIndex, 0);
      final page = _painter(tester).pages.first;
      expect(page.bounds.top, closeTo(-1000, .01));
      expect(page.bounds.height, 20000);
      expect(workspace.commits.where((c) => c.completed), isEmpty);
    }
    checkPosition();
    expect(find.text('重新加载').hitTestable(), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    checkPosition();
    workspace.decodeFailures.clear();
    await tester.tap(find.text('重新加载'));
    await tester.pump(kDoubleTapTimeout);
    await settleReader(tester);
    checkPosition();
    expect(reader.pageFailed(0), isFalse);
    await close(tester);
    expect(workspace.commits.last.anchor.y, closeTo(.07, .0001));
    expect(workspace.commits.where((c) => c.completed), isEmpty);
  });

  testWidgets('长图重试等待探图期间反向滚动并再次失败，仍停留在首图原地重试且零完读', (tester) async {
    workspace
      ..prefs = workspace.prefs.copyWith(mode: MangaReadingMode.webtoon)
      ..pageCount = 2
      ..probe = const MangaReaderPageProbe(width: 360, height: 20000)
      ..delayedPartner = Future.value(const MangaReaderPageProbe(width: 360, height: 700))
      ..anchor = const MangaChapterAnchor(pageIndex: 0, revision: 'revision-1', sequence: 1, y: .07)
      ..decodeFailures.add(0);
    await open(tester);
    expect(find.text('重新加载').hitTestable(), findsOneWidget);
    final gate = workspace.pageOpenGate = Completer<void>();
    workspace.pageError = Exception('reprobe failed');
    await tester.tap(find.text('重新加载'));
    await tester.pump(kDoubleTapTimeout);
    await tester.pump();
    // 确认已进入重新探图并挂起在 gate 上，此时再反向滚动画面 100dp。
    expect(workspace.pageOpenGate, isNull);
    expect(reader.pageFailed(0), isFalse);
    await tester.sendEventToBinding(PointerScrollEvent(
      position: tester.getCenter(_viewport),
      scrollDelta: const Offset(0, -100),
    ));
    await tester.pump();
    gate.complete();
    await settleReader(tester);
    expect(reader.pageIndex, 0);
    expect(reader.pageFailed(0), isTrue);
    expect(find.text('重新加载').hitTestable(), findsOneWidget);
    expect(workspace.commits.where((c) => c.completed), isEmpty);
    await close(tester);
    expect(workspace.commits.where((c) => c.completed), isEmpty);
  });

  for (final (size, safe) in const [
    (_phone, EdgeInsets.only(top: 32, bottom: 24)),
    (Size(320, 740), EdgeInsets.only(top: 32, bottom: 24)),
    (Size(360, 395), EdgeInsets.fromLTRB(12, 24, 12, 16)),
    (Size(800, 360), EdgeInsets.symmetric(vertical: 12)),
    (_wide, EdgeInsets.zero),
  ]) {
    for (final scale in [1.0, 1.3]) {
      testWidgets('$size × $scale 栏高、触区、横滚与跨位进度稳定', (tester) async {
        workspace.pageCount = 1234;
        if (size.height == 395) workspace.prefs = workspace.prefs.copyWith(doublePageMode: MangaDoublePageMode.always);
        await open(tester, size: size, safe: safe, scale: scale);
        final header = tester.getRect(_key('header'));
        final footer = tester.getRect(_key('footer'));
        final track = tester.getRect(_key('progress'));
        expect(header.center.dx, size.width / 2);
        expect(header.width, footer.width);
        expect(header.top, safe.top + 8);
        expect(footer.bottom, size.height - safe.bottom - 8);
        expect(header.height, closeTo(52, 2));
        expect(footer.height, closeTo(size.width >= 800 ? 52 : 100, 2));
        expect(header.width, size.width >= 800 ? 640 : size.width - 16 - safe.horizontal);
        expect(track.width, greaterThanOrEqualTo(96));
        expect(track.height, 48);
        expect(find.descendant(of: _key('header'), matching: find.byTooltip('章节目录')), findsNothing);
        final buttons = find.descendant(of: _hud, matching: find.byType(IconButton));
        final rects = <Rect>[track];
        for (final element in buttons.evaluate()) {
          final button = find.byElementPredicate((e) => e == element);
          final r = tester.getRect(button);
          expect(r.shortestSide, greaterThanOrEqualTo(48 - 1e-6));
          expect(rects.any((other) => other.deflate(.001).overlaps(r)), isFalse, reason: '$r $rects');
          rects.add(r);
        }
        expect(rects.length, size.height == 395 ? 12 : 11);
        if (size.height == 395) {
          final scroller = find.ancestor(of: find.byTooltip('阅读设置'), matching: find.byType(Scrollable));
          expect(tester.state<ScrollableState>(scroller).position.maxScrollExtent, greaterThan(0));
          await tester.checkMangaTarget(find.byTooltip('阅读设置'));
          await tester.checkMangaTarget(find.byTooltip('章节目录'));
        }
        await tester.tapAt(header.topCenter + const Offset(0, 1));
        await tester.pump(const Duration(milliseconds: 400));
        expect(reader.overlayVisible, isTrue);
        expect(reader.pageIndex, 0);
        final drag = await tester.startGesture(track.center);
        for (final page in [9, 10, 99, 100, 999, 1000]) {
          final x = track.left + 24 + (track.width - 48) * (page - 1) / 1233;
          await drag.moveTo(Offset(x, track.center.dy));
          await tester.pump();
          expect(find.text('$page'), findsOneWidget);
          expect(tester.getRect(_key('header')), header);
          expect(tester.getRect(_key('footer')), footer);
          expect(tester.getRect(_key('progress')), track);
        }
        tester.checkMangaLayout('$size × $scale');
        await drag.cancel();
        await tester.pump();
        expect(reader.pageIndex, 0);
        await close(tester);
      });
    }
  }

  for (final (size, hinge, split) in const [
    (_wide, Rect.fromLTWH(404, 0, 32, 900), true),
    (_wide, Rect.fromLTWH(420, 0, 0, 900), true),
    (Size(760, 800), Rect.fromLTWH(310, 0, 32, 800), false),
    (Size(760, 800), Rect.fromLTWH(312, 0, 32, 800), true),
  ]) {
    testWidgets('$size 竖折痕 $hinge 拆栏、预览、转场与双页绘制互不跨线', (tester) async {
      workspace.prefs = workspace.prefs.copyWith(doublePageMode: MangaDoublePageMode.wide, doublePageCoverAlone: false);
      workspace.pageCount = 2;
      workspace.offline.addAll([1, 2]);
      await open(tester, size: size, hinge: hinge);
      expect(_painter(tester).pages, hasLength(2));
      expect(_key('footer-right'), split ? findsOneWidget : findsNothing);
      expect(_key('header-right'), split ? findsOneWidget : findsNothing);
      expect(tester.getSize(_key('footer')).height, split ? 52 : 100);
      expect(find.byTooltip('双页纠偏'), findsOneWidget);
      void clearOfHinge() {
        final controls = find.byWidgetPredicate((w) => w is CampusOverlayGlass || w is IconButton || w is Text || w is ButtonStyleButton);
        for (final element in controls.evaluate()) {
          final box = element.renderObject! as RenderBox;
          final rect = box.localToGlobal(Offset.zero) & box.size;
          expect(rect.right <= hinge.left || rect.left >= hinge.right, isTrue, reason: '${element.widget} $rect');
        }
      }
      clearOfHinge();
      await _tap(tester, find.byTooltip('阅读模式'));
      expect(find.text('从左到右'), findsOneWidget);
      clearOfHinge();
      await tester.tapAt(const Offset(30, 200));
      await settleReader(tester);
      expect(find.text('从左到右'), findsNothing);
      await _tap(tester, find.byTooltip('添加书签'));
      expect(find.text('已添加书签'), findsOneWidget);
      final toast = tester.getRect(find.text('已添加书签'));
      expect(toast.center.dx, closeTo(hinge.left / 2, 1));
      clearOfHinge();
      await _tap(tester, find.text('已添加书签'));
      await _tap(tester, find.byTooltip('章节目录'));
      clearOfHinge();
      await _tap(tester, find.byTooltip('关闭'));
      final scrub = await tester.startGesture(tester.getCenter(_key('progress')));
      await tester.pump();
      final bubble = tester.getRect(_key('scrub-preview'));
      expect(bubble.center.dx, closeTo(split ? hinge.left / 2 : (size.width + hinge.right) / 2, .5));
      clearOfHinge();
      await scrub.cancel();
      await tester.pump();
      final drag = await tester.startGesture(const Offset(230, 370));
      await drag.moveBy(const Offset(-160, 0));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      clearOfHinge();
      expect(_painter(tester).dragOffset.dx, -48);
      expect(await _pixel(tester, Offset(hinge.left - 8, 400)), Colors.black);
      expect(await _pixel(tester, Offset(hinge.right + 8, 400)), const Color(0xff00ff00));
      await drag.cancel();
      await settleReader(tester);
      reader.step(true);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      clearOfHinge();
      await settleReader(tester);
      expect(tester.getTopLeft(find.text('已读完')).dx, greaterThanOrEqualTo(hinge.right));
      expect(find.byIcon(CampusIcons.download), findsNWidgets(2));
      clearOfHinge();
      await close(tester);
    });
  }

  for (final side in [MangaProgressPosition.verticalLeft, MangaProgressPosition.verticalRight]) {
    testWidgets('$side 竖轨贴底，避开手势区，取消和矮窗降级不覆盖偏好', (tester) async {
      tester.view.systemGestureInsets = const FakeViewPadding(left: 0, right: 28);
      workspace.prefs = workspace.prefs.copyWith(progressPosition: side);
      await open(tester);
      final rail = tester.getRect(_rail);
      final bottom = tester.getRect(_key('footer')).top - 8;
      final free = bottom - tester.getRect(_key('header')).bottom - 8;
      expect(rail.bottom, closeTo(bottom, .01));
      expect(rail.height, closeTo(free * .65, .01));
      expect(side == MangaProgressPosition.verticalLeft ? rail.left : 360 - rail.right,
          side == MangaProgressPosition.verticalLeft ? 24 : 36);
      final drag = await tester.startGesture(rail.center);
      await drag.moveBy(const Offset(0, 100));
      await tester.pump();
      expect(_key('scrub-preview'), findsOneWidget);
      await drag.cancel();
      await tester.pump();
      expect(reader.pageIndex, 0);
      tester.view.physicalSize = const Size(320, 248);
      await tester.pump();
      expect(_rail, findsNothing);
      expect(tester.getSize(_key('progress')).width, greaterThanOrEqualTo(96));
      expect(reader.preferences.progressPosition, side);
      tester.view.physicalSize = _phone;
      await tester.pump();
      expect(tester.getRect(_rail), rail);
      await close(tester);
    });
  }

  for (final mode in [MangaReadingMode.ltr, MangaReadingMode.rtl, MangaReadingMode.vertical]) {
    testWidgets('$mode 分页跟手仅改绘制，取消、二指及跳页作废，超过阈值只翻一组', (tester) async {
      workspace.prefs = workspace.prefs.copyWith(mode: mode);
      await open(tester);
      final unit = switch (mode) {
        MangaReadingMode.vertical => const Offset(0, -1),
        MangaReadingMode.rtl => const Offset(1, 0),
        _ => const Offset(-1, 0),
      };
      final center = tester.getCenter(_viewport);
      final initial = _painter(tester).pages.first.bounds;
      final drag = await tester.startGesture(center);
      await drag.moveBy(unit * 100);
      await tester.pump();
      expect(_painter(tester).dragOffset, unit * 35);
      await drag.moveBy(unit * 60);
      await tester.pump();
      expect(_painter(tester).dragOffset, unit * 48);
      expect(_painter(tester).pages.first.bounds, initial);
      expect(reader.pageIndex, 0);
      await drag.cancel();
      await tester.pump();
      expect(_painter(tester).dragOffset, Offset.zero);
      expect(reader.pageIndex, 0);
      final first = await tester.startGesture(center);
      await first.moveBy(unit * 80);
      await tester.pump();
      final second = await tester.startGesture(center - unit * 40);
      await tester.pump();
      expect(_painter(tester).dragOffset, Offset.zero);
      await second.up();
      await first.up();
      await settleReader(tester);
      expect(reader.pageIndex, 0);
      final stale = await tester.startGesture(center);
      await stale.moveBy(unit * 80);
      reader.jumpToPage(2);
      await stale.up();
      await settleReader(tester);
      expect(reader.pageIndex, 2);
      expect(_painter(tester).dragOffset, Offset.zero);
      final turn = await tester.startGesture(center);
      await turn.moveBy(unit * 100);
      await turn.up();
      await settleReader(tester);
      expect(reader.pageIndex, 3);
      expect(workspace.commits.where((c) => c.completed), isEmpty);
      await close(tester);
    });
  }

  testWidgets('手指拖动和短拖回弹时末页纹理到达，归零前不能提交锚点或触发完读', (tester) async {
    final gate = Completer<MangaReaderPageProbe>();
    workspace
      ..pageCount = 2
      ..delayedPartner = gate.future;
    await open(tester);
    await reader.flushProgress();
    reader.jumpToPage(1);
    await tester.pump();
    final drag = await tester.startGesture(tester.getCenter(_viewport));
    await drag.moveBy(const Offset(40, 0));
    await tester.pump();
    expect(_painter(tester).dragOffset, const Offset(14, 0));
    gate.complete(workspace.probe);
    await tester.until(() => reader.baseImage(1) != null, '等待末页底图');
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    await drag.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 70));
    expect(_painter(tester).dragOffset.dx, inExclusiveRange(0, 14));
    expect(workspace.commits.where((c) => c.completed || c.anchor.pageIndex == 1), isEmpty);
    await settleReader(tester);
    expect(_painter(tester).dragOffset, Offset.zero);
    expect(workspace.commits.where((c) => c.completed), hasLength(1));
    await close(tester);
  });

  for (final kind in ['关闭动画', '减少动画', '自动滚动首触', '长图先平移', '条漫']) {
    testWidgets('$kind 无附加位移', (tester) async {
      workspace.prefs = workspace.prefs.copyWith(
        pageTransitions: kind != '关闭动画',
        mode: kind == '条漫' ? MangaReadingMode.webtoon : MangaReadingMode.ltr,
        scaleMode: kind == '长图先平移' ? MangaScaleMode.fitWidth : MangaScaleMode.fitScreen,
      );
      if (kind == '长图先平移') workspace.probe = const MangaReaderPageProbe(width: 200, height: 1200);
      await open(tester, reduced: kind == '减少动画');
      if (kind == '自动滚动首触') reader.toggleAutoScroll();
      final drag = await tester.startGesture(tester.getCenter(_viewport));
      await drag.moveBy(const Offset(-100, 0));
      await tester.pump();
      expect(_painter(tester).dragOffset, Offset.zero);
      await drag.cancel();
      await settleReader(tester);
      expect(reader.pageIndex, 0);
      expect(reader.autoScrolling, isFalse);
      await close(tester);
    });
  }

  testWidgets('双页探图后解码失败可独立重试，超长图适屏后仍有完整触区', (tester) async {
    workspace
      ..probe = const MangaReaderPageProbe(width: 100, height: 4800)
      ..decodeFailures.addAll([0, 1])
      ..prefs = workspace.prefs.copyWith(
        doublePageMode: MangaDoublePageMode.always,
        doublePageCoverAlone: false,
        background: MangaReaderBackground.gray,
      );
    await open(tester, size: _wide);
    final retry = find.text('重新加载');
    expect(retry.hitTestable(), findsNWidgets(2));
    for (var n = 1; n <= 2; n++) {
      final label = find.text('第$n页加载失败');
      expect(tester.widget<Text>(label).style!.color, Colors.black);
      expect(tester.widget<Text>(label).style!.fontSize, 14);
      final button = find.ancestor(of: retry.at(n - 1), matching: find.bySubtype<FilledButton>());
      expect(tester.getSize(button).shortestSide, greaterThanOrEqualTo(48));
      expect(tester.getTopLeft(button).dy - tester.getBottomLeft(label).dy, closeTo(12, 1));
    }
    workspace.decodeFailures.remove(0);
    await tester.tap(retry.first);
    await tester.pump(kDoubleTapTimeout);
    await settleReader(tester);
    expect(reader.pageFailed(0), isFalse);
    expect(reader.pageFailed(1), isTrue);
    expect(find.text('第2页加载失败'), findsOneWidget);
    workspace.decodeFailures.clear();
    await tester.tap(retry);
    await tester.pump(kDoubleTapTimeout);
    await settleReader(tester);
    expect(retry, findsNothing);
    await close(tester);
  });

  testWidgets('调速条跟随本章，间隔写本书且不启动和常亮，紧凑窗隐藏', (tester) async {
    workspace.prefs = workspace.prefs.copyWith(keepScreenOn: false);
    await open(tester);
    final speed = _key('speed');
    expect(speed, findsNothing);
    await _tap(tester, find.byTooltip('自动滚动'));
    expect(_hud, findsNothing);
    expect(reader.autoScrolling, isTrue);
    reader.toggleOverlay();
    await settleReader(tester);
    expect(awake.on, isFalse);
    expect(speed, findsOneWidget);
    expect(find.text('5秒'), findsOneWidget);
    expect(tester.getRect(speed).bottom, lessThan(tester.getRect(_key('footer')).top));
    await tester.tap(find.byTooltip('延长滚动间隔'));
    await tester.pump();
    expect(reader.autoScrollSeconds, 6);
    expect(workspace.book.autoScrollSeconds, isNull);
    await tester.pump(const Duration(milliseconds: 250));
    expect(workspace.book.autoScrollSeconds, 6);
    expect(workspace.prefs.autoScrollSeconds, 5);
    expect(awake.on, isFalse);
    expect(reader.autoScrolling, isFalse);
    await _tap(tester, find.byTooltip('缩短滚动间隔'));
    await _tap(tester, find.byTooltip('继续自动滚动'));
    expect(reader.autoScrolling, isTrue);
    reader.toggleOverlay();
    tester.view.physicalSize = const Size(800, 360);
    await settleReader(tester);
    expect(speed, findsNothing);
    tester.view.physicalSize = _phone;
    await settleReader(tester);
    expect(speed, findsOneWidget);
    await _tap(tester, find.byTooltip('下一章'));
    expect(reader.session!.chapter.id, 2);
    expect(reader.autoScrollUsed, isFalse);
    expect(speed, findsNothing);
    await close(tester);
  });

  for (final mode in [MangaReadingMode.ltr, MangaReadingMode.webtoon, MangaReadingMode.continuousVertical]) {
    testWidgets('$mode 设置按本书实际模式过滤，滤镜半高预览不重建面板', (tester) async {
      workspace.book = workspace.book.copyWith(mode: mode);
      workspace.prefs = workspace.prefs.copyWith(doublePageMode: MangaDoublePageMode.always, filterColor: 0x883366aa);
      await open(tester);
      await _tap(tester, find.byTooltip('阅读设置'));
      final paged = mode == MangaReadingMode.ltr;
      for (final title in ['双页模式', '本书双页纠偏', '双页封面独立单页', '缩放模式', '缩放起点', '缩放后先平移']) {
        expect(find.text(title), paged ? findsOneWidget : findsNothing, reason: title);
      }
      for (final title in ['独立点击热区', '左右留白边距', '允许双指缩出']) {
        expect(find.text(title), paged ? findsNothing : findsOneWidget, reason: title);
      }
      expect(find.text('宽图处理'), findsOneWidget);
      expect(find.text('自动裁边'), findsOneWidget);
      final state = tester.state(_panel);
      final height = tester.getSize(_panel).height;
      await _tap(tester, find.text('滤镜与显示'));
      expect(tester.state(_panel), same(state));
      expect(tester.getSize(_panel).height, closeTo(428, .1));
      expect(height - tester.getSize(_panel).height, closeTo(76, .1));
      expect(_hud, findsNothing);
      final swatch = _key('filter-swatch');
      await Scrollable.ensureVisible(tester.element(swatch), alignment: .5);
      await settleReader(tester);
      expect(tester.getSize(swatch), const Size.square(24));
      final paint = tester.widget<Container>(swatch).decoration! as BoxDecoration;
      expect(paint.shape, BoxShape.circle);
      expect(paint.border!.top.width, 1);
      expect(paint.border!.top.color, CampusPalette.of(tester.element(swatch)).outline);
      expect(paint.color, const Color(0x883366aa));
      await _tap(tester, find.byTooltip('关闭'));
      expect(_hud, findsOneWidget);
      await close(tester);
    });
  }

  testWidgets('全局设置仍保留分页和连续阅读选项', (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      home: Material(
        child: SingleChildScrollView(
          child: Column(children: [
            for (final section in [MangaReaderSettingsSection.mode, MangaReaderSettingsSection.webtoon])
              MangaReaderSettingsGroup(preferences: workspace.prefs, section: section, onChanged: (_) {}),
          ]),
        ),
      ),
    ));
    expect(find.text('双页模式'), findsOneWidget);
    expect(find.text('独立点击热区'), findsOneWidget);
    expect(find.text('本书双页纠偏'), findsNothing);
  });

  for (final (tier, platform, inset, half) in const [
    ('Material', TargetPlatform.android, 24.0, 2.0),
    ('Glass', TargetPlatform.android, 15.0, 3.0),
    ('Cupertino', TargetPlatform.iOS, 22.0, 1.0),
  ]) {
    testWidgets('$tier 真实轨道外描边、触感限频与取消，读屏逐页不触发触感', (tester) async {
      final wasReady = campusGlassReady.value;
      campusGlassReady.value = tier != 'Material';
      final messenger = tester.binding.defaultBinaryMessenger;
      final clicks = <Object?>[];
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'HapticFeedback.vibrate') clicks.add(call.arguments);
        return null;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(SystemChannels.platform, null);
        campusGlassReady.value = wasReady;
      });
      workspace.pageCount = 101;
      await open(tester);
      final track = tester.getRect(_key('progress'));
      final palette = CampusPalette.of(tester.element(_key('footer')));
      final border = await _pixel(tester, track.center - Offset(0, half + .5));
      expect(border, palette.onSurfaceVariant);
      if (tier == 'Material') expect(await _pixel(tester, track.center), palette.outline);

      final drag = await tester.createGesture();
      Offset at(double t) => Offset(track.left + inset + (track.width - 2 * inset) * t, track.top + .5);
      await drag.down(at(.2), timeStamp: const Duration(milliseconds: 100));
      await drag.moveTo(at(.3), timeStamp: const Duration(milliseconds: 120));
      await drag.moveTo(at(.6), timeStamp: const Duration(milliseconds: 140));
      await drag.moveTo(at(1), timeStamp: const Duration(milliseconds: 150));
      await tester.pump();
      expect(clicks, List.filled(2, 'HapticFeedbackType.selectionClick'));
      expect(reader.pageIndex, 0);
      await drag.cancel();
      await tester.pump();
      final slider = tester.getSemantics(find.bySemanticsLabel('阅读进度'));
      slider.owner!.performAction(slider.id, ui.SemanticsAction.increase);
      await tester.pump();
      expect(reader.pageIndex, 1);
      expect(clicks, hasLength(2));
      final next = await tester.createGesture();
      await next.down(at(.8), timeStamp: const Duration(milliseconds: 200));
      await next.up(timeStamp: const Duration(milliseconds: 300));
      await tester.pump();
      expect(reader.pageIndex, 80);
      expect(clicks, hasLength(3));
      await close(tester);
    }, variant: TargetPlatformVariant.only(platform));
  }
}
