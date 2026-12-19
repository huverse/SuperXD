import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';

import 'package:superxd/theme/campus_background.dart';
import 'package:superxd/theme/campus_motion.dart';
import 'package:superxd/theme/glass_panel.dart';

// 0..24dp 边缘渐隐按 2dp 步进量化：非零微滚立即进首档（2dp），避免滑入滑出首尾 24dp 期间每亚像素重建组件与渐变着色器。
double quantizeScrollFade(double value) {
  if (value <= 0) return 0;
  return math.max(2.0, (value / 2).roundToDouble() * 2);
}

// 内容层在浮动玻璃栏下的柔和滚动边缘：只渐隐内容本身，露出真实动态背景，不叠纯色遮罩。
// 遮罩把子树放进离屏层，子树内不能再有玻璃，否则玻璃取不到外层背景；高对比度时不渐隐。
// 用自定义 RenderProxyBox 保持节点深度始终恒定（不重建子树与滚动状态），同时在上下均无需渐隐时直接跳过 ShaderMaskLayer 离屏合成与裁剪，
// 并在尺寸与渐隐高度不变时复用缓存好的渐变 Shader，不在转场每一帧重建渐变。
class _ScrollEdgeFadeLink {
  _RenderScrollEdgeFade? _box;
  void Function(_RenderScrollEdgeFade box)? _onPostLayout;
}

class ScrollEdgeFade extends SingleChildRenderObjectWidget {
  const ScrollEdgeFade({super.key, this.top = 0, required this.bottom, required super.child, this.keep = false, this.tail = 0})
      : _bottomActive = true,
        _link = null,
        _fogCache = null,
        _fogRepaint = null,
        _slideRepaint = null;

  const ScrollEdgeFade._({
    required this.top,
    required this.bottom,
    required super.child,
    required this.tail,
    required this._bottomActive,
    required this._link,
    required this._fogCache,
    required this._fogRepaint,
    required this._slideRepaint,
  }) : keep = true;

  // 内容已滚过上缘时的淡出高度，0表示未滚动不淡出。
  final double top;
  // 子树底部被玻璃栏覆盖的高度，0表示没有浮动栏。
  final double bottom;
  // 兼容已有调用签名；节点本身恒定在树上，无需靠切换子树保状态。
  final bool keep;
  // 没有浮动栏时，下面还有内容的那段下缘自身淡出的高度（最多 24），滚到底为 0，不留一条硬切的线。
  final double tail;
  final bool _bottomActive;
  final _ScrollEdgeFadeLink? _link;
  final AtmosphereCache? _fogCache;
  final Listenable? _fogRepaint;
  final Listenable? _slideRepaint;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderScrollEdgeFade(
    top,
    bottom,
    tail,
    _bottomActive,
    MediaQuery.highContrastOf(context),
    _link,
    _fogCache,
    _fogRepaint,
    _slideRepaint,
  );

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) {
    final box = renderObject as _RenderScrollEdgeFade;
    box
      ..link = _link
      ..top = top
      ..bottom = bottom
      ..tail = tail
      ..bottomActive = _bottomActive
      ..disabled = MediaQuery.highContrastOf(context)
      ..updateFog(_fogCache, _fogRepaint, _slideRepaint);
  }
}

class _RenderScrollEdgeFade extends RenderProxyBox {
  _RenderScrollEdgeFade(
    double top,
    double bottom,
    double tail,
    this._bottomActive,
    this._disabled,
    _ScrollEdgeFadeLink? link,
    this._fogCache,
    this._fogRepaint,
    this._slideRepaint,
  )   : _top = quantizeScrollFade(top),
        _bottom = bottom,
        _tail = quantizeScrollFade(tail),
        _link = link {
    _link?._box = this;
  }

  static const _maxCachedShaders = 32;
  static final _shaderCache = <(Size, double, double, double), Shader>{};
  static final _veilShaderCache = <(double, double, double, double), Shader>{};

  _ScrollEdgeFadeLink? _link;
  set link(_ScrollEdgeFadeLink? value) {
    if (identical(_link, value)) return;
    if (identical(_link?._box, this)) _link?._box = null;
    _link = value;
    _link?._box = this;
  }

  AtmosphereCache? _fogCache;
  Listenable? _fogRepaint;
  Listenable? _slideRepaint;
  bool _listeningFog = false;
  bool _listeningSlide = false;

  void _onExternalRepaint() {
    if (attached && _active && _fogCache != null) markNeedsPaint();
  }

  void _syncExternalListeners() {
    final wantFog = attached && _active && _fogCache != null && _fogRepaint != null;
    if (wantFog != _listeningFog) {
      if (wantFog) {
        _fogRepaint!.addListener(_onExternalRepaint);
      } else {
        _fogRepaint?.removeListener(_onExternalRepaint);
      }
      _listeningFog = wantFog;
    }
    final wantSlide = attached && _active && _fogCache != null && _slideRepaint != null;
    if (wantSlide != _listeningSlide) {
      if (wantSlide) {
        _slideRepaint!.addListener(_onExternalRepaint);
      } else {
        _slideRepaint?.removeListener(_onExternalRepaint);
      }
      _listeningSlide = wantSlide;
    }
  }

  void updateFog(AtmosphereCache? cache, Listenable? fogRepaint, Listenable? slideRepaint) {
    final cacheChanged = !identical(_fogCache, cache);
    final fogChanged = !identical(_fogRepaint, fogRepaint);
    final slideChanged = !identical(_slideRepaint, slideRepaint);
    if (!cacheChanged && !fogChanged && !slideChanged) return;
    if (fogChanged && _listeningFog) {
      _fogRepaint?.removeListener(_onExternalRepaint);
      _listeningFog = false;
    }
    if (slideChanged && _listeningSlide) {
      _slideRepaint?.removeListener(_onExternalRepaint);
      _listeningSlide = false;
    }
    _fogCache = cache;
    _fogRepaint = fogRepaint;
    _slideRepaint = slideRepaint;
    _syncExternalListeners();
    if (cacheChanged) {
      markNeedsPaint();
      markNeedsCompositingBitsUpdate();
    }
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _syncExternalListeners();
  }

  @override
  void detach() {
    if (_listeningFog) {
      _fogRepaint?.removeListener(_onExternalRepaint);
      _listeningFog = false;
    }
    if (_listeningSlide) {
      _slideRepaint?.removeListener(_onExternalRepaint);
      _listeningSlide = false;
    }
    super.detach();
  }

  double _top;
  double get top => _top;
  set top(double value) {
    final next = quantizeScrollFade(value);
    if (_top == next) return;
    _top = next;
    _invalidateShader();
    _syncExternalListeners();
    markNeedsPaint();
    markNeedsCompositingBitsUpdate();
  }

  double _bottom;
  double get bottom => _bottom;
  set bottom(double value) {
    if (_bottom == value) return;
    _bottom = value;
    _invalidateShader();
    _syncExternalListeners();
    markNeedsPaint();
    markNeedsCompositingBitsUpdate();
  }

  double _tail;
  double get tail => _tail;
  set tail(double value) {
    final next = quantizeScrollFade(value);
    if (_tail == next) return;
    _tail = next;
    _invalidateShader();
    _syncExternalListeners();
    markNeedsPaint();
    markNeedsCompositingBitsUpdate();
  }

  bool _bottomActive;
  set bottomActive(bool value) {
    if (_bottomActive == value) return;
    _bottomActive = value;
    _invalidateShader();
    _syncExternalListeners();
    markNeedsPaint();
    markNeedsCompositingBitsUpdate();
  }

  bool _disabled;
  set disabled(bool value) {
    if (_disabled == value) return;
    _disabled = value;
    _syncExternalListeners();
    markNeedsPaint();
    markNeedsCompositingBitsUpdate();
  }

  void _syncMetrics({required double top, required double tail, required bool bottomActive}) {
    if (debugDoingThisPaint) return;
    final nextTop = quantizeScrollFade(top);
    final nextTail = quantizeScrollFade(tail);
    if (_top == nextTop && _tail == nextTail && _bottomActive == bottomActive) return;
    _top = nextTop;
    _tail = nextTail;
    _bottomActive = bottomActive;
    _invalidateShader();
    _syncExternalListeners();
    markNeedsPaint();
    markNeedsCompositingBitsUpdate();
  }

  double get _effectiveBottom => _bottomActive ? _bottom : 0;

  bool get _active => !_disabled && (_top > 0 || _effectiveBottom > 0 || _tail > 0);

  @override
  bool get alwaysNeedsCompositing => _active && _fogCache == null;

  Shader? _shader;
  Size? _shaderSize;
  final _clipLayer = LayerHandle<ClipRectLayer>();

  void _invalidateShader() {
    _shader = null;
    _shaderSize = null;
  }

  @override
  void performLayout() {
    super.performLayout();
    _link?._onPostLayout?.call(this);
  }

  Shader _resolveShader(Size boundsSize) {
    final effectiveBottom = _effectiveBottom;
    if (_shader != null && _shaderSize == boundsSize) return _shader!;
    final cacheKey = (boundsSize, _top, effectiveBottom, _tail);
    final cached = _shaderCache.remove(cacheKey);
    if (cached != null) {
      _shaderCache[cacheKey] = cached;
      _shaderSize = boundsSize;
      return _shader = cached;
    }
    final height = boundsSize.height;
    const solid = Colors.white;
    final colors = <Color>[];
    final stops = <double>[];
    final entered = height > 0 ? (_top / height).clamp(0.0, 1.0) : 0.0;
    if (_top > 0) {
      colors.addAll([solid.withValues(alpha: 0), solid]);
      stops.addAll([0, entered]);
    } else {
      colors.add(solid);
      stops.add(0);
    }
    if (effectiveBottom > 0) {
      // 进入玻璃前开始淡出，玻璃上部仍透出内容，下缘前完全透明，避免残字和列表裁切线。
      final start = height > 0 ? ((height - effectiveBottom - 16) / height).clamp(entered, 1.0) : 1.0;
      final under = height > 0 ? ((height - effectiveBottom * .6) / height).clamp(start, 1.0) : 1.0;
      final clear = height > 0 ? ((height - effectiveBottom * .2) / height).clamp(under, 1.0) : 1.0;
      colors.addAll([solid, solid.withValues(alpha: .55), solid.withValues(alpha: 0), solid.withValues(alpha: 0)]);
      stops.addAll([start, under, clear, 1]);
    } else if (_tail > 0) {
      colors.addAll([solid, solid.withValues(alpha: 0)]);
      stops.addAll([height > 0 ? ((height - _tail) / height).clamp(entered, 1.0) : 1.0, 1]);
    } else {
      colors.add(solid);
      stops.add(1);
    }
    final created = LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: colors, stops: stops).createShader(Offset.zero & boundsSize);
    if (_shaderCache.length >= _maxCachedShaders) {
      _shaderCache.remove(_shaderCache.keys.first);
    }
    _shaderCache[cacheKey] = created;
    _shaderSize = boundsSize;
    return _shader = created;
  }

  static Shader _resolveVeilShader(double topY, double bottomY, List<Color> colors, List<double> stops, double kind) {
    final key = (topY, bottomY, stops.length > 2 ? stops[1] : 0.0, kind);
    final cached = _veilShaderCache.remove(key);
    if (cached != null) {
      _veilShaderCache[key] = cached;
      return cached;
    }
    final created = LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: colors,
      stops: stops,
    ).createShader(Rect.fromLTRB(0, topY, 1, bottomY));
    if (_veilShaderCache.length >= _maxCachedShaders) {
      _veilShaderCache.remove(_veilShaderCache.keys.first);
    }
    return _veilShaderCache[key] = created;
  }

  // 云雾背景窄带面纱快径：仅当祖先变换为纯二维平移（不含缩放/旋转/斜切/透视）时启用，
  // 直接将子页面画在主帧缓冲（彻底消除 14MB 整屏 ShaderMaskLayer），仅在顶部/底部极薄渐隐带内按实时屏幕坐标叠加同源云雾贴图（透明度 1-m(y)）：
  // 对纯平移同源云雾像素 (1-m)B + m(C+(1-a_C)B) == mC + (1-m*a_C)B，与整屏 BlendMode.dstIn 等价，GPU 填充面积缩减 33–65 倍；
  // 遇到缩放/旋转等非平移变换或壁纸/高对比度/弹窗时自动回退至 BlendMode.dstIn。
  void _paintFogVeilStrips(PaintingContext context, Offset offset, ui.Image fogImage, double fogScale, Offset screenOrigin) {
    final fogLogicalW = fogImage.width / fogScale;
    final visLeft = math.max(0.0, -screenOrigin.dx);
    final visRight = math.min(size.width, fogLogicalW - screenOrigin.dx);
    if (visRight <= visLeft + .5) return;

    final canvas = context.canvas;
    final imgPaint = Paint()..filterQuality = FilterQuality.medium;

    void drawStrip(double localTop, double localBottom, List<Color> colors, List<double> stops, double kind) {
      if (localBottom <= localTop + .5) return;
      final dst = Rect.fromLTRB(offset.dx + visLeft, offset.dy + localTop, offset.dx + visRight, offset.dy + localBottom);
      final src = Rect.fromLTRB(
        (screenOrigin.dx + visLeft) * fogScale,
        (screenOrigin.dy + localTop) * fogScale,
        (screenOrigin.dx + visRight) * fogScale,
        (screenOrigin.dy + localBottom) * fogScale,
      );
      final maskPaint = Paint()
        ..blendMode = BlendMode.dstIn
        ..shader = _resolveVeilShader(dst.top, dst.bottom, colors, stops, kind);
      canvas.saveLayer(dst, Paint());
      canvas.drawImageRect(fogImage, src, dst, imgPaint);
      canvas.drawRect(dst, maskPaint);
      canvas.restore();
    }

    if (_top > 0) {
      final topEnd = math.min(_top, size.height);
      drawStrip(0, topEnd, const [Color(0xFFFFFFFF), Color(0x00FFFFFF)], const [0.0, 1.0], 1);
    }

    final effectiveBottom = _effectiveBottom;
    if (effectiveBottom > 0) {
      final stripTop = (size.height - effectiveBottom - 16).clamp(_top, size.height);
      final stripH = size.height - stripTop;
      if (stripH > .5) {
        final sUnder = ((size.height - effectiveBottom * .6 - stripTop) / stripH).clamp(0.0, 1.0);
        final sClear = ((size.height - effectiveBottom * .2 - stripTop) / stripH).clamp(sUnder, 1.0);
        drawStrip(
          stripTop,
          size.height,
          const [Color(0x00FFFFFF), Color(0x73FFFFFF), Color(0xFFFFFFFF), Color(0xFFFFFFFF)],
          [0.0, sUnder, sClear, 1.0],
          2,
        );
      }
    } else if (_tail > 0) {
      final stripTop = (size.height - _tail).clamp(_top, size.height);
      drawStrip(stripTop, size.height, const [Color(0x00FFFFFF), Color(0xFFFFFFFF)], const [0.0, 1.0], 3);
    }
  }

  void _paintCanvasMaskFallback(PaintingContext context, Offset offset, RenderBox currentChild) {
    layer = null;
    _clipLayer.layer = null;
    final bounds = offset & size;
    final hidden = _effectiveBottom * .2;
    final canvas = context.canvas;
    canvas.saveLayer(bounds, Paint());
    if (hidden > 0) {
      canvas.save();
      canvas.clipRect(Rect.fromLTWH(offset.dx, offset.dy, size.width, (size.height - hidden).clamp(0.0, size.height)));
      context.paintChild(currentChild, offset);
      canvas.restore();
    } else {
      context.paintChild(currentChild, offset);
    }
    final maskPaint = Paint()
      ..blendMode = BlendMode.dstIn
      ..shader = _resolveShader(size);
    canvas.save();
    canvas.translate(offset.dx, offset.dy);
    canvas.drawRect(Offset.zero & size, maskPaint);
    canvas.restore();
    canvas.restore();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final currentChild = child;
    if (currentChild == null) return;
    if (!_active || size.isEmpty) {
      layer = null;
      _clipLayer.layer = null;
      context.paintChild(currentChild, offset);
      return;
    }
    final fogCache = _fogCache;
    final fogImage = fogCache?.image;
    if (fogCache != null && fogImage != null && fogCache.scale > 0) {
      final screenOrigin = MatrixUtils.getAsTranslation(getTransformTo(null));
      if (screenOrigin != null) {
        layer = null;
        _clipLayer.layer = null;
        context.paintChild(currentChild, offset);
        _paintFogVeilStrips(context, offset, fogImage, fogCache.scale, screenOrigin);
        return;
      }
      if (!needsCompositing) {
        _paintCanvasMaskFallback(context, offset, currentChild);
        return;
      }
      // 子树本身含合成边界（如 CampusScrollFade 内层 RepaintBoundary）时直接回退至 ShaderMaskLayer，
      // 避免 canvas.saveLayer 跨 paintChild 重绘边界后句柄失效。
    }
    final hidden = _effectiveBottom * .2;
    final maskLayer = (layer as ShaderMaskLayer? ?? ShaderMaskLayer())
      ..shader = _resolveShader(size)
      ..maskRect = offset & size
      ..blendMode = BlendMode.dstIn;
    layer = maskLayer;
    context.pushLayer(
      maskLayer,
      (innerContext, innerOffset) {
        if (hidden <= 0) {
          _clipLayer.layer = null;
          innerContext.paintChild(currentChild, innerOffset);
          return;
        }
        // 完全透明段直接不画：遮罩边缘落在非整数像素时最后一行会漏出内容细线。
        final clip = Rect.fromLTRB(0, 0, size.width, (size.height - hidden).clamp(0.0, size.height));
        _clipLayer.layer = innerContext.pushClipRect(
          needsCompositing,
          innerOffset,
          clip,
          (clippedContext, clippedOffset) => clippedContext.paintChild(currentChild, clippedOffset),
          oldLayer: _clipLayer.layer,
        );
      },
      offset,
    );
  }

  @override
  void dispose() {
    if (_listeningFog) {
      _fogRepaint?.removeListener(_onExternalRepaint);
      _listeningFog = false;
    }
    if (_listeningSlide) {
      _slideRepaint?.removeListener(_onExternalRepaint);
      _listeningSlide = false;
    }
    if (identical(_link?._box, this)) _link?._box = null;
    _clipLayer.layer = null;
    super.dispose();
  }
}

// 页面滚动区的内边距：底边再加上系统手势条（导航栏）的高度。滚动区不包 SafeArea 的底边，内容一直画到屏幕最底下、
// 滚到底时最后一项完整停在手势条上方（安卓 15 起强制全面屏的通行做法）；包了 SafeArea 的底边，滚动区会在手势条上方硬切，
// 再叠上下缘渐隐就像页面被截断（11-23 用户截图指出很多页都这样）。code_conventions_test.dart 守护 CampusScrollFade 里的 SafeArea 不留底边。
EdgeInsets campusScrollPadding(BuildContext context, EdgeInsets padding) => padding + EdgeInsets.only(bottom: MediaQuery.paddingOf(context).bottom);

// CustomScrollView 的同一件事：放在 slivers 最后，留出手势条的高度。
class CampusScrollTail extends StatelessWidget {
  const CampusScrollTail({super.key});

  @override
  Widget build(BuildContext context) => SliverToBoxAdapter(child: SizedBox(height: MediaQuery.paddingOf(context).bottom));
}

// 页面滚动区的柔和边缘（鸿蒙标题栏渐变、iOS 滚动边缘的轻量做法）：透明顶栏下，内容滚过上缘时自身渐隐（最多24dp），
// 露出真实背景而不是被一条硬线截断；下缘有浮动底栏时按覆盖高度渐隐，没有时下面还有内容就同样自身渐隐（最多24dp，滚到底不淡），
// 不在滚动区下缘留一条硬切的线（10-27 课表学期视图底部被截成一条直线后加）。听子树里的纵向滚动（含横向翻页里的每页列表）。子树里同样不能放玻璃。
class CampusScrollFade extends StatefulWidget {
  const CampusScrollFade({super.key, this.bottom = 0, this.fogVeil = true, required this.child});
  // 自绘头图等场景需露出滚动区背后的真实内容，关闭云雾贴图优化，沿用 dstIn 渐隐。
  final bool fogVeil;
  final double bottom;
  final Widget child;
  @override
  State<CampusScrollFade> createState() => _CampusScrollFadeState();
}

class _CampusScrollFadeState extends State<CampusScrollFade> {
  final _link = _ScrollEdgeFadeLink();
  double _top = 0;
  double _tail = 0;
  bool _bottomActive = false;
  bool _synced = false;

  @override
  void initState() {
    super.initState();
    _link._onPostLayout = _syncInitial;
  }

  @override
  void dispose() {
    _link._onPostLayout = null;
    _link._box = null;
    super.dispose();
  }

  // 首帧排版完成瞬间（flushCompositingBits 与 flushPaint 之前）直接把子树视口度量同步给 RenderObject：
  // 长页面在首帧即一次性带好下缘渐隐光栅（消除转场第 1 帧整屏 15MB 重绘尖峰），短页面直接旁路离屏 ShaderMaskLayer。
  void _syncInitial(_RenderScrollEdgeFade box) {
    if (_synced || !mounted) return;
    ScrollableState? found;
    void visit(Element element) {
      if (found != null) return;
      final widget = element.widget;
      if (widget is Offstage && widget.offstage) return;
      if (widget is TickerMode && !widget.enabled) return;
      if (element is StatefulElement && element.state is ScrollableState) {
        final state = element.state as ScrollableState;
        if (state.position.axis == Axis.vertical) {
          found = state;
          return;
        }
      }
      element.visitChildren(visit);
    }

    (context as Element).visitChildren(visit);
    final position = found?.position;
    if (position == null || !position.hasPixels || !position.hasContentDimensions) return;
    _synced = true;
    _applyMetrics(position);
  }

  void _applyMetrics(ScrollMetrics metrics) {
    final reversed = metrics.axisDirection == AxisDirection.up;
    final before = reversed ? metrics.extentAfter : metrics.extentBefore;
    final after = reversed ? metrics.extentBefore : metrics.extentAfter;
    final top = quantizeScrollFade(before.clamp(0.0, 24.0));
    final tail = quantizeScrollFade(after.clamp(0.0, 24.0));
    final bottomActive = after > .5;
    _link._box?._syncMetrics(top: top, tail: tail, bottomActive: bottomActive);
    final topChanged = _top != top;
    _top = top;
    _tail = tail;
    _bottomActive = bottomActive;
    // 普通正序页面推入时 top 恒为 0，绝不在转场第 1 帧触发组件重建；仅上缘渐隐高度真实变化（实际滚过顶缘或倒序列表）时同步组件属性。
    if (!topChanged) return;
    if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() {});
      });
    } else if (mounted) {
      setState(() {});
    }
  }

  // 倒序列表（会话页最新在下）视觉上缘是列表的末端，看 extentAfter、下缘反过来；隐藏分支或失活页签的通知忽略。
  bool _scrolled(BuildContext? source, ScrollMetrics metrics) {
    if (metrics.axis != Axis.vertical) return false;
    if (source != null && !TickerMode.valuesOf(source).enabled) return false;
    _synced = true;
    _applyMetrics(metrics);
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final fog = widget.fogVeil ? CampusFogBackdrop.maybeOf(context) : null;
    // 用 ModalRoute.opaqueOf（按 opaque 切面订阅，PageRoute 恒 true、PopupRoute 恒 false，路由生命周期内不变）
    // 取代 ModalRoute.of，避免下层页面上所有 CampusScrollFade 在二级页推入/返回首帧被 isCurrent 变更误触发重建。
    final useFogVeil = fog != null &&
        fog.active &&
        GlassPanelScope.maybeOf(context) == null &&
        (ModalRoute.opaqueOf(context) ?? true);
    final slideRepaint = useFogVeil ? CampusSlideMotion.maybeOf(context) : null;
    return NotificationListener<ScrollMetricsNotification>(
      onNotification: (notification) => _scrolled(notification.context, notification.metrics),
      child: NotificationListener<ScrollNotification>(
        onNotification: (notification) => _scrolled(notification.context, notification.metrics),
        child: RepaintBoundary(
          child: ScrollEdgeFade._(
            top: _top,
            bottom: widget.bottom,
            tail: _tail,
            bottomActive: _bottomActive,
            link: _link,
            fogCache: useFogVeil ? fog.cache : null,
            fogRepaint: useFogVeil ? fog.repaint : null,
            slideRepaint: slideRepaint,
            child: RepaintBoundary(child: widget.child),
          ),
        ),
      ),
    );
  }
}
