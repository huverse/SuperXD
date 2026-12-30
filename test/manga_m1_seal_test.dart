import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/manga/manga_cover.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';

import 'form_layout_support.dart';
import 'manga_ui_support.dart';

double _contrast(Color ink, Color background) {
  final a = Color(Color.alphaBlend(ink, background).toARGB32()).computeLuminance();
  final b = Color(background.toARGB32()).computeLuminance();
  return (math.max(a, b) + .05) / (math.min(a, b) + .05);
}

void main() {
  test('封面语言按繁简与常见语言显示短标，其他代码大写', () {
    for (final (language, label) in const [
      ('zh', '中'), ('zh-Hans', '中'), ('zh-CN', '中'),
      ('zh-hant', '繁'), ('ZH-TW', '繁'), ('zh-hk', '繁'),
      ('en', '英'), ('JA', '日'), ('ko', '韩'), ('pt-br', 'PT-BR'), ('', ''),
    ]) {
      expect(mangaShortLanguageLabel(language), label, reason: language);
    }
  });

  testWidgets('封面从 96dp 开始使用大号藏书印，字形不跟随系统放大', (tester) async {
    await loadCampusFonts(tester);
    const examples = [
      ('雾', '雾', 40, 26),
      ('雨港', '雨\n港', 28, 18),
      ('霜月行', '霜\n月\n行', 28, 16),
      ('长夜漫游的故事', '长夜\n漫游', 24, 16),
    ];
    for (final width in [95.0, 96.0, 180.0]) {
      await tester.pumpWidget(MaterialApp(
        theme: campusTheme(),
        home: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(2)),
          child: Center(child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final (title, _, _, _) in examples)
                SizedBox(width: width, child: MangaCoverTile(path: null, sealTitle: title)),
            ],
          )),
        ),
      ));
      for (final (i, (_, mark, large, small)) in examples.indexed) {
        final seal = find.byType(MangaBookSeal).at(i);
        final glyph = find.descendant(of: seal, matching: find.byType(RichText));
        final paragraph = tester.renderObject<RenderParagraph>(glyph);
        expect(paragraph.text.toPlainText(), mark);
        expect(paragraph.text.style!.fontSize, width < 96 ? small : large);
        expect(paragraph.text.style!.color, CampusPalette.of(tester.element(seal)).onSurface);
        expect(paragraph.textScaler.scale(14), 14);
        final rect = paintedRect(tester, glyph);
        expect(rect.height, closeTo(paragraph.size.height, .01));
        expect((rect.center - tester.getCenter(seal)).distance, lessThan(.01));
      }
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('独立印章书名保留紧凑遮罩，纯封面共用渐变并直接显示完整书名', (tester) async {
    await loadCampusFonts(tester);
    const title = '雾港拾遗与归乡';
    Future<void> show(MangaCoverTile tile) => tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      home: Center(child: SizedBox(width: 120, child: tile)),
    ));
    await show(const MangaCoverTile(path: null, title: title, sealTitle: title, unread: 9));
    final seal = find.byType(MangaBookSeal);
    final glyph = find.descendant(of: seal, matching: find.byType(RichText));
    final mark = paintedRect(tester, glyph);
    expect(mark.top, greaterThan(tester.getBottomLeft(find.text('9')).dy));
    expect(mark.bottom, lessThan(tester.getTopLeft(find.text(title)).dy - 28));
    final background = find.descendant(
      of: find.byType(MangaCoverTile),
      matching: find.byWidgetPredicate((widget) =>
          widget is DecoratedBox && widget.decoration is BoxDecoration &&
          (widget.decoration as BoxDecoration).gradient != null),
    );
    final decoration = tester.widget<DecoratedBox>(background).decoration;
    await show(const MangaCoverTile(path: null, title: title, useSeal: true));
    expect(seal, findsOneWidget);
    expect(find.text(title), findsNothing);
    await show(const MangaCoverTile(path: null, fallbackTitle: title, useSeal: false));
    expect(seal, findsNothing);
    expect(find.text(title), findsOneWidget);
    expect(tester.widget<DecoratedBox>(background).decoration, decoration);
    expect(tester.takeException(), isNull);
  });

  testWidgets('紧凑封面同时有角标和书名时保留大号字印，纯封面长书名避开多选圆环', (tester) async {
    await loadCampusFonts(tester);
    for (final width in [96.0, 101.0]) {
      for (final scale in [1.0, 1.3]) {
        Future<void> show(MangaCoverTile cover) => tester.pumpWidget(MaterialApp(
          theme: campusTheme(),
          home: MediaQuery(
            data: MediaQueryData(textScaler: TextScaler.linear(scale)),
            child: Center(child: SizedBox(width: width, child: cover)),
          ),
        ));
        for (final title in ['霜月行', '雾海之旅与归乡']) {
          await show(MangaCoverTile(path: null, title: title, sealTitle: title, unread: 9));
          final glyph = find.descendant(of: find.byType(MangaBookSeal), matching: find.byType(RichText));
          final mark = paintedRect(tester, glyph);
          final paragraph = tester.renderObject<RenderParagraph>(glyph);
          expect(mark.height, closeTo(paragraph.size.height, .01), reason: '$width × $scale $title');
          expect(mark.top, greaterThan(tester.getBottomLeft(find.text('9')).dy));
          expect(mark.bottom, lessThanOrEqualTo(tester.getTopLeft(find.text(title)).dy));
        }
        final longTitle = '雾港拾遗' * 10;
        await show(MangaCoverTile(path: null, fallbackTitle: longTitle, selected: false));
        final top = tester.getTopLeft(find.byType(MangaCoverTile)).dy;
        expect(tester.getTopLeft(find.text(longTitle)).dy, greaterThanOrEqualTo(top + 6 + 24));
        expect(tester.takeException(), isNull);
      }
    }
  });

  testWidgets('角标按未读、离线、本地、语言整枚保留，窄屏仍读出完整数量与语言', (tester) async {
    await loadCampusFonts(tester);
    Future<void> show(double width) => tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      home: MediaQuery(
        data: const MediaQueryData(textScaler: TextScaler.linear(1.3)),
        child: Center(child: SizedBox(
          width: width,
          child: const MangaCoverTile(
            path: null, semanticLabel: '月夜', unread: 1270, offline: 3, local: true, language: 'zh-hant',
          ),
        )),
      ),
    ));
    await show(180);
    final cover = find.byType(MangaCoverTile);
    final badges = [find.text('999+'), find.byIcon(CampusIcons.download), find.byIcon(CampusIcons.folder), find.text('繁')];
    final frame = tester.getRect(cover);
    final pills = [
      for (final badge in badges)
        tester.getRect(find.ancestor(of: badge, matching: find.byType(Container)).first),
    ];
    for (final (i, rect) in pills.indexed) {
      expect(rect.left, closeTo(i == 0 ? frame.left + 6 : pills[i - 1].right + 3, .01));
      expect(rect.top, frame.top + 6);
      expect(rect.height, 21);
      // 比容纳当前角标所需的宽度少 1dp，不可跳过未读去补放较短的图标。
      await show(rect.right - frame.left + 5);
      for (final (j, badge) in badges.indexed) {
        expect(badge, j < i ? findsOneWidget : findsNothing);
      }
      expect(find.descendant(of: cover, matching: find.byType(Scrollable)), findsNothing);
      expect(find.bySemanticsLabel('月夜，未读 1270，已离线 3，本地，繁体中文'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });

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
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      home: Center(child: SizedBox(
        width: 96,
        child: MangaCoverTile(
          path: null, preview: Uint8List.fromList([4, 5, 6]), title: '霜月行', sealTitle: '霜月行', unread: 9,
        ),
      )),
    ));
    await tester.see(seal);
    final mark = find.descendant(of: seal, matching: find.byType(RichText));
    expect(paintedRect(tester, mark).height, closeTo(tester.getSize(mark).height, .01));
    await load(path: 'test/fixtures/manga_native/page.jpg');
    final image = find.byType(RawImage);
    await tester.until(() => image.evaluate().isNotEmpty && tester.widget<RawImage>(image).image != null, '封面首帧');
    expect(seal, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('网格未选圆环在纯白封面上达到 4.75:1，角标避让选择位', (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      home: const Center(child: SizedBox(
        width: 96,
        child: MangaCoverTile(path: null, selected: false, unread: 9, offline: 3, local: true),
      )),
    ));
    final ring = find.descendant(
      of: find.byType(MangaCoverTile),
      matching: find.byWidgetPredicate((widget) => widget is DecoratedBox &&
          widget.decoration is BoxDecoration && (widget.decoration as BoxDecoration).shape == BoxShape.circle),
    );
    final decoration = tester.widget<DecoratedBox>(ring).decoration as BoxDecoration;
    expect(decoration.color!.a, closeTo(.55, 1 / 255));
    final background = Color.alphaBlend(decoration.color!, Colors.white);
    final stroke = (decoration.border! as Border).top.color;
    expect(_contrast(stroke, background), greaterThanOrEqualTo(4.75));
    expect(find.byIcon(CampusIcons.folder), findsNothing);
    expect(tester.getRect(find.byIcon(CampusIcons.download)).right, lessThan(tester.getRect(ring).left));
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
      expect(_contrast(Colors.white, background), greaterThanOrEqualTo(state == false ? 4.75 : 3));
    }
  });
}
