import 'dart:io';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_plugin_models.dart';
import 'package:superxd/domain/anime_workspace_port.dart';
import 'package:superxd/domain/manga_remote_models.dart' show MangaRemoteException, mangaHttpsOrigin;
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/local/anime_workspace.dart';

Future<AnimeGatewayWorkspace> openAnimeGatewayWorkspace(Directory root, {required NetworkPolicy network}) async =>
    AnimeGatewayWorkspace._(await openAnimeWorkspace(root), network);

/// 工作区开关和本机操作均不联网，不受设备联网偏好变更影响。
final class AnimeGatewayWorkspace implements AnimeWorkspacePort {
  AnimeGatewayWorkspace._(this._local, this._network);

  final AnimeWorkspacePort _local;
  final NetworkPolicy _network;

  static const _services = {
    NetworkService.animeBrowse,
    NetworkService.animeDownload,
    NetworkService.animeExtensions,
    NetworkService.animeDanmaku,
    NetworkService.animeTracker,
    NetworkService.animeAuto,
    NetworkService.animeSync,
    NetworkService.animeWebResolve,
  };

  // [人工决策-2026-12-23 19:05:06] D5 逐跳重问策略，自动任务还要获准后台联网，网页解析必须主动发起。
  // 此处只核对用途和公网 HTTPS 来源，连接阶段仍须由 CampusHttp.publicOnly 核对真实对端。
  bool allowsRequest(NetworkService service, Uri uri, {required bool userInitiated}) {
    if (!_services.contains(service) || !_network.allows(service)) return false;
    if (!userInitiated && (service == NetworkService.animeWebResolve || !_network.allows(NetworkService.animeAuto))) {
      return false;
    }
    if (uri.scheme != 'https' || uri.host.isEmpty || uri.userInfo.isNotEmpty) return false;
    try {
      mangaHttpsOrigin(uri.origin);
      return true;
    } on MangaRemoteException {
      return false;
    } on FormatException {
      return false;
    }
  }

  @override
  Future<AnimeSettings> loadSettings() => _local.loadSettings();
  @override
  Future<void> saveSettings(AnimeSettings settings) => _local.saveSettings(settings);

  @override
  Future<void> upsertSubject(AnimeSubject subject) => _local.upsertSubject(subject);
  @override
  Future<AnimeSubject?> loadSubject(String subjectId) => _local.loadSubject(subjectId);
  @override
  Future<void> upsertSeason(AnimeSeason season) => _local.upsertSeason(season);
  @override
  Future<List<AnimeSeason>> listSeasons(String subjectId) => _local.listSeasons(subjectId);
  @override
  Future<void> upsertEpisode(AnimeEpisode episode) => _local.upsertEpisode(episode);
  @override
  Future<List<AnimeEpisode>> listEpisodes(String subjectId, {String? seasonId}) =>
      _local.listEpisodes(subjectId, seasonId: seasonId);

  @override
  Future<void> saveFollow(AnimeFollowRecord record) => _local.saveFollow(record);
  @override
  Future<AnimeFollowRecord?> loadFollow(String subjectId) => _local.loadFollow(subjectId);
  @override
  Future<void> deleteFollow(String subjectId) => _local.deleteFollow(subjectId);
  @override
  Future<List<AnimeFollowRecord>> listFollows([AnimeFollowQuery query = const AnimeFollowQuery()]) =>
      _local.listFollows(query);

  @override
  Future<void> saveProgress(AnimeWatchProgress progress) => _local.saveProgress(progress);
  @override
  Future<AnimeWatchProgress?> loadProgress(String subjectId, String episodeId) =>
      _local.loadProgress(subjectId, episodeId);
  @override
  Future<List<AnimeWatchProgress>> listHistory({String keyword = '', int offset = 0, int limit = 50}) =>
      _local.listHistory(keyword: keyword, offset: offset, limit: limit);
  @override
  Future<void> deleteHistory(String subjectId, String episodeId) => _local.deleteHistory(subjectId, episodeId);
  @override
  Future<void> clearHistory() => _local.clearHistory();

  @override
  Future<void> saveSegment(AnimeOpEdSegment segment) => _local.saveSegment(segment);
  @override
  Future<AnimeOpEdSegment?> loadSegment(String subjectId, String seasonId, String cutKey) =>
      _local.loadSegment(subjectId, seasonId, cutKey);
  @override
  Future<void> saveSourceBinding(AnimeSourceBinding binding) => _local.saveSourceBinding(binding);
  @override
  Future<List<AnimeSourceBinding>> listSourceBindings(String subjectId) => _local.listSourceBindings(subjectId);
  @override
  Future<void> saveRouteStat(AnimeRouteStat stat) => _local.saveRouteStat(stat);
  @override
  Future<List<AnimeRouteStat>> listRouteStats(String sourceId) => _local.listRouteStats(sourceId);

  @override
  Future<void> saveSearchHistory(AnimeSearchHistoryItem item) => _local.saveSearchHistory(item);
  @override
  Future<List<AnimeSearchHistoryItem>> listSearchHistory() => _local.listSearchHistory();
  @override
  Future<void> deleteSearchHistory(String keyword) => _local.deleteSearchHistory(keyword);
  @override
  Future<void> clearSearchHistory() => _local.clearSearchHistory();
  @override
  Future<void> saveDanmakuMap(AnimeDanmakuMap mapping) => _local.saveDanmakuMap(mapping);
  @override
  Future<AnimeDanmakuMap?> loadDanmakuMap(String subjectId, String episodeId) =>
      _local.loadDanmakuMap(subjectId, episodeId);
  @override
  Future<void> saveShieldRule(AnimeShieldRule rule) => _local.saveShieldRule(rule);
  @override
  Future<List<AnimeShieldRule>> listShieldRules() => _local.listShieldRules();
  @override
  Future<void> deleteShieldRule(String ruleId) => _local.deleteShieldRule(ruleId);

  @override
  Future<void> savePluginRepo(AnimePluginRepo repo) => _local.savePluginRepo(repo);
  @override
  Future<List<AnimePluginRepo>> listPluginRepos() => _local.listPluginRepos();
  @override
  Future<void> deletePluginRepo(String repoId) => _local.deletePluginRepo(repoId);
  @override
  Future<void> saveInstalledRule(AnimeInstalledRule rule) => _local.saveInstalledRule(rule);
  @override
  Future<List<AnimeInstalledRule>> listInstalledRules() => _local.listInstalledRules();
  @override
  Future<void> deleteInstalledRule(String ruleId) => _local.deleteInstalledRule(ruleId);

  @override
  Future<AnimeWorkspaceStats> stats() => _local.stats();
  @override
  Future<void> clearAll() => _local.clearAll();
  @override
  Future<void> close() => _local.close();
}
