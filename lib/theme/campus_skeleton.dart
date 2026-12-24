import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'package:superxd/theme/campus_motion.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_tokens.dart';

/// 按最终内容的尺寸占位。省略宽度时铺满父级提供的有限宽度。
class CampusSkeletonBox extends StatelessWidget {
  const CampusSkeletonBox({super.key, required this.height, this.width, this.radius = CampusGap.medium});

  final double height;
  final double? width;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    return ExcludeSemantics(
      child: Container(
        width: width,
        height: height,
        decoration: BoxDecoration(
          color: Color.alphaBlend(palette.outlineSubtle, palette.surface),
          borderRadius: BorderRadius.circular(radius),
        ),
      ),
    );
  }
}

/// 首次加载时延迟展示 [skeleton]。完成时保持本组挂载，将 [loading] 设为
/// false，待骨架显示满最短时间后换入 [child]。
class CampusSkeletonGroup extends StatefulWidget {
  const CampusSkeletonGroup({
    super.key,
    required this.label,
    required this.skeleton,
    this.loading = true,
    this.child = const SizedBox.shrink(),
  });

  final String label;
  final Widget skeleton;
  final bool loading;
  final Widget child;

  @override
  State<CampusSkeletonGroup> createState() => _CampusSkeletonGroupState();
}

class _CampusSkeletonGroupState extends State<CampusSkeletonGroup> {
  Timer? _delay;
  Timer? _minimum;
  bool _visible = false;

  @override
  void initState() {
    super.initState();
    if (widget.loading) _schedule();
  }

  void _schedule() {
    _delay = Timer(const Duration(milliseconds: 150), () {
      setState(() => _visible = true);
      // 首帧绘制后再计时。若同帧就有结果，直接显示内容。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_visible) return;
        _minimum = Timer(const Duration(milliseconds: 300), () {
          if (!widget.loading) setState(() => _visible = false);
        });
      });
    });
  }

  @override
  void didUpdateWidget(CampusSkeletonGroup oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.loading == widget.loading) return;
    if (widget.loading) {
      if (!_visible) _schedule();
    } else {
      _delay?.cancel();
      _visible = _minimum?.isActive ?? false;
    }
  }

  @override
  void dispose() {
    _delay?.cancel();
    _minimum?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_visible) {
      return widget.loading ? const SizedBox.shrink() : widget.child;
    }
    return Semantics(
      container: true,
      liveRegion: true,
      label: widget.label,
      excludeSemantics: true,
      child: _Pulse(child: widget.skeleton),
    );
  }
}

// 整组只听一次共享节拍，透明度交给渲染层，骨架子树无需逐拍重建。
class _Pulse extends StatefulWidget {
  const _Pulse({required this.child});
  final Widget child;

  @override
  State<_Pulse> createState() => _PulseState();
}

class _PulseState extends State<_Pulse> {
  static const _periodMs = 1400;
  static const _minimumOpacity = .55;
  final _opacity = ValueNotifier<double>(1);
  late final _animation = Animation<double>.fromValueListenable(_opacity);
  bool _ticking = false;
  int _elapsedMs = 0;

  void _tick() {
    _elapsedMs = (_elapsedMs + campusDecorStep.inMilliseconds) % _periodMs;
    final wave = (1 + math.cos(2 * math.pi * _elapsedMs / _periodMs)) / 2;
    _opacity.value = _minimumOpacity + (1 - _minimumOpacity) * wave;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final allowed = CampusMotion.allowed(context);
    if (_ticking == allowed) return;
    _ticking = allowed;
    if (allowed) {
      campusDecorTick.addListener(_tick);
    } else {
      campusDecorTick.removeListener(_tick);
    }
  }

  @override
  void dispose() {
    if (_ticking) campusDecorTick.removeListener(_tick);
    _opacity.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(
    opacity: _ticking ? _animation : kAlwaysCompleteAnimation,
    child: RepaintBoundary(child: widget.child),
  );
}
