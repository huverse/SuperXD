import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:pool/pool.dart';
import 'package:synchronized/synchronized.dart';

import 'package:superxd/domain/campus_http.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_tokens.dart';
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

  // HTTP 回复（包括单张图片缺失）说明可以连通。每家单独计次，只有当前首选失败才切换。
  void _record(String host, {required bool reachable}) {
    final index = _hosts.indexOf(host);
    if (index == -1) return;
    _failures[index] = reachable ? 0 : math.min(2, _failures[index] + 1);
    if (index == _preferred && _failures[index] == 2) {
      _preferred = (_preferred + 1) % _hosts.length;
    }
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
    this.allowTarget,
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
  final bool Function(Uri)? allowTarget;

  static const timeout = Duration(seconds: 15);
  // [人工决策-2026-12-24 17:20:00] 扩大单张和共享磁盘上限，仍在超过任一限额时回收到低水位。
  static const limit = 10 * 1024 * 1024;
  static const concurrency = 6;
  static const _diskMaxFiles = 1200;
  static const _diskMaxBytes = 128 * 1024 * 1024;
  static final _inFlutterTest = Platform.environment.containsKey('FLUTTER_TEST');
  static final _shared = <(String, bool), CampusHttp>{};
  static final _pool = Pool(concurrency);
  static Directory? _resolvedCacheRoot;
  // 发布图片、核算占用和清理共用一把锁。读缓存、联网和解码不排在锁上。
  static final _diskLock = Lock();
  static final _cacheEpochs = <String, Object>{};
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
      _cacheEpochs.clear();
    } else {
      _cacheEpochs.remove(module);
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

  static Future<void> _writeDiskCache(String module, Object epoch, File file, Uint8List bytes) =>
      _diskLock.synchronized(() async {
        if (_cacheEpochs[module] != epoch) return;
        final tmp = File('${file.path}.tmp');
        try {
          await file.parent.create(recursive: true);
          await tmp.writeAsBytes(bytes, flush: false);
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

  static Future<ui.Codec> _decodeScaled(ToolboxRemoteImage key, Uint8List bytes, ImageDecoderCallback decode) async {
    return decode(await ui.ImmutableBuffer.fromUint8List(bytes), getTargetSize: (width, height) {
      final scale = math.max(key.targetWidth / width, key.targetHeight / height);
      return scale >= 1
          ? const ui.TargetImageSize()
          : ui.TargetImageSize(width: math.max(1, (width * scale).ceil()), height: math.max(1, (height * scale).ceil()));
    });
  }

  @override
  Future<ToolboxRemoteImage> obtainKey(ImageConfiguration configuration) {
    _checkAccess();
    return SynchronousFuture(this);
  }

  @override
  ImageStreamCompleter loadImage(ToolboxRemoteImage key, ImageDecoderCallback decode) =>
      MultiFrameImageStreamCompleter(codec: key._loadCover(decode), scale: 1);

  Future<ui.Codec> _loadCover(ImageDecoderCallback decode) async {
    final epoch = _cacheEpochs.putIfAbsent(module, Object.new);
    final candidates = {url, ?fallbackUrl, ...fallbackUrls}..remove('');
    final slots = <String, File>{};
    try {
      if (candidates.isEmpty) throw const FormatException('缺少图片地址');
      // 所有候选先查磁盘，重启后即使原图床仍不可达也能离线复用。
      if (client == null || (_inFlutterTest && _resolvedCacheRoot != null)) {
        for (final candidate in candidates) {
          final cached = await _readCache(candidate, slots, decode);
          if (cached != null) {
            _checkAccess(cached);
            return cached;
          }
        }
      }
      final elapsed = Stopwatch();
      while (true) {
        final before = candidates.length;
        await ToolboxImageGate.wait();
        try {
          // 等到有并发名额才读共享顺序，同一屏排在后面的图可以跳过已连续失败的图床。
          final (source, bytes) = await _pool.withResource(() => _fetchNext(candidates, elapsed));
          _checkAccess();
          final codec = await _decodeScaled(this, bytes, decode);
          _checkAccess(codec);
          if (slots[source] case final file?) unawaited(_writeDiskCache(module, epoch, file, bytes));
          return codec;
        } catch (_) {
          if (candidates.length == before || candidates.isEmpty || canRequest?.call() == false || elapsed.elapsed >= timeout) {
            rethrow;
          }
        }
      }
    } catch (error, stack) {
      // 备选成功时保留原缓存键。常规外部图床错误已由 CampusHttp 记录状态与耗时。
      scheduleMicrotask(() => PaintingBinding.instance.imageCache.evict(this));
      if (_transportError(error) || error is FormatException) {
        if (campusDiagnostics) campusLog('[ToolboxImage] action=load module=$module detail=${error.runtimeType}');
      } else {
        campusLog('[ToolboxImage] action=load module=$module errorType=${error.runtimeType}\n$stack');
      }
      rethrow;
    }
  }

  Future<ui.Codec?> _readCache(String candidate, Map<String, File> slots, ImageDecoderCallback decode) async {
    try {
      final file = await _diskSlot(candidate);
      if (file == null) return null;
      slots[candidate] = file;
      if (!await file.exists()) return null;
      final cached = await file.readAsBytes();
      if (cached.isEmpty) return null;
      try {
        return await _decodeScaled(this, cached, decode);
      } catch (error) {
        campusLog('[ToolboxImage] action=evict_corrupt_cache module=$module errorType=${error.runtimeType}');
        await file.delete();
      }
    } catch (error, stack) {
      campusLog('[ToolboxImage] action=read_cache module=$module errorType=${error.runtimeType}\n$stack');
    }
    return null;
  }

  void _checkAccess([ui.Codec? decoded]) {
    if (canRequest?.call() == false) {
      decoded?.dispose();
      throw const FormatException('图片访问已撤回');
    }
  }

  static bool _transportError(Object error) =>
      error is IOException || error is TimeoutException || error is http.ClientException;

  Future<(String, Uint8List)> _fetchNext(Set<String> remaining, Stopwatch elapsed) async {
    final candidate = routes?._next(remaining) ?? remaining.first;
    remaining.remove(candidate);
    final target = toolboxPublicUrl(candidate, httpsOnly: !allowHttp);
    final injected = client;
    final transport = injected == null
        ? transportFor(module, publicOnly: publicOnly || allowHttp)
        : CampusHttp(module, client: injected());
    final shared = routes != null || shareTransportBudget;
    final watch = shared ? elapsed : Stopwatch();
    final probe = watch.elapsed + const Duration(seconds: 3);
    final deadline = routes != null && remaining.isNotEmpty && probe < timeout ? probe : timeout;
    watch.start();
    try {
      var uri = target;
      for (var hop = 0; hop < 5; hop++) {
        _checkAccess();
        if (allowTarget?.call(uri) == false) throw const FormatException('未授权的图片地址');
        final left = deadline - watch.elapsed;
        if (left <= Duration.zero) throw TimeoutException('图片传输已超时');
        final response = await transport.send('GET', uri, timeout: left, limit: limit, followRedirects: false);
        if (response.isRedirect) {
          final location = response.headers['location'];
          if (location == null) throw const FormatException('缺少图片跳转地址');
          uri = toolboxPublicUrl(uri.resolve(location).toString(), httpsOnly: !allowHttp);
          continue;
        }
        routes?._record(target.host, reachable: true);
        if (response.statusCode != 200) throw FormatException('图片不可用：${response.statusCode}');
        return (candidate, response.bodyBytes);
      }
      throw const FormatException('图片跳转过多');
    } catch (error) {
      if (shared && _transportError(error)) {
        routes?._record(target.host, reachable: false);
        // 同一张图换尺寸也连不上，直接试下一家图床。
        remaining.removeWhere((next) => Uri.tryParse(next)?.host == target.host);
      }
      rethrow;
    } finally {
      watch.stop();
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
      other.allowTarget == allowTarget &&
      other.targetWidth == targetWidth &&
      other.targetHeight == targetHeight;

  @override
  int get hashCode => Object.hash(
    url, fallbackUrl, Object.hashAll(fallbackUrls), routes, shareTransportBudget, module, targetWidth, targetHeight,
    publicOnly, allowHttp, canRequest, allowTarget,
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
