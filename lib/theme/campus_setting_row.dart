import 'package:flutter/material.dart';

import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_progress_ring.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/dot_separated_text.dart';

/// 设置项的留白和点击反馈铺到分组卡边缘。
class CampusSettingGroup extends StatelessWidget {
  const CampusSettingGroup({super.key, required this.rows});

  final List<Widget> rows;

  @override
  Widget build(BuildContext context) {
    final divider = CampusPalette.of(context).outlineSubtle;
    return CampusSurface(
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (index, row) in rows.indexed) ...[
            if (index > 0)
              Divider(
                height: 1,
                indent: row is CampusSettingRow && row.icon == null
                    ? CampusGap.large
                    : CampusGap.large + _iconSize + CampusGap.medium,
                color: divider,
              ),
            row,
          ],
        ],
      ),
    );
  }
}

const _iconSize = 24.0;

class CampusSettingRow extends StatelessWidget {
  const CampusSettingRow({
    super.key,
    required this.title,
    this.icon,
    this.subtitle,
    this.status,
    this.statusWarning = false,
    this.unavailable,
    this.busy = false,
    this.trailing,
    this.onTap,
  });

  final String title;
  final IconData? icon;
  final String? subtitle;
  final String? status;
  final bool statusWarning;
  final String? unavailable;
  final bool busy;
  final Widget? trailing;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    final disabled = busy || unavailable != null;
    final detail = unavailable ?? subtitle;
    final text = Theme.of(context).textTheme;
    final titleStyle = unavailable == null ? text.bodyLarge : text.bodyLarge?.copyWith(color: palette.onSurfaceVariant);
    final secondary = text.bodyMedium?.copyWith(color: palette.onSurfaceVariant);
    final statusStyle = secondary?.copyWith(
      color: statusWarning ? palette.attentionText : palette.onSurfaceVariant,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    Widget labels([Widget? below]) => Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: CampusGap.hairline,
      children: [
        BalancedText(title, style: titleStyle),
        if (detail != null) _description(detail, secondary),
        ?below,
      ],
    );
    final value = status;
    Widget content() {
      if (value == null || value.isEmpty) return labels();
      final statusText = _description(value, statusStyle);
      return LayoutBuilder(
        builder: (context, box) {
          // 先让行尾控件按自身尺寸排版，再从实际余宽中分给状态最多 45%。
          final width = campusTextWidth(context, value, style: statusStyle);
          final remaining = box.maxWidth - width - CampusGap.small;
          if (width > box.maxWidth * .45 ||
              value.contains('\n') ||
              campusTextWidth(context, title, style: titleStyle) > remaining) {
            return labels(statusText);
          }
          return Row(
            spacing: CampusGap.small,
            children: [
              Expanded(child: labels()),
              statusText,
            ],
          );
        },
      );
    }

    return Semantics(
      container: true,
      button: onTap != null ? true : null,
      enabled: disabled || onTap != null ? !disabled : null,
      value: busy && (value == null || value.isEmpty) ? CampusProgressRing.valueLabel(null) : null,
      child: InkWell(
        onTap: disabled ? null : onTap,
        child: Container(
          constraints: const BoxConstraints(minHeight: 60),
          padding: const EdgeInsets.symmetric(horizontal: CampusGap.large, vertical: CampusGap.small),
          child: Row(
            children: [
              if (icon != null) ...[
                CampusIcon(
                  icon!,
                  size: _iconSize,
                  color: unavailable == null ? palette.primary : palette.onSurfaceVariant,
                ),
                const SizedBox(width: CampusGap.medium),
              ],
              Expanded(child: content()),
              if (busy || trailing != null || (!disabled && onTap != null)) ...[
                const SizedBox(width: CampusGap.tight),
                if (busy)
                  const CampusProgressRing(size: 20, child: SizedBox.shrink())
                else if (trailing != null)
                  CampusReloadGuard(loading: disabled, child: trailing!)
                else
                  CampusIcon(CampusIcons.next, size: 20, color: palette.onSurfaceVariant),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _description(String line, TextStyle? style) => campusDottedText(
    line,
    style: style,
    plain: (text) => BalancedText(text, style: style),
  );
}
