import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:screen_brightness/screen_brightness.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_motion.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/toolbox/cinema/cinema_engine.dart';
import 'package:superxd/toolbox/cinema/cinema_player_panel.dart';
import 'package:superxd/toolbox/cinema/cinema_player_progress.dart';
import 'package:superxd/toolbox/cinema/cinema_poster.dart';

export 'package:superxd/toolbox/cinema/cinema_player_panel.dart';
export 'package:superxd/toolbox/cinema/cinema_player_progress.dart' show cinemaCachedSpans;

// [人工决策-2026-12-30 18:45:00] 两套播放器的锁键固定在左侧，取消握姿跟随。
// 中部为后退十秒、播放或暂停、前进十秒。全画面双击仍为播放或暂停。
// 全屏倍速和画面比例放下栏，横屏抽屉用当前配色的深色版，竖屏弹层跟随应用。
// 锁定时第一次返回唤醒解锁键，两秒内再次返回解锁并退出全屏。

/// 播放、跳转和倍速交回当前媒体的宿主，手势预览与控件显隐由两套播放器共用。
class PlayerChrome extends StatefulWidget {
  const PlayerChrome({
    super.key,
    required this.player,
    required this.playing,
    required this.fullscreen,
    required this.top,
    required this.bottom,
    required this.onPlayPause,
    required this.onSeek,
    required this.onTemporaryRate,
    this.baseRate,
    this.canSeek,
    this.holdSpeed = cinemaLongPressSpeed,
    this.doubleTapPlayback = true,
    this.volumeOnLeft = false,
    this.drawerOpen = false,
    this.panelOpen = false,
    this.keepVisible = false,
    this.holdAutoHide = false,
    this.allowLock = true,
    this.gesturesEnabled = true,
    this.mediaId,
    this.onInteraction,
    this.onHide,
    this.onLockChanged,
    this.seekable,
    this.status,
    this.centerReplacement,
    this.wrapCenter,
    this.floating,
  });

  final CinemaEngine player;
  final bool playing, fullscreen;
  final Widget top, bottom;
  final VoidCallback onPlayPause;
  final ValueChanged<Duration> onSeek;
  final ValueChanged<double> onTemporaryRate;
  final double? baseRate;
  final bool Function()? canSeek;
  final double holdSpeed;
  final bool doubleTapPlayback, volumeOnLeft, drawerOpen, panelOpen;
  final bool keepVisible, holdAutoHide, allowLock, gesturesEnabled;
  final Object? mediaId;
  final VoidCallback? onInteraction, onHide;
  final ValueChanged<bool>? onLockChanged;
  final ValueListenable<List<(Duration, Duration)>?>? seekable;
  final Widget? status, centerReplacement;
  final Widget Function(Widget child)? wrapCenter;
  final Widget Function(bool visible)? floating;

  @override
  State<PlayerChrome> createState() => PlayerChromeState();
}

enum _Motion { rail, horizontal, brightness, volume, speed, ignored }

class PlayerChromeState extends State<PlayerChrome> with WidgetsBindingObserver {
  Timer? _hide, _dismissLevel, _backWindow;
  bool _visible = true, _locked = false, _accessible = false;
  bool _foreground = true, _adjustedBrightness = false;
  double? _brightness;
  double _level = 0;
  bool? _levelIsBrightness;
  bool _levelFading = false;
  final _pressed = <int>{};
  int? _pointer;
  Offset _start = Offset.zero;
  _Motion? _motion;
  VoidCallback? _restoreSpeed;
  Duration? _preview;
  Duration _origin = Duration.zero, _length = Duration.zero;
  double _railWidth = 0, _fraction = 0;
  bool _fine = false, _railInEdge = false;
  (Size, EdgeInsets)? _window;

  bool get locked => _locked;
  bool get visible => _visible;
  bool get holding => _pointer != null || widget.drawerOpen || widget.panelOpen || !_foreground;
  bool get _enabled => widget.gesturesEnabled && !_locked && _foreground && !widget.drawerOpen && !widget.panelOpen;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final state = WidgetsBinding.instance.lifecycleState;
    _foreground = state == null || state == AppLifecycleState.resumed;
    unawaited(_readBrightness());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 横屏翻转半圈可能只有挖孔换边，仍要撤销旧触摸。
    final window = (MediaQuery.sizeOf(context), MediaQuery.paddingOf(context));
    _horizontal.gestureSettings = MediaQuery.gestureSettingsOf(context);
    final accessible = MediaQuery.accessibleNavigationOf(context);
    if (_window != null && _window != window) _reset();
    if (_window != window || _accessible != accessible) {
      _window = window;
      _accessible = accessible;
      if (_accessible && !_locked) _visible = true;
      _scheduleHide();
    }
  }

  @override
  void didUpdateWidget(PlayerChrome oldWidget) {
    super.didUpdateWidget(oldWidget);
    final changed = widget.player != oldWidget.player || widget.mediaId != oldWidget.mediaId;
    final layout = oldWidget.fullscreen != widget.fullscreen;
    final panels = widget.drawerOpen != oldWidget.drawerOpen || widget.panelOpen != oldWidget.panelOpen;
    if (changed || layout || panels || widget.gesturesEnabled != oldWidget.gesturesEnabled) {
      _reset();
      if (layout || changed) _backWindow?.cancel();
      if (!widget.fullscreen) _locked = false;
      if (!_locked) _visible = true;
    }
    if (changed || layout || panels ||
        widget.playing != oldWidget.playing ||
        widget.keepVisible != oldWidget.keepVisible ||
        widget.holdAutoHide != oldWidget.holdAutoHide ||
        widget.gesturesEnabled != oldWidget.gesturesEnabled) {
      if (!_locked && (!widget.playing || widget.keepVisible)) _visible = true;
      if (!_locked || changed || layout || panels) _scheduleHide();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (!_foreground) _backWindow?.cancel();
    cancelInteraction();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _hide?.cancel();
    _backWindow?.cancel();
    _horizontal.dispose();
    _reset();
    if (_adjustedBrightness) {
      unawaited(_adjust('brightness_reset', ScreenBrightness.instance.resetApplicationScreenBrightness));
    }
    super.dispose();
  }

  void _scheduleHide() {
    _hide?.cancel();
    if (!_visible || holding || (!_locked && (_accessible || !widget.playing || widget.keepVisible || widget.holdAutoHide))) return;
    _hide = Timer(cinemaControlsHide, () {
      if (!mounted || holding) return;
      setState(() => _visible = false);
      if (!_locked) widget.onHide?.call();
    });
  }

  void wake() {
    if (!mounted) return;
    if (!_visible) setState(() => _visible = true);
    _scheduleHide();
  }

  void _tap() {
    if (_locked || !_visible || widget.keepVisible) return wake();
    setState(() => _visible = false);
    _hide?.cancel();
    widget.onHide?.call();
  }

  void _toggleLock() {
    // IgnorePointer 只能阻止新的命中，锁定前已按下的操作必须同步撤销。
    for (final pointer in _pressed) {
      GestureBinding.instance.cancelPointer(pointer);
    }
    _reset();
    if (_backWindow?.isActive ?? false) hideCampusToast();
    _backWindow?.cancel();
    setState(() {
      _locked = !_locked;
      _visible = true;
    });
    widget.onLockChanged?.call(_locked);
    if (_locked) widget.onInteraction?.call();
    _scheduleHide();
  }

  /// 消费首次返回。再次返回时已清锁，页面接着完成方向租约与抽屉收尾。
  bool guardBack() {
    if (!_locked || !widget.fullscreen) return false;
    if (_backWindow?.isActive ?? false) {
      _toggleLock();
      return false;
    }
    wake();
    showCampusToast(context, '再按一次退出全屏');
    _backWindow = Timer(const Duration(seconds: 2), () {
      _backWindow = null;
      hideCampusToast();
    });
    return true;
  }

  Future<void> _readBrightness() async {
    try {
      final level = await ScreenBrightness.instance.application;
      _brightness ??= level;
    } catch (error, stack) {
      campusLog('[PlayerChrome] action=read_brightness errorType=${error.runtimeType}\n$stack');
    }
  }

  Future<void> _adjust(String action, Future<void> Function() update) async {
    try {
      await update();
    } catch (error, stack) {
      campusLog('[PlayerChrome] action=$action errorType=${error.runtimeType}\n$stack');
      if (mounted && _levelIsBrightness != null) {
        setState(() => _levelIsBrightness = null);
        showCampusToast(context, '调节失败');
      }
    }
  }

  void _reset({bool keepLevel = false}) {
    _pointer = null;
    _motion = null;
    _preview = null;
    _fine = false;
    _dismissLevel?.cancel();
    if (!keepLevel) _levelIsBrightness = null;
    _levelFading = false;
    final restore = _restoreSpeed;
    _restoreSpeed = null;
    restore?.call();
  }

  void cancelInteraction() {
    if (!mounted) return;
    setState(_reset);
    _scheduleHide();
  }

  // 画面和进度轨共用识别器，仅负责与 iOS 跟手返回竞争。预览、取消和松手提交仍由原始指针处理。
  final _horizontal = HorizontalDragGestureRecognizer()..onUpdate = (_) {};

  bool _take(PointerDownEvent event, bool inEdge) {
    if (!_enabled || _pointer != null) return false;
    if (!inEdge) _horizontal.addPointer(event);
    _pointer = event.pointer;
    _start = event.position;
    _hide?.cancel();
    return true;
  }

  void _begin(_Motion motion) {
    _motion = motion;
    _dismissLevel?.cancel();
    _levelIsBrightness = null;
    _levelFading = false;
    _origin = widget.player.state.position;
    _length = widget.player.state.duration;
    widget.onInteraction?.call();
  }

  void _speed() {
    if (!_enabled || _pointer == null || _motion != null || !widget.playing || widget.holdSpeed <= 0) return;
    _begin(_Motion.speed);
    final restore = widget.baseRate ?? widget.player.state.rate;
    final change = widget.onTemporaryRate;
    setState(() => _restoreSpeed = () => change(restore));
    change(widget.holdSpeed);
  }

  void _end(PointerEvent event) {
    if (!mounted || _pointer != event.pointer) return;
    if (_motion == null && _levelIsBrightness == null) {
      _pointer = null;
      _scheduleHide();
      return;
    }
    final released = event is PointerUpEvent && _enabled;
    final target = released ? _preview : null;
    final keep = released && (_motion == _Motion.volume || _motion == _Motion.brightness);
    setState(() => _reset(keepLevel: keep));
    if (keep) {
      _dismissLevel = Timer(const Duration(milliseconds: 600), () {
        if (mounted) setState(() => _levelFading = true);
      });
    }
    if (target != null) _seek(target);
    _scheduleHide();
  }

  void _seek(Duration target) {
    if (!_enabled || widget.canSeek?.call() == false) return;
    final length = widget.player.state.duration;
    if (length <= Duration.zero) return;
    widget.onSeek(Duration(microseconds: target.inMicroseconds.clamp(0, length.inMicroseconds)));
    _scheduleHide();
  }

  void _step(Duration target) {
    widget.onInteraction?.call();
    _seek(target);
  }

  bool _nearEdge(Offset point, Size size, EdgeInsets system) =>
      point.dx < system.left.clamp(24.0, 40.0) ||
      size.width - point.dx < system.right.clamp(24.0, 40.0) ||
      point.dy < 24 || size.height - point.dy < 24;

  void _railDown(PointerDownEvent event, double width, bool inEdge) {
    if (width <= 0 || !_take(event, inEdge)) return;
    _begin(_Motion.rail);
    _railWidth = width;
    _railInEdge = inEdge;
    _fraction = (event.localPosition.dx / width).clamp(0.0, 1.0);
    setState(() => _preview = _length * _fraction);
  }

  void _railMove(PointerMoveEvent event) {
    if (_pointer != event.pointer || _motion != _Motion.rail || _railWidth <= 0) return;
    // 系统手势区可能比进度轨缩进更宽。允许点按两端，却不能从此处起拖。
    if (_railInEdge) {
      if ((event.position - _start).distance > kTouchSlop) {
        _motion = _Motion.ignored;
        setState(() => _preview = null);
      }
      return;
    }
    _fine = (event.position.dy - _start.dy).abs() >= 80;
    _fraction = (_fraction + event.delta.dx / _railWidth * (_fine ? .25 : 1)).clamp(0.0, 1.0);
    setState(() => _preview = _length * _fraction);
  }

  // 方向只在第一根手指越过触摸容差时决定，额外手指不参与位移计算。
  void _move(PointerMoveEvent event, Size size, EdgeInsets system) {
    if (_pointer != event.pointer || !_enabled || size.isEmpty) return;
    final offset = event.position - _start;
    if (_motion == null) {
      if (offset.distance <= kTouchSlop) return;
      final point = event.localPosition - offset;
      if (_nearEdge(point, size, system)) {
        _motion = _Motion.ignored;
        return;
      }
      if (offset.dx.abs() >= offset.dy.abs()) {
        if (widget.player.state.duration <= Duration.zero) {
          _motion = _Motion.ignored;
          return;
        }
        _begin(_Motion.horizontal);
      } else {
        final brightness = (point.dx < size.width / 2) != widget.volumeOnLeft;
        _begin(brightness ? _Motion.brightness : _Motion.volume);
        _levelIsBrightness = brightness;
        _level = brightness ? _brightness ?? .5 : widget.player.state.volume / 100;
      }
    }
    if (_motion == _Motion.horizontal) {
      final delta = (offset.dx * const Duration(minutes: 3).inMicroseconds / size.width).round();
      setState(() {
        _preview = Duration(microseconds: (_origin.inMicroseconds + delta).clamp(0, _length.inMicroseconds));
      });
    } else if (_motion == _Motion.brightness || _motion == _Motion.volume) {
      final value = (_level - event.delta.dy / math.max(240, size.height * .8)).clamp(0.0, 1.0);
      if (value == _level) return;
      setState(() => _level = value);
      if (_motion == _Motion.brightness) {
        _brightness = value;
        _adjustedBrightness = true;
        unawaited(_adjust('brightness', () => ScreenBrightness.instance.setApplicationScreenBrightness(value)));
      } else {
        unawaited(_adjust('volume', () => widget.player.setVolume(value * 100)));
      }
    }
  }

  Widget _gestures(Size size, EdgeInsets system) => Listener(
    onPointerDown: (event) => _take(event, _nearEdge(event.localPosition, size, system)),
    onPointerMove: (event) => _move(event, size, system),
    onPointerCancel: _end,
    onPointerUp: _end,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: _tap,
      onDoubleTap: _enabled && widget.doubleTapPlayback ? widget.onPlayPause : null,
      onLongPressStart: _enabled && widget.holdSpeed > 0 ? (_) => _speed() : null,
    ),
  );

  Widget _fade(bool show, Widget child, {bool maintain = false}) => IgnorePointer(
    ignoring: !show,
    child: ExcludeFocus(
      excluding: !show,
      child: ExcludeSemantics(
        excluding: !show,
        child: TweenAnimationBuilder<double>(
          tween: Tween(end: show ? 1.0 : 0.0),
          duration: CampusMotion.allowed(context) ? const Duration(milliseconds: 200) : Duration.zero,
          child: child,
          builder: (_, opacity, child) => Opacity(
            opacity: opacity,
            child: Visibility(visible: show || opacity > 0, maintainState: maintain, child: child!),
          ),
        ),
      ),
    ),
  );

  Widget _lockButton() => Material(
    color: Colors.black54,
    shape: const CircleBorder(),
    child: IconButton(
      tooltip: _locked ? '解锁' : '锁定',
      onPressed: _toggleLock,
      icon: CampusIcon(_locked ? CampusIcons.lock : CampusIcons.unlock, color: Colors.white),
    ),
  );

  Widget _jump(int seconds) => Material(
    shape: const CircleBorder(),
    color: Colors.black54,
    child: IconButton(
      tooltip: seconds > 0 ? '前进10秒' : '后退10秒',
      onPressed: _enabled ? () => _step(widget.player.state.position + Duration(seconds: seconds)) : null,
      icon: Icon(seconds > 0 ? Icons.forward_10_rounded : Icons.replay_10_rounded, size: 24),
    ),
  );

  Widget _center(double width, double side) {
    final full = widget.fullscreen;
    final margin = full ? side + 48 : side;
    final gap = math.min(full ? 40.0 : 32.0, math.max(0.0, width / 2 - margin - (full ? 80 : 72)));
    final child = Row(
      mainAxisSize: MainAxisSize.min,
      spacing: gap,
      children: [
        _jump(-10),
        _CenterPlay(playing: widget.playing, onPlayPause: widget.onPlayPause, fullscreen: full),
        _jump(10),
      ],
    );
    return widget.wrapCenter?.call(child) ?? child;
  }

  Widget? _feedback() {
    if (_preview case final target?) {
      final change = target - _origin;
      final sign = change.isNegative ? '−' : '+';
      return FittedBox(
        fit: BoxFit.scaleDown,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: CampusGap.medium,
          children: [
            Text(formatCinemaDuration(target), style: const TextStyle(fontSize: CampusFontSize.title)),
            Text('$sign${formatCinemaDuration(change.abs())}', style: const TextStyle(fontSize: CampusFontSize.secondary)),
            if (_fine) const Text('¼ 细调', style: TextStyle(fontSize: CampusFontSize.secondary)),
          ],
        ),
      );
    }
    if (_restoreSpeed != null) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        spacing: CampusGap.medium,
        children: [
          const CampusIcon(CampusIcons.fastForward, size: 24, color: Colors.white),
          Flexible(child: Text('倍速播放中 ${cinemaSpeedLabel(widget.holdSpeed)}', maxLines: 1)),
        ],
      );
    }
    if (_levelIsBrightness case final brightness?) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        spacing: CampusGap.medium,
        children: [
          CampusIcon(brightness ? CampusIcons.brightness : _level == 0 ? CampusIcons.mute : CampusIcons.volume,
              size: 24, color: Colors.white),
          Flexible(
            child: SizedBox(
              width: 120,
              height: 4,
              child: LinearProgressIndicator(value: _level, color: Colors.white, backgroundColor: Colors.white38),
            ),
          ),
          Text('${(_level * 100).round()}%'),
        ],
      );
    }
    return null;
  }

  @override
  Widget build(BuildContext context) => MediaQuery.withClampedTextScaling(
    maxScaleFactor: 1.3,
    child: DefaultTextStyle(
      style: Theme.of(context).textTheme.bodyMedium!.copyWith(
        color: Colors.white, fontFeatures: const [FontFeature.tabularFigures()],
      ),
      child: IconButtonTheme(
        data: IconButtonThemeData(
          style: ButtonStyle(
            minimumSize: const WidgetStatePropertyAll(Size.square(48)),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            foregroundColor: WidgetStateProperty.resolveWith(
              (states) => states.contains(WidgetState.disabled) ? Colors.white38 : Colors.white,
            ),
            padding: const WidgetStatePropertyAll(EdgeInsets.zero),
          ),
        ),
        // 画面悬浮按钮已有暗底，不能再叠加应用主题的浅色胶囊。
        child: TextButtonTheme(
          data: TextButtonThemeData(
            style: TextButton.styleFrom(
              foregroundColor: Colors.white,
              iconColor: Colors.white,
              disabledForegroundColor: Colors.white38,
              disabledIconColor: Colors.white38,
              textStyle: Theme.of(context).textTheme.bodyMedium,
              minimumSize: const Size.square(48),
              backgroundBuilder: (context, states, child) => child!,
            ),
          ),
          child: Listener(
            onPointerDown: (event) => _pressed.add(event.pointer),
            onPointerUp: (event) => _pressed.remove(event.pointer),
            onPointerCancel: (event) => _pressed.remove(event.pointer),
            child: LayoutBuilder(builder: _layout),
          ),
        ),
      ),
    ),
  );

  Widget _layout(BuildContext context, BoxConstraints constraints) {
    final size = constraints.biggest;
    final full = widget.fullscreen;
    final safe = MediaQuery.paddingOf(context);
    final system = MediaQuery.systemGestureInsetsOf(context);
    final side = full ? math.max(24.0, math.max(safe.left, safe.right)) : 4.0;
    final top = full ? safe.top + 4 : 0.0;
    final bottom = full ? safe.bottom + 4 : 0.0;
    final inset = full ? side : 24.0;
    final shown = _visible && !_locked && !widget.drawerOpen;
    final lock = full && _visible && (_locked || widget.allowLock) && !widget.drawerOpen;
    final feedback = _feedback();
    final center = full ? size.height / 2 : (size.height - 48) / 2;
    // 窄分屏中把整张状态卡放在锁键上方，留出慢缓冲时的三颗操作键。
    final aboveLock = lock && size.width - side * 2 < 352 && center - 48 >= top + 72;
    final cardY = (aboveLock ? center - 48 : center)
        .clamp(top + 72.0, math.max(top + 72.0, size.height - bottom - 120.0));
    final cardInset = lock && !aboveLock ? side + 48 : side;
    final status = widget.status;
    final replacement = widget.centerReplacement;
    final activeFeedback = feedback != null && !_levelFading;
    final ordinary = !_locked && !widget.drawerOpen && !activeFeedback;
    return Stack(
      fit: StackFit.expand,
      children: [
        _gestures(size, system),
        _fade(shown, IgnorePointer(child: _Scrim(fullscreen: full, padding: safe))),
        Positioned(
          top: top, left: side, right: side, height: 48,
          child: _fade(shown, widget.top, maintain: true),
        ),
        Positioned(
          left: inset, right: inset, bottom: bottom + 48, height: 48,
          // 抽屉打开时预留提示条锚点，定时到期提示不能盖住重现的底栏。
          child: CampusToastAnchor(
            enabled: full && !_locked,
            child: _fade(
              shown,
              PlayerProgress(
                player: widget.player,
                preview: _preview,
                enabled: _enabled,
                seekable: widget.seekable,
                onStep: _step,
                onDown: (event, width) => _railDown(
                  event,
                  width,
                  _nearEdge(event.localPosition + Offset(inset, size.height - bottom - 96), size, system),
                ),
                onMove: _railMove,
                onEnd: _end,
              ),
            ),
          ),
        ),
        Positioned(
          left: side, right: side, bottom: bottom, height: 48,
          child: _fade(shown, widget.bottom),
        ),
        if (status == null && replacement == null && !activeFeedback)
          Positioned(
            key: const ValueKey('center'),
            top: center - (full ? 32 : 24),
            left: 0, right: 0,
            child: Center(child: _fade(shown, _center(size.width, side))),
          ),
        if (full)
          Positioned(
            key: const ValueKey('lock'),
            left: side, top: size.height / 2 - 24, width: 48, height: 48,
            child: _fade(lock, _lockButton()),
          ),
        if (ordinary && (status != null || replacement != null))
          Positioned(
            top: cardY - 24, height: 48, left: cardInset, right: cardInset,
            child: Center(child: status == null ? replacement : PlayerStatusPill(child: status)),
          ),
        if (ordinary && status == null && replacement == null && widget.floating != null)
          Positioned(
            top: cardY - 24, height: 48, left: cardInset, right: cardInset,
            child: Align(alignment: Alignment.centerRight, child: widget.floating!(shown)),
          ),
        if (!_locked && !widget.drawerOpen && feedback != null)
          Positioned(
            key: const ValueKey('feedback'),
            left: side, right: side, top: full ? safe.top + 64 : center - 24, height: 48,
            child: IgnorePointer(child: _fade(!_levelFading, Center(child: PlayerStatusPill(child: feedback)))),
          ),
      ],
    );
  }
}

class PlayerStatusPill extends StatelessWidget {
  const PlayerStatusPill({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => Stack(
    children: [
      const Positioned.fill(
        child: IgnorePointer(
          child: DecoratedBox(
            decoration: BoxDecoration(color: Color(0xA3000000), borderRadius: BorderRadius.all(Radius.circular(12))),
          ),
        ),
      ),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
        child: SizedBox(height: 48, child: child),
      ),
    ],
  );
}

class _CenterPlay extends StatelessWidget {
  const _CenterPlay({required this.playing, required this.onPlayPause, required this.fullscreen});

  final bool playing, fullscreen;
  final VoidCallback onPlayPause;

  @override
  Widget build(BuildContext context) => Semantics(
    key: const ValueKey('player-center-play'),
    label: playing ? '暂停' : '播放',
    button: true,
    child: Material(
      type: MaterialType.circle,
      color: Colors.black54,
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onPlayPause,
        child: SizedBox.square(
          dimension: fullscreen ? 64 : 48,
          child: CampusIcon(playing ? CampusIcons.pause : CampusIcons.resume, size: fullscreen ? 32 : 24, color: Colors.white),
        ),
      ),
    ),
  );
}

/// 遮罩先接收抽屉外的关闭点击，再在不被抽屉覆盖时叠上真正可用的播放按钮。
class PlayerDrawerPlay extends StatelessWidget {
  const PlayerDrawerPlay({
    super.key,
    required this.playing,
    required this.onPlayPause,
    required this.width,
    required this.drawerWidth,
  });

  final bool playing;
  final VoidCallback onPlayPause;
  final double width, drawerWidth;

  @override
  Widget build(BuildContext context) => width / 2 + 32 > width - drawerWidth
      ? const SizedBox.shrink()
      : Positioned(
          left: width / 2 - 32,
          width: 64,
          top: 0, bottom: 0,
          child: Center(child: _CenterPlay(playing: playing, onPlayPause: onPlayPause, fullscreen: true)),
        );
}

class _Scrim extends StatelessWidget {
  const _Scrim({required this.fullscreen, required this.padding});
  final bool fullscreen;
  final EdgeInsets padding;

  Widget _edge(bool upper) {
    final inset = fullscreen ? (upper ? padding.top : padding.bottom) : 0.0;
    final height = inset + (fullscreen ? (upper ? 96 : 120) : (upper ? 72 : 112));
    final shoulder = inset + (fullscreen ? 44 : (upper ? 36 : 40));
    return Positioned(
      top: upper ? 0 : null,
      bottom: upper ? null : 0,
      left: 0, right: 0,
      height: height,
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: upper ? Alignment.topCenter : Alignment.bottomCenter,
            end: upper ? Alignment.bottomCenter : Alignment.topCenter,
            colors: const [Color(0xA3000000), Color(0x8F000000), Colors.transparent],
            stops: [0, shoulder / height, 1],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Stack(children: [_edge(true), _edge(false)]);
}
