import 'package:flutter/material.dart';

import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_navigation_bar.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_typesetting.dart';

/// 传给 [CampusNavigationBar.replacement]，复用导航的玻璃面板。
/// 已选数在顶栏展示，此处只向读屏提供上下文，按钮独占整排宽度。
class CampusBatchBar extends StatelessWidget {
  const CampusBatchBar({super.key, required this.count, required this.actions}) : assert(count >= 0);

  final int count;
  final List<CampusBatchButton> actions;

  @override
  Widget build(BuildContext context) {
    assert(actions.isNotEmpty && actions.length <= 5);
    return Semantics(
      container: true,
      explicitChildNodes: true,
      label: '已选 $count 项',
      child: SizedBox(
        height: CampusNavigationBar.heightOf(context),
        child: MediaQuery.withClampedTextScaling(
          maxScaleFactor: CampusNavigationBar.labelMaxScale,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [for (final action in actions) Expanded(child: action)],
          ),
        ),
      ),
    );
  }
}

/// 标签过宽时优先用 [compact]，长按和读屏始终提供完整动作 [action]。
class CampusBatchButton extends StatelessWidget {
  const CampusBatchButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.action,
    this.compact,
    this.busy = false,
    this.destructive = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final String? action;
  final String? compact;
  final bool busy;
  final bool destructive;

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    final tap = busy ? null : onTap;
    final color = tap == null
        ? palette.onSurfaceVariant
        : destructive
        ? palette.danger
        : palette.navAccent;
    final style = CampusNavigationBar.labelStyle.copyWith(
      color: tap == null || destructive ? color : palette.onSurface,
      fontWeight: FontWeight.w500,
    );
    return Semantics(
      container: true,
      excludeSemantics: true,
      button: true,
      enabled: tap != null,
      label: action ?? label,
      value: busy ? '处理中' : null,
      onTap: tap,
      child: Tooltip(
        message: action ?? label,
        child: InkWell(
          borderRadius: BorderRadius.circular(CampusGap.section),
          onTap: tap,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            spacing: CampusNavigationBar.iconLabelGap,
            children: [
              if (busy)
                const CampusLoader(size: CampusNavigationBar.iconSize)
              else
                CampusIcon(icon, size: CampusNavigationBar.iconSize, color: color),
              LayoutBuilder(
                builder: (context, box) {
                  final short = compact != null && campusTextWidth(context, label, style: style).ceil() > box.maxWidth;
                  return Text(short ? compact! : label, maxLines: 1, overflow: TextOverflow.ellipsis, style: style);
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}
