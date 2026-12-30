// 依 Mihon e4329370 (Apache-2.0) 的阅读模式语义独立实现。
import 'dart:collection';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/material.dart' show kMinInteractiveDimension;
import 'package:flutter/widgets.dart' show Matrix4, MatrixUtils, MediaQueryData;
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/domain/manga_reader_geometry.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_controller.dart';

// 始终在窗口坐标系里选同一条竖向折痕。零宽折痕也要分屏，不能用 overlaps 过滤。
Rect? mangaReaderHinge(MediaQueryData media) {
  for (final feature in media.displayFeatures) {
    if (feature.type != DisplayFeatureType.hinge && feature.type != DisplayFeatureType.fold) continue;
    final bounds = feature.bounds;
    if (bounds.height > bounds.width && bounds.left > 0 && bounds.right < media.size.width &&
        bounds.bottom > 0 && bounds.top < media.size.height) {
      return bounds;
    }
  }
  return null;
}

/// 单独呈现的内容放在较宽的一屏，等宽时放右屏。
Rect mangaReaderPane(Size size, Rect? hinge) {
  if (hinge == null) return Offset.zero & size;
  return hinge.left > size.width - hinge.right
      ? Rect.fromLTRB(0, 0, hinge.left, size.height)
      : Rect.fromLTRB(hinge.right, 0, size.width, size.height);
}

Rect _rect(MangaRect r) => Rect.fromLTWH(r.x.toDouble(), r.y.toDouble(), r.width.toDouble(), r.height.toDouble());

/// 一块原页可以是单页、半张宽图或一组双页中的一页。
/// 用同一矩阵绘制瓦片和反查锚点，所有 EXIF 镜像与用户旋转都在裁边前确定。
class ReaderPagePlacement {
  ReaderPagePlacement(this.index, this.bounds, this.transform, this.probe, this.half, {this.pane})
    : _inverse = Matrix4.inverted(transform);

  final int index;
  final Rect bounds;
  final Rect? pane;
  final Matrix4 transform;
  final Matrix4 _inverse;
  final MangaReaderPageProbe? probe;
  final PageHalf? half;
  List<MangaReaderTileSpec> tiles = const [];
  Rect visibleSource = Rect.zero;

  Rect get source => MatrixUtils.transformRect(_inverse, bounds);

  Offset project(MangaChapterAnchor anchor) =>
      MatrixUtils.transformPoint(transform, Offset(anchor.x * probe!.width, anchor.y * probe!.height));

  MangaChapterAnchor anchor(String revision, Offset center) {
    final point = MatrixUtils.transformPoint(_inverse, center);
    return MangaChapterAnchor(
      pageIndex: index,
      revision: revision,
      sequence: 0,
      x: (point.dx / probe!.width).clamp(0.0, 1.0),
      y: (point.dy / probe!.height).clamp(0.0, 1.0),
      half: half,
    );
  }

  void plan(Rect viewport, double pixelRatio) {
    final p = probe;
    final clip = viewport.intersect(bounds);
    if (p == null || clip.isEmpty) {
      visibleSource = Rect.zero;
      tiles = const [];
      return;
    }
    final visible = MatrixUtils.transformRect(_inverse, clip);
    visibleSource = visible;
    final x = visible.left.floor();
    final y = visible.top.floor();
    tiles = planReaderTiles(
      width: p.width,
      height: p.height,
      visible: (x: x, y: y, width: visible.right.ceil() - x, height: visible.bottom.ceil() - y),
      physicalScale: pixelRatio == 0
          ? .125
          : pixelRatio *
                math.max(
                  transform.storage[0].abs() + transform.storage[1].abs(),
                  transform.storage[4].abs() + transform.storage[5].abs(),
                ),
    );
  }
}

class _Slice {
  _Slice(this.index, this.probe, this.half, this.orientation, this.crop, this.size);

  final int index;
  final MangaReaderPageProbe? probe;
  final PageHalf? half;
  final int orientation;
  final Rect crop;
  final Size size;

  ReaderPagePlacement place(Rect bounds, {Rect? pane}) {
    // 按 EXIF 变换三个基准点，得到从原图像素直接映射到视口的仿射矩阵。
    final p = probe;
    final w = p?.width ?? 1;
    final h = p?.height ?? 1;
    final display = exifDisplaySize(orientation, w, h);
    Offset point(double x, double y) {
      final a = exifToDisplay(orientation, x, y);
      return Offset(
        bounds.left + (a.x * display.width - crop.left) * bounds.width / crop.width,
        bounds.top + (a.y * display.height - crop.top) * bounds.height / crop.height,
      );
    }

    final origin = point(0, 0);
    final dx = (point(1, 0) - origin) / w.toDouble();
    final dy = (point(0, 1) - origin) / h.toDouble();
    final matrix = Matrix4(dx.dx, dx.dy, 0, 0, dy.dx, dy.dy, 0, 0, 0, 0, 1, 0, origin.dx, origin.dy, 0, 1);
    return ReaderPagePlacement(index, pane == null ? bounds : bounds.intersect(pane), matrix, p, half, pane: pane);
  }
}

class MangaReaderLayout {
  MangaReaderLayout(this.reader);

  final MangaReaderController reader;
  MangaReaderPreferences get _prefs => reader.preferences;
  bool get rtl => reader.mode == MangaReadingMode.rtl;
  bool get continuous => reader.mode == MangaReadingMode.webtoon || reader.mode == MangaReadingMode.continuousVertical;
  bool get vertical => reader.mode == MangaReadingMode.vertical || continuous;
  double get settledMinZoom => continuous && _prefs.webtoonAllowZoomOut ? .45 : 1;
  double get settledMaxZoom => 8;
  double get interactiveMinZoom => !continuous ? .72 : _prefs.webtoonAllowZoomOut ? .38 : .85;
  double get interactiveMaxZoom => 8.8;

  double elasticZoom(double scale) {
    final settled = scale.clamp(settledMinZoom, settledMaxZoom);
    return (settled + (scale - settled) * .4).clamp(interactiveMinZoom, interactiveMaxZoom);
  }

  static const double inlineEdgeHeight = 220;
  double _overscroll = 0;
  double get overscrollBeyondInline => _overscroll;
  double get inlineHeaderTop => _content.top - inlineEdgeHeight;
  double get inlineFooterTop => _content.bottom;
  double get inlineHeaderExtent => atStart ? _content.top.clamp(0.0, inlineEdgeHeight) : 0;
  double get inlineFooterExtent => atEnd ? (size.height - _content.bottom).clamp(0.0, inlineEdgeHeight) : 0;
  bool get inInlineHeader => continuous && inlineHeaderExtent > 0;
  bool get inInlineFooter => continuous && inlineFooterExtent > 0;
  bool get atScrollStart => !continuous ? atStart : inlineHeaderExtent >= inlineEdgeHeight - .01;
  bool get atScrollEnd => !continuous ? atEnd : !inInlineHeader && inlineFooterExtent >= inlineEdgeHeight - .01;

  void setOverscroll(double value) {
    _overscroll = value;
  }

  bool get _paired => usesDoublePages(reader, size);
  static bool usesDoublePages(MangaReaderController reader, Size size) =>
      reader.mode != MangaReadingMode.webtoon &&
      reader.mode != MangaReadingMode.continuousVertical &&
      switch (reader.preferences.doublePageMode) {
        MangaDoublePageMode.never => false,
        MangaDoublePageMode.always => true,
        MangaDoublePageMode.wide => size.width > size.height || size.width >= 600,
      };
  double get _gap => reader.mode == MangaReadingMode.continuousVertical ? CampusGap.small : 0.0;
  final _wide = SplayTreeMap<int, bool>();
  int _firstPair = 0;
  bool _wasContinuous = false;
  int _jump = -1;
  int _generation = 0;
  int get generation => _generation;
  (int, String)? _chapter;
  Record? _settings;
  MangaWidePageMode? _widePageMode;
  MangaZoomStart? _appliedStart;
  Size size = Size.zero;
  int _index = 0;
  int? _jumpFocus;
  PageHalf? _half;
  bool _backward = false;
  MangaChapterAnchor? _restore;
  double _pixelRatio = 1;
  double zoom = 1;
  Offset? _offset;
  Rect _content = Rect.zero;
  List<ReaderPagePlacement> pages = const [];
  late ReaderPagePlacement focus;

  // 双页适高时组末页可能完全离屏，续读锚点和画布长按都跟随屏上原页。
  ReaderPagePlacement get visibleFocus {
    if (continuous || !focus.visibleSource.isEmpty) return focus;
    if (_jumpFocus != null && focus.bounds.overlaps(Offset.zero & size)) return focus;
    return pages.firstWhere((page) => !page.visibleSource.isEmpty, orElse: () => focus);
  }

  bool get wideContent => _content.width > size.width + 1;
  bool get tallContent => _content.height > size.height + .01;
  bool get atLeft => !wideContent || _content.left >= -.01;
  bool get atRight => !wideContent || _content.right <= size.width + .01;
  bool get atTop => _content.top >= -.01;
  bool get atBottom => _content.bottom <= size.height + .01;
  bool get atStart => pages.isNotEmpty && pages.first.index == 0 && pages.first.half != _secondHalf && atTop;
  bool get _hasLastPage => pages.isNotEmpty && pages.last.index == reader.pageCount - 1 && pages.last.half != _firstHalf;
  bool get atEnd => _hasLastPage && atBottom;
  bool get _tracksFirst => _index == pages.first.index && _half == pages.first.half;
  double limitAutoScroll(double distance) {
    if (!_hasLastPage) return distance;
    // 同一帧可能有多次自动滚动，计入尚未排版的位移。
    final top = _tracksFirst ? _offset?.dy ?? _content.top : _content.top;
    return (top + _content.height - size.height).clamp(0.0, distance);
  }

  bool get completed =>
      focus.index == reader.pageCount - 1 &&
      !focus.visibleSource.isEmpty &&
      pages.every((page) => page.probe != null) &&
      (continuous
          ? atEnd && (focus.bounds.width <= size.width + 1 || focus.bounds.right <= size.width + .01)
          : (_half == null || _half != _firstHalf) &&
                _content.bottom <= size.height + .01 &&
                (!wideContent || (rtl ? atLeft : atRight)));
  int get _first => pages.map((page) => page.index).reduce(math.min);
  int get _last => continuous
      ? pages.lastWhere((page) => page.bounds.top < size.height, orElse: () => pages.first).index
      : pages.map((page) => page.index).reduce(math.max);
  String get label => _first == _last ? '第 ${_first + 1} 页' : '第 ${_first + 1} 至 ${_last + 1} 页';
  bool get _split =>
      _prefs.widePageMode == MangaWidePageMode.split || _prefs.widePageMode == MangaWidePageMode.splitReverse;
  PageHalf get _firstHalf => _prefs.widePageMode == MangaWidePageMode.split ? PageHalf.left : PageHalf.right;
  PageHalf get _secondHalf => _firstHalf == PageHalf.left ? PageHalf.right : PageHalf.left;
  bool isSplitEnd(ReaderPagePlacement page) => page.half == _secondHalf;

  bool _isWide(int index) {
    final p = reader.probe(index);
    if (p == null) return false;
    final dim = exifDisplaySize(p.exifOrientation, p.width, p.height);
    return dim.width > dim.height * 1.2;
  }

  // 未探测的页暂按窄页排。宽页重置后续奇偶，只搜索邻近已知宽页，不逐帧扫描整章。
  MangaSpread _spread() {
    if (!_paired) return (left: _index, right: null, progress: _index);
    for (var i = math.max(0, _index - 2); i <= math.min(_index + 2, reader.pageCount - 1); i++) {
      if (_isWide(i)) {
        _wide[i] = true;
      } else if (reader.probe(i) != null && _wide.remove(i) != null) {
        // 重试后原图尺寸可能改变，按新图重新找首个可配对的窄页段。
        _firstPair = 0;
        _generation++;
      }
    }
    final run = (_wide.lastKeyBefore(_index) ?? -1) + 1;
    // 纠偏只作用于首个能配对的窄页段。前面可能已有落单窄页，之后的宽页也可能先探测到。
    // 两次尺寸修正之间，游标最多前进 pageCount 次。
    while (_wide.containsKey(_firstPair) || _wide.containsKey(_firstPair + 1)) {
      _firstPair++;
    }
    // 宽封面本就独占，不再拆开下一组窄页。手动纠偏始终翻转首个可配对段的奇偶。
    final cover = _prefs.doublePageCoverAlone && run == 0;
    final shift = run == _firstPair && (reader.book.doublePageShift != cover);
    final base = run + (shift && _index > run ? 1 : 0);
    final start = _index - (_index - base) % 2;
    final spreads = planDoublePageSpreads(
      [for (var i = start; i < math.min(reader.pageCount, start + 2); i++) _wide.containsKey(i) ? 2 : 1],
      rtl: rtl,
      doublePageShift: shift && start == run,
    );
    final pair = spreads.firstWhere((s) => s.progress >= _index - start);
    return (
      left: pair.left + start,
      right: pair.right == null ? null : pair.right! + start,
      progress: pair.progress + start,
    );
  }

  _Slice _slice(int index, {PageHalf? half}) {
    final p = reader.probe(index);
    // 分页适屏后可能放不下重试按钮。连续模式须保留探图尺寸，否则长图的负位移会直接跨页。
    if (p == null || !continuous && reader.pageFailed(index)) {
      return _Slice(index, null, half, 1, const Rect.fromLTWH(0, 0, 1, 1), size);
    }
    var exif = p.exifOrientation >= 1 && p.exifOrientation <= 8 ? p.exifOrientation : 1;
    if (_isWide(index)) {
      // 顺时针、逆时针旋转分别组合到 8 种 EXIF 的显示方向。
      exif = switch (_prefs.widePageMode) {
        MangaWidePageMode.rotateCw => const [0, 6, 7, 8, 5, 2, 3, 4, 1][exif],
        MangaWidePageMode.rotateCcw => const [0, 8, 5, 6, 7, 4, 1, 2, 3][exif],
        _ => exif,
      };
    }
    final dim = exifDisplaySize(exif, p.width, p.height);
    final raw = reader.crop(index);
    Offset orient(Offset point) {
      final a = exifToDisplay(exif, point.dx / p.width, point.dy / p.height);
      return Offset(a.x * dim.width, a.y * dim.height);
    }

    var crop = raw == null
        ? Rect.fromLTWH(0, 0, dim.width.toDouble(), dim.height.toDouble())
        : Rect.fromPoints(orient(raw.topLeft), orient(raw.bottomRight));
    if (half != null) {
      final parts = splitReaderPage(dim.width, dim.height);
      crop = crop.intersect(_rect(half == PageHalf.left ? parts.left : parts.right));
    }
    final slice = _Slice(index, p, half, exif, crop, crop.size);
    if (continuous && reader.pageFailed(index) && _fit(slice, 1).height < kMinInteractiveDimension) {
      return _Slice(index, null, half, 1, const Rect.fromLTWH(0, 0, 1, 1), size);
    }
    return slice;
  }

  Size _fit(_Slice slice, int columns, {double? paneWidth}) {
    final image = slice.size;
    final width = continuous
        ? size.width * (1 - 2 * _prefs.webtoonSidePadding / 100)
        : paneWidth ?? size.width / columns;
    // 未探明尺寸或放不下重试触区时用一屏高的占位，保留两侧留白和按钮触区。
    if (continuous && slice.probe == null) return Size(width, size.height);
    final w = width / image.width;
    final h = size.height / image.height;
    final mode = continuous ? MangaScaleMode.fitWidth : _prefs.scaleMode;
    final scale = switch (mode) {
      MangaScaleMode.fitWidth => w,
      MangaScaleMode.fitHeight => h,
      MangaScaleMode.original => 1 / _pixelRatio,
      MangaScaleMode.smartFit => image.height >= image.width ? w : h,
      _ => math.min(w, h),
    };
    // 最高降采样时每块瓦片覆盖 4096 像素，常规图像素上限已由 giant 约束。
    // 超长图按原始列数分配高度，缩出后全屏合计 8 块外加每页两端的零头。
    if (continuous) {
      final raw = slice.probe;
      if (raw == null || !raw.giant || (raw.width <= 8192 && raw.height <= 8192)) return image * (scale * zoom);
      final tileColumns = ((slice.orientation >= 5 ? raw.height : raw.width) + 4095) ~/ 4096;
      final minimum = tileColumns <= 2 ? size.height * tileColumns / 32768 : size.longestSide / 4096;
      return image * math.max(scale * zoom, minimum);
    }
    final sx = mode == MangaScaleMode.stretch ? w : scale;
    final sy = mode == MangaScaleMode.stretch ? h : scale;
    final visible = math.min(image.width, size.width / sx + 8192) * math.min(image.height, size.height / sy + 8192);
    final minimum = visible > (240 << 20) / columns ? size.longestSide / 8192 : 0.0;
    return Size(image.width * math.max(sx, minimum), image.height * math.max(sy, minimum)) * zoom;
  }

  double _start(double width) => width <= size.width
      ? (size.width - width) / 2
      : switch (_prefs.zoomStart) {
          MangaZoomStart.center => (size.width - width) / 2,
          MangaZoomStart.left => 0,
          MangaZoomStart.right => size.width - width,
          MangaZoomStart.automatic => rtl ? size.width - width : 0,
        };

  double _bound(double desired, double view, double content) =>
      view >= content ? (view - content) / 2 : desired.clamp(view - content, 0.0);

  Offset _pagedOrigin(Offset origin, double width, double height) {
    // 改起始边只重排横坐标，保留当前放大倍率和纵向阅读位置。
    final x = _appliedStart == _prefs.zoomStart ? origin.dx : _start(width);
    return Offset(_bound(x, size.width, width), _bound(origin.dy, size.height, height));
  }

  void _reset([MangaChapterAnchor? restore]) {
    _offset = null;
    _restore = restore;
    _overscroll = 0;
    zoom = 1;
  }

  Offset? _paneCenter;
  double? _rightPaneStart;
  Offset get anchorCenter => _paneCenter ?? size.center(Offset.zero);

  void layout(
    Size viewport,
    double pixelRatio, {
    double hingeWidth = 0,
    double? hingeLeft,
    bool focusJumpInSpread = false,
  }) {
    final session = reader.session!;
    final settings = (
      viewport,
      pixelRatio,
      hingeWidth,
      hingeLeft,
      reader.mode,
      continuous ? null : _prefs.scaleMode,
      continuous ? null : _prefs.doublePageMode,
      !continuous && _prefs.doublePageCoverAlone,
      _prefs.widePageMode,
      continuous ? _prefs.webtoonSidePadding : 0,
      continuous && _prefs.webtoonAllowZoomOut,
      !continuous && reader.book.doublePageShift,
      _prefs.cropBorders,
    );
    final chapter = (session.chapter.id, session.revision);
    final jumped = _jump != reader.jumpGeneration || _chapter != chapter;
    if (jumped || settings != _settings || _appliedStart != _prefs.zoomStart) _generation++;
    if (_chapter != chapter) {
      _wide.clear();
      _firstPair = 0;
      _chapter = chapter;
    }
    if (jumped) {
      _jump = reader.jumpGeneration;
      _appliedStart = _prefs.zoomStart;
      _index = reader.pageIndex;
      _half = reader.initialAnchor?.half;
      _backward = false;
      _reset(reader.initialAnchor);
      _jumpFocus = focusJumpInSpread ? _index : null;
    } else if (settings != _settings) {
      // 同一张图重排时保留原图焦点，双页纠偏以阅读顺序首张定位。
      if (pages.isNotEmpty && _wasContinuous) {
        _index = focus.index;
        _half = focus.half;
      }
      final anchor = pages.isNotEmpty && focus.probe != null && focus.index == _index
          ? focus.anchor(session.revision, anchorCenter)
          : _restore;
      if (_split && _widePageMode != _prefs.widePageMode && (_half != null || _isWide(_index))) {
        // 改拆页顺序后从新的第一半开始，旧的第一半不能直接变成已读末半页。
        _half = _firstHalf;
        _reset();
      } else {
        _reset(anchor);
      }
    }
    _widePageMode = _prefs.widePageMode;
    _wasContinuous = continuous;
    _settings = settings;
    size = viewport;
    _pixelRatio = pixelRatio;
    _paneCenter = null;
    _rightPaneStart = null;
    if (continuous) {
      _appliedStart = _prefs.zoomStart;
      _strip();
    } else {
      final left = hingeLeft ?? (size.width - hingeWidth) / 2;
      final split = _paired && (hingeWidth > 0 || hingeLeft != null) && left > 0 && left + hingeWidth < size.width;
      _paged(split ? Rect.fromLTWH(left, 0, hingeWidth, size.height) : null);
      if (_restore == null) _appliedStart = _prefs.zoomStart;
    }
    // 先按物理屏幕取样，必要时降一档。为两路在途 RGBA、上传和预取保留额外空间。
    final budget = _prefs.lowMemory ? 36 << 20 : 72 << 20;
    var ratio = pixelRatio;
    for (var pass = 0; pass <= 4; pass++) {
      if (pass == 4) ratio = 0; // 原生采样上限，_fit 已限制最坏可见面积。
      var total = 0;
      for (final page in pages) {
        page.plan(Offset.zero & size, ratio);
        for (final tile in page.tiles) {
          total += tile.byteLength;
          if (ratio != 0 && total > budget) break;
        }
        if (ratio != 0 && total > budget) break;
      }
      if (total <= budget) break;
      ratio *= .5;
    }
  }

  void _paged(Rect? hinge) {
    final spread = _spread();
    // 读屏进度按原页增减，直到下一次翻组或平移前不让组末页覆盖所选页。
    final progress = _jumpFocus ?? spread.progress;
    if (reader.probe(_index) != null) {
      _half = _split && _isWide(_index) ? _half ?? (_backward ? _secondHalf : _firstHalf) : null;
    }
    final slices = [
      _slice(spread.left, half: spread.right == null ? _half : null),
      if (spread.right case final right?) _slice(right),
    ];
    if (hinge != null) {
      _folded(slices, hinge, progress);
      return;
    }
    final sizes = [for (final s in slices) _fit(s, slices.length)];
    final width = sizes.fold<double>(0, (width, image) => width + image.width);
    final height = sizes.map((s) => s.height).reduce(math.max);
    var origin = _offset ?? Offset(_start(width), 0);
    final offsets = [
      Offset(0, (height - sizes.first.height) / 2),
      if (sizes.length == 2) Offset(sizes.first.width, (height - sizes.last.height) / 2),
    ];
    if (_jumpFocus != null && _offset == null && slices.length == 2 && width > size.width) {
      // 适高双页可能比视口宽。让目标页的阅读起始边入屏，再由 _pagedOrigin 限位。
      final i = slices.indexWhere((s) => s.index == progress);
      final x = rtl ? size.width - sizes[i].width : 0.0;
      origin = Offset(x - offsets[i].dx, origin.dy);
    }
    if (_restore case final target?) {
      final i = slices.indexWhere((s) => s.index == target.pageIndex && s.probe != null);
      if (i != -1) {
        origin = size.center(Offset.zero) - slices[i].place(offsets[i] & sizes[i]).project(target);
        _restore = null;
      }
    }
    origin = _pagedOrigin(origin, width, height);
    _content = origin & Size(width, height);
    if (slices.every((s) => s.probe != null)) _offset = origin;
    pages = [for (var i = 0; i < slices.length; i++) slices[i].place((origin + offsets[i]) & sizes[i])];
    focus = pages.firstWhere((page) => page.index == progress);
  }

  // 两侧独立适配，即使折痕不在正中，缩放和平移也只裁剪到各自的屏幕。
  void _folded(List<_Slice> slices, Rect hinge, int progress) {
    final left = Rect.fromLTRB(0, 0, hinge.left, size.height);
    final right = Rect.fromLTRB(hinge.right, 0, size.width, size.height);
    final panes = slices.length == 2 ? [left, right] : [mangaReaderPane(size, hinge)];
    _rightPaneStart = hinge.right;
    final sizes = [for (final (i, s) in slices.indexed) _fit(s, slices.length, paneWidth: panes[i].width)];
    final height = sizes.map((s) => s.height).reduce(math.max);
    final overflow = sizes.indexed.map((s) => s.$2.width - panes[s.$1].width).reduce(math.max);
    final width = size.width + math.max(0.0, overflow);
    var origin = _offset ?? Offset(_start(width), 0);
    if (_restore case final target?) {
      final i = slices.indexWhere((s) => s.index == target.pageIndex && s.probe != null);
      if (i != -1) {
        final point = slices[i].place(Offset.zero & sizes[i]).project(target);
        origin = Offset(panes[i].width / 2 - point.dx, size.height / 2 - point.dy);
        _restore = null;
      }
    }
    origin = _pagedOrigin(origin, width, height);
    _content = origin & Size(width, height);
    if (slices.every((s) => s.probe != null)) _offset = origin;
    pages = [
      for (final (i, s) in slices.indexed)
        s.place(
          Offset(
                panes[i].left + _bound(origin.dx, panes[i].width, sizes[i].width),
                _bound(origin.dy, size.height, sizes[i].height),
              ) &
              sizes[i],
          pane: panes[i],
        ),
    ];
    final index = pages.indexWhere((page) => page.index == progress);
    focus = pages[index];
    _paneCenter = panes[index].center;
  }

  _Slice _stripSlice(int index, {PageHalf? half, bool fromEnd = false}) {
    if (reader.probe(index) != null) {
      half = _split && _isWide(index) ? half ?? (fromEnd ? _secondHalf : _firstHalf) : null;
    }
    return _slice(index, half: half);
  }

  _Slice? _neighbor(_Slice slice, bool forward) {
    if (slice.half == (forward ? _firstHalf : _secondHalf)) {
      return _slice(slice.index, half: forward ? _secondHalf : _firstHalf);
    }
    final index = slice.index + (forward ? 1 : -1);
    if (index < 0 || index >= reader.pageCount) return null;
    return _stripSlice(index, fromEnd: !forward);
  }

  void _strip() {
    const maxSlices = 24;
    // 失败占位按一屏高参与跨页，只有尚未探测的页需要等待原图尺寸。
    bool pending(_Slice s) => s.probe == null && !reader.pageFailed(s.index);
    var slice = _stripSlice(_index, half: _half);
    var extent = _fit(slice, 1);
    var origin = _offset ?? Offset(_start(extent.width), 0);
    // 重试会暂时清空探图。等待期间把占位留在屏内，不能用占位高度夹紧原图锚点。
    if (slice.probe == null && origin.dy < 0 && pages.isNotEmpty && focus.index == slice.index && focus.probe != null) {
      _restore = focus.anchor(reader.session!.revision, anchorCenter);
    }
    if (slice.probe == null && _restore != null) origin = Offset.zero;
    final restoring = _restore != null;
    if (restoring && !pending(slice)) {
      if (slice.probe != null) origin = size.center(Offset.zero) - slice.place(Offset.zero & extent).project(_restore!);
      _restore = null;
    }
    // 以最上方可见页为坐标原点。向上跨过待探测页时，仍按本页顶边定位，
    // 探测完成再用上一张的真实高度换算，避免跳到上一张长图的开头。
    var top = origin.dy;
    void keepOrigin(_Slice current) {
      _offset = Offset(origin.dx, top);
      _index = current.index;
      _half = current.half;
    }
    var waiting = false;
    for (var n = 0; n < maxSlices && !pending(slice); n++) {
      // 前页离屏即让下一页接管间距，否则慢于间距的单帧移动会被下方限制抹掉。
      final forward = top + extent.height <= 0;
      if (!forward && top <= _gap) break;
      final next = _neighbor(slice, forward);
      if (next == null) break;
      final nextExtent = _fit(next, 1);
      if (!forward && pending(next)) {
        waiting = true;
        keepOrigin(slice);
      }
      top += forward ? extent.height + _gap : -nextExtent.height - _gap;
      slice = next;
      extent = nextExtent;
    }
    final first = slice.index == 0 && slice.half != _secondHalf;
    final ceiling = first ? (restoring ? 0.0 : inlineEdgeHeight) : math.min(_gap, size.height / 2);
    final floor = pending(slice) ? math.min(0.0, size.height - extent.height) : -extent.height;
    top = top.clamp(floor, ceiling);
    final parts = [(slice, extent)];
    var bottom = top + extent.height;
    final fillHeight = size.height + math.min(48.0, size.height * .05);
    while (parts.length < maxSlices && bottom + _gap < fillHeight) {
      final next = _neighbor(parts.last.$1, true);
      if (next == null) break;
      final nextExtent = _fit(next, 1);
      parts.add((next, nextExtent));
      bottom += _gap + nextExtent.height;
    }
    // 末页本身可能比屏幕短。先从章末向前补足一屏，避免缩放或快速滚动时把页尾拉进屏幕中央。
    final last = parts.last.$1;
    final limit = size.height - inlineEdgeHeight;
    if (last.index == reader.pageCount - 1 && last.half != _firstHalf && bottom < limit && !waiting) {
      final initial = top;
      top += limit - bottom;
      while (top > _gap && parts.length < maxSlices) {
        final previous = _neighbor(parts.first.$1, false);
        if (previous == null) break;
        if (pending(previous) && !waiting) {
          waiting = true;
          keepOrigin(parts.first.$1);
        }
        final previousExtent = _fit(previous, 1);
        parts.insert(0, (previous, previousExtent));
        top -= previousExtent.height + _gap;
      }
      final head = parts.first.$1;
      top = math.min(top, head.index == 0 && head.half != _secondHalf ? math.max(initial, 0.0) : _gap);
    }
    (slice, extent) = parts.first;
    // 失败占位或较窄的首图不能限制同屏宽图的水平平移。
    var width = extent.width;
    var partTop = top - _overscroll;
    for (final (_, partSize) in parts) {
      if (partTop >= size.height) break;
      width = math.max(width, partSize.width);
      partTop += partSize.height + _gap;
    }
    final x = _bound(origin.dx, size.width, width);
    if (!waiting) {
      _index = slice.index;
      _half = slice.half;
      if (slice.probe != null || _restore == null) _offset = Offset(x, top);
    }
    final visible = <ReaderPagePlacement>[];
    var y = top - _overscroll;
    for (final (part, partSize) in parts) {
      final left = _bound(x, size.width, partSize.width);
      visible.add(part.place(Offset(left, y) & partSize));
      y += partSize.height + _gap;
    }
    _content = Rect.fromLTRB(x, visible.first.bounds.top, x + width, visible.last.bounds.bottom);
    pages = visible;
    // 向前补齐短页会改变首个可见页和原点。只要读屏或续读指定的页仍在屏内，就沿用它。
    if (_jumpFocus case final target?) {
      final viewport = Offset.zero & size;
      ReaderPagePlacement? selected;
      for (final page in pages) {
        if (page.index == target && page.bounds.overlaps(viewport)) {
          selected ??= page;
          if (page.half == reader.initialAnchor?.half) {
            selected = page;
            break;
          }
        }
      }
      if (selected != null) {
        focus = selected;
        return;
      }
      _jumpFocus = null;
    }
    focus = atEnd
        ? pages.last
        : pages.firstWhere((page) => page.bounds.bottom >= size.height / 2, orElse: () => pages.last);
  }

  void move(Offset change, {double? scale, Offset? focalPoint, bool elastic = false}) {
    if (pages.isEmpty) return;
    _jumpFocus = null;
    // 重试等待探图期间，占位停留在屏内，拖动必须从占位当前坐标起步，不能沿用原长图的负锚点位移。
    final pendingRestore = _restore != null && pages.first.probe == null;
    var origin = (pendingRestore ? _content.topLeft : _offset ?? _content.topLeft) + change;
    if (scale != null && focalPoint != null) {
      _overscroll = 0;
      final value = elastic
          ? scale.clamp(interactiveMinZoom, interactiveMaxZoom)
          : scale.clamp(settledMinZoom, settledMaxZoom);
      // 分屏后两侧各自以本侧左上角为坐标原点。
      final start = _rightPaneStart;
      final point = start != null && focalPoint.dx >= start ? focalPoint.translate(-start, 0) : focalPoint;
      origin = point + (origin - point) * (value / zoom);
      zoom = value;
    }
    // 往前滚入未探测的页面时，原点暂时保留在下一张，等拿到真实高度后再限制边缘。
    if (continuous && scale == null && _tracksFirst) {
      final first = _index == 0 && _half != _secondHalf;
      final floor = math.min(0.0, size.height - inlineEdgeHeight - _content.height);
      // 弹性位移只作用于绘制坐标，不改变原页锚点。一次布局前的多次拖动也要累加。
      const give = .6;
      final desired = origin.dy - _overscroll / give;
      final bounded = desired.clamp(_hasLastPage ? floor : double.negativeInfinity, first ? inlineEdgeHeight : double.infinity);
      final excess = bounded - desired;
      final neighbor = excess < 0 ? reader.session?.previous : reader.session?.next;
      _overscroll = elastic && neighbor != null ? (excess * give).clamp(-140.0, 140.0) : 0;
      origin = Offset(origin.dx, bounded);
    }
    _offset = origin;
    _restore = null;
  }

  // 自动翻页与向前操作共用平移规则。读屏选中的原页不一定是当前页组的末页。
  bool get canAdvance => continuous
      ? !atEnd
      : _last + 1 < reader.pageCount || _half == _firstHalf || willPan(true);

  // 1 倍的长图和宽图同样可能先平移。跟手预判与松手翻页共用规则。
  bool willPan(bool forward) => _panDelta(forward, false) != null;

  Offset? _panDelta(bool forward, bool edgeSwipe) {
    // 热区与按键先横向读完宽图，再纵向读完长图。放大后从边缘拖动直接翻页。
    final right = forward != rtl;
    final pan = _prefs.navigatePan && !edgeSwipe;
    if (!continuous && pan && wideContent && (right ? !atRight : !atLeft)) {
      final remaining = right ? _content.right - size.width : -_content.left;
      return Offset((right ? -1 : 1) * math.min(size.width, remaining), 0);
    } else if (continuous || (!edgeSwipe && (zoom == 1 || pan) && (forward ? !atBottom : !atTop))) {
      return Offset(0, (forward ? -.9 : .9) * size.height);
    }
    return null;
  }

  /// 返回 false 时才需要显示章节过渡页。
  bool step(bool forward, {void Function(Offset delta)? animateScroll, bool edgeSwipe = false}) {
    if (pages.isEmpty) return true;
    if (continuous && (forward ? atScrollEnd : atScrollStart)) return false;
    final delta = _panDelta(forward, edgeSwipe);
    if (delta != null) {
      if (animateScroll == null) {
        move(delta);
      } else {
        animateScroll(delta);
      }
      return true;
    }
    if (_half == (forward ? _firstHalf : _secondHalf)) {
      _half = forward ? _secondHalf : _firstHalf;
    } else {
      final next = forward ? _last + 1 : _first - 1;
      if (next < 0 || next >= reader.pageCount) return false;
      _index = next;
      _half = null;
      _backward = !forward;
    }
    _jumpFocus = null;
    _reset();
    return true;
  }
}
