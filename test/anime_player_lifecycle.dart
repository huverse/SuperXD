import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_ohos_media_port.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_ohos_media_engine.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_player_page.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_syncplay_sheet.dart';

import 'anime_player_flow.dart';

void main() => registerLifecycleTests();

class _ResolutionPort implements AnimeOhosMediaPort {
  _ResolutionPort(this.supportedAtCreate);

  final bool supportedAtCreate;
  final updates = StreamController<Map<Object?, Object?>>.broadcast();
  final requests = <bool>[];
  final commands = <String>[];
  double volume = 1;
  int position = 0;
  Completer<void>? preparing;

  @override
  Stream<Map<Object?, Object?>> get events => updates.stream;

  @override
  Future<Map<Object?, Object?>> create(String url) async {
    commands.add('create');
    await preparing?.future;
    return {
      'textureId': 37,
      'width': 1280,
      'height': 720,
      'duration': 90000,
      'superResolutionSupported': supportedAtCreate,
    };
  }

  @override
  Future<double> setRate(double rate) async => rate;

  @override
  Future<void> command(String method, [Map<String, Object> arguments = const {}]) async {
    commands.add(method);
    if (method == 'setVolume') volume = (arguments['volume'] as num).toDouble();
    if (method == 'setSuperResolution') requests.add(arguments['enabled'] as bool);
    if (method == 'seek') {
      position = arguments['position'] as int;
      updates.add({'position': position});
    }
    // 纹理尺寸来自 create。首帧另由时钟越过本次续播起点证明。
    if (method == 'play') {
      position += 350;
      updates.add({'playing': true, 'position': position});
    }
  }

  @override
  Future<void> dispose() => updates.close();
}

class _Room {
  final events = StreamController<AnimeRoomEvent>.broadcast();
  final published = <bool>[];
  final clock = <({double rate, bool buffering})>[];
  late AnimeRoomIdentity current;
  bool closed = false;

  Future<AnimeSyncplayRoom> open({
    required Uri endpoint,
    required String username,
    required String room,
    required AnimeRoomIdentity identity,
    String? password,
  }) async {
    current = identity;
    return AnimeSyncplayRoom(
      events: events.stream,
      chats: const Stream.empty(),
      rttMs: () => 42,
      connect: () async => events.add(AnimeRoomEvent(AnimeRoomSignal.connected, username: username)),
      close: () async => closed = true,
      sendChat: (_) async {},
      setIdentity: (identity) async => current = identity,
      updatePlayback: ({
        required positionMs,
        required paused,
        required rate,
        required buffering,
        required doSeek,
        required fromRemote,
      }) async {
        clock.add((rate: rate, buffering: buffering));
        if (!fromRemote) published.add(paused);
      },
      takeInvitation: (_, _) => const {},
    );
  }

  void playAt(int ms) =>
      events.add(AnimeRoomEvent(AnimeRoomSignal.playback, identity: current, paused: false, positionMs: ms, doSeek: true));

  Future<void> enter(WidgetTester tester, FlowFixture flow, {bool create = true}) async {
    addTearDown(events.close);
    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        home: AnimePlayerPage(
          args: flow.args(),
          workspace: flow.workspace,
          createEngine: flow.createEngine,
          setAwake: flow.setAwake,
          openSyncplay: open,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('一起看'));
    await tester.pumpAndSettle();
    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), 'tls://room.example.org');
    await tester.enterText(fields.at(1), '观众甲');
    if (!create) await tester.enterText(fields.at(3), '合成观影室');
    final action = find.text(create ? '创建房间' : '加入房间');
    await tester.ensureVisible(action);
    await tester.pumpAndSettle();
    await tester.tap(action);
    await tester.pumpAndSettle();
    expect(events.hasListener, isTrue);
    Navigator.pop(tester.element(find.text('退出房间')));
    await tester.pumpAndSettle();
  }
}

Future<void> _background(WidgetTester tester) async {
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
  await tester.pump();
}

Future<void> _foreground(WidgetTester tester) async {
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  // 先排空后台积压的房间命令，再投递前台的新指令。
  await tester.pump(Duration.zero);
}

Future<void> _closeDrawer(WidgetTester tester) async {
  await tester.tap(find.byTooltip('关闭抽屉'));
  await tester.pumpAndSettle();
}

Future<void> _setTimer(WidgetTester tester, String label) async {
  await tester.tap(find.byTooltip('播放设置'));
  await tester.pumpAndSettle();
  final timer = find.text(label);
  await tester.ensureVisible(timer);
  await tester.pumpAndSettle();
  await tester.tap(timer);
  await tester.pumpAndSettle();
  await _closeDrawer(tester);
}

void registerLifecycleTests() {
  group('动漫播放器生命周期', () {
    testWidgets('鸿蒙内核在后台准备完成，返回前台仍等待用户播放', (tester) async {
      final flow = FlowFixture();
      final port = _ResolutionPort(false);
      final pending = port.preparing = Completer<void>();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpWidget(
        MaterialApp(
          theme: campusTheme(),
          home: AnimePlayerPage(
            args: flow.args(),
            workspace: flow.workspace,
            createEngine: (_) => AnimeOhosMediaEngine(port),
            setAwake: flow.setAwake,
          ),
        ),
      );
      await tester.pump();
      expect(port.commands, contains('create'));
      await _background(tester);
      try {
        pending.complete();
        await tester.pump();
        expect(port.commands, isNot(contains('play')));
        expect(flow.awake.last, isFalse);
      } finally {
        await _foreground(tester);
      }
      await tester.pumpAndSettle();
      expect(port.commands, isNot(contains('play')));
      expect(flow.awake.last, isFalse);
      await tester.tap(find.byTooltip('播放'));
      await tester.pump();
      expect(port.commands.where((action) => action == 'play'), hasLength(1));
      expect(port.volume, 1);
      await flow.close(tester);
    });

    testWidgets('鸿蒙超分记住手动选择，迟报支持时只申请一次，画面状态以系统回执为准', (tester) async {
      final original = debugCampusOsOverride;
      debugCampusOsOverride = CampusOs.ohos;
      addTearDown(() => debugCampusOsOverride = original);
      final flow = FlowFixture();
      Future<_ResolutionPort> open({bool supported = true}) async {
        final port = _ResolutionPort(supported);
        await tester.pumpWidget(
          MaterialApp(
            theme: campusTheme(),
            home: AnimePlayerPage(
              args: flow.args(),
              workspace: flow.workspace,
              createEngine: (_) => AnimeOhosMediaEngine(port),
              setAwake: flow.setAwake,
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('播放设置'));
        await tester.pumpAndSettle();
        return port;
      }

      final enable = find.widgetWithText(CampusGlassChip, '开启');
      final first = await open();
      expect(first.requests, isEmpty);
      await tester.ensureVisible(enable);
      await tester.pumpAndSettle();
      await tester.tap(enable);
      await tester.pumpAndSettle();
      expect(first.requests, [true]);
      expect(tester.widget<CampusGlassChip>(enable).selected, isFalse);
      first.updates.add({'superResolutionEnabled': true});
      await tester.pumpAndSettle();
      expect(tester.widget<CampusGlassChip>(enable).selected, isTrue);
      expect(flow.workspace.settings.readDefault(AnimeDefault.systemSuperResolution), isTrue);
      await flow.close(tester);

      final ready = await open();
      expect(ready.requests, [true]);
      // 系统临时降级不能触发循环申请，也不能覆盖用户的默认选择。
      ready.updates.add({'superResolutionEnabled': true});
      ready.updates.add({'superResolutionEnabled': false});
      await tester.pumpAndSettle();
      expect(ready.requests, [true]);
      expect(flow.workspace.settings.readDefault(AnimeDefault.systemSuperResolution), isTrue);
      await flow.close(tester);

      final next = await open(supported: false);
      expect(next.requests, isEmpty);
      expect(find.text('系统硬件超分'), findsNothing);
      next.updates.add({'superResolutionSupported': true});
      await tester.pumpAndSettle();
      expect(next.requests, [true]);
      next.updates.add({'superResolutionEnabled': true});
      await tester.pumpAndSettle();
      final disable = find.widgetWithText(CampusGlassChip, '关闭');
      await tester.ensureVisible(disable);
      await tester.pumpAndSettle();
      await tester.tap(disable);
      await tester.pumpAndSettle();
      next.updates.add({'superResolutionEnabled': false});
      await tester.pumpAndSettle();
      expect(next.requests, [true, false]);
      expect(flow.workspace.settings.readDefault(AnimeDefault.systemSuperResolution), isFalse);
      await flow.close(tester);

      final last = await open();
      expect(last.requests, isEmpty);
      await flow.close(tester);
    });

    testWidgets('编辑弹幕时切到后台，回前台后收起面板仍保持暂停', (tester) async {
      final flow = FlowFixture();
      await flow.mount(tester, size: const Size(390, 844));
      await openPortraitDanmakuSettings(tester);
      expect(flow.engine.state.playing, isFalse);
      await _background(tester);
      await _foreground(tester);
      Navigator.pop(tester.element(find.text('显示弹幕')));
      await tester.pumpAndSettle();
      expect(flow.engine.state.playing, isFalse);
      await flow.close(tester);
    });

    testWidgets('切后台暂停、单条保存和释放常亮，返回前台不自行播放', (tester) async {
      final flow = FlowFixture();
      await flow.mount(tester);
      flow.engine.move(const Duration(milliseconds: 45567));
      await tester.pump();
      await _background(tester);
      try {
        expect(flow.engine.state.playing, isFalse);
        expect(flow.workspace.history.single.positionMs, 45567);
        expect(flow.awake.last, isFalse);
      } finally {
        await _foreground(tester);
      }
      expect(flow.engine.state.playing, isFalse);
      expect(flow.engine.toggles, 1);
      await flow.close(tester);
    });

    testWidgets('用户暂停后切回前台，插件迟报自动续播只补停一次', (tester) async {
      final flow = FlowFixture();
      await flow.mount(tester);
      await tester.tap(find.byTooltip('暂停'));
      await tester.pumpAndSettle();
      await _background(tester);
      await _foreground(tester);
      flow.engine.reportPlaying(true);
      await tester.pumpAndSettle();
      expect(flow.engine.state.playing, isFalse);
      expect(flow.engine.toggles, 2);
      expect(flow.awake.last, isFalse);
      await tester.tap(find.byTooltip('播放'));
      await tester.pump();
      expect(flow.engine.state.playing, isTrue);
      await flow.close(tester);
    });

    for (final drawer in [true, false]) {
      testWidgets('先打开${drawer ? '选集抽屉' : '倍速弹层'}再完播，不启动被遮住的连播倒数', (tester) async {
        final flow = FlowFixture();
        await flow.mount(
          tester,
          args: flow.args(canAutoNext: true),
          size: drawer ? const Size(800, 360) : const Size(360, 800),
        );
        await tester.tap(find.byTooltip(drawer ? '选集' : '倍速'));
        await tester.pumpAndSettle();
        flow.engine.completed.add(true);
        await tester.pump();
        await tester.pump(const Duration(seconds: 9));
        expect(flow.resolved, ['a/ep1']);
        if (drawer) {
          await _closeDrawer(tester);
        } else {
          Navigator.pop(tester.element(find.text('1.5×')));
          await tester.pumpAndSettle();
        }
        await tester.pump(const Duration(seconds: 9));
        expect(flow.resolved, ['a/ep1']);
        await flow.close(tester);
      });
    }

    testWidgets('继续播放的回执在退后台后到达，串行补一次暂停', (tester) async {
      final flow = FlowFixture();
      await flow.mount(tester);
      await tester.tap(find.byTooltip('暂停'));
      await tester.pumpAndSettle();
      final pending = flow.engine.waitForToggle = Completer<void>();
      await tester.tap(find.byTooltip('播放'));
      await tester.pump();
      expect(flow.engine.toggles, 2);
      expect(flow.engine.state.playing, isFalse);
      await _background(tester);
      try {
        expect(flow.engine.toggles, 2);
        pending.complete();
        await tester.pump();
        expect(flow.engine.toggles, 3);
        expect(flow.engine.state.playing, isFalse);
      } finally {
        await _foreground(tester);
      }
      expect(flow.engine.state.playing, isFalse);
      expect(flow.awake.last, isFalse);
      await flow.close(tester);
    });

    for (final rejected in [false, true]) {
      testWidgets('播放超时后后台收到迟到的播放事件，${rejected ? '暂停失败不循环重试' : '重复事件只补一次暂停'}', (tester) async {
        final flow = FlowFixture();
        await flow.mount(tester);
        await tester.tap(find.byTooltip('暂停'));
        await tester.pumpAndSettle();
        final pending = flow.engine.waitForToggle = Completer<void>();
        await tester.tap(find.byTooltip('播放'));
        await tester.pump();
        await _background(tester);
        try {
          pending.completeError(TimeoutException('等待播放超时'));
          await tester.pump();
          expect(flow.engine.toggles, 2);
          expect(flow.engine.state.playing, isFalse);
          final pause = flow.engine.waitForToggle = Completer<void>();
          flow.engine.reportPlaying(true);
          await tester.pump();
          expect(flow.engine.toggles, 3);
          flow.engine.reportPlaying(true);
          await tester.pump();
          if (rejected) {
            pause.completeError(TimeoutException('等待暂停超时'));
          } else {
            pause.complete();
          }
          await tester.pump();
          flow.engine.buffering.add(true);
          await tester.pump();
          expect(flow.engine.toggles, 3);
          expect(flow.engine.state.playing, rejected);
        } finally {
          await _foreground(tester);
          await flow.close(tester);
        }
      });
    }

    testWidgets('播放排在跳转之后，跨前后台的旧命令不再启动内核', (tester) async {
      final flow = FlowFixture();
      await flow.mount(tester);
      await tester.tap(find.byTooltip('暂停'));
      await tester.pumpAndSettle();
      final pending = flow.engine.waitForSeek = Completer<void>();
      await tester.tap(find.byKey(const ValueKey('player-progress')));
      await tester.pump();
      expect(flow.engine.seeks, hasLength(1));
      await tester.tap(find.byTooltip('播放'));
      await tester.pump();
      await _background(tester);
      await _foreground(tester);
      pending.complete();
      await tester.pumpAndSettle();
      expect(flow.engine.toggles, 1);
      expect(flow.engine.state.playing, isFalse);
      await tester.tap(find.byTooltip('播放'));
      await tester.pump();
      expect(flow.engine.state.playing, isTrue);
      await flow.close(tester);
    });

    for (final reject in [false, true]) {
      testWidgets('切集等待期间切后台再返回，${reject ? '失败回退原集' : '新集准备完毕'}仍保持暂停', (tester) async {
        final flow = FlowFixture();
        await flow.mount(tester);
        final old = flow.engine;
        final pending = flow.waitForSource = Completer<void>();
        await tester.tap(find.byTooltip('下一集'));
        await tester.pump();
        expect(flow.resolved, ['a/ep1', 'a/ep2']);
        await _background(tester);
        await _foreground(tester);
        flow.reject = reject;
        pending.complete();
        await tester.pumpAndSettle();
        final active = reject ? old : flow.engine;
        expect(active.disposed, isFalse);
        expect(active.currentUri, endsWith(reject ? 'a/ep1' : 'a/ep2'));
        expect(active.state.playing, isFalse);
        expect(flow.awake.last, isFalse);
        await flow.close(tester);
      });
    }

    testWidgets('一起看房主快进 80 秒并广播跳转', (tester) async {
      final flow = FlowFixture();
      final room = _Room();
      await room.enter(tester, flow);
      await tester.tap(find.byTooltip('快进 80 秒'));
      await tester.pumpAndSettle();
      expect(flow.engine.seeks, [const Duration(seconds: 80)]);
      expect(room.published, [false]);
      await flow.close(tester);
    });

    testWidgets('一起看跟随者快进提示房主权限，本机不跳转，仍能跟随远端进度', (tester) async {
      final flow = FlowFixture();
      final room = _Room();
      await room.enter(tester, flow, create: false);
      await tester.tap(find.byTooltip('快进 80 秒'));
      await tester.pumpAndSettle();
      expect(find.textContaining('房主'), findsOneWidget);
      expect(flow.engine.seeks, isEmpty);
      room.playAt(15723);
      await tester.pump();
      expect(flow.engine.seeks, [const Duration(milliseconds: 15723)]);
      expect(room.published, isEmpty);
      await flow.close(tester);
    });

    testWidgets('一起看手动倍速生效后立即同步，远端纠偏与缓冲不重发控制', (tester) async {
      final flow = FlowFixture();
      final room = _Room();
      await room.enter(tester, flow);
      await tester.tap(find.byTooltip('倍速'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('2×').hitTestable());
      await tester.pumpAndSettle();
      await _closeDrawer(tester);
      expect(flow.engine.state.rate, 2);
      expect(room.published, [false]);
      expect(room.clock.last, (rate: 2.0, buffering: false));
      flow.engine.buffering.add(true);
      await tester.pump();
      expect(room.clock.last, (rate: 2.0, buffering: true));
      flow.engine.buffering.add(false);
      await tester.pump();
      expect(room.clock.last, (rate: 2.0, buffering: false));
      room.events.add(
        AnimeRoomEvent(AnimeRoomSignal.playback, identity: room.current, positionMs: 6100, paused: false, speed: .95),
      );
      await tester.pump();
      expect(flow.engine.state.rate, .95);
      expect(flow.workspace.settings.readDefault(AnimeDefault.playbackSpeed), 2);
      room.playAt(6600);
      await tester.pump();
      expect(room.published, [false]);
      expect(flow.engine.state.rate, 2);
      expect(flow.workspace.settings.readDefault(AnimeDefault.playbackSpeed), 2);
      await flow.close(tester);
    });

    testWidgets('一起看纠偏中切集，候选从未接收上一集的临时倍率', (tester) async {
      final flow = FlowFixture();
      flow.workspace.settings = flow.workspace.settings.withDefault(AnimeDefault.playbackSpeed, 1.25);
      final room = _Room();
      await room.enter(tester, flow);
      room.events.add(
        AnimeRoomEvent(AnimeRoomSignal.playback, identity: room.current, positionMs: 6100, paused: false, speed: .95),
      );
      await tester.pump();
      expect(flow.engine.state.rate, .95);
      await tester.tap(find.byTooltip('下一集'));
      await tester.pumpAndSettle();
      expect(flow.resolved, ['a/ep1', 'a/ep2']);
      expect(flow.engine.rates, isNot(contains(.95)));
      expect(flow.engine.state.rate, 1.25);
      expect(flow.workspace.settings.readDefault(AnimeDefault.playbackSpeed), 1.25);
      await flow.close(tester);
    });

    testWidgets('离开前台时不广播暂停，忽略远端播放，返回后只响应新指令', (tester) async {
      final flow = FlowFixture();
      final room = _Room();
      await room.enter(tester, flow);
      await _background(tester);
      try {
        room.playAt(6600);
        await tester.pump();
        expect(room.published, isEmpty);
        expect(room.clock.last.buffering, isTrue);
        expect(flow.engine.seeks, isEmpty);
        expect(flow.engine.state.playing, isFalse);
        expect(flow.awake.last, isFalse);
      } finally {
        await _foreground(tester);
      }
      expect(flow.engine.seeks, isEmpty);
      room.playAt(7777);
      await tester.pump();
      expect(flow.engine.seeks, [const Duration(milliseconds: 7777)]);
      expect(flow.engine.state.playing, isTrue);
      expect(flow.awake.last, isTrue);
      expect(room.published, isEmpty);
      await flow.close(tester);
      expect(room.closed, isTrue);
    });

    testWidgets('定时播完本集只阻止一次连播并释放常亮，重播后恢复原连播偏好', (tester) async {
      final flow = FlowFixture();
      await flow.mount(tester, args: flow.args(canAutoNext: true));
      await _setTimer(tester, '播完本集');
      flow.engine.completed.add(true);
      await tester.pump();
      await tester.pump(const Duration(seconds: 9));
      expect(flow.resolved, ['a/ep1']);
      expect(flow.engine.state.playing, isFalse);
      expect(flow.awake.last, isFalse);
      expect(flow.workspace.settings.readDefault(AnimeDefault.autoNext), isTrue);
      await tester.tap(find.byTooltip('重看'));
      await tester.pumpAndSettle();
      expect(flow.engine.state.playing, isTrue);
      expect(flow.awake.last, isTrue);
      flow.engine.completed.add(true);
      await tester.pump();
      await tester.pump(const Duration(seconds: 9));
      await tester.pumpAndSettle();
      expect(flow.resolved, ['a/ep1', 'a/ep2']);
      await flow.close(tester);
    });

    testWidgets('定时关闭后内核迟报播放会补停一次，操作按钮仍能重新起播', (tester) async {
      final flow = FlowFixture();
      await flow.mount(tester);
      await _setTimer(tester, '15 分钟');
      await tester.pump(const Duration(minutes: 15));
      await tester.pump();
      expect(flow.engine.state.playing, isFalse);
      expect(flow.awake.last, isFalse);
      flow.engine.reportPlaying(true);
      await tester.pumpAndSettle();
      expect(flow.engine.toggles, 2);
      expect(flow.engine.state.playing, isFalse);
      expect(flow.awake.last, isFalse);
      await tester.tap(find.byTooltip('播放'));
      await tester.pump();
      expect(flow.engine.state.playing, isTrue);
      await flow.close(tester);
    });

    testWidgets('切源等待时定时到期，交接完毕保持暂停，仍能手动播放', (tester) async {
      final flow = FlowFixture();
      await flow.mount(tester);
      await _setTimer(tester, '15 分钟');
      await tester.pump(const Duration(minutes: 14, seconds: 50));
      // 控件已自动收起，先唤起再换源。
      await tester.tapAt(tester.getCenter(find.byType(AnimePlayerPage)));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      final wait = flow.waitForSource = Completer<void>();
      await tester.tap(find.byTooltip('换源'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('乙源'));
      await tester.tap(find.text('乙源'));
      await tester.pump();
      expect(flow.resolved, ['a/ep1', 'b/ep1']);
      await tester.pump(const Duration(seconds: 12));
      expect(flow.engines.first.state.playing, isFalse);
      expect(flow.awake.last, isFalse);
      wait.complete();
      await tester.pumpAndSettle();
      expect(flow.engine.currentUri, endsWith('b/ep1'));
      expect(flow.engine.state.playing, isFalse);
      expect(flow.awake.last, isFalse);
      await _closeDrawer(tester);
      await tester.tap(find.byTooltip('播放'));
      await tester.pump();
      expect(flow.engine.state.playing, isTrue);
      await flow.close(tester);
    });
  });
}
