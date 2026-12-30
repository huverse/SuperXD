import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data' show BytesBuilder;
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:mime/mime.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:pool/pool.dart';
import 'package:synchronized/synchronized.dart';

import 'package:superxd/domain/anime_kazumi_rule.dart' show animeIsCaptchaPage;
import 'package:superxd/domain/campus_http.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/endpoint_route.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/toolbox/toolbox_models.dart';
import 'package:superxd/toolbox/toolbox_url.dart';

// 图片会盖住卡片 Material 上的按压色，透明 Material 要叠在图上，和图片共用圆角裁剪。
class ToolboxImageButton extends StatelessWidget {
  const ToolboxImageButton({super.key, required this.onTap, required this.child});
  final VoidCallback onTap;
  final Widget child;
  static const borderRadius = BorderRadius.all(Radius.circular(CampusGap.medium));

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: borderRadius,
    child: Stack(
      fit: StackFit.passthrough,
      children: [
        child,
        Positioned.fill(child: Material(type: MaterialType.transparency, child: InkWell(onTap: onTap))),
      ],
    ),
  );
}

/// 同组图片共用的会话内图床顺序。只记固定主机与失败次数，不保留图片地址或页面。
final class ToolboxImageRoutes {
  ToolboxImageRoutes(List<String> hosts)
      : assert(hosts.isNotEmpty), _hosts = List.unmodifiable(hosts), _failures = List.filled(hosts.length, 0);

  final List<String> _hosts;
  final List<int> _failures;
  int _preferred = 0;

  String _next(Set<String> urls) {
    if (_preferred == 0 || !_hosts.contains(Uri.tryParse(urls.first)?.host)) return urls.first;
    for (var i = 0; i < _hosts.length; i++) {
      final host = _hosts[(_preferred + i) % _hosts.length];
      for (final url in urls) {
        if (Uri.tryParse(url)?.host == host) return url;
      }
    }
    return urls.first;
  }

  // 只用真实传输失败和首帧成功调整顺序，单张图片缺失不影响整站。
  void _record(String host, {required bool reachable}) {
    final index = _hosts.indexOf(host);
    if (index == -1) return;
    _failures[index] = reachable ? 0 : math.min(2, _failures[index] + 1);
    if (index == _preferred && _failures[index] == 2) {
      _preferred = (_preferred + 1) % _hosts.length;
    }
  }
}

// 首帧和其时长留在同一解码器上，动画继续从第二帧播放。
final class _BufferedFirstFrameCodec implements ui.Codec {
  _BufferedFirstFrameCodec(this._codec, this._frame);

  final ui.Codec _codec;
  ui.FrameInfo? _frame;

  @override
  int get frameCount => _codec.frameCount;
  @override
  int get repetitionCount => _codec.repetitionCount;

  @override
  Future<ui.FrameInfo> getNextFrame() {
    final frame = _frame;
    if (frame == null) return _codec.getNextFrame();
    // keepAlive 后恢复时，Flutter 先尝试取帧再登记监听；同步返回会吞掉单帧图。
    // 微任务前流若已销毁，dispose 已回收首帧，不再交给已释放的流。
    final ready = Completer<ui.FrameInfo>.sync();
    scheduleMicrotask(() {
      if (_frame == null) return;
      _frame = null;
      ready.complete(frame);
    });
    return ready.future;
  }

  @override
  void dispose() {
    _frame?.image.dispose();
    _frame = null;
    _codec.dispose();
  }
}

// 只有 Flutter 真正释放流才停止取图，临时移除监听但仍有 keepAlive 时继续。
final class _CoverStream extends MultiFrameImageStreamCompleter {
  _CoverStream(_CoverLoad load) : _pending = WeakReference(load), super(codec: load.ready.future, scale: 1);
  // 内存缓存里的流不保留已经交付的加载任务及其传输和解码器。
  final WeakReference<_CoverLoad> _pending;

  @override
  void onDisposed() {
    if (_pending.target case final load?) {
      load.disposed = true;
      if (!load.ready.isCompleted) load.stop.cancel();
    }
    super.onDisposed();
  }
}

// 每一代授权仅注册一次取消回调，不随已经划过的图片数增长。
final class _CoverGroup {
  _CoverGroup([Future<void>? cancel]) {
    if (cancel != null) unawaited(cancel.then<void>(abort, onError: abort));
  }

  final active = <ToolboxCancellation>{};
  bool cancelled = false;

  void abort([Object? _]) {
    cancelled = true;
    for (final stop in active) {
      stop.cancel();
    }
  }
}

final class _CoverLoad {
  _CoverLoad(this.epoch, Future<void>? cancel) : group = cancel == null ? null : _groups[cancel] ??= _CoverGroup(cancel) {
    epoch.active.add(stop);
    group?.active.add(stop);
    if (group?.cancelled == true) stop.cancel();
  }

  static final _groups = Expando<_CoverGroup>();
  final _CoverGroup epoch;
  final _CoverGroup? group;
  final stop = ToolboxCancellation();
  // 在复核授权后同步交接，避免流在复核与 Flutter 接管之间销毁。
  final ready = Completer<ui.Codec>.sync();
  bool disposed = false;
  Duration transferred = Duration.zero;

  void finish() {
    epoch.active.remove(stop);
    group?.active.remove(stop);
  }
}

// 百宝箱里的小网络图（学习通头像、课程封面）：经共用请求内核 CampusHttp 取字节（整次 timeout、响应上限 limit、开发者模式下的请求记录），
// 逐跳检查公网地址、最多跳 5 次；按显示大小解码：铺满边长 side 个物理像素的方块（cover）时短边不小于 side，原图更小就按原图，不多占内存。
// 以前直接用 Image.network：Flutter 自带的 HttpClient 没有超时与上限、不进请求记录，44dp 的头像也按原图解码（性能审查 P1-4、P2-8）。
// 取失败的从图片缓存里拿掉，下次显示时重新取（同 NetworkImage），不自动重试。
// [人工决策-2026-11-21 14:04:30] 共用连接与同时取的上限（11-21 Codex 总交接第 7.3 节，用户说按最佳实践做）：原来每张图各建一份 CampusHttp、
// 取完就关，一屏十几张海报各自重新握手；改成每个模块共用一份（随进程存在，Dart 默认空闲 15 秒断开，一屏海报是一阵一阵取的够用），
// 同时最多取 concurrency 张（其余排队），不和播放、搜索抢带宽。测试注入了 client 的仍是每次一份、用完关掉。
@immutable
class ToolboxRemoteImage extends ImageProvider<ToolboxRemoteImage> {
  const ToolboxRemoteImage(
    this.url, {
    required this.module,
    this.fallbackUrl,
    this.fallbackUrls = const [],
    this.routes,
    this.shareTransportBudget = false,
    int? side,
    int? targetWidth,
    int? targetHeight,
    this.client,
    this.publicOnly = false,
    this.allowHttp = false,
    this.canRequest,
    this.canSend,
    this.allowTarget,
    this.allowRedirect,
    this.cancel,
    this.onNetwork,
  }) : assert(side != null || (targetWidth != null && targetHeight != null)),
       targetWidth = targetWidth ?? side ?? 0,
       targetHeight = targetHeight ?? side ?? 0,
       side = side ?? (targetHeight != null && targetWidth != null && targetHeight > targetWidth ? targetHeight : (targetWidth ?? 0));

  final String url;
  /// 同一封面的备选尺寸。沿用原访问策略与像素目标，磁盘缓存按实际下载的地址区分。
  final String? fallbackUrl;
  /// 追加在 fallbackUrl 之后，作为图片缓存键的一部分，传入后不可修改。
  final List<String> fallbackUrls;
  final ToolboxImageRoutes? routes;
  /// 同图不同尺寸共用传输时限，主机失联后跳过它的其余尺寸。受管图床默认如此。
  final bool shareTransportBudget;
  // 请求记录里的模块名。
  final String module;
  final int side;
  final int targetWidth;
  final int targetHeight;
  // 测试注入（每次取图一份、取完关掉）；为空用这个模块共用的那份（transportFor）。
  final http.Client Function()? client;
  final bool publicOnly;
  // [人工决策-2026-12-24 17:20:00] 按需接收公网 HTTP 图片，含备选与跳转。放宽策略的结果与只用 HTTPS 的缓存隔离。
  final bool allowHttp;
  // 图片键会进入 Flutter 缓存。回调须避免强持有页面，排队结束和跳转时重查授权。
  final bool Function()? canRequest;
  /// 发送前检查图床的限流窗口。已缓存的封面仍可正常显示。
  final bool Function(Uri target)? canSend;
  final bool Function(Uri)? allowTarget;
  final bool Function(Uri from, Uri to)? allowRedirect;
  final Future<void>? cancel;
  /// 实际取图才回报该候选的传输耗时。缓存、主动取消和本机策略拦截均不采样。
  final void Function(Uri target, Duration elapsed, EndpointFailureClass failure, int? statusCode, String? retryAfter)? onNetwork;

  static const timeout = Duration(seconds: 15);
  // [人工决策-2026-12-24 17:20:00] 扩大单张和共享磁盘上限，仍在超过任一限额时回收到低水位。
  static const limit = 10 * 1024 * 1024;
  static const pixelLimit = 16 * 1024 * 1024;
  static const concurrency = 6;
  static const _diskMaxFiles = 1200;
  static const _diskMaxBytes = 128 * 1024 * 1024;
  static final _inFlutterTest = Platform.environment.containsKey('FLUTTER_TEST');
  static final _shared = <(String, bool), CampusHttp>{};
  static final _pool = Pool(concurrency);
  static Directory? _resolvedCacheRoot;
  // 发布图片、核算占用和清理共用一把锁。读缓存、联网和解码不排在锁上。
  static final _diskLock = Lock();
  static final _cacheEpochs = <String, _CoverGroup>{};
  static final _moduleName = RegExp(r'^[A-Za-z0-9_-]+$');
  static const _diskCheckWrites = 32;
  static int _writesUntilCheck = 0;
  static int _estimatedFiles = 0;
  static int _estimatedBytes = 0;

  @visibleForTesting
  static void useDiskCacheForTesting(Directory? root) {
    if (!_inFlutterTest) throw StateError('仅允许在测试环境替换缓存目录');
    _resolvedCacheRoot = root;
    _writesUntilCheck = 0;
    _cacheEpochs.clear();
  }

  // 一个模块共用的那份（随进程存在，不关）。
  @visibleForTesting
  static CampusHttp transportFor(String module, {bool publicOnly = false}) =>
      _shared.putIfAbsent((module, publicOnly), () => publicOnly ? CampusHttp.publicOnly(module) : CampusHttp(module));

  // 普通影院和学习通清除数据时，临时图片清理失败仍要继续删除业务库。
  static Future<void> clearDiskCache([String? module]) async {
    try {
      await clearDiskCacheOrThrow(module);
    } catch (error, stack) {
      campusLog('[ToolboxImage] action=clear_cache module=${module ?? 'all'} errorType=${error.runtimeType}\n$stack');
    }
  }

  static Future<void> clearDiskCacheOrThrow(String? module) {
    // 先作废尚在排队或传输的请求，再等已开始的写入完成。
    if (module == null) {
      for (final epoch in _cacheEpochs.values) {
        epoch.abort();
      }
      _cacheEpochs.clear();
    } else {
      _cacheEpochs.remove(module)?.abort();
    }
    return _diskLock.synchronized(() async {
      final root = await _resolveCacheRoot();
      if (root == null) return;
      final target = module == null ? root : _moduleDirectory(root, module);
      _writesUntilCheck = 0;
      if (await target.exists()) await target.delete(recursive: true);
    });
  }

  static Future<int> diskCacheBytes(String module) => _diskLock.synchronized(() async {
    final root = await _resolveCacheRoot();
    if (root == null) return 0;
    final dir = _moduleDirectory(root, module);
    if (!await dir.exists()) return 0;
    var size = 0;
    await for (final file in dir.list(followLinks: false)) {
      if (file is File) size += await file.length();
    }
    return size;
  });

  static Directory _moduleDirectory(Directory root, String module) {
    if (!_moduleName.hasMatch(module)) throw ArgumentError('图片缓存模块名无效');
    return Directory(path.join(root.path, module));
  }

  static Future<Directory?> _resolveCacheRoot() async {
    if (_inFlutterTest || _resolvedCacheRoot != null) return _resolvedCacheRoot;
    final temp = await getTemporaryDirectory();
    return _resolvedCacheRoot = Directory(path.join(temp.path, 'toolbox_images'));
  }

  Future<File?> _diskSlot(String url) async {
    final root = await _resolveCacheRoot();
    if (root == null) return null;
    final dir = _moduleDirectory(root, module);
    final digest = sha256.convert(utf8.encode(url)).toString().substring(0, 32);
    return File(path.join(dir.path, allowHttp ? 'http-$digest.img' : '$digest.img'));
  }

  // 覆写也按新增估算，宁可提前复核。首次写入和每批写入后按磁盘实况校正。
  static Future<void> _pruneIfNeeded(Directory root, int writtenBytes) async {
    _estimatedBytes += writtenBytes;
    _estimatedFiles++;
    if (--_writesUntilCheck > 0 && _estimatedFiles <= _diskMaxFiles && _estimatedBytes <= _diskMaxBytes) return;
    try {
      final dated = <(File, DateTime, int)>[];
      var totalBytes = 0;
      await for (final entity in root.list(recursive: true, followLinks: false)) {
        if (entity is! File) continue;
        if (entity.path.endsWith('.tmp')) {
          try {
            await entity.delete();
            continue;
          } on FileSystemException catch (error, stack) {
            // 未能移除的临时文件仍按实际大小计入配额，其他成品照常复核。
            campusLog('[ToolboxImage] action=prune_tmp errorType=${error.runtimeType}\n$stack');
          }
        }
        final stat = await entity.stat();
        if (stat.type != FileSystemEntityType.file) continue;
        dated.add((entity, stat.modified, stat.size));
        totalBytes += stat.size;
      }
      _writesUntilCheck = _diskCheckWrites;
      _estimatedFiles = dated.length;
      _estimatedBytes = totalBytes;
      if (_estimatedFiles <= _diskMaxFiles && _estimatedBytes <= _diskMaxBytes) return;
      dated.sort((a, b) => a.$2.compareTo(b.$2));
      const keepFiles = _diskMaxFiles * 3 ~/ 4;
      const keepBytes = _diskMaxBytes * 3 ~/ 4;
      for (final (file, _, size) in dated) {
        if (_estimatedFiles <= keepFiles && _estimatedBytes <= keepBytes) break;
        try {
          await file.delete();
          _estimatedFiles--;
          _estimatedBytes -= size;
        } on FileSystemException catch (error, stack) {
          campusLog('[ToolboxImage] action=prune_entry errorType=${error.runtimeType}\n$stack');
        }
      }
    } catch (error, stack) {
      campusLog('[ToolboxImage] action=prune errorType=${error.runtimeType}\n$stack');
    }
  }

  Future<void> _writeDiskCache(_CoverLoad load, File file, Uint8List bytes) =>
      _diskLock.synchronized(() async {
        final tmp = File('${file.path}.tmp');
        try {
          if (!_allowed(load)) return;
          await file.parent.create(recursive: true);
          await tmp.writeAsBytes(bytes, flush: false);
          if (!_allowed(load)) {
            await tmp.delete();
            return;
          }
          await tmp.rename(file.path);
          await _pruneIfNeeded(file.parent.parent, bytes.length);
        } catch (error, stack) {
          campusLog('[ToolboxImage] action=write_cache errorType=${error.runtimeType}\n$stack');
          try {
            if (await tmp.exists()) await tmp.delete();
          } on FileSystemException {
            // 下轮复核会回收遗留临时文件。
          }
        }
      });

  // 不信任文件名和 Content-Type。mime 的内置表未收录 BMP、ICO 和 AVIF。
  static bool _imageHeader(Uint8List bytes) =>
      lookupMimeType('', headerBytes: bytes)?.startsWith('image/') == true ||
      bytes.length >= 12 && (bytes[0] == 0x42 && bytes[1] == 0x4d ||
          ByteData.sublistView(bytes).getUint32(0) == 0x00000100 ||
          const {'ftypavif', 'ftypavis'}.contains(String.fromCharCodes(bytes, 4, 12)));

  Future<ui.Codec> _decodeScaled(_CoverLoad load, Uint8List bytes, ImageDecoderCallback decode) async {
    if (bytes.isEmpty || bytes.length > limit || !_imageHeader(bytes)) throw const FormatException('图片内容无效');
    final codec = await decode(await ui.ImmutableBuffer.fromUint8List(bytes), getTargetSize: (width, height) {
      // 在创建 Codec 前限制原图尺寸，缩放后的尺寸不足以约束解码期间的内存。
      if (height <= 0 || width <= 0 || width > pixelLimit ~/ height) throw const FormatException('图片尺寸超限');
      final scale = math.max(targetWidth / width, targetHeight / height);
      return scale >= 1
          ? const ui.TargetImageSize()
          : ui.TargetImageSize(width: math.max(1, (width * scale).ceil()), height: math.max(1, (height * scale).ceil()));
    });
    try {
      _checkAccess(load);
      return _BufferedFirstFrameCodec(codec, await codec.getNextFrame());
    } catch (_) {
      codec.dispose();
      rethrow;
    }
  }

  @override
  Future<ToolboxRemoteImage> obtainKey(ImageConfiguration configuration) {
    if (canRequest?.call() == false) throw const FormatException('图片访问已撤回');
    return SynchronousFuture(this);
  }

  @override
  ImageStreamCompleter loadImage(ToolboxRemoteImage key, ImageDecoderCallback decode) {
    final load = _CoverLoad(_cacheEpochs.putIfAbsent(key.module, _CoverGroup.new), key.cancel);
    final stream = _CoverStream(load);
    unawaited(Future.microtask(() => key._loadCover(load, decode)));
    return stream;
  }

  bool _allowed(_CoverLoad load) => !load.stop.isCancelled && load.group?.cancelled != true && load.epoch == _cacheEpochs[module] &&
      canRequest?.call() != false;

  void _checkAccess(_CoverLoad load, [Uri? uri]) {
    if (load.stop.isCancelled) throw http.RequestAbortedException();
    if (!_allowed(load) || uri != null && allowTarget?.call(uri) == false) {
      throw const FormatException('图片访问已撤回');
    }
  }

  Future<void> _loadCover(_CoverLoad load, ImageDecoderCallback decode) async {
    final candidates = {url, ?fallbackUrl, ...fallbackUrls}..remove('');
    final slots = <String, File>{};
    ui.Codec? buffered;
    try {
      if (candidates.isEmpty) throw const FormatException('缺少图片地址');
      // 所有候选先查磁盘，重启后即使原图床仍不可达也能离线复用。
      if (client == null || (_inFlutterTest && _resolvedCacheRoot != null)) {
        for (final candidate in candidates) {
          _checkAccess(load);
          if (allowTarget != null && !allowTarget!(toolboxPublicUrl(candidate, httpsOnly: !allowHttp))) continue;
          buffered = await _readCache(load, candidate, slots, decode);
          if (buffered != null) {
            _checkAccess(load, Uri.parse(candidate));
            load.ready.complete(buffered);
            return;
          }
        }
      }
      while (true) {
        final before = candidates.length;
        if (ToolboxImageGate.held) await Future.any([ToolboxImageGate.wait(), load.stop.signal]);
        _checkAccess(load);
        try {
          // 等到有并发名额才读共享顺序，同一屏排在后面的图可以跳过已连续失败的图床。
          final (source, target, resolved, bytes, elapsed) = await _pool.withResource(() => _fetchNext(candidates, load));
          _checkAccess(load, resolved);
          try {
            buffered = await _decodeScaled(load, bytes, decode);
          } catch (_) {
            _checkAccess(load, resolved);
            _observe(target, elapsed, EndpointFailureClass.corruptContent, 200);
            rethrow;
          }
          _checkAccess(load, target);
          _checkAccess(load, resolved);
          if (slots[source] case final file?) unawaited(_writeDiskCache(load, file, bytes));
          routes?._record(target.host, reachable: true);
          _observe(target, elapsed, EndpointFailureClass.none, 200);
          // 观察回调可能同步清理缓存或释放最后一个监听。
          _checkAccess(load, resolved);
          load.ready.complete(buffered);
          return;
        } catch (error) {
          if (buffered != null || candidates.length == before || candidates.isEmpty || !_allowed(load) ||
              error is http.RequestAbortedException || error is CampusHttpPrivateAddress || load.transferred >= timeout) {
            rethrow;
          }
        }
      }
    } catch (error, stack) {
      // 交接后由 Flutter 释放。已销毁的流不再接收结果，也不能淘汰后来同键的新请求。
      if (load.ready.isCompleted) rethrow;
      buffered?.dispose();
      if (load.disposed) return;
      PaintingBinding.instance.imageCache.evict(this);
      if (_transportError(error) || error is FormatException) {
        if (campusDiagnostics) campusLog('[ToolboxImage] action=load module=$module detail=${error.runtimeType}');
      } else {
        campusLog('[ToolboxImage] action=load module=$module errorType=${error.runtimeType}\n$stack');
      }
      if (!load.disposed) load.ready.completeError(error, stack);
    } finally {
      load.finish();
    }
  }

  Future<ui.Codec?> _readCache(_CoverLoad load, String candidate, Map<String, File> slots, ImageDecoderCallback decode) async {
    try {
      final file = await _diskSlot(candidate);
      if (file == null) return null;
      slots[candidate] = file;
      final stat = await file.stat();
      if (stat.type != FileSystemEntityType.file) return null;
      final cached = stat.size <= limit ? await file.readAsBytes() : Uint8List(0);
      try {
        return await _decodeScaled(load, cached, decode);
      } catch (error, stack) {
        if (!_allowed(load)) return null;
        campusLog('[ToolboxImage] action=evict_corrupt_cache module=$module errorType=${error.runtimeType}\n$stack');
        await _diskLock.synchronized(() async {
          // 解码期间另一尺寸可能已经用新文件覆盖了该槽。
          final now = await file.stat();
          if (now.size == stat.size && now.modified == stat.modified && _allowed(load)) await file.delete();
        });
      }
    } catch (error, stack) {
      campusLog('[ToolboxImage] action=read_cache module=$module errorType=${error.runtimeType}\n$stack');
    }
    return null;
  }

  void _observe(Uri target, Duration elapsed, EndpointFailureClass failure, int? statusCode, [String? retryAfter]) {
    try {
      onNetwork?.call(target, elapsed, failure, statusCode, retryAfter);
    } catch (error, stack) {
      campusLog('[ToolboxImage] action=observe module=$module errorType=${error.runtimeType}\n$stack');
    }
  }

  static bool _transportError(Object error) =>
      error is IOException || error is TimeoutException || error is http.ClientException;

  Future<(String, Uri, Uri, Uint8List, Duration)> _fetchNext(Set<String> remaining, _CoverLoad load) async {
    final candidate = routes?._next(remaining) ?? remaining.first;
    remaining.remove(candidate);
    final target = toolboxPublicUrl(candidate, httpsOnly: !allowHttp);
    final injected = client;
    final transport = injected == null
        ? transportFor(module, publicOnly: publicOnly || allowHttp)
        : CampusHttp(module, client: injected());
    final shared = routes != null || shareTransportBudget || onNetwork != null || canSend != null;
    final alternate = shared && remaining.any((next) => Uri.tryParse(next)?.host != target.host);
    final budget = timeout - load.transferred;
    const probe = Duration(seconds: 3);
    final deadline = alternate && probe < budget ? probe : budget;
    final watch = Stopwatch()..start();
    int? status;
    String? retryAfter;
    var challenge = false;
    Duration? charged;
    var uri = target;
    try {
      for (var hop = 0; hop < 5; hop++) {
        _checkAccess(load, uri);
        if (canSend?.call(uri) == false) {
          remaining.clear();
          throw const FormatException('图片线路暂不可用');
        }
        final left = deadline - watch.elapsed;
        if (left <= Duration.zero) throw TimeoutException('图片传输已超时');
        const preview = 64 << 10;
        final Map<String, String> headers;
        final Uint8List bytes;
        if (shared) {
          final data = BytesBuilder(copy: false);
          final response = await transport.sendStream(
            'GET', uri, timeout: left, limit: limit, prefixLimit: preview,
            followRedirects: false, cancel: load.stop.signal,
            onHeaders: (head) {
              status = head.statusCode;
              challenge = head.headers['cf-mitigated']?.toLowerCase() == 'challenge';
              retryAfter = head.headers['retry-after'];
              // 先保留明确的限流、拒绝或验证，不能被错误页超限、断流或超时改判为换线。
              if (challenge) return CampusHttpStreamDecision.reject;
              if (status == 503) return CampusHttpStreamDecision.prefix;
              return status == 200 ? CampusHttpStreamDecision.accept : CampusHttpStreamDecision.reject;
            },
            onChunk: data.add,
          );
          headers = response.head.headers;
          bytes = data.takeBytes();
        } else {
          // 单图沿用有界取图，不为普通头像启动流式拒收和异步收尾。
          final response = await transport.send('GET', uri, timeout: left, limit: limit,
              followRedirects: false, cancel: load.stop.signal);
          headers = response.headers;
          status = response.statusCode;
          bytes = response.bodyBytes;
        }
        _checkAccess(load, uri);
        if (!challenge && const {301, 302, 303, 307, 308}.contains(status)) {
          status = null;
          retryAfter = null;
          try {
            final location = headers['location'];
            if (location == null) throw const FormatException('缺少图片跳转地址');
            final next = toolboxPublicUrl(uri.resolve(location).toString(), httpsOnly: !allowHttp);
            if (allowRedirect?.call(uri, next) == false) throw const FormatException('未授权的图片跳转');
            _checkAccess(load, next);
            uri = next;
          } catch (_) {
            // 受管图床不能将安全策略拒绝的跳转视为换用中继的理由。
            if (shared) remaining.clear();
            rethrow;
          }
          continue;
        }
        if (shared && !challenge && (status == 503 || status == 200 && !_imageHeader(bytes))) {
          challenge = animeIsCaptchaPage(utf8.decode(
              Uint8List.sublistView(bytes, 0, math.min(bytes.length, preview)), allowMalformed: true));
        }
        if (status != 200 || challenge) throw FormatException('图片不可用：$status');
        return (candidate, target, uri, bytes, watch.elapsed);
      }
      throw const FormatException('图片跳转过多');
    } catch (error) {
      if (!_allowed(load) || error is http.RequestAbortedException) rethrow;
      if (error is TimeoutException && error.duration != null) charged = deadline;
      final failure = switch (status) {
        429 => EndpointFailureClass.rateLimited,
        _ when challenge => EndpointFailureClass.challengeRequired,
        401 || 403 => EndpointFailureClass.authRejected,
        404 => EndpointFailureClass.notFound,
        408 || 500 || 502 || 503 || 504 => EndpointFailureClass.serverTransient,
        null || 200 when error is TimeoutException => EndpointFailureClass.timeout,
        null || 200 when error is CampusHttpTooLarge => EndpointFailureClass.corruptContent,
        null || 200 when _transportError(error) => EndpointFailureClass.transportError,
        null || 200 => null,
        _ => EndpointFailureClass.httpRejected,
      };
      // 限流仅约束实际返回 429 的站点，不能让一个来源误封另一站。
      if (failure != null) _observe(status == 429 ? uri : target, charged ?? watch.elapsed, failure, status, retryAfter);
      if (shared && (challenge || status == 401 || status == 403 || status == 429 || error is CampusHttpTooLarge)) {
        remaining.clear();
      }
      if (shared && (failure == EndpointFailureClass.transportError || failure == EndpointFailureClass.timeout)) {
        routes?._record(target.host, reachable: false);
        // 同一张图换尺寸也连不上，直接试下一家图床。
        remaining.removeWhere((next) => Uri.tryParse(next)?.host == target.host);
      }
      rethrow;
    } finally {
      watch.stop();
      if (shared) load.transferred += charged ?? watch.elapsed;
      if (injected != null) transport.close();
    }
  }

  @override
  bool operator ==(Object other) =>
      other is ToolboxRemoteImage &&
      other.url == url &&
      other.fallbackUrl == fallbackUrl &&
      listEquals(other.fallbackUrls, fallbackUrls) &&
      other.routes == routes &&
      other.shareTransportBudget == shareTransportBudget &&
      other.module == module &&
      other.publicOnly == publicOnly &&
      other.allowHttp == allowHttp &&
      other.canRequest == canRequest &&
      other.canSend == canSend &&
      other.allowTarget == allowTarget &&
      other.allowRedirect == allowRedirect &&
      other.cancel == cancel &&
      other.onNetwork == onNetwork &&
      other.targetWidth == targetWidth &&
      other.targetHeight == targetHeight;

  @override
  int get hashCode => Object.hash(
    url, fallbackUrl, Object.hashAll(fallbackUrls), routes, shareTransportBudget, module, targetWidth, targetHeight,
    publicOnly, allowHttp, canRequest, canSend, allowTarget, allowRedirect, cancel, onNetwork,
  );
}

// [人工决策-2026-11-21 14:04:30] 播放优先（11-21 Codex 总交接第 7.5 节，用户说按最佳实践做）：电影院播放页在打开视频、卡住缓冲时 hold，
// 这期间新的小网络图先等着（最多 holdLimit，免得一直不出图），播放顺了 release 再取；海报、头像在播放时都不急。
// 只管经 ToolboxRemoteImage 取的图（Dart 这一侧）；播放器自己取分片不归它管，不能说成全链路统一调度。
class ToolboxImageGate {
  static const holdLimit = Duration(seconds: 10);
  static final _holders = <Object>{};
  static Completer<void>? _opened;

  static bool get held => _holders.isNotEmpty;

  static void hold(Object owner) => _holders.add(owner);

  static void release(Object owner) {
    if (!_holders.remove(owner) || _holders.isNotEmpty) return;
    _opened?.complete();
    _opened = null;
  }

  static Future<void> wait() {
    if (_holders.isEmpty) return Future.value();
    return (_opened ??= Completer<void>()).future.timeout(holdLimit, onTimeout: () {});
  }
}
