import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

import 'package:superxd/app_services.dart';
import 'package:superxd/app_session.dart';
import 'package:superxd/app_shell.dart';
import 'package:superxd/application/quick_nav.dart';
import 'package:superxd/domain/painting.dart';
import 'package:superxd/domain/quick_nav.dart';
import 'package:superxd/local/quick_nav_memory.dart';
import 'package:superxd/main.dart' show SplashBootstrap;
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
import 'package:superxd/toolbox/short_video/short_video_page.dart';
import 'package:superxd/toolbox/toolbox_catalog.dart';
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
}
