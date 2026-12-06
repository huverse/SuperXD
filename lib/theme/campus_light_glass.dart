import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'package:superxd/theme/campus_glass_material.dart';

// [人工决策-2026-12-06 13:09:54] 全面重构为华为鸿蒙沉浸光感玻璃（HarmonyOS Immersive Light-Sense Glass）：
// 原满档 liquid_glass_widgets（GlassQuality.premium）每块玻璃都要做奇偶行 1px 矩形裁剪细分（FrostRows）、同步离屏光栅（toImageSync）
// 以及整屏范围的多重片段着色器采样（liquid_glass_render.frag + 饱和度二层 BackdropFilter），在华为 90Hz 与 OPPO 2K 120Hz 真机上
// 静息滑动慢帧率高达 52%–73%（栅格峰值 33–50ms），且条纹雾化观感发灰发闷。
// 新架构改为单遍有界硬件高斯模糊（BackdropFilter.grouped 共享采样，saturation 恒为 1 杜绝嵌套滤镜与部分 Vulkan 驱动黑块）
// + 自适应珠光/曜石通透材质底 + 斜向微面光 + 鸿蒙标志性的 4 段斜向边缘流光（Directional Specular Rim Flow Light），
// 渐变 Shader 按量化尺寸与色值做有界 LRU 复用，帧内零离屏贴图、零路径重算、零多遍全屏着色器。
class CampusLightGlass extends StatelessWidget {
  const CampusLightGlass({
    super.key,
    required this.radius,
    required this.spec,
    required this.child,
    this.reveal,
  }) : vibrancy = false;

  // 嵌套在父玻璃面板（底栏、弹窗、弹层、菜单）内的子控件只叠光感 vibrancy 与流光细边，绝不二次采样背景模糊。
  const CampusLightGlass.vibrancy({
    super.key,
    required this.radius,
    required this.spec,
    required this.child,
    this.reveal,
  }) : vibrancy = true;

  final double radius;
  final CampusLightGlassSpec spec;
  final Widget child;
  final Animation<double>? reveal;
  final bool vibrancy;

  Widget _buildAt(double visibility, Widget content) {
    final v = visibility.clamp(0.0, 1.0);
    final inner = v >= .999 ? content : Opacity(opacity: v, child: content);
    final painted = CustomPaint(
      painter: _HarmonyGlassPainter(radius: radius, spec: spec, visibility: v),
      child: inner,
    );
    final useRoundRect = radius >= 99;
    if (vibrancy) {
      return useRoundRect
          ? ClipRRect(borderRadius: BorderRadius.circular(radius), child: painted)
          : ClipRSuperellipse(borderRadius: BorderRadius.circular(radius), child: painted);
    }
    final sigma = spec.blur * v;
    final backdrop = BackdropFilter.grouped(
      enabled: sigma > .05,
      filter: ui.ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
      child: painted,
    );
    final clipped = useRoundRect
        ? ClipRRect(borderRadius: BorderRadius.circular(radius), child: backdrop)
        : ClipRSuperellipse(borderRadius: BorderRadius.circular(radius), child: backdrop);
    final shadows = spec.shadows;
    if (shadows == null || shadows.isEmpty || v <= .005) return clipped;
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        boxShadow: v >= .999
            ? shadows
            : [
                for (final shadow in shadows)
                  shadow.copyWith(color: shadow.color.withValues(alpha: shadow.color.a * v)),
              ],
      ),
      child: clipped,
    );
  }

  @override
  Widget build(BuildContext context) {
    final animation = reveal;
    if (animation == null) return _buildAt(1, child);
    return AnimatedBuilder(
      animation: animation,
      child: child,
      builder: (context, content) => _buildAt(animation.value, content!),
    );
  }
}

// 玻璃控件的显隐过渡（取代 liquid.GlassMaterialize）：驱动内层模糊半径、材质底色、边缘流光与子内容同步显隐，
// 绝不在玻璃外层套半透明祖先 Opacity（否则会打断背景采样并多建离屏图层）。
class CampusGlassMaterialize extends StatefulWidget {
  const CampusGlassMaterialize({
    super.key,
    required this.visible,
    required this.child,
    this.duration = const Duration(milliseconds: 180),
  });
  final bool visible;
  final Widget child;
  final Duration duration;

  static Animation<double>? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_CampusGlassMaterializeScope>()?.animation;

  @override
  State<CampusGlassMaterialize> createState() => _CampusGlassMaterializeState();
}

class _CampusGlassMaterializeState extends State<CampusGlassMaterialize>
    with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(
    vsync: this,
    duration: widget.duration,
    value: widget.visible ? 1 : 0,
  );
  late final _curved = CurvedAnimation(
    parent: _controller,
    curve: Curves.easeOutCubic,
    reverseCurve: Curves.easeInCubic,
  );

  @override
  void didUpdateWidget(CampusGlassMaterialize oldWidget) {
    super.didUpdateWidget(oldWidget);
    _controller.duration = widget.duration;
    if (oldWidget.visible == widget.visible) return;
    if (MediaQuery.disableAnimationsOf(context) || widget.duration == Duration.zero) {
      _controller.value = widget.visible ? 1 : 0;
    } else if (widget.visible) {
      _controller.forward();
    } else {
      _controller.reverse();
    }
  }

  @override
  void dispose() {
    _curved.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _controller,
    child: _CampusGlassMaterializeScope(animation: _curved, child: widget.child),
    builder: (context, child) => Visibility(
      visible: _controller.value > 0,
      maintainState: true,
      child: IgnorePointer(ignoring: !widget.visible, child: child!),
    ),
  );
}

class _CampusGlassMaterializeScope extends InheritedWidget {
  const _CampusGlassMaterializeScope({required this.animation, required super.child});
  final Animation<double> animation;

  @override
  bool updateShouldNotify(_CampusGlassMaterializeScope oldWidget) =>
      animation != oldWidget.animation;
}

typedef _ShaderKey = (int, int, int, int, int, int, int);

final _sheenShaders = <_ShaderKey, Shader>{};
final _rimShaders = <_ShaderKey, Shader>{};
const _maxCachedShaders = 48;

Shader _putBounded(Map<_ShaderKey, Shader> map, _ShaderKey key, Shader Function() create) {
  final existing = map.remove(key);
  if (existing != null) {
    map[key] = existing;
    return existing;
  }
  final built = create();
  map[key] = built;
  while (map.length > _maxCachedShaders) {
    map.remove(map.keys.first);
  }
  return built;
}

Color _scaleAlpha(Color color, double factor) =>
    factor >= .999 ? color : color.withValues(alpha: color.a * factor);

class _HarmonyGlassPainter extends CustomPainter {
  const _HarmonyGlassPainter({
    required this.radius,
    required this.spec,
    required this.visibility,
  });

  final double radius;
  final CampusLightGlassSpec spec;
  final double visibility;

  void _drawShape(Canvas canvas, Rect rect, double corner, Paint paint) {
    // 胶囊或正圆（圆角已达短边一半）直接走硬件圆角矩形快径，有限圆角面板对齐 ClipRSuperellipse 的连续曲率。
    if (corner >= rect.shortestSide / 2 - .5) {
      canvas.drawRRect(RRect.fromRectAndRadius(rect, Radius.circular(rect.shortestSide / 2)), paint);
    } else {
      canvas.drawRSuperellipse(RSuperellipse.fromRectAndRadius(rect, Radius.circular(corner)), paint);
    }
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty || visibility <= .001) return;
    final rect = Offset.zero & size;
    final corner = math.min(radius, size.shortestSide / 2);
    final fill = _scaleAlpha(spec.fill, visibility);
    if (fill.a > 0) {
      _drawShape(canvas, rect, corner, Paint()..color = fill);
    }

    final widthKey = (size.width * 2).round();
    final heightKey = (size.height * 2).round();
    final settled = visibility >= .999;

    // 鸿蒙微面光：左上斜向轻柔珠光/晶面提亮，赋予玻璃通透厚度而不压暗文字。
    if (spec.sheen case final sheen?) {
      final (top, mid, bottom) = sheen;
      final c0 = _scaleAlpha(top, visibility);
      final c1 = _scaleAlpha(mid, visibility);
      final c2 = _scaleAlpha(bottom, visibility);
      Shader buildSheen() => const LinearGradient(
        begin: Alignment(-.82, -1),
        end: Alignment(.58, 1),
        colors: [Colors.white, Colors.white, Colors.black],
        stops: [0, .52, 1],
      ).withColors([c0, c1, c2]).createShader(rect);
      final shader = settled
          ? _putBounded(_sheenShaders, (widthKey, heightKey, c0.toARGB32(), c1.toARGB32(), c2.toARGB32(), 0, 0), buildSheen)
          : buildSheen();
      _drawShape(canvas, rect, corner, Paint()..shader = shader);
    }

    // 边缘流光（Directional Specular Rim Flow Light）：内缩半线宽贴合裁剪内沿，不被外框截断。
    final inset = spec.rimWidth / 2;
    if (size.width <= inset * 2 || size.height <= inset * 2) return;
    final rimRect = rect.deflate(inset);
    final rimCorner = math.max(0.0, corner - inset);
    if (spec.rimFlow case final rimFlow?) {
      final (topLeft, sideHigh, sideLow, bottomRight) = rimFlow;
      final r0 = _scaleAlpha(topLeft, visibility);
      final r1 = _scaleAlpha(sideHigh, visibility);
      final r2 = _scaleAlpha(sideLow, visibility);
      final r3 = _scaleAlpha(bottomRight, visibility);
      Shader buildRim() => LinearGradient(
        begin: const Alignment(-.94, -1),
        end: const Alignment(.94, 1),
        colors: [r0, r1, r2, r3],
        stops: const [0, .38, .68, 1],
      ).createShader(rimRect);
      final shader = settled
          ? _putBounded(_rimShaders, (widthKey, heightKey, r0.toARGB32(), r1.toARGB32(), r2.toARGB32(), r3.toARGB32(), 1), buildRim)
          : buildRim();
      _drawShape(
        canvas,
        rimRect,
        rimCorner,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = spec.rimWidth
          ..shader = shader,
      );
    } else if (spec.rimSolid case final solidRim?) {
      final rim = _scaleAlpha(solidRim, visibility);
      if (rim.a > 0) {
        _drawShape(
          canvas,
          rimRect,
          rimCorner,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = spec.rimWidth
            ..color = rim,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_HarmonyGlassPainter oldDelegate) =>
      oldDelegate.radius != radius ||
      oldDelegate.spec != spec ||
      oldDelegate.visibility != visibility;
}

extension on LinearGradient {
  LinearGradient withColors(List<Color> next) => LinearGradient(
    begin: begin,
    end: end,
    colors: next,
    stops: stops,
  );
}
