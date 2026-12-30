import 'dart:math' as math;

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
    this.enableIMEPersonalizedLearning = true,
    this.handleBack = true,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final String hint;
  final VoidCallback onExit;
  final ValueChanged<String>? onSubmitted;
  final bool enableIMEPersonalizedLearning;
  /// 外壳统一处理系统返回时设为 false，顶栏关闭按钮仍可退出搜索。
  final bool handleBack;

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
                        child: CampusIcon(
                          CampusIcons.hatGlasses,
                          size: 18,
                          color: CampusPalette.of(context).attentionText,
                          semanticLabel: '无痕模式已开启',
                        ),
                      ),
                  ],
                ),
              ),
              // [人工决策-2026-12-24 21:14:28] 顶栏保留 48 的触区，44 的圆钮与胶囊在其中居中。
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
                          child: Center(widthFactor: 1, heightFactor: 1, child: action),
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
      canPop: !active || !search.handleBack,
      onPopInvokedWithResult: (didPop, _) {
        if (active && search.handleBack && !didPop) search._exit();
      },
      child: CampusSearchField(
        controller: search.controller,
        focusNode: search.focusNode,
        hint: search.hint,
        onSubmitted: search.onSubmitted,
        enableIMEPersonalizedLearning: search.enableIMEPersonalizedLearning,
      ),
    );
  }
}

/// 以顶栏扣除无痕图标、操作区和胶囊内边距后的实际余宽决定标题。
class CampusModeTitle extends StatelessWidget {
  const CampusModeTitle({
    super.key,
    required this.label,
    required this.compactLabel,
    required this.onTap,
    this.alternateLabel,
    this.child,
  });

  final String label;
  final String compactLabel;
  final String? alternateLabel;
  final VoidCallback? onTap;
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.3,
      child: CampusChrome(
        child: FilledButton(
          onPressed: onTap,
          style: FilledButton.styleFrom(
            minimumSize: const Size(kMinInteractiveDimension, 44),
            padding: EdgeInsets.zero,
            visualDensity: VisualDensity.standard,
            tapTargetSize: MaterialTapTargetSize.padded,
          ),
          child: Semantics(
            label: '$label，切换',
            excludeSemantics: true,
            child: LayoutBuilder(
              builder: (context, box) {
                const arrow = 18.0;
                const spacing = CampusGap.tight;
                final available = box.maxWidth - arrow - spacing;
                // 小屏同时显示三个操作和无痕图标时，优先保留短标题的完整字形。
                final compactWidth = campusTextWidth(context, compactLabel, style: text.titleLarge).ceilToDouble();
                final style = compactWidth <= available ? text.titleLarge : text.titleMedium;
                // 两种模式按较长的名称留出同样宽度，切换时胶囊外缘保持不动。
                final labelWidth = math
                    .max(
                      campusTextWidth(context, label, style: style),
                      alternateLabel == null ? 0.0 : campusTextWidth(context, alternateLabel!, style: style),
                    )
                    .ceilToDouble();
                final full = labelWidth <= available - CampusGap.medium * 2;
                final display = full ? label : compactLabel;
                return SizedBox(
                  width: (full ? labelWidth : compactWidth) + CampusGap.medium * 2 + arrow + spacing,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    spacing: spacing,
                    children: [
                      Flexible(
                        child: child ?? Text(display, style: style, maxLines: 1, overflow: TextOverflow.ellipsis),
                      ),
                      const CampusIcon(CampusIcons.expand, size: arrow),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
