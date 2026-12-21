import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'package:superxd/theme/campus_motion.dart';
import 'package:superxd/theme/campus_palette.dart';

/// 顶栏与行内操作共用。进度为零或未知时保留操作图标，只让外圈旋转。
class CampusProgressRing extends StatelessWidget {
  const CampusProgressRing({super.key, required this.size, required this.child, this.progress});

  final double size;
  final Widget child;
  final double? progress;

  static String valueLabel(double? progress) => progress != null && progress > 0
      ? '${(progress.clamp(0.0, 1.0) * 100).round()}%'
      : '进行中';

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    final color = palette.navAccent;
    final track = color.withValues(alpha: palette.isDark ? .24 : .18);
    final animate = CampusMotion.allowed(context);
    final progress = this.progress;
    final Widget ring;
    if (progress != null && progress > 0) {
      final fraction = progress.clamp(.05, 1.0);
      ring = animate
          ? TweenAnimationBuilder<double>(
              tween: Tween(end: fraction),
              duration: const Duration(milliseconds: 180),
              curve: Curves.easeOutCubic,
              builder: (_, value, _) => CustomPaint(painter: _RingPainter(color, track, fraction: value)),
            )
          : CustomPaint(painter: _RingPainter(color, track, fraction: fraction));
    } else {
      ring = animate
          ? _RotatingArc(color, track)
          : CustomPaint(painter: _RingPainter(color, track, fraction: 240 / 360));
    }
    return SizedBox.square(
      dimension: size,
      child: Stack(
        fit: StackFit.expand,
        children: [
          RepaintBoundary(child: ring),
          Center(child: IconTheme.merge(data: IconThemeData(color: color, opacity: 1, size: 20), child: child)),
        ],
      ),
    );
  }
}

// 独立挂载，切到确定进度、减少动画或离开页面就销毁循环控制器。
class _RotatingArc extends StatefulWidget {
  const _RotatingArc(this.color, this.track);
  final Color color;
  final Color track;

  @override
  State<_RotatingArc> createState() => _RotatingArcState();
}

class _RotatingArcState extends State<_RotatingArc> with SingleTickerProviderStateMixin {
  late final _turns = AnimationController(vsync: this, duration: const Duration(milliseconds: 1100))..repeat();

  @override
  void dispose() {
    _turns.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => CustomPaint(painter: _RingPainter(widget.color, widget.track, turns: _turns));
}

class _RingPainter extends CustomPainter {
  _RingPainter(this.color, this.track, {this.fraction, this.turns}) : super(repaint: turns);
  final Color color;
  final Color track;
  final double? fraction;
  final Animation<double>? turns;

  @override
  void paint(Canvas canvas, Size size) {
    const stroke = 2.5;
    final rect = (Offset.zero & size).deflate(stroke / 2);
    final brush = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.round
      ..color = track;
    canvas.drawOval(rect, brush);
    final angle = (turns?.value ?? 0.0) * 2 * math.pi;
    final sweep = fraction ?? (220 + 16 * math.sin(angle)) / 360;
    canvas.drawArc(rect, angle - math.pi / 2, sweep * 2 * math.pi, false, brush..color = color);
  }

  @override
  bool shouldRepaint(_RingPainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.track != track || oldDelegate.fraction != fraction || oldDelegate.turns != turns;
}
