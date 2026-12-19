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

/// 单章内纹理按字节保留，页面只在可见或预取窗口内持有租约。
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
  final _failed = <int>{};
  final _challenges = <int, MangaChallengeRequest>{};
  MangaChallengeRequest? challenge(int index) => _challenges[index];
  final _crops = <int, ui.Rect>{};
  final _decoding = <_Key, Completer<void>>{};
  final _cropping = <int, Completer<void>>{};
  final _pending = <Future<void>>{};
  Set<int> _visible = {};
  Set<int> _wanted = {};
  Set<_Key> _tiles = {};
  final _prefetch = <_Key>{};
  final _skipPrefetch = <int>{};
  bool _cropBorders = false;
  bool _webtoon = false;
  int _jobs = 0;
  static int _nextGeneration = 0;
  final _generation = ++_nextGeneration;
  int _serial = 0;
  Future<void>? _closing;

  ui.Image? image(int index, MangaReaderTileSpec spec) => _cache[(index, spec)];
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
    if (_webtoon != webtoon || _cropBorders != cropBorders) {
      _webtoon = webtoon;
      _cropBorders = cropBorders;
      _crops.clear();
      for (final task in _cropping.values) {
        _cancel(task);
      }
    }
    _visible = pages.keys.where((index) => index >= 0 && index < count).toSet();
    final wanted = {..._visible};
    _prefetch.clear();
    if (_visible.isNotEmpty) {
      final window = computePrefetchWindow(pagesPerSecond: velocity, lowMemory: lowMemory);
      final last = _visible.reduce(math.max);
      final first = _visible.reduce(math.min);
      // 超长条优先沿当前图往前取，翻页前无需重复解整幅。
      _prefetchStrip(last, pages[last]!, window.ahead);
      _prefetchStrip(first, pages[first]!, -window.behind);
      for (var i = 1; i <= math.max(window.ahead, window.behind); i++) {
        if (i <= window.ahead && last + i < count) wanted.add(last + i);
        if (i <= window.behind && first >= i) wanted.add(first - i);
      }
    }
    _wanted = wanted;
    final tiles = <_Key>{
      for (final index in _visible)
        for (final spec in pages[index]!) (index, spec),
    };
    for (final key in _tiles.difference(tiles)) {
      _cache.unpin(key);
    }
    for (final key in tiles.difference(_tiles)) {
      _cache.pin(key);
    }
    _tiles = tiles;
    for (final index in _pages.keys.toList()) {
      if (!wanted.contains(index)) _release(index);
    }
    _planAdjacentPages();
    for (final job in _decoding.entries) {
      if (!tiles.contains(job.key) && !_prefetch.contains(job.key)) {
        _cancel(job.value);
      }
    }
    _schedule();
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

  // 邻页仅预取首块，沿用当前采样档。
  void _planAdjacentPages() {
    if (_tiles.isEmpty) return;
    final sample = _tiles.first.$2.sampleSize;
    for (final index in _wanted) {
      if (_visible.contains(index)) continue;
      final probe = _probes[index];
      if (probe == null) continue;
      final first = planReaderTiles(width: probe.width, height: probe.height, physicalScale: 1 / sample).first;
      _prefetch.add((index, first));
    }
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
    for (final index in _visible) {
      if (_jobs >= 2) return;
      _ensureOpen(index);
    }
    for (final index in _visible) {
      if (_jobs >= 2) return;
      final handle = _pages[index]?.handle;
      if (handle == null || _failed.contains(index)) continue;
      if (_cropBorders && !_crops.containsKey(index) && !_cropping.containsKey(index)) {
        _startCrop(index, handle);
      }
    }
    for (final key in _tiles) {
      if (_jobs >= 2) return;
      _ensureTile(key);
    }
    // 仅探测尺寸的首帧，保留空闲槽给即将到来的可见瓦片。
    if (_tiles.isEmpty || _jobs > 0) return;
    _planAdjacentPages();
    for (final key in _prefetch) {
      if (_jobs > 0) return;
      _ensureTile(key);
    }
    for (final index in _wanted) {
      if (_jobs > 0) return;
      if (!_visible.contains(index) && !_skipPrefetch.contains(index)) _ensureOpen(index);
    }
  }

  void _track(Future<void> task) {
    _pending.add(task);
    unawaited(
      task.whenComplete(() {
        _pending.remove(task);
        _jobs--;
        _schedule();
      }),
    );
  }

  void _ensureOpen(int index) {
    if (_pages.containsKey(index) || _failed.contains(index)) return;
    final page = _pages[index] = _Page();
    _jobs++;
    _track(_open(index, page));
  }

  Future<void> _open(int index, _Page page) async {
    final visible = _visible.contains(index);
    try {
      final handle = await _workspace.openReaderPage(_chapterId, index, _request(page.cancel, visible: visible));
      if (page.cancel.isCompleted) {
        await _closeHandle(handle);
        return;
      }
      page.handle = handle;
      _probes[index] = handle.probe;
      _onChanged();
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
    if (handle == null || _decoding.containsKey(key) || _cache[key] != null) {
      return;
    }
    // RGBA 输出、ImmutableBuffer 和上传中的图像按三份预留，完成后按实际纹理尺寸修正。
    final reservation = spec.byteLength * 3;
    // 预取只能用闲置容量，不能驱逐上一轮预取项，否则接近满额时会反复解同一块。
    if (!_tiles.contains(key) && (_skipPrefetch.contains(index) || reservation > _cache.maxBytes - _cache.usedBytes)) {
      return;
    }
    if (!_cache.reserve(key, reservation)) return;
    final token = _decoding[key] = Completer<void>();
    _jobs++;
    _track(_decode(handle, key, token));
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
    _jobs++;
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
      _jobs++;
      _track(_closeHandle(handle));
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
    _cache.clear();
  }

  Future<void> close() => _closing ??= _finish();

  Future<void> _finish() async {
    suspend();
    await Future.wait(_pending);
    _probes.clear();
    _crops.clear();
    _failed.clear();
    _challenges.clear();
    _skipPrefetch.clear();
  }
}
