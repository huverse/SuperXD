import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:superxd/domain/anime_cast_port.dart';
import 'package:superxd/domain/anime_ohos_media_port.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_playback_session.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_player_page.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_ohos_media_engine.dart';
import 'package:superxd/toolbox/cinema/cinema_engine.dart';

import 'anime_player_flow.dart';

const _url = 'http://127.0.0.1:8300/aaaaaaaaaaaaaaaaaaaaaa/bbbbbbbbbbbbbbbbbbbbbb/0.mp4';

class _PlayerPort implements AnimeOhosMediaPort {
  final updates = StreamController<Map<Object?, Object?>>.broadcast(sync: true);
  final calls = <String>[];
  final args = <Map<String, Object>>[];
  Completer<Map<Object?, Object?>>? pending;
  Completer<void>? playGate, seekGate;
  int position = 0;
  bool reportSeek = true, reportPlayPosition = true, initialRenderedFrame = false;
  double? appliedRate;
  int releases = 0;

  @override
  Stream<Map<Object?, Object?>> get events => updates.stream;

  @override
  Future<Map<Object?, Object?>> create(String url) async {
    calls.add('create');
    if (pending case final waiting?) return waiting.future;
    return {
      'textureId': 37,
      'position': 0,
      'playing': false,
      'renderedFrame': initialRenderedFrame,
      'width': 1280,
      'height': 720,
      'duration': 90000,
      'superResolutionSupported': true,
      'superResolutionEnabled': false,
      'audioTracks': [
        {'index': 2, 'label': '音轨甲', 'selected': true},
        {'index': 4, 'label': '音轨乙', 'selected': false},
      ],
    };
  }

  @override
  Future<double> setRate(double rate) async {
    await command('setRate', {'rate': rate});
    return appliedRate ?? rate;
  }

  @override
  Future<void> command(String method, [Map<String, Object> arguments = const {}]) async {
    calls.add(method);
    args.add(arguments);
    if (method == 'seek') {
      if (seekGate case final gate?) return gate.future;
      if (reportSeek) {
        position = arguments['position']! as int;
        updates.add({'position': position});
      }
    }
    if (method == 'play') {
      final gate = playGate;
      if (gate != null) {
        await gate.future;
      } else {
        if (reportPlayPosition) position += 350;
        updates.add({'playing': true, 'position': position});
      }
    }
  }

  @override
  Future<void> dispose() async {
    releases++;
    await updates.close();
  }
}

class _Cast implements AnimeCastPort {
  final published = <AnimeCastMedia>[];
  AnimeCastMedia? opened;
  Completer<AnimeCastResult>? pending;
  final castEvents = StreamController<bool>.broadcast();
  final failureEvents = StreamController<void>.broadcast();
  bool failNextUpdate = false;
  bool closed = false;

  @override
  bool get syncPlayback => true;
  @override
  Stream<void> get failures => failureEvents.stream;
  @override
  Stream<bool> get casting => castEvents.stream;
  @override
  Future<void> updatePlayback(AnimeCastMedia media) async {
    published.add(media);
    if (failNextUpdate) {
      failNextUpdate = false;
      castEvents.add(false);
      failureEvents.add(null);
      throw StateError('投屏状态同步失败');
    }
  }

  @override
  Future<AnimeCastResult> open(AnimeCastMedia media) async {
    opened = media;
    if (pending case final waiting?) return waiting.future;
    return AnimeCastResult.opened;
  }

  @override
  Future<void> dispose() async {
    closed = true;
    await castEvents.close();
    await failureEvents.close();
  }
}

void main() {
  Future<void> tapCast(WidgetTester tester) async {
    final target = find.text('投屏 / 外播');
    await tester.ensureVisible(target);
    await tester.pumpAndSettle();
    await tester.tap(target);
  }

  testWidgets('投屏后重选设备期间切集，旧会话结束恢复新集音量，迟到的重选失败不影响播放', (tester) async {
    final flow = FlowFixture();
    final cast = _Cast();
    final first = _PlayerPort(), next = _PlayerPort();
    final players = [first, next];
    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        home: AnimePlayerPage(
          args: flow.args(),
          workspace: flow.workspace,
          createEngine: (_) => AnimeOhosMediaEngine(players.removeAt(0)),
          setAwake: flow.setAwake,
          cast: cast,
        ),
      ),
    );
    await tester.pumpAndSettle();
    cast.castEvents.add(true);
    await tester.pump();
    expect(first.args.last, {'volume': 0.0});

    final reselect = cast.pending = Completer<AnimeCastResult>();
    await tester.tap(find.byTooltip('播放设置'));
    await tester.pumpAndSettle();
    await tapCast(tester);
    await tester.pump();
    expect(find.text('打开'), findsNothing);
    expect(cast.opened?.subtitle, '第一集');
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('下一集'));
    await tester.pumpAndSettle();
    expect(cast.published.last.subtitle, '第二集');
    expect(next.calls, containsAllInOrder(['create', 'setVolume', 'play']));
    expect(next.args.first, {'volume': 0.0});

    cast.castEvents.add(false);
    await tester.pump();
    expect(next.args.last, {'volume': 1.0});
    reselect.complete(AnimeCastResult.failed);
    await tester.pumpAndSettle();
    expect(next.args.where((args) => args.containsKey('volume')).map((args) => args['volume']), [0.0, 1.0]);
    expect(next.calls, isNot(contains('pause')));
    expect(find.text('未能打开投屏或外播'), findsNothing);
    await flow.close(tester);
  });

  for (final result in ['解码失败', '播放走时', '首帧送显']) {
    testWidgets('鸿蒙零点暂停换源仅有尺寸时不交接，等待$result', (tester) async {
      final flow = FlowFixture();
      final port = _PlayerPort();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(840, 480);
      addTearDown(tester.view.reset);
      port.reportPlayPosition = false;
      final candidate = AnimeOhosMediaEngine(port);
      await tester.pumpWidget(MaterialApp(
        theme: campusTheme(),
        home: AnimePlayerPage(
          args: flow.args(), workspace: flow.workspace, setAwake: flow.setAwake,
          createEngine: (kind) => flow.engines.isEmpty ? flow.createEngine(kind) : candidate,
        ),
      ));
      await tester.pumpAndSettle();
      final old = flow.engine;
      await tester.tap(find.byTooltip('暂停'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('换源'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('乙源'));
      await tester.tap(find.text('乙源'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(candidate.state.position, Duration.zero);
      expect(candidate.state.width, 1280);
      expect(candidate.state.volume, 0);
      expect(port.calls, isNot(contains('play')));
      expect(old.disposed, isFalse);
      expect(flow.confirmed, ['a']);
      expect(flow.playback, [('a', true)]);
      expect(flow.workspace.routeStats[('b', 'road-b')], isNull);
      if (result == '解码失败') {
        port.updates.add({'error': true, 'playing': false});
        await tester.pumpAndSettle();
        expect(flow.confirmed, ['a']);
        expect(flow.playback, [('a', true), ('b', false)]);
        expect(flow.workspace.routeStats[('b', 'road-b')]?.successes ?? 0, 0);
        expect(flow.released, ['b/ep1']);
        expect(old.disposed, isFalse);
        expect(old.state.playing, isFalse);
      } else {
        if (result == '播放走时') {
          await tester.tap(find.byTooltip('关闭抽屉'));
          await tester.pumpAndSettle();
          await tester.tap(find.byTooltip('播放'));
          await tester.pump();
          expect(candidate.state.playing, isTrue);
          expect(candidate.state.volume, 0);
          expect(old.disposed, isFalse);
          expect(flow.confirmed, ['a']);
          port.updates.add({'position': 350});
        } else {
          port.updates.add({'renderedFrame': true});
        }
        await tester.pumpAndSettle();
        port.updates.add({'position': 700});
        await tester.pump();
        expect(candidate.state.playing, result == '播放走时');
        expect(old.disposed, isTrue);
        expect(flow.released, ['a/ep1']);
        expect(flow.confirmed, ['a', 'b']);
        expect(flow.playback, [('a', true), ('b', true)]);
        expect(flow.workspace.routeStats[('b', 'road-b')]?.successes, 1);
      }
      await flow.close(tester);
    });
  }

  for (final result in ['解码失败', '目标时钟推进', '目标落点后首帧']) {
    testWidgets('鸿蒙非零续播换源丢弃跳转前片头首帧，等待$result', (tester) async {
      final flow = FlowFixture();
      final port = _PlayerPort()
        ..initialRenderedFrame = true
        ..reportSeek = false
        ..reportPlayPosition = false;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(840, 480);
      addTearDown(tester.view.reset);
      final candidate = AnimeOhosMediaEngine(port);
      await tester.pumpWidget(MaterialApp(
        theme: campusTheme(),
        home: AnimePlayerPage(
          args: flow.args(), workspace: flow.workspace, setAwake: flow.setAwake,
          createEngine: (kind) => flow.engines.isEmpty ? flow.createEngine(kind) : candidate,
        ),
      ));
      await tester.pumpAndSettle();
      final old = flow.engine;
      old.move(const Duration(seconds: 45));
      await tester.pump();
      await tester.tap(find.byTooltip('换源'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('乙源'));
      await tester.tap(find.text('乙源'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(port.calls, containsAllInOrder(['create', 'seek', 'play']));
      expect(candidate.state.position, Duration.zero);
      expect(candidate.state.playing, isTrue);
      expect(candidate.hasRenderedFrame, isFalse);
      expect(old.disposed, isFalse);
      expect(flow.confirmed, ['a']);
      expect(flow.playback, [('a', true)]);
      expect(flow.workspace.routeStats[('b', 'road-b')], isNull);
      // 模拟 seekDone 落在 100ms 后收到迟到片头帧，后续仅凭 position=45000 不得跨事件复用 100ms 旧帧。
      port.updates.add({'position': 100});
      port.updates.add({'renderedFrame': true, 'renderedPosition': 100});
      await tester.pump();
      expect(candidate.renderedFramePosition, const Duration(milliseconds: 100));
      expect(old.disposed, isFalse);
      expect(flow.confirmed, ['a']);
      port.updates.add({'position': 45000});
      await tester.pump();
      expect(old.disposed, isFalse);
      expect(flow.confirmed, ['a']);
      expect(flow.workspace.routeStats[('b', 'road-b')], isNull);
      if (result == '解码失败') {
        port.updates.add({'error': true, 'playing': false});
        await tester.pumpAndSettle();
        expect(flow.confirmed, ['a']);
        expect(flow.playback, [('a', true), ('b', false)]);
        expect(flow.workspace.routeStats[('b', 'road-b')]?.successes ?? 0, 0);
        expect(flow.released, ['b/ep1']);
        expect(old.disposed, isFalse);
        expect(old.state.playing, isTrue);
      } else {
        if (result == '目标时钟推进') {
          port.updates.add({'position': 45350});
        } else {
          // timeUpdate(45000) 后目标首帧即使在 seekDone 前送显（且片尾不足 300ms）也能交接。
          port.updates.add({'renderedFrame': true, 'renderedPosition': 45000});
        }
        await tester.pumpAndSettle();
        expect(old.disposed, isTrue);
        expect(flow.released, ['a/ep1']);
        expect(flow.confirmed, ['a', 'b']);
        expect(flow.playback, [('a', true), ('b', true)]);
        expect(flow.workspace.routeStats[('b', 'road-b')]?.successes, 1);
      }
      await flow.close(tester);
    });
  }

  testWidgets('下一集解析挂起时同步旧集暂停与续播卡片，后台失败不恢复旧集', (tester) async {
    final cast = _Cast();
    final flow = FlowFixture();
    final updates = <int>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        home: AnimePlayerPage(
          args: flow.args(),
          workspace: flow.workspace,
          createEngine: flow.createEngine,
          setAwake: flow.setAwake,
          cast: cast,
          publishAnimeWidget: () async => updates.add(flow.workspace.saved!.positionMs),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(cast.published.last.playing, isTrue);
    flow.engine.move(const Duration(seconds: 71));
    await tester.pump();
    expect(updates, isEmpty);
    final pending = flow.waitForSource = Completer<void>();
    await tester.tap(find.byTooltip('下一集'));
    await tester.pump();
    await tester.pump();
    expect(flow.resolved, ['a/ep1', 'a/ep2']);
    expect(cast.published.last.playing, isTrue, reason: '下一集仍在解析，旧集保持播放');
    await tester.tap(find.byTooltip('暂停').hitTestable().first);
    await tester.pump();
    await tester.pump();
    expect(cast.published.last.playing, isFalse);
    expect(cast.published.last.subtitle, '第一集');
    expect(updates, [71000]);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    try {
      flow.reject = true;
      pending.complete();
      await tester.pump();
      expect(cast.published.last.playing, isFalse);
    } finally {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    }
    await tester.pump();
    expect(cast.published.last.playing, isFalse);
    expect(flow.engines.first.state.playing, isFalse);
    await flow.close(tester);
    expect(cast.closed, isTrue);
  });

  const path = '/private/video.mp4';
  Future<(_Cast, FlowFixture)> openOfflineCast(WidgetTester tester) async {
    final cast = _Cast();
    final flow = FlowFixture();
    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        home: AnimePlayerPage(
          args: AnimePlayerArgs.offline(
            subject: flowSubject,
            episode: flowEpisode,
            download: const AnimePlayerDownload(taskKey: 'local', path: path, sourceId: 'a', roadKey: 'r'),
          ),
          workspace: flow.workspace,
          createEngine: flow.createEngine,
          setAwake: flow.setAwake,
          cast: cast,
          castMp4: (file) async {
            flow.resolved.add(file);
            return AnimePlayerMedia(url: Uri.parse(_url), release: () async => flow.released.add(file));
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(flow.engine.localPath, path);
    expect(cast.published.last.mediaUri, isNull);
    await tester.tap(find.byTooltip('播放设置'));
    await tester.pumpAndSettle();
    expect(flow.resolved, isEmpty);
    await tapCast(tester);
    await tester.pumpAndSettle();
    expect(find.text('打开'), findsNothing);
    expect(cast.opened?.url, path);
    expect(cast.opened?.mediaUri, _url);
    expect(flow.resolved, [path]);
    return (cast, flow);
  }

  testWidgets('离线 MP4 本机直读，点投屏时才签回环租约，取消时收回', (tester) async {
    final (cast, flow) = await openOfflineCast(tester);
    cast.castEvents.add(false);
    await tester.pump();
    expect(flow.released, [path]);
    await flow.close(tester);
    expect(flow.released, [path]);
  });

  testWidgets('投屏待连接时定时同步失败，收到失败事件即释放离线 MP4 租约且只释放一次', (tester) async {
    final (cast, flow) = await openOfflineCast(tester);
    expect(flow.released, isEmpty);
    cast.failNextUpdate = true;
    await tester.pump(const Duration(seconds: 5));
    await tester.pump();
    expect(cast.failNextUpdate, isFalse);
    expect(flow.released, [path]);
    expect(flow.engine.state.playing, isTrue);
    await flow.close(tester);
    expect(flow.released, [path]);
  });

  testWidgets('iOS 在投屏和外播应用中直接选择，取消后不外发', (tester) async {
    debugCampusOsOverride = CampusOs.ios;
    addTearDown(() => debugCampusOsOverride = null);
    final flow = FlowFixture();
    final cast = _Cast();
    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        home: AnimePlayerPage(
          args: flow.args(),
          workspace: flow.workspace,
          createEngine: flow.createEngine,
          setAwake: flow.setAwake,
          cast: cast,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('播放设置'));
    await tester.pumpAndSettle();
    await tapCast(tester);
    await tester.pumpAndSettle();
    for (final name in ['AirPlay', 'VLC', 'Infuse', 'SenPlayer', 'nPlayer']) {
      expect(find.text(name), findsOneWidget);
    }
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(cast.opened, isNull);
    await tapCast(tester);
    await tester.pumpAndSettle();
    await tester.tap(find.text('VLC'));
    await tester.pumpAndSettle();
    expect(cast.opened?.player, AnimeExternalPlayer.vlc);
    await flow.close(tester);
  });

  testWidgets('撤销授权的离线租约不展示外播且不发送系统元数据', (tester) async {
    final cast = _Cast();
    final flow = FlowFixture();
    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        home: AnimePlayerPage(
          args: AnimePlayerArgs.offline(
            subject: flowSubject,
            episode: flowEpisode,
            download: const AnimePlayerDownload(
              taskKey: 'offline',
              path: '/private/playlist.m3u8',
              sourceId: 'source',
              roadKey: 'road',
            ),
          ),
          workspace: flow.workspace,
          createEngine: flow.createEngine,
          setAwake: flow.setAwake,
          cast: cast,
          offlineHls: (_) async => AnimePlayerMedia(
            url: Uri.parse(_url),
            release: () async => flow.released.add('offline'),
            canCast: false,
            playlist: true,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(flow.engine.currentUri, _url);
    await tester.tap(find.byTooltip('播放设置'));
    await tester.pumpAndSettle();
    expect(find.text('投屏 / 外播'), findsNothing);
    await tester.pump(const Duration(seconds: 6));
    expect(cast.published, isEmpty);
    await flow.close(tester);
    expect(flow.released, ['offline']);
  });

  late _PlayerPort port;
  late AnimeOhosMediaEngine engine;
  setUp(() {
    port = _PlayerPort();
    engine = AnimeOhosMediaEngine(port);
  });
  tearDown(() => engine.dispose());

  test('鸿蒙准备只定位不出声，候选静音与投屏静音独立恢复', () async {
    final CinemaEngine candidate = engine;
    await candidate.prepareMedia(_url, const {}, start: const Duration(seconds: 5));
    expect(port.calls, ['create', 'seek']);
    expect(candidate.state.playing, isFalse);
    await candidate.setVolume(0);
    await candidate.setPlaying(true);
    expect(port.calls, ['create', 'seek', 'setVolume', 'play']);
    expect(candidate.state.position, const Duration(milliseconds: 5350));
    await engine.muteForCast(true);
    await candidate.setVolume(80);
    expect(port.calls.where((name) => name == 'setVolume'), hasLength(1));
    expect(port.args[1], {'volume': 0.0});
    await engine.muteForCast(false);
    expect(port.args.last, {'volume': .8});
  });

  test('鸿蒙旧起播与跳转回执落后于暂停和新跳转时不覆盖新状态', () async {
    await engine.prepareMedia(_url, const {});
    final play = port.playGate = Completer<void>();
    final first = engine.setPlaying(true);
    await engine.setPlaying(false);
    play.complete();
    await first;
    expect(engine.state.playing, isFalse);
    final seek = port.seekGate = Completer<void>();
    final previous = engine.seek(const Duration(seconds: 9));
    port.seekGate = null;
    port.reportSeek = false;
    await engine.seek(const Duration(seconds: 17));
    seek.complete();
    await previous;
    expect(engine.state.position, Duration.zero);
    port.updates.add({'position': 17000});
    expect(engine.state.position, const Duration(seconds: 17));
  });

  Future<AnimePlaybackSession> createSession() async {
    final flow = FlowFixture();
    final input = AnimePlayerInput(flow.args().current, flowEpisode, null);
    final session = AnimePlaybackSession(
      input: input,
      engine: engine,
      workspace: flow.workspace,
      settings: flow.workspace.settings,
      onState: () {},
      onFailure: () => fail('开播失败'),
      onShaderError: () {},
      onSeek: (_) async {},
      sendChat: null,
      searchDanDan: null,
    );
    addTearDown(session.close);
    await input.resolve();
    return session;
  }

  testWidgets('鸿蒙跳转命令返回不等于到达目标，缺失 timeUpdate 时超时且可继续操作', (tester) async {
    final session = await createSession();
    await session.open(Duration.zero, play: () => true, rate: 1, volume: 100);
    final before = session.position;
    port.reportSeek = false;
    final pending = expectLater(session.seek(const Duration(seconds: 30)), throwsA(isA<TimeoutException>()));
    await tester.pump();
    expect(engine.state.position, before);
    await tester.pump(const Duration(seconds: 5));
    await pending;
    expect(session.position, before);
    await session.setPlaying(false);
    expect(engine.state.playing, isFalse);
    final confirmed = session.seek(const Duration(seconds: 46));
    await tester.pump();
    expect(session.position, before);
    port.updates.add({'position': 46000});
    await tester.pump();
    await confirmed;
    expect(session.position, const Duration(seconds: 46));
    unawaited(session.close());
    await tester.pump();
    expect(port.releases, 1);
  });

  test('鸿蒙开播和调速后媒体时钟都采用内核回传的离散倍速', () async {
    final session = await createSession();
    port.appliedRate = 3;
    await session.open(Duration.zero, play: () => true, rate: 2.5, volume: 100);
    expect(session.clock.playbackRate, 3);
    port.appliedRate = 1;
    await session.setRate(0.95);
    expect(session.clock.playbackRate, 1);
  });

  test('鸿蒙内核按起点准备后播放，切换音轨并保持投屏前音量', () async {
    final CinemaEngine player = engine;
    expect(player.kind, CinemaEngineKind.system);
    await player.open(_url, const {}, start: const Duration(seconds: 5));
    expect(port.calls, ['create', 'seek', 'play']);
    expect(port.args.first, {'position': 5000});
    expect(player.currentUri, _url);
    expect(player.state.duration, const Duration(seconds: 90));
    expect(player.state.playing, isTrue);
    await player.playOrPause();
    expect(port.calls.last, 'pause');
    expect(player.state.playing, isFalse);
    await player.playOrPause();
    await player.setRate(1.5);
    expect(port.args.last, {'rate': 1.5});
    expect(player.state.rate, 1.5);
    await player.setVolume(75);
    expect(port.args.last, {'volume': .75});
    await engine.muteForCast(true);
    expect(port.args.last, {'volume': 0.0});
    expect(player.state.volume, 75);
    await engine.muteForCast(false);
    expect(port.args.last, {'volume': .75});
    expect(player.capabilities.audioTracks, isTrue);
    expect((await player.audioTracks()).first.selected, isTrue);
    await player.selectAudioTrack('4');
    expect(port.args.last, {'index': 4});
    expect((await player.audioTracks()).singleWhere((t) => t.selected).label, '音轨乙');
    await expectLater(player.selectAudioTrack('3'), throwsA(isA<CinemaEngineException>()));
    await player.seek(const Duration(minutes: 2));
    expect(port.args.last, {'position': 90000});
    await player.seek(const Duration(seconds: -1));
    expect(port.args.last, {'position': 0});
  });

  testWidgets('独立纹理按物理像素同步窗口，仅以系统事件确认超分与降级', (tester) async {
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(devicePixelRatio: 2),
        child: Center(
          child: SizedBox(width: 320, height: 200, child: engine.view(fit: BoxFit.contain)),
        ),
      ),
    );
    expect(find.byType(Texture), findsNothing);
    await engine.open(_url, const {});
    await tester.pump();
    expect(tester.widget<Texture>(find.byType(Texture)).textureId, 37);
    expect(port.calls.last, 'setVideoWindowSize');
    expect(port.args.last, {'width': 640, 'height': 360});
    await engine.setVideoWindowSize(640, 360);
    expect(port.calls.where((name) => name == 'setVideoWindowSize'), hasLength(1));
    expect(engine.capabilities.systemSuperResolution, isTrue);
    expect(engine.capabilities.shaders, isFalse);
    await engine.setSuperResolution(true);
    expect(port.args.last, {'enabled': true});
    expect(engine.resolution.value.enabled, isFalse);
    port.updates.add({'superResolutionEnabled': true});
    expect(engine.resolution.value.enabled, isTrue);
    await engine.setSuperResolution(false);
    expect(port.args.last, {'enabled': false});
    port.updates.add({'superResolutionSupported': false});
    expect(engine.resolution.value, (supported: false, enabled: false));
    await engine.setVideoWindowSize(800, 600);
    expect(port.calls.last, 'setSuperResolution');
    expect(engine.state.playing, isTrue);
    await tester.pumpWidget(const SizedBox());
  });

  test('视频事件驱动进度、缓冲、播放结束与错误流，错误不转发原文', () async {
    await engine.open(_url, const {});
    final position = engine.stream.position.first;
    final buffering = engine.stream.buffering.first;
    final completed = engine.stream.completed.first;
    final error = engine.stream.error.first;
    port.updates.add({'position': 45000, 'buffering': true});
    port.updates.add({'playing': false, 'completed': true, 'error': true, 'message': _url});
    expect(await position, const Duration(seconds: 45));
    expect(await buffering, isTrue);
    expect(await completed, isTrue);
    expect(await error, isNot(contains(_url)));
    expect(engine.state.playing, isFalse);
    expect(engine.state.position, const Duration(seconds: 45));
  });

  test('鸿蒙内核终止错误后丢弃迟到的播放回执和超分事件', () async {
    await engine.open(_url, const {});
    await engine.playOrPause();
    final error = engine.stream.error.first;
    final playing = engine.playOrPause();
    port.updates.add({'error': true, 'playing': false, 'buffering': false});
    port.updates.add({'playing': true, 'superResolutionEnabled': true});
    await playing;
    expect(await error, '系统播放器出错');
    expect(engine.state.playing, isFalse);
    expect(engine.resolution.value, (supported: false, enabled: false));
    await expectLater(engine.playOrPause(), throwsA(isA<CinemaEngineException>()));
    expect(port.calls, ['create', 'play', 'pause', 'play']);
  });

  test('鸿蒙媒体通道中断不伪造已暂停状态，允许会话实际暂停', () async {
    await engine.open(_url, const {});
    final error = engine.stream.error.first;
    port.updates.add({'error': true});
    expect(await error, '系统播放器出错');
    expect(engine.state.playing, isTrue);
    await engine.playOrPause();
    expect(port.calls.last, 'pause');
    expect(engine.state.playing, isFalse);
  });

  test('带请求头的链接不交给播放器，缺失纹理时不启动播放', () async {
    await expectLater(engine.open(_url, const {'cookie': 'test'}), throwsA(isA<CinemaEngineException>()));
    expect(port.calls, isEmpty);
    port.pending = Completer<Map<Object?, Object?>>()..complete(const {});
    await expectLater(engine.open(_url, const {}), throwsA(isA<CinemaEngineException>()));
    expect(port.calls, ['create']);
  });

  test('投屏时换源的候选内核在开始播放前静音，结束投屏后恢复', () async {
    await engine.muteForCast(true);
    await engine.open(_url, const {});
    expect(port.calls, ['create', 'setVolume', 'play']);
    expect(port.args.first, {'volume': 0.0});
    await engine.muteForCast(false);
    expect(port.args.last, {'volume': 1.0});
  });

  test('创建中退出仅释放一次，忽略迟到的纹理与续播', () async {
    final pending = port.pending = Completer<Map<Object?, Object?>>();
    final opening = engine.open(_url, const {}, start: const Duration(seconds: 5));
    await engine.dispose();
    pending.complete({'textureId': 4});
    await opening;
    await engine.dispose();
    expect(port.calls, ['create']);
    expect(port.releases, 1);
    expect(engine.currentUri, isNull);
    expect(port.updates.hasListener, isFalse);
  });
}
