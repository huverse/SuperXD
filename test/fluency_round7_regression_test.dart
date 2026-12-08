import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/app_lifecycle.dart';
import 'package:superxd/app_services.dart';
import 'package:superxd/app_session.dart';
import 'package:superxd/app_shell.dart';
import 'package:superxd/application/quick_nav.dart';
import 'package:superxd/domain/campus_gateway.dart';
import 'package:superxd/domain/quick_nav.dart';
import 'package:superxd/domain/schedule_store.dart';
import 'package:superxd/domain/sync_record.dart';
import 'package:superxd/local/quick_nav_memory.dart';
import 'package:superxd/page/live_clock.dart';
import 'package:superxd/page/schedule_page.dart';
import 'package:superxd/page/side_drawer.dart';
import 'package:superxd/page/splash_signature.dart';
import 'package:superxd/page/today_page.dart';
import 'package:superxd/theme/campus_background.dart';
import 'package:superxd/theme/campus_motion.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_pull_button.dart';
import 'package:superxd/theme/campus_side_drawer.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/glass_panel.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

import 'fixture_campus_gateway.dart';
import 'page_fixture_support.dart';

void main() {
  testWidgets(
    '60Hz 上报的高刷容器下 CampusFirstFrameVsync 不误扣 22ms 常规抖动，仅拦截 ≥28ms 首帧卡顿，且侧栏弹簧受保护不硬跳',
    (tester) async {
      tester.view.display.refreshRate = 60;
      addTearDown(tester.view.display.resetRefreshRate);

      late NavigatorState navigator;
      await tester.pumpWidget(
        MaterialApp(
          theme: campusTheme(),
          home: Builder(
            builder: (context) {
              navigator = Navigator.of(context);
              return const Scaffold(body: Text('首页'));
            },
          ),
        ),
      );

      var fakeWallMicros = 0;
      final vsync = CampusFirstFrameVsync(
        navigator,
        monotonicMicros: () => fakeWallMicros,
      );
      final jitterController = AnimationController(
        duration: const Duration(milliseconds: 360),
        vsync: vsync,
      );
      unawaited(jitterController.forward());
      await tester.pump();
      // 常规 22ms 抖动（< 28ms 首帧卡顿阈值）不得被误扣。
      fakeWallMicros += 22000;
      await tester.pump(const Duration(milliseconds: 22));
      expect(
        jitterController.value,
        closeTo(22 / 360, 0.004),
        reason: '上报 60Hz 的容器上 22ms 常规抖动不应被误扣',
      );
      jitterController.dispose();

      final controller = AnimationController(
        duration: const Duration(milliseconds: 360),
        vsync: vsync,
      );

      unawaited(controller.forward());
      await tester.pump();
      // 确定性注入 34ms 多帧冷构建卡顿：首步应扣回单帧步进，而非吃掉 34ms 起步段。
      fakeWallMicros += 34000;
      await tester.pump(const Duration(milliseconds: 34));
      expect(
        controller.value,
        lessThan(16 / 360),
        reason: '上报 60Hz 的容器上 ≥28ms 真实首帧卡顿应被压缩回单帧步进',
      );
      controller.dispose();

      final drawerKey = GlobalKey<CampusSideDrawerState>();
      await tester.pumpWidget(
        MaterialApp(
          theme: campusTheme(),
          home: CampusSideDrawer(
            key: drawerKey,
            drawer: const ColoredBox(color: Colors.white),
            child: const Scaffold(body: Text('正文')),
          ),
        ),
      );
      await tester.pumpAndSettle();

      drawerKey.currentState!.open();
      await tester.pump();
      // 模拟冷首开或后台恢复后的 65ms 首帧卡顿：受首帧防跳帧保护后侧栏应从低进度平滑起步，而非直接硬跳至半屏以上。
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 65)),
      );
      await tester.pump(const Duration(milliseconds: 65));
      expect(
        drawerKey.currentState!.progress.value,
        lessThan(0.25),
        reason: '侧栏弹簧经 CampusFirstFrameVsync 保护后，首帧卡顿不应吃掉前半段滑出过渡',
      );

      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    '侧栏签名与玻璃搜索钮分离重绘边界，且推开过半滑行中暂不起笔、近到位后再流畅手写',
    (tester) async {
      final fixtures = pageFixtures();
      final session = AppSession(
        FixtureAccounts(
          FixtureCampusGateway(readText: (name) async => fixtures[name]!),
          signedIn: true,
        ),
      );
      await session.restore();
      final nav = QuickNav(
        memory: FileQuickNavMemory.memory(const QuickNavPrefs()),
      );
      await tester.pumpWidget(
        SuperXdApp(
          session: session,
          backgroundPhase: .18,
          services: AppServices(quickNav: nav),
        ),
      );
      await tester.pumpAndSettle();

      final drawer = tester.state<CampusSideDrawerState>(
        find.byType(CampusSideDrawer),
      );

      SplashSignaturePainter signaturePainter() => tester
          .widgetList<CustomPaint>(
            find.descendant(
              of: find.byType(SideDrawerPanel),
              matching: find.byType(CustomPaint),
            ),
          )
          .map((paint) => paint.painter)
          .whereType<SplashSignaturePainter>()
          .single;

      // 打开侧栏并步进到滑出中段（0.55–0.85）：即使宿主并行跑单测导致首帧触发防跳帧保护，也在同一中段检查，此时仍在高速滑行，连笔签名不应抢占抽屉帧预算。
      await tester.tap(find.byTooltip('侧栏'));
      await tester.pump();
      for (var step = 0; step < 30 && drawer.progress.value < 0.55; step++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(drawer.progress.value, greaterThanOrEqualTo(0.55));
      expect(drawer.progress.value, lessThan(0.85));
      expect(
        signaturePainter().progress,
        0.0,
        reason: '侧栏仍在高速滑出中段时不提前启动 1800ms 贝塞尔连笔签名',
      );

      // 签名 CustomPaint 的最近 RepaintBoundary 祖先不得同时包住玻璃 CampusPullButton。
      final sigFinder = find.byWidgetPredicate(
        (widget) =>
            widget is CustomPaint && widget.painter is SplashSignaturePainter,
      );
      final nearestBoundary = find
          .ancestor(of: sigFinder, matching: find.byType(RepaintBoundary))
          .first;
      expect(
        find.descendant(
          of: nearestBoundary,
          matching: find.byType(CampusPullButton),
        ),
        findsNothing,
        reason: '连笔签名必须独占重绘边界，避免每帧动画连带失效右侧玻璃搜索钮的 BackdropFilter',
      );

      // 推进到侧栏近到位（>= 0.90），签名开始书写。
      for (var step = 0; step < 60 && drawer.progress.value < 0.90; step++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      for (var step = 0; step < 20 && signaturePainter().progress <= 0.05; step++) {
        await tester.pump(const Duration(milliseconds: 24));
      }
      expect(signaturePainter().progress, greaterThan(0.05));

      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
      session.dispose();
    },
  );

  testWidgets(
    'AppHooks 后台恢复钩子过保护窗后才错峰执行、交互期间主动让路且再次退后台时取消待发队列',
    (tester) async {
      await tester.pumpWidget(const SizedBox());
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);

      final hooks = AppHooks(
        agreed: Future<void>.value(),
        settled: Future<void>.value(),
        stagger: const Duration(milliseconds: 120),
        resumeDelay: const Duration(milliseconds: 500),
      );
      addTearDown(hooks.dispose);
      await tester.pump();

      final calls = <String>[];
      hooks.onShow('Urgent', () => calls.add('urgent'));
      hooks.onShow('Notes', () => calls.add('notes'), background: true);
      hooks.onResume('Rollouts', () => calls.add('rollouts'), background: true);
      hooks.onResume('Unlocks', () => calls.add('unlocks'), background: true);

      void cycleResume() {
        for (final state in const [
          AppLifecycleState.inactive,
          AppLifecycleState.hidden,
          AppLifecycleState.paused,
          AppLifecycleState.hidden,
          AppLifecycleState.inactive,
          AppLifecycleState.resumed,
        ]) {
          tester.binding.handleAppLifecycleStateChanged(state);
        }
      }

      cycleResume();
      expect(calls, ['urgent'], reason: '恢复首帧只跑紧急同步状态，后台网络/对账钩子延后执行');

      // 在保护窗到期前进入前景交互：即使过了 500ms 保护窗，交互未结束前后台钩子必须继续让路。
      await tester.pump(const Duration(milliseconds: 400));
      final release = campusInteractionActive.acquire();
      addTearDown(release);
      await tester.pump(const Duration(milliseconds: 300));
      expect(calls, ['urgent'], reason: '前景转场或侧栏互动期间后台恢复钩子不得抢占主线程');

      // 释放交互后，后台恢复钩子按 120ms 间隔逐个错峰执行，绝不单帧并发。
      release();
      await tester.pump(const Duration(milliseconds: 110));
      expect(calls.length, 2, reason: '首个后台恢复钩子在交互结束后落定执行');
      await tester.pump(const Duration(milliseconds: 120));
      expect(calls.length, 3);
      await tester.pump(const Duration(milliseconds: 120));
      expect(calls, ['urgent', 'notes', 'rollouts', 'unlocks']);

      // 再次回到前台但在保护窗内切回后台：尚未发出的后台恢复队列应直接取消，不留在后台空跑。
      calls.clear();
      cycleResume();
      expect(calls, ['urgent']);
      await tester.pump(const Duration(milliseconds: 200));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump(const Duration(seconds: 1));
      expect(calls, ['urgent'], reason: '保护窗内退回后台时取消排队中的恢复钩子');
    },
  );

  testWidgets(
    'CampusAtmosphere 配置恢复保护窗后，后台恢复首段静持缓存云雾不触发 20Hz 离屏重绘，窗后无缝续走',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: CampusMotion(
            child: CampusAtmosphere(
              resumeGrace: CampusAtmosphere.defaultResumeGrace,
              child: const SizedBox.expand(),
            ),
          ),
        ),
      );
      Animation<double> progress() =>
          (tester
                      .widget<CustomPaint>(
                        find.byWidgetPredicate(
                          (widget) =>
                              widget is CustomPaint &&
                              widget.painter is AtmospherePainter,
                        ),
                      )
                      .painter!
                  as AtmospherePainter)
              .progress;

      await tester.pump(const Duration(milliseconds: 500));
      expect(progress().value, greaterThan(0));

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      final frozen = progress().value;

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(
        progress().value,
        frozen,
        reason: '后台恢复保护窗内云雾保持静态缓存，避免首帧与首次点按撞上每 50ms 的 toImageSync',
      );

      await tester.pump(const Duration(milliseconds: 600));
      expect(
        progress().value,
        greaterThan(frozen),
        reason: '保护窗结束后云雾从原相位无缝续走',
      );
      await tester.pumpWidget(const SizedBox());
    },
  );

  test(
    'AtmosphereCache 在高分屏（391×844 @ 3.38x）封顶离屏最长边 480px，且深浅两色仍与直接画无肉眼差别',
    () async {
      const size = Size(391, 844), ratio = 3.38;
      for (final palette in [
        CampusPalette.values.first,
        CampusPalette.darkValues.first,
      ]) {
        final cache = AtmosphereCache();
        addTearDown(cache.dispose);
        final recorder = ui.PictureRecorder();
        AtmospherePainter(
          progress: const AlwaysStoppedAnimation(0.37),
          highContrast: false,
          palette: palette,
          cache: cache,
          ratio: ratio,
        ).paint(Canvas(recorder)..scale(1), size);
        recorder.endRecording().dispose();
        final img = cache.debugImage!;
        expect(img.height, lessThanOrEqualTo(481));
        expect(img.width, lessThanOrEqualTo(260));

        Future<List<int>> sample(AtmosphereCache? c) async {
          final rec = ui.PictureRecorder();
          AtmospherePainter(
            progress: const AlwaysStoppedAnimation(0.37),
            highContrast: false,
            palette: palette,
            cache: c,
            ratio: ratio,
          ).paint(Canvas(rec)..scale(0.5), size);
          final pic = rec.endRecording();
          final out = await pic.toImage(
            (size.width * 0.5).floor(),
            (size.height * 0.5).floor(),
          );
          final bytes =
              (await out.toByteData(
                format: ui.ImageByteFormat.rawRgba,
              ))!.buffer.asUint8List().toList();
          out.dispose();
          pic.dispose();
          return bytes;
        }

        final direct = await sample(null);
        final cached = await sample(cache);
        var total = 0, worst = 0;
        for (var i = 0; i < direct.length; i++) {
          final diff = (direct[i] - cached[i]).abs();
          total += diff;
          if (diff > worst) worst = diff;
        }
        expect(total / direct.length, lessThan(1.0));
        expect(worst, lessThanOrEqualTo(6));
      }
    },
  );

  testWidgets(
    'TodayPage 热缓存未变时后台恢复零 SQLite 重读，且 LiveClock 同分钟内恢复不误通知监听者',
    (tester) async {
      final gateway = _WarmCountingGateway();
      await tester.runAsync(gateway.prime);

      var clockTicks = 0;
      ValueNotifier<DateTime>? clock;
      await tester.pumpWidget(
        MaterialApp(
          theme: campusTheme(),
          locale: const Locale('zh', 'CN'),
          supportedLocales: const [Locale('zh', 'CN')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: LiveClock(
            child: Builder(
              builder: (context) {
                clock = LiveClock.maybeOf(context);
                return Scaffold(body: TodayPage(gateway: gateway));
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      void onClock() => clockTicks++;
      clock!.addListener(onClock);
      addTearDown(() => clock!.removeListener(onClock));

      final readsBefore = gateway.readScheduleCalls;
      final termsBefore = gateway.listTermsCalls;

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();

      expect(
        gateway.listTermsCalls,
        termsBefore,
        reason: '热缓存签名一致时，回到前台不再同步重读 listTerms',
      );
      expect(
        gateway.readScheduleCalls,
        readsBefore,
        reason: '热缓存签名一致时，回到前台不再同步重读 readSchedule',
      );
      expect(
        clockTicks,
        0,
        reason: '同一分钟内短暂切后台再回来，LiveClock 不误触发全局分钟监听者重建',
      );
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'SuperXdApp 开屏后预热在前景交互期间主动让路，且后台内存压力恢复后执行空闲轻量复热',
    (tester) async {
      SuperXdApp.resetDebugWarmCounters();

      final fixtures = pageFixtures();
      final session = AppSession(
        FixtureAccounts(
          FixtureCampusGateway(readText: (name) async => fixtures[name]!),
          signedIn: true,
        ),
      );
      await session.restore();
      final splashGone = ValueNotifier(false);
      addTearDown(splashGone.dispose);

      final toolbox = ToolboxRuntime(catalog: (_) => const []);
      addTearDown(toolbox.close);

      await tester.pumpWidget(
        SuperXdApp(
          session: session,
          backgroundPhase: .18,
          services: AppServices(toolbox: toolbox),
          splashGone: splashGone,
        ),
      );
      await tester.pump();

      // 开屏退场瞬间恰逢前景互动（如用户马上拉侧栏）：预热队列必须暂停让路。
      final hold = campusInteractionActive.acquire();
      splashGone.value = true;
      await tester.pump(const Duration(milliseconds: 200));
      expect(
        SuperXdApp.debugPostSplashSteps,
        0,
        reason: '前景互动进行中，开屏后微切片预热必须暂停让路',
      );

      hold();
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 40));
      }
      expect(
        SuperXdApp.debugPostSplashSteps,
        greaterThanOrEqualTo(10),
        reason: '交互结束后开屏微切片预热顺畅跑完',
      );

      // 模拟后台触发系统内存回收后再回到前台：触发空闲轻量复热（不阻塞前景交互）。
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleMemoryPressure();
      await tester.pump();
      final holdOnResume = campusInteractionActive.acquire();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump(const Duration(milliseconds: 260));
      expect(
        SuperXdApp.debugResumeRewarmSlices,
        0,
        reason: '恢复瞬间若用户立刻交互，复热切片继续让路不抢帧',
      );

      holdOnResume();
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 40));
      }
      expect(
        SuperXdApp.debugResumeRewarmSlices,
        greaterThanOrEqualTo(4),
        reason: '内存回收后回前台空闲时完成 GPU 管线与常用字形复热',
      );
      expect(
        SuperXdApp.debugSurfacePrimeCount,
        1,
        reason: '后台切回前台触发一次 320ms 轻帧唤醒交换链与高刷显示并自动停帧',
      );
      await tester.pumpAndSettle();

      campusGlassReady.value = true;
      addTearDown(() => campusGlassReady.value = false);
      await tester.runAsync(() => warmCampusGlassPipelines(force: true));
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox());
      session.dispose();
    },
  );

  testWidgets(
    '课表页热缓存冷推入时将 SQLite 核对延后到 360ms 转场落定之后，且学年视图用独立重绘边界隔离淡入淡出',
    (tester) async {
      final gateway = _WarmCountingGateway();
      await tester.runAsync(gateway.prime);

      await tester.pumpWidget(
        MaterialApp(
          theme: campusTheme(),
          locale: const Locale('zh', 'CN'),
          supportedLocales: const [Locale('zh', 'CN')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => Navigator.of(context).push(
                  CampusPageRoute<void>(
                    name: 'SchedulePage',
                    builder: (_) => SchedulePage(gateway: gateway),
                  ),
                ),
                child: const Text('打开课表'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final callsBefore = gateway.readScheduleCalls;
      await tester.tap(find.text('打开课表'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));

      expect(find.byType(SchedulePage), findsOneWidget);
      expect(
        gateway.readScheduleCalls,
        callsBefore,
        reason: '课表页已由热缓存同步首帧直出，360ms 推入转场途中不再抢发 SQLite 核对',
      );

      await tester.pumpAndSettle();
      expect(
        gateway.readScheduleCalls,
        greaterThan(callsBefore),
        reason: '转场落定后补跑后台 SQLite 核对',
      );

      await tester.tap(find.text('学年'));
      await tester.pump();
      final yearsKey = find.byKey(const ValueKey('years'));
      expect(yearsKey, findsOneWidget);
      expect(
        find.ancestor(of: yearsKey, matching: find.byType(RepaintBoundary)),
        findsWidgets,
      );
      // 确认 years 直接由局部 RepaintBoundary 缓存（位于 AnimatedSwitcher 内部而非页面最外层）。
      final switcher = find.descendant(
        of: find.byType(SchedulePage),
        matching: find.byType(AnimatedSwitcher),
      );
      expect(
        find.descendant(
          of: switcher,
          matching: find.byType(RepaintBoundary),
        ),
        findsWidgets,
        reason: '课表天/学期与学年视图切换置于独立 RepaintBoundary，避免 FadeTransition 每帧重栅整个页面',
      );

      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
    },
  );
}

class _WarmCountingGateway extends FixtureCampusGateway
    implements WarmCampusGateway {
  _WarmCountingGateway()
      : super(
          readText: (name) async =>
              File('assets/fixtures/$name').readAsStringSync(),
        );

  late TermRef _term;
  ScheduleView? _schedule;
  BellsView? _bells;
  int listTermsCalls = 0;
  int readScheduleCalls = 0;

  Future<void> prime() async {
    await restoreSession();
    _term = (await super.listTerms()).data!.first;
    await setTermStart(_term, '2025-09-01');
    _schedule = (await super.readSchedule(ScheduleScope.term(_term))).data;
    _bells = (await super.readBells(_term)).data;
  }

  @override
  List<TermRef>? peekTerms() => [_term];

  @override
  ScheduleView? peekSchedule(ScheduleScope scope) =>
      scope.kind == 'term' && scope.term.key == _term.key ? _schedule : null;

  @override
  BellsView? peekBells(TermRef term) => term.key == _term.key ? _bells : null;

  @override
  ({GradesView view, String fetchedAt})? peekGrades(TermRef term) => null;

  @override
  List<GradeTermOverview>? peekGradeYear(String year) => null;

  @override
  (bool, SyncRecord?) peekLatestSyncRecord() => (false, null);

  @override
  Future<GatewayResult<SyncRecord?>> readLatestSyncRecord() async =>
      const GatewayResult(ok: true, source: 'local', fetchedAt: '', data: null);

  @override
  Future<GatewayResult<List<TermRef>>> listTerms() {
    listTermsCalls++;
    return super.listTerms();
  }

  @override
  Future<GatewayResult<ScheduleView>> readSchedule(ScheduleScope scope) {
    readScheduleCalls++;
    return super.readSchedule(scope);
  }
}
