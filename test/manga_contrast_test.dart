import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_settings_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/toolbox/manga/manga_catalog.dart';
import 'package:superxd/toolbox/manga/manga_cover.dart';
import 'package:superxd/toolbox/manga/manga_global_search_page.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';

import 'form_layout_support.dart';
import 'manga_ui_support.dart';
import 'text_fit_support.dart';
import 'toolbox_test_support.dart';

class _Workspace extends Fake implements MangaWorkspacePort {
  static const _source = MangaSourceDescriptor(
    name: '本地', instanceId: 'local', kind: MangaRuntimeKind.local, sourceId: MihonSourceId.local,
  );
  static const _books = [
    MangaRemoteMangaItem(id: '1', title: '星图', inLibrary: true),
    MangaRemoteMangaItem(id: '2', title: '星海'),
  ];
  Future<void>? pendingSearch;

  @override
  Future<MangaModuleSettings> moduleSettings() async => const MangaModuleSettings();

  @override
  Future<List<MangaSourceDescriptor>> allSources() async => const [_source];

  @override
  Future<List<MangaAggregateSearchHit>> aggregateSearch(
    String query, {
    Set<String>? instanceIds,
    Future<void>? cancel,
    void Function(MangaAggregateSearchHit)? onResult,
  }) async {
    if (pendingSearch case final pending?) await pending;
    return const [MangaAggregateSearchHit(source: _source, items: _books)];
  }

  @override
  Future<MangaRemoteCatalogPage> browseSource(
    String instanceId, {
    String query = '',
    String? cursor,
    Map<String, String> filters = const {},
    bool latest = false,
    Future<void>? cancel,
  }) async => const MangaRemoteCatalogPage(items: _books);
}

double _contrast(Color ink, Color fill) {
  double ratio(Color foreground, Color background) {
    final a = foreground.computeLuminance();
    final b = background.computeLuminance();
    return (math.max(a, b) + .05) / (math.min(a, b) + .05);
  }

  // 同时守住实底合成和 8 位纹理量化后的对比度。
  final foreground = Color.alphaBlend(ink, fill);
  return math.min(ratio(foreground, fill), ratio(Color(foreground.toARGB32()), Color(fill.toARGB32())));
}

Finder _badge() => find.ancestor(of: find.text('已在书架'), matching: find.byType(DecoratedBox)).first;

void _checkBadge(WidgetTester tester, CampusPalette palette, String scene, double scale, {required bool grid}) {
  final label = find.text('已在书架');
  final paragraph = tester.renderObject<RenderParagraph>(label);
  final style = paragraph.text.style!;
  expect(style.color, palette.primary, reason: scene);
  expect(paragraph.textScaler.scale(14), 14 * scale, reason: scene);
  expect(paragraph.size.width, greaterThan(4 * 14 * scale), reason: scene);
  expect(paragraph.size.width, closeTo(paragraph.getMaxIntrinsicWidth(double.infinity), .01), reason: scene);
  final box = _badge();
  final decoration = tester.widget<DecoratedBox>(box).decoration as BoxDecoration;
  final fill = decoration.color!;
  final check = find.descendant(of: box, matching: find.byIcon(CampusIcons.check));
  final icon = tester.widget<Icon>(check);
  expect(fill.a, 1, reason: scene);
  expect(fill, Color.alphaBlend(palette.selectedFill, palette.surface), reason: scene);
  expect(icon.color, palette.primary, reason: scene);
  expect(_contrast(style.color!, fill), greaterThanOrEqualTo(4.5), reason: scene);
  expect(_contrast(icon.color!, fill), greaterThanOrEqualTo(3), reason: scene);
  expect(style.fontSize, CampusFontSize.secondary, reason: scene);
  expect(style.fontWeight, FontWeight.w600, reason: scene);
  expect(style.height, 1.2, reason: scene);
  expect(decoration.borderRadius, BorderRadius.circular(6), reason: scene);
  expect(tester.getSize(check), const Size.square(14), reason: scene);
  expect(paragraph.didExceedMaxLines, isFalse, reason: scene);
  final badge = tester.getRect(box);
  final text = tester.getRect(label);
  final glyph = tester.getRect(check);
  expect(glyph.left - badge.left, closeTo(6, .01), reason: scene);
  expect(text.left - glyph.right, closeTo(CampusGap.hairline, .01), reason: scene);
  expect(badge.right - text.right, closeTo(6, .01), reason: scene);
  expect(badge.height - text.height, closeTo(4, .01), reason: scene);
  final clipped = scanTexts(tester).where((issue) => issue.kind.contains('clip') || issue.kind == 'truncate');
  expect(clipped, isEmpty, reason: scene);
  if (!grid) {
    final add = find.widgetWithText(OutlinedButton, '加入书架');
    final plus = find.descendant(of: add, matching: find.byIcon(CampusIcons.add));
    final ink = IconTheme.of(tester.element(plus)).color!;
    final button = find.descendant(of: add, matching: find.byType(DecoratedBox)).first;
    final tint = (tester.widget<DecoratedBox>(button).decoration as ShapeDecoration).color!;
    final card = find.ancestor(of: add, matching: find.byType(Material)).first;
    final surface = tester.widget<Material>(card).color!;
    for (final wallpaper in [Colors.white, Colors.black]) {
      final background = Color.alphaBlend(tint, Color.alphaBlend(surface, wallpaper));
      expect(_contrast(ink, background), greaterThanOrEqualTo(3), reason: scene);
    }
    return;
  }

  final cover = tester.getRect(find.byType(MangaCoverTile).first);
  expect(badge.left - cover.left, closeTo(6, .01), reason: scene);
  expect(cover.right - badge.right, greaterThanOrEqualTo(6 - .01), reason: scene);
  final sliver = tester.renderObject<RenderSliverGrid>(find.byType(SliverGrid));
  final delegate = sliver.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount;
  final gap = delegate.crossAxisSpacing;
  final columns = ((sliver.constraints.crossAxisExtent + gap) / (badge.width + 12 + gap)).floor().clamp(1, 3);
  expect(delegate.crossAxisCount, columns, reason: scene);

  // 未入架时按钮压在任意封面上，白封面对深色遮罩最不利。
  final add = find.byWidgetPredicate((w) => w is IconButton && w.tooltip == '加入书架');
  final button = find.ancestor(of: add, matching: find.byType(Material)).first;
  final background = Color.alphaBlend(tester.widget<Material>(button).color!, Colors.white);
  final plus = tester.widget<Icon>(find.descendant(of: add, matching: find.byIcon(CampusIcons.add)));
  expect(_contrast(plus.color!, background), greaterThanOrEqualTo(3), reason: scene);
}

void main() {
  testWidgets('全局搜源大字号下按提示和较宽按钮切换横竖排，搜索与取消保持同一临界宽度', (tester) async {
    await loadCampusFonts(tester);
    final pending = Completer<void>();
    final workspace = _Workspace()..pendingSearch = pending.future;
    final service = MangaService(workspace: workspace, publisher: FakePublisher());
    addTearDown(service.dispose);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(480, 900);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: const TextScaler.linear(2)),
        child: child!,
      ),
      home: MangaGlobalSearchPage(runtime: MangaTestRuntime(service), service: service),
    ));
    await tester.pumpAndSettle();

    // 从宽屏实测值扣掉提示余量，保留输入框装饰、页面留白和两种按钮中较宽的一个。
    final hint = find.text('搜索漫画');
    final paragraph = tester.renderObject<RenderParagraph>(hint);
    final hintWidth = paragraph.getMaxIntrinsicWidth(double.infinity);
    final searchWidth = tester.getSize(find.widgetWithText(FilledButton, '搜索')).width;
    final fixedWidth = tester.view.physicalSize.width - paragraph.size.width - searchWidth;
    await tester.tap(find.byTooltip('搜索'));
    await tester.pump();
    final cancelWidth = tester.getSize(find.widgetWithText(FilledButton, '取消')).width;
    final threshold = fixedWidth + hintWidth + math.max(searchWidth, cancelWidth);

    Future<void> checkLayout(String label) async {
      for (final delta in [-.25, .25]) {
        tester.view.physicalSize = Size(threshold + delta, 900);
        await tester.pump();
        final field = tester.getRect(find.byType(TextField));
        final button = tester.getRect(find.widgetWithText(FilledButton, label));
        if (delta < 0) {
          expect(button.top - field.bottom, closeTo(CampusGap.small, .01));
        } else {
          expect(button.left - field.right, closeTo(CampusGap.small, .01));
        }
        final text = tester.renderObject<RenderParagraph>(hint);
        expect(text.didExceedMaxLines, isFalse);
        expect(text.size.width, greaterThanOrEqualTo(hintWidth));
      }
    }

    await checkLayout('取消');
    pending.complete();
    await tester.pumpAndSettle();
    await checkLayout('搜索');
  });

  testWidgets('目录网格、列表与全局搜源的入架标签使用实底，深浅色及高对比度下大字不截断', (tester) async {
    await loadCampusFonts(tester);
    final service = MangaService(workspace: _Workspace(), publisher: FakePublisher());
    final runtime = MangaTestRuntime(service);
    addTearDown(service.dispose);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final search = MangaGlobalSearchPage(runtime: runtime, service: service, initialQuery: '星');
    const palettes = [...CampusPalette.values, ...CampusPalette.darkValues];
    expect(palettes, hasLength(8));

    Future<void> checkPage(String page, {bool grid = false}) async {
      for (final palette in palettes) {
        final theme = campusTheme(palette: palette);
        for (final high in [false, true]) {
          for (final width in [320.0, 360.0, 411.0]) {
            tester.view.physicalSize = Size(width, 900);
            for (final scale in [1.0, 1.3, 2.0]) {
              final scene = '$page ${palette.id} ${palette.brightness} high=$high ${width}dp ×$scale';
              await tester.pumpWidget(MaterialApp(
                theme: theme,
                themeAnimationDuration: Duration.zero,
                builder: (context, child) => MediaQuery(
                  data: MediaQuery.of(context).copyWith(highContrast: high, textScaler: TextScaler.linear(scale)),
                  child: child!,
                ),
                home: search,
              ));
              await tester.pumpAndSettle();
              expect(tester.takeException(), isNull, reason: scene);
              expect(MediaQuery.highContrastOf(tester.element(_badge())), high, reason: scene);
              _checkBadge(tester, palette, scene, scale, grid: grid);
            }
          }
        }
      }
    }

    await checkPage('全局搜源');
    unawaited(openMangaCatalog(tester.element(find.byWidget(search)), service, runtime, 'local', '目录', remember: false));
    await tester.pumpAndSettle();
    await checkPage('目录网格', grid: true);
    // 以实际标签反推三列临界宽度，捕捉测宽多算或少算几像素的回归。
    final threshold = 2 * CampusGap.large + 2 * CampusGap.small + 3 * (tester.getSize(_badge()).width + 12);
    for (final (width, expected) in [(threshold - 1, 2), (threshold + 1, 3)]) {
      tester.view.physicalSize = Size(width, 900);
      await tester.pumpAndSettle();
      final grid = tester.widget<SliverGrid>(find.byType(SliverGrid));
      expect((grid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount).crossAxisCount, expected);
    }
    await tester.tap(find.byTooltip('切换列表'));
    await tester.pumpAndSettle();
    await checkPage('目录列表');
  });
}
