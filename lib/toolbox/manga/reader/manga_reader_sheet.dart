import 'package:flutter/widgets.dart';

import 'package:superxd/theme/campus_smart_reach.dart' show CampusPrivacyGuard;
import 'package:superxd/theme/native_glass.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_controller.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_layout.dart';

/// 底部弹层由根导航器托管，已在阅读路由的防窥和指针取消范围之外。
/// 原生窗口和事件订阅由嵌套守卫共用，弹层退场前仍保护其内容。
class MangaReaderSheet extends StatelessWidget {
  const MangaReaderSheet({super.key, required this.controller, required this.child});

  final MangaReaderController controller;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final hinge = mangaReaderHinge(media);
    // 单章目录可短于系统防窥提示。只为启用防窥的弹层预留图标、文字和解除按钮的空间。
    final guarded = controller.requiresPrivacy && campusOhos
        ? CampusPrivacyGuard(
            child: ConstrainedBox(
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
