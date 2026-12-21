import 'package:flutter/material.dart';

// [人工决策-2026-10-04 16:08:17] 玻璃换档、与实色互换（含弹窗期间顶栏底栏改实色）经盖板渐变过渡，弹窗开始关闭即恢复玻璃；用户实测确认。
// 玻璃换档（满档、磨砂、未就绪之间，以及与实色互换）的过渡。玻璃不能套 Opacity 淡入淡出，
// 所以由使用方在玻璃内容层最底下铺一块同形状的实色盖板（不透明度 cover）：盖板渐显到不透明，
// 在完全盖住的那一帧换档，再渐隐露出新档位；换到实色就停在盖满。中途目标再变时从当前不透明度继续，
// 不归零、不跳变（同 iOS、鸿蒙动画可打断续接的做法）。减少动画时直接换档。
// look 是使用方的外观状态，opaque 表示 look 为实色（盖满，不再画玻璃）。
class CampusGlassBlend<T> extends StatefulWidget {
  const CampusGlassBlend({
    super.key,
    required this.look,
    required this.opaque,
    required this.builder,
  });
  final T look;
  final bool Function(T look) opaque;
  final Widget Function(BuildContext context, T look, double cover) builder;

  @override
  State<CampusGlassBlend<T>> createState() => _CampusGlassBlendState<T>();
}

class _CampusGlassBlendState<T> extends State<CampusGlassBlend<T>> with SingleTickerProviderStateMixin {
  late T _shown = widget.look;
  AnimationController? _cover;
  double get _restingCover => widget.opaque(_shown) ? 1 : 0;

  @override
  void didUpdateWidget(CampusGlassBlend<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.look != widget.look) _advance();
  }

  // 每次目标变化或盖板到位时推进一步：已是目标就把盖板收到目标位置；当前为实色（盖满）直接换成目标再渐隐；
  // 否则先盖满，到位后再换。
  void _advance() {
    final target = widget.look;
    if (MediaQuery.disableAnimationsOf(context)) {
      _cover?.stop();
      if (_shown != target) setState(() => _shown = target);
      _cover?.value = _restingCover;
      return;
    }
    // 首次换档前不分配控制器。起点由当前显示的档位决定。
    final cover = _cover ??= AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 240),
      value: _restingCover,
    );
    if (_shown != target && (widget.opaque(_shown) || cover.value >= 1)) {
      setState(() => _shown = target);
    }
    if (_shown == target) {
      if (widget.opaque(target)) {
        cover.forward();
      } else {
        cover.reverse();
      }
      return;
    }
    cover.forward().whenCompleteOrCancel(() {
      if (mounted && cover.value >= 1 && _shown != widget.look) _advance();
    });
  }

  @override
  void dispose() {
    _cover?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _cover ?? kAlwaysDismissedAnimation,
    builder: (context, _) => widget.builder(context, _shown, Curves.easeInOutCubic.transform(_cover?.value ?? _restingCover)),
  );
}
