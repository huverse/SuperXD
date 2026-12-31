import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart' show CustomSemanticsAction;

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/theme/campus_animated_list.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_progress_ring.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/toolbox/cinema/anime/anime_collection.dart';
import 'package:superxd/toolbox/cinema/anime/anime_ui_kit.dart' show animeEpisodeLabel, animePositionLabel;

enum _Action { detail, sources, follow, delete, deleteSeries }

class AnimeHistoryRow extends StatelessWidget {
  const AnimeHistoryRow({
    super.key,
    required this.progress,
    required this.source,
    required this.opening,
    required this.selected,
    required this.onTap,
    required this.onSelect,
    required this.onDetail,
    required this.onSources,
    this.onFollow,
    required this.onDelete,
    required this.onDeleteSeries,
  });

  final AnimeWatchProgress progress;
  final bool opening;
  final String source;
  // null 表示普通模式，false 才是多选模式下的未选中。
  final bool? selected;
  final VoidCallback? onTap, onSelect, onDetail, onSources, onFollow, onDelete, onDeleteSeries;

  static const _cover = 48.0;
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
        if (onDetail != null) const CampusMenuItem(value: _Action.detail, label: '番剧详情', icon: CampusIcons.info),
        if (onSources != null) const CampusMenuItem(value: _Action.sources, label: '换番源看', icon: CampusIcons.route),
        if (onFollow != null) const CampusMenuItem(value: _Action.follow, label: '加入追番', icon: CampusIcons.follow),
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
      case _Action.detail:
        onDetail?.call();
      case _Action.sources:
        onSources?.call();
      case _Action.follow:
        onFollow?.call();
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
        icon: const CampusIcon(CampusIcons.manage, size: 20),
      ),
    );
  }

  Widget _status(TextStyle? style) {
    final position = Duration(milliseconds: progress.positionMs);
    final duration = Duration(milliseconds: progress.durationMs);
    final time = formatCampusClock(progress.lastPlayedAt!);
    final played = animePositionLabel(position, Duration.zero);
    final full = progress.playbackCompleted ? '看完 · $time' : '${animePositionLabel(position, duration)} · $time';
    return LayoutBuilder(
      builder: (context, box) {
        final candidates = [
          full,
          if (!progress.playbackCompleted) ...['看到$played · $time', '$played · $time'],
        ];
        final label = candidates.firstWhere(
          (value) => campusTextWidth(context, value, style: style) <= box.maxWidth,
          orElse: () => progress.playbackCompleted ? '看完' : '看到$played',
        );
        return Text(label, style: style, semanticsLabel: full, maxLines: 1, overflow: TextOverflow.ellipsis);
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    final secondary = Theme.of(context).textTheme.bodyMedium?.copyWith(
      color: palette.onSurfaceVariant,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final title = titleOf(progress);
    final selecting = selected != null;
    final cover = Padding(
      padding: const EdgeInsets.symmetric(horizontal: CampusGap.medium),
      child: AnimeCollectionCover(
        subject: progress.subject,
        width: _cover,
        progress: !progress.playbackCompleted && progress.durationMs > 0
            ? progress.positionMs / progress.durationMs
            : null,
      ),
    );
    // [人工决策-2026-12-30 23:24:11] D2 不再左滑删除。单删的菜单和读屏操作共用撤销入口。
    return Semantics(
      container: true,
      explicitChildNodes: true,
      label: '$title，$_episode',
      customSemanticsActions: selecting || onDelete == null
          ? null
          : {const CustomSemanticsAction(label: '删除'): onDelete!},
      child: Semantics(
        selected: selected,
        button: true,
        child: Ink(
          color: selected == true ? palette.selectedFill : null,
          child: InkWell(
            onTap: onTap,
            onLongPress: selecting ? null : onSelect,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: CampusGap.medium),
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
                      children: [
                        AnimeCollectionTitle(title),
                        const SizedBox(height: CampusGap.tight),
                        Row(
                          spacing: CampusGap.tight,
                          children: [
                            Expanded(child: Text(_episode, maxLines: 1, overflow: TextOverflow.ellipsis, style: secondary)),
                            if (source == '已下载')
                              CampusIcon(CampusIcons.download, size: 14, color: palette.onSurfaceVariant, semanticLabel: source)
                            else if (source == '番源已移除')
                              Text(
                                source,
                                maxLines: 1,
                                style: secondary?.copyWith(
                                  color: selected == true && !palette.isDark
                                      ? const Color(0xFF984507)
                                      : palette.attentionText,
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: CampusGap.hairline),
                        _status(secondary),
                      ],
                    ),
                  ),
                  const SizedBox(width: CampusGap.tight),
                  SizedBox.square(
                    dimension: kMinInteractiveDimension,
                    child: AnimatedSwitcher(
                      duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : campusListDuration,
                      child: _trailing(context),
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
