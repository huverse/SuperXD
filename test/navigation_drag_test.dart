import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart' as liquid;

import 'package:superxd/page/shell_page.dart';
import 'package:superxd/theme/campus_glass_tier.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_navigation_bar.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/glass_panel.dart';

Future<void> _mount(WidgetTester tester, List<int> changes, {bool rtl = false}) async {
  var selected = 0;
  await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: Directionality(textDirection: rtl ? TextDirection.rtl : TextDirection.ltr, child: Scaffold(body: StatefulBuilder(builder: (context, setState) => Align(alignment: Alignment.bottomCenter, child: DragNavigationBar(selected: selected, onSelected: (index) {changes.add(index);setState(() => selected = index);})))))));
  await tester.pumpAndSettle();
}
Finder get _capsule => find.byKey(const ValueKey('navigation-capsule'));
Finder get _pointLight => find.byKey(const ValueKey('navigation-point-light'));

HarmonyBarLightPainter _lightPainter(WidgetTester tester) =>
    tester.widget<CustomPaint>(_pointLight).painter! as HarmonyBarLightPainter;

void main() {
  testWidgets('栏目变化时重算边界，操作条与栏目交接只保留一层玻璃且不再提交旧手势', (tester) async {
    campusGlassReady.value = true;
    addTearDown(() => campusGlassReady.value = false);
    final selected = <int>[];
    var actions = 0;
    Future<void> mount(int count, {bool replacing = false}) => tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      home: Scaffold(body: Align(alignment: Alignment.bottomCenter, child: CampusNavigationBar(
        items: [
          for (var i = 0; i < count; i++) CampusNavItem(label: '第$i', icon: CampusIcons.library),
        ],
        selected: count - 1,
        onSelected: selected.add,
        replacement: TextButton(onPressed: () => actions++, child: const Text('操作')),
        showReplacement: replacing,
      ))),
    ));
    await mount(4);
    await mount(5);
    await tester.pumpAndSettle();
    expect(_lightPainter(tester).count, 5);
    expect(tester.getCenter(_capsule).dx, closeTo(tester.getCenter(find.text('第4')).dx, .1));
    final drag = await tester.startGesture(tester.getCenter(find.text('第4')));
    await drag.moveTo(tester.getCenter(find.text('第2')));
    await tester.pump();
    final panel = tester.element(find.byType(GlassPanel));
    await mount(5, replacing: true);
    await tester.pump(const Duration(milliseconds: 90));
    expect(tester.element(find.byType(GlassPanel)), same(panel));
    expect(find.byType(BackdropFilter), findsOneWidget);
    expect(find.text('第2').hitTestable(), findsNothing);
    await drag.up();
    await tester.pumpAndSettle();
    expect(selected, isEmpty);
    expect(find.text('第2'), findsNothing);
    await tester.tap(find.text('操作'));
    expect(actions, 1);
    await mount(4);
    await tester.pumpAndSettle();
    expect(_lightPainter(tester).count, 4);
    expect(find.text('操作'), findsNothing);
    expect(tester.getCenter(_capsule).dx, closeTo(tester.getCenter(find.text('第3')).dx, .1));
  });

  testWidgets('底栏连续跟手，栏外静止不复位，栏外抬手选最近模块', (tester) async {
    final changes = <int>[];await _mount(tester, changes);
    final first = tester.getCenter(find.text('今天')), second = tester.getCenter(find.text('服务'));
    final gesture = await tester.startGesture(first);
    await gesture.moveTo(Offset(first.dx + 30, first.dy - 120));await tester.pump();
    final targetX = first.dx + (second.dx - first.dx) * .68;
    await gesture.moveTo(Offset(targetX, first.dy - 200));await tester.pump();
    expect(tester.getCenter(_capsule).dx, closeTo(targetX, .1));expect(changes, isEmpty);
    await tester.pump(const Duration(seconds: 1));expect(tester.getCenter(_capsule).dx, closeTo(targetX, .1));
    await gesture.up();await tester.pump();
    expect(changes, [1]);expect(tester.getCenter(_capsule).dx, closeTo(targetX, .1));
    await tester.pump(const Duration(milliseconds: 90));
    final middle = tester.getCenter(_capsule).dx;
    expect(middle, greaterThan(targetX));expect(middle, lessThan(second.dx));
    await tester.pumpAndSettle();expect(tester.getCenter(_capsule).dx, closeTo(second.dx, .1));expect(changes,[1]);
  });

  testWidgets('光随指动与吸附动画逐帧复用图文，拖过分界只刷新切换的两项', (tester) async {
    campusGlassReady.value = true;
    addTearDown(() => campusGlassReady.value = false);
    final changes = <int>[];
    await _mount(tester, changes);
    List<(CampusMorphIcon, Text)> items() {
      final icons = tester.widgetList<CampusMorphIcon>(find.byType(CampusMorphIcon)).toList();
      final labels = tester.widgetList<Text>(find.byType(Text)).toList();
      return [for (var index = 0; index < 4; index++) (icons[index], labels[index])];
    }
    final start = tester.getCenter(find.text('今天'));
    final second = tester.getCenter(find.text('服务'));
    final initial = items();
    final drag = await tester.startGesture(start);
    await tester.pump(const Duration(milliseconds: 32));
    await drag.moveTo(Offset.lerp(start, second, .32)!);
    await tester.pump(const Duration(milliseconds: 16));
    expect(items(), initial);
    await drag.moveTo(Offset.lerp(start, second, .75)!);
    await tester.pump(const Duration(milliseconds: 16));
    expect(tester.widget<Text>(find.text('服务')).style!.fontWeight, FontWeight.w600);
    final moved = items();
    expect(moved.skip(2), initial.skip(2), reason: '拖动预览今天→服务时复用消息、我的');
    expect(moved[0].$1.selected, isTrue, reason: '预览只改颜色，松手才切换图标');
    await drag.moveTo(Offset.lerp(start, second, .85)!);
    await tester.pump(const Duration(milliseconds: 16));
    expect(items(), moved);
    await drag.up();
    await tester.pumpAndSettle();
    expect(changes, [1]);
    final beforeTap = items();
    await tester.tap(find.text('我的'));
    await tester.pump();
    final committed = items();
    expect(committed[0], beforeTap[0]);
    expect(committed[2], beforeTap[2]);
    expect(committed.map((item) => item.$1.selected), [false, false, false, true]);
    for (var frame = 0; frame < 8; frame++) {
      await tester.pump(const Duration(milliseconds: 24));
      expect(items(), committed);
      expect(find.byType(BackdropFilter), findsOneWidget);
    }
    await tester.pumpAndSettle();
    expect(changes, [1, 3]);
  });

  testWidgets('取消不同于栏外松手，第二个指针不能结束第一指针拖动', (tester) async {
    final changes = <int>[];await _mount(tester, changes);
    final start = tester.getCenter(find.text('今天')), end = tester.getCenter(find.text('我的'));
    final drag = await tester.startGesture(start, pointer: 1);
    await drag.moveTo(Offset(end.dx, end.dy - 100));await tester.pump();
    final second = await tester.startGesture(tester.getCenter(find.text('服务')), pointer: 2);
    await second.up();await tester.pump();
    expect(changes, isEmpty);expect(tester.getCenter(_capsule).dx, closeTo(end.dx,.1));
    await drag.cancel();await tester.pumpAndSettle();expect(changes,isEmpty);expect(tester.getCenter(_capsule).dx,closeTo(start.dx,.1));
  });

  testWidgets('左右超界钳制，底栏下方松手同样提交，不重复提交当前模块', (tester) async {
    final changes=<int>[];await _mount(tester,changes);
    var drag=await tester.startGesture(tester.getCenter(find.text('今天')));
    await drag.moveTo(const Offset(1000,650));await tester.pump();
    expect(tester.getCenter(_capsule).dx,closeTo(tester.getCenter(find.text('我的')).dx,.1));
    await drag.up();await tester.pumpAndSettle();expect(changes,[3]);
    drag=await tester.startGesture(tester.getCenter(find.text('我的')));
    await drag.moveTo(const Offset(1100,650));await drag.up();await tester.pumpAndSettle();expect(changes,[3]);
    drag=await tester.startGesture(tester.getCenter(find.text('我的')));
    await drag.moveTo(const Offset(-100,650));await drag.up();await tester.pumpAndSettle();expect(changes,[3,0]);
  });

  testWidgets('RTL位置与模块对应且快速重拖不回跳已选槽位', (tester) async {
    final changes=<int>[];await _mount(tester,changes,rtl:true);
    final first=tester.getCenter(find.text('今天')), last=tester.getCenter(find.text('我的'));
    expect(tester.getCenter(_capsule).dx,closeTo(first.dx,.1));
    final drag=await tester.startGesture(first);await drag.moveTo(Offset(last.dx+25,last.dy-100));await drag.up();await tester.pump(const Duration(milliseconds:40));
    final position=tester.getCenter(_capsule);
    final next=await tester.startGesture(position);await tester.pump();expect(tester.getCenter(_capsule).dx,closeTo(position.dx,.1));
    await next.moveTo(Offset(first.dx,first.dy-100));await tester.pump();await next.up();await tester.pumpAndSettle();expect(changes,[3,0]);
  });

  testWidgets('鸿蒙 HdsTabs 光随指动：常规态无内层选中胶囊框，触控与拖动即时点亮激活色径向光晕与跑道流光，松手平滑消散；减少动画与实色关闭档不发光，高对比度补轮廓框', (tester) async {
    campusGlassReady.value = true;
    addTearDown(() => campusGlassReady.value = false);
    Future<void> mount(MediaQueryData media, {CampusGlassMode mode = CampusGlassMode.full}) => tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        home: MediaQuery(
          data: media,
          child: CampusGlassScope(
            mode: mode,
            capped: false,
            child: Scaffold(
              body: Align(
                alignment: Alignment.bottomCenter,
                child: DragNavigationBar(selected: 0, onSelected: (_) {}),
              ),
            ),
          ),
        ),
      ),
    );
    await mount(const MediaQueryData());
    await tester.pumpAndSettle();
    // 全程不挂载重型折射着色器指示器；常规模式去掉内层选中胶囊框，当前项文字直染 navAccent。
    expect(find.byType(liquid.AnimatedGlassIndicator), findsNothing);
    expect(tester.widget(_capsule), isA<SizedBox>());
    final palette = CampusPalette.values.first;
    expect(tester.widget<Text>(find.text('今天')).style?.color, palette.navAccent);
    expect(tester.widget<Text>(find.text('服务')).style?.color, palette.onSurfaceVariant);
    expect(_lightPainter(tester).intensity, 0);

    final panelRect = tester.getRect(find.byType(GlassPanel));
    final drag = await tester.startGesture(tester.getCenter(find.text('今天')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(find.byType(liquid.AnimatedGlassIndicator), findsNothing);
    expect(_lightPainter(tester).intensity, greaterThan(0));

    final messageCenter = tester.getCenter(find.text('消息'));
    await drag.moveTo(Offset(messageCenter.dx, messageCenter.dy - 140));
    await tester.pump();
    final centerOuter = _lightPainter(tester).centerForSize(panelRect.size);
    expect(panelRect.left + centerOuter.dx, closeTo(messageCenter.dx, .5));
    // 离栏纵向拖动时光源仍钳制在栏内跑道高度内，不飞出栏外消失。
    expect(centerOuter.dy, inInclusiveRange(panelRect.height * .22, panelRect.height * .80));
    expect(tester.widget<Text>(find.text('消息')).style?.color, palette.navAccent);

    await drag.up();
    await tester.pumpAndSettle();
    expect(_lightPainter(tester).intensity, 0);

    // 减少动画、关闭玻璃档不触发点光源；高对比度模式绘清晰内轮廓框。
    await mount(const MediaQueryData(disableAnimations: true));
    final reduced = await tester.startGesture(tester.getCenter(find.text('今天')));
    await tester.pump(const Duration(milliseconds: 200));
    expect(_lightPainter(tester).intensity, 0);
    await reduced.up();
    await tester.pumpAndSettle();

    await mount(const MediaQueryData(), mode: CampusGlassMode.off);
    final solid = await tester.startGesture(tester.getCenter(find.text('今天')));
    await tester.pump(const Duration(milliseconds: 200));
    expect(_lightPainter(tester).intensity, 0);
    await solid.up();
    await tester.pumpAndSettle();

    await mount(const MediaQueryData(highContrast: true));
    expect(tester.widget(_capsule), isA<DecoratedBox>());
    expect(tester.takeException(), isNull);
  });

  testWidgets('跨槽快按切栏直接点亮目标项且不闪亮中间槽位，驻留按住不拖松手照样提交并消散光源', (tester) async {
    campusGlassReady.value = true;
    addTearDown(() => campusGlassReady.value = false);
    var selected = 0;
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      home: CampusGlassScope(
        mode: CampusGlassMode.full,
        capped: false,
        child: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => Align(
              alignment: Alignment.bottomCenter,
              child: DragNavigationBar(selected: selected, onSelected: (index) => setState(() => selected = index)),
            ),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    final palette = CampusPalette.values.first;
    await tester.tap(find.text('我的'));
    await tester.pump();
    expect(selected, 3);
    expect(tester.widget<Text>(find.text('我的')).style?.color, palette.navAccent);
    for (var step = 0; step < 6; step++) {
      await tester.pump(const Duration(milliseconds: 30));
      expect(tester.widget<Text>(find.text('服务')).style?.color, palette.onSurfaceVariant);
      expect(tester.widget<Text>(find.text('消息')).style?.color, palette.onSurfaceVariant);
      expect(tester.widget<Text>(find.text('我的')).style?.color, palette.navAccent);
    }
    await tester.pumpAndSettle();
    expect(tester.getCenter(_capsule).dx, closeTo(tester.getCenter(find.text('我的')).dx, .1));

    final hold = await tester.startGesture(tester.getCenter(find.text('服务')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 180));
    expect(_lightPainter(tester).intensity, greaterThan(.8));
    expect(tester.widget<Text>(find.text('服务')).style?.color, palette.navAccent);
    await hold.up();
    await tester.pumpAndSettle();
    expect(selected, 1);
    expect(_lightPainter(tester).intensity, 0);
  });

  testWidgets('快速拖动后手指停住并伴有高频触控微抖时速度迅速归零、不持续排帧，两端滑超界时光源饱满贴合圆弧端帽', (tester) async {
    campusGlassReady.value = true;
    addTearDown(() => campusGlassReady.value = false);
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      home: CampusGlassScope(
        mode: CampusGlassMode.full,
        capped: false,
        child: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: DragNavigationBar(selected: 0, onSelected: (_) {}),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    final panel = tester.getRect(find.byType(GlassPanel));
    final start = tester.getCenter(find.text('今天'));
    final stop = tester.getCenter(find.text('消息'));
    var elapsed = Duration.zero;
    final drag = await tester.startGesture(start);
    for (var step = 1; step <= 4; step++) {
      elapsed += const Duration(milliseconds: 16);
      await drag.moveTo(Offset.lerp(start, stop, step / 4)!, timeStamp: elapsed);
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(_lightPainter(tester).intensity, greaterThan(0));
    expect(_lightPainter(tester).currentVelocity.abs(), greaterThan(0));
    expect(panel.width, greaterThan(0));

    // 模拟手指停在原处、高采样率电容屏每 4ms 产生 ±0.4dp 微抖：速度须衰减归零并停掉帧调度。
    for (var tick = 0; tick < 16; tick++) {
      elapsed += const Duration(milliseconds: 4);
      final jitter = tick.isEven ? .4 : -.4;
      await drag.moveTo(Offset(stop.dx + jitter, stop.dy), timeStamp: elapsed);
      await tester.pump(const Duration(milliseconds: 4));
    }
    await tester.pump(const Duration(milliseconds: 80));
    expect(_lightPainter(tester).currentVelocity, 0);
    expect(tester.binding.hasScheduledFrame, isFalse);

    // 滑出左右边界时光源圆心内敛在两端圆弧帽内。
    elapsed += const Duration(milliseconds: 16);
    await drag.moveTo(Offset(panel.right + 120, stop.dy), timeStamp: elapsed);
    await tester.pump(const Duration(milliseconds: 16));
    expect(_lightPainter(tester).centerForSize(panel.size).dx, lessThan(panel.width));
    await drag.up();
    await tester.pumpAndSettle();
  });

  testWidgets('鸿蒙果冻弹性物理：按压充盈鼓起、离栏二维阻尼牵引与液态水滴拉伸，松手欠阻尼回弹后彻底旁路矩阵零排帧', (tester) async {
    campusGlassReady.value = true;
    addTearDown(() => campusGlassReady.value = false);
    var selected = 0;
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      home: CampusGlassScope(
        mode: CampusGlassMode.full,
        capped: false,
        child: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => Align(
              alignment: Alignment.bottomCenter,
              child: DragNavigationBar(
                selected: selected,
                onSelected: (index) => setState(() => selected = index),
              ),
            ),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    final jellyShell = find.byKey(const ValueKey('navigation-jelly-shell'));
    Matrix4 matrix() => tester.widget<Transform>(jellyShell).transform;
    // 静息态传入单位矩阵，RenderTransform 不创建离屏 TransformLayer。
    expect(matrix().isIdentity(), isTrue);
    expect(tester.renderObject(jellyShell).debugLayer, isNull);

    final today = tester.getCenter(find.text('今天'));
    final mine = tester.getCenter(find.text('我的'));
    var elapsed = Duration.zero;
    final gesture = await tester.startGesture(today);
    await tester.pump();
    for (var i = 0; i < 6; i++) {
      elapsed += const Duration(milliseconds: 16);
      await tester.pump(const Duration(milliseconds: 16));
    }
    // 按压充盈：横纵双轴均鼓起放大。
    expect(matrix().entry(0, 0), greaterThan(1.015));
    expect(matrix().entry(1, 1), greaterThan(1.035));

    // 往上方与右端帽外侧快速牵引：跑道向上负向位移、向右弹性牵引，且水滴光源沿滑速拉长。
    for (var step = 1; step <= 4; step++) {
      elapsed += const Duration(milliseconds: 16);
      await gesture.moveTo(
        Offset(
          today.dx + (mine.dx + 90 - today.dx) * (step / 4),
          today.dy - 110,
        ),
        timeStamp: elapsed,
      );
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(matrix().getTranslation().y, lessThan(-2.0), reason: '向上离栏牵引时整栏果冻上浮');
    expect(matrix().getTranslation().x, greaterThan(1.5), reason: '拉出右端帽时跑道向右弹性延伸');
    expect(_lightPainter(tester).jellyStretchX, greaterThan(1.08), reason: '高速横滑与端帽牵引下液态水滴椭圆拉长');

    // 松手欠阻尼果冻回弹：回落途中经过 < 1 的微压缩再收敛归零并摘除 Transform。
    await gesture.up();
    var minScaleY = matrix().entry(1, 1);
    for (var frame = 0; frame < 28; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
      if (jellyShell.evaluate().isNotEmpty) {
        final sy = matrix().entry(1, 1);
        if (sy < minScaleY) minScaleY = sy;
      }
    }
    expect(minScaleY, lessThan(1.0), reason: '松手具备果冻欠阻尼轻回弹');
    await tester.pumpAndSettle();
    expect(selected, 3);
    expect(matrix().isIdentity(), isTrue, reason: '回弹停稳后恢复严格单位矩阵');
    expect(tester.renderObject(jellyShell).debugLayer, isNull, reason: '单位矩阵下零 TransformLayer 合成开销');
    expect(tester.binding.hasScheduledFrame, isFalse);
  });
}
