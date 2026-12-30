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
import 'package:superxd/toolbox/manga/manga_ui.dart';

const _target = kMinInteractiveDimension;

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

  Widget buildItem(
    BuildContext context,
    MangaLibraryEntry entry,
    int index,
    int count, {
    bool narrow = false,
    double inset = 0,
    double titleGap = 0,
    double buttonTop = 0,
    double buttonEnd = 0,
  }) {
    final checked = selected?.contains(entry.id);
    final title = entry.title.isEmpty ? '未命名漫画' : entry.title;
    final name = narrow
        ? Text(title, maxLines: 2, overflow: TextOverflow.ellipsis, style: titleStyle, textAlign: TextAlign.center)
        : MangaBookTitle(title, maxLines: 2, style: titleStyle);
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
      if (language.isNotEmpty) mangaLanguageLabel(language),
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
      title: mode == MangaViewMode.compactGrid && titleGap == 0 ? title : null,
      titleInset: resume ? _target : 0,
      // 纯封面沿用藏书印渐变，密集列把书名挪到图外，避开续读触区。
      sealTitle: title,
      useSeal: mode == MangaViewMode.coverOnly ? false : null,
      fallbackTitle: mode == MangaViewMode.coverOnly && titleGap == 0 ? title : null,
      plainPlaceholder: narrow,
      unread: list ? 0 : unread,
      offline: list ? 0 : offline,
      local: !list && local,
      language: list ? '' : language,
      thumbnail: list || narrow,
      selected: checked,
      // 网格图像不透明，复用封面上层的透明 Material 显示按压；整格仍负责留白、书名和读屏。
      onTap: list ? null : tap,
      onLongPress: list ? null : longPress,
    );
    Widget listProgress() {
      const gap = 6.0;
      const iconSize = 14.0;
      const badgeHeight = 21.0;
      final count = unread > 999 ? '999+' : '$unread';
      final style = subtitleStyle?.copyWith(color: Colors.white, fontWeight: FontWeight.w700);
      final progress = page == null ? '共 $total 章' : '$brief · $page';
      final description = DotSeparatedText(progress, style: subtitleStyle);
      if (unread == 0 && offline == 0 && !local && language.isEmpty) return description;
      final shortLanguage = mangaShortLanguageLabel(language);
      final countWidth = unread > 0
          ? 2 * gap + campusTextWidth(context, count, style: style, textScaler: TextScaler.noScaling)
          : 0.0;
      final badges = <Widget>[
        if (unread > 0)
          Container(
            width: countWidth,
            height: badgeHeight,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: palette.accent,
              borderRadius: BorderRadius.circular(badgeHeight / 2),
            ),
            child: Text(count, style: style, textScaler: TextScaler.noScaling),
          ),
        if (offline > 0) CampusIcon(CampusIcons.download, size: iconSize, color: palette.onSurfaceVariant),
        if (local) CampusIcon(CampusIcons.folder, size: iconSize, color: palette.onSurfaceVariant),
        if (shortLanguage.isNotEmpty) Text(shortLanguage, style: subtitleStyle),
      ];
      return LayoutBuilder(builder: (context, bounds) {
        final used = countWidth + (offline > 0 ? iconSize : 0) + (local ? iconSize : 0) +
            (shortLanguage.isEmpty ? 0 : campusTextWidth(context, shortLanguage, style: subtitleStyle)) +
            badges.length * gap;
        final longest = page == null
            ? campusTextWidth(context, progress, style: subtitleStyle)
            : max(campusTextWidth(context, '$brief\u00A0· ', style: subtitleStyle),
                  campusTextWidth(context, page, style: subtitleStyle));
        // 章名和页码各自能放下时只在分隔点处换行，角标始终对齐第一行。
        if (used + longest <= bounds.maxWidth) {
          final line = campusTextHeight(context, '字', style: subtitleStyle);
          return Row(
            spacing: gap,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                height: max(line, badgeHeight),
                child: Row(mainAxisSize: MainAxisSize.min, spacing: gap, children: badges),
              ),
              Expanded(child: description),
            ],
          );
        }
        return Wrap(
          spacing: gap,
          runSpacing: CampusGap.hairline,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [...badges, description],
        );
      });
    }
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
                      listProgress(),
                    ],
                  ),
                ),
                if (!resume && checked == null)
                  CampusIcon(CampusIcons.next, color: palette.onSurfaceVariant),
              ],
            ),
          )
        : Padding(
            padding: EdgeInsets.symmetric(horizontal: inset),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // 封面和整格是同一动作，只保留整格的键盘焦点。
                ExcludeFocus(child: cover),
                if (titleGap > 0 && (mode != MangaViewMode.coverOnly || entry.coverPath == null)) ...[
                  SizedBox(height: titleGap),
                  name,
                  if (comfortable) ...[
                    const SizedBox(height: CampusGap.hairline),
                    // 密集列仍给章数保留一行，横向手势交给分类翻页。
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: narrow ? Alignment.center : AlignmentDirectional.centerStart,
                      child: Text(narrow ? '$total章' : '共 $total 章', style: subtitleStyle),
                    ),
                  ],
                ],
              ],
            ),
          );

    // 封面和文字向内留白，整格命中详情或多选，骑缝按钮收起后原地也可勾选。
    Widget tile = Semantics(
      container: true,
      button: true,
      selected: checked,
      label: label,
      onTap: tap,
      onLongPress: longPress,
      child: InkWell(
        enableFeedback: false,
        excludeFromSemantics: true,
        onTap: tap,
        onLongPress: longPress,
        borderRadius: list ? null : BorderRadius.circular(CampusGap.medium),
        child: ExcludeSemantics(child: content),
      ),
    );
    // 续读与进入详情是两个独立触区，读屏时也分别提供操作。
    if (resume) {
      final ink = list || narrow ? palette.primary : Colors.white;
      final diameter = narrow ? 30.0 : 40.0;
      final button = IconButton(
        key: ValueKey('manga-continue-${entry.id}'),
        tooltip: '继续阅读',
        padding: EdgeInsets.zero,
        color: ink,
        style: ButtonStyle(
          backgroundColor: WidgetStatePropertyAll(
            list || narrow ? palette.surfaceSelected : Colors.black.withValues(alpha: .72),
          ),
          minimumSize: const WidgetStatePropertyAll(Size.zero),
          fixedSize: WidgetStatePropertyAll(Size.square(diameter)),
          shape: const WidgetStatePropertyAll(CircleBorder()),
          side: list ? null : WidgetStatePropertyAll(BorderSide(
            color: narrow ? palette.outline : Colors.white.withValues(alpha: .35),
          )),
          visualDensity: VisualDensity.standard,
          tapTargetSize: MaterialTapTargetSize.padded,
        ),
        onPressed: resuming == null && onTap != null ? () => onResume(entry) : null,
        icon: resuming == entry.id
            ? CampusLoader(size: 18, color: ink)
            : CampusIcon(CampusIcons.resume, size: narrow ? 16 : 20),
      );
      // 续读按钮独立命中，按书名时让列表行的墨水一直铺到卡片右沿。
      tile = Stack(
        fit: list ? StackFit.loose : StackFit.expand,
        alignment: list ? AlignmentDirectional.centerEnd : AlignmentDirectional.topStart,
        children: [
          tile,
          if (list)
            Padding(
              padding: const EdgeInsetsDirectional.only(end: CampusGap.large),
              child: button,
            )
          else
            PositionedDirectional(
              end: buttonEnd,
              top: buttonTop,
              width: _target,
              height: _target,
              // 放松紧约束，让 IconButton 用 padded 补齐热区，圆形底色仍按视觉直径绘制。
              child: Center(child: button),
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
              // 宽松网格按两行书名量六字。窄屏两列仍放得下时不因目标封面宽度退为单列。
              final minimum = comfortable
                  ? max(
                      min(152.0, (width - gap) / 2),
                      campusTextWidth(context, '漫画书架标题', style: titleStyle) + CampusGap.tight,
                    )
                  : max(104.0, campusTextWidth(context, '漫画书标题', style: titleStyle) + CampusGap.large);
              final preferred = MediaQuery.orientationOf(context) == Orientation.landscape
                  ? settings.landscapeColumns : settings.portraitColumns;
              final desired = preferred > 0 ? preferred : ((width + gap) / (minimum + gap)).floor();
              final columns = max(1, min(desired, (width / _target).floor()));
              final pitch = width / columns;
              final narrow = pitch < 72;
              // 密集列给角标下的双行藏书印保留 36dp。72dp 临界处封面至少宽 68，中心在角落热区上方。
              final inset = min(gap, max(0.0, pitch - (narrow ? 44 : 68))) / 2;
              final coverWidth = pitch - 2 * inset;
              final height = coverWidth * 1.5;
              // [人工决策-2026-12-22 19:24:52] 密集网格续读骑缝，上方至少留 48dp 进入详情。
              // 只看设置预留高度，多选时隐藏按钮仍保持相同节距。
              final overlap = (height - _target).clamp(0.0, 22.0);
              final reserve = allowsResume && narrow ? _target - overlap : 0.0;
              final line = campusTextHeight(context, '书名', style: titleStyle);
              final below = comfortable ||
                  (mode == MangaViewMode.compactGrid && (narrow || coverWidth < minimum - (allowsResume ? 0 : 40))) ||
                  (missingCover && (narrow || height < line * 3 + CampusGap.large + (allowsResume ? _target : 0)));
              final titleGap = below ? reserve + (reserve > 0 ? CampusGap.hairline : CampusGap.small) : 0.0;
              final subtitle = comfortable
                  ? CampusGap.hairline + campusTextHeight(context, '共 1 章', style: subtitleStyle)
                  : 0.0;
              return SliverGrid.builder(
                itemCount: items.length,
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: columns,
                  mainAxisSpacing: below ? CampusGap.medium : gap,
                  mainAxisExtent: height + (below ? titleGap + line * 2 + subtitle : reserve),
                ),
                itemBuilder: (context, index) => buildItem(
                  context, items[index], index, items.length,
                  narrow: narrow,
                  inset: inset,
                  titleGap: titleGap,
                  buttonTop: height - (narrow ? overlap : _target),
                  buttonEnd: narrow ? (pitch - _target) / 2 : inset,
                ),
              );
            },
          ),
  );
}
