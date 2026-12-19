import 'dart:math';

import 'package:flutter/material.dart';

import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/theme/campus_animated_list.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/toolbox/manga/manga_cover.dart';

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
  final palette = CampusPalette.of(context);
  final titleStyle = list ? text.titleMedium : text.bodyMedium?.copyWith(color: palette.onSurface, fontWeight: FontWeight.w600);

  Widget buildItem(BuildContext context, MangaLibraryEntry entry, int index, int count) {
    final checked = selected?.contains(entry.id);
    final title = entry.title.isEmpty ? '未命名漫画' : entry.title;
    final name = Text(title, maxLines: 2, overflow: TextOverflow.ellipsis, style: titleStyle);
    final unread = entry.unreadCount;
    final offline = entry.offlineCount;
    final total = entry.totalCount;
    final label = '$title，未读 $unread 章，共 $total 章，已离线 $offline 章${entry.source.isLocal ? '，本地漫画' : ''}';
    final tap = onTap == null ? null : () => onTap(entry);
    final longPress = onLongPress == null ? null : () => onLongPress(entry);
    final cover = MangaCoverTile(
      path: entry.coverPath,
      title: mode == MangaViewMode.compactGrid ? title : null,
      fallbackTitle: mode == MangaViewMode.coverOnly ? title : null,
      unread: list ? 0 : unread,
      offline: list ? 0 : offline,
      local: !list && entry.source.isLocal,
      thumbnail: list,
      selected: checked,
      semanticLabel: label,
      onTap: list ? null : tap,
      onLongPress: list ? null : longPress,
    );
    final content = list
        ? Padding(
            padding: const EdgeInsets.symmetric(horizontal: CampusGap.large, vertical: CampusGap.small),
            child: Row(
              spacing: CampusGap.medium,
              children: [
                SizedBox.fromSize(size: const Size(48, 72), child: cover),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: CampusGap.tight,
                    children: [
                      name,
                      DotSeparatedText(
                        [
                          if (unread > 0) '未读 $unread',
                          '共 $total 章',
                          if (offline > 0) '已离线 $offline',
                        ].join(' · '),
                        style: text.bodyMedium,
                      ),
                    ],
                  ),
                ),
                if (checked == null) CampusIcon(CampusIcons.next, color: palette.onSurfaceVariant),
              ],
            ),
          )
        : comfortable
        ? Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              cover,
              const SizedBox(height: CampusGap.small),
              name,
              Text('共 $total 章', maxLines: 1, overflow: TextOverflow.ellipsis, style: text.bodyMedium),
            ],
          )
        : cover;

    if (!comfortable && !list) return KeyedSubtree(key: ValueKey(entry.id), child: content);
    final tile = Semantics(
      key: list ? null : ValueKey(entry.id),
      button: true,
      selected: checked,
      label: label,
      child: InkWell(
        enableFeedback: false,
        onTap: tap,
        onLongPress: longPress,
        borderRadius: list ? null : BorderRadius.circular(CampusGap.medium),
        child: ExcludeSemantics(child: content),
      ),
    );
    return list ? CampusCardRow(first: index == 0, last: index == count - 1, child: tile) : tile;
  }

  final gap = comfortable ? CampusGap.medium : CampusGap.small;
  return SliverPadding(
    padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
    sliver: list
        ? CampusSliverCard(
            sliver: CampusAnimatedSliverList<MangaLibraryEntry>(
              items: items,
              keyOf: (entry) => ValueKey(entry.id),
              itemBuilder: buildItem,
            ),
          )
        : SliverLayoutBuilder(
            builder: (context, constraints) {
              final width = constraints.crossAxisExtent;
              final minimum = comfortable
                  ? max(152.0, campusTextWidth(context, '漫画书架标题测量', style: titleStyle) + CampusGap.small)
                  : max(104.0, campusTextWidth(context, '漫画书标题', style: titleStyle) + CampusGap.large);
              final columns = max(1, ((width + gap) / (minimum + gap)).floor());
              final cellWidth = (width + gap) / columns - gap;
              final extra = comfortable
                  ? CampusGap.small + campusTextHeight(context, '书名', style: titleStyle) * 2 +
                      campusTextHeight(context, '共 1 章', style: text.bodyMedium)
                  : 0.0;
              return SliverGrid.builder(
                itemCount: items.length,
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: columns,
                  crossAxisSpacing: gap,
                  mainAxisSpacing: gap,
                  mainAxisExtent: cellWidth * 1.5 + extra,
                ),
                itemBuilder: (context, index) => buildItem(context, items[index], index, items.length),
              );
            },
          ),
  );
}
