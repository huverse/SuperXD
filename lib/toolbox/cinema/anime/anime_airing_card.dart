import 'package:flutter/material.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/toolbox/cinema/anime/anime_collection.dart';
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
    this.manualImages = false,
    this.allowImages = true,
  });

  final AnimeService service;
  final AnimeSubject subject;
  final AnimeFollowStatus? status;
  final AnimeWatchProgress? progress;
  final bool manualImages;
  final bool allowImages;

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    final secondary = Theme.of(context).textTheme.bodyMedium!
        .copyWith(color: palette.onSurfaceVariant, fontFeatures: const [FontFeature.tabularFigures()]);
    // 目录未提供最新已播集号。下一集只作续播目标，不能从总集数推断更新。
    final resume = service.recentHistory.where((row) => row.subjectId == subject.subjectId).firstOrNull ?? progress;
    final next = progress?.nextEpisode;
    final continuation =
        next != null &&
        resume != null &&
        next.episodeId == resume.episodeId &&
        next.seasonId == resume.seasonId &&
        progress?.sourceId == resume.sourceId &&
        progress?.roadKey == resume.roadKey;
    final airing = [
      if (subject.airTime case final time? when time.isNotEmpty) time,
      if (continuation) '原线路可看${animeEpisodeLabel(resume)}',
    ];
    final metadata = {
      ...subject.metaTags.take(1),
      if (continuation && next.duration.isNotEmpty) next.duration,
      ...subject.tags.where((tag) => tag != subject.metaTags.firstOrNull).take(1),
    };
    final watching = status == AnimeFollowStatus.watching;
    final followed = status != null && status != AnimeFollowStatus.none;
    final rated = subject.ratingScore.isFinite && subject.ratingScore > 0;
    return CampusSurface(
      padding: const EdgeInsets.all(CampusGap.medium),
      radius: CampusGap.medium,
      onTap: () => AnimeRoutes.detail(context, service, subject),
      child: Row(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(CampusGap.medium),
            child: SizedBox(
              width: 72,
              height: 108,
              child: AnimePosterImage.cover(allowImages ? subject : null, manual: manualImages),
            ),
          ),
          const SizedBox(width: CampusGap.medium),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: CampusGap.tight,
              children: [
                AnimeCollectionTitle(subject.displayTitle),
                if (airing.isNotEmpty) DotSeparatedText(airing.join(' · '), style: secondary),
                if (metadata.isNotEmpty) DotSeparatedText(metadata.join(' · '), style: secondary),
                if (rated || followed)
                  Wrap(
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: CampusGap.small,
                    runSpacing: CampusGap.tight,
                    children: [
                      if (rated) AnimeScorePill(score: subject.ratingScore),
                      if (watching && progress != null)
                        BalancedText('看到${animeEpisodeLabel(progress!)}', style: secondary)
                      else if (followed)
                        Text(status!.label, style: secondary),
                    ],
                  ),
              ],
            ),
          ),
          const SizedBox(width: CampusGap.small),
          AnimeQuickPlayButton(
            key: ValueKey(('play', subject.subjectId)),
            service: service,
            subject: subject,
            progress: resume,
          ),
        ],
      ),
    );
  }
}
