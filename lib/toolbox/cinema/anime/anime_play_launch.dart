import 'package:superxd/domain/anime_kazumi_rule.dart' as rule;
import 'package:superxd/domain/anime_models.dart';

typedef AnimeOpenPlayer = Future<void> Function(AnimePlayLaunchRequest request);

/// [人工决策-2026-12-23 19:05:06] 选集、续看和离线播放共用入口。可播放地址只在本次前台会话中传递。
final class AnimePlayLaunchRequest {
  AnimePlayLaunchRequest({
    required this.subject,
    required this.sourceId,
    this.sourceRef,
    this.road,
    this.roadIndex = 0,
    this.episodeIndex = 0,
    this.offlinePath,
    this.offlineEpisode,
    this.progress,
    String? episodeId,
    String? roadKey,
  }) : _episodeId = episodeId ?? progress?.episodeId,
       roadKey = roadKey ?? progress?.roadKey ?? 'road:$roadIndex',
       assert(road != null || progress != null || episodeId != null || offlineEpisode != null),
       assert(offlineEpisode == null || offlineEpisode.subjectId == subject.subjectId),
       assert(offlineEpisode == null || episodeId == null || offlineEpisode.episodeId == episodeId);

  final AnimeSubject subject;
  final String sourceId;
  final String? sourceRef;
  final String roadKey;
  final rule.AnimeRuleRoad? road;
  final int roadIndex, episodeIndex;
  final String? offlinePath;
  final AnimeEpisode? offlineEpisode;
  final AnimeWatchProgress? progress;
  final String? _episodeId;

  int get resumeMs => progress?.completed == true ? 0 : progress?.positionMs ?? 0;
  String get episodeId => episode.episodeId;
  late final AnimeEpisode episode = offlineEpisode ?? _episode();

  AnimeEpisode _episode() {
    final entries = road?.episodes;
    final item = entries?[episodeIndex];
    final kind = switch (item?.kind) {
      null => AnimeEpisodeKind.values.where((value) => _episodeId?.startsWith('ep:${value.name}:') == true)
          .firstOrNull ?? AnimeEpisodeKind.main,
      rule.AnimeEpisodeKind.regular => AnimeEpisodeKind.main,
      rule.AnimeEpisodeKind.special => AnimeEpisodeKind.sp,
      rule.AnimeEpisodeKind.ova => AnimeEpisodeKind.ova,
      rule.AnimeEpisodeKind.movie => AnimeEpisodeKind.movie,
      rule.AnimeEpisodeKind.trailer => AnimeEpisodeKind.preview,
      rule.AnimeEpisodeKind.unknown => AnimeEpisodeKind.other,
    };
    final number = item?.number ?? progress?.episodeNumber ?? (episodeIndex + 1).toDouble();
    final label = number == number.truncate() ? number.truncate().toString() : number.toString();
    // 同一线路的同号番外不能相互覆盖，换源时仍按类型与集号对齐。
    var occurrence = 1;
    if (entries != null && item != null) {
      for (var i = 0; i < episodeIndex; i++) {
        final previous = entries[i];
        if (previous.kind == item.kind && (previous.number ?? i + 1) == number) occurrence++;
      }
    }
    final suffix = occurrence > 1 ? ':$occurrence' : '';
    return AnimeEpisode(
      subjectId: subject.subjectId,
      seasonId: 's1',
      episodeId: _episodeId ?? 'ep:${kind.name}:$label$suffix',
      episodeNumber: number,
      kind: kind,
      sortOrder: episodeIndex,
      title: item?.name ?? progress?.episodeTitle ?? '',
      durationMs: progress?.durationMs ?? 0,
    );
  }
}
