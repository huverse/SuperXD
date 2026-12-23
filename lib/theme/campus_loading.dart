import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/theme/campus_motion.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/curve_geometry.dart';

/// 同一份数据回读时保持子树和滚动位置。IgnorePointer 保留读屏文字，移除点击等操作。
class CampusReloadGuard extends StatelessWidget {
  const CampusReloadGuard({super.key, required this.loading, required this.child});

  final bool loading;
  final Widget child;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    ignoring: loading,
    child: ExcludeFocus(excluding: loading, child: child),
  );
}

class CampusLoader extends StatefulWidget {
  const CampusLoader({
    super.key,
    this.curve = CampusCurve.rose,
    this.size = 56,
    this.color,
    this.delay = const Duration(milliseconds: 150),
    this.progress,
  });
  final CampusCurve curve;
  final double size;
  final Color? color;
  final Duration delay;
  // 固定进度用于截图与确定性几何测试，不创建循环ticker。
  final double? progress;
  @override
  State<CampusLoader> createState() => _CampusLoaderState();
}

class _CampusLoaderState extends State<CampusLoader>
    with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 4800),
  );
  Timer? _delay;
  bool _visible = false;
  bool _allowed = false;
  @override
  void initState() {
    super.initState();
    if (widget.delay == Duration.zero) {
      _visible = true;
    } else {
      _delay = Timer(widget.delay, () {
        if (mounted) {
          setState(() => _visible = true);
          _animate();
        }
      });
    }
  }

  void _animate() {
    if (_allowed && _visible && widget.progress == null) {
      if (!_controller.isAnimating) _controller.repeat();
    } else {
      _controller.stop();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _allowed = CampusMotion.allowed(context);
    _animate();
  }

  @override
  void didUpdateWidget(CampusLoader oldWidget) {
    super.didUpdateWidget(oldWidget);
    _animate();
  }

  @override
  void dispose() {
    _delay?.cancel();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: widget.size,
    child: !_visible
        ? null
        : RepaintBoundary(
            child: ExcludeSemantics(
              child: CustomPaint(
                painter: CurveLoaderPainter(
                  curve: widget.curve,
                  progress: widget.progress == null && _allowed
                      ? _controller
                      : AlwaysStoppedAnimation(widget.progress ?? .18),
                  color:
                      widget.color ??
                      IconTheme.of(context).color ??
                      CampusPalette.of(context).primary,
                  compact: widget.size <= 28,
                  moving: _allowed,
                ),
              ),
            ),
          ),
  );
}

class CurveLoaderPainter extends CustomPainter {
  CurveLoaderPainter({
    required this.curve,
    required this.progress,
    required this.color,
    required this.compact,
    required this.moving,
  }) : super(repaint: progress);
  final CampusCurve curve;
  final Animation<double> progress;
  final Color color;
  final bool compact;
  final bool moving;
  final Paint _paint = Paint()
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round;
  @override
  void paint(Canvas canvas, Size size) {
    final geometry = CurveGeometry.of(curve);
    final phase = progress.value;
    final breathing = moving && !compact
        ? .97 + .03 * math.sin(phase * math.pi * 2)
        : 1.0;
    final scale = math.min(size.width, size.height) * .40 * breathing;
    canvas.save();
    canvas.translate(size.width / 2, size.height / 2);
    canvas.scale(scale);
    _paint
      ..style = PaintingStyle.stroke
      ..strokeWidth = (compact ? 1.4 : 1.6) / scale
      ..color = color.withValues(alpha: color.a * .22);
    canvas.drawPath(geometry.path, _paint);
    _paint.style = PaintingStyle.fill;
    final count = compact ? 12 : 24;
    for (var index = count - 1; index >= 0; index--) {
      final weight = 1 - index / (count - 1);
      final point = geometry.at(phase - index / count * .25);
      _paint.color = color.withValues(alpha: color.a * (.12 + weight * .88));
      canvas.drawCircle(
        point,
        (compact ? .6 + weight * .9 : .8 + weight * 1.5) / scale,
        _paint,
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(CurveLoaderPainter oldDelegate) =>
      oldDelegate.curve != curve ||
      oldDelegate.progress != progress ||
      oldDelegate.color != color ||
      oldDelegate.compact != compact ||
      oldDelegate.moving != moving;
}

class CampusLoading extends StatefulWidget {
  const CampusLoading({
    super.key,
    required this.label,
    this.inline = false,
    this.network = false,
    this.animating = true,
    this.color,
    this.remote = '教务',
  });
  final String label;
  final bool inline;
  final bool network;
  // 联网等待超过 8 秒时说明在等谁（教务、学习通、中转服务），别让学习通页面说成在等教务。
  final String remote;
  final bool animating;
  final Color? color;
  @override
  State<CampusLoading> createState() => _CampusLoadingState();
}

// 加载提示先等这么久再淡入：这段时间里有了结果就不出（转场后一闪而过的加载提示看着像闪烁，11-23 用户视频；常见做法是延迟 0.2–0.5 秒再显示）。
// 等的时候照样占着位置，出来时不挤动周围。
const campusLoadingDelay = Duration(milliseconds: 300);

class _CampusLoadingState extends State<CampusLoading> {
  Timer? _wait;
  bool _longWait = false;
  Timer? _appear;
  var _shown = false;
  @override
  void initState() {
    super.initState();
    _start();
    _appear = Timer(campusLoadingDelay, () {
      if (mounted) setState(() => _shown = true);
    });
  }

  void _start() {
    _wait?.cancel();
    _longWait = false;
    if (widget.network && widget.animating) {
      _wait = Timer(const Duration(seconds: 8), () {
        if (mounted) setState(() => _longWait = true);
      });
    }
  }

  @override
  void didUpdateWidget(CampusLoading oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.label != widget.label ||
        oldWidget.animating != widget.animating) {
      _start();
    }
  }

  @override
  void dispose() {
    _wait?.cancel();
    _appear?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final label = _longWait ? '${widget.label}\n仍在等待${widget.remote}响应，请稍候' : widget.label;
    final loader = CampusLoader(
      curve: widget.network ? CampusCurve.lissajous : CampusCurve.rose,
      size: widget.inline ? 36 : 56,
      color: widget.color ?? CampusPalette.of(context).primary,
      progress: widget.animating ? null : .18,
    );
    final labelStyle = TextStyle(fontSize: 14, color: widget.color ?? CampusPalette.of(context).onSurfaceVariant, height: 1.5);
    // 「正在同步作息 · 学期名」这类按项换行（campusDottedText），没有「 · 」的照旧。
    final text = campusDottedText(
      label,
      style: labelStyle,
      align: widget.inline ? CrossAxisAlignment.start : CrossAxisAlignment.center,
      plain: (line) => Text(line, textAlign: widget.inline ? TextAlign.start : TextAlign.center, style: labelStyle),
    );
    // 整页样式自己居中：直接放进页面主体也在正中（以前要调用方套 Center，漏套就落到左上角）；
    // 放在列表或 Column 里时只在横向居中，高度仍随内容。行内样式由所在的行排版，不另居中。
    final content = Semantics(
      label: label,
      liveRegion: true,
      child: ExcludeSemantics(
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: 16,
            vertical: widget.inline ? 8 : 24,
          ),
          child: widget.inline
              ? Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    loader,
                    const SizedBox(width: 12),
                    Flexible(child: text),
                  ],
                )
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [loader, const SizedBox(height: 12), text],
                ),
        ),
      ),
    );
    final appearing = AnimatedOpacity(
      opacity: _shown ? 1 : 0,
      // 淡入放慢些：刚过 0.3 秒结果就到的，加载提示还很淡就换成内容，不像闪了一下。
      duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : const Duration(milliseconds: 250),
      child: content,
    );
    return widget.inline ? appearing : Center(child: appearing);
  }
}

// 整块读取失败：居中写原因（警示色），下面是带图标的「重试」，与 CampusLoading 成对使用。
class CampusLoadError extends StatelessWidget {
  const CampusLoadError({super.key, required this.message, required this.onRetry});
  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(message, textAlign: TextAlign.center, style: TextStyle(fontSize: 14, color: CampusPalette.of(context).danger)),
          const SizedBox(height: 12),
          OutlinedButton.icon(onPressed: onRetry, icon: const CampusIcon(CampusIcons.sync), label: const Text('重试')),
        ],
      ),
    ),
  );
}

class CampusBusyContent extends StatelessWidget {
  const CampusBusyContent({
    super.key,
    required this.busy,
    required this.label,
    required this.busyLabel,
    this.icon,
    this.color,
  });
  final bool busy;
  final String label;
  final String busyLabel;
  final Widget? icon;
  final Color? color;
  @override
  Widget build(BuildContext context) {
    final style = DefaultTextStyle.of(context).style;
    // 按常态与忙碌两段文案里较宽的预留宽度（切换时按钮不变宽变窄）；图标与文字作为一组居中，
    // 常态文案短时两侧留白，不在图标和字之间空一截（登录按钮「登录」按「正在登录」占位时曾空出两个字宽）。
    final width = math.max(campusTextWidth(context, label), campusTextWidth(context, busyLabel)).ceilToDouble();
    return Semantics(
      label: busy ? busyLabel : label,
      liveRegion: busy,
      child: ExcludeSemantics(
        child: SizedBox(
          width: width + 32,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (busy || icon != null) ...[
                SizedBox.square(
                  dimension: 24,
                  child: busy
                      ? CampusLoader(curve: CampusCurve.infinity, size: 24, color: color ?? style.color)
                      : icon,
                ),
                const SizedBox(width: 8),
              ],
              Flexible(child: Text(busy ? busyLabel : label, textAlign: TextAlign.center)),
            ],
          ),
        ),
      ),
    );
  }
}

// 不增加业务等待时间；弹窗只在已有异步操作期间可见，失败原样交还调用方处理。
Future<T> showCampusWaiting<T>(
  BuildContext context, {
  required String label,
  required Future<T> Function() operation,
}) async {
  final navigator = Navigator.of(context, rootNavigator: true);
  // 弹窗按内容高度：整页样式的 CampusLoading 自己居中，在弹窗的有界高度里会撑满整屏，放进可滚动内容才只占自身高度。
  final route = CampusDialogRoute<void>(context: context, barrierDismissible: false, builder: (context) => PopScope(canPop: false, child: CampusGlassDialog(scrollable: true, content: CampusLoading(label: label))));
  final delay = Timer(const Duration(milliseconds: 150), () {
    if (context.mounted &&
        navigator.mounted &&
        (ModalRoute.of(context)?.isCurrent ?? true)) {
      unawaited(navigator.push(route));
    }
  });
  try {
    return await operation();
  } finally {
    delay.cancel();
    // 在最上面时照弹窗平常的样子退场（以前直接拿掉，一下子没了，11-23 全应用切换走查）；上面已经又盖了别的才直接拿掉（看不见）。
    if (route.isActive && navigator.mounted) route.isCurrent ? navigator.pop() : navigator.removeRoute(route);
  }
}
