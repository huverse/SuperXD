// 依 Mihon e4329370 (Apache-2.0) 的阅读模式和翻页语义独立实现。
import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';

import 'package:superxd/domain/manga_reader_geometry.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_tokens.dart';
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
  });

  final Rect? hinge;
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
  static const _turnDuration = Duration(milliseconds: 180);
  late final _turn = AnimationController(vsync: this, value: 1, duration: _turnDuration);
  Animation<Offset> _slide = const AlwaysStoppedAnimation(Offset.zero);
  double _lastScroll = 0;
  double _scaleStart = 1;
  Offset _drag = Offset.zero;
  Offset _doubleTap = Offset.zero;
  bool _pinching = false;
  bool _canDragUp = false;
  bool _canDragDown = false;
  Duration? _lastDragTime;
  bool? _edge;
  int _generation = -1;
  int? _lastPage;
  Timer? _flash;

  @override
  void initState() {
    super.initState();
    _attach();
  }

  void _attach() {
    _generation = -1;
    _layout = MangaReaderLayout(_reader);
    _reader.onStep = _step;
    _reader.onScrollBy = _auto;
  }

  void _detach(MangaReaderController reader) {
    reader.onStep = null;
    reader.onScrollBy = null;
  }

  Widget _retry(int index, Color background) {
    final verify = widget.onVerify != null && _reader.pageChallenge(index) != null;
    final palette = CampusPalette.of(context);
    final dark = background.computeLuminance() <= .5;
    final foreground = dark ? Colors.white : palette.onSurface;
    final fill = !dark
        ? palette.surface
        : background.computeLuminance() <= .05
        ? Colors.white.withValues(alpha: .16)
        : Colors.black.withValues(alpha: .55);
    return FilledButton.tonalIcon(
      style: FilledButton.styleFrom(
        foregroundColor: foreground,
        iconColor: foreground,
        backgroundColor: fill,
      ),
      onPressed: verify ? () => widget.onVerify!(index) : () => _reader.retryPage(index),
      icon: CampusIcon(verify ? CampusIcons.web : CampusIcons.sync),
      label: Text(verify ? '进行验证' : '重新加载'),
    );
  }

  @override
  void didUpdateWidget(MangaReaderViewport oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_reader != oldWidget.controller) {
      _detach(oldWidget.controller);
      _attach();
    }
  }

  @override
  void dispose() {
    _detach(_reader);
    _fling.dispose();
    _turn.dispose();
    _flash?.cancel();
    super.dispose();
  }

  void _scrollTick() {
    final delta = _fling.value - _lastScroll;
    _lastScroll = _fling.value;
    if (delta == 0) return;
    if (delta < 0 ? _layout.atEnd : _layout.atStart) {
      _fling.stop();
      return;
    }
    _velocity = -_fling.velocity / _layout.size.height;
    setState(() => _layout.move(Offset(0, delta)));
  }

  void _auto(double fraction) {
    if (_layout.atEnd || _edge != null || _reader.pageFailed(_layout.focus.index)) {
      _reader.pauseAutoScroll();
      return;
    }
    setState(() => _layout.move(Offset(0, -fraction * _layout.size.height)));
  }

  void _step(bool forward) {
    _fling.stop();
    if (_turn.isAnimating) _turn.value = 1;
    if (_edge != null) {
      if (_edge == forward) {
        unawaited(_reader.changeChapter(forward));
      } else {
        setState(() => _edge = null);
      }
      return;
    }
    _velocity = forward ? 1 : -1;
    final animate = _prefs.pageTransitions && !MediaQuery.disableAnimationsOf(context);
    final moved = _layout.step(forward, animateScroll: animate ? _scrollStep : null);
    if (!moved) _reader.pauseAutoScroll();
    if (animate && moved && !_fling.isAnimating) {
      // 只平移新画面的绘制层，不为过渡额外固定上一组瓦片。
      // 竖向折痕两侧单独排版，沿折痕移动，避免过渡时把内容推入另一屏。
      final from = _layout.vertical || (widget.hinge != null && MangaReaderLayout.usesDoublePages(_reader, _layout.size))
          ? Offset(0, forward ? .1 : -.1)
          : Offset(forward != _layout.rtl ? .1 : -.1, 0);
      _slide = Tween(begin: from, end: Offset.zero).chain(CurveTween(curve: Curves.easeOutCubic)).animate(_turn);
      unawaited(_turn.forward(from: 0));
    }
    setState(() {
      if (!moved) _edge = forward;
    });
  }

  void _scrollStep(double delta) {
    _lastScroll = 0;
    _fling.value = 0;
    unawaited(_fling.animateTo(delta, duration: _turnDuration, curve: Curves.easeOutCubic));
  }

  void _tap(TapUpDetails details) {
    final tap = details.localPosition;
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
    if (_edge != null) return;
    for (final page in _layout.pages) {
      if (page.bounds.contains(details.localPosition) && page.probe != null) {
        widget.onPageActions(page.index);
        break;
      }
    }
  }

  void _start(ScaleStartDetails details) {
    _scaleStart = _layout.zoom;
    _pinching = details.pointerCount > 1;
    _drag = Offset.zero;
    // 只在手势开始时就已抵达边缘，才允许这次拖动翻页或显示章节过渡。
    _canDragUp = _layout.continuous
        ? _layout.atEnd
        : _layout.vertical
        ? _layout.atBottom
        : _layout.atRight;
    _canDragDown = _layout.continuous
        ? _layout.atStart
        : _layout.vertical
        ? _layout.atTop
        : _layout.atLeft;
    _lastDragTime = details.sourceTimeStamp;
  }

  void _update(ScaleUpdateDetails details) {
    _pinching |= details.pointerCount > 1;
    _drag += details.focalPointDelta;
    if (_edge != null) return;
    final now = details.sourceTimeStamp;
    final last = _lastDragTime;
    _lastDragTime = now;
    if (_layout.continuous && now != null && last != null && now > last) {
      _velocity =
          -details.focalPointDelta.dy *
          Duration.microsecondsPerSecond /
          (now - last).inMicroseconds /
          _layout.size.height;
    }
    if (_pinching) {
      setState(
        () => _layout.move(
          details.focalPointDelta,
          scale: _scaleStart * details.scale,
          focalPoint: details.localFocalPoint,
        ),
      );
    } else if (_layout.continuous || _layout.tallContent || _layout.wideContent) {
      setState(() => _layout.move(details.focalPointDelta));
    }
  }

  void _end(ScaleEndDetails details) {
    if (_pinching || details.pointerCount > 0) return;
    final speed = details.velocity.pixelsPerSecond;
    final vertical = _layout.vertical;
    final main = vertical ? _drag.dy : _drag.dx;
    final cross = vertical ? _drag.dx : _drag.dy;
    final velocity = vertical ? speed.dy : speed.dx;
    final fromEdge = main < 0 ? _canDragUp : _canDragDown;
    if (_layout.continuous && _edge == null) {
      final atBoundary = main < 0 ? _layout.atEnd : _layout.atStart;
      if (fromEdge && atBoundary && main.abs() > 72 && main.abs() > cross.abs() && _layout.zoom <= 1) {
        _step(main < 0);
      } else if (!atBoundary && velocity.abs() > 100) {
        _lastScroll = 0;
        _fling.value = 0;
        unawaited(_fling.animateWith(FrictionSimulation(.01, 0, velocity)));
      }
      return;
    }
    if ((_edge == null && (!fromEdge || _layout.zoom > 1)) || main.abs() <= cross.abs()) return;
    if (main.abs() > 44 || velocity.abs() > 500) _step((main < 0) != _layout.rtl);
  }

  bool _ready(ReaderPagePlacement page) => page.tiles.any((tile) => _reader.image(page.index, tile) != null);

  void _submit(List<ReaderPagePlacement> pages, int generation) {
    if (!mounted || _reader.jumpGeneration != generation || _layout.pages != pages || _reader.session == null) return;
    final visible = <int, List<MangaReaderTileSpec>>{};
    for (final page in pages) {
      // 连续模式可能在同一帧同时看到宽图的两个半页，保留双方的瓦片。
      visible.update(page.index, (prior) => [...prior, ...page.tiles], ifAbsent: () => page.tiles);
    }
    _reader.requestTiles(visible, velocity: _velocity);
    final focus = _layout.focus;
    _reader.showPage(focus.index);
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
      completed: _layout.completed && focus.tiles.every((tile) => _reader.image(focus.index, tile) != null),
    );
  }

  Widget _transition(bool forward) {
    final session = _reader.session!;
    final chapter = forward ? session.next : session.previous;
    final missing = forward ? session.missingAfter : session.missingBefore;
    final palette = CampusPalette.of(context);
    return ColoredBox(
      color: palette.surface,
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(CampusGap.section),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            spacing: CampusGap.medium,
            children: [
              Text(session.chapter.name, style: Theme.of(context).textTheme.titleLarge, textAlign: TextAlign.center),
              if (chapter == null)
                Text(forward ? '已读到最后一章' : '已是第一章')
              else ...[
                Text('${forward ? '下一章' : '上一章'}  ${chapter.name}', textAlign: TextAlign.center),
                if (missing > 0) Text('中间缺少 $missing 章'),
              ],
              Wrap(
                spacing: CampusGap.medium,
                runSpacing: CampusGap.small,
                alignment: WrapAlignment.center,
                children: [
                  FilledButton.tonalIcon(
                    onPressed: () => _step(!forward),
                    icon: const CampusIcon(CampusIcons.back),
                    label: const Text('返回本章'),
                  ),
                  if (chapter != null)
                    FilledButton.tonalIcon(
                      onPressed: () => _step(forward),
                      icon: CampusIcon(forward ? CampusIcons.next : CampusIcons.previous),
                      label: Text(forward ? '进入下一章' : '进入上一章'),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _canvas(BuildContext context, BoxConstraints constraints) {
    final size = constraints.biggest;
    if (_reader.session == null || size.isEmpty) return const SizedBox.shrink();
    final generation = _reader.jumpGeneration;
    if (_generation != generation) {
      _fling.stop();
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
    );
    final pages = _layout.pages;
    if (_edge == null) WidgetsBinding.instance.addPostFrameCallback((_) => _submit(pages, generation));
    final canvas = Semantics(
      label: _layout.label,
      onIncrease: () => _step(true),
      onDecrease: () => _step(false),
      child: Listener(
        onPointerDown: (_) {
          _fling.stop();
          if (_turn.isAnimating) _turn.value = 1;
        },
        onPointerSignal: (event) {
          if (event is! PointerScrollEvent) return;
          _reader.pauseAutoScroll();
          if (_layout.continuous) {
            setState(() => _layout.move(-event.scrollDelta));
          } else {
            _step(event.scrollDelta.dy > 0);
          }
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          dragStartBehavior: DragStartBehavior.down,
          onTapUp: _tap,
          onDoubleTapDown: (details) => _doubleTap = details.localPosition,
          onDoubleTap: () {
            if (_edge == null) {
              setState(
                () => _layout.move(
                  Offset.zero,
                  scale: _layout.zoom > 1 ? 1 : _prefs.doubleTapScale,
                  focalPoint: _doubleTap,
                ),
              );
            }
          },
          onScaleStart: _start,
          onScaleUpdate: _update,
          onScaleEnd: _end,
          onLongPressStart: _prefs.longTapMenu ? _longPress : null,
          child: _edge != null
              ? _transition(_edge!)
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
                              painter: MangaReaderPainter(controller: _reader, pages: pages),
                            ),
                          ),
                        ),
                      ),
                      for (final page in pages)
                        if (page.bounds.overlaps(Offset.zero & size) &&
                            (_reader.pageFailed(page.index) || !_ready(page)))
                          Positioned.fromRect(
                            rect: page.bounds.intersect(Offset.zero & size),
                            child: Center(
                              child: _reader.pageFailed(page.index)
                                  ? _retry(page.index, bg)
                                  : CampusLoader(color: bg.computeLuminance() > .5 ? Colors.black : Colors.white),
                            ),
                          ),
                      if (_prefs.customBrightness && _prefs.brightness < 0)
                        IgnorePointer(
                          child: ColoredBox(
                            key: const ValueKey('reader-dim'),
                            color: Colors.black.withValues(alpha: -_prefs.brightness),
                          ),
                        ),
                      if (_flash != null) const IgnorePointer(child: ColoredBox(color: Colors.white)),
                    ],
                  ),
                ),
        ),
      ),
    );
    // iOS 路由在全屏识别单轴返回，双轴缩放识别器默认需两倍位移。横向阅读或放大时
    // 令内层与路由在相同阈值竞争，让画布优先处理；普通竖向阅读保留路由手势。
    if (!campusIos) return canvas;
    final media = MediaQuery.of(context);
    final slop = media.gestureSettings.touchSlop ?? kTouchSlop;
    return MediaQuery(
      data: _layout.vertical && !_layout.wideContent
          ? media
          : media.copyWith(gestureSettings: DeviceGestureSettings(touchSlop: slop / 2)),
      child: canvas,
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _reader,
    builder: (context, _) => LayoutBuilder(builder: _canvas),
  );
}
