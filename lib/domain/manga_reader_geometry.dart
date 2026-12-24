// 依 Mihon e4329370 (Apache-2.0) 的阅读热区与翻页语义独立实现。
import 'dart:collection';
import 'dart:math' as math;

import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/domain/manga_reader_models.dart';

({int width, int height}) exifDisplaySize(int orientation, int width, int height) =>
    orientation >= 5 && orientation <= 8 ? (width: height, height: width) : (width: width, height: height);

/// 归一化的连续坐标，亦适用于像素外沿。未知方向保留原样。
({double x, double y}) exifToDisplay(int orientation, double x, double y) => switch (orientation) {
  2 => (x: 1 - x, y: y),
  3 => (x: 1 - x, y: 1 - y),
  4 => (x: x, y: 1 - y),
  5 => (x: y, y: x),
  6 => (x: 1 - y, y: x),
  7 => (x: 1 - y, y: 1 - x),
  8 => (x: y, y: 1 - x),
  _ => (x: x, y: y),
};

({double x, double y}) exifToSource(int orientation, double x, double y) => exifToDisplay(
  switch (orientation) {
    6 => 8,
    8 => 6,
    _ => orientation,
  },
  x,
  y,
);

/// 选预算内最清晰的整页底图。巨图或最粗一档也超限的窄长图始终按可见区切片。
MangaReaderTileSpec? planReaderBaseTile(MangaReaderPageProbe probe, {bool lowMemory = false}) {
  if (probe.giant) return null;
  final maxSide = lowMemory ? 1280 : 2048;
  final maxBytes = lowMemory ? (6 << 20) : (16 << 20);
  final source = (x: 0, y: 0, width: probe.width, height: probe.height);
  for (final sample in const [1, 2, 4, 8]) {
    final tile = MangaReaderTileSpec(source: source, sampleSize: sample);
    if (tile.outputWidth <= maxSide && tile.outputHeight <= maxSide && tile.byteLength <= maxBytes) return tile;
  }
  return null;
}

/// 瓦片网格固定在原图原点，平移不改变缓存键。物理倍率包括设备像素比。
/// 采样上限与原生 ABI 一致。用一格采样作为双线性插值保护边，输出最多 514 × 514。
List<MangaReaderTileSpec> planReaderTiles({
  required int width,
  required int height,
  MangaRect? visible,
  double physicalScale = 1,
}) {
  RangeError.checkValueInInterval(width, 1, 0xffffffff, 'width');
  RangeError.checkValueInInterval(height, 1, 0xffffffff, 'height');
  if (!physicalScale.isFinite || physicalScale <= 0) throw ArgumentError.value(physicalScale, 'physicalScale');
  var sample = 1;
  while (sample < 8 && 2 * sample * physicalScale <= 1) {
    sample *= 2;
  }
  final area = visible ?? (x: 0, y: 0, width: width, height: height);
  if (area.width <= 0 || area.height <= 0) return const [];
  final left = math.max(area.x, 0);
  final top = math.max(area.y, 0);
  final right = math.min(area.x + area.width, width);
  final bottom = math.min(area.y + area.height, height);
  if (left >= right || top >= bottom) return const [];
  final span = 512 * sample;
  final firstColumn = left ~/ span;
  final firstRow = top ~/ span;
  return _TileGrid(
    width,
    height,
    sample,
    firstColumn,
    firstRow,
    (right - 1) ~/ span - firstColumn + 1,
    (bottom - 1) ~/ span - firstRow + 1,
  );
}

/// 只持有网格边界，防止用异常尺寸的图片头直接分配海量瓦片对象。
final class _TileGrid extends ListBase<MangaReaderTileSpec> {
  _TileGrid(this.width, this.height, this.sample, this.firstColumn, this.firstRow, this.columns, this.rows);

  final int width;
  final int height;
  final int sample;
  final int firstColumn;
  final int firstRow;
  final int columns;
  final int rows;

  @override
  int get length => columns * rows;

  @override
  MangaReaderTileSpec operator [](int index) {
    RangeError.checkValidIndex(index, this);
    final span = 512 * sample;
    final x = (firstColumn + index % columns) * span;
    final y = (firstRow + index ~/ columns) * span;
    final right = math.min(x + span, width);
    final bottom = math.min(y + span, height);
    final left = math.max(x - sample, 0);
    final top = math.max(y - sample, 0);
    return MangaReaderTileSpec(
      core: (x: x, y: y, width: right - x, height: bottom - y),
      source: (
        x: left,
        y: top,
        width: math.min(right + sample, width) - left,
        height: math.min(bottom + sample, height) - top,
      ),
      sampleSize: sample,
    );
  }

  @override
  set length(int value) => throw UnsupportedError('只读瓦片网格');

  @override
  void operator []=(int index, MangaReaderTileSpec value) => throw UnsupportedError('只读瓦片网格');
}

({MangaRect left, MangaRect right}) splitReaderPage(int width, int height) {
  final mid = width ~/ 2;
  return (left: (x: 0, y: 0, width: mid, height: height), right: (x: mid, y: 0, width: width - mid, height: height));
}

typedef MangaSpread = ({int left, int? right, int progress});

/// 输入数组按阅读顺序排列。宽图独占一屏，双页纠偏只让首个可配对的窄页独占。
List<MangaSpread> planDoublePageSpreads(List<double> aspectRatios, {bool rtl = false, bool doublePageShift = false}) {
  bool pairable(int i) => aspectRatios[i] > 0 && aspectRatios[i] <= 1.2;
  final result = <MangaSpread>[];
  var shift = doublePageShift;
  var i = 0;
  while (i < aspectRatios.length) {
    final pair = pairable(i) && i + 1 < aspectRatios.length && pairable(i + 1);
    if (!pair || shift) {
      if (pair) shift = false;
      result.add((left: i, right: null, progress: i));
      i++;
    } else {
      result.add((left: rtl ? i + 1 : i, right: rtl ? i : i + 1, progress: i + 1));
      i += 2;
    }
  }
  return result;
}

enum MangaTapAction { previous, next, menu }

/// 预览和手势判断共用分界。横向镜像时中间一列的边界也会随之偏移。
const mangaTapGrid = [0.0, .33, .66, 1.0];

/// 坐标相对于视口。只有左右导航表示物理方向，其他布局直接定义前后页。
MangaTapAction hitTestTapZone(MangaTapLayout layout, double x, double y, {bool rtl = false, bool mirror = false}) {
  if (!(x >= 0 && x <= 1 && y >= 0 && y <= 1)) return MangaTapAction.menu;
  final u = mirror ? 1 - x : x;
  final left = u < mangaTapGrid[1];
  final right = u >= mangaTapGrid[2];
  const previous = MangaTapAction.previous;
  const next = MangaTapAction.next;
  const menu = MangaTapAction.menu;
  switch (layout) {
    case MangaTapLayout.rightAndLeft:
      if (!left && !right) return menu;
      return left == rtl ? next : previous;
    case MangaTapLayout.lShaped:
      if (y < mangaTapGrid[1]) return previous;
      if (y >= mangaTapGrid[2]) return next;
      if (left) return previous;
      return right ? next : menu;
    case MangaTapLayout.edge:
      if (left || right) return next;
      return y >= mangaTapGrid[2] ? previous : menu;
    case MangaTapLayout.kindlish:
      if (y < mangaTapGrid[1]) return menu;
      return left ? previous : next;
    case MangaTapLayout.disabled:
      return menu;
  }
}

/// 检测不超过一百万像素的 RGBA 采样，返回采样坐标里的保留区域。
/// 低对比度、半透明边缘及非黑白边缘保留原样，条漫的上下边参与拼接。
MangaRect detectCropBorders(MangaReaderTilePixels sample, {bool webtoon = false}) {
  final w = sample.width;
  final h = sample.height;
  final stride = sample.stride;
  final bytes = sample.pixels;
  final full = (x: 0, y: 0, width: w, height: h);
  if (w <= 0 || h <= 0 || w > 1000000 ~/ h || stride < w * 4 || stride > bytes.length ~/ h) return full;

  // 稀疏取亮度分布，两端各忽略约 1% 孤立噪点。
  final counts = List<int>.filled(256, 0);
  final dx = (w + 127) ~/ 128;
  final dy = (h + 127) ~/ 128;
  var total = 0;
  for (var y = 0; y < h; y += dy) {
    for (var x = 0; x < w; x += dx) {
      final i = y * stride + x * 4;
      if (bytes[i + 3] < 250) continue;
      counts[(bytes[i] + 2 * bytes[i + 1] + bytes[i + 2]) >> 2]++;
      total++;
    }
  }
  if (total == 0) return full;
  int percentile(int n) {
    for (var i = 0; i < counts.length; i++) {
      n -= counts[i];
      if (n < 0) return i;
    }
    return 255;
  }

  if (percentile(total - 1 - total ~/ 100) - percentile(total ~/ 100) < 40) return full;

  int trim(int start, int step, int line, int length, int depth) {
    final limit = depth * 12 ~/ 100;
    bool? dark;
    for (var row = 0; row < limit; row++) {
      final first = start + row * line;
      var black = 0;
      var white = 0;
      for (var j = 0; j < length; j++) {
        final i = first + j * step;
        if (bytes[i + 3] < 250) return row;
        if (bytes[i] < 24 && bytes[i + 1] < 24 && bytes[i + 2] < 24) black++;
        if (bytes[i] > 231 && bytes[i + 1] > 231 && bytes[i + 2] > 231) white++;
        if (j + 1 - math.max(black, white) > length ~/ 200) return row;
      }
      dark ??= black > white;
      if (dark != (black > white)) return row;
    }
    return limit;
  }

  final left = trim(0, stride, 4, h, w);
  final right = trim((w - 1) * 4, stride, -4, h, w);
  final top = webtoon ? 0 : trim(0, 4, stride, w, h);
  final bottom = webtoon ? 0 : trim((h - 1) * stride, 4, -stride, w, h);
  return (x: left, y: top, width: w - left - right, height: h - top - bottom);
}

/// 预留与固定的字节不能被后台预取借用。只有 put 成功才移交对象所有权。
/// 使用单个阅读器会话内的同步操作，调用方在释放最后一个 pin 后再清理会话。
final class MangaByteLruCache<K, V extends Object> {
  MangaByteLruCache({int maxBytes = standardBytes, required this.onEvict})
    : _maxBytes = RangeError.checkNotNegative(maxBytes, 'maxBytes');

  static const standardBytes = 160 << 20;
  static const lowMemoryBytes = 64 << 20;

  int _maxBytes;
  final void Function(V) onEvict;
  final _reserved = <K, int>{};
  final _items = <K, _CacheItem<V>>{};
  int _used = 0;
  int _protected = 0;

  int get maxBytes => _maxBytes;
  int get usedBytes => _used;
  Iterable<K> get keys => _items.keys;
  int get length => _items.length;

  _CacheItem<V>? _touch(K key) {
    final item = _items.remove(key);
    if (item != null) _items[key] = item;
    return item;
  }

  V? operator [](K key) => _touch(key)?.value;

  /// 无痕读取不改变后续的淘汰顺序。
  V? peek(K key) => _items[key]?.value;

  /// 缩容保留已预留或在用的条目。若仅固定项就超额，最后一个租约归还时继续回收。
  void resize(int maxBytes) {
    _maxBytes = RangeError.checkNotNegative(maxBytes, 'maxBytes');
    _trim(maxBytes);
  }

  void _trim(int target) {
    if (_used <= target) return;
    final victims = <K>[];
    var needed = _used - target;
    for (final entry in _items.entries) {
      if (entry.value.pins != 0) continue;
      victims.add(entry.key);
      needed -= entry.value.bytes;
      if (needed <= 0) break;
    }
    for (final key in victims) {
      remove(key);
    }
  }

  bool _makeRoom(int bytes) {
    if (bytes <= 0 || bytes > maxBytes - _protected) return false;
    _trim(maxBytes - bytes);
    return true;
  }

  bool reserve(K key, int bytes) {
    if (_items.containsKey(key) || _reserved.containsKey(key) || !_makeRoom(bytes)) return false;
    _reserved[key] = bytes;
    _used += bytes;
    _protected += bytes;
    return true;
  }

  void _releaseReservation(K key) {
    final amount = _reserved.remove(key) ?? 0;
    _used -= amount;
    _protected -= amount;
  }

  /// 实际占用可能与预留不同。超出容量时退还预留，由调用方释放未接收的对象。
  bool put(K key, V value, int actualBytes) {
    _releaseReservation(key);
    if (_items.containsKey(key) || !_makeRoom(actualBytes)) return false;
    _items[key] = _CacheItem(value, actualBytes);
    _used += actualBytes;
    return true;
  }

  bool pin(K key) {
    final item = _touch(key);
    if (item == null) return false;
    if (item.pins++ == 0) _protected += item.bytes;
    return true;
  }

  void unpin(K key) {
    final item = _items[key];
    if (item == null || item.pins == 0) return;
    if (--item.pins == 0) {
      _protected -= item.bytes;
      // 缩容后仍超额时其余条目都被固定，当前条目就是唯一可以回收的。
      if (_used > maxBytes) remove(key);
    }
  }

  void remove(K key) {
    _releaseReservation(key);
    final item = _items.remove(key);
    if (item == null) return;
    _used -= item.bytes;
    if (item.pins != 0) _protected -= item.bytes;
    onEvict(item.value);
  }

  void clear() {
    _reserved.clear();
    final items = _items.values.toList(growable: false);
    _items.clear();
    _used = _protected = 0;
    for (final item in items) {
      onEvict(item.value);
    }
  }
}

final class _CacheItem<V> {
  _CacheItem(this.value, this.bytes);
  final V value;
  final int bytes;
  int pins = 0;
}

/// 正速度向章节末尾翻。低内存只预取近邻，快速翻页时优先保证前进方向。
({int ahead, int behind}) computePrefetchWindow({required double pagesPerSecond, bool lowMemory = false}) {
  final speed = pagesPerSecond.abs();
  final (forward, back) = switch ((lowMemory, speed)) {
    (true, >= 2) => (2, 0),
    (true, _) => (1, 1),
    (false, >= 4) => (4, 1),
    (false, >= 1) => (3, 1),
    _ => (2, 1),
  };
  return pagesPerSecond < 0 ? (ahead: back, behind: forward) : (ahead: forward, behind: back);
}
