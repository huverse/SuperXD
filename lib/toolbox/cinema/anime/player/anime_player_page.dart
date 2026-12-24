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
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/display_orientation.dart';
import 'package:superxd/domain/share_card.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_ohos_media_engine.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_playback_session.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_player_args.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_player_controls.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_player_options.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_shader_assets.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_switch_source_sheet.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_syncplay_sheet.dart';
import 'package:superxd/toolbox/cinema/cinema_engine.dart';
import 'package:superxd/toolbox/cinema/cinema_episodes.dart';
import 'package:superxd/toolbox/cinema/cinema_models.dart';
import 'package:superxd/toolbox/cinema/cinema_player_controls.dart';
import 'package:superxd/toolbox/cinema/cinema_player_page.dart' show CinemaSaveSchedule;

export 'package:superxd/toolbox/cinema/anime/player/anime_player_args.dart';

final _progressQueues = Expando<AnimeSyncLock>();

/// 工作区由入口持有。直接播放时传入受控网关的 resolve，离线入口传队列已校验的成品。
class AnimePlayerPage extends StatefulWidget {
  const AnimePlayerPage({
    super.key,
    required this.args,
    required this.workspace,
    this.service,
    this.displayOrientation,
    this.createEngine = createCinemaEngine,
    this.initialEngine,
    this.setAwake,
    this.now,
    this.searchDanDan,
    this.matchDanDan,
    this.loadSources,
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
  final bool Function()? autoNextAllowed, danmakuAutoAllowed;
  final AnimeSyncplayOpen? openSyncplay;
  final AnimeSyncPlayShare? invitation;
  final Future<void> Function(AnimeWatchProgress progress)? onCompleted;
  final bool Function()? canSave;
  final Future<void> Function()? publishAnimeWidget;
  final Future<bool> Function(Uint8List)? savePng;
  // 本地文件由宿主按平台授予只读权限，在线只传本机回环租约。
  final AnimeCastPort? cast;
  final Future<AnimePlayerMedia> Function(String path)? offlineHls, castMp4;
  final AnimeShaderAssets shaders;

  AnimeSyncLock get _history => _progressQueues[workspace] ??= AnimeSyncLock();

  /// 详情、历史与下载入口可在此返回后刷新。等转场和最后一笔进度完成，避免读到上一节拍。
  Future<void> push(BuildContext context, {void Function(Route<Object?>)? trackRoute}) async {
    final route = CampusPageRoute<void>(name: 'AnimePlayerPage', builder: (_) => this);
    trackRoute?.call(route);
    // 整棵导航树被替换时没有 pop 回执，转场路由仍会在销毁时完成。
    unawaited(Navigator.of(context).push(route));
    await route.completed;
    await _history.synchronized(() async {});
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
  Timer? _sleep, _castTimer;
  StreamSubscription<void>? _castFailures;
  StreamSubscription<bool>? _castChanges;
  bool _casting = false;
  DateTime? _sleepUntil;
  CinemaFit _fit = CinemaFit.automatic;
  final _activePreset = ValueNotifier(AnimeShaderPreset.off);
  AnimeShaderPreset get _preset => _activePreset.value;
  set _preset(AnimeShaderPreset value) => _activePreset.value = value;
  bool _sleepExpired = false;
  int _backgroundGeneration = 0;
  bool get _canPlay => _foreground && !_sleepExpired;
  bool _canResume(int generation) => _canPlay && generation == _backgroundGeneration;
  bool _applying = false, _brokenShader = false;
  bool _awake = false, _fullscreen = false, _opening = false, _foreground = true, _leaving = false;
  String? _error;
  Duration? _compareDuration;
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

  late List<CinemaEpisode> _labels = _episodeLabels();
  List<CinemaEpisode> _episodeLabels() => [for (final item in _episodes) CinemaEpisode(name: _label(item), url: '')];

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
          unawaited(_action(() => engine.muteForCast(active)));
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
    final awake = _alive && _foreground && (_opening || _error == null && _current?.playing == true);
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
    setState(() => _fullscreen = on);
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

  Future<Duration> _resume(AnimeEpisode episode, AnimeSettings settings) async {
    if (!settings.incognito) {
      final progress = await widget.workspace.loadProgress(episode.subjectId, episode.episodeId);
      if (progress != null && (progress.seasonId == null || progress.seasonId == episode.seasonId) &&
          !progress.playbackCompleted && progress.positionMs > 0) {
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
    if (!_foreground && !_wasPlaying && session.playing) {
      unawaited(_action(() => session.setPlaying(false)));
    }
    if (!_opening && _wasPlaying && !session.playing) unawaited(_saves.now());
    _wasPlaying = session.playing;
    if (_opening) return;
    if (session.failed) {
      _error = '播放失败，请重试或换源';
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
    if (_offeredInvitation || card == null || !card.matchesEpisode(args.subject, _episode)) return;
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
    final diff = cinemaCutDiffers(_compareDuration ?? Duration.zero, duration);
    final undo = _undoSource;
    _compareDuration = null;
    _undoSource = null;
    if (diff == null && undo == null) return;
    final message = diff == null ? '已切换至${_source!.name}' : '片长相差 ${diff.abs().inSeconds} 秒，可能是不同剪辑';
    showCampusToast(
      context,
      message,
      action: undo == null ? null : '撤销',
      onAction: () {
        if (_available && session == _current && undo != null) unawaited(_switch(undo));
      },
    );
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
        if (old.playing) await old.setPlaying(false);
        if (!_alive) return;
        // 准备期间普通状态回调被屏蔽，旧集先暂停远端播放，失败时再由恢复路径同步。
        _syncCast();
        await _saves.now();
        if (!_alive) return;
      }
      final settings = await widget.workspace.loadSettings();
      if (!_alive) return;
      _compareDuration = same ? old.duration : null;
      final target = same ? old.position : (old == null ? args.start : null) ?? await _resume(episode, settings);
      if (!_alive) return;
      // 保存上一集、读取续播位置时用户可能已离开或关闭自动联网。
      if (autoNext &&
          (!_canResume(generation) ||
              !settings.readDefault(AnimeDefault.autoNext) ||
              widget.autoNextAllowed?.call() == false ||
              !args.canAutoContinue(_episode, episode) ||
              source?.canAutoPlayEpisode(episode) != true)) {
        throw StateError('连播已取消');
      }
      final selected = kind ?? _kind;
      late final AnimePlaybackSession next;
      next = AnimePlaybackSession(
        input: input,
        engine: widget.createEngine(selected),
        settings: settings,
        workspace: widget.workspace,
        now: widget.now,
        onState: () => _changed(next),
        onFailure: () => _changed(next),
        onSeek: (target) async {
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
      _candidate = pending = next;
      // 换源准备中的候选内核也会在播放前静音，旧投屏断开时再按新状态恢复。
      if (_casting && next.engine is AnimeOhosMediaEngine) {
        await (next.engine as AnimeOhosMediaEngine).muteForCast(true);
        if (!_alive) return;
      }
      // mpv 的 VideoController 在下一帧后初始化，旧画面静止时也要调度这一帧。
      setState(() {});
      if (!_foreground && source != null && !changeEngine) throw StateError('已退到后台');
      await next.prepare(input.resolve(widget.offlineHls), const Duration(seconds: 65));
      if (!_alive) return;
      await next.prepare(
        next.open(
          target.isNegative ? Duration.zero : target,
          play: () => resume && _canResume(generation),
          rate: old?.engine.state.rate ?? settings.readDefault(AnimeDefault.playbackSpeed),
          volume: old?.engine.state.volume ?? 100,
        ),
        const Duration(seconds: 45),
      );
      if (!_alive) return;
      if (same) {
        next.comments.inheritFrom(old.comments);
        try {
          await next.prepare(next.subtitles.restoreFrom(old.subtitles), const Duration(seconds: 5));
        } catch (error, stack) {
          if (next.failed) rethrow;
          logAnimePlayer('restore_subtitle', error, stack);
          if (mounted) showCampusToast(context, '未能恢复上一条字幕轨');
        }
        if (!_alive) return;
      }
      if (!_canResume(generation)) await next.setPlaying(false);
      if (!_alive) return;
      next.activate(() => showCampusToast(context, input.download == null ? '未能读取片源字幕' : '未能读取离线字幕'));
      _current = next;
      _candidate = null;
      _kind = selected;
      _source = source;
      _episode = episode;
      if (old?.input.source != source) _labels = _episodeLabels();
      _opening = false;
      _error = null;
      _announced = null;
      _undoSource = automatic ? old?.input.source : null;
      _syncCast();
      _wasPlaying = next.playing;
      _syncAwake();
      _checkDuration(next);
      if (next.engine.kind != CinemaEngineKind.mpv) _preset = AnimeShaderPreset.off;
      if (_preset != AnimeShaderPreset.off) unawaited(_apply(_preset));
      setState(() {});
      if (old != null) unawaited(old.close(release: !changeEngine));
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
      logAnimePlayer('open', error, stack);
      pending?.recordRoute(false);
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
        showCampusToast(context, '切换失败，已保留原视频');
      } else {
        _error = '播放失败，请重试或换源';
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

  Future<void> _rate(double rate, {bool fromRoom = false}) async {
    if (!_available) return;
    final session = _current!;
    await session.setRate(rate);
    if (!_available || session != _current) return;
    _syncCast();
    if (!fromRoom) await _room.updatePlayback(rateChanged: true);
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

  bool get _canSwitch => args.sources.length > 1 || _source != null && widget.loadSources != null;

  Future<void> _chooseSource() async {
    final source = _source;
    if (source == null || _opening) return;
    final selection = await showAnimeSwitchSourceSheet(
      context,
      sources: args.sources,
      loadSources: widget.loadSources,
      current: source,
      episodeId: _episode.episodeId,
      workspace: widget.workspace,
    );
    if (_alive && selection != null) await _switch(selection.source, automatic: selection.automatic);
  }

  Future<void> _switch(AnimePlayerSource source, {bool automatic = false}) async {
    final match = source.episodes
        .where(
          (e) => e.episodeId == _episode.episodeId && e.seasonId == _episode.seasonId && e.subjectId == _episode.subjectId,
        )
        .firstOrNull;
    if (match != null) await _open(source, match, automatic: automatic);
  }

  void _pick(int index) {
    if (!_alive || _opening || index == _index) return;
    _sleepExpired = false;
    unawaited(_open(_source, _episodes[index]));
  }

  Future<void> _chooseEpisode() async {
    if (_opening) return;
    final index = await showCampusSheet<int>(
      context: context,
      builder: (context) => CampusSheetPanel(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(CampusGap.large),
          child: CinemaEpisodeGrid(episodes: _labels, selected: _index, onPick: (i) => Navigator.pop(context, i)),
        ),
      ),
    );
    if (index != null) _pick(index);
  }

  void _sleepFor(Duration? interval) {
    _sleep?.cancel();
    _sleepUntil = interval == null ? null : DateTime.now().toUtc().add(interval);
    if (interval != null) {
      _sleep = Timer(interval, () {
        if (!_alive) return;
        _sleepUntil = null;
        setState(() => _sleepExpired = true);
        _room.suspend();
        _pauseCandidate();
        unawaited(
          _action(() async {
            await _current?.setPlaying(false);
            if (mounted) showCampusToast(context, '定时已到，播放已暂停');
          }),
        );
      });
    }
    showCampusToast(context, interval == null ? '已取消定时' : '${interval.inMinutes} 分钟后暂停播放');
  }

  Future<bool> _apply(AnimeShaderPreset preset) async {
    final session = _current;
    if (session == null || _applying || !_available) return false;
    _applying = true;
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
      if (!ok) showCampusToast(context, 'Anime4K 加载失败，已关闭增强');
      return ok;
    } finally {
      _applying = false;
    }
  }

  void _shaderFailure(AnimePlaybackSession session) {
    if (!_alive || session != _current) return;
    if (_applying) {
      _brokenShader = true;
    } else if (_preset != AnimeShaderPreset.off) {
      _preset = AnimeShaderPreset.off;
      unawaited(_apply(AnimeShaderPreset.off));
      showCampusToast(context, 'Anime4K 加载失败，已关闭增强');
    }
  }

  AnimeCastMedia _castMedia(AnimePlaybackSession session, {bool picker = false}) {
    final input = session.input;
    if (!input.canCast) throw StateError('该媒体仅可在本机播放');
    final title = session.settings.incognito ? '动漫' : _title;
    final episode = input.episode;
    final key = [episode.subjectId, episode.episodeId, input.sourceId, input.roadKey];
    return AnimeCastMedia(
      assetId: sha256.convert(utf8.encode(jsonEncode(key))).toString(),
      title: title,
      subtitle: session.settings.incognito ? '' : _label(episode),
      url: input.url?.toString() ?? input.download!.path,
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
    unawaited(finishAnimePlayer('cast_update', () async {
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
    if (!input.canCast) return;
    if (!await showCampusConfirm(
      context,
      title: '投屏 / 外播',
      action: '打开',
      message: input.download != null
          ? '允许所选设备或应用打开这集离线视频。'
          : '允许所选设备或应用播放本集，离开播放页后地址失效。',
    )) {
      return;
    }
    if (!_foreground || !_available || session != _current) return;
    await input.prepareCast(widget.castMp4);
    if (!_foreground || !_available || session != _current) {
      await input.releaseCast();
      return;
    }
    final result = await widget.cast!.open(_castMedia(session, picker: true));
    if (result != AnimeCastResult.opened) await input.releaseCast();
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

  Future<void> _settings() async {
    final session = _current;
    if (session == null || _opening) return;
    await showAnimePlayerOptions(
      context,
      player: session.engine,
      preset: _preset,
      activePreset: _activePreset,
      onPreset: _apply,
      onEngine: (kind) => unawaited(_open(_source, _episode, kind: kind)),
      onSleep: _sleepFor,
      sleepUntil: _sleepUntil,
      savePng: widget.savePng,
      onCast: widget.cast == null || !session.input.canCast ? null : () => _external(session),
    );
  }

  void _back() {
    if (_fullscreen) {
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
    _sleep?.cancel();
    unawaited(_saves.now());
    _saves.dispose();
    _room.dispose();
    _activePreset.dispose();
    if (_lease case final lease?) unawaited(finishAnimePlayer('release_orientation', lease.release));
    unawaited(_candidate?.close(release: _candidate?.input != _current?.input));
    unawaited(_current?.close());
    super.dispose();
  }

  Widget _stage() {
    final session = _current ?? _candidate;
    final next = _nextEpisode;
    return ColoredBox(
      color: Colors.black,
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
                    if (_canSwitch)
                      FilledButton.tonalIcon(
                        onPressed: _chooseSource,
                        icon: const CampusIcon(CampusIcons.swapDevice),
                        label: const Text('换源'),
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
            if (_candidate case final candidate? when candidate != session)
              KeyedSubtree(
                key: ObjectKey(candidate.engine),
                child: candidate.engine.view(fit: _fit.fit, ratio: _fit.ratio),
              ),
            KeyedSubtree(
              key: ObjectKey(session.engine),
              child: session.engine.view(fit: _fit.fit, ratio: _fit.ratio),
            ),
            session.comments.overlay(),
            session.subtitles.overlay(),
            AnimePlayerControls(
              player: session.engine,
              title: _title,
              subtitle: _label(_episode),
              fullscreen: _fullscreen,
              busy: _opening || session.buffering,
              error: _opening ? null : _error,
              fit: _fit,
              onFit: (fit) => setState(() => _fit = fit),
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
              onRate: (rate) => _action(() => _rate(rate)),
              onDanmaku: () {
                if (_available) unawaited(_action(() => _editDanmaku(session)));
              },
              onSubtitle: () {
                if (_available) unawaited(session.subtitles.show(context));
              },
              onOpEd: () {
                if (!_available) return;
                if (session.segments case final segments?) {
                  unawaited(segments.show(context));
                } else {
                  showCampusToast(context, '请等待播放器读取片长');
                }
              },
              onSyncplay: () {
                if (_available) unawaited(_room.show(context));
              },
              onSource: _canSwitch ? _chooseSource : null,
              onSettings: _settings,
              onEpisodes: _chooseEpisode,
              autoNext:
                  _canPlay &&
                  next != null &&
                  _source?.canAutoPlayEpisode(next) == true &&
                  args.canAutoContinue(_episode, next) &&
                  session.settings.readDefault(AnimeDefault.autoNext),
              autoNextAllowed: widget.autoNextAllowed,
              onAutoNext: next == null ? null : () => unawaited(_open(_source, next, autoNext: true)),
              onNext: !_opening && next != null
                  ? () {
                      if (_foreground && ModalRoute.isCurrentOf(context) == true) _pick(_index + 1);
                    }
                  : null,
              opEdBar: _available ? session.segments?.bar() ?? const SizedBox.shrink() : const SizedBox.shrink(),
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

  Widget _details() {
    final source = _source;
    final text = Theme.of(context).textTheme;
    return SafeArea(
      top: false,
      child: ListView(
        padding: const EdgeInsets.all(CampusGap.large),
        children: [
          Text(_title, style: text.titleLarge),
          const SizedBox(height: CampusGap.small),
          DotSeparatedText(
            [
              _label(_episode),
              if (args.offline != null || source == null) '离线播放' else ...[source.name, source.roadName],
              if (_current?.settings.incognito == true) '无痕模式',
            ].where((v) => v.isNotEmpty).join(' · '),
            style: text.bodyMedium?.copyWith(color: CampusPalette.of(context).onSurfaceVariant),
          ),
          const SizedBox(height: CampusGap.medium),
          Wrap(
            spacing: CampusGap.small,
            runSpacing: CampusGap.tight,
            children: [
              if (_canSwitch)
                FilledButton.tonalIcon(
                  onPressed: _opening ? null : _chooseSource,
                  icon: const CampusIcon(CampusIcons.swapDevice),
                  label: const Text('切换片源'),
                ),
              FilledButton.tonalIcon(
                onPressed: _opening ? null : _reload,
                icon: const CampusIcon(CampusIcons.sync),
                label: const Text('重新载入'),
              ),
              if (_current != null)
                FilledButton.tonalIcon(
                  onPressed: _opening ? null : _settings,
                  icon: const CampusIcon(CampusIcons.settings),
                  label: const Text('播放设置'),
                ),
            ],
          ),
          if (_episodes.length > 1) ...[
            const SizedBox(height: CampusGap.large),
            CinemaEpisodeGrid(episodes: _labels, selected: _index, onPick: _pick),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_fullscreen,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) {
          _background();
          _leaving = true;
        } else if (_fullscreen) {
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
              final fill = _fullscreen || size.width > size.height;
              final height = math.min(size.height * .55, math.max(260.0, size.width * 9 / 16));
              return Column(
                children: [
                  SizedBox(height: fill ? size.height : height, width: double.infinity, child: _stage()),
                  if (!fill) Expanded(child: CampusScrollFade(child: _details())),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}
