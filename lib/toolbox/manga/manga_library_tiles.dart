import 'dart:math';

import 'package:flutter/material.dart';

import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_settings_models.dart';
import 'package:superxd/theme/campus_animated_list.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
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
  MangaModuleSettings settings = const MangaModuleSettings(),
  ValueChanged<MangaLibraryEntry>? onResume,
  int? resuming,
}) {
  final list = mode == MangaViewMode.list;
  final comfortable = mode == MangaViewMode.comfortableGrid;
  final text = Theme.of(context).textTheme;
  final palette = CampusPalette.of(context);
  final titleStyle = list ? text.titleMedium : text.bodyMedium?.copyWith(color: palette.onSurface, fontWeight: FontWeight.w600);
  final subtitleStyle = text.bodyMedium?.copyWith(color: palette.onSurfaceVariant);
  final allowsResume = settings.showContinueButton && onResume != null;
  final resume = allowsResume && selected == null;
  final missingCover = mode == MangaViewMode.coverOnly && items.any((entry) => entry.coverPath == null);
  const actionSize = 40.0;

  Widget buildItem(
    BuildContext context,
    MangaLibraryEntry entry,
    int index,
    int count, {
    double belowCover = 0,
    double buttonSize = actionSize,
  }) {
    final checked = selected?.contains(entry.id);
    final title = entry.title.isEmpty ? '未命名漫画' : entry.title;
    final name = Text(title, maxLines: 2, overflow: TextOverflow.ellipsis, style: titleStyle);
    final unread = settings.showUnreadBadge ? entry.unreadCount : 0;
    final offline = settings.showDownloadedBadge ? entry.offlineCount : 0;
    final local = settings.showLocalBadge && entry.source.isLocal;
    final language = settings.showLanguageBadge ? entry.language?.trim().split('\n').first ?? '' : '';
    final total = entry.totalCount;
    final summary = [
      if (unread > 0) '未读 $unread',
      '共 $total 章',
      if (offline > 0) '已离线 $offline',
      if (local) '本地',
      if (language.isNotEmpty) language,
    ];
    final chapter = list ? entry.recentChapterName?.trim() ?? '' : '';
    final page = chapter.isEmpty ? null : '第 ${entry.lastPageRead + 1} 页';
    final label = [title, if (chapter.isNotEmpty) chapter, ?page, ...summary].join('，');
    // 长章名也要给页码留位置，读屏保留完整章名。
    final brief = chapter.characters.length > 14 ? '${chapter.characters.take(13)}…' : chapter;
    final tap = onTap == null ? null : () => onTap(entry);
    final longPress = onLongPress == null ? null : () => onLongPress(entry);
    final cover = MangaCoverTile(
      path: entry.coverPath,
      title: mode == MangaViewMode.compactGrid && belowCover == 0 ? title : null,
      titleInset: resume ? buttonSize : 0,
      fallbackTitle: mode == MangaViewMode.coverOnly && belowCover == 0 ? title : null,
      plainPlaceholder: belowCover > 0 && buttonSize < actionSize && resume,
      unread: list ? 0 : unread,
      offline: list ? 0 : offline,
      local: !list && local,
      language: list ? '' : language,
      thumbnail: list,
      selected: checked,
      semanticLabel: label,
      onTap: list ? null : tap,
      onLongPress: list ? null : longPress,
    );
    final content = list
        ? Padding(
            padding: EdgeInsetsDirectional.fromSTEB(
              CampusGap.large, CampusGap.small,
              resume ? kMinInteractiveDimension + 2 * CampusGap.large : CampusGap.large,
              CampusGap.small,
            ),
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
                      DotSeparatedText(page == null ? summary.join(' · ') : '$brief · $page', style: subtitleStyle),
                    ],
                  ),
                ),
                if (!resume && checked == null)
                  CampusIcon(CampusIcons.next, color: palette.onSurfaceVariant),
              ],
            ),
          )
        : belowCover > 0
        ? Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              cover,
              const SizedBox(height: CampusGap.small),
              if (mode != MangaViewMode.coverOnly || entry.coverPath == null) name,
              if (comfortable) Text('共 $total 章', maxLines: 1, overflow: TextOverflow.ellipsis, style: subtitleStyle),
            ],
          )
        : cover;

    Widget tile = content;
    if (list || belowCover > 0) {
      tile = Semantics(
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
    }
    // 续读与进入详情是两个独立触区，读屏时也分别提供操作。
    if (resume) {
      final ink = list ? palette.primary : Colors.white;
      final button = IconButton(
        key: ValueKey('manga-continue-${entry.id}'),
        tooltip: '继续阅读',
        padding: EdgeInsets.zero,
        color: ink,
        style: list ? ButtonStyle(backgroundColor: WidgetStatePropertyAll(palette.surfaceSelected)) : null,
        onPressed: resuming == null && onTap != null ? () => onResume(entry) : null,
        icon: resuming == entry.id
            ? CampusLoader(size: 18, color: ink)
            : CampusIcon(CampusIcons.resume, size: list ? 22 : 18),
      );
      // 续读按钮独立命中，按书名时让列表行的墨水一直铺到卡片右沿。
      tile = Stack(
        alignment: list ? AlignmentDirectional.centerEnd : AlignmentDirectional.topStart,
        children: [
          tile,
          if (list)
            Padding(
              padding: const EdgeInsetsDirectional.only(end: CampusGap.large),
              child: SizedBox.square(dimension: kMinInteractiveDimension, child: button),
            )
          else
            PositionedDirectional(
              end: CampusGap.tight,
              bottom: belowCover + CampusGap.tight,
              width: buttonSize,
              height: buttonSize,
              child: Material(
                color: Colors.black.withValues(alpha: .72),
                shape: const CircleBorder(),
                child: button,
              ),
            ),
        ],
      );
    }
    return list
        ? CampusCardRow(first: index == 0, last: index == count - 1, child: tile)
        : KeyedSubtree(key: ValueKey(entry.id), child: tile);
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
              final preferred = MediaQuery.orientationOf(context) == Orientation.landscape
                  ? settings.landscapeColumns : settings.portraitColumns;
              final columns = preferred > 0 ? preferred : max(1, ((width + gap) / (minimum + gap)).floor());
              final cellWidth = (width + gap) / columns - gap;
              // 再密也保留封面中心作为进入详情的触区。
              final buttonSize = min(actionSize, max(0.0, cellWidth * .75 - CampusGap.tight - CampusGap.hairline));
              // 密集列数时标题下移。按设置预留续读空间，多选时仍用同一行高。
              final line = campusTextHeight(context, '书名', style: titleStyle);
              final below = comfortable ||
                  (mode == MangaViewMode.compactGrid && cellWidth < minimum - (allowsResume ? 0 : actionSize)) ||
                  (missingCover && cellWidth * 1.5 < line * 2 + CampusGap.medium + (allowsResume ? buttonSize : 0));
              final extra = below
                  ? CampusGap.small + line * 2 +
                      (comfortable ? campusTextHeight(context, '共 1 章', style: text.bodyMedium) : 0)
                  : 0.0;
              return SliverGrid.builder(
                itemCount: items.length,
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: columns,
                  crossAxisSpacing: gap,
                  mainAxisSpacing: gap,
                  mainAxisExtent: cellWidth * 1.5 + extra,
                ),
                itemBuilder: (context, index) => buildItem(
                  context, items[index], index, items.length, belowCover: extra, buttonSize: buttonSize,
                ),
              );
            },
          ),
  );
}
