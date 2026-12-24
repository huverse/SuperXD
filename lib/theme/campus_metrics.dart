import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_typesetting.dart';

/// 四项指标按最宽的一项一起换行。每项依次为名称、显示值、可选的完整读屏值。
class CampusMetrics extends StatelessWidget {
  const CampusMetrics({super.key, required this.values, this.onTap}) : _card = true;

  /// 嵌入已有卡片的摘要。日期等内容连半宽也放不下时改为逐行显示。
  const CampusMetrics.content({super.key, required this.values, this.onTap}) : _card = false;

  final List<(String, String, String?)> values;
  final ValueChanged<int>? onTap;
  final bool _card;

  @override
  Widget build(BuildContext context) {
    assert(values.length == 4);
    final content = LayoutBuilder(builder: _layout);
    return _card ? CampusSurface(padding: const EdgeInsets.all(CampusGap.medium), child: content) : content;
  }

  Widget _layout(BuildContext context, BoxConstraints box) {
    final text = Theme.of(context).textTheme;
    const digits = [FontFeature.tabularFigures()];
    final title = text.titleLarge!.copyWith(fontSize: CampusFontSize.dialogTitle, fontFeatures: digits);
    final compact = text.titleMedium!.copyWith(fontFeatures: digits);

    // 所有数字保持同一字号。独立卡片在窄屏给每列至少五个辅助字号的宽度。
    double cellWidth(TextStyle style) => values
        .map(
          (item) => math.max(
            campusTextWidth(context, item.$1, style: text.bodyMedium),
            campusTextWidth(context, item.$2, style: style),
          ),
        )
        .reduce(math.max);
    double width(int columns) => (box.maxWidth - (columns - 1) * CampusGap.small) / columns;
    final minimum = cellWidth(compact);
    final four = width(4) >= minimum && (!_card || width(4) >= 5 * CampusFontSize.secondary);
    final columns = four
        ? 4
        : _card || width(2) >= minimum
        ? 2
        : 1;
    final style = columns > 1 && width(columns) >= cellWidth(title) ? title : compact;

    Widget cell(int index) {
      final (label, value, spoken) = values[index];
      final tap = onTap == null ? null : () => onTap!(index);
      final body = columns == 1
          ? Wrap(
              spacing: CampusGap.small,
              runSpacing: CampusGap.tight,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(label, style: text.bodyMedium),
                BalancedText(value, style: style),
              ],
            )
          : Column(
              mainAxisSize: MainAxisSize.min,
              spacing: CampusGap.tight,
              children: [
                BalancedText(value, style: style, textAlign: TextAlign.center),
                Text(label, style: text.bodyMedium, textAlign: TextAlign.center),
              ],
            );
      return SizedBox(
        width: width(columns),
        child: Semantics(
          container: true,
          label: '$label，${spoken ?? value}',
          excludeSemantics: true,
          button: tap == null ? null : true,
          onTap: tap,
          child: tap == null
              ? body
              : InkWell(
                  onTap: tap,
                  borderRadius: BorderRadius.circular(CampusGap.medium),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: kMinInteractiveDimension),
                    child: Center(heightFactor: 1, child: body),
                  ),
                ),
        ),
      );
    }

    return Wrap(
      spacing: CampusGap.small,
      runSpacing: CampusGap.medium,
      crossAxisAlignment: WrapCrossAlignment.end,
      children: [for (var i = 0; i < values.length; i++) cell(i)],
    );
  }
}
