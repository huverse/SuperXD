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
  _Reader(this.images)
    : session = MangaReaderChapterSession(
        chapter: MangaChapterRecord(
          id: 1,
          mangaId: 1,
          data: BackupChapter(name: '合成第1话', url: 'book/1'),
        ),
        pages: List.generate(images.length, (i) => MangaReaderPageDescriptor(pageIndex: i)),
        revision: 'current',
      );

  final List<MangaReaderPageProbe?> images;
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
    view.move(const Offset(0, -200000));
    view.layout(_screen.flipped, 3);
    expect(view.completed, isTrue);
    expect(view.pages.last.bounds.bottom, closeTo(view.size.height, 1e-8));
    view.move(const Offset(0, 200000));
    view.layout(_screen.flipped, 3);
    expect(view.atStart, isTrue);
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
        expect(view.zoom, allowed && mode != MangaReadingMode.vertical ? .5 : 1);
        expect(view.pages.single.tiles, isNotEmpty);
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
}
