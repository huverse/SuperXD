import 'package:flutter/material.dart';

import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_surface.dart';

// 搜索框为胶囊形，底色与描边同卡片 CampusSurface，大字号时随文字长高。
// 用占位文字不用浮动标签。空框沿用搜索图标的紧凑高度，有字时为「清空搜索」留足 48dp 触区。
class CampusSearchField extends StatefulWidget {
  const CampusSearchField({
    super.key,
    required this.controller,
    required this.hint,
    this.onSubmitted,
    this.enabled = true,
    this.focusNode,
    this.enableIMEPersonalizedLearning = true,
  });
  final TextEditingController controller;
  // 要由调用方拿焦点（侧栏进入搜索时弹键盘）时给它。
  final FocusNode? focusNode;
  final String hint;
  // 按键盘的「搜索」才搜的页面（电影院找片）给它；边打边筛的页面不给。
  final ValueChanged<String>? onSubmitted;
  final bool enabled;
  final bool enableIMEPersonalizedLearning;

  @override
  State<CampusSearchField> createState() => _CampusSearchFieldState();
}

class _CampusSearchFieldState extends State<CampusSearchField> {
  static const _compact = BoxConstraints(minWidth: 44, minHeight: 40);
  FocusNode? _ownedFocus;
  FocusNode get _focus => widget.focusNode ?? (_ownedFocus ??= FocusNode());

  @override
  void didUpdateWidget(CampusSearchField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.enableIMEPersonalizedLearning == widget.enableIMEPersonalizedLearning ||
        oldWidget.focusNode != widget.focusNode ||
        !_focus.hasPrimaryFocus) {
      return;
    }
    // 旧输入框销毁时关闭连接。焦点没有变化，新输入框不会自动收到聚焦通知。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !widget.enabled || !_focus.hasPrimaryFocus) return;
      _focus.context?.findAncestorStateOfType<EditableTextState>()?.requestKeyboard();
    });
  }

  @override
  void dispose() {
    _ownedFocus?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    final controller = widget.controller;
    final border = OutlineInputBorder(borderRadius: BorderRadius.circular(999), borderSide: BorderSide(color: palette.surfaceBorder));
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) => TextField(
        // 切换学习偏好时重建输入连接，查询内容仍由外部控制器持有。
        key: ValueKey(widget.enableIMEPersonalizedLearning),
        enableIMEPersonalizedLearning: widget.enableIMEPersonalizedLearning,
        controller: controller,
        focusNode: _focus,
        enabled: widget.enabled,
        textInputAction: TextInputAction.search,
        onSubmitted: widget.onSubmitted,
        decoration: InputDecoration(
          hintText: widget.hint,
          filled: true,
          fillColor: campusSurfaceFill(context),
          isDense: true,
          contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          prefixIcon: const CampusIcon(CampusIcons.search, size: 20),
          prefixIconConstraints: _compact,
          suffixIcon: controller.text.isEmpty ? null : IconButton(
            tooltip: '清空搜索',
            visualDensity: VisualDensity.standard,
            onPressed: widget.enabled ? controller.clear : null,
            icon: const CampusIcon(CampusIcons.close, size: 20),
          ),
          suffixIconConstraints: controller.text.isEmpty ? _compact : const BoxConstraints.tightFor(
            width: kMinInteractiveDimension,
            height: kMinInteractiveDimension,
          ),
          border: border,
          enabledBorder: border,
          focusedBorder: border.copyWith(borderSide: BorderSide(color: palette.primary)),
        ),
      ),
    );
  }
}
