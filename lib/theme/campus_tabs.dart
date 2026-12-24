import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_typesetting.dart';

const _tabDuration = Duration(milliseconds: 200);

/// 放得下时等分，否则按各项实际宽度横滚。由调用方处理点选和翻页，
/// [controller] 只提供下划线的实时位置，[selected] 决定文字和读屏选中态。
class CampusTabs<T> extends StatelessWidget {
  const CampusTabs({
    super.key,
    required this.values,
    required this.label,
    required this.selected,
    required this.onSelected,
    this.count,
    this.controller,
    this.padding = const EdgeInsets.symmetric(horizontal: CampusGap.tight),
  });

  final List<T> values;
  final String Function(T value) label;
  final T selected;
  final ValueChanged<T> onSelected;
  final int? Function(T value)? count;
  final PageController? controller;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    if (values.isEmpty) return const SizedBox.shrink();
    final palette = CampusPalette.of(context);
    final text = Theme.of(context).textTheme;
    final idle = text.bodyLarge!.copyWith(fontWeight: FontWeight.w500);
    final active = idle.copyWith(fontWeight: FontWeight.w600, color: palette.accentText);
    final digits = text.bodyMedium!.copyWith(
      color: palette.onSurfaceVariant,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final height = kMinInteractiveDimension + math.max(0.0, campusLineGrowth(context, style: active));
    final reduced = MediaQuery.disableAnimationsOf(context);
    final index = math.max(0, values.indexOf(selected));

    // 统一按选中的字重量宽，选中项变化不挪动相邻标签。数量也计入下划线宽度。
    final tabs = values.map((value) {
      final name = label(value);
      final number = count?.call(value) ?? 0;
      final badge = number > 0 ? number.toString() : null;
      final width =
          campusTextWidth(context, name, style: active) +
          (badge == null ? 0 : CampusGap.tight + campusTextWidth(context, badge, style: digits));
      final slot = math.max(kMinInteractiveDimension, width + 2 * CampusGap.medium);
      return (name: name, badge: badge, width: width, slot: slot);
    }).toList();
    final widest = tabs.map((tab) => tab.slot).reduce(math.max);

    return LayoutBuilder(
      builder: (context, bounds) {
        final share = (bounds.maxWidth - padding.horizontal) / tabs.length;
        final equal = bounds.hasBoundedWidth && share >= widest;
        final buttons = <Widget>[];
        final lines = <Rect>[];
        var start = 0.0;
        for (var i = 0; i < tabs.length; i++) {
          final tab = tabs[i];
          final slot = equal ? share : tab.slot;
          lines.add(Rect.fromLTWH(start + (slot - tab.width) / 2, 0, tab.width, 3));
          Widget content = Row(
            mainAxisAlignment: MainAxisAlignment.center,
            spacing: CampusGap.tight,
            children: [
              Text(tab.name, style: i == index ? active : idle, maxLines: 1),
              if (tab.badge case final badge?) Text(badge, style: digits, maxLines: 1),
            ],
          );
          if (!equal && bounds.hasBoundedWidth && i == index) {
            content = _CenteredTab(key: ValueKey((i, start, slot, share, reduced)), reduced: reduced, child: content);
          }
          buttons.add(
            SizedBox(
              width: slot,
              height: height,
              child: Semantics(
                selected: i == index,
                button: true,
                label: tab.badge == null ? tab.name : '${tab.name} ${tab.badge}',
                child: InkWell(
                  onTap: () => onSelected(values[i]),
                  borderRadius: BorderRadius.circular(CampusGap.medium),
                  child: ExcludeSemantics(child: content),
                ),
              ),
            ),
          );
          start += slot;
        }
        final strip = Material(
          type: MaterialType.transparency,
          textStyle: DefaultTextStyle.of(context).style,
          child: Stack(
            children: [
              Row(mainAxisSize: MainAxisSize.min, children: buttons),
              _indicator(lines, index, reduced, palette.accent),
            ],
          ),
        );
        if (equal || !bounds.hasBoundedWidth) return Padding(padding: padding, child: strip);
        return SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          clipBehavior: Clip.none,
          padding: padding,
          child: strip,
        );
      },
    );
  }

  Widget _indicator(List<Rect> lines, int index, bool reduced, Color color) {
    final bar = IgnorePointer(
      key: const ValueKey('campus-tabs-indicator'),
      child: DecoratedBox(
        decoration: ShapeDecoration(color: color, shape: const StadiumBorder()),
      ),
    );
    final line = lines[index];
    final pages = controller;
    if (!reduced && pages == null) {
      return AnimatedPositionedDirectional(
        duration: _tabDuration,
        curve: Curves.easeOutCubic,
        start: line.left,
        width: line.width,
        height: line.height,
        bottom: 0,
        child: bar,
      );
    }
    Widget at(Rect rect) =>
        PositionedDirectional(start: rect.left, width: rect.width, height: rect.height, bottom: 0, child: bar);
    if (reduced || pages == null) return at(line);
    // 翻页只更新线条，不重新测量或构建标签。拖出首尾时钳在边界。
    return ListenableBuilder(
      listenable: pages,
      builder: (_, _) {
        if (pages.positions.length != 1 || !pages.position.hasContentDimensions) return at(line);
        final page = (pages.page ?? index.toDouble()).clamp(0.0, lines.length - 1.0);
        return at(Rect.lerp(lines[page.floor()], lines[page.ceil()], page - page.floor())!);
      },
    );
  }
}

/// 点选、翻页或字号变化后，等新位置排好再居中。普通重建保留用户手动滚到的位置。
class _CenteredTab extends StatefulWidget {
  const _CenteredTab({super.key, required this.reduced, required this.child});

  final bool reduced;
  final Widget child;

  @override
  State<_CenteredTab> createState() => _CenteredTabState();
}

class _CenteredTabState extends State<_CenteredTab> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final duration = widget.reduced ? Duration.zero : _tabDuration;
      final strip = Scrollable.of(context);
      if (Scrollable.maybeOf(strip.context) == null) {
        Scrollable.ensureVisible(context, alignment: .5, duration: duration, curve: Curves.easeOutCubic);
      } else {
        // 分栏嵌在纵向列表或外层翻页器内时，只移动自己的横滚区。
        strip.position.ensureVisible(
          context.findRenderObject()!,
          alignment: .5,
          duration: duration,
          curve: Curves.easeOutCubic,
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
