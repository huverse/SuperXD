import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ShaderMaskLayer;
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart' as liquid;

import 'package:superxd/theme/campus_glass_blend.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_glass_material.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_glass_surface.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_probe.dart';
import 'package:superxd/theme/campus_glass_tier.dart';
import 'package:superxd/theme/campus_light_glass.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/glass_panel.dart';
import 'package:superxd/theme/scroll_anchor.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/theme/campus_segmented.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/page/licenses_page.dart';
import 'package:superxd/theme/campus_background.dart';
import 'package:superxd/theme/campus_motion.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_surface.dart';

// 玻璃的背景采样整块绘制或不画：显隐期间玻璃之上不得有半透明的 Opacity 或 FadeTransition，否则玻璃到最后才突然出现。
void expectGlassUnfaded(Finder glass) {
  expect(glass, findsWidgets);
  for (final element in glass.evaluate()) {
    element.visitAncestorElements((ancestor) {
      final widget = ancestor.widget;
      if (widget is Opacity) expect(widget.opacity, 1);
      if (widget is FadeTransition) expect(widget.opacity.value, 1);
      return true;
    });
  }
}

// 实色面板没有玻璃，仍须随进度淡入：返回其上最小的不透明度。
double fadedOpacity(Finder panel) {
  var opacity = 1.0;
  panel.evaluate().single.visitAncestorElements((ancestor) {
    final widget = ancestor.widget;
    if (widget is Opacity) opacity = math.min(opacity, widget.opacity);
    if (widget is FadeTransition) opacity = math.min(opacity, widget.opacity.value);
    return true;
  });
  return opacity;
}

void main() {
  test('暖灰背景最坏明度下正文辅助与按钮对比度合格', () {
    double contrast(Color left, Color right) {
      final a = left.computeLuminance(), b = right.computeLuminance();
      return (a > b ? a + .05 : b + .05) / (a > b ? b + .05 : a + .05);
    }

    for (final background in [
      CampusPalette.values.first.backgroundTop,
      CampusPalette.values.first.backgroundBottom,
      CampusPalette.values.first.surface,
      CampusPalette.values.first.surfaceSelected,
      CampusPalette.values.first.glassFallback,
    ]) {
      expect(
        contrast(CampusPalette.values.first.onSurface, background),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        contrast(CampusPalette.values.first.onSurfaceVariant, background),
        greaterThanOrEqualTo(4.5),
      );
    }
    expect(
      contrast(CampusPalette.values.first.primary, CampusPalette.values.first.onPrimary),
      greaterThanOrEqualTo(4.5),
    );
  });
  testWidgets('背景单层循环在减少动画和后台停帧，固定相位可验收', (tester) async {
    Widget host({bool reduced = false, double? phase}) => MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(disableAnimations: reduced),
        child: CampusMotion(
          child: CampusAtmosphere(
            phase: phase,
            child: const Scaffold(body: Text('页面')),
          ),
        ),
      ),
    );
    // 云雾按定时器一拍一拍地走（见 campus_background.dart 的 _ticking 与 campus_motion.dart 的 campusDecorTick），流动与否看进度变没变。
    Future<bool> flowing() async {
      final progress = (tester.widget<CustomPaint>(find.byWidgetPredicate((widget) => widget is CustomPaint && widget.painter is AtmospherePainter)).painter! as AtmospherePainter).progress;
      final before = progress.value;
      await tester.pump(const Duration(milliseconds: 200));
      return progress.value != before;
    }
    await tester.pumpWidget(host());
    expect(await flowing(), isTrue);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    expect(tester.binding.hasScheduledFrame, isFalse);
    expect(await flowing(), isFalse);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(await flowing(), isTrue);
    await tester.pumpWidget(host(reduced: true));
    await tester.pump();
    expect(tester.binding.hasScheduledFrame, isFalse);
    expect(await flowing(), isFalse);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(host(phase: .5));
    await tester.pumpAndSettle();
    expect(tester.binding.hasScheduledFrame, isFalse);
  });
  testWidgets('许可页精确两行署名并保留多个包及原始许可正文', (tester) async {
    final entry = LicenseEntryWithLineBreaks([
      'flutter-test-package',
      'second-package',
    ], 'Copyright Test Owner\n\nFull original license content.');
    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        home: CampusLicensesPage(licenses: Stream.value(entry)),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Powered&Design By Galaxyous'), findsOneWidget);
    expect(find.text('基于Flutter框架'), findsOneWidget);
    expect(find.text('Powered by Flutter'), findsNothing);
    expect(find.text('second-package'), findsOneWidget);
    await tester.tap(find.text('flutter-test-package'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Copyright Test Owner'), findsOneWidget);
    expect(
      find.textContaining('Full original license content.'),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('细磨砂卡在窄屏大字号保持可点击且不添加背景滤镜', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    var clicked = false;
    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        home: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(1.4)),
          child: Scaffold(
            body: CampusSurface(
              onTap: () => clicked = true,
              child: const Text('完整课程名称与成绩信息，不折射业务文字'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.textContaining('完整课程名称'));
    expect(clicked, isTrue);
    expect(find.byType(BackdropFilter), findsNothing);
    expect(tester.takeException(), isNull);
  });
  test('玻璃档位：无障碍实色，简化与未就绪磨砂，自动跟随实测，满档异常退出后降为标准', () {
    CampusGlassTier tier(
      CampusGlassMode mode, {
      liquid.GlassQuality? adaptive,
      bool capped = false,
      bool ready = true,
      bool accessible = false,
    }) => resolveCampusGlassTier(
      mode: mode,
      adaptive: adaptive,
      capped: capped,
      ready: ready,
      accessible: accessible,
    );
    for (final mode in CampusGlassMode.values) {
      expect(tier(mode, accessible: true), CampusGlassTier.solid);
      expect(tier(mode, ready: false), mode == CampusGlassMode.off ? CampusGlassTier.solid : CampusGlassTier.minimal);
    }
    // 关闭：无论实测、限档还是没就绪都是实色，不做任何模糊（11-16 加）。
    for (final adaptive in [null, ...liquid.GlassQuality.values]) {
      expect(tier(CampusGlassMode.off, adaptive: adaptive), CampusGlassTier.solid);
      expect(tier(CampusGlassMode.off, adaptive: adaptive, capped: true), CampusGlassTier.solid);
    }
    expect(tier(CampusGlassMode.reduced), CampusGlassTier.minimal);
    expect(tier(CampusGlassMode.full, adaptive: liquid.GlassQuality.minimal), CampusGlassTier.full);
    // 只有完整与简化两档：库报标准也画磨砂，限档限到磨砂。
    expect(tier(CampusGlassMode.full, capped: true), CampusGlassTier.minimal);
    expect(tier(CampusGlassMode.auto), CampusGlassTier.full);
    expect(tier(CampusGlassMode.auto, adaptive: liquid.GlassQuality.premium), CampusGlassTier.full);
    expect(tier(CampusGlassMode.auto, adaptive: liquid.GlassQuality.standard), CampusGlassTier.minimal);
    expect(tier(CampusGlassMode.auto, adaptive: liquid.GlassQuality.minimal), CampusGlassTier.minimal);
    expect(tier(CampusGlassMode.auto, adaptive: liquid.GlassQuality.premium, capped: true), CampusGlassTier.minimal);
    expect(tier(CampusGlassMode.auto, adaptive: liquid.GlassQuality.minimal, capped: true), CampusGlassTier.minimal);
  });
  // 显示自检（11-16 用户 OPPO 简化档底栏整块画黑）：稳定 2 秒后截一下，整块近乎纯黑才报画坏；正常的同一档位本进程不再截，弹窗开着、不在前台时不截。
  testWidgets('玻璃显示自检：整块近乎纯黑才报画坏，正常的不再截，弹窗开着不截', (tester) async {
    debugResetCampusGlassProbe();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final areas = <Rect>[];
    var dark = .99;
    campusGlassProbe = (area) async {
      areas.add(area);
      return dark;
    };
    addTearDown(() => campusGlassProbe = null);
    final broken = <CampusGlassTier>[];
    final subscription = campusGlassBroken.stream.listen(broken.add);
    addTearDown(subscription.cancel);
    Widget bar(CampusGlassTier tier) => MediaQuery(
      data: const MediaQueryData(devicePixelRatio: 3),
      child: Align(alignment: Alignment.bottomCenter, child: CampusGlassProbe(tier: tier, child: const SizedBox(width: 300, height: 64))),
    );
    await tester.pumpWidget(bar(CampusGlassTier.minimal));
    await tester.pump(const Duration(seconds: 1));
    expect(areas, isEmpty, reason: '换档后先等过渡走完');
    await tester.pump(const Duration(seconds: 1));
    expect(areas.single.size, const Size(900, 192), reason: '按物理像素截');
    expect(broken, [CampusGlassTier.minimal]);
    dark = .2;
    await tester.pumpWidget(bar(CampusGlassTier.full));
    await tester.pump(campusGlassProbeDelay);
    expect(broken, [CampusGlassTier.minimal], reason: '有图标与文字的正常栏远到不了阈值');
    await tester.pumpWidget(bar(CampusGlassTier.minimal));
    await tester.pump(campusGlassProbeDelay);
    expect(areas, hasLength(3), reason: '画坏过的档位改回来时再截一次');
    await tester.pumpWidget(bar(CampusGlassTier.full));
    await tester.pump(campusGlassProbeDelay);
    expect(areas, hasLength(3), reason: '截过且正常的档位本进程不再截');
    await tester.pumpWidget(bar(CampusGlassTier.solid));
    debugResetCampusGlassProbe();
    campusOverlayDepth.value = 1;
    addTearDown(() => campusOverlayDepth.value = 0);
    await tester.pumpWidget(bar(CampusGlassTier.full));
    await tester.pump(campusGlassProbeDelay);
    expect(areas, hasLength(3), reason: '弹窗开着时栏是实色，不截');
    await tester.pumpWidget(const SizedBox());
  });
  // 冷启动时开屏画作盖着、下面的应用不画（TickerMode 关，见 page/painting_splash.dart）：截到的是画作，要等栏露出来再从头计 2 秒。
  testWidgets('玻璃显示自检：栏没露出来（TickerMode 关）时不计时，露出来后再等满 2 秒才截', (tester) async {
    debugResetCampusGlassProbe();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final areas = <Rect>[];
    campusGlassProbe = (area) async {
      areas.add(area);
      return .2;
    };
    addTearDown(() => campusGlassProbe = null);
    Widget bar(bool shown) => TickerMode(
      enabled: shown,
      child: Align(alignment: Alignment.bottomCenter, child: CampusGlassProbe(tier: CampusGlassTier.full, child: const SizedBox(width: 300, height: 64))),
    );
    await tester.pumpWidget(bar(false));
    await tester.pump(campusGlassProbeDelay * 2);
    expect(areas, isEmpty, reason: '盖着时不截');
    await tester.pumpWidget(bar(true));
    await tester.pump(campusGlassProbeDelay - const Duration(milliseconds: 100));
    expect(areas, isEmpty, reason: '露出来后从头计');
    await tester.pump(const Duration(milliseconds: 200));
    expect(areas, hasLength(1));
    await tester.pumpWidget(const SizedBox());
  });
  // 自动档运行中降档按屏幕刷新率算预算：120Hz 是 8ms（最慢 5% 超过 12ms 降），60Hz 仍是库默认的 16ms。
  test('自动档的帧预算跟屏幕刷新率走', () {
    expect([campusGlassBudgetMs(60), campusGlassBudgetMs(59.94), campusGlassBudgetMs(90), campusGlassBudgetMs(120), campusGlassBudgetMs(0)], [16, 16, 11, 8, 16]);
  });
  testWidgets('自动档按这块屏的刷新率交给库', (tester) async {
    addTearDown(tester.view.display.resetRefreshRate);
    for (final (rate, budget) in const [(120.0, 8), (60.0, 16)]) {
      tester.view.display.refreshRate = rate;
      await tester.pumpWidget(CampusGlassScope.wrap(mode: CampusGlassMode.auto, capped: false, child: const SizedBox()));
      expect(tester.widget<liquid.GlassAdaptiveScope>(find.byType(liquid.GlassAdaptiveScope)).targetFrameMs, budget);
    }
  });
  test('鸿蒙沉浸光感材质：满档含高斯雾化、微面光与 4 段边缘流光，简化档轻量单边，八套配色合成文字对比度不低于 4.5:1', () {
    double contrast(Color left, Color right) {
      final a = left.computeLuminance(), b = right.computeLuminance();
      return (a > b ? a + .05 : b + .05) / (a > b ? b + .05 : a + .05);
    }

    for (final palette in [...CampusPalette.values, ...CampusPalette.darkValues]) {
      for (final role in CampusGlassRole.values) {
        final full = campusLightGlassSpec(palette, role, CampusGlassTier.full);
        final minimal = campusLightGlassSpec(palette, role, CampusGlassTier.minimal);
        expect(full.blur, greaterThan(minimal.blur));
        expect(full.sheen, isNotNull);
        expect(full.rimFlow, isNotNull);
        expect(full.rimSolid, isNull);
        expect(minimal.sheen, isNull);
        expect(minimal.rimFlow, isNull);
        expect(minimal.rimSolid, isNotNull);
        // 饱和度统一锁在 1，杜绝第二层 BackdropFilter。
        expect(campusGlassSettings(palette, role, CampusGlassTier.full).saturation, 1);
        expect(campusGlassSettings(palette, role, CampusGlassTier.minimal).saturation, 1);

        // 浮层在 54% 黑遮罩之上、导航与控件在最不利背景之上，合成后正文与次要文字均不低于 4.5:1。
        final backdrop = role == CampusGlassRole.overlay
            ? Color.alphaBlend(Colors.black54, palette.backgroundBottom)
            : (palette.isDark ? palette.surface : palette.backgroundBottom);
        for (final spec in [full, minimal]) {
          final composited = Color.alphaBlend(spec.fill, backdrop);
          expect(contrast(palette.onSurface, composited), greaterThanOrEqualTo(4.5), reason: '${palette.id} dark=${palette.isDark} $role');
          expect(contrast(palette.onSurfaceVariant, composited), greaterThanOrEqualTo(4.5), reason: '${palette.id} dark=${palette.isDark} $role');
          if (role == CampusGlassRole.navigation) {
            expect(contrast(palette.navAccent, composited), greaterThanOrEqualTo(4.5), reason: 'navAccent ${palette.id} dark=${palette.isDark}');
          }
        }
        if (role == CampusGlassRole.navigation) {
          expect(contrast(palette.navAccent, palette.glassFallback), greaterThanOrEqualTo(4.5), reason: 'navAccent fallback ${palette.id} dark=${palette.isDark}');
        }
        final floating = campusLightGlassSpec(palette, role, CampusGlassTier.full, floating: true);
        if (role == CampusGlassRole.overlay) expect(floating.shadows, campusFloatingShadow);
        if (role == CampusGlassRole.navigation) {
          expect(floating.rimFlow, isNotNull);
          for (final tier in [CampusGlassTier.full, CampusGlassTier.minimal]) {
            final bar = campusLightGlassSpec(palette, role, tier, floating: true);
            expect(campusGlassSettings(palette, role, tier, floating: true).saturation, 1);
            expect([
              for (final shadow in bar.shadows!) (shadow.blurRadius, shadow.offset),
            ], [(8, const Offset(0, 2)), (palette.isDark ? 26 : 24, const Offset(0, 8))]);
            final background = Color.alphaBlend(bar.fill, backdrop);
            for (final color in [palette.onSurfaceVariant, palette.navAccent]) {
              expect(contrast(color, background), greaterThanOrEqualTo(4.5), reason: '悬浮底栏 ${palette.id} dark=${palette.isDark} $tier');
            }
          }
        }
      }
      final normal = campusLightGlassSpec(palette, CampusGlassRole.control, CampusGlassTier.full);
      final pressed = campusLightGlassSpec(palette, CampusGlassRole.control, CampusGlassTier.full, pressed: true);
      expect(pressed.fill.a, greaterThan(normal.fill.a));
      final nested = campusLightGlassSpec(palette, CampusGlassRole.control, CampusGlassTier.full, nested: true);
      expect(nested.blur, 0);
    }
    expect(campusGlassQuality(CampusGlassTier.full), liquid.GlassQuality.premium);
    expect(campusGlassQuality(CampusGlassTier.minimal), liquid.GlassQuality.minimal);
    expect(campusGlassQuality(CampusGlassTier.solid), liquid.GlassQuality.minimal);
  });
  testWidgets('玻璃档位读取所在作用域的模式与限档，高对比和减少动画时实色', (tester) async {
    final tiers = <CampusGlassTier>[];
    Future<void> pump(CampusGlassMode mode, {bool capped = false, MediaQueryData media = const MediaQueryData()}) async {
      await tester.pumpWidget(MediaQuery(
        data: media,
        child: CampusGlassScope(
          mode: mode,
          capped: capped,
          child: Builder(builder: (context) {
            tiers.add(CampusGlassScope.tierOf(context, ready: true));
            return const SizedBox();
          }),
        ),
      ));
    }
    await pump(CampusGlassMode.reduced);
    await pump(CampusGlassMode.full, capped: true);
    await pump(CampusGlassMode.full, media: const MediaQueryData(highContrast: true));
    await pump(CampusGlassMode.auto, media: const MediaQueryData(disableAnimations: true));
    expect(tiers, [CampusGlassTier.minimal, CampusGlassTier.minimal, CampusGlassTier.solid, CampusGlassTier.solid]);
  });
  testWidgets('切换玻璃模式不重建下面的应用：背景、入场与页面状态保留；完整档锁死满档不暗降', (tester) async {
    var created = 0;
    for (final mode in [CampusGlassMode.auto, CampusGlassMode.full, CampusGlassMode.reduced, CampusGlassMode.off, CampusGlassMode.auto]) {
      await tester.pumpWidget(CampusGlassScope.wrap(mode: mode, capped: false, shaderSupported: true, child: _Mounted(() => created++)));
      expect(created, 1, reason: mode.name);
      final adaptive = tester.widget<liquid.GlassAdaptiveScope>(find.byType(liquid.GlassAdaptiveScope));
      switch (mode) {
        case CampusGlassMode.full:
          expect([adaptive.minQuality, adaptive.maxQuality, adaptive.initialQuality, adaptive.allowStepUp], [liquid.GlassQuality.premium, liquid.GlassQuality.premium, liquid.GlassQuality.premium, false]);
        case CampusGlassMode.reduced || CampusGlassMode.off:
          expect([adaptive.minQuality, adaptive.maxQuality, adaptive.initialQuality, adaptive.allowStepUp], [liquid.GlassQuality.minimal, liquid.GlassQuality.minimal, liquid.GlassQuality.minimal, false]);
        case CampusGlassMode.auto:
          expect([adaptive.minQuality, adaptive.maxQuality, adaptive.initialQuality, adaptive.allowStepUp], [liquid.GlassQuality.minimal, liquid.GlassQuality.premium, null, true]);
      }
    }
  });
  group('浮层与控件玻璃', () {
    tearDown(() => campusGlassReady.value = false);
    Widget host(Widget home, {CampusGlassMode mode = CampusGlassMode.full}) => MaterialApp(theme: campusTheme(), home: CampusGlassScope(mode: mode, capped: false, child: home));

    testWidgets('弹窗玻璃面板与实色退路，打开期间顶栏改实色、关闭后恢复', (tester) async {
      campusGlassReady.value = true;
      late BuildContext page;
      await tester.pumpWidget(host(Scaffold(body: Builder(builder: (context) {
        page = context;
        return const GlassPanel(edge: GlassEdge.top, child: SizedBox(height: 56));
      }))));
      bool panelOpaque() => tester.widget<GlassPanelScope>(find.descendant(of: find.byType(GlassPanel), matching: find.byType(GlassPanelScope))).opaque;
      expect(panelOpaque(), isFalse);
      final confirm = showCampusConfirm(page, title: '删除记录？', message: '只移除记录。', action: '删除');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      expectGlassUnfaded(find.descendant(of: find.byType(CampusOverlayGlass), matching: find.byWidgetPredicate((widget) => widget is CampusLightGlass && !widget.vibrancy)));
      await tester.pumpAndSettle();
      expect(find.byType(CampusGlassDialog), findsOneWidget);
      // 面板一层单遍高斯模糊玻璃；面板内的按钮只做 vibrancy，不再叠第二层模糊。
      expect(find.descendant(of: find.byType(CampusOverlayGlass), matching: find.byWidgetPredicate((widget) => widget is CampusLightGlass && !widget.vibrancy)), findsOneWidget);
      expect(find.descendant(of: find.byType(CampusOverlayGlass), matching: find.byType(BackdropFilter)), findsOneWidget);
      expect(find.descendant(of: find.widgetWithText(FilledButton, '删除'), matching: find.byType(BackdropFilter)), findsNothing);
      expect(panelOpaque(), isTrue);
      await tester.tap(find.text('删除'));
      await tester.pumpAndSettle();
      expect(await confirm, isTrue);
      expect(campusOverlayDepth.value, 0);
      expect(panelOpaque(), isFalse);
      unawaited(showCampusDialog<void>(context: page, builder: (context) => CampusGlassDialog(solid: true, title: const Text('验证码'), options: [SimpleDialogOption(onPressed: () => Navigator.pop(context), child: const Text('选项一'))])));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      // 实色面板没有玻璃，仍随路由进度淡入。
      expect(fadedOpacity(find.descendant(of: find.byType(CampusOverlayGlass), matching: find.byType(DecoratedBox)).first), inExclusiveRange(0, 1));
      await tester.pumpAndSettle();
      expect(find.descendant(of: find.byType(CampusOverlayGlass), matching: find.byType(CampusLightGlass)), findsNothing);
      await tester.tap(find.text('选项一'));
      await tester.pumpAndSettle();
      expect(find.byType(CampusGlassDialog), findsNothing);
      // 日期选择器等系统弹窗不含玻璃面板，整体随进度淡入。
      unawaited(showCampusDialog<void>(context: page, glassPanel: false, builder: (context) => const AlertDialog(content: Text('选择开学日'))));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      expect(fadedOpacity(find.byType(AlertDialog)), inExclusiveRange(0, 1));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    testWidgets('栏随弹窗经盖板过渡：打开时盖满才换实色，开始关闭即揭开回玻璃，全程不跳变、不套半透明图层', (tester) async {
      campusGlassReady.value = true;
      late BuildContext page;
      await tester.pumpWidget(host(Scaffold(body: Builder(builder: (context) {
        page = context;
        return const GlassPanel(edge: GlassEdge.top, child: SizedBox(height: 56));
      }))));
      final fallback = CampusPalette.of(page).glassFallback;
      final glass = find.descendant(of: find.byType(GlassPanel), matching: find.byType(CampusLightGlass));
      // 栏当前的遮盖程度：玻璃上盖板的不透明度，实色为 1。
      double cover() {
        if (glass.evaluate().isEmpty) return 1;
        final boxes = tester.widgetList<DecoratedBox>(find.descendant(of: glass, matching: find.byType(DecoratedBox)));
        final colors = [for (final box in boxes) if (box.decoration case BoxDecoration(:final color?) when color.withValues(alpha: 1) == fallback.withValues(alpha: 1)) color.a];
        return colors.isEmpty ? 0 : colors.single;
      }
      final opening = <double>[];
      final confirm = showCampusConfirm(page, title: '删除记录？', message: '只移除记录。', action: '删除');
      for (var frame = 0; frame < 30; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
        opening.add(cover());
        if (glass.evaluate().isNotEmpty) expectGlassUnfaded(glass);
      }
      expect(opening.first, lessThan(.2));
      expect(opening.where((value) => value > 0 && value < 1), isNotEmpty);
      for (var index = 1; index < opening.length; index++) {
        expect(opening[index], greaterThanOrEqualTo(opening[index - 1]));
      }
      await tester.pumpAndSettle();
      expect(glass, findsNothing);
      await tester.tap(find.text('取消'));
      await tester.pump();
      // 开始关闭就退出层数，不等关闭动画结束。
      expect(campusOverlayDepth.value, 0);
      final closing = <double>[];
      for (var frame = 0; frame < 30; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
        closing.add(cover());
        if (glass.evaluate().isNotEmpty) expectGlassUnfaded(glass);
      }
      expect(closing.where((value) => value > 0 && value < 1), isNotEmpty);
      for (var index = 1; index < closing.length; index++) {
        expect(closing[index], lessThanOrEqualTo(closing[index - 1]));
      }
      expect(closing.last, 0);
      expect(await confirm, isFalse);
      expect(tester.takeException(), isNull);
    });

    testWidgets('换档盖满后才换、中途改回从当前遮盖续接；减少动画直接换', (tester) async {
      Future<void> pump(CampusGlassTier tier, {bool reduce = false}) => tester.pumpWidget(MediaQuery(
        data: MediaQueryData(disableAnimations: reduce),
        child: CampusGlassBlend<CampusGlassTier>(
          look: tier,
          opaque: (tier) => tier == CampusGlassTier.solid,
          builder: (context, tier, cover) => Text('${tier.name} ${cover.toStringAsFixed(3)}', textDirection: TextDirection.ltr),
        ),
      ));
      (String, double) shown() {
        final [name, cover] = tester.widget<Text>(find.byType(Text)).data!.split(' ');
        return (name, double.parse(cover));
      }
      await pump(CampusGlassTier.full);
      expect(shown(), ('full', 0));
      await pump(CampusGlassTier.minimal);
      await tester.pump(const Duration(milliseconds: 120));
      final (name, half) = shown();
      expect([name, half > 0 && half < 1], ['full', true]);
      // 中途改回原档：从当前遮盖量往回揭开，不跳到 0。
      await pump(CampusGlassTier.full);
      await tester.pump(const Duration(milliseconds: 16));
      expect(shown().$2, allOf(greaterThan(0), lessThan(half)));
      await tester.pumpAndSettle();
      expect(shown(), ('full', 0));
      await pump(CampusGlassTier.minimal);
      await tester.pump(const Duration(milliseconds: 240));
      await tester.pump(const Duration(milliseconds: 16));
      expect(shown().$1, 'minimal');
      await tester.pumpAndSettle();
      expect(shown(), ('minimal', 0));
      await pump(CampusGlassTier.solid, reduce: true);
      expect(shown(), ('solid', 1));
    });

    // 提示条是根 Overlay 里的玻璃胶囊（CampusOverlayGlass），不再是 SnackBar。
    Finder toastOf(String text) => find.ancestor(of: find.text(text), matching: find.byType(CampusOverlayGlass));

    testWidgets('提示条为玻璃胶囊，撤销48dp可点并收起；未就绪为实色', (tester) async {
      campusGlassReady.value = true;
      late BuildContext page;
      var undone = 0;
      await tester.pumpWidget(host(Scaffold(body: Builder(builder: (context) => Center(child: TextButton(onPressed: () {
        page = context;
        showCampusToast(context, '已保存删除记录', action: '撤销', onAction: () => undone++);
      }, child: const Text('删除')))))));
      await tester.tap(find.text('删除'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      final toast = toastOf('已保存删除记录');
      expect(find.byType(SnackBar), findsNothing);
      expectGlassUnfaded(find.descendant(of: toast, matching: find.byWidgetPredicate((widget) => widget is CampusLightGlass && !widget.vibrancy)));
      await tester.pumpAndSettle();
      expect(toast, findsOneWidget);
      expect(find.descendant(of: toast, matching: find.byWidgetPredicate((widget) => widget is CampusLightGlass && !widget.vibrancy)), findsOneWidget);
      expect(tester.getSize(find.widgetWithText(TextButton, '撤销')).height, greaterThanOrEqualTo(48));
      await tester.tap(find.text('撤销'));
      await tester.pumpAndSettle();
      expect(undone, 1);
      expect(toast, findsNothing);
      campusGlassReady.value = false;
      showCampusToast(page, '删除未完成，请重试');
      await tester.pumpAndSettle();
      final solid = toastOf('删除未完成，请重试');
      expect(solid, findsOneWidget);
      expect(find.descendant(of: solid, matching: find.byType(CampusLightGlass)), findsNothing);
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    testWidgets('hideCampusToast 收起过时的提示：收拢后拿掉，减少动画时直接拿掉，没有提示条时什么也不做', (tester) async {
      late BuildContext page;
      await tester.pumpWidget(host(Scaffold(body: Builder(builder: (context) {
        page = context;
        return const SizedBox.expand();
      }))));
      hideCampusToast();
      showCampusToast(page, '船上最多 2 个');
      await tester.pumpAndSettle();
      expect(toastOf('船上最多 2 个'), findsOneWidget);
      hideCampusToast();
      await tester.pump(const Duration(milliseconds: 120));
      expect(toastOf('船上最多 2 个'), findsOneWidget, reason: '收拢动画中途还在');
      // 收拢 250ms 从第一帧起算，第二次推进要走满；走完后拿掉条目，下一帧才从画面上消失。
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump();
      expect(toastOf('船上最多 2 个'), findsNothing, reason: '不等 4 秒，收拢完就拿掉');

      tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
      await tester.pump();
      showCampusToast(page, '有人不在船这一岸');
      await tester.pump();
      expect(toastOf('有人不在船这一岸'), findsOneWidget);
      hideCampusToast();
      await tester.pump();
      expect(toastOf('有人不在船这一岸'), findsNothing);
      await tester.pump(const Duration(seconds: 5));
      expect(tester.takeException(), isNull);
    });

    // [人工决策] 见 campus_transitions.dart 的 showCampusToast（11-13 可点可划）。
    testWidgets('提示条下滑、横划划走，拖得不够弹回原位；按着时不收起、松手重新计时；投影不被裁剪', (tester) async {
      await tester.binding.setSurfaceSize(const Size(400, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      campusGlassReady.value = true;
      late BuildContext page;
      await tester.pumpWidget(host(Scaffold(body: Builder(builder: (context) {
        page = context;
        return const SizedBox.expand();
      }))));
      // 退场 200ms 从第一帧起算，走完拿掉条目，下一帧才从画面上消失。
      Future<void> leave() async {
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        await tester.pump();
      }

      showCampusToast(page, '已复制');
      await tester.pumpAndSettle();
      expect(find.ancestor(of: toastOf('已复制'), matching: find.byType(ClipRect)), findsNothing, reason: '投影不被裁成方框');
      final rest = tester.getRect(toastOf('已复制'));
      await tester.drag(find.text('已复制'), const Offset(80, 0));
      await tester.pumpAndSettle();
      expect(tester.getRect(toastOf('已复制')), rest, reason: '横划不到三分之一宽弹回原位');
      await tester.drag(find.text('已复制'), const Offset(0, -80));
      await tester.pumpAndSettle();
      expect(tester.getRect(toastOf('已复制')), rest, reason: '往上拖弹回原位');
      await tester.drag(find.text('已复制'), const Offset(0, 80));
      await leave();
      expect(find.text('已复制'), findsNothing, reason: '下滑划走');

      showCampusToast(page, '已收藏');
      await tester.pumpAndSettle();
      await tester.drag(find.text('已收藏'), const Offset(-220, 0));
      await leave();
      expect(find.text('已收藏'), findsNothing, reason: '左划划走');

      // 快甩只有一个移动事件：越过拖动阈值的这一下就是全部位移，也要划得走（模拟器上 adb 快甩复现过弹回）。
      showCampusToast(page, '已甩走');
      await tester.pumpAndSettle();
      final fling = await tester.startGesture(tester.getCenter(find.text('已甩走')));
      await fling.moveBy(const Offset(150, 0));
      await fling.up();
      await leave();
      expect(find.text('已甩走'), findsNothing, reason: '一下甩出去也划走');

      showCampusToast(page, '按着');
      await tester.pumpAndSettle();
      final gesture = await tester.startGesture(tester.getCenter(find.text('按着')));
      await tester.pump(const Duration(seconds: 6));
      expect(find.text('按着'), findsOneWidget, reason: '按着时暂停计时');
      // 拖开再拖回原处松手：弹回，不划走也不算点按。
      await gesture.moveBy(const Offset(60, 0));
      await tester.pump();
      await gesture.moveBy(const Offset(-60, 0));
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 3));
      expect(find.text('按着'), findsOneWidget, reason: '松手后从头计 4 秒');
      await tester.pump(const Duration(seconds: 1));
      await leave();
      expect(find.text('按着'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('提示条属于弹出它的那一层：上面盖了弹层或推入新页面就收起，弹层里弹的提示在弹层关上后留着', (tester) async {
      campusGlassReady.value = true;
      late BuildContext page;
      await tester.pumpWidget(host(Scaffold(body: Builder(builder: (context) {
        page = context;
        return const SizedBox.expand();
      }))));
      showCampusToast(page, '已登录');
      await tester.pumpAndSettle();
      late BuildContext sheet;
      unawaited(showCampusSheet<void>(context: page, builder: (context) {
        sheet = context;
        return const CampusSheetPanel(child: SizedBox(height: 200));
      }));
      await tester.pumpAndSettle();
      expect(find.text('已登录'), findsNothing, reason: '弹层盖上来就收起，不挡弹层底部的按钮');
      showCampusToast(sheet, '位置已收藏');
      await tester.pumpAndSettle();
      Navigator.of(sheet).pop();
      await tester.pumpAndSettle();
      expect(find.text('位置已收藏'), findsOneWidget, reason: '弹层关上后提示照旧留着');
      unawaited(Navigator.of(page).push(CampusPageRoute<void>(builder: (_) => const Scaffold(body: Text('下一页')))));
      await tester.pumpAndSettle();
      expect(find.text('位置已收藏'), findsNothing, reason: '推入新页面就收起');
      expect(tester.takeException(), isNull);
    });

    // [人工决策] 见 campus_transitions.dart 的 showCampusToast（11-09 上浮避让，11-13 胶囊可点可划、留白点穿）。
    testWidgets('提示条停在锚点上方；点胶囊收起、不落到下面，四周留白点得到下面，带操作的点按钮执行；弹层开着时底下页面的锚点不算', (tester) async {
      await tester.binding.setSurfaceSize(const Size(400, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      campusGlassReady.value = true;
      var under = 0, bottom = 0;
      late BuildContext page;
      await tester.pumpWidget(host(Scaffold(body: Builder(builder: (context) {
        page = context;
        return Column(children: [
          Expanded(child: GestureDetector(behavior: HitTestBehavior.opaque, onTap: () => under++, child: const SizedBox.expand())),
          CampusToastAnchor(child: SizedBox(height: 120, width: double.infinity, child: TextButton(onPressed: () => bottom++, child: const Text('底部按钮')))),
        ]);
      }))));
      showCampusToast(page, '已复制');
      await tester.pumpAndSettle();
      final anchorTop = tester.getTopLeft(find.byType(CampusToastAnchor)).dy;
      expect(tester.getBottomLeft(toastOf('已复制')).dy, lessThanOrEqualTo(anchorTop), reason: '停在底部按钮上方');
      // 胶囊左右各留 16 的透明边：点在留白上落到下面的内容。
      final capsule = tester.getRect(toastOf('已复制'));
      await tester.tapAt(Offset(capsule.left - 8, capsule.center.dy));
      expect(under, 1, reason: '胶囊四周的留白点穿');
      expect(find.text('已复制'), findsOneWidget);
      await tester.tap(find.text('底部按钮'));
      expect(bottom, 1);
      await tester.tapAt(capsule.center);
      expect(under, 1, reason: '点在胶囊上不落到下面');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pump();
      expect(find.text('已复制'), findsNothing, reason: '点一下收起，不用等 4 秒');

      var undone = 0;
      showCampusToast(page, '已复制');
      await tester.pump();
      showCampusToast(page, '已删除', action: '撤销', onAction: () => undone++);
      await tester.pumpAndSettle();
      expect(find.text('已复制'), findsNothing, reason: '新的顶掉旧的');
      await tester.tap(find.text('撤销'));
      await tester.pumpAndSettle();
      expect(undone, 1);
      expect(under, 1);

      // 弹层开着：底下页面的锚点不在最上层路由，提示条回到屏幕底部。
      late BuildContext sheet;
      unawaited(showCampusSheet<void>(context: page, builder: (context) {
        sheet = context;
        return const CampusSheetPanel(child: SizedBox(height: 200));
      }));
      await tester.pumpAndSettle();
      showCampusToast(sheet, '在弹层里');
      await tester.pumpAndSettle();
      expect(tester.getBottomLeft(toastOf('在弹层里')).dy, greaterThan(anchorTop));
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    testWidgets('读屏开着时带操作的提示不自动收起，读屏的关闭操作可关；不带操作的照常到时收起', (tester) async {
      campusGlassReady.value = true;
      // 提示条在根 Overlay 里，读屏状态要从平台给（同真机），不能只包在页面外面。
      tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(accessibleNavigation: true);
      addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
      late BuildContext page;
      await tester.pumpWidget(host(Scaffold(body: Builder(builder: (context) {
        page = context;
        return const SizedBox.expand();
      }))));
      final semantics = tester.ensureSemantics();
      showCampusToast(page, '已保存删除记录', action: '撤销', onAction: () {});
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 10));
      await tester.pumpAndSettle();
      expect(find.text('已保存删除记录'), findsOneWidget);
      final node = tester.getSemantics(find.ancestor(of: find.text('已保存删除记录'), matching: find.byWidgetPredicate((widget) => widget is Semantics && widget.properties.liveRegion == true)).first);
      node.owner!.performAction(node.id, SemanticsAction.dismiss);
      await tester.pumpAndSettle();
      expect(find.text('已保存删除记录'), findsNothing);
      showCampusToast(page, '已复制');
      await tester.pump();
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      expect(find.text('已复制'), findsNothing);
      semantics.dispose();
      expect(tester.takeException(), isNull);
    });

    testWidgets('弹层里发的提示浮在弹层上面：看得见、操作可点、到时收起、新的顶掉旧的，点遮罩照样关弹层', (tester) async {
      await tester.binding.setSurfaceSize(const Size(400, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      campusGlassReady.value = true;
      late BuildContext sheet;
      var opened = 0;
      await tester.pumpWidget(host(Scaffold(body: Builder(builder: (context) => Center(child: TextButton(
        onPressed: () => showCampusSheet<void>(context: context, builder: (context) {
          sheet = context;
          return const CampusSheetPanel(child: SizedBox(height: 300, child: Center(child: Text('签到'))));
        }),
        child: const Text('打开'),
      ))))));
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();

      showCampusToast(sheet, '定位有点慢', action: '去打开', onAction: () => opened++);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('定位有点慢').hitTestable(), findsOneWidget, reason: '提示在弹层上面，没被盖住');
      expect(find.byType(SnackBar), findsNothing);
      expectGlassUnfaded(find.ancestor(of: find.text('定位有点慢'), matching: find.byWidgetPredicate((widget) => widget is CampusLightGlass && !widget.vibrancy)));
      expect(tester.getSize(find.widgetWithText(TextButton, '去打开')).height, greaterThanOrEqualTo(48));
      await tester.tap(find.text('去打开'));
      await tester.pump();
      expect(opened, 1);
      expect(find.text('定位有点慢'), findsNothing);

      showCampusToast(sheet, '第一条');
      await tester.pump();
      showCampusToast(sheet, '人脸照片没存上');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('第一条'), findsNothing, reason: '新的顶掉旧的');
      expect(find.text('人脸照片没存上'), findsOneWidget);
      expect(find.text('人脸照片没存上').hitTestable(), findsOneWidget, reason: '胶囊可点可划');
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      expect(find.text('人脸照片没存上'), findsNothing, reason: '到时收起');

      showCampusToast(sheet, '还在');
      await tester.pump();
      await tester.tapAt(const Offset(200, 40));
      await tester.pumpAndSettle();
      expect(find.text('签到'), findsNothing, reason: '提示不挡遮罩，点上面照样关弹层');
      expect(tester.takeException(), isNull);
    });

    testWidgets('玻璃控件出现消失走着色器可见度，不套半透明图层；实色档改不透明度', (tester) async {
      campusGlassReady.value = true;
      Widget button(bool visible, {CampusGlassMode mode = CampusGlassMode.full}) => host(Scaffold(body: Center(child: CampusGlassPresence(
        visible: visible,
        child: CampusGlassCircleButton(icon: const Icon(Icons.arrow_upward), label: '回今天', onPressed: () {}),
      ))), mode: mode);
      await tester.pumpWidget(button(false));
      await tester.pumpWidget(button(true));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byType(CampusGlassMaterialize), findsOneWidget);
      expectGlassUnfaded(find.descendant(of: find.byType(CampusGlassPresence), matching: find.byType(CampusLightGlass)));
      await tester.pumpAndSettle();
      campusGlassReady.value = false;
      await tester.pumpWidget(button(false));
      await tester.pump(const Duration(milliseconds: 90));
      final opacity = tester.widget<AnimatedOpacity>(find.byType(AnimatedOpacity)).opacity;
      expect(opacity, 0);
      expect(find.byType(CampusGlassMaterialize), findsNothing);
    });
    testWidgets('透明顶栏无底板、栏内按钮共享 BackdropGroup 光感玻璃；滚动区上缘只随实际滚动渐隐，遮罩层常在', (tester) async {
      campusGlassReady.value = true;
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      await tester.pumpWidget(host(Scaffold(body: Column(children: [
        CampusTopBar(child: Row(children: [const Expanded(child: Text('今天')), FilledButton(onPressed: () {}, child: const Text('同步'))])),
        Expanded(child: CampusScrollFade(child: ListView(controller: scroll, children: [for (var index = 0; index < 40; index++) SizedBox(height: 60, child: Text('行$index'))]))),
      ]))));
      await tester.pumpAndSettle();
      expect(find.byType(GlassPanel), findsNothing);
      expect(find.descendant(of: find.byType(CampusTopBar), matching: find.byType(BackdropGroup)), findsOneWidget);
      expect(find.descendant(of: find.byType(CampusTopBar), matching: find.byType(DecoratedBox)).evaluate().where((element) => (element.widget as DecoratedBox).decoration is BoxDecoration && ((element.widget as DecoratedBox).decoration as BoxDecoration).color != null), isEmpty);
      expect(find.descendant(of: find.byType(CampusTopBar), matching: find.byType(CampusLightGlass)), findsOneWidget);
      double top() => tester.widget<ScrollEdgeFade>(find.byType(ScrollEdgeFade)).top;
      expect(find.byType(ScrollEdgeFade), findsOneWidget);
      expect(tester.layers.whereType<ShaderMaskLayer>(), isNotEmpty);
      expect(top(), 0);
      scroll.jumpTo(10);
      await tester.pump();
      expect(top(), 10);
      scroll.jumpTo(300);
      await tester.pump();
      expect(top(), 24);
      expect(find.byType(ScrollEdgeFade), findsOneWidget);
      expect(tester.layers.whereType<ShaderMaskLayer>(), isNotEmpty);
    });

    testWidgets('自绘头图关闭云雾贴图，移出后恢复且不重置滚动位置', (tester) async {
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      Future<void> mount(bool veil) => tester.pumpWidget(MaterialApp(
        theme: campusTheme(),
        builder: (context, child) => CampusAtmosphere(phase: .18, child: child!),
        home: Scaffold(body: CampusScrollFade(
          fogVeil: veil,
          child: ListView(controller: scroll, children: const [SizedBox(height: 2200)]),
        )),
      ));
      await mount(true);
      scroll.jumpTo(48);
      await tester.pump();
      final position = scroll.position;
      expect(tester.layers.whereType<ShaderMaskLayer>(), isEmpty);
      await mount(false);
      expect(tester.layers.whereType<ShaderMaskLayer>().single.blendMode, BlendMode.dstIn);
      await mount(true);
      expect(tester.layers.whereType<ShaderMaskLayer>(), isEmpty);
      expect(scroll.position, same(position));
      expect(scroll.offset, 48);
    });

    testWidgets('分段控件：选中块滑到所选项，读屏带选中态；减少动画直接到位', (tester) async {
      var selected = 0;
      Future<void> mount(MediaQueryData media) => tester.pumpWidget(MaterialApp(theme: campusTheme(), home: MediaQuery(data: media, child: Scaffold(body: Center(child: SizedBox(width: 300, child: StatefulBuilder(builder: (context, update) => CampusSegmented<int>(
        values: const [0, 1, 2], selected: selected, label: (index) => ['天', '学期', '学年'][index], onSelected: (index) => update(() => selected = index),
      ))))))));
      await mount(const MediaQueryData());
      final pill = find.byKey(const ValueKey('segment-pill'));
      expect(tester.getCenter(pill).dx, closeTo(tester.getCenter(find.text('天')).dx, 1));
      await tester.tap(find.text('学年'));
      // 首帧只记录动画起点，下一帧才推进。
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      final moving = tester.getCenter(pill).dx;
      expect(moving, inExclusiveRange(tester.getCenter(find.text('天')).dx, tester.getCenter(find.text('学年')).dx));
      await tester.pumpAndSettle();
      expect(tester.getCenter(pill).dx, closeTo(tester.getCenter(find.text('学年')).dx, 1));
      expect(tester.getSemantics(find.text('学年')), isSemantics(isSelected: true, isButton: true, hasSelectedState: true));
      expect(tester.getSize(find.byType(CampusSegmented<int>)).height, greaterThanOrEqualTo(48));
      await mount(const MediaQueryData(disableAnimations: true));
      await tester.tap(find.text('天'));
      await tester.pump();
      await tester.pump();
      expect(tester.getCenter(pill).dx, closeTo(tester.getCenter(find.text('天')).dx, 1));
    });

    testWidgets('分段控件可拖动：跟手、按下轻缩、经过每段轻触感，松手只提交一次，系统取消退回，纵向滑动交给滚动', (tester) async {
      var selected = 0;
      final commits = <int>[];
      final haptics = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'HapticFeedback.vibrate') haptics.add(call.arguments as String);
        return null;
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
      await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: Scaffold(body: ListView(children: [
        const SizedBox(height: 200),
        StatefulBuilder(builder: (context, update) => CampusSegmented<int>(
          values: const [0, 1, 2], selected: selected, label: (index) => ['天', '学期', '学年'][index],
          onSelected: (index) { commits.add(index); update(() => selected = index); },
        )),
        const SizedBox(height: 1200),
      ]))));
      final pill = find.byKey(const ValueKey('segment-pill'));
      double center(String text) => tester.getCenter(find.text(text)).dx;
      double painted() => tester.getBottomRight(pill).dx - tester.getTopLeft(pill).dx;
      final rest = painted();
      final drag = await tester.startGesture(tester.getCenter(find.text('天')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      expect(painted(), closeTo(rest * .95, 1));
      await drag.moveBy(const Offset(20, 0));
      await drag.moveTo(Offset((center('学期') + center('学年')) / 2 - 10, tester.getCenter(find.text('天')).dy));
      await tester.pump();
      // 跟手：选中块停在手指处，尚未提交；经过一段给一次轻触感。
      expect(tester.getCenter(pill).dx, inExclusiveRange(center('学期'), center('学年')));
      expect(commits, isEmpty);
      expect(haptics, ['HapticFeedbackType.selectionClick']);
      await drag.moveTo(Offset(center('学年'), tester.getCenter(find.text('天')).dy));
      await tester.pump();
      await drag.up();
      await tester.pumpAndSettle();
      expect(commits, [2]);
      expect(tester.getCenter(pill).dx, closeTo(center('学年'), 1));
      // 系统取消：不提交，退回原选中。
      final cancelled = await tester.startGesture(tester.getCenter(find.text('学年')));
      await cancelled.moveBy(const Offset(-30, 0));
      await cancelled.moveTo(tester.getCenter(find.text('天')));
      await tester.pump();
      await cancelled.cancel();
      await tester.pumpAndSettle();
      expect(commits, [2]);
      expect(tester.getCenter(pill).dx, closeTo(center('学年'), 1));
      // 纵向滑动交给页面滚动，不改选中。
      final scroll = tester.state<ScrollableState>(find.byType(Scrollable).first).position;
      await tester.drag(find.text('学期'), const Offset(0, -120));
      await tester.pumpAndSettle();
      expect(scroll.pixels, greaterThan(0));
      expect(commits, [2]);
    });

    testWidgets('列表越界回弹尚未停稳或高分屏拇指点按带轻微纵偏时，底部末尾的分段控件首按立即命中且只提交一次', (tester) async {
      var selected = 'auto';
      final commits = <String>[];
      final scroll = CampusAnchoredScrollController();
      addTearDown(scroll.dispose);
      await tester.pumpWidget(MaterialApp(
        theme: campusTheme(),
        scrollBehavior: const CampusScrollBehavior(),
        home: MediaQuery(
          data: const MediaQueryData(gestureSettings: DeviceGestureSettings(touchSlop: 8)),
          child: Scaffold(
            body: ListView(
              controller: scroll,
              children: [
                const SizedBox(height: 1200),
                StatefulBuilder(builder: (context, update) => CampusSegmented<String>(
                  values: const ['auto', 'full', 'reduced', 'off'],
                  selected: selected,
                  label: (mode) => switch (mode) { 'full' => '完整', 'reduced' => '简化', 'off' => '关闭', _ => '自动' },
                  onSelected: (mode) {
                    commits.add(mode);
                    update(() => selected = mode);
                  },
                )),
              ],
            ),
          ),
        ),
      ));
      // 甩到底并越界，趁回弹动画仍在进行（刚过 30ms）直接带 10dp 纵偏点「完整」：不被 IgnorePointer 或 8dp 纵向手势吃掉。
      await tester.drag(find.byType(ListView), const Offset(0, -900));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 30));
      final target = tester.getCenter(find.text('完整'));
      final tap = await tester.startGesture(target);
      await tap.moveBy(const Offset(0, 10));
      await tester.pump(const Duration(milliseconds: 16));
      await tap.up();
      await tester.pumpAndSettle();
      expect(commits, ['full']);
      expect(selected, 'full');
    });

    testWidgets('分段控件优化：等宽滑动零重排、滑动与拖动期暂停背景动画并保留重复点选回调', (tester) async {
      var selected = 0;
      final commits = <int>[];
      await tester.pumpWidget(MaterialApp(
        theme: campusTheme(),
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 300,
              child: StatefulBuilder(
                builder: (context, update) => CampusSegmented<int>(
                  values: const [0, 1, 2],
                  selected: selected,
                  label: (index) => ['天', '学期', '学年'][index],
                  onSelected: (index) {
                    commits.add(index);
                    update(() => selected = index);
                  },
                ),
              ),
            ),
          ),
        ),
      ));
      // 外层有独立 RepaintBoundary，等宽选中块通过 Transform 平移缩放（零重排）。
      final seg = find.byType(CampusSegmented<int>);
      expect(find.descendant(of: seg, matching: find.byType(RepaintBoundary)), findsWidgets);
      final pill = find.byKey(const ValueKey('segment-pill'));
      expect(find.ancestor(of: pill, matching: find.byType(Transform)), findsAtLeastNWidgets(2));
      expect(campusInteractionActive.value, isFalse);

      // 点按触发滑动动画：期间暂停背景动画，落定后释放。
      await tester.tap(find.text('学年'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(campusInteractionActive.value, isTrue);
      await tester.pumpAndSettle();
      expect(campusInteractionActive.value, isFalse);
      expect(commits, [2]);

      // 重复点当前已选中段仍按契约回调（外观页限档重试「完整」依赖此行为）。
      await tester.tap(find.text('学年'));
      await tester.pumpAndSettle();
      expect(commits, [2, 2]);

      // 动画中途销毁不泄漏交互占位。
      await tester.tap(find.text('天'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 30));
      expect(campusInteractionActive.value, isTrue);
      await tester.pumpWidget(const SizedBox());
      expect(campusInteractionActive.value, isFalse);
    });

    test('越界用弹性回弹、不加拉伸滤镜，显式夹紧的列表仍夹紧', () {
      const behavior = CampusScrollBehavior();
      final context = _FakeContext();
      expect(behavior.getScrollPhysics(context), isA<BouncingScrollPhysics>());
      const child = SizedBox();
      expect(identical(behavior.buildOverscrollIndicator(context, child, const ScrollableDetails.vertical(controller: null)), child), isTrue);
      final clamped = const ClampingScrollPhysics().applyTo(behavior.getScrollPhysics(context));
      final metrics = FixedScrollMetrics(minScrollExtent: 0, maxScrollExtent: 100, pixels: 0, viewportDimension: 100, axisDirection: AxisDirection.down, devicePixelRatio: 1);
      expect(clamped.applyBoundaryConditions(metrics, -10), -10);
    });

    testWidgets('选择标签选中不带勾、宽度不变可切换，开关行整行可点且读屏为开关', (tester) async {
      var selected = false, enabled = false;
      await tester.pumpWidget(host(Scaffold(body: StatefulBuilder(builder: (context, setState) => Column(children: [
        CampusGlassChip(label: '第一学期', selected: selected, onSelected: (value) => setState(() => selected = value)),
        CampusSwitchTile(title: const Text('保存解析历史'), value: enabled, onChanged: (value) => setState(() => enabled = value)),
      ])))));
      expect(find.byType(CampusIcon), findsNothing);
      final width = tester.getSize(find.byType(CampusGlassChip)).width;
      await tester.tap(find.text('第一学期'));
      await tester.pumpAndSettle();
      expect(selected, isTrue);
      // 选中只换底色与描边：不画对号，胶囊不变宽（同一行的其他项不挪位置）；读屏照样报已选中。
      expect(find.descendant(of: find.byType(CampusGlassChip), matching: find.byType(CampusIcon)), findsNothing);
      expect(tester.getSize(find.byType(CampusGlassChip)).width, width);
      expect(tester.getSemantics(find.text('第一学期')), isSemantics(isSelected: true, hasSelectedState: true, isButton: true, hasTapAction: true, hasEnabledState: true, isEnabled: true, isFocusable: true, label: '第一学期'));
      final semantics = tester.ensureSemantics();
      expect(tester.getSemantics(find.byType(CampusSwitchTile)), isSemantics(hasToggledState: true, isToggled: false, hasTapAction: true, label: '保存解析历史'));
      expect(find.byType(Switch), findsOneWidget);
      await tester.tap(find.text('保存解析历史'));
      await tester.pumpAndSettle();
      expect(enabled, isTrue);
      semantics.dispose();
      campusGlassReady.value = true;
      await tester.pumpAndSettle();
      expect(find.byType(liquid.GlassSwitch), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('高对比度下选择标签选中仍带勾（不只靠颜色区分）', (tester) async {
      await tester.pumpWidget(host(MediaQuery(data: const MediaQueryData(highContrast: true), child: Scaffold(body: CampusGlassChip(label: '第一学期', selected: true, onSelected: (_) {})))));
      await tester.pumpAndSettle();
      expect(find.descendant(of: find.byType(CampusGlassChip), matching: find.byIcon(CampusIcons.check)), findsOneWidget);
    });

    testWidgets('暂不可用的选择标签：虚线空心、不是色调胶囊，给了回调也点不了，读屏是禁用的按钮', (tester) async {
      var tapped = 0;
      await tester.pumpWidget(host(Scaffold(body: Row(children: [
        CampusGlassChip(label: '开水 暂不可用', selected: false, unavailable: true, onSelected: (_) => tapped++),
        CampusGlassChip(label: '常温水', selected: false, onSelected: (_) => tapped++),
      ]))));
      await tester.pumpAndSettle();
      Finder within(String label, Type type) => find.descendant(of: find.widgetWithText(CampusGlassChip, label), matching: find.byType(type));
      expect(within('开水 暂不可用', CampusTonalSurface), findsNothing);
      expect(within('常温水', CampusTonalSurface), findsOneWidget);
      expect(tester.widgetList<CustomPaint>(within('开水 暂不可用', CustomPaint)).where((paint) => paint.painter.runtimeType.toString() == '_DashedStadiumPainter'), hasLength(1));
      await tester.tap(find.text('开水 暂不可用'));
      await tester.pumpAndSettle();
      expect(tapped, 0);
      expect(tester.getSemantics(find.text('开水 暂不可用')), isSemantics(isButton: true, hasEnabledState: true, isEnabled: false, hasSelectedState: true, label: '开水 暂不可用'));
      expect(tester.takeException(), isNull);
    });

    // 开关状态主要由滑块位置表达（同 iOS、鸿蒙）；颜色上开启为鲜亮的激活色、关闭为灰，按感知色差区分，
    // 不要求亮度差（鲜亮激活色与关闭灰亮度相近）。两种状态下白色滑块对轨道都不低于 3:1。
    testWidgets('玻璃开关：开启为激活色，两态白色滑块对轨道不低于3:1，开关两态色差明显', (tester) async {
      campusGlassReady.value = true;
      double contrast(Color a, Color b) {
        final first = a.computeLuminance(), second = b.computeLuminance();
        return (first > second ? first + .05 : second + .05) / (first > second ? second + .05 : first + .05);
      }
      // OKLab 距离（感知均匀色差），> .1 即肉眼一眼可分。
      List<double> oklab(Color color) {
        double linear(double channel) => channel <= .04045 ? channel / 12.92 : math.pow((channel + .055) / 1.055, 2.4).toDouble();
        final r = linear(color.r), g = linear(color.g), b = linear(color.b);
        double cube(double value) => math.pow(value, 1 / 3).toDouble();
        final l = cube(.4122214708 * r + .5363325363 * g + .0514459929 * b);
        final m = cube(.2119034982 * r + .6806995451 * g + .1073969566 * b);
        final s = cube(.0883024619 * r + .2817188376 * g + .6299787005 * b);
        return [.2104542553 * l + .7936177850 * m - .0040720468 * s, 1.9779984951 * l - 2.4285922050 * m + .4505937099 * s, .0259040371 * l + .7827717662 * m - .8086757660 * s];
      }
      double difference(Color a, Color b) {
        final first = oklab(a), second = oklab(b);
        return math.sqrt([for (var index = 0; index < 3; index++) math.pow(first[index] - second[index], 2)].reduce((sum, value) => sum + value));
      }
      for (final palette in [...CampusPalette.values, ...CampusPalette.darkValues]) {
        expect(contrast(Colors.white, palette.accent), greaterThanOrEqualTo(3), reason: '${palette.id} ${palette.isDark}');
      }
      for (final palette in CampusPalette.values) {
        await tester.pumpWidget(MaterialApp(key: ValueKey(palette.id), theme: campusTheme(palette: palette), home: CampusGlassScope(mode: CampusGlassMode.full, capped: false, child: Scaffold(body: CampusSwitchTile(title: const Text('保存解析历史'), value: false, onChanged: (_) {})))));
        final glassSwitch = tester.widget<liquid.GlassSwitch>(find.byType(liquid.GlassSwitch));
        expect(glassSwitch.activeColor, palette.accent);
        expect(contrast(glassSwitch.thumbColor, glassSwitch.inactiveColor!), greaterThanOrEqualTo(3), reason: palette.id);
        expect(contrast(glassSwitch.thumbColor, glassSwitch.activeColor!), greaterThanOrEqualTo(3), reason: palette.id);
        expect(difference(glassSwitch.activeColor!, glassSwitch.inactiveColor!), greaterThan(.1), reason: palette.id);
      }
    });
  });

  group('玻璃菜单与底部弹层', () {
    tearDown(() => campusGlassReady.value = false);
    const items = [
      CampusMenuItem(value: 'cancel', label: '取消全部', icon: CampusIcons.close),
      CampusMenuItem(value: 'delete', label: '删除记录', icon: CampusIcons.manage),
    ];
    Widget host(Widget body, {bool reduceMotion = false}) => MaterialApp(
      theme: campusTheme(),
      builder: (context, child) => MediaQuery(data: MediaQuery.of(context).copyWith(disableAnimations: reduceMotion), child: child!),
      home: CampusGlassScope(mode: CampusGlassMode.full, capped: false, child: Scaffold(body: body)),
    );
    double menuScale(WidgetTester tester) => tester.widget<Transform>(find.ancestor(of: find.byType(CampusOverlayGlass), matching: find.byType(Transform)).first).transform.getMaxScaleOnAxis();

    testWidgets('菜单为路由：点选返回值，返回键只关菜单，期间栏改实色；展开过冲一次后回位', (tester) async {
      campusGlassReady.value = true;
      late BuildContext anchor;
      final results = <String?>[];
      await tester.pumpWidget(host(Center(child: Builder(builder: (context) {
        anchor = context;
        return TextButton(onPressed: () => showCampusMenu<String>(context, items: items, selected: 'delete').then(results.add), child: const Text('更多'));
      }))));
      await tester.tap(find.text('更多'));
      await tester.pump();
      var peak = 0.0;
      for (var frame = 0; frame < 40; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
        peak = math.max(peak, menuScale(tester));
        if (frame == 6) {
          expectGlassUnfaded(find.descendant(of: find.byType(CampusOverlayGlass), matching: find.byWidgetPredicate((widget) => widget is CampusLightGlass && !widget.vibrancy)));
        }
      }
      await tester.pumpAndSettle();
      expect(peak, greaterThan(1.0));
      expect(menuScale(tester), moreOrLessEquals(1, epsilon: 1e-3));
      expect(campusOverlayDepth.value, 1);
      expect(find.descendant(of: find.byType(CampusOverlayGlass), matching: find.byWidgetPredicate((widget) => widget is CampusLightGlass && !widget.vibrancy)), findsOneWidget);
      final row = find.ancestor(of: find.text('删除记录'), matching: find.byType(InkWell)).first;
      expect(tester.getSize(row).height, greaterThanOrEqualTo(48));
      // 选中项只着选中色，不带对号（高对比度下才有）。
      expect(find.descendant(of: row, matching: find.byIcon(CampusIcons.check)), findsNothing);
      expect(tester.getSemantics(find.text('删除记录')), isSemantics(isSelected: true, hasSelectedState: true, isButton: true, hasTapAction: true, label: '删除记录'));
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('取消全部'), findsNothing);
      expect(find.text('更多'), findsOneWidget);
      expect(campusOverlayDepth.value, 0);
      await tester.tap(find.text('更多'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('取消全部'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('更多'));
      await tester.pumpAndSettle();
      await tester.tapAt(Offset.zero);
      await tester.pumpAndSettle();
      expect(results, [null, 'cancel', null]);
      expect(anchor.mounted, isTrue);
      expect(tester.takeException(), isNull);
    });

    testWidgets('减少动画时菜单直接到位不缩放；靠右下角向上、右对齐且不出屏', (tester) async {
      // 按钮离右缘100：左对齐会被屏幕夹回，只有右缘对齐时菜单右缘才与按钮一致。
      await tester.pumpWidget(host(reduceMotion: true, Align(alignment: Alignment.bottomRight, child: Padding(padding: const EdgeInsets.only(right: 100), child: Builder(builder: (context) => IconButton(tooltip: '更多操作', onPressed: () => showCampusMenu<String>(context, items: items), icon: const CampusIcon(CampusIcons.manage)))))));
      await tester.tap(find.byTooltip('更多操作'));
      await tester.pump();
      expect(menuScale(tester), 1);
      final anchor = tester.getRect(find.byType(IconButton));
      final menu = tester.getRect(find.byType(CampusOverlayGlass));
      final screen = tester.getRect(find.byType(Scaffold));
      expect(menu.bottom, lessThanOrEqualTo(anchor.top));
      expect(menu.right, moreOrLessEquals(anchor.right));
      expect(menu.width, greaterThanOrEqualTo(200));
      expect(screen.deflate(12).contains(menu.topLeft), isTrue);
      expect(tester.takeException(), isNull);
    });

    testWidgets('下拉字段：标签外观、等宽菜单、只在值变化时回调、禁用不弹出', (tester) async {
      final changes = <int>[];
      var enabled = true;
      await tester.pumpWidget(host(StatefulBuilder(builder: (context, setState) => Padding(
        padding: const EdgeInsets.all(24),
        child: Column(children: [
          CampusMenuField<int>(label: '开始节次', value: 2, items: [for (var period = 1; period <= 3; period++) CampusMenuItem(value: period, label: '第$period节')], onChanged: enabled ? changes.add : null),
          TextButton(onPressed: () => setState(() => enabled = false), child: const Text('禁用')),
        ]),
      ))));
      expect(find.descendant(of: find.byType(InputDecorator), matching: find.text('开始节次')), findsOneWidget);
      expect(find.text('第2节'), findsOneWidget);
      await tester.tap(find.text('第2节'));
      await tester.pumpAndSettle();
      expect(tester.getSize(find.byType(CampusOverlayGlass)).width, tester.getSize(find.byType(CampusMenuField<int>)).width);
      await tester.tap(find.text('第2节').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('第2节'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('第3节'));
      await tester.pumpAndSettle();
      expect(changes, [3]);
      await tester.tap(find.text('禁用'));
      await tester.pump();
      await tester.tap(find.byType(CampusMenuField<int>));
      await tester.pumpAndSettle();
      expect(find.byType(CampusOverlayGlass), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('完整档与简化档的弹层都只有单层背景模糊：杜绝嵌套饱和滤镜造成黑块与多遍开销', (tester) async {
      campusGlassReady.value = true;
      for (final mode in [CampusGlassMode.full, CampusGlassMode.reduced]) {
        await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: CampusGlassScope(mode: mode, capped: false, child: const Scaffold(body: Align(alignment: Alignment.bottomCenter, child: CampusSheetPanel(child: SizedBox(height: 300)))))));
        await tester.pump();
        expect(find.descendant(of: find.byType(CampusSheetPanel), matching: find.byType(BackdropFilter)), findsOneWidget, reason: mode.name);
      }
    });

    testWidgets('底部弹层为悬浮玻璃面板，返回键关闭，期间栏改实色', (tester) async {
      // 手机宽度；宽于640时系统弹层按M3居中限宽，边距另算。
      await tester.binding.setSurfaceSize(const Size(400, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      campusGlassReady.value = true;
      await tester.pumpWidget(host(Builder(builder: (context) => Center(child: TextButton(
        onPressed: () => showCampusSheet<void>(context: context, builder: (context) => DraggableScrollableSheet(
          expand: false,
          builder: (context, controller) => CampusSheetPanel(child: ListView(controller: controller, children: const [Text('原始成绩记录')])),
        )),
        child: const Text('详情'),
      )))));
      await tester.tap(find.text('详情'));
      await tester.pumpAndSettle();
      expect(find.descendant(of: find.byType(CampusSheetPanel), matching: find.byType(CampusLightGlass)), findsOneWidget);
      final panel = tester.getRect(find.byType(CampusOverlayGlass));
      final screen = tester.getRect(find.byType(Scaffold));
      expect([panel.left, screen.right - panel.right, screen.bottom - panel.bottom], [8, 8, 8]);
      expect(campusOverlayDepth.value, 1);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('原始成绩记录'), findsNothing);
      expect(campusOverlayDepth.value, 0);
      expect(tester.takeException(), isNull);
    });

    testWidgets('底部弹层长内容默认封顶在舒适半高（约 62%），轻点或上拉顶部指示条可展开至 88% 大档', (tester) async {
      await tester.binding.setSurfaceSize(const Size(400, 880));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      campusGlassReady.value = true;
      await tester.pumpWidget(host(Builder(builder: (context) => Center(child: TextButton(
        onPressed: () => showCampusSheet<void>(
          context: context,
          builder: (context) => CampusSheetPanel(
            child: ListView(
              shrinkWrap: true,
              children: [for (var i = 0; i < 20; i++) ListTile(title: Text('长列表项 $i'))],
            ),
          ),
        ),
        child: const Text('打开长弹层'),
      )))));
      await tester.tap(find.text('打开长弹层'));
      await tester.pumpAndSettle();
      final mediumRect = tester.getRect(find.byType(CampusOverlayGlass));
      // 默认半高约 880 * 0.62 = 545.6，上方保留近四成宿主空间。
      expect(mediumRect.height, closeTo(880 * .62, 2));
      expect(mediumRect.top, greaterThan(880 * .32));

      // 点按顶部拖拽指示条展开至 88% 大档。
      await tester.tapAt(Offset(mediumRect.center.dx, mediumRect.top + 7));
      await tester.pumpAndSettle();
      final largeRect = tester.getRect(find.byType(CampusOverlayGlass));
      expect(largeRect.height, closeTo(880 * .88, 2));

      // 向下拖动指示条收回半高档。
      await tester.dragFrom(Offset(largeRect.center.dx, largeRect.top + 7), const Offset(0, 180));
      await tester.pumpAndSettle();
      expect(tester.getRect(find.byType(CampusOverlayGlass)).height, closeTo(880 * .62, 2));
      expect(tester.takeException(), isNull);
    });
  });
}

class _FakeContext extends Fake implements BuildContext {}

// 记录被创建的次数：State 重新创建说明子树被整棵重建。
class _Mounted extends StatefulWidget {
  const _Mounted(this.onCreate);
  final VoidCallback onCreate;
  @override
  State<_Mounted> createState() => _MountedState();
}

class _MountedState extends State<_Mounted> {
  @override
  void initState() {
    super.initState();
    widget.onCreate();
  }

  @override
  Widget build(BuildContext context) => const SizedBox();
}
