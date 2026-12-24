import 'package:flutter/material.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/theme/campus_animated_list.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_progress_ring.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/toolbox/cinema/anime/anime_collection.dart';
import 'package:superxd/toolbox/cinema/anime/anime_ui_kit.dart';

enum _Action { resume, detail, sources, delete, deleteSeries }

class AnimeHistoryRow extends StatelessWidget {
  const AnimeHistoryRow({
    super.key,
    required this.progress,
    required this.allowImages,
    required this.source,
    required this.opening,
    required this.selected,
    required this.onTap,
    required this.onSelect,
    required this.onDetail,
    required this.onSources,
    required this.onDelete,
    required this.onDeleteSeries,
  });

  final AnimeWatchProgress progress;
  final bool allowImages, opening;
  final String source;
  // null 表示普通模式，false 才是多选模式下的未选中。
  final bool? selected;
  final VoidCallback? onTap, onSelect, onDetail, onSources, onDelete, onDeleteSeries;

  static const _cover = 56.0;
  static const titleInset = _cover + CampusGap.medium * 2;

  static String titleOf(AnimeWatchProgress row) {
    final title = row.subject?.displayTitle.trim();
    return title == null || title.isEmpty || title == row.subjectId ? '未知番剧' : title;
  }

  String get _episode {
    final number = animeEpisodeLabel(progress);
    final title = progress.episodeTitle.trim();
    if (title.isEmpty || title == number || title == progress.episodeId) return number;
    return '$number · $title';
  }

  Future<void> _menu(BuildContext anchor) async {
    final item = await showCampusMenu<_Action>(
      anchor,
      items: [
        const CampusMenuItem(value: _Action.resume, label: '继续看', icon: CampusIcons.resume),
        if (onDetail != null) const CampusMenuItem(value: _Action.detail, label: '番剧详情', icon: CampusIcons.info),
        if (onSources != null) const CampusMenuItem(value: _Action.sources, label: '换番源看', icon: CampusIcons.route),
        const CampusMenuItem(value: _Action.delete, label: '删除这条', icon: CampusIcons.delete, destructive: true),
        const CampusMenuItem(
          value: _Action.deleteSeries,
          label: '删除这部番的全部记录',
          icon: CampusIcons.delete,
          destructive: true,
        ),
      ],
    );
    if (!anchor.mounted) return;
    switch (item) {
      case _Action.resume:
        onTap?.call();
      case _Action.detail:
        onDetail?.call();
      case _Action.sources:
        onSources?.call();
      case _Action.delete:
        onDelete?.call();
      case _Action.deleteSeries:
        onDeleteSeries?.call();
      case null:
        break;
    }
  }

  Widget _trailing(BuildContext context) {
    final checked = selected;
    if (checked != null) {
      return ExcludeSemantics(
        child: IgnorePointer(
          child: Checkbox(value: checked, onChanged: onTap == null ? null : (_) => onTap!()),
        ),
      );
    }
    if (opening) {
      return Semantics(
        label: '正在打开',
        liveRegion: true,
        child: Center(child: CampusProgressRing(size: 28, child: CampusIcon(CampusIcons.resume))),
      );
    }
    return Builder(
      builder: (anchor) => IconButton(
        tooltip: '更多操作',
        onPressed: onTap == null ? null : () => _menu(anchor),
        icon: const RotatedBox(quarterTurns: 3, child: CampusIcon(CampusIcons.manage, size: 20)),
      ),
    );
  }

  Widget _status(BuildContext context, TextStyle? style) {
    final position = Duration(milliseconds: progress.positionMs);
    final duration = Duration(milliseconds: progress.durationMs);
    final complete = progress.playbackCompleted;
    final label = complete ? '看完' : animePositionLabel(position, duration);
    final time = formatCampusClock(progress.lastPlayedAt!);
    final line = complete || duration <= Duration.zero
        ? null
        : AnimeProgressLine(
            value: progress.positionMs / progress.durationMs,
            label: '看到 ${position.inMinutes} 分钟，共 ${duration.inMinutes} 分钟',
          );
    final length = Text(label, style: style);
    final played = Text(time, style: style);
    return LayoutBuilder(
      builder: (context, box) {
        final needed =
            campusTextWidth(context, label, style: style) +
            campusTextWidth(context, time, style: style) +
            CampusGap.small;
        if (needed + (line == null ? 0 : 48) <= box.maxWidth) {
          return Row(
            spacing: CampusGap.small,
            children: [
              if (line != null) Expanded(child: line),
              length,
              if (line == null) const Spacer(),
              played,
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: CampusGap.tight,
          children: [
            ?line,
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              spacing: CampusGap.small,
              runSpacing: CampusGap.tight,
              children: [length, played],
            ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    final theme = Theme.of(context).textTheme;
    final secondary = theme.bodyMedium?.copyWith(
      color: palette.onSurfaceVariant,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final title = titleOf(progress);
    final selecting = selected != null;
    final cover = Padding(
      padding: const EdgeInsets.symmetric(horizontal: CampusGap.medium),
      child: AnimeCollectionCover(subject: progress.subject, allowImages: allowImages, width: _cover),
    );
    return CampusSwipeAction(
      label: '删除',
      semanticLabel: '$title，$_episode',
      onAction: selecting ? null : onDelete,
      child: Semantics(
        selected: selected,
        button: true,
        child: Ink(
          color: selected == true ? palette.selectedFill : null,
          child: InkWell(
            onTap: onTap,
            onLongPress: selecting ? null : onSelect,
            child: Container(
              constraints: const BoxConstraints(minHeight: 88),
              padding: const EdgeInsets.symmetric(vertical: CampusGap.small),
              child: Row(
                children: [
                  selecting || onDetail == null
                      ? cover
                      : Semantics(
                          button: true,
                          label: '番剧详情',
                          child: InkWell(onTap: onDetail, child: cover),
                        ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      spacing: CampusGap.tight,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  AnimeCollectionTitle(title),
                                  DotSeparatedText(_episode, style: secondary),
                                  DotSeparatedText(source, style: secondary),
                                ],
                              ),
                            ),
                            SizedBox.square(
                              dimension: kMinInteractiveDimension,
                              child: AnimatedSwitcher(
                                duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : campusListDuration,
                                child: _trailing(context),
                              ),
                            ),
                          ],
                        ),
                        Padding(
                          padding: const EdgeInsets.only(right: CampusGap.medium),
                          child: _status(context, secondary),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
