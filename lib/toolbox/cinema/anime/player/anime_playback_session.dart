import 'dart:async';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_sync_models.dart';
import 'package:superxd/domain/anime_workspace_port.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/toolbox/cinema/anime/danmaku/anime_danmaku_engine.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_danmaku_sheet.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_oped_bar.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_player_args.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_subtitle_sheet.dart';
import 'package:superxd/toolbox/cinema/cinema_engine.dart';
import 'package:superxd/toolbox/cinema/cinema_player_page.dart' show cinemaFirstFrame;

void logAnimePlayer(String action, Object error, StackTrace stack) {
  campusLog('[AnimePlayer] action=$action errorType=${error.runtimeType}\n$stack');
}

Future<void> finishAnimePlayer(String action, Future<void> Function() run) async {
  try {
    await run();
  } catch (error, stack) {
    logAnimePlayer(action, error, stack);
  }
}

/// 每次换源只保留原播放与准备中的候选。切换内核可以沿用同一租约，避免重复打开观察窗口。
final class AnimePlayerInput {
  AnimePlayerInput(this.source, this.episode, this.download, {this.autoNext = false});

  final AnimePlayerSource? source;
  final AnimeEpisode episode;
  final AnimePlayerDownload? download;
  final bool autoNext;
  final _cancel = Completer<void>();
  AnimePlayerMedia? _media, _castMp4;
  bool get _publicationCurrent => download?.isCurrent?.call() ?? true;
  Uri? get castUri => _publicationCurrent ? _castMp4?.url : null;

  /// 鸿蒙和 iOS 离线 MP4 仅在用户点投屏后补签回环租约，本机播放始终走私有文件。
  Future<void> prepareCast(Future<AnimePlayerMedia> Function(String path)? bind) async {
    if (bind == null || download == null || _media != null || _cancel.isCompleted) return;
    if (_castMp4 == null && _publicationCurrent) {
      final lease = await bind(download!.path);
      if (_cancel.isCompleted || _castMp4 != null) {
        await lease.release();
      } else {
        _castMp4 = lease;
      }
    }
    // 签发期间和重选设备前都可能发生同键重下，缓存命中也须核对首次校验的成品。
    if (!_publicationCurrent) {
      await releaseCast();
      throw StateError('离线成品已撤销');
    }
  }

  Future<void> releaseCast() async {
    final previous = _castMp4;
    _castMp4 = null;
    await previous?.release();
  }

  Uri? _playlist;
  Uri? get url => _playlist ?? _media?.url;
  bool get onlineHls => source != null && (_media?.playlist == true || _media?.detectedPlaylist?.call() != null);
  Uri? get remoteUrl => _media?.remoteUrl;
  Map<String, String> get externalHeaders => _media?.externalHeaders ?? const {};
  AnimePlayerRequest? get lastRequest => _media?.lastRequest?.call();
  bool get canCast =>
      _publicationCurrent &&
      _media?.isAuthorized?.call() != false &&
      (_media?.canCast ?? download?.path.endsWith('/video.mp4') == true);
  String get sourceId => source?.sourceId ?? download!.sourceId;
  String get roadKey => source?.roadKey ?? download!.roadKey;

  // 无后缀地址偶尔返回 HLS。网关已确认清单时复用同一租约，仅允许这次改用 HLS 类型。
  bool useDetectedPlaylist() {
    final media = _media;
    if (media == null ||
        media.playlist ||
        _playlist != null ||
        _cancel.isCompleted ||
        media.isAuthorized?.call() == false) {
      return false;
    }
    final replacement = media.detectedPlaylist?.call();
    if (replacement == null ||
        replacement.origin != media.url.origin ||
        replacement.resolve('.') != media.url.resolve('.') ||
        !replacement.path.endsWith('.m3u8')) {
      return false;
    }
    _playlist = replacement;
    return true;
  }

  Future<void> resolve([Future<AnimePlayerMedia> Function(String path)? offlineHls]) async {
    if (_media != null || _cancel.isCompleted) return;
    if (download != null) {
      if (!_publicationCurrent) throw StateError('离线成品已撤销');
      await download!.verify?.call();
      if (_cancel.isCompleted) return;
      if (!_publicationCurrent) throw StateError('离线成品已撤销');
    }
    final AnimePlayerMedia media;
    if (source case final selected?) {
      final resolve = autoNext ? selected.resolveAuto ?? selected.resolve : selected.resolve;
      media = await resolve(episode, _cancel.future);
    } else if (offlineHls != null && download!.path.endsWith('/playlist.m3u8')) {
      media = await offlineHls(download!.path);
    } else {
      return;
    }
    if (_cancel.isCompleted) {
      await media.release();
      return;
    }
    _media = media;
  }

  Future<void> open(CinemaEngine engine, Duration start) async {
    if (_cancel.isCompleted) throw StateError('已取消播放');
    if (!_publicationCurrent) throw StateError('离线成品已撤销');
    if (download case final file? when _media == null) {
      await engine.openLocal(file.path, start: start);
    } else {
      final media = _media!;
      await engine.open(url!.toString(), const {}, start: start, playlist: media.playlist || _playlist != null);
    }
    if (!_publicationCurrent) throw StateError('离线成品已撤销');
  }

  Future<void> release() async {
    if (!_cancel.isCompleted) _cancel.complete();
    await Future.wait([if (_media case final lease?) lease.release(), releaseCast()]);
  }
}

/// 媒体时钟和绘制层跟随本路内核。低频位置事件只校时，不触发整页布局。
final class AnimePlaybackSession {
  AnimePlaybackSession({
    required this.input,
    required this.engine,
    required this.workspace,
    required this.settings,
    required this.onState,
    this.onEnded,
    required this.onFailure,
    required this.onShaderError,
    required this.onSeek,
    required this.sendChat,
    required this.searchDanDan,
    AnimeDanDanMatch? matchDanDan,
    bool Function()? danmakuAutoAllowed,
    Duration Function()? now,
  }) : clock = AnimeMediaClock(now: now) {
    subtitles = AnimeSubtitleController(clock: clock, engine: engine, sidecar: () => input._media?.readSubtitle);
    comments = AnimeDanmakuSession(
      clock: clock,
      workspace: workspace,
      episode: input.episode,
      settings: settings,
      offline: input.download != null,
      cachePath: input.download?.danmakuPath,
      sidecar: () => input._media?.readDanmaku,
      avoidBottomFraction: subtitles.avoidBottomFraction,
      sendChat: sendChat,
      searchDanDan: searchDanDan,
      matchDanDan: matchDanDan,
      danmakuAutoAllowed: danmakuAutoAllowed,
    );
    final streams = engine.stream;
    _subscriptions
      ..add(
        streams.error.listen((_) {
          if (_disposed || failed) return;
          failed = true;
          _stopPreparing();
          // 解码器错误不保证底层已停播，阻止失败线路在换源后继续出声。
          unawaited(
            finishAnimePlayer(
              'pause_error',
              () => _commands.synchronized(() async {
                if (!_disposed && engine.state.playing) await engine.playOrPause();
              }),
            ),
          );
          clock.update(playing: false);
          onFailure();
        }),
      )
      ..add(
        streams.position.listen((value) {
          if (_disposed || failed) return;
          if (!_ready) {
            _checkFrame(value);
            return;
          }
          position = value;
          clock.update(position: value);
          _tick();
        }),
      )
      ..add(
        streams.duration.listen((value) {
          if (_disposed || failed || value <= Duration.zero || duration == value) return;
          duration = value;
          if (!_ready) return;
          _calibrate();
          _tick();
          onState();
        }),
      )
      ..add(
        streams.width.listen((value) {
          _width = value;
          _checkFrame();
        }),
      )
      ..add(
        streams.height.listen((value) {
          _height = value;
          _checkFrame();
        }),
      )
      ..add(
        streams.buffering.listen((busy) {
          if (_disposed || failed) return;
          clock.update(buffering: busy);
          _tick();
          if (_ready) onState();
        }),
      )
      ..add(
        streams.playing.listen((playing) {
          if (_disposed || failed) return;
          if (!_ready) {
            // mpv 的起播事件可晚于 open。暂停交接不能等到画面就绪才停掉声音。
            if (playing && _allowClock?.call() == false) {
              unawaited(finishAnimePlayer('pause_candidate', () => setPlaying(false)));
            }
            return;
          }
          clock.update(playing: playing);
          _tick();
          onState();
        }),
      )
      ..add(
        streams.completed.listen((done) {
          if (!done || !_ready || _disposed || failed) return;
          if (duration > Duration.zero) position = duration;
          clock.update(position: position, playing: false);
          onEnded?.call();
          onState();
        }),
      );
    if (engine.capabilities.shaders) _subscriptions.add(engine.shaderErrors.listen((_) => onShaderError()));
  }

  final CinemaEngine engine;
  final AnimePlayerInput input;
  final AnimeWorkspacePort workspace;
  final AnimeSettings settings;
  final AnimeMediaClock clock;
  final void Function() onState, onFailure, onShaderError;
  final void Function()? onEnded;
  final Future<void> Function(Duration) onSeek;
  final Future<void> Function(String)? sendChat;
  final AnimeDanDanSearch? searchDanDan;
  final _subscriptions = <StreamSubscription<Object?>>[];
  final _elapsed = Stopwatch()..start();
  late final AnimeSubtitleController subtitles;
  late final AnimeDanmakuSession comments;
  AnimeOpEdController? segments;
  Duration position = Duration.zero, duration = Duration.zero, _start = Duration.zero;
  int? _width, _height;
  bool Function()? _allowClock;
  bool _ready = false, _disposed = false, failed = false, _reported = false;
  bool get playing => clock.playing && !failed;
  bool get buffering => clock.buffering && !failed;

  final _identified = Completer<void>(), _stopped = Completer<void>();

  void _stopPreparing() {
    if (!_stopped.isCompleted) _stopped.complete();
    _finishWaiting();
  }

  // 打开接口可能一直等原生回执。退出或收到异步错误时立即解除页面等待和超时定时器。
  Future<void> prepare(Future<void> operation, Duration limit) async {
    await Future.any([operation, _stopped.future]).timeout(limit);
    if (failed) throw const CinemaEngineException('内核准备失败');
  }

  void _finishWaiting() {
    if (!_identified.isCompleted) _identified.complete();
  }

  // 容器片长和 seek 到起点都不能证明已出画。暂停时不以迟到的进度代替真实视频尺寸。
  void _checkFrame([Duration? at]) {
    if (_identified.isCompleted || _allowClock == null) return;
    final video = (_width ?? 0) > 0 && (_height ?? 0) > 0;
    if (video ||
        at != null && _allowClock!() && engine.state.playing && cinemaFirstFrame(at, start: _start, firstSeen: null)) {
      _elapsed.stop();
      _finishWaiting();
    }
  }

  Future<void> open(
    Duration start, {
    required bool Function() play,
    required double rate,
    required double volume,
  }) async {
    _start = start;
    await input.open(engine, start);
    if (_disposed || failed) return;
    if (!play()) await setPlaying(false);
    if (_disposed || failed) return;
    if (engine.state.rate != rate) await engine.setRate(rate);
    if (!_disposed && !failed && engine.state.volume != volume) await engine.setVolume(volume);
    if (_disposed || failed) return;
    // mpv 打开成功只表示入队。尺寸可能已随 open 返回，也可能在后续事件中分开到达。
    final opened = engine.state;
    _width ??= opened.width;
    _height ??= opened.height;
    _allowClock = play;
    _checkFrame(opened.position);
    await _identified.future;
    if (_disposed || failed) return;
    if (!play() && engine.state.playing) await setPlaying(false);
    if (_disposed || failed) return;
    final state = engine.state;
    if (state.duration > Duration.zero) duration = state.duration;
    position = start > Duration.zero && state.position == Duration.zero ? start : state.position;
    if (duration > Duration.zero && position > duration) position = duration;
    clock.update(position: position, playing: state.playing, playbackRate: state.rate, sourceChanged: true);
  }

  void activate(void Function() onSubtitleError) {
    if (_ready || _disposed || failed || !_identified.isCompleted || !input._publicationCurrent) {
      throw const CinemaEngineException('候选画面尚不可用');
    }
    _allowClock = null;
    _ready = true;
    recordRoute(true);
    final state = engine.state;
    if (state.position > Duration.zero) position = state.position;
    if (duration > Duration.zero && position > duration) position = duration;
    clock.update(position: position, playing: state.playing);
    _calibrate();
    _tick();
    unawaited(comments.initialize());
    if (subtitles.hasExternalTrack) return;
    final sidecar = input.download?.subtitlePath;
    final load = sidecar == null ? subtitles.loadSidecar(automatic: true) : subtitles.loadFile(sidecar);
    unawaited(
      load.catchError((Object error, StackTrace stack) {
        logAnimePlayer(sidecar == null ? 'online_subtitle' : 'offline_subtitle', error, stack);
        if (!_disposed) onSubtitleError();
      }),
    );
  }

  void _calibrate() {
    if (duration <= Duration.zero) return;
    final explicit = input.source?.cutKey ?? input.download?.cutKey;
    // [人工决策-2026-12-23 19:05:06] 按番、季和剪辑版隔离，只跳播放轴。
    // 未提供剪辑标识时，同一线路按实际片长区分，防止等长的其他版本误用本路标记。
    final key = explicit != null && explicit.isNotEmpty
        ? explicit
        : animePlayerCutKey(input.sourceId, input.roadKey, duration);
    if (segments?.cutKey == key) return;
    final mode = segments?.mode ?? settings.skipMode;
    segments?.dispose();
    final controller = segments = AnimeOpEdController(
      workspace: workspace,
      episode: input.episode,
      cutKey: key,
      mode: mode,
      seek: onSeek,
      readPosition: () => clock.position,
    );
    unawaited(controller.initialize());
  }

  void _tick() {
    if (_ready && !_disposed && !failed) segments?.update(position, duration, clock.advancing);
  }

  final _commands = AnimeSyncLock();
  Future<void> command(Future<void> Function() run) => _commands.synchronized(() async {
    if (!_disposed && !failed) await run();
  });

  Future<void> seek(Duration target) => command(() async {
    if (duration > Duration.zero && target > duration) target = duration;
    if (target.isNegative) target = Duration.zero;
    final paused = !engine.state.playing;
    await engine.seek(target);
    if (_disposed || failed) return;
    if (paused && engine.state.playing) await engine.playOrPause();
    if (_disposed || failed) return;
    position = target;
    clock.update(position: target, playing: engine.state.playing, seek: true);
    _tick();
  });

  Future<void> setPlaying(bool value, {bool Function()? canPlay}) => command(() async {
    if (value && canPlay?.call() == false) return;
    if (engine.state.playing != value) await engine.playOrPause();
    if (_disposed || failed) return;
    clock.update(playing: engine.state.playing);
    _tick();
    onState();
  });

  Future<void> setRate(double value) => command(() async {
    await engine.setRate(value);
    if (!_disposed) clock.update(playbackRate: engine.state.rate);
  });

  void recordRoute(bool success) {
    final source = input.source;
    if (_reported || source == null || settings.incognito) return;
    _reported = true;
    final elapsed = _elapsed.elapsedMilliseconds;
    try {
      source.onPlayback?.call(success, elapsed);
    } catch (error, stack) {
      logAnimePlayer('report_playback', error, stack);
    }
    unawaited(
      finishAnimePlayer('route_stat', () async {
        final stats = await workspace.listRouteStats(source.sourceId);
        final last = stats.where((s) => s.roadKey == source.roadKey).firstOrNull;
        await workspace.saveRouteStat(
          AnimeRouteStat(
            sourceId: source.sourceId,
            roadKey: source.roadKey,
            updatedAt: DateTime.now().toUtc(),
            successes: (last?.successes ?? 0) + (success ? 1 : 0),
            failures: (last?.failures ?? 0) + (success ? 0 : 1),
            firstFrameMs: success ? elapsed : last?.firstFrameMs ?? 0,
          ),
        );
      }),
    );
  }

  Future<void> close({bool release = true}) async {
    if (_disposed) return;
    _disposed = true;
    _stopPreparing();
    comments.dispose();
    subtitles.dispose();
    segments?.dispose();
    clock.dispose();
    await Future.wait([
      for (final subscription in _subscriptions) finishAnimePlayer('unsubscribe', subscription.cancel),
      finishAnimePlayer('dispose', engine.dispose),
      if (release) finishAnimePlayer('release', input.release),
    ]);
  }
}
