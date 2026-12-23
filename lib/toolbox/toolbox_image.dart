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

// 百宝箱里的小网络图（学习通头像、课程封面）：经共用请求内核 CampusHttp 取字节（整次 timeout、响应上限 limit、开发者模式下的请求记录），
// 逐跳只认公网 https、最多跳 5 次；按显示大小解码：铺满边长 side 个物理像素的方块（cover）时短边不小于 side，原图更小就按原图，不多占内存。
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
    int? side,
    int? targetWidth,
    int? targetHeight,
    this.client,
    this.publicOnly = false,
    this.canRequest,
  }) : assert(side != null || (targetWidth != null && targetHeight != null)),
       targetWidth = targetWidth ?? side ?? 0,
       targetHeight = targetHeight ?? side ?? 0,
       side = side ?? (targetHeight != null && targetWidth != null && targetHeight > targetWidth ? targetHeight : (targetWidth ?? 0));

  final String url;
  // 请求记录里的模块名。
  final String module;
  final int side;
  final int targetWidth;
  final int targetHeight;
  // 测试注入（每次取图一份、取完关掉）；为空用这个模块共用的那份（transportFor）。
  final http.Client Function()? client;
  final bool publicOnly;
  // 图片键会进入 Flutter 缓存。回调须避免强持有页面，排队结束和跳转时重查授权。
  final bool Function()? canRequest;

  static const timeout = Duration(seconds: 15);
  static const limit = 2 * 1024 * 1024;
  static const concurrency = 6;
  static const _diskMaxFiles = 240;
  static const _diskMaxBytes = 24 * 1024 * 1024;
  static final _inFlutterTest = Platform.environment.containsKey('FLUTTER_TEST');
  static final _shared = <(String, bool), CampusHttp>{};
  static final _pool = Pool(concurrency);
  static Directory? _resolvedCacheRoot;
  static bool _prunedOnce = false;

  // 一个模块共用的那份（随进程存在，不关）。
  @visibleForTesting
  static CampusHttp transportFor(String module, {bool publicOnly = false}) =>
      _shared.putIfAbsent((module, publicOnly), () => publicOnly ? CampusHttp.publicOnly(module) : CampusHttp(module));

  // 清掉本机临时目录里的图片缓存（工具「清除数据」时按模块清）。
  static Future<void> clearDiskCache([String? module]) async {
    if (_inFlutterTest) return;
    try {
      final root = _resolvedCacheRoot ?? await _resolveCacheRoot();
      if (root == null) return;
      final target = module == null ? root : Directory(path.join(root.path, module));
      if (await target.exists()) await target.delete(recursive: true);
    } catch (error, stack) {
      campusLog('[ToolboxImage] action=clear_cache module=${module ?? 'all'} errorType=${error.runtimeType}\n$stack');
    }
  }

  static Future<Directory?> _resolveCacheRoot() async {
    if (_inFlutterTest) return null;
    if (_resolvedCacheRoot case final cached?) return cached;
    try {
      final temp = await getTemporaryDirectory();
      final root = Directory(path.join(temp.path, 'toolbox_images'));
      if (!await root.exists()) await root.create(recursive: true);
      return _resolvedCacheRoot = root;
    } catch (error, stack) {
      campusLog('[ToolboxImage] action=resolve_cache errorType=${error.runtimeType}\n$stack');
      return null;
    }
  }

  static Future<File?> _diskSlot(String module, String url) async {
    if (_inFlutterTest) return null;
    final root = _resolvedCacheRoot ?? await _resolveCacheRoot();
    if (root == null) return null;
    final dir = Directory(path.join(root.path, module));
    if (!await dir.exists()) await dir.create(recursive: true);
    final digest = sha256.convert(utf8.encode(url)).toString().substring(0, 32);
    return File(path.join(dir.path, '$digest.img'));
  }

  static Future<void> _pruneIfNeeded(Directory root) async {
    if (_prunedOnce) return;
    try {
      final dated = <(File, DateTime, int)>[];
      var totalBytes = 0;
      await for (final entity in root.list(recursive: true, followLinks: false)) {
        if (entity is! File) continue;
        if (entity.path.endsWith('.tmp')) {
          try {
            await entity.delete();
          } catch (_) {}
          continue;
        }
        try {
          final stat = await entity.stat();
          dated.add((entity, stat.modified, stat.size));
          totalBytes += stat.size;
        } catch (_) {}
      }
      _prunedOnce = true;
      if (dated.length <= _diskMaxFiles && totalBytes <= _diskMaxBytes) return;
      dated.sort((a, b) => a.$2.compareTo(b.$2));
      final keepFiles = _diskMaxFiles * 3 ~/ 4;
      final keepBytes = _diskMaxBytes * 3 ~/ 4;
      var remainingFiles = dated.length;
      var remainingBytes = totalBytes;
      for (final (file, _, size) in dated) {
        if (remainingFiles <= keepFiles && remainingBytes <= keepBytes) break;
        try {
          await file.delete();
          remainingFiles--;
          remainingBytes -= size;
        } catch (_) {}
      }
    } catch (error, stack) {
      campusLog('[ToolboxImage] action=prune errorType=${error.runtimeType}\n$stack');
    }
  }

  static Future<void> _writeDiskCache(File diskFile, Uint8List bytes) async {
    final tmp = File('${diskFile.path}.${DateTime.now().microsecondsSinceEpoch}.tmp');
    try {
      await tmp.writeAsBytes(bytes, flush: false);
      await tmp.rename(diskFile.path);
      final root = _resolvedCacheRoot;
      if (root != null) await _pruneIfNeeded(root);
    } catch (error, stack) {
      campusLog('[ToolboxImage] action=write_cache errorType=${error.runtimeType}\n$stack');
      try {
        if (await tmp.exists()) await tmp.delete();
      } catch (_) {}
    }
  }

  static Future<ui.Codec> _decodeScaled(ToolboxRemoteImage key, Uint8List bytes, ImageDecoderCallback decode) async {
    return decode(await ui.ImmutableBuffer.fromUint8List(bytes), getTargetSize: (width, height) {
      final scale = math.max(key.targetWidth / width, key.targetHeight / height);
      return scale >= 1
          ? const ui.TargetImageSize()
          : ui.TargetImageSize(width: math.max(1, (width * scale).ceil()), height: math.max(1, (height * scale).ceil()));
    });
  }

  @override
  Future<ToolboxRemoteImage> obtainKey(ImageConfiguration configuration) => SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(ToolboxRemoteImage key, ImageDecoderCallback decode) => MultiFrameImageStreamCompleter(codec: _load(key, decode), scale: 1);

  static Future<ui.Codec> _load(ToolboxRemoteImage key, ImageDecoderCallback decode) async {
    final injected = key.client;
    final transport = injected == null
        ? transportFor(key.module, publicOnly: key.publicOnly)
        : CampusHttp(key.module, client: injected());
    try {
      Uint8List? cachedBytes;
      File? diskFile;
      if (injected == null) {
        try {
          diskFile = await _diskSlot(key.module, key.url);
          if (diskFile != null && await diskFile.exists()) {
            final cached = await diskFile.readAsBytes();
            if (cached.isNotEmpty) cachedBytes = cached;
          }
        } catch (error, stack) {
          campusLog('[ToolboxImage] action=read_cache module=${key.module} errorType=${error.runtimeType}\n$stack');
        }
      }
      if (cachedBytes != null) {
        try {
          return await _decodeScaled(key, cachedBytes, decode);
        } catch (error) {
          campusLog('[ToolboxImage] action=evict_corrupt_cache module=${key.module} errorType=${error.runtimeType}');
          try {
            if (diskFile != null && await diskFile.exists()) await diskFile.delete();
          } catch (_) {}
        }
      }
      // 播放优先（见 ToolboxImageGate）：视频在打开或卡住缓冲时先等一等，再排进同时取的上限里。
      await ToolboxImageGate.wait();
      final fetched = await _pool.withResource(() => _fetch(transport, key));
      key._checkAccess();
      if (injected == null && diskFile != null) {
        unawaited(_writeDiskCache(diskFile, fetched));
      }
      return await _decodeScaled(key, fetched, decode);
    } catch (error, stack) {
      // 常规外部图床断连、超时、非 200 等已由 CampusHttp 记录状态与耗时，此处不再二次格式化堆栈写进错误日志。
      final expectedNetwork = error is IOException ||
          error is TimeoutException ||
          error is http.ClientException ||
          error is FormatException;
      if (expectedNetwork) {
        if (campusDiagnostics) {
          campusLog('[ToolboxImage] action=load module=${key.module} detail=${error.runtimeType}');
        }
      } else {
        campusLog('[ToolboxImage] action=load module=${key.module} errorType=${error.runtimeType}\n$stack');
      }
      scheduleMicrotask(() => PaintingBinding.instance.imageCache.evict(key));
      rethrow;
    } finally {
      if (injected != null) transport.close();
    }
  }

  void _checkAccess() {
    if (canRequest?.call() == false) throw const FormatException('图片访问已撤回');
  }

  static Future<Uint8List> _fetch(CampusHttp client, ToolboxRemoteImage key) async {
    final watch = Stopwatch()..start();
    var uri = toolboxPublicUrl(key.url, httpsOnly: true);
    for (var hop = 0; hop < 5; hop++) {
      key._checkAccess();
      final response = await client.send('GET', uri, timeout: timeout - watch.elapsed, limit: limit, followRedirects: false);
      if (response.isRedirect) {
        final location = response.headers['location'];
        if (location == null) throw const FormatException('缺少图片跳转地址');
        uri = toolboxPublicUrl(uri.resolve(location).toString(), httpsOnly: true);
        continue;
      }
      if (response.statusCode != 200) throw FormatException('图片不可用：${response.statusCode}');
      return response.bodyBytes;
    }
    throw const FormatException('图片跳转过多');
  }

  @override
  bool operator ==(Object other) =>
      other is ToolboxRemoteImage &&
      other.url == url &&
      other.module == module &&
      other.publicOnly == publicOnly &&
      other.canRequest == canRequest &&
      other.targetWidth == targetWidth &&
      other.targetHeight == targetHeight;

  @override
  int get hashCode => Object.hash(url, module, targetWidth, targetHeight, publicOnly, canRequest);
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
