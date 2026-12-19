import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_controller.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_page.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_painter.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_viewport.dart';

import 'manga_native_image_support.dart';
import 'manga_ui_support.dart';

void registerMihonReaderChecks() {
  group('Mihon 阅读器', _checks);
}

void _checks() {
  late MangaService service;
  late List<MangaChapterRecord> chapters;
  late Directory book;
  const order = MangaChapterFilter(sort: MangaChapterSort.number);
  final viewport = find.byType(MangaReaderViewport);
  final canvas = find.byKey(const ValueKey('reader-canvas'));

  setUp(() async {
    book = await Directory.systemTemp.createTemp('manga-reader-settings-');
    addTearDown(() => book.delete(recursive: true));
    final image = mangaStrip(168, 300);
    for (final name in ['第1话 甲组', '第1话 乙组', '第2话', '第3话', '第4话']) {
      final dir = await Directory(p.join(book.path, name)).create();
      for (var i = 0; i < 3; i++) {
        await File(p.join(dir.path, '$i.png')).writeAsBytes(image);
      }
    }
  });

  Future<void> seed() async {
    final workspace = service.workspace;
    await workspace.importDirectory(book, title: '星际航线');
    chapters = await workspace.chapters((await workspace.library()).single.id, filter: order);
    await workspace.setChapter(chapters[2].id, read: true);
    await workspace.setChapter(chapters[4].id, bookmark: true);
    await workspace.saveReaderPreferences(
      const MangaReaderPreferences(mode: MangaReadingMode.ltr, keepScreenOn: false, showInfoBar: true),
    );
  }

  MangaReaderPainter painter(WidgetTester tester) => tester.widget<CustomPaint>(canvas).painter! as MangaReaderPainter;

  void check(
    String name,
    Future<void> Function(WidgetTester tester, MangaReaderController reader) verify, {
    MangaChapterFilter filter = order,
  }) {
    testWidgets(name, (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 730);
      addTearDown(tester.view.reset);
      final runtime = await openMangaTestRuntime(tester);
      service = runtime.manga;
      var closed = false;
      try {
        await tester.resolve(seed());
        expect(chapters.map((c) => c.chapterNumber), [1, 1, 2, 3, 4]);
        await tester.pumpWidget(MaterialApp(
          theme: campusTheme(),
          home: MangaReaderPage(
            runtime: runtime,
            service: service,
            chapterId: chapters.first.id,
            filter: filter,
            onClosed: () async => closed = true,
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

  check('章节目录显示全部章节，倒序后可以直接跳到已读章', (tester, reader) async {
    Finder row(int index) => find.byKey(ValueKey('manga-reader-chapter-${chapters[index].id}'));
    await tester.tapWhenReady(find.byTooltip('章节目录'));
    await tester.see(find.text('章节目录'));
    await tester.see(row(4));
    for (var i = 0; i < chapters.length; i++) {
      expect(row(i), findsOneWidget);
    }
    expect(tester.widget<Semantics>(row(0)).properties.selected, isTrue);
    expect(tester.widget<Semantics>(row(2)).properties.label, '已读');
    final wasAscending = tester.getTopLeft(row(0)).dy < tester.getTopLeft(row(4)).dy;
    await tester.tapWhenReady(find.byTooltip(wasAscending ? '倒序' : '正序'));
    await tester.until(() => row(0).evaluate().isNotEmpty && row(4).evaluate().isNotEmpty &&
        (tester.getTopLeft(row(0)).dy < tester.getTopLeft(row(4)).dy) != wasAscending, '等待目录反向');
    await tester.tapWhenReady(row(2));
    await tester.until(() => reader.session?.chapter.id == chapters[2].id && !reader.loading, '等待已读章节打开');
    await tester.see(find.text(chapters[2].name));
    expect(row(2), findsNothing);
    expect(reader.session!.chapter.read, isTrue);
  });

  check('收起工具栏时常驻页码和时钟，热区预览变更后自动收起', (tester, reader) async {
    final info = find.byKey(const ValueKey('manga-reader-info-bar'));
    final zones = find.byKey(const ValueKey('manga-reader-tap-zones'));
    expect(info, findsNothing);
    await tester.tapAt(tester.getCenter(viewport));
    await tester.pump(const Duration(milliseconds: 400));
    expect(info, findsOneWidget);
    expect(find.textContaining(RegExp(r'第 1 / 3 页.*\d{2}:\d{2}')), findsOneWidget);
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
    await tester.tapAt(center);
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tapAt(center);
    await tester.pump();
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
