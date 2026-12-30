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
import 'package:superxd/toolbox/cinema/cinema_playback_truth.dart';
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
  bool get isAuthorized =>
      !_cancel.isCompleted &&
      _publicationCurrent &&
      source?.isAuthorized?.call() != false &&
      _media?.isAuthorized?.call() != false;

  void _checkAuthorization() {
    if (!isAuthorized) throw StateError('播放授权已失效');
  }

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
  bool get canCast => isAuthorized && (_media?.canCast ?? download?.path.endsWith('/video.mp4') == true);
  String get sourceId => source?.sourceId ?? download!.sourceId;
  String get roadKey => source?.roadKey ?? download!.roadKey;

  // 无后缀地址偶尔返回 HLS。网关已确认清单时复用同一租约，仅允许这次改用 HLS 类型。
  bool useDetectedPlaylist() {
    final media = _media;
    if (media == null || media.playlist || _playlist != null || !isAuthorized) {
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
    if (_cancel.isCompleted) return;
    _checkAuthorization();
    if (_media != null) return;
    if (download != null) {
      await download!.verify?.call();
      if (_cancel.isCompleted) return;
      _checkAuthorization();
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
    _checkAuthorization();
  }

  Future<void> open(CinemaEngine engine, Duration start) async {
    _checkAuthorization();
    if (download case final file? when _media == null) {
      await engine.prepareMedia(file.path, const {}, start: start, local: true);
    } else {
      final media = _media!;
      await engine.prepareMedia(url!.toString(), const {}, start: start, playlist: media.playlist || _playlist != null);
    }
    _checkAuthorization();
  }

  Future<void> release() async {
    if (!_cancel.isCompleted) _cancel.complete();
    await Future.wait([if (_media case final lease?) lease.release(), releaseCast()]);
  }
}

/// 媒体时钟和绘制层跟随本路内核。低频位置事件只校时，不触发整页布局。
final class AnimePlaybackSession {
  static const _commandLimit = Duration(seconds: 4);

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
    this.canSave,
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
    )..canSave = canSave;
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
                if (!_disposed) await engine.setPlaying(false).timeout(_commandLimit);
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
          _verifySeek?.call();
          if (!_ready) {
            _checkFrame(value);
            return;
          }
          _moved(value);
        }),
      )
      ..add(
        streams.duration.listen((value) {
          if (_disposed || failed || value <= Duration.zero || duration == value) return;
          duration = value;
          _checkCut();
          if (!_ready) {
            _checkFrame();
            return;
          }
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
          if (_disposed || failed || _nativeBuffering == busy) return;
          _nativeBuffering = busy;
          _resetAdvance();
          clock.update(buffering: busy);
          _tick();
          if (_ready) onState();
        }),
      )
      ..add(
        streams.playing.listen((playing) {
          if (_disposed || failed) return;
          _verifyPlay?.call();
          if (!playing) _rejectedPlay = false;
          if (playing && (_wantsPlay == false || _allowClock != null && !_canStart)) {
            // 失效的起播可能晚于暂停完成，只有新的上升沿才允许补停一次。
            if (!_rejectedPlay) {
              _rejectedPlay = true;
              unawaited(finishAnimePlayer('pause_late', () => setPlaying(false)));
            }
            return;
          }
          if (!_ready) {
            _checkFrame();
            return;
          }
          if (!playing) _resetAdvance();
          clock.update(playing: playing);
          _tick();
          onState();
        }),
      )
      ..add(
        streams.completed.listen((done) {
          if (!done || !_ready || _disposed || failed) return;
          if (_seeking || provisionalPosition) return;
          if (duration > Duration.zero) position = duration;
          clock.update(position: position, playing: false);
          onEnded?.call();
          onState();
        }),
      );
    if (streams.renderedFrame case final frames?) {
      _subscriptions.add(frames.listen((_) => _checkFrame()));
    }
    if (engine.capabilities.shaders) _subscriptions.add(engine.shaderErrors.listen((_) => onShaderError()));
  }

  final CinemaEngine engine;
  final AnimePlayerInput input;
  final AnimeWorkspacePort workspace;
  final AnimeSettings settings;
  final bool Function()? canSave;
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
  double _baseRate = 1;
  double get baseRate => _baseRate;
  int? _width, _height;
  bool Function()? _allowClock;
  bool get _canStart => !clampedToEnd && _allowClock?.call() == true && input.isAuthorized;
  bool _ready = false, _disposed = false, failed = false, _reported = false;
  bool _nativeBuffering = false, _seeking = false;
  bool get playing => clock.playing && !failed;
  bool get buffering => clock.buffering && !failed;

  var _identified = Completer<void>();
  final _stopped = Completer<void>();

  void _stopPreparing() {
    _resetAdvance();
    for (final pending in _pending.toList()) {
      if (!pending.isCompleted) pending.complete();
    }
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

  // 更短剪辑可能把旧位置直接夹到片尾，或只让它进入原本未达到的完播区。
  // 两者都要等用户选择新位置或真实推进才写回，只有越界时需要阻止自动起播。
  Duration? _previousDuration;
  bool _provisional = false, _clamped = false;
  bool get provisionalPosition => _provisional;
  bool get clampedToEnd => _clamped;

  // 换到短剪辑后又换源时，应当沿用最近一次可确认的观看进度。
  Duration get handoverPosition => provisionalPosition ? _start : position;
  Duration get handoverDuration => provisionalPosition ? _previousDuration ?? duration : duration;

  void _checkCut() {
    if (duration <= Duration.zero) return;
    final before = _previousDuration;
    bool completed(Duration cut) =>
        AnimeWatchProgress.isCompleted(positionMs: _start.inMilliseconds, durationMs: cut.inMilliseconds);
    final wasClamped = clampedToEnd;
    _clamped = _start >= duration;
    _provisional = _clamped || before != null && before > duration && !completed(before) && completed(duration);
    if (!clampedToEnd) return;
    position = duration;
    if (!wasClamped && (_ready || _allowClock != null) && engine.state.playing) {
      unawaited(finishAnimePlayer('pause_cut', () => setPlaying(false)));
    }
  }

  Duration _withinCut(Duration value) {
    if (value.isNegative) return Duration.zero;
    return duration > Duration.zero && value > duration ? duration : value;
  }

  int _advances = 0;
  Duration _anchor = Duration.zero;
  Timer? _stall;

  void _resetAdvance() {
    _advances = 0;
    _anchor = position;
    _stall?.cancel();
    _stall = null;
  }

  void _moved(Duration value) {
    if (_seeking || _expiredSeeks.remove(value)) return;
    final previous = position;
    position = _withinCut(value);
    final wasBuffering = buffering;
    final wasProvisional = _provisional;
    // 只有本路时钟多次向前，才推翻原生缓冲信号。切媒体、跳转、暂停均重置采样。
    if (_nativeBuffering || _provisional) {
      final delta = position - previous;
      if (!playing || delta.isNegative || delta > CinemaPlaybackTruth.playingWindow) {
        _resetAdvance();
      } else if (delta > Duration.zero && ++_advances >= 2 && position - _anchor >= CinemaPlaybackTruth.playingLead) {
        if (_provisional) {
          _provisional = _clamped = false;
          _start = Duration.zero;
        }
        if (_nativeBuffering) {
          _stall?.cancel();
          // 内核可能始终不撤 buffering。后续真的停住时仍要冻结弹幕。
          _stall = Timer(CinemaPlaybackTruth.seekTolerance, () {
            _resetAdvance();
            if (!_nativeBuffering || !playing || _disposed) return;
            clock.update(position: position, buffering: true);
            _tick();
            onState();
          });
        }
      }
    }
    clock.update(position: position, buffering: _nativeBuffering && _stall == null);
    _tick();
    if (wasBuffering != buffering || wasProvisional != _provisional) onState();
  }

  // 短跳时按本次距离缩小容差，避免把原处不动误当成成功，尤其是暂停时 0→1 秒。
  bool _atTarget(Duration target, {Duration? at, Duration previous = Duration.zero}) {
    final fraction = (target - previous).abs() ~/ 8;
    const maximum = CinemaPlaybackTruth.seekTolerance;
    final tolerance = fraction < maximum ? fraction : maximum;
    return (_withinCut(at ?? engine.state.position) - target).abs() <= tolerance;
  }

  bool _pausedAtStart = false;
  bool get waitingForPlay => _pausedAtStart && !_identified.isCompleted && !_disposed && !failed;

  // 暂停续播要求尺寸就绪且实际落在续播点附近。零点另等首帧或用户起播。
  void _checkFrame([Duration? at]) {
    if (_identified.isCompleted || _allowClock == null) return;
    if (!input.isAuthorized) {
      _finishWaiting();
      return;
    }
    final video = (_width ?? 0) > 0 && (_height ?? 0) > 0;
    final playing = engine.state.playing;
    final target = _withinCut(_start);
    final atTarget = _start == Duration.zero || _atTarget(target);
    // 非零续播仅采信送显位置落在目标容差内的画面，防止跨事件复用跳转前的片头首帧。
    final rendered = switch (engine) {
      CinemaRenderedFrame(renderedFramePosition: final renderedAt?) =>
        _start == Duration.zero ? true : _atTarget(target, at: renderedAt),
      _ => false,
    };
    final advanced = at != null && cinemaFirstFrame(at, start: _start, firstSeen: null);
    // 零点是 create 的默认值，纹理和尺寸都不能证明首帧已送显。
    final paused = !playing && video && (_start == Duration.zero ? rendered : atTarget);
    if (!_canStart && !playing && video && _start == Duration.zero && !rendered && !_pausedAtStart) {
      _pausedAtStart = true;
      onState();
    }
    if (_canStart ? playing && (rendered || advanced) : paused) {
      _elapsed.stop();
      _finishWaiting();
    }
  }

  Future<void> open(
    Duration start, {
    required bool Function() play,
    required double rate,
    required double volume,
    Duration? previousDuration,
  }) async {
    // 保留旧宿主传入的目标音量，激活前绝不提前出声。
    _restoreVolume = volume;
    _start = start;
    _previousDuration = previousDuration;
    await input.open(engine, start);
    if (_disposed || failed) return;
    // 各平台先准备，再静音起播。应用前台、定时和授权都可能在准备或调速时变化。
    if (engine.state.volume != 0) await engine.setVolume(0);
    if (_disposed || failed) return;
    if (engine.state.rate != rate) await engine.setRate(rate);
    if (_disposed || failed) return;
    input._checkAuthorization();
    final opened = engine.state;
    _baseRate = opened.rate;
    if (opened.duration > Duration.zero) duration = opened.duration;
    _checkCut();
    _width ??= opened.width;
    _height ??= opened.height;
    _allowClock = play;
    await setPlaying(_canStart, canPlay: () => _canStart);
    if (_disposed || failed) return;
    _checkFrame(engine.state.position);
    await _identified.future;
    if (_disposed || failed) return;
    input._checkAuthorization();
    if (!_canStart && engine.state.playing) await setPlaying(false);
    if (_disposed || failed) return;
    input._checkAuthorization();
    final state = engine.state;
    if (state.duration > Duration.zero) duration = state.duration;
    position = _withinCut(start > Duration.zero && state.position == Duration.zero ? start : state.position);
    _checkCut();
    clock.update(position: position, playing: state.playing, playbackRate: state.rate, sourceChanged: true);
  }

  double _restoreVolume = 0;

  Future<void> resumeForFrame() async {
    if (_ready || _disposed || failed || _identified.isCompleted || !_canStart) return;
    // 首帧可能早于 play 回执，激活后播放意图由当前会话的命令代次接管。
    await setPlaying(true, canPlay: () => _ready || _canStart);
  }

  void activate(void Function() onSubtitleError, {AnimeDanmakuSession? previous}) {
    if (_ready || _disposed || failed || !_identified.isCompleted || !input.isAuthorized || canSave?.call() == false) {
      throw const CinemaEngineException('候选画面尚不可用');
    }
    if (previous != null) comments.inheritFrom(previous);
    _allowClock = null;
    _ready = true;
    recordRoute(true);
    if (_restoreVolume > 0) {
      unawaited(finishAnimePlayer('volume', () => command(() => engine.setVolume(_restoreVolume))));
    }
    final state = engine.state;
    if (state.position > Duration.zero) position = _withinCut(state.position);
    _resetAdvance();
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
    // 旧标记没有来源条目摘要。只有身份仍为原键才沿用，不能把同线路同片长当成同一剪辑。
    final key = explicit != null && explicit.isNotEmpty
        ? explicit
        : animePlayerCutKey(
            input.sourceId,
            input.roadKey,
            duration,
            sourceDigest: input.source?.sourceDigest ?? input.download?.sourceDigest,
          );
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
    if (_ready && !_disposed && !failed && !provisionalPosition) {
      segments?.update(position, duration, clock.advancing);
    }
  }

  final _commands = AnimeSyncLock();
  final _pending = <Completer<void>>{};
  final _expiredSeeks = <Duration>{};
  void Function()? _verifySeek, _verifyPlay;
  int _playRevision = 0;
  bool? _wantsPlay;
  bool _rejectedPlay = false;

  // 命令回执只代表原生调用返回。播放和跳转还要核对状态，超时后只认已经观察到的结果。
  // 解除等待时一并移除验收回调；迟到的 Future 不能修改新命令的时钟或触发重试。
  Future<void> _wait(
    Future<void> operation, {
    bool Function()? applied,
    int? playRevision,
    bool seek = false,
  }) async {
    final done = Completer<void>();
    _pending.add(done);
    var returned = false;
    void verify() {
      if (done.isCompleted) return;
      if (playRevision != null && playRevision != _playRevision || returned && (applied == null || applied())) {
        done.complete();
      }
    }

    if (applied != null) {
      if (seek) {
        _verifySeek = verify;
      } else {
        _verifyPlay = verify;
      }
    }
    unawaited(operation.then<void>((_) {
      returned = true;
      verify();
    }, onError: (Object error, StackTrace stack) {
      if (!done.isCompleted) done.completeError(error, stack);
    }));
    try {
      await done.future.timeout(_commandLimit);
    } on TimeoutException {
      if (applied?.call() != true) rethrow;
    } finally {
      if (!done.isCompleted) done.complete();
      _pending.remove(done);
      if (_verifySeek == verify) _verifySeek = null;
      if (_verifyPlay == verify) _verifyPlay = null;
    }
  }

  Future<void> command(Future<void> Function() run) => _commands.synchronized(() async {
    if (_disposed || failed) return;
    input._checkAuthorization();
    await _wait(run());
  });

  Future<void> seek(Duration target, {bool handover = false}) => _commands.synchronized(() async {
    if (_disposed || failed) return;
    final bounded = _withinCut(target);
    final previous = _withinCut(engine.state.position);
    final paused = !engine.state.playing;
    _seeking = true;
    _expiredSeeks.remove(bounded);
    _resetAdvance();
    try {
      await _wait(
        engine.seek(bounded),
        applied: () => _atTarget(bounded, previous: previous),
        seek: true,
      );
    } on TimeoutException {
      // 旧内核的事件没有命令号，排除超时命令迟报的落点。只保留最近几次，主动再跳时清除。
      if (_expiredSeeks.length == 4) _expiredSeeks.remove(_expiredSeeks.first);
      _expiredSeeks.add(bounded);
      rethrow;
    } finally {
      _seeking = false;
    }
    if (_disposed || failed) return;
    if (paused && engine.state.playing) await _wait(engine.setPlaying(false));
    if (_disposed || failed) return;
    _start = handover ? target : Duration.zero;
    _provisional = false;
    position = bounded;
    _checkCut();
    _resetAdvance();
    clock.update(position: position, playing: engine.state.playing, buffering: _nativeBuffering, seek: true);
    _tick();
    if (_ready) onState();
  });

  Future<void> setPlaying(bool value, {bool Function()? canPlay, bool handover = false}) async {
    // 等待回执超时不会取消原生命令。显式暂停始终抢先撤销起播，包括再缓冲期间。
    final explicitPause = !value && engine is CinemaPreparedEngine;
    final revision = ++_playRevision;
    _wantsPlay = value;
    // 收回旧 play 的等待，避免原生已丢弃命令后仍超时中断候选。
    // 正常交接仍等待手选倍速，后台和定时暂停不能被在途调速挡住。
    final interrupt = explicitPause && (!handover || _verifyPlay != null);
    if (interrupt) _verifyPlay?.call();
    // 暂停续播时可能仅确认落点。若恢复字幕期间用户点了播放，须重新等真实出画。
    final needFrame = !_ready && value && _identified.isCompleted && !_disposed && !failed;
    if (needFrame) {
      _identified = Completer<void>();
      _start = position;
    }
    Future<void> apply() async {
      if (_disposed || failed || revision != _playRevision) return;
      if (value && (canPlay?.call() == false || !input.isAuthorized)) {
        _wantsPlay = false;
        _checkFrame();
        return;
      }
      if (explicitPause || engine.state.playing != value) {
        await _wait(
          engine.setPlaying(value),
          applied: () => engine.state.playing == value,
          playRevision: value && engine is CinemaPreparedEngine ? revision : null,
        );
      }
      if (_disposed || failed || revision != _playRevision) return;
      if (value && (canPlay?.call() == false || !input.isAuthorized)) {
        _wantsPlay = false;
        await _wait(engine.setPlaying(false), applied: () => !engine.state.playing);
      }
      if (_disposed || failed || revision != _playRevision) return;
      if (!_ready) {
        _checkFrame(engine.state.position);
        return;
      }
      clock.update(playing: engine.state.playing);
      _tick();
      onState();
    }

    // 后台暂停不应排在慢跳转之后。旧式 toggle 仍与前一条播放命令串行，避免反向误切。
    await (interrupt || !value && _seeking ? apply() : _commands.synchronized(apply));
    if (needFrame && revision == _playRevision && _canStart) await _identified.future;
  }

  Future<void> setRate(double value, {bool temporary = false}) => _commands.synchronized(() async {
    if (_disposed || failed) return;
    await _wait(engine.setRate(value));
    if (_disposed || failed) return;
    final applied = engine.state.rate;
    if (!temporary) _baseRate = applied;
    clock.update(playbackRate: applied);
  });

  void recordRoute(bool success) {
    final source = input.source;
    bool allowed() => !_disposed && input.isAuthorized && canSave?.call() != false;
    if (_reported || source == null || settings.incognito || !allowed()) return;
    _reported = true;
    final elapsed = _elapsed.elapsedMilliseconds;
    try {
      source.onPlayback?.call(success, elapsed);
    } catch (error, stack) {
      logAnimePlayer('report_playback', error, stack);
    }
    unawaited(
      finishAnimePlayer('route_stat', () async {
        if (!allowed()) return;
        final stats = await workspace.listRouteStats(source.sourceId);
        if (!allowed()) return;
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
