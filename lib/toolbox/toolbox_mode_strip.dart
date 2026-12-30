import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_typesetting.dart';

/// 顶栏下的模式条。正文位置始终固定在同一子树，切换模式不卸载列表。
/// 关闭确认和撤销由宿主处理，未提供设置入口时标签只读。
class ToolboxModeStrip extends StatelessWidget {
  const ToolboxModeStrip({
    super.key,
    required this.child,
    required this.incognito,
    required this.downloadedOnly,
    required this.onCloseIncognito,
    required this.onCloseDownloaded,
    this.onOpenIncognito,
    this.onOpenDownloaded,
    this.closingIncognito = false,
    this.closingDownloaded = false,
    this.keyPrefix = 'toolbox-mode',
  });

  final Widget child;
  final bool incognito;
  final bool downloadedOnly;
  final VoidCallback onCloseIncognito;
  final VoidCallback onCloseDownloaded;
  final VoidCallback? onOpenIncognito;
  final VoidCallback? onOpenDownloaded;
  final bool closingIncognito;
  final bool closingDownloaded;
  final String keyPrefix;

  static const _iconSize = 16.0;
  bool get _busy => closingIncognito || closingDownloaded;

  Widget _pill(BuildContext context, TextStyle style, String title, {
    required bool incognito,
    required bool followed,
  }) {
    final palette = CampusPalette.of(context);
    final open = incognito ? onOpenIncognito : onOpenDownloaded;
    final close = incognito ? onCloseIncognito : onCloseDownloaded;
    final closing = incognito ? closingIncognito : closingDownloaded;
    final color = incognito ? palette.attentionText : palette.accentText;
    final label = incognito ? '无痕模式' : '仅限已下载';
    // 仅底色让出胶囊间距和末端留白，正文与关闭按钮始终各占一格。
    final extra = followed ? CampusGap.small : CampusGap.large;
    return Stack(
      children: [
        PositionedDirectional(
          start: 0, end: extra, top: CampusGap.small, bottom: CampusGap.small,
          child: DecoratedBox(
            key: ValueKey('$keyPrefix-$label'),
            decoration: ShapeDecoration(
              shape: const StadiumBorder(),
              color: incognito ? palette.attention.withValues(alpha: .14) : palette.selectedFill,
            ),
          ),
        ),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Semantics(
              button: open != null,
              child: InkWell(
                customBorder: const StadiumBorder(),
                onTap: _busy ? null : open,
                child: Container(
                  height: kMinInteractiveDimension,
                  constraints: const BoxConstraints(minWidth: kMinInteractiveDimension),
                  padding: const EdgeInsetsDirectional.only(start: CampusGap.medium),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    spacing: CampusGap.tight,
                    children: [
                      CampusIcon(incognito ? CampusIcons.hatGlasses : CampusIcons.download, size: _iconSize, color: color),
                      Text(title, style: style, semanticsLabel: label, maxLines: 1),
                    ],
                  ),
                ),
              ),
            ),
            SizedBox.square(
              dimension: kMinInteractiveDimension,
              child: IconButton(
                tooltip: '关闭$label',
                padding: EdgeInsetsDirectional.only(end: followed ? CampusGap.small : CampusGap.section),
                onPressed: _busy ? null : close,
                icon: closing
                    ? CampusLoader(size: _iconSize, color: color, delay: Duration.zero)
                    : CampusIcon(CampusIcons.close, size: _iconSize, color: color),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _modes() => SafeArea(
    top: false, bottom: false,
    child: MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.3,
      child: LayoutBuilder(
        builder: (context, bounds) {
          final style = Theme.of(context).textTheme.bodyMedium!.copyWith(color: CampusPalette.of(context).onSurface);
          final both = incognito && downloadedOnly;
          double width(String title) {
            final body = CampusGap.medium + _iconSize + CampusGap.tight + campusTextWidth(context, title, style: style);
            return math.max(body, kMinInteractiveDimension) + kMinInteractiveDimension;
          }
          double total(String title) => CampusGap.large +
              (incognito ? width(title) : 0) + (downloadedOnly ? width('仅限已下载') : 0);
          final name = both && total('无痕模式') > bounds.maxWidth ? '无痕' : '无痕模式';
          final row = Padding(
            padding: const EdgeInsetsDirectional.only(start: CampusGap.large),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (incognito) _pill(context, style, name, incognito: true, followed: both),
                if (downloadedOnly) _pill(context, style, '仅限已下载', incognito: false, followed: false),
              ],
            ),
          );
          return total(name) > bounds.maxWidth
              ? SingleChildScrollView(scrollDirection: Axis.horizontal, child: row)
              : Align(alignment: AlignmentDirectional.centerStart, heightFactor: 1, child: row);
        },
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final modes = incognito || downloadedOnly ? _modes() : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (MediaQuery.disableAnimationsOf(context))
          modes ?? const SizedBox.shrink()
        else
          AnimatedSwitcher(
            duration: const Duration(milliseconds: 200),
            transitionBuilder: (child, animation) => SizeTransition(
              sizeFactor: animation, alignment: Alignment.topCenter, child: child,
            ),
            layoutBuilder: (current, previous) => Stack(
              children: [
                for (final old in previous)
                  ExcludeSemantics(child: ExcludeFocus(child: IgnorePointer(child: old))),
                ?current,
              ],
            ),
            child: modes,
          ),
        Expanded(child: child),
      ],
    );
  }
}
