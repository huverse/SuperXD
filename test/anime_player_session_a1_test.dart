import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_playback_session.dart';
import 'package:superxd/toolbox/cinema/cinema_engine.dart';

import 'anime_player_flow.dart';

class _DelayedStats extends FlowWorkspace {
  final read = Completer<List<AnimeRouteStat>>();

  @override
  Future<List<AnimeRouteStat>> listRouteStats(String sourceId) => read.future;
}

class _MissingReceipt extends FlowEngine {
  _MissingReceipt() : super(CinemaEngineKind.system);

  @override
  Future<void> seek(Duration target) async => seeks.add(target);
}

class _Prepared extends FlowEngine implements CinemaPreparedEngine {
  _Prepared() : super(CinemaEngineKind.system);

  final decisions = <(bool, double)>[];
  final playing = Completer<void>();
  bool reportPosition = true;

  @override
  Future<void> prepareMedia(
    String uri,
    Map<String, String> headers, {
    Duration start = Duration.zero,
    bool playlist = false,
    bool local = false,
  }) async {
    currentUri = uri;
    if (reportPosition) move(start);
  }

  @override
  Future<void> setPlaying(bool play) async {
    decisions.add((play, state.volume));
    if (play) await playing.future;
    reportPlaying(play);
  }
}

Future<AnimePlaybackSession> _session(
  FlowEngine engine, {
  FlowWorkspace? workspace,
  bool Function()? canSave,
  void Function()? onEnded,
  Duration start = Duration.zero,
  bool activate = true,
}) async {
  final flow = FlowFixture();
  final input = AnimePlayerInput(flow.args().current, flowEpisode, null);
  final session = AnimePlaybackSession(
    input: input,
    engine: engine,
    workspace: workspace ?? flow.workspace,
    settings: flow.workspace.settings,
    canSave: canSave,
    onState: () {},
    onEnded: onEnded,
    onFailure: () => fail('会话异常结束'),
    onShaderError: () {},
    onSeek: (_) async {},
    sendChat: null,
    searchDanDan: null,
  );
  await input.resolve();
  if (activate) {
    await session.open(start, play: () => true, rate: 1.25, volume: 0);
    session.activate(() {});
  }
  return session;
}

Future<void> _close(WidgetTester tester, AnimePlaybackSession session) async {
  // 订阅取消可能在外层 Zone 完成，沿用页面退出时的异步收尾。
  unawaited(session.close());
  await tester.pump();
  expect((session.engine as FlowEngine).disposed, isTrue);
}

void main() {
  testWidgets('E06 长按和房间纠偏不修改交接倍速，手选才更新基础值', (tester) async {
    final engine = FlowEngine(CinemaEngineKind.system);
    final session = await _session(engine);
    expect(session.baseRate, 1.25);
    for (final temporary in [2.0, .95, 3.0]) {
      await session.setRate(temporary, temporary: true);
      expect(session.clock.playbackRate, temporary);
      expect(session.baseRate, 1.25);
    }
    await session.setRate(1.5);
    expect(session.baseRate, 1.5);
    await _close(tester, session);
  });

  testWidgets('P10/P15 起播在途时立即下达暂停，候选始终静音，迟报播放无权恢复', (tester) async {
    final engine = _Prepared();
    final session = await _session(engine, activate: false);
    var allowed = true;
    final opening = session.open(Duration.zero, play: () => allowed, rate: 1.25, volume: 0);
    await tester.pump();
    expect(engine.decisions, [(true, 0.0)]);
    allowed = false;
    await session.setPlaying(false);
    expect(engine.decisions, [(true, 0.0), (false, 0.0)]);
    engine.playing.complete();
    await tester.pump();
    await opening;
    expect(engine.state.playing, isFalse);
    expect(engine.state.volume, 0);
    await _close(tester, session);
  });

  testWidgets('再缓冲期间长按还原倍速仍在途，后台暂停不等调速回执', (tester) async {
    final engine = _Prepared()..playing.complete();
    final session = await _session(engine);
    await session.setRate(2, temporary: true);
    engine.reportPlaying(false);
    final gate = engine.waitForRate = Completer<void>();
    final restore = session.setRate(session.baseRate, temporary: true);
    await tester.pump();
    final pause = session.setPlaying(false);
    await tester.pump();
    expect(engine.decisions.last.$1, isFalse);
    gate.complete();
    await Future.wait([restore, pause]);
    expect(engine.state.playing, isFalse);
    expect(engine.state.rate, 1.25);
    await _close(tester, session);
  });

  testWidgets('起播超时后即使仍显示暂停，退后台也显式撤销原生起播', (tester) async {
    final engine = _Prepared();
    final session = await _session(engine, activate: false);
    var play = false;
    await session.open(Duration.zero, play: () => play, rate: 1, volume: 0);
    session.activate(() {});
    engine.decisions.clear();
    play = true;
    final result = expectLater(session.setPlaying(true), throwsA(isA<TimeoutException>()));
    await tester.pump();
    await tester.pump(const Duration(seconds: 5));
    await result;
    await session.setPlaying(false);
    expect(engine.decisions, [(true, 0.0), (false, 0.0)]);
    engine.playing.complete();
    await tester.pump();
    expect(engine.state.playing, isFalse);
    await _close(tester, session);
  });

  testWidgets('P11 候选按暂停状态准备，交接前改为播放时重新核验首帧', (tester) async {
    final engine = FlowEngine(CinemaEngineKind.system)..hasRenderedFrame = false;
    final session = await _session(engine, activate: false);
    var play = false;
    await session.open(const Duration(minutes: 3), play: () => play, rate: 1, volume: 0);
    play = true;
    var ready = false;
    final resumed = session.setPlaying(true, canPlay: () => play).then((_) => ready = true);
    await tester.pump();
    expect(ready, isFalse);
    expect(engine.state.volume, 0);
    engine.move(const Duration(minutes: 3, milliseconds: 500));
    await tester.pump();
    expect(await resumed, isTrue);
    session.activate(() {});
    await _close(tester, session);
  });

  testWidgets('P11 暂停续播有尺寸但无实际落点，等待目标位置回执再交接', (tester) async {
    final engine = _Prepared()..reportPosition = false;
    final session = await _session(engine, activate: false);
    var ready = false;
    const start = Duration(minutes: 4);
    final opening = session.open(start, play: () => false, rate: 1, volume: 0).then((_) => ready = true);
    await tester.pump();
    expect(ready, isFalse);
    engine.move(const Duration(minutes: 1));
    await tester.pump();
    expect(ready, isFalse);
    engine.move(start);
    await tester.pump();
    expect(ready, isTrue);
    await opening;
    expect(session.position, start);
    expect(engine.state.playing, isFalse);
    await _close(tester, session);
  });

  testWidgets('P12 路线统计读取完成前工作区已失效，不落库', (tester) async {
    var current = true;
    final stats = _DelayedStats();
    final session = await _session(
      FlowEngine(CinemaEngineKind.system),
      workspace: stats,
      canSave: () => current,
    );
    current = false;
    stats.read.complete([]);
    await tester.pump();
    expect(stats.routeStats, isEmpty);
    await _close(tester, session);
  });

  testWidgets('P13 短剪辑夹尾和迟到 completed 不计完播，按比例选定位置后才接受', (tester) async {
    final engine = FlowEngine(CinemaEngineKind.system)..duration = const Duration(minutes: 12);
    var ended = 0;
    final session = await _session(engine, start: const Duration(minutes: 18), onEnded: () => ended++);
    expect(session.provisionalPosition, isTrue);
    expect(session.position, engine.duration);
    expect(engine.state.playing, isFalse);
    await session.seek(const Duration(minutes: 18), handover: true);
    engine.completed.add(true);
    await tester.pump();
    expect(ended, 0);
    expect(session.provisionalPosition, isTrue);
    await session.seek(const Duration(minutes: 9));
    expect(session.position, const Duration(minutes: 9));
    expect(session.provisionalPosition, isFalse);
    await session.setPlaying(true);
    engine.completed.add(true);
    await tester.pump();
    expect(ended, 1);
    await _close(tester, session);
  });

  testWidgets('P13 未夹尾但落入短剪辑完播区，暂停交接后须有真实推进', (tester) async {
    final engine = FlowEngine(CinemaEngineKind.system)..duration = const Duration(minutes: 18, seconds: 20);
    final session = await _session(engine, activate: false);
    const start = Duration(minutes: 18);
    await session.open(
      start,
      previousDuration: const Duration(minutes: 24),
      play: () => false,
      rate: 1,
      volume: 0,
    );
    session.activate(() {});
    expect(session.position, start);
    expect(session.clampedToEnd, isFalse);
    expect(session.provisionalPosition, isTrue);
    await session.setPlaying(true);
    engine.move(start + const Duration(milliseconds: 250));
    await tester.pump();
    expect(session.provisionalPosition, isTrue);
    engine.move(start + const Duration(milliseconds: 500));
    await tester.pump();
    expect(session.provisionalPosition, isFalse);
    await _close(tester, session);
  });

  testWidgets('P15 跳转挂起不阻塞暂停，旧回执迟到不覆盖后来确认的跳转', (tester) async {
    final engine = FlowEngine(CinemaEngineKind.system);
    final session = await _session(engine);
    final gate = engine.waitForSeek = Completer<void>();
    const late = Duration(minutes: 17), current = Duration(minutes: 2);
    final waiting = expectLater(session.seek(late), throwsA(isA<TimeoutException>()));
    await tester.pump();
    await session.setPlaying(false);
    expect(engine.state.playing, isFalse);
    await tester.pump(const Duration(seconds: 5));
    await waiting;
    expect(session.position, Duration.zero);
    engine.waitForSeek = null;
    await session.seek(current);
    gate.complete();
    await tester.pump();
    expect(session.position, current);
    expect(session.clock.position, current);
    expect(engine.seeks, [late, current]);
    await _close(tester, session);
  });

  testWidgets('P15 原生返回成功但位置未到目标，超时保留原值且不自动重发', (tester) async {
    final engine = _MissingReceipt();
    final session = await _session(engine);
    final waiting = expectLater(session.seek(const Duration(minutes: 2)), throwsA(isA<TimeoutException>()));
    await tester.pump();
    await tester.pump(const Duration(seconds: 5));
    await waiting;
    expect(session.position, Duration.zero);
    expect(engine.seeks, hasLength(1));
    await _close(tester, session);
  });

  testWidgets('P15 暂停时从零跳至一秒，即使旧值在容差内也不接受原地回执', (tester) async {
    final engine = _MissingReceipt();
    final session = await _session(engine);
    await session.setPlaying(false);
    const target = Duration(seconds: 1);
    final waiting = expectLater(session.seek(target), throwsA(isA<TimeoutException>()));
    await tester.pump();
    engine.move(Duration.zero);
    await tester.pump(const Duration(seconds: 5));
    await waiting;
    expect(session.position, Duration.zero);
    final accepted = session.seek(target);
    await tester.pump();
    engine.move(target);
    await tester.pump();
    await accepted;
    expect(session.position, target);
    expect(engine.seeks, [target, target]);
    await _close(tester, session);
  });

  testWidgets('P15 退出即时收回正在等待命令的计时器，不必等到超时', (tester) async {
    final engine = FlowEngine(CinemaEngineKind.system);
    final session = await _session(engine);
    engine.waitForSeek = Completer<void>();
    final waiting = session.seek(const Duration(minutes: 6));
    await tester.pump();
    await _close(tester, session);
    await waiting;
    expect(engine.disposed, isTrue);
  });

  testWidgets('P19 假缓冲须连续走时，跳转和一次跃迁均不算，真正停住时重新冻结', (tester) async {
    final engine = FlowEngine(CinemaEngineKind.system);
    final session = await _session(engine);
    engine.buffering.add(true);
    await tester.pump();
    expect(session.clock.advancing, isFalse);
    await session.seek(const Duration(minutes: 2));
    engine.move(const Duration(minutes: 3));
    await tester.pump();
    expect(session.buffering, isTrue);
    engine.move(const Duration(minutes: 3, milliseconds: 200));
    await tester.pump();
    expect(session.buffering, isTrue);
    engine.move(const Duration(minutes: 3, milliseconds: 400));
    await tester.pump();
    expect(session.buffering, isFalse);
    expect(session.clock.advancing, isTrue);
    engine.buffering.add(true);
    await tester.pump();
    expect(session.clock.advancing, isTrue);
    await tester.pump(const Duration(seconds: 2));
    expect(session.buffering, isTrue);
    expect(session.clock.advancing, isFalse);
    engine.buffering.add(false);
    await tester.pump();
    expect(session.clock.advancing, isTrue);
    await _close(tester, session);
  });
}
