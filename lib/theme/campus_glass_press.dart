import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';

import 'package:superxd/theme/campus_motion.dart';

// 玻璃鼓起幅度：按满时放大 6%，内容只跟随一半（玻璃是液体，文字图标是固体）。
const campusGlassSwell = .06;

// 玻璃控件的按压物理：按下用近临界阻尼弹簧鼓起，松手用低阻尼弹簧过冲一次回位；减少动画时不形变。
// glowColor 不为空时在手指处画一圈径向高光，强度随按压进度。
class CampusGlassPress extends StatefulWidget {
  const CampusGlassPress({
    super.key,
    required this.pressed,
    required this.radius,
    required this.builder,
    this.glowColor,
    this.rimAccent,
    this.contained = false,
    this.reveal,
  });
  final bool pressed;
  final double radius;
  final Color? glowColor;
  final Color? rimAccent;
  // 嵌套在父玻璃面板/弹窗内的 ButtonStyleButton 受外层 Material(StadiumBorder, Clip.antiAlias) 裁剪：
  // 禁止超界外扩与触点偏移，改为内收轻压（<= 1.0），避免裁切边框并在弹窗退场 OpacityLayer 下引发裁剪残影。
  final bool contained;
  // 所在浮层的显隐进度：退场淡出期间收起径向高光绘制，避免 OpacityLayer + ClipPath + clipRRect 叠层残影。
  final Animation<double>? reveal;
  final Widget Function(BuildContext context, double contentScale) builder;
  @override
  State<CampusGlassPress> createState() => _CampusGlassPressState();
}

class _CampusGlassPressState extends State<CampusGlassPress>
    with SingleTickerProviderStateMixin {
  AnimationController? _progress;
  final _touch = ValueNotifier<Offset?>(null);
  Size _lastSize = Size.zero;

  void _updateTouch(Offset local) {
    final previous = _touch.value;
    if (previous == null || (local - previous).distance >= 1.0) {
      _touch.value = local;
    }
  }

  @override
  void didUpdateWidget(CampusGlassPress oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.pressed == widget.pressed) return;
    final spring = campusGlassSpring(context, release: !widget.pressed);
    if (spring == null) {
      _progress?.value = 0;
      return;
    }
    final progress = _progress ??= AnimationController.unbounded(vsync: this);
    final velocity = !widget.pressed && progress.value < .6
        ? math.max(progress.velocity, 3.2)
        : progress.velocity;
    progress.animateWith(
      SpringSimulation(
        spring,
        progress.value,
        widget.pressed ? 1 : 0,
        velocity,
      ),
    );
  }

  @override
  void dispose() {
    _progress?.dispose();
    _touch.dispose();
    super.dispose();
  }

  Size _currentSize() {
    final renderObject = context.findRenderObject();
    return renderObject is RenderBox && renderObject.hasSize ? renderObject.size : Size.zero;
  }

  @override
  Widget build(BuildContext context) => Listener(
    behavior: HitTestBehavior.translucent,
    onPointerDown: (event) {
      _lastSize = _currentSize();
      _touch.value = event.localPosition;
    },
    onPointerMove: (event) => _updateTouch(event.localPosition),
    child: AnimatedBuilder(
      animation: Listenable.merge([_progress, _touch, widget.reveal]),
      builder: (context, _) {
        final progress = _progress?.value ?? 0.0;
        final contained = widget.contained;
        final swell = contained
            ? (1 - .03 * progress.clamp(0.0, 1.0))
            : 1 + campusGlassSwell * progress;
        final touch = _touch.value;
        final size = _lastSize.isEmpty ? _currentSize() : _lastSize;
        var pull = Offset.zero;
        if (!contained && touch != null && !size.isEmpty && progress.abs() >= .001) {
          final dx = (touch.dx - size.width * .5) / 36.0;
          final dy = (touch.dy - size.height * .5) / 36.0;
          final clamped = progress.clamp(0.0, 1.15);
          pull = Offset(
            2.2 * (dx / (1 + dx.abs())) * clamped,
            2.2 * (dy / (1 + dy.abs())) * clamped,
          );
        }
        final glowColor = widget.glowColor;
        final reveal = widget.reveal;
        final overlayFading = reveal != null && (reveal.value < .999 || reveal.status == AnimationStatus.reverse);
        final activeGlow = glowColor != null && !overlayFading && progress > .001;
        final body = CustomPaint(
          foregroundPainter: !activeGlow
              ? null
              : _GlowPainter(
                  touch: _touch,
                  progress: progress.clamp(0.0, 1.0),
                  radius: widget.radius,
                  color: glowColor,
                  rimAccent: widget.rimAccent,
                ),
          child: widget.builder(
            context,
            contained ? 1.0 : (1 + campusGlassSwell / 2 * progress) / swell,
          ),
        );
        return Transform.scale(
          scale: swell,
          child: pull == Offset.zero ? body : Transform.translate(offset: pull, child: body),
        );
      },
    ),
  );
}

class _GlowPainter extends CustomPainter {
  _GlowPainter({
    required this.touch,
    required this.progress,
    required this.radius,
    required this.color,
    this.rimAccent,
  }) : super(repaint: touch);
  final ValueNotifier<Offset?> touch;
  final double progress;
  final double radius;
  final Color color;
  final Color? rimAccent;

  @override
  void paint(Canvas canvas, Size size) {
    final point = touch.value;
    if (point == null || progress <= 0 || size.isEmpty) return;
    final reach = math.max(size.shortestSide * 1.45, 44.0);
    final corner = math.min(radius, size.shortestSide / 2);
    final shape = RRect.fromRectAndRadius(Offset.zero & size, Radius.circular(corner));
    final accent = rimAccent;
    final core = accent == null ? color : Color.lerp(color, accent, .42)!;
    canvas
      ..save()
      ..clipRRect(shape)
      // 鸿蒙 pointLight（IlluminatedType.BORDER_CONTENT）：触点体积漫射光斑 + 触点侧轮廓流光增亮，不申请离屏 saveLayer。
      ..drawCircle(
        point,
        reach,
        Paint()
          ..shader = RadialGradient(
            colors: [
              core.withValues(alpha: (color.a * progress).clamp(0.0, .62)),
              (accent ?? color).withValues(alpha: (color.a * progress * .42).clamp(0.0, .36)),
              color.withValues(alpha: 0),
            ],
            stops: const [0, .52, 1],
          ).createShader(Rect.fromCircle(center: point, radius: reach)),
      )
      ..restore();
    final rimReach = math.max(size.longestSide * .82, reach);
    final rimHighlight = accent == null ? Colors.white : Color.lerp(Colors.white, accent, .28)!;
    canvas.drawRRect(
      shape.deflate(.6),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.25
        ..shader = RadialGradient(
          colors: [
            rimHighlight.withValues(alpha: (color.a * 2.1 * progress).clamp(0.0, .82)),
            rimHighlight.withValues(alpha: (color.a * .75 * progress).clamp(0.0, .30)),
            rimHighlight.withValues(alpha: 0),
          ],
          stops: const [0, .46, 1],
        ).createShader(Rect.fromCircle(center: point, radius: rimReach)),
    );
  }

  @override
  bool shouldRepaint(_GlowPainter oldDelegate) =>
      progress != oldDelegate.progress ||
      radius != oldDelegate.radius ||
      color != oldDelegate.color ||
      rimAccent != oldDelegate.rimAccent;
}
