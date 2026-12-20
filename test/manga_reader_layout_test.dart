import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:superxd/domain/manga_backup.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_reader_geometry.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_controller.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_layout.dart';

class _Reader extends Fake implements MangaReaderController {
  _Reader(this.images, {bool neighbors = false})
    : session = MangaReaderChapterSession(
        chapter: MangaChapterRecord(
          id: 1,
          mangaId: 1,
          data: BackupChapter(name: '合成第1话', url: 'book/1'),
        ),
        pages: List.generate(images.length, (i) => MangaReaderPageDescriptor(pageIndex: i)),
        previous: neighbors ? MangaChapterRecord(id: 2, mangaId: 1, data: BackupChapter(name: '上篇', url: 'book/2')) : null,
        next: neighbors ? MangaChapterRecord(id: 3, mangaId: 1, data: BackupChapter(name: '下篇', url: 'book/3')) : null,
        revision: 'current',
      );

  final List<MangaReaderPageProbe?> images;
  final failedPages = <int>{};
  @override
  bool pageFailed(int index) => failedPages.contains(index);
  @override
  MangaReaderChapterSession? session;
  @override
  MangaReaderPreferences preferences = const MangaReaderPreferences();
  @override
  MangaBookReaderSettings book = const MangaBookReaderSettings();
  @override
  MangaReadingMode get mode => preferences.mode;
  @override
  int jumpGeneration = 1;
  @override
  int pageIndex = 0;
  @override
  MangaChapterAnchor? initialAnchor;
  @override
  int get pageCount => images.length;
  @override
  MangaReaderPageProbe? probe(int index) => images[index];
  @override
  Rect? crop(int index) => null;
}

const _screen = Size(412, 820);
const _narrow = MangaReaderPageProbe(width: 801, height: 1200);
const _wide = MangaReaderPageProbe(width: 1601, height: 900);
const _long = MangaReaderPageProbe(width: 820, height: 100000);

void main() {
  test('双击缩放与缩放后先平移默认开启，旧侧车摘要不变，关闭后可往返', () {
    final defaults = MangaReaderPreferences.fromJson({});
    expect((defaults.doubleTapZoom, defaults.navigatePan), (true, true));
    expect(defaults.toJson(), isNot(contains('doubleTapZoom')));
    expect(defaults.toJson(), isNot(contains('navigatePan')));
    final disabled = defaults.copyWith(doubleTapZoom: false, navigatePan: false);
    final result = MangaReaderPreferences.fromJson(disabled.toJson());
    expect((result.doubleTapZoom, result.navigatePan), (false, false));
    final invalid = MangaReaderPreferences.fromJson({'doubleTapZoom': 0, 'navigatePan': 'false'});
    expect((invalid.doubleTapZoom, invalid.navigatePan), (true, true));
  });

  test('分页放大后按阅读方向平移一屏，再读完下方，边缘拖动或关闭先平移可直接翻页', () {
    for (final mode in [MangaReadingMode.ltr, MangaReadingMode.rtl, MangaReadingMode.vertical]) {
      final rtl = mode == MangaReadingMode.rtl;
      for (final forward in [true, false]) {
        final reader = _Reader([_narrow, _narrow])
          ..preferences = MangaReaderPreferences(mode: mode)
          ..pageIndex = forward ? 0 : 1;
        final view = MangaReaderLayout(reader);
        final right = forward != rtl;
        for (final action in ['pan', 'swipe', 'disabled']) {
          reader.preferences = reader.preferences.copyWith(navigatePan: action != 'disabled');
          reader.jumpGeneration++;
          view.layout(_screen, 2);
          final focalPoint = Offset(right ? 0 : _screen.width, forward ? 0 : _screen.height);
          view.move(Offset.zero, scale: 2, focalPoint: focalPoint);
          view.layout(_screen, 2);
          if (action == 'pan') {
            Offset? requested;
            view.step(forward, animateScroll: (delta) => requested = delta);
            expect(requested, Offset(right ? -_screen.width : _screen.width, 0));
            view.move(requested!);
            view.layout(_screen, 2);
            expect(right ? view.atRight : view.atLeft, isTrue);
            view.step(forward);
            view.layout(_screen, 2);
            expect(forward ? view.atBottom : view.atTop, isTrue);
            expect(view.focus.index, reader.pageIndex);
          }
          expect(view.step(forward, edgeSwipe: action == 'swipe'), isTrue);
          view.layout(_screen, 2);
          expect(view.focus.index, forward ? 1 : 0);
          expect(view.zoom, 1);
        }
      }
    }
  });

  test('分页改起始边时重排横向位置，保留已有放大倍率与纵向位置', () {
    final reader = _Reader([_narrow])..preferences = const MangaReaderPreferences(mode: MangaReadingMode.ltr);
    final view = MangaReaderLayout(reader)..layout(_screen, 2);
    view.move(Offset.zero, scale: 2, focalPoint: _screen.center(Offset.zero));
    view.layout(_screen, 2);
    final top = view.focus.bounds.top;
    for (final start in [MangaZoomStart.right, MangaZoomStart.left, MangaZoomStart.center]) {
      reader.preferences = reader.preferences.copyWith(zoomStart: start);
      view.layout(_screen, 2);
      expect(view.zoom, 2);
      expect(view.focus.bounds.top, top);
      expect(view.atLeft, start == MangaZoomStart.left);
      expect(view.atRight, start == MangaZoomStart.right);
      if (start == MangaZoomStart.center) expect(view.focus.bounds.center.dx, _screen.width / 2);
    }
  });

  test('连续模式放大到页尾仍需读至右沿，原图平移保留布局代次', () {
    for (final mode in [MangaReadingMode.webtoon, MangaReadingMode.continuousVertical]) {
      final reader = _Reader([_narrow])..preferences = MangaReaderPreferences(mode: mode);
      final view = MangaReaderLayout(reader)..layout(_screen, 1);
      final generation = view.generation;
      view.move(Offset.zero, scale: 2, focalPoint: Offset.zero);
      view.layout(_screen, 1);
      view.move(const Offset(0, -500));
      view.layout(_screen, 1);
      expect(view.atEnd, isTrue);
      expect(view.completed, isFalse);
      view.move(const Offset(-500, 0));
      view.layout(_screen, 1);
      expect(view.completed, isTrue);
      expect(view.generation, generation);
      reader.jumpGeneration++;
      view.layout(_screen, 1);
      expect(view.generation, greaterThan(generation));
    }
  });

  test('切换拆页顺序不能沿用旧半页判完读，重新显示新顺序的第一半', () {
    final reader = _Reader([_wide])..preferences = const MangaReaderPreferences(widePageMode: MangaWidePageMode.split);
    final view = MangaReaderLayout(reader)..layout(_screen, 1);
    expect(view.focus.half, PageHalf.left);
    final generation = view.generation;
    reader.preferences = reader.preferences.copyWith(widePageMode: MangaWidePageMode.splitReverse);
    view.layout(_screen, 1);
    expect(view.generation, greaterThan(generation));
    expect(view.focus.half, PageHalf.right);
    expect(view.completed, isFalse);
    final changed = view.generation;
    view.step(true);
    view.layout(_screen, 1);
    expect(view.generation, changed);
    expect(view.focus.half, PageHalf.left);
    expect(view.isSplitEnd(view.focus), isTrue);
    expect(view.completed, isTrue);
  });

  test('失败页重试后从宽图变窄时重新配对，旧的末组曝光作废', () {
    final reader = _Reader([_wide, _narrow])
      ..preferences = const MangaReaderPreferences(
        mode: MangaReadingMode.ltr,
        doublePageMode: MangaDoublePageMode.always,
        doublePageCoverAlone: false,
      );
    final view = MangaReaderLayout(reader)..layout(_screen, 2);
    expect(view.pages.single.index, 0);
    final initial = view.generation;
    reader.images[0] = null;
    view.layout(_screen, 2);
    reader.images[0] = _narrow;
    view.layout(_screen, 2);
    expect(view.pages.map((page) => page.index), [0, 1]);
    expect(view.generation, greaterThan(initial));
  });

  test('连续短图缩至 0.45 倍仍填满视口，极短图单帧最多排 24 片', () {
    const screen = Size(360, 800);
    for (final mode in [MangaReadingMode.webtoon, MangaReadingMode.continuousVertical]) {
      final reader = _Reader(List.filled(12, const MangaReaderPageProbe(width: 1000, height: 1000)))
        ..preferences = MangaReaderPreferences(mode: mode, webtoonSidePadding: 25, lowMemory: true);
      final view = MangaReaderLayout(reader)..layout(screen, 2);
      view.move(Offset.zero, scale: .45, focalPoint: Offset.zero);
      view.layout(screen, 2);
      expect(view.pages.length, inInclusiveRange(9, 12));
      expect(view.pages[8].tiles, isNotEmpty);
      expect(view.pages.last.bounds.bottom, greaterThanOrEqualTo(screen.height));
      expect(view.label, mode == MangaReadingMode.webtoon ? '第 1 至 10 页' : '第 1 至 9 页');
      final tiny = _Reader(List.filled(1000, const MangaReaderPageProbe(width: 1000, height: 1)))
        ..preferences = reader.preferences;
      final capped = MangaReaderLayout(tiny)..layout(_screen, 2);
      expect(capped.pages, hasLength(24));
    }
  });

  test('条漫非巨图保持适宽，改分页专用偏好不重置条漫倍率', () {
    const screen = Size(360, 800);
    final reader = _Reader(List.filled(12, const MangaReaderPageProbe(width: 9000, height: 2000)))
      ..preferences = const MangaReaderPreferences(mode: MangaReadingMode.webtoon);
    final view = MangaReaderLayout(reader)..layout(screen, 2);
    for (final zoom in [.45, 1.0, 2.0]) {
      view.move(Offset.zero, scale: zoom, focalPoint: Offset.zero);
      view.layout(screen, 2);
      expect(view.pages.first.bounds.width, closeTo(screen.width * zoom, .01));
      reader.preferences = reader.preferences.copyWith(doublePageMode: MangaDoublePageMode.always);
      view.layout(screen, 2);
      expect(view.zoom, zoom);
    }
  });

  test('首张探测失败时仍能前后滚过一屏占位，缩放不改变占位高度', () {
    for (final mode in [MangaReadingMode.webtoon, MangaReadingMode.continuousVertical]) {
      final reader = _Reader([null, _long])
        ..preferences = MangaReaderPreferences(mode: mode, webtoonSidePadding: 20)
        ..initialAnchor = const MangaChapterAnchor(pageIndex: 0, revision: 'current', sequence: 1, y: .8);
      final view = MangaReaderLayout(reader)..layout(_screen, 2);
      reader.failedPages.add(0);
      view.move(Offset.zero, scale: .45, focalPoint: Offset.zero);
      view.layout(_screen, 2);
      expect(view.pages.first.bounds.height, _screen.height);
      expect(view.pages.first.bounds.left, closeTo(_screen.width * .2, .01));
      view.move(const Offset(0, -900));
      view.layout(_screen, 2);
      expect(view.pages.first.index, 1);
      final top = view.focus.bounds.top;
      view.move(const Offset(0, 200));
      view.layout(_screen, 2);
      expect(view.pages.first.index, 0);
      expect(view.pages.last.bounds.top, closeTo(top + 200, 1e-8));
      reader.failedPages.clear();
      view.layout(_screen, 2);
      expect(view.pages.last.bounds.top, closeTo(top + 200, 1e-8));
      reader.failedPages.add(0);
      view.move(const Offset(0, -200));
      view.layout(_screen, 2);
      expect(view.pages.first.index, 1);
      expect(view.focus.bounds.top, closeTo(top, 1e-8));
    }
  });

  test('首张的失败占位不会把同屏已放大的下一张锁在左边', () {
    final reader = _Reader([null, _long])
      ..preferences = const MangaReaderPreferences(mode: MangaReadingMode.webtoon);
    reader.failedPages.add(0);
    final view = MangaReaderLayout(reader)..layout(_screen, 2);
    view.move(Offset.zero, scale: 2, focalPoint: Offset.zero);
    view.layout(_screen, 2);
    view.move(const Offset(0, -600));
    view.layout(_screen, 2);
    expect(view.wideContent, isTrue);
    expect(view.atRight, isFalse);
    view.move(const Offset(-500, 0));
    view.layout(_screen, 2);
    expect(view.pages.last.bounds.right, closeTo(_screen.width, .01));
    expect(view.pages.first.bounds.left, 0);
  });

  test('异步取到宽图尺寸后仍定位至指定的半页，反向退回不遗漏中缝', () {
    final reader = _Reader([null])
      ..preferences = const MangaReaderPreferences(widePageMode: MangaWidePageMode.split)
      ..initialAnchor = const MangaChapterAnchor(
        pageIndex: 0,
        revision: 'current',
        sequence: 5,
        x: .75,
        half: PageHalf.right,
      );
    final view = MangaReaderLayout(reader)..layout(_screen, 3);
    expect(view.focus.tiles, isEmpty);
    reader.images[0] = _wide;
    view.layout(_screen, 3);
    expect(view.focus.half, PageHalf.right);
    expect(view.completed, isTrue);
    final seam = view.focus.anchor('current', view.focus.bounds.topLeft);
    expect(seam.x * 1601, closeTo(800, 1e-8));
    expect(view.step(false), isTrue);
    view.layout(_screen, 3);
    expect(view.focus.half, PageHalf.left);
    expect(view.completed, isFalse);
    expect(view.focus.anchor('current', view.focus.bounds.topRight).x, closeTo(seam.x, 1e-8));
  });

  test('EXIF 镜像和手动旋转组合后，画笔落点、源图坐标反查与显示方向一致', () {
    const anchor = MangaChapterAnchor(pageIndex: 0, revision: 'current', sequence: 3, x: .25, y: .375);
    for (var exif = 1; exif <= 8; exif++) {
      for (final direction in [MangaWidePageMode.rotateCw, MangaWidePageMode.rotateCcw]) {
        final reader = _Reader([
          MangaReaderPageProbe(width: exif >= 5 ? 900 : 1601, height: exif >= 5 ? 1601 : 900, exifOrientation: exif),
        ])..preferences = MangaReaderPreferences(widePageMode: direction);
        final view = MangaReaderLayout(reader)..layout(_screen, 2);
        final page = view.focus;
        final display = exifToDisplay(exif, anchor.x, anchor.y);
        final point = page.project(anchor);
        final clockwise = direction == MangaWidePageMode.rotateCw;
        expect((point.dx - page.bounds.left) / page.bounds.width, closeTo(clockwise ? 1 - display.y : display.y, 1e-8));
        expect((point.dy - page.bounds.top) / page.bounds.height, closeTo(clockwise ? display.x : 1 - display.x, 1e-8));
        final original = page.anchor('current', point);
        expect(original.x, closeTo(anchor.x, 1e-8));
        expect(original.y, closeTo(anchor.y, 1e-8));
      }
    }
  });

  test('自首张逐屏前进与后退，多个宽图截断双页时与领域配对顺序一致', () {
    for (final shift in [true, false]) {
      for (final mode in [MangaReadingMode.rtl, MangaReadingMode.ltr]) {
        for (var mask = 0; mask < 128; mask++) {
          final images = List.generate(7, (i) => (mask & (1 << i)) != 0 ? _wide : _narrow);
          final reader = _Reader(images)
            ..preferences = MangaReaderPreferences(mode: mode, doublePageMode: MangaDoublePageMode.always, doublePageCoverAlone: false)
            ..book = MangaBookReaderSettings(doublePageShift: shift);
          final view = MangaReaderLayout(reader);
          final expected = planDoublePageSpreads(
            images.map((image) => image.width / image.height).toList(),
            rtl: mode == MangaReadingMode.rtl,
            doublePageShift: shift,
          );
          for (final forward in [true, false]) {
            for (final pair in forward ? expected : expected.reversed) {
              view.layout(_screen, 2);
              expect(view.pages.map((page) => page.index), [pair.left, ?pair.right], reason: 'mask=$mask shift=$shift');
              expect(view.focus.index, pair.progress);
              view.step(forward);
            }
          }
        }
      }
    }
  });

  test('连续长图在屏幕旋转时保留原图焦点，前后端点不滚出空白区', () {
    final reader = _Reader([_long])
      ..preferences = const MangaReaderPreferences(mode: MangaReadingMode.webtoon)
      ..initialAnchor = const MangaChapterAnchor(pageIndex: 0, revision: 'current', sequence: 6, y: .65);
    final view = MangaReaderLayout(reader);
    for (final size in [_screen, _screen.flipped]) {
      view.layout(size, 3);
      expect(view.focus.anchor('current', size.center(Offset.zero)).y, closeTo(.65, 1e-8));
      expect(view.focus.tiles.length, lessThan(16));
    }
    view.move(Offset(0, -view.limitAutoScroll(200000)));
    view.layout(_screen.flipped, 3);
    expect(view.completed, isTrue);
    expect(view.pages.last.bounds.bottom, closeTo(view.size.height, 1e-8));
    expect(view.atScrollEnd, isFalse);
    view.move(const Offset(0, -200000));
    view.layout(_screen.flipped, 3);
    expect(view.completed, isTrue);
    expect(view.atScrollEnd, isTrue);
    expect(view.inlineFooterTop, view.pages.last.bounds.bottom);
    expect(view.inlineFooterTop + MangaReaderLayout.inlineEdgeHeight, closeTo(view.size.height, 1e-8));
    view.move(const Offset(0, 200000));
    view.layout(_screen.flipped, 3);
    expect(view.atStart, isTrue);
    expect(view.atScrollStart, isTrue);
    expect(view.inlineHeaderTop, closeTo(0, 1e-8));
  });

  test('条漫默认允许缩出，旧偏好省略时启用，明确关闭可往返', () {
    const defaults = MangaReaderPreferences();
    expect(defaults.webtoonAllowZoomOut, isTrue);
    expect(defaults.toJson(), isNot(contains('webtoonAllowZoomOut')));
    expect(MangaReaderPreferences.fromJson({}).webtoonAllowZoomOut, isTrue);
    final disabled = defaults.copyWith(webtoonAllowZoomOut: false).toJson();
    expect(disabled['webtoonAllowZoomOut'], isFalse);
    expect(MangaReaderPreferences.fromJson(disabled).webtoonAllowZoomOut, isFalse);
  });

  test('首张页首锚点隐藏章节头，同帧多次自动滚动停在正文末尾', () {
    final reader = _Reader([_narrow, _narrow])
      ..preferences = const MangaReaderPreferences(mode: MangaReadingMode.webtoon)
      ..initialAnchor = const MangaChapterAnchor(pageIndex: 0, revision: 'current', sequence: 6, y: 0);
    final view = MangaReaderLayout(reader)..layout(_screen, 3);
    expect(view.pages.first.bounds.top, 0);
    expect(view.inInlineHeader, isFalse);
    for (var i = 0; i < 8; i++) {
      view.move(Offset(0, -view.limitAutoScroll(100)));
    }
    view.layout(_screen, 3);
    expect(view.completed, isTrue);
    expect(view.inlineFooterTop, closeTo(_screen.height, 1e-6));
  });

  test('条漫缩出最小倍率随偏好变化，不影响分页模式', () {
    final reader = _Reader([_long]);
    final view = MangaReaderLayout(reader);
    for (final mode in [MangaReadingMode.webtoon, MangaReadingMode.continuousVertical, MangaReadingMode.vertical]) {
      for (final allowed in [true, false]) {
        reader.preferences = MangaReaderPreferences(mode: mode, webtoonAllowZoomOut: allowed);
        view.layout(_screen, 2);
        view.move(Offset.zero, scale: .2, focalPoint: _screen.center(Offset.zero));
        view.layout(_screen, 2);
        expect(view.zoom, allowed && mode != MangaReadingMode.vertical ? .45 : 1);
        expect(view.pages.single.tiles, isNotEmpty);
      }
    }
  });

  test('捏合时边界有阻尼，松手恢复至各模式的稳定倍率', () {
    for (final mode in MangaReadingMode.values.skip(1)) {
      for (final allowed in [true, false]) {
        final reader = _Reader([_narrow])
          ..preferences = MangaReaderPreferences(mode: mode, webtoonAllowZoomOut: allowed);
        final view = MangaReaderLayout(reader)..layout(_screen, 2);
        void pinch(double zoom, {bool elastic = true}) {
          view.move(Offset.zero, scale: zoom, focalPoint: _screen.center(Offset.zero), elastic: elastic);
          view.layout(_screen, 2);
        }
        final min = view.continuous && allowed ? .45 : 1.0;
        expect(view.elasticZoom(min - .05), inExclusiveRange(min - .05, min));
        pinch(view.elasticZoom(.01));
        expect(view.zoom, !view.continuous ? .72 : allowed ? .38 : .85);
        expect(view.overscrollBeyondInline, 0);
        pinch(view.zoom, elastic: false);
        expect(view.zoom, min);
        pinch(view.elasticZoom(20));
        expect(view.zoom, 8.8);
        pinch(view.zoom, elastic: false);
        expect(view.zoom, 8);
      }
    }
  });

  test('连续竖向逐像素跨过间距，前进和后退都不丢位移', () {
    final reader = _Reader([_narrow, _narrow, _narrow])
      ..preferences = const MangaReaderPreferences(mode: MangaReadingMode.continuousVertical);
    final view = MangaReaderLayout(reader)..layout(_screen, 2);
    final height = view.pages.first.bounds.height;
    view.move(Offset(0, 1 - height));
    view.layout(_screen, 2);
    for (final dy in [-1.0, 1.0]) {
      for (var step = 0; step < 12; step++) {
        final before = view.pages.singleWhere((p) => p.index == 1).bounds.top;
        view.move(Offset(0, dy));
        view.layout(_screen, 2);
        final after = view.pages.singleWhere((p) => p.index == 1).bounds.top;
        expect(after, closeTo(before + dy, 1e-6));
      }
    }
    expect(view.pages.first.bounds.bottom, closeTo(1, 1e-6));
  });

  test('连续章节首尾贴着原图滚动，邻章存在时才允许拉过边缘，回弹不改变锚点', () {
    for (final mode in [MangaReadingMode.webtoon, MangaReadingMode.continuousVertical]) {
      for (final neighbors in [false, true]) {
        final reader = _Reader([_narrow, _narrow, _narrow], neighbors: neighbors)
          ..preferences = MangaReaderPreferences(mode: mode);
        final view = MangaReaderLayout(reader)..layout(_screen, 3);
        void scroll(double dy) {
          view.move(Offset(0, dy), elastic: true);
          view.layout(_screen, 3);
        }
        expect(view.pages.first.bounds.top, 0);
        expect(view.inInlineHeader, isFalse);
        scroll(105);
        expect(view.inlineHeaderExtent, 105);
        expect(view.inlineHeaderTop + 220, view.pages.first.bounds.top);
        expect(view.inInlineHeader, isTrue);
        scroll(300);
        expect(view.overscrollBeyondInline, neighbors ? lessThan(-72) : 0);
        expect(view.inlineHeaderTop, -view.overscrollBeyondInline);
        view.setOverscroll(0);
        view.layout(_screen, 3);
        expect(view.inlineHeaderTop, 0);
        expect(view.step(false), isFalse);
        scroll(-220);
        expect(view.pages.first.bounds.top, 0);
        scroll(-2000);
        expect(view.atScrollEnd, isTrue);
        expect(view.inlineFooterTop + 220, closeTo(_screen.height, 1e-6));
        expect(view.step(true), isFalse);
        scroll(-160);
        final pull = view.overscrollBeyondInline;
        expect(pull, neighbors ? greaterThan(72) : 0);
        expect(view.inlineFooterTop + 220 + pull, closeTo(_screen.height, 1e-6));
        expect(view.inlineFooterTop, view.pages.last.bounds.bottom);
        view.setOverscroll(pull / 2);
        view.layout(_screen, 3);
        expect(view.inlineFooterTop + pull / 2 + 220, closeTo(_screen.height, 1e-6));
        reader.jumpGeneration++;
        view.layout(_screen, 3);
        expect(view.pages.first.bounds.top, 0);
        expect(view.overscrollBeyondInline, 0);
      }
    }
  });

  test('连续阅读同一张宽图的两个半页共用页码、各取所需瓦片，按半页恢复', () {
    for (final mode in [MangaReadingMode.webtoon, MangaReadingMode.continuousVertical]) {
      for (final reverse in [true, false]) {
        final first = reverse ? PageHalf.right : PageHalf.left;
        final second = reverse ? PageHalf.left : PageHalf.right;
        final reader = _Reader([_wide])
          ..preferences = MangaReaderPreferences(
            mode: mode,
            widePageMode: reverse ? MangaWidePageMode.splitReverse : MangaWidePageMode.split,
          );
        final view = MangaReaderLayout(reader)..layout(_screen, 3);
        expect(view.pages.map((p) => p.half), [first, second]);
        expect(view.pages.map((p) => p.index), [0, 0]);
        expect(view.pages.every((p) => p.tiles.isNotEmpty), isTrue);
        expect(view.completed, isFalse);
        view.move(const Offset(0, -400));
        view.layout(_screen, 3);
        expect(view.focus.half, second);
        expect(view.completed, isTrue);
        reader.initialAnchor = view.focus.anchor('current', _screen.center(Offset.zero));
        final restored = MangaReaderLayout(reader)..layout(_screen, 3);
        expect(restored.focus.half, second);
        expect(restored.focus.bounds.top, closeTo(view.focus.bounds.top, 1e-6));
      }
    }
  });

  test('反向滚入尚未探测的上一页，探测后显示长图底部且当前页不跳动', () {
    final reader = _Reader([null, _long])
      ..preferences = const MangaReaderPreferences(mode: MangaReadingMode.webtoon)
      ..pageIndex = 1;
    final view = MangaReaderLayout(reader)..layout(_screen, 2);
    view.move(const Offset(0, 136));
    view.layout(_screen, 2);
    expect(view.pages.first.probe, isNull);
    final top = view.pages.last.bounds.top;
    expect(top, closeTo(136, 1e-6));
    reader.images[0] = _long;
    view.layout(_screen, 2);
    expect(view.pages.first.tiles.last.core.y, greaterThan(99000));
    expect(view.pages.last.bounds.top, closeTo(top, 1e-6));
  });

  test('跳到不足一屏的末页，向前补图探测后仍贴着页尾', () {
    final reader = _Reader([null, _wide])
      ..preferences = const MangaReaderPreferences(mode: MangaReadingMode.continuousVertical)
      ..pageIndex = 1;
    final view = MangaReaderLayout(reader)..layout(_screen, 2);
    expect(view.pages.first.probe, isNull);
    final top = view.pages.last.bounds.top;
    expect(view.inlineFooterTop + 220, closeTo(_screen.height, 1e-6));
    reader.images[0] = _long;
    view.layout(_screen, 2);
    expect(view.pages.first.tiles.last.core.y, greaterThan(99000));
    expect(view.pages.last.index, 1);
    expect(view.pages.last.bounds.top, closeTo(top, 1e-6));
  });

  test('单页与多页极端画幅的可见区仍可在低内存档上传全部瓦片', () {
    for (final mode in MangaReadingMode.values.skip(1)) {
      for (final scale in MangaScaleMode.values) {
        for (final size in [_screen, _screen.flipped, const Size(1440, 2560)]) {
          for (final image in const [
            _long,
            MangaReaderPageProbe(width: 100000, height: 100000),
            MangaReaderPageProbe(width: 100000, height: 1),
            MangaReaderPageProbe(width: 4000, height: 60000),
          ]) {
            final reader = _Reader(List.filled(12, image))
              ..preferences = MangaReaderPreferences(
                mode: mode,
                scaleMode: scale,
                lowMemory: true,
                doublePageMode: MangaDoublePageMode.always,
              );
            final view = MangaReaderLayout(reader)..layout(size, 3);
            final tiles = view.pages.expand((page) => page.tiles);
            final bytes = tiles.fold<int>(0, (sum, tile) => sum + tile.byteLength);
            expect(bytes, inInclusiveRange(1, 44 << 20), reason: '$mode $scale $size ${image.width}×${image.height}');
          }
        }
      }
    }
  });

  test('双页适高时屏外末页不能提前判完读，平移露出末沿后才完成', () {
    const square = MangaReaderPageProbe(width: 800, height: 800);
    for (final mode in [MangaReadingMode.ltr, MangaReadingMode.rtl]) {
      final reader = _Reader(const [square, square])
        ..preferences = MangaReaderPreferences(
          mode: mode,
          scaleMode: MangaScaleMode.fitHeight,
          doublePageMode: MangaDoublePageMode.always,
          doublePageCoverAlone: false,
        );
      final view = MangaReaderLayout(reader)..layout(const Size(400, 800), 1);
      expect(view.focus.index, 1);
      expect(view.focus.visibleSource.isEmpty, isTrue);
      expect(view.focus.tiles, isEmpty);
      expect(view.completed, isFalse);
      view.move(Offset(mode == MangaReadingMode.ltr ? -1200 : 1200, 0));
      view.layout(const Size(400, 800), 1);
      expect(view.focus.visibleSource.isEmpty, isFalse);
      expect(view.focus.tiles, isNotEmpty);
      expect(view.completed, isTrue);
    }
  });
}
