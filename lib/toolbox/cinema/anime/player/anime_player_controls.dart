import 'dart:async';

import 'package:flutter/material.dart';

import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_oped_bar.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_player_overlays.dart';
import 'package:superxd/toolbox/cinema/cinema_engine.dart';
import 'package:superxd/toolbox/cinema/cinema_player_chrome.dart';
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
    this.canComplete,
    this.onSource,
    this.error,
    this.chromeKey,
    this.panelOpen = false,
    this.baseRate,
    this.onCancelSwitch,
    this.danmakuEnabled = false,
    required this.onToggleDanmaku,
    this.onSpeedAndFit,
    this.onSleep,
    this.onLockChanged,
  });

  final AnimePlayerGestures gestures;
  final CinemaEngine player;
  final String title, subtitle;
  final String? error, sourceName, sleepLabel;
  final bool drawerOpen, incognito, opening;
  final bool? immersive;
  final GlobalKey<PlayerChromeState>? chromeKey;
  final bool panelOpen;
  final double? baseRate;
  final VoidCallback? onCancelSwitch;
  final bool danmakuEnabled;
  final VoidCallback onToggleDanmaku;
  final VoidCallback? onSpeedAndFit, onSleep;
  final ValueChanged<bool>? onLockChanged;
  final bool Function()? canSeek;
  final Future<bool> Function(Duration)? onQuickSeek;
  final bool fullscreen, busy, autoNext;
  final bool Function()? autoNextAllowed, canComplete;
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
  final _localKey = GlobalKey<PlayerChromeState>();
  GlobalKey<PlayerChromeState> get _chrome => widget.chromeKey ?? _localKey;
  Timer? _next, _slowTimer, _undoTimer;
  bool _menu = false, _slow = false, _ended = false;
  bool _routeVisible = true;
  int _jumpId = 0, _mediaRevision = 0;
  ({Duration origin, Duration target})? _undo;
  late bool _playing;
  int? _seconds;

  bool get _enabled => widget.error == null && !widget.opening;
  bool get _panelOpen => _menu || widget.panelOpen || !_routeVisible;
  double get _speed => widget.baseRate ?? widget.player.state.rate;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _bind();
    _watchLoading();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _routeVisible = ModalRoute.isCurrentOf(context) != false;
    if (!_routeVisible) _stopCountdown();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _cancelNext();
  }

  @override
  void didUpdateWidget(AnimePlayerControls oldWidget) {
    super.didUpdateWidget(oldWidget);
    final changed = widget.player != oldWidget.player;
    if (changed || oldWidget.subtitle != widget.subtitle || oldWidget.title != widget.title) {
      _mediaRevision++;
      _stopCountdown();
      _resetQuickSeek();
      _ended = false;
    }
    if (changed) {
      unawaited(_playingEvents.cancel());
      unawaited(_completionEvents.cancel());
      _bind();
    }
    if (_seconds != null && !_canContinue) _stopCountdown();
    if (changed || widget.busy != oldWidget.busy || widget.opening != oldWidget.opening) _watchLoading();
  }

  void _watchLoading() {
    _slowTimer?.cancel();
    _slow = false;
    if (!widget.busy && !widget.opening) return;
    _slowTimer = Timer(Duration(seconds: widget.opening ? 8 : 15), () {
      if (mounted) setState(() => _slow = true);
    });
  }

  bool get _canContinue {
    final state = WidgetsBinding.instance.lifecycleState;
    final controls = _chrome.currentState;
    return (state == null || state == AppLifecycleState.resumed) &&
        !_panelOpen &&
        !widget.drawerOpen &&
        controls != null &&
        !controls.holding &&
        !controls.locked &&
        widget.canComplete?.call() != false &&
        widget.autoNext &&
        (widget.autoNextAllowed?.call() ?? true) &&
        widget.onNext != null &&
        widget.onCancelSwitch == null &&
        _enabled;
  }

  void _bind() {
    final player = widget.player;
    _playing = player.state.playing;
    _playingEvents = player.stream.playing.listen((playing) {
      if (!mounted || widget.player != player) return;
      setState(() {
        _playing = playing;
        if (playing) {
          _ended = false;
          _stopCountdown();
        }
      });
    });
    _completionEvents = player.stream.completed.listen((done) {
      if (!mounted || widget.player != player) return;
      if (!done) {
        setState(() {
          _ended = false;
          _stopCountdown();
        });
        return;
      }
      if (_seconds != null || widget.canComplete?.call() == false) return;
      setState(() {
        _playing = false;
        _ended = true;
        _resetQuickSeek();
        if (_canContinue) _seconds = 8;
      });
      if (_seconds == null) return;
      // 在倒数开始、倒数中和实际切集前都复核。菜单即使在一秒内打开再关闭也会撤销倒数。
      _next = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!_canContinue) return _cancelNext();
        if (_seconds! > 1) {
          setState(() => _seconds = _seconds! - 1);
        } else {
          _cancelNext();
          if (_canContinue) (widget.onAutoNext ?? widget.onNext)?.call();
        }
      });
    });
  }

  void _stopCountdown() {
    _next?.cancel();
    _seconds = null;
  }

  void _cancelNext() {
    if (_seconds != null) setState(_stopCountdown);
  }

  void _interact() {
    _cancelNext();
    if (_undo != null) setState(_resetQuickSeek);
  }

  void _seek(Duration target) {
    _interact();
    if (_ended && target < widget.player.state.duration) setState(() => _ended = false);
    widget.onSeek(target);
  }

  void _toggle() {
    _cancelNext();
    _chrome.currentState?.wake();
    if (_ended) {
      if (!_allowed()) return;
      _seek(Duration.zero);
    }
    widget.onPlayPause();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _stopCountdown();
    _slowTimer?.cancel();
    _undoTimer?.cancel();
    unawaited(_playingEvents.cancel());
    unawaited(_completionEvents.cancel());
    super.dispose();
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
    _chrome.currentState?.wake();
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

  void _run(VoidCallback action) {
    _cancelNext();
    _chrome.currentState?.wake();
    action();
  }

  Widget _button(String tip, IconData icon, VoidCallback? action) => _actionButton(
    tip,
    CampusIcon(icon, color: action == null ? Colors.white38 : Colors.white),
    action,
  );

  Widget _actionButton(String tip, Widget glyph, VoidCallback? action) => SizedBox.square(
    dimension: 48,
    child: IconButton(
      tooltip: tip,
      padding: EdgeInsets.zero,
      onPressed: action == null ? null : () => _run(action),
      icon: glyph,
    ),
  );

  Widget _quickButton() => _actionButton(
    '快进 80 秒',
    Text('+80', style: TextStyle(fontWeight: FontWeight.bold, color: _enabled ? Colors.white : Colors.white38)),
    _enabled ? _quickSeek : null,
  );

  Widget _danmakuToggle() => _actionButton(
    widget.danmakuEnabled ? '关闭弹幕' : '开启弹幕',
    CustomPaint(
      size: const Size.square(24),
      painter: _DanmakuGlyph(widget.danmakuEnabled, _enabled),
    ),
    _enabled ? widget.onToggleDanmaku : null,
  );

  Widget _danmakuSettings() => _button('弹幕设置', CampusIcons.filter, _enabled ? widget.onDanmaku : null);

  void _speedAndFit() {
    _cancelNext();
    final open = widget.onSpeedAndFit;
    if (widget.fullscreen && open != null) return _run(open);
    final speed = _speed;
    final fit = widget.fit;
    unawaited(_sheet('倍速与画面', (sheet) => PlayerSpeedFit(
      speed: speed,
      fit: fit,
      onRate: (rate) => Navigator.pop<VoidCallback>(sheet, () => widget.onRate(rate)),
      onFit: (value) => Navigator.pop<VoidCallback>(sheet, () => widget.onFit(value)),
    )));
  }

  void _more({required bool episodes}) {
    final full = widget.fullscreen;
    final items = <(String, IconData, VoidCallback)>[
      if (episodes) ('选集', CampusIcons.episodes, widget.onEpisodes),
      if (_enabled) ('弹幕设置', CampusIcons.filter, widget.onDanmaku),
      if (_enabled) ('画面比例', CampusIcons.aspectRatio, _speedAndFit),
      if (widget.onExpandStage case final expand?) ('展开画面', CampusIcons.fullscreen, expand),
      if (_enabled) ('字幕', CampusIcons.captions, widget.onSubtitle),
      if (_enabled) ('片头片尾', CampusIcons.skipIntro, widget.onOpEd),
      if (full && _enabled) ('快进 80 秒', CampusIcons.fastForward, _quickSeek),
      if (full && widget.onSource != null) ('换源', CampusIcons.swapDevice, widget.onSource!),
      if (full && widget.onComments != null) ('评论', CampusIcons.messagesSelected, widget.onComments!),
      if (widget.onSyncplay case final room? when _enabled) ('一起看', CampusIcons.switchAccount, room),
      if (!widget.opening) ('播放设置', CampusIcons.settings, widget.onSettings),
      if (!widget.opening && widget.onCancelSwitch == null) ('重新载入', CampusIcons.sync, widget.onReload),
    ];
    unawaited(_sheet('更多操作', (sheet) => Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (label, icon, action) in items)
          TextButton.icon(
            style: TextButton.styleFrom(
              minimumSize: const Size.square(48),
              alignment: Alignment.centerLeft,
            ),
            icon: CampusIcon(icon),
            label: Text(label),
            onPressed: () => Navigator.pop(sheet, action),
          ),
      ],
    )));
  }

  /// 浮层只返回操作。切集、撤回工作区或播放页已经离开时，旧操作不再执行。
  Future<void> _sheet(String title, WidgetBuilder content) async {
    if (_menu) return;
    final revision = _mediaRevision;
    final full = widget.fullscreen;
    setState(() => _menu = true);
    VoidCallback? action;
    try {
      action = await showAnimePlayerSheet<VoidCallback>(
        context: context,
        builder: (sheet) {
          final panel = MediaQuery.withClampedTextScaling(
            maxScaleFactor: 1.3,
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: CampusGap.small, vertical: CampusGap.tight),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      const SizedBox(width: CampusGap.small),
                      Expanded(child: Text(title)),
                      IconButton(
                        tooltip: '关闭',
                        onPressed: () => Navigator.pop(sheet),
                        constraints: const BoxConstraints.tightFor(width: 48, height: 48),
                        icon: const CampusIcon(CampusIcons.close),
                      ),
                    ],
                  ),
                  content(sheet),
                ],
              ),
            ),
          );
          if (!full) return CampusSheetPanel(child: panel);
          return LayoutBuilder(
            builder: (_, constraints) => Stack(
              fit: StackFit.expand,
              children: [
                ModalBarrier(color: Colors.transparent, onDismiss: () => Navigator.pop(sheet)),
                Positioned(
                  right: 0,
                  top: 0,
                  bottom: 0,
                  width: playerDrawerWidth(constraints.maxWidth),
                  child: PlayerDrawerTheme(child: SafeArea(child: panel)),
                ),
              ],
            ),
          );
        },
      );
    } catch (error, stack) {
      campusLog('[AnimePlayer] action=menu errorType=${error.runtimeType}\n$stack');
      if (mounted) showCampusToast(context, '无法打开菜单');
    } finally {
      if (mounted) setState(() => _menu = false);
    }
    if (mounted && revision == _mediaRevision && ModalRoute.isCurrentOf(context) != false) action?.call();
  }

  Widget _title() {
    final subtitle = widget.subtitle;
    return Expanded(
      child: Text(
        subtitle.isEmpty ? widget.title : widget.fullscreen ? '${widget.title} · $subtitle' : subtitle,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
    );
  }

  Widget _timer(BuildContext context, double width) {
    final sleep = widget.sleepLabel;
    final action = widget.onSleep ?? widget.onSettings;
    if (sleep == null || width < 616 || widget.opening) {
      return _button('定时关闭', CampusIcons.timer, widget.opening ? null : action);
    }
    final measured = campusTextWidth(context, sleep) + CampusGap.large;
    return Tooltip(
      message: '定时关闭',
      child: SizedBox(
        height: 48,
        width: measured.clamp(48.0, 120.0),
        child: TextButton(
          onPressed: () => _run(action),
          style: TextButton.styleFrom(foregroundColor: Colors.white, padding: EdgeInsets.zero),
          child: Text(sleep, maxLines: 1, style: DefaultTextStyle.of(context).style),
        ),
      ),
    );
  }

  Widget _top(BuildContext context, BoxConstraints constraints) {
    final full = widget.fullscreen;
    final width = constraints.maxWidth;
    final wide = full && width >= 552;
    final showOp = !wide && (width >= 300 || widget.onCancelSwitch == null);
    return Row(
      children: [
        _button('返回', CampusIcons.back, widget.onBack),
        if (widget.incognito)
          Semantics(
            label: '无痕模式',
            child: Padding(
              padding: const EdgeInsets.only(right: CampusGap.tight),
              child: DecoratedBox(
                decoration: BoxDecoration(shape: BoxShape.circle, color: CampusPalette.of(context).attention),
                child: const SizedBox.square(dimension: 8),
              ),
            ),
          ),
        _title(),
        if (widget.onCancelSwitch case final cancel?) _button('取消载入', CampusIcons.stop, cancel),
        if (wide) ...[
          if (width >= 616 || widget.onCancelSwitch == null) const _MinuteClock(),
          _timer(context, width),
          if (widget.onSource case final source?) _button('换源', CampusIcons.swapDevice, source),
          if (widget.onComments case final comments?) _button('评论', CampusIcons.messagesSelected, comments),
          if (widget.onSyncplay case final room?) _button('一起看', CampusIcons.switchAccount, _enabled ? room : null),
          if (width < 616) _danmakuSettings(),
        ],
        if (showOp) AnimeOpEdSlot(inline: true, child: widget.opEdBar),
        if (!full) _quickButton(),
        if (widget.followButton case final follow?) SizedBox.square(dimension: 48, child: follow),
        if (wide) _button('播放设置', CampusIcons.settings, widget.opening ? null : widget.onSettings),
        if (!full || width < 296)
          _button('更多操作', CampusIcons.manage, widget.opening && !full ? null : () => _more(episodes: full)),
      ],
    );
  }

  // [人工决策-2026-12-30 18:45:00] 动漫底栏直接切弹幕与倍速，横屏并排选集和比例。
  // 保留全画面双击播放或暂停。调节竖版视频改用更多操作里的展开画面。
  Widget _bottom(BuildContext context, BoxConstraints constraints) {
    final full = widget.fullscreen;
    final immersive = widget.immersive ?? full;
    final width = constraints.maxWidth;
    final wide = full && width >= 552;
    final compact = full && !wide;
    final next = widget.onNext != null;
    final episodes = full && (!compact || width >= (next ? 344 : 296));
    final more = compact && width >= 296;
    // 为时刻留出至少 64dp，余下空间优先让倍速键用标准宽度。紧凑模式只保留按钮。
    final slots = 3 + (next ? 1 : 0) + (episodes ? 1 : 0) + (more ? 1 : 0) +
        (wide ? (width >= 616 ? 5 : 4) : 0);
    final room = width - slots * 48 - (compact ? 0 : 64);
    final speedWidth = room < 72 ? room.clamp(48.0, 72.0) : null;
    final playing = _playing && !_ended;
    return Row(
      mainAxisAlignment: compact ? MainAxisAlignment.spaceBetween : MainAxisAlignment.start,
      children: [
        _button(playing ? '暂停' : '播放', playing ? CampusIcons.pause : CampusIcons.resume, _enabled ? _toggle : null),
        if (next) _button('下一集', CampusIcons.skipNext, widget.onNext),
        if (!compact)
          Expanded(
            child: Row(
              children: [
                Flexible(child: PlayerTime(player: widget.player)),
                if (wide) ...[
                  _danmakuToggle(),
                  if (width >= 616) _danmakuSettings(),
                  SizedBox.square(dimension: 48, child: AnimeOpEdSlot(inline: true, child: widget.opEdBar)),
                  _quickButton(),
                ],
              ],
            ),
          ),
        if (!wide) _danmakuToggle(),
        if (wide) _button('字幕', CampusIcons.captions, _enabled ? widget.onSubtitle : null),
        PlayerSpeedButton(speed: _speed, width: speedWidth, onPressed: _enabled ? _speedAndFit : null),
        if (episodes) _button('选集', CampusIcons.episodes, widget.onEpisodes),
        if (more) _button('更多操作', CampusIcons.manage, () => _more(episodes: !episodes)),
        if (wide) _button('画面比例', CampusIcons.aspectRatio, _enabled ? _speedAndFit : null),
        _button(
          immersive ? '退出全屏' : '全屏',
          immersive ? CampusIcons.exitFullscreen : CampusIcons.fullscreen,
          widget.onFullscreen,
        ),
      ],
    );
  }

  Widget? _status() {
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
    if (_seconds case final seconds?) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(child: Text('$seconds 秒后播放下一集', maxLines: 1, overflow: TextOverflow.ellipsis)),
          TextButton.icon(
            icon: const CampusIcon(CampusIcons.close, color: Colors.white),
            label: const Text('取消'),
            style: TextButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: CampusGap.small),
              foregroundColor: Colors.white,
              minimumSize: const Size.square(48),
            ),
            onPressed: _cancelNext,
          ),
        ],
      );
    }
    if (_ended) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Flexible(child: Text('已看完')),
          _button('重看', CampusIcons.sync, _toggle),
          if (widget.onDetail != null) _button('返回详情', CampusIcons.back, widget.onDetail),
        ],
      );
    }
    if (!widget.opening && (!widget.busy || widget.onCancelSwitch != null)) return null;
    return IgnorePointer(
      ignoring: !_slow || widget.onSource == null,
      child: Row(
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
      ),
    );
  }

  Widget? _replacement() {
    final undo = _undo;
    if (undo == null) return null;
    return TextButton.icon(
      onPressed: () => _quickSeek(undo: undo.origin),
      style: TextButton.styleFrom(
        minimumSize: const Size.square(48),
        foregroundColor: Colors.white,
        backgroundColor: Colors.black54,
      ),
      icon: const CampusIcon(CampusIcons.undo, size: 16),
      label: FittedBox(
        fit: BoxFit.scaleDown,
        child: Text('已跳到 ${formatCinemaDuration(undo.target)} · 撤销', maxLines: 1),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => PlayerChrome(
    key: _chrome,
    player: widget.player,
    playing: _playing && !_ended,
    fullscreen: widget.fullscreen,
    top: LayoutBuilder(builder: _top),
    bottom: LayoutBuilder(builder: _bottom),
    onPlayPause: _toggle,
    onSeek: _seek,
    onTemporaryRate: widget.onTemporaryRate,
    baseRate: widget.baseRate,
    canSeek: _allowed,
    holdSpeed: widget.gestures.holdSpeed,
    doubleTapPlayback: widget.gestures.doubleTapPlayback,
    volumeOnLeft: widget.gestures.volumeOnLeft,
    drawerOpen: widget.drawerOpen || _menu && widget.fullscreen,
    panelOpen: _panelOpen,
    holdAutoHide: widget.busy || !_enabled,
    keepVisible: _ended || widget.onCancelSwitch != null,
    // 首开只有候选，失败时会连同控件一起撤回。锁定只能进入可解锁的当前会话。
    allowLock: _enabled && _seconds == null,
    onLockChanged: widget.onLockChanged,
    gesturesEnabled: _enabled,
    mediaId: _mediaRevision,
    onInteraction: _interact,
    status: _status(),
    centerReplacement: _replacement(),
    wrapCenter: (child) => AnimeOpEdSlot.unobstructed(bar: widget.opEdBar, child: child),
    floating: (visible) => AnimeOpEdSlot(inline: false, showIntro: !visible, child: widget.opEdBar),
  );
}

// Lucide 没有弹幕图标，沿用 24dp 网格和 2dp 圆头描边，关闭时加斜杠。
class _DanmakuGlyph extends CustomPainter {
  const _DanmakuGlyph(this.enabled, this.available);
  final bool enabled, available;

  @override
  void paint(Canvas canvas, Size size) {
    final stroke = Paint()
      ..color = available ? Colors.white : Colors.white38
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    canvas
      ..drawRRect(RRect.fromLTRBR(2, 4, 22, 20, const Radius.circular(3)), stroke)
      ..drawLine(const Offset(6, 8), const Offset(12, 8), stroke)
      ..drawLine(const Offset(11, 12), const Offset(18, 12), stroke)
      ..drawLine(const Offset(6, 16), const Offset(9, 16), stroke);
    if (!enabled) canvas.drawLine(const Offset(2, 2), const Offset(22, 22), stroke);
  }

  @override
  bool shouldRepaint(_DanmakuGlyph oldDelegate) => enabled != oldDelegate.enabled || available != oldDelegate.available;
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
