import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'package:superxd/app_services.dart';
import 'package:superxd/app_session.dart';
import 'package:superxd/app_shell.dart';
import 'package:superxd/application/quick_nav.dart';
import 'package:superxd/local/quick_nav_memory.dart';
import 'package:superxd/page/side_drawer.dart';
import 'package:superxd/theme/campus_side_drawer.dart';
import 'package:superxd/theme/animated_branches.dart';
import 'package:superxd/page/section_pages.dart';
import 'package:superxd/page/shell_page.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_navigation_bar.dart';
import 'package:superxd/theme/campus_segmented.dart';
import 'package:superxd/theme/status_bar_scroll.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/native_glass.dart';
import 'fixture_campus_gateway.dart';
import 'form_layout_support.dart';
import 'page_fixture_support.dart';
import 'text_fit_support.dart';

class _Probe extends StatefulWidget {
  const _Probe();
  static var created = 0;
  static var inset = -1.0;
  @override
  State<_Probe> createState() => _ProbeState();
}

class _ProbeState extends State<_Probe> {
  @override
  void initState() {
    super.initState();
    _Probe.created++;
  }

  @override
  Widget build(BuildContext context) {
    _Probe.inset = MediaQuery.paddingOf(context).bottom;
    return const ColoredBox(key: ValueKey('probe'), color: Colors.transparent, child: SizedBox.expand());
  }
}

GoRouter _router() => GoRouter(initialLocation: '/0', routes: [
  StatefulShellRoute.indexedStack(
    builder: (context, state, shell) => ShellPage(navigationShell: shell),
    branches: [for (var index = 0; index < 4; index++) StatefulShellBranch(routes: [GoRoute(path: '/$index', builder: (context, state) => const _Probe())])],
  ),
]);

void main() {
  testWidgets('鸿蒙在 840dp 切换常驻侧栏与右侧底栏，今天页仅窄屏提供侧栏按钮', (tester) async {
    debugCampusOhosOverride = true;
    debugCampusOhosApiVersion = 26;
    addTearDown(() async {
      debugCampusOhosOverride = null;
      debugCampusOhosApiVersion = null;
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final fixtures = pageFixtures();
    final session = AppSession(FixtureAccounts(FixtureCampusGateway(readText: (name) async => fixtures[name]!), signedIn: true));
    await session.restore();
    final nav = QuickNav(memory: FileQuickNavMemory.memory());
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(839, 800);
    await tester.pumpWidget(SuperXdApp(session: session, backgroundPhase: .18, services: AppServices(quickNav: nav)));
    await tester.pumpAndSettle();
    for (final width in [839.0, 840.0, 1280.0, 390.0]) {
      tester.view.physicalSize = Size(width, 800);
      await tester.pumpAndSettle();
      final wide = width >= 840;
      expect(find.byType(CampusSideDrawer), wide ? findsNothing : findsOneWidget);
      expect(find.byTooltip('侧栏'), wide ? findsNothing : findsOneWidget);
      expect(find.byType(NativeTabBar), wide ? findsNothing : findsOneWidget);
      if (wide) {
        final panel = find.byType(SideDrawerPanel);
        expect(tester.getSize(panel).width, 280);
        expect(tester.getTopLeft(find.byType(DragNavigationBar)).dx, greaterThan(280));
        await tester.tap(find.descendant(of: panel, matching: find.byTooltip('搜索')));
        await tester.pumpAndSettle();
        expect(find.text('搜索页面和功能'), findsOneWidget);
        await tester.tap(find.byTooltip('关闭搜索'));
        await tester.pumpAndSettle();
      }
      expect(tester.takeException(), isNull);
    }
    await tester.pumpWidget(const SizedBox());
    session.dispose();
    nav.dispose();
  });

  setUp(() { _Probe.created = 0; _Probe.inset = -1; });

  testWidgets('鸿蒙晚收到 API 版本时无需点按即可启用原生底栏，保留已挂载分支', (tester) async {
    debugCampusOhosOverride = true;
    addTearDown(() => debugCampusOhosOverride = null);
    const channel = MethodChannel('superxd/native_ui');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async => switch (call.method) {
      'materialInfo' => {'sdkApiVersion': 26},
      'lowPower' => false,
      _ => null,
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final router = _router();
    addTearDown(router.dispose);
    await tester.pumpWidget(MaterialApp.router(theme: campusTheme(), routerConfig: router));
    await tester.pumpAndSettle();
    expect(find.byType(DragNavigationBar), findsOneWidget);
    expect(find.bySemanticsLabel('服务'), findsOneWidget);
    expect(find.bySemanticsLabel('服务\n服务'), findsNothing);
    expect(_Probe.created, 1);
    await watchNativeLowPower();
    await tester.pumpAndSettle();
    expect(find.byType(NativeTabBar), findsOneWidget);
    expect(find.byType(DragNavigationBar), findsNothing);
    expect(find.byType(CampusBottomBarMask), findsNothing);
    expect(NativeTabBar.hdsHeight, 56 + 22);
    expect(_Probe.inset, tester.getSize(find.byType(NativeTabBar)).height + 12);
    expect(_Probe.created, 1);
    await tester.pumpWidget(const SizedBox());
  });

  for (final api in [17, 22, 23, 26]) {
    testWidgets('鸿蒙 API $api 窗口缩放、粗体和减少动画保留分支与底部安全区', (tester) async {
      debugCampusOhosOverride = true;
      debugCampusOhosApiVersion = api;
      addTearDown(() async {
        debugCampusOhosOverride = null;
        debugCampusOhosApiVersion = null;
        await tester.binding.setSurfaceSize(null);
      });
      final router = _router();
      addTearDown(router.dispose);
      await tester.pumpWidget(MaterialApp.router(
        theme: campusTheme(), routerConfig: router,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(boldText: true, disableAnimations: true, textScaler: const TextScaler.linear(1.5)),
          child: child!,
        ),
      ));
      for (final size in [const Size(320, 620), const Size(700, 450), const Size(1280, 800), const Size(390, 840)]) {
        await tester.binding.setSurfaceSize(size);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.byType(api >= 23 ? NativeTabBar : DragNavigationBar), findsOneWidget);
        expect(_Probe.created, 1);
        expect(_Probe.inset, greaterThan(0));
        expect(tester.getSize(find.byKey(const ValueKey('probe'))).width, size.width);
        if (api < 23) expect(find.bySemanticsLabel('服务'), findsOneWidget);
      }
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('主壳按实际宽度居中，底栏避开手势区，内容铺到底并另留 12dp', (tester) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final router = _router();
    addTearDown(router.dispose);
    for (final (width, safe, barWidth, offset) in const [
      (360.0, 0.0, 312.0, 22.0),
      (411.0, 16.0, 328.0, 24.0),
      (1280.0, 24.0, 328.0, 32.0),
    ]) {
      await tester.binding.setSurfaceSize(Size(width, 800));
      final insets = EdgeInsets.only(bottom: safe);
      await tester.pumpWidget(MaterialApp.router(
        theme: campusTheme(), routerConfig: router,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(padding: insets, viewPadding: insets),
          child: child!,
        ),
      ));
      await tester.pumpAndSettle();
      final probe = find.byKey(const ValueKey('probe'));
      expect(tester.getBottomLeft(probe).dy, 800);
      final capsule = tester.getRect(find.byKey(const ValueKey('navigation-capsule')));
      final bar = tester.getRect(find.byType(DragNavigationBar));
      expect(bar, Rect.fromLTWH((width - barWidth) / 2, 800 - offset - 56, barWidth, 56));
      expect((capsule.height, capsule.top - bar.top, bar.bottom - capsule.bottom), (50, 3, 3));
      expect(_Probe.inset, 800 - bar.top + 12);
      final mask = find.byType(CampusBottomBarMask);
      expect(tester.getRect(mask), Rect.fromLTWH(0, 708, width, 92));
      expect(probe.hitTestable(at: const Alignment(-.95, .88)), findsOneWidget, reason: '托底在底栏两侧点穿');
      expect(probe.hitTestable(at: const Alignment(0, .98)), findsOneWidget, reason: '托底在底栏下方点穿');
    }
    final mask = find.byType(CampusBottomBarMask);
    final box = tester.widget<DecoratedBox>(find.descendant(of: mask, matching: find.byType(DecoratedBox)));
    final gradient = (box.decoration as BoxDecoration).gradient! as LinearGradient;
    expect((gradient.begin, gradient.end), (Alignment.topCenter, Alignment.bottomCenter));
    expect(gradient.colors.map((color) => color.a), [0, .42, .72]);
    expect(find.descendant(of: mask, matching: find.byType(BackdropFilter)), findsNothing);
    expect(tester.takeException(), isNull);
  });

  // 人工决策见 shell_page.dart 的 DragNavigationBar（11-25 用户截图：有的手机上底栏过高，原来栏高 = 72 × 字号倍数）。
  testWidgets('大字号下底栏只按文字那一行长、字最多放大 1.3 倍，图标不变；各页的底部安全区跟着栏的实际高度', (tester) async {
    await loadCampusFonts(tester);
    await tester.binding.setSurfaceSize(const Size(360, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final bar = find.byType(DragNavigationBar);
    Future<double> heightAt(double scale) async {
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(MaterialApp.router(
        theme: campusTheme(),
        routerConfig: _router(),
        builder: (context, child) => MediaQuery(data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)), child: child!),
      ));
      await tester.pumpAndSettle();
      final height = tester.getSize(bar).height;
      expect(_Probe.inset, height + 22 + 12);
      expect(tester.getSize(bar).width, scale > 1 ? 328 : 312);
      final icon = tester.getRect(find.descendant(of: bar, matching: find.byType(CampusMorphIcon)).first);
      expect(icon.size, const Size.square(22), reason: '图标不随字号放大');
      final label = find.descendant(of: bar, matching: find.text('今天'));
      expect(tester.getTopLeft(label).dy - icon.bottom, inInclusiveRange(2.5, 3));
      expect(tester.widget<Text>(label).style!.fontWeight, FontWeight.w600);
      expect(tester.widget<Text>(find.text('服务')).style!.fontWeight, FontWeight.w400);
      final paragraph = tester.renderObject<RenderParagraph>(label);
      expect(paragraph.text.style!.fontSize, 11);
      expect(paragraph.textScaler.scale(11), closeTo(11 * (scale > 1.3 ? 1.3 : scale), .01));
      expect(paragraph.didExceedMaxLines, isFalse);
      return height;
    }

    final standard = await heightAt(1), large = await heightAt(1.3), huge = await heightAt(2);
    expect(standard, 56);
    expect(large - standard, inInclusiveRange(1, 14 * .3 + 1), reason: '只多出文字那一行');
    expect(huge, large, reason: '字最多放大 1.3 倍，原来 2 倍字号下栏高 152');
    expect(tester.takeException(), isNull);
  });

  testWidgets('五栏窄屏大字和横屏居中，角标和圆点靠图标右上，操作条可加宽', (tester) async {
    await loadCampusFonts(tester);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    for (final (width, scale, expected, replace) in const [
      (360.0, 1.3, 328.0, false),
      (411.0, 1.0, 376.0, false),
      (1280.0, 1.0, 376.0, false),
      (1280.0, 1.0, 620.0, true),
    ]) {
      tester.view.physicalSize = Size(width, 800);
      final unread = scale > 1 ? 123 : 3;
      await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: MediaQuery(
        data: MediaQueryData(size: Size(width, 800), textScaler: TextScaler.linear(scale)),
        child: Scaffold(body: Stack(children: [
          CampusFloatingBar(
            count: 5, keyboard: false, replacement: replace,
            child: CampusNavigationBar(
              items: [
                const CampusNavItem(label: '书架', icon: CampusIcons.library),
                CampusNavItem(label: '更新', icon: CampusIcons.reminder, badge: unread),
                const CampusNavItem(label: '历史', icon: CampusIcons.history),
                const CampusNavItem(label: '浏览', icon: CampusIcons.compass),
                const CampusNavItem(label: '更多', icon: CampusIcons.manage, dot: true),
              ],
              selected: 0, onSelected: (_) {},
              replacement: const Center(child: Text('管理')), showReplacement: replace,
            ),
          ),
        ])),
      )));
      await tester.pumpAndSettle();
      final bar = tester.getRect(find.byType(CampusNavigationBar));
      expect(bar.width, expected);
      expect(bar.center.dx, width / 2);
      expect(bar.bottom, 778);
      expect(scanTexts(tester), isEmpty);
      if (replace) {
        expect(find.text('管理'), findsOneWidget);
        continue;
      }
      final count = find.text(unread > 99 ? '99+' : '3');
      final badge = tester.getRect(find.ancestor(of: count, matching: find.byType(Container)).first);
      if (unread == 3) expect(badge.size, const Size.square(16));
      expect(tester.widget<Text>(count).style!.fontSize, 10);
      expect(find.bySemanticsLabel('更新，$unread 条未读'), findsOneWidget);
      final dot = tester.getRect(find.byWidgetPredicate((widget) =>
          widget is DecoratedBox && widget.decoration is BoxDecoration && (widget.decoration as BoxDecoration).shape == BoxShape.circle));
      expect(dot.size, const Size.square(7));
      for (final (mark, index) in [(badge, 1), (dot, 4)]) {
        final icon = tester.getRect(find.byType(CampusIcon).at(index));
        expect(mark.contains(icon.topRight), isTrue);
        expect(mark.top, greaterThanOrEqualTo(bar.top));
        expect(mark.bottom, lessThan(icon.bottom));
      }
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('同类的外框（底栏根页的大标题顶栏、分段控件）标准字号下不变，大字号下只按文字长、不按字号倍数放大', (tester) async {
    Future<(double, double)> heightsAt(double scale) async {
      await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: MediaQuery(
        data: MediaQueryData(size: const Size(400, 800), textScaler: TextScaler.linear(scale)),
        child: Scaffold(body: Column(children: [
          const SectionTitleBar(title: '服务'),
          CampusSegmented<int>(values: const [0, 1, 2], label: (value) => const ['天', '学期', '学年'][value], selected: 0, onSelected: (_) {}),
        ])),
      )));
      await tester.pump();
      return (tester.getSize(find.byType(SectionTitleBar)).height, tester.getSize(find.byType(CampusSegmented<int>)).height);
    }

    expect(await heightsAt(1), (56.0, 48.0), reason: '标准字号下不变');
    final (title, segmented) = await heightsAt(1.3);
    expect(title, 56, reason: '1.3 倍时标题一行仍放得下，原来是 56 × 1.3');
    expect(segmented, inExclusiveRange(48, 56), reason: '只多出文字那一行，原来是 48 × 1.3');
    final (hugeTitle, _) = await heightsAt(2);
    expect(hugeTitle, inInclusiveRange(32 * 2 + 8, 80), reason: '标题放不下 56 时按标题一行（行高 32 的两倍）加上下各 4，原来是 112');
    expect(tester.takeException(), isNull);
  });

  testWidgets('提示条停在悬浮底栏上方，不挡住底栏', (tester) async {
    await tester.binding.setSurfaceSize(const Size(400, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MaterialApp.router(theme: campusTheme(), routerConfig: _router()));
    await tester.pumpAndSettle();
    showCampusToast(tester.element(find.byKey(const ValueKey('probe'))), '已复制');
    await tester.pumpAndSettle();
    expect(tester.getBottomLeft(find.text('已复制')).dy, lessThanOrEqualTo(tester.getTopLeft(find.byType(DragNavigationBar)).dy - 12));
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(find.text('已复制'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('键盘弹出时隐藏底栏、恢复原安全区且不重建分支页面', (tester) async {
    await tester.binding.setSurfaceSize(const Size(400, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpWidget(MaterialApp.router(theme: campusTheme(), routerConfig: _router()));
    await tester.pumpAndSettle();
    expect(_Probe.created, 1);
    tester.view.viewInsets = const FakeViewPadding(bottom: 600);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('navigation-capsule')), findsNothing);
    expect(find.byType(CampusBottomBarMask), findsNothing);
    expect(_Probe.inset, 0);
    tester.view.resetViewInsets();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('navigation-capsule')), findsOneWidget);
    expect(_Probe.created, 1);
    expect(tester.takeException(), isNull);
  });

  // [人工决策] 见 lib/theme/native_glass.dart（系统底栏挂在 Flutter 视图上）与 shell_page.dart、animated_branches.dart（10-27 直接切、再点当前项）。
  testWidgets('iOS：内容按系统报来的底栏总高留位置，点底栏直接切过去，再点当前项回到这一栏首页或滚回顶部', (tester) async {
    const tabBar = MethodChannel('superxd/tab_bar');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(tabBar, (call) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(tabBar, null));
    Future<void> native(String method, Object? arguments) async {
      await messenger.handlePlatformMessage('superxd/tab_bar', const StandardMethodCodec().encodeMethodCall(MethodCall(method, arguments)), (_) {});
      await tester.pump();
    }
    final list = ScrollController();
    addTearDown(list.dispose);
    final router = GoRouter(initialLocation: '/0', routes: [
      StatefulShellRoute.indexedStack(
        builder: (context, state, shell) => ShellPage(navigationShell: shell),
        branches: [
          StatefulShellBranch(routes: [GoRoute(path: '/0', builder: (context, state) => const _Probe(), routes: [GoRoute(path: 'detail', builder: (context, state) => const Text('详情'))])]),
          StatefulShellBranch(routes: [GoRoute(path: '/1', builder: (context, state) => ListView(controller: list, children: [for (var index = 0; index < 60; index++) SizedBox(height: 48, child: Text('第$index行'))]))]),
        ],
      ),
    ]);
    addTearDown(router.dispose);
    await tester.pumpWidget(MaterialApp.router(theme: campusTheme(), routerConfig: router, builder: (context, child) => CampusStatusBarScroll(child: child!)));
    await tester.pumpAndSettle();
    // 量到之前按 49 加底部安全区（测试里为 0）留位置，原生报来总高后照它留；底栏上方都多留 12（同安卓，回今天胶囊与底栏的间隙）。
    expect(_Probe.inset, 49 + 12);
    await native('height', 83.0);
    expect(_Probe.inset, 83 + 12);
    // 系统底栏是提示条的锚点：提示条整个浮在底栏上面，不被挡住。
    showCampusToast(tester.element(find.byKey(const ValueKey('probe'))), '已复制');
    await tester.pumpAndSettle();
    expect(tester.getBottomLeft(find.text('已复制')).dy, lessThanOrEqualTo(tester.getSize(find.byType(MaterialApp)).height - 83));
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    await native('select', 1);
    expect(router.routerDelegate.currentConfiguration.uri.path, '/1');
    expect(tester.getTopLeft(find.text('第0行')).dx, 0);
    await tester.drag(find.byType(ListView), const Offset(0, -600));
    await tester.pumpAndSettle();
    expect(list.offset, greaterThan(0));
    await native('select', 1);
    await tester.pumpAndSettle();
    expect(list.offset, 0);
    await native('select', 0);
    router.go('/0/detail');
    await tester.pumpAndSettle();
    expect(find.text('详情'), findsOneWidget);
    await native('select', 0);
    await tester.pumpAndSettle();
    expect(router.routerDelegate.currentConfiguration.uri.path, '/0');
    expect(find.text('详情'), findsNothing);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  // [人工决策] 见 lib/theme/native_glass.dart 的 campusSystemTabBar（11-09：iOS 26 以前用自绘悬浮玻璃底栏）。
  testWidgets('iOS 18：用自绘的悬浮玻璃底栏、不挂系统底栏；点栏直接切，再点当前项回到这一栏首页或滚回顶部；提示条在栏上方', (tester) async {
    debugCampusIosVersion = 18;
    addTearDown(() => debugCampusIosVersion = null);
    const tabBar = MethodChannel('superxd/tab_bar');
    final messenger = tester.binding.defaultBinaryMessenger;
    final calls = <String>[];
    messenger.setMockMethodCallHandler(tabBar, (call) async => calls.add(call.method));
    addTearDown(() => messenger.setMockMethodCallHandler(tabBar, null));
    await tester.binding.setSurfaceSize(const Size(400, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final list = ScrollController();
    addTearDown(list.dispose);
    final router = GoRouter(initialLocation: '/0', routes: [
      StatefulShellRoute.indexedStack(
        builder: (context, state, shell) => ShellPage(navigationShell: shell),
        branches: [
          StatefulShellBranch(routes: [GoRoute(path: '/0', builder: (context, state) => const _Probe(), routes: [GoRoute(path: 'detail', builder: (context, state) => const Text('详情'))])]),
          StatefulShellBranch(routes: [GoRoute(path: '/1', builder: (context, state) => ListView(controller: list, children: [for (var index = 0; index < 60; index++) SizedBox(height: 48, child: Text('第$index行'))]))]),
        ],
      ),
    ]);
    addTearDown(router.dispose);
    await tester.pumpWidget(MaterialApp.router(theme: campusTheme(), routerConfig: router, builder: (context, child) => CampusStatusBarScroll(child: child!)));
    await tester.pumpAndSettle();
    expect(find.byType(DragNavigationBar), findsOneWidget);
    expect(find.byType(NativeTabBar), findsNothing);
    expect(calls, isEmpty, reason: '旧系统不挂系统底栏');
    expect(_Probe.inset, 56 + 22 + 12);
    showCampusToast(tester.element(find.byKey(const ValueKey('probe'))), '已复制');
    await tester.pumpAndSettle();
    expect(tester.getBottomLeft(find.text('已复制')).dy, lessThanOrEqualTo(tester.getTopLeft(find.byType(DragNavigationBar)).dy - 12));
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();

    Finder item(String label) => find.descendant(of: find.byType(DragNavigationBar), matching: find.text(label));
    await tester.tap(item('服务'));
    await tester.pumpAndSettle();
    expect(router.routerDelegate.currentConfiguration.uri.path, '/1');
    expect(tester.getTopLeft(find.text('第0行')).dx, 0, reason: 'iOS 上直接切、不滑动');
    await tester.drag(find.byType(ListView), const Offset(0, -600));
    await tester.pumpAndSettle();
    expect(list.offset, greaterThan(0));
    await tester.tap(item('服务'));
    await tester.pumpAndSettle();
    expect(list.offset, 0, reason: '已在首页时再点滚回顶部');
    await tester.tap(item('今天'));
    await tester.pumpAndSettle();
    router.go('/0/detail');
    await tester.pumpAndSettle();
    expect(find.text('详情'), findsOneWidget);
    await tester.tap(item('今天'));
    await tester.pumpAndSettle();
    expect(router.routerDelegate.currentConfiguration.uri.path, '/0', reason: '有推入的页面时再点回这一栏首页');
    expect(find.text('详情'), findsNothing);
    expect(calls, isEmpty);
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  // [人工决策] 见 android/app/src/main/AndroidManifest.xml 的 MainActivity：横屏下悬浮底栏盖住约三分之一内容，安卓手机锁竖屏，同 iOS 只竖屏；
  // [人工决策-2026-12-18 17:20:23] 5A 启动由 main.dart 锁竖屏，影院与漫画只通过设备方向租约申请例外。
  test('安卓主界面与 iOS 默认竖屏，窗口方向只经启动和设备协调器切换', () {
    final ohos = jsonDecode(File('ohos/entry/src/main/module.json5').readAsStringSync()) as Map<String, dynamic>;
    final module = ohos['module'] as Map<String, dynamic>;
    final entry = (module['abilities'] as List).singleWhere((a) => a['name'] == 'EntryAbility');
    expect(entry['orientation'], 'auto_rotation_restricted');
    expect(entry['supportWindowMode'], containsAll(['fullscreen', 'floating', 'split']));
    expect(module['deviceTypes'], containsAll(['phone', 'tablet', '2in1']));
    expect(File('lib/main.dart').readAsStringSync(), contains('campusIsOhos ? Future<void>.value() : SystemChrome.setPreferredOrientations'));
    final manifest = File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
    final activity = RegExp(r'<activity\s[^>]*android:name="\.MainActivity"[^>]*>').firstMatch(manifest)!.group(0)!;
    expect(activity, contains('android:screenOrientation="portrait"'));
    final plist = File('ios/Runner/Info.plist').readAsStringSync();
    final orientations = RegExp(r'<key>UISupportedInterfaceOrientations</key>\s*<array>([\s\S]*?)</array>').firstMatch(plist)!.group(1)!;
    expect(RegExp(r'<string>(\w+)</string>').allMatches(orientations).map((match) => match.group(1)), ['UIInterfaceOrientationPortrait', 'UIInterfaceOrientationLandscapeLeft', 'UIInterfaceOrientationLandscapeRight']);
    expect(File('lib/main.dart').readAsStringSync(), contains('setPreferredOrientations(const [DeviceOrientation.portraitUp])'));
    // 只约束改变屏幕方向的入口；扫码读设备方向换算图像坐标，不会把界面转横屏。
    final orientationCallers = [
      for (final file in Directory('lib').listSync(recursive: true).whereType<File>().where((file) => file.path.endsWith('.dart')))
        if (file.readAsStringSync().contains('setPreferredOrientations')) file.path.replaceAll(r'\', '/'),
    ]..sort();
    expect(orientationCallers, ['lib/device/display_orientation_device.dart', 'lib/main.dart']);
  });

  // [人工决策] 见 lib/theme/animated_branches.dart：iOS 上切分支直接到位，安卓照旧两页并排滑动。
  testWidgets('切分支：iOS 直接到位，安卓并排滑动', (tester) async {
    Widget branches(int index) => MaterialApp(home: AnimatedBranches(index: index, children: const [Text('第一栏'), Text('第二栏')]));
    await tester.pumpWidget(branches(0));
    await tester.pumpWidget(branches(1));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    if (debugDefaultTargetPlatformOverride == TargetPlatform.iOS) {
      expect(tester.getTopLeft(find.text('第二栏')).dx, 0);
      expect(find.text('第一栏'), findsNothing);
    } else {
      expect(tester.getTopLeft(find.text('第二栏')).dx, greaterThan(0));
      expect(find.text('第一栏'), findsOneWidget);
    }
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.text('第二栏')).dx, 0);
  }, variant: const TargetPlatformVariant({TargetPlatform.android, TargetPlatform.iOS}));
}
