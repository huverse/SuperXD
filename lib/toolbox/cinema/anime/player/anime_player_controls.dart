import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:screen_brightness/screen_brightness.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_smart_reach.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/toolbox/cinema/cinema_engine.dart';
import 'package:superxd/toolbox/cinema/cinema_player_controls.dart';
import 'package:superxd/toolbox/cinema/cinema_poster.dart';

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
    required this.onDanmaku,
    required this.onSubtitle,
    required this.onOpEd,
    required this.onSyncplay,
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

  final CinemaEngine player;
  final String title, subtitle;
  final String? error;
  final bool fullscreen, busy, autoNext;
  final bool Function()? autoNextAllowed;
  final CinemaFit fit;
  final ValueChanged<CinemaFit> onFit;
  final ValueChanged<Duration> onSeek;
  final ValueChanged<double> onRate;
  final VoidCallback onBack, onFullscreen, onReload, onPlayPause;
  final VoidCallback onDanmaku, onSubtitle, onOpEd, onSyncplay, onSettings, onEpisodes;
  final VoidCallback? onNext, onAutoNext, onSource;
  final Widget opEdBar;

  @override
  State<AnimePlayerControls> createState() => _AnimePlayerControlsState();
}

class _AnimePlayerControlsState extends State<AnimePlayerControls> with WidgetsBindingObserver {
  late StreamSubscription<bool> _playingEvents, _completionEvents;
  Timer? _hide, _next;
  bool _locked = false, _visible = true, _menu = false, _dragging = false;
  late bool _playing;
  int? _seconds;
  Duration? _target;
  bool? _left;
  double _level = 0;
  double? _brightness, _beforeBoost;
  bool _adjustedBrightness = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _bind();
    unawaited(_readBrightness());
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
      });
      if (playing) _cancelNext();
      _scheduleHide();
    });
    _completionEvents = player.stream.completed.listen((done) {
      if (!mounted) return;
      if (!done) return _cancelNext();
      if (_seconds != null) return;
      _hide?.cancel();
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
      _left = null;
      _beforeBoost = null;
      _dragging = false;
      _visible = true;
      _bind();
    }
    if (widget.error != null) {
      _locked = false;
      _visible = true;
    }
    if (widget.busy != oldWidget.busy || oldWidget.error != widget.error || oldWidget.fullscreen != widget.fullscreen) {
      _scheduleHide();
    }
  }

  void _scheduleHide() {
    _hide?.cancel();
    if (!_playing || !_visible || _menu || _dragging || widget.busy || widget.error != null || _seconds != null) {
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
      if (mounted && _left != null) {
        setState(() => _left = null);
        showCampusToast(context, '调节失败');
      }
    }
  }

  void _adjustLevel(double delta) {
    final left = _left;
    if (left == null) return;
    final value = (_level - delta / .8).clamp(0.0, 1.0);
    if (value == _level) return;
    setState(() => _level = value);
    if (left) {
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
    _cancelNext();
  }

  void _stopSeeking(Duration? target) {
    _dragging = false;
    if (_target != null) setState(() => _target = null);
    if (target != null && !_locked) widget.onSeek(target);
    _scheduleHide();
  }

  void _endBoost() {
    final previous = _beforeBoost;
    if (previous == null) return;
    setState(() => _beforeBoost = null);
    widget.onRate(previous);
  }

  Widget _gestures(Size size) {
    final enabled = !_locked && widget.error == null;
    return Listener(
      onPointerCancel: (_) {
        if (_target != null) _stopSeeking(null);
        _endBoost();
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        dragStartBehavior: DragStartBehavior.down,
        onTap: () {
          setState(() => _visible = _locked || _seconds != null || !_visible);
          _scheduleHide();
        },
        onDoubleTap: enabled ? widget.onPlayPause : null,
        onLongPressStart: !enabled
            ? null
            : (_) {
                if (!_playing || _beforeBoost != null) return;
                setState(() => _beforeBoost = widget.player.state.rate);
                widget.onRate(cinemaLongPressSpeed);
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
                  _left = left;
                  _level = left ? _brightness ?? .5 : (widget.player.state.volume / 100).clamp(0.0, 1.0);
                });
              },
        onVerticalDragUpdate: !enabled ? null : (details) => _adjustLevel(details.delta.dy / size.height),
        onVerticalDragEnd: enabled ? (_) => setState(() => _left = null) : null,
        onVerticalDragCancel: enabled ? () => setState(() => _left = null) : null,
      ),
    );
  }

  Future<void> _choose<T>(BuildContext anchor, T selected, List<CampusMenuItem<T>> items, ValueChanged<T> apply) async {
    _menu = true;
    _hide?.cancel();
    try {
      final value = await showCampusMenu(anchor, items: items, selected: selected);
      if (mounted && value != null) apply(value);
    } catch (error, stack) {
      campusLog('[AnimePlayer] action=menu errorType=${error.runtimeType}\n$stack');
      if (mounted) showCampusToast(context, '无法打开菜单');
    } finally {
      _menu = false;
      if (mounted) _scheduleHide();
    }
  }

  Widget _button(String tip, IconData icon, VoidCallback? action) => IconButton(
    tooltip: tip,
    onPressed: action == null
        ? null
        : () {
            _cancelNext();
            _scheduleHide();
            action();
          },
    icon: CampusIcon(icon, color: action == null ? Colors.white38 : Colors.white),
  );

  Widget _topBar(bool compact) {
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
    final text = Theme.of(context).textTheme;
    return Row(
      children: [
        _button('返回', CampusIcons.back, widget.onBack),
        Expanded(
          child: IgnorePointer(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  widget.title,
                  style: text.titleMedium?.copyWith(color: Colors.white),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                if (!compact && widget.subtitle.isNotEmpty)
                  Text(
                    widget.subtitle,
                    style: text.bodyMedium?.copyWith(color: Colors.white70),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
              ],
            ),
          ),
        ),
        _button('一起看', CampusIcons.switchAccount, widget.onSyncplay),
        _button('片头片尾', CampusIcons.skipIntro, widget.onOpEd),
        Builder(
          builder: (anchor) => _button(
            '画面比例',
            CampusIcons.aspectRatio,
            () => _choose(anchor, widget.fit, [
              for (final fit in CinemaFit.values)
                CampusMenuItem(value: fit, label: fit.label, icon: CampusIcons.aspectRatio),
            ], widget.onFit),
          ),
        ),
        _button('播放设置', CampusIcons.settings, widget.onSettings),
      ],
    );
  }

  Widget _bottomBar() {
    final actions = [
      if (widget.onNext case final next?) _button('下一集', CampusIcons.skipNext, next),
      _button('弹幕', CampusIcons.messages, widget.onDanmaku),
      _button('字幕', LucideIcons.captions, widget.onSubtitle),
      Builder(
        builder: (anchor) => _button(
          '倍速',
          CampusIcons.speed,
          () => _choose(anchor, widget.player.state.rate, [
            for (final rate in cinemaSpeeds)
              CampusMenuItem(value: rate, label: cinemaSpeedLabel(rate), icon: CampusIcons.speed),
          ], widget.onRate),
        ),
      ),
      if (widget.onSource case final source?) _button('换源', CampusIcons.swapDevice, source),
      _button('选集', CampusIcons.episodes, widget.onEpisodes),
    ];
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _Progress(
          key: ObjectKey(widget.player),
          player: widget.player,
          enabled: widget.error == null,
          onStart: _startSeeking,
          onEnd: _stopSeeking,
        ),
        Row(
          children: [
            _button(
              _playing ? '暂停' : '播放',
              _playing ? CampusIcons.pause : CampusIcons.resume,
              widget.error == null ? widget.onPlayPause : null,
            ),
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) => SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(minWidth: constraints.maxWidth),
                    child: Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: actions),
                  ),
                ),
              ),
            ),
            _button(
              widget.fullscreen ? '退出全屏' : '全屏',
              widget.fullscreen ? CampusIcons.exitFullscreen : CampusIcons.fullscreen,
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
        ],
      );
    }
    if (_target case final target?) return Text(formatCinemaDuration(target));
    if (_beforeBoost != null) return Text('倍速播放中 ${cinemaSpeedLabel(cinemaLongPressSpeed)}');
    if (_left == null) return const CampusLoader(size: 44, color: Colors.white);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        CampusIcon(_left == true ? CampusIcons.brightness : CampusIcons.volume, color: Colors.white),
        const SizedBox(width: CampusGap.small),
        Text('${(_level * 100).round()}%'),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => SafeArea(
    bottom: widget.fullscreen,
    child: LayoutBuilder(
      builder: (context, constraints) {
        final size = constraints.biggest;
        final compact = size.height < 220 || MediaQuery.textScalerOf(context).scale(CampusFontSize.body) > 22;
        final show = _visible && !_locked;
        final feedback = widget.error != null || widget.busy || _target != null || _beforeBoost != null || _left != null;
        return DefaultTextStyle(
          style: Theme.of(context).textTheme.bodyMedium!.copyWith(color: Colors.white),
          child: IconButtonTheme(
            data: IconButtonThemeData(
              style: ButtonStyle(
                minimumSize: WidgetStatePropertyAll(Size.square(size.width >= 384 ? 48 : 40)),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
            ),
            child: Stack(
              fit: StackFit.expand,
              children: [
                _gestures(size),
                if (show) ...[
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
                  Align(alignment: Alignment.topCenter, child: _topBar(compact)),
                  Align(
                    alignment: Alignment.bottomCenter,
                    child: CampusToastAnchor(
                      enabled: widget.fullscreen || MediaQuery.orientationOf(context) == Orientation.landscape,
                      child: _bottomBar(),
                    ),
                  ),
                ],
                if (_visible && widget.error == null && _seconds == null)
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
                if (feedback)
                  Align(
                    alignment: show ? const Alignment(0, -.2) : Alignment.center,
                    child: IgnorePointer(
                      ignoring: widget.error == null,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: Colors.black54,
                          borderRadius: BorderRadius.circular(CampusGap.large),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: CampusGap.medium),
                          child: _feedback(),
                        ),
                      ),
                    ),
                  ),
                if (!_locked && !feedback)
                  Padding(
                    padding: EdgeInsets.only(right: show && _seconds == null ? 52 : CampusGap.small),
                    child: Align(
                      alignment: show ? const Alignment(1, -.22) : const Alignment(1, .76),
                      child: widget.opEdBar,
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    ),
  );
}

class _Progress extends StatefulWidget {
  const _Progress({super.key, required this.player, required this.enabled, required this.onStart, required this.onEnd});
  final CinemaEngine player;
  final bool enabled;
  final VoidCallback onStart;
  final ValueChanged<Duration?> onEnd;

  @override
  State<_Progress> createState() => _ProgressState();
}

class _ProgressState extends State<_Progress> {
  double? _drag;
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
            final enabled = widget.enabled && total.inMilliseconds > 0;
            final cached = cinemaCachedSpans(ranges, duration: total, position: at, bufferEnd: player.state.buffer);
            String time(Duration value) => total.inMilliseconds > 0 ? formatCinemaDuration(value) : '--:--';
            Text stamp(Duration value) => Text(time(value), maxLines: 1, overflow: TextOverflow.ellipsis);
            return LayoutBuilder(
              builder: (context, constraints) {
                final limit = BoxConstraints(maxWidth: constraints.maxWidth * .28);
                return Padding(
                  padding: const EdgeInsets.symmetric(horizontal: CampusGap.medium),
                  child: Row(
                    children: [
                      ConstrainedBox(constraints: limit, child: stamp(total * fraction)),
                      Expanded(
                        child: Listener(
                          onPointerCancel: (_) {
                            setState(() => _drag = null);
                            widget.onEnd(null);
                          },
                          child: CustomPaint(
                            painter: _CachePainter(cached),
                            child: Slider(
                              padding: const EdgeInsets.symmetric(horizontal: CampusGap.medium, vertical: CampusGap.small),
                              activeColor: CampusPalette.of(context).accent,
                              inactiveColor: Colors.white24,
                              thumbColor: Colors.white,
                              semanticFormatterCallback: (value) => time(total * value),
                              value: fraction,
                              onChangeStart: (_) => widget.onStart(),
                              onChanged: enabled ? (value) => setState(() => _drag = value) : null,
                              onChangeEnd: (value) {
                                if (_drag == null) return widget.onEnd(null);
                                setState(() => _drag = null);
                                widget.onEnd(total * value);
                              },
                            ),
                          ),
                        ),
                      ),
                      ConstrainedBox(constraints: limit, child: stamp(total)),
                    ],
                  ),
                );
              },
            );
          },
        ),
      ),
    );
  }
}

class _CachePainter extends CustomPainter {
  const _CachePainter(this.spans);
  final List<(double, double)> spans;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = Colors.white38
      ..strokeWidth = 4;
    final width = size.width - CampusGap.medium * 2;
    for (final (start, end) in spans) {
      Offset at(double fraction) => Offset(CampusGap.medium + width * fraction, size.height / 2);
      canvas.drawLine(at(start), at(end), paint);
    }
  }

  @override
  bool shouldRepaint(_CachePainter oldDelegate) => spans != oldDelegate.spans;
}
