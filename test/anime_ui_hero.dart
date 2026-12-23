import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/theme/campus_hero_backdrop.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_theme.dart';

const _width = 48, _height = 72;

Uint8List _cover(int left, int right) {
  final bytes = ByteData(_width * _height * 4);
  for (var i = 0; i < _width * _height; i++) {
    bytes.setUint32(i * 4, i % _width < _width ~/ 2 ? left : right);
  }
  return bytes.buffer.asUint8List();
}

Widget _host(CampusPalette palette, ImageProvider<Object>? cover, {bool highContrast = false}) => Theme(
  data: campusTheme(palette: palette),
  child: MediaQuery(
    data: MediaQueryData(highContrast: highContrast, disableAnimations: true),
    child: Directionality(
      textDirection: TextDirection.ltr,
      child: Center(child: SizedBox(width: 360, height: 280, child: CampusHeroBackdrop(image: cover))),
    ),
  ),
);

void main() => heroTests();

void heroTests() {
  test('八套配色逐像素核对模糊头图的标题、辅助文字与主色对比度', () {
    const palettes = [...CampusPalette.values, ...CampusPalette.darkValues];
    expect(palettes, hasLength(8));
    for (final palette in palettes) {
      final inks = [palette.onSurface, palette.onSurfaceVariant, palette.primary]
          .map((ink) => ink.computeLuminance() + .05).toList();
      // 预乘 RGBA，含相反亮度的边界、彩色、半透明和全透明封面。
      for (final (left, right) in const [
        (0x000000ff, 0xffffffff),
        (0x2468dfff, 0xff5511ff),
        (0x7f007f7f, 0x00000000),
        (0xacb054ff, 0x505041ff),
      ]) {
        final pixels = _cover(left, right);
        applyCampusHeroVeil(pixels, palette);
        var minimum = double.infinity;
        for (var i = 0; i < pixels.length; i += 4) {
          final color = Color.fromARGB(pixels[i + 3], pixels[i], pixels[i + 1], pixels[i + 2]);
          if (pixels[i + 3] != 255) fail('头图露出未经校验的底色');
          if (i >= pixels.length - _width * 4) expect(color, palette.backgroundTop);
          final background = color.computeLuminance() + .05;
          for (final ink in inks) {
            minimum = math.min(minimum, math.max(background, ink) / math.min(background, ink));
          }
        }
        expect(minimum, greaterThanOrEqualTo(4.5), reason: '${palette.label} ${palette.brightness} $left $right');
      }
    }
  });

  test('模糊过渡保留左右色差，纯色封面向下逐渐融入背景', () {
    final palette = CampusPalette.values.first;
    final split = _cover(0x000000ff, 0xffffffff);
    applyCampusHeroVeil(split, palette);
    final top = [for (var i = 0; i < _width; i++) split[i * 4]];
    expect(top.first, lessThan(top.last));
    expect(top.toSet().length, greaterThan(3));

    final black = _cover(0x000000ff, 0x000000ff);
    applyCampusHeroVeil(black, palette);
    final column = [for (var i = 0; i < _height; i++) black[i * _width * 4]];
    expect(column.toSet().length, greaterThan(3));
    expect(column, orderedEquals(column.toList()..sort()));
  });

  testWidgets('无图和高对比度仅铺主题实色，高对比度不发起图片解码', (tester) async {
    final palette = CampusPalette.darkValues.last;
    final cover = MemoryImage(Uint8List(0));
    for (final highContrast in [false, true]) {
      await tester.pumpWidget(_host(palette, highContrast ? cover : null, highContrast: highContrast));
      final fill = find.descendant(of: find.byType(CampusHeroBackdrop), matching: find.byType(ColoredBox));
      expect(tester.widget<ColoredBox>(fill).color, palette.backgroundTop);
      expect(tester.getSize(fill), const Size(360, 280));
      expect(find.byType(RawImage), findsNothing);
      expect(imageCache.statusForKey(cover).untracked, isTrue);
    }
  });

  testWidgets('普通模式将封面降采样后铺满，切高对比度立即撤下图像', (tester) async {
    final palette = CampusPalette.values.first;
    final cover = await tester.runAsync(() async {
      final recorder = ui.PictureRecorder();
      Canvas(recorder).drawColor(Colors.black, BlendMode.src);
      final picture = recorder.endRecording();
      final image = await picture.toImage(240, 360);
      picture.dispose();
      try {
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        return MemoryImage(Uint8List.sublistView(bytes!));
      } finally {
        image.dispose();
      }
    });
    await tester.pumpWidget(_host(palette, cover!));
    final loaded = find.byWidgetPredicate((widget) => widget is RawImage && widget.image != null);
    for (var i = 0; i < 250 && loaded.evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();
    }
    expect(loaded, findsOneWidget, reason: 'Skia 和 Impeller 均需能将降采样像素还原为头图');
    final raw = tester.widget<RawImage>(loaded);
    expect([raw.image!.width, raw.image!.height], [_width, _height]);
    expect(tester.getSize(loaded), const Size(360, 280));
    final actual = await tester.runAsync(() => raw.image!.toByteData());
    final expected = _cover(0x000000ff, 0x000000ff);
    applyCampusHeroVeil(expected, palette);
    expect(Uint8List.sublistView(actual!), expected);
    await tester.pumpWidget(_host(palette, cover, highContrast: true));
    expect(find.byType(RawImage), findsNothing);
  });
}
