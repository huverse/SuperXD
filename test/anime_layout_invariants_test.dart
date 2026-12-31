import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/anime_maintenance_models.dart';
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_workspace_port.dart';
import 'package:superxd/theme/campus_background.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_motion.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_segmented.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/cinema/anime/anime_browse_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_discover_view.dart';
import 'package:superxd/toolbox/cinema/anime/anime_downloads_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_downloads_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_extensions_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_follow_view.dart';
import 'package:superxd/toolbox/cinema/anime/anime_history_view.dart';
import 'package:superxd/toolbox/cinema/anime/anime_routes.dart';
import 'package:superxd/toolbox/cinema/anime/anime_section_host.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_settings_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_settings_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_sync_bangumi_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_timeline_view.dart';
import 'package:superxd/toolbox/cinema/anime/anime_ui_kit.dart';
import 'package:superxd/toolbox/cinema/cinema_engine.dart';

import 'anime_ui_support.dart';
import 'form_layout_support.dart';
import 'text_fit_support.dart';

final _now = DateTime.utc(2026, 12, 24, 12);

class _FakeHost implements AnimeSectionHost {
  @override
  final ValueNotifier<bool> onlyDownloaded = ValueNotifier<bool>(false);

  @override
  void select(AnimeSection section) {}

  @override
  void setOnlyDownloaded(bool value) => onlyDownloaded.value = value;

  @override
  void setReplacement(Widget? bar) {}

  @override
  VoidCallback get switchToNormal => () {};

  void dispose() => onlyDownloaded.dispose();
}

class _FullPortsStore extends FakeAnimeWorkspace
    implements
        AnimeGatewayPort,
        CinemaModePrefStore,
        AnimeBrowsePort,
        AnimeDefaultsPort,
        AnimeExtensionsPort,
        AnimeDownloadsPort,
        AnimeTrackingPort {
  final defaults = <AnimeDefault<Object>, Object>{};
  final _downloads = StreamController<void>.broadcast();
  AnimeMaintenancePreferences maintenancePrefs = const AnimeMaintenancePreferences();
  bool hasHistory = false;
  bool emptyCalendar = false;

  @override
  bool get danDanConfigured => true;

  @override
  bool get autoBrowseAllowed => true;

  @override
  Future<CinemaStartupMode> loadStartupMode() async => CinemaStartupMode.anime;

  @override
  Future<void> saveStartupMode(CinemaStartupMode mode) async {}

  @override
  Future<void> saveLastMode(CinemaMode mode) async {}

  @override
  String? normalizeBangumiMirror(String raw) => raw.isEmpty || raw.startsWith('https://') ? raw : null;

  @override
  T currentDefault<T extends Object>(AnimeDefault<T> key) => (defaults[key] as T?) ?? key.initial;

  @override
  Future<void> saveDefault<T extends Object>(AnimeDefault<T> key, T value) async => defaults[key] = value;

  @override
  Future<List<AnimeExtensionItem>> installedSources() async => const [
    AnimeExtensionItem(id: 'src.one', name: '演示番源', enabled: true),
  ];

  @override
  Future<void> downloadsReady({bool retry = false}) async {}

  @override
  List<AnimeDownloadItem> get downloadTasks => const [];

  @override
  Stream<void> get downloadChanges => _downloads.stream;

  @override
  int get downloadUsedBytes => 0;

  @override
  Future<AnimeTrackingAccount?> trackingAccount() async => null;

  @override
  Future<List<AnimeWatchProgress>> listHistory({String keyword = '', int offset = 0, int limit = 50}) async {
    if (!hasHistory || offset > 0) return const [];
    final subject = AnimeSubject(
      subjectId: 'bgm:101',
      bangumiId: 101,
      title: '星海纪行',
      updatedAt: _now,
    );
    return [
      AnimeWatchProgress(
        subject: subject,
        subjectId: subject.subjectId,
        updatedAt: _now,
        lastPlayedAt: _now,
        episodeId: 'ep:1',
        episodeTitle: '第 1 话',
        episodeNumber: 1,
        sourceId: 'src.one',
        roadKey: 'road:0',
        positionMs: 120000,
        durationMs: 1440000,
      ),
    ];
  }

  @override
  Future<AnimeSubjectsPage> discover({
    String? tag,
    int offset = 0,
    bool refresh = false,
    bool ranked = false,
    bool userInitiated = true,
    AnimeCatalogSource? source,
    Future<void>? cancel,
  }) async => AnimeSubjectsPage(
    items: [
      for (var i = 1; i <= 6; i++)
        AnimeSubject(
          subjectId: 'bgm:${ranked ? 200 + i : i}',
          bangumiId: ranked ? 200 + i : i,
          title: '星轨纪元 $i',
          updatedAt: _now,
          ratingScore: 8.6,
          votes: 120,
        ),
    ],
    hasMore: false,
    nextOffset: 6,
    source: AnimeCatalogSource.next,
  );

  @override
  Future<AnimeSubjectsPage> searchSubjects(
    String query, {
    int offset = 0,
    bool refresh = false,
    AnimeBangumiSearchQuery? structured,
    Future<void>? cancel,
  }) async => AnimeSubjectsPage(
    items: [
      for (var i = 1; i <= 6; i++)
        AnimeSubject(
          subjectId: 'bgm:${300 + i}',
          bangumiId: 300 + i,
          title: '新番测试 $i',
          updatedAt: _now,
          ratingScore: 8.2,
          votes: 80,
        ),
    ],
    hasMore: false,
    nextOffset: 6,
  );

  @override
  Future<AnimeCatalogCalendar<AnimeSubject>> calendar({
    int? year,
    int? quarter,
    bool refresh = false,
    bool userInitiated = true,
    Future<void>? cancel,
  }) async => AnimeCatalogCalendar<AnimeSubject>(
    {for (var day = 1; day <= 7; day++) day: const <AnimeSubject>[]},
    source: AnimeCatalogSource.next,
  );

  @override
  Future<void> close() async {
    await _downloads.close();
  }

  AnimeService createService() => AnimeService(
    workspace: this,
    modePrefStore: this,
    bindUi: (_) => AnimeUiPorts(
      browse: this,
      defaults: this,
      extensions: this,
      downloads: this,
      tracking: this,
      maintenance: AnimeMaintenancePort(
        load: () async => maintenancePrefs,
        save: (value) async => maintenancePrefs = value,
      ),
    ),
  );
}

Future<void> _pumpViewport(
  WidgetTester tester,
  Widget home, {
  required Size size,
  double scale = 1.0,
  bool dark = false,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: campusTheme(palette: dark ? CampusPalette.darkValues.first : CampusPalette.values.first),
      themeAnimationDuration: Duration.zero,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      home: home,
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  group('Swarm 3.0 RenderBox geometry & layout invariants', () {
    testWidgets('G1 顶栏圆形按钮视觉尺寸精确 44dp、按钮间距 ≥8dp、右边距 ≥14dp 且模式胶囊同高', (tester) async {
      for (final (size, scale) in const [
        (Size(320, 700), 1.0),
        (Size(392, 852), 1.0),
        (Size(392, 852), 1.3),
        (Size(840, 900), 1.0),
      ]) {
        final store = _FullPortsStore()..hasHistory = true;
        final service = store.createService();
        final host = _FakeHost();
        try {
          await _pumpViewport(
            tester,
            AnimeDiscoverView(service: service, host: host, onShowWatching: () {}, now: _now),
            size: size,
            scale: scale,
            dark: size.width == 392,
          );

          final buttons = find.descendant(
            of: find.byType(CampusModuleBar),
            matching: find.byType(CampusGlassCircleButton),
          );
          expect(buttons, findsNWidgets(2), reason: 'Discover bar actions at $size@$scale');

          final hitRects = [for (var i = 0; i < 2; i++) tester.getRect(buttons.at(i))];
          final visualRects = [
            for (var i = 0; i < 2; i++)
              tester.getRect(find.descendant(of: buttons.at(i), matching: find.byType(CampusGlassButtonSurface))),
          ];
          for (final (idx, rect) in visualRects.indexed) {
            expect(hitRects[idx].width, greaterThanOrEqualTo(48.0), reason: 'button#$idx touch target width at $size@$scale');
            expect(hitRects[idx].height, greaterThanOrEqualTo(48.0), reason: 'button#$idx touch target height at $size@$scale');
            expect(rect.width, closeTo(44.0, 0.5), reason: 'button#$idx painted circle width at $size@$scale');
            expect(rect.height, closeTo(44.0, 0.5), reason: 'button#$idx painted circle height at $size@$scale');
          }
          expect(
            visualRects[1].left - visualRects[0].right,
            greaterThanOrEqualTo(7.9),
            reason: 'painted circle gap at $size@$scale',
          );
          expect(
            size.width - visualRects.last.right,
            greaterThanOrEqualTo(13.9),
            reason: 'trailing painted margin at $size@$scale',
          );

          final pillSurface = find.descendant(
            of: find.byType(CampusModeTitle),
            matching: find.byType(CampusGlassButtonSurface),
          );
          expect(pillSurface, findsOneWidget);
          final pillRect = tester.getRect(pillSurface);
          expect(
            pillRect.height,
            greaterThanOrEqualTo(43.5),
            reason: 'mode pill painted height at $size@$scale',
          );
          if (scale == 1.0) {
            expect(
              (pillRect.height - visualRects.first.height).abs(),
              lessThanOrEqualTo(1.5),
              reason: 'mode pill should match 44dp painted circle height at $size@1.0',
            );
          }

          expect(tester.takeException(), isNull);
          expect(
            scanTexts(tester).where((issue) => issue.kind.startsWith('clip-') || issue.kind == 'parent-clip'),
            isEmpty,
            reason: 'no text clipping in top bar at $size@$scale',
          );
        } finally {
          await tester.pumpWidget(const SizedBox.shrink());
          host.dispose();
          await service.close();
        }
      }
    });

    testWidgets('G2 设置页单行与双行项的状态文字与右侧展开箭头垂直居中偏差 ≤1.5dp', (tester) async {
      for (final (size, scale) in const [
        (Size(320, 700), 1.0),
        (Size(392, 852), 1.0),
        (Size(392, 852), 1.3),
        (Size(840, 900), 1.0),
      ]) {
        final store = _FullPortsStore();
        final service = store.createService();
        try {
          for (final (section, expectedRows) in const [
            (AnimeSettingsSection.browse, [('追番排序', '最近更新'), ('推荐海报密度', '标准')]),
            (AnimeSettingsSection.network, [('访问方式', '自动'), ('公共目录镜像', '自动回退')]),
            (AnimeSettingsSection.player, [('默认倍速', '1×'), ('默认画面比例', '自动'), ('长按倍速', '2×')]),
          ]) {
            await _pumpViewport(
              tester,
              AnimeSettingsPage(service: service, initialSection: section),
              size: size,
              scale: scale,
              dark: scale == 1.0,
            );

            for (final (title, statusText) in expectedRows) {
              final rowFinder = find.ancestor(
                of: find.text(title),
                matching: find.byType(CampusSettingRow),
              );
              expect(rowFinder, findsOneWidget, reason: '$section -> $title at $size@$scale');

              final statusFinder = find.descendant(of: rowFinder, matching: find.text(statusText));
              final arrow = title == '公共目录镜像' ? CampusIcons.next : CampusIcons.expand;
              final chevronFinder = find.descendant(
                of: rowFinder,
                matching: find.byWidgetPredicate((w) => w is CampusIcon && w.icon == arrow),
              );
              expect(statusFinder, findsOneWidget, reason: '$section -> $title status "$statusText" at $size@$scale');
              expect(chevronFinder, findsOneWidget, reason: '$section -> $title chevron at $size@$scale');

              final titleRect = tester.getRect(find.text(title));
              final statusRect = tester.getRect(statusFinder);
              final chevronRect = tester.getRect(chevronFinder);
              if (size.width >= 392 && scale == 1.0) {
                expect(
                  statusRect.left,
                  greaterThan(titleRect.left + 40),
                  reason: '$section -> $title status "$statusText" must stay inline at $size@1.0',
                );
              }
              // 状态短词在同一行右侧时，与右侧箭头必须严格垂直居中对齐。
              if (statusRect.left > titleRect.left + 40) {
                expect(
                  (statusRect.center.dy - chevronRect.center.dy).abs(),
                  lessThanOrEqualTo(1.5),
                  reason:
                      '$section -> $title ($statusText) centerY=${statusRect.center.dy} vs chevron=${chevronRect.center.dy} at $size@$scale',
                );
              }
            }

            expect(tester.takeException(), isNull);
            expect(
              scanTexts(tester).where((issue) => issue.kind.startsWith('clip-') || issue.kind == 'parent-clip'),
              isEmpty,
              reason: '$section text clipping at $size@$scale',
            );
          }
        } finally {
          await tester.pumpWidget(const SizedBox.shrink());
          await service.close();
        }
      }
    });

    testWidgets('G3 推荐页横向滑动中途（page≈0.5）顶部分类筛选条绝不跨页重叠或溢出绘制', (tester) async {
      for (final size in const [Size(320, 700), Size(392, 852)]) {
        final store = _FullPortsStore();
        final service = store.createService();
        final host = _FakeHost();
        try {
          await _pumpViewport(
            tester,
            AnimeDiscoverView(service: service, host: host, onShowWatching: () {}, now: _now),
            size: size,
            dark: true,
          );

          final pageView = find.byType(PageView);
          expect(pageView, findsOneWidget);
          final start = tester.getCenter(pageView);
          final gesture = await tester.startGesture(start);
          // 分步拖到半页位置并停住，模拟用户手指滑动到相邻分栏交界处的帧。
          for (var step = 0; step < 6; step++) {
            await gesture.moveBy(Offset(-size.width * 0.08, 0));
            await tester.pump();
          }

          final strips = find.byType(AnimeEdgeStrip);
          expect(strips.evaluate().length, greaterThanOrEqualTo(2), reason: 'two adjacent pages visible mid-swipe at $size');

          final stripRects = <Rect>[];
          for (var i = 0; i < strips.evaluate().length; i++) {
            final strip = strips.at(i);
            final clipFinder = find.descendant(
              of: strip,
              matching: find.byWidgetPredicate((w) => w is ClipRect && w.clipBehavior == Clip.hardEdge),
            );
            expect(clipFinder, findsOneWidget, reason: 'AnimeEdgeStrip#$i must hard-clip at $size');
            stripRects.add(tester.getRect(clipFinder));
          }
          stripRects.sort((a, b) => a.left.compareTo(b.left));
          for (var i = 0; i + 1 < stripRects.length; i++) {
            expect(
              stripRects[i].right,
              lessThanOrEqualTo(stripRects[i + 1].left + 0.5),
              reason: 'Adjacent AnimeEdgeStrip clip rects overlapped mid-swipe at $size: $stripRects',
            );
          }

          await gesture.up();
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
        } finally {
          await tester.pumpWidget(const SizedBox.shrink());
          host.dispose();
          await service.close();
        }
      }
    });

    testWidgets('推荐双模式条不随分栏滑动，关闭模式保留已访问分栏及滚动位置', (tester) async {
      await loadCampusFonts(tester);
      final store = _FullPortsStore();
      final service = store.createService();
      final host = _FakeHost();
      try {
        expect(await service.load(), isTrue);
        expect(await service.setIncognito(true), isTrue);
        service.setOnlyDownloaded(true);
        await _pumpViewport(
          tester,
          AnimeDiscoverView(service: service, host: host, onShowWatching: () {}, now: _now),
          size: const Size(320, 480),
          scale: 1.3,
        );
        final pill = find.byKey(const ValueKey('anime-mode-无痕模式'));
        final strip = tester.getRect(pill);
        final pages = find.byType(PageView);
        final controller = tester.widget<PageView>(pages).controller!;
        expect(strip.bottom, lessThanOrEqualTo(tester.getTopLeft(find.text('热门趋势')).dy));
        expect(find.descendant(of: find.byType(CampusSlideScope), matching: pill), findsNothing);
        final gesture = await tester.startGesture(tester.getCenter(pages));
        for (var i = 0; i < 8; i++) {
          await gesture.moveBy(const Offset(-30, 0));
          await tester.pump(const Duration(milliseconds: 16));
          expect(tester.getRect(pill), strip);
        }
        expect(controller.page, inExclusiveRange(0.5, 1));
        await gesture.up();
        await tester.pumpAndSettle();
        expect(controller.page, 1);
        final list = find.descendant(
          of: pages,
          matching: find.byWidgetPredicate((w) => w is CustomScrollView && w.scrollDirection == Axis.vertical),
        ).hitTestable();
        final scroll = tester.widget<CustomScrollView>(list).controller!;
        await tester.drag(list, const Offset(0, -85));
        await tester.pumpAndSettle();
        final before = scroll.offset;
        expect(before, greaterThan(0));
        expect(tester.getRect(pill), strip);
        await tester.tap(find.byTooltip('关闭无痕模式'));
        await tester.pumpAndSettle();
        expect(pill, findsNothing);
        expect(find.byKey(const ValueKey('anime-mode-仅限已下载')), findsOneWidget);
        expect(controller.page, 1);
        expect(tester.widget<CustomScrollView>(list).controller, same(scroll));
        expect(scroll.offset, before);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        host.dispose();
        await service.close();
      }
    });

    testWidgets('G4 所有设置二级页均不存在零交互空洞页，旧 picture 入口自动落到完整的播放页', (tester) async {
      final store = _FullPortsStore();
      final service = store.createService();
      try {
        for (final section in [...AnimeRoutes.settingsSections, AnimeSettingsSection.picture]) {
          await _pumpViewport(
            tester,
            AnimeSettingsPage(service: service, initialSection: section),
            size: const Size(392, 852),
            dark: true,
          );

          final interactive = find.byWidgetPredicate(
            (w) =>
                (w is InkWell && w.onTap != null) ||
                (w is Switch && w.onChanged != null) ||
                (w is Slider && w.onChanged != null) ||
                (w is CampusSegmented && w.onSelected != null),
          );
          expect(
            interactive.evaluate().length,
            greaterThanOrEqualTo(2),
            reason: 'Settings section $section must have >=2 interactive controls (no hollow info-only page)',
          );

          if (section == AnimeSettingsSection.player || section == AnimeSettingsSection.picture) {
            expect(find.text('播放'), findsOneWidget);
            expect(find.text('画面'), findsOneWidget);
            expect(find.text('手势'), findsOneWidget);
            expect(find.text('默认倍速'), findsOneWidget);
            expect(find.text('默认画面比例'), findsOneWidget);
            expect(find.text('长按倍速'), findsOneWidget);
            if (cinemaSupportsMpv) {
              expect(find.text('默认播放内核'), findsOneWidget);
              expect(find.text('Anime4K 默认档位'), findsOneWidget);
            }
          }
          expect(tester.takeException(), isNull);
        }
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await service.close();
      }
    });

    testWidgets('G5 历史/追番/时间表/下载空态绝不渲染与底栏或顶栏重复的冗余引导卡片', (tester) async {
      final store = _FullPortsStore()
        ..hasHistory = false
        ..emptyCalendar = true;
      final service = store.createService();
      final host = _FakeHost();
      try {
        // 1. 历史空态：无「去发现新番」卡，隐藏「全部/在线/离线」分段条与置灰的「选择」圆钮。
        await _pumpViewport(
          tester,
          AnimeHistoryView(service: service, host: host),
          size: const Size(392, 852),
          dark: true,
        );
        expect(find.text('还没有观看记录'), findsOneWidget);
        expect(find.text('去发现新番'), findsNothing);
        expect(find.byTooltip('搜索历史'), findsNothing);
        expect(find.byTooltip('历史操作'), findsOneWidget);
        expect(find.byType(CampusSegmented<AnimeHistoryScope>), findsNothing);
        expect(
          find.descendant(
            of: find.byType(CampusModuleBar),
            matching: find.byWidgetPredicate((w) => w is CampusGlassCircleButton && w.label == '选择'),
          ),
          findsNothing,
        );

        // 2. 追番空态：无「去发现新番」/「手动添加」大卡，仅保留单一紧凑「同步 Bangumi」。
        await _pumpViewport(
          tester,
          AnimeFollowView(service: service, host: host),
          size: const Size(392, 852),
          dark: true,
        );
        expect(find.text('去发现新番'), findsNothing);
        expect(find.text('手动添加'), findsNothing);
        expect(find.text('同步 Bangumi'), findsOneWidget);

        // 3. 时间表空态：无冗余「回到今天」按钮。
        await _pumpViewport(
          tester,
          AnimeTimelineView(service: service, host: host, onShowWatching: () {}, now: _now),
          size: const Size(392, 852),
          dark: true,
        );
        expect(find.text('回到今天'), findsNothing);

        // 4. 下载空态：无冗余「去找番」按钮。
        await _pumpViewport(
          tester,
          AnimeDownloadsPage(service: service),
          size: const Size(392, 852),
          dark: true,
        );
        expect(find.text('去找番'), findsNothing);

        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        host.dispose();
        await service.close();
      }
    });

    testWidgets('G6 横向翻页中途 CampusSlideScope 实时同步云雾底缘渐隐，右页不留竖直硬切口', (tester) async {
      final store = _FullPortsStore();
      final service = store.createService();
      final host = _FakeHost();
      final boundaryKey = GlobalKey();
      const size = Size(392, 852);
      try {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = size;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          RepaintBoundary(
            key: boundaryKey,
            child: MaterialApp(
              theme: campusTheme(palette: CampusPalette.darkValues.first),
              themeAnimationDuration: Duration.zero,
              builder: (context, child) => CampusAtmosphere(
                phase: 0.25,
                child: MediaQuery(
                  data: MediaQuery.of(context).copyWith(
                    padding: const EdgeInsets.only(bottom: 92),
                    viewPadding: const EdgeInsets.only(bottom: 92),
                  ),
                  child: child!,
                ),
              ),
              home: AnimeDiscoverView(service: service, host: host, onShowWatching: () {}, now: _now),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final pageView = find.byType(PageView);
        final fadeCtx = tester.element(find.byType(CampusScrollFade).first);
        final motion = CampusSlideMotion.maybeOf(fadeCtx);
        expect(motion, isNotNull, reason: 'PageView descendants must receive CampusSlideMotion');
        var ticks = 0;
        void onTick() => ticks++;
        motion!.addListener(onTick);
        addTearDown(() => motion.removeListener(onTick));

        // 模拟真机先小幅拖出 30dp（曾把云雾窄带宽度冻结在这里），再继续拖到 0.5 页。
        final gesture = await tester.startGesture(tester.getCenter(pageView));
        await gesture.moveBy(const Offset(-24, 0));
        await tester.pump();
        await gesture.moveBy(const Offset(-26, 0));
        await tester.pump();
        for (var i = 0; i < 8; i++) {
          await gesture.moveBy(const Offset(-20, 0));
          await tester.pump();
        }
        expect(ticks, greaterThan(0), reason: 'CampusSlideMotion must fire during horizontal PageView swipe');

        // 逐像素验证右页首个骨架卡片底缘渐隐带内不存在 30dp 处的竖直切口阶跃。
        final bytes = await tester.runAsync(() async {
          final boundary = boundaryKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
          final image = await boundary.toImage(pixelRatio: 1.0);
          final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
          image.dispose();
          return data!;
        });
        final strips = find.byType(AnimeEdgeStrip);
        final stripRects = [for (var i = 0; i < strips.evaluate().length; i++) tester.getRect(strips.at(i))]
          ..sort((a, b) => a.left.compareTo(b.left));
        expect(stripRects.length, greaterThanOrEqualTo(2));
        final rightPageLeft = stripRects[1].left.round();
        // 第一张右页卡片起点约为 rightPageLeft + 16（页面左留白），宽约 110dp；取其内部 [left+22 .. left+100] 横向扫描线。
        final scanY = size.height.round() - 24;
        final xStart = (rightPageLeft + 22).clamp(0, size.width.round() - 2);
        final xEnd = (rightPageLeft + 100).clamp(xStart + 2, size.width.round() - 2);
        var maxStep = 0;
        for (var x = xStart; x < xEnd; x++) {
          final i0 = (scanY * size.width.round() + x) * 4;
          final i1 = (scanY * size.width.round() + x + 1) * 4;
          final diff =
              (bytes!.getUint8(i0) - bytes.getUint8(i1)).abs() +
              (bytes.getUint8(i0 + 1) - bytes.getUint8(i1 + 1)).abs() +
              (bytes.getUint8(i0 + 2) - bytes.getUint8(i1 + 2)).abs();
          if (diff > maxStep) maxStep = diff;
        }
        expect(
          maxStep,
          lessThanOrEqualTo(12),
          reason: 'Incoming page bottom fade strip had a sharp vertical cut (maxStep=$maxStep at y=$scanY, x=$xStart..$xEnd)',
        );

        await gesture.up();
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // 静态契约守护：动漫目录下凡使用横向 PageView 的文件，均须接入 CampusSlideScope。
        final animeDir = Directory('lib/toolbox/cinema/anime');
        final missingSlideScope = <String>[];
        for (final entity in animeDir.listSync(recursive: true).whereType<File>()) {
          if (!entity.path.endsWith('.dart')) continue;
          final source = entity.readAsStringSync();
          if (source.contains('PageView(') || source.contains('PageView.builder(')) {
            if (!source.contains('CampusSlideScope(')) missingSlideScope.add(entity.path);
          }
        }
        expect(missingSlideScope, isEmpty, reason: 'Anime PageView files missing CampusSlideScope: $missingSlideScope');
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        host.dispose();
        await service.close();
      }
    });
  });
}
