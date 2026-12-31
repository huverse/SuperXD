import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/anime_kazumi_rule.dart' as rule;
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/endpoint_route.dart';
import 'package:superxd/domain/font_pack.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_smart_reach.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/native_glass.dart';
import 'package:superxd/toolbox/cinema/anime/anime_airing_card.dart';
import 'package:superxd/toolbox/cinema/anime/anime_collection.dart';
import 'package:superxd/toolbox/cinema/anime/anime_detail_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_extensions_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_follow_sheet.dart';
import 'package:superxd/toolbox/cinema/anime/anime_history_row.dart';
import 'package:superxd/toolbox/cinema/anime/anime_poster_card.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_source_health.dart';
import 'package:superxd/toolbox/cinema/anime/anime_source_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_source_sheet.dart';
import 'package:superxd/toolbox/cinema/anime/anime_ui_kit.dart';
import 'package:superxd/toolbox/cinema/anime/anime_week_strip.dart';
import 'package:superxd/toolbox/endpoint_route_sheet.dart';
import 'package:superxd/toolbox/toolbox_cover_seal.dart';

import 'anime_ui_support.dart';
import 'form_layout_support.dart';

final _date = DateTime.utc(2026, 10, 1);
final _long = AnimeSubject(
  subjectId: 'bgm:400',
  title: 'The Midnight Ferry',
  titleCn: '星河渡口与那些藏在月光下无人知晓的来信和最后的旅人',
  ratingScore: 8.3,
  totalEpisodes: 28,
  votes: 12345,
  rank: 45,
  airDate: _date,
  metaTags: const ['TV'],
  summary: '每到午夜，山谷里的旧码头就会亮起一盏蓝灯。' * 12,
  tags: List.generate(30, (i) => '旅行$i'),
  updatedAt: _date,
);

class _Workspace extends FakeAnimeWorkspace implements AnimeSourcePort, AnimeExtensionsPort {
  @override
  Future<AnimeFollowRecord?> loadFollow(String subjectId) async =>
      AnimeFollowRecord(subjectId: subjectId, status: AnimeFollowStatus.watching, score: 8, updatedAt: _date);

  @override
  Future<List<AnimeExtensionItem>> installedSources() async =>
      const [AnimeExtensionItem(id: 'sample', name: '样本源', enabled: true, canProbe: true)];

  @override
  Future<List<AnimeSourceBinding>> listSourceBindings(String subjectId) async => [];

  @override
  Stream<AnimeSourceHit> searchSources(String query, List<String> ids) async* {
    await Future<void>.delayed(const Duration(milliseconds: 523));
    yield const AnimeSourceHit(
      sourceId: 'sample',
      status: AnimeSourceStatus.ok,
      value: rule.AnimeRuleSearchResult([rule.AnimeRuleSearchItem('星河渡口', 'item')], []),
    );
  }
}

Future<void> _fonts(WidgetTester tester) async {
  await loadCampusFonts(tester);
  await tester.runAsync(() async {
    final icons = FontLoader('packages/lucide_icons_flutter/Lucide');
    icons.addFont(rootBundle.load('packages/lucide_icons_flutter/assets/lucide.ttf'));
    await icons.load();
  });
}

Future<void> _frame(
  WidgetTester tester,
  Widget page, {
  double width = 360,
  double scale = 1,
  double bottom = 0,
  bool reduced = false,
  CampusPalette? palette,
  String font = 'Maple Mono NF CN',
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, 800);
  final insets = EdgeInsets.only(top: 24, bottom: bottom);
  await tester.pumpWidget(MaterialApp(
    key: UniqueKey(),
    theme: campusTheme(fontFamily: font, palette: palette ?? CampusPalette.values.first),
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(
        textScaler: TextScaler.linear(scale),
        padding: insets,
        viewPadding: insets,
        disableAnimations: reduced,
      ),
      child: child!,
    ),
    home: page,
  ));
  await tester.pumpAndSettle();
}

double _contrast(Color a, Color b) {
  final x = a.computeLuminance(), y = b.computeLuminance();
  return (math.max(x, y) + .05) / (math.min(x, y) + .05);
}

void main() {
  test('影院和漫画不调用握姿类型或通道，业务调用仅限课表、今天罗盘和开发者页', () {
    final forbidden = RegExp(
      r'\b(?:CampusSmartReach(?:Anchor)?|SmartReachHand|(?:parse|campus)SmartReach\w*)\b|superxd/smart_reach(?:_events)?',
    );
    final callers = <String>[];
    final files = Directory('lib').listSync(recursive: true, followLinks: false).whereType<File>();
    final paths = <String>{};
    for (final file in files) {
      final path = file.path.replaceAll(Platform.pathSeparator, '/');
      if (!path.endsWith('.dart') || path == 'lib/theme/campus_smart_reach.dart') continue;
      paths.add(path);
      if (forbidden.hasMatch(file.readAsStringSync())) callers.add(path);
    }
    expect(paths, containsAll([
      'lib/toolbox/cinema/anime/anime_detail_page.dart',
      'lib/toolbox/manga/reader/manga_reader_page.dart',
    ]));
    expect(callers, unorderedEquals([
      'lib/page/schedule_page.dart',
      'lib/page/today_compass.dart',
      'lib/page/developer_page.dart',
    ]));
  });

  for (final (bottom, reduced) in [(0.0, false), (34.0, true)]) {
    testWidgets('鸿蒙换手与收展 120Hz 逐帧固定右下角，安全区 $bottom 减少动画 $reduced', (tester) async {
      CampusSmartReach.resetForTest();
      debugCampusOhosOverride = true;
      final calls = <String>[];
      final messenger = tester.binding.defaultBinaryMessenger;
      addTearDown(() {
        CampusSmartReach.resetForTest();
        debugCampusOhosOverride = null;
        tester.view.reset();
      });
      for (final name in ['superxd/smart_reach', 'superxd/smart_reach_events']) {
        final channel = MethodChannel(name);
        messenger.setMockMethodCallHandler(channel, (call) async {
          calls.add('$name/${call.method}');
          return null;
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      }
      final service = AnimeService(workspace: FakeAnimeWorkspace());
      addTearDown(service.dispose);
      await _frame(tester, AnimeDetailPage(service: service, subject: _long), bottom: bottom, reduced: reduced);
      final primary = find.byType(AnimeDetailPrimary);
      final expanded = tester.getRect(primary);
      expect(expanded.bottomRight, Offset(344, 784 - bottom));
      expect(expanded.width, greaterThan(52));
      expect(find.byType(CampusSmartReachAnchor, skipOffstage: false), findsNothing);
      expect(find.ancestor(of: primary, matching: find.byType(CampusToastAnchor)), findsOneWidget);
      Future<void> sample([Rect? fixed]) async {
        var previous = 0;
        for (var i = 0; i <= 72; i++) {
          final elapsed = i * 600000 ~/ 72;
          await tester.pump(Duration(microseconds: elapsed - previous));
          previous = elapsed;
          final rect = tester.getRect(primary);
          expect(rect.bottomRight, expanded.bottomRight, reason: '$elapsed μs');
          expect(rect.height, 52);
          if (fixed != null) expect(rect, fixed, reason: '$elapsed μs');
        }
      }
      Future<void> hands() async {
        final fixed = tester.getRect(primary);
        for (final hand in [SmartReachHand.left, SmartReachHand.right, SmartReachHand.both]) {
          CampusSmartReach.hand.value = hand;
          await sample(fixed);
        }
      }
      await hands();
      await tester.drag(find.byType(NestedScrollView), const Offset(0, -340));
      await sample();
      expect(tester.getSize(primary), const Size.square(52));
      await hands();
      await tester.drag(find.byType(NestedScrollView), const Offset(0, 110));
      await sample();
      expect(tester.getSize(primary).width, greaterThan(52));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      expect(calls, isEmpty);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('三行片名在 360×800 首张概览卡上沿不超过 380，番源按钮可达', (tester) async {
    addTearDown(tester.view.reset);
    await _fonts(tester);
    final service = AnimeService(workspace: _Workspace());
    addTearDown(service.dispose);
    for (final font in ['Maple Mono NF CN', fontPacks['serif']!.family]) {
      await _frame(tester, AnimeDetailPage(service: service, subject: _long), font: font);
      final title = find.descendant(of: find.byType(AnimeDetailHero), matching: find.text(_long.displayTitle));
      final paragraph = tester.renderObject<RenderParagraph>(title);
      expect(paragraph.maxLines, 3);
      final boxes = paragraph.getBoxesForSelection(TextSelection(baseOffset: 0, extentOffset: _long.displayTitle.length));
      expect(boxes.map((box) => box.top).toSet(), hasLength(3), reason: font);
      expect(paragraph.text.style!.fontSize, 18);
      expect(paragraph.text.style!.fontWeight, FontWeight.w600);
      final card = find.ancestor(of: find.text(_long.summary), matching: find.byType(CampusSurface)).first;
      expect(tester.getTopLeft(card).dy, lessThanOrEqualTo(380), reason: font);
      expect(tester.getSize(find.byType(AnimeCollectionCover)), const Size(108, 162));
      expect(find.text('番源').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('四处自动追加共用 1.5 屏阈值，整页过滤后保留原始游标，重试不重读首页', (tester) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(MaterialApp(home: Scaffold(
      body: SizedBox(height: 400, child: ListView(
        controller: controller, children: const [SizedBox(height: 1800)],
      )),
    )));
    final context = tester.element(find.byType(ListView));
    controller.jumpTo(798);
    expect(animeShouldAppend(context, controller), isFalse);
    controller.jumpTo(800);
    expect(animeShouldAppend(context, controller), isTrue);
    controller.jumpTo(802);
    expect(animeShouldAppend(context, controller), isTrue);
    final calls = <int>[];
    final gate = Completer<void>();
    final shelf = AnimeShelf<int>(
      run: (task) async {
        await task();
        return true;
      },
      read: (offset, limit) async {
        calls.add(offset);
        if (offset == 0) return (items: [1], nextOffset: 47, hasMore: true);
        await gate.future;
        if (calls.length == 2) throw StateError('模拟追加失败');
        return (items: [2], nextOffset: 48, hasMore: false);
      },
    );
    addTearDown(shelf.dispose);
    await shelf.reload();
    final pending = shelf.more();
    expect(await shelf.more(), isFalse);
    gate.complete();
    expect(await pending, isFalse);
    expect(shelf.failedAppend, isTrue);
    expect(shelf.items, [1]);
    expect(shelf.hasMore, isTrue);
    expect(await shelf.more(), isTrue);
    expect(shelf.failed, isFalse);
    expect(shelf.items, [1, 2]);
    expect(calls, [0, 47, 47]);
    final offsets = <int>[];
    final page = await readAnimeShelfPage<int>((start, count) async {
      offsets.add(start);
      return List.generate(count, (i) => start + i);
    }, 0, 2, matches: (item) => item >= 128);
    expect(offsets, [0, 128]);
    expect(page.items, [128, 129]);
    expect(page.nextOffset, 130);
    expect(page.hasMore, isTrue);
  });

  testWidgets('双字体与八个宽度守住星期触区、网格断点、放送卡等高和历史行高', (tester) async {
    addTearDown(tester.view.reset);
    await _fonts(tester);
    final service = AnimeService(workspace: FakeAnimeWorkspace());
    addTearDown(service.dispose);
    final days = PageController();
    addTearDown(days.dispose);
    final short = AnimeSubject(subjectId: 'local:2', title: '渡口', updatedAt: _date);
    for (final width in [320.0, 336.0, 359.0, 360.0, 600.0, 839.0, 840.0, 900.0]) {
      for (final scale in [1.0, 1.3]) {
        for (final font in ['Maple Mono NF CN', fontPacks['serif']!.family]) {
          final scene = '$width / $font / $scale';
          await _frame(tester, Scaffold(
            body: Column(children: [
              AnimeWeekStrip(
                controller: days, day: 1, today: _date, currentWeek: true, counts: const [12, 4, 0, 5, 6, 8, 1],
                watching: const {4}, onSelected: (_) {},
              ),
              for (final subject in [_long, short])
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: AnimeAiringCard(service: service, subject: subject),
                ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: AnimeHistoryRow(
                  progress: AnimeWatchProgress(
                    subjectId: _long.subjectId, subject: _long, episodeId: 'ep:main:5',
                    episodeNumber: 5, episodeTitle: '渡口的夜晚', positionMs: 723000, durationMs: 1440000, updatedAt: _date,
                  ),
                  source: '番源已移除', opening: false, selected: null,
                  onTap: () {}, onSelect: () {}, onDetail: () {}, onSources: () {}, onDelete: () {}, onDeleteSeries: () {},
                ),
              ),
            ]),
          ), width: width, scale: scale, font: font);
          final week = find.byType(AnimeWeekStrip);
          expect(find.text('12部'), findsOneWidget, reason: scene);
          final scroll = find.descendant(of: week, matching: find.byType(SingleChildScrollView));
          expect(scroll, width < 360 ? findsOneWidget : findsNothing, reason: scene);
          Rect? previous;
          for (var day = 1; day <= 7; day++) {
            final rect = tester.getRect(find.byKey(ValueKey('anime-day-$day')));
            expect(rect.width, greaterThanOrEqualTo(48), reason: scene);
            expect(rect.height, greaterThanOrEqualTo(48), reason: scene);
            if (previous != null) expect(rect.left, closeTo(previous.right, .001));
            previous = rect;
          }
          final context = tester.element(week);
          final posters = AnimePosterDensity.grid.gridDelegate(context, width);
          expect(posters.crossAxisCount, width >= 840 ? 6 : width >= 600 ? 5 : 3);
          final airing = animeAiringGrid(context, width);
          expect(airing.crossAxisCount, width >= 840 ? 2 : 1);
          final cards = find.byType(AnimeAiringCard);
          final height = tester.getSize(cards.first).height;
          expect(height, tester.getSize(cards.last).height);
          expect(height, airing.mainAxisExtent);
          if (scale == 1) expect(height, 132, reason: scene);
          final history = find.byType(AnimeHistoryRow);
          expect(tester.getSize(history).height, lessThanOrEqualTo(scale == 1 ? 120 : 148), reason: scene);
          expect(tester.getSize(find.byType(AnimeCollectionCover)), const Size(48, 72));
          expect(tester.getSize(find.byType(LinearProgressIndicator)).height, 4);
          expect(tester.takeException(), isNull, reason: scene);
        }
      }
    }
  });

  testWidgets('八套配色普通和高对比选中历史行的番源已移除对比度达标', (tester) async {
    addTearDown(tester.view.reset);
    for (final p in [...CampusPalette.values, ...CampusPalette.darkValues]) {
      for (final high in [false, true]) {
        await _frame(tester, MediaQuery(
          data: MediaQueryData(highContrast: high),
          child: CampusSurface(
            padding: EdgeInsets.zero,
            child: AnimeHistoryRow(
              progress: AnimeWatchProgress(
                subjectId: _long.subjectId, subject: _long, episodeId: 'ep:main:5', updatedAt: _date,
              ),
              source: '番源已移除', opening: false, selected: true,
              onTap: () {}, onSelect: () {}, onDetail: () {}, onSources: () {}, onDelete: () {}, onDeleteSeries: () {},
            ),
          ),
        ), palette: p);
        final label = find.text('番源已移除');
        final text = tester.renderObject<RenderParagraph>(label).text.style!.color!;
        final card = tester.widget<Material>(find.ancestor(of: label, matching: find.byType(Material)).first);
        final ink = tester.widget<Ink>(find.ancestor(of: label, matching: find.byType(Ink)).first);
        final fill = (ink.decoration! as BoxDecoration).color!;
        expect(fill, p.selectedFill);
        expect(card.color!.a, high ? 1 : .91);
        for (final base in [p.backgroundTop, p.backgroundBottom]) {
          final background = Color.alphaBlend(fill, Color.alphaBlend(card.color!, base));
          expect(_contrast(text, background), greaterThanOrEqualTo(4.5), reason: '${p.label} ${p.brightness} $high');
        }
      }
    }
  });

  testWidgets('八套配色实装分栏按压与静息、评分、进度、印章和健康胶囊达标', (tester) async {
    addTearDown(tester.view.reset);
    final service = AnimeService(workspace: _Workspace());
    addTearDown(service.dispose);
    const palettes = [...CampusPalette.values, ...CampusPalette.darkValues];
    expect(palettes, hasLength(8));
    for (final p in palettes) {
      final scene = '${p.label} ${p.brightness}';
      await _frame(tester, Scaffold(
        body: Column(children: [
          AnimeTabs<int>(values: const [0, 1], label: (i) => i == 0 ? '推荐' : '在看', selected: 0, onSelected: (_) {}),
          AnimeCollectionCover(subject: _long, width: 48, progress: .5),
          EndpointHealthPill(EndpointCandidateSnapshot(
            candidateId: 'a', label: '甲', host: '', status: EndpointHealthStatus.available,
            rttMs: 299, probedAt: DateTime.now().toUtc(),
          ), onTap: () {}),
        ]),
      ), palette: p);
      final tab = find.text('推荐');
      final background = tester.widget<ColoredBox>(
        find.descendant(of: find.byType(AnimeTabs<int>), matching: find.byType(ColoredBox)).first,
      ).color;
      final ink = tester.renderObject<RenderParagraph>(tab).text.style!.color!;
      expect(background, p.backgroundTop);
      expect(ink, p.copyWith(accent: p.navAccent).accentText);
      expect(_contrast(ink, background), greaterThanOrEqualTo(4.5), reason: scene);
      final press = await tester.startGesture(tester.getCenter(tab));
      await tester.pump(const Duration(milliseconds: 250));
      final highlight = Theme.of(tester.element(tab)).highlightColor;
      expect(_contrast(ink, Color.alphaBlend(highlight, background)), greaterThanOrEqualTo(4.5), reason: scene);
      // 弹层内 AnimeTabs 透出弹层表面（实底为 surface）时，静息与按压态同样须 ≥4.5:1。
      expect(_contrast(ink, p.surface), greaterThanOrEqualTo(4.5), reason: '$scene sheet rest');
      expect(_contrast(ink, Color.alphaBlend(highlight, p.surface)), greaterThanOrEqualTo(4.5), reason: '$scene sheet press');
      await press.up();
      await tester.pumpAndSettle();
      final progress = tester.widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator));
      final track = Color.alphaBlend(progress.backgroundColor!, Colors.white);
      expect(progress.color, CampusPalette.byId(p.id, brightness: Brightness.dark).navAccent);
      expect(_contrast(progress.color!, track), greaterThanOrEqualTo(3), reason: scene);
      final seal = find.byType(ToolboxCoverSeal);
      final decoration = tester.widget<DecoratedBox>(
        find.descendant(of: seal, matching: find.byType(DecoratedBox)).first,
      ).decoration as BoxDecoration;
      final glyph = tester.renderObject<RenderParagraph>(find.descendant(of: seal, matching: find.byType(RichText)));
      for (final color in decoration.gradient!.colors) {
        expect(_contrast(glyph.text.style!.color!, Color.alphaBlend(color, p.surface)), greaterThanOrEqualTo(4.5),
            reason: scene);
      }
      final health = find.byType(EndpointHealthPill);
      final latency = find.descendant(of: health, matching: find.textContaining(RegExp(r'\d+\s*ms')));
      expect(latency, findsOneWidget);
      void checkPill() {
        final box = find.ancestor(of: latency, matching: find.byType(DecoratedBox)).first;
        final fill = (tester.widget<DecoratedBox>(box).decoration as ShapeDecoration).color!;
        final label = tester.renderObject<RenderParagraph>(latency).text.style!.color!;
        expect(_contrast(label, fill), greaterThanOrEqualTo(4.5), reason: scene);
        expect(_contrast(p.tagColors[2], fill), greaterThanOrEqualTo(3), reason: scene);
      }
      checkPill();
      final touch = await tester.startGesture(tester.getCenter(health));
      await tester.pump(const Duration(milliseconds: 150));
      checkPill();
      await touch.up();
      await _frame(tester, Scaffold(body: AnimeFollowSheet(service: service, subject: _long)), palette: p);
      final score = find.text('8');
      final number = tester.renderObject<RenderParagraph>(score).text.style!.color!;
      final scoreBox = find.ancestor(of: score, matching: find.byType(DecoratedBox)).first;
      final fill = (tester.widget<DecoratedBox>(scoreBox).decoration as ShapeDecoration).color!;
      expect(number, Colors.white);
      expect(fill, p.accent);
      expect(_contrast(number, fill), greaterThanOrEqualTo(4.5), reason: scene);
      expect(tester.takeException(), isNull, reason: scene);
    }
  });

  test('真实线路取最快有效 RTT，299、300、901 毫秒按慢线阈值区分，十分钟整过期', () {
    final group = animeSourceSnapshot('demo', const [
      (id: '慢', health: AnimeRouteHealth.ok, rttMs: 901),
      (id: '临界', health: AnimeRouteHealth.ok, rttMs: 300),
      (id: '快', health: AnimeRouteHealth.ok, rttMs: 299),
      (id: '验证', health: AnimeRouteHealth.needVerify, rttMs: 1),
      (id: '超时', health: AnimeRouteHealth.timeout, rttMs: 10),
    ], _date);
    expect(group.scope, EndpointScope.animeSource);
    expect(group.currentCandidateId, isNull);
    expect(group.selectionRevision, 0);
    expect(group.selectionOrigin, EndpointSelectionOrigin.auto);
    expect(group.lastProbedAt, _date);
    expect(group.candidates.map((c) => c.isSlow), [true, true, false, false, false]);
    expect(group.candidates.map((c) => c.rttMs), [901, 300, 299, null, null]);
    expect(fastestAnimeSource(group)?.candidateId, '快');
    for (final candidate in group.candidates) {
      expect(candidate.probedAt, group.lastProbedAt);
      expect(candidate.isRecommended, isFalse);
      expect(candidate.isStale(_date.add(const Duration(minutes: 10, microseconds: -1))), isFalse);
      expect(candidate.isStale(_date.add(const Duration(minutes: 10))), isTrue);
    }
    final failed = animeSourceSnapshot('demo', const [
      (id: '拒绝', health: AnimeRouteHealth.restricted, rttMs: 3),
      (id: '失败', health: AnimeRouteHealth.unavailable, rttMs: 4),
      (id: '限流', health: AnimeRouteHealth.rateLimited, rttMs: 7),
    ], _date);
    expect(fastestAnimeSource(failed), isNull);
    expect(failed.candidates.every((candidate) => candidate.rttMs == null), isTrue);
    expect(failed.candidates.map((c) => c.status),
        [EndpointHealthStatus.blocked, EndpointHealthStatus.unreachable, EndpointHealthStatus.rateLimited]);
  });

  testWidgets('搜源返回前后均不将排队或搜索用时画作线路读数', (tester) async {
    addTearDown(tester.view.reset);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final service = AnimeService(workspace: _Workspace());
    addTearDown(service.dispose);
    await _frame(tester, const Scaffold(body: SizedBox()));
    final sheet = showAnimeSourceSheet(tester.element(find.byType(Scaffold)), service: service, subject: _long);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    final ms = find.textContaining(RegExp(r'\d+\s*ms'), findRichText: true);
    expect(ms, findsNothing);
    await tester.pumpAndSettle();
    expect(find.text('星河渡口'), findsOneWidget);
    expect(ms, findsNothing);
    expect(find.byType(EndpointHealthPill), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await sheet;
  });
}
