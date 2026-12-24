import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';

import 'package:superxd/theme/campus_animated_list.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_motion.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_tokens.dart';

/// 列表行左滑只露出按钮，点按按钮或执行读屏动作才提交。
/// 列表换序时应按条目标识为本组件提供稳定的 key。
class CampusSwipeAction extends StatefulWidget {
  const CampusSwipeAction({
    super.key,
    required this.label,
    required this.onAction,
    required this.child,
    this.semanticLabel,
    this.icon = CampusIcons.delete,
    this.destructive = true,
  });

  final String label;
  final VoidCallback? onAction;
  final Widget child;

  /// 单一操作行默认把左滑动作挂在整行。含封面、菜单等独立按钮时，
  /// 传入条目名称作为动作的读屏标签，保留子按钮各自的焦点。
  final String? semanticLabel;
  final IconData icon;
  final bool destructive;

  @override
  State<CampusSwipeAction> createState() => _CampusSwipeActionState();
}

/// 收起时保留外层右滑返回。单个移动事件跨过两轴阈值时，偏纵向的交给列表。
class _RevealDrag extends HorizontalDragGestureRecognizer {
  bool canClose = false;
  double? _startY;

  @override
  void addAllowedPointer(PointerDownEvent event) {
    _startY = event.position.dy;
    super.addAllowedPointer(event);
  }

  @override
  bool hasSufficientGlobalDistanceToAccept(PointerDeviceKind kind, double? slop) =>
      super.hasSufficientGlobalDistanceToAccept(kind, slop) &&
      (canClose || globalDistanceMoved < 0) &&
      (_startY == null || globalDistanceMoved.abs() > (lastPosition.global.dy - _startY!).abs());
}

class _CampusSwipeActionState extends State<CampusSwipeAction> with SingleTickerProviderStateMixin {
  static const _width = 88.0;
  late final _offset = AnimationController(vsync: this, upperBound: _width);
  bool _open = false;
  bool _dragging = false;

  @override
  void didUpdateWidget(CampusSwipeAction oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.onAction == null && oldWidget.onAction != null) {
      _open = _dragging = false;
      _offset.value = 0;
    }
  }

  @override
  void dispose() {
    _offset.dispose();
    super.dispose();
  }

  void _settle(bool open) {
    if (!mounted || widget.onAction == null) return;
    _open = open;
    _dragging = false;
    final target = open ? _width : 0.0;
    if (_offset.value == target || MediaQuery.disableAnimationsOf(context)) {
      _offset.value = target;
    } else {
      _offset.animateTo(target, duration: campusListDuration, curve: campusSpringCurve);
    }
  }

  void _activate() {
    if (!mounted || widget.onAction == null) return;
    _settle(false);
    widget.onAction?.call();
  }

  bool get _canTap => _open && !_dragging && _offset.value == _width;

  void _tap() {
    // 同帧重复点按、拖动中改为不可用都不能沿用上一次构建留下的点击资格。
    if (mounted && _canTap) _activate();
  }

  Widget _button() {
    final palette = CampusPalette.of(context);
    // 与 campusDestructive、campusProminent 一样，深浅色都在实色底上用白字。
    const foreground = Colors.white;
    return ExcludeSemantics(
      child: Material(
        color: widget.destructive ? palette.dangerFill : palette.accent,
        child: InkWell(
          onTap: _canTap ? _tap : null,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            spacing: CampusGap.hairline,
            children: [
              CampusIcon(widget.icon, size: 20, color: foreground),
              Flexible(
                child: Text(
                  widget.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: foreground),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onAction != null;
    // 和外层滚动区共用设备触摸阈值，否则慢滑会先被翻页器截走。
    final settings = MediaQuery.gestureSettingsOf(context);
    final row = Semantics(
      container: widget.semanticLabel != null,
      explicitChildNodes: widget.semanticLabel != null,
      label: widget.semanticLabel,
      customSemanticsActions: enabled ? {CustomSemanticsAction(label: widget.label): _activate} : null,
      child: RawGestureDetector(
        excludeFromSemantics: true,
        behavior: HitTestBehavior.opaque,
        gestures: {
          if (enabled)
            _RevealDrag: GestureRecognizerFactoryWithHandlers<_RevealDrag>(
              _RevealDrag.new,
              (drag) => drag
                ..gestureSettings = settings
                ..onlyAcceptDragOnThreshold = true
                ..dragStartBehavior = DragStartBehavior.down
                ..onDown = (_) {
                  drag.canClose = _offset.value > 0;
                }
                ..onStart = (_) {
                  if (!mounted || widget.onAction == null) return;
                  _dragging = true;
                  _offset.stop();
                }
                ..onUpdate = (details) {
                  if (mounted && _dragging) {
                    _offset.value -= details.primaryDelta!;
                  }
                }
                ..onEnd = (_) {
                  if (mounted && _dragging) {
                    _settle(_offset.value >= _width / 2);
                  }
                }
                ..onCancel = () {
                  if (_dragging) _settle(_open);
                },
            ),
        },
        child: ClipRect(
          child: AnimatedBuilder(
            animation: _offset,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: kMinInteractiveDimension, minWidth: double.infinity),
              child: widget.child,
            ),
            builder: (context, child) {
              final dx = _offset.value;
              return TapRegion(
                enabled: _open,
                onTapOutside: (_) => _settle(false),
                child: Stack(
                  fit: StackFit.passthrough,
                  children: [
                    Transform.translate(offset: Offset(-dx, 0), child: child),
                    if (dx > 0) ...[
                      Positioned.fill(
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          excludeFromSemantics: true,
                          onTap: () => _settle(false),
                        ),
                      ),
                      Positioned(
                        top: 0,
                        bottom: 0,
                        right: 0,
                        width: _width,
                        child: Transform.translate(offset: Offset(_width - dx, 0), child: _button()),
                      ),
                    ],
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );
    return widget.semanticLabel == null ? MergeSemantics(child: row) : row;
  }
}
