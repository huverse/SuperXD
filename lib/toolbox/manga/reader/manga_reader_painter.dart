import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_controller.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_layout.dart';

/// 画笔只借用这一帧的纹理，不保留 ui.Image 引用。瓦片由控制器固定至新一帧提交。
class MangaReaderPainter extends CustomPainter {
  MangaReaderPainter({required this.controller, required this.pages}) : preferences = controller.preferences;
  final MangaReaderController controller;
  final List<ReaderPagePlacement> pages;
  final MangaReaderPreferences preferences;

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
    final paint = Paint()
      ..filterQuality = FilterQuality.low
      ..isAntiAlias = false
      ..colorFilter = _colorFilter;
    canvas.save();
    canvas.clipRect(Offset.zero & size, doAntiAlias: false);
    for (final page in pages) {
      canvas.save();
      canvas.clipRect(page.bounds, doAntiAlias: false);
      canvas.transform(page.transform.storage);
      for (final tile in page.tiles) {
        final image = controller.image(page.index, tile);
        if (image == null) continue;
        // 只画核心，双线性采样可读保护边。最末格按采样步长换算，向上取整的多余部分裁掉。
        final core = tile.core;
        final source = tile.source;
        canvas.save();
        canvas.clipRect(
          Rect.fromLTWH(core.x.toDouble(), core.y.toDouble(), core.width.toDouble(), core.height.toDouble()),
          doAntiAlias: false,
        );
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

  @override
  bool shouldRepaint(MangaReaderPainter oldDelegate) =>
      oldDelegate.pages != pages || oldDelegate.preferences != preferences;
}
