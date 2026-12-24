import 'package:flutter/material.dart';

import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_typesetting.dart';

/// 分区标题与可选的数量、行尾操作。操作保留自己的按钮语义。
class CampusSectionHeader extends StatelessWidget {
  const CampusSectionHeader({super.key, required this.title, this.count, this.trailing});

  final String title;
  final int? count;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    const padding = EdgeInsets.only(top: CampusGap.section, bottom: CampusGap.small);
    if (count == null && trailing == null) {
      return Semantics(
        header: true,
        child: Padding(
          padding: padding,
          child: Text(title, style: text.titleMedium),
        ),
      );
    }
    final heading = Semantics(header: true, child: BalancedText(title, style: text.titleMedium));
    final number = count;
    Widget content = heading;
    if (number != null) {
      final style = text.bodyMedium?.copyWith(
        color: CampusPalette.of(context).onSurfaceVariant,
        fontFeatures: const [FontFeature.tabularFigures()],
      );
      final value = Text('$number', style: style);
      content = LayoutBuilder(
        builder: (context, box) {
          final available = box.maxWidth - CampusGap.small - campusTextWidth(context, '$number', style: style);
          if (campusTextWidth(context, title, style: text.titleMedium) > available) {
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [heading, value],
            );
          }
          return _line(heading, value);
        },
      );
    }
    return Padding(padding: padding, child: trailing == null ? content : _line(content, trailing!));
  }

  Widget _line(Widget heading, Widget end) => Row(
    crossAxisAlignment: CrossAxisAlignment.baseline,
    textBaseline: TextBaseline.alphabetic,
    spacing: CampusGap.small,
    children: [
      Expanded(child: heading),
      end,
    ],
  );
}
