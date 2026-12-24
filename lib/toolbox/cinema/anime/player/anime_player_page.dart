import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import 'package:superxd/domain/anime_cast_port.dart';
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_sync_models.dart';
import 'package:superxd/domain/anime_workspace_port.dart';
import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/display_orientation.dart';
import 'package:superxd/domain/share_card.dart';
import 'package:superxd/theme/campus_glass_surface.dart';
import 'package:superxd/theme/campus_glass_tier.dart';
import 'package:superxd/theme/campus_hero_backdrop.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_motion.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/cinema/anime/anime_detail_tabs.dart';
import 'package:superxd/toolbox/cinema/anime/anime_follow_sheet.dart';
import 'package:superxd/toolbox/cinema/anime/anime_poster_card.dart';
import 'package:superxd/toolbox/cinema/anime/anime_routes.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_source_episodes.dart';
import 'package:superxd/toolbox/cinema/anime/anime_source_sheet.dart';
import 'package:superxd/toolbox/cinema/anime/anime_ui_kit.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_ohos_media_engine.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_playback_session.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_player_args.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_player_controls.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_player_options.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_shader_assets.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_switch_source_sheet.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_syncplay_sheet.dart';
import 'package:superxd/toolbox/cinema/cinema_engine.dart';
import 'package:superxd/toolbox/cinema/cinema_models.dart';
import 'package:superxd/toolbox/cinema/cinema_player_controls.dart';
import 'package:superxd/toolbox/cinema/cinema_player_page.dart' show CinemaSaveSchedule;

export 'package:superxd/toolbox/cinema/anime/player/anime_player_args.dart';

final _progressQueues = Expando<AnimeSyncLock>();

enum _PlayerExit { detail, online }

/// 工作区由入口持有。直接播放时传入受控网关的 resolve，离线入口传队列已校验的成品。
class AnimePlayerPage extends StatefulWidget {
  const AnimePlayerPage({
    super.key,
    required this.args,
    required this.workspace,
    this.service,
    this.displayOrientation,
    this.createEngine = createAnimeCinemaEngine,
    this.initialEngine,
    this.setAwake,
    this.now,
    this.searchDanDan,
    this.matchDanDan,
    this.loadSources,
    this.retrySource,
    this.autoNextAllowed,
    this.danmakuAutoAllowed,
    this.openSyncplay,
    this.invitation,
    this.onCompleted,
    this.canSave,
    this.publishAnimeWidget,
    this.savePng,
    this.cast,
    this.offlineHls,
    this.castMp4,
    this.shaders = const AnimeShaderAssets(),
  });

  final AnimePlayerArgs args;
  final AnimeWorkspacePort workspace;
  final AnimeService? service;
  final DisplayOrientationPort? displayOrientation;
  final CinemaEngine Function(CinemaEngineKind) createEngine;
  final CinemaEngineKind? initialEngine;
  final Future<void> Function(bool)? setAwake;
  final Duration Function()? now;
  final AnimeDanDanSearch? searchDanDan;
  final AnimeDanDanMatch? matchDanDan;
  final Stream<AnimePlayerSourceBatch> Function()? loadSources;
  final Stream<AnimePlayerSourceBatch> Function(String id)? retrySource;
  final bool Function()? autoNextAllowed, danmakuAutoAllowed;
  final AnimeSyncplayOpen? openSyncplay;
  final AnimeSyncPlayShare? invitation;
  final Future<void> Function(AnimeWatchProgress progress)? onCompleted;
  final bool Function()? canSave;
  final Future<void> Function()? publishAnimeWidget;
  final Future<bool> Function(Uint8List)? savePng;
  // 本地文件由宿主按平台授予只读权限，在线媒体仅在用户选择外播时附带上游地址。
  final AnimeCastPort? cast;
  final Future<AnimePlayerMedia> Function(String path)? offlineHls, castMp4;
  final AnimeShaderAssets shaders;

  AnimeSyncLock get _history => _progressQueues[workspace] ??= AnimeSyncLock();

  /// 详情、历史与下载入口可在此返回后刷新。等转场、进度和偏好写入完成，避免读到上一节拍。
  Future<void> push(BuildContext context, {void Function(Route<Object?>)? trackRoute}) async {
    final owner = service;
    final generation = owner?.dataGeneration;
    final route = CampusPageRoute<_PlayerExit>(name: 'AnimePlayerPage', builder: (_) => this);
    trackRoute?.call(route);
    // 整棵导航树被替换时没有 pop 回执，转场路由仍会在销毁时完成。
    unawaited(Navigator.of(context).push(route));
    final destination = await route.completed;
    await _history.synchronized(() async {});
    if (owner == null || destination == null) return;
    // 先把这次启动还给 AnimeService，等互斥解除和历史刷新结束，详情才允许再次播放。
    final finished = owner.cancelPlayback;
    unawaited(
      finishAnimePlayer('after_playback', () async {
        await finished;
        if (!context.mounted || generation != owner.dataGeneration || ModalRoute.isCurrentOf(context) == false) return;
        if (destination == _PlayerExit.detail) {
          await openAnimeDetailAfterPlayback(context, owner, args.subject);
        } else {
          await AnimeRoutes.sources(context, owner, args.subject, target: args.episode);
        }
      }),
    );
  }

  @override
  State<AnimePlayerPage> createState() => _AnimePlayerPageState();
}

String _label(AnimeEpisode episode) {
  if (episode.titleCn.trim().isNotEmpty) return episode.titleCn;
  if (episode.title.trim().isNotEmpty) return episode.title;
  final number = episode.episodeNumber;
  return '第 ${number == number.truncate() ? number.toInt() : number} 集';
}

class _AnimePlayerPageState extends State<AnimePlayerPage> {
  AnimePlayerArgs get args => widget.args;
  String get _title => args.subject.displayTitle;
  late AnimePlayerSource? _source = args.current;
  late AnimeEpisode _episode = args.episode;
  late CinemaEngineKind _kind = cinemaEngineOf(widget.initialEngine?.name);
  AnimePlaybackSession? _current, _candidate;
  late final _room = AnimeSyncplayController(
    open: widget.openSyncplay,
    title: _title,
    aliases: [args.subject.title, ...args.subject.aliases],
    episode: _episode,
    state: () => _current?.engine.state ?? const CinemaEngineState(),
    seek: _seek,
    setPlaying: _play,
    setRate: (rate) => _rate(rate, fromRoom: true),
    buffering: () => _current?.buffering ?? false,
  );
  final _wakeLock = AnimeSyncLock();
  late final CinemaSaveSchedule _saves;
  late final AppLifecycleListener _lifecycle;
  DisplayLease? _lease;
  bool _rotationLocked = true;
  final _gestures = ValueNotifier<AnimePlayerGestures>(defaultAnimeGestures);
  Timer? _castTimer;
  StreamSubscription<void>? _castFailures;
  StreamSubscription<bool>? _castChanges;
  bool _casting = false;
  late final _sleep = AnimePlayerSleepTimer(_sleepNow, () {
    if (_alive) setState(() {});
  });
  final _stageKey = GlobalKey();
  final _pages = PageController();
  AnimePlayerTab _tab = AnimePlayerTab.episodes;
  AnimePlayerTab? _drawer;
  bool _expanded = false, _mirrored = false;
  bool _savingDefault = false;
  bool? _autoNextOverride;
  bool? _filterHlsAdsOverride;
  bool get _autoNext => _autoNextOverride ?? _current?.settings.readDefault(AnimeDefault.autoNext) ?? false;
  AnimePlayerSource? _switching;
  bool _cancelled = false;
  late List<AnimePlayerSource> _sources = args.sources;
  bool get _online => args.offline == null;
  bool get _incognito => _current?.settings.incognito ?? widget.service?.settings.incognito ?? true;
  final _knownWatched = <(String, String)>{};
  CinemaFit _fit = CinemaFit.automatic;
  final _activePreset = ValueNotifier(AnimeShaderPreset.off);
  AnimeShaderPreset get _preset => _activePreset.value;
  set _preset(AnimeShaderPreset value) => _activePreset.value = value;
  bool _sleepExpired = false;
  int _backgroundGeneration = 0;
  bool get _canPlay => _foreground && !_sleepExpired;
  bool _canResume(int generation) => _canPlay && generation == _backgroundGeneration;
  AnimePlaybackSession? _applying;
  bool _brokenShader = false;
  VoidCallback? _stopWaitingForResolution;
  bool _awake = false, _fullscreen = false, _opening = false, _foreground = true, _leaving = false;
  String? _error;
  Duration? _compareDuration;
  Duration _comparePosition = Duration.zero;
  AnimePlayerSource? _undoSource;
  bool _wasPlaying = false;
  bool get _alive => mounted && !_leaving;
  bool get _available => _alive && !_opening && _current != null && _error == null;
  List<AnimeEpisode> get _episodes => _source?.episodes ?? [_episode];
  int get _index => _episodes.indexWhere((e) => e.episodeId == _episode.episodeId && e.seasonId == _episode.seasonId);
  AnimeEpisode? get _nextEpisode {
    final index = _index;
    return index >= 0 && index + 1 < _episodes.length ? _episodes[index + 1] : null;
  }

  // [人工决策-2026-12-24 17:20:00] 不区分脚本、网页和直链，倒数和实际连播都复核来源与离线成品。
  bool _canContinue(AnimePlayerSource? source, AnimeEpisode episode) =>
      source?.canAutoPlayEpisode(episode) == true && args.canAutoContinue(_episode, episode);

  @override
  void initState() {
    super.initState();
    _saves = CinemaSaveSchedule(_save);
    if (widget.cast case final cast? when cast.syncPlayback) {
      _castFailures = cast.failures.listen((_) {
        if (mounted && !_leaving) showCampusToast(context, '设备无法播放，请检查投屏连接');
      });
      _castChanges = cast.casting.listen((active) {
        _casting = active;
        if (!active && _current != null) {
          unawaited(finishAnimePlayer('cast_release', _current!.input.releaseCast));
        }
        for (final engine in [_current?.engine, _candidate?.engine].whereType<AnimeOhosMediaEngine>()) {
          unawaited(_action(() => engine.muteForCast(active || engine == _candidate?.engine && _switching != null)));
        }
      });
      _castTimer = Timer.periodic(const Duration(seconds: 5), (_) {
        if (_available && _current!.playing) _syncCast();
      });
    }
    _lifecycle = AppLifecycleListener(
      onPause: _background,
      onHide: _background,
      onResume: () {
        _foreground = true;
        if (_available && _canPlay) {
          unawaited(_room.resume(_episode));
          if (_current!.duration > Duration.zero) _offerInvitation(_current!);
        }
        _syncAwake();
      },
    );
    unawaited(_open(_source, _episode));
  }

  void _background() {
    if (!_foreground) return;
    _foreground = false;
    _backgroundGeneration++;
    _room.suspend();
    _syncAwake();
    unawaited(_saves.now());
    // 播放回执可能仍在途。当前会话总是排队暂停，轮到命令执行时再读内核状态。
    if (_current case final session?) unawaited(_action(() => session.setPlaying(false)));
    _pauseCandidate();
    _syncCast();
  }

  void _pauseCandidate() {
    // 等待画面或恢复字幕时，候选的媒体时钟可能还未启动，直接检查内核。
    if (_candidate case final next? when next.engine.state.playing) {
      unawaited(_action(() => next.setPlaying(false)));
    }
  }

  void _syncAwake() {
    final awake = _alive && _canPlay && (_opening || _error == null && _current?.playing == true);
    if (_awake == awake) return;
    _awake = awake;
    final set = widget.setAwake;
    unawaited(
      _wakeLock.synchronized(
        () => finishAnimePlayer('wakelock', () => set?.call(awake) ?? WakelockPlus.toggle(enable: awake)),
      ),
    );
  }

  Future<void> _fullscreenMode(bool on) async {
    if (!_alive || on == _fullscreen) return;
    setState(() {
      _fullscreen = on;
      _rotationLocked = true;
    });
    DisplayLease? acquired;
    try {
      if (on) {
        final state = _current?.engine.state;
        final portrait = (state?.height ?? 0) > (state?.width ?? 0);
        acquired = _lease = widget.displayOrientation?.acquire(
          this,
          portrait ? DisplayOrientationRequest.portraitLocked : DisplayOrientationRequest.landscape,
          DisplayUiChrome.immersiveSticky,
        );
        await acquired?.ready;
      } else {
        final lease = _lease;
        _lease = null;
        await lease?.release();
      }
    } catch (error, stack) {
      logAnimePlayer('fullscreen', error, stack);
      if (on && mounted && _lease == acquired) {
        _lease = null;
        setState(() => _fullscreen = false);
        showCampusToast(context, '无法切换全屏');
      }
    }
  }

  Future<void> _lockRotation(bool lock) async {
    final port = widget.displayOrientation;
    final previous = _lease;
    if (!_alive || !_fullscreen || port == null || previous == null || lock == _rotationLocked) return;
    final portrait = MediaQuery.orientationOf(context) == Orientation.portrait;
    final direction = !lock
        ? DisplayOrientationRequest.free
        : portrait
        ? DisplayOrientationRequest.portraitLocked
        : DisplayOrientationRequest.landscape;
    // 新方向应用成功才交回旧租约，失败仍由原租约维持全屏，期间退场则都交回。
    final next = port.acquire(this, direction, DisplayUiChrome.immersiveSticky);
    try {
      await next.ready;
      if (!_alive || !_fullscreen || previous != _lease) return;
      setState(() {
        _lease = next;
        _rotationLocked = lock;
      });
    } finally {
      await (next == _lease ? previous : next).release();
    }
  }

  Future<Duration> _resume(AnimeEpisode episode, AnimeSettings settings) async {
    if (!settings.incognito) {
      final progress = await widget.workspace.loadProgress(episode.subjectId, episode.episodeId);
      if (progress == null || progress.seasonId != null && progress.seasonId != episode.seasonId) return Duration.zero;
      if (progress.completed) _knownWatched.add((episode.seasonId, episode.episodeId));
      if (!progress.playbackCompleted && progress.positionMs > 0) {
        _compareDuration = Duration(
          milliseconds: progress.cutDurationMs > 0 ? progress.cutDurationMs : progress.durationMs,
        );
        return Duration(milliseconds: progress.positionMs);
      }
    }
    return Duration.zero;
  }

  // 在切换前截取原线路的单条记录，异步等待时不再读可变的当前集。
  (AnimePlayerInput, int, int)? _lastSave;
  final _completed = <String>{};
  bool _widgetDirty = false;

  // 定时写只记脏标记。暂停、切集或退到后台时才让桌面回读最近一次成功写入。
  void _publishProgress(AnimePlaybackSession session, Future<void> Function()? publish) {
    if (!_widgetDirty || publish == null || _foreground && !_opening && !_leaving && session.playing) return;
    _widgetDirty = false;
    unawaited(finishAnimePlayer('publish_widget', publish));
  }

  Future<void> _save({bool seek = false}) async {
    final session = _current;
    if (session == null || session.settings.incognito) return;
    final input = session.input, episode = input.episode;
    final duration = math.max(0, session.duration.inMilliseconds);
    final elapsed = math.max(0, session.position.inMilliseconds);
    final position = duration > 0 ? math.min(elapsed, duration) : elapsed;
    final key = (input, position, duration);
    final publish = widget.publishAnimeWidget;
    if (_lastSave == key) {
      _publishProgress(session, publish);
      return;
    }
    if (!seek && position <= 0 && _lastSave?.$1 != input) return;
    _lastSave = key;
    final finished = AnimeWatchProgress.isCompleted(positionMs: position, durationMs: duration);
    final next = finished ? _nextEpisode : null;
    final record = AnimeWatchProgress(
      subjectId: episode.subjectId,
      subject: args.subject,
      episodeId: episode.episodeId,
      seasonId: episode.seasonId,
      sourceId: input.sourceId,
      roadKey: input.roadKey,
      sourceDigest: input.source?.sourceDigest ?? input.download?.sourceDigest,
      sourceRef: input.source?.sourceRef,
      episodeNumber: episode.episodeNumber,
      episodeTitle: _label(episode),
      positionMs: position,
      durationMs: duration,
      cutDurationMs: duration,
      completed: finished,
      nextEpisode:
          next != null &&
              next.seasonId == episode.seasonId &&
              args.canAutoContinue(episode, next) &&
              args.downloadFor(next)?.isCurrent?.call() != false &&
              (input.download == null || args.downloadFor(next)?.roadKey == input.roadKey)
          ? next
          : null,
      updatedAt: DateTime.now().toUtc(),
    );
    final workspace = widget.workspace;
    final completed = widget.onCompleted;
    final canSave = widget.canSave;
    try {
      await widget._history.synchronized(() async {
        if (canSave?.call() != false) await workspace.saveProgress(record);
      });
      if (canSave?.call() == false) return;
      _widgetDirty = true;
      _publishProgress(session, publish);
      if (record.completed && _alive && _knownWatched.add((episode.seasonId, episode.episodeId))) setState(() {});
      if (record.completed && completed != null && _completed.add(record.episodeId)) {
        unawaited(finishAnimePlayer('track_episode', () => completed(record)));
      }
    } catch (error, stack) {
      if (_lastSave == key) _lastSave = null;
      logAnimePlayer('save_progress', error, stack);
      if (mounted && !_leaving) showCampusToast(context, '播放进度未保存');
    }
  }

  void _changed(AnimePlaybackSession session) {
    if (!_alive || session != _current) return;
    // 播放命令超时后，原生仍可能迟报起播。只在状态从暂停转为播放时补停，
    // 同一状态的重复回调、缓冲更新和暂停失败都不触发重试。
    if (!_canPlay && !_wasPlaying && session.playing) {
      unawaited(_action(() => session.setPlaying(false)));
    }
    if (!_opening && _wasPlaying && !session.playing) unawaited(_saves.now());
    _wasPlaying = session.playing;
    if (_opening) return;
    if (session.failed) {
      _error = AnimePlayerDiagnostics.failure(session.input.lastRequest);
      session.recordRoute(false);
      _room.suspend();
    } else {
      _checkDuration(session);
      _room.syncBuffering();
    }
    _syncAwake();
    _syncCast();
    setState(() {});
  }

  bool _offeredInvitation = false;

  void _offerInvitation(AnimePlaybackSession session) {
    final card = widget.invitation;
    if (widget.openSyncplay == null ||
        _offeredInvitation ||
        card == null ||
        !card.matchesEpisode(args.subject, _episode)) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_available ||
          !_canPlay ||
          _current != session ||
          _offeredInvitation ||
          ModalRoute.isCurrentOf(context) != true) {
        return;
      }
      _offeredInvitation = true;
      unawaited(_room.show(context, invitation: card));
    });
  }

  Duration? _announced;
  void _checkDuration(AnimePlaybackSession session) {
    final duration = session.duration;
    if (duration <= Duration.zero || _announced == duration) return;
    _announced = duration;
    if (_canPlay) unawaited(_room.resume(_episode));
    _offerInvitation(session);
    final previous = _compareDuration;
    final diff = cinemaCutDiffers(previous ?? Duration.zero, duration);
    final undo = _undoSource;
    _compareDuration = null;
    _undoSource = null;
    if (diff != null && previous != null && previous > Duration.zero) {
      final target = Duration(
        milliseconds: (_comparePosition.inMilliseconds * duration.inMilliseconds / previous.inMilliseconds).round(),
      );
      showCampusToast(
        context,
        '这个番源可能是别的剪辑，已按秒数续播',
        action: '按比例',
        onAction: () {
          if (_available && session == _current && _room.canSeek) unawaited(_action(() => _seek(target)));
        },
      );
    } else if (undo != null) {
      showCampusToast(
        context,
        '已切换至${_source!.name}',
        action: '撤销',
        onAction: () {
          if (_available && session == _current) unawaited(_switch(undo));
        },
      );
    }
  }

  void _cancelSwitch() {
    if (!_opening || _cancelled || _current != null && _switching == null) return;
    _cancelled = true;
    // close 会唤醒 prepare，同时释放已到手的租约，迟到的租约在 resolve 内归还。
    final pending = _candidate;
    if (pending != null) unawaited(pending.close());
  }

  Future<void> _open(
    AnimePlayerSource? source,
    AnimeEpisode episode, {
    CinemaEngineKind? kind,
    bool automatic = false,
    bool autoNext = false,
    bool reload = false,
  }) async {
    if (!_alive || _opening) return;
    final generation = _backgroundGeneration;
    final old = _current;
    final changeEngine = kind != null && old != null && !old.failed;
    final same =
        old != null &&
        episode.episodeId == old.input.episode.episodeId &&
        episode.seasonId == old.input.episode.seasonId;
    // 同集换源双路交接。切集和更换内核沿用暂停旧会话的行为。
    final switching = same && source != null && source != _source && !changeEngine && !old.failed;
    _switching = _online && source != _source && !changeEngine ? source : null;
    _cancelled = false;
    void checkSwitch() {
      if (_cancelled) throw const _SwitchCancelled();
    }

    final wasPlaying = old?.playing ?? false;
    final resume = !same || reload || old.failed || wasPlaying;
    final input = changeEngine
        ? old.input
        : AnimePlayerInput(
            args.offline == null ? source : null,
            episode,
            args.downloadFor(episode),
            autoNext: autoNext,
          );
    _opening = true;
    _room.suspend();
    _syncAwake();
    setState(() {});
    campusLog('[AnimePlayer] action=open offline=${args.offline != null} switching=${old != null}');
    AnimePlaybackSession? pending;
    try {
      if (old != null) {
        if (!switching && old.playing) await old.setPlaying(false);
        if (!_alive) return;
        if (!switching) _syncCast();
        await Future.wait<void>([_saves.now(), old.comments.flushSettings(), widget._history.synchronized(() async {})]);
        if (!_alive) return;
      }
      checkSwitch();
      final settings = await widget.workspace.loadSettings();
      if (!_alive) return;
      checkSwitch();
      if (old == null) {
        if (widget.initialEngine == null) {
          _kind = animePlaybackEngine(settings.readDefault(AnimeDefault.playbackEngine));
        }
        _fit = CinemaFit.values[settings.readDefault(AnimeDefault.videoFit)];
        _gestures.value = (
          holdSpeed: settings.readDefault(AnimeDefault.holdSpeed),
          doubleTapPlayback: settings.readDefault(AnimeDefault.doubleTapPlayback),
          volumeOnLeft: settings.readDefault(AnimeDefault.volumeOnLeft),
        );
      }
      _compareDuration = same ? old.duration : null;
      final target = same ? old.position : (old == null ? args.start : null) ?? await _resume(episode, settings);
      if (!_alive) return;
      checkSwitch();
      // 保存上一集、读取续播位置时用户可能已离开或关闭自动联网。
      if (autoNext &&
          (!_canResume(generation) ||
              !settings.readDefault(AnimeDefault.autoNext) ||
              widget.autoNextAllowed?.call() == false ||
              !_canContinue(source, episode))) {
        throw StateError('连播已取消');
      }
      final selected = kind ?? _kind;
      AnimePlaybackSession makeCandidate() {
        late final AnimePlaybackSession next;
        next = AnimePlaybackSession(
          input: input,
          engine: widget.createEngine(selected),
          settings: settings,
          workspace: widget.workspace,
          now: widget.now,
          onState: () => _changed(next),
          onEnded: () {
            if (!_alive || _current != next) return;
            _sleep.episodeEnded();
            unawaited(_saves.now());
          },
          onFailure: () => _changed(next),
          onSeek: (target) async {
            if (!_room.canSeek || !_available || _current != next) throw StateError('当前不能自主跳转');
            try {
              await _seek(target);
            } catch (_) {
              if (mounted) showCampusToast(context, '跳转失败');
              rethrow;
            }
          },
          onShaderError: () => _shaderFailure(next),
          searchDanDan: widget.searchDanDan,
          matchDanDan: widget.matchDanDan,
          danmakuAutoAllowed: () => _alive && _foreground && (widget.danmakuAutoAllowed?.call() ?? true),
          sendChat: widget.openSyncplay == null ? null : _room.sendChat,
        );
        next.comments.canSave = widget.canSave;
        return next;
      }

      late AnimePlaybackSession next;
      while (true) {
        next = makeCandidate();
        _candidate = pending = next;
        // 换源准备中的候选内核也会在播放前静音，旧投屏断开时再按新状态恢复。
        if ((_casting || switching) && next.engine is AnimeOhosMediaEngine) {
          await (next.engine as AnimeOhosMediaEngine).muteForCast(true);
          if (!_alive) return;
        }
        checkSwitch();
        // mpv 的 VideoController 在下一帧后初始化，旧画面静止时也要调度这一帧。
        setState(() {});
        if (!_foreground && source != null && !changeEngine) throw StateError('已退到后台');
        await next.prepare(input.resolve(widget.offlineHls), const Duration(seconds: 65));
        if (!_alive) return;
        checkSwitch();
        // 系统内核会在 open 中开始播放，先将候选静音。鸿蒙在 create 前由 muteForCast 记住静音请求。
        if (switching && next.engine is! AnimeOhosMediaEngine) {
          await next.prepare(next.engine.setVolume(0), const Duration(seconds: 5));
          if (!_alive) return;
          checkSwitch();
        }
        final start = switching ? old.position : target;
        _comparePosition = start;
        try {
          await next.prepare(
            next.open(
              start.isNegative ? Duration.zero : start,
              play: () => resume && _canResume(generation),
              rate: old?.engine.state.rate ?? settings.readDefault(AnimeDefault.playbackSpeed),
              volume: switching ? 0 : old?.engine.state.volume ?? 100,
            ),
            const Duration(seconds: 45),
          );
          break;
        } catch (_) {
          // [人工决策-2026-12-24 17:20:00] 系统内核不能靠无后缀路径推断 HLS，按实际响应重建同种内核。
          if (!_alive || _cancelled || !_canResume(generation) || !input.useDetectedPlaylist()) rethrow;
          _candidate = pending = null;
          unawaited(next.close(release: false));
        }
      }
      if (!_alive) return;
      checkSwitch();
      if (same) {
        next.comments.inheritFrom(old.comments);
        try {
          await next.prepare(next.subtitles.restoreFrom(old.subtitles), const Duration(seconds: 5));
        } catch (error, stack) {
          if (next.failed || _cancelled) rethrow;
          logAnimePlayer('restore_subtitle', error, stack);
          if (mounted) showCampusToast(context, '未能恢复上一条字幕轨');
        }
        if (!_alive) return;
      }
      checkSwitch();
      if (switching) {
        // 到达这里已有真实首帧。等待期间旧线路继续走时，明显落后才补一次校准。
        if ((next.position - old.position).abs() > const Duration(seconds: 1)) {
          await next.prepare(next.seek(old.position), const Duration(seconds: 5));
          if (!_alive) return;
          checkSwitch();
        }
        _comparePosition = old.position;
        if (old.playing) await next.prepare(old.setPlaying(false), const Duration(seconds: 5));
        if (!_alive) return;
        checkSwitch();
        if (next.engine case final AnimeOhosMediaEngine engine) await engine.muteForCast(_casting);
        await next.prepare(next.engine.setVolume(old.engine.state.volume), const Duration(seconds: 5));
        if (!_alive) return;
        checkSwitch();
      }
      if (!_canResume(generation)) await next.setPlaying(false);
      if (!_alive) return;
      checkSwitch();
      next.activate(() => showCampusToast(context, input.download == null ? '未能读取线路字幕' : '未能读取离线字幕'));
      _current = next;
      _candidate = null;
      _kind = selected;
      _source = source;
      _episode = episode;
      _switching = null;
      if (!same && _sleep.atEnd) _sleep.cancel();
      _autoNextOverride = null;
      _filterHlsAdsOverride = null;
      _opening = false;
      _error = null;
      _announced = null;
      _undoSource = automatic ? old?.input.source : null;
      _syncCast();
      _wasPlaying = next.playing;
      _syncAwake();
      _checkDuration(next);
      _restoreEnhancement(next);
      setState(() {});
      if (old != null) unawaited(old.close(release: !changeEngine));
      if (kind != null) {
        await _saveDefault(AnimeDefault.playbackEngine, selected.index);
        if (!_alive || _current != next) return;
      }
      // 交接成功才记住来源。跟进度共用串行队列，避免前一次切换晚写覆盖新绑定。
      if (source?.onFirstFrame case final confirm? when !changeEngine && !settings.incognito) {
        final canSave = widget.canSave;
        await finishAnimePlayer(
          'confirm_source',
          () => widget._history.synchronized(() async {
            if (canSave?.call() != false) await confirm();
          }),
        );
      }
      campusLog('[AnimePlayer] action=opened engine=${selected.name}');
    } catch (error, stack) {
      if (!mounted || _leaving) return;
      if (!_cancelled) {
        logAnimePlayer('open', error, stack);
        pending?.recordRoute(false);
      }
      _switching = null;
      _candidate = null;
      _opening = false;
      _compareDuration = null;
      if (pending != null) {
        unawaited(pending.close(release: !changeEngine));
      } else if (!changeEngine) {
        unawaited(finishAnimePlayer('release_candidate', input.release));
      }
      if (old != null && !old.failed) {
        if (_canPlay) unawaited(_room.resume(old.input.episode));
        if (wasPlaying) unawaited(_action(() => _resumePlaying(old, generation)));
        if (!_cancelled) showCampusToast(context, '切换失败，已保留原视频');
      } else {
        _error = _cancelled && old == null
            ? '已停止打开'
            : _online
            ? AnimePlayerDiagnostics.failure(input.lastRequest)
            : '离线文件不完整';
      }
      _syncAwake();
      setState(() {});
    }
  }

  Future<void> _action(Future<void> Function() operation) async {
    try {
      await operation();
    } catch (error, stack) {
      logAnimePlayer('control', error, stack);
      if (mounted && !_leaving) showCampusToast(context, '操作失败，请重试');
    }
  }

  Future<void> _seek(Duration target) async {
    if (!_available) return;
    final session = _current!;
    await session.seek(target);
    if (!_available || session != _current) return;
    _syncCast();
    await _save(seek: true);
    if (_available && session == _current) await _room.updatePlayback(doSeek: true);
  }

  Future<void> _resumePlaying(AnimePlaybackSession session, int generation) =>
      session.setPlaying(true, canPlay: () => _available && session == _current && _canResume(generation));

  Future<void> _play(bool play) async {
    if (!_available || play && !_canPlay) return;
    final generation = _backgroundGeneration;
    final session = _current!;
    await (play ? _resumePlaying(session, generation) : session.setPlaying(false));
    if (_available && session == _current && generation == _backgroundGeneration) await _room.updatePlayback();
  }

  Future<void> _rate(double rate, {bool fromRoom = false, bool remember = false}) async {
    if (!_available) return;
    final session = _current!;
    await session.setRate(rate);
    if (!_alive || session != _current || session.failed) return;
    // 手选倍速的内核回执可能与换集交叠。此时仍应记住选择，但不再向房间广播旧集状态。
    if (_available) _syncCast();
    await Future.wait<void>([
      if (_available && !fromRoom) _room.updatePlayback(rateChanged: true),
      if (remember) _saveDefault(AnimeDefault.playbackSpeed, rate),
    ]);
  }

  Future<void> _editDanmaku(AnimePlaybackSession session) async {
    // 编辑弹幕不向整个房间广播暂停，原先暂停或后台中的视频也不自动恢复。
    final generation = _backgroundGeneration;
    final pause = session.playing && !_room.connected && session.comments.controller.config.pauseOnEdit;
    if (pause) await session.setPlaying(false);
    if (!mounted || !_available || _current != session) return;
    try {
      await session.comments.show(context);
    } finally {
      if (pause) await _resumePlaying(session, generation);
    }
  }

  void _invalidateSource(String id) {
    if (!_alive) return;
    setState(
      () => _sources = [
        for (final source in _sources)
          if (source == _source || source.sourceId != id) source,
      ],
    );
  }

  void _discovered(List<AnimePlayerSource> roads) {
    if (!_alive) return;
    final unique = {
      for (final road in [..._sources, ...roads, ?_source]) (road.sourceId, road.roadKey): road,
    };
    setState(() => _sources = unique.values.toList(growable: false));
  }

  Future<bool> _switch(AnimePlayerSource source, {bool automatic = false}) async {
    if (!_alive || _opening || !_foreground || !_online) return false;
    final match = source.episodes
        .where(
          (e) =>
              e.episodeId == _episode.episodeId && e.seasonId == _episode.seasonId && e.subjectId == _episode.subjectId,
        )
        .firstOrNull;
    if (match == null) return false;
    await _open(source, match, automatic: automatic);
    return _alive && _source == source && _error == null;
  }

  void _pick(AnimePlayerSource source, AnimeEpisode episode) {
    if (!_alive || _opening || !_foreground || ModalRoute.isCurrentOf(context) != true) return;
    _sleepExpired = false;
    unawaited(_open(source, episode));
  }

  Future<bool> _setFilterHlsAds(bool value) async {
    if (!_alive || _opening) return false;
    AnimeSettings change(AnimeSettings settings) => settings.copyWith(filterHlsAds: value);
    if (widget.service case final service?) {
      if (!await service.updateSettings(change)) return false;
    } else {
      await updateAnimePlayerSettings(widget.workspace, change);
    }
    if (_alive) setState(() => _filterHlsAdsOverride = value);
    return true;
  }

  Future<bool> _saveDefault<T extends Object>(AnimeDefault<T> key, T value) async {
    if (!_alive) return false;
    final service = widget.service;
    final canSave = widget.canSave;
    final workspace = widget.workspace;
    try {
      final saved = await widget._history.synchronized(() async {
        if (canSave?.call() == false) return false;
        if (service != null && service.ports.defaults != null) {
          return service.saveDefault(key, value, canSave: canSave);
        }
        await updateAnimePlayerSettings(workspace, (s) {
          if (canSave?.call() == false) throw StateError('播放工作区已切换');
          return s.withDefault(key, value);
        });
        return true;
      });
      if (saved) return true;
    } catch (error, stack) {
      logAnimePlayer('save_${key.name}', error, stack);
    }
    if (mounted && !_leaving) showCampusToast(context, key == AnimeDefault.autoNext ? '连播设置未保存' : '播放设置未保存');
    return false;
  }

  Future<bool> _setAutoNext(bool value) async {
    if (_savingDefault || _opening || !_alive) return false;
    _savingDefault = true;
    try {
      if (!await _saveDefault(AnimeDefault.autoNext, value)) return false;
      if (_alive) setState(() => _autoNextOverride = value);
      return true;
    } finally {
      _savingDefault = false;
    }
  }

  void _setFit(CinemaFit fit) {
    if (!_available || _fit == fit) return;
    setState(() => _fit = fit);
    unawaited(_saveDefault(AnimeDefault.videoFit, fit.index));
  }

  Future<void> _setGestures(AnimePlayerGestures next) async {
    if (!_available) return;
    final previous = _gestures.value;
    final bool saved;
    if (next.holdSpeed != previous.holdSpeed) {
      saved = await _saveDefault(AnimeDefault.holdSpeed, next.holdSpeed);
    } else if (next.doubleTapPlayback != previous.doubleTapPlayback) {
      saved = await _saveDefault(AnimeDefault.doubleTapPlayback, next.doubleTapPlayback);
    } else {
      saved = await _saveDefault(AnimeDefault.volumeOnLeft, next.volumeOnLeft);
    }
    if (saved && _alive) _gestures.value = next;
  }

  void _sleepNow() {
    if (!_alive) return;
    setState(() => _sleepExpired = true);
    _room.suspend();
    _syncAwake();
    _pauseCandidate();
    unawaited(
      _action(() async {
        await _current?.setPlaying(false);
        if (mounted && !_leaving) showCampusToast(context, '定时已到，播放已暂停');
      }),
    );
  }

  void _sleepFor(Duration? interval) {
    if (!_alive) return;
    _sleep.start(interval);
    showCampusToast(context, interval == null ? '已取消定时' : '${interval.inMinutes} 分钟后暂停播放');
  }

  void _sleepAtEnd() {
    if (!_alive) return;
    _sleep.afterEpisode();
    showCampusToast(context, '播完本集后暂停');
  }

  void _restoreEnhancement(AnimePlaybackSession session) {
    _stopWaitingForResolution?.call();
    _stopWaitingForResolution = null;
    _preset = AnimeShaderPreset.off;
    final engine = session.engine;
    if (engine is AnimeOhosMediaEngine) {
      // 支持状态可能比首帧晚。每次交接只自动申请一次，之后由系统回报实际档位。
      if (!session.settings.readDefault(AnimeDefault.systemSuperResolution)) return;
      void enable() {
        if (!_alive || session != _current || !engine.resolution.value.supported) return;
        _stopWaitingForResolution?.call();
        _stopWaitingForResolution = null;
        if (!engine.resolution.value.enabled) {
          unawaited(_action(() => session.command(() => engine.setSuperResolution(true))));
        }
      }

      engine.resolution.addListener(enable);
      _stopWaitingForResolution = () => engine.resolution.removeListener(enable);
      enable();
    } else if (engine.kind == CinemaEngineKind.mpv && engine.capabilities.shaders) {
      final preset = AnimeShaderPreset.values[session.settings.readDefault(AnimeDefault.shaderPreset)];
      if (preset != AnimeShaderPreset.off) unawaited(_apply(preset));
    }
  }

  Future<bool> _apply(AnimeShaderPreset preset, {bool remember = false}) async {
    final session = _current;
    if (session == null || _applying == session || !_available) return false;
    _applying = session;
    _brokenShader = false;
    try {
      var ok = await widget.shaders.apply(session.engine, preset);
      if (!mounted || _leaving || session != _current) return false;
      if (_brokenShader && ok && preset != AnimeShaderPreset.off) {
        await widget.shaders.apply(session.engine, AnimeShaderPreset.off);
        ok = false;
      }
      if (!mounted || _leaving || session != _current) return false;
      _preset = ok ? preset : AnimeShaderPreset.off;
      if (!ok) {
        showCampusToast(context, 'Anime4K 加载失败，已关闭增强');
        return false;
      }
    } finally {
      if (_applying == session) _applying = null;
    }
    if (remember) await _saveDefault(AnimeDefault.shaderPreset, preset.index);
    return true;
  }

  void _shaderFailure(AnimePlaybackSession session) {
    if (!_alive || session != _current) return;
    if (_applying == session) {
      _brokenShader = true;
    } else if (_preset != AnimeShaderPreset.off) {
      _preset = AnimeShaderPreset.off;
      unawaited(_apply(AnimeShaderPreset.off));
      showCampusToast(context, 'Anime4K 加载失败，已关闭增强');
    }
  }

  AnimeCastMedia _castMedia(AnimePlaybackSession session, {AnimeExternalPlayer? target}) {
    final input = session.input;
    final picker = target != null;
    if (!input.canCast) throw StateError('该媒体仅可在本机播放');
    final title = session.settings.incognito ? '动漫' : _title;
    final episode = input.episode;
    final key = [episode.subjectId, episode.episodeId, input.sourceId, input.roadKey];
    return AnimeCastMedia(
      assetId: sha256.convert(utf8.encode(jsonEncode(key))).toString(),
      title: title,
      subtitle: session.settings.incognito ? '' : _label(episode),
      url: input.url?.toString() ?? input.download!.path,
      player: target ?? AnimeExternalPlayer.system,
      isCurrent: picker ? () => _available && _foreground && session == _current && input.canCast : null,
      remoteUrl: picker ? input.remoteUrl : null,
      headers: picker ? input.externalHeaders : const {},
      mediaUri: picker ? input.castUri?.toString() : null,
      duration: session.duration,
      position: session.position,
      playing: session.playing && _foreground,
      rate: session.engine.state.rate,
    );
  }

  // 慢设备上只保留一次待刷新，按实际播放状态补齐最新一帧。
  bool _publishing = false, _dirty = false;
  void _syncCast() {
    final cast = widget.cast;
    if (!_alive || _current?.input.canCast != true || cast == null || !cast.syncPlayback) return;
    if (_publishing) {
      _dirty = true;
      return;
    }
    _publishing = true;
    unawaited(
      finishAnimePlayer('cast_update', () async {
        try {
          await cast.updatePlayback(_castMedia(_current!));
        } finally {
          _publishing = false;
          if (_dirty) {
            _dirty = false;
            _syncCast();
          }
        }
      }),
    );
  }

  Future<void> _external(AnimePlaybackSession session) async {
    final input = session.input;
    // [人工决策-2026-12-24 17:20:00] 点外播直接打开系统选择器，保留会话和撤权检查。
    if (!input.canCast || !_foreground || !_available || session != _current) return;
    var target = AnimeExternalPlayer.system;
    if (campusIsIos) {
      final selected = await showCampusSheet<AnimeExternalPlayer>(
        context: context,
        builder: (context) => CampusSheetPanel(
          child: ListView(
            shrinkWrap: true,
            children: [
              for (final (player, label) in const [
                (AnimeExternalPlayer.system, 'AirPlay'),
                (AnimeExternalPlayer.vlc, 'VLC'),
                (AnimeExternalPlayer.infuse, 'Infuse'),
                (AnimeExternalPlayer.senPlayer, 'SenPlayer'),
                (AnimeExternalPlayer.nPlayer, 'nPlayer'),
              ])
                ListTile(
                  leading: CampusIcon(player == AnimeExternalPlayer.system ? CampusIcons.video : CampusIcons.open),
                  title: Text(label),
                  onTap: () => Navigator.pop(context, player),
                ),
            ],
          ),
        ),
      );
      if (selected == null || !input.canCast || !_foreground || !_available || session != _current) return;
      target = selected;
    }
    if (!campusIsIos || target != AnimeExternalPlayer.system) await input.prepareCast(widget.castMp4);
    if (!input.canCast || !_foreground || !_available || session != _current) {
      await input.releaseCast();
      return;
    }
    final result = await widget.cast!.open(_castMedia(session, target: target));
    if (result != AnimeCastResult.opened && result != AnimeCastResult.external) await input.releaseCast();
    if (!mounted || _leaving || session != _current) return;
    switch (result) {
      case AnimeCastResult.opened:
        break;
      case AnimeCastResult.external:
        if (session.playing) await _play(false);
      case AnimeCastResult.unsupported:
        showCampusToast(context, '当前设备不支持投屏或外播');
      case AnimeCastResult.failed:
        showCampusToast(context, '未能打开投屏或外播');
    }
  }

  void _opEd() {
    if (!_available) return;
    if (_current?.segments case final segments?) {
      unawaited(segments.show(context));
    } else {
      showCampusToast(context, '等待读取片长');
    }
  }

  void _syncplay() {
    if (_available && widget.openSyncplay != null) unawaited(_room.show(context));
  }

  Widget _options(AnimePlaybackSession session, {BuildContext? sheet}) {
    void action(VoidCallback run) {
      if (session != _current || !_alive) return;
      if (sheet == null) {
        run();
      } else {
        Navigator.pop<VoidCallback>(sheet, run);
      }
    }

    final ids = _sources.map((source) => source.sourceId).toSet().toList();
    return AnimePlayerOptionsPanel(
      key: ObjectKey(session.engine),
      showTitle: sheet != null,
      player: session.engine,
      lastRequest: () => session.input.lastRequest,
      sourceNumber: _online ? ids.indexOf(session.input.sourceId) + 1 : null,
      preset: _preset,
      activePreset: _activePreset,
      onPreset: (preset) => _apply(preset, remember: true),
      onSuperResolution: (enabled) async {
        if (!_available || session != _current) return;
        await session.command(() => (session.engine as AnimeOhosMediaEngine).setSuperResolution(enabled));
        if (_alive && session == _current && !session.failed) {
          await _saveDefault(AnimeDefault.systemSuperResolution, enabled);
        }
      },
      onEngine: (kind) => action(() => unawaited(_open(_source, _episode, kind: kind))),
      onSleep: (duration) => action(() => _sleepFor(duration)),
      sleepUntil: _sleep.until,
      onSleepAtEnd: () => action(_sleepAtEnd),
      sleepAtEnd: _sleep.atEnd,
      autoNext: _autoNext,
      onAutoNext: _setAutoNext,
      filterHlsAds: _filterHlsAdsOverride ?? session.settings.filterHlsAds,
      onFilterHlsAds: session.input.onlineHls ? _setFilterHlsAds : null,
      fit: _fit,
      onFit: _setFit,
      gestures: _gestures,
      onGestures: _setGestures,
      rotationLocked: _rotationLocked,
      onRotationLock: sheet == null && _fullscreen && _lease != null && !campusIsOhos ? _lockRotation : null,
      mirrored: _mirrored,
      onMirror: (value) => setState(() => _mirrored = value),
      onRate: (value) => _rate(value, remember: true),
      onOpEd: () => action(_opEd),
      onReload: () => action(_reload),
      onSyncplay: widget.openSyncplay == null ? null : () => action(_syncplay),
      savePng: widget.savePng,
      onCast: widget.cast == null || !session.input.canCast ? null : () => _external(session),
    );
  }

  Future<void> _settings() async {
    final session = _current;
    if (session == null || _opening) return;
    Widget panel(BuildContext sheet) => CampusSheetPanel(child: _options(session, sheet: sheet));
    final action =
        await (widget.service?.pushSheet<VoidCallback>(context, panel) ??
            showCampusSheet<VoidCallback>(context: context, builder: panel));
    if (_alive && session == _current) action?.call();
  }

  void _select(AnimePlayerTab tab, bool fill) {
    if (tab == AnimePlayerTab.settings && _current == null) return;
    if (tab == AnimePlayerTab.sources && _current == null && _switching == null) _cancelSwitch();
    if (fill) {
      setState(() => _drawer = tab);
    } else if (tab == AnimePlayerTab.settings) {
      unawaited(_settings());
    } else if (_pages.hasClients) {
      final index = _tabs.indexOf(tab);
      if (index < 0) return;
      if (CampusMotion.allowed(context)) {
        final delta = (index - _tab.index).abs();
        unawaited(
          _pages.animateToPage(
            index,
            duration: Duration(milliseconds: delta > 1 ? 260 : 200),
            curve: Curves.easeOutCubic,
          ),
        );
      } else {
        _pages.jumpToPage(index);
      }
    }
  }

  void _back() {
    if (_drawer != null) {
      setState(() => _drawer = null);
    } else if (_fullscreen) {
      unawaited(_fullscreenMode(false));
    } else {
      unawaited(Navigator.maybePop(context));
    }
  }

  void _reload() => unawaited(_open(_source, _episode, reload: true));

  @override
  void dispose() {
    _leaving = true;
    _syncAwake();
    _lifecycle.dispose();
    _castTimer?.cancel();
    unawaited(_castFailures?.cancel());
    unawaited(_castChanges?.cancel());
    if (widget.cast case final cast?) unawaited(finishAnimePlayer('cast_dispose', cast.dispose));
    _sleep.dispose();
    _pages.dispose();
    unawaited(_saves.now());
    if (_current case final session?) {
      final pending = session.comments.flushSettings();
      unawaited(widget._history.synchronized(() => pending));
    }
    _saves.dispose();
    _room.dispose();
    _stopWaitingForResolution?.call();
    _activePreset.dispose();
    _gestures.dispose();
    if (_lease case final lease?) unawaited(finishAnimePlayer('release_orientation', lease.release));
    unawaited(_candidate?.close(release: _candidate?.input != _current?.input));
    unawaited(_current?.close());
    super.dispose();
  }

  Widget _stage(bool fill) {
    final session = _current ?? _candidate;
    final next = _nextEpisode;
    final service = widget.service;
    final initial = _current == null && _opening;
    void sources() => _select(AnimePlayerTab.sources, fill);
    return AnimePlayerStage(
      key: _stageKey,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (session == null) ...[
            if (_opening) const Center(child: CampusLoader(color: Colors.white)),
            if (!_opening)
              Center(
                child: Wrap(
                  spacing: CampusGap.small,
                  runSpacing: CampusGap.small,
                  alignment: WrapAlignment.center,
                  children: [
                    if (_error != null)
                      Center(
                        child: Text(_error!, style: const TextStyle(color: Colors.white)),
                      ),
                    Tooltip(
                      message: '重新载入',
                      child: FilledButton.tonalIcon(
                        onPressed: _reload,
                        icon: const CampusIcon(CampusIcons.sync),
                        label: const Text('重新载入'),
                      ),
                    ),
                    if (_online)
                      FilledButton.tonalIcon(
                        onPressed: sources,
                        icon: const CampusIcon(CampusIcons.swapDevice),
                        label: const Text('换番源'),
                      ),
                    if (!_online && service != null && service.ports.sources != null)
                      FilledButton.tonalIcon(
                        onPressed: () => _leaveFor(_PlayerExit.online),
                        icon: const CampusIcon(CampusIcons.resume),
                        label: const Text('在线播放'),
                      ),
                    if (!_online && service != null && service.ports.sources != null && service.ports.downloads != null)
                      FilledButton.tonalIcon(
                        onPressed: () =>
                            showAnimeCacheSheet(context, service: service, subject: args.subject, target: _episode),
                        icon: const CampusIcon(CampusIcons.download),
                        label: const Text('重新下载'),
                      ),
                    if (cinemaAvailableEngines.length > 1)
                      FilledButton.tonalIcon(
                        onPressed: () =>
                            _open(_source, _episode, kind: cinemaAvailableEngines.firstWhere((k) => k != _kind)),
                        icon: const CampusIcon(CampusIcons.settings),
                        label: const Text('切换内核'),
                      ),
                  ],
                ),
              ),
            Align(
              alignment: Alignment.topLeft,
              child: SafeArea(
                child: IconButton(
                  tooltip: '返回',
                  onPressed: _back,
                  icon: const CampusIcon(CampusIcons.back, color: Colors.white),
                ),
              ),
            ),
          ] else ...[
            // 先挂候选画面让纹理就绪，交接前仍由旧画面和控件覆盖。
            if (_candidate case final candidate? when candidate != session) _video(candidate),
            _video(session),
            if (initial && _online && service?.ports.browse?.autoBrowseAllowed == true)
              AnimePosterScope(
                detail: service?.ports.detail,
                automatic: service?.ports.browse,
                child: Builder(
                  builder: (context) {
                    final cover = AnimePosterImage.cover(args.subject);
                    return Stack(
                      fit: StackFit.expand,
                      children: [
                        CampusHeroBackdrop(image: cover.url.isEmpty ? null : cover.provider(context, 160, 240)),
                        const ColoredBox(color: Colors.black54),
                      ],
                    );
                  },
                ),
              ),
            session.comments.overlay(),
            session.subtitles.overlay(),
            ListenableBuilder(
              listenable: Listenable.merge([_sleep.remaining, _gestures]),
              builder: (_, _) => AnimePlayerControls(
                gestures: _gestures.value,
                player: session.engine,
                title: _title,
                subtitle: _label(_episode),
                fullscreen: fill,
                immersive: _fullscreen,
                busy: _opening && _switching == null || session.buffering,
                opening: initial,
                sourceName: _source?.name,
                drawerOpen: fill && _drawer != null,
                incognito: session.settings.incognito,
                sleepLabel: _sleep.remaining.value,
                followButton: service == null
                    ? null
                    : AnimeFollowPill(service: service, subject: args.subject, iconOnly: true),
                canSeek: () => _room.canSeek,
                onQuickSeek: (target) async {
                  if (!_available || !_room.canSeek || _current != session) return false;
                  await _seek(target);
                  return _available && _current == session;
                },
                onExpandStage: !fill && (session.engine.state.height ?? 0) > (session.engine.state.width ?? 0)
                    ? () => setState(() => _expanded = !_expanded)
                    : null,
                error: _opening ? null : _error,
                fit: _fit,
                onFit: _setFit,
                onBack: _back,
                onFullscreen: () => _fullscreenMode(!_fullscreen),
                onReload: _reload,
                onPlayPause: () {
                  if (_sleepExpired && _available) {
                    setState(() => _sleepExpired = false);
                    unawaited(_room.resume(_episode));
                  }
                  unawaited(_action(() => _play(!session.playing)));
                },
                onSeek: (target) => _action(() => _seek(target)),
                onRate: (rate) => _action(() => _rate(rate, remember: true)),
                onTemporaryRate: (rate) => _action(() => _rate(rate)),
                onDanmaku: () {
                  if (!_available) return;
                  if (fill) {
                    _select(AnimePlayerTab.danmaku, true);
                  } else {
                    unawaited(_action(() => _editDanmaku(session)));
                  }
                },
                onSubtitle: () {
                  if (!_available) return;
                  if (fill) {
                    _select(AnimePlayerTab.subtitle, true);
                  } else {
                    unawaited(session.subtitles.show(context));
                  }
                },
                onOpEd: _opEd,
                onSyncplay: widget.openSyncplay == null ? null : _syncplay,
                onSource: _online ? sources : null,
                onDetail: service == null ? null : _detail,
                onComments: () => _select(AnimePlayerTab.comments, fill),
                onSettings: () => _select(AnimePlayerTab.settings, fill),
                onEpisodes: () => _select(AnimePlayerTab.episodes, fill),
                autoNext: _canPlay && next != null && _canContinue(_source, next) && _autoNext && !_sleep.atEnd,
                autoNextAllowed: widget.autoNextAllowed,
                onAutoNext: next == null
                    ? null
                    : () {
                        if (!_canPlay || _sleep.atEnd || _opening) return;
                        if (!_online && animeOfflineGap(_episode, next)) {
                          showCampusToast(context, '中间有未下载的集数，跳至${_label(next)}');
                        }
                        unawaited(_open(_source, next, autoNext: true));
                      },
                onNext: !_opening && next != null
                    ? () {
                        if (_foreground && ModalRoute.isCurrentOf(context) == true) _pick(_source!, next);
                      }
                    : null,
                opEdBar: _available
                    ? session.segments?.bar(canSeek: () => _room.canSeek) ?? const SizedBox.shrink()
                    : const SizedBox.shrink(),
              ),
            ),
            ListenableBuilder(
              listenable: _room,
              builder: (context, _) {
                final warning = _room.warning;
                if (warning == null) return const SizedBox.shrink();
                return IgnorePointer(
                  child: SafeArea(
                    child: Align(
                      alignment: const Alignment(0, -.47),
                      child: ColoredBox(
                        color: Colors.black87,
                        child: Padding(
                          padding: const EdgeInsets.all(CampusGap.small),
                          child: Text(warning, style: const TextStyle(color: Colors.white)),
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ],
        ],
      ),
    );
  }

  Widget _video(AnimePlaybackSession session) => Transform.flip(
    key: ObjectKey(session.engine),
    flipX: _mirrored,
    child: session.engine.view(fit: _fit.fit, ratio: _fit.ratio),
  );

  List<AnimePlayerTab> get _tabs => [
    AnimePlayerTab.episodes,
    AnimePlayerTab.info,
    AnimePlayerTab.comments,
    if (_online) AnimePlayerTab.sources,
  ];

  Future<void> _detail() => _leaveFor(_PlayerExit.detail);

  Future<void> _leaveFor(_PlayerExit destination) async {
    final service = widget.service;
    if (!_alive || _opening || service == null || ModalRoute.isCurrentOf(context) != true) return;
    if (ModalRoute.of(context) is CampusPageRoute<_PlayerExit>) {
      Navigator.pop(context, destination);
      return;
    }
    // 仅供宿主直接挂载播放页（没有 push 的路由回执）时使用。
    if (_current?.playing == true) await _action(() => _current!.setPlaying(false));
    if (!mounted || _leaving) return;
    if (destination == _PlayerExit.online) {
      await AnimeRoutes.sources(context, service, args.subject, target: _episode);
    } else {
      await AnimeRoutes.detail(context, service, args.subject);
    }
  }

  Widget _panel(AnimePlayerTab tab) {
    final session = _current;
    final service = widget.service;
    switch (tab) {
      case AnimePlayerTab.episodes:
        return AnimePlayerEpisodesPanel(
          args: args,
          service: service,
          workspace: widget.workspace,
          current: _source!,
          episode: _episode,
          sources: _sources,
          autoNext: _autoNext,
          onAutoNext: _setAutoNext,
          onPlay: _pick,
          onCache: service?.ports.sources == null || service?.ports.downloads == null
              ? null
              : () => showAnimeCacheSheet(context, service: service!, subject: args.subject, target: _episode),
          busy: _opening,
          incognito: _incognito,
        );
      case AnimePlayerTab.info:
        return AnimePlayerInfoPanel(
          service: service,
          subject: args.subject,
          episode: _episode,
          onDetail: service == null ? null : _detail,
        );
      case AnimePlayerTab.comments:
        return AnimePlayerCommentsPanel(
          service: service,
          episode: _episode,
          completed: _knownWatched.contains((_episode.seasonId, _episode.episodeId)),
        );
      case AnimePlayerTab.sources:
        return AnimePlayerSourcesPanel(
          current: _source!,
          episode: _episode,
          sources: _sources,
          workspace: widget.workspace,
          loadSources: widget.loadSources,
          retrySource: widget.retrySource,
          port: service?.ports.sources,
          extensions: service?.ports.extensions,
          onInvalidate: _invalidateSource,
          onDiscovered: _discovered,
          onSwitch: _switch,
          switching: _switching,
          onCancel: _cancelSwitch,
          busy: _opening,
          incognito: _incognito,
        );
      case AnimePlayerTab.danmaku:
        return session?.comments.panel() ?? const SizedBox.shrink();
      case AnimePlayerTab.subtitle:
        return session?.subtitles.panel() ?? const SizedBox.shrink();
      case AnimePlayerTab.settings:
        return session != null ? _options(session) : const SizedBox.shrink();
    }
  }

  Widget _portrait(double height) {
    final tabs = _tabs;
    return Column(
      children: [
        ColoredBox(
          color: Colors.black,
          child: SafeArea(
            bottom: false,
            left: false,
            right: false,
            child: SizedBox(height: height, width: double.infinity, child: _stage(false)),
          ),
        ),
        Expanded(
          child: SafeArea(
            top: false,
            bottom: false,
            child: AnimeContent(
              width: AnimeWidth.list,
              child: Column(
                children: [
                  CampusTabs<AnimePlayerTab>(
                    values: tabs,
                    selected: _tab,
                    label: (tab) => tab.label,
                    count: (tab) => tab == AnimePlayerTab.comments ? _episode.commentCount : null,
                    controller: _pages,
                    onSelected: (tab) => _select(tab, false),
                  ),
                  Expanded(
                    child: CampusSlideScope(
                      listenable: _pages,
                      child: PageView.builder(
                        key: const PageStorageKey('anime-player-tabs'),
                        controller: _pages,
                        itemCount: tabs.length,
                        onPageChanged: (index) {
                          if (tabs[index] == AnimePlayerTab.sources && _current == null && _switching == null) {
                            _cancelSwitch();
                          }
                          setState(() => _tab = tabs[index]);
                        },
                        itemBuilder: (context, index) => tabs[index] == AnimePlayerTab.comments && _tab != tabs[index]
                            ? const SizedBox.shrink()
                            : _panel(tabs[index]),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _full() {
    final tabs = [
      AnimePlayerTab.episodes,
      if (_online) AnimePlayerTab.sources,
      AnimePlayerTab.comments,
      if (_current != null) ...[AnimePlayerTab.danmaku, AnimePlayerTab.subtitle, AnimePlayerTab.settings],
      AnimePlayerTab.info,
    ];
    final open = _drawer;
    return Stack(
      fit: StackFit.expand,
      children: [
        ExcludeSemantics(excluding: open != null, child: _stage(true)),
        if (open != null) ModalBarrier(color: Colors.transparent, onDismiss: _back, semanticsLabel: '收起面板'),
        AnimatedSwitcher(
          duration: CampusMotion.allowed(context) ? const Duration(milliseconds: 280) : Duration.zero,
          reverseDuration: CampusMotion.allowed(context) ? const Duration(milliseconds: 220) : Duration.zero,
          switchInCurve: Curves.easeOutCubic,
          switchOutCurve: Curves.easeInCubic,
          transitionBuilder: _slide,
          child: open == null
              ? null
              : Align(
                  alignment: Alignment.centerRight,
                  child: AnimePlayerDrawer(
                    tabs: tabs,
                    selected: open,
                    onSelected: (tab) => _select(tab, true),
                    onClose: _back,
                    child: _panel(open),
                  ),
                ),
        ),
      ],
    );
  }

  static Widget _slide(Widget child, Animation<double> animation) => SlideTransition(
    position: Tween(begin: const Offset(1, 0), end: Offset.zero).animate(animation),
    child: child,
  );

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_fullscreen && _drawer == null,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) {
          _background();
          _leaving = true;
        } else if (_fullscreen || _drawer != null) {
          _back();
        }
      },
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: SystemUiOverlayStyle.light.copyWith(statusBarColor: Colors.transparent),
        child: Scaffold(
          resizeToAvoidBottomInset: false,
          body: LayoutBuilder(
            builder: (context, constraints) {
              final size = constraints.biggest;
              final padding = MediaQuery.paddingOf(context);
              final height = math.max(200.0, _expanded ? size.height * .55 : size.width * 9 / 16);
              if (_fullscreen || size.width > size.height || size.height - padding.vertical - height < 200) {
                return _full();
              }
              if (_drawer != null) {
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (_alive && _drawer != null && !_fullscreen) setState(() => _drawer = null);
                });
              }
              return _portrait(height);
            },
          ),
        ),
      ),
    );
  }
}

class _SwitchCancelled implements Exception {
  const _SwitchCancelled();
}

enum AnimePlayerTab {
  episodes('选集'),
  info('简介'),
  comments('评论'),
  sources('换源'),
  danmaku('弹幕'),
  subtitle('字幕'),
  settings('设置');

  const AnimePlayerTab(this.label);
  final String label;
}

/// 进出全屏只移动这个子树，保留视频纹理、控件状态和弹幕时钟。
class AnimePlayerStage extends StatelessWidget {
  const AnimePlayerStage({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => ColoredBox(color: Colors.black, child: child);
}

class AnimePlayerDrawer extends StatelessWidget {
  const AnimePlayerDrawer({
    super.key,
    required this.tabs,
    required this.selected,
    required this.onSelected,
    required this.onClose,
    required this.child,
  });

  final List<AnimePlayerTab> tabs;
  final AnimePlayerTab selected;
  final ValueChanged<AnimePlayerTab> onSelected;
  final VoidCallback onClose;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final width = (MediaQuery.sizeOf(context).width * .42).clamp(320.0, 420.0);
    final off = context.dependOnInheritedWidgetOfExactType<CampusGlassScope>()?.mode == CampusGlassMode.off;
    return SizedBox(
      width: width,
      height: double.infinity,
      child: CampusGlassScope(
        mode: CampusGlassMode.reduced,
        capped: true,
        child: CampusOverlayGlass(
          radius: 0,
          solid: off || MediaQuery.highContrastOf(context),
          child: SafeArea(
            left: false,
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.only(left: CampusGap.large, right: CampusGap.tight),
                  child: Row(
                    children: [
                      Expanded(child: Text(selected.label, style: Theme.of(context).textTheme.titleLarge)),
                      IconButton(tooltip: '关闭抽屉', onPressed: onClose, icon: const CampusIcon(CampusIcons.close)),
                    ],
                  ),
                ),
                CampusTabs<AnimePlayerTab>(
                  values: tabs,
                  label: (tab) => tab.label,
                  selected: selected,
                  onSelected: onSelected,
                ),
                Expanded(child: child),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class AnimePlayerInfoPanel extends StatelessWidget {
  const AnimePlayerInfoPanel({
    super.key,
    required this.service,
    required this.subject,
    required this.episode,
    required this.onDetail,
  });

  final AnimeService? service;
  final AnimeSubject subject;
  final AnimeEpisode episode;
  final VoidCallback? onDetail;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final secondary = text.bodyMedium?.copyWith(color: CampusPalette.of(context).onSurfaceVariant);
    final meta = [
      if (subject.airDate case final date?) formatCampusDate(campusInstant(date)),
      if (subject.totalEpisodes > 0) '共 ${subject.totalEpisodes} 集',
      if (subject.ratingScore > 0) '${subject.ratingScore.toStringAsFixed(1)} 分',
    ];
    return CampusScrollFade(
      child: ListView(
        key: const PageStorageKey('anime-player-info'),
        padding: campusScrollPadding(context, const EdgeInsets.all(CampusGap.large)),
        children: [
          CampusSurface(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: CampusGap.small,
              children: [
                Text(subject.displayTitle, style: text.titleLarge),
                if (meta.isNotEmpty) DotSeparatedText(meta.join(' · '), style: secondary),
                if (service case final service?) AnimeFollowPill(service: service, subject: subject),
              ],
            ),
          ),
          const SizedBox(height: CampusGap.medium),
          CampusSurface(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: CampusGap.small,
              children: [
                Text(_label(episode), style: text.titleMedium),
                if (episode.summary.trim().isNotEmpty) Text(episode.summary.trim()),
                if (subject.summary.trim().isNotEmpty) ...[
                  Text('番剧简介', style: text.titleMedium),
                  Text(subject.summary.trim()),
                ],
                if (onDetail != null)
                  TextButton.icon(
                    onPressed: onDetail,
                    icon: const CampusIcon(CampusIcons.open),
                    label: const Text('打开番剧详情'),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 每页一个定时器，播完本集只拦截这一次连播，不改动工作区偏好。
final class AnimePlayerSleepTimer {
  AnimePlayerSleepTimer(this._expire, this._changed);
  final VoidCallback _expire, _changed;
  final remaining = ValueNotifier<String?>(null);
  Timer? _deadline, _tick;
  bool _atEnd = false;
  DateTime? _until;
  bool get atEnd => _atEnd;
  DateTime? get until => _until;
  String? get label {
    if (_atEnd) return '本集结束';
    final until = _until;
    if (until == null) return null;
    final seconds = math.max(0, until.difference(DateTime.now().toUtc()).inSeconds);
    return '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';
  }

  void start(Duration? duration) {
    cancel();
    if (duration != null) {
      _until = DateTime.now().toUtc().add(duration);
      _deadline = Timer(duration, _fire);
      _tick = Timer.periodic(const Duration(seconds: 1), (_) => remaining.value = label);
    }
    remaining.value = label;
    _changed();
  }

  void afterEpisode() {
    cancel();
    _atEnd = true;
    remaining.value = label;
    _changed();
  }

  void episodeEnded() {
    if (_atEnd) _fire();
  }

  void _fire() {
    cancel();
    _expire();
  }

  void cancel() {
    _deadline?.cancel();
    _tick?.cancel();
    _until = null;
    _atEnd = false;
    remaining.value = null;
  }

  void dispose() {
    cancel();
    remaining.dispose();
  }
}
