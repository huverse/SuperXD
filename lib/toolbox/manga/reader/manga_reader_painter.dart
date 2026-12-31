import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_controller.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_layout.dart';

/// 画笔只借用这一帧的纹理，不保留 ui.Image 引用。瓦片由控制器固定至新一帧提交。
class MangaReaderPainter extends CustomPainter {
  MangaReaderPainter({
    required this.controller,
    required this.pages,
    this.baseImage,
    this.baseSpec,
    this.fallbackTiles,
    ValueListenable<Offset>? drag,
  }) : preferences = controller.preferences,
       _drag = drag,
       super(repaint: drag);
  final MangaReaderController controller;
  final List<ReaderPagePlacement> pages;
  final MangaReaderPreferences preferences;
  final ValueListenable<Offset>? _drag;
  Offset get dragOffset => _drag?.value ?? Offset.zero;
  final ui.Image? Function(int page)? baseImage;
  final MangaReaderTileSpec? Function(int page)? baseSpec;
  final List<({MangaReaderTileSpec spec, ui.Image image})> Function(int page, MangaReaderTileSpec tile)? fallbackTiles;

  ui.ColorFilter? get _colorFilter {
    final gray = preferences.grayscale;
    final invert = preferences.invertColors;
    if (!gray && !invert) return null;
    final k = invert ? -1.0 : 1.0;
    final offset = invert ? 255.0 : 0.0;
    return ui.ColorFilter.matrix([
      for (var row = 0; row < 3; row++) ...[
        if (gray) ...[
          .2126 * k,
          .7152 * k,
          .0722 * k,
        ] else
          for (var column = 0; column < 3; column++) row == column ? k : 0,
        0,
        offset,
      ],
      0,
      0,
      0,
      1,
      0,
    ]);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final fallback = fallbackTiles;
    final paint = Paint()
      ..filterQuality = FilterQuality.low
      ..isAntiAlias = false
      ..colorFilter = _colorFilter;
    canvas.save();
    canvas.clipRect(Offset.zero & size, doAntiAlias: false);
    final offset = dragOffset;
    for (final page in pages) {
      canvas.save();
      // 分屏边界固定在屏上，只有原页随手指移动。裁边、锚点和瓦片计划仍用未移动的坐标。
      if (offset != Offset.zero) {
        if (page.pane case final pane?) canvas.clipRect(pane, doAntiAlias: false);
        canvas.translate(offset.dx, offset.dy);
      }
      canvas.clipRect(page.bounds, doAntiAlias: false);
      canvas.transform(page.transform.storage);
      final base = baseImage?.call(page.index);
      final spec = base == null ? null : baseSpec?.call(page.index);
      if (base != null && spec != null) {
        _drawPage(canvas, paint, page, base, spec);
      } else {
        for (final tile in page.tiles) {
          final image = controller.image(page.index, tile);
          if (image != null) {
            _drawTile(canvas, paint, image, tile);
          } else if (fallback != null) {
            // 网格按二的幂嵌套。放大时一个粗块已覆盖缺口，缩小时用同档细块共同补齐。
            final clip = _core(tile);
            for (final cached in fallback(page.index, tile).reversed) {
              if (!_core(cached.spec).overlaps(clip)) continue;
              _drawTile(canvas, paint, cached.image, cached.spec, clip);
              if (cached.spec.sampleSize > tile.sampleSize) break;
            }
          }
        }
      }
      canvas.restore();
    }
    final color = Color(preferences.filterColor);
    if (color.a > 0) {
      canvas.drawColor(color, switch (preferences.filterBlend) {
        MangaFilterBlend.srcOver => BlendMode.srcOver,
        MangaFilterBlend.multiply => BlendMode.multiply,
        MangaFilterBlend.screen => BlendMode.screen,
        MangaFilterBlend.overlay => BlendMode.overlay,
        MangaFilterBlend.darken => BlendMode.darken,
        MangaFilterBlend.lighten => BlendMode.lighten,
      });
    }
    canvas.restore();
  }

  void _drawPage(Canvas canvas, Paint paint, ReaderPagePlacement page, ui.Image base, MangaReaderTileSpec spec) {
    final ready = [
      for (final tile in page.tiles)
        if (tile.sampleSize < spec.sampleSize)
          if (controller.image(page.index, tile) case final image?) (spec: tile, image: image),
    ];
    // 半透明像素只合成一次。整屏细块就绪后跳过底图，部分就绪时只在底图上挖去对应核心。
    if (ready.isEmpty || ready.length < page.tiles.length) {
      if (ready.isNotEmpty) {
        canvas.save();
        for (final tile in ready) {
          canvas.clipRect(_core(tile.spec), clipOp: ui.ClipOp.difference, doAntiAlias: false);
        }
      }
      // 画布已应用 EXIF 和排版矩阵，裁边与拆页区域仍按原图坐标绘制。
      final target = page.source;
      final sample = spec.sampleSize;
      final source = Rect.fromLTRB(
        target.left / sample, target.top / sample, target.right / sample, target.bottom / sample,
      ).intersect(Rect.fromLTWH(0, 0, base.width.toDouble(), base.height.toDouble()));
      paint.filterQuality = FilterQuality.medium;
      canvas.drawImageRect(base, source, target, paint);
      paint.filterQuality = FilterQuality.low;
      if (ready.isNotEmpty) canvas.restore();
    }
    for (final tile in ready) {
      _drawTile(canvas, paint, tile.image, tile.spec);
    }
  }

  static Rect _core(MangaReaderTileSpec tile) {
    final r = tile.core;
    return Rect.fromLTWH(r.x.toDouble(), r.y.toDouble(), r.width.toDouble(), r.height.toDouble());
  }

  // 只画核心，双线性采样可读保护边。补位时只填充缺失区域，避免覆盖已就绪的相邻瓦片。
  static void _drawTile(Canvas canvas, Paint paint, ui.Image image, MangaReaderTileSpec tile, [Rect? missing]) {
    final core = _core(tile);
    final clip = missing == null ? core : missing.intersect(core);
    if (clip.isEmpty) return;
    final source = tile.source;
    canvas.save();
    canvas.clipRect(clip, doAntiAlias: false);
    canvas.drawImageRect(
      image,
      Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
      Rect.fromLTWH(
        source.x.toDouble(),
        source.y.toDouble(),
        image.width * tile.sampleSize.toDouble(),
        image.height * tile.sampleSize.toDouble(),
      ),
      paint,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(MangaReaderPainter oldDelegate) =>
      oldDelegate.controller != controller ||
      oldDelegate.pages != pages ||
      oldDelegate._drag != _drag ||
      oldDelegate.preferences != preferences ||
      oldDelegate.baseImage != baseImage ||
      oldDelegate.baseSpec != baseSpec ||
      oldDelegate.fallbackTiles != fallbackTiles;
}
