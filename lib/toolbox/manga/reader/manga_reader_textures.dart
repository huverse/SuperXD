import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_challenge.dart';
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/domain/manga_reader_geometry.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';

typedef _Key = (int, MangaReaderTileSpec);
typedef _Cache = MangaByteLruCache<Object, ui.Image>;

class _Page {
  final cancel = Completer<void>();
  MangaReaderPageHandle? handle;
}

/// 单章内纹理按字节保留，普通页的租约按最近使用顺序有界复用。
/// 绘制端当场查图，整组可见瓦片固定到下一次视口计划替换。
final class MangaReaderTextures {
  MangaReaderTextures({
    required this._workspace,
    required this._chapterId,
    required this.lowMemory,
    this.incognito = false,
    required this._onChanged,
    required this._onOpenError,
  }) : _cache = _Cache(
         maxBytes: lowMemory ? MangaByteLruCache.lowMemoryBytes : MangaByteLruCache.standardBytes,
         onEvict: (image) => image.dispose(),
       );

  final MangaWorkspacePort _workspace;
  final int _chapterId;
  final bool lowMemory;
  bool incognito;
  final void Function() _onChanged;
  final void Function(Object error) _onOpenError;
  final _Cache _cache;
  final _pages = <int, _Page>{};
  final _probes = <int, MangaReaderPageProbe>{};
  final _bases = <int, MangaReaderTileSpec>{};
  final _failed = <int>{};
  final _challenges = <int, MangaChallengeRequest>{};
  MangaChallengeRequest? challenge(int index) => _challenges[index];
  final _crops = <int, ui.Rect>{};
  final _decoding = <_Key, Completer<void>>{};
  final _cropping = <int, Completer<void>>{};
  final _pending = <Future<void>>{};
  Map<int, List<MangaReaderTileSpec>> _visible = {};
  final _neighbors = <int>{};
  int? _preview;
  int _first = 0;
  int _last = 0;
  double _velocity = 0;
  Set<_Key> _tiles = {};
  int _visibleBytes = 0;
  final _prefetch = <_Key>{};
  final _warmed = <_Key>{};
  final _skipPrefetch = <int>{};
  bool _cropBorders = false;
  bool _webtoon = false;
  static const _maxJobs = 4;
  static const _maxPrefetchJobs = 2;
  int get _maxOpenHandles => lowMemory ? 6 : 14;
  int _jobs = 0;
  int _prefetchJobs = 0;
  static int _nextGeneration = 0;
  final _generation = ++_nextGeneration;
  int _serial = 0;
  Future<void>? _closing;

  ui.Image? image(int index, MangaReaderTileSpec spec) => _cache[(index, spec)];
  MangaReaderTileSpec? baseSpec(int index) => _bases[index];
  ui.Image? baseImage(int index) => _bases[index] == null ? null : _cache[(index, _bases[index]!)];

  List<({MangaReaderTileSpec spec, ui.Image image})> fallbackTiles(
    int index,
    MangaReaderTileSpec needed, {
    bool painting = false,
  }) {
    final area = painting ? needed.core : needed.source;
    final keys = <_Key>[];
    // 查图会调整 LRU 顺序，先截取与目标相交的键。绘制时忽略保护边，只选
    // 覆盖整个核心的最近粗块；从高清缩出且尚无粗块时，复用相邻高清档的已有区域。
    final sample = needed.sampleSize;
    for (final key in _cache.keys) {
      if (key is! _Key || key.$1 != index) continue;
      final s = key.$2.sampleSize;
      if (s == sample || (!painting && s < sample)) continue;
      final r = painting ? key.$2.core : key.$2.source;
      if (r.x >= area.x + area.width || area.x >= r.x + r.width ||
          r.y >= area.y + area.height || area.y >= r.y + r.height) {
        continue;
      }
      if (painting && keys.isNotEmpty) {
        final best = keys.first.$2.sampleSize;
        if (best > sample && (s < sample || s >= best)) continue;
        if (best < sample && s < best) continue;
        if (best != s) keys.clear();
      }
      keys.add(key);
      if (painting && s == sample * 2) break;
    }
    if (!painting) keys.sort((a, b) => b.$2.sampleSize.compareTo(a.$2.sampleSize));
    return [for (final key in keys) (spec: key.$2, image: _cache[key]!)];
  }

  MangaReaderPageProbe? probe(int index) => _probes[index];
  ui.Rect? crop(int index) => _crops[index];
  bool pageFailed(int index) => _failed.contains(index);

  void retryPage(int index) {
    if (!_failed.remove(index)) return;
    _challenges.remove(index);
    _release(index);
    _schedule();
    _onChanged();
  }

  void request(
    Map<int, List<MangaReaderTileSpec>> pages, {
    required int count,
    required double velocity,
    required bool cropBorders,
    required bool webtoon,
  }) {
    if (_closing != null) return;
    _updateCrop(cropBorders, webtoon);
    _velocity = velocity;
    _visible = {
      for (final entry in pages.entries)
        if (entry.key >= 0 && entry.key < count) entry.key: entry.value,
    };
    _neighbors.clear();
    if (_visible.isNotEmpty) {
      final first = _visible.keys.reduce(math.min);
      final last = _visible.keys.reduce(math.max);
      if (_first != first || _last != last || _visible.containsKey(_preview)) _preview = null;
      _first = first;
      _last = last;
      final backward = !lowMemory && velocity < -80;
      final ahead = lowMemory || backward ? 2 : 4;
      final behind = lowMemory ? 1 : backward ? 4 : 2;
      for (var i = 1; i <= math.max(ahead, behind); i++) {
        if (i <= ahead && last + i < count) _neighbors.add(last + i);
        if (i <= behind && first >= i) _neighbors.add(first - i);
      }
      for (final index in _visible.keys) {
        if (_pages.remove(index) case final page?) _pages[index] = page;
      }
    } else {
      _preview = null;
    }
    _plan();
    _schedule();
  }

  void prefetchPage(int index, {required int count, required bool cropBorders, required bool webtoon}) {
    if (_closing != null || index < 0 || index >= count) return;
    if (_visible.containsKey(index)) {
      clearPreview();
      return;
    }
    if (_preview == index) return;
    _updateCrop(cropBorders, webtoon);
    // 拖动中只保留最新目标，跳过的页没有独立的任务队列。
    _preview = index;
    _plan();
    _schedule();
  }

  void clearPreview() {
    if (_closing != null || _preview == null) return;
    _preview = null;
    _plan();
    _schedule();
  }

  void _updateCrop(bool cropBorders, bool webtoon) {
    if (_webtoon == webtoon && _cropBorders == cropBorders) return;
    _webtoon = webtoon;
    _cropBorders = cropBorders;
    _crops.clear();
    for (final task in _cropping.values) {
      _cancel(task);
    }
  }

  // 探测完成即重新计算优先级，不等视口提交下一帧。所有可见底图排在细块之前。
  void _plan() {
    final tiles = <_Key>{
      for (final index in _visible.keys)
        if (_bases[index] case final base?) (index, base),
    };
    for (final entry in _visible.entries) {
      if (!_probes.containsKey(entry.key)) continue;
      final base = _bases[entry.key];
      for (final tile in entry.value) {
        if (base == null || tile.sampleSize < base.sampleSize) tiles.add((entry.key, tile));
      }
    }
    for (final key in _tiles.difference(tiles)) {
      _cache.unpin(key);
    }
    for (final key in tiles.difference(_tiles)) {
      _cache.pin(key);
    }
    _tiles = tiles;
    _visibleBytes = tiles.fold(0, (sum, key) => sum + key.$2.byteLength);
    _prefetch.clear();
    if (_preview case final index?) _planAdjacentPage(index);
    if (_tiles.isNotEmpty) {
      final strips = computePrefetchWindow(pagesPerSecond: _velocity / 512, lowMemory: lowMemory);
      _prefetchStrip(_last, _visible[_last]!, strips.ahead);
      _prefetchStrip(_first, _visible[_first]!, -strips.behind);
      for (final index in _neighbors) {
        _planAdjacentPage(index);
      }
    }
    _warmed.retainAll(_prefetch);
    for (final job in _decoding.entries) {
      if (!tiles.contains(job.key) && !_prefetch.contains(job.key)) _cancel(job.value);
    }
    for (final job in _cropping.entries) {
      if (!_visible.containsKey(job.key)) _cancel(job.value);
    }
    for (final entry in _pages.entries.toList()) {
      final index = entry.key;
      if (!_active(index) && (entry.value.handle == null || _probes[index]!.giant)) _release(index);
    }
  }

  bool _nearGiant(int index) => index >= _first - 1 && index <= _last + 2;
  bool _active(int index) => _visible.containsKey(index) ||
      ((_neighbors.contains(index) || _preview == index) && (_probes[index]?.giant != true || _nearGiant(index)));

  bool _needsHandle(int index) {
    if (!_probes.containsKey(index)) return true;
    if (_visible.containsKey(index)) {
      if (_cropBorders && !_crops.containsKey(index)) return true;
      if (_tiles.any((key) => key.$1 == index && _cache[key] == null)) return true;
    }
    return !_skipPrefetch.contains(index) &&
        _prefetch.any((key) => key.$1 == index && !_warmed.contains(key) && _cache[key] == null);
  }

  // 同距离优先回收最久未使用的页。极度缩小时一屏可能超过句柄上限，
  // 此时才借用窗口内已解完的页，已缓存的纹理不需要重新开页。
  bool _makeSlot() {
    if (_pages.length < _maxOpenHandles) return true;
    int? victim;
    var distance = -1;
    for (final index in _pages.keys) {
      if (_active(index)) continue;
      final gap = math.max(0, math.max(_first - index, index - _last));
      if (gap > distance) {
        victim = index;
        distance = gap;
      }
    }
    if (victim == null) {
      for (final index in _pages.keys) {
        if (_needsHandle(index)) continue;
        victim ??= index;
        if (!_visible.containsKey(index) && index != _preview) {
          victim = index;
          break;
        }
      }
    }
    if (victim == null) return false;
    _release(victim);
    return true;
  }

  void _prefetchStrip(int index, List<MangaReaderTileSpec> visible, int count) {
    final probe = _probes[index];
    if (probe == null || !probe.giant || visible.isEmpty || count == 0) return;
    final alongX = probe.exifOrientation >= 5;
    final reversed = const {3, 4, 7, 8}.contains(probe.exifOrientation);
    final positive = (count > 0) != reversed;
    final edge = positive ? visible.last.core : visible.first.core;
    final sample = visible.first.sampleSize;
    final area = alongX
        ? (
            x: positive ? edge.x + edge.width : edge.x - 512 * sample,
            y: visible.first.core.y,
            width: 512 * sample,
            height: probe.height,
          )
        : (
            x: visible.first.core.x,
            y: positive ? edge.y + edge.height : edge.y - 512 * sample,
            width: probe.width,
            height: 512 * sample,
          );
    final row = planReaderTiles(width: probe.width, height: probe.height, visible: area, physicalScale: 1 / sample);
    for (final tile in row.take(count.abs())) {
      _prefetch.add((index, tile));
    }
  }

  void _planAdjacentPage(int index) {
    final probe = _probes[index];
    if (probe == null || !_active(index)) return;
    final sample = _tiles.isEmpty ? 1 : _tiles.first.$2.sampleSize;
    final spec = _bases[index] ??
        planReaderTiles(width: probe.width, height: probe.height, physicalScale: 1 / sample).first;
    _prefetch.add((index, spec));
  }

  void _cancel(Completer<void> token) {
    if (!token.isCompleted) token.complete();
  }

  MangaRequest _request(Completer<void> token, {required bool visible}) => MangaRequest(
    requestId: 'reader-$_generation-${++_serial}',
    sessionGeneration: _generation,
    authorizationGeneration: 0,
    purpose: visible ? MangaPurpose.read : MangaPurpose.prefetch,
    userInitiated: visible,
    incognito: incognito,
    timeout: const Duration(seconds: 30),
    cancel: token.future,
  );

  // 视口变化只替换目标集，不为每帧排一批 Future。限制在途像素和上传，原生另限巨图单并发。
  void _schedule() {
    if (_closing != null) return;
    for (final index in _visible.keys) {
      if (_jobs >= _maxJobs) return;
      if (_bases[index] case final base?) _ensureTile((index, base));
    }
    for (final index in _visible.keys) {
      if (_jobs >= _maxJobs) return;
      _ensureOpen(index);
    }
    for (final index in _visible.keys) {
      if (_jobs >= _maxJobs) return;
      final handle = _pages[index]?.handle;
      if (handle == null || _failed.contains(index)) continue;
      if (_cropBorders && !_crops.containsKey(index) && !_cropping.containsKey(index)) {
        _startCrop(index, handle);
      }
    }
    for (final key in _tiles) {
      if (_jobs >= _maxJobs) return;
      if (key.$2 != _bases[key.$1]) _ensureTile(key);
    }
    if (_prefetchFull) return;
    if (_preview case final index?) _ensureOpen(index);
    for (final key in _prefetch) {
      if (_prefetchFull) return;
      // 长条页至少有一块上屏后再沿图向外取，避免与巨图单并发的首屏争用。
      final visible = _visible[key.$1];
      if (visible != null && (visible.isEmpty || image(key.$1, visible.first) == null)) continue;
      _ensureTile(key);
    }
    if (_tiles.isEmpty) return;
    for (final index in _neighbors) {
      if (_prefetchFull) return;
      _ensureOpen(index);
    }
  }

  bool get _prefetchFull => _jobs >= _maxJobs || _prefetchJobs >= _maxPrefetchJobs;

  void _track(Future<void> task, {bool prefetch = false}) {
    _jobs++;
    if (prefetch) _prefetchJobs++;
    _pending.add(task);
    unawaited(
      task.whenComplete(() {
        _pending.remove(task);
        _jobs--;
        if (prefetch) _prefetchJobs--;
        _schedule();
      }),
    );
  }

  void _ensureOpen(int index) {
    if (_pages.containsKey(index) || _failed.contains(index) || !_active(index)) return;
    final prefetch = !_visible.containsKey(index);
    if (prefetch && _skipPrefetch.contains(index)) return;
    if (!_needsHandle(index) || !_makeSlot()) return;
    final page = _pages[index] = _Page();
    _track(_open(index, page), prefetch: prefetch);
  }

  Future<void> _open(int index, _Page page) async {
    final visible = _visible.containsKey(index);
    try {
      final handle = await _workspace.openReaderPage(_chapterId, index, _request(page.cancel, visible: visible));
      if (page.cancel.isCompleted) {
        await _closeHandle(handle);
        return;
      }
      page.handle = handle;
      _probes[index] = handle.probe;
      final base = planReaderBaseTile(handle.probe, lowMemory: lowMemory);
      if (base != null) {
        _bases[index] = base;
      } else {
        _bases.remove(index);
      }
      if (_visible.containsKey(index)) {
        _plan();
        _onChanged();
      } else if (_active(index)) {
        _planAdjacentPage(index);
      } else {
        _release(index);
      }
    } catch (error, stack) {
      if (page.cancel.isCompleted) return;
      if (!visible) {
        // 仅本机时邻页预取被拒，翻到该页才按手动读图请求。
        _skipPrefetch.add(index);
        _release(index);
        return;
      }
      if (error case MangaRemoteException(challenge: final request?)) {
        if (_challenges.length >= 8) _challenges.remove(_challenges.keys.first);
        _challenges[index] = request;
      }
      _onOpenError(error);
      _fail(index, error, stack);
    }
  }

  void _fail(int index, Object error, StackTrace stack) {
    if (!_failed.add(index)) return;
    campusLog('[MangaReader] action=tile errorType=${error.runtimeType}\n$stack');
    _release(index);
    _onChanged();
  }

  void _ensureTile(_Key key) {
    final (index, spec) = key;
    final handle = _pages[index]?.handle;
    final prefetch = !_tiles.contains(key);
    if (handle == null || _decoding.containsKey(key)) return;
    if (prefetch && (_skipPrefetch.contains(index) || _warmed.contains(key))) return;
    if (_cache[key] != null) {
      if (prefetch) _warmed.add(key);
      return;
    }
    // RGBA 输出、ImmutableBuffer 和上传中的图像按三份预留，完成后按实际纹理尺寸修正。
    // 不在同一预取窗口反复解已被淘汰的块。低内存大视口留出后续可见块的空间。
    if (prefetch && lowMemory && _visibleBytes > _cache.maxBytes * 2 ~/ 3) return;
    if (!_cache.reserve(key, spec.byteLength * 3)) return;
    final token = _decoding[key] = Completer<void>();
    _track(_decode(handle, key, token), prefetch: prefetch);
  }

  Future<void> _decode(MangaReaderPageHandle handle, _Key key, Completer<void> token) async {
    final (index, spec) = key;
    ui.Image? image;
    var cached = false;
    try {
      final pixels = await handle.decodeTile(spec, _request(token, visible: _tiles.contains(key)));
      if (token.isCompleted) return;
      image = await _upload(pixels);
      if (token.isCompleted) return;
      cached = _cache.put(key, image, image.width * image.height * 4);
      if (cached && _tiles.contains(key)) {
        _cache.pin(key);
        _onChanged();
      } else if (cached && _prefetch.contains(key)) {
        _warmed.add(key);
      }
    } catch (error, stack) {
      if (token.isCompleted) return;
      if (_tiles.contains(key)) {
        _fail(index, error, stack);
      } else if (_skipPrefetch.add(index)) {
        // 同一超长图的远端块失败不能遮住当前正常页；滚到眼前时再按可见请求处理。
        campusLog('[MangaReader] action=prefetch_tile errorType=${error.runtimeType}\n$stack');
      }
    } finally {
      if (!cached) {
        image?.dispose();
        _cache.remove(key);
      }
      _decoding.remove(key);
    }
  }

  static Future<ui.Image> _upload(MangaReaderTilePixels pixels) async {
    final buffer = await ui.ImmutableBuffer.fromUint8List(pixels.pixels);
    ui.ImageDescriptor? descriptor;
    ui.Codec? codec;
    try {
      descriptor = ui.ImageDescriptor.raw(
        buffer,
        width: pixels.width,
        height: pixels.height,
        rowBytes: pixels.stride,
        pixelFormat: ui.PixelFormat.rgba8888,
      );
      codec = await descriptor.instantiateCodec();
      return (await codec.getNextFrame()).image;
    } finally {
      codec?.dispose();
      descriptor?.dispose();
      buffer.dispose();
    }
  }

  // 大幅页面只抽取中央一条带。未覆盖完整边界的轴不裁剪，避免把图中留白当成外边缘。
  void _startCrop(int index, MangaReaderPageHandle handle) {
    final p = handle.probe;
    var step = 1;
    while (step < 8 && math.max(p.width, p.height) > 512 * step) {
      step *= 2;
    }
    final w = math.min(p.width, 512 * step);
    final h = math.min(p.height, 512 * step);
    final x = (p.width - w) ~/ (2 * step) * step;
    final y = (p.height - h) ~/ (2 * step) * step;
    final spec = MangaReaderTileSpec(source: (x: x, y: y, width: w, height: h), sampleSize: step);
    final token = Completer<void>();
    if (!_cache.reserve(token, spec.byteLength)) return;
    _cropping[index] = token;
    _track(_detectCrop(index, handle, spec, token));
  }

  Future<void> _detectCrop(
    int index,
    MangaReaderPageHandle handle,
    MangaReaderTileSpec spec,
    Completer<void> token,
  ) async {
    final p = handle.probe;
    var bounds = ui.Rect.fromLTWH(0, 0, p.width.toDouble(), p.height.toDouble());
    try {
      final pixels = await handle.decodeTile(spec, _request(token, visible: true));
      if (token.isCompleted) return;
      final rotated = p.exifOrientation >= 5 && p.exifOrientation <= 8;
      final trimX = spec.source.width == p.width && !(_webtoon && rotated);
      final trimY = spec.source.height == p.height && !(_webtoon && !rotated);
      final area = detectCropBorders(pixels, webtoon: !trimY);
      final dx = p.width / pixels.width;
      final dy = p.height / pixels.height;
      bounds = ui.Rect.fromLTRB(
        trimX ? area.x * dx : 0,
        trimY ? area.y * dy : 0,
        trimX ? (area.x + area.width) * dx : p.width.toDouble(),
        trimY ? (area.y + area.height) * dy : p.height.toDouble(),
      );
    } catch (error, stack) {
      if (!token.isCompleted) {
        campusLog('[MangaReader] action=crop errorType=${error.runtimeType}\n$stack');
      }
    } finally {
      _cache.remove(token);
      _cropping.remove(index);
      if (!token.isCompleted) {
        _crops[index] = bounds;
        _onChanged();
      }
    }
  }

  void _release(int index) {
    final page = _pages.remove(index);
    if (page == null) return;
    _cancel(page.cancel);
    for (final task in _decoding.entries) {
      if (task.key.$1 == index) _cancel(task.value);
    }
    if (_cropping[index] case final token?) _cancel(token);
    if (page.handle case final handle?) {
      final closing = _closeHandle(handle);
      _pending.add(closing);
      unawaited(closing.whenComplete(() => _pending.remove(closing)));
    }
  }

  Future<void> _closeHandle(MangaReaderPageHandle handle) async {
    try {
      await handle.close();
    } catch (error, stack) {
      campusLog('[MangaReader] action=release errorType=${error.runtimeType}\n$stack');
    }
  }

  /// 已探测的尺寸和可见纹理仍有效，重建整份视口会丢失长图的原图锚点。
  /// 只撤回在途开页，后续请求立即按新的隐身状态分配缓存。
  void setIncognito(bool value) {
    if (value == incognito) return;
    incognito = value;
    for (final entry in _pages.entries.toList()) {
      if (entry.value.handle == null) _release(entry.key);
    }
    _schedule();
  }

  void suspend() {
    request(const {}, count: 0, velocity: 0, cropBorders: _cropBorders, webtoon: _webtoon);
    for (final index in _pages.keys.toList()) {
      _release(index);
    }
    _cache.clear();
  }

  Future<void> close() => _closing ??= _finish();

  Future<void> _finish() async {
    suspend();
    await Future.wait(_pending);
    _probes.clear();
    _bases.clear();
    _crops.clear();
    _failed.clear();
    _challenges.clear();
    _skipPrefetch.clear();
  }
}
