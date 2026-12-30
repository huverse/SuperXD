// 依 Mihon e4329370 (Apache-2.0) 的阅读模式和翻页语义独立实现。
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';

import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_reader_geometry.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/native_glass.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_controller.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_layout.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_painter.dart';

class MangaReaderViewport extends StatefulWidget {
  const MangaReaderViewport({
    super.key,
    required this.controller,
    required this.onToggleOverlay,
    required this.onPageActions,
    this.onVerify,
    this.hinge,
    this.infoBar,
  });

  final Rect? hinge;
  final Widget? infoBar;
  final MangaReaderController controller;
  final VoidCallback onToggleOverlay;
  final ValueChanged<int> onPageActions;
  final ValueChanged<int>? onVerify;

  @override
  State<MangaReaderViewport> createState() => _MangaReaderViewportState();
}

class _MangaReaderViewportState extends State<MangaReaderViewport> with TickerProviderStateMixin {
  MangaReaderController get _reader => widget.controller;
  MangaReaderPreferences get _prefs => _reader.preferences;
  late MangaReaderLayout _layout;
  double _velocity = 0;
  late final _fling = AnimationController.unbounded(vsync: this)..addListener(_scrollTick);
  late final _autoTicker = createTicker(_autoTick);
  Duration _lastTick = Duration.zero;
  static const _turnDuration = Duration(milliseconds: 180);
  static const _panDuration = Duration(milliseconds: 220);
  static const _springDuration = Duration(milliseconds: 200);
  static const _chapterThreshold = 72.0;
  late final _turn = AnimationController(vsync: this, value: 1, duration: _turnDuration)
    ..addStatusListener((status) {
      // SlideTransition 只重绘画布。翻页停稳后再核对本组实际显示的页面。
      if (status == AnimationStatus.completed) setState(() {});
    });
  late final _motion = AnimationController(vsync: this)..addListener(_motionTick);
  late ValueChanged<double> _applyMotion;
  final _dragOffset = ValueNotifier(Offset.zero);
  late final _rebound = AnimationController(vsync: this, duration: _turnDuration)..addListener(_reboundTick);
  Offset _released = Offset.zero;
  Animation<Offset> _slide = const AlwaysStoppedAnimation(Offset.zero);
  double _lastScroll = 0;
  double _scaleStart = 1;
  Offset _drag = Offset.zero;
  Offset _down = Offset.zero;
  Offset _doubleTap = Offset.zero;
  Offset? _lastUp;
  int _pointers = 0;
  bool _quickCandidate = false;
  bool _quickZoom = false;
  bool _stoppedFlingOnDown = false;
  bool _consumedAutoScrollTap = false;
  bool _consumedFirstTap = false;
  double _quickScale = 1;
  Offset _pinchFocus = Offset.zero;
  bool _pinching = false;
  bool _cancelled = false;
  bool _gestureExpired = false;
  (int, int)? _tapGeneration;
  bool _animatePages = false;
  MangaReadingMode? _gestureMode;
  bool _dragged = false;
  bool _canDragUp = false;
  bool _canDragDown = false;
  bool _canFollowUp = false;
  bool _canFollowDown = false;
  Duration? _lastDragTime;
  bool? _edge;
  int _generation = -1;
  List<ReaderPagePlacement>? _pendingFrame;
  int _shownGeneration = -1;
  final _shown = <(int, PageHalf?)>{};
  int? _lastPage;
  Timer? _flash;

  @override
  void initState() {
    super.initState();
    _attach();
  }

  void _attach() {
    _generation = -1;
    _shownGeneration = -1;
    _layout = MangaReaderLayout(_reader);
    _reader.onStep = _step;
    _reader.addListener(_syncReader);
    _syncReader();
  }

  void _detach(MangaReaderController reader) {
    reader.onStep = null;
    reader.removeListener(_syncReader);
    _autoTicker.stop();
  }

  // 文字直接落在纸面上。灰底 #777777 取黑色，白色在这档达不到 4.5:1。
  Color _ink(Color background) => background.computeLuminance() < .18 ? Colors.white : Colors.black;

  Widget _retry(int index, Color background, Size available) {
    final verify = widget.onVerify != null && _reader.pageChallenge(index) != null;
    final palette = CampusPalette.of(context);
    final dark = background.computeLuminance() <= .5;
    final foreground = dark ? Colors.white : palette.onSurface;
    final fill = !dark
        ? palette.surface
        : background.computeLuminance() <= .05
        ? Colors.white.withValues(alpha: .16)
        : Colors.black.withValues(alpha: .55);
    final message = '第${index + 1}页加载失败';
    final action = verify ? '进行验证' : '重新加载';
    final icon = verify ? CampusIcons.web : CampusIcons.sync;
    final labelStyle = Theme.of(context).textTheme.bodyMedium!.copyWith(color: _ink(background));
    final buttonStyle = Theme.of(context).filledButtonTheme.style?.textStyle?.resolve(const {});
    final height = math.max(kMinInteractiveDimension, campusTextHeight(context, action, style: buttonStyle) + 14);
    final iconOnly = available.width < campusTextWidth(context, action, style: buttonStyle) + 56 ||
        available.height < height;
    final showLabel = available.width >= 160 && available.width >= campusTextWidth(context, message, style: labelStyle) &&
        available.height >= height + CampusGap.medium + campusTextHeight(context, message, style: labelStyle);
    final style = FilledButton.styleFrom(
      foregroundColor: foreground,
      iconColor: foreground,
      backgroundColor: fill,
      backgroundBuilder: (_, _, child) => child!,
      fixedSize: iconOnly ? const Size.square(kMinInteractiveDimension) : null,
      padding: iconOnly ? EdgeInsets.zero : null,
    );
    void retry() {
      if (verify) {
        widget.onVerify!(index);
      } else {
        _reader.retryPage(index);
      }
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      spacing: CampusGap.medium,
      children: [
        if (showLabel) ExcludeSemantics(child: Text(message, style: labelStyle)),
        MergeSemantics(
          child: Semantics(
            label: message,
            child: iconOnly
                ? Tooltip(
                    message: action,
                    child: FilledButton.tonal(style: style, onPressed: retry, child: CampusIcon(icon)),
                  )
                : FilledButton.tonalIcon(style: style, onPressed: retry, icon: CampusIcon(icon), label: Text(action)),
          ),
        ),
      ],
    );
  }

  Rect _indicatorBounds(ReaderPagePlacement page) {
    final visible = page.bounds.intersect(Offset.zero & _layout.size);
    final hinge = widget.hinge;
    if (hinge == null || visible.right <= hinge.left || visible.left >= hinge.right) return visible;
    // 单页和条漫仍可铺满画布，按钮选择可见交集中较宽的一侧。
    return hinge.left - visible.left > visible.right - hinge.right
        ? Rect.fromLTRB(visible.left, visible.top, hinge.left, visible.bottom)
        : Rect.fromLTRB(hinge.right, visible.top, visible.right, visible.bottom);
  }

  Iterable<Widget> _indicators(Color bg) sync* {
    final areas = <int, Rect>{};
    for (final page in _layout.pages) {
      if (!page.bounds.overlaps(Offset.zero & _layout.size)) continue;
      final failed = _reader.pageFailed(page.index);
      if (!failed && _ready(page)) continue;
      final visible = _indicatorBounds(page);
      // 两个半页可能同时入屏。只在能完整容纳触区的较大交集中呈现一次。
      if (visible.isEmpty || visible.shortestSide < (failed ? kMinInteractiveDimension : 32)) continue;
      final other = areas[page.index];
      if (other == null || visible.width * visible.height > other.width * other.height) {
        areas[page.index] = visible;
      }
    }
    for (final MapEntry(key: index, value: visible) in areas.entries) {
      yield Positioned.fromRect(
        key: ValueKey(index),
        rect: visible,
        child: _reader.pageFailed(index)
            ? ColoredBox(color: bg, child: Center(child: _retry(index, bg, visible.size)))
            : Center(child: CampusLoader(size: 32, color: _ink(bg).withValues(alpha: .72))),
      );
    }
  }

  @override
  void didUpdateWidget(MangaReaderViewport oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_reader != oldWidget.controller) {
      _invalidateGesture();
      _detach(oldWidget.controller);
      _attach();
    }
  }

  @override
  void dispose() {
    _detach(_reader);
    _autoTicker.dispose();
    _fling.dispose();
    _turn.dispose();
    _motion.dispose();
    _rebound.dispose();
    _dragOffset.dispose();
    _flash?.cancel();
    super.dispose();
  }

  void _scrollTick() {
    final delta = _fling.value - _lastScroll;
    _lastScroll = _fling.value;
    if (delta == 0) return;
    if (_layout.continuous && (delta < 0 ? _layout.atScrollEnd : _layout.atScrollStart)) {
      _fling.stop();
      if (_layout.completed) setState(() {});
      return;
    }
    _velocity = -_fling.velocity;
    setState(() => _layout.move(Offset(0, delta)));
  }

  void _motionTick() => setState(() => _applyMotion(Curves.easeOutCubic.transform(_motion.value)));

  void _animate(Duration duration, ValueChanged<double> update) {
    _motion.stop();
    if (MediaQuery.disableAnimationsOf(context)) {
      setState(() => update(1));
      return;
    }
    _applyMotion = update;
    _motion.duration = duration;
    unawaited(_motion.forward(from: 0));
  }

  void _zoomTo(double target, Offset focus, Duration duration) {
    final start = _layout.zoom;
    _animate(duration, (t) {
      _layout.move(
        Offset.zero,
        scale: t == 1 ? target : start + (target - start) * t,
        focalPoint: focus,
        elastic: t < 1,
      );
    });
  }

  void _doubleDown(TapDownDetails details) {
    _doubleTap = details.localPosition;
    _consumedFirstTap = _consumeTap;
    _quickCandidate = !_consumedFirstTap && _edge == null && _lastUp != null &&
        (_doubleTap - _lastUp!).distance <= 40;
  }

  void _onDoubleTap() {
    if (_edge != null || _quickZoom || _consumeTap || _gestureExpired) return;
    if (_consumedFirstTap) {
      _tapZone(_doubleTap);
      return;
    }
    _reader.hideOverlay();
    final reset = _layout.continuous ? (_layout.zoom - 1).abs() > .05 : _layout.zoom > 1;
    _zoomTo(reset ? 1 : _prefs.doubleTapScale, _doubleTap, _panDuration);
  }

  void _stopMotion() {
    _clearFollow();
    _fling.stop();
    if (_turn.isAnimating) _turn.value = 1;
    if (_motion.isAnimating) {
      _motion.stop();
      // 中途按住可以接管动画；回弹不能停在边界之外。
      if (_layout.zoom < _layout.settledMinZoom || _layout.zoom > _layout.settledMaxZoom ||
          _layout.overscrollBeyondInline != 0) {
        _motion.value = 1;
      }
    }
  }

  bool get _following => _dragOffset.value != Offset.zero || _rebound.isAnimating;

  void _paintDrag(Offset value) {
    if (_dragOffset.value == value) return;
    _dragOffset.value = value;
    if (value != Offset.zero) return;
    // 归零只重绘，不一定重排。回弹被新指打断或手势转向也要重新核验，重排后由新一帧接管。
    _scheduleSubmit();
  }

  void _clearFollow() {
    _rebound.stop();
    _paintDrag(Offset.zero);
  }

  void _invalidateGesture() {
    _tapGeneration = null;
    _clearFollow();
    if (_pointers > 0) _gestureExpired = true;
  }

  void _reboundTick() {
    _paintDrag(_released * (1 - Curves.easeOutCubic.transform(_rebound.value)));
    if (_rebound.isCompleted) _scheduleSubmit();
  }

  void _syncReader() {
    // 改模式或跳页和抬手可以发生在同一帧，不能等到下一次排版才使旧手势失效。
    if ((_pointers > 0 || _following || _tapGeneration != null) &&
        (_reader.loading || _generation != _reader.jumpGeneration || _gestureMode != _reader.mode ||
            (_animatePages && !_prefs.pageTransitions))) {
      _invalidateGesture();
      if (_reader.loading) _resetPull();
    }
    if (_reader.continuousAutoScroll == _autoTicker.isActive) return;
    if (_reader.continuousAutoScroll) {
      _fling.stop();
      _lastTick = Duration.zero;
      _autoTicker.start();
    } else {
      _autoTicker.stop();
    }
  }

  void _autoTick(Duration elapsed) {
    final micros = (elapsed - _lastTick).inMicroseconds.clamp(0, 100000);
    _lastTick = elapsed;
    if (micros == 0 || _layout.pages.isEmpty) return;
    if (_layout.atEnd || _edge != null || _reader.pageFailed(_layout.focus.index)) {
      _reader.pauseAutoScroll();
      return;
    }
    _velocity = _layout.size.height / _reader.autoScrollSeconds;
    final desired = _velocity * micros / Duration.microsecondsPerSecond;
    final distance = _layout.limitAutoScroll(desired);
    setState(() => _layout.move(Offset(0, -distance)));
    if (distance < desired) _reader.pauseAutoScroll();
  }

  // 按键或读屏接管后抬手不再回弹。先用真实边界判断能否跨章。
  void _resetPull() {
    if (!_layout.continuous || _layout.overscrollBeyondInline == 0) return;
    setState(() {
      _layout.setOverscroll(0);
      _layout.layout(
        _layout.size,
        MediaQuery.devicePixelRatioOf(context),
        hingeWidth: widget.hinge?.width ?? 0,
        hingeLeft: widget.hinge?.left,
      );
    });
  }

  void _step(bool forward, {bool edgeSwipe = false}) {
    _reader.hideOverlay();
    _invalidateGesture();
    _stopMotion();
    _resetPull();
    if (_edge == forward) {
      _reader.pauseAutoScroll();
      unawaited(_reader.changeChapter(forward));
      return;
    }
    _velocity = forward ? _layout.size.height : -_layout.size.height;
    final animate = _prefs.pageTransitions && !MediaQuery.disableAnimationsOf(context);
    final moved = _edge != null ||
        _layout.step(forward, animateScroll: animate ? _scrollStep : null, edgeSwipe: edgeSwipe);
    if (!moved) {
      _reader.pauseAutoScroll();
      if (_layout.continuous) {
        unawaited(_reader.changeChapter(forward));
        return;
      }
    }
    if (animate && !_fling.isAnimating && !_motion.isAnimating) {
      // 只平移新画面的绘制层，不为过渡额外固定上一组瓦片。
      // 竖向折痕两侧单独排版，沿折痕移动，避免过渡时把内容推入另一屏。
      final from = _layout.vertical || widget.hinge != null
          ? Offset(0, forward ? .1 : -.1)
          : Offset(forward != _layout.rtl ? .1 : -.1, 0);
      _slide = Tween(begin: from, end: Offset.zero).chain(CurveTween(curve: Curves.easeOutCubic)).animate(_turn);
      unawaited(_turn.forward(from: 0));
    }
    setState(() => _edge = moved ? null : forward);
    // 过渡卡没有正文提交帧，立即同步方向。向后进入的章首卡仍允许返回正文。
    if (!moved) _reader.showPage(_reader.pageIndex, completed: forward);
  }

  void _scrollStep(Offset delta) {
    if (delta.dx != 0) {
      var last = 0.0;
      _animate(_panDuration, (t) {
        _layout.move(delta * (t - last));
        last = t;
      });
      return;
    }
    _lastScroll = 0;
    _fling.value = 0;
    unawaited(_fling.animateTo(delta.dy, duration: _turnDuration, curve: Curves.easeOutCubic));
  }

  bool get _consumeTap => _stoppedFlingOnDown || _consumedAutoScrollTap;

  void _tap(TapUpDetails details) {
    // 双击识别窗口内即使已经抬手，跳页、换章或重排也要作废这次单击。
    if (_tapGeneration != (_reader.jumpGeneration, _layout.generation)) return;
    _tapGeneration = null;
    if (!_gestureExpired && !_dragged && !_quickCandidate && !_consumeTap) _tapZone(details.localPosition);
  }

  void _tapZone(Offset tap) {
    switch (hitTestTapZone(
      _reader.tapLayout,
      tap.dx / _layout.size.width,
      tap.dy / _layout.size.height,
      rtl: _layout.rtl,
      mirror: _prefs.invertTap,
    )) {
      case MangaTapAction.next:
        _step(true);
      case MangaTapAction.previous:
        _step(false);
      case MangaTapAction.menu:
        widget.onToggleOverlay();
    }
  }

  void _longPress(LongPressStartDetails details) {
    if (_gestureExpired || _quickCandidate || _quickZoom || _consumeTap) return;
    for (final page in _layout.pages) {
      if (page.bounds.contains(details.localPosition) && _allowPageActions(page)) {
        widget.onPageActions(page.index);
        break;
      }
    }
  }

  bool _allowPageActions(ReaderPagePlacement page) =>
      _prefs.longTapMenu && _edge == null && !_reader.pageFailed(page.index) && _ready(page);

  void _pointerDown(PointerDownEvent event) {
    _quickZoom = false;
    if (++_pointers > 1) {
      _clearFollow();
      _cancelled = true;
      _quickCandidate = false;
      _dragged = true;
      _reader.hideOverlay();
      _scaleStart = _layout.zoom;
      return;
    }
    _down = event.localPosition;
    _gestureMode = _reader.mode;
    _tapGeneration = (_reader.jumpGeneration, _layout.generation);
    _gestureExpired = _reader.loading || _generation != _reader.jumpGeneration;
    _dragged = false;
    _cancelled = false;
    _stoppedFlingOnDown = _layout.continuous && _fling.isAnimating;
    _consumedAutoScrollTap = _reader.autoScrolling;
    if (_consumedAutoScrollTap) _reader.pauseAutoScroll();
    _stopMotion();
    _quickScale = _layout.zoom;
    _captureEdges();
  }

  void _pointerMove(PointerMoveEvent event) {
    if (_gestureExpired) return;
    final delta = event.localPosition - _down;
    // 缩放识别器的接管阈值高于阅读栏收起阈值。
    if (!_dragged && delta.distance > 10) {
      _dragged = true;
      _reader.hideOverlay();
    }
    // Flutter 双击识别器会在第二击移动后放弃手势，按下时留下的候选仍归画布处理。
    if (!_quickCandidate || _consumeTap || !_prefs.doubleTapZoom) return;
    if (!_quickZoom) {
      if (delta.dx.abs() > 16 && delta.dx.abs() > delta.dy.abs()) _quickCandidate = false;
      if (!_quickCandidate || delta.dy.abs() <= 16) return;
      _quickZoom = true;
    }
    // 指尖等距离移动产生相同倍率，向上、向下互为逆操作。
    final scale = _quickScale * math.exp((delta.dy / 190).clamp(-3, 3));
    setState(() => _layout.move(
      Offset.zero, scale: _layout.elasticZoom(scale), focalPoint: _doubleTap, elastic: true,
    ));
  }

  void _pointerEnd(PointerEvent event) {
    _pointers--;
    // 捏合后剩余的一指可继续平移，不能将两指的间距当成翻页位移。
    _cancelled |= _gestureExpired || _pointers > 0 || event is PointerCancelEvent;
    _lastUp = _cancelled || _dragged || _pointers > 0 ? null : event.localPosition;
    _quickCandidate = false;
    if (_cancelled) _clearFollow();
    if (_pointers == 0 && _layout.completed) setState(() {});
    if (_quickZoom && !_gestureExpired) {
      final target = _layout.zoom.clamp(_layout.settledMinZoom, _layout.settledMaxZoom);
      if (target != _layout.zoom) _zoomTo(target, _doubleTap, _springDuration);
    }
  }

  void _captureEdges() {
    // 分页只在手势开始时已经抵达边缘才允许拖动翻页。
    _canDragUp = _layout.vertical ? _layout.atBottom : _layout.atRight;
    _canDragDown = _layout.vertical ? _layout.atTop : _layout.atLeft;
    _canFollowUp = _canDragUp && !_layout.willPan(!_layout.rtl);
    _canFollowDown = _canDragDown && !_layout.willPan(_layout.rtl);
  }

  void _start(ScaleStartDetails details) {
    _scaleStart = _layout.zoom;
    _pinching = details.pointerCount > 1;
    _drag = Offset.zero;
    if (_pointers == 0) _captureEdges();
    _lastDragTime = details.sourceTimeStamp;
  }

  void _update(ScaleUpdateDetails details) {
    if (_gestureExpired || _quickZoom || _consumedAutoScrollTap) return;
    _pinching |= details.pointerCount > 1 || (details.scale - 1).abs() > .02;
    _drag = _pointers == 0 ? _drag + details.focalPointDelta : details.localFocalPoint - _down;
    if (_pinching || _drag.distance > 10) _reader.hideOverlay();
    if (_edge != null) return;
    final now = details.sourceTimeStamp;
    final last = _lastDragTime;
    _lastDragTime = now;
    if (_layout.continuous && now != null && last != null && now > last) {
      _velocity = -details.focalPointDelta.dy * Duration.microsecondsPerSecond / (now - last).inMicroseconds;
    }
    if (_pinching) {
      _clearFollow();
      _pinchFocus = details.localFocalPoint;
      setState(
        () => _layout.move(
          details.focalPointDelta,
          scale: _layout.elasticZoom(_scaleStart * details.scale),
          focalPoint: _pinchFocus,
          elastic: true,
        ),
      );
    } else if (!_followDrag() && (_layout.continuous || _layout.tallContent || _layout.wideContent)) {
      setState(() => _layout.move(details.focalPointDelta, elastic: true));
    }
  }

  // [人工决策-2026-12-30 22:21:23] 分页沿主轴跟随手指位移的 35%，最多 48dp，仅平移绘制层。
  bool _followDrag() {
    if (_layout.continuous || !_animatePages || _layout.zoom != 1 || _cancelled || _quickCandidate) return false;
    final main = _layout.vertical ? _drag.dy : _drag.dx;
    final cross = _layout.vertical ? _drag.dx : _drag.dy;
    final fromEdge = main < 0 ? _canFollowUp : _canFollowDown;
    if (!fromEdge || main.abs() <= cross.abs() || _layout.willPan((main < 0) != _layout.rtl)) {
      _paintDrag(Offset.zero);
      return false;
    }
    final distance = (main * .35).clamp(-48.0, 48.0);
    _paintDrag(_layout.vertical ? Offset(0, distance) : Offset(distance, 0));
    return true;
  }

  void _end(ScaleEndDetails details) {
    if (_gestureExpired || _quickZoom || _consumedAutoScrollTap) return;
    // ScaleGestureRecognizer 在第一根手指抬起时结束本次缩放。
    if (_pinching) {
      final target = _layout.zoom.clamp(_layout.settledMinZoom, _layout.settledMaxZoom);
      if (target != _layout.zoom) _zoomTo(target, _pinchFocus, _springDuration);
      return;
    }
    if (details.pointerCount > 0) return;
    final speed = details.velocity.pixelsPerSecond;
    final vertical = _layout.vertical;
    final main = vertical ? _drag.dy : _drag.dx;
    final cross = vertical ? _drag.dx : _drag.dy;
    final velocity = vertical ? speed.dy : speed.dx;
    final fromEdge = main < 0 ? _canDragUp : _canDragDown;
    if (_layout.continuous) {
      final pull = _layout.overscrollBeyondInline;
      final atBoundary = velocity < 0 ? _layout.atScrollEnd : _layout.atScrollStart;
      if (!_cancelled && pull.abs() > _chapterThreshold) {
        // 切章核对时画布会离屏停帧。先归还弹性位移，失败或放弃也能从正常边缘继续。
        setState(() => _layout.setOverscroll(0));
        unawaited(_reader.changeChapter(pull > 0));
      } else if (pull != 0) {
        _animate(_springDuration, (t) => _layout.setOverscroll(pull * (1 - t)));
      } else if (!_cancelled && !atBoundary && velocity.abs() > 100) {
        _lastScroll = 0;
        _fling.value = 0;
        unawaited(_fling.animateWith(FrictionSimulation(.055, 0, velocity, constantDeceleration: 750)));
      }
      return;
    }
    if (!_cancelled && (_edge != null || fromEdge) && main.abs() > cross.abs() &&
        (main.abs() > 44 || velocity.abs() > 500)) {
      _step((main < 0) != _layout.rtl, edgeSwipe: _layout.zoom > 1);
    } else if (_dragOffset.value != Offset.zero) {
      _released = _dragOffset.value;
      unawaited(_rebound.forward(from: 0));
    }
  }

  bool _ready(ReaderPagePlacement page) {
    if (page.visibleSource.isEmpty || page.tiles.isEmpty) return false;
    if (_reader.baseImage(page.index) != null) return true;
    final visible = page.visibleSource;
    return page.tiles.any((tile) {
      if (_reader.image(page.index, tile) != null) return true;
      return _reader.paintFallback(page.index, tile).any((cached) {
        final r = cached.spec.core;
        return Rect.fromLTWH(r.x.toDouble(), r.y.toDouble(), r.width.toDouble(), r.height.toDouble()).overlaps(visible);
      });
    });
  }

  bool _fullyPainted(ReaderPagePlacement page) =>
      !page.visibleSource.isEmpty && page.tiles.isNotEmpty &&
      (_reader.baseImage(page.index) != null ||
          page.tiles.every((tile) => _reader.image(page.index, tile) != null));

  // 适高双页可能永远不能同时入屏。只记末组两页或末页两半的实际曝光，
  // 避免预热的屏外底图、尚未探明的伙伴页或翻页动画提前触发读后清理。
  bool _canComplete(List<ReaderPagePlacement> pages) {
    if (_shownGeneration != _layout.generation || _reader.incognito) {
      _shownGeneration = _layout.generation;
      _shown.clear();
    }
    if (_reader.incognito || _turn.isAnimating || _motion.isAnimating || _flash != null) return false;
    final last = _reader.pageCount - 1;
    if (pages.every((page) => page.index != last)) return false;
    if (pages.any((page) => page.probe == null || _reader.pageFailed(page.index))) {
      _shown.clear();
      return false;
    }
    for (final page in pages) {
      if ((!_layout.continuous || page.index == last) && _fullyPainted(page)) {
        _shown.add((page.index, page.half));
      }
    }
    final focus = _layout.focus;
    if (_pointers > 0 || _fling.isAnimating || !_layout.completed || !_fullyPainted(focus)) return false;
    if (_layout.isSplitEnd(focus)) {
      return _shown.contains((last, PageHalf.left)) && _shown.contains((last, PageHalf.right));
    }
    return _layout.continuous || pages.every((page) => _shown.contains((page.index, page.half)));
  }

  void _scheduleSubmit() {
    final pages = _layout.pages;
    if (_pendingFrame == pages) return;
    _pendingFrame = pages;
    final generation = _generation;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_pendingFrame != pages) return;
      _pendingFrame = null;
      _submit(pages, generation);
    });
  }

  void _submit(List<ReaderPagePlacement> pages, int generation) {
    if (!mounted || _reader.loading || _reader.failed || _edge != null || _reader.jumpGeneration != generation ||
        _layout.pages != pages || _reader.session == null) {
      return;
    }
    final viewport = Offset.zero & _layout.size;
    final visible = <int, List<MangaReaderTileSpec>>{};
    for (final page in pages) {
      if (page.probe != null && !page.bounds.overlaps(viewport)) continue;
      // 连续模式可能在同一帧同时看到宽图的两个半页，保留双方的瓦片。
      visible.update(page.index, (prior) => [...prior, ...page.tiles], ifAbsent: () => page.tiles);
    }
    _reader.requestTiles(visible, velocity: _velocity);
    // 跟手、回弹和弹性位移期间只调度瓦片。在 _shown 记曝光前拦住，避免误触发读后删除。
    if (_following || _layout.overscrollBeyondInline != 0) return;
    final completed = _canComplete(pages);
    final focus = _layout.visibleFocus;
    _reader.showPage(focus.index, completed: !_layout.canAdvance);
    if (focus.probe == null || _reader.pageFailed(focus.index) || !_ready(focus)) return;
    if (_prefs.eInk && _lastPage != null && _lastPage != focus.index) {
      _flash?.cancel();
      setState(() {
        _flash = Timer(const Duration(milliseconds: 70), () {
          if (mounted) setState(() => _flash = null);
        });
      });
    }
    _lastPage = focus.index;
    _reader.reportAnchor(
      focus.anchor(_reader.session!.revision, _layout.anchorCenter),
      completed: completed,
    );
  }

  ButtonStyle _edgeButtonStyle(Color bg, {bool primary = false}) {
    final ink = _ink(bg);
    final pale = bg.computeLuminance() < .5 ? Colors.white.withValues(alpha: .16) : Colors.black.withValues(alpha: .09);
    return FilledButton.styleFrom(
      foregroundColor: primary ? bg : ink,
      iconColor: primary ? bg : ink,
      backgroundColor: primary ? ink : pale,
      // 主题的色调胶囊会盖住指定的纸面配色。
      backgroundBuilder: (_, _, child) => child!,
    );
  }

  Widget _enterChapter(bool forward, Color bg, {bool primary = false}) => FilledButton.icon(
    style: _edgeButtonStyle(bg, primary: primary),
    onPressed: () {
      _reader.hideOverlay();
      unawaited(_reader.changeChapter(forward));
    },
    icon: CampusIcon(forward ? CampusIcons.next : CampusIcons.previous),
    label: Text(forward ? '进入下一章' : '进入上一章'),
  );

  Widget _chapterSummary(String title, MangaChapterRecord chapter, Color ink) {
    final group = chapter.scanlatorLabel;
    return Column(
      mainAxisSize: MainAxisSize.min,
      spacing: CampusGap.tight,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          spacing: CampusGap.tight,
          children: [
            Text(title),
            if (_reader.session!.offlineChapterIds.contains(chapter.id))
              CampusIcon(CampusIcons.download, size: 18, color: ink, semanticLabel: '已离线'),
          ],
        ),
        Text(
          chapter.name,
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: CampusFontSize.body, fontWeight: FontWeight.w600, height: 1.25),
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
        ),
        if (group.isNotEmpty) Text(group, textAlign: TextAlign.center, maxLines: 2, overflow: TextOverflow.ellipsis),
      ],
    );
  }

  Widget _pagedTransition(bool forward, Color bg) {
    final session = _reader.session!;
    final chapter = forward ? session.next : session.previous;
    final missing = forward ? session.missingAfter : session.missingBefore;
    final ink = _ink(bg);
    final pane = mangaReaderPane(_layout.size, widget.hinge);
    final content = Column(
      mainAxisSize: MainAxisSize.min,
      spacing: CampusGap.section,
      children: [
        _chapterSummary(forward ? '已读完' : '当前', session.chapter, ink),
        if (chapter != null)
          Column(
            mainAxisSize: MainAxisSize.min,
            spacing: CampusGap.small,
            children: [
              _chapterSummary(forward ? '下一章' : '上一章', chapter, ink),
              if (missing > 0) Text('中间缺少 $missing 章'),
            ],
          )
        else
          Text(forward ? '后面没有章节了' : '前面没有章节了'),
        Wrap(
          spacing: CampusGap.medium,
          runSpacing: CampusGap.small,
          alignment: WrapAlignment.center,
          children: [
            FilledButton.tonalIcon(
              style: _edgeButtonStyle(bg),
              onPressed: () => _step(!forward),
              icon: const CampusIcon(CampusIcons.back),
              label: const Text('返回本章'),
            ),
            if (chapter != null) _enterChapter(forward, bg, primary: true),
          ],
        ),
      ],
    );
    return Material(
      color: bg,
      textStyle: Theme.of(context).textTheme.bodyMedium!.copyWith(color: ink),
      child: Stack(
        children: [
          Positioned.fromRect(
            rect: pane,
            child: ClipRect(
              child: SlideTransition(
                position: _slide,
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 460),
                    child: SingleChildScrollView(
                      primary: false,
                      padding: const EdgeInsets.all(CampusGap.large),
                      child: content,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _inlineTransition(bool forward, Color bg) {
    final session = _reader.session!;
    final chapter = forward ? session.next : session.previous;
    final missing = forward ? session.missingAfter : session.missingBefore;
    final next = forward ? '下一章' : '上一章';
    final ink = _ink(bg);
    final pane = mangaReaderPane(_layout.size, widget.hinge);
    Widget line(String label, String name) => Align(
      alignment: Alignment.centerLeft,
      child: Text(
        '$label：$name',
        style: const TextStyle(fontSize: CampusFontSize.body, fontWeight: FontWeight.w600),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
    );
    return Positioned(
      key: ValueKey(forward ? 'manga-reader-inline-footer' : 'manga-reader-inline-header'),
      left: pane.left,
      width: pane.width,
      top: forward ? _layout.inlineFooterTop : _layout.inlineHeaderTop,
      height: MangaReaderLayout.inlineEdgeHeight,
      child: MediaQuery.withClampedTextScaling(
        maxScaleFactor: 1.3,
        child: Material(
          color: bg,
          textStyle: Theme.of(context).textTheme.bodyMedium!.copyWith(color: ink, height: 1.2),
          child: Align(
            alignment: forward && _prefs.showInfoBar ? Alignment.topCenter : Alignment.center,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: CampusGap.large, vertical: CampusGap.small),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                spacing: CampusGap.tight,
                children: [
                  if (!forward && chapter != null) line(next, chapter.name),
                  line(forward ? '已读完' : '当前', session.chapter.name),
                  if (chapter == null)
                    Text(forward ? '后面没有章节了' : '前面没有章节了')
                  else ...[
                    if (forward) line(next, chapter.name),
                    if (missing > 0) Text('中间缺少 $missing 章', maxLines: 1, overflow: TextOverflow.ellipsis),
                    _enterChapter(forward, bg),
                    Text(
                      _layout.overscrollBeyondInline.abs() > _chapterThreshold
                          ? '松手进入$next'
                          : forward ? '继续上拉进入下一章' : '继续下拉进入上一章',
                      style: TextStyle(color: ink),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _wheel(PointerSignalEvent event) {
    if (event is! PointerScrollEvent) return;
    if (event.scrollDelta == Offset.zero || (!_layout.continuous && event.scrollDelta.dy == 0)) return;
    _stopMotion();
    _reader.hideOverlay();
    _reader.pauseAutoScroll();
    if (_layout.continuous) {
      _velocity = event.scrollDelta.dy.sign * _layout.size.height;
      setState(() => _layout.move(-event.scrollDelta));
    } else {
      _step(event.scrollDelta.dy > 0);
    }
  }

  Widget _canvas(BuildContext context, BoxConstraints constraints) {
    final size = constraints.biggest;
    if (_reader.session == null || size.isEmpty) return const SizedBox.shrink();
    final generation = _reader.jumpGeneration;
    final previousLayout = _layout.generation;
    final animate = _prefs.pageTransitions && !MediaQuery.disableAnimationsOf(context);
    if (_generation != generation) {
      _fling.stop();
      _motion.stop();
      _slide = const AlwaysStoppedAnimation(Offset.zero);
      _turn.stop();
      _flash?.cancel();
      _flash = null;
      _edge = null;
      _generation = generation;
    }
    final bg = switch (_prefs.background) {
      MangaReaderBackground.black => Colors.black,
      MangaReaderBackground.white => Colors.white,
      MangaReaderBackground.gray => const Color(0xff777777),
      MangaReaderBackground.auto => CampusPalette.of(context).surface,
    };
    _layout.layout(
      size,
      MediaQuery.devicePixelRatioOf(context),
      hingeWidth: widget.hinge?.width ?? 0,
      hingeLeft: widget.hinge?.left,
      focusJumpInSpread: _reader.focusJumpInSpread,
    );
    if (_layout.generation != previousLayout || _animatePages != animate || _reader.loading) {
      _invalidateGesture();
      _slide = const AlwaysStoppedAnimation(Offset.zero);
      _turn.stop();
    }
    _animatePages = animate;
    if (_layout.continuous) _edge = null;
    final pages = _layout.pages;
    if (_edge == null) _scheduleSubmit();
    final focus = _layout.visibleFocus;
    final bothVisible = !_layout.continuous &&
        pages.length == 2 &&
        pages.every((page) => page.bounds.overlaps(Offset.zero & size));
    final allowPageActions = !bothVisible && _allowPageActions(focus);
    final canvas = Semantics(
      container: true,
      label: _layout.label,
      onTap: widget.onToggleOverlay,
      onTapHint: _reader.overlayVisible ? '隐藏阅读菜单' : '显示阅读菜单',
      onLongPress: allowPageActions ? () => widget.onPageActions(focus.index) : null,
      onLongPressHint: allowPageActions ? '第 ${focus.index + 1} 页操作' : null,
      onIncrease: () => _step(true),
      onDecrease: () => _step(false),
      child: Listener(
        onPointerDown: _pointerDown,
        onPointerMove: _pointerMove,
        onPointerUp: _pointerEnd,
        onPointerCancel: _pointerEnd,
        onPointerSignal: _wheel,
        child: GestureDetector(
          // 读屏激活始终切换菜单，避免系统合成的画布中心点击落入类 Kindle 的下一页热区。
          excludeFromSemantics: true,
          behavior: HitTestBehavior.opaque,
          dragStartBehavior: DragStartBehavior.down,
          onTapUp: _tap,
          onDoubleTapDown: _prefs.doubleTapZoom ? _doubleDown : null,
          onDoubleTap: _prefs.doubleTapZoom ? _onDoubleTap : null,
          onScaleStart: _start,
          onScaleUpdate: _update,
          onScaleEnd: _end,
          onLongPressStart: _prefs.longTapMenu ? _longPress : null,
          child: _edge != null
              ? _pagedTransition(_edge!, bg)
              : ColoredBox(
                  color: bg,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      ClipRect(
                        child: SlideTransition(
                          position: _slide,
                          child: RepaintBoundary(
                            child: CustomPaint(
                              key: const ValueKey('reader-canvas'),
                              painter: MangaReaderPainter(
                                controller: _reader,
                                pages: pages,
                                drag: _dragOffset,
                                baseImage: _reader.baseImage,
                                baseSpec: _reader.baseSpec,
                                fallbackTiles: _reader.paintFallback,
                              ),
                            ),
                          ),
                        ),
                      ),
                      if (_prefs.customBrightness && _prefs.brightness < 0)
                        IgnorePointer(
                          child: ColoredBox(
                            key: const ValueKey('reader-dim'),
                            color: Colors.black.withValues(alpha: (-_prefs.brightness).clamp(0, .75)),
                          ),
                        ),
                      if (_layout.continuous && _layout.inInlineHeader) _inlineTransition(false, bg),
                      if (_layout.continuous && _layout.inInlineFooter) _inlineTransition(true, bg),
                      if (bothVisible)
                        for (final page in pages)
                          if (_allowPageActions(page))
                            Positioned.fromRect(
                              rect: page.bounds.intersect(Offset.zero & size),
                              child: Semantics(
                                container: true,
                                label: '第 ${page.index + 1} 页',
                                onLongPress: () => widget.onPageActions(page.index),
                                onLongPressHint: '页面操作',
                              ),
                            ),
                      ..._indicators(bg),
                      if (_flash != null) const IgnorePointer(child: ColoredBox(color: Colors.white)),
                    ],
                  ),
                ),
        ),
      ),
    );
    // 页尾卡片和信息栏按同一帧排版结果互斥，避免两行页码盖住换章按钮和提示。
    final viewport = Stack(
      fit: StackFit.expand,
      children: [canvas, if (!_layout.inInlineFooter && widget.infoBar != null) widget.infoBar!],
    );
    // iOS 路由在全屏识别单轴返回，双轴缩放识别器默认需两倍位移。横向阅读或放大时
    // 令内层与路由在相同阈值竞争，让画布优先处理；普通竖向阅读保留路由手势。
    if (!campusIos) return viewport;
    final media = MediaQuery.of(context);
    final slop = media.gestureSettings.touchSlop ?? kTouchSlop;
    return MediaQuery(
      data: _layout.vertical && !_layout.wideContent
          ? media
          : media.copyWith(gestureSettings: DeviceGestureSettings(touchSlop: slop / 2)),
      child: viewport,
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _reader,
    builder: (context, _) => LayoutBuilder(builder: _canvas),
  );
}
