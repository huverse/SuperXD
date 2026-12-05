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
  VoidCallback? _releaseInteraction;
  @override
  void initState() {
    super.initState();
    _controller.addStatusListener((status) {
      if (status.isAnimating) {
        _releaseInteraction ??= campusInteractionActive.acquire();
      } else {
        _releaseInteraction?.call();
        _releaseInteraction = null;
      }
      if (status == AnimationStatus.completed && mounted) setState(() => _previous = null);
    });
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
    final covered = !(ModalRoute.of(context)?.secondaryAnimation?.isDismissed ?? true);
    if (MediaQuery.disableAnimationsOf(context) || campusIos || covered) { _controller.value = 1; _previous = null; }
    else { _controller.forward(from: 0); }
  }
  @override
  void dispose() {
    _releaseInteraction?.call();
    _releaseInteraction = null;
    _curve.dispose();
    _controller.dispose();
    super.dispose();
  }
  @override
  Widget build(BuildContext context) => Stack(fit: StackFit.expand, children: [
    for (var index = 0; index < widget.children.length; index++)
      Offstage(offstage: index != widget.index && index != _previous, child: TickerMode(enabled: index == widget.index,
        child: ExcludeSemantics(excluding: index != widget.index, child: IgnorePointer(ignoring: index != widget.index,
          // 分支页透明、共用背景，进出两页整屏并排平移互不重叠；不淡入淡出，否则页内玻璃转场中取不到背景、结束时突变。
          // 子树外包 RepaintBoundary：滑入滑出每帧只改平移偏移，不在主线程重录两页的绘制指令。
          child: AnimatedBuilder(animation: index == widget.index || index == _previous ? _curve : const AlwaysStoppedAnimation(1.0), child: RepaintBoundary(child: widget.children[index]), builder: (context, child) => FractionalTranslation(translation: Offset((index == widget.index ? (1 - _curve.value) : -_curve.value) * _direction, 0), child: child)),
        )),
      )),
  ]);
}
