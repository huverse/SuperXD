import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:wakelock_plus_platform_interface/wakelock_plus_platform_interface.dart';

import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/display_orientation.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_controller.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_page.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_painter.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_viewport.dart';

import 'manga_native_image_support.dart';
import 'manga_ui_support.dart';

class _Lease implements DisplayLease {
  _Lease(this.chrome, this.ready);
  final DisplayUiChrome chrome;
  @override
  final Future<void> ready;
  bool released = false;

  @override
  Future<void> release() async => released = true;
}

class _Display extends Fake implements DisplayOrientationPort {
  final leases = <_Lease>[];
  late DisplayOrientationRequest requested;
  Completer<void>? gate;
  @override
  DisplayLease acquire(Object owner, DisplayOrientationRequest orientation, DisplayUiChrome chrome) {
    requested = orientation;
    final lease = _Lease(chrome, gate?.future ?? Future<void>.value());
    leases.add(lease);
    return lease;
  }
}

class _Awake extends WakelockPlusPlatformInterface {
  bool on = false;

  @override
  Future<bool> get enabled async => on;

  @override
  Future<void> toggle({required bool enable}) async => on = enable;
}

void registerMihonReaderChecks() {
  group('Mihon 阅读器', _checks);
}

void _checks() {
  late MangaService service;
  late List<MangaChapterRecord> chapters;
  const order = MangaChapterFilter(sort: MangaChapterSort.number);
  const capture = ValueKey('manga-reader-capture');
  final viewport = find.byType(MangaReaderViewport);
  final canvas = find.byKey(const ValueKey('reader-canvas'));

  Future<Directory> createBook(int count, bool highResolution) async {
    final book = await Directory.systemTemp.createTemp('manga-reader-settings-');
    addTearDown(() => book.delete(recursive: true));
    final image = mangaStrip(168, 300);
    final cover = highResolution ? mangaStrip(1024, 2064) : image;
    for (final name in ['第1话 甲组', '第1话 乙组', '第2话', '第3话', '第4话']) {
      final dir = await Directory(p.join(book.path, name)).create();
      for (var i = 0; i < count; i++) {
        await File(p.join(dir.path, '$i.png')).writeAsBytes(i == 0 ? cover : image);
      }
    }
    return book;
  }

  Future<void> seed(Directory book, MangaReadingMode mode) async {
    final workspace = service.workspace;
    await workspace.importDirectory(book, title: '星际航线');
    chapters = await workspace.chapters((await workspace.library()).single.id, filter: order);
    await workspace.setChapter(chapters[2].id, read: true);
    await workspace.setChapter(chapters[4].id, bookmark: true);
    await workspace.saveReaderPreferences(
      MangaReaderPreferences(mode: mode, keepScreenOn: false, showInfoBar: true),
    );
  }

  MangaReaderPainter painter(WidgetTester tester) => tester.widget<CustomPaint>(canvas).painter! as MangaReaderPainter;

  Future<List<int>> pixel(WidgetTester tester, Offset point) async {
    final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(capture));
    return (await tester.runAsync(() async {
      final image = await boundary.toImage();
      try {
        final bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
        final i = (point.dy.floor() * image.width + point.dx.floor()) * 4;
        return [for (var channel = 0; channel < 3; channel++) bytes.getUint8(i + channel)];
      } finally {
        image.dispose();
      }
    }))!;
  }

  Future<void> pinch(WidgetTester tester, double from, double to) async {
    final center = tester.getCenter(canvas);
    final left = await tester.startGesture(center - Offset(from, 0), pointer: 1);
    final right = await tester.startGesture(center + Offset(from, 0), pointer: 2);
    await left.moveTo(center - Offset(to, 0));
    await right.moveTo(center + Offset(to, 0));
    await left.up();
    await right.up();
    await tester.pump();
  }

  Future<void> doubleTap(WidgetTester tester) async {
    final center = tester.getCenter(canvas);
    await tester.tapAt(center);
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tapAt(center);
    await tester.pump();
  }

  void check(
    String name,
    Future<void> Function(WidgetTester tester, MangaReaderController reader) verify, {
    MangaChapterFilter filter = order,
    MangaReadingMode mode = MangaReadingMode.ltr,
    int count = 3,
    bool highResolution = false,
    _Display? display,
  }) {
    testWidgets(name, (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 730);
      addTearDown(tester.view.reset);
      final runtime = await openMangaTestRuntime(tester, displayOrientation: display);
      service = runtime.manga;
      var closed = false;
      try {
        final book = await tester.runAsync(() => createBook(count, highResolution));
        await tester.resolve(seed(book!, mode));
        expect(chapters.map((c) => c.chapterNumber), [1, 1, 2, 3, 4]);
        await tester.pumpWidget(MaterialApp(
          theme: campusTheme(),
          home: RepaintBoundary(
            key: capture,
            child: MangaReaderPage(
              runtime: runtime,
              service: service,
              chapterId: chapters.first.id,
              filter: filter,
              onClosed: () async => closed = true,
            ),
          ),
        ));
        await tester.see(viewport);
        final reader = tester.widget<MangaReaderViewport>(viewport).controller;
        await tester.until(() => reader.probe(0) != null, '等待首张图像尺寸');
        await tester.pump();
        await verify(tester, reader);
      } finally {
        final mounted = find.byType(MangaReaderPage).evaluate().isNotEmpty;
        await tester.pumpWidget(const SizedBox());
        if (mounted) await tester.until(() => closed, '等待阅读器释放章节与纹理');
        await tester.resolve(service.close());
      }
    });
  }

  final display = _Display();
  check('工具栏联动系统栏，切换期间保留视口与留白，自动滚动单独保持常亮', (tester, reader) async {
    final original = wakelockPlusPlatformInstance;
    final awake = _Awake();
    wakelockPlusPlatformInstance = awake;
    addTearDown(() => wakelockPlusPlatformInstance = original);
    tester.view.viewPadding = const FakeViewPadding(top: 36, bottom: 20);
    await reader.updatePreferences(reader.preferences.copyWith(cutoutShortEdges: false));
    await tester.pump();
    final area = tester.getRect(canvas);
    expect(area.top, 36);
    expect(display.leases.single.chrome, DisplayUiChrome.edgeToEdge);
    SystemUiOverlayStyle bars() =>
        tester.element(viewport).findAncestorWidgetOfExactType<AnnotatedRegion<SystemUiOverlayStyle>>()!.value;
    expect(bars().statusBarIconBrightness, Brightness.light);
    expect(bars().systemNavigationBarIconBrightness, Brightness.light);
    await reader.updatePreferences(reader.preferences.copyWith(background: MangaReaderBackground.white));
    await tester.pump();
    expect(bars().statusBarIconBrightness, Brightness.dark);
    expect(bars().systemNavigationBarIconBrightness, Brightness.dark);
    final state = tester.state(viewport);
    final gate = display.gate = Completer<void>();
    await tester.tapWhenReady(find.byTooltip('自动滚动'));
    expect(awake.on, isTrue);
    expect(display.leases.last.chrome, DisplayUiChrome.immersiveSticky);
    expect(display.leases.first.released, isFalse);
    expect(tester.state(viewport), same(state));
    tester.view.viewPadding = const FakeViewPadding();
    await tester.pump(const Duration(milliseconds: 240));
    expect(tester.getRect(canvas), area);
    expect(find.byType(CampusLoading), findsNothing);
    gate.complete();
    await tester.pump();
    expect(display.leases.first.released, isTrue);
    expect(tester.state(viewport), same(state));
    reader.pauseAutoScroll();
    await tester.pump();
    expect(awake.on, isFalse);
    expect(reader.overlayVisible, isFalse);
    reader.toggleOverlay();
    await tester.pump();
    expect(display.leases.where((l) => !l.released).single.chrome, DisplayUiChrome.edgeToEdge);
    await reader.updatePreferences(reader.preferences.copyWith(fullscreen: false));
    reader.hideOverlay();
    await tester.pump();
    expect(display.leases.last.chrome, DisplayUiChrome.edgeToEdge);
    expect(tester.state(viewport), same(state));
  }, display: display);

  final orientation = _Display();
  check('方向菜单实际点选只改方向位，跟随默认后读取新全局值并更新窗口', (tester, reader) async {
    const otherBits = 0x4020ffc0 | 1;
    final id = chapters.first.mangaId;
    final stored = reader.book.viewerFlags & ~0x3f;
    await reader.updateBook(const MangaBookReaderSettings(viewerFlags: otherBits | (5 << 3)));
    await reader.updatePreferences(reader.preferences.copyWith(orientation: MangaReaderOrientation.lockedPortrait));
    await tester.tapWhenReady(find.byTooltip('阅读设置'));

    Future<void> select(String field, String label, int bits, DisplayOrientationRequest request) async {
      await tester.tapWhenReady(find.byWidgetPredicate(
        (widget) => widget is CampusMenuField<MangaReaderOrientation> && widget.label == field,
      ));
      await tester.tapWhenReady(find.text(label).last);
      await tester.pumpAndSettle();
      // 等待设置防抖，再用同一条写队列的进度提交等到 SQLite 写完。
      await tester.pump(const Duration(milliseconds: 300));
      await tester.resolve(reader.flushProgress());
      expect(reader.book.viewerFlags, otherBits | (bits << 3), reason: label);
      final saved = await tester.resolve(service.workspace.bookReaderSettings(id));
      expect(saved.viewerFlags, stored | (bits << 3) | 1, reason: label);
      expect(orientation.requested, request, reason: label);
    }

    await select('本书方向', '反向竖屏', 6, DisplayOrientationRequest.reversePortrait);
    await select('本书方向', '跟随默认', 0, DisplayOrientationRequest.portraitLocked);
    final original = await tester.resolve(service.workspace.readerPreferences());
    expect(original.orientation, MangaReaderOrientation.lockedPortrait);
    await select('默认屏幕方向', '横屏', 0, DisplayOrientationRequest.landscape);
    final updated = await tester.resolve(service.workspace.readerPreferences());
    expect(updated.orientation, MangaReaderOrientation.landscape);
    await tester.tapWhenReady(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    await tester.tapWhenReady(find.byTooltip('屏幕方向'));
    await tester.tapWhenReady(find.text('竖屏'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.resolve(reader.flushProgress());
    expect(orientation.requested, DisplayOrientationRequest.portraitLocked);
    expect(reader.book.viewerFlags, otherBits | (2 << 3));
    expect((await tester.resolve(service.workspace.bookReaderSettings(id))).viewerFlags, stored | (2 << 3) | 1);
    expect((await tester.resolve(service.workspace.readerPreferences())).orientation, MangaReaderOrientation.landscape);
  }, display: orientation);

  check('本书设置和全局默认分组，双击缩放与缩放后先平移可分别关闭', (tester, reader) async {
    await tester.tapWhenReady(find.byTooltip('阅读设置'));
    await tester.see(find.text('本书设置'));
    expect(tester.getTopLeft(find.text('本书模式')).dy, lessThan(tester.getTopLeft(find.text('全局默认')).dy));
    expect(reader.preferences.navigatePan, isTrue);
    await tester.tapWhenReady(find.text('缩放后先平移'));
    expect(reader.preferences.navigatePan, isFalse);
    await tester.tapWhenReady(find.text('通用'));
    expect(reader.preferences.doubleTapZoom, isTrue);
    await tester.tapWhenReady(find.text('双击缩放'));
    expect(reader.preferences.doubleTapZoom, isFalse);
    await tester.tapWhenReady(find.byTooltip('关闭'));
    await tester.pump(const Duration(milliseconds: 500));
    final prefs = await tester.resolve(service.workspace.readerPreferences());
    expect(prefs.navigatePan, isFalse);
    expect(prefs.doubleTapZoom, isFalse);
  });

  check('滤镜预览隐藏工具栏且保留原色，色彩通道按需展开，负亮度最低为 -75%', (tester, reader) async {
    const brightness = MethodChannel('github.com/aaassseee/screen_brightness');
    final messenger = tester.binding.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(brightness, (call) async {
      calls.add(call);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(brightness, null));
    await tester.until(() => reader.baseImage(0) != null, '等首页底图');
    await tester.pump();
    const point = Offset(140, 118);
    final original = await pixel(tester, point);
    expect(original.first, closeTo(100, 2));
    await tester.tapWhenReady(find.byTooltip('阅读设置'));
    await tester.tapWhenReady(find.text('滤镜与显示'));
    await tester.pump(const Duration(milliseconds: 240));
    expect(reader.overlayVisible, isFalse);
    expect(find.byTooltip('阅读设置'), findsNothing);
    expect(find.byKey(const ValueKey('manga-reader-info-bar')), findsNothing);
    expect(tester.widgetList<ModalBarrier>(find.byType(ModalBarrier)).last.color?.a ?? 0, 0);
    expect(await pixel(tester, point), original);
    const channels = ['不透明度', '红', '绿', '蓝'];
    for (final label in channels) {
      expect(find.text(label), findsNothing);
    }
    await tester.tapWhenReady(find.text('颜色滤镜'));
    expect(reader.preferences.filterColor, 0x33ffcc88);
    for (final label in channels) {
      expect(find.text(label), findsOneWidget);
    }
    expect((await pixel(tester, point)).first, greaterThan(original.first));
    await tester.tapWhenReady(find.text('颜色滤镜'));
    expect(reader.preferences.filterColor >> 24, 0);
    expect(find.text('不透明度'), findsNothing);
    await tester.tapWhenReady(find.text('自定义亮度'));
    CampusSlider slider() => tester.widgetList<CampusSlider>(find.byType(CampusSlider)).singleWhere((s) => s.label == '亮度');
    expect(calls.last.method, 'setApplicationScreenBrightness');
    slider().onChanged!(75 / 175);
    await tester.pump();
    expect(reader.preferences.brightness, 0);
    expect(calls.last.method, 'resetApplicationScreenBrightness');
    slider().onChanged!(0);
    await tester.pump();
    expect(find.text('-75%'), findsOneWidget);
    expect(reader.preferences.brightness, -.75);
    expect((await pixel(tester, point)).first, closeTo(25, 2));
    await reader.updatePreferences(reader.preferences.copyWith(brightness: -1));
    await tester.pump();
    expect(slider().value, 0);
    expect((await pixel(tester, point)).first, closeTo(25, 2));
    await tester.tapWhenReady(find.text('模式'));
    expect(reader.overlayVisible, isTrue);
    await tester.tapWhenReady(find.text('滤镜与显示'));
    await tester.tapWhenReady(find.byTooltip('关闭'));
    await tester.see(find.byTooltip('阅读设置'));
    expect(reader.overlayVisible, isTrue);
  });

  check('长按当前页可选分享图片、保存图片与设为封面', (tester, reader) async {
    const files = MethodChannel('superxd/toolbox_files');
    final messenger = tester.binding.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(files, (call) async {
      calls.add(call);
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(files, null));
    reader.jumpToPage(1);
    await tester.until(() => reader.baseImage(1) != null, '等待选中页底图');
    await tester.pump();
    await tester.longPressAt(tester.getCenter(canvas));
    await tester.see(find.text('分享图片'));
    expect(find.text('第 2 页'), findsOneWidget);
    expect(find.text('设为封面'), findsOneWidget);
    expect(find.text('保存图片'), findsOneWidget);
    await tester.tapWhenReady(find.text('分享图片'));
    await tester.until(() => calls.isNotEmpty, '等待系统图片分享');
    expect(calls.single.method, 'shareImage');
    expect(calls.single.arguments['mimeType'], 'image/png');
  });

  check('鸿蒙缺少窗口保护时，打开无痕后画布和标题都保持离屏', (tester, reader) async {
    debugCampusOsOverride = CampusOs.ohos;
    addTearDown(() => debugCampusOsOverride = null);
    await tester.see(find.text('星际航线'));
    final state = tester.state(viewport);
    reader.setIncognito(true);
    await tester.pump();
    expect(viewport, findsNothing);
    expect(find.text('星际航线'), findsNothing);
    await tester.see(find.text('无法开启无痕保护'));
    expect(canvas, findsNothing);
    reader.setIncognito(false);
    await tester.pump();
    expect(tester.state(viewport), same(state));
  });

  check('捏合跨过两倍采样时，原图瓦片尚未到达的第一帧仍绘制底图', (tester, reader) async {
    await tester.until(() => reader.baseImage(0) != null, '等待整页底图');
    expect(reader.baseSpec(0)!.sampleSize, 2);
    expect(painter(tester).pages.single.tiles.first.sampleSize, 2);
    await pinch(tester, 50, 140);
    final fine = painter(tester).pages.single.tiles;
    expect(fine, isNotEmpty);
    expect(fine.every((tile) => tile.sampleSize == 1 && reader.image(0, tile) == null), isTrue);
    expect(find.byType(CampusLoading), findsNothing);
    expect(find.byType(CampusLoader), findsNothing);
    // 夹具的红色通道为 200，半透明叠在黑底上应接近 100。
    expect((await pixel(tester, tester.getCenter(canvas))).first, closeTo(100, 2));
    await tester.until(() => fine.every((tile) => reader.image(0, tile) != null), '等待清晰瓦片覆盖底图');
    await tester.pump();
    expect(find.byType(CampusLoader), findsNothing);
    expect((await pixel(tester, tester.getCenter(canvas))).first, closeTo(100, 2), reason: '避免半透明原图叠加底图加深颜色');
  }, highResolution: true);

  check('条漫滚动和捏合、分页热区和键盘翻页都即时收起工具栏', (tester, reader) async {
    final center = tester.getCenter(canvas);
    Future<void> reopen() async {
      expect(reader.overlayVisible, isFalse);
      expect(find.byTooltip('阅读设置').hitTestable(), findsNothing);
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byTooltip('阅读设置'), findsNothing);
      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 180));
      expect(reader.overlayVisible, isTrue);
      expect(find.byTooltip('阅读设置').hitTestable(), findsOneWidget);
    }

    expect(reader.overlayVisible, isTrue);
    await tester.dragFrom(center, const Offset(0, -130));
    await tester.pump();
    expect(painter(tester).pages.first.bounds.top, lessThan(0));
    await reopen();
    await pinch(tester, 60, 120);
    await reopen();
    await reader.updatePreferences(reader.preferences.copyWith(mode: MangaReadingMode.ltr, volumeKeys: true));
    reader.jumpToPage(0);
    await tester.pump();
    await tester.tapAt(center + const Offset(150, 0));
    await tester.pump(const Duration(milliseconds: 400));
    expect(reader.pageIndex, 1);
    for (final (key, page) in [
      (LogicalKeyboardKey.arrowRight, 2),
      (LogicalKeyboardKey.audioVolumeUp, 1),
      (LogicalKeyboardKey.space, 2),
    ]) {
      await reopen();
      await tester.sendKeyEvent(key);
      await tester.pump();
      expect(reader.pageIndex, page);
      expect(reader.overlayVisible, isFalse);
    }
  }, mode: MangaReadingMode.webtoon);

  check('条漫首尾紧贴黑色画布，拉回首页不跳动，点击尾部进入下一章', (tester, reader) async {
    final header = find.byKey(const ValueKey('manga-reader-inline-header'));
    final footer = find.byKey(const ValueKey('manga-reader-inline-footer'));
    await tester.resolve(reader.updatePreferences(reader.preferences.copyWith(skipDuplicateChapters: true)));
    await tester.until(() => reader.baseImage(0) != null && reader.baseImage(2) != null, '等待首页与末页底图');
    expect(painter(tester).pages.first.bounds.top, 0);
    final pull = await tester.startGesture(tester.getCenter(canvas));
    for (final dy in [100.0, 200.0]) {
      await pull.moveBy(const Offset(0, 100));
      await tester.pump();
      expect(tester.getBottomLeft(header).dy, closeTo(dy, .01));
      expect(painter(tester).pages.first.bounds.top, closeTo(dy, .01));
    }
    await pull.up();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('前面没有章节了'), findsOneWidget);
    expect(find.text('返回本章'), findsNothing);
    expect(await pixel(tester, const Offset(4, 90)), [0, 0, 0]);
    expect((await pixel(tester, const Offset(4, 300))).first, closeTo(100, 2));
    final back = await tester.startGesture(tester.getCenter(canvas));
    await back.moveBy(const Offset(0, -200));
    await back.up();
    await tester.pump();
    expect(painter(tester).pages.first.bounds.top, closeTo(0, .01));
    expect(header, findsNothing);
    reader.jumpToPage(2);
    await tester.pump();
    await tester.dragFrom(tester.getCenter(canvas), const Offset(0, -200));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(tester.getTopLeft(footer).dy, closeTo(painter(tester).pages.last.bounds.bottom, .01));
    expect(find.text('下一章：${chapters[2].name}'), findsOneWidget);
    expect(find.text('返回本章'), findsNothing);
    await tester.tapWhenReady(find.text('进入下一章'));
    await tester.until(() => reader.session?.chapter.id == chapters[2].id && !reader.loading, '等待第 2 话打开');
    expect(reader.pageIndex, 0);
  }, mode: MangaReadingMode.webtoon);

  check('条漫默认可缩至 45%，双击放大与复位都有中间帧', (tester, reader) async {
    expect(const MangaReaderPreferences().webtoonAllowZoomOut, isTrue);
    expect(reader.preferences.webtoonAllowZoomOut, isTrue);
    double width() => painter(tester).pages.first.bounds.width;
    final original = width();
    await pinch(tester, 140, 35);
    expect(width(), lessThan(original * .45));
    await tester.pump(const Duration(milliseconds: 200));
    expect(width(), closeTo(original * .45, .01));
    for (final target in [original, original * 2, original]) {
      final before = width();
      await doubleTap(tester);
      await tester.pump(const Duration(milliseconds: 110));
      expect(width(), before < target ? inExclusiveRange(before, target) : inExclusiveRange(target, before));
      await tester.pump(const Duration(milliseconds: 110));
      expect(width(), closeTo(target, .01));
    }
  }, mode: MangaReadingMode.webtoon);

  check('滑杆预取窗口外的整页，取消不跳页，松手复用底图', (tester, reader) async {
    final progress = find.byKey(const ValueKey('manga-reader-progress'));
    final preview = find.byKey(const ValueKey('manga-reader-scrub-preview'));
    final end = tester.getRect(progress).centerRight - const Offset(6, 0);
    await tester.until(() => reader.baseImage(0) != null, '等待首页底图');
    expect(reader.baseImage(8), isNull);
    final drag = await tester.startGesture(tester.getCenter(progress));
    await drag.moveTo(end);
    await tester.pump();
    final label = find.descendant(of: preview, matching: find.text('第 9 / 9 页'));
    expect(label, findsOneWidget);
    expect(tester.widget<Text>(label).style!.fontFeatures, contains(const FontFeature.tabularFigures()));
    await tester.until(() => reader.baseImage(8) != null, '松手前预取第九页');
    final warmed = reader.baseImage(8);
    expect(reader.pageIndex, 0);
    expect(painter(tester).pages.single.index, 0);
    await drag.cancel();
    await tester.pump();
    expect(preview, findsNothing);
    expect(reader.pageIndex, 0);
    final release = await tester.startGesture(end);
    await tester.pump();
    expect(reader.pageIndex, 0);
    await release.up();
    await tester.pump();
    expect(reader.pageIndex, 8);
    expect(painter(tester).pages.single.index, 8);
    expect(reader.baseImage(8), same(warmed));
    expect(find.byType(CampusLoader), findsNothing);
  }, count: 9);

  check('章节目录显示全部章节，倒序切换无频闪且可直接跳到已读章', (tester, reader) async {
    Finder row(int index) => find.byKey(ValueKey('manga-reader-chapter-${chapters[index].id}'));
    await tester.see(find.text('星际航线'));
    final chapterRect = tester.getRect(find.text(chapters.first.name));
    expect(tester.getTopLeft(find.text('星际航线')).dy, lessThan(chapterRect.top));
    final directory = find.byTooltip('章节目录');
    expect(tester.getTopLeft(directory).dy, greaterThan(chapterRect.bottom));
    expect(find.ancestor(of: find.text(chapters.first.name), matching: find.byType(InkWell)), findsNothing);
    await tester.tap(find.text(chapters.first.name));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('章节目录'), findsNothing);
    expect(reader.overlayVisible, isTrue);
    expect(reader.pageIndex, 0);
    await tester.tapWhenReady(directory);
    await tester.see(find.text('章节目录'));
    await tester.see(row(4));
    for (var i = 0; i < chapters.length; i++) {
      expect(row(i), findsOneWidget);
    }
    expect(tester.widget<Semantics>(row(0)).properties.selected, isTrue);
    expect(tester.widget<Semantics>(row(2)).properties.label, '已读');
    final wasAscending = tester.getTopLeft(row(0)).dy < tester.getTopLeft(row(4)).dy;
    final sheetHeightBefore = tester.getSize(find.byType(CampusSheetPanel)).height;
    await tester.tap(find.byTooltip(wasAscending ? '倒序' : '正序'));
    await tester.pump();
    // 切排序首帧保留列表且不插入加载占位，彻底消除目录闪空与弹层高度抖动。
    expect(row(0), findsOneWidget);
    expect(find.byType(CampusLoading), findsNothing);
    expect((tester.getSize(find.byType(CampusSheetPanel)).height - sheetHeightBefore).abs(), lessThanOrEqualTo(1));
    await tester.until(() => row(0).evaluate().isNotEmpty && row(4).evaluate().isNotEmpty &&
        (tester.getTopLeft(row(0)).dy < tester.getTopLeft(row(4)).dy) != wasAscending, '等待目录反向');
    await tester.tapWhenReady(row(2));
    await tester.until(() => reader.session?.chapter.id == chapters[2].id && !reader.loading, '等待已读章节打开');
    await tester.see(find.text(chapters[2].name));
    expect(find.text('星际航线'), findsOneWidget);
    expect(row(2), findsNothing);
    expect(reader.session!.chapter.read, isTrue);
  });

  check('320dp 两倍字号的常驻信息栏保留时钟和页数，避开系统手势区', (tester, reader) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.viewPadding = const FakeViewPadding(bottom: 28);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    reader.hideOverlay();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    final counter = find.descendant(
      of: find.byKey(const ValueKey('manga-reader-info-bar')),
      matching: find.byType(Text),
    );
    final text = tester.widget<Text>(counter);
    expect(text.semanticsLabel ?? text.data, matches(RegExp(r'^第 1 / 3 页 · \d{2}:\d{2}$')));
    final paragraph = tester.renderObject<RenderParagraph>(
      find.descendant(of: counter, matching: find.byType(RichText)),
    );
    expect(paragraph.didExceedMaxLines, isFalse);
    expect(paragraph.textSize.width, lessThanOrEqualTo(paragraph.size.width + .5));
    expect(tester.getRect(counter).bottom, lessThanOrEqualTo(640 - 28));
    expect(tester.takeException(), isNull);
  });

  check('收起工具栏时常驻页码和时钟，热区预览变更后自动收起', (tester, reader) async {
    final info = find.byKey(const ValueKey('manga-reader-info-bar'));
    final zones = find.byKey(const ValueKey('manga-reader-tap-zones'));
    expect(info, findsNothing);
    await tester.tapAt(tester.getCenter(viewport));
    await tester.pump(const Duration(milliseconds: 400));
    expect(info, findsOneWidget);
    final counter = find.textContaining(RegExp(r'^第 1 / 3 页 · \d{2}:\d{2}$'));
    expect(counter, findsOneWidget);
    expect(tester.widget<Text>(counter).style!.fontFeatures, contains(const FontFeature.tabularFigures()));
    expect(info.hitTestable(), findsNothing);
    reader.jumpToPage(1);
    await tester.pump();
    expect(find.textContaining('第 2 / 3 页'), findsOneWidget);
    await reader.updatePreferences(reader.preferences.copyWith(invertTap: true, showInfoBar: false));
    await tester.pump();
    expect(info, findsNothing);
    expect(zones, findsOneWidget);
    for (final label in ['上一页', '下一页', '菜单']) {
      expect(find.descendant(of: zones, matching: find.text(label)), findsWidgets);
    }
    await tester.pump(const Duration(milliseconds: 1100));
    expect(zones, findsOneWidget);
    await tester.pump(const Duration(milliseconds: 300));
    expect(zones, findsNothing);
    reader.toggleOverlay();
    await tester.tapWhenReady(find.byTooltip('阅读设置'));
    await tester.tapWhenReady(find.text('通用'));
    await tester.tapWhenReady(find.text('预览热区'));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('预览热区'), findsNothing);
    expect(zones, findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    expect(zones, findsNothing);
  });

  check('双击遵循指定倍率，关闭长按菜单后不再弹出，刘海屏短边按需避让', (tester, reader) async {
    tester.view.viewPadding = const FakeViewPadding(top: 36);
    await tester.pump();
    expect(tester.getTopLeft(canvas).dy, 0);
    await reader.updatePreferences(reader.preferences.copyWith(
      doubleTapScale: 1.5,
      longTapMenu: false,
      cutoutShortEdges: false,
    ));
    await tester.pump();
    expect(tester.getTopLeft(canvas).dy, 36);
    final center = tester.getCenter(canvas);
    final width = painter(tester).pages.single.bounds.width;
    await doubleTap(tester);
    expect(reader.overlayVisible, isFalse);
    await tester.pump(const Duration(milliseconds: 110));
    expect(painter(tester).pages.single.bounds.width, inExclusiveRange(width, width * 1.5));
    await tester.pump(const Duration(milliseconds: 110));
    expect(painter(tester).pages.single.bounds.width, closeTo(width * 1.5, .01));
    await tester.longPressAt(center);
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('设为封面'), findsNothing);
    expect(find.text('保存图片'), findsNothing);
  });

  check('分页过渡启用时平滑停稳，关闭后翻页没有中间位移', (tester, reader) async {
    final left = tester.getTopLeft(canvas).dx;
    reader.step(true);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    expect(tester.getTopLeft(canvas).dx, greaterThan(left));
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.getTopLeft(canvas).dx, left);
    expect(painter(tester).pages.single.index, 1);
    await reader.updatePreferences(reader.preferences.copyWith(pageTransitions: false));
    reader.step(false);
    await tester.pump();
    expect(tester.getTopLeft(canvas).dx, left);
    expect(painter(tester).pages.single.index, 0);
  });

  check('双页默认保留独立封面，单书纠偏反转配对，条漫与连续竖向按比例留白', (tester, reader) async {
    Iterable<int> indices() => painter(tester).pages.map((page) => page.index);
    await reader.updatePreferences(reader.preferences.copyWith(doublePageMode: MangaDoublePageMode.always));
    await tester.pump();
    expect(indices(), [0]);
    reader.jumpToPage(1);
    await tester.pump();
    expect(indices(), [1, 2]);
    reader.jumpToPage(0);
    await tester.pump();
    await tester.tapWhenReady(find.byTooltip('双页纠偏'));
    expect(indices(), [0, 1]);
    for (final mode in [MangaReadingMode.webtoon, MangaReadingMode.continuousVertical]) {
      await reader.updatePreferences(reader.preferences.copyWith(
        mode: mode,
        webtoonSidePadding: 20,
        webtoonTapLayout: MangaTapLayout.edge,
      ));
      reader.jumpToPage(0);
      await tester.pump();
      expect(reader.tapLayout, MangaTapLayout.edge);
      for (final page in painter(tester).pages) {
        expect(page.bounds.left, closeTo(72, .01));
        expect(page.bounds.right, closeTo(288, .01));
      }
    }
  });

  check('切换筛选、跳过重章与已读章立即重查邻章，换章后反向导航仍遵守偏好', (tester, reader) async {
    expect(reader.session!.next?.id, chapters[4].id);
    await tester.resolve(reader.updatePreferences(reader.preferences.copyWith(skipFilteredChapters: false)));
    expect(reader.session!.next?.id, chapters[1].id);
    await tester.resolve(reader.updatePreferences(reader.preferences.copyWith(skipDuplicateChapters: true)));
    expect(reader.session!.next?.id, chapters[2].id);
    await tester.resolve(reader.updatePreferences(reader.preferences.copyWith(skipReadChapters: true)));
    expect(reader.session!.next?.id, chapters[3].id);
    await tester.tapWhenReady(find.byTooltip('下一章'));
    await tester.until(() => reader.session?.chapter.id == chapters[3].id && !reader.loading, '等待跳过已读与重复话号');
    expect(reader.session!.previous?.chapterNumber, 1);
    expect(reader.session!.missingBefore, 0);
    final saved = await tester.resolve(service.workspace.readerPreferences());
    expect(saved.skipReadChapters, isTrue);
    expect(saved.skipDuplicateChapters, isTrue);
    expect(saved.skipFilteredChapters, isFalse);
  }, filter: const MangaChapterFilter(sort: MangaChapterSort.number, bookmarked: MangaFilter.include));
}
