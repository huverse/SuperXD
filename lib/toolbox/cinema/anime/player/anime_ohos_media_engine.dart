import 'dart:async';

import 'package:flutter/material.dart';
import 'package:superxd/domain/anime_ohos_media_port.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/toolbox/cinema/cinema_engine.dart';
import 'package:superxd/toolbox/cinema/cinema_playback_truth.dart';

typedef AnimeResolutionState = ({bool supported, bool enabled});
typedef _Surface = ({int id, int? width, int? height});

/// 每次换源新建独立端口。候选播放器与当前画面并存，直到内核准备成功。
final class AnimeOhosMediaEngine with CinemaEngineExtras implements CinemaEngine, CinemaPreparedEngine, CinemaRenderedFrame {
  AnimeOhosMediaEngine(this._port);
  final AnimeOhosMediaPort _port;
  final _surface = ValueNotifier<_Surface?>(null);
  final resolution = ValueNotifier<AnimeResolutionState>((supported: false, enabled: false));
  final _updates = StreamController<Map<Object?, Object?>>.broadcast();
  StreamSubscription<Map<Object?, Object?>>? _events;
  bool _disposed = false, _terminated = false;
  String? _uri;
  int _position = 0, _duration = 0;
  double _rate = 1, _volume = 100;
  int? _renderedPositionMs;
  @override
  bool get hasRenderedFrame => _renderedPositionMs != null;
  @override
  Duration? get renderedFramePosition =>
      _renderedPositionMs == null ? null : Duration(milliseconds: _renderedPositionMs!);
  bool _playing = false, _muted = false, _prepared = false;
  int _playRevision = 0, _rateRevision = 0, _volumeRevision = 0, _audioRevision = 0;
  double? _appliedVolume;
  List<CinemaTrack> _tracks = const [];
  (int, int)? _window;

  @override
  CinemaEngineKind get kind => CinemaEngineKind.system;
  @override
  CinemaEngineCapabilities get capabilities => CinemaEngineCapabilities(
    local: true,
    audioTracks: _tracks.isNotEmpty,
    systemSuperResolution: resolution.value.supported,
  );
  @override
  String? get currentUri => _uri;
  @override
  int? get inputRate => null;
  @override
  final ValueNotifier<List<(Duration, Duration)>?> seekable = ValueNotifier(null);

  @override
  CinemaEngineState get state => CinemaEngineState(
    position: Duration(milliseconds: _position),
    duration: Duration(milliseconds: _duration),
    playing: _playing,
    rate: _rate,
    volume: _volume,
    width: _surface.value?.width,
    height: _surface.value?.height,
  );

  Stream<T> _field<T>(String key) => _updates.stream.where((e) => e[key] is T).map((e) => e[key] as T).distinct();

  @override
  late final stream = CinemaEngineStreams(
    position: _field<int>('position').map((value) => Duration(milliseconds: value)),
    duration: _field<int>('duration').map((value) => Duration(milliseconds: value)),
    playing: _field<bool>('playing'),
    renderedFrame: _updates.stream
        .where((e) => e['renderedFrame'] is bool || e.containsKey('renderedPosition'))
        .map((_) => _renderedPositionMs != null),
    buffering: _field<bool>('buffering'),
    completed: _field<bool>('completed'),
    error: _field<bool>('error').where((value) => value).map((_) => '系统播放器出错'),
    width: _field<int>('width'),
    height: _field<int>('height'),
  );

  void _accept(Map<Object?, Object?> data) {
    if (_disposed || _terminated) return;
    if (data['position'] case final int n when n >= 0) _position = n;
    if (data['duration'] case final int n when n >= 0) _duration = n;
    if (data['playing'] case final bool value) _playing = value;
    if (data.containsKey('renderedPosition')) {
      final raw = data['renderedPosition'];
      _renderedPositionMs = raw is int && raw >= 0 ? raw : null;
    } else if (data['renderedFrame'] case final bool value) {
      _renderedPositionMs = value ? _position : null;
    }
    // 原生确认终止后已回收 AVPlayer。单独的通道错误仍需允许会话实际暂停。
    if (data['error'] == true && data['playing'] == false) {
      _terminated = true;
      _prepared = false;
      resetSeeks();
      resolution.value = (supported: false, enabled: false);
      _updates.add(data);
      return;
    }
    if (data['audioTracks'] case final List<Object?> tracks) {
      _tracks = [
        for (final track in tracks)
          if (track case {'index': final int index, 'label': final String label})
            CinemaTrack(id: '$index', label: label, selected: track['selected'] == true),
      ];
    }
    if (data.containsKey('textureId') || data.containsKey('width') || data.containsKey('height')) {
      final previous = _surface.value;
      final id = data['textureId'] ?? previous?.id;
      final width = data['width'], height = data['height'];
      if (id is int && id >= 0) {
        _surface.value = (
          id: id,
          width: width is int && width > 0 ? width : previous?.width,
          height: height is int && height > 0 ? height : previous?.height,
        );
      }
    }
    if (data.containsKey('superResolutionSupported') || data.containsKey('superResolutionEnabled')) {
      final supported = data['superResolutionSupported'] ?? resolution.value.supported;
      final enabled = data['superResolutionEnabled'] ?? resolution.value.enabled;
      resolution.value = (supported: supported == true, enabled: supported == true && enabled == true);
    }
    _updates.add(data);
  }

  @override
  Future<void> open(
    String uri,
    Map<String, String> headers, {
    Duration start = Duration.zero,
    bool playlist = false,
  }) async {
    final revision = _playRevision;
    await prepareMedia(uri, headers, start: start, playlist: playlist);
    if (!_disposed && !_terminated && revision == _playRevision) await setPlaying(true);
  }

  @override
  Future<void> prepareMedia(
    String uri,
    Map<String, String> headers, {
    Duration start = Duration.zero,
    bool playlist = false,
    bool local = false,
  }) async {
    if (_disposed || _uri != null || headers.isNotEmpty) throw const CinemaEngineException('无效播放请求');
    _uri = uri;
    _events = _port.events.listen(
      _accept,
      onError: (Object error, StackTrace stack) {
        campusLog('[AnimePlayer] action=media_event errorType=${error.runtimeType}\n$stack');
        _accept(const {'error': true});
      },
    );
    _accept(await _port.create(uri));
    if (_disposed || _terminated) return;
    if (_surface.value == null) throw const CinemaEngineException('未取得播放器纹理');
    _prepared = true;
    if (_muted || _volume != 100) await setVolume(_volume);
    if (!_disposed && !_terminated && start > Duration.zero) await seek(start);
  }

  @override
  Future<void> openLocal(String path, {Duration start = Duration.zero}) => open(path, const {}, start: start);

  @override
  Future<void> seek(Duration target) {
    // AVPlayer.seek 只提交请求，真实落点由 timeUpdate 或 seekDone 回读。会话负责核对目标和等待时限。
    final ms = target.inMilliseconds.clamp(0, _duration > 0 ? _duration : 2147483647);
    if (ms > 0 && !_disposed && !_terminated) {
      _renderedPositionMs = null;
    }
    return _port.command('seek', {'position': ms});
  }

  @override
  Future<void> setPlaying(bool play) async {
    final revision = ++_playRevision;
    if (_terminated || _disposed) throw const CinemaEngineException('系统播放器已停止');
    if (!_prepared) return;
    await _port.command(play ? 'play' : 'pause');
    if (revision == _playRevision) _accept({'playing': play});
  }

  @override
  Future<void> playOrPause() => setPlaying(!_playing);

  @override
  Future<void> setRate(double rate) async {
    final revision = ++_rateRevision;
    final applied = await _port.setRate(rate);
    if (!_disposed && !_terminated && revision == _rateRevision) _rate = applied;
  }

  Future<void> muteForCast(bool muted) async {
    _muted = muted;
    if (_prepared && !_disposed) await setVolume(_volume);
  }

  @override
  Future<void> setVolume(double volume) async {
    final revision = ++_volumeRevision;
    final target = _muted ? 0.0 : volume / 100;
    // 候选静音和投屏静音可以同时生效，投屏解除后只恢复会话确认的音量。
    if (_prepared && _appliedVolume != target) {
      _appliedVolume = null;
      await _port.command('setVolume', {'volume': target});
      if (_disposed || _terminated || revision != _volumeRevision) return;
      _appliedVolume = target;
    }
    _volume = volume;
  }

  @override
  Future<List<CinemaTrack>> audioTracks() async => List.unmodifiable(_tracks);

  @override
  Future<void> selectAudioTrack(String id) async {
    if (!_tracks.any((track) => track.id == id)) throw const CinemaEngineException('音轨不可用');
    final revision = ++_audioRevision;
    await _port.command('selectAudioTrack', {'index': int.parse(id)});
    if (_disposed || _terminated || revision != _audioRevision) return;
    _tracks = [for (final track in _tracks) CinemaTrack(id: track.id, label: track.label, selected: track.id == id)];
  }

  // 开关由系统 superResolutionChanged 事件确认，命令成功不代表本帧已经启用。
  Future<void> setSuperResolution(bool enabled) => _port.command('setSuperResolution', {'enabled': enabled});

  Future<void> setVideoWindowSize(int width, int height) async {
    if (_disposed || !resolution.value.supported || width <= 0 || height <= 0 || _window == (width, height)) return;
    _window = (width, height);
    try {
      await _port.command('setVideoWindowSize', {'width': width, 'height': height});
    } catch (error, stack) {
      _window = null;
      if (!_disposed) campusLog('[AnimePlayer] action=video_window errorType=${error.runtimeType}\n$stack');
    }
  }

  @override
  Widget view({required BoxFit fit, double? ratio}) => ValueListenableBuilder<_Surface?>(
    valueListenable: _surface,
    builder: (context, surface, _) {
      if (surface == null) return const ColoredBox(color: Colors.black);
      return LayoutBuilder(
        builder: (context, constraints) {
          // 占位比例仅用于布局，内核状态保留未知尺寸，避免换源时误判首帧。
          final source = surface.width != null && surface.height != null
              ? Size(surface.width!.toDouble(), surface.height!.toDouble())
              : const Size(16, 9);
          final size = ratio == null
              ? applyBoxFit(fit, source, constraints.biggest).destination
              : applyBoxFit(BoxFit.contain, Size(ratio, 1), constraints.biggest).destination;
          final scale = MediaQuery.devicePixelRatioOf(context);
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (context.mounted) {
              unawaited(setVideoWindowSize((size.width * scale).round(), (size.height * scale).round()));
            }
          });
          final texture = Texture(textureId: surface.id);
          return ratio == null
              ? ClipRect(
                  child: SizedBox.expand(
                    child: FittedBox(
                      fit: fit,
                      child: SizedBox.fromSize(size: source, child: texture),
                    ),
                  ),
                )
              : Center(
                  child: AspectRatio(aspectRatio: ratio, child: texture),
                );
        },
      );
    },
  );

  int _seekId = 0;
  Completer<CinemaSeekResult>? _pending;
  @override
  Future<CinemaSeekResult> beginSeek(Duration target) async {
    resetSeeks();
    final id = ++_seekId, watch = Stopwatch()..start();
    CinemaSeekResult result(String status) => CinemaSeekResult(
      id: id,
      target: target,
      cached: null,
      result: status,
      restartMs: null,
      playingMs: status == 'ok' ? watch.elapsedMilliseconds : null,
    );
    final pending = _pending = Completer<CinemaSeekResult>();
    final sub = stream.position.listen((value) {
      if (!pending.isCompleted &&
          value >= target + CinemaPlaybackTruth.playingLead &&
          value <= target + CinemaPlaybackTruth.playingWindow) {
        pending.complete(result('ok'));
      }
    });
    try {
      final measured = await pending.future.timeout(CinemaPlaybackTruth.seekLimit, onTimeout: () => result('timeout'));
      return measured.result == 'cancelled' ? result('cancelled') : measured;
    } finally {
      await sub.cancel();
      if (_pending == pending) _pending = null;
    }
  }

  @override
  void resetSeeks() {
    final pending = _pending;
    if (pending != null && !pending.isCompleted) {
      pending.complete(
        CinemaSeekResult(
          id: _seekId,
          target: Duration.zero,
          cached: null,
          result: 'cancelled',
          restartMs: null,
          playingMs: null,
        ),
      );
    }
  }

  @override
  Future<String> describe() async => 'engine=ohos_avplayer superResolution=${resolution.value.enabled}';

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    resetSeeks();
    _uri = null;
    _surface.dispose();
    resolution.dispose();
    seekable.dispose();
    await Future.wait([if (_events case final sub?) sub.cancel(), _port.dispose(), _updates.close()]);
  }
}
