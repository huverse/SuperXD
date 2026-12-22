import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_typesetting.dart';

/// 更多与阅读统计共用的四项摘要。可另传读屏用的完整值。
Widget mangaMetrics(BuildContext context, List<(String, String, String?)> values) {
  final text = Theme.of(context).textTheme;
  final title = text.titleLarge!.copyWith(fontSize: CampusFontSize.dialogTitle);
  final compact = text.titleMedium!;
  return LayoutBuilder(builder: (context, box) {
    // 跨年日期、较大的容量都可能超过估算值。按整组最宽项排版，数字保持同一字号。
    double cellWidth(TextStyle style) => values.map((item) => math.max(
      campusTextWidth(context, item.$1, style: text.bodyMedium),
      campusTextWidth(context, item.$2, style: style),
    )).reduce(math.max);
    final minimum = cellWidth(compact);
    double width(int columns) => (box.maxWidth - (columns - 1) * CampusGap.small) / columns;
    final columns = width(4) >= minimum ? 4 : width(2) >= minimum ? 2 : 1;
    final style = columns > 1 && width(columns) >= cellWidth(title) ? title : compact;
    return Wrap(
      spacing: CampusGap.small,
      runSpacing: CampusGap.medium,
      children: [
        for (final (label, value, spoken) in values)
          SizedBox(
            width: width(columns),
            child: Semantics(
              container: true,
              label: '$label，${spoken ?? value}',
              excludeSemantics: true,
              child: columns == 1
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
                        Text(value, style: style),
                        Text(label, style: text.bodyMedium),
                      ],
                    ),
            ),
          ),
      ],
    );
  });
}
