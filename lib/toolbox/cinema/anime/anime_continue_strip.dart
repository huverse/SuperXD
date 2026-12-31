import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_progress_ring.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/toolbox/cinema/anime/anime_collection.dart';
import 'package:superxd/toolbox/cinema/anime/anime_poster_card.dart';
import 'package:superxd/toolbox/cinema/anime/anime_routes.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_ui_kit.dart';

const _coverWidth = 40.0;
const _coverHeight = 60.0;
const _stripMinHeight = 72.0;

class AnimeContinueStrip extends StatelessWidget {
  const AnimeContinueStrip({super.key, required this.service, this.onShowHistory});

  final AnimeService service;
  final VoidCallback? onShowHistory;

  @override
  Widget build(BuildContext context) {
    final rows = service.continueWatching;
    if (rows.isEmpty) return const SizedBox.shrink();
    final text = Theme.of(context).textTheme;
    final style = text.bodyMedium!.copyWith(fontFeatures: const [FontFeature.tabularFigures()]);
    return LayoutBuilder(
      builder: (context, box) {
        final content = math.min(AnimeWidth.grid, box.maxWidth) - 2 * CampusGap.large;
        final width = math.min(236.0, content * .72);
        final room = width - _coverWidth - 3 * CampusGap.small;
        // 整条统一行数，保证相邻卡片的标题、进度线对齐。先收窄分隔点两边的空格。
        final labels = [
          for (final row in rows)
            (animeEpisodeLabel(row), animePositionLabel(Duration(milliseconds: row.positionMs), Duration.zero)),
        ];
        bool fits(String divider) =>
            labels.every((label) => campusTextWidth(context, '${label.$1}$divider${label.$2}', style: style) <= room);
        final divider = fits(' · ')
            ? ' · '
            : fits('\u2009·\u2009')
            ? '\u2009·\u2009'
            : null;
        final lines = divider == null ? 2 : 1;
        final height = math.max(
          _stripMinHeight,
          campusTextHeight(context, '番', style: text.titleMedium) +
              lines * campusTextHeight(context, '第 1 集', style: style) +
              CampusGap.tight * 3 +
              3,
        );
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
              child: CampusSectionHeader(
                title: '继续观看',
                trailing: onShowHistory == null ? null : TextButton.icon(
                  onPressed: onShowHistory,
                  icon: const CampusIcon(CampusIcons.next),
                  iconAlignment: IconAlignment.end,
                  label: const Text('全部', semanticsLabel: '全部观看历史'),
                ),
              ),
            ),
            AnimeEdgeStrip(
              key: const PageStorageKey('anime-continue'),
              height: height,
              itemCount: rows.length,
              itemBuilder: (_, index) => SizedBox(
                width: width,
                child: _ContinueCard(
                  key: ValueKey(('continue', rows[index].subjectId)),
                  service: service,
                  row: rows[index],
                  label: labels[index],
                  divider: divider,
                  style: style,
                ),
              ),
            ),
            const SizedBox(height: CampusGap.large),
          ],
        );
      },
    );
  }
}

enum _Action { detail, hide, delete }

class _ContinueCard extends StatefulWidget {
  const _ContinueCard({
    super.key,
    required this.service,
    required this.row,
    required this.label,
    required this.divider,
    required this.style,
  });

  final AnimeService service;
  final AnimeWatchProgress row;
  final (String, String) label;
  final String? divider;
  final TextStyle style;

  @override
  State<_ContinueCard> createState() => _ContinueCardState();
}

class _ContinueCardState extends State<_ContinueCard> {
  bool _busy = false;

  Future<void> _resume() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await widget.service.resume(context, widget.row);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _menu() async {
    final service = widget.service;
    final row = widget.row;
    final action = await showCampusMenu<_Action>(
      context,
      items: const [
        CampusMenuItem(value: _Action.detail, label: '番剧详情', icon: CampusIcons.info),
        CampusMenuItem(value: _Action.hide, label: '移出继续观看', icon: CampusIcons.eyeClosed),
        CampusMenuItem(value: _Action.delete, label: '删除记录', icon: CampusIcons.delete, destructive: true),
      ],
    );
    if (!mounted || row.episodeId != widget.row.episodeId || row.updatedAt != widget.row.updatedAt) return;
    switch (action) {
      case _Action.detail:
        if (row.subject case final subject?) {
          await AnimeRoutes.detail(context, service, subject);
        } else {
          showCampusToast(context, '暂无番剧资料');
        }
      case _Action.hide:
        service.hideFromContinueWatching(row.subjectId, row.episodeId);
        showCampusToast(context, '已移出继续观看');
      case _Action.delete:
        await deleteAnimeHistoryRow(context, service, row);
      case null:
        return;
    }
  }

  @override
  Widget build(BuildContext context) {
    final row = widget.row;
    final name = row.subject?.displayTitle.trim() ?? '';
    final title = name.isEmpty || name == row.subjectId ? '未知番剧' : name;
    final (episode, time) = widget.label;
    final total = Duration(milliseconds: row.durationMs);
    final progress = row.durationMs > 0 ? '看到 $time，共 ${animePositionLabel(total, Duration.zero)}' : '看到 $time';
    return Semantics(
      label: '继续观看，$title，$episode，$progress',
      button: true,
      enabled: !_busy,
      onTap: _busy ? null : _resume,
      onLongPress: _busy ? null : _menu,
      excludeSemantics: true,
      child: CampusSurface(
        radius: CampusGap.medium,
        padding: const EdgeInsets.symmetric(horizontal: CampusGap.small, vertical: CampusGap.tight),
        onTap: _busy ? null : _resume,
        onLongPress: _busy ? null : _menu,
        child: Row(
          spacing: CampusGap.small,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(CampusGap.small),
              child: SizedBox(
                width: _coverWidth,
                height: _coverHeight,
                child: _busy
                    ? const Center(child: CampusProgressRing(size: 32, child: CampusIcon(CampusIcons.resume)))
                    : AnimePosterImage.cover(
                        row.subject,
                        allowImages: widget.service.ports.detail?.browseAllowed ??
                            widget.service.ports.browse?.autoBrowseAllowed ?? false,
                      ),
              ),
            ),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: Theme.of(context).textTheme.titleMedium,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  Text(
                    widget.divider == null ? episode : '$episode${widget.divider}$time',
                    style: widget.style,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  if (widget.divider == null)
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(time, style: widget.style, maxLines: 1),
                    ),
                  if (row.durationMs > 0) ...[
                    const SizedBox(height: CampusGap.tight),
                    AnimeProgressLine(value: row.positionMs / row.durationMs, label: progress),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
