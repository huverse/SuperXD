import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as path;

import 'package:superxd/app_diagnostics.dart';
import 'package:superxd/app_lifecycle.dart';
import 'package:superxd/app_services.dart';
import 'package:superxd/app_session.dart';
import 'package:superxd/app_shell.dart';
import 'package:superxd/application/quick_nav.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/domain/painting.dart';
import 'package:superxd/domain/quick_nav.dart';
import 'package:superxd/local/developer_settings.dart';
import 'package:superxd/local/diagnostic_log.dart';
import 'package:superxd/local/quick_nav_memory.dart';
import 'package:superxd/main.dart' show SplashBootstrap, runBootstrapAttempt;
import 'package:superxd/page/painting_splash.dart';
import 'package:superxd/theme/campus_animated_list.dart';
import 'package:superxd/theme/campus_background.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_motion.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_side_drawer.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/short_video/parse_coordinator.dart';
import 'package:superxd/toolbox/short_video/parse_result.dart';
import 'package:superxd/toolbox/short_video/short_video_page.dart';
import 'package:superxd/toolbox/short_video/short_video_service.dart';
import 'package:superxd/toolbox/toolbox_catalog.dart';
import 'package:superxd/toolbox/toolbox_models.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

import 'fixture_campus_gateway.dart';
import 'page_fixture_support.dart';
import 'toolbox_test_support.dart';

final _probePng = Uint8List.fromList(
  img.encodePng(img.Image(width: 16, height: 9)..clear(img.ColorRgb8(120, 140, 180))),
);

const _probePainting = Painting(
  id: 'r10',
  title: '合成画作',
  note: '',
  asset: 'assets/paintings/misty_sunrise.jpg',
  width: 16,
  height: 9,
  focus: .5,
  horizon: [0xFF8899AA, 0xFF99AABB],
  sky: 0xFFCCCCDD,
);

class _IdentityProbe extends StatefulWidget {
  const _IdentityProbe({super.key, required this.onCreated, required this.onDisposed});
  final VoidCallback onCreated;
  final VoidCallback onDisposed;

  @override
  State<_IdentityProbe> createState() => _IdentityProbeState();
}

class _IdentityProbeState extends State<_IdentityProbe> {
  @override
  void initState() {
    super.initState();
    widget.onCreated();
  }

  @override
  void dispose() {
    widget.onDisposed();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => const Text('stateful-child');
}

class _DeferredRuntime extends ToolboxRuntime {
  _DeferredRuntime(ToolboxFixture fixture, this.gate, {this.failNext = false})
      : super.testing(
          catalog: toolboxCatalog,
          store: fixture.store,
          downloads: fixture.manager,
          services: {'short_video': fixture.shortVideo},
        );
  Completer<void> gate;
  bool failNext;
  bool _ready = false;

  @override
  bool get isInitialized => _ready;

  @override
  Future<void> initialize() async {
    await gate.future;
    if (failNext) {
      failNext = false;
      throw StateError('init failed');
    }
    _ready = true;
  }
}

void main() {
  testWidgets('F01a: 两阶段启动超过 longest (4s) 未就绪时保持可见等待面，不提前退场露出空白', (tester) async {
    final ready = Completer<void>();
    var gone = false;
    var mountedChild = false;
    late StateSetter setOuterState;

    await tester.pumpWidget(
      StatefulBuilder(
        builder: (context, setState) {
          setOuterState = setState;
          return PaintingSplash(
            painting: _probePainting,
            image: MemoryImage(_probePng),
            ready: ready.future,
            shown: Future<void>.value(),
            onReadyToMountChild: () => setState(() => mountedChild = true),
            onGone: () => gone = true,
            child: mountedChild && ready.isCompleted
                ? const MaterialApp(home: Scaffold(body: Text('已就绪应用')))
                : const SizedBox.shrink(),
          );
        },
      ),
    );

    await tester.pump(const Duration(seconds: 5));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();

    expect(gone, isFalse, reason: 'ready 未完成前不得提前溶解露出 SizedBox.shrink');
    expect(find.text('正在准备…'), findsOneWidget, reason: '超过 4s 应给出可见等待提示');

    setOuterState(() {});
    ready.complete();
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();

    expect(gone, isTrue);
    expect(find.text('已就绪应用'), findsOneWidget);
  });

  testWidgets('F01b: SplashBootstrap 三态流转：阶段 B 失败展示可重试恢复界面，点重试恢复进入主应用', (tester) async {
    final firstAttempt = Completer<Widget>();
    var retryCalls = 0;
    var gone = false;

    await tester.pumpWidget(
      SplashBootstrap(
        painting: _probePainting,
        image: MemoryImage(_probePng),
        appReady: firstAttempt.future,
        shown: Future<void>.value(),
        onGone: () => gone = true,
        onRetry: () async {
          retryCalls++;
          return const MaterialApp(home: Scaffold(body: Text('重试后主应用')));
        },
      ),
    );
    await tester.pump();

    firstAttempt.completeError(StateError('db open failed'));
    await tester.pump();
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();

    expect(gone, isTrue);
    expect(find.byType(CampusLoadError), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);

    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();

    expect(retryCalls, 1);
    expect(find.text('重试后主应用'), findsOneWidget);
  });

  testWidgets('F02: CampusAppear / CampusAnimatedColumn / CampusAnimatedSliverList 动画全程保持子 State 身份且落定零图层', (tester) async {
    var appearCreated = 0, appearDisposed = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CampusAppear(
            animate: true,
            child: _IdentityProbe(
              onCreated: () => appearCreated++,
              onDisposed: () => appearDisposed++,
            ),
          ),
        ),
      ),
    );
    final appearState = tester.state(find.byType(_IdentityProbe));
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.layers.whereType<OpacityLayer>(), isNotEmpty);
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pump();

    expect(appearCreated, 1);
    expect(appearDisposed, 0);
    expect(identical(appearState, tester.state(find.byType(_IdentityProbe))), isTrue);
    final appearRender = tester.allRenderObjects.firstWhere(
      (r) => r.runtimeType.toString() == '_RenderCampusListTransition',
    );
    expect(appearRender.debugLayer, isNull, reason: '落定后列表过渡 RenderObject 零 OpacityLayer/ClipRectLayer');

    // CampusAnimatedColumn 与 CampusAnimatedSliverList 新增、移除相邻项后，保留项与新入场项均不重建 State。
    var colCreated = 0, colDisposed = 0;
    var sliverCreated = 0, sliverDisposed = 0;
    var items = ['a'];
    late StateSetter setItems;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) {
              setItems = setState;
              return CustomScrollView(
                slivers: [
                  SliverToBoxAdapter(
                    child: CampusAnimatedColumn(
                      children: [
                        for (final id in items)
                          _IdentityProbe(
                            key: ValueKey('c-$id'),
                            onCreated: () {
                              if (id == 'b') colCreated++;
                            },
                            onDisposed: () {
                              if (id == 'b') colDisposed++;
                            },
                          ),
                      ],
                    ),
                  ),
                  CampusAnimatedSliverList<String>(
                    items: items,
                    keyOf: (id) => ValueKey('s-$id'),
                    itemBuilder: (context, id, index, count) => _IdentityProbe(
                      onCreated: () {
                        if (id == 'b') sliverCreated++;
                      },
                      onDisposed: () {
                        if (id == 'b') sliverDisposed++;
                      },
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
    await tester.pump();

    setItems(() => items = ['a', 'b']);
    await tester.pump();
    await tester.pumpAndSettle();

    expect(colCreated, 1, reason: 'CampusAnimatedColumn 新项动画完成不得重建 State');
    expect(colDisposed, 0);
    expect(sliverCreated, 1, reason: 'CampusAnimatedSliverList 新项动画完成不得重建 State');
    expect(sliverDisposed, 0);
    final listRenders = tester.allRenderObjects.where(
      (r) => r.runtimeType.toString() == '_RenderCampusListTransition',
    );
    expect(listRenders.every((r) => r.debugLayer == null), isTrue);
  });

  testWidgets('F03: CampusTonalSurface 与 CampusProminentSurface 反复按压松手保持子 State 身份且静息零 TransformLayer', (tester) async {
    var tonalCreated = 0, tonalDisposed = 0;
    var promCreated = 0, promDisposed = 0;
    var pressed = false;
    late StateSetter update;

    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) {
              update = setState;
              final states = pressed ? {WidgetState.pressed} : <WidgetState>{};
              return Column(
                children: [
                  CampusTonalSurface(
                    states: states,
                    child: _IdentityProbe(
                      key: const ValueKey('tonal'),
                      onCreated: () => tonalCreated++,
                      onDisposed: () => tonalDisposed++,
                    ),
                  ),
                  CampusProminentSurface(
                    states: states,
                    color: CampusPalette.values.first.accent,
                    child: _IdentityProbe(
                      key: const ValueKey('prom'),
                      onCreated: () => promCreated++,
                      onDisposed: () => promDisposed++,
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );

    final initialTonal = tester.state(find.byKey(const ValueKey('tonal')));
    final initialProm = tester.state(find.byKey(const ValueKey('prom')));
    for (var i = 0; i < 2; i++) {
      update(() => pressed = true);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      update(() => pressed = false);
      await tester.pumpAndSettle();
    }

    expect(tonalCreated, 1);
    expect(tonalDisposed, 0);
    expect(promCreated, 1);
    expect(promDisposed, 0);
    expect(identical(initialTonal, tester.state(find.byKey(const ValueKey('tonal')))), isTrue);
    expect(identical(initialProm, tester.state(find.byKey(const ValueKey('prom')))), isTrue);
  });

  testWidgets('F04: 减少动画下 PaintingSplash 即使传入 SynchronousFuture(shown) 也只在构建外通知一次挂载', (tester) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);

    final ready = Completer<void>();
    var mountCalls = 0;
    var mountedChild = false;

    await tester.pumpWidget(
      StatefulBuilder(
        builder: (context, setState) => PaintingSplash(
          painting: _probePainting,
          image: MemoryImage(_probePng),
          ready: ready.future,
          shown: SynchronousFuture<void>(null),
          onReadyToMountChild: () {
            mountCalls++;
            setState(() => mountedChild = true);
          },
          child: mountedChild ? const SizedBox() : const SizedBox.shrink(),
        ),
      ),
    );

    expect(tester.takeException(), isNull, reason: '减少动画构建期间绝不能触发 !_dirty 断言');
    await tester.pump();
    expect(mountCalls, 1);
    expect(mountedChild, isTrue);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('冷路径视频解析首帧即挂载稳定表单骨架，推入中途服务就绪不替换表单且历史等转场落定后再挂', (tester) async {
    final fixture = ToolboxFixture();
    await tester.runAsync(() async {
      await fixture.initialize();
      await fixture.shortVideo.store.addHistory(
        id: 'cold_h1',
        sourceUrl: Uri.parse('https://v.example.com/cold1'),
        providerId: 'bugpk',
        title: '冷路径合成历史条目',
        kind: 'video',
      );
    });
    addTearDown(() => tester.runAsync(fixture.close));

    final gate = Completer<void>();
    final runtime = _DeferredRuntime(fixture, gate);
    final nav = GlobalKey<NavigatorState>();

    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        navigatorKey: nav,
        home: const Scaffold(body: Text('首页')),
      ),
    );

    final route = CampusPageRoute<void>(builder: (_) => ShortVideoPage(runtime: runtime));
    unawaited(nav.currentState!.push(route));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 90));

    // 冷路径推入中途：表单骨架已在场，无加载页整页占位。
    expect(find.byType(TextField), findsOneWidget);
    expect(find.text('正在准备'), findsNothing);
    final fieldStateBefore = tester.state(find.byType(TextField));

    // 服务在路由尚未完成时就绪：表单 State 不重建，且最近历史待路由落定后再提交。
    gate.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 10));
    expect(route.animation!.value, inExclusiveRange(0, 1));
    expect(identical(fieldStateBefore, tester.state(find.byType(TextField))), isTrue);
    expect(find.text('冷路径合成历史条目'), findsNothing, reason: '最近历史不在转场中途抢帧提交');

    // 路由落定后历史列表平滑就位，表单 State 仍为同一个实例。
    await tester.pumpAndSettle();
    expect(identical(fieldStateBefore, tester.state(find.byType(TextField))), isTrue);
    expect(find.text('冷路径合成历史条目'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('冷路径视频解析初始化失败展示错误并支持重试恢复', (tester) async {
    final fixture = ToolboxFixture();
    await tester.runAsync(fixture.initialize);
    addTearDown(() => tester.runAsync(fixture.close));

    final gate = Completer<void>();
    final runtime = _DeferredRuntime(fixture, gate, failNext: true);

    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        home: ShortVideoPage(runtime: runtime),
      ),
    );
    await tester.pump();
    expect(find.byType(TextField), findsOneWidget);

    gate.complete();
    await tester.pumpAndSettle();
    expect(find.text('准备失败'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);

    runtime.gate = Completer<void>()..complete();
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsOneWidget);
    expect(find.text('准备失败'), findsNothing);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('侧栏完全打开静止浏览时只暂停云雾、不阻塞 SuperXdApp 开屏后预热队列', (tester) async {
    SuperXdApp.resetDebugWarmCounters();
    final fixture = ToolboxFixture();
    await tester.runAsync(fixture.initialize);
    addTearDown(() => tester.runAsync(fixture.close));
    final fixtures = pageFixtures();
    final session = AppSession(
      FixtureAccounts(FixtureCampusGateway(readText: (name) async => fixtures[name]!), signedIn: true),
    );
    await session.restore();
    final nav = QuickNav(memory: FileQuickNavMemory.memory(const QuickNavPrefs()));
    final splashGone = ValueNotifier(false);

    await tester.pumpWidget(
      SuperXdApp(
        session: session,
        backgroundPhase: .18,
        splashGone: splashGone,
        services: AppServices(quickNav: nav, toolbox: fixture.runtime),
      ),
    );
    await tester.pump();

    await tester.tap(find.byTooltip('侧栏'));
    await tester.pumpAndSettle();
    expect(tester.state<CampusSideDrawerState>(find.byType(CampusSideDrawer)).isOpen, isTrue);
    expect(campusDecorPaused.value, isTrue);
    expect(campusInteractionActive.value, isFalse);

    splashGone.value = true;
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 40));
    }
    expect(
      SuperXdApp.debugPostSplashSteps,
      greaterThanOrEqualTo(10),
      reason: '侧栏静止打开期间不得饿死开屏后预热队列',
    );

    await tester.pumpWidget(const SizedBox());
    session.dispose();
    splashGone.dispose();
  });

  testWidgets('外壳通过 ToolboxWarmable 契约采集预热样板，不直接导入 ShortVideoService', (tester) async {
    final shellSource = File('lib/app_shell.dart').readAsStringSync();
    expect(shellSource, isNot(contains('short_video_service.dart')));

    final fixture = ToolboxFixture();
    await tester.runAsync(() async {
      await fixture.initialize();
      await fixture.shortVideo.store.addHistory(
        id: 'warm_h1',
        sourceUrl: Uri.parse('https://v.example.com/w1'),
        providerId: 'bugpk',
        title: '契约预热样本标题',
        kind: 'video',
      );
    });
    addTearDown(() => tester.runAsync(fixture.close));

    final samples = fixture.runtime.warmTextSamples().toList();
    expect(samples, contains('契约预热样本标题'));
    expect(samples, contains('BugPK'));
  });

  testWidgets('CampusScrollFade 在非平移变换（缩放/旋转）下自动回退至 BlendMode.dstIn 不越界报错', (tester) async {
    for (final wrap in [
      (Widget child) => Transform.scale(scale: 0.85, child: child),
      (Widget child) => Transform.rotate(angle: 0.08, child: child),
    ]) {
      await tester.pumpWidget(
        MaterialApp(
          theme: campusTheme(palette: CampusPalette.values.first),
          builder: (context, child) => CampusAtmosphere(phase: .18, child: child!),
          home: Scaffold(
            body: wrap(
              CampusScrollFade(
                bottom: 64,
                child: ListView.builder(
                  itemCount: 18,
                  itemBuilder: (context, index) => Padding(
                    padding: const EdgeInsets.all(12),
                    child: CampusSurface(child: SizedBox(height: 48, child: Text('条目 $index'))),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('R1a: 冷路径短视频页退出动画途中服务就绪时取消待执行的下载管理与设置操作', (tester) async {
    final fixture = ToolboxFixture();
    await tester.runAsync(fixture.initialize);
    addTearDown(() => tester.runAsync(fixture.close));

    for (final actionLabel in ['下载管理', '设置']) {
      final gate = Completer<void>();
      final runtime = _DeferredRuntime(fixture, gate);
      final nav = GlobalKey<NavigatorState>();
      final pushed = <String?>[];
      final observer = _RouteRecorder(pushed);

      await tester.pumpWidget(
        MaterialApp(
          theme: campusTheme(),
          navigatorKey: nav,
          navigatorObservers: [observer],
          home: const Scaffold(body: Text('首页')),
        ),
      );

      unawaited(nav.currentState!.push(
        CampusPageRoute<void>(name: 'Video', builder: (_) => ShortVideoPage(runtime: runtime)),
      ));
      await tester.pumpAndSettle();

      await tester.tap(find.text(actionLabel));
      await tester.pump();
      nav.currentState!.pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));

      gate.complete();
      await tester.pump();
      await tester.pumpAndSettle();

      expect(pushed, isNot(contains('DownloadsPage')), reason: '退页后不得弹出下载页 ($actionLabel)');
      expect(find.text('解析设置'), findsNothing, reason: '退页后不得弹出设置弹层 ($actionLabel)');
      expect(find.text('首页'), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('R1b: 冷路径短视频页被另一页面盖住时取消待执行的下载管理导航', (tester) async {
    final fixture = ToolboxFixture();
    await tester.runAsync(fixture.initialize);
    addTearDown(() => tester.runAsync(fixture.close));

    final gate = Completer<void>();
    final runtime = _DeferredRuntime(fixture, gate);
    final nav = GlobalKey<NavigatorState>();
    final pushed = <String?>[];
    final observer = _RouteRecorder(pushed);

    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        navigatorKey: nav,
        navigatorObservers: [observer],
        home: const Scaffold(body: Text('首页')),
      ),
    );

    unawaited(nav.currentState!.push(
      CampusPageRoute<void>(name: 'Video', builder: (_) => ShortVideoPage(runtime: runtime)),
    ));
    await tester.pumpAndSettle();

    await tester.tap(find.text('下载管理'));
    await tester.pump();

    // 另一路由压到短视频页之上，当前页不再是顶层可操作路由。
    unawaited(nav.currentState!.push(
      CampusPageRoute<void>(name: 'CoverPage', builder: (_) => const Scaffold(body: Text('覆盖页'))),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));

    gate.complete();
    await tester.pump();
    await tester.pumpAndSettle();

    expect(pushed, equals(['/', 'Video', 'CoverPage']));
    expect(find.text('覆盖页'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('R1c: 冷路径短视频页取消返回手势后页面仍可正常完成初始化并响应操作', (tester) async {
    final fixture = ToolboxFixture();
    await tester.runAsync(fixture.initialize);
    addTearDown(() => tester.runAsync(fixture.close));

    final gate = Completer<void>();
    final runtime = _DeferredRuntime(fixture, gate);
    final nav = GlobalKey<NavigatorState>();
    late ModalRoute<void> videoRoute;

    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        navigatorKey: nav,
        home: const Scaffold(body: Text('首页')),
      ),
    );

    videoRoute = CampusPageRoute<void>(name: 'Video', builder: (_) => ShortVideoPage(runtime: runtime));
    unawaited(nav.currentState!.push(videoRoute));
    await tester.pumpAndSettle();

    // 模拟跟手返回开始又取消（userGestureInProgress 置真后复位，未真正 pop）。
    nav.currentState!.didStartUserGesture();
    await tester.pump();
    nav.currentState!.didStopUserGesture();
    await tester.pump();

    gate.complete();
    await tester.pumpAndSettle();

    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();
    expect(find.text('解析设置'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('R1d: 快速返回再进冷路径短视频页时旧页取消导航、新页独立可用', (tester) async {
    final fixture = ToolboxFixture();
    await tester.runAsync(fixture.initialize);
    addTearDown(() => tester.runAsync(fixture.close));

    final gate = Completer<void>();
    final runtime = _DeferredRuntime(fixture, gate);
    final nav = GlobalKey<NavigatorState>();
    final pushed = <String?>[];
    final observer = _RouteRecorder(pushed);

    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        navigatorKey: nav,
        navigatorObservers: [observer],
        home: const Scaffold(body: Text('首页')),
      ),
    );

    unawaited(nav.currentState!.push(
      CampusPageRoute<void>(name: 'Video1', builder: (_) => ShortVideoPage(runtime: runtime)),
    ));
    await tester.pumpAndSettle();

    await tester.tap(find.text('下载管理'));
    await tester.pump();
    nav.currentState!.pop();
    await tester.pump();
    unawaited(nav.currentState!.push(
      CampusPageRoute<void>(name: 'Video2', builder: (_) => ShortVideoPage(runtime: runtime)),
    ));
    await tester.pump(const Duration(milliseconds: 16));

    gate.complete();
    await tester.pumpAndSettle();

    expect(pushed, equals(['/', 'Video1', 'Video2']));
    expect(find.text('视频解析'), findsOneWidget);

    // 新页正常操作可推入下载页。
    await tester.tap(find.text('下载管理'));
    await tester.pumpAndSettle();
    expect(pushed.last, 'DownloadsPage');

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('R2: CampusAppear 与 CampusAnimatedColumn 完整遵守隐藏排语义、过程裁剪与显现恢复契约', (tester) async {
    final semantics = tester.ensureSemantics();
    try {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CampusAppear(
              animate: true,
              child: Semantics(
                label: 'r2_appear_btn',
                button: true,
                onTap: () {},
                child: const SizedBox(width: 100, height: 100),
              ),
            ),
          ),
        ),
      );

      // 首帧 alpha == 0 时不得暴露可点击读屏节点。
      expect(find.semantics.byPredicate((n) => n.label == 'r2_appear_btn').evaluate(), isEmpty);

      // 中间帧可见且带有效动画裁剪边界。
      await tester.pump(const Duration(milliseconds: 100));
      final renderObj = tester.allRenderObjects.firstWhere(
        (r) => r.runtimeType.toString() == '_RenderCampusListTransition',
      ) as RenderProxyBox;
      final clipMid = renderObj.describeApproximatePaintClip(renderObj.child!);
      expect(clipMid, isNotNull);
      expect(clipMid!.height, lessThan(100));
      expect(find.semantics.byPredicate((n) => n.label == 'r2_appear_btn').evaluate(), isNotEmpty);

      // 停稳后语义完整保留、裁剪为 null 且零合成图层。
      await tester.pumpAndSettle();
      expect(renderObj.describeApproximatePaintClip(renderObj.child!), isNull);
      expect(find.semantics.byPredicate((n) => n.label == 'r2_appear_btn').evaluate(), isNotEmpty);

      // 列表移除项退场至 alpha == 0 后必须移除其读屏节点。
      var showSecond = true;
      late StateSetter setOuter;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                setOuter = setState;
                return CampusAnimatedColumn(
                  children: [
                    const SizedBox(key: ValueKey('a'), height: 40, child: Text('保留')),
                    if (showSecond)
                      Semantics(
                        key: const ValueKey('b'),
                        label: 'r2_removed_btn',
                        button: true,
                        onTap: () {},
                        child: const SizedBox(width: 100, height: 40),
                      ),
                  ],
                );
              },
            ),
          ),
        ),
      );
      expect(find.semantics.byPredicate((n) => n.label == 'r2_removed_btn').evaluate(), isNotEmpty);
      setOuter(() => showSecond = false);
      await tester.pump();
      await tester.pump(campusListDuration);
      expect(find.semantics.byPredicate((n) => n.label == 'r2_removed_btn').evaluate(), isEmpty);
      await tester.pumpAndSettle();
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('R3: 启动失败经 BootstrapScope 逆序回滚与撤销 watchDeveloperMode，重试成功后无重复监听', (tester) async {
    final tmp = await tester.runAsync(() => Directory.systemTemp.createTemp('sxd_r3_'));
    addTearDown(() => tester.runAsync(() => tmp!.delete(recursive: true)));
    final logsByAttempt = await tester.runAsync(() async {
      final l1 = await DiagnosticLog.open(
        directory: Directory(path.join(tmp!.path, 'logs_1')),
        exports: Directory(path.join(tmp.path, 'exp_1')),
        publish: (_, _) async => true,
      );
      await l1.flush(settle: true);
      final l2 = await DiagnosticLog.open(
        directory: Directory(path.join(tmp.path, 'logs_2')),
        exports: Directory(path.join(tmp.path, 'exp_2')),
        publish: (_, _) async => true,
      );
      await l2.flush(settle: true);
      return [l1, l2];
    });

    final previousLog = campusLog;
    final previousDiagnostics = campusDiagnostics;
    final captured = <String>[];
    campusLog = captured.add;
    addTearDown(() {
      campusLog = previousLog;
      campusDiagnostics = previousDiagnostics;
    });

    final rollbackOrder = <String>[];
    final lateCompleter = Completer<String>();
    var attempts = 0;
    DeveloperSettings? firstDev;
    DeveloperSettings? secondDev;
    VoidCallback? committedTeardown;

    Future<Widget> simulatedPhaseB() => runBootstrapAttempt((scope) async {
      final attempt = ++attempts;
      final dev = await scope.track(
        Future<DeveloperSettings>.value(DeveloperSettings.memory(enabled: true)),
        (d) {
          rollbackOrder.add('dev_$attempt');
          d.dispose();
        },
      );
      if (attempt == 1) {
        firstDev = dev;
      } else {
        secondDev = dev;
      }

      final logs = await scope.track(
        Future<DiagnosticLog>.value(logsByAttempt![attempt - 1]),
        (l) async {
          rollbackOrder.add('logs_$attempt');
          await l.flush(settle: true);
        },
      );

      final hooks = AppHooks(agreed: Completer<void>().future, policy: const _AlwaysOnlinePolicy());
      scope.register(() {
        rollbackOrder.add('hooks_$attempt');
        hooks.dispose();
      });

      final stopWatch = watchDeveloperMode(dev, logs, environment: () async => const {'version': 'test'});
      scope.register(() {
        rollbackOrder.add('dev_watch_$attempt');
        stopWatch();
      });

      if (attempt == 1) {
        // 注册一个晚于失败才解析的并发 Future，验证回滚后晚到资源也会立即被释放。
        unawaited(scope.track<String>(lateCompleter.future, (v) {
          rollbackOrder.add('late_$v');
        }));
        throw const FileSystemException('simulated rollout.json write failure');
      }

      committedTeardown = () {
        stopWatch();
        hooks.dispose();
        dev.dispose();
        unawaited(logs.flush(settle: true));
      };
      scope.commit();
      return const MaterialApp(home: Scaffold(body: Text('重试已恢复')));
    });

    addTearDown(() => committedTeardown?.call());

    await tester.pumpWidget(
      SplashBootstrap(
        painting: _probePainting,
        image: MemoryImage(_probePng),
        appReady: simulatedPhaseB()..ignore(),
        onRetry: simulatedPhaseB,
        onGone: () {},
        shown: SynchronousFuture<void>(null),
      ),
    );
    await tester.pumpAndSettle();

    // 第 1 次失败：展示恢复界面，且全部资源按依赖逆序回滚完毕。
    expect(find.text('重试'), findsOneWidget);
    expect(rollbackOrder, equals(['dev_watch_1', 'hooks_1', 'logs_1', 'dev_1']));
    expect(campusDiagnostics, isFalse);

    // 迟到的并发 Future 在回滚后才解析，仍会被立即释放。
    lateCompleter.complete('sibling');
    await tester.pump();
    expect(rollbackOrder.last, 'late_sibling');

    // 第 1 轮已释放的 AppLifecycleListener 不得再响应前后台切换；firstDev 已被 dispose。
    captured.clear();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    expect(captured.where((line) => line.contains('action=lifecycle')), isEmpty);
    expect(() => firstDev!.addListener(() {}), throwsFlutterError);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();

    // 点击「重试」后第 2 次成功，仅注册一份生命周期监听（切后台只产生 1 条 hidden lifecycle 日志）。
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('重试已恢复'), findsOneWidget);
    expect(secondDev, isNotNull);

    captured.clear();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await tester.pump();
    final lifecycleLines = captured.where((line) => line.contains('action=lifecycle state=hidden')).toList();
    expect(lifecycleLines.length, 1, reason: '重试后 watchDeveloperMode 不得累积重复 AppLifecycleListener');
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
  });

  testWidgets('ShortVideoPage 解析请求进行中被无关路由覆盖后，先返回再到响应与覆盖期间响应均不得自动推入结果页', (tester) async {
    Future<void> runScenario({required bool respondWhileCovered}) async {
      final fixture = ToolboxFixture();
      await tester.runAsync(fixture.initialize);
      final parser = _GatedVideoParser();
      final service = ShortVideoService(
        coordinator: ParseCoordinator([parser]),
        store: fixture.shortVideo.store,
        downloads: fixture.manager,
        consents: fixture.store,
      );
      final runtime = ToolboxRuntime.testing(
        catalog: toolboxCatalog,
        store: fixture.store,
        downloads: fixture.manager,
        services: {ShortVideoService.serviceId: service},
      );
      addTearDown(() async {
        service.coordinator.close();
        await tester.runAsync(fixture.close);
      });
      await tester.runAsync(() async {
        await fixture.store.grantConsent(parser.source.id, parser.source.consentVersion);
        await fixture.shortVideo.store.setPreference('history_enabled', 'false');
      });

      final nav = GlobalKey<NavigatorState>();
      final pushed = <String?>[];
      await tester.pumpWidget(
        MaterialApp(
          theme: campusTheme(),
          navigatorKey: nav,
          navigatorObservers: [_RouteRecorder(pushed)],
          home: const Scaffold(body: Text('home')),
        ),
      );
      unawaited(
        nav.currentState!.push(
          CampusPageRoute<void>(
            name: 'Video',
            builder: (_) => ShortVideoPage(
              runtime: runtime,
              initialInput: 'https://example.com/work',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('解析'));
      for (var i = 0; i < 30 && parser.calls == 0; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
        await tester.pump();
      }
      expect(parser.calls, 1);

      // 推入无关页面覆盖短视频页，立即作废当前解析动作。
      unawaited(
        nav.currentState!.push(
          CampusPageRoute<void>(
            name: 'Cover',
            builder: (_) => const Scaffold(body: Text('cover')),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump();

      if (respondWhileCovered) {
        await tester.runAsync(() async {
          parser.completers.first.complete(ToolboxFixture.video);
          await Future<void>.delayed(const Duration(milliseconds: 20));
        });
        await tester.pump(const Duration(milliseconds: 80));
        nav.currentState!.pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pump();
      } else {
        nav.currentState!.pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pump();
        await tester.runAsync(() async {
          parser.completers.first.complete(ToolboxFixture.video);
          await Future<void>.delayed(const Duration(milliseconds: 20));
        });
      }

      for (var i = 0; i < 8; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
        await tester.pump(const Duration(milliseconds: 80));
      }
      expect(
        pushed,
        isNot(contains('MediaResultPage')),
        reason: respondWhileCovered
            ? '覆盖期间到达的解析响应不得自动推入结果页'
            : '先返回再到响应时已被覆盖作废的解析仍不得自动推入结果页',
      );
      expect(find.text('解析'), findsOneWidget, reason: '返回短视频页后按钮应恢复可点，不卡在解析中');

      // 返回后主动重新点「解析」应正常开启新代次并推入结果页。
      await tester.tap(find.text('解析'));
      for (var i = 0; i < 30 && parser.calls < 2; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
        await tester.pump();
      }
      expect(parser.calls, 2);
      await tester.runAsync(() async {
        parser.completers[1].complete(ToolboxFixture.video);
        await Future<void>.delayed(const Duration(milliseconds: 20));
      });
      for (var i = 0; i < 12 && !pushed.contains('MediaResultPage'); i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
        await tester.pump(const Duration(milliseconds: 80));
      }
      expect(pushed, contains('MediaResultPage'));
      await tester.pumpWidget(const SizedBox());
    }

    await runScenario(respondWhileCovered: false);
    await runScenario(respondWhileCovered: true);
  });

  testWidgets('ShortVideoPage 自有授权弹窗同意后可正常完成解析，但同意后在网络等待期被覆盖仍作废', (tester) async {
    Future<List<String?>> runConsentFlow({required bool coverAfterConsent}) async {
      final fixture = ToolboxFixture();
      await tester.runAsync(fixture.initialize);
      final parser = _GatedVideoParser();
      final service = ShortVideoService(
        coordinator: ParseCoordinator([parser]),
        store: fixture.shortVideo.store,
        downloads: fixture.manager,
        consents: fixture.store,
      );
      final runtime = ToolboxRuntime.testing(
        catalog: toolboxCatalog,
        store: fixture.store,
        downloads: fixture.manager,
        services: {ShortVideoService.serviceId: service},
      );
      addTearDown(() async {
        service.coordinator.close();
        await tester.runAsync(fixture.close);
      });
      await tester.runAsync(() => fixture.shortVideo.store.setPreference('history_enabled', 'false'));

      final nav = GlobalKey<NavigatorState>();
      final pushed = <String?>[];
      await tester.pumpWidget(
        MaterialApp(
          theme: campusTheme(),
          navigatorKey: nav,
          navigatorObservers: [_RouteRecorder(pushed)],
          home: const Scaffold(body: Text('home')),
        ),
      );
      unawaited(
        nav.currentState!.push(
          CampusPageRoute<void>(
            name: 'Video',
            builder: (_) => ShortVideoPage(
              runtime: runtime,
              initialInput: 'https://example.com/work',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('解析'));
      for (var i = 0; i < 30 && find.text('同意并解析').evaluate().isEmpty; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
        await tester.pump(const Duration(milliseconds: 40));
      }
      expect(find.text('同意并解析'), findsOneWidget);
      await tester.tap(find.text('同意并解析'));
      for (var i = 0; i < 40 && parser.calls == 0; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
        await tester.pump(const Duration(milliseconds: 40));
      }
      expect(parser.calls, 1, reason: '同意自有第三方授权弹窗后应沿同一代次继续发出解析请求');

      if (coverAfterConsent) {
        unawaited(
          nav.currentState!.push(
            CampusPageRoute<void>(
              name: 'Cover',
              builder: (_) => const Scaffold(body: Text('cover')),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pump();
        nav.currentState!.pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pump();
      }

      await tester.runAsync(() async {
        parser.completers.first.complete(ToolboxFixture.video);
        await Future<void>.delayed(const Duration(milliseconds: 20));
      });
      for (var i = 0; i < 12; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
        await tester.pump(const Duration(milliseconds: 80));
      }
      final result = List<String?>.of(pushed);
      await tester.pumpWidget(const SizedBox());
      return result;
    }

    final normalRoutes = await runConsentFlow(coverAfterConsent: false);
    expect(normalRoutes, contains('MediaResultPage'));

    final coveredRoutes = await runConsentFlow(coverAfterConsent: true);
    expect(coveredRoutes, isNot(contains('MediaResultPage')));
  });

  testWidgets('CampusScrollFade 在云雾缓存就绪时遇非平移变换回退至 BlendMode.dstIn 并按边缘渐隐', (tester) async {
    final boundaryKey = GlobalKey();
    final fadeKey = GlobalKey();
    final controller = ScrollController(initialScrollOffset: 120);
    addTearDown(controller.dispose);
    CampusFogBackdrop? capturedFog;

    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(palette: CampusPalette.values.first),
        builder: (context, child) => CampusAtmosphere(phase: .18, child: child!),
        home: Scaffold(
          backgroundColor: Colors.transparent,
          body: Center(
            child: RepaintBoundary(
              key: boundaryKey,
              child: SizedBox(
                width: 240,
                height: 240,
                child: Transform.scale(
                  scale: 0.85,
                  child: Builder(
                    builder: (context) {
                      capturedFog = CampusFogBackdrop.maybeOf(context);
                      return CampusScrollFade(
                        key: fadeKey,
                        bottom: 48,
                        child: ListView.builder(
                          controller: controller,
                          itemCount: 20,
                          itemBuilder: (_, _) => const SizedBox(
                            height: 40,
                            child: ColoredBox(color: Color(0xFF102030)),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    // 确认云雾快路径前置条件与贴图缓存已真实就绪，且祖先变换确实为非平移，从而命中云雾回退分支。
    expect(capturedFog, isNotNull);
    expect(capturedFog!.active, isTrue);
    expect(capturedFog!.cache.image, isNotNull);
    expect(capturedFog!.cache.scale, greaterThan(0));
    final fadeBox = fadeKey.currentContext!.findRenderObject()! as RenderBox;
    expect(MatrixUtils.getAsTranslation(fadeBox.getTransformTo(null)), isNull);

    final boundary = boundaryKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final bytes = await tester.runAsync(() async {
      final image = await boundary.toImage();
      final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      image.dispose();
      return (width: image.width, height: image.height, data: data!.buffer.asUint8List());
    });

    int alphaAt(int x, int y) => bytes!.data[(y * bytes.width + x) * 4 + 3];
    final midX = bytes!.width ~/ 2;
    // 缩放到 0.85 后居中，内容垂直范围约占 [0.075*H .. 0.925*H]；
    // 顶边与底边渐隐带内的 alpha 必须明显低于中段实色区（证明 dstIn 渐隐生效，而非画出不透明云雾条或整块实色）。
    final topEdgeAlpha = alphaAt(midX, (bytes.height * 0.085).round());
    final midAlpha = alphaAt(midX, bytes.height ~/ 2);
    final bottomEdgeAlpha = alphaAt(midX, (bytes.height * 0.915).round());

    expect(midAlpha, greaterThan(240), reason: '中段非渐隐区应保持实色');
    expect(topEdgeAlpha, lessThan(140), reason: '非平移回退的顶边应实际渐隐透明');
    expect(bottomEdgeAlpha, lessThan(140), reason: '非平移回退的底边应实际渐隐透明');
  });
}

class _GatedVideoParser extends FakeVideoParser {
  final completers = <Completer<ParseResult>>[];

  @override
  Future<ParseResult> resolve(Uri uri, ToolboxCancellation cancellation) {
    calls++;
    final completer = Completer<ParseResult>();
    completers.add(completer);
    return completer.future;
  }
}

class _RouteRecorder extends NavigatorObserver {
  _RouteRecorder(this.pushed);
  final List<String?> pushed;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    pushed.add(route is CampusPageRoute ? route.name : route.settings.name);
  }
}

class _AlwaysOnlinePolicy implements NetworkPolicy {
  const _AlwaysOnlinePolicy();

  @override
  bool allows(NetworkService service) => true;
}
