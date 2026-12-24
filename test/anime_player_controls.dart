import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_player_controls.dart';
import 'package:superxd/toolbox/cinema/cinema_engine.dart';
import 'package:superxd/toolbox/cinema/cinema_player_controls.dart';

class _ControlEngine extends Fake implements CinemaEngine {
  final completed = StreamController<bool>.broadcast(sync: true);
  final playing = StreamController<bool>.broadcast(sync: true);
  final seeks = <Duration>[];
  final rates = <double>[];
  final volumes = <double>[];
  final actions = <String>[];
  var fit = CinemaFit.automatic;
  var active = false;

  @override
  final ValueNotifier<List<(Duration, Duration)>?> seekable = ValueNotifier(null);

  @override
  late final stream = CinemaEngineStreams(
    position: const Stream.empty(),
    duration: const Stream.empty(),
    playing: playing.stream,
    buffering: const Stream.empty(),
    completed: completed.stream,
    error: const Stream.empty(),
    width: const Stream.empty(),
    height: const Stream.empty(),
  );

  @override
  CinemaEngineState get state => CinemaEngineState(
    position: const Duration(minutes: 3),
    duration: const Duration(minutes: 24),
    rate: rates.lastOrNull ?? 1.25,
    volume: volumes.lastOrNull ?? 50,
    playing: active,
  );

  @override
  Future<void> setVolume(double volume) async => volumes.add(volume);

  @override
  Future<void> dispose() async {
    await playing.close();
    await completed.close();
    seekable.dispose();
  }
}

Future<_ControlEngine> _mount(
  WidgetTester tester, {
  bool playing = false,
  bool Function()? autoNextAllowed,
  bool fullscreen = true,
  Size size = const Size(800, 450),
  double textScale = 1,
  String? error,
}) async {
  final engine = _ControlEngine()..active = playing;
  addTearDown(engine.dispose);
  void action(String name) => engine.actions.add(name);

  await tester.pumpWidget(
    MaterialApp(
      theme: campusTheme(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      home: Scaffold(
        body: SizedBox.fromSize(
          size: size,
          child: AnimePlayerControls(
            player: engine,
            title: '合成番剧',
            subtitle: '第 1 集',
            fullscreen: fullscreen,
            busy: false,
            error: error,
            fit: engine.fit,
            onFit: (fit) => engine.fit = fit,
            onRate: engine.rates.add,
            onSeek: engine.seeks.add,
            onPlayPause: () => action('切换播放'),
            onBack: () => action('返回'),
            onFullscreen: () => action('全屏'),
            onReload: () => action('重新载入'),
            onNext: () => action('下一集'),
            autoNextAllowed: autoNextAllowed,
            onEpisodes: () => action('选集'),
            onSource: () => action('换源'),
            onDanmaku: () => action('弹幕'),
            onSubtitle: () => action('字幕'),
            onOpEd: () => action('片头片尾'),
            onSyncplay: () => action('一起看'),
            onSettings: () => action('播放设置'),
            opEdBar: const SizedBox.shrink(),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  return engine;
}

void registerControlsTests() {
  group('动漫播放控件', () {
    // 避开中间的播放键、上下栏和两侧锁键。
    const point = Offset(220, 210);

    testWidgets('暂停中拖动进度条，松手只跳一次且不恢复播放', (tester) async {
      final engine = await _mount(tester);
      final slider = tester.getRect(find.byType(Slider));
      final drag = await tester.startGesture(slider.center);
      await drag.moveBy(Offset(slider.width / 5, 0));
      await tester.pump();
      expect(engine.seeks, isEmpty);
      await drag.up();
      await tester.pump();
      expect(engine.seeks.single, greaterThan(engine.state.position));
      expect(engine.actions, isEmpty);
    });

    testWidgets('画面横拖被系统打断时取消，正常松手后只跳一次并保留暂停', (tester) async {
      final engine = await _mount(tester);
      Future<TestGesture> drag() async {
        final gesture = await tester.startGesture(point);
        await gesture.moveBy(const Offset(30, 0));
        await gesture.moveBy(const Offset(100, 0));
        await tester.pump();
        expect(engine.seeks, isEmpty);
        return gesture;
      }

      final interrupted = await drag();
      await interrupted.cancel();
      await tester.pump();
      expect(engine.seeks, isEmpty);
      final completed = await drag();
      await completed.up();
      // 双击识别器为每次按下保留短暂的间隔计时。
      await tester.pump(const Duration(milliseconds: 100));
      expect(engine.seeks.single, greaterThan(engine.state.position));
      expect(engine.actions, isEmpty);
    });

    testWidgets('锁定时屏蔽双击和横拖，解锁后双击可切换播放', (tester) async {
      final engine = await _mount(tester);
      Future<void> doubleTap() async {
        await tester.tapAt(point);
        await tester.pump(const Duration(milliseconds: 80));
        await tester.tapAt(point);
        await tester.pump(const Duration(milliseconds: 350));
      }

      await tester.tap(find.byTooltip('锁定'));
      await tester.pumpAndSettle();
      await doubleTap();
      await tester.dragFrom(point, const Offset(100, 0));
      expect(engine.seeks, isEmpty);
      expect(engine.actions, isEmpty);
      await tester.tap(find.byTooltip('解锁'));
      await tester.pumpAndSettle();
      await doubleTap();
      expect(engine.actions, ['切换播放']);
    });

    testWidgets('播放时长按加速，松手恢复选定的倍速', (tester) async {
      final engine = await _mount(tester, playing: true);
      final finger = await tester.startGesture(point);
      await tester.pump(const Duration(milliseconds: 600));
      expect(engine.rates, [cinemaLongPressSpeed]);
      await finger.up();
      await tester.pump();
      expect(engine.rates, [cinemaLongPressSpeed, 1.25]);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('播放时控件自动收起，点画面唤回后可打开弹幕面板', (tester) async {
      final engine = await _mount(tester, playing: true);
      final button = find.byTooltip('弹幕').hitTestable();
      expect(button, findsOneWidget);
      await tester.pump(cinemaControlsHide);
      await tester.pumpAndSettle();
      expect(button, findsNothing);
      await tester.tapAt(point);
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      await tester.tap(button);
      expect(engine.actions, ['弹幕']);
    });

    testWidgets('右侧向上滑动调高音量，限制在内核音量范围', (tester) async {
      final engine = await _mount(tester);
      final finger = await tester.startGesture(const Offset(600, 240));
      await finger.moveBy(const Offset(0, -30));
      await finger.moveBy(const Offset(0, -90));
      await finger.up();
      await tester.pump(const Duration(seconds: 1));
      expect(engine.volumes.last, inExclusiveRange(50, 100));
      expect(engine.seeks, isEmpty);
    });

    testWidgets('左侧纵滑只改本应用亮度，离开时恢复', (tester) async {
      const channel = MethodChannel('github.com/aaassseee/screen_brightness');
      final messenger = tester.binding.defaultBinaryMessenger;
      final calls = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        return call.method == 'getApplicationScreenBrightness' ? 0.6 : null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final engine = await _mount(tester);
      final finger = await tester.startGesture(point);
      await finger.moveBy(const Offset(0, 30));
      await finger.moveBy(const Offset(0, 70));
      await finger.up();
      await tester.pump(const Duration(milliseconds: 100));
      expect(calls, contains('setApplicationScreenBrightness'));
      expect(calls, isNot(contains('setSystemScreenBrightness')));
      expect(engine.volumes, isEmpty);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      expect(calls.last, 'resetApplicationScreenBrightness');
    });

    testWidgets('倍速和画幅菜单使用普通影院的选项', (tester) async {
      final engine = await _mount(tester);
      Future<void> choose(String menu, String label) async {
        await tester.tap(find.byTooltip(menu));
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text(label));
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
      }

      await choose('倍速', cinemaSpeedLabel(1.5));
      expect(engine.rates, [1.5]);
      await choose('画面比例', CinemaFit.crop.label);
      expect(engine.fit, CinemaFit.crop);
    });

    testWidgets('小屏竖版可以切换全屏，重试按钮只触发重载', (tester) async {
      final engine = await _mount(tester, size: const Size(320, 180), fullscreen: false, error: '播放出错');
      expect(tester.takeException(), isNull);
      await tester.tap(find.byTooltip('重新载入'));
      await tester.tap(find.byTooltip('全屏'));
      expect(engine.actions, ['重新载入', '全屏']);
    });

    testWidgets('小屏大字仍可点击播放、选集、换源及所有动漫面板入口', (tester) async {
      final engine = await _mount(tester, size: const Size(320, 260), fullscreen: false, textScale: 2);
      const tips = ['选集', '换源', '弹幕', '字幕', '一起看', '片头片尾', '播放设置', '下一集', '播放'];
      for (final tip in tips) {
        final button = find.byTooltip(tip);
        await tester.ensureVisible(button);
        await tester.pumpAndSettle();
        expect(button.hitTestable(), findsOneWidget);
        await tester.tap(button);
      }
      expect(engine.actions, [...tips.take(tips.length - 1), '切换播放']);
      expect(tester.takeException(), isNull);
    });

    testWidgets('连播倒数中关闭自动联网立即取消，仍可手选下一集', (tester) async {
      var allowed = true;
      final engine = await _mount(tester, autoNextAllowed: () => allowed);
      engine.completed.add(true);
      await tester.pump();
      expect(find.text('8 秒后播放下一集'), findsOneWidget);
      allowed = false;
      await tester.pump(const Duration(seconds: 9));
      expect(engine.actions, isEmpty);
      expect(find.textContaining('秒后播放下一集'), findsNothing);
      await tester.tap(find.byTooltip('下一集'));
      expect(engine.actions, ['下一集']);
    });

    testWidgets('切换来源立即取消旧倒数，面板快速返回也不会自动开下一集', (tester) async {
      final engine = await _mount(tester);
      engine.completed.add(true);
      await tester.pump();
      expect(find.text('8 秒后播放下一集'), findsOneWidget);
      await tester.tap(find.byTooltip('换源'));
      await tester.pump();
      expect(find.textContaining('秒后播放下一集'), findsNothing);
      await tester.pump(const Duration(seconds: 9));
      expect(engine.actions, ['换源']);
    });

    testWidgets('切到后台取消连播，返回后不恢复旧倒数', (tester) async {
      final engine = await _mount(tester);
      engine.completed.add(true);
      await tester.pump();
      expect(find.text('8 秒后播放下一集'), findsOneWidget);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump(const Duration(seconds: 9));
      expect(engine.actions, isEmpty);
      expect(find.textContaining('秒后播放下一集'), findsNothing);
    });

    testWidgets('连播倒数可取消，跳转或播放状态变化后旧倒数失效', (tester) async {
      final engine = await _mount(tester);
      final countdown = find.textContaining('秒后播放下一集');
      Future<void> finish() async {
        engine.active = false;
        engine.playing.add(false);
        engine.completed.add(true);
        await tester.pump();
        expect(find.text('8 秒后播放下一集'), findsOneWidget);
      }

      await finish();
      engine.completed.add(false);
      await tester.pump();
      expect(countdown, findsNothing);
      await finish();
      engine.active = true;
      engine.playing.add(true);
      await tester.pump();
      expect(countdown, findsNothing);
      await finish();
      await tester.tap(find.byType(Slider));
      await tester.pump();
      expect(countdown, findsNothing);
      await finish();
      await tester.tap(find.text('取消'));
      await tester.pump(const Duration(seconds: 9));
      expect(engine.actions, isEmpty);
      await finish();
      await tester.pump(const Duration(seconds: 7));
      expect(engine.actions, isEmpty);
      await tester.pump(const Duration(seconds: 1));
      expect(engine.actions, ['下一集']);
    });
  });
}
