import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/wallpaper_tone.dart';

/// 放在头部内容下方铺满。传入和封面相同的提供者，共用请求和解码缓存。
/// 标题用 onSurface，次要文字用 onSurfaceVariant，操作用 primary。
class CampusHeroBackdrop extends StatelessWidget {
  const CampusHeroBackdrop({super.key, required this.image});

  final ImageProvider<Object>? image;

  @override
  Widget build(BuildContext context) {
    final cover = image;
    final current = CampusPalette.of(context);
    if (cover == null || MediaQuery.highContrastOf(context)) {
      return ColoredBox(color: current.backgroundTop);
    }
    // 深浅色切换时只按最终主题生成一次。头部随文字换行或滚动伸缩可复用同一张小图。
    final palette = CampusPalette.byId(current.id, brightness: current.brightness);
    final configuration = createLocalImageConfiguration(context);
    return ColoredBox(
      color: current.backgroundTop,
      child: _BackdropImage(
        key: ValueKey((cover, configuration, palette.id, palette.brightness)),
        cover: cover,
        configuration: configuration,
        palette: palette,
      ),
    );
  }
}

class _BackdropImage extends StatefulWidget {
  const _BackdropImage({required super.key, required this.cover, required this.configuration, required this.palette});
  final ImageProvider<Object> cover;
  final ImageConfiguration configuration;
  final CampusPalette palette;

  @override
  State<_BackdropImage> createState() => _BackdropImageState();
}

class _BackdropImageState extends State<_BackdropImage> with SingleTickerProviderStateMixin {
  late final _fade = AnimationController(vsync: this, duration: const Duration(milliseconds: 200));
  late final _listener = ImageStreamListener(_firstFrame, onError: _failed, reportErrors: false);
  ImageStream? _stream;
  ui.Image? _image;

  @override
  void initState() {
    super.initState();
    _stream = widget.cover.resolve(widget.configuration);
    _stream!.addListener(_listener);
  }

  void _stop() {
    _stream?.removeListener(_listener);
    _stream = null;
  }

  void _failed(Object error, StackTrace? stack) {
    _stop();
    campusLog('[CampusHero] action=cover errorType=${error.runtimeType}\n${stack ?? StackTrace.current}');
  }

  void _firstFrame(ImageInfo info, bool synchronousCall) {
    // 动图也只处理第一帧。移除监听后仍需归还本次收到的图像句柄。
    _stop();
    unawaited(_render(info));
  }

  Future<void> _render(ImageInfo info) async {
    try {
      final pixels = await _thumbnail(info.image);
      if (!mounted) return;
      applyCampusHeroVeil(pixels, widget.palette);
      final image = await _upload(pixels);
      if (!mounted) {
        image.dispose();
        return;
      }
      setState(() => _image = image);
      if (MediaQuery.disableAnimationsOf(context)) {
        _fade.value = 1;
      } else {
        _fade.forward();
      }
    } catch (error, stack) {
      campusLog('[CampusHero] action=backdrop errorType=${error.runtimeType}\n$stack');
    } finally {
      info.dispose();
    }
  }

  @override
  void dispose() {
    _stop();
    _image?.dispose();
    _fade.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RawImage(
    image: _image,
    opacity: _fade,
    fit: BoxFit.fill,
    filterQuality: FilterQuality.low,
  );
}

const _width = 48, _height = 72;

// Skia 不支持同步还原像素。显式等待各步骤，失败时也能归还缓冲区并保留纯色底。
Future<ui.Image> _upload(Uint8List pixels) async {
  final buffer = await ui.ImmutableBuffer.fromUint8List(pixels);
  ui.ImageDescriptor? descriptor;
  ui.Codec? codec;
  try {
    descriptor = ui.ImageDescriptor.raw(buffer, width: _width, height: _height, pixelFormat: ui.PixelFormat.rgba8888);
    codec = await descriptor.instantiateCodec();
    return (await codec.getNextFrame()).image;
  } finally {
    codec?.dispose();
    descriptor?.dispose();
    buffer.dispose();
  }
}

// 先缩图再读回，只向 Dart 传递固定大小的 RGBA 缓冲区。
Future<Uint8List> _thumbnail(ui.Image image) async {
  final recorder = ui.PictureRecorder();
  Canvas(recorder).drawImageRect(
    image,
    Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
    Rect.fromLTWH(0, 0, _width.toDouble(), _height.toDouble()),
    Paint()..filterQuality = FilterQuality.medium,
  );
  final picture = recorder.endRecording();
  ui.Image? thumbnail;
  try {
    thumbnail = await picture.toImage(_width, _height);
    final data = await thumbnail.toByteData(format: ui.ImageByteFormat.rawRgba);
    return Uint8List.sublistView(data!);
  } finally {
    thumbnail?.dispose();
    picture.dispose();
  }
}

/// 预乘 RGBA 小图原地模糊、淡化并渐变到主题底色，避免透出未经对比度校验的背景。
@visibleForTesting
void applyCampusHeroVeil(Uint8List pixels, CampusPalette palette) {
  assert(pixels.length == _width * _height * 4);
  final base = wallpaperVeilColor(palette);
  final channels = [(base.r * 255).round(), (base.g * 255).round(), (base.b * 255).round()];
  for (var i = 0; i < pixels.length; i += 4) {
    final gray = .2126 * pixels[i] + .7152 * pixels[i + 1] + .0722 * pixels[i + 2];
    final uncovered = 1 - pixels[i + 3] / 255;
    for (var c = 0; c < 3; c++) {
      pixels[i + c] = (.7 * pixels[i + c] + .3 * gray + uncovered * channels[c]).round();
    }
    pixels[i + 3] = 255;
  }

  final scratch = Uint8List(pixels.length);
  for (var pass = 0; pass < 3; pass++) {
    _blur(pixels, scratch, _width, _height);
    _blur(scratch, pixels, _height, _width);
  }

  // 连同渐变终点求各通道最不利值，覆盖任意两像素间的线性采样。
  final extreme = Uint8List.fromList(channels);
  for (var i = 0; i < pixels.length; i += 4) {
    for (var c = 0; c < 3; c++) {
      final value = pixels[i + c];
      if (palette.isDark ? value > extreme[c] : value < extreme[c]) extreme[c] = value;
    }
  }
  final tone = WallpaperTone(width: 1, height: 1, columns: 1, rows: 1, darkest: extreme, brightest: extreme);
  final floor = wallpaperVeilAlphas(tone, palette).single;
  for (var y = 0; y < _height; y++) {
    final t = y / (_height - 1);
    final veil = wallpaperVeilAlpha(floor, t * t * (3 - 2 * t));
    for (var x = 0; x < _width; x++) {
      final i = (y * _width + x) * 4;
      for (var c = 0; c < 3; c++) {
        final value = channels[c] * veil + pixels[i + c] * (1 - veil);
        // 上传 8 位纹理时向可读性更高的方向取整。
        pixels[i + c] = palette.isDark ? value.floor() : value.ceil();
      }
    }
  }
}

// 沿行滑动求和，写出时顺带转置，两遍即一次二维盒式模糊。
void _blur(Uint8List input, Uint8List output, int columns, int rows) {
  const radius = 4, length = radius * 2 + 1;
  for (var y = 0; y < rows; y++) {
    for (var c = 0; c < 3; c++) {
      final row = y * columns * 4 + c;
      var sum = input[row] * (radius + 1);
      for (var x = 1; x <= radius; x++) {
        sum += input[row + x * 4];
      }
      for (var x = 0; x < columns; x++) {
        output[(x * rows + y) * 4 + c] = (sum + radius) ~/ length;
        sum += input[row + math.min(columns - 1, x + radius + 1) * 4] - input[row + math.max(0, x - radius) * 4];
      }
    }
  }
}
