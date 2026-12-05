import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart' as liquid;

import 'package:superxd/page/shell_page.dart';
import 'package:superxd/theme/campus_glass_tier.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/glass_panel.dart';

Future<void> _mount(WidgetTester tester, List<int> changes, {bool rtl = false}) async {
  var selected = 0;
  await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: Directionality(textDirection: rtl ? TextDirection.rtl : TextDirection.ltr, child: Scaffold(body: StatefulBuilder(builder: (context, setState) => Align(alignment: Alignment.bottomCenter, child: DragNavigationBar(selected: selected, onSelected: (index) {changes.add(index);setState(() => selected = index);})))))));
  await tester.pumpAndSettle();
}
Finder get _capsule => find.byKey(const ValueKey('navigation-capsule'));

void main() {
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

  testWidgets('满档拖动时升起玻璃透镜，回位后落回；减少动画不升起', (tester) async {
    campusGlassReady.value = true;
    addTearDown(() => campusGlassReady.value = false);
    Future<void> mount(MediaQueryData media) => tester.pumpWidget(MaterialApp(theme: campusTheme(), home: MediaQuery(data: media, child: CampusGlassScope(mode: CampusGlassMode.full, capped: false, child: Scaffold(body: Align(alignment: Alignment.bottomCenter, child: DragNavigationBar(selected: 0, onSelected: (_) {})))))));
    await mount(const MediaQueryData());
    final lens = find.byType(liquid.AnimatedGlassIndicator);
    expect(lens, findsNothing);
    final drag = await tester.startGesture(tester.getCenter(find.text('今天')));
    // 动画首帧只记录起点，下一帧才推进升起进度。
    await tester.pump();await tester.pump(const Duration(milliseconds: 80));
    await drag.moveTo(tester.getCenter(find.text('消息')));await tester.pump();
    expect(lens, findsOneWidget);
    // 指示器的渲染框是整条栏，透镜按 exactOffset/exactWidth 放在其中，须与静态胶囊几何一致。
    final indicator = tester.widget<liquid.AnimatedGlassIndicator>(lens), capsule = tester.getRect(_capsule);
    expect(tester.getRect(lens).left + 4 + indicator.exactOffset!, closeTo(capsule.left, .1));
    expect(indicator.exactWidth, closeTo(capsule.width, .1));
    // 透镜是栏玻璃的兄弟层（不被栏的形状裁剪），拖动时向四周鼓出、上下超出栏沿；镜下的静止胶囊随之淡出，不在镜内留色块。
    expect(find.ancestor(of: lens, matching: find.byType(GlassPanel)), findsNothing);
    // 静止胶囊距栏内区 4、内区距栏外沿 4：上下鼓出超过 8 才越过栏沿。
    expect(indicator.expansion.vertical / 2, greaterThan(8));
    expect(tester.widget<Opacity>(find.ancestor(of: _capsule, matching: find.byType(Opacity)).first).opacity, lessThan(1));
    await drag.up();await tester.pumpAndSettle();
    expect(tester.widget<Opacity>(find.ancestor(of: _capsule, matching: find.byType(Opacity)).first).opacity, 1);
    expect(lens, findsNothing);
    await mount(const MediaQueryData(disableAnimations: true));
    final reduced = await tester.startGesture(tester.getCenter(find.text('今天')));await tester.pump(const Duration(milliseconds: 200));
    expect(lens, findsNothing);
    await reduced.up();await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  // [人工决策-2026-12-05 14:02:06] 普通快按切栏只滑胶囊与图标形变，不挂载折射玻璃透镜；按住不拖直接松手也能回落。
  testWidgets('满档快按切栏不挂载玻璃透镜，按住升起后不拖松手照样落回', (tester) async {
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
    final lens = find.byType(liquid.AnimatedGlassIndicator);
    await tester.tap(find.text('服务'));
    await tester.pump();
    expect(selected, 1);
    expect(lens, findsNothing);
    await tester.pump(const Duration(milliseconds: 90));
    expect(lens, findsNothing);
    await tester.pumpAndSettle();
    expect(tester.getCenter(_capsule).dx, closeTo(tester.getCenter(find.text('服务')).dx, .1));

    final hold = await tester.startGesture(tester.getCenter(find.text('消息')));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump(const Duration(milliseconds: 40));
    expect(lens, findsOneWidget);
    await hold.up();
    await tester.pumpAndSettle();
    expect(selected, 2);
    expect(lens, findsNothing);
    expect(tester.widget<Opacity>(find.ancestor(of: _capsule, matching: find.byType(Opacity)).first).opacity, 1);
  });

  testWidgets('快速拖动后手指停住并伴有高频触控微抖时果冻速度迅速归零、不持续抖动排帧，透镜两端与栏边齐平', (tester) async {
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
    final lens = find.byType(liquid.AnimatedGlassIndicator);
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
    expect(lens, findsOneWidget);
    final moving = tester.widget<liquid.AnimatedGlassIndicator>(lens);
    expect(moving.velocity.abs(), greaterThan(0));
    expect(moving.paintInnerShadow, isFalse);
    // 静止胶囊距栏外沿 12，横向鼓出恰好 12：落到首尾槽时透镜外沿不悬出底栏之外。
    expect(moving.expansion, const EdgeInsets.symmetric(horizontal: 12, vertical: 10));
    expect(panel.width, greaterThan(0));

    // 模拟手指停在原处、高采样率电容屏每 4ms 产生 ±0.4dp 微抖：速度须衰减归零并停掉帧调度。
    for (var tick = 0; tick < 16; tick++) {
      elapsed += const Duration(milliseconds: 4);
      final jitter = tick.isEven ? .4 : -.4;
      await drag.moveTo(Offset(stop.dx + jitter, stop.dy), timeStamp: elapsed);
      await tester.pump(const Duration(milliseconds: 4));
    }
    await tester.pump(const Duration(milliseconds: 60));
    expect(tester.widget<liquid.AnimatedGlassIndicator>(lens).velocity, 0);
    expect(tester.binding.hasScheduledFrame, isFalse);
    await drag.up();
    await tester.pumpAndSettle();
  });
}
