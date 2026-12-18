import 'dart:math';

import 'package:flutter/material.dart';

import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';

Widget mangaLibraryTiles(
  BuildContext context, {
  required List<MangaLibraryEntry> items,
  required MangaViewMode mode,
  required Set<int>? selected,
  required ValueChanged<MangaLibraryEntry>? onTap,
  required ValueChanged<MangaLibraryEntry>? onLongPress,
}) {
  final list = mode == MangaViewMode.list;
  final comfortable = mode == MangaViewMode.comfortableGrid;
  final text = Theme.of(context).textTheme;
  final titleStyle = list || comfortable
      ? text.titleMedium
      : text.bodyMedium?.copyWith(fontWeight: FontWeight.w600, color: CampusPalette.of(context).onSurface);
  final titleHeight = campusTextHeight(context, '漫画', style: titleStyle) * 2 + CampusGap.large;
  final digitWidth = campusTextWidth(context, '未读 99', style: text.bodyMedium);
  final minGridWidth = max(96.0, digitWidth + CampusGap.large * 2);

  Widget buildItem(BuildContext context, int index) {
    final entry = items[index];
    final checked = selected?.contains(entry.id);
    final title = entry.title.isEmpty ? '未命名漫画' : entry.title;
    final name = Text(title, maxLines: 2, overflow: TextOverflow.ellipsis, style: titleStyle);
    final counts = '未读 ${entry.unreadCount} · 共 ${entry.totalCount} 章';
    final cover = MangaCover(
      path: entry.coverPath,
      fallback: mode == MangaViewMode.coverOnly
          ? Center(
              child: Padding(padding: const EdgeInsets.all(CampusGap.small), child: name),
            )
          : null,
    );
    return Semantics(
      key: ValueKey(entry.id),
      selected: checked,
      child: CampusSurface(
        radius: CampusGap.large,
        margin: list ? const EdgeInsets.only(bottom: CampusGap.small) : EdgeInsets.zero,
        padding: list ? const EdgeInsets.all(CampusGap.medium) : EdgeInsets.zero,
        selected: checked == true,
        onTap: onTap == null ? null : () => onTap(entry),
        onLongPress: onLongPress == null ? null : () => onLongPress(entry),
        child: Semantics(
          excludeSemantics: true,
          label: '$title，$counts',
          child: list
              ? Row(
                  spacing: CampusGap.medium,
                  children: [
                    SizedBox.fromSize(
                      size: const Size(56, 80),
                      child: ClipRRect(borderRadius: BorderRadius.circular(CampusGap.small), child: cover),
                    ),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        spacing: CampusGap.tight,
                        children: [
                          name,
                          DotSeparatedText(counts, style: text.bodyMedium),
                        ],
                      ),
                    ),
                    if (checked == true)
                      CampusIcon(CampusIcons.success, color: CampusPalette.of(context).primary)
                    else if (checked == null)
                      const CampusIcon(CampusIcons.next)
                    else
                      const SizedBox.square(dimension: CampusGap.section),
                  ],
                )
              : _GridBook(
                  cover: cover,
                  mode: mode,
                  title: name,
                  titleHeight: titleHeight,
                  unread: entry.unreadCount,
                  checked: checked == true,
                ),
        ),
      ),
    );
  }

  const gap = CampusGap.medium;
  return SliverPadding(
    padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
    sliver: list
        ? SliverList.builder(itemCount: items.length, itemBuilder: buildItem)
        : SliverLayoutBuilder(
            builder: (context, constraints) {
              final width = constraints.crossAxisExtent;
              final minWidth = comfortable ? max(148.0, minGridWidth) : minGridWidth;
              final columns = max(1, ((width + gap) / (minWidth + gap)).floor());
              final cellWidth = (width + gap) / columns - gap;
              // 舒适网格的标题在封面外，两行文字按当前字体预留。
              final height = cellWidth * 1.45 + (comfortable ? titleHeight : 0);
              return SliverGrid.builder(
                itemCount: items.length,
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: columns,
                  crossAxisSpacing: gap,
                  mainAxisSpacing: gap,
                  mainAxisExtent: height,
                ),
                itemBuilder: buildItem,
              );
            },
          ),
  );
}

class _GridBook extends StatelessWidget {
  const _GridBook({
    required this.cover,
    required this.mode,
    required this.title,
    required this.titleHeight,
    required this.unread,
    required this.checked,
  });

  final Widget cover;
  final MangaViewMode mode;
  final Widget title;
  final double titleHeight;
  final int unread;
  final bool checked;

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    final fill = campusSurfaceFill(context, selected: checked);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: Stack(
            fit: StackFit.expand,
            children: [
              cover,
              if (mode == MangaViewMode.compactGrid)
                Positioned(
                  bottom: 0,
                  left: 0,
                  right: 0,
                  child: ColoredBox(
                    color: fill,
                    child: Padding(padding: const EdgeInsets.all(CampusGap.small), child: title),
                  ),
                ),
              if (mode != MangaViewMode.coverOnly || checked)
                Positioned(
                  top: CampusGap.small,
                  left: CampusGap.small,
                  right: CampusGap.small,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      if (mode != MangaViewMode.coverOnly)
                        Flexible(
                          child: DecoratedBox(
                            decoration: ShapeDecoration(color: fill, shape: const StadiumBorder()),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: CampusGap.small,
                                vertical: CampusGap.hairline,
                              ),
                              child: LayoutBuilder(
                                builder: (context, bounds) {
                                  final style = Theme.of(context).textTheme.bodyMedium;
                                  final label = '未读 $unread';
                                  final full = campusTextWidth(context, label, style: style) <= bounds.maxWidth;
                                  return Text(
                                    full ? label : '$unread',
                                    style: style,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  );
                                },
                              ),
                            ),
                          ),
                        ),
                      if (checked)
                        DecoratedBox(
                          decoration: BoxDecoration(color: palette.surface, shape: BoxShape.circle),
                          child: CampusIcon(CampusIcons.success, color: palette.primary),
                        ),
                    ],
                  ),
                ),
            ],
          ),
        ),
        if (mode == MangaViewMode.comfortableGrid)
          SizedBox(
            height: titleHeight,
            child: Padding(padding: const EdgeInsets.all(CampusGap.small), child: title),
          ),
      ],
    );
  }
}
