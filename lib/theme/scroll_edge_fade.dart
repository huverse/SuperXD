import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';

// 0..24dp 边缘渐隐按 2dp 步进量化：非零微滚立即进首档（2dp），避免滑入滑出首尾 24dp 期间每亚像素重建组件与渐变着色器。
double quantizeScrollFade(double value) {
  if (value <= 0) return 0;
  return math.max(2.0, (value / 2).roundToDouble() * 2);
}

// 内容层在浮动玻璃栏下的柔和滚动边缘：只渐隐内容本身，露出真实动态背景，不叠纯色遮罩。
// 遮罩把子树放进离屏层，子树内不能再有玻璃，否则玻璃取不到外层背景；高对比度时不渐隐。
// 用自定义 RenderProxyBox 保持节点深度始终恒定（不重建子树与滚动状态），同时在上下均无需渐隐时直接跳过 ShaderMaskLayer 离屏合成与裁剪，
// 并在尺寸与渐隐高度不变时复用缓存好的渐变 Shader，不在转场每一帧重建渐变。
class ScrollEdgeFade extends SingleChildRenderObjectWidget {
  const ScrollEdgeFade({super.key, this.top = 0, required this.bottom, required super.child, this.keep = false, this.tail = 0});
  // 内容已滚过上缘时的淡出高度，0表示未滚动不淡出。
  final double top;
  // 子树底部被玻璃栏覆盖的高度，0表示没有浮动栏。
  final double bottom;
  // 兼容已有调用签名；节点本身恒定在树上，无需靠切换子树保状态。
  final bool keep;
  // 没有浮动栏时，下面还有内容的那段下缘自身淡出的高度（最多 24），滚到底为 0，不留一条硬切的线。
  final double tail;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderScrollEdgeFade(
    top,
    bottom,
    tail,
    MediaQuery.highContrastOf(context),
  );

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) {
    final box = renderObject as _RenderScrollEdgeFade;
    box
      ..top = top
      ..bottom = bottom
      ..tail = tail
      ..disabled = MediaQuery.highContrastOf(context);
  }
}

class _RenderScrollEdgeFade extends RenderProxyBox {
  _RenderScrollEdgeFade(double top, double bottom, double tail, this._disabled)
      : _top = quantizeScrollFade(top),
        _bottom = bottom,
        _tail = quantizeScrollFade(tail);

  static const _maxCachedShaders = 32;
  static final _shaderCache = <(Size, double, double, double), Shader>{};

  double _top;
  double get top => _top;
  set top(double value) {
    final next = quantizeScrollFade(value);
    if (_top == next) return;
    _top = next;
    _invalidateShader();
    markNeedsPaint();
    markNeedsCompositingBitsUpdate();
  }

  double _bottom;
  double get bottom => _bottom;
  set bottom(double value) {
    if (_bottom == value) return;
    _bottom = value;
    _invalidateShader();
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
    markNeedsPaint();
    markNeedsCompositingBitsUpdate();
  }

  bool _disabled;
  set disabled(bool value) {
    if (_disabled == value) return;
    _disabled = value;
    markNeedsPaint();
    markNeedsCompositingBitsUpdate();
  }

  bool get _active => !_disabled && (_top > 0 || _bottom > 0 || _tail > 0);

  @override
  bool get alwaysNeedsCompositing => _active;

  Shader? _shader;
  Size? _shaderSize;
  final _clipLayer = LayerHandle<ClipRectLayer>();

  void _invalidateShader() {
    _shader = null;
    _shaderSize = null;
  }

  Shader _resolveShader(Size boundsSize) {
    if (_shader != null && _shaderSize == boundsSize) return _shader!;
    final cacheKey = (boundsSize, _top, _bottom, _tail);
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
    if (_bottom > 0) {
      // 进入玻璃前开始淡出，玻璃上部仍透出内容，下缘前完全透明，避免残字和列表裁切线。
      final start = height > 0 ? ((height - _bottom - 16) / height).clamp(entered, 1.0) : 1.0;
      final under = height > 0 ? ((height - _bottom * .6) / height).clamp(start, 1.0) : 1.0;
      final clear = height > 0 ? ((height - _bottom * .2) / height).clamp(under, 1.0) : 1.0;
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
    final hidden = _bottom * .2;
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
  const CampusScrollFade({super.key, this.bottom = 0, required this.child});
  final double bottom;
  final Widget child;
  @override
  State<CampusScrollFade> createState() => _CampusScrollFadeState();
}

class _CampusScrollFadeState extends State<CampusScrollFade> {
  double _top = 0;
  double _tail = 0;

  // 倒序列表（会话页最新在下）视觉上缘是列表的末端，看 extentAfter、下缘反过来；首次排版的尺寸通知也算，打开时上下已有内容就渐隐。
  bool _scrolled(ScrollMetrics metrics) {
    if (metrics.axis != Axis.vertical) return false;
    final reversed = metrics.axisDirection == AxisDirection.up;
    final top = quantizeScrollFade((reversed ? metrics.extentAfter : metrics.extentBefore).clamp(0.0, 24.0));
    final tail = quantizeScrollFade((reversed ? metrics.extentBefore : metrics.extentAfter).clamp(0.0, 24.0));
    if (top == _top && tail == _tail) return false;
    void apply() {
      if (!mounted) return;
      setState(() {
        _top = top;
        _tail = tail;
      });
    }
    // 滚动位置可能在排版当中被校正（字号过渡时的滚动锚定、内容变矮被夹住），那时发来的通知不能当场重建，等这一帧画完再改。
    SchedulerBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks ? SchedulerBinding.instance.addPostFrameCallback((_) => apply()) : apply();
    return false;
  }

  @override
  Widget build(BuildContext context) => NotificationListener<ScrollMetricsNotification>(
    onNotification: (notification) => _scrolled(notification.metrics),
    child: NotificationListener<ScrollNotification>(
      onNotification: (notification) => _scrolled(notification.metrics),
      child: ScrollEdgeFade(top: _top, bottom: widget.bottom, tail: _tail, keep: true, child: widget.child),
    ),
  );
}
