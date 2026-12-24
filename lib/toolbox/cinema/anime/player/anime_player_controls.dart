import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:screen_brightness/screen_brightness.dart';

import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_motion.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_smart_reach.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_oped_bar.dart';
import 'package:superxd/toolbox/cinema/cinema_engine.dart';
import 'package:superxd/toolbox/cinema/cinema_player_controls.dart';
import 'package:superxd/toolbox/cinema/cinema_poster.dart';

/// 手势从播放偏好初始化，进入全屏、切换线路和连播沿用当前选择。
typedef AnimePlayerGestures = ({bool volumeOnLeft, bool doubleTapPlayback, double holdSpeed});

const defaultAnimeGestures = (volumeOnLeft: false, doubleTapPlayback: true, holdSpeed: cinemaLongPressSpeed);

/// 控件只预览目标位置。跳转、倍速与播放状态交回页面统一校时、同步和保存。
class AnimePlayerControls extends StatefulWidget {
  const AnimePlayerControls({
    super.key,
    required this.player,
    required this.title,
    required this.subtitle,
    required this.fullscreen,
    required this.busy,
    required this.fit,
    required this.onFit,
    required this.onBack,
    required this.onFullscreen,
    required this.onReload,
    required this.onPlayPause,
    required this.onSeek,
    required this.onRate,
    required this.onTemporaryRate,
    required this.onDanmaku,
    required this.onSubtitle,
    required this.onOpEd,
    this.onSyncplay,
    this.onComments,
    this.onDetail,
    this.followButton,
    this.onExpandStage,
    this.canSeek,
    this.onQuickSeek,
    this.immersive,
    this.gestures = defaultAnimeGestures,
    this.drawerOpen = false,
    this.sleepLabel,
    this.incognito = false,
    this.opening = false,
    this.sourceName,
    required this.onSettings,
    required this.onEpisodes,
    required this.opEdBar,
    this.onNext,
    this.onAutoNext,
    this.autoNext = true,
    this.autoNextAllowed,
    this.onSource,
    this.error,
  });

  final AnimePlayerGestures gestures;
  final CinemaEngine player;
  final String title, subtitle;
  final String? error, sourceName, sleepLabel;
  final bool drawerOpen, incognito, opening;
  final bool? immersive;
  final bool Function()? canSeek;
  final Future<bool> Function(Duration)? onQuickSeek;
  final bool fullscreen, busy, autoNext;
  final bool Function()? autoNextAllowed;
  final CinemaFit fit;
  final ValueChanged<CinemaFit> onFit;
  final ValueChanged<Duration> onSeek;
  final ValueChanged<double> onRate;
  // 长按及松手恢复只改变当前播放，不能覆盖菜单选择的默认倍速。
  final ValueChanged<double> onTemporaryRate;
  final VoidCallback onBack, onFullscreen, onReload, onPlayPause;
  final VoidCallback onDanmaku, onSubtitle, onOpEd, onSettings, onEpisodes;
  final Widget? followButton;
  final VoidCallback? onComments, onDetail, onSyncplay, onExpandStage;
  final VoidCallback? onNext, onAutoNext, onSource;
  final Widget opEdBar;

  @override
  State<AnimePlayerControls> createState() => _AnimePlayerControlsState();
}

class _AnimePlayerControlsState extends State<AnimePlayerControls> with WidgetsBindingObserver {
  late StreamSubscription<bool> _playingEvents, _completionEvents;
  Timer? _hide, _next, _slowTimer, _undoTimer;
  bool _accessible = false, _fine = false, _slow = false, _ended = false;
  Duration _origin = Duration.zero;
  ({Duration origin, Duration target})? _undo;
  int _jumpId = 0;
  bool _locked = false, _visible = true, _menu = false, _dragging = false;
  late bool _playing;
  int? _seconds;
  Duration? _target;
  bool? _adjustingBrightness;
  double _level = 0;
  double? _brightness, _beforeBoost;
  bool _adjustedBrightness = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _bind();
    _watchLoading();
    unawaited(_readBrightness());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _accessible = MediaQuery.accessibleNavigationOf(context);
    if (_accessible) _visible = true;
    _scheduleHide();
  }

  void _watchLoading() {
    _slowTimer?.cancel();
    _slow = false;
    if (!widget.busy && !widget.opening) return;
    _slowTimer = Timer(Duration(seconds: widget.opening ? 8 : 15), () {
      if (mounted) setState(() => _slow = true);
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _cancelNext();
  }

  bool get _canContinue {
    final state = WidgetsBinding.instance.lifecycleState;
    return (state == null || state == AppLifecycleState.resumed) &&
        ModalRoute.isCurrentOf(context) != false &&
        widget.autoNext &&
        (widget.autoNextAllowed?.call() ?? true) &&
        widget.onNext != null &&
        !_menu &&
        !_dragging &&
        widget.error == null;
  }

  void _bind() {
    final player = widget.player;
    _playing = player.state.playing;
    _playingEvents = player.stream.playing.listen((playing) {
      if (!mounted) return;
      setState(() {
        _playing = playing;
        if (!playing) _visible = true;
        if (playing) _ended = false;
      });
      if (playing) _cancelNext();
      _scheduleHide();
    });
    _completionEvents = player.stream.completed.listen((done) {
      if (!mounted) return;
      if (!done) {
        if (_ended) setState(() => _ended = false);
        return _cancelNext();
      }
      if (_seconds != null) return;
      _hide?.cancel();
      _ended = true;
      _resetQuickSeek();
      if (!_canContinue) {
        setState(() {
          _playing = false;
          _visible = true;
        });
        return;
      }
      // 比片尾撤销停留得久，留出回看的机会。新媒体不沿用旧倒数。
      setState(() {
        _seconds = 8;
        _visible = true;
        _locked = false;
      });
      _next = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!_canContinue) return _cancelNext();
        if (_seconds! > 1) {
          setState(() => _seconds = _seconds! - 1);
        } else {
          _cancelNext();
          (widget.onAutoNext ?? widget.onNext)?.call();
        }
      });
    });
    _scheduleHide();
  }

  void _cancelNext() {
    if (_seconds == null) return;
    _next?.cancel();
    setState(() => _seconds = null);
  }

  @override
  void didUpdateWidget(AnimePlayerControls oldWidget) {
    super.didUpdateWidget(oldWidget);
    final changedPlayer = oldWidget.player != widget.player;
    if (changedPlayer ||
        oldWidget.subtitle != widget.subtitle ||
        oldWidget.title != widget.title ||
        widget.error != null ||
        !widget.autoNext ||
        widget.onNext == null) {
      _next?.cancel();
      _seconds = null;
    }
    if (changedPlayer) {
      unawaited(_playingEvents.cancel());
      unawaited(_completionEvents.cancel());
      _target = null;
      _ended = false;
      _resetQuickSeek();
      _adjustingBrightness = null;
      _beforeBoost = null;
      _dragging = false;
      _visible = true;
      _bind();
    }
    if (widget.error != null) {
      _locked = false;
      _visible = true;
    }
    final loadingChanged = widget.busy != oldWidget.busy || widget.opening != oldWidget.opening;
    if (changedPlayer || loadingChanged) _watchLoading();
    // 方向切换会重排滑条，旧触摸即便迟到也不能再提交目标或挡住控件收起。
    if (widget.fullscreen != oldWidget.fullscreen || widget.drawerOpen || widget.error != null) {
      _dragging = false;
      _target = null;
      _adjustingBrightness = null;
    }
    if (!widget.fullscreen) _locked = false;
    if (loadingChanged ||
        oldWidget.error != widget.error ||
        oldWidget.fullscreen != widget.fullscreen ||
        oldWidget.drawerOpen != widget.drawerOpen) {
      _scheduleHide();
    }
  }

  void _scheduleHide() {
    _hide?.cancel();
    if (!_playing ||
        !_visible ||
        _menu ||
        _dragging ||
        widget.busy ||
        widget.error != null ||
        _seconds != null ||
        widget.drawerOpen ||
        _accessible ||
        _ended ||
        widget.opening) {
      return;
    }
    _hide = Timer(cinemaControlsHide, () {
      if (mounted) setState(() => _visible = false);
    });
  }

  Future<void> _readBrightness() async {
    try {
      final value = await ScreenBrightness.instance.application;
      _brightness ??= value;
    } catch (error, stack) {
      campusLog('[AnimePlayer] action=read_brightness errorType=${error.runtimeType}\n$stack');
    }
  }

  Future<void> _adjust(String action, Future<void> Function() change) async {
    try {
      await change();
    } catch (error, stack) {
      campusLog('[AnimePlayer] action=$action errorType=${error.runtimeType}\n$stack');
      if (mounted && _adjustingBrightness != null) {
        setState(() => _adjustingBrightness = null);
        showCampusToast(context, '调节失败');
      }
    }
  }

  void _adjustLevel(double delta) {
    final brightness = _adjustingBrightness;
    if (brightness == null) return;
    final value = (_level - delta / .8).clamp(0.0, 1.0);
    if (value == _level) return;
    setState(() => _level = value);
    if (brightness) {
      _brightness = value;
      _adjustedBrightness = true;
      unawaited(_adjust('brightness', () => ScreenBrightness.instance.setApplicationScreenBrightness(value)));
    } else {
      unawaited(_adjust('volume', () => widget.player.setVolume(value * 100)));
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _hide?.cancel();
    _next?.cancel();
    _slowTimer?.cancel();
    _undoTimer?.cancel();
    unawaited(_playingEvents.cancel());
    unawaited(_completionEvents.cancel());
    if (_adjustedBrightness) {
      unawaited(_adjust('brightness_reset', ScreenBrightness.instance.resetApplicationScreenBrightness));
    }
    super.dispose();
  }

  void _startSeeking() {
    _hide?.cancel();
    _dragging = true;
    _origin = widget.player.state.position;
    _fine = false;
    _resetQuickSeek();
    _cancelNext();
  }

  bool _allowed() {
    if (widget.canSeek?.call() != false) return true;
    showCampusToast(context, '只有房主可以拖动进度');
    return false;
  }

  void _resetQuickSeek() {
    _jumpId++;
    _undoTimer?.cancel();
    _undo = null;
  }

  // [人工决策-2026-12-24 15:00:02] +80 仅用于动漫播放器，只改播放位置，片尾前保留一秒。
  Future<void> _quickSeek({Duration? undo}) async {
    if (!_allowed()) return;
    final state = widget.player.state;
    final origin = state.position;
    final limit = state.duration - const Duration(seconds: 1);
    if (undo == null && limit <= origin) {
      showCampusToast(context, state.duration <= Duration.zero ? '还未读取片长' : '已到片尾');
      return;
    }
    final next = origin + const Duration(seconds: 80);
    final target = undo ?? (next > limit ? limit : next);
    _cancelNext();
    _scheduleHide();
    setState(_resetQuickSeek);
    final id = _jumpId;
    try {
      if (widget.onQuickSeek case final seek?) {
        if (!await seek(target)) return;
      } else {
        widget.onSeek(target);
      }
      if (!mounted || id != _jumpId || undo != null) return;
      setState(() => _undo = (target: target, origin: origin));
      _undoTimer = Timer(const Duration(seconds: 2), () {
        if (mounted && id == _jumpId) setState(_resetQuickSeek);
      });
    } catch (error, stack) {
      campusLog('[AnimePlayer] action=quick_seek errorType=${error.runtimeType}\n$stack');
      if (mounted && id == _jumpId) showCampusToast(context, '跳转失败');
    }
  }

  void _stopSeeking(Duration? target) {
    if (!_dragging) return;
    _dragging = false;
    final commit = target != null && !_locked && _allowed();
    if (_target != null || _ended) {
      setState(() {
        _target = null;
        if (commit && target < widget.player.state.duration) _ended = false;
      });
    }
    if (commit) widget.onSeek(target);
    _scheduleHide();
  }

  void _endBoost() {
    final previous = _beforeBoost;
    if (previous == null) return;
    setState(() => _beforeBoost = null);
    widget.onTemporaryRate(previous);
  }

  Widget _gestures(Size size) {
    final enabled = !_locked && !widget.drawerOpen && !widget.opening && widget.error == null;
    return Listener(
      onPointerCancel: (_) {
        if (_target != null) _stopSeeking(null);
        _endBoost();
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        dragStartBehavior: DragStartBehavior.down,
        onTap: () {
          setState(() => _visible = _seconds != null || !_visible);
          _scheduleHide();
        },
        onDoubleTap: enabled && widget.gestures.doubleTapPlayback ? _toggle : null,
        onLongPressStart: !enabled || widget.gestures.holdSpeed <= 0
            ? null
            : (_) {
                if (!_playing || _beforeBoost != null) return;
                setState(() => _beforeBoost = widget.player.state.rate);
                widget.onTemporaryRate(widget.gestures.holdSpeed);
              },
        onLongPressEnd: enabled ? (_) => _endBoost() : null,
        onLongPressCancel: enabled ? _endBoost : null,
        onHorizontalDragStart: !enabled
            ? null
            : (_) {
                final state = widget.player.state;
                if (state.duration <= Duration.zero) return;
                _startSeeking();
                setState(() => _target = state.position);
              },
        onHorizontalDragUpdate: !enabled
            ? null
            : (details) {
                final from = _target;
                if (from == null) return;
                final total = widget.player.state.duration.inMilliseconds;
                if (total <= 0) return;
                final delta = (details.delta.dx * const Duration(minutes: 3).inMilliseconds / size.width).round();
                setState(() => _target = Duration(milliseconds: (from.inMilliseconds + delta).clamp(0, total)));
              },
        onHorizontalDragEnd: enabled ? (_) => _stopSeeking(_target) : null,
        onHorizontalDragCancel: enabled ? () => _stopSeeking(null) : null,
        onVerticalDragStart: !enabled
            ? null
            : (details) {
                final left = details.localPosition.dx < size.width / 2;
                setState(() {
                  final brightness = left != widget.gestures.volumeOnLeft;
                  _adjustingBrightness = brightness;
                  _level = brightness ? _brightness ?? .5 : (widget.player.state.volume / 100).clamp(0.0, 1.0);
                });
              },
        onVerticalDragUpdate: !enabled ? null : (details) => _adjustLevel(details.delta.dy / size.height),
        onVerticalDragEnd: enabled ? (_) => setState(() => _adjustingBrightness = null) : null,
        onVerticalDragCancel: enabled ? () => setState(() => _adjustingBrightness = null) : null,
      ),
    );
  }

  Future<void> _choose<T>(
    BuildContext anchor,
    T? selected,
    List<CampusMenuItem<T>> items,
    ValueChanged<T> apply,
  ) async {
    _cancelNext();
    _menu = true;
    _hide?.cancel();
    T? value;
    try {
      value = await showCampusMenu(anchor, items: items, selected: selected);
    } catch (error, stack) {
      campusLog('[AnimePlayer] action=menu errorType=${error.runtimeType}\n$stack');
      if (mounted) showCampusToast(context, '无法打开菜单');
    } finally {
      _menu = false;
      if (mounted) _scheduleHide();
    }
    if (mounted && anchor.mounted && value != null) apply(value);
  }

  Widget _button(String tip, IconData icon, VoidCallback? action) =>
      _actionButton(tip, CampusIcon(icon, color: action == null ? Colors.white38 : Colors.white), action);

  Widget _danmakuButton() =>
      _actionButton('弹幕', const CustomPaint(size: Size.square(24), painter: _DanmakuGlyph()), widget.onDanmaku);

  Widget _actionButton(String tip, Widget glyph, VoidCallback? action) => IconButton(
    tooltip: tip,
    onPressed: action == null
        ? null
        : () {
            _cancelNext();
            _scheduleHide();
            action();
          },
    icon: glyph,
  );

  Future<void> _fitMenu(BuildContext anchor) => _choose(anchor, widget.fit, [
    for (final fit in CinemaFit.values) CampusMenuItem(value: fit, label: fit.label),
  ], widget.onFit);

  Future<void> _speedMenu(BuildContext anchor) => _choose(anchor, widget.player.state.rate, [
    for (final rate in cinemaSpeeds) CampusMenuItem(value: rate, label: cinemaSpeedLabel(rate)),
  ], widget.onRate);

  Widget _ratio() => Builder(
    builder: (anchor) {
      final expand = widget.onExpandStage;
      if (expand == null) {
        return _button('画面比例', CampusIcons.aspectRatio, () => _fitMenu(anchor));
      }
      return Tooltip(
        message: '画面比例，双击调整舞台高度',
        child: Semantics(
          button: true,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => _fitMenu(anchor),
            onDoubleTap: expand,
            child: const SizedBox.square(
              dimension: 48,
              child: Center(child: CampusIcon(CampusIcons.aspectRatio, color: Colors.white)),
            ),
          ),
        ),
      );
    },
  );

  void _more(BuildContext anchor, {required bool quick, required bool ratio}) {
    unawaited(
      _choose<VoidCallback>(anchor, null, [
        CampusMenuItem(value: widget.onSettings, label: '播放设置', icon: CampusIcons.settings),
        if (!quick) CampusMenuItem(value: _quickSeek, label: '快进 80 秒', icon: CampusIcons.fastForward),
        CampusMenuItem(value: widget.onSubtitle, label: '字幕', icon: CampusIcons.captions),
        CampusMenuItem(value: () => _speedMenu(anchor), label: '倍速', icon: CampusIcons.speed),
        if (!ratio) CampusMenuItem(value: () => _fitMenu(anchor), label: '画面比例', icon: CampusIcons.aspectRatio),
        CampusMenuItem(value: widget.onOpEd, label: '片头片尾', icon: CampusIcons.skipIntro),
        if (widget.onSyncplay case final action?)
          CampusMenuItem(value: action, label: '一起看', icon: CampusIcons.switchAccount),
        CampusMenuItem(value: widget.onReload, label: '重新载入', icon: CampusIcons.sync),
      ], (action) => action()),
    );
  }

  Widget _quickButton() => SizedBox.square(
    dimension: 48,
    child: IconButton(
      tooltip: '快进 80 秒',
      padding: EdgeInsets.zero,
      onPressed: widget.opening || widget.error != null ? null : _quickSeek,
      icon: const FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(
          '+80',
          style: TextStyle(fontWeight: FontWeight.bold, color: Colors.white),
        ),
      ),
    ),
  );

  Widget _topBar(BuildContext context, double width) {
    if (_seconds case final seconds?) {
      return Row(
        children: [
          _button('返回', CampusIcons.back, widget.onBack),
          Expanded(child: Text('$seconds 秒后播放下一集', maxLines: 1, overflow: TextOverflow.ellipsis)),
          TextButton.icon(
            icon: const CampusIcon(CampusIcons.close),
            label: const Text('取消'),
            style: TextButton.styleFrom(foregroundColor: Colors.white),
            onPressed: _cancelNext,
          ),
        ],
      );
    }
    final full = widget.fullscreen;
    final wide = full && width >= 560;
    final sleep = widget.sleepLabel;
    final room = width - (widget.followButton == null ? 0 : 48) - (widget.incognito ? 14 : 0);
    final quick = !full && width >= 336;
    // 给 OP 预留位置，片头区间变化时固定其余按钮。宽度不足时优先将比例放入更多。
    final reserved = full ? 96 + campusTextWidth(context, '88:88') + CampusGap.small * 2 : (quick ? 240.0 : 192.0);
    final sleepWidth = sleep == null
        ? 0.0
        : (campusTextWidth(context, sleep) + CampusGap.tight).clamp(0.0, (room - reserved).clamp(0.0, width));
    final ratio = wide || !full && widget.onExpandStage != null && room - sleepWidth >= reserved + 48;
    final subtitle = widget.subtitle;
    return Row(
      children: [
        _button('返回', CampusIcons.back, widget.onBack),
        if (widget.incognito)
          Semantics(
            label: '无痕模式',
            child: Padding(
              padding: const EdgeInsets.only(right: 6),
              child: DecoratedBox(
                decoration: BoxDecoration(shape: BoxShape.circle, color: CampusPalette.of(context).attention),
                child: const SizedBox.square(dimension: 8),
              ),
            ),
          ),
        Expanded(
          child: full
              ? IgnorePointer(
                  child: Text(
                    subtitle.isEmpty ? widget.title : '${widget.title} · $subtitle',
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(color: Colors.white),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                )
              : const SizedBox.shrink(),
        ),
        if (full) const _MinuteClock(),
        if (wide && widget.onSyncplay != null) _button('一起看', CampusIcons.switchAccount, widget.onSyncplay),
        if (wide) _button('片头片尾', CampusIcons.skipIntro, widget.onOpEd),
        if (!full) AnimeOpEdSlot(inline: true, child: widget.opEdBar),
        if (quick) _quickButton(),
        if (!full) _danmakuButton(),
        if (widget.followButton case final button?) SizedBox.square(dimension: 48, child: button),
        if (ratio) _ratio(),
        if (sleep != null)
          SizedBox(
            width: sleepWidth,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Semantics(label: '定时关闭', child: Text(sleep, maxLines: 1)),
            ),
          ),
        if (full)
          _button('播放设置', CampusIcons.manage, widget.onSettings)
        else
          Builder(
            builder: (context) => _button('更多操作', CampusIcons.manage, () => _more(context, quick: quick, ratio: ratio)),
          ),
      ],
    );
  }

  void _toggle() {
    _cancelNext();
    _scheduleHide();
    if (_ended) {
      if (!_allowed()) return;
      setState(() => _ended = false);
      widget.onSeek(Duration.zero);
    }
    widget.onPlayPause();
  }

  Widget _bottomBar() {
    final full = widget.fullscreen;
    final immersive = widget.immersive ?? full;
    final progress = _Progress(
      key: ObjectKey(widget.player),
      player: widget.player,
      enabled: widget.error == null && !widget.opening,
      onStart: _startSeeking,
      onPreview: (target, fine) => setState(() {
        _target = target;
        _fine = fine;
      }),
      onEnd: _stopSeeking,
    );
    final playing = _playing && !_ended;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (full) progress,
        Row(
          children: [
            _button(
              playing ? '暂停' : '播放',
              playing ? CampusIcons.pause : CampusIcons.resume,
              widget.error == null && !widget.opening ? _toggle : null,
            ),
            if (widget.onNext case final next?) _button('下一集', CampusIcons.skipNext, next),
            Expanded(
              child: full
                  ? LayoutBuilder(
                      builder: (context, constraints) => SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: ConstrainedBox(
                          constraints: BoxConstraints(minWidth: constraints.maxWidth),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Row(
                                children: [
                                  AnimeOpEdSlot(inline: true, child: widget.opEdBar),
                                  _quickButton(),
                                ],
                              ),
                              Row(
                                children: [
                                  _button('选集', CampusIcons.episodes, widget.onEpisodes),
                                  if (widget.onSource case final source?) _button('换源', CampusIcons.swapDevice, source),
                                  if (widget.onComments case final action?)
                                    _button('评论', CampusIcons.messagesSelected, action),
                                  _danmakuButton(),
                                  _button('字幕', CampusIcons.captions, widget.onSubtitle),
                                  Builder(
                                    builder: (anchor) => _button('倍速', CampusIcons.speed, () => _speedMenu(anchor)),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                    )
                  : progress,
            ),
            _button(
              immersive ? '退出全屏' : '全屏',
              immersive ? CampusIcons.exitFullscreen : CampusIcons.fullscreen,
              widget.onFullscreen,
            ),
          ],
        ),
      ],
    );
  }

  Widget _feedback() {
    if (widget.error case final error?) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(child: Text(error, maxLines: 2, overflow: TextOverflow.ellipsis)),
          _button('重新载入', CampusIcons.sync, widget.onReload),
          if (widget.onSource case final source?) _button('换番源', CampusIcons.swapDevice, source),
        ],
      );
    }
    if (_target case final target?) {
      final delta = target - _origin;
      final sign = delta.isNegative ? '−' : '+';
      return FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(
          '${formatCinemaDuration(target)}  $sign${formatCinemaDuration(delta.abs())}${_fine ? '  ¼ 细调' : ''}',
        ),
      );
    }
    if (_beforeBoost != null) {
      return Text('倍速播放中 ${cinemaSpeedLabel(widget.gestures.holdSpeed)}');
    }
    if (_adjustingBrightness case final brightness?) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          CampusIcon(brightness ? CampusIcons.brightness : CampusIcons.volume, color: Colors.white),
          const SizedBox(width: CampusGap.small),
          Text('${(_level * 100).round()}%'),
        ],
      );
    }
    if (_ended && _seconds == null) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Flexible(child: Text('已看完')),
          _button('重看', CampusIcons.sync, _toggle),
          if (widget.onDetail != null) _button('返回详情', CampusIcons.back, widget.onDetail),
        ],
      );
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        const CampusLoader(size: 28, color: Colors.white),
        if (widget.opening || _slow) ...[
          const SizedBox(width: CampusGap.small),
          Flexible(
            child: Text(
              widget.opening ? '正在打开 ${widget.sourceName ?? ''}' : '缓冲较慢',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
        if (_slow && widget.onSource != null) _button('换番源', CampusIcons.swapDevice, widget.onSource),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => MediaQuery.withClampedTextScaling(
    maxScaleFactor: 1.3,
    child: SafeArea(
      bottom: widget.fullscreen,
      child: DefaultTextStyle(
        style: Theme.of(context).textTheme.bodyMedium!
            .copyWith(color: Colors.white, fontFeatures: const [FontFeature.tabularFigures()]),
        child: IconButtonTheme(
          data: const IconButtonThemeData(
            style: ButtonStyle(
              minimumSize: WidgetStatePropertyAll(Size.square(48)),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
          ),
          child: LayoutBuilder(builder: _layout),
        ),
      ),
    ),
  );

  // 开始淡出就交还画面手势。淡出后卸下进度订阅，顶栏保留追番读写状态。
  Widget _fade(bool show, Widget child, {bool maintainState = false}) => IgnorePointer(
    ignoring: !show,
    child: ExcludeFocus(
      excluding: !show,
      child: TweenAnimationBuilder<double>(
        tween: Tween(end: show ? 1.0 : 0.0),
        duration: CampusMotion.allowed(context) ? const Duration(milliseconds: 200) : Duration.zero,
        child: child,
        builder: (_, opacity, child) => Opacity(
          opacity: opacity,
          child: Visibility(visible: show || opacity > 0, maintainState: maintainState, child: child!),
        ),
      ),
    ),
  );

  Widget _layout(BuildContext context, BoxConstraints constraints) {
    final size = constraints.biggest;
    final show = _visible && !_locked;
    final ended = _ended && _seconds == null;
    final feedback =
        widget.error != null ||
        widget.busy ||
        widget.opening ||
        _target != null ||
        _beforeBoost != null ||
        _adjustingBrightness != null ||
        ended;
    final undo = _undo;
    final showLock = widget.fullscreen && _visible && widget.error == null && _seconds == null;
    return Stack(
      fit: StackFit.expand,
      children: [
        _gestures(size),
        _fade(
          show,
          Stack(
            fit: StackFit.expand,
            children: [
              const IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Colors.black87, Colors.transparent, Colors.transparent, Colors.black87],
                      stops: [0, .3, .55, 1],
                    ),
                  ),
                ),
              ),
              Align(
                alignment: Alignment.bottomCenter,
                child: CampusToastAnchor(enabled: widget.fullscreen, child: _bottomBar()),
              ),
              if (!feedback && undo == null && _seconds == null)
                AnimeOpEdSlot.unobstructed(
                  bar: widget.opEdBar,
                  child: Center(
                    child: Semantics(
                      label: _playing ? '暂停' : '播放',
                      button: true,
                      child: Material(
                        type: MaterialType.circle,
                        color: Colors.black45,
                        child: InkWell(
                          onTap: _toggle,
                          customBorder: const CircleBorder(),
                          child: SizedBox.square(
                            dimension: 56,
                            child: CampusIcon(
                              _playing ? CampusIcons.pause : CampusIcons.resume,
                              size: 32,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
        Align(alignment: Alignment.topCenter, child: _fade(show, _topBar(context, size.width), maintainState: true)),
        if (widget.fullscreen)
          _fade(
            showLock,
            CampusSmartReachAnchor(
              defaultAlignment: Alignment.centerLeft,
              leftAlignment: Alignment.centerLeft,
              rightAlignment: Alignment.centerRight,
              child: DecoratedBox(
                decoration: const BoxDecoration(shape: BoxShape.circle, color: Colors.black45),
                child: _button(_locked ? '解锁' : '锁定', _locked ? CampusIcons.lock : CampusIcons.unlock, () {
                  setState(() => _locked = !_locked);
                  _scheduleHide();
                }),
              ),
            ),
          ),
        if (feedback && !_locked)
          Align(
            alignment: Alignment.center,
            child: IgnorePointer(
              ignoring: widget.error == null && !_slow && !ended,
              child: DecoratedBox(
                decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(CampusGap.large)),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: CampusGap.medium, vertical: CampusGap.tight),
                  child: _feedback(),
                ),
              ),
            ),
          ),
        if (!_locked && !feedback)
          Padding(
            padding: EdgeInsets.only(right: showLock ? 52 : CampusGap.small, left: showLock ? 52 : CampusGap.small),
            child: Align(
              alignment: show ? Alignment.centerRight : const Alignment(1, .76),
              child: undo == null
                  ? AnimeOpEdSlot(inline: false, showIntro: !show || _seconds != null, child: widget.opEdBar)
                  : TextButton.icon(
                      onPressed: () => _quickSeek(undo: undo.origin),
                      style: TextButton.styleFrom(
                        minimumSize: const Size(48, 48),
                        foregroundColor: Colors.white,
                        backgroundColor: Colors.black54,
                      ),
                      icon: const CampusIcon(CampusIcons.undo, size: 16),
                      label: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text('已跳到 ${formatCinemaDuration(undo.target)} · 撤销', maxLines: 1),
                      ),
                    ),
            ),
          ),
      ],
    );
  }
}

// Lucide 没有弹幕图标，沿用 24dp 网格和 2dp 圆头描边，屏内三条文字错位滚动。
class _DanmakuGlyph extends CustomPainter {
  const _DanmakuGlyph();

  @override
  void paint(Canvas canvas, Size size) {
    final stroke = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    canvas
      ..drawRRect(RRect.fromLTRBR(2, 4, 22, 20, const Radius.circular(3)), stroke)
      ..drawLine(const Offset(6, 8), const Offset(12, 8), stroke)
      ..drawLine(const Offset(11, 12), const Offset(18, 12), stroke)
      ..drawLine(const Offset(6, 16), const Offset(9, 16), stroke);
  }

  @override
  bool shouldRepaint(_DanmakuGlyph oldDelegate) => false;
}

/// 仅在顶栏可见时计时，对齐下一分钟，避免为时钟重绘整层控件。
class _MinuteClock extends StatefulWidget {
  const _MinuteClock();

  @override
  State<_MinuteClock> createState() => _MinuteClockState();
}

class _MinuteClockState extends State<_MinuteClock> {
  Timer? _timer;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _timer?.cancel();
    if (TickerMode.valuesOf(context).enabled) _schedule();
  }

  void _schedule() {
    final now = DateTime.now().toUtc();
    final next = DateTime.utc(now.year, now.month, now.day, now.hour, now.minute + 1);
    _timer = Timer(next.difference(now), () {
      setState(_schedule);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: CampusGap.small),
    child: Text(formatCampusClock(DateTime.now().toUtc())),
  );
}

class _Progress extends StatefulWidget {
  const _Progress({
    super.key,
    required this.player,
    required this.enabled,
    required this.onStart,
    required this.onPreview,
    required this.onEnd,
  });
  final CinemaEngine player;
  final bool enabled;
  final VoidCallback onStart;
  final void Function(Duration, bool) onPreview;
  final ValueChanged<Duration?> onEnd;

  @override
  State<_Progress> createState() => _ProgressState();
}

class _ProgressState extends State<_Progress> {
  static const _inset = CampusGap.medium;
  double? _drag;
  int? _pointer;
  double _downY = 0;
  Duration _length = Duration.zero;

  void _preview(double value, {bool fine = false}) {
    final fraction = value.clamp(0.0, 1.0);
    setState(() => _drag = fraction);
    widget.onPreview(_length * fraction, fine);
  }

  void _end(PointerEvent event) {
    if (!mounted || event.pointer != _pointer) return;
    final fraction = _drag;
    _pointer = null;
    setState(() => _drag = null);
    widget.onEnd(widget.enabled && event is PointerUpEvent && fraction != null ? _length * fraction : null);
  }

  Widget _track(Duration total, double fraction, List<(double, double)> cached) {
    final enabled = widget.enabled && total.inMilliseconds > 0;
    final dragging = _drag != null;
    final height = dragging ? 6.0 : 4.0;
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth - _inset * 2;
        final active = enabled && width > 0;
        // 键盘和读屏沿用 Slider。触摸按每次移动的增量换算，切入和退出细调都不跳位。
        return Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown: (event) {
            if (!active || _pointer != null) return;
            _pointer = event.pointer;
            _length = total;
            _downY = event.position.dy;
            widget.onStart();
            _preview((event.localPosition.dx - _inset) / width);
          },
          onPointerMove: (event) {
            if (!mounted || _pointer != event.pointer || width <= 0) return;
            final fine = event.position.dy - _downY >= 80;
            _preview(_drag! + event.delta.dx / width * (fine ? .25 : 1), fine: fine);
          },
          onPointerCancel: _end,
          onPointerUp: _end,
          child: CustomPaint(
            painter: _CachePainter(cached, height),
            child: SliderTheme(
              data: SliderTheme.of(context).copyWith(
                trackHeight: height,
                trackShape: const RectangularSliderTrackShape(),
                thumbShape: RoundSliderThumbShape(enabledThumbRadius: dragging ? 10 : 7),
                overlayShape: SliderComponentShape.noOverlay,
              ),
              child: Slider(
                padding: const EdgeInsets.symmetric(horizontal: _inset),
                activeColor: CampusPalette.of(context).accent,
                inactiveColor: Colors.white24,
                thumbColor: Colors.white,
                semanticFormatterCallback: (value) =>
                    '看到 ${formatCinemaDuration(total * value)}，共 ${formatCinemaDuration(total)}',
                value: fraction,
                onChanged: active
                    ? (value) {
                        if (_pointer != null) return;
                        widget.onStart();
                        widget.onEnd(total * value);
                      }
                    : null,
              ),
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final player = widget.player;
    return ValueListenableBuilder(
      valueListenable: player.seekable,
      builder: (context, ranges, _) => StreamBuilder(
        stream: player.stream.duration,
        initialData: player.state.duration,
        builder: (context, duration) => StreamBuilder(
          stream: player.stream.position,
          initialData: player.state.position,
          builder: (context, position) {
            final total = duration.requireData;
            final at = position.requireData;
            final fraction =
                _drag ?? (total.inMilliseconds > 0 ? (at.inMilliseconds / total.inMilliseconds).clamp(0.0, 1.0) : 0.0);
            final cached = cinemaCachedSpans(ranges, duration: total, position: at, bufferEnd: player.state.buffer);
            String time(Duration value) => total.inMilliseconds > 0 ? formatCinemaDuration(value) : '--:--';
            return SizedBox(
              height: 48,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final stamp = time(total);
                  final stampWidth = campusTextWidth(context, stamp);
                  final current = time(total * fraction);
                  final currentWidth = campusTextWidth(context, current);
                  final horizontal = constraints.maxWidth >= 360 ? CampusGap.medium : 0.0;
                  final space = constraints.maxWidth - horizontal * 2 - 64;
                  return Padding(
                    padding: EdgeInsets.symmetric(horizontal: horizontal),
                    child: Row(
                      children: [
                        if (space >= currentWidth) Text(current, maxLines: 1),
                        Expanded(child: _track(total, fraction, cached)),
                        if (space >= currentWidth + stampWidth) Text(stamp, maxLines: 1),
                      ],
                    ),
                  );
                },
              ),
            );
          },
        ),
      ),
    );
  }
}

class _CachePainter extends CustomPainter {
  const _CachePainter(this.spans, this.height);
  final List<(double, double)> spans;
  final double height;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = Colors.white38
      ..strokeWidth = height;
    final width = size.width - CampusGap.medium * 2;
    for (final (start, end) in spans) {
      Offset at(double fraction) => Offset(CampusGap.medium + width * fraction, size.height / 2);
      canvas.drawLine(at(start), at(end), paint);
    }
  }

  @override
  bool shouldRepaint(_CachePainter oldDelegate) => spans != oldDelegate.spans || height != oldDelegate.height;
}
