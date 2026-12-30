import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:superxd/domain/anime_danmaku_models.dart';
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_workspace_port.dart';
import 'package:superxd/domain/display_orientation.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_player_controls.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_player_page.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_shader_assets.dart';
import 'package:superxd/toolbox/cinema/cinema_engine.dart';
import 'package:superxd/toolbox/cinema/cinema_player_controls.dart' show CinemaFit;

void main() => registerFlowTests();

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
  Future<Map<String, AnimeWatchProgress?>> loadTrackingProgress(String subjectId, Set<String> episodeIds) async => {
    if (saved case final progress? when progress.subjectId == subjectId && episodeIds.contains(progress.episodeId))
      progress.episodeId: progress,
  };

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
class FlowEngine extends Fake with CinemaEngineExtras implements CinemaEngine, CinemaRenderedFrame {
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
  @override
  bool hasRenderedFrame = true;
  @override
  Duration? get renderedFramePosition => hasRenderedFrame ? _position : null;
  int? width = 1920, height = 1080;
  final seeks = <Duration>[];
  final rates = <double>[];
  final shaders = <List<String>>[];
  int toggles = 0;
  Completer<void>? waitForToggle, waitForSeek, waitForRate;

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
  Future<void> setRate(double rate) async {
    rates.add(rate);
    if (waitForRate case final wait?) await wait.future;
    _rate = rate;
  }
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

class _HlsEngine extends FlowEngine {
  _HlsEngine() : super(CinemaEngineKind.system);

  @override
  Future<void> open(
    String uri,
    Map<String, String> headers, {
    Duration start = Duration.zero,
    bool playlist = false,
  }) async {
    if (!playlist) {
      super.fail();
      throw const CinemaEngineException('无扩展名，无法识别清单');
    }
    await super.open(uri, headers, start: start, playlist: true);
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
  final synced = <AnimeWatchProgress>[];
  final revoked = <String>{};
  bool waitForFrame = false;
  Duration otherDuration = const Duration(minutes: 24);
  Completer<void>? waitForSource;
  bool reject = false;

  AnimePlayerSource _source(String id, String name, {bool canAutoNext = false}) => AnimePlayerSource(
    sourceId: id,
    name: name,
    roadKey: 'road-$id',
    roadName: '线路$id',
    ruleName: '规则$id',
    cutKey: 'cut-$id',
    canAutoNext: canAutoNext,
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
        isAuthorized: () => !revoked.contains(key),
        playlist: id == 'a',
        release: () async => released.add(key),
      );
    },
  );

  AnimePlayerArgs args({Duration? start, AnimeWatchProgress? resumeProgress, bool canAutoNext = false}) {
    final first = _source('a', '甲源', canAutoNext: canAutoNext);
    return AnimePlayerArgs.online(
      subject: flowSubject,
      episode: flowEpisode,
      start: start,
      resumeProgress: resumeProgress,
      sources: [first, _source('b', '乙源')],
      current: first,
    );
  }

  FlowEngine createEngine(CinemaEngineKind kind) {
    final next = FlowEngine(kind);
    if (engines.isNotEmpty) next.duration = otherDuration;
    if (waitForFrame) {
      next.width = next.height = null;
      next.hasRenderedFrame = false;
    }
    engines.add(next);
    return next;
  }

  Future<void> setAwake(bool enable) async => awake.add(enable);

  Future<void> mount(WidgetTester tester, {AnimePlayerArgs? args, Size size = const Size(840, 480)}) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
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
          shaders: AnimeShaderAssets(load: (preset) async => preset.files),
          onCompleted: (record) async => synced.add(record),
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

Future<void> openPortraitDanmakuSettings(WidgetTester tester) async {
  await _tap(tester, '更多操作');
  await tester.pumpAndSettle();
  await tester.tap(find.text('弹幕设置'));
  await tester.pumpAndSettle();
}

Future<void> _choose(WidgetTester tester, String name, {bool waitForFrame = true}) async {
  await _tap(tester, '换源');
  await tester.pumpAndSettle();
  final label = find.text(name);
  await tester.ensureVisible(label);
  await tester.tap(label);
  if (waitForFrame) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
  }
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
      await _choose(tester, '乙源', waitForFrame: false);
      expect(flow.engine.start, position);
      expect(find.text('正在切换'), findsOneWidget);
      expect(flow.engines.first.state.playing, !paused);
      expect(flow.engines.first.toggles, paused ? 1 : 0);
      expect(flow.engine.state.volume, 0);
      flow.engine.correctDuration(const Duration(minutes: 25));
      await tester.pump();
      expect(flow.engines.first.disposed, isFalse);
      expect(flow.released, isEmpty);
      expect(flow.confirmed, ['a']);
    }

    testWidgets('T14 换源取得片长和起点后首帧失败，旧线路全程播放且保留租约和绑定', (tester) async {
      final flow = FlowFixture();
      await pendingSwitch(tester, flow);
      flow.engine.fail();
      await tester.pumpAndSettle();
      expect(flow.confirmed, ['a']);
      expect(flow.playback, [('a', true), ('b', false)]);
      expect(flow.released, ['b/ep1']);
      expect(flow.engines.first.state.playing, isTrue);
      expect(flow.engines.first.toggles, 0);
      expect(flow.engines.first.state.position, position);
      await flow.close(tester);
    });

    testWidgets('T14 等待新首帧时取消换源，只释放候选，旧线路播放时钟继续推进', (tester) async {
      final flow = FlowFixture();
      await pendingSwitch(tester, flow);
      final old = flow.engines.first;
      final next = flow.engine;
      old.move(position + const Duration(seconds: 2));
      await tester.pump();
      await tester.ensureVisible(find.text('取消'));
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(find.text('正在切换'), findsNothing);
      expect(old.state.playing, isTrue);
      expect(old.disposed, isFalse);
      expect(next.disposed, isTrue);
      expect(flow.cancelled, ['b/ep1']);
      expect(flow.released, ['b/ep1']);
      expect(flow.confirmed, ['a']);
      expect(flow.playback, [('a', true)]);
      await flow.close(tester);
      expect(flow.released, ['b/ep1', 'a/ep1']);
      expect(flow.workspace.history.last.positionMs, old.state.position.inMilliseconds);
    });

    testWidgets('切源抽屉里的暂停立即作用于旧画面，取消后也不擅自恢复', (tester) async {
      final flow = FlowFixture();
      await pendingSwitch(tester, flow);
      final old = flow.engines.first;
      await tester.tapAt(tester.getCenter(find.byType(AnimePlayerStage)));
      await tester.pump();
      expect(old.state.playing, isFalse);
      expect(find.byTooltip('关闭抽屉'), findsOneWidget);
      await tester.ensureVisible(find.text('取消'));
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(old.state.playing, isFalse);
      expect(old.disposed, isFalse);
      expect(flow.released, ['b/ep1']);
      await flow.close(tester);
    });

    testWidgets('切集解析期间暂停旧集，成功交接后也听从最新暂停意图', (tester) async {
      final flow = FlowFixture();
      await flow.mount(tester);
      final old = flow.engine;
      final wait = flow.waitForSource = Completer<void>();
      await _tap(tester, '下一集');
      await _tap(tester, '暂停');
      expect(old.state.playing, isFalse);
      wait.complete();
      await tester.pumpAndSettle();
      expect(flow.engine.currentUri, endsWith('a/ep2'));
      expect(old.disposed, isTrue);
      expect(flow.engine.state.playing, isFalse);
      expect(flow.awake.last, isFalse);
      await _tap(tester, '播放');
      expect(flow.engine.state.playing, isTrue);
      expect(flow.engine.state.volume, 100);
      await flow.close(tester);
    });

    for (final reload in [false, true]) {
      testWidgets('同源${reload ? '重载' : '切集'}时原集可暂停，取消后迟到的租约不能起播', (tester) async {
        final flow = FlowFixture();
        await flow.mount(tester);
        final old = flow.engine;
        final wait = flow.waitForSource = Completer<void>();
        final request = reload ? 'a/ep1' : 'a/ep2';
        if (reload) {
          tester.widget<AnimePlayerControls>(find.byType(AnimePlayerControls)).onReload();
          await tester.pump();
        } else {
          await _tap(tester, '下一集');
        }
        expect(flow.resolved, ['a/ep1', request]);
        expect(old.state.playing, isTrue);
        await _tap(tester, '暂停');
        expect(old.state.playing, isFalse);
        await _tap(tester, '取消载入');
        expect(flow.cancelled, [request]);
        wait.complete();
        await tester.pumpAndSettle();
        expect(flow.released, [request]);
        expect(flow.confirmed, ['a']);
        expect(old.disposed, isFalse);
        expect(old.state.playing, isFalse);
        await flow.close(tester);
      });
    }

    testWidgets('T14 等待期间旧线路继续播放，新首帧交接对齐最新进度并还原音量', (tester) async {
      final flow = FlowFixture();
      await pendingSwitch(tester, flow);
      final old = flow.engines.first;
      final next = flow.engine;
      final latest = position + const Duration(milliseconds: 3750);
      final volume = old.state.volume;
      old.move(latest);
      await tester.pump();
      expect(flow.released, isEmpty);
      next.reportWidth(1280);
      next.reportHeight(720);
      await tester.pump();
      // 正在播放时宽高只是元数据，起点也可能是 seek 回执。
      expect(flow.confirmed, ['a']);
      expect(next.state.volume, 0);
      expect(old.disposed, isFalse);
      next.hasRenderedFrame = true;
      next.move(position + const Duration(milliseconds: 500));
      await tester.pumpAndSettle();
      expect(flow.confirmed, ['a', 'b']);
      expect(flow.released, ['a/ep1']);
      expect(next.state.position, latest);
      expect(next.state.playing, isTrue);
      expect(next.state.volume, volume);
      await flow.close(tester);
    });

    testWidgets('首帧等待期间已撤权的候选不接管，不写绑定或线路统计', (tester) async {
      final flow = FlowFixture();
      await pendingSwitch(tester, flow);
      flow.revoked.add('b/ep1');
      flow.engine.move(position + const Duration(milliseconds: 500));
      await tester.pumpAndSettle();
      expect(flow.confirmed, ['a']);
      expect(flow.playback, [('a', true)]);
      expect(flow.workspace.routeStats.containsKey(('b', 'road-b')), isFalse);
      expect(flow.released, ['b/ep1']);
      expect(flow.engines.first.state.playing, isTrue);
      expect(flow.engines.first.disposed, isFalse);
      await flow.close(tester);
    });

    testWidgets('离线切集已通过首检，出画前成品代次撤销仍回退原集', (tester) async {
      final flow = FlowFixture();
      var current = true;
      AnimePlayerDownload file(int index) => AnimePlayerDownload(
        taskKey: 'file$index',
        sourceId: 'a',
        roadKey: 'road-a',
        path: '/private/$index/video.mp4',
        isCurrent: () => index == 1 || current,
      );
      await flow.mount(
        tester,
        args: AnimePlayerArgs.offline(
          subject: flowSubject,
          episode: flowEpisode,
          download: file(1),
          otherDownloads: {_second: file(2)},
        ),
      );
      final old = flow.engine;
      flow.waitForFrame = true;
      await _tap(tester, '下一集');
      expect(flow.engine.localPath, '/private/2/video.mp4');
      current = false;
      flow.engine.move(const Duration(milliseconds: 500));
      await tester.pumpAndSettle();
      expect(flow.engine.disposed, isTrue);
      expect(old.disposed, isFalse);
      expect(old.state.playing, isTrue);
      expect(flow.workspace.routeStats, isEmpty);
      expect(flow.synced, isEmpty);
      await flow.close(tester);
    });

    testWidgets('T14 解析中取消换源，迟到的媒体租约只归还一次，不提交到内核', (tester) async {
      final flow = FlowFixture();
      await flow.mount(tester);
      final old = flow.engine;
      final wait = flow.waitForSource = Completer<void>();
      await _choose(tester, '乙源', waitForFrame: false);
      expect(old.state.playing, isTrue);
      expect(flow.resolved, ['a/ep1', 'b/ep1']);
      await tester.ensureVisible(find.text('取消'));
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(flow.cancelled, ['b/ep1']);
      expect(flow.released, isEmpty);
      wait.complete();
      await tester.pumpAndSettle();
      expect(flow.released, ['b/ep1']);
      expect(flow.engine.currentUri, isNull);
      expect(flow.confirmed, ['a']);
      expect(old.state.playing, isTrue);
      await flow.close(tester);
      expect(flow.released, ['b/ep1', 'a/ep1']);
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
      expect(flow.engine.state.volume, 100);
      expect(flow.playback, [('a', true), ('b', true)]);
      await flow.close(tester);
    });

    testWidgets('无后缀媒体实际为 HLS 时按清单重建同种内核，保留租约与起点且仅解析一次', (tester) async {
      final flow = FlowFixture();
      var resolved = 0, released = 0;
      final local = Uri.parse('http://127.0.0.1:10240/token/lease/0.bin');
      final source = AnimePlayerSource(
        sourceId: 'source',
        name: '甲源',
        roadKey: 'a',
        roadName: '主线路',
        episodes: const [flowEpisode],
        resolve: (episode, cancel) async {
          resolved++;
          return AnimePlayerMedia(
            url: local,
            detectedPlaylist: () => local.resolve('0.m3u8'),
            release: () async => released++,
          );
        },
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: campusTheme(),
          home: AnimePlayerPage(
            args: AnimePlayerArgs.online(
              subject: flowSubject,
              episode: flowEpisode,
              current: source,
              sources: [source],
              start: position,
            ),
            workspace: flow.workspace,
            setAwake: flow.setAwake,
            initialEngine: CinemaEngineKind.system,
            createEngine: (kind) {
              expect(kind, CinemaEngineKind.system);
              final engine = _HlsEngine();
              flow.engines.add(engine);
              return engine;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(flow.engines, hasLength(2));
      expect(flow.engines.first.disposed, isTrue);
      expect(flow.engine.playlist, isTrue);
      expect(flow.engine.currentUri, local.resolve('0.m3u8').toString());
      expect(flow.engine.start, position);
      expect(resolved, 1);
      expect(released, 0);
      await flow.close(tester);
      expect(released, 1);
    });

    testWidgets('混合线路连续两次交给自动解析，网页和脚本都能自动下一集', (tester) async {
      final flow = FlowFixture();
      final automatic = <String>[];
      const third = AnimeEpisode(subjectId: 'series', seasonId: 'season', episodeId: 'ep3', episodeNumber: 3);
      final source = AnimePlayerSource(
        sourceId: 'a',
        name: '甲源',
        roadName: '混合线路',
        roadKey: 'road-a',
        episodes: const [flowEpisode, _second, third],
        canAutoNext: true,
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
      await tester.pumpAndSettle();
      expect(flow.resolved, ['a/ep1', 'a/ep2', 'a/ep3']);
      expect(automatic, ['ep2', 'ep3']);
      await flow.close(tester);
    });

    testWidgets('默认倍速用于首次播放，编辑弹幕时暂停并在关闭后恢复', (tester) async {
      final flow = FlowFixture();
      flow.workspace.settings = flow.workspace.settings.withDefault(AnimeDefault.playbackSpeed, 1.5);
      await flow.mount(tester, size: const Size(390, 844));
      expect(flow.engine.state.rate, 1.5);
      expect(flow.engine.state.playing, isTrue);
      await openPortraitDanmakuSettings(tester);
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
        final slider = tester.getRect(find.byKey(const ValueKey('player-progress')));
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

      final bar = tester.getRect(find.byKey(const ValueKey('player-progress')));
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

    testWidgets('T17 无痕在定时保存、暂停、跳转、完播和离开时不写历史，不回写 Bangumi', (tester) async {
      final flow = FlowFixture();
      flow.workspace.settings = const AnimeSettings(incognito: true);
      await flow.mount(tester);
      flow.engine.move(position);
      await tester.pump();
      await _tap(tester, '暂停');
      await tester.tap(find.byKey(const ValueKey('player-progress')));
      await tester.pump(const Duration(seconds: 2));
      await _tap(tester, '播放');
      await tester.pump(const Duration(seconds: 11));
      flow.engine.move(flow.engine.duration);
      flow.engine.completed.add(true);
      await tester.pump();
      await flow.close(tester);
      expect(flow.synced, isEmpty);
      expect(flow.workspace.reads, isEmpty);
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
      await tester.tap(find.text('按比例'));
      await tester.pumpAndSettle();
      final fraction = position.inMilliseconds / old.duration.inMilliseconds;
      expect(flow.engine.seeks.single.inMilliseconds, (fraction * flow.engine.duration.inMilliseconds).round());
      await flow.close(tester);
      expect(flow.released, ['a/ep1', 'b/ep1']);
    });

    testWidgets('短剪辑按比例续播使用原视频进度，不以已截短的目标位置换算', (tester) async {
      final flow = FlowFixture()..otherDuration = const Duration(minutes: 12);
      await flow.mount(tester);
      flow.engine.move(const Duration(minutes: 18));
      await tester.pump();
      await _choose(tester, '乙源');
      await tester.tap(find.text('按比例'));
      await tester.pumpAndSettle();
      expect(flow.engine.seeks.last, const Duration(minutes: 9));
      await flow.close(tester);
      expect(flow.workspace.saved?.positionMs, const Duration(minutes: 9).inMilliseconds);
      expect(flow.synced, isEmpty);
    });

    testWidgets('切到更短剪辑仅夹取临时位置，迟报片尾、定时保存及退出均不判完播', (tester) async {
      final flow = FlowFixture()..otherDuration = const Duration(minutes: 12);
      await flow.mount(tester);
      const elapsed = Duration(minutes: 18);
      flow.engine.move(elapsed);
      await tester.pump();
      await _choose(tester, '乙源');
      expect(flow.confirmed, ['a', 'b']);
      expect(find.text('按比例'), findsOneWidget);
      flow.engine.move(flow.engine.duration);
      flow.engine.completed.add(true);
      await tester.pump();
      await tester.pump(const Duration(seconds: 11));
      await flow.close(tester);
      final saved = flow.workspace.history.last;
      expect((saved.sourceId, saved.positionMs), ('a', elapsed.inMilliseconds));
      expect(flow.workspace.history.any((row) => row.completed), isFalse);
      expect(flow.synced, isEmpty);
    });

    testWidgets('未确认短剪辑又切回原版，沿用原片长和进度，不把临时片尾当作续播点', (tester) async {
      final flow = FlowFixture()..otherDuration = const Duration(minutes: 12);
      await flow.mount(tester);
      const elapsed = Duration(minutes: 18);
      flow.engine.move(elapsed);
      await tester.pump();
      await _choose(tester, '乙源');
      expect(flow.confirmed, ['a', 'b']);
      flow.engine.completed.add(true);
      await tester.pump();
      expect(find.text('已看完'), findsNothing);
      await _tap(tester, '关闭抽屉');
      await tester.pump(const Duration(seconds: 7));
      flow.otherDuration = const Duration(minutes: 24);
      await _choose(tester, '甲源');
      expect(flow.confirmed, ['a', 'b', 'a']);
      expect(flow.engine.start, elapsed);
      expect(flow.engine.seeks, isEmpty);
      expect(find.text('按比例'), findsNothing);
      await flow.close(tester);
      expect(flow.workspace.saved?.positionMs, elapsed.inMilliseconds);
      expect(flow.workspace.history.any((row) => row.completed), isFalse);
      expect(flow.synced, isEmpty);
    });

    for (final restart in [false, true]) {
      testWidgets('历史带原剪辑片长和显式起点，${restart ? '指定零从头播' : '按原剪辑比例换算'}', (tester) async {
        final flow = FlowFixture();
        const position = Duration(minutes: 15);
        final progress = AnimeWatchProgress(
          subjectId: 'series',
          seasonId: 'season',
          episodeId: 'ep1',
          sourceId: 'b',
          roadKey: 'road-b',
          completed: true,
          playbackCompleted: false,
          positionMs: position.inMilliseconds,
          durationMs: const Duration(minutes: 24).inMilliseconds,
          cutDurationMs: const Duration(minutes: 30).inMilliseconds,
          updatedAt: DateTime.utc(2026),
        );
        final start = restart ? Duration.zero : position;
        await flow.mount(tester, args: flow.args(start: start, resumeProgress: progress));
        await tester.pumpAndSettle();
        expect(flow.engine.start, start);
        expect(flow.workspace.reads, isEmpty);
        if (restart) {
          expect(find.text('按比例'), findsNothing);
          flow.engine.move(const Duration(seconds: 4));
          await tester.pump();
        } else {
          await tester.tap(find.text('按比例'));
          await tester.pumpAndSettle();
          expect(flow.engine.seeks.single, const Duration(minutes: 12));
        }
        await flow.close(tester);
        final record = flow.workspace.history.last;
        expect((record.completed, record.playbackCompleted), (true, false));
        expect(flow.synced, isEmpty);
      });
    }

    testWidgets('长按期间切集只继承基础倍率，旧指针取消不会改写新集和默认值', (tester) async {
      final flow = FlowFixture();
      flow.workspace.settings = flow.workspace.settings.withDefault(AnimeDefault.playbackSpeed, 1.25);
      await flow.mount(tester);
      final old = flow.engine;
      final hold = await tester.startGesture(const Offset(220, 216));
      await tester.pump(const Duration(milliseconds: 600));
      expect(old.state.rate, 2);
      tester.widget<AnimePlayerControls>(find.byType(AnimePlayerControls)).onNext!();
      await tester.pumpAndSettle();
      expect(flow.resolved, ['a/ep1', 'a/ep2']);
      expect(flow.engine.rates, isNot(contains(2)));
      expect(flow.engine.state.rate, 1.25);
      await hold.cancel();
      await tester.pump();
      expect(flow.engine.state.rate, 1.25);
      expect(flow.workspace.settings.readDefault(AnimeDefault.playbackSpeed), 1.25);
      await flow.close(tester);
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

    testWidgets('按默认内核与档位加载，手选画面和倍速在重新进入时生效', (tester) async {
      final flow = FlowFixture();
      flow.workspace.settings = flow.workspace.settings
          .withDefault(AnimeDefault.playbackEngine, CinemaEngineKind.mpv.index)
          .withDefault(AnimeDefault.videoFit, CinemaFit.ratio16x9.index)
          .withDefault(AnimeDefault.shaderPreset, AnimeShaderPreset.sharpen.index);
      AnimePlayerControls controls() => tester.widget<AnimePlayerControls>(find.byType(AnimePlayerControls));
      await flow.mount(tester);
      expect(flow.engine.kind, CinemaEngineKind.mpv);
      expect(controls().fit, CinemaFit.ratio16x9);
      expect(flow.engine.shaders.single, AnimeShaderPreset.sharpen.files);
      await _tap(tester, '播放设置');
      await tester.pumpAndSettle();
      final quality = find.widgetWithText(CampusGlassChip, '质量');
      expect(tester.widget<CampusGlassChip>(quality).leading, isNull);
      await tester.ensureVisible(quality);
      await tester.pumpAndSettle();
      await tester.tap(quality);
      await tester.pumpAndSettle();
      await _tap(tester, '关闭抽屉');
      await tester.pumpAndSettle();
      await _tap(tester, '倍速');
      await tester.pumpAndSettle();
      for (final label in ['1.25×', '裁切填充']) {
        await tester.tap(find.text(label).hitTestable());
        await tester.pumpAndSettle();
      }
      expect(flow.engine.shaders.last, AnimeShaderPreset.quality.files);
      expect(flow.engine.state.rate, 1.25);
      expect(controls().fit, CinemaFit.crop);
      await flow.close(tester);
      await flow.mount(tester);
      expect(flow.engine.shaders.single, AnimeShaderPreset.quality.files);
      expect(flow.engine.state.rate, 1.25);
      expect(controls().fit, CinemaFit.crop);
      await flow.close(tester);
    });

    testWidgets('手动倍速回执与换集重叠，成功后仍保存并用于下一集', (tester) async {
      final flow = FlowFixture();
      await flow.mount(tester);
      final wait = flow.engine.waitForRate = Completer<void>();
      final controls = tester.widget<AnimePlayerControls>(find.byType(AnimePlayerControls));
      controls.onRate(1.5);
      await tester.pump();
      controls.onNext!();
      await tester.pump();
      expect(flow.workspace.settings.readDefault(AnimeDefault.playbackSpeed), 1);
      wait.complete();
      await tester.pumpAndSettle();
      expect(flow.resolved, ['a/ep1', 'a/ep2']);
      expect(flow.engine.state.rate, 1.5);
      expect(flow.workspace.settings.readDefault(AnimeDefault.playbackSpeed), 1.5);
      await flow.close(tester);
    });

    testWidgets('切换内核首帧失败保留原偏好，系统内核不应用 Anime4K', (tester) async {
      final flow = FlowFixture();
      flow.workspace.settings = flow.workspace.settings
          .withDefault(AnimeDefault.playbackEngine, CinemaEngineKind.system.index)
          .withDefault(AnimeDefault.shaderPreset, AnimeShaderPreset.quality.index);
      await flow.mount(tester);
      expect(flow.engine.kind, CinemaEngineKind.system);
      expect(flow.engine.shaders, isEmpty);
      flow.waitForFrame = true;
      await _tap(tester, '播放设置');
      await tester.pumpAndSettle();
      final mpv = find.widgetWithText(CampusGlassChip, 'mpv');
      await tester.ensureVisible(mpv);
      await tester.pumpAndSettle();
      await tester.tap(mpv);
      await tester.pump();
      expect(flow.engine.kind, CinemaEngineKind.mpv);
      flow.engine.fail();
      await tester.pumpAndSettle();
      expect(flow.workspace.settings.readDefault(AnimeDefault.playbackEngine), CinemaEngineKind.system.index);
      expect(flow.workspace.settings.readDefault(AnimeDefault.shaderPreset), AnimeShaderPreset.quality.index);
      expect(flow.engines.first.disposed, isFalse);
      await flow.close(tester);
    });

    testWidgets('换播放内核复用原租约，不重复解析视频，保留进度和倍速', (tester) async {
      final flow = FlowFixture();
      await flow.mount(tester);
      final old = flow.engine;
      tester.widget<AnimePlayerControls>(find.byType(AnimePlayerControls)).onRate(1.5);
      old.move(position);
      await tester.pump();
      final next = CinemaEngineKind.values.firstWhere((kind) => kind != old.kind);
      await _tap(tester, '播放设置');
      await tester.pumpAndSettle();
      final engine = find.widgetWithText(CampusGlassChip, next.label);
      await tester.ensureVisible(engine);
      await tester.tap(engine);
      await tester.pumpAndSettle();
      expect(flow.resolved, ['a/ep1']);
      expect(flow.released, isEmpty);
      expect(old.disposed, isTrue);
      expect(flow.engine.kind, next);
      expect(flow.workspace.settings.readDefault(AnimeDefault.playbackEngine), next.index);
      expect(flow.workspace.settings.readDefault(AnimeDefault.playbackSpeed), 1.5);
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
      expect(flow.synced, [progress]);
    });

    testWidgets('竖屏选集保存前一集，下一集单独查进度', (tester) async {
      final flow = FlowFixture();
      await flow.mount(tester, size: const Size(390, 844));
      flow.engine.move(position);
      await tester.pump();
      expect(find.byTooltip('第 2 集 · 第二集'), findsOneWidget);
      await tester.tap(find.byTooltip('第 2 集 · 第二集'));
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
      expect(flow.resolved, ['a/ep1', 'b/ep1']);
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
      await _choose(tester, '乙源', waitForFrame: false);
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

    testWidgets('全屏抽屉切换方向租约和手势，保留内核，退出逐一交还租约', (tester) async {
      final flow = FlowFixture();
      await flow.mount(tester);
      final display = flow._display;
      final engine = flow.engine;
      await _tap(tester, '全屏');
      await _tap(tester, '播放设置');
      await tester.pumpAndSettle();
      Future<void> choose(Finder target) async {
        await tester.ensureVisible(target);
        await tester.pumpAndSettle();
        await tester.tap(target);
        await tester.pumpAndSettle();
      }

      await choose(find.text('锁定全屏方向'));
      expect(display.requests.last, (DisplayOrientationRequest.free, DisplayUiChrome.immersiveSticky));
      expect(display.leases.map((item) => item.releases), [1, 0]);
      await choose(find.text('锁定全屏方向'));
      expect(display.requests.last, (DisplayOrientationRequest.landscape, DisplayUiChrome.immersiveSticky));
      await choose(find.text('左侧音量，右侧亮度'));
      await choose(find.text('双击播放或暂停'));
      await choose(find.text('3×').last);
      await _tap(tester, '关闭抽屉');
      await tester.pumpAndSettle();
      final controls = tester.widget<AnimePlayerControls>(find.byType(AnimePlayerControls));
      expect(controls.gestures, (volumeOnLeft: true, doubleTapPlayback: false, holdSpeed: 3.0));
      const point = Offset(220, 216);
      final finger = await tester.startGesture(point);
      await tester.pump(const Duration(milliseconds: 600));
      expect(engine.state.rate, 3);
      expect(flow.workspace.settings.readDefault(AnimeDefault.playbackSpeed), 1);
      await finger.up();
      await tester.pump();
      expect(engine.state.rate, 1);
      await tester.dragFrom(point, const Offset(0, 88));
      await tester.pumpAndSettle();
      expect(engine.state.volume, lessThan(100));
      expect(flow.engines.single, same(engine));
      await flow.close(tester);
      expect(display.leases.map((item) => item.releases), [1, 1, 1]);
      await flow.mount(tester);
      final restored = tester.widget<AnimePlayerControls>(find.byType(AnimePlayerControls));
      expect(restored.gestures, controls.gestures);
      expect(flow.engine.state.rate, 1);
      await flow.close(tester);
    });

    testWidgets('横屏租约由全屏持有，退出全屏或销毁各只释放一次', (tester) async {
      final flow = FlowFixture();
      const portrait = Size(390, 844);
      await flow.mount(tester, size: portrait);
      final controls = tester.state(find.byType(AnimePlayerControls));
      final engine = flow.engine;
      final display = flow._display;
      expect(display.requests, isEmpty);
      await _tap(tester, '全屏');
      expect(display.requests.single, (DisplayOrientationRequest.landscape, DisplayUiChrome.immersiveSticky));
      expect(display.leases.single.releases, 0);
      tester.view.physicalSize = const Size(844, 390);
      await tester.pumpAndSettle();
      expect(tester.state(find.byType(AnimePlayerControls)), same(controls));
      expect(flow.engines.single, same(engine));
      expect(flow.released, isEmpty);
      await _tap(tester, '退出全屏');
      expect(display.leases.single.releases, 1);
      tester.view.physicalSize = portrait;
      await tester.pumpAndSettle();
      expect(tester.state(find.byType(AnimePlayerControls)), same(controls));
      expect(flow.engines.single, same(engine));
      expect(engine.state.playing, isTrue);
      await _tap(tester, '全屏');
      await flow.close(tester);
      expect(display.leases.map((e) => e.releases), [1, 1]);
    });
  });
}
