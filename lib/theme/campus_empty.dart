import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/dot_separated_text.dart';

/// 搜索、筛选或分栏暂时没有内容时的圆形图标空态。
class CampusActivityEmpty extends StatelessWidget {
  const CampusActivityEmpty({super.key, required this.icon, required this.title, this.subtitle, this.action});

  final IconData icon;
  final String title;
  final String? subtitle;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    return _empty(
      context,
      title: title,
      subtitle: subtitle,
      action: action,
      illustration: ExcludeSemantics(
        child: Container(
          width: 64,
          height: 64,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: palette.primary.withValues(alpha: .10),
            border: Border.all(color: palette.outlineSubtle),
          ),
          child: Center(child: CampusIcon(icon, size: 28, color: palette.primary)),
        ),
      ),
    );
  }
}

/// 整页为空时的扇形插画。多个入口可在 [action] 放一组 [CampusActionCard]。
class CampusIllustratedEmpty extends StatelessWidget {
  const CampusIllustratedEmpty({super.key, required this.icon, required this.title, this.subtitle, this.action});

  final IconData icon;
  final String title;
  final String? subtitle;
  final Widget? action;

  @override
  Widget build(BuildContext context) => _empty(
    context,
    title: title,
    subtitle: subtitle,
    action: action,
    illustration: illustration(icon: icon),
  );

  /// 需要自排操作区的页面可以单独复用插画。
  static Widget illustration({required IconData icon}) => Builder(
    builder: (context) {
      final palette = CampusPalette.of(context);
      Widget leaf(Color color, {bool center = false}) => Container(
        width: 72,
        height: 108,
        decoration: BoxDecoration(
          color: color,
          border: center ? Border.all(color: palette.outlineSubtle) : null,
          borderRadius: BorderRadius.circular(10),
        ),
        child: center ? CampusIcon(icon, size: 28, color: palette.onSurfaceVariant) : null,
      );

      return ExcludeSemantics(
        child: SizedBox(
          width: 168,
          height: 132,
          child: Stack(
            alignment: Alignment.center,
            children: [
              for (final sign in [-1, 1])
                Transform.translate(
                  offset: Offset(38.0 * sign, CampusGap.tight),
                  child: Transform.rotate(
                    angle: sign * math.pi / 18,
                    child: leaf(Color.lerp(palette.surface, sign < 0 ? palette.fogSage : palette.fogChampagne, .55)!),
                  ),
                ),
              leaf(palette.surface, center: true),
            ],
          ),
        ),
      );
    },
  );
}

Widget _empty(
  BuildContext context, {
  required Widget illustration,
  required String title,
  required String? subtitle,
  required Widget? action,
}) {
  final text = Theme.of(context).textTheme;
  final detail = text.bodyMedium?.copyWith(color: CampusPalette.of(context).onSurfaceVariant);
  final content = Padding(
    padding: const EdgeInsets.all(CampusGap.large),
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 420),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          illustration,
          const SizedBox(height: CampusGap.large),
          BalancedText(title, style: text.titleMedium, textAlign: TextAlign.center),
          if (subtitle != null && subtitle.isNotEmpty) ...[
            const SizedBox(height: CampusGap.small),
            // 先按自然行数均衡，再限两行。在 BalancedText 内限制行数会让
            // 它把省略后的短行误判为已排下，连原本能放下的字也会裁掉。
            ConstrainedBox(
              constraints: BoxConstraints(maxHeight: campusTextHeight(context, '字', style: detail) * 2),
              child: ConstraintsTransformBox(
                alignment: Alignment.topCenter,
                constraintsTransform: ConstraintsTransformBox.maxHeightUnconstrained,
                clipBehavior: Clip.hardEdge,
                child: campusDottedText(
                  subtitle,
                  style: detail,
                  align: CrossAxisAlignment.center,
                  plain: (line) => BalancedText(line, style: detail, textAlign: TextAlign.center),
                ),
              ),
            ),
          ],
          if (action != null) ...[const SizedBox(height: CampusGap.section), action],
        ],
      ),
    ),
  );
  // 列表内由外层滚动，独立使用时让矮屏也能滚到最后一个入口。
  return _EmptyPosition(
    child: Scrollable.maybeOf(context, axis: Axis.vertical) == null
        ? SingleChildScrollView(primary: false, child: content)
        : content,
  );
}

// 按可用高度定位，保留 SliverFillRemaining 对内容自然高度的测量。
class _EmptyPosition extends SingleChildRenderObjectWidget {
  const _EmptyPosition({required super.child});

  @override
  RenderPositionedBox createRenderObject(BuildContext context) => _EmptyPositionBox();
}

class _EmptyPositionBox extends RenderPositionedBox {
  @override
  void alignChild() {
    final content = child!;
    final top = size.height < 420 ? 0.0 : math.max(0.0, size.height * .42 - content.size.height / 2);
    (content.parentData! as BoxParentData).offset = Offset((size.width - content.size.width) / 2, top);
  }
}

class CampusEmptyAction {
  const CampusEmptyAction({required this.icon, required this.label, required this.onTap});

  final IconData icon;
  final String label;
  final VoidCallback onTap;
}

/// 共享卡片底色，各行分别响应按压和读屏点击。
class CampusActionCard extends StatelessWidget {
  const CampusActionCard({super.key, required this.actions});

  final List<CampusEmptyAction> actions;

  @override
  Widget build(BuildContext context) {
    if (actions.isEmpty) return const SizedBox.shrink();
    final palette = CampusPalette.of(context);
    final style = Theme.of(context).textTheme.titleMedium;
    const iconSize = 28.0;
    return CampusSurface(
      padding: EdgeInsets.zero,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final (index, action) in actions.indexed) ...[
            if (index > 0)
              Divider(height: 1, indent: CampusGap.large + iconSize + CampusGap.medium, color: palette.outlineSubtle),
            Semantics(
              button: true,
              child: InkWell(
                onTap: action.onTap,
                child: Container(
                  constraints: const BoxConstraints(minHeight: 64),
                  padding: const EdgeInsets.symmetric(horizontal: CampusGap.large, vertical: CampusGap.small),
                  child: Row(
                    spacing: CampusGap.medium,
                    children: [
                      CampusIcon(action.icon, size: iconSize, color: palette.primary),
                      Expanded(child: BalancedText(action.label, style: style)),
                      CampusIcon(CampusIcons.next, size: 20, color: palette.onSurfaceVariant),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
