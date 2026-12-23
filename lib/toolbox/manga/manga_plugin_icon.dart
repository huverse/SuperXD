import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/toolbox/manga/manga_brand_icons.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';

/// 图标主体的展示几何，长度均以图标边长为 1。默认值即原样展示。
@immutable
class MangaIconMetrics {
  const MangaIconMetrics({
    this.scale = 1,
    this.shift = Offset.zero,
    this.content = const Size.square(1),
    this.hairline = false,
  });

  final double scale;
  // 放大后把主体移回中心，抵消单侧投影造成的偏移。
  final Offset shift;
  final Size content;
  final bool hairline;
}

/// 量出图标不透明主体的边界，忽略自带的投影和留白。只缓存数值，像素用完即释放。
class MangaIconProbe {
  static const maxEntries = 128;
  static const maxJobs = 4;
  static const maxScale = 1.22;
  static const _side = 48;
  static const _opaque = 128;
  static const _solid = .88;

  static var instance = MangaIconProbe();

  @visibleForTesting
  static void reset() => instance = MangaIconProbe();

  // 文件名含内容摘要，同一路径的度量不会过期。
  final _cache = <String, MangaIconMetrics>{};
  final _pending = <String, Future<MangaIconMetrics>>{};
  final _waiting = Queue<Completer<void>>();
  int _running = 0;

  @visibleForTesting
  int get cached => _cache.length;

  @visibleForTesting
  int get queued => _waiting.length;

  MangaIconMetrics? peek(String path) {
    final metrics = _cache.remove(path);
    if (metrics != null) _cache[path] = metrics;
    return metrics;
  }

  Future<MangaIconMetrics> read(String path) {
    if (peek(path) case final metrics?) return Future.value(metrics);
    return _pending[path] ??= _enqueue(path).whenComplete(() {
      _pending.remove(path);
    });
  }

  Future<MangaIconMetrics> _enqueue(String path) async {
    if (_running < maxJobs) {
      _running++;
    } else {
      // 名额由上一项直接交接，不经过递减，避免新请求插队后超出上限。
      final turn = Completer<void>();
      _waiting.add(turn);
      await turn.future;
    }
    try {
      final metrics = await measure(path);
      _cache[path] = metrics;
      if (_cache.length > maxEntries) _cache.remove(_cache.keys.first);
      return metrics;
    } catch (error, stack) {
      campusLog('[Manga] action=measureIcon errorType=${error.runtimeType}\n$stack');
      return const MangaIconMetrics();
    } finally {
      if (_waiting.isEmpty) {
        _running--;
      } else {
        _waiting.removeFirst().complete();
      }
    }
  }

  @visibleForTesting
  static Future<MangaIconMetrics> measure(String path) async {
    final buffer = await ui.ImmutableBuffer.fromFilePath(path);
    ui.ImageDescriptor? descriptor;
    ui.Codec? codec;
    ui.Image? image;
    try {
      descriptor = await ui.ImageDescriptor.encoded(buffer);
      // 只缩小，小图按原尺寸解码。
      final ratio = math.min(1.0, _side / math.max(descriptor.width, descriptor.height));
      codec = await descriptor.instantiateCodec(
        targetWidth: math.max(1, (descriptor.width * ratio).round()),
        targetHeight: math.max(1, (descriptor.height * ratio).round()),
      );
      image = (await codec.getNextFrame()).image;
      final pixels = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
      final width = image.width, height = image.height;
      var left = width, top = height, right = -1, bottom = -1, opaque = 0;
      for (var y = 0; y < height; y++) {
        for (var x = 0; x < width; x++) {
          if (pixels.getUint8((y * width + x) * 4 + 3) < _opaque) continue;
          opaque++;
          left = math.min(left, x);
          right = math.max(right, x);
          top = math.min(top, y);
          bottom = y;
        }
      }
      if (opaque == 0) return const MangaIconMetrics();
      final boxWidth = right - left + 1, boxHeight = bottom - top + 1;
      // 非方形图按 contain 居中显示，坐标统一换算到以最长边为准的方框。
      final side = math.max(width, height);
      final scale = (side / math.max(boxWidth, boxHeight)).clamp(1.0, maxScale);
      return MangaIconMetrics(
        scale: scale,
        shift: Offset((width - left - right - 1).toDouble(), (height - top - bottom - 1).toDouble()) *
            (scale / (side * 2)),
        content: Size(boxWidth.toDouble(), boxHeight.toDouble()) * (scale / side),
        hairline: opaque / (boxWidth * boxHeight) >= _solid,
      );
    } finally {
      image?.dispose();
      codec?.dispose();
      descriptor?.dispose();
      buffer.dispose();
    }
  }
}

/// 只展示工作区核验过的文件。目录行离屏或切换扩展时取消旧请求。
class MangaPluginIcon extends StatefulWidget {
  const MangaPluginIcon({super.key, this.iconPath, this.size = 40})
      : workspace = null, repoId = null, plugin = null, active = false;

  const MangaPluginIcon.catalog({
    super.key,
    required MangaWorkspacePort this.workspace,
    required String this.repoId,
    required MangaCatalogPlugin this.plugin,
    this.active = true,
    this.size = 40,
  }) : iconPath = null;

  final String? iconPath;
  final double size;
  final MangaWorkspacePort? workspace;
  final String? repoId;
  final MangaCatalogPlugin? plugin;
  final bool active;

  @override
  State<MangaPluginIcon> createState() => _MangaPluginIconState();
}

class _MangaPluginIconState extends State<MangaPluginIcon> {
  Completer<void>? _cancel;
  String? _resolved;
  String? _measured;
  var _metrics = const MangaIconMetrics();
  bool _displayFailed = false;
  String? get _path => widget.iconPath ?? _resolved;

  @override
  void initState() {
    super.initState();
    _syncMetrics();
    if (widget.active) unawaited(_load());
  }

  // 度量过的图标首帧就用最终大小，换路径后不沿用旧图的倍率。
  void _syncMetrics() {
    final path = _path;
    if (path == _measured) return;
    _measured = path;
    _displayFailed = false;
    final cached = path == null ? null : MangaIconProbe.instance.peek(path);
    _metrics = cached ?? const MangaIconMetrics();
    if (path != null && cached == null) unawaited(_measure(path));
  }

  Future<void> _measure(String path) async {
    final metrics = await MangaIconProbe.instance.read(path);
    if (mounted && _measured == path) setState(() => _metrics = metrics);
  }

  @override
  void didUpdateWidget(MangaPluginIcon oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 目录刷新后，未完成的请求须用新条目授权。相同摘要已显示的图标无需闪回占位。
    final changed = widget.workspace != oldWidget.workspace || widget.repoId != oldWidget.repoId ||
        widget.plugin?.sha256 != oldWidget.plugin?.sha256 || widget.plugin?.iconUrl != oldWidget.plugin?.iconUrl ||
        widget.plugin?.iconSha256 != oldWidget.plugin?.iconSha256;
    if (changed) _resolved = null;
    _syncMetrics();
    if (changed || widget.active != oldWidget.active || _resolved == null && widget.plugin != oldWidget.plugin) {
      unawaited(_load());
    }
  }

  Future<void> _load() async {
    _cancel?.complete();
    _cancel = null;
    final plugin = widget.plugin;
    if (!widget.active || plugin == null || plugin.iconUrl == null) return;
    final cancel = _cancel = Completer<void>();
    String? path;
    try {
      path = await widget.workspace!.resolvePluginIcon(widget.repoId!, plugin, cancel: cancel.future);
    } catch (error, stack) {
      if (!cancel.isCompleted) campusLog('[Manga] action=resolvePluginIcon errorType=${error.runtimeType}\n$stack');
    }
    if (!mounted || cancel.isCompleted) return;
    _cancel = null;
    if (_resolved == path && !_displayFailed) return;
    setState(() {
      _resolved = path;
      _displayFailed = false;
      _syncMetrics();
    });
  }

  // 文件可能在量完后被淘汰。MangaCover 在放大框内构建回退项，下一帧由外层原位显示占位图。
  Widget _onDisplayError(BuildContext fallbackContext) {
    final path = _path;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && fallbackContext.mounted && _path == path) setState(() => _displayFailed = true);
    });
    return const SizedBox.shrink();
  }

  @override
  void dispose() {
    _cancel?.complete();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    final size = widget.size;
    final radius = math.min(10.0, size * .28);
    final path = _path;
    final legacy = widget.iconPath == null && widget.plugin?.iconUrl == null;
    final placeholder = ColoredBox(
      color: palette.surfaceSelected,
      child: Center(
        child: CampusIcon(
          legacy ? CampusIcons.puzzle : CampusIcons.image,
          size: size * .6,
          color: palette.onSurfaceVariant,
        ),
      ),
    );
    final metrics = _metrics;
    return SizedBox.square(
      dimension: size,
      child: ClipRSuperellipse(
        borderRadius: BorderRadius.circular(radius),
        child: ExcludeSemantics(
          child: path == null || _displayFailed
              ? placeholder
              : Stack(
                  children: [
                    // 按放大后的尺寸排版，解码分辨率随之提高，不拉伸已缩小的位图。
                    Positioned.fromRect(
                      rect: Rect.fromCenter(
                        center: Offset(size / 2, size / 2) + metrics.shift * size,
                        width: size * metrics.scale,
                        height: size * metrics.scale,
                      ),
                      child: MangaCover(path: path, fit: BoxFit.contain, fallback: Builder(builder: _onDisplayError)),
                    ),
                    // 线贴着主体。主体没有占满方框时，不会在外面再套一层空框。
                    if (metrics.hairline)
                      Positioned.fromRect(
                        rect: Rect.fromCenter(
                          center: Offset(size / 2, size / 2),
                          width: size * metrics.content.width,
                          height: size * metrics.content.height,
                        ),
                        child: DecoratedBox(
                          decoration: ShapeDecoration(
                            shape: RoundedSuperellipseBorder(
                              borderRadius: BorderRadius.circular(radius),
                              side: BorderSide(color: palette.onSurface.withValues(alpha: .09), width: .75),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
        ),
      ),
    );
  }
}

Widget mangaSourceIcon(MangaSourceDescriptor source, {double size = 32}) => switch (source.kind) {
  MangaRuntimeKind.local => CampusIcon(CampusIcons.manga, size: size),
  MangaRuntimeKind.javascript => MangaPluginIcon(iconPath: source.iconPath, size: size),
  MangaRuntimeKind.https => source.remoteKind == null
      ? CampusIcon(CampusIcons.web, size: size)
      : MangaServerBrandIcon(source.remoteKind!, size: size),
};
