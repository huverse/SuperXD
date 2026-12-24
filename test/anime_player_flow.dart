import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:superxd/domain/anime_danmaku_models.dart';
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_workspace_port.dart';
import 'package:superxd/domain/display_orientation.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_player_page.dart';
import 'package:superxd/toolbox/cinema/cinema_engine.dart';

final flowSubject = AnimeSubject(subjectId: 'series', title: '合成星空', updatedAt: DateTime.utc(2026));
const flowEpisode = AnimeEpisode(subjectId: 'series', seasonId: 'season', episodeId: 'ep1', episodeNumber: 1, title: '第一集');
const _second = AnimeEpisode(subjectId: 'series', seasonId: 'season', episodeId: 'ep2', episodeNumber: 2, title: '第二集');

class FlowWorkspace extends Fake implements AnimeGatewayPort {
  AnimeSettings settings = const AnimeSettings();
  AnimeDanmakuMap? mapping = AnimeDanmakuMap(
    subjectId: 'series',
    episodeId: 'ep1',
    danmakuId: '314',
    updatedAt: DateTime.utc(2026),
  );
  AnimeOpEdSegment? segment;
  AnimeWatchProgress? saved;
  final history = <AnimeWatchProgress>[];
  final fetches = <int>[];
  final reads = <(String, String)>[];
  final routeStats = <(String, String), AnimeRouteStat>{};
  List<AnimeDanmakuItem> comments = const [AnimeDanmakuItem(timeSec: 2, text: '夜空')];

  @override
  Future<AnimeSettings> loadSettings() async => settings;
  @override
  Future<void> saveSettings(AnimeSettings next) async => settings = next;
  @override
  Future<AnimeWatchProgress?> loadProgress(String subjectId, String episodeId) async {
    reads.add((subjectId, episodeId));
    return saved?.subjectId == subjectId && saved?.episodeId == episodeId ? saved : null;
  }

  @override
  Future<void> saveProgress(AnimeWatchProgress progress) async {
    history.add(progress);
    saved = progress;
  }

  @override
  Future<void> saveRouteStat(AnimeRouteStat stat) async => routeStats[(stat.sourceId, stat.roadKey)] = stat;
  @override
  Future<List<AnimeRouteStat>> listRouteStats(String sourceId) async =>
      routeStats.values.where((s) => s.sourceId == sourceId).toList();
  @override
  Future<AnimeOpEdSegment?> loadSegment(String subjectId, String seasonId, String cutKey) async =>
      segment?.cutKey == cutKey ? segment : null;
  @override
  Future<void> saveSegment(AnimeOpEdSegment value) async => segment = value;
  @override
  Future<AnimeDanmakuMap?> loadDanmakuMap(String subjectId, String episodeId) async =>
      mapping?.episodeId == episodeId ? mapping : null;
  @override
  Future<void> saveDanmakuMap(AnimeDanmakuMap value) async => mapping = value;
  @override
  Future<List<AnimeShieldRule>> listShieldRules() async => const [];
  @override
  bool get danDanConfigured => true;
  @override
  Future<List<AnimeDanmakuItem>> fetchDanmaku(int episodeId) async {
    fetches.add(episodeId);
    return comments;
  }
}

// 位置只由 move 或 seek 推进。测试可独立控制媒体时间和 Flutter 帧时间。
class FlowEngine extends Fake with CinemaEngineExtras implements CinemaEngine {
  FlowEngine(this.kind);
  @override
  final CinemaEngineKind kind;
  @override
  CinemaEngineCapabilities get capabilities => CinemaEngineCapabilities(local: true, shaders: kind == CinemaEngineKind.mpv);
  @override
  final ValueNotifier<List<(Duration, Duration)>?> seekable = ValueNotifier(null);
  final _positions = StreamController<Duration>.broadcast();
  final _durations = StreamController<Duration>.broadcast();
  final _playing = StreamController<bool>.broadcast();
  final buffering = StreamController<bool>.broadcast();
  final completed = StreamController<bool>.broadcast();
  final _errors = StreamController<String>.broadcast();
  final _widths = StreamController<int?>.broadcast();
  final _heights = StreamController<int?>.broadcast();

  @override
  late final stream = CinemaEngineStreams(
    position: _positions.stream,
    duration: _durations.stream,
    playing: _playing.stream,
    buffering: buffering.stream,
    completed: completed.stream,
    error: _errors.stream,
    width: _widths.stream,
    height: _heights.stream,
  );

  @override
  String? currentUri;
  @override
  int? get inputRate => null;
  String? localPath;
  Duration duration = const Duration(minutes: 24);
  Duration start = Duration.zero, _position = Duration.zero;
  double _rate = 1, _volume = 100;
  bool disposed = false, playlist = false, _active = false;
  int? width = 1920, height = 1080;
  final seeks = <Duration>[];
  final shaders = <List<String>>[];
  int toggles = 0;
  Completer<void>? waitForToggle, waitForSeek;

  @override
  CinemaEngineState get state => CinemaEngineState(
    position: _position,
    duration: duration,
    playing: _active,
    rate: _rate,
    volume: _volume,
    width: width,
    height: height,
  );
  @override
  Future<void> open(String uri, Map<String, String> headers, {Duration start = Duration.zero, bool playlist = false}) async {
    currentUri = uri;
    this.start = start;
    this.playlist = playlist;
    _active = true;
    _durations.add(duration);
    _playing.add(true);
    move(duration > Duration.zero ? start : Duration.zero);
  }

  @override
  Future<void> openLocal(String path, {Duration start = Duration.zero}) async {
    localPath = path;
    await open(Uri.file(path).toString(), const {}, start: start);
  }

  void move(Duration position) {
    _position = position;
    _positions.add(position);
  }

  void reportWidth(int value) => _widths.add(width = value);
  void reportHeight(int value) => _heights.add(height = value);

  void correctDuration(Duration next) {
    duration = next;
    _durations.add(next);
  }

  void reportPlaying(bool playing) {
    _active = playing;
    _playing.add(playing);
  }

  void fail() => _errors.add('测试错误');
  @override
  Future<void> seek(Duration target) async {
    seeks.add(target);
    if (waitForSeek case final wait?) await wait.future;
    move(target);
  }

  @override
  Future<void> playOrPause() async {
    toggles++;
    if (waitForToggle case final wait?) await wait.future;
    reportPlaying(!_active);
  }

  @override
  Future<void> setRate(double rate) async => _rate = rate;
  @override
  Future<void> setVolume(double volume) async => _volume = volume;
  @override
  Future<void> setShaders(List<String> paths) async => shaders.add(paths);
  @override
  Widget view({required BoxFit fit, double? ratio}) => const ColoredBox(color: Colors.black);
  @override
  Future<void> dispose() async {
    disposed = true;
    seekable.dispose();
    for (final event in [_positions, _durations, _playing, buffering, completed, _errors, _widths, _heights]) {
      await event.close();
    }
  }
}

class _Lease implements DisplayLease {
  int releases = 0;
  @override
  Future<void> get ready async {}
  @override
  Future<void> release() async => releases++;
}

class _Display extends Fake implements DisplayOrientationPort {
  final requests = <(DisplayOrientationRequest, DisplayUiChrome)>[];
  final leases = <_Lease>[];
  @override
  DisplayLease acquire(Object owner, DisplayOrientationRequest orientation, DisplayUiChrome chrome) {
    requests.add((orientation, chrome));
    leases.add(_Lease());
    return leases.last;
  }
}

class FlowFixture {
  final workspace = FlowWorkspace();
  final _display = _Display();
  final engines = <FlowEngine>[];
  FlowEngine get engine => engines.last;
  final awake = <bool>[];
  final resolved = <String>[];
  final released = <String>[];
  final cancelled = <String>[];
  final confirmed = <String>[];
  final playback = <(String, bool)>[];
  bool waitForFrame = false;
  Duration otherDuration = const Duration(minutes: 24);
  Completer<void>? waitForSource;
  bool reject = false;

  AnimePlayerSource _source(String id, String name) => AnimePlayerSource(
    sourceId: id,
    name: name,
    roadKey: 'road-$id',
    roadName: '线路$id',
    ruleName: '规则$id',
    cutKey: 'cut-$id',
    // 乙源中目标集排在第二，按序号切源会误播。
    episodes: id == 'a' ? [flowEpisode, _second] : [_second, flowEpisode],
    health: AnimePlayerHealth.ok,
    rttMs: id == 'a' ? 300 : 60,
    onFirstFrame: () async => confirmed.add(id),
    onPlayback: (success, _) => playback.add((id, success)),
    resolve: (episode, cancel) async {
      final key = '$id/${episode.episodeId}';
      resolved.add(key);
      unawaited(cancel.then((_) => cancelled.add(key)));
      await waitForSource?.future;
      if (reject) throw StateError('测试解析失败');
      return AnimePlayerMedia(
        url: Uri.parse('http://127.0.0.1:10240/$key'),
        playlist: id == 'a',
        release: () async => released.add(key),
      );
    },
  );

  AnimePlayerArgs args({Duration? start}) {
    final first = _source('a', '甲源');
    return AnimePlayerArgs.online(
      subject: flowSubject,
      episode: flowEpisode,
      start: start,
      sources: [first, _source('b', '乙源')],
      current: first,
    );
  }

  FlowEngine createEngine(CinemaEngineKind kind) {
    final next = FlowEngine(kind);
    if (engines.isNotEmpty) next.duration = otherDuration;
    if (waitForFrame) next.width = next.height = null;
    engines.add(next);
    return next;
  }

  Future<void> setAwake(bool enable) async => awake.add(enable);

  Future<void> mount(WidgetTester tester, {AnimePlayerArgs? args, Size size = const Size(840, 480)}) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        home: AnimePlayerPage(
          args: args ?? this.args(),
          workspace: workspace,
          displayOrientation: _display,
          createEngine: createEngine,
          setAwake: setAwake,
        ),
      ),
    );
    for (var frame = 0; frame < 4; frame++) {
      await tester.pump();
    }
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  }
}

Future<void> _tap(WidgetTester tester, String tip) async {
  await tester.tap(find.byTooltip(tip).hitTestable().first);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

Future<void> _choose(WidgetTester tester, String name) async {
  await _tap(tester, '换源');
  await tester.pumpAndSettle();
  final label = find.text(name);
  await tester.ensureVisible(label);
  await tester.tap(label);
  await tester.pumpAndSettle();
}

void registerFlowTests() {
  group('动漫播放页联动', () {
    const position = Duration(milliseconds: 71123);

    Future<void> pendingSwitch(WidgetTester tester, FlowFixture flow, {bool paused = false}) async {
      await flow.mount(tester);
      flow.waitForFrame = true;
      flow.engine.move(position);
      await tester.pump();
      if (paused) await _tap(tester, '暂停');
      await _tap(tester, '换源');
      await tester.pumpAndSettle();
      final label = find.text('乙源');
      await tester.ensureVisible(label);
      await tester.tap(label);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(flow.engine.start, position);
      flow.engine.correctDuration(const Duration(minutes: 25));
      await tester.pump();
      expect(flow.engines.first.disposed, isFalse);
      expect(flow.released, isEmpty);
      expect(flow.confirmed, ['a']);
    }

    testWidgets('切源取得片长和起点后首帧失败，旧租约和绑定保留，恢复播放', (tester) async {
      final flow = FlowFixture();
      await pendingSwitch(tester, flow);
      flow.engine.fail();
      await tester.pumpAndSettle();
      expect(flow.confirmed, ['a']);
      expect(flow.playback, [('a', true), ('b', false)]);
      expect(flow.released, ['b/ep1']);
      expect(flow.engines.first.state.playing, isTrue);
      expect(flow.engines.first.state.position, position);
      await flow.close(tester);
    });

    testWidgets('首次播放只有片长未出画，超时后释放租约且不记住失败来源', (tester) async {
      final flow = FlowFixture()..waitForFrame = true;
      await flow.mount(tester);
      expect(flow.confirmed, isEmpty);
      expect(flow.released, isEmpty);
      await tester.pump(const Duration(seconds: 46));
      await tester.pumpAndSettle();
      expect(flow.engine.disposed, isTrue);
      expect(flow.released, ['a/ep1']);
      expect(flow.confirmed, isEmpty);
      expect(flow.playback, [('a', false)]);
      expect(flow.workspace.history, isEmpty);
      expect(flow.awake.last, isFalse);
      await flow.close(tester);
    });

    testWidgets('切源只回报部分尺寸后退出，取消候选和原线路，不写入新绑定', (tester) async {
      final flow = FlowFixture();
      await pendingSwitch(tester, flow);
      flow.engine.reportHeight(720);
      await tester.pump();
      await flow.close(tester);
      expect(flow.confirmed, ['a']);
      expect(flow.playback, [('a', true)]);
      expect(flow.released, unorderedEquals(['a/ep1', 'b/ep1']));
      expect(flow.engines.every((engine) => engine.disposed), isTrue);
    });

    testWidgets('暂停切源不凭时钟交接，真实宽高到齐后才提交绑定', (tester) async {
      final flow = FlowFixture();
      await pendingSwitch(tester, flow, paused: true);
      final candidate = flow.engine;
      expect(candidate.state.playing, isFalse);
      candidate.move(position + const Duration(seconds: 1));
      candidate.reportWidth(1280);
      await tester.pump();
      expect(flow.confirmed, ['a']);
      expect(flow.released, isEmpty);
      candidate.reportHeight(720);
      await tester.pumpAndSettle();
      expect(flow.confirmed, ['a', 'b']);
      expect(flow.released, ['a/ep1']);
      expect(candidate.state.playing, isFalse);
      expect(flow.playback, [('a', true), ('b', true)]);
      await flow.close(tester);
    });

    testWidgets('无尺寸的播放候选只在时钟越过起点后交接，重复位置不重复上报', (tester) async {
      final flow = FlowFixture();
      await pendingSwitch(tester, flow);
      flow.engine.move(position + const Duration(seconds: 1));
      await tester.pumpAndSettle();
      flow.engine.move(position + const Duration(seconds: 2));
      await tester.pump();
      expect(flow.confirmed, ['a', 'b']);
      expect(flow.released, ['a/ep1']);
      expect(flow.playback, [('a', true), ('b', true)]);
      await flow.close(tester);
    });

    testWidgets('混合线路逐集连播，下一集需网页解析时只允许手选', (tester) async {
      final flow = FlowFixture();
      final automatic = <String>[];
      const third = AnimeEpisode(subjectId: 'series', seasonId: 'season', episodeId: 'ep3', episodeNumber: 3);
      final source = AnimePlayerSource(
        sourceId: 'a',
        name: '甲源',
        roadName: '混合线路',
        roadKey: 'road-a',
        episodes: const [flowEpisode, _second, third],
        canAutoPlay: (episode) => episode != third,
        resolveAuto: (episode, cancel) {
          automatic.add(episode.episodeId);
          return flow.args().current!.resolve(episode, cancel);
        },
        resolve: flow.args().current!.resolve,
      );
      await flow.mount(
        tester,
        args: AnimePlayerArgs.online(subject: flowSubject, episode: flowEpisode, current: source, sources: [source]),
      );
      flow.engine.completed.add(true);
      await tester.pump();
      await tester.pump(const Duration(seconds: 8));
      await tester.pumpAndSettle();
      expect(flow.resolved, ['a/ep1', 'a/ep2']);
      flow.engine.completed.add(true);
      await tester.pump();
      await tester.pump(const Duration(seconds: 10));
      expect(flow.resolved, ['a/ep1', 'a/ep2']);
      await _tap(tester, '下一集');
      expect(flow.resolved, ['a/ep1', 'a/ep2', 'a/ep3']);
      expect(automatic, ['ep2']);
      await flow.close(tester);
    });

    testWidgets('默认倍速用于首次播放，编辑弹幕时暂停并在关闭后恢复', (tester) async {
      final flow = FlowFixture();
      flow.workspace.settings = flow.workspace.settings.withDefault(AnimeDefault.playbackSpeed, 1.5);
      await flow.mount(tester);
      expect(flow.engine.state.rate, 1.5);
      expect(flow.engine.state.playing, isTrue);
      await _tap(tester, '弹幕');
      expect(flow.engine.state.playing, isFalse);
      Navigator.of(tester.element(find.text('显示弹幕'))).pop();
      await tester.pumpAndSettle();
      expect(flow.engine.state.playing, isTrue);
      await flow.close(tester);
    });

    testWidgets('在线解析只打开所选集，关闭弹幕时即使已映射也不发请求', (tester) async {
      final flow = FlowFixture();
      await flow.mount(tester, args: flow.args(start: position));
      expect(flow.resolved, ['a/ep1']);
      expect(flow.engine.currentUri, 'http://127.0.0.1:10240/a/ep1');
      expect(flow.engine.playlist, isTrue);
      expect(flow.engine.start, position);
      expect(flow.engine.state.playing, isTrue);
      expect(flow.workspace.fetches, isEmpty);
      expect(flow.awake.last, isTrue);
      await flow.close(tester);
      expect(flow.released, ['a/ep1']);
      expect(flow.engine.disposed, isTrue);
      expect(flow.awake.last, isFalse);
    });

    testWidgets('离线任务经本地入口播放，开启弹幕也不会回源', (tester) async {
      final flow = FlowFixture();
      flow.workspace.settings = const AnimeSettings(danmakuEnabled: true);
      const download = AnimePlayerDownload(taskKey: 'cached', sourceId: 'a', roadKey: 'road-a', path: '/private/video.mp4');
      await flow.mount(
        tester,
        args: AnimePlayerArgs.offline(subject: flowSubject, episode: flowEpisode, download: download, start: position),
      );
      expect(flow.engine.localPath, download.path);
      expect(flow.engine.start, position);
      expect(flow.resolved, isEmpty);
      expect(flow.workspace.fetches, isEmpty);
      expect(find.byTooltip('换源'), findsNothing);
      await flow.close(tester);
    });

    testWidgets('未指定起点时仅查询本集的进度，恢复至上次毫秒', (tester) async {
      final flow = FlowFixture();
      flow.workspace.saved = AnimeWatchProgress(
        subjectId: 'series',
        episodeId: 'ep1',
        updatedAt: DateTime.utc(2026),
        positionMs: position.inMilliseconds,
        durationMs: 1440000,
      );
      await flow.mount(tester);
      expect(flow.workspace.reads, [('series', 'ep1')]);
      expect(flow.engine.start, position);
      await flow.close(tester);
    });

    testWidgets('已看完的剧集从头播放，不续到片尾', (tester) async {
      final flow = FlowFixture();
      flow.workspace.saved = AnimeWatchProgress(
        subjectId: 'series',
        episodeId: 'ep1',
        updatedAt: DateTime.utc(2026),
        positionMs: 1430000,
        durationMs: 1440000,
        completed: true,
      );
      await flow.mount(tester);
      expect(flow.engine.start, Duration.zero);
      await flow.close(tester);
    });

    for (final explicit in [true, false]) {
      testWidgets('${explicit ? '指定起点' : '恢复历史'}后首次拖回开头，保存零进度', (tester) async {
        final flow = FlowFixture();
        flow.workspace.saved = AnimeWatchProgress(
          subjectId: 'series',
          episodeId: 'ep1',
          updatedAt: DateTime.utc(2026),
          positionMs: explicit ? 25000 : position.inMilliseconds,
          durationMs: 1440000,
        );
        await flow.mount(tester, args: flow.args(start: explicit ? position : null));
        expect(flow.engine.start, position);
        final slider = tester.getRect(find.byType(Slider));
        await tester.dragFrom(slider.center, Offset(-slider.width, 0));
        await tester.pumpAndSettle();
        expect(flow.engine.seeks.single, Duration.zero);
        expect(flow.workspace.history.single.positionMs, 0);
        await flow.close(tester);
        expect(flow.workspace.history, hasLength(1));
      });
    }

    testWidgets('暂停后拖进度保持暂停，暂停和跳转各保存当前毫秒', (tester) async {
      final flow = FlowFixture();
      await flow.mount(tester);
      flow.engine.move(position);
      await tester.pump();
      await _tap(tester, '暂停');
      await tester.pump(const Duration(seconds: 1));
      expect(flow.engine.state.playing, isFalse);
      expect(flow.awake.last, isFalse);
      expect(flow.workspace.history.single.positionMs, position.inMilliseconds);

      final bar = tester.getRect(find.byType(Slider));
      final drag = await tester.startGesture(bar.center);
      await drag.moveBy(Offset(bar.width / 6, 0));
      await drag.up();
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(flow.engine.toggles, 1);
      expect(flow.engine.state.playing, isFalse);
      expect(flow.workspace.history, hasLength(2));
      expect(flow.workspace.history.last.positionMs, flow.engine.seeks.single.inMilliseconds);
      await _tap(tester, '播放');
      expect(flow.engine.state.playing, isTrue);
      expect(flow.awake.last, isTrue);
      await flow.close(tester);
    });

    testWidgets('末帧稍超片长时历史仍能用于同步快照', (tester) async {
      final flow = FlowFixture();
      await flow.mount(tester);
      flow.engine.move(flow.engine.duration + const Duration(milliseconds: 1));
      await tester.pump();
      await flow.close(tester);
      final saved = flow.workspace.history.single;
      expect(saved.positionMs, saved.durationMs);
      expect(saved.completed, isTrue);
    });

    testWidgets('密集位置事件不逐次写历史，每十秒和离开时仅保存一条', (tester) async {
      final flow = FlowFixture();
      await flow.mount(tester);
      for (int i = 1; i <= 36; i++) {
        flow.engine.move(Duration(milliseconds: i * 250));
        await tester.pump(const Duration(milliseconds: 250));
      }
      expect(flow.workspace.history, isEmpty);
      await tester.pump(const Duration(seconds: 1));
      final row = flow.workspace.history.single;
      expect((row.positionMs, row.durationMs), (9000, 1440000));
      expect((row.subjectId, row.episodeId, row.sourceId, row.roadKey), ('series', 'ep1', 'a', 'road-a'));
      flow.engine.move(position);
      await tester.pump();
      await flow.close(tester);
      expect(flow.workspace.history, hasLength(2));
      expect(flow.workspace.history.last.positionMs, position.inMilliseconds);
    });

    testWidgets('无痕在定时保存、暂停、跳转和离开时都不写历史', (tester) async {
      final flow = FlowFixture();
      flow.workspace.settings = const AnimeSettings(incognito: true);
      await flow.mount(tester);
      flow.engine.move(position);
      await tester.pump();
      await _tap(tester, '暂停');
      await tester.tap(find.byType(Slider));
      await tester.pump(const Duration(seconds: 2));
      await _tap(tester, '播放');
      await tester.pump(const Duration(seconds: 11));
      await flow.close(tester);
      expect(flow.workspace.history, isEmpty);
      expect(flow.workspace.routeStats, isEmpty);
      expect(flow.confirmed, isEmpty);
      expect(flow.playback, isEmpty);
    });

    testWidgets('跨规则换源先存旧进度，按身份找集并保留毫秒，实测片长变化提醒', (tester) async {
      final flow = FlowFixture()..otherDuration = const Duration(minutes: 30);
      await flow.mount(tester);
      final old = flow.engine;
      old.move(position);
      await tester.pump();
      await _choose(tester, '乙源');
      expect(flow.resolved, ['a/ep1', 'b/ep1']);
      expect(flow.released, ['a/ep1']);
      expect(old.disposed, isTrue);
      expect(flow.engine.playlist, isFalse);
      expect(flow.engine.start, position);
      expect(flow.engine.state.playing, isTrue);
      final row = flow.workspace.history.first;
      expect((row.sourceId, row.positionMs), ('a', position.inMilliseconds));
      expect(find.textContaining('剪辑'), findsOneWidget);
      await flow.close(tester);
      expect(flow.released, ['a/ep1', 'b/ep1']);
    });

    testWidgets('暂停时换源保留位置和暂停状态', (tester) async {
      final flow = FlowFixture();
      await flow.mount(tester);
      flow.engine.move(position);
      await tester.pump();
      await _tap(tester, '暂停');
      await _choose(tester, '乙源');
      expect(flow.engine.start, position);
      expect(flow.engine.state.playing, isFalse);
      expect(flow.awake.last, isFalse);
      await flow.close(tester);
    });

    testWidgets('换播放内核复用原租约，不重复解析视频，保留进度和倍速', (tester) async {
      final flow = FlowFixture();
      await flow.mount(tester);
      final old = flow.engine;
      await old.setRate(1.5);
      old.move(position);
      await tester.pump();
      final next = CinemaEngineKind.values.firstWhere((kind) => kind != old.kind);
      await _tap(tester, '播放设置');
      await tester.pumpAndSettle();
      await tester.tap(find.text(next.label));
      await tester.pumpAndSettle();
      expect(flow.resolved, ['a/ep1']);
      expect(flow.released, isEmpty);
      expect(old.disposed, isTrue);
      expect(flow.engine.kind, next);
      expect(flow.confirmed, ['a']);
      expect(flow.engine.state.rate, 1.5);
      expect(flow.engine.start, position);
      await flow.close(tester);
      expect(flow.released, ['a/ep1']);
    });

    testWidgets('旧季同号集的进度不用于当前分集续播', (tester) async {
      final flow = FlowFixture();
      flow.workspace.saved = AnimeWatchProgress(
        subjectId: flowSubject.subjectId,
        episodeId: flowEpisode.episodeId,
        seasonId: 'other',
        positionMs: position.inMilliseconds,
        updatedAt: DateTime.utc(2026),
      );
      await flow.mount(tester);
      expect(flow.engine.start, Duration.zero);
      await flow.close(tester);
    });

    testWidgets('正片完播记录原线路下一集，续播不需要猜测分集编号', (tester) async {
      final flow = FlowFixture();
      await flow.mount(tester);
      flow.engine.move(flow.engine.duration);
      await tester.pump();
      await flow.close(tester);
      final progress = flow.workspace.history.last;
      expect(progress.completed, isTrue);
      expect(progress.seasonId, flowEpisode.seasonId);
      expect(progress.nextEpisode?.episodeId, 'ep2');
      expect(progress.lastPlayedAt, progress.updatedAt);
    });

    testWidgets('竖屏选集保存前一集，下一集单独查进度', (tester) async {
      final flow = FlowFixture();
      await flow.mount(tester, size: const Size(390, 844));
      flow.engine.move(position);
      await tester.pump();
      expect(find.text('第二集'), findsOneWidget);
      await _tap(tester, '选集');
      await tester.pumpAndSettle();
      await tester.tap(find.text('第二集').last);
      await tester.pumpAndSettle();
      expect(flow.resolved, ['a/ep1', 'a/ep2']);
      expect(flow.workspace.history.single.episodeId, 'ep1');
      expect(flow.workspace.history.single.positionMs, position.inMilliseconds);
      expect(flow.workspace.reads.last, ('series', 'ep2'));
      expect(flow.engine.start, Duration.zero);
      await flow.close(tester);
    });

    testWidgets('自动跳过只跳本剪辑的播放轴，撤销和另一个剪辑均保留原位置', (tester) async {
      final flow = FlowFixture();
      flow.workspace.settings = const AnimeSettings(skipMode: AnimeSkipMode.automatic);
      flow.workspace.segment = AnimeOpEdSegment(
        subjectId: 'series',
        seasonId: 'season',
        cutKey: 'cut-a',
        opStartMs: 50000,
        opEndMs: 90500,
        updatedAt: DateTime.utc(2026),
      );
      await flow.mount(tester);
      flow.engine.move(position);
      await tester.pumpAndSettle();
      expect(flow.engine.seeks, [const Duration(milliseconds: 90500)]);
      await tester.tap(find.text('撤销跳过片头'));
      await tester.pumpAndSettle();
      expect(flow.engine.seeks, [const Duration(milliseconds: 90500), position]);
      expect(flow.resolved, ['a/ep1']);
      await _choose(tester, '乙源');
      expect(flow.engine.start, position);
      expect(flow.engine.seeks, isEmpty);
      await flow.close(tester);
    });

    testWidgets('自动择优能撤销，恢复原线路时保留切换后的新进度', (tester) async {
      final flow = FlowFixture();
      await flow.mount(tester);
      flow.engine.move(position);
      await tester.pump();
      await _choose(tester, '自动择优');
      expect(flow.resolved.last, 'b/ep1');
      const later = Duration(milliseconds: 74152);
      flow.engine.move(later);
      await tester.pump();
      await tester.tap(find.text('撤销'));
      await tester.pumpAndSettle();
      expect(flow.resolved, ['a/ep1', 'b/ep1', 'a/ep1']);
      expect(flow.engine.start, later);
      await flow.close(tester);
    });

    testWidgets('切源解析失败可继续播放旧源，原租约在离开时释放', (tester) async {
      final flow = FlowFixture();
      await flow.mount(tester);
      flow.engine.move(position);
      final old = flow.engine;
      await tester.pump();
      flow.reject = true;
      await _choose(tester, '乙源');
      expect(flow.released, isEmpty);
      expect(old.disposed, isFalse);
      expect(old.state.playing, isTrue);
      await flow.close(tester);
      expect(flow.released, ['a/ep1']);
    });

    testWidgets('新内核打开后未取得片长和进度就报错，原线路继续播放', (tester) async {
      final flow = FlowFixture()..otherDuration = Duration.zero;
      await flow.mount(tester);
      flow.waitForFrame = true;
      final old = flow.engine;
      old.move(position);
      await tester.pump();
      await _tap(tester, '换源');
      await tester.pumpAndSettle();
      final label = find.text('乙源');
      await tester.ensureVisible(label);
      await tester.tap(label);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      final candidate = flow.engine;
      expect(candidate.currentUri, 'http://127.0.0.1:10240/b/ep1');
      expect(candidate.state.position, Duration.zero);
      expect(candidate.start, position);
      expect(flow.released, isEmpty);
      expect(old.disposed, isFalse);
      candidate.fail();
      await tester.pumpAndSettle();
      expect(candidate.disposed, isTrue);
      expect(flow.released, ['b/ep1']);
      expect(old.state.playing, isTrue);
      expect(old.state.position, position);
      await flow.close(tester);
      expect(flow.released, ['b/ep1', 'a/ep1']);
    });

    testWidgets('解析中常亮，离开取消等待并归还迟到租约', (tester) async {
      final wait = Completer<void>();
      final flow = FlowFixture()..waitForSource = wait;
      await flow.mount(tester);
      expect(flow.resolved, ['a/ep1']);
      expect(flow.awake.last, isTrue);
      await flow.close(tester);
      expect(flow.awake.last, isFalse);
      expect(flow.cancelled, ['a/ep1']);
      wait.complete();
      await tester.pump();
      expect(flow.released, ['a/ep1']);
      expect(flow.engines.where((e) => e.currentUri != null), isEmpty);
    });

    testWidgets('解析出错释放常亮，重试成功后重新常亮并保留指定起点', (tester) async {
      final flow = FlowFixture()..reject = true;
      await flow.mount(tester, args: flow.args(start: position));
      expect(flow.awake.last, isFalse);
      flow.reject = false;
      await _tap(tester, '重新载入');
      expect(flow.resolved, ['a/ep1', 'a/ep1']);
      expect(flow.engine.start, position);
      expect(flow.engine.state.playing, isTrue);
      expect(flow.awake.last, isTrue);
      await flow.close(tester);
      expect(flow.awake.last, isFalse);
    });

    testWidgets('首帧后收到内核错误，立即放开常亮且忽略之后的位置事件', (tester) async {
      final flow = FlowFixture();
      await flow.mount(tester);
      flow.engine.move(position);
      await tester.pump();
      flow.engine.fail();
      await tester.pump();
      expect(flow.awake.last, isFalse);
      expect(flow.engine.state.playing, isFalse);
      expect(find.byTooltip('重新载入'), findsOneWidget);
      flow.engine.move(const Duration(minutes: 21));
      await tester.pump();
      await flow.close(tester);
      expect(flow.workspace.history.any((row) => row.positionMs == 1260000), isFalse);
    });

    testWidgets('横屏租约由全屏持有，退出全屏或销毁各只释放一次', (tester) async {
      final flow = FlowFixture();
      await flow.mount(tester);
      final display = flow._display;
      expect(display.requests, isEmpty);
      await _tap(tester, '全屏');
      expect(display.requests.single, (DisplayOrientationRequest.landscape, DisplayUiChrome.immersiveSticky));
      expect(display.leases.single.releases, 0);
      await _tap(tester, '退出全屏');
      expect(display.leases.single.releases, 1);
      await _tap(tester, '全屏');
      await flow.close(tester);
      expect(display.leases.map((e) => e.releases), [1, 1]);
    });
  });
}
