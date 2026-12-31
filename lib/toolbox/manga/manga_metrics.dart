import 'package:flutter/material.dart';

import 'package:superxd/theme/campus_metrics.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_typesetting.dart';

/// 更多与阅读统计共用的四项摘要。可另传读屏用的完整值。
Widget mangaMetrics(
  BuildContext context,
  List<(String, String, String?)> values, {
  ValueChanged<int>? onTap,
}) {
  final content = CampusMetrics.content(values: values, onTap: onTap);
  if (onTap == null) return content;
  // 嵌入式摘要在半宽不足时会退为单列。更多的可点概览始终至少两列，长值交给标准卡折行。
  return LayoutBuilder(builder: (context, box) {
    final half = (box.maxWidth - 2 * CampusGap.medium - CampusGap.small) / 2;
    final text = Theme.of(context).textTheme;
    final compact = text.titleMedium!.copyWith(fontFeatures: const [FontFeature.tabularFigures()]);
    if (values.any((item) => campusTextWidth(context, item.$1, style: text.bodyMedium) > half ||
        campusTextWidth(context, item.$2, style: compact) > half)) {
      return CampusMetrics(values: values, onTap: onTap);
    }
    return CampusSurface(padding: const EdgeInsets.all(CampusGap.medium), child: content);
  });
}
