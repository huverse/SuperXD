import 'package:flutter/widgets.dart';

import 'package:superxd/theme/campus_smart_reach.dart' show CampusPrivacyGuard;
import 'package:superxd/theme/native_glass.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_controller.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_layout.dart';

/// CampusDialogRoute 会捕获发起位置的主题。只从画布上下文弹出单页确认与等待框。
class MangaReaderDialogScope extends InheritedTheme {
  const MangaReaderDialogScope({super.key, required this.controller, required super.child});

  final MangaReaderController controller;

  @override
  bool updateShouldNotify(MangaReaderDialogScope oldWidget) => oldWidget.controller != controller;

  @override
  Widget wrap(BuildContext context, Widget child) =>
      MangaReaderSheet._dialog(controller: controller, child: child);
}

/// 根导航器上的弹层已在阅读路由的防窥和指针取消范围之外。
/// 原生窗口和事件订阅由嵌套守卫共用，弹层退场前仍保护其内容。
class MangaReaderSheet extends StatelessWidget {
  const MangaReaderSheet({super.key, required this.controller, required this.child}) : _dialog = false;

  const MangaReaderSheet._dialog({required this.controller, required this.child}) : _dialog = true;

  final bool _dialog;
  final MangaReaderController controller;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (controller.expired) return _dismiss(context);
    return ListenableBuilder(
      listenable: controller,
      builder: (context, panel) => controller.expired ? _dismiss(context) : panel!,
      child: _panel(context),
    );
  }

  Widget _dismiss(BuildContext context) {
    final route = ModalRoute.of(context);
    if (route != null && route.isCurrent) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (route.isCurrent) route.navigator?.pop();
      });
    }
    return const SizedBox.shrink();
  }

  Widget _panel(BuildContext context) {
    final media = MediaQuery.of(context);
    final hinge = mangaReaderHinge(media);
    // 单章目录可短于系统防窥提示。只为启用防窥的弹层预留图标、文字和解除按钮的空间。
    final guarded = controller.requiresPrivacy && campusOhos
        ? CampusPrivacyGuard(
            child: _dialog
                ? child
                : ConstrainedBox(
                    constraints: BoxConstraints(minHeight: 112 + media.textScaler.scale(16) * 2),
                    child: Align(alignment: Alignment.bottomCenter, heightFactor: 1, child: child),
                  ),
          )
        : child;
    // 系统底部弹层已按有宽度的铰链分屏，但铺平后的零宽折痕仍可能留在弹层内。
    return LayoutBuilder(builder: (context, bounds) {
      final view = View.of(context);
      final safe = EdgeInsets.fromViewPadding(view.padding, view.devicePixelRatio);
      final margin = safe.left + (media.size.width - safe.horizontal - bounds.maxWidth) / 2;
      final local = hinge?.translate(-margin, 0);
      final crosses = local != null && local.left > 0 && local.right < bounds.maxWidth;
      final pane = mangaReaderPane(bounds.biggest, crosses ? local : null);
      return Padding(
        padding: EdgeInsets.only(left: pane.left, right: bounds.maxWidth - pane.right),
        child: guarded,
      );
    });
  }
}
