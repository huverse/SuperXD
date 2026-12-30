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
  const CampusSettingGroup({super.key, required this.rows}) : _itemCount = 0, _itemBuilder = null, dividerIndent = null;

  /// 长列表按需构建，仍共用整组的卡片底色、圆角和行距。
  const CampusSettingGroup.sliver({
    super.key,
    required this._itemCount,
    required IndexedWidgetBuilder this._itemBuilder,
    this.dividerIndent,
  }) : rows = const [];

  final List<Widget> rows;
  final int _itemCount;
  final IndexedWidgetBuilder? _itemBuilder;
  final double? dividerIndent;

  @override
  Widget build(BuildContext context) {
    final divider = CampusPalette.of(context).outlineSubtle;
    Widget separator(Widget row) => Divider(
      height: 1,
      indent:
          dividerIndent ??
          (row is CampusSettingRow && row.icon == null
              ? CampusGap.large
              : CampusGap.large + _iconSize + CampusGap.medium),
      color: divider,
    );
    // 放在卡片内部，覆盖贴边分组的通用行距，不影响分组外的开关与列表。
    Widget themed(Widget child) => ListTileTheme.merge(
      contentPadding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
      horizontalTitleGap: CampusGap.medium,
      minTileHeight: 60,
      minVerticalPadding: CampusGap.small,
      child: child,
    );
    final builder = _itemBuilder;
    if (builder != null) {
      return CampusSliverCard(
        sliver: themed(
          SliverList.builder(
            itemCount: _itemCount,
            itemBuilder: (context, index) {
              final row = builder(context, index);
              return CampusCardRow(
                first: index == 0,
                last: index == _itemCount - 1,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [if (index > 0) separator(row), row],
                ),
              );
            },
          ),
        ),
      );
    }
    return CampusSurface(
      padding: EdgeInsets.zero,
      child: themed(
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final (index, row) in rows.indexed) ...[if (index > 0) separator(row), row],
          ],
        ),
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
    this.subtitleWarning = false,
    this.status,
    this.statusWarning = false,
    this.destructive = false,
    this.unavailable,
    this.busy = false,
    this.trailing,
    this.onTap,
  });

  final String title;
  final IconData? icon;
  final String? subtitle;
  final bool subtitleWarning;
  final String? status;
  final bool statusWarning;
  final bool destructive;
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
    final tint = unavailable != null
        ? palette.onSurfaceVariant
        : destructive
        ? palette.danger
        : null;
    final titleStyle = tint == null ? text.bodyLarge : text.bodyLarge?.copyWith(color: tint);
    final secondary = text.bodyMedium?.copyWith(color: palette.onSurfaceVariant);
    final statusStyle = secondary?.copyWith(
      color: unavailable != null
          ? palette.onSurfaceVariant.withValues(alpha: .42)
          : statusWarning
          ? palette.attentionText
          : palette.onSurfaceVariant,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    Widget labels([Widget? below]) => Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: CampusGap.hairline,
      children: [
        BalancedText(title, style: titleStyle),
        if (detail != null)
          _description(detail, subtitleWarning && unavailable == null
              ? secondary?.copyWith(color: palette.attentionText) : secondary),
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
                CampusIcon(icon!, size: _iconSize, color: tint ?? palette.primary),
                const SizedBox(width: CampusGap.medium),
              ],
              Expanded(child: content()),
              if (busy || trailing != null || (!disabled && !destructive && onTap != null)) ...[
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
