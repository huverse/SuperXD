import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_animated_list.dart';
import 'package:superxd/theme/campus_empty.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_progress_ring.dart';
import 'package:superxd/theme/campus_section_header.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/theme/native_glass.dart';

const mangaIconTarget = BoxConstraints.tightFor(width: kMinInteractiveDimension, height: kMinInteractiveDimension);

String mangaByteSize(int bytes) {
  if (bytes == 0) return '0 B';
  final (scale, unit) = switch (bytes) {
    >= 1 << 30 => (30, 'GiB'),
    >= 1 << 20 => (20, 'MiB'),
    >= 1 << 10 => (10, 'KiB'),
    _ => (0, 'B'),
  };
  final amount = (bytes / (1 << scale)).toStringAsFixed(1).replaceFirst(RegExp(r'\.0$'), '');
  return '$amount $unit';
}

Widget mangaActivityEmpty(
  BuildContext context,
  IconData icon,
  String title, {
  String? subtitle,
  Widget? action,
}) {
  final palette = CampusPalette.of(context);
  final text = Theme.of(context).textTheme;
  return Align(
    alignment: const Alignment(0, -0.16),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: CampusGap.section, vertical: CampusGap.large),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 340),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 64,
              height: 64,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: palette.primary.withValues(alpha: 0.10),
                border: Border.all(color: palette.outlineSubtle),
              ),
              child: Center(child: CampusIcon(icon, size: 28, color: palette.primary)),
            ),
            const SizedBox(height: CampusGap.large),
            BalancedText(title, style: text.titleLarge, textAlign: TextAlign.center),
            if (subtitle != null && subtitle.isNotEmpty) ...[
              const SizedBox(height: CampusGap.small),
              BalancedText(
                subtitle,
                style: text.bodyMedium?.copyWith(color: palette.onSurfaceVariant),
                textAlign: TextAlign.center,
              ),
            ],
            if (action != null) ...[
              const SizedBox(height: CampusGap.section),
              action,
            ],
          ],
        ),
      ),
    ),
  );
}

/// 五栏独占同一导航位置。迟到的退出回调只能撤回自己的批量栏。
abstract interface class MangaShellHost {
  bool get incognito;
  bool? get downloadedOnly;
  Future<bool> setIncognito(bool value);
  Future<bool> setDownloadedOnly(bool value);
  void openModeSetting({required bool incognito});
  // 拒绝离屏或已被替换的分支，调用方同步撤销选择。
  bool setReplacement(Object owner, Widget bar);
  bool ownsReplacement(Object owner);
  void clearReplacement(Object owner);
}

/// 顶栏下的固定内容区。保留正文子树，状态条展开和收起都不重建列表。
class MangaModeStrip extends StatefulWidget {
  const MangaModeStrip({super.key, required this.host, required this.child});

  final MangaShellHost? host;
  final Widget child;

  @override
  State<MangaModeStrip> createState() => _MangaModeStripState();
}

class _MangaModeStripState extends State<MangaModeStrip> {
  static const _iconSize = 16.0;
  bool? _closingIncognito;

  Future<void> _close(MangaShellHost host, {required bool incognito}) async {
    if (_closingIncognito != null || host != widget.host) return;
    setState(() => _closingIncognito = incognito);
    try {
      final confirmed = incognito ? await host.setIncognito(false) : await host.setDownloadedOnly(false);
      if (!confirmed || !incognito || !mounted || host != widget.host || ModalRoute.isCurrentOf(context) == false) return;
      showCampusToast(context, '已关闭无痕模式', action: '撤销', onAction: () {
        if (mounted && host == widget.host && !host.incognito) unawaited(host.setIncognito(true));
      });
    } finally {
      if (mounted) setState(() => _closingIncognito = null);
    }
  }

  Widget _pill(BuildContext context, MangaShellHost host, TextStyle style, String title, {
    required bool incognito,
    required bool followed,
  }) {
    final palette = CampusPalette.of(context);
    final color = incognito ? palette.attentionText : palette.accentText;
    final label = incognito ? '无痕模式' : '仅限已下载';
    // 仅底色让出胶囊间距和末端留白，正文与关闭按钮始终各占一格。
    final extra = followed ? CampusGap.small : CampusGap.large;
    return Stack(
      children: [
        PositionedDirectional(
          start: 0, end: extra, top: CampusGap.small, bottom: CampusGap.small,
          child: DecoratedBox(
            key: ValueKey('manga-mode-$label'),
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
              button: true,
              child: InkWell(
                customBorder: const StadiumBorder(),
                onTap: _closingIncognito == null ? () => host.openModeSetting(incognito: incognito) : null,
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
                onPressed: _closingIncognito == null ? () => _close(host, incognito: incognito) : null,
                icon: _closingIncognito == incognito
                    ? CampusLoader(size: _iconSize, color: color, delay: Duration.zero)
                    : CampusIcon(CampusIcons.close, size: _iconSize, color: color),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _modes(MangaShellHost host, {required bool incognito, required bool downloaded}) => SafeArea(
    top: false, bottom: false,
    child: MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.3,
      child: LayoutBuilder(
        builder: (context, bounds) {
          final style = Theme.of(context).textTheme.bodyMedium!.copyWith(color: CampusPalette.of(context).onSurface);
          final both = incognito && downloaded;
          double width(String title) {
            final body = CampusGap.medium + _iconSize + CampusGap.tight + campusTextWidth(context, title, style: style);
            return math.max(body, kMinInteractiveDimension) + kMinInteractiveDimension;
          }
          double total(String title) => CampusGap.large +
              (incognito ? width(title) : 0) + (downloaded ? width('仅限已下载') : 0);
          final name = both && total('无痕模式') > bounds.maxWidth ? '无痕' : '无痕模式';
          final row = Padding(
            padding: const EdgeInsetsDirectional.only(start: CampusGap.large),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (incognito) _pill(context, host, style, name, incognito: true, followed: both),
                if (downloaded) _pill(context, host, style, '仅限已下载', incognito: false, followed: false),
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
    final host = widget.host;
    if (host == null) return widget.child;
    final downloaded = host.downloadedOnly == true;
    final enabled = host.incognito || downloaded;
    final modes = enabled ? _modes(host, incognito: host.incognito, downloaded: downloaded) : null;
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
        Expanded(child: widget.child),
      ],
    );
  }
}

/// 编辑时 PopScope 会阻止路由跟手返回，首页和独立扩展管理页自行消费这次侧滑。
class MangaEditingSwipe extends StatefulWidget {
  const MangaEditingSwipe({super.key, required this.onBack, required this.child});

  final VoidCallback? onBack;
  final Widget child;

  @override
  State<MangaEditingSwipe> createState() => _MangaEditingSwipeState();
}

class _MangaEditingSwipeState extends State<MangaEditingSwipe> {
  double _swipe = 0;

  void _endSwipe(DragEndDetails details) {
    final velocity = details.primaryVelocity ?? 0;
    final direction = Directionality.of(context) == TextDirection.rtl ? -1 : 1;
    final width = MediaQuery.sizeOf(context).width;
    final back = velocity.abs() >= width ? velocity * direction > 0 : _swipe * direction > width / 2;
    if (back) widget.onBack?.call();
  }

  @override
  Widget build(BuildContext context) {
    final enabled = campusIos && widget.onBack != null;
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      excludeFromSemantics: true,
      onHorizontalDragStart: enabled ? (_) => _swipe = 0 : null,
      onHorizontalDragUpdate: enabled ? (details) => _swipe += details.primaryDelta! : null,
      onHorizontalDragEnd: enabled ? _endSwipe : null,
      child: widget.child,
    );
  }
}

AppBar mangaAppBar(
  BuildContext context,
  String title, {
  required VoidCallback onBack,
  required bool incognito,
  bool showIncognitoIcon = true,
  List<Widget> actions = const [],
  bool closing = false,
  String? compactTitle,
  int count = 0,
}) {
  final palette = CampusPalette.of(context);
  final text = Theme.of(context).textTheme;
  return AppBar(
    centerTitle: false,
    titleSpacing: 0,
    leadingWidth: closing ? kMinInteractiveDimension : null,
    leading: IconButton(
      tooltip: closing ? '关闭' : '返回',
      onPressed: onBack,
      icon: CampusIcon(closing ? CampusIcons.close : CampusIcons.back),
    ),
    title: Row(
      spacing: CampusGap.tight + CampusGap.hairline,
      children: [
        if (compactTitle != null)
          Flexible(
            child: LayoutBuilder(
              builder: (context, box) {
                // 在 AppBar 限制字号、扣除操作和无痕图标后量实际剩余宽度。
                final style = text.titleLarge;
                if (campusTextWidth(context, title, style: style) <= box.maxWidth) {
                  return Text(title, style: style, maxLines: 1);
                }
                return Semantics(
                  label: title,
                  excludeSemantics: true,
                  child: Text(compactTitle, style: style, maxLines: 1),
                );
              },
            ),
          )
        else if (closing)
          Flexible(child: Text(title, style: text.titleLarge, maxLines: 1, overflow: TextOverflow.ellipsis))
        else
          Text(title, style: text.titleLarge, maxLines: 1),
        if (incognito && showIncognitoIcon)
          CampusIcon(CampusIcons.hatGlasses, size: 18, color: palette.attentionText, semanticLabel: '无痕模式已开启'),
        if (count > 0)
          Flexible(
            child: Text('$count', maxLines: 1, overflow: TextOverflow.ellipsis, style: text.bodyMedium),
          ),
      ],
    ),
    actions: [
      for (final (index, action) in actions.indexed) ...[
        if (index > 0) const SizedBox(width: CampusGap.tight),
        SizedBox.square(dimension: kMinInteractiveDimension, child: Center(child: action)),
      ],
      if (actions.isNotEmpty) const SizedBox(width: CampusGap.medium),
    ],
  );
}

class MangaDateHeader extends StatelessWidget {
  const MangaDateHeader(this.label, {super.key});
  final String label;

  @override
  Widget build(BuildContext context) => CampusSectionHeader(title: label);
}

class MangaSettingRow extends StatelessWidget {
  const MangaSettingRow({
    super.key,
    required this.icon,
    this.leading,
    required this.label,
    this.summary,
    this.wrapSummary = false,
    this.subtitle,
    this.subtitleMaxLines,
    this.attention = false,
    this.onTap,
    this.trailing,
  });

  final IconData icon;
  final Widget? leading;
  final String label;
  final String? summary;
  final bool wrapSummary;
  final String? subtitle;
  final int? subtitleMaxLines;
  final bool attention;
  final VoidCallback? onTap;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    final text = Theme.of(context).textTheme;
    final name = BalancedText(label, style: text.bodyLarge);
    final status = summary;
    final detail = text.bodyMedium?.copyWith(color: attention ? palette.attentionText : palette.onSurfaceVariant);
    final content = subtitle == null
        ? name
        : Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: CampusGap.hairline,
            children: [
              name,
              if (subtitleMaxLines == null)
                campusDottedText(subtitle!, style: detail, plain: (line) => BalancedText(line, style: detail))
              else
                Text(subtitle!, style: detail, maxLines: subtitleMaxLines, overflow: TextOverflow.ellipsis),
            ],
          );
    return Semantics(
      container: wrapSummary,
      button: onTap == null ? null : true,
      child: InkWell(
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(minHeight: 56),
          padding: EdgeInsets.symmetric(
            horizontal: CampusGap.large,
            vertical: subtitle == null && !wrapSummary ? CampusGap.tight : CampusGap.small,
          ),
          child: LayoutBuilder(
            builder: (context, box) {
              final trailingReserve = (trailing != null || onTap != null) ? 20.0 + CampusGap.tight : 0.0;
              final available = math.max(0.0, box.maxWidth - 24.0 - CampusGap.medium - trailingReserve - CampusGap.small);
              final remaining = available - campusTextWidth(context, label, style: text.bodyLarge);
              final maxStatus = subtitle == null
                  ? math.max(remaining, math.min(68.0, available / 2))
                  : math.max(68.0, math.min(available * 0.42, 148.0));
              // 目录路径与子目录列表必须完整可读。和标签同排放不下时，改在下一行显示。
              final stacked = wrapSummary && status != null &&
                  (subtitle != null || campusTextWidth(context, status, style: detail) > remaining);
              return Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  leading ?? CampusIcon(icon, color: palette.primary),
                  const SizedBox(width: CampusGap.medium),
                  Expanded(
                    child: stacked
                        ? Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            spacing: CampusGap.hairline,
                            children: [
                              content,
                              campusDottedText(status, style: detail, plain: (line) => Text(line, style: detail)),
                            ],
                          )
                        : content,
                  ),
                  if (status != null && !stacked) ...[
                    const SizedBox(width: CampusGap.small),
                    ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: maxStatus),
                      child: Text(
                        status,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.end,
                        style: detail,
                      ),
                    ),
                  ],
                  if (trailing != null || onTap != null) ...[
                    const SizedBox(width: CampusGap.tight),
                    trailing ?? CampusIcon(CampusIcons.next, size: 20, color: palette.onSurfaceVariant),
                  ],
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

class MangaProgressRing extends StatelessWidget {
  const MangaProgressRing({super.key, required this.progress, required this.child});
  final double progress;
  final Widget child;

  @override
  Widget build(BuildContext context) => Semantics(
    value: CampusProgressRing.valueLabel(progress),
    child: CampusProgressRing(size: 32, progress: progress, child: child),
  );
}

/// 分类栏自身可横滚。浏览的三个等宽标签才把横拖交给正文。
class MangaTabs extends StatelessWidget {
  const MangaTabs({
    super.key,
    required this.labels,
    required this.selected,
    required this.onSelected,
    this.equal = false,
    this.progress,
    this.counts,
  }) : assert(counts == null || counts.length == labels.length);

  final List<String> labels;
  final int selected;
  final ValueChanged<int> onSelected;
  final bool equal;
  final PageController? progress;
  final List<int>? counts;

  @override
  Widget build(BuildContext context) => equal
      ? _tabs(context)
      : MediaQuery.withClampedTextScaling(maxScaleFactor: 1.3, child: Builder(builder: _tabs));

  Widget _tabs(BuildContext context) {
    final palette = CampusPalette.of(context);
    final idle = Theme.of(context).textTheme.bodyMedium!;
    final active = idle.copyWith(
      color: equal && progress == null ? palette.onSurface : palette.primary,
      fontWeight: FontWeight.w600,
    );
    final digits = idle.copyWith(fontFeatures: const [FontFeature.tabularFigures()]);
    final height = equal
        ? math.max(kMinInteractiveDimension, campusTextHeight(context, '字', style: active) + CampusGap.large)
        : kMinInteractiveDimension + math.max(0.0, campusLineGrowth(context, style: active));
    final duration = MediaQuery.disableAnimationsOf(context) ? Duration.zero : const Duration(milliseconds: 260);
    final names = [
      for (final label in labels)
        label.characters.length > 12 ? '${label.characters.take(11)}…' : label,
    ];
    return SizedBox(
      height: height,
      child: LayoutBuilder(
        builder: (context, bounds) {
          // 数量单独测量，不占用分类名的截断额度。先累计槽宽，跟手时只需取相邻两个中心。
          final slots = <double>[];
          final widths = <double>[];
          final centers = <double>[];
          var offset = 0.0;
          for (var i = 0; i < names.length; i++) {
            final count = counts?[i] ?? 0;
            final name = campusTextWidth(context, names[i], style: active);
            final number = count > 0 ? CampusGap.tight + campusTextWidth(context, '$count', style: digits) : 0.0;
            final width = name + number;
            final slot = equal
                ? bounds.maxWidth / names.length
                : math.max(
                    kMinInteractiveDimension,
                    math.min(bounds.maxWidth - 2 * CampusGap.tight, width + CampusGap.section),
                  );
            slots.add(slot);
            widths.add(math.min(width, equal ? slot : slot - CampusGap.section));
            centers.add(offset + slot / 2);
            offset += slot;
          }
          final indicator = IgnorePointer(
            key: const ValueKey('manga-tabs-indicator'),
            child: DecoratedBox(
              decoration: ShapeDecoration(color: palette.accentText, shape: const StadiumBorder()),
            ),
          );
          Widget followPage(Widget Function(double) build) {
            final pages = progress;
            if (pages == null) return build(selected.toDouble());
            return ListenableBuilder(listenable: pages, builder: (_, _) => build(_tabProgress(pages, names.length)));
          }

          Widget label(int i) {
            Widget nameWith(TextStyle style) => Text(
              names[i],
              semanticsLabel: labels[i],
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: style,
            );
            final resting = nameWith(idle);
            final name = followPage((page) {
              final distance = (i - page).abs();
              if (distance >= 1) return resting;
              return nameWith(distance == 0 ? active : TextStyle.lerp(idle, active, 1 - distance)!);
            });
            final count = counts?[i] ?? 0;
            if (count <= 0) return name;
            return Row(
              mainAxisSize: MainAxisSize.min,
              spacing: CampusGap.tight,
              children: [
                Flexible(child: name),
                Text('$count', style: digits, maxLines: 1, semanticsLabel: '$count本'),
              ],
            );
          }

          final child = Stack(
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var i = 0; i < names.length; i++)
                    SizedBox(
                      width: slots[i],
                      height: height,
                      child: Semantics(
                        selected: selected == i,
                        button: true,
                        child: InkWell(
                          enableFeedback: false,
                          borderRadius: BorderRadius.circular(CampusGap.medium),
                          onTap: () => onSelected(i),
                          child: Padding(
                            padding: EdgeInsets.only(
                              left: equal ? 0 : CampusGap.medium,
                              right: equal ? 0 : CampusGap.medium,
                              bottom: CampusGap.medium,
                            ),
                            child: Center(child: label(i)),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              followPage((page) {
                final from = page.floor();
                final to = page.ceil();
                final line = widths[from] + (widths[to] - widths[from]) * (page - from);
                final center = centers[from] + (centers[to] - centers[from]) * (page - from);
                if (progress != null) {
                  return Positioned.directional(
                    textDirection: Directionality.of(context),
                    start: center - line / 2,
                    width: line,
                    bottom: CampusGap.medium,
                    height: 3,
                    child: indicator,
                  );
                }
                return AnimatedPositionedDirectional(
                  duration: duration,
                  curve: Curves.easeOutCubic,
                  start: center - line / 2,
                  width: line,
                  bottom: CampusGap.medium,
                  height: equal ? CampusGap.hairline : 3,
                  child: indicator,
                );
              }),
            ],
          );
          if (!equal) {
            return _CategoryTabs(
              selected: selected,
              center: centers[selected] + CampusGap.tight,
              viewport: bounds.maxWidth,
              duration: duration,
              child: child,
            );
          }
          if (progress case final pages?) {
            return _PageTabs(
              pages: pages, count: names.length, width: bounds.maxWidth, onSelected: onSelected, child: child,
            );
          }
          return child;
        },
      ),
    );
  }
}

class _CategoryTabs extends StatefulWidget {
  const _CategoryTabs({
    required this.selected,
    required this.center,
    required this.viewport,
    required this.duration,
    required this.child,
  });
  final int selected;
  final double center;
  final double viewport;
  final Duration duration;
  final Widget child;

  @override
  State<_CategoryTabs> createState() => _CategoryTabsState();
}

class _CategoryTabsState extends State<_CategoryTabs> {
  final _scroll = ScrollController(keepScrollOffset: false);

  @override
  void initState() {
    super.initState();
    _showSelected(animate: false);
  }

  @override
  void didUpdateWidget(_CategoryTabs oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selected != widget.selected ||
        oldWidget.center != widget.center ||
        oldWidget.viewport != widget.viewport) {
      _showSelected(animate: oldWidget.selected != widget.selected);
    }
  }

  void _showSelected({required bool animate}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final position = _scroll.position;
      if (!position.hasContentDimensions) return;
      final target = (widget.center - position.viewportDimension / 2).clamp(0.0, position.maxScrollExtent);
      if (animate && widget.duration != Duration.zero) {
        unawaited(_scroll.animateTo(target, duration: widget.duration, curve: Curves.easeOutCubic));
      } else {
        _scroll.jumpTo(target);
      }
    });
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    controller: _scroll,
    scrollDirection: Axis.horizontal,
    padding: const EdgeInsets.symmetric(horizontal: CampusGap.tight),
    child: Material(type: MaterialType.transparency, textStyle: DefaultTextStyle.of(context).style, child: widget.child),
  );
}

double _tabProgress(PageController pages, int count) {
  final current = pages.hasClients && pages.position.hasContentDimensions ? pages.page : null;
  return (current ?? pages.initialPage.toDouble()).clamp(0.0, count - 1.0);
}

class _PageTabs extends StatefulWidget {
  const _PageTabs({
    required this.pages,
    required this.count,
    required this.width,
    required this.onSelected,
    required this.child,
  });
  final PageController pages;
  final int count;
  final double width;
  final ValueChanged<int> onSelected;
  final Widget child;

  @override
  State<_PageTabs> createState() => _PageTabsState();
}

class _PageTabsState extends State<_PageTabs> {
  Drag? _drag;
  int _origin = 0;

  // IgnorePointer 只拦截新指针。另一指进入多选后，已按住分栏的手指也要遵守正文禁拖态。
  bool get _canDrag {
    if (!widget.pages.hasClients) return false;
    final position = widget.pages.position;
    return position.hasContentDimensions && position.physics.shouldAcceptUserOffset(position);
  }

  double get _page => _tabProgress(widget.pages, widget.count);

  void _start(DragStartDetails details) {
    if (!_canDrag) return;
    _origin = _page.round();
    _drag = widget.pages.position.drag(details, () => _drag = null);
  }

  // 手指在分栏上移动一格，对应正文反向拖动一页。两处共用同一段拖动和松手吸附。
  void _move(DragUpdateDetails details) {
    final drag = _drag;
    if (drag == null) return;
    if (!_canDrag || widget.width <= 0) {
      drag.cancel();
      return;
    }
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final x = rtl ? widget.width - details.localPosition.dx : details.localPosition.dx;
    final target = (x * widget.count / widget.width - .5).clamp(0.0, widget.count - 1.0);
    final before = _page;
    final delta = (before - target) * widget.pages.position.viewportDimension * (rtl ? -1 : 1);
    drag.update(DragUpdateDetails(
      globalPosition: details.globalPosition, delta: Offset(delta, 0), primaryDelta: delta,
    ));
    if (before.round() != _page.round()) {
      unawaited(HapticFeedback.selectionClick().catchError((Object error, StackTrace stack) {
        campusLog('[Manga] action=tabHaptic errorType=${error.runtimeType}\n$stack');
      }));
    }
  }

  void _finish({bool cancelled = false}) {
    final drag = _drag;
    if (drag == null) return;
    drag.end(DragEndDetails(primaryVelocity: 0));
    if (cancelled) widget.onSelected(_origin);
  }

  @override
  Widget build(BuildContext context) => Listener(
    // 横拖已赢得手势后，即使系统取消也会收到 dragEnd。提前恢复起始页。
    onPointerCancel: (_) => _finish(cancelled: true),
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      excludeFromSemantics: true,
      dragStartBehavior: DragStartBehavior.down,
      onHorizontalDragStart: _start,
      onHorizontalDragUpdate: _move,
      onHorizontalDragCancel: () => _finish(cancelled: true),
      onHorizontalDragEnd: (_) => _finish(),
      child: widget.child,
    ),
  );
}

class MangaLibraryEmpty extends StatelessWidget {
  const MangaLibraryEmpty({super.key, required this.onImport, required this.onBrowse});
  final VoidCallback onImport;
  final VoidCallback onBrowse;

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    final text = Theme.of(context).textTheme;
    Widget action(IconData icon, String label, String summary, VoidCallback onTap) => CampusSurface(
      onTap: onTap,
      padding: const EdgeInsets.symmetric(horizontal: CampusGap.large, vertical: CampusGap.small),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 56),
        child: Row(
          spacing: CampusGap.medium,
          children: [
            CampusIcon(icon, size: 28, color: palette.primary),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(label, style: text.titleMedium),
                  BalancedText(summary, style: text.bodyMedium),
                ],
              ),
            ),
            CampusIcon(CampusIcons.next, size: 20, color: palette.onSurfaceVariant),
          ],
        ),
      ),
    );

    final local = action(CampusIcons.folder, '导入本地漫画', 'CBZ、ZIP、EPUB 或图片', onImport);
    final browse = action(CampusIcons.compass, '接入图源', '自托管服务或扩展', onBrowse);
    return CampusActivityEmpty(
      icon: CampusIcons.manga,
      title: '书架还是空的',
      action: MediaQuery.sizeOf(context).width >= 600
          ? IntrinsicHeight(
              child: Row(
                spacing: CampusGap.medium,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [Expanded(child: local), Expanded(child: browse)],
              ),
            )
          : Column(spacing: CampusGap.medium, children: [local, browse]),
    );
  }
}

/// 三个浏览子栏共用按需构建的分组卡片。
class MangaBrowseSection<T> extends StatelessWidget {
  const MangaBrowseSection({
    super.key,
    this.title,
    required this.items,
    required this.keyOf,
    required this.row,
    this.indent = 68,
  });

  final String? title;
  final List<T> items;
  final Key Function(T) keyOf;
  final Widget Function(T) row;
  final double indent;

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return const SliverToBoxAdapter();
    return SliverPadding(
      padding: const EdgeInsets.fromLTRB(CampusGap.large, CampusGap.medium, CampusGap.large, 0),
      sliver: SliverMainAxisGroup(
        slivers: [
          if (title case final label?)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.only(bottom: CampusGap.small),
                child: Semantics(header: true, child: Text(label, style: Theme.of(context).textTheme.titleMedium)),
              ),
            ),
          CampusSliverCard(
            sliver: CampusAnimatedSliverList<T>(
              items: items,
              keyOf: keyOf,
              itemBuilder: (context, item, index, count) => CampusCardRow(
                first: index == 0,
                last: index + 1 == count,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (index != 0)
                      Divider(height: 1, thickness: 1, indent: indent, color: CampusPalette.of(context).outlineSubtle),
                    row(item),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
