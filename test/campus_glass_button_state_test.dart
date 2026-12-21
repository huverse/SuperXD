import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_material.dart';
import 'package:superxd/theme/campus_glass_surface.dart';
import 'package:superxd/theme/campus_glass_tier.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_light_glass.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_progress_ring.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/glass_panel.dart';
import 'package:superxd/toolbox/manga/manga_parts.dart';

void _tap() {}

// 切换进度时复用同一主题，避免把应用主题过渡计入环的帧回调。
final _theme = campusTheme();

const _states = Row(mainAxisSize: MainAxisSize.min, children: [
  CampusGlassCircleButton(size: 44, label: '常态', icon: CampusIcon(CampusIcons.filter), onPressed: _tap),
  CampusGlassCircleButton(size: 44, label: '禁用', icon: CampusIcon(CampusIcons.filter), onPressed: null),
  CampusGlassCircleButton(size: 44, label: '筛选', active: true, icon: CampusIcon(CampusIcons.filter), onPressed: _tap),
  CampusGlassCircleButton(size: 44, label: '已选禁用', active: true, icon: CampusIcon(CampusIcons.filter), onPressed: null),
  CampusGlassCircleButton(size: 44, label: '同步', busy: true, icon: CampusIcon(CampusIcons.sync), onPressed: null),
  CampusGlassCircleButton(size: 44, label: '停止', busy: true, progress: .65, icon: CampusIcon(CampusIcons.stop, size: 16), onPressed: _tap),
  CampusGlassCircleButton(size: 44, label: '提醒', badge: true, icon: CampusIcon(CampusIcons.reminder), onPressed: _tap),
]);

Widget _host(
  Widget child, {
  CampusPalette? palette,
  CampusGlassMode mode = CampusGlassMode.full,
  bool reduced = false,
}) => MaterialApp(
  theme: palette == null ? _theme : campusTheme(palette: palette),
  home: MediaQuery(
    data: MediaQueryData(disableAnimations: reduced),
    child: CampusGlassScope(
      mode: mode,
      capped: false,
      child: Scaffold(body: Center(child: child)),
    ),
  ),
);

double _contrast(Color a, Color b) {
  final x = a.computeLuminance(), y = b.computeLuminance();
  return (math.max(x, y) + .05) / (math.min(x, y) + .05);
}

Finder _inside(String label, Type type) => find.descendant(of: find.byTooltip(label), matching: find.byType(type));

Color _iconColor(WidgetTester tester, String label) => IconTheme.of(tester.element(_inside(label, Icon))).color!;

Color _fill(WidgetTester tester, String label, CampusGlassTier tier) {
  if (tier == CampusGlassTier.solid) {
    final boxes = find.descendant(of: _inside(label, CampusGlassSurface), matching: find.byType(DecoratedBox));
    return (tester.widget<DecoratedBox>(boxes.first).decoration as BoxDecoration).color!;
  }
  final spec = tester.widget<CampusLightGlass>(_inside(label, CampusLightGlass)).spec;
  if (label == '常态') {
    final palette = CampusPalette.of(tester.element(_inside(label, CampusLightGlass)));
    expect(spec, campusLightGlassSpec(palette, CampusGlassRole.control, tier));
  }
  return spec.fill;
}

// 直接取绘制命令，覆盖弧长、起点、描边和实际画笔颜色。
({Rect rect, double start, double sweep, Paint track, Paint arc}) _drawing(WidgetTester tester, Finder ring) {
  final finder = find.descendant(of: ring, matching: find.byType(CustomPaint));
  final paint = tester.widget<CustomPaint>(finder);
  final canvas = TestRecordingCanvas();
  paint.painter!.paint(canvas, tester.getSize(finder));
  final [oval, arc] = canvas.invocations.map((call) => call.invocation).toList();
  expect(oval.memberName, #drawOval);
  expect(arc.memberName, #drawArc);
  final args = arc.positionalArguments;
  expect(args.first, oval.positionalArguments.first);
  expect(args[3], isFalse);
  return (
    rect: args.first as Rect,
    start: args[1] as double,
    sweep: args[2] as double,
    track: oval.positionalArguments.last as Paint,
    arc: args.last as Paint,
  );
}

void main() {
  setUp(() {
    final ready = campusGlassReady.value;
    campusGlassReady.value = true;
    addTearDown(() => campusGlassReady.value = ready);
  });

  for (final palette in [...CampusPalette.values, ...CampusPalette.darkValues]) {
    for (final (mode, tier) in [
      (CampusGlassMode.full, CampusGlassTier.full),
      (CampusGlassMode.reduced, CampusGlassTier.minimal),
      (CampusGlassMode.off, CampusGlassTier.solid),
    ]) {
      testWidgets('圆钮状态、材质及合成对比度 ${palette.id} ${palette.brightness.name} ${tier.name}', (tester) async {
        await tester.pumpWidget(_host(_states, palette: palette, mode: mode));
        final solid = tier == CampusGlassTier.solid;
        for (final button in tester.widgetList<CampusGlassCircleButton>(find.byType(CampusGlassCircleButton))) {
          expect(_inside(button.label, BackdropFilter), solid ? findsNothing : findsOneWidget);
          expect(tester.getSize(find.byTooltip(button.label)), const Size.square(48));
        }
        expect(_iconColor(tester, '常态'), palette.primary);
        expect(_iconColor(tester, '禁用'), palette.onSurfaceVariant.withValues(alpha: .42));
        final idle = _fill(tester, '常态', tier);
        final disabled = _fill(tester, '禁用', tier);
        expect(disabled, isNot(palette.surfaceSelected));
        if (solid) {
          expect(idle, palette.glassFallback);
          expect(disabled, palette.surface);
        } else {
          expect(disabled.a, lessThan(1));
        }

        expect(_contrast(Colors.white, palette.accent), greaterThanOrEqualTo(4.5));
        final active = _fill(tester, '筛选', tier);
        if (solid) expect(active, palette.accent);
        expect(_fill(tester, '已选禁用', tier), isNot(active));
        for (final label in ['筛选', '已选禁用', '同步', '停止']) {
          final selected = label == '筛选' || label == '已选禁用';
          final color = _iconColor(tester, label);
          expect(color, selected ? Colors.white : palette.navAccent);
          final fill = _fill(tester, label, tier);
          if (!solid) {
            final spec = tester.widget<CampusLightGlass>(_inside(label, CampusLightGlass)).spec;
            expect(spec.sheen, isNull);
            expect(spec.rimFlow != null, tier == CampusGlassTier.full);
            expect(spec.rimSolid != null, tier == CampusGlassTier.minimal);
          }
          // 连最不利的透光背景也检查，避免只测纯色而漏掉浅燕麦白图标与深雾蓝进度环。
          for (final backdrop in [Colors.white, Colors.black, palette.backgroundBottom, palette.surface, palette.glassFallback]) {
            expect(_contrast(color, Color.alphaBlend(fill, backdrop)), greaterThanOrEqualTo(4.5), reason: '$label $backdrop');
          }
        }
        expect(_fill(tester, '同步', tier), _fill(tester, '停止', tier));
        final ring = _inside('停止', CampusProgressRing);
        expect(tester.getSize(ring), const Size.square(39));
        expect(tester.getCenter(ring), tester.getCenter(_inside('停止', Icon)));
        final drawing = _drawing(tester, ring);
        expect(drawing.rect, const Rect.fromLTRB(1.25, 1.25, 37.75, 37.75));
        expect(drawing.start, -math.pi / 2);
        expect(drawing.sweep, closeTo(.65 * 2 * math.pi, .0001));
        expect(drawing.arc.strokeWidth, 2.5);
        expect(drawing.arc.strokeCap, StrokeCap.round);
        expect(drawing.arc.color.toARGB32(), palette.navAccent.toARGB32());
        expect(drawing.track.color.toARGB32(), palette.navAccent.withValues(alpha: palette.isDark ? .24 : .18).toARGB32());
        expect(_drawing(tester, _inside('同步', CampusProgressRing)).sweep, closeTo(220 * math.pi / 180, .0001));
        final dots = tester.widgetList<DecoratedBox>(_inside('提醒', DecoratedBox)).where((box) =>
            box.decoration is BoxDecoration && (box.decoration as BoxDecoration).shape == BoxShape.circle);
        expect((dots.single.decoration as BoxDecoration).color, palette.attentionText);
        expect(_iconColor(tester, '提醒'), palette.primary);
        await tester.pumpWidget(const SizedBox.shrink());
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('减少动画直接用实色，未知进度保留静止的 240 度圆弧，读屏只有一个操作', (tester) async {
    for (final palette in [CampusPalette.values.first, CampusPalette.darkValues.first]) {
      for (final mode in [CampusGlassMode.full, CampusGlassMode.reduced, CampusGlassMode.off]) {
        await tester.pumpWidget(_host(_states, palette: palette, mode: mode, reduced: true));
        await tester.pumpAndSettle(const Duration(milliseconds: 100), EnginePhase.sendSemanticsUpdate, const Duration(seconds: 2));
        expect(find.byType(BackdropFilter), findsNothing);
        expect(_drawing(tester, _inside('同步', CampusProgressRing)).sweep, closeTo(4 * math.pi / 3, .0001));
        expect(_drawing(tester, _inside('停止', CampusProgressRing)).sweep, closeTo(.65 * 2 * math.pi, .0001));
        expect(tester.binding.transientCallbackCount, 0);
        expect(find.bySemanticsLabel('筛选'), findsOneWidget);
        expect(tester.getSemantics(find.bySemanticsLabel('筛选')), isSemantics(label: '筛选', isButton: true, isSelected: true, hasTapAction: true));
        expect(tester.getSemantics(find.bySemanticsLabel('已选禁用')), isSemantics(isSelected: true, isEnabled: false, hasTapAction: false));
        expect(tester.getSemantics(find.bySemanticsLabel('同步')), isSemantics(label: '同步', value: '进行中', isEnabled: false, hasTapAction: false));
        expect(tester.getSemantics(find.bySemanticsLabel('停止')), isSemantics(label: '停止', value: '65%', hasTapAction: true));
      }
    }
  });

  testWidgets('只有不定进度持续出帧，确定值平滑续接，静止与卸载不留帧回调', (tester) async {
    var taps = 0;
    Future<void> show({bool busy = true, double? progress, bool reduced = false, bool active = false}) async {
      await tester.pumpWidget(_host(CampusGlassCircleButton(
        label: '操作',
        busy: busy,
        active: active,
        progress: progress,
        onPressed: () => taps++,
        icon: const CampusIcon(CampusIcons.stop, size: 16),
      ), mode: CampusGlassMode.off, reduced: reduced));
    }
    final ring = find.byType(CampusProgressRing);
    double sweep() => _drawing(tester, ring).sweep;
    await show(busy: false, progress: .3);
    await tester.pumpAndSettle();
    expect(ring, findsNothing);
    expect(tester.binding.transientCallbackCount, 0);
    await show(busy: false, active: true);
    await tester.pump();
    expect(tester.binding.transientCallbackCount, 0);
    await show(progress: 0, active: true);
    await tester.pump();
    expect(tester.getSize(ring), const Size.square(47));
    expect(_iconColor(tester, '操作'), CampusPalette.values.first.navAccent);
    expect(tester.getSemantics(find.bySemanticsLabel('操作')), isSemantics(isSelected: true, value: '进行中'));
    final start = _drawing(tester, ring).start;
    await tester.pump(const Duration(milliseconds: 275));
    expect(_drawing(tester, ring).start, closeTo(start + math.pi / 2, .001));
    expect(tester.binding.transientCallbackCount, greaterThan(0));
    await show(progress: -.1, reduced: true);
    await tester.pump();
    expect(sweep(), closeTo(4 * math.pi / 3, .0001));
    expect(tester.binding.transientCallbackCount, 0);
    await show();
    await tester.pump();
    expect(tester.binding.transientCallbackCount, greaterThan(0));
    await show(progress: .01);
    await tester.pump();
    expect(sweep(), closeTo(.05 * 2 * math.pi, .0001));
    expect(tester.binding.transientCallbackCount, 0);
    await show(progress: .8);
    await tester.pump(const Duration(milliseconds: 60));
    final middle = sweep();
    expect(middle, inExclusiveRange(.05 * 2 * math.pi, .8 * 2 * math.pi));
    await show(progress: 1.1);
    expect(sweep(), closeTo(middle, .0001));
    await tester.pump(const Duration(milliseconds: 200));
    expect(sweep(), closeTo(2 * math.pi, .0001));
    expect(tester.binding.transientCallbackCount, 0);
    await tester.tap(find.byTooltip('操作'));
    expect(taps, 1);
    await tester.pumpAndSettle(const Duration(milliseconds: 100), EnginePhase.sendSemanticsUpdate, const Duration(seconds: 2));
    await show();
    await tester.pump();
    await show(busy: false);
    await tester.pump();
    expect(ring, findsNothing);
    expect(tester.binding.transientCallbackCount, 0);
    await show();
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.binding.transientCallbackCount, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('简化浮层内的圆钮只借用父面板的一次背景模糊', (tester) async {
    await tester.pumpWidget(_host(const CampusOverlayGlass(radius: 24, child: _states), mode: CampusGlassMode.reduced));
    expect(find.byType(BackdropFilter), findsOneWidget);
    expect(find.descendant(of: find.byType(CampusGlassCircleButton), matching: find.byType(BackdropFilter)), findsNothing);
    expect(find.byWidgetPredicate((widget) => widget.runtimeType.toString().contains('FrostRows')), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });

  testWidgets('章节下载复用进度环，隐藏和减少动画时停止旋转', (tester) async {
    Future<void> show(double progress, {bool visible = true, bool reduced = false}) => tester.pumpWidget(_host(
      TickerMode(
        enabled: visible,
        child: MangaProgressRing(progress: progress, child: const CampusIcon(CampusIcons.pause, size: 20)),
      ),
      reduced: reduced,
    ));
    final ring = find.byType(CampusProgressRing);
    await show(0);
    await tester.pump();
    expect(tester.getSize(ring), const Size.square(32));
    expect(IconTheme.of(tester.element(find.byType(Icon))).color, CampusPalette.values.first.navAccent);
    final first = _drawing(tester, ring);
    await tester.pump(const Duration(milliseconds: 200));
    expect(_drawing(tester, ring).start, isNot(first.start));
    for (final reduced in [false, true]) {
      await show(0, visible: reduced, reduced: reduced);
      await tester.pump();
      expect(_drawing(tester, ring).sweep, closeTo(4 * math.pi / 3, .0001));
      expect(tester.binding.transientCallbackCount, 0);
    }
    await show(.3);
    expect(_drawing(tester, ring).sweep, closeTo(.3 * 2 * math.pi, .0001));
    expect(tester.getSemantics(ring), isSemantics(value: '30%'));
    expect(tester.takeException(), isNull);
  });
}
