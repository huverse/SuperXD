import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart' show Matrix4;
import 'package:flutter_test/flutter_test.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/domain/manga_reader_geometry.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_controller.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_layout.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_painter.dart';

void main() {
  test('单漫模式和方向各自只替换 viewer_flags 的三个位', () {
    const unknown = 0x4020ffc0;
    const original = unknown | 0x3f;
    expect(mangaViewerModeOf(original), MangaReadingMode.followDefault);
    expect(mangaViewerOrientationOf(original), MangaReaderOrientation.followDefault);
    for (final mode in MangaReadingMode.values) {
      final changed = withMangaViewerMode(original, mode);
      expect(changed & ~7, unknown | 0x38);
      expect(mangaViewerModeOf(changed), mode);
      for (final orientation in MangaReaderOrientation.values) {
        final flags = withMangaViewerOrientation(changed, orientation);
        expect(flags & ~0x38, unknown | mode.index);
        expect(mangaViewerModeOf(flags), mode);
        expect(mangaViewerOrientationOf(flags), orientation);
      }
    }
  });

  test('全局偏好只回退损坏字段，保留隐身状态，不跟随自身默认值', () {
    const defaults = MangaReaderPreferences();
    final preferences = MangaReaderPreferences.fromJson({
      'mode': 'followDefault',
      'orientation': 'followDefault',
      'scaleMode': 'unknown',
      'autoScrollSeconds': 121,
      'brightness': -1.01,
      'filterColor': -1,
      'incognito': true,
      'tapLayout': 'disabled',
    });
    expect(preferences.toJson(), defaults.copyWith(incognito: true, tapLayout: MangaTapLayout.disabled).toJson());
    final limits = preferences.copyWith(brightness: -1, autoScrollSeconds: 120, filterColor: 0xffffffff);
    expect(MangaReaderPreferences.fromJson(limits.toJson()).toJson(), limits.toJson());
  });

  test('EXIF 1 至 8 的旋转与镜像都能按原图坐标恢复，转置后交换宽高', () {
    // 非对称且能以二进制精确表示的点，分别核对正向和反向，避免两边同错。
    const display = [
      (.125, .75),
      (.875, .75),
      (.875, .25),
      (.125, .25),
      (.75, .125),
      (.25, .125),
      (.25, .875),
      (.75, .875),
    ];
    for (final (index, (x, y)) in display.indexed) {
      final orientation = index + 1;
      expect(exifToDisplay(orientation, .125, .75), (x: x, y: y), reason: 'EXIF $orientation');
      expect(exifToSource(orientation, x, y), (x: .125, y: .75), reason: 'EXIF $orientation');
      expect(
        exifDisplaySize(orientation, 851, 60000),
        orientation <= 4 ? (width: 851, height: 60000) : (width: 60000, height: 851),
      );
    }
  });

  test('巨图判定按任一单边与总像素的严格上限', () {
    expect(const MangaReaderPageProbe(width: 5000, height: 5000).giant, isFalse);
    expect(const MangaReaderPageProbe(width: 5001, height: 5000).giant, isTrue);
    expect(const MangaReaderPageProbe(width: 16384, height: 16).giant, isFalse);
    expect(const MangaReaderPageProbe(width: 16385, height: 16).giant, isTrue);
    expect(const MangaReaderPageProbe(width: 16, height: 16385).giant, isTrue);
  });

  test('底图以整页为单位，选取单边和字节预算内最清晰的采样档位', () {
    for (final (w, h, standard, low) in [
      (2674, 3840, 2, 4),
      (2048, 2048, 1, 2),
      (2049, 1, 2, 2),
      (1280, 1228, 1, 1),
      (1280, 1229, 1, 2),
      (1281, 1, 1, 2),
      (4097, 6001, 4, 8),
      (1024, 10240, 8, 8),
      (1024, 10241, 8, null),
      (16384, 1, 8, null),
      (16385, 1, null, null),
      (5001, 5000, null, null),
    ]) {
      final probe = MangaReaderPageProbe(width: w, height: h);
      for (final lowMemory in [false, true]) {
        final spec = planReaderBaseTile(probe, lowMemory: lowMemory);
        expect(spec?.sampleSize, lowMemory ? low : standard, reason: '$w × $h');
        if (spec == null) continue;
        expect(spec.source, (x: 0, y: 0, width: w, height: h));
        expect(spec.core, spec.source);
        expect(spec.outputWidth, (w / spec.sampleSize).ceil());
        expect(spec.outputHeight, (h / spec.sampleSize).ceil());
        expect(spec.byteLength, lessThanOrEqualTo((lowMemory ? 6 : 16) << 20));
      }
    }
  });

  test('旋转拆页与底图使用相同的原图坐标，同档不再查找瓦片', () async {
    const base = MangaReaderTileSpec(source: (x: 0, y: 0, width: 32, height: 16), sampleSize: 2);
    final image = await _raster((canvas) {
      canvas.drawColor(const ui.Color(0xffff0000), ui.BlendMode.src);
      canvas.drawRect(const ui.Rect.fromLTWH(8, 0, 8, 4), ui.Paint()..color = const ui.Color(0xff0000ff));
      canvas.drawRect(const ui.Rect.fromLTWH(8, 4, 8, 4), ui.Paint()..color = const ui.Color(0xff00ff00));
    }, 16, 8);
    // 顺时针转九十度，只展示原图右半边。
    final page = ReaderPagePlacement(
      0, const ui.Rect.fromLTWH(0, 0, 16, 16),
      Matrix4(0, 1, 0, 0, -1, 0, 0, 0, 0, 0, 1, 0, 16, -16, 0, 1),
      const MangaReaderPageProbe(width: 32, height: 16), PageHalf.right,
    )..tiles = [base];
    final painter = MangaReaderPainter(
      controller: _PainterReader(), pages: [page], baseImage: (_) => image, baseSpec: (_) => base,
    );
    final pixels = await _paint(painter);
    expect(pixels.getUint32((8 * 32 + 12) * 4), 0x0000ffff);
    expect(pixels.getUint32((8 * 32 + 4) * 4), 0x00ff00ff);
    expect(pixels.getUint32((8 * 32 + 24) * 4), 0);
  });

  test('半透明图片每处只绘最清晰的一档，粗瓦片和底图只补缺失核心', () async {
    const lower = MangaReaderTileSpec(source: (x: 0, y: 0, width: 32, height: 16), sampleSize: 4);
    const base = MangaReaderTileSpec(source: (x: 0, y: 0, width: 32, height: 16), sampleSize: 2);
    final lowest = await _raster((c) => c.drawColor(const ui.Color(0xff00ff00), ui.BlendMode.src), 8, 4);
    final coarse = await _raster((c) => c.drawColor(const ui.Color(0x800000ff), ui.BlendMode.src), 16, 8);
    final fine = await _raster((c) => c.drawColor(const ui.Color(0x80ff0000), ui.BlendMode.src), 16, 16);
    final page = ReaderPagePlacement(
      0, const ui.Rect.fromLTWH(0, 0, 32, 16), Matrix4.identity(),
      const MangaReaderPageProbe(width: 32, height: 16), null,
    )..tiles = const [
      MangaReaderTileSpec(source: (x: 0, y: 0, width: 16, height: 16)),
      MangaReaderTileSpec(source: (x: 16, y: 0, width: 16, height: 16)),
    ];
    for (final hasBase in [true, false]) {
      final painter = MangaReaderPainter(
        controller: _PainterReader(fine), pages: [page],
        baseImage: (_) => hasBase ? coarse : null, baseSpec: (_) => hasBase ? base : null,
        fallbackTiles: (_, _) => hasBase ? fail('有底图时不应再查粗瓦片') :
            [(spec: lower, image: lowest), (spec: base, image: coarse)],
      );
      final pixels = await _paint(painter);
      expect(pixels.getUint32((8 * 32 + 15) * 4), 0x80000080);
      expect(pixels.getUint32((8 * 32 + 16) * 4), 0x00008080);
    }
  });

  test('巨图从原图缩到二倍采样时，多块高清纹理在中缝无重叠地补位', () async {
    final red = await _raster((c) => c.drawColor(const ui.Color(0x80ff0000), ui.BlendMode.src), 17, 16);
    final blue = await _raster((c) => c.drawColor(const ui.Color(0x800000ff), ui.BlendMode.src), 17, 16);
    const left = MangaReaderTileSpec(
      source: (x: 0, y: 0, width: 17, height: 16), core: (x: 0, y: 0, width: 16, height: 16),
    );
    const right = MangaReaderTileSpec(
      source: (x: 15, y: 0, width: 17, height: 16), core: (x: 16, y: 0, width: 16, height: 16),
    );
    final page = ReaderPagePlacement(
      0, const ui.Rect.fromLTWH(0, 0, 32, 16), Matrix4.identity(),
      const MangaReaderPageProbe(width: 32, height: 60000), null,
    )..tiles = const [MangaReaderTileSpec(source: (x: 0, y: 0, width: 32, height: 16), sampleSize: 2)];
    final pixels = await _paint(MangaReaderPainter(
      controller: _PainterReader(red), pages: [page],
      fallbackTiles: (_, _) => [(spec: left, image: red), (spec: right, image: blue)],
    ));
    expect(pixels.getUint32((8 * 32 + 15) * 4), 0x80000080);
    expect(pixels.getUint32((8 * 32 + 16) * 4), 0x00008080);
  });

  for (final height in [16383, 16384, 16385, 60000, 100000]) {
    test('$height 像素长图按可见区规划，含保护边不超预算，尾端不足一块也覆盖', () {
      const width = 1521;
      for (final (scale, sample) in [(1.5, 1), (.5, 2), (.25, 4), (.03, 8)]) {
        final visible = (x: 0, y: height - 1301, width: width, height: 1301);
        final tiles = planReaderTiles(width: width, height: height, visible: visible, physicalScale: scale);
        final covered = <MangaRect>{};
        for (final tile in tiles) {
          final core = tile.core;
          final source = tile.source;
          expect(tile.sampleSize, sample);
          expect(covered.add(core), isTrue);
          final left = math.max(0, core.x - sample);
          final top = math.max(0, core.y - sample);
          expect(source, (
            x: left,
            y: top,
            width: math.min(width, core.x + core.width + sample) - left,
            height: math.min(height, core.y + core.height + sample) - top,
          ));
          expect(tile.outputWidth, (source.width / sample).ceil());
          expect(tile.outputHeight, (source.height / sample).ceil());
          expect(math.max(tile.outputWidth, tile.outputHeight), lessThanOrEqualTo(514));
          expect(tile.byteLength, tile.outputWidth * tile.outputHeight * 4);
          expect(tile.byteLength, lessThanOrEqualTo(514 * 514 * 4));
        }
        // 边缘块的核心与可见矩形相交，核心不能只从视口起点切起。
        final step = sample * 512;
        expect(covered, {
          for (var y = visible.y ~/ step * step; y < height; y += step)
            for (var x = 0; x < width; x += step)
              (x: x, y: y, width: math.min(step, width - x), height: math.min(step, height - y)),
        });
      }
    });
  }

  test('内部瓦片四向各留一像素，整块对齐的可见区不多取相邻行或列', () {
    final tile = planReaderTiles(
      width: 60000,
      height: 2000,
      visible: (x: 1024, y: 512, width: 512, height: 512),
    ).single;
    expect(tile.core, (x: 1024, y: 512, width: 512, height: 512));
    expect(tile.source, (x: 1023, y: 511, width: 514, height: 514));
    expect(tile.byteLength, 1056784);
  });

  test('可见区截断到原图，半开边界避免反复取相邻块', () {
    List<MangaReaderTileSpec> visible(MangaRect rect) => planReaderTiles(width: 600, height: 600, visible: rect);
    final first = visible((x: -8, y: -9, width: 520, height: 521)).single;
    final same = visible((x: 511, y: 511, width: 1, height: 1)).single;
    expect(first, same);
    expect(first.hashCode, same.hashCode);
    expect(first.source, (x: 0, y: 0, width: 513, height: 513));
    expect(visible((x: 511, y: 511, width: 2, height: 2)), hasLength(4));
    expect(visible((x: 0, y: 600, width: 1, height: 1)), isEmpty);
    expect(visible((x: 0, y: 0, width: 0, height: 1)), isEmpty);
    expect(() => planReaderTiles(width: 1, height: 1, physicalScale: double.nan), throwsArgumentError);
    expect(() => planReaderTiles(width: 1, height: 0), throwsRangeError);
  });

  test('窄条漫全程分片，输出与条带两端都受限', () {
    const height = 100000;
    final strips = planReaderTiles(width: 71, height: height);
    var end = 0;
    for (final strip in strips) {
      expect(strip.core.y, end);
      expect((strip.core.x, strip.core.width), (0, 71));
      expect(strip.outputHeight, inInclusiveRange(1, 1024));
      expect(strip.outputWidth, 71);
      end += strip.core.height;
    }
    expect(end, height);
  });

  test('奇偶宽拆页共享中缝，两侧不重叠也不丢列', () {
    for (final width in [2, 3, 1000, 1001, 16385]) {
      final halves = splitReaderPage(width, 700);
      final mid = width ~/ 2;
      expect(halves.left, (x: 0, y: 0, width: mid, height: 700));
      expect(halves.right, (x: mid, y: 0, width: width - mid, height: 700));
    }
  });

  test('双页按阅读方向排版，进度取靠后原页，宽页截断配对', () {
    const ratios = [.6, 1.2, .8, 1.201, .6, .9];
    for (final rtl in [false, true]) {
      final spreads = planDoublePageSpreads(ratios, rtl: rtl);
      expect(spreads.map((s) => (s.left, s.right, s.progress)), [
        rtl ? (1, 0, 1) : (0, 1, 1),
        (2, null, 2),
        (3, null, 3),
        rtl ? (5, 4, 5) : (4, 5, 5),
      ]);
    }
  });

  test('奇偶纠偏将首张独立，末张落单仍保留', () {
    final spreads = planDoublePageSpreads([.6, .6, .6, .6], rtl: true, doublePageShift: true);
    expect(spreads.map((s) => (s.left, s.right, s.progress)), [(0, null, 0), (2, 1, 2), (3, null, 3)]);
    expect(planDoublePageSpreads([], doublePageShift: true), isEmpty);
  });

  test('黑白边按原采样范围裁切，条漫保留上下接缝，低对比度保留原图', () {
    for (final edge in [0, 255]) {
      final sample = _sample(edge: edge);
      expect(detectCropBorders(sample), (x: 8, y: 8, width: 84, height: 84));
      expect(detectCropBorders(sample, webtoon: true), (x: 8, y: 0, width: 84, height: 100));
      final wide = detectCropBorders(_sample(edge: edge, border: 16));
      expect(wide, (x: 12, y: 12, width: 76, height: 76));
    }
    expect(detectCropBorders(_sample(edge: 255, lowContrast: true)), (x: 0, y: 0, width: 100, height: 100));
  });

  test('采样按 stride 逐行读取，超过一百万像素原样保留', () {
    const stride = 4008;
    final bytes = Uint8List(stride * 1000);
    for (var row = 0; row < 1000; row++) {
      final start = row * stride;
      bytes.fillRange(start, start + 4004, 255);
      if (row < 50 || row >= 950) continue;
      for (var pixel = start + 200; pixel < start + 3800; pixel += 4) {
        bytes[pixel] = 60;
      }
    }
    MangaRect crop(int width) =>
        detectCropBorders(MangaReaderTilePixels(pixels: bytes, width: width, height: 1000, stride: stride));
    expect(crop(1000), (x: 50, y: 50, width: 900, height: 900));
    expect(crop(1001), (x: 0, y: 0, width: 1001, height: 1000));
  });

  test('五种热区逐格命中，水平镜像适用于全部布局，左右导航另按 RTL 翻转', () {
    const previous = MangaTapAction.previous, menu = MangaTapAction.menu, next = MangaTapAction.next;
    const zones = {
      MangaTapLayout.rightAndLeft: [
        [previous, menu, next],
        [previous, menu, next],
        [previous, menu, next],
      ],
      MangaTapLayout.lShaped: [
        [previous, previous, previous],
        [previous, menu, next],
        [next, next, next],
      ],
      MangaTapLayout.edge: [
        [next, menu, next],
        [next, menu, next],
        [next, previous, next],
      ],
      MangaTapLayout.kindlish: [
        [menu, menu, menu],
        [previous, next, next],
        [previous, next, next],
      ],
      MangaTapLayout.disabled: [
        [menu, menu, menu],
        [menu, menu, menu],
        [menu, menu, menu],
      ],
    };
    for (final layout in MangaTapLayout.values) {
      final grid = zones[layout]!;
      final directional = layout == MangaTapLayout.rightAndLeft;
      for (final (row, y) in [.1, .5, .9].indexed) {
        for (final (column, x) in [.1, .5, .9].indexed) {
          final reason = '$layout x=$x y=$y';
          expect(hitTestTapZone(layout, x, y), grid[row][column], reason: reason);
          expect(hitTestTapZone(layout, x, y, mirror: true), grid[row][2 - column], reason: reason);
          final rtlColumn = directional ? 2 - column : column;
          expect(hitTestTapZone(layout, x, y, rtl: true), grid[row][rtlColumn], reason: reason);
          expect(hitTestTapZone(layout, x, y, rtl: true, mirror: true), grid[row][2 - rtlColumn], reason: reason);
        }
      }
    }
  });

  test('缓存预留占预算，按实际字节修正，淘汰最近最少使用且未固定的纹理', () {
    final evicted = <String>[];
    final cache = MangaByteLruCache<int, String>(maxBytes: 100, onEvict: evicted.add);
    expect(cache.reserve(1, 60), isTrue);
    expect(cache.reserve(2, 41), isFalse);
    expect(cache.usedBytes, 60);
    expect(cache.put(1, '甲', 30), isTrue);
    expect(cache.usedBytes, 30);
    expect(cache.reserve(2, 30), isTrue);
    expect(cache.put(2, '乙', 30), isTrue);
    expect(cache[1], '甲');
    expect(cache.reserve(3, 50), isTrue);
    expect(evicted, ['乙']);
    expect(cache[2], isNull);
    expect(cache.put(3, '丙', 60), isTrue);
    expect(cache.usedBytes, 90);
    expect(cache.pin(1), isTrue);
    expect(cache[3], '丙');
    expect(cache.reserve(4, 70), isTrue);
    expect(evicted, ['乙', '丙']);
    expect(cache.usedBytes, 100);
    expect(cache.reserve(5, 1), isFalse);
    cache.unpin(1);
    expect(cache.reserve(5, 30), isTrue);
    expect(evicted, ['乙', '丙', '甲']);
    cache.remove(4);
    expect(cache.usedBytes, 30);
    expect(cache.put(5, '戊', 25), isTrue);
    cache.clear();
    cache.clear();
    expect(cache.usedBytes, 0);
    expect(evicted, ['乙', '丙', '甲', '戊']);
  });

  test('纹理实际字节超限时撤销预留，多重固定解除前不会淘汰', () {
    final evicted = <String>[];
    final cache = MangaByteLruCache<int, String>(maxBytes: 40, onEvict: evicted.add);
    expect(cache.put(1, '甲', 20), isTrue);
    expect(cache.pin(1), isTrue);
    expect(cache.pin(1), isTrue);
    cache.unpin(1);
    expect(cache.reserve(2, 20), isTrue);
    expect(cache.reserve(2, 20), isFalse);
    expect(cache.put(2, '乙', 21), isFalse);
    expect(cache.usedBytes, 20);
    expect(evicted, isEmpty);
    cache.unpin(1);
    expect(cache.reserve(2, 21), isTrue);
    expect(cache.usedBytes, 21);
    expect(evicted, ['甲']);
    cache.clear();
  });

  for (final (budget, maxBytes) in [(64, MangaByteLruCache.lowMemoryBytes), (160, MangaByteLruCache.standardBytes)]) {
    test('$budget MiB 档按最坏瓦片预留，超限一字节也拒绝，撤销后可重用', () {
      expect(maxBytes, budget << 20);
      final cache = MangaByteLruCache<int, int>(maxBytes: maxBytes, onEvict: (_) => fail('未提交瓦片不触发淘汰'));
      const worstTile = 514 * 514 * 4;
      final capacity = (budget << 20) ~/ worstTile;
      for (var i = 0; i < capacity; i++) {
        expect(cache.reserve(i, worstTile), isTrue);
      }
      expect(cache.usedBytes, capacity * worstTile);
      expect(cache.reserve(capacity, maxBytes - cache.usedBytes + 1), isFalse);
      cache.remove(0);
      expect(cache.reserve(capacity, worstTile), isTrue);
      cache.clear();
      expect(cache.usedBytes, 0);
    });
  }

  test('预取随速度向翻页方向偏移，低内存与极端速度下有上限', () {
    final slow = computePrefetchWindow(pagesPerSecond: .1);
    final fast = computePrefetchWindow(pagesPerSecond: 12);
    final reverse = computePrefetchWindow(pagesPerSecond: -12);
    final lowMemory = computePrefetchWindow(pagesPerSecond: 12, lowMemory: true);
    expect(fast.ahead, greaterThan(slow.ahead));
    expect(fast.ahead, greaterThan(fast.behind));
    expect(reverse, (ahead: fast.behind, behind: fast.ahead));
    expect(lowMemory.ahead + lowMemory.behind, lessThan(fast.ahead + fast.behind));
    expect(computePrefetchWindow(pagesPerSecond: 1e12), fast);
  });
}

class _PainterReader extends Fake implements MangaReaderController {
  _PainterReader([this.fine]);
  final ui.Image? fine;

  @override
  MangaReaderPreferences preferences = const MangaReaderPreferences();

  @override
  ui.Image? image(int index, MangaReaderTileSpec spec) {
    if (fine == null) fail('同档瓦片不应重复绘制');
    return spec.sampleSize == 1 && spec.core.x == 0 ? fine : null;
  }
}

Future<ui.Image> _raster(void Function(ui.Canvas) draw, int width, int height) async {
  final recorder = ui.PictureRecorder();
  draw(ui.Canvas(recorder));
  final picture = recorder.endRecording();
  try {
    final image = await picture.toImage(width, height);
    addTearDown(image.dispose);
    return image;
  } finally {
    picture.dispose();
  }
}

Future<ByteData> _paint(MangaReaderPainter painter) async {
  final image = await _raster((c) => painter.paint(c, const ui.Size(32, 16)), 32, 16);
  return (await image.toByteData())!;
}

// 边缘纯色，内部交替使用深色和浅色，让四个裁边方向都能观察到对比。
MangaReaderTilePixels _sample({required int edge, int border = 8, bool lowContrast = false}) {
  final bytes = Uint8List(100 * 100 * 4);
  for (var y = 0; y < 100; y++) {
    for (var x = 0; x < 100; x++) {
      final i = (y * 100 + x) * 4;
      final inside = x >= border && x < 100 - border && y >= border && y < 100 - border;
      final value = inside ? (lowContrast ? 250 : ((x + y).isEven ? 40 : 200)) : edge;
      bytes.fillRange(i, i + 3, value);
      bytes[i + 3] = 255;
    }
  }
  return MangaReaderTilePixels(pixels: bytes, width: 100, height: 100, stride: 400);
}
