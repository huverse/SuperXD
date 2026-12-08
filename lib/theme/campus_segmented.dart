import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:superxd/theme/campus_motion.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_typesetting.dart';

// 分段控件（iOS 分段控件、鸿蒙 Segment 的做法）：中性浅底的胶囊槽，选中项是浮起的实色胶囊，切换时滑过去；
// 属于内容区，不用玻璃。选中项文字加粗、不着主色；整行 48dp 触区；减少动画时直接到位。
// [人工决策-2026-10-03 19:52:06] 选中块可拖动（同 iOS 分段控件与底栏拖动的规则）：任意位置起拖，选中块连续跟手、按下轻缩到 95%，
// 经过每一段给一次轻触感；正常松手吸附手指下的一段、只提交一次，系统取消退回原选中；纵向滑动仍交给页面滚动。
// 选中块保持实色而不是 iOS 26 的玻璃透镜：内容区不用玻璃，且外层滚动渐隐遮罩里的玻璃取不到背景。
class CampusSegmented<T> extends StatefulWidget {
  const CampusSegmented({super.key, required this.values, required this.label, required this.selected, required this.onSelected});
  final List<T> values;
  final String Function(T value) label;
  final T selected;
  // 为空时整组禁用（如保存中），不响应点按和拖动。
  final ValueChanged<T>? onSelected;

  @override
  State<CampusSegmented<T>> createState() => _CampusSegmentedState<T>();
}

class _CampusSegmentedState<T> extends State<CampusSegmented<T>> with TickerProviderStateMixin {
  // 选中块位置，单位为段（0 为第一段），受首帧保护不因单帧卡顿硬跳到位。
  late final _position = AnimationController.unbounded(vsync: CampusFirstFrameVsync(this), value: widget.values.indexOf(widget.selected).toDouble());
  // 按下进度：选中块轻缩。
  late final _press = AnimationController(vsync: this, duration: const Duration(milliseconds: 120), reverseDuration: const Duration(milliseconds: 200));
  late final _pillMotion = Listenable.merge([_position, _press]);
  late final _preview = ValueNotifier<int>(widget.values.isEmpty ? 0 : widget.values.indexOf(widget.selected).clamp(0, widget.values.length - 1));
  final _trackKey = GlobalKey();
  int? _pointer;
  Offset? _downGlobal;
  bool _movedTooFar = false;
  bool _tapHandled = false;
  bool _dragging = false;
  int? _settlingIndex;
  VoidCallback? _releaseInteraction;
  double? _cachedWidth;
  TextScaler? _cachedScaler;
  String? _cachedFont;
  List<String> _cachedLabels = const [];

  static const _tapSlop = 20.0;

  bool get _reduced => MediaQuery.disableAnimationsOf(context);
  int get _selectedIndex => widget.values.indexOf(widget.selected);

  @override
  void initState() {
    super.initState();
    _position.addListener(_onPositionChanged);
    _position.addStatusListener(_onPositionStatus);
    _press.addStatusListener(_onPressStatus);
  }

  void _onPositionChanged() {
    if (widget.values.isEmpty) return;
    final next = _position.value.round().clamp(0, widget.values.length - 1);
    if (_preview.value != next) _preview.value = next;
  }

  void _onPositionStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed || status == AnimationStatus.dismissed) {
      _settlingIndex = null;
    }
    _syncInteraction();
  }

  void _onPressStatus(AnimationStatus _) => _syncInteraction();

  void _syncInteraction() {
    final active = _dragging || _position.isAnimating || _press.isAnimating;
    if (active && _releaseInteraction == null) {
      _releaseInteraction = campusInteractionActive.acquire();
    } else if (!active && _releaseInteraction != null) {
      _releaseInteraction!();
      _releaseInteraction = null;
    }
  }

  void _settle(int index) {
    if (_reduced) {
      _settlingIndex = null;
      _position.value = index.toDouble();
      _syncInteraction();
      return;
    }
    if (_position.isAnimating && _settlingIndex == index) return;
    _settlingIndex = index;
    _position.animateTo(index.toDouble(), duration: const Duration(milliseconds: 260), curve: Curves.easeOutCubic);
    _syncInteraction();
  }

  // 各段的宽度（build 时按文字量出并缓存），拖动时按它把手指位置换成段号。
  List<double> _widths = const [];

  // 手指落在第几段（小数）：在相邻两段中心之间按距离插值，选中块中心跟着手指走。
  double _slotAt(Offset global) {
    final box = _trackKey.currentContext!.findRenderObject()! as RenderBox;
    final x = box.globalToLocal(global).dx;
    var start = 0.0;
    final centers = [for (final width in _widths) (start += width) - width / 2];
    if (x <= centers.first) return 0;
    for (var index = 0; index < centers.length - 1; index++) {
      if (x < centers[index + 1]) return index + (x - centers[index]) / (centers[index + 1] - centers[index]);
    }
    return centers.length - 1.0;
  }

  // 各段宽度：等分放得下最长的文字就等分（同 iOS 分段控件）；放不下时按文字宽度分配，剩下的平分（同 apportionsSegmentWidthsByContent），
  // 大字号下「跟随系统」不再被截成「跟随系…」；连按文字分都放不下才退回等分、末尾省略。
  List<double> _segmentWidths(BuildContext context, double total) {
    final scaler = MediaQuery.textScalerOf(context);
    final font = Theme.of(context).textTheme.bodyMedium?.fontFamily;
    final labels = [for (final value in widget.values) widget.label(value)];
    if (_widths.length == labels.length &&
        _cachedWidth == total &&
        _cachedScaler == scaler &&
        _cachedFont == font &&
        _labelsMatch(labels)) {
      return _widths;
    }
    final count = widget.values.length;
    final needs = [for (final text in labels) campusTextWidth(context, text, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)) + 16 + 6];
    final sum = needs.reduce((a, b) => a + b);
    _cachedWidth = total;
    _cachedScaler = scaler;
    _cachedFont = font;
    _cachedLabels = labels;
    if (total / count >= needs.reduce(math.max) || sum > total) return _widths = List.filled(count, total / count);
    return _widths = [for (final need in needs) need + (total - sum) / count];
  }

  bool _labelsMatch(List<String> labels) {
    if (_cachedLabels.length != labels.length) return false;
    for (var i = 0; i < labels.length; i++) {
      if (_cachedLabels[i] != labels[i]) return false;
    }
    return true;
  }

  // 选中块在小数段号 position 处的左缘与宽度（相邻两段之间插值）。
  (double, double) _pill(double position) {
    final index = position.floor().clamp(0, _widths.length - 1), next = math.min(index + 1, _widths.length - 1);
    final fraction = (position - index).clamp(0.0, 1.0);
    final left = _widths.take(index).fold(0.0, (sum, width) => sum + width) + _widths[index] * fraction;
    return (left, _widths[index] + (_widths[next] - _widths[index]) * fraction);
  }

  int? _tappedIndex(Offset global) {
    final context = _trackKey.currentContext;
    if (context == null || _widths.isEmpty) return null;
    final box = context.findRenderObject()! as RenderBox;
    final local = box.globalToLocal(global);
    if (!(Offset.zero & box.size).inflate(8).contains(local)) return null;
    var edge = 0.0;
    for (var index = 0; index < _widths.length - 1; index++) {
      edge += _widths[index];
      if (local.dx < edge) return index;
    }
    return _widths.length - 1;
  }

  void _release({required bool commit, Offset? upGlobal}) {
    _pointer = null;
    _downGlobal = null;
    _press.reverse();
    if (_dragging) {
      _dragging = false;
      final index = commit ? _position.value.round().clamp(0, widget.values.length - 1) : _selectedIndex;
      _settle(index);
      if (commit && index != _selectedIndex) widget.onSelected!(widget.values[index]);
      return;
    }
    // 嵌在纵向滚动列表底部时，高分屏拇指点按轻微纵偏（>8dp）会让外层滚动器抢赢竞技场并取消 InkWell.onTap；
    // 只要不是真正在纵向滑列表（位移不超 _tapSlop），松手仍按落点段提交，并同 InkWell.onTap 去重。
    // 保留点击已选中段仍通知 onSelected 的语义（appearance_page 限档重试「完整」依赖此行为）。
    if (!commit || _movedTooFar || upGlobal == null || widget.onSelected == null) return;
    final index = _tappedIndex(upGlobal);
    if (index == null) return;
    _tapHandled = true;
    widget.onSelected!(widget.values[index]);
  }

  @override
  void didUpdateWidget(CampusSegmented<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.values.isEmpty) return;
    final selected = _selectedIndex.clamp(0, widget.values.length - 1);
    if (_settlingIndex != null && _settlingIndex! >= widget.values.length) {
      _settlingIndex = null;
    }
    if (oldWidget.selected != widget.selected && !_dragging) {
      _settle(selected);
    } else if (!_dragging && !_position.isAnimating && (_position.value - selected).abs() > 0.001) {
      _position.value = selected.toDouble();
    }
  }

  @override
  void dispose() {
    _releaseInteraction?.call();
    _releaseInteraction = null;
    _position.removeListener(_onPositionChanged);
    _position.removeStatusListener(_onPositionStatus);
    _press.removeStatusListener(_onPressStatus);
    _position.dispose();
    _press.dispose();
    _preview.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    final count = widget.values.length;
    final enabled = widget.onSelected != null;
    final pillChild = Padding(
      padding: const EdgeInsets.all(3),
      child: DecoratedBox(
        key: const ValueKey('segment-pill'),
        decoration: ShapeDecoration(
          color: palette.surface,
          shape: StadiumBorder(side: palette.isDark ? BorderSide(color: palette.outlineSubtle) : BorderSide.none),
          shadows: palette.isDark ? null : [BoxShadow(color: palette.onSurface.withValues(alpha: .12), blurRadius: 6, offset: const Offset(0, 1))],
        ),
      ),
    );
    return RepaintBoundary(
      child: SizedBox(
        // 标准字号下 48，字号变大时只按文字那一行多出来的高度长（campusLineGrowth），槽与选中块的边距不跟着放大；以前是 48 × 字号倍数。
        height: 48 + campusLineGrowth(context, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
        child: LayoutBuilder(builder: (context, constraints) {
          final widths = _segmentWidths(context, constraints.maxWidth);
          final equalWidths = widths.isNotEmpty && widths.every((w) => (w - widths.first).abs() < 0.01);
          return Listener(
            onPointerDown: (event) {
              if (!enabled) return;
              _pointer = event.pointer;
              _downGlobal = event.position;
              _movedTooFar = false;
              _tapHandled = false;
              _dragging = false;
              if (!_reduced) _press.forward();
            },
            onPointerMove: (event) {
              if (event.pointer != _pointer || _dragging || _downGlobal == null) return;
              if ((event.position - _downGlobal!).distance > _tapSlop) {
                _movedTooFar = true;
                _press.reverse();
              }
            },
            onPointerUp: (event) {
              if (event.pointer == _pointer) _release(commit: true, upGlobal: event.position);
            },
            onPointerCancel: (event) {
              if (event.pointer == _pointer) _release(commit: false);
            },
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              dragStartBehavior: DragStartBehavior.down,
              onHorizontalDragStart: enabled ? (details) {
                _dragging = true;
                _settlingIndex = null;
                _position.stop();
                _position.value = _slotAt(details.globalPosition);
                _syncInteraction();
              } : null,
              onHorizontalDragUpdate: enabled ? (details) {
                final previous = _position.value.round();
                _position.value = _slotAt(details.globalPosition);
                if (_position.value.round() != previous) HapticFeedback.selectionClick();
              } : null,
              child: Stack(children: [
                Positioned.fill(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: DecoratedBox(
                      key: _trackKey,
                      decoration: ShapeDecoration(color: palette.onSurface.withValues(alpha: palette.isDark ? .10 : .06), shape: const StadiumBorder()),
                      child: equalWidths
                          // 等宽分段（绝大多数二/三段场景）：选中块全程走零布局 Transform.translate + Transform.scale，
                          // 不触发 RenderStack 重排，也不重建文字行。
                          ? Stack(children: [
                              Positioned(
                                left: 0,
                                top: 0,
                                bottom: 0,
                                width: widths.first,
                                child: AnimatedBuilder(
                                  animation: _pillMotion,
                                  child: pillChild,
                                  builder: (context, child) {
                                    final left = widths.first * _position.value.clamp(0.0, (count - 1).toDouble());
                                    return Transform.translate(
                                      offset: Offset(left, 0),
                                      child: Transform.scale(scale: 1 - .05 * _press.value, child: child),
                                    );
                                  },
                                ),
                              ),
                            ])
                          : AnimatedBuilder(
                              animation: _pillMotion,
                              child: pillChild,
                              builder: (context, child) {
                                final (left, width) = _pill(_position.value);
                                return Stack(children: [
                                  Positioned(
                                    left: left,
                                    top: 0,
                                    bottom: 0,
                                    width: width,
                                    child: Transform.scale(scale: 1 - .05 * _press.value, child: child),
                                  ),
                                ]);
                              },
                            ),
                    ),
                  ),
                ),
                // 文字行仅在选中段跨过中点切换整数段号时刷新一次字重与前景色，滑动全程其余帧零重建。
                ValueListenableBuilder<int>(
                  valueListenable: _preview,
                  builder: (context, preview, _) => Row(children: [
                    for (var index = 0; index < count; index++)
                      SizedBox(
                        width: widths[index],
                        child: Semantics(
                          button: true,
                          enabled: enabled,
                          selected: widget.values[index] == widget.selected,
                          child: InkWell(
                            customBorder: const StadiumBorder(),
                            onTap: enabled ? () {
                              if (_tapHandled) {
                                _tapHandled = false;
                                return;
                              }
                              widget.onSelected!(widget.values[index]);
                            } : null,
                            child: Center(
                              child: Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 8),
                                child: Text(
                                  widget.label(widget.values[index]),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 15,
                                    fontWeight: index == preview ? FontWeight.w600 : FontWeight.w500,
                                    color: index == preview ? palette.onSurface : palette.onSurfaceVariant,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ]),
                ),
              ]),
            ),
          );
        }),
      ),
    );
  }
}
