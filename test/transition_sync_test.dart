import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/animated_branches.dart';
import 'package:superxd/theme/campus_side_drawer.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_motion.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/native_glass.dart';
import 'package:superxd/page/date_rail.dart';

void main() {
  testWidgets('遮罩弹窗共享进度、不套整屏可变模糊，正反向都无骤变且可点击遮罩取消', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        home: Builder(
          builder: (context) => Scaffold(
            body: Column(children: [
              TextButton(
                onPressed: () => showCampusDialog<void>(
                  context: context,
                  builder: (context) => const CampusGlassDialog(content: Text('旧库提示')),
                ),
                child: const Text('打开'),
              ),
              TextButton(
                onPressed: () => showCampusDialog<void>(
                  context: context,
                  glassPanel: false,
                  builder: (context) => const AlertDialog(content: Text('选择开学日')),
                ),
                child: const Text('日期'),
              ),
            ]),
          ),
        ),
      ),
    );
    // [人工决策-2026-12-05 14:02:06] 面板显隐与暗色遮罩取同一条路由进度，不再给遮罩套逐帧变半径的整屏 BackdropFilter。
    Future<void> expectShared(String text, double Function() panelOpacity) async {
      final route = ModalRoute.of(tester.element(find.text(text)))!;
      expect(route.animation!.value, 0);
      expect(find.byType(BackdropFilter), findsNothing);
      for (final elapsed in [75, 75, 75]) {
        await tester.pump(Duration(milliseconds: elapsed));
        final t = Curves.easeInOutCubic.transform(route.animation!.value);
        expect(find.byType(BackdropFilter), findsNothing);
        expect(panelOpacity(), closeTo(t, .0001));
      }
    }
    await tester.tap(find.text('日期'));
    await tester.pump();
    await expectShared('选择开学日', () => tester.widgetList<Opacity>(find.ancestor(of: find.text('选择开学日'), matching: find.byType(Opacity))).first.opacity);
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    await tester.tap(find.text('打开'));
    await tester.pump();
    final route = ModalRoute.of(tester.element(find.text('旧库提示')))!;
    await expectShared('旧库提示', () => tester.widgetList<FadeTransition>(find.ancestor(of: find.text('旧库提示'), matching: find.byType(FadeTransition))).first.opacity.value);
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(5, 5));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    expect(route.animation!.value, lessThan(1));
    expect(route.animation!.value, greaterThan(0));
    await tester.pumpAndSettle();
    expect(find.text('旧库提示'), findsNothing);
    expect(find.byType(BackdropFilter), findsNothing);
  });
  testWidgets('旧页在新页面超过半程时仍连续退场而非提前清空', (tester) async {
    final first = AnimationController(vsync: tester, value: 1),
        next = AnimationController(vsync: tester, value: .6);
    addTearDown(first.dispose);
    addTearDown(next.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) =>
              campusPageTransition(context, first, next, const Text('旧页面')),
        ),
      ),
    );
    // 旧页随新页同一进度整屏推出，仍在屏内，且不靠淡出（玻璃在半透明图层下取不到背景）。
    final width = tester.getSize(find.byType(MaterialApp)).width;
    final left = tester.getTopLeft(find.text('旧页面')).dx;
    expect(left, closeTo(-width * campusSpringCurve.transform(.6), .5));
    expectUnfaded(find.text('旧页面'));
  });
  testWidgets('页面推入与返回：新旧页整屏并排平移不重叠，全程不淡入淡出', (tester) async {
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      navigatorKey: navigator,
      home: const SizedBox.expand(child: Text('旧页面')),
    ));
    final width = tester.getSize(find.byType(MaterialApp)).width;
    navigator.currentState!.push(CampusPageRoute<void>(builder: (context) => const SizedBox.expand(child: Text('新页面'))));
    await tester.pump();
    for (final elapsed in [90, 90, 90]) {
      await tester.pump(Duration(milliseconds: elapsed));
      final previous = tester.getTopLeft(find.text('旧页面')).dx, next = tester.getTopLeft(find.text('新页面')).dx;
      expect(previous, lessThan(0));
      expect(next, closeTo(previous + width, .5));
      expectUnfaded(find.text('旧页面'));
      expectUnfaded(find.text('新页面'));
    }
    await tester.pumpAndSettle();
    navigator.currentState!.pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    final previous = tester.getTopLeft(find.text('旧页面')).dx, next = tester.getTopLeft(find.text('新页面')).dx;
    expect(next, inExclusiveRange(0, width));
    expect(next, closeTo(previous + width, .5));
    expectUnfaded(find.text('新页面'));
    await tester.pumpAndSettle();
    expect(find.text('新页面'), findsNothing);
  });
  testWidgets('鸿蒙推入与返回在同一物理像素交接，保持曲线与首尾位置', (tester) async {
    debugCampusOhosOverride = true;
    addTearDown(() => debugCampusOhosOverride = null);
    const pixels = 1321.0;
    const dpr = 3.375;
    tester.view
      ..devicePixelRatio = dpr
      ..physicalSize = const Size(pixels, 2848);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final progress = AnimationController(vsync: tester);
    addTearDown(progress.dispose);
    await tester.pumpWidget(MaterialApp(
      home: Builder(builder: (context) => Stack(fit: StackFit.expand, children: [
        campusPageTransition(context, kAlwaysCompleteAnimation, progress, const Text('旧页面')),
        campusPageTransition(context, progress, kAlwaysDismissedAnimation, const Text('新页面')),
      ])),
    ));
    for (final forward in [true, false]) {
      final duration = forward ? campusEnter : campusExit;
      unawaited(forward ? progress.animateTo(1, duration: duration) : progress.animateBack(0, duration: duration));
      await tester.pump();
      for (var i = 0; i <= 8; i++) {
        if (i > 0) await tester.pump(duration ~/ 8);
        final edge = tester.getTopLeft(find.text('新页面')).dx * dpr;
        final oldRight = tester.getTopRight(find.text('旧页面')).dx * dpr;
        final curve = forward ? campusSpringCurve : campusSpringCurve.flipped;
        expect(edge, closeTo(edge.round(), .0001));
        expect(edge, closeTo(oldRight, .0001));
        expect(edge, closeTo(pixels * (1 - curve.transform(progress.value)), .5001));
      }
      await tester.pumpAndSettle();
      expect(progress.status, forward ? AnimationStatus.completed : AnimationStatus.dismissed);
    }
  });
  // 首帧慢（首次加载字体、编译着色器、慢机型）时转场不能被首帧吃掉：计时从首帧画完后开始，新页仍从屏外完整滑入。
  // 真实首帧耗时用忙等模拟（真实时钟），并让假时钟同样跨过这段时间，等同真机上次帧的时间戳。
  testWidgets('新页首帧耗时 480ms 时，转场仍从首帧之后完整播放，不硬切', (tester) async {
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), navigatorKey: navigator, home: const SizedBox.expand(child: Text('旧页面'))));
    final width = tester.getSize(find.byType(MaterialApp)).width;
    var built = false;
    navigator.currentState!.push(CampusPageRoute<void>(builder: (context) {
      if (!built) {
        built = true;
        final watch = Stopwatch()..start();
        while (watch.elapsedMilliseconds < 480) {}
      }
      return const SizedBox.expand(child: Text('新页面'));
    }));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 480));
    expect(tester.getTopLeft(find.text('新页面')).dx, greaterThan(width * .5));
    await tester.pump(const Duration(milliseconds: 120));
    final left = tester.getTopLeft(find.text('新页面')).dx;
    expect(left, inExclusiveRange(0, width * .5));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.text('新页面')).dx, 0);
  });
  testWidgets('新页第 2 帧异步展开耗时 480ms 时，首段卡顿补偿仍保留后续滑入过渡，不跳终态', (tester) async {
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), navigatorKey: navigator, home: const SizedBox.expand(child: Text('旧页面'))));
    final width = tester.getSize(find.byType(MaterialApp)).width;
    var ready = false;
    late StateSetter expand;
    navigator.currentState!.push(CampusPageRoute<void>(builder: (context) => StatefulBuilder(builder: (context, setState) {
      expand = setState;
      if (ready) {
        final watch = Stopwatch()..start();
        while (watch.elapsedMilliseconds < 480) {}
        ready = false;
      }
      return const SizedBox.expand(child: Text('新页面'));
    })));
    await tester.pump();
    expand(() => ready = true);
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pump(const Duration(milliseconds: 480));
    expect(tester.getTopLeft(find.text('新页面')).dx, greaterThan(width * .4));
    await tester.pump(const Duration(milliseconds: 120));
    expect(tester.getTopLeft(find.text('新页面')).dx, inExclusiveRange(0, width * .4));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.text('新页面')).dx, 0);
  });
  // 模拟系统的预测性返回手势（Android 14 起），progress 为手指拖动进度。
  Future<void> backGesture(WidgetTester tester, String method, [double progress = 0]) async {
    final message = const StandardMethodCodec().encodeMethodCall(MethodCall(method, method == 'startBackGesture' || method == 'updateBackGestureProgress'
        ? {'touchOffset': [5.0, 300.0], 'progress': progress, 'swipeEdge': 0}
        : null));
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage('flutter/backgesture', message, (_) {});
    await tester.pump();
  }

  testWidgets('跟手返回：拖动中新旧页按手指线性并排平移，松手从当前位置续接返回，取消回弹原位', (tester) async {
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), navigatorKey: navigator, home: const SizedBox.expand(child: Text('旧页面'))));
    final width = tester.getSize(find.byType(MaterialApp)).width;
    navigator.currentState!.push(CampusPageRoute<void>(builder: (context) => const SizedBox.expand(child: Text('新页面'))));
    await tester.pumpAndSettle();
    await backGesture(tester, 'startBackGesture');
    await backGesture(tester, 'updateBackGestureProgress', .5);
    expect(tester.getTopLeft(find.text('新页面')).dx, closeTo(width * .5, 1));
    expect(tester.getTopLeft(find.text('旧页面')).dx, closeTo(-width * .5, 1));
    await backGesture(tester, 'cancelBackGesture');
    final settling = tester.getTopLeft(find.text('新页面')).dx;
    expect(settling, inInclusiveRange(0, width * .5 + 1));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.text('新页面')).dx, 0);
    expect(navigator.currentState!.userGestureInProgress, isFalse);
    await backGesture(tester, 'startBackGesture');
    await backGesture(tester, 'updateBackGestureProgress', .6);
    await backGesture(tester, 'commitBackGesture');
    // 松手后从约 60% 处继续向右退出，不先跳回原位。
    var previous = tester.getTopLeft(find.text('新页面')).dx;
    expect(previous, greaterThanOrEqualTo(width * .6 - 1));
    for (var frame = 0; frame < 8; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
      if (find.text('新页面').evaluate().isEmpty) break;
      final next = tester.getTopLeft(find.text('新页面')).dx;
      expect(next, greaterThanOrEqualTo(previous - .5));
      previous = next;
    }
    await tester.pumpAndSettle();
    expect(find.text('新页面'), findsNothing);
    expect(navigator.currentState!.userGestureInProgress, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('跟手返回只作用于最前面的页面：被盖住的嵌套导航器里的页面不跟着返回', (tester) async {
    final root = GlobalKey<NavigatorState>(), nested = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      navigatorKey: root,
      home: Navigator(key: nested, onGenerateRoute: (_) => CampusPageRoute<void>(builder: (context) => const Text('分支首页'))),
    ));
    nested.currentState!.push(CampusPageRoute<void>(builder: (context) => const Text('分支二级页')));
    await tester.pumpAndSettle();
    root.currentState!.push(CampusPageRoute<void>(builder: (context) => const Text('顶层页')));
    await tester.pumpAndSettle();
    await backGesture(tester, 'startBackGesture');
    await backGesture(tester, 'updateBackGestureProgress', .5);
    await backGesture(tester, 'commitBackGesture');
    await tester.pumpAndSettle();
    expect(find.text('顶层页'), findsNothing);
    expect(find.text('分支二级页'), findsOneWidget);
    expect(nested.currentState!.canPop(), isTrue);
  });
  // [人工决策] 见 lib/theme/campus_transitions.dart 的 _IosPageSlide：iOS 同系统推入，新页面盖进来、旧页面左移三分之一，500ms。
  testWidgets('iOS 推入与返回：新页面从右边盖进来，旧页面左移三分之一，500ms 走完', (tester) async {
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), navigatorKey: navigator, home: const SizedBox.expand(child: Text('旧页面'))));
    final width = tester.getSize(find.byType(MaterialApp)).width;
    navigator.currentState!.push(CampusPageRoute<void>(builder: (context) => const SizedBox.expand(child: Text('新页面'))));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    final previous = tester.getTopLeft(find.text('旧页面')).dx, next = tester.getTopLeft(find.text('新页面')).dx;
    expect(previous, inExclusiveRange(-width / 3, 0));
    expect(next, inExclusiveRange(0, width));
    // 新页面盖在旧页面上（不是并排），旧页面只退三分之一。
    expect(next - previous, lessThan(width));
    expectUnfaded(find.text('新页面'));
    await tester.pump(const Duration(milliseconds: 310));
    expect(tester.getTopLeft(find.text('新页面')).dx, 0);
    await tester.pumpAndSettle();
    navigator.currentState!.pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(tester.getTopLeft(find.text('新页面')).dx, inExclusiveRange(0, width));
    expect(tester.getTopLeft(find.text('旧页面')).dx, inExclusiveRange(-width / 3, 0));
    await tester.pumpAndSettle();
    expect(find.text('新页面'), findsNothing);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('iOS 跟手返回：页面任意位置右滑跟手，过半或快甩返回，不到一半慢慢松手弹回，首页不接', (tester) async {
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), navigatorKey: navigator, home: const SizedBox.expand(child: Text('旧页面'))));
    final width = tester.getSize(find.byType(MaterialApp)).width;
    // 首页没有可返回的，右滑什么也不发生。
    await tester.timedDragFrom(Offset(width / 2, 300), Offset(width * .6, 0), const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.text('旧页面')).dx, 0);
    Future<void> push() async {
      navigator.currentState!.push(CampusPageRoute<void>(builder: (context) => const SizedBox.expand(child: Text('新页面'))));
      await tester.pumpAndSettle();
    }
    await push();
    // 从屏幕中间开始拖：页面跟着手指，旧页面按同一进度从左边三分之一处回来。
    final gesture = await tester.startGesture(Offset(width / 2, 300));
    await gesture.moveBy(Offset(width * .25, 0));
    await tester.pump();
    expect(tester.getTopLeft(find.text('新页面')).dx, closeTo(width * .25, 1));
    expect(tester.getTopLeft(find.text('旧页面')).dx, closeTo(-width / 3 * .75, 1));
    expect(navigator.currentState!.userGestureInProgress, isTrue);
    await gesture.moveBy(Offset(-width * .05, 0));
    await tester.pump();
    expect(tester.getTopLeft(find.text('新页面')).dx, closeTo(width * .2, 1));
    await gesture.up();
    await tester.pumpAndSettle();
    // 拖了两成、松手时已经停住：弹回原位。
    expect(tester.getTopLeft(find.text('新页面')).dx, 0);
    expect(navigator.currentState!.userGestureInProgress, isFalse);
    // 慢慢拖过一半：返回。
    await tester.timedDragFrom(Offset(width / 2, 300), Offset(width * .6, 0), const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(find.text('新页面'), findsNothing);
    expect(navigator.currentState!.userGestureInProgress, isFalse);
    // 只拖两成但快甩（超过每秒一屏宽）：也返回。
    await push();
    await tester.flingFrom(Offset(width / 2, 300), Offset(width * .2, 0), width * 2);
    await tester.pumpAndSettle();
    expect(find.text('新页面'), findsNothing);
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('iOS 跟手返回让给里层横向滚动的列表', (tester) async {
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), navigatorKey: navigator, home: const SizedBox.expand(child: Text('旧页面'))));
    final width = tester.getSize(find.byType(MaterialApp)).width;
    final list = ScrollController(initialScrollOffset: 400);
    addTearDown(list.dispose);
    navigator.currentState!.push(CampusPageRoute<void>(builder: (context) => Column(children: [
      SizedBox(height: 100, child: ListView(controller: list, scrollDirection: Axis.horizontal, children: [for (var index = 0; index < 30; index++) SizedBox(width: 100, child: Text('第$index项'))])),
      const Expanded(child: Text('新页面')),
    ])));
    await tester.pumpAndSettle();
    await tester.timedDragFrom(const Offset(400, 50), Offset(width * .6, 0), const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(find.text('新页面'), findsOneWidget);
    expect(list.offset, lessThan(400));
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  // 命令式推入的页面在开发者模式下记一笔推入与返回，卡顿统计才对得上页面；平时不记。
  testWidgets('开发者模式下记下命令式推入与返回的页面', (tester) async {
    final logs = <String>[];
    final previous = campusLog;
    campusLog = logs.add;
    addTearDown(() {
      campusLog = previous;
      campusDiagnostics = false;
    });
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), navigatorKey: navigator, home: const SizedBox.expand()));
    navigator.currentState!.push(CampusPageRoute<void>(builder: (context) => const Placeholder()));
    await tester.pumpAndSettle();
    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    expect(logs.where((line) => line.startsWith('[Route]')), isEmpty);
    campusDiagnostics = true;
    navigator.currentState!.push(CampusPageRoute<void>(builder: (context) => const Placeholder()));
    await tester.pumpAndSettle();
    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    expect(logs.where((line) => line.startsWith('[Route]')), ['[Route] action=push page=Placeholder', '[Route] action=pop page=Placeholder']);
  });

  testWidgets('日期与星期同显，周日跨年正确且文学字体大字不溢出', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 300));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(fontFamily: 'Noto Serif SC'),
        home: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(1.4)),
          child: Scaffold(
            body: Align(
              alignment: Alignment.topCenter,
              child: DateRail(
                first: '2026-12-28',
                last: '2027-01-04',
                selected: '2027-01-03',
                onSelect: (_) {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('1/3').hitTestable(), findsOneWidget);
    expect(find.text('周日').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('模块推入途中触发政策说明更新时，等候 360ms 推入转场落定再弹出模态框，且常规弹窗不再嵌套 IntrinsicWidth', (tester) async {
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      navigatorKey: navigator,
      home: const Scaffold(body: Text('首页')),
    ));
    navigator.currentState!.push(CampusPageRoute<void>(
      builder: (_) => const _DeferredConsentProbePage(),
    ));
    await tester.pump();
    // 推入滑行半途（120ms、240ms）：转场尚未完成，模态框绝不抢跑叠弹。
    await tester.pump(const Duration(milliseconds: 120));
    expect(find.text('说明已更新'), findsNothing);
    await tester.pump(const Duration(milliseconds: 120));
    expect(find.text('说明已更新'), findsNothing);
    // 360ms 推入滑行落定后，模态框自动平顺弹出，且常规弹窗走单遍有界排版、不含 IntrinsicWidth。
    await tester.pumpAndSettle();
    expect(find.text('说明已更新'), findsOneWidget);
    expect(find.descendant(of: find.byType(CampusGlassDialog), matching: find.byType(IntrinsicWidth)), findsNothing);
    await tester.tap(find.text('同意'));
    await tester.pumpAndSettle();
    expect(find.text('说明已更新'), findsNothing);
  });

  testWidgets('从拉开侧栏的首页推入透明新页面：新页视口内全程不叠露被右推的旧页与压暗遮罩', (tester) async {
    final navigator = GlobalKey<NavigatorState>();
    final capture = GlobalKey();
    await tester.pumpWidget(RepaintBoundary(
      key: capture,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: campusTheme(),
        navigatorKey: navigator,
        builder: (context, child) => ColoredBox(color: const Color(0xFFFFFFFF), child: child!),
        home: CampusSideDrawer(
          drawer: const ColoredBox(color: Color(0xFF0000FF), child: SizedBox.expand(child: Text('侧栏'))),
          child: const ColoredBox(color: Color(0xFF00AA00), child: SizedBox.expand(child: Text('首页'))),
        ),
      ),
    ));
    final width = tester.getSize(find.byType(MaterialApp)).width;
    final height = tester.getSize(find.byType(MaterialApp)).height;
    final drawer = tester.state<CampusSideDrawerState>(find.byType(CampusSideDrawer));
    drawer.open();
    await tester.pumpAndSettle();
    expect(drawer.isOpen, isTrue);

    drawer.dismissWhenCovered();
    navigator.currentState!.push(CampusPageRoute<void>(
      builder: (_) => const SizedBox.expand(key: ValueKey('incoming-transparent')),
    ));
    await tester.pump();
    for (final step in const [60, 90, 90, 60]) {
      await tester.pump(Duration(milliseconds: step));
      final incomingLeft = tester.getTopLeft(find.byKey(const ValueKey('incoming-transparent'))).dx;
      if (incomingLeft >= width - 16) continue;
      final sampleX = ((incomingLeft + width) / 2).round().clamp(1, width.round() - 2);
      final color = await _samplePixel(tester, capture, sampleX, (height / 2).round());
      expect(color, const Color(0xFFFFFFFF), reason: 'incomingLeft=$incomingLeft 处新透明页内不得叠画右溢的首页或压暗遮罩');
    }
    await tester.pumpAndSettle();
    expect(drawer.isOpen, isFalse);
  });

  testWidgets('底栏分支并排平移途中不越出分支容器视口', (tester) async {
    final capture = GlobalKey();
    var currentIndex = 0;
    late StateSetter update;
    await tester.pumpWidget(Directionality(
      textDirection: TextDirection.ltr,
      child: MediaQuery(
        data: const MediaQueryData(),
        child: RepaintBoundary(
          key: capture,
          child: ColoredBox(
            color: const Color(0xFFFFFFFF),
            child: StatefulBuilder(
              builder: (context, setState) {
                update = setState;
                return Stack(children: [
                  Positioned(
                    left: 0,
                    top: 0,
                    width: 400,
                    height: 300,
                    child: AnimatedBranches(
                      index: currentIndex,
                      children: const [
                        ColoredBox(color: Color(0xFFFF0000), child: SizedBox.expand()),
                        ColoredBox(color: Color(0xFF00AA00), child: SizedBox.expand()),
                      ],
                    ),
                  ),
                ]);
              },
            ),
          ),
        ),
      ),
    ));
    update(() => currentIndex = 1);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    final outside = await _samplePixel(tester, capture, 440, 150);
    expect(outside, const Color(0xFFFFFFFF), reason: '分支平移期间不得向 400dp 容器右侧溢出像素');
    await tester.pumpAndSettle();
  });

  testWidgets('旧路由退出尾段立即推入新透明页面：新旧页全程不反向错位叠层，被顶替的旧二级页不叠画鬼影', (tester) async {
    final navigator = GlobalKey<NavigatorState>();
    final capture = GlobalKey();
    await tester.pumpWidget(RepaintBoundary(
      key: capture,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: campusTheme(),
        navigatorKey: navigator,
        builder: (context, child) => ColoredBox(color: const Color(0xFFFFFFFF), child: child!),
        home: const ColoredBox(color: Color(0xFF0000FF), child: SizedBox.expand(key: ValueKey('home-blue'))),
      ),
    ));
    final width = tester.getSize(find.byType(MaterialApp)).width;
    final height = tester.getSize(find.byType(MaterialApp)).height;
    navigator.currentState!.push(CampusPageRoute<void>(
      builder: (_) => const ColoredBox(color: Color(0x88FF0000), child: SizedBox.expand(key: ValueKey('route-a-red'))),
    ));
    await tester.pumpAndSettle();

    // 先触发返回，走到退出动画尾段（此时视觉上首页已近归位，但控制器仍处于 reverse 状态未到 0）。
    navigator.currentState!.pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 180));

    // 在旧路由尚未完全 dismissed 前立即推入新透明二级页。
    navigator.currentState!.push(CampusPageRoute<void>(
      builder: (_) => const SizedBox.expand(key: ValueKey('route-b-clear')),
    ));
    await tester.pump();
    for (final step in const [32, 60, 60, 60, 60]) {
      await tester.pump(Duration(milliseconds: step));
      final homeLeft = tester.getTopLeft(find.byKey(const ValueKey('home-blue'))).dx;
      final nextLeft = tester.getTopLeft(find.byKey(const ValueKey('route-b-clear'))).dx;
      expect(homeLeft + width, lessThanOrEqualTo(nextLeft + .5), reason: '首页右缘不得越过新页左缘造成叠层');
      if (nextLeft < width - 16) {
        final sampleX = ((nextLeft + width) / 2).round().clamp(1, width.round() - 2);
        final color = await _samplePixel(tester, capture, sampleX, (height / 2).round());
        expect(color, const Color(0xFFFFFFFF), reason: 'nextLeft=$nextLeft 处新透明页区域内不得叠出首页蓝底或旧二级页红底');
      }
    }
    await tester.pumpAndSettle();
  });

  testWidgets('iOS 旧路由返回尾段立即推入新页面：旧页退让切回正向曲线不锁死反向', (tester) async {
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      navigatorKey: navigator,
      home: const SizedBox.expand(child: Text('旧页面')),
    ));
    final width = tester.getSize(find.byType(MaterialApp)).width;
    navigator.currentState!.push(CampusPageRoute<void>(builder: (_) => const SizedBox.expand(child: Text('页面甲'))));
    await tester.pumpAndSettle();

    navigator.currentState!.pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 420));

    late BuildContext routeBContext;
    navigator.currentState!.push(CampusPageRoute<void>(builder: (context) {
      routeBContext = context;
      return const SizedBox.expand(child: Text('页面乙'));
    }));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 125));
    final t = ModalRoute.of(routeBContext)!.animation!.value;
    final expectedOldLeft = -width / 3 * Curves.linearToEaseOut.transform(t);
    expect(tester.getTopLeft(find.text('旧页面')).dx, closeTo(expectedOldLeft, 1.0));
    await tester.pumpAndSettle();
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('GoRouter 与 CampusPageRoute 推入第 0 帧：旧页留在原位零空白闪屏，第 1 帧连续起步不跳变', (tester) async {
    final capture = GlobalKey();
    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          pageBuilder: (context, state) => campusPage(
            key: state.pageKey,
            child: const ColoredBox(color: Color(0xFF00AA00), child: SizedBox.expand(key: ValueKey('home-page'), child: Text('首页'))),
          ),
        ),
        GoRoute(
          path: '/next',
          pageBuilder: (context, state) => campusPage(
            key: state.pageKey,
            child: const ColoredBox(color: Color(0xFF0000FF), child: SizedBox.expand(key: ValueKey('next-page'), child: Text('次页'))),
          ),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(RepaintBoundary(
      key: capture,
      child: MaterialApp.router(
        debugShowCheckedModeBanner: false,
        theme: campusTheme(),
        routerConfig: router,
        builder: (context, child) => ColoredBox(color: const Color(0xFFFFFFFF), child: child!),
      ),
    ));
    await tester.pumpAndSettle();
    final width = tester.getSize(find.byType(MaterialApp)).width;
    final height = tester.getSize(find.byType(MaterialApp)).height;

    unawaited(router.push('/next'));
    await tester.pump();
    // 第 0 帧（新路由尚在 offstage 预构建阶段）：旧页必须稳停在 0，绝不得被错读成 leave=1.0 瞬移出屏造成整屏闪白。
    expect(tester.getTopLeft(find.byKey(const ValueKey('home-page'))).dx, closeTo(0, .5), reason: 'GoRouter 推入第 0 帧旧页不得瞬移出屏');
    final frame0Color = await _samplePixel(tester, capture, (width / 2).round(), (height / 2).round());
    expect(frame0Color, const Color(0xFF00AA00), reason: 'GoRouter 推入第 0 帧屏幕中央不得闪出空白背景');

    await tester.pump(const Duration(milliseconds: 16));
    final dx1 = tester.getTopLeft(find.byKey(const ValueKey('home-page'))).dx;
    expect(dx1, inInclusiveRange(-width * .25, 0), reason: '第 1 帧应从 0 平滑起步，不大幅跳变');
    await tester.pumpAndSettle();

    // 同一契约也覆盖命令式 CampusPageRoute 推入第 0 帧。
    final nav = Navigator.of(tester.element(find.byKey(const ValueKey('next-page'))));
    nav.push(CampusPageRoute<void>(
      builder: (_) => const ColoredBox(color: Color(0xFFFF0000), child: SizedBox.expand(key: ValueKey('third-page'), child: Text('三页'))),
    ));
    await tester.pump();
    expect(tester.getTopLeft(find.byKey(const ValueKey('next-page'))).dx, closeTo(0, .5), reason: 'CampusPageRoute 推入第 0 帧旧页不得瞬移出屏');
    final impFrame0 = await _samplePixel(tester, capture, (width / 2).round(), (height / 2).round());
    expect(impFrame0, const Color(0xFF0000FF), reason: 'CampusPageRoute 推入第 0 帧屏幕中央不得闪出空白背景');
    await tester.pumpAndSettle();
  });
}

class _DeferredConsentProbePage extends StatefulWidget {
  const _DeferredConsentProbePage();
  @override
  State<_DeferredConsentProbePage> createState() => _DeferredConsentProbePageState();
}

class _DeferredConsentProbePageState extends State<_DeferredConsentProbePage> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      await waitForCampusRouteSettle(context);
      if (!mounted) return;
      await showCampusConfirm(context, title: '说明已更新', message: '用于验证模块推入完成后再弹出更新框。', action: '同意');
    });
  }

  @override
  Widget build(BuildContext context) => const Scaffold(body: Text('目标模块页'));
}

// 玻璃在半透明 Opacity、FadeTransition 下取不到背景，转场期间内容之上不得有它们。
void expectUnfaded(Finder finder) {
  finder.evaluate().single.visitAncestorElements((ancestor) {
    final widget = ancestor.widget;
    if (widget is Opacity) expect(widget.opacity, 1);
    if (widget is FadeTransition) expect(widget.opacity.value, 1);
    return true;
  });
}

Future<Color> _samplePixel(WidgetTester tester, GlobalKey repaintKey, int x, int y) async {
  final boundary = repaintKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  final data = (await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    final width = image.width;
    image.dispose();
    return (bytes: bytes!, width: width);
  }))!;
  final offset = (y * data.width + x) * 4;
  final r = data.bytes.getUint8(offset);
  final g = data.bytes.getUint8(offset + 1);
  final b = data.bytes.getUint8(offset + 2);
  final a = data.bytes.getUint8(offset + 3);
  return Color.fromARGB(a, r, g, b);
}
