import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/endpoint_route.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_settings_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/toolbox/endpoint_route_sheet.dart';
import 'package:superxd/toolbox/manga/manga_catalog.dart';
import 'package:superxd/toolbox/manga/manga_cover.dart';
import 'package:superxd/toolbox/manga/manga_detail_page.dart';
import 'package:superxd/toolbox/manga/manga_global_search_page.dart';
import 'package:superxd/toolbox/manga/manga_migration_page.dart';
import 'package:superxd/toolbox/manga/manga_parts.dart';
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
  Future<MangaRemoteCatalogPage> browseSource(
    String instanceId, {
    String query = '',
    String? cursor,
    Map<String, String> filters = const {},
    bool latest = false,
    bool readOnlyReplay = false,
    Future<void>? cancel,
  }) async {
    if (pendingSearch case final pending?) await pending;
    return const MangaRemoteCatalogPage(items: _books);
  }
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
  testWidgets('迁移警告、低置信和将覆盖按八套实际合成底色核对文字及图标', (tester) async {
    const warning = '可能是不同作品，请核对书名与话号';
    const palettes = [...CampusPalette.values, ...CampusPalette.darkValues];
    expect(palettes, hasLength(8));
    for (final palette in palettes) {
      for (final high in [false, true]) {
        await tester.pumpWidget(MaterialApp(
          theme: campusTheme(palette: palette), themeAnimationDuration: Duration.zero,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(highContrast: high), child: child!,
          ),
          home: Scaffold(body: Column(children: [
            const MangaMigrationWarning(reasons: [warning]),
            EndpointStatusPill('低置信', tone: palette.attentionText, icon: CampusIcons.warning),
            EndpointStatusPill('将覆盖', tone: palette.danger, icon: CampusIcons.warning),
          ])),
        ));
        for (final (label, tone) in [(warning, palette.attentionText), ('低置信', palette.attentionText),
            ('将覆盖', palette.danger)]) {
          final scene = '${palette.id} ${palette.brightness} $high $label';
          final target = find.text(label);
          final ink = tester.renderObject<RenderParagraph>(target).text.style!.color!;
          final box = find.ancestor(of: target, matching: find.byType(DecoratedBox)).first;
          final decoration = tester.widget<DecoratedBox>(box).decoration;
          final icon = tester.widget<CampusIcon>(find.descendant(of: box, matching: find.byType(CampusIcon)));
          final fill = label == warning ? (decoration as BoxDecoration).color! : (decoration as ShapeDecoration).color!;
          final tint = label == warning ? palette.attention.withValues(alpha: .14) : tone.withValues(alpha: .08);
          expect(fill, Color.alphaBlend(tint, palette.surface), reason: scene);
          if (high || label == warning) expect(ink, palette.onSurface, reason: scene);
          expect(icon.color, tone, reason: scene);
          expect(_contrast(ink, fill), greaterThanOrEqualTo(4.5), reason: scene);
          expect(_contrast(icon.color!, fill), greaterThanOrEqualTo(3), reason: scene);
        }
      }
    }
  });

  testWidgets('四套深浅配色中，分栏、实底横幅、标签及每种读数的静息与按压对比度达标', (tester) async {
    await loadCampusFonts(tester);
    final pages = PageController();
    addTearDown(pages.dispose);
    for (final p in [...CampusPalette.values, ...CampusPalette.darkValues]) {
      final scene = '${p.id} ${p.brightness.name}';
      void check(Color color, Color fill, [double minimum = 4.5]) {
        expect(fill.a, 1);
        expect(_contrast(color, fill), greaterThanOrEqualTo(minimum), reason: scene);
      }
      EndpointHealthPill pill(EndpointHealthStatus status, {int? ms, bool probing = false, bool stale = false}) =>
          EndpointHealthPill(EndpointCandidateSnapshot(candidateId: 'a', host: 'a.test', label: '示例',
            status: status, rttMs: ms, invalidated: stale, isProbing: probing,
            failureClass: status == EndpointHealthStatus.unknown
                ? EndpointFailureClass.localQueueExhausted : EndpointFailureClass.none,
          ), onTap: () {});
      final tones = {
        pill(EndpointHealthStatus.available, ms: 299): p.tagColors[2],
        for (final ms in [300, 900, 950]) pill(EndpointHealthStatus.available, ms: ms): p.attentionText,
        pill(EndpointHealthStatus.challengeRequired): p.attentionText,
        pill(EndpointHealthStatus.rateLimited): p.attentionText,
        pill(EndpointHealthStatus.rollbackRejected): p.attentionText,
        pill(EndpointHealthStatus.verificationFailed): p.danger,
        pill(EndpointHealthStatus.unreachable): p.danger,
        pill(EndpointHealthStatus.timeout): p.danger,
        pill(EndpointHealthStatus.probing): p.onSurfaceVariant,
        pill(EndpointHealthStatus.available, ms: 142, probing: true): p.onSurfaceVariant,
        pill(EndpointHealthStatus.available, ms: 142, stale: true): p.onSurfaceVariant,
        pill(EndpointHealthStatus.blocked): p.onSurfaceVariant,
        pill(EndpointHealthStatus.unknown): p.onSurfaceVariant,
      };
      Finder inside(Finder of, Type type) => find.descendant(of: of, matching: find.byType(type));
      TextStyle style(Finder finder) => tester.renderObject<RenderParagraph>(inside(finder, RichText)).text.style!;
      Color background(Type type) => (tester.widget<DecoratedBox>(
          inside(find.byType(type), DecoratedBox).first).decoration as BoxDecoration).color!;
      for (final high in [false, true]) {
        await tester.pumpWidget(MaterialApp(
          theme: campusTheme(palette: p), themeAnimationDuration: Duration.zero,
          builder: (context, child) => MediaQuery(data: MediaQuery.of(context).copyWith(highContrast: high), child: child!),
          home: Scaffold(body: Column(children: [
            MangaTabs(labels: const ['图源', '扩展'], selected: 0, onSelected: (_) {}, progress: pages, equal: true),
            const EndpointTag('响应正常'),
            MangaRefreshBanner(reason: '连接超时', onRetry: () {}, busy: false),
            Wrap(children: tones.keys.toList()),
          ])),
        ));
        final selected = style(find.text('图源'));
        expect(selected.color, p.primary);
        for (final bg in [p.backgroundTop, p.backgroundBottom]) {
          check(selected.color!, bg);
        }
        check(style(find.text('响应正常')).color!, background(EndpointTag));
        final banner = background(MangaRefreshBanner);
        expect(banner, Color.alphaBlend(p.danger.withValues(alpha: .08), p.surface));
        check(style(find.text('刷新失败，仍显示上次结果')).color!, banner);
        check(style(find.text('连接超时')).color!, banner);
        check(p.danger, banner, 3);

        final gestures = <TestGesture>[];
        for (final pressed in [false, true]) {
          if (pressed) {
            for (final badge in tones.keys) {
              gestures.add(await tester.startGesture(tester.getCenter(find.byWidget(badge))));
            }
            await tester.pump(const Duration(milliseconds: 150));
          }
          for (final MapEntry(key: badge, value: tone) in tones.entries) {
            final target = find.byWidget(badge);
            final text = style(inside(target, Text));
            expect(text.fontSize, 14);
            expect(text.fontWeight, FontWeight.w600);
            if (high) expect(text.color, p.onSurface);
            final plain = badge.snapshot.status == EndpointHealthStatus.unknown;
            final boxes = tester.widgetList<DecoratedBox>(inside(target, DecoratedBox));
            final bg = plain ? p.surface : (boxes.first.decoration as ShapeDecoration).color!;
            if (!plain) expect(bg, Color.alphaBlend(tone.withValues(alpha: pressed ? .16 : .08), p.surface));
            check(text.color!, bg);
            for (final icon in tester.widgetList<CampusIcon>(inside(target, CampusIcon))) {
              expect(icon.color, tone);
              check(icon.color!, bg, 3);
            }
            for (final loader in tester.widgetList<CampusLoader>(inside(target, CampusLoader))) {
              check(loader.color!, bg, 3);
            }
            if (boxes.length > 1) {
              final dot = boxes.last.decoration as BoxDecoration;
              check(dot.color ?? dot.border!.top.color, bg, 3);
            }
          }
        }
        for (final gesture in gestures) {
          await gesture.up();
        }
        await tester.pump();
      }
    }
  });

  testWidgets('八套配色的线路选中行在实际合成底色上，次信息、无底读数、单选圆环和复测图标达标', (tester) async {
    await loadCampusFonts(tester);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(420, 960);
    addTearDown(tester.view.reset);
    const palettes = [...CampusPalette.values, ...CampusPalette.darkValues];
    expect(palettes, hasLength(8));
    const samples = {
      'site': EndpointCandidateSnapshot(candidateId: 'a', label: '主站', host: 'site.test'),
      'image': EndpointCandidateSnapshot(candidateId: 'a', label: '图床', host: 'image.test',
          failureClass: EndpointFailureClass.localQueueExhausted),
      'reader': EndpointCandidateSnapshot(candidateId: 'a', label: '阅读站', host: 'reader.test',
          status: EndpointHealthStatus.challengeRequired),
    };
    final sheet = EndpointRouteSheet(
      subtitle: '示例图源', onProbeOne: (_, _) {},
      groups: [
        for (final entry in samples.entries)
          EndpointGroupSnapshot(scope: EndpointScope.mangaSource, serviceId: 'demo', groupId: entry.key,
              label: '', currentCandidateId: 'a', selectionOrigin: EndpointSelectionOrigin.manual,
              selectionRevision: 1, lastProbedAt: null, candidates: [entry.value]),
      ],
    );
    for (final p in palettes) {
      for (final high in [false, true]) {
        await tester.pumpWidget(MaterialApp(
          theme: campusTheme(palette: p), themeAnimationDuration: Duration.zero,
          builder: (context, child) => MediaQuery(data: MediaQuery.of(context).copyWith(highContrast: high), child: child!),
          home: Scaffold(body: sheet),
        ));
        await tester.pumpAndSettle();
        for (final MapEntry(key: id, value: sample) in samples.entries) {
          final scene = '${p.id} ${p.brightness.name} high=$high $id';
          final row = find.byKey(ValueKey((id, sample.candidateId)));
          Finder inside(Finder target) => find.descendant(of: row, matching: target);
          Color ink(Finder target) => tester.renderObject<RenderParagraph>(
              find.descendant(of: inside(target), matching: find.byType(RichText))).text.style!.color!;
          final group = find.ancestor(of: row, matching: find.byType(Material)).first;
          final fill = Color.alphaBlend(tester.widget<Material>(row).color!, tester.widget<Material>(group).color!);
          expect(fill, Color.alphaBlend(p.selectedFill, p.surface), reason: scene);
          void check(Color color, Color background, [double minimum = 4.5]) {
            expect(_contrast(color, background), greaterThanOrEqualTo(minimum), reason: scene);
          }
          check(ink(find.text(sample.label)), fill);
          check(ink(find.text(sample.host)), fill);
          check(ink(find.byIcon(CampusIcons.sync)), fill, 3);
          final circles = tester.widgetList<DecoratedBox>(inside(find.byType(DecoratedBox)))
              .map((box) => box.decoration).whereType<BoxDecoration>().where((box) => box.shape == BoxShape.circle);
          final ring = circles.singleWhere((box) => box.border != null).border!.top;
          final dot = circles.singleWhere((box) => box.color != null).color!;
          expect(ring.color, p.accentText, reason: scene);
          expect(dot, ring.color, reason: scene);
          check(ring.color, fill, 3);
          check(dot, fill, 3);
          final badge = inside(find.byType(EndpointHealthPill));
          final boxes = find.descendant(of: badge, matching: find.byType(DecoratedBox));
          if (sample.status == EndpointHealthStatus.unknown) {
            expect(boxes, findsNothing);
            check(ink(find.text(id == 'site' ? '未测速' : '未测完')), fill);
          } else {
            check(ink(find.text('需要网页验证')), fill);
            final tint = (tester.widget<DecoratedBox>(boxes).decoration as ShapeDecoration).color!;
            final actual = Color.alphaBlend(tint, fill);
            check(ink(find.text('需验证')), actual);
            check(ink(find.byIcon(CampusIcons.shieldAlert)), actual, 3);
          }
        }
      }
    }
  });

  testWidgets('全局搜源大字号下按提示和搜索按钮切换横竖排，固定区保持同一临界宽度', (tester) async {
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
      home: MangaGlobalSearchPage(detailBuilder: MangaDetailPage.new, runtime: MangaTestRuntime(service), service: service),
    ));
    await tester.pumpAndSettle();

    // 从宽屏实测值扣掉提示余量，保留输入框装饰、页面留白和搜索按钮。
    final hint = find.text('搜索漫画');
    final paragraph = tester.renderObject<RenderParagraph>(hint);
    final hintWidth = paragraph.getMaxIntrinsicWidth(double.infinity);
    final searchWidth = tester.getSize(find.widgetWithText(FilledButton, '搜索')).width;
    final fixedWidth = tester.view.physicalSize.width - paragraph.size.width - searchWidth;
    await tester.tap(find.byTooltip('搜索'));
    await tester.pump();
    final threshold = fixedWidth + hintWidth + searchWidth;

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

    expect(find.text('停止'), findsOneWidget);
    expect(find.text('取消'), findsNothing);
    await checkLayout('搜索');
    pending.complete();
    await tester.pumpAndSettle();
    expect(find.text('停止'), findsNothing);
    await checkLayout('搜索');
  });

  testWidgets('目录网格、列表与全局搜源的入架标签使用实底，深浅色及高对比度下大字不截断', (tester) async {
    await loadCampusFonts(tester);
    final service = MangaService(workspace: _Workspace(), publisher: FakePublisher());
    final runtime = MangaTestRuntime(service);
    addTearDown(service.dispose);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final search = MangaGlobalSearchPage(detailBuilder: MangaDetailPage.new, runtime: runtime, service: service, initialQuery: '星');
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
    unawaited(openMangaCatalog(
      tester.element(find.byWidget(search)), service, runtime, 'local', '目录', detailBuilder: MangaDetailPage.new, remember: false,
    ));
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
