import 'package:flutter/material.dart';

import 'package:superxd/theme/campus_glass_surface.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_search_field.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/glass_panel.dart';

/// 搜索期间由页面持有输入与焦点，筛选及防抖也由页面负责。
final class CampusBarSearch {
  const CampusBarSearch({
    required this.controller,
    required this.focusNode,
    required this.hint,
    required this.onExit,
    this.onSubmitted,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final String hint;
  final VoidCallback onExit;
  final ValueChanged<String>? onSubmitted;

  void _exit() {
    focusNode.unfocus();
    controller.clear();
    onExit();
  }
}

/// 普通标题传 Text，模式入口传 CampusModeTitle。多选时由上层提供关闭回调。
class CampusModuleBar extends StatelessWidget implements PreferredSizeWidget {
  const CampusModuleBar({
    super.key,
    required this.title,
    this.onBack,
    this.closing = false,
    this.incognito = false,
    this.search,
    this.actions = const [],
  });

  final Widget title;
  final VoidCallback? onBack;
  final bool closing;
  final bool incognito;
  final CampusBarSearch? search;
  final List<Widget> actions;

  @override
  Size get preferredSize => const Size.fromHeight(kToolbarHeight);

  @override
  Widget build(BuildContext context) {
    final searching = search != null;
    final close = closing || searching;
    return AppBar(
      centerTitle: false,
      titleSpacing: 0,
      automaticallyImplyActions: false,
      excludeHeaderSemantics: true,
      leadingWidth: closing && !searching ? kMinInteractiveDimension : null,
      leading: IconButton(
        style: const ButtonStyle(tapTargetSize: MaterialTapTargetSize.padded),
        tooltip: searching
            ? '退出搜索'
            : closing
            ? '关闭'
            : '返回',
        onPressed: search?._exit ?? onBack ?? () => Navigator.maybePop(context),
        icon: CampusIcon(close ? CampusIcons.close : CampusIcons.back),
      ),
      title: Padding(
        padding: const EdgeInsetsDirectional.only(end: CampusGap.medium),
        child: LayoutBuilder(builder: _buildContents),
      ),
    );
  }

  Widget _buildContents(BuildContext context, BoxConstraints box) {
    final input = search;
    final visible = input == null;
    final instant = MediaQuery.disableAnimationsOf(context);
    final normal = IgnorePointer(
      ignoring: !visible,
      child: ExcludeFocus(
        excluding: !visible,
        child: ExcludeSemantics(
          excluding: !visible,
          child: Row(
            spacing: CampusGap.tight,
            children: [
              Expanded(
                child: Row(
                  spacing: CampusGap.tight,
                  children: [
                    Flexible(
                      child: title is Text
                          ? CampusGlassPresence.content(
                              visible: visible,
                              child: Semantics(header: true, child: title),
                            )
                          : CampusGlassPresence(visible: visible, child: title),
                    ),
                    if (incognito)
                      CampusGlassPresence.content(
                        visible: visible,
                        child: Semantics(
                          label: '无痕模式已开启',
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              color: CampusPalette.of(context).attentionText,
                              shape: BoxShape.circle,
                            ),
                            child: const SizedBox.square(dimension: CampusGap.small),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              if (actions.isNotEmpty)
                CampusGlassPresence(
                  visible: visible,
                  child: Row(
                    spacing: CampusGap.tight,
                    children: [
                      for (final action in actions)
                        ConstrainedBox(
                          constraints: const BoxConstraints(
                            minWidth: kMinInteractiveDimension,
                            minHeight: kMinInteractiveDimension,
                          ),
                          child: action,
                        ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
    // 材质自行淡出，不能给玻璃按钮外包透明度。退出时即使展开被中断，也要在同一帧恢复整行。
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: visible ? 0 : 1),
      duration: visible || instant ? Duration.zero : const Duration(milliseconds: 200),
      curve: Curves.easeOutCubic,
      child: input == null ? null : _SearchField(key: ObjectKey(input.focusNode), search: input),
      builder: (context, t, field) => Stack(
        alignment: AlignmentDirectional.centerEnd,
        children: [
          if (visible || (!instant && t < 1)) normal,
          if (field != null)
            SizedBox(
              width: instant ? box.maxWidth : kMinInteractiveDimension + (box.maxWidth - kMinInteractiveDimension) * t,
              child: field,
            ),
        ],
      ),
    );
  }
}

class _SearchField extends StatefulWidget {
  const _SearchField({super.key, required this.search});
  final CampusBarSearch search;

  @override
  State<_SearchField> createState() => _SearchFieldState();
}

class _SearchFieldState extends State<_SearchField> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && TickerMode.valuesOf(context).enabled) widget.search.focusNode.requestFocus();
    });
  }

  @override
  Widget build(BuildContext context) {
    final search = widget.search;
    // AnimatedBranches 的保活分支共享一条路由，只有当前分支可以接管返回。
    final active = TickerMode.valuesOf(context).enabled;
    return PopScope<Object?>(
      canPop: !active,
      onPopInvokedWithResult: (didPop, _) {
        if (active && !didPop) search._exit();
      },
      child: CampusSearchField(
        controller: search.controller,
        focusNode: search.focusNode,
        hint: search.hint,
        onSubmitted: search.onSubmitted,
      ),
    );
  }
}

/// 以顶栏扣除无痕点、操作区和胶囊内边距后的实际余宽决定标题。
class CampusModeTitle extends StatelessWidget {
  const CampusModeTitle({super.key, required this.label, required this.compactLabel, required this.onTap});

  final String label;
  final String compactLabel;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.titleLarge;
    return CampusChrome(
      child: FilledButton(
        onPressed: onTap,
        style: FilledButton.styleFrom(
          minimumSize: const Size(kMinInteractiveDimension, 44),
          padding: EdgeInsets.zero,
          visualDensity: VisualDensity.standard,
        ),
        child: Semantics(
          label: '$label，切换',
          excludeSemantics: true,
          child: LayoutBuilder(
            builder: (context, box) {
              const arrow = 16.0;
              const spacing = CampusGap.tight;
              final available = box.maxWidth - arrow - spacing;
              final full = campusTextWidth(context, label, style: style) <= available - CampusGap.medium * 2;
              final display = full ? label : compactLabel;
              final spare = available - campusTextWidth(context, display, style: style).ceil();
              final padding = (spare / 2).clamp(0.0, CampusGap.medium);
              return Padding(
                padding: EdgeInsets.symmetric(horizontal: padding),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: spacing,
                  children: [
                    Flexible(
                      child: Text(display, style: style, maxLines: 1, overflow: TextOverflow.ellipsis),
                    ),
                    const CampusIcon(CampusIcons.expand, size: arrow),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}
