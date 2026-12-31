import 'package:flutter/material.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/toolbox/cinema/anime/anime_collection.dart';
import 'package:superxd/toolbox/cinema/anime/anime_follow_sheet.dart';
import 'package:superxd/toolbox/cinema/anime/anime_poster_card.dart';
import 'package:superxd/toolbox/cinema/anime/anime_routes.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_ui_kit.dart';

class AnimeAiringCard extends StatelessWidget {
  const AnimeAiringCard({
    super.key,
    required this.service,
    required this.subject,
    this.status,
    this.progress,
    this.resume,
    this.allowImages = true,
  });

  final AnimeService service;
  final AnimeSubject subject;
  final AnimeFollowStatus? status;
  final AnimeWatchProgress? progress;
  final AnimeWatchProgress? resume;
  final bool allowImages;

  // 目录未提供最新已播集号。只有这条线路已确认且仍可续播的下一集才显示为可看。
  String? _progressLabel(AnimeWatchProgress? latest, AnimeWatchProgress? target, bool followed) {
    if (latest == null) return followed ? status!.label : null;
    String episode(AnimeWatchProgress row) =>
        row.episodeNumber > 0 ? animeEpisodeLabel(row).replaceAll(' ', '') : animeEpisodeLabel(row);
    final next = latest.nextEpisode;
    if (latest.playbackCompleted &&
        next != null &&
        target != null &&
        next.subjectId == subject.subjectId &&
        next.episodeId == target.episodeId &&
        next.seasonId == latest.seasonId &&
        next.seasonId == target.seasonId &&
        latest.sourceId.isNotEmpty &&
        latest.sourceId == target.sourceId &&
        latest.sourceDigest == target.sourceDigest &&
        latest.roadKey.isNotEmpty &&
        latest.roadKey == target.roadKey) {
      return '可看${episode(target)}';
    }
    return '看到${episode(latest)}';
  }

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    final secondary = Theme.of(context).textTheme.bodyMedium!
        .copyWith(color: palette.onSurfaceVariant, fontFeatures: const [FontFeature.tabularFigures()]);
    final followed = status != null && status != AnimeFollowStatus.none;
    final latest = progress?.subjectId == subject.subjectId && progress?.lastPlayedAt != null ? progress : null;
    final target = resume?.subjectId == subject.subjectId ? resume : null;
    final label = _progressLabel(latest, target, followed);
    final rated = subject.ratingScore.isFinite && subject.ratingScore > 0;
    final metadata = {
      // 上游没有钟点时区契约，只显示目录原值。
      if (subject.airTime case final time? when time.isNotEmpty) time,
      ...subject.metaTags.take(1),
      ...subject.tags.where((tag) => tag != subject.metaTags.firstOrNull).take(1),
    };
    return SizedBox(
      height: animeAiringHeight(context),
      child: CampusSurface(
        padding: const EdgeInsets.all(CampusGap.medium),
        onTap: () => AnimeRoutes.detail(context, service, subject),
        child: Row(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(CampusGap.medium),
              child: SizedBox(
                width: 72,
                height: 108,
                child: AnimePosterImage.cover(subject, allowImages: allowImages),
              ),
            ),
            const SizedBox(width: CampusGap.medium),
            Expanded(
              child: LayoutBuilder(
                builder: (context, box) {
                  double measure(String text) => campusTextWidth(context, text, style: secondary);
                  // 与 DotSeparatedText 一致，分隔符占用前一个字段的宽度。
                  final fields = <String>[];
                  var used = 0.0;
                  for (final field in metadata) {
                    if (field.isEmpty || field.contains('\n')) continue;
                    if (used + measure(field) > box.maxWidth) continue;
                    fields.add(field);
                    used += measure('$field\u00A0· ');
                  }
                  // 在窄屏与大字号下优先保留观看进度，评分只在整枚放得下时出现。
                  final labelWidth = label == null ? 0.0 : CampusGap.small + measure(label);
                  final scoreWidth = rated
                      ? measure(subject.ratingScore.toStringAsFixed(1)) + 14 + CampusGap.tight + 2 * CampusGap.small
                      : 0.0;
                  final showScore = rated && scoreWidth + labelWidth <= box.maxWidth;
                  return Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: CampusGap.tight,
                    children: [
                      AnimeCollectionTitle(subject.displayTitle),
                      if (fields.isNotEmpty) DotSeparatedText(fields.join(' · '), style: secondary),
                      if (showScore || label != null)
                        Row(
                          spacing: CampusGap.small,
                          children: [
                            if (showScore) AnimeScorePill(score: subject.ratingScore),
                            if (label != null)
                              Flexible(
                                child: Text(label, style: secondary, maxLines: 1, overflow: TextOverflow.ellipsis),
                              ),
                          ],
                        ),
                    ],
                  );
                },
              ),
            ),
            const SizedBox(width: CampusGap.small),
            // [人工决策-2026-12-30 23:25:13] D5 已追或有真实播放记录时显示播放，其余显示追番。
            if (followed || latest != null)
              AnimeQuickPlayButton(
                key: ValueKey(('play', subject.subjectId)),
                service: service,
                subject: subject,
                progress: target,
                progressKnown: true,
              )
            else
              IconButton.filledTonal(
                key: ValueKey(('follow', subject.subjectId)),
                tooltip: '加入追番',
                onPressed: () => showAnimeFollowSheet(ModalRoute.of(context)?.subtreeContext ?? context, service, subject),
                style: const ButtonStyle(
                  fixedSize: WidgetStatePropertyAll(Size.square(44)),
                  tapTargetSize: MaterialTapTargetSize.padded,
                  visualDensity: VisualDensity.standard,
                  shape: WidgetStatePropertyAll(CircleBorder()),
                ),
                icon: const CampusIcon(CampusIcons.follow, size: 20),
              ),
          ],
        ),
      ),
    );
  }
}
