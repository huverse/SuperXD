import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/manga/manga_cover.dart';

import 'form_layout_support.dart';
import 'manga_ui_support.dart';

double _contrast(Color ink, Color background) {
  final a = Color(Color.alphaBlend(ink, background).toARGB32()).computeLuminance();
  final b = Color(background.toARGB32()).computeLuminance();
  return (math.max(a, b) + .05) / (math.min(a, b) + .05);
}

void main() {
  testWidgets('藏书印按字形排版，八套配色的渐变实底均能读清，放大字号不改变图形', (tester) async {
    await loadCampusFonts(tester);
    const examples = [
      ('【雾】', '雾', 26, 20),
      (' 【】…雨港', '雨\n港', 18, 16),
      ('（雾海行）', '雾\n海\n行', 16, 14),
      ('雾港拾遗', '雾港\n拾遗', 16, 14),
      ('长夜漫游的故事', '长夜\n漫游', 16, 14),
      ('[silent] lagoon voyage', 'SL', 18, 16),
      ('Élan  lumière', 'ÉL', 18, 16),
      ('【】', '漫', 26, 20),
    ];
    const palettes = [...CampusPalette.values, ...CampusPalette.darkValues];
    expect(palettes, hasLength(8));
    final fogIndexes = <String, int>{};
    for (final palette in palettes) {
      final fogs = [palette.fogSage, palette.fogChampagne, palette.fogPearl];
      await tester.pumpWidget(MaterialApp(
        theme: campusTheme(palette: palette),
        themeAnimationDuration: Duration.zero,
        home: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(2)),
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final width in [48.0, 40.0])
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (final entry in examples)
                        SizedBox(
                          key: ValueKey((entry.$1, width)),
                          width: width,
                          child: MangaCoverTile(path: null, thumbnail: true, fallbackTitle: entry.$1),
                        ),
                    ],
                  ),
              ],
            ),
          ),
        ),
      ));
      expect(find.byIcon(CampusIcons.manga), findsNothing);
      for (final width in [48.0, 40.0]) {
        for (final (title, mark, large, small) in examples) {
          final scene = '${palette.id} ${palette.brightness} $width $title';
          final tile = find.byKey(ValueKey((title, width)));
          final seal = find.descendant(of: tile, matching: find.byType(MangaBookSeal));
          final glyph = find.descendant(of: seal, matching: find.byType(RichText));
          final paragraph = tester.renderObject<RenderParagraph>(glyph);
          final style = paragraph.text.style!;
          final frame = tester.getRect(seal);
          expect(frame.size, Size(width, width * 1.5), reason: scene);
          expect(paragraph.text.toPlainText(), mark, reason: scene);
          expect(style.fontSize, width == 48 ? large : small, reason: scene);
          expect(style.fontWeight, FontWeight.w600);
          expect(style.color, palette.onSurface);
          expect(MediaQuery.textScalerOf(tester.element(glyph)).scale(14), 14);
          expect(paragraph.textScaler.scale(14), 14);
          final rect = paintedRect(tester, glyph);
          expect((rect.center - frame.center).distance, lessThan(.01), reason: scene);
          expect(rect.width, closeTo(paragraph.size.width, .01), reason: scene);
          expect(rect.height, closeTo(paragraph.size.height, .01), reason: scene);
          expect(find.descendant(of: seal, matching: find.byType(ExcludeSemantics)), findsOneWidget);
          final box = find.descendant(of: seal, matching: find.byType(DecoratedBox));
          final decoration = tester.widget<DecoratedBox>(box).decoration as BoxDecoration;
          final spine = (decoration.border! as Border).left;
          expect(spine.width, 3);
          expect(spine.color, palette.onSurface.withValues(alpha: .1));
          final gradient = decoration.gradient! as LinearGradient;
          final delta = (gradient.end as Alignment).withinRect(frame) - (gradient.begin as Alignment).withinRect(frame);
          expect(delta.dx, closeTo(delta.dy, .01));
          expect(delta.dy, greaterThan(0));
          final colors = gradient.colors;
          final index = fogs.indexOf(colors.first);
          expect(index, greaterThanOrEqualTo(0));
          expect(fogIndexes.putIfAbsent(title, () => index), index, reason: scene);
          expect(colors.last, palette.surfaceSelected);
          for (var i = 0; i <= 20; i++) {
            final bg = Color.lerp(colors.first, colors.last, i / 20)!;
            expect(_contrast(style.color!, bg), greaterThanOrEqualTo(4.5), reason: scene);
          }
        }
      }
      expect(fogIndexes.values.toSet(), hasLength(3));
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('缩略图读取失败回退字印，预览损坏同样回退，实际封面就绪后撤下字印', (tester) async {
    Future<void> load({String? path, Uint8List? preview}) => tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      home: Center(
        child: SizedBox(
          width: 40,
          child: MangaCoverTile(path: path, preview: preview, thumbnail: true, fallbackTitle: '雨港'),
        ),
      ),
    ));
    final seal = find.byType(MangaBookSeal);
    await load(path: 'test/fixtures/manga_native/missing.jpg');
    await tester.see(seal);
    expect(find.byIcon(CampusIcons.manga), findsNothing);
    await load(preview: Uint8List.fromList([1, 2, 3]));
    await tester.see(seal);
    expect(find.byIcon(CampusIcons.manga), findsNothing);
    await load(path: 'test/fixtures/manga_native/page.jpg');
    final image = find.byType(RawImage);
    await tester.until(() => image.evaluate().isNotEmpty && tester.widget<RawImage>(image).image != null, '封面首帧');
    expect(seal, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('整组未选、半选与全选都保留封面右上角同一枚 24dp 徽标', (tester) async {
    for (final state in [false, null, true]) {
      await tester.pumpWidget(MaterialApp(
        theme: campusTheme(),
        home: Center(
          child: SizedBox(
            width: 40,
            child: MangaCoverTile(
              path: null, thumbnail: true, fallbackTitle: '雾海',
              selected: state == true, partialSelected: state == null,
            ),
          ),
        ),
      ));
      final badge = find.descendant(
        of: find.byType(MangaCoverTile),
        matching: find.byWidgetPredicate((widget) => widget is DecoratedBox &&
            widget.decoration is BoxDecoration && (widget.decoration as BoxDecoration).shape == BoxShape.circle),
      );
      final frame = tester.getRect(find.byType(MangaCoverTile));
      expect(tester.getRect(badge), Rect.fromLTWH(frame.right - 26, frame.top + 2, 24, 24));
      expect(find.byIcon(CampusIcons.check), state == true ? findsOneWidget : findsNothing);
      expect(find.byIcon(CampusIcons.operatorSubtract), state == null ? findsOneWidget : findsNothing);
      final decoration = tester.widget<DecoratedBox>(badge).decoration as BoxDecoration;
      expect(decoration.border, state == false ? isNotNull : isNull);
      final background = Color.alphaBlend(decoration.color!, Colors.white);
      expect(_contrast(Colors.white, background), greaterThanOrEqualTo(3));
    }
  });
}
