import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:mime/mime.dart';
import 'package:pool/pool.dart';

import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/toolbox/toolbox_image.dart';
import 'package:superxd/toolbox/toolbox_url.dart';
import 'package:superxd/domain/campus_http.dart';
import 'package:superxd/domain/campus_log.dart';

class MediaImage extends StatefulWidget {
  const MediaImage({
    super.key,
    required this.url,
    this.width = 800,
    this.onTap,
    this.createClient,
  });
  final Uri url;
  final int width;
  final VoidCallback? onTap;
  final http.Client Function()? createClient;
  @override
  State<MediaImage> createState() => _MediaImageState();
}

class _MediaImageState extends State<MediaImage> {
  static final _sharedHttp = CampusHttp('short_video_image');
  static final _fetchPool = Pool(4);
  static const _cacheMaxEntries = 40;
  static const _cacheMaxBytes = 24 * 1024 * 1024;
  static final _recentBytes = <Uri, Uint8List>{};
  static int _recentTotalBytes = 0;

  static Uint8List? _takeCached(Uri url) {
    final cached = _recentBytes.remove(url);
    if (cached != null) _recentBytes[url] = cached;
    return cached;
  }

  static void _storeCached(Uri url, Uint8List bytes) {
    if (bytes.length > _cacheMaxBytes ~/ 2) return;
    final previous = _recentBytes.remove(url);
    if (previous != null) _recentTotalBytes -= previous.length;
    while (_recentBytes.isNotEmpty && (_recentBytes.length >= _cacheMaxEntries || _recentTotalBytes + bytes.length > _cacheMaxBytes)) {
      final oldestKey = _recentBytes.keys.first;
      final removed = _recentBytes.remove(oldestKey)!;
      _recentTotalBytes -= removed.length;
    }
    _recentBytes[url] = bytes;
    _recentTotalBytes += bytes.length;
  }

  CampusHttp? _ownedHttp;
  Completer<void>? _abort;
  bool _failed = false;
  bool _decoded = false;
  ImageProvider? _image;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(MediaImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.url != oldWidget.url || widget.width != oldWidget.width) _load();
  }

  void _release() {
    final abort = _abort;
    if (abort != null && !abort.isCompleted) abort.complete();
    _ownedHttp?.close();
    _ownedHttp = null;
    // 未完成解码就被卸载（如快速滑出屏幕或切图）时，ResizeImage 会在全局 ImageCache 留下异常条目；仅已解码完成的纹理保留在缓存复用。
    if (!_decoded) _image?.evict();
    _decoded = false;
    _image = null;
  }

  Future<void> _load() async {
    final generation = ++_generation;
    _release();
    final injected = widget.createClient;
    if (injected == null) {
      final cached = _takeCached(widget.url);
      if (cached != null) {
        setState(() {
          _failed = false;
          _image = ResizeImage(
            MemoryImage(cached),
            width: widget.width,
            allowUpscaling: false,
          );
        });
        return;
      }
    }
    final owned = injected == null ? null : CampusHttp('short_video_image', client: injected());
    final client = owned ?? _sharedHttp;
    final abort = Completer<void>();
    _ownedHttp = owned;
    _abort = abort;
    setState(() => _failed = false);
    try {
      final Uint8List? bytes;
      if (injected == null) {
        bytes = await _fetchPool.withResource(() async {
          if (abort.isCompleted) return null;
          final cached = _takeCached(widget.url);
          if (cached != null) return cached;
          final fetched = await _fetch(client, abort.future);
          _storeCached(widget.url, fetched);
          return fetched;
        });
      } else {
        bytes = await _fetch(client, abort.future);
      }
      if (bytes == null) return;
      final loaded = bytes;
      if (mounted && generation == _generation) {
        setState(
          () => _image = ResizeImage(
            MemoryImage(loaded),
            width: widget.width,
            allowUpscaling: false,
          ),
        );
      }
    } catch (error, stack) {
      campusLog(
        '[MediaImage] action=load errorType=${error.runtimeType}\n$stack',
      );
      if (mounted && generation == _generation) setState(() => _failed = true);
    } finally {
      if (!abort.isCompleted) abort.complete();
      owned?.close();
      if (identical(_ownedHttp, owned)) _ownedHttp = null;
    }
  }

  // 逐跳只认公网 https，最多跳 5 次；总共 15 秒、图片上限 12MB。每一跳经共用内核 CampusHttp 发：
  // 到点或换图、离开时中断连接，开发者模式下每跳记一条状态、耗时与字节数（路径不带域名与查询串）。
  Future<Uint8List> _fetch(CampusHttp client, Future<void> abort) async {
    final watch = Stopwatch()..start();
    var uri = toolboxPublicUrl(widget.url.toString(), httpsOnly: true);
    try {
      for (var redirect = 0; redirect < 5; redirect++) {
        final response = await client.send(
          'GET',
          uri,
          timeout: _budget - watch.elapsed,
          limit: _limit,
          followRedirects: false,
          cancel: abort,
        );
        if (response.isRedirect) {
          final location = response.headers['location'];
          if (location == null) throw const FormatException('缺少图片跳转地址');
          uri = toolboxPublicUrl(
            uri.resolve(location).toString(),
            httpsOnly: true,
          );
          continue;
        }
        if (response.statusCode != 200) {
          throw const FormatException('图片不可用');
        }
        final data = response.bodyBytes;
        final type = lookupMimeType(
          'image',
          headerBytes: data.take(64).toList(),
        );
        if (type == null || !type.startsWith('image/')) {
          throw const FormatException('响应不是图片');
        }
        return data;
      }
    } on CampusHttpTooLarge catch (_, stack) {
      Error.throwWithStackTrace(const FormatException('图片超过预览限制'), stack);
    }
    throw const FormatException('图片跳转过多');
  }

  static const _budget = Duration(seconds: 15);
  static const _limit = 12 * 1024 * 1024;

  @override
  void dispose() {
    _generation++;
    _release();
    super.dispose();
  }

  Widget _preview(Widget child, {bool failed = false}) {
    final onTap = widget.onTap;
    if (onTap == null) return child;
    // 失败态的重试按钮必须在点按层之上。
    if (failed) return InkWell(onTap: onTap, borderRadius: ToolboxImageButton.borderRadius, child: child);
    return ToolboxImageButton(onTap: onTap, child: child);
  }

  Widget _failure() => _preview(Center(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Text('图片不可用'),
        TextButton.icon(onPressed: _load, icon: const CampusIcon(CampusIcons.sync), label: const Text('重试图片')),
      ],
    ),
  ), failed: true);

  @override
  Widget build(BuildContext context) => _failed
      ? _failure()
      : _image == null
      ? _preview(const Center(child: CampusLoading(label: '加载图片')))
      : Image(
          image: _image!,
          fit: BoxFit.contain,
          gaplessPlayback: true,
          frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
            if (frame != null || wasSynchronouslyLoaded) _decoded = true;
            return _preview(child);
          },
          errorBuilder: (_, error, stack) {
            campusLog(
              '[MediaImage] action=decode errorType=${error.runtimeType}\n$stack',
            );
            return _failure();
          },
        );
}
