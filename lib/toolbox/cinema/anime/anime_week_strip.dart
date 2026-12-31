import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'package:superxd/domain/schedule_edit.dart' show weekdayLabel;
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/toolbox/cinema/anime/anime_ui_kit.dart';

/// 星期按校园时区周一到周日编号，数量和在看标记都取自筛选后的同一份列表。
class AnimeWeekStrip extends StatelessWidget {
  const AnimeWeekStrip({
    super.key,
    required this.controller,
    required this.day,
    required this.today,
    required this.counts,
    required this.watching,
    required this.onSelected,
    required this.currentWeek,
    this.loading = true,
  }) : assert(day >= 1 && day <= 7),
       assert(counts == null || counts.length == 7);

  final PageController controller;
  final int day;
  final DateTime today;
  final List<int>? counts;
  final Set<int> watching;
  final ValueChanged<int> onSelected;
  final bool currentWeek;
  final bool loading;

  static const _padding = EdgeInsets.symmetric(horizontal: CampusGap.medium);
  static const _radius = BorderRadius.all(Radius.circular(CampusGap.large));

  @override
  Widget build(BuildContext context) => AnimeContent(
    width: AnimeWidth.list,
    child: MediaQuery.withClampedTextScaling(maxScaleFactor: 1.3, child: LayoutBuilder(builder: _buildStrip)),
  );

  Widget _buildStrip(BuildContext context, BoxConstraints bounds) {
    final palette = CampusPalette.of(context);
    final label = Theme.of(context).textTheme.bodyMedium!.copyWith(fontWeight: FontWeight.w500);
    final digits = label.copyWith(fontWeight: FontWeight.w600, fontFeatures: const [FontFeature.tabularFigures()]);
    final height =
        56.0 +
        math.max(0.0, campusLineGrowth(context, style: label)) +
        math.max(0.0, campusLineGrowth(context, style: digits));
    final scrollable = bounds.maxWidth < 7 * kMinInteractiveDimension + _padding.horizontal;
    final slot = scrollable ? kMinInteractiveDimension : (bounds.maxWidth - _padding.horizontal) / 7;
    final width = slot - 2 * CampusGap.tight;
    final names = [for (var d = 1; d <= 7; d++) d == today.weekday ? '今天' : '周${weekdayLabel(d)}'];
    final compact = names.any((name) => campusTextWidth(context, name, style: label) > width);
    final reduced = MediaQuery.disableAnimationsOf(context);
    final strip = SizedBox(
      height: height,
      width: slot * 7,
      child: Stack(
        children: [
          _slider(slot, width, palette.accent, reduced),
          Material(
            type: MaterialType.transparency,
            textStyle: DefaultTextStyle.of(context).style,
            child: Row(
              children: [
                for (var d = 1; d <= 7; d++)
                  _button(
                    d,
                    slot,
                    palette,
                    label,
                    digits,
                    compact ? (d == today.weekday ? '今' : weekdayLabel(d)) : names[d - 1],
                  ),
              ],
            ),
          ),
        ],
      ),
    );
    if (!scrollable) return Padding(padding: _padding, child: strip);
    return _ScrollableWeek(day: day, reduced: reduced, padding: _padding, child: strip);
  }

  // 只移动高亮层，横滚时它和文字共享同一个坐标系，拖出首尾也不越过边界。
  Widget _slider(double slot, double width, Color color, bool reduced) {
    final bar = IgnorePointer(
      key: const ValueKey('anime-week-indicator'),
      child: DecoratedBox(
        decoration: BoxDecoration(color: color, borderRadius: _radius),
      ),
    );
    Widget at(double page) =>
        PositionedDirectional(start: page * slot + CampusGap.tight, top: 0, bottom: 0, width: width, child: bar);
    final selected = day - 1.0;
    if (reduced) return at(selected);
    return ListenableBuilder(
      listenable: controller,
      builder: (_, _) {
        if (controller.positions.length != 1 || !controller.position.hasContentDimensions) return at(selected);
        return at((controller.page ?? selected).clamp(0.0, 6.0));
      },
    );
  }

  Widget _button(int d, double slot, CampusPalette palette, TextStyle label, TextStyle digits, String name) {
    final selected = day == d;
    final isToday = d == today.weekday;
    final date = today.add(Duration(days: d - today.weekday));
    final count = counts?[d - 1];
    final marked = watching.contains(d);
    // 深色主题的 onPrimary 配浅主色使用。accent 在深浅两档均为深底，沿用强调按钮白字。
    final color = selected
        ? (palette.isDark ? Colors.white : palette.onPrimary)
        : isToday
        ? palette.navAccent
        : palette.onSurface;
    void select() => onSelected(d);
    return SizedBox(
      key: ValueKey('anime-day-$d'),
      width: slot,
      height: double.infinity,
      child: Semantics(
        button: true,
        selected: selected,
        label: [
          '星期${weekdayLabel(d)}',
          if (currentWeek) '${date.month} 月 ${date.day} 日',
          if (isToday) '今天',
          if (count != null) '$count 部' else if (loading) '加载中' else '暂无数量',
          if (marked) '有在看的番',
        ].join('，'),
        onTap: select,
        excludeSemantics: true,
        child: InkWell(
          onTap: select,
          borderRadius: _radius,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: CampusGap.tight),
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: _radius,
                border: isToday && !selected
                    ? Border.fromBorderSide(palette.selectedEdge().copyWith(strokeAlign: BorderSide.strokeAlignInside))
                    : null,
              ),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(name, maxLines: 1, style: label.copyWith(color: color)),
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          // [人工决策-2026-12-30 23:25:13] D4 数量带「部」，避免误读为日期。
                          count == null ? (loading ? '…' : '—') : '$count部',
                          maxLines: 1,
                          style: digits.copyWith(color: selected || isToday ? color : palette.onSurfaceVariant),
                        ),
                      ),
                    ],
                  ),
                  if (marked)
                    PositionedDirectional(
                      top: CampusGap.tight,
                      end: CampusGap.tight,
                      child: DecoratedBox(
                        decoration: BoxDecoration(color: selected ? color : palette.accent, shape: BoxShape.circle),
                        child: const SizedBox.square(dimension: 5),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 只在窄屏建立横滚区。切天或视口变窄时居中，数据刷新不打断手动横滚。
class _ScrollableWeek extends StatefulWidget {
  const _ScrollableWeek({required this.day, required this.reduced, required this.padding, required this.child});

  final int day;
  final bool reduced;
  final EdgeInsets padding;
  final Widget child;

  @override
  State<_ScrollableWeek> createState() => _ScrollableWeekState();
}

class _ScrollableWeekState extends State<_ScrollableWeek> {
  final _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    _center(animate: false);
  }

  @override
  void didUpdateWidget(_ScrollableWeek oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.day != widget.day) _center(animate: !widget.reduced);
  }

  void _center({required bool animate}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final position = _scroll.position;
      final middle = widget.padding.left + (widget.day - .5) * kMinInteractiveDimension;
      final offset = (middle - position.viewportDimension / 2).clamp(0.0, position.maxScrollExtent);
      if (animate) {
        _scroll.animateTo(offset, duration: const Duration(milliseconds: 200), curve: Curves.easeOutCubic);
      } else {
        _scroll.jumpTo(offset);
      }
    });
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    controller: _scroll,
    scrollDirection: Axis.horizontal,
    padding: widget.padding,
    child: widget.child,
  );
}
