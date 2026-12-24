import 'dart:convert';

import 'package:crypto/crypto.dart';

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
    this.knownEpisodes,
    String? seasonId,
    String? episodeId,
    String? roadKey,
  }) : seasonId = offlineEpisode?.seasonId ?? seasonId ?? progress?.seasonId,
       _episodeId = episodeId ?? progress?.episodeId,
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
  final Map<String, AnimeEpisode>? knownEpisodes;
  final String? seasonId;
  final String? _episodeId;

  int get resumeMs => progress?.playbackCompleted == true ? 0 : progress?.positionMs ?? 0;
  String get episodeId => episode.episodeId;
  late final AnimeEpisode episode = offlineEpisode ?? _episode();

  AnimeEpisode _episode() {
    final entries = road?.episodes;
    final item = entries?[episodeIndex];
    final kind = switch (item?.kind) {
      null => AnimeEpisodeKind.values.where((value) => _episodeId?.startsWith('ep:${value.storageName}:') == true)
          .firstOrNull ?? AnimeEpisodeKind.main,
      rule.AnimeEpisodeKind.regular => AnimeEpisodeKind.main,
      rule.AnimeEpisodeKind.special => AnimeEpisodeKind.sp,
      rule.AnimeEpisodeKind.ova => AnimeEpisodeKind.ova,
      rule.AnimeEpisodeKind.movie => AnimeEpisodeKind.movie,
      rule.AnimeEpisodeKind.trailer => AnimeEpisodeKind.pv,
      rule.AnimeEpisodeKind.unknown => AnimeEpisodeKind.other,
    };
    final number = item?.number ?? progress?.episodeNumber ?? (episodeIndex + 1).toDouble();
    final label = number == number.truncate() ? number.truncate().toString() : number.toString();
    // 缺号、同类型重号都没有跨源身份。每条线路只统计一次，选集、下载和房间共用编号。
    final ambiguous = item != null &&
        (item.number == null ||
            (_repeats[road!] ??= _duplicates(entries!)).contains((item.kind, item.number!)));
    final id = _episodeId ?? (ambiguous
        ? 'src:${sha256.convert(utf8.encode(jsonEncode([
            sourceId, roadKey, kind.storageName, item.number, episodeIndex, item.name,
          ]))).toString().substring(0, 48)}'
        : 'ep:${kind.storageName}:$label');
    final known = knownEpisodes?[id];
    if (known != null && known.episodeId == id && known.subjectId == subject.subjectId) return known;
    return AnimeEpisode(
      subjectId: subject.subjectId,
      seasonId: seasonId ?? AnimeSeason.legacyId,
      episodeId: id,
      episodeNumber: number,
      kind: kind,
      sortOrder: episodeIndex,
      title: item?.name ?? progress?.episodeTitle ?? '',
      durationMs: progress?.durationMs ?? 0,
    );
  }
}

typedef _EpisodeNumber = (rule.AnimeEpisodeKind, double);
final _repeats = Expando<Set<_EpisodeNumber>>();

Set<_EpisodeNumber> _duplicates(List<rule.AnimeRuleEpisode> episodes) {
  final seen = <_EpisodeNumber>{};
  final duplicates = <_EpisodeNumber>{};
  for (final episode in episodes) {
    if (episode.number case final number?) {
      final key = (episode.kind, number);
      if (!seen.add(key)) duplicates.add(key);
    }
  }
  return duplicates;
}
