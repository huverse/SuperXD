import 'package:flutter/material.dart';

import 'package:superxd/theme/campus_motion.dart';
import 'package:superxd/theme/native_glass.dart';

// 保留每个分支Navigator实例，只对进出分支做转场，不用截图或重建页面伪装动画。
class AnimatedBranches extends StatefulWidget {
  const AnimatedBranches({super.key, required this.index, required this.children});
  final int index;
  final List<Widget> children;
  @override
  State<AnimatedBranches> createState() => _AnimatedBranchesState();
}

class _AnimatedBranchesState extends State<AnimatedBranches> with SingleTickerProviderStateMixin {
  // 分支首次进入要先建页面，计时从首帧画完后开始，同页面转场。
  late final _controller = AnimationController(vsync: CampusFirstFrameVsync(this), duration: const Duration(milliseconds: 300), value: 1);
  // 曲线同页面转场（临界阻尼弹簧，先快后慢），见 campus_motion.dart。
  late final _curve = CurvedAnimation(parent: _controller, curve: campusSpringCurve);
  int? _previous;
  double _direction = 1;
  Animation<double>? _covering;
  Listenable? _parentSlide;
  late Listenable _slideMotion = _controller;
  VoidCallback? _releaseInteraction;
  final _ohosVelocity = OhosTranslateVelocityTracker();
  @override
  void initState() {
    super.initState();
    _curve.addListener(_reportVelocity);
    _controller.addStatusListener((status) {
      if (status.isAnimating) {
        _releaseInteraction ??= campusInteractionActive.acquire();
      } else {
        _ohosVelocity.reset();
        _releaseInteraction?.call();
        _releaseInteraction = null;
      }
      if (status == AnimationStatus.completed && mounted) setState(() => _previous = null);
    });
  }
  void _reportVelocity() {
    if (_previous != null && _controller.isAnimating) {
      _ohosVelocity.sample(_curve.value);
    }
  }
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final parentSlide = CampusSlideMotion.maybeOf(context);
    if (parentSlide != _parentSlide) {
      _parentSlide = parentSlide;
      _slideMotion = parentSlide == null ? _controller : Listenable.merge([_controller, parentSlide]);
    }
  }
  void _attachCovering(Animation<double>? covering) {
    if (identical(covering, _covering)) return;
    _covering?.removeStatusListener(_onCoveringStatus);
    _covering = covering?..addStatusListener(_onCoveringStatus);
  }
  void _onCoveringStatus(AnimationStatus status) {
    // 分支切换滑动半途若顶层推入二级页盖上来，当即收束分支过渡，避免壳页外移退场与内部横向切栏双向叠加。
    if (!status.isDismissed && _previous != null && mounted) {
      _controller.value = 1;
      setState(() => _previous = null);
    }
  }
  @override
  void didUpdateWidget(AnimatedBranches oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.index == widget.index) return;
    _previous = oldWidget.index;
    _direction = widget.index > oldWidget.index ? 1 : -1;
    // [人工决策-2026-10-27 00:45:04] iOS 上点底栏直接切过去、不滑动（用户选定「同系统：直接切」，取代 10-04 底栏切换弹簧曲线在 iOS 上的做法，安卓照旧）。
    // 底栏壳被推入的页面盖着时（课表页「去同步」回今天、分享弹层去消息页：上面那页退场的同时换分支）也直接换：底下看不见，
    // 再滑一次就是上面那页往右退、底下同时左右平移，两个方向的动作叠在一起（11-23 全应用切换走查）。
    final covered = !(_covering?.isDismissed ?? true);
    if (MediaQuery.disableAnimationsOf(context) || campusIos || covered) {
      _ohosVelocity.reset();
      _controller.value = 1;
      _previous = null;
    } else {
      _ohosVelocity.start(duration: _controller.duration ?? const Duration(milliseconds: 300));
      _controller.forward(from: 0);
    }
  }
  @override
  void dispose() {
    _curve.removeListener(_reportVelocity);
    _ohosVelocity.reset();
    _covering?.removeStatusListener(_onCoveringStatus);
    _releaseInteraction?.call();
    _releaseInteraction = null;
    _curve.dispose();
    _controller.dispose();
    super.dispose();
  }
  @override
  Widget build(BuildContext context) => ClipRect(
    // FractionalTranslation 只做绘制偏移、不触发 RenderStack 布局溢出裁剪：切栏途中显式把进出分支裁在容器视口内，静息态 Clip.none 零额外图层。
    clipBehavior: _previous == null ? Clip.none : Clip.hardEdge,
    child: Stack(fit: StackFit.expand, children: [
      CampusRouteCoverObserver(onSecondaryChanged: _attachCovering),
      for (var index = 0; index < widget.children.length; index++)
        Offstage(offstage: index != widget.index && index != _previous, child: TickerMode(enabled: index == widget.index,
          child: ExcludeSemantics(excluding: index != widget.index, child: IgnorePointer(ignoring: index != widget.index,
            // 分支页透明、共用背景，进出两页整屏并排平移互不重叠；不淡入淡出，否则页内玻璃转场中取不到背景、结束时突变。
            // 子树外包 RepaintBoundary：滑入滑出每帧只改平移偏移，不在主线程重录两页的绘制指令。
            child: AnimatedBuilder(animation: index == widget.index || index == _previous ? _curve : const AlwaysStoppedAnimation(1.0), child: RepaintBoundary(child: CampusSlideMotion(listenable: _slideMotion, child: widget.children[index])), builder: (context, child) => FractionalTranslation(translation: Offset((index == widget.index ? (1 - _curve.value) : -_curve.value) * _direction, 0), child: child)),
          )),
        )),
    ]),
  );
}
