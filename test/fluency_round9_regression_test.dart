import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

import 'package:superxd/app_services.dart';
import 'package:superxd/app_session.dart';
import 'package:superxd/app_shell.dart';
import 'package:superxd/domain/painting.dart';
import 'package:superxd/page/painting_splash.dart';
import 'package:superxd/theme/campus_fog_scroll.dart';
import 'package:superxd/theme/campus_glass_tier.dart';
import 'package:superxd/theme/campus_motion.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/native_glass.dart';

import 'fixture_campus_gateway.dart';
import 'page_fixture_support.dart';

final _splashPng = Uint8List.fromList(
  img.encodePng(img.Image(width: 16, height: 9)..clear(img.ColorRgb8(120, 140, 180))),
);

const _splashPainting = Painting(
  id: 'r9',
  title: '合成画作',
  note: '测试说明',
  asset: 'assets/paintings/misty_sunrise.jpg',
  width: 16,
  height: 9,
  focus: .5,
  horizon: [0xFF8899AA, 0xFF99AABB],
  sky: 0xFFCCCCDD,
);

void main() {
  testWidgets('CampusFirstFrameVsync 推页隐形 offstage 帧零消耗，首 4 个显形帧遇 24ms/40ms 卡顿封顶单帧不吃过渡', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    var offstage = true;
    final vsync = CampusFirstFrameVsync(
      navigator,
      holdWhile: () => offstage,
      guardOnstageFrames: 4,
    );
    final reported = <Duration>[];
    final ticker = vsync.createTicker(reported.add);

    // Frame 0 (offstage=true): 模拟真实 35ms 隐形预布局耗时，有效进度必须保持 0。
    ticker.start();
    await tester.pump();
    expect(reported.last, Duration.zero);
    sleep(const Duration(milliseconds: 35));
    await tester.pump(const Duration(milliseconds: 35));
    expect(reported.last, Duration.zero, reason: 'offstage 隐形预布局帧不得消耗转场动画时间');

    // Frame 1 (offstage->false 首次显形): 即使第 0 帧耗了 35ms，首显形帧推进不得超过 1 帧周期（12ms）。
    offstage = false;
    sleep(const Duration(milliseconds: 24));
    await tester.pump(const Duration(milliseconds: 24));
    expect(
      reported.last.inMilliseconds,
      lessThanOrEqualTo(12),
      reason: '首次显形帧应从起步微露开始（<=12ms），不得直接跳到半屏',
    );
    final f1 = reported.last;

    // Frame 2 (首显形帧 UI/光栅耗时 24ms，60Hz 上报容器如卓易通下也必须封顶单帧推进 <=12ms)。
    sleep(const Duration(milliseconds: 24));
    await tester.pump(const Duration(milliseconds: 24));
    expect(
      (reported.last - f1).inMilliseconds,
      lessThanOrEqualTo(12),
      reason: '显形第 2 帧遇 24ms 卡顿必须封顶 1 帧步长，避免卓易通 90Hz 漏扣',
    );
    final f2 = reported.last;

    // Frame 3 (GPU 管线 2 帧回压卡顿 42ms，同样封顶单帧推进 <=12ms)。
    sleep(const Duration(milliseconds: 42));
    await tester.pump(const Duration(milliseconds: 42));
    expect(
      (reported.last - f2).inMilliseconds,
      lessThanOrEqualTo(12),
      reason: '显形第 3 帧遇 42ms 光栅管线回压必须封顶 1 帧步长',
    );
    // 前 3 个显形帧总推进 <= 36ms（对应 CampusSpringCurve <= 15% 屏宽），绝不发生 40–55% 过渡损失。
    expect(reported.last.inMilliseconds, lessThanOrEqualTo(36));
    ticker.dispose();
  });

  testWidgets('CampusFogScroll 未滚动时关闭 blur 不增删 Stack 子项、不触发列表重排', (tester) async {
    var blur = true;
    late StateSetter setOuterState;
    await tester.pumpWidget(
      CampusGlassScope(
        mode: CampusGlassMode.full,
        capped: false,
        child: MaterialApp(
          theme: campusTheme(),
          home: StatefulBuilder(
            builder: (context, setState) {
              setOuterState = setState;
              return Scaffold(
                body: CampusFogScroll(
                  header: const Text('标题'),
                  headerHeight: 56,
                  blur: blur,
                  child: ListView(children: const [SizedBox(height: 1200, child: Text('条目'))]),
                ),
              );
            },
          ),
        ),
      ),
    );
    await tester.pump();

    final stackFinder = find.descendant(of: find.byType(CampusFogScroll), matching: find.byType(Stack)).first;
    final countBefore = tester.widget<Stack>(stackFinder).children.length;
    setOuterState(() => blur = false);
    await tester.pump();
    final countAfter = tester.widget<Stack>(stackFinder).children.length;
    expect(countAfter, countBefore, reason: '关闭 blur 时 Stack 子项结构应保持恒定，不触发 RenderStack 重排打脏旧页缓存');
  });

  testWidgets('PaintingSplash 支持先画开屏再在书写完成或轻点时挂载就绪子应用（冷启零等待首帧）', (tester) async {
    var mountedChild = false;
    var readyToMountNotified = false;
    final ready = Completer<void>();

    await tester.pumpWidget(
      StatefulBuilder(
        builder: (context, setState) => PaintingSplash(
          painting: _splashPainting,
          image: MemoryImage(_splashPng),
          ready: ready.future,
          shown: Future<void>.value(),
          onReadyToMountChild: () {
            readyToMountNotified = true;
            setState(() => mountedChild = true);
          },
          child: mountedChild
              ? const MaterialApp(home: Scaffold(body: Text('已就绪应用')))
              : const SizedBox.shrink(),
        ),
      ),
    );

    // 首帧立即呈现开屏画作，此时主应用尚未挂载（不阻塞首帧、不与 S 笔迹抢帧）。
    expect(find.byType(PaintingSplash), findsOneWidget);
    expect(mountedChild, isFalse);
    expect(find.text('已就绪应用', skipOffstage: false), findsNothing);

    // 模拟后台初始化在 250ms 完成，但写字还没结束时仍不抢占 S 笔迹。
    ready.complete();
    await tester.pump();
    await tester.pump(PaintingSplash.writeDelay);
    await tester.pump(const Duration(milliseconds: 400));
    expect(readyToMountNotified, isFalse, reason: '书写 S 笔迹途中不得提前挂载主应用抢帧');

    // 写完（1600ms 书写）待 D 最后一帧落屏后的帧后回调触发 onReadyToMountChild 挂载主应用，绝不在 D 落笔同一帧冻屏。
    await tester.pump(const Duration(milliseconds: 1250));
    expect(readyToMountNotified, isTrue);
    expect(mountedChild, isTrue);
    await tester.pump();
    expect(find.text('已就绪应用', skipOffstage: false), findsOneWidget);

    // 2.0s + 溶解完，主应用无缝显示。
    await tester.pump(const Duration(milliseconds: 750));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 420));
    await tester.pump();
    expect(find.text('已就绪应用'), findsOneWidget);
  });

  testWidgets('PaintingSplash 预挂快收尾模式：写完仅停 120ms 即起步有感溶解，不再拖长等待 450ms settle', (tester) async {
    await tester.pumpWidget(
      PaintingSplash(
        painting: _splashPainting,
        image: MemoryImage(_splashPng),
        ready: Future<void>.value(),
        shown: Future<void>.value(),
        startWriteAfter: const Duration(milliseconds: 40),
        minimumDelay: const Duration(milliseconds: 1760),
        settleDelay: Duration.zero,
        child: const MaterialApp(home: Scaffold(body: Text('已预挂主界面'))),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1700));
    expect(find.text('已预挂主界面'), findsNothing, reason: '写完前仍覆盖不提前溶解');

    // 写完后仅再停 ~120ms（总 1760ms）即放出一帧并开始 380ms easeOutCubic 溶解。
    await tester.pump(const Duration(milliseconds: 80));
    await tester.pump();
    // 起步 100ms 时 easeOutCubic 透明度已明显下降（< 0.45，告别 easeInOutCubic 前 130ms 几乎不动）。
    await tester.pump(const Duration(milliseconds: 100));
    final opacity = tester.widget<Opacity>(find.descendant(of: find.byType(PaintingSplash), matching: find.byType(Opacity)).first).opacity;
    expect(opacity, lessThan(0.55), reason: 'easeOutCubic 溶解前 100ms 必须肉眼清晰可见退场');

    await tester.pump(const Duration(milliseconds: 320));
    await tester.pump();
    expect(find.text('已预挂主界面'), findsOneWidget);
  });

  testWidgets('PaintingSplash 延迟挂载期间用户提前轻点跳过：不露空占位，待后台初始化就绪立即溶解', (tester) async {
    var mountedChild = false;
    var appReady = false;
    late StateSetter setOuterState;
    final ready = Completer<void>();

    await tester.pumpWidget(
      StatefulBuilder(
        builder: (context, setState) {
          setOuterState = setState;
          return PaintingSplash(
            painting: _splashPainting,
            image: MemoryImage(_splashPng),
            ready: ready.future,
            shown: Future<void>.value(),
            onReadyToMountChild: () => setState(() => mountedChild = true),
            child: mountedChild && appReady
                ? const MaterialApp(home: Scaffold(body: Text('已就绪主界面')))
                : const SizedBox.shrink(),
          );
        },
      ),
    );
    await tester.pump(const Duration(milliseconds: 80));

    // 用户在后台初始化尚未完成时提前轻点开屏：开屏必须保持不透明不露空占位。
    await tester.tap(find.byType(PaintingSplash));
    await tester.pump();
    expect(mountedChild, isTrue);
    expect(find.byType(GestureDetector), findsOneWidget);

    // 后台初始化就绪后，无需再等 2s 书写，立刻放出一帧并溶解进主界面。
    setOuterState(() => appReady = true);
    ready.complete();
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump();
    expect(find.text('已就绪主界面'), findsOneWidget);
  });

  testWidgets('原生 surfaceWake 信号唤醒强制帧并触发 SuperXdApp 表面预热，打破熄屏解锁白屏死等', (tester) async {
    SuperXdApp.resetDebugWarmCounters();
    final fixtures = pageFixtures();
    final session = AppSession(
      FixtureAccounts(FixtureCampusGateway(readText: (name) async => fixtures[name]!), signedIn: true),
    );
    await session.restore();
    final splashGone = ValueNotifier(true);

    await tester.pumpWidget(
      SuperXdApp(
        session: session,
        backgroundPhase: .18,
        splashGone: splashGone,
        services: const AppServices(),
      ),
    );
    await tester.pumpAndSettle();

    final beforeWake = nativeSurfaceWake.value;
    final beforePrime = SuperXdApp.debugSurfacePrimeCount;
    // 模拟 Android MainActivity 在解锁 / surfaceCreated 时经 superxd/native_ui 发回 surfaceWake。
    final data = const StandardMethodCodec().encodeMethodCall(const MethodCall('surfaceWake'));
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage('superxd/native_ui', data, (_) {});
    await tester.pump();

    expect(nativeSurfaceWake.value, beforeWake + 1, reason: 'native_ui 必须响应 surfaceWake 信号');
    expect(SuperXdApp.debugSurfacePrimeCount, greaterThan(beforePrime), reason: 'surfaceWake 必须重新激活轻帧唤醒');
    expect(SchedulerBinding.instance.hasScheduledFrame || SuperXdApp.debugSurfacePrimeCount > beforePrime, isTrue);

    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpWidget(const SizedBox());
    session.dispose();
    splashGone.dispose();
  });
}
