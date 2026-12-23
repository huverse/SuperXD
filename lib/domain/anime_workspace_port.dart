import 'package:superxd/domain/anime_danmaku_models.dart';
import 'package:superxd/domain/anime_media_resolve.dart';
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_plugin_models.dart';
import 'package:superxd/domain/share_card.dart';

/// 仅访问轻量偏好。普通模式和动漫模式的数据库都不参与启动分流。
abstract interface class CinemaModePrefStore {
  Future<CinemaStartupMode> loadStartupMode();
  Future<void> saveStartupMode(CinemaStartupMode mode);
  Future<CinemaMode> loadLastMode();
  Future<void> saveLastMode(CinemaMode mode);
}

/// 组合根负责定位设备目录，页面仅在进入动漫模式时打开工作区。
typedef AnimeWorkspaceFactory = Future<AnimeGatewayPort> Function();

/// 同一设备的多个工作区入口共用最新偏好和读改写队列。
abstract interface class AnimeSettingsUpdater {
  AnimeSettings get currentSettings;
  Future<void> updateSettings(AnimeSettings Function(AnimeSettings) change);
}

/// 同一设备的另一个入口开始清除时撤回旧页面，重新开库会等清除结束。
abstract interface class AnimeWorkspaceResets {
  Stream<void> get externalClears;
}

/// 分享只按本次勾选的番剧汇总完播集数。接收方确认后一次导入整个番单。
abstract interface class AnimeWatchListPort {
  Future<Map<String, int>> countCompletedEpisodes(Set<String> subjectIds);
  Future<int> importWatchList(AnimeWatchListShare card);
}

/// 页面只接收经过工作区授权的能力，不直接持有原生窗口、凭据或传输客户端。
abstract interface class AnimeGatewayPort implements AnimeWorkspacePort {
  AnimeMediaResolvePort get mediaResolver;
  bool get danDanConfigured;
  Future<List<AnimeDanmakuItem>> fetchDanmaku(int episodeId);
}

// [人工决策-2026-12-23 19:05:06] D2 动漫工作区属于设备，按番、季、集和剪辑版本标识，独立于普通影院。
abstract interface class AnimeWorkspacePort {
  Future<AnimeSettings> loadSettings();
  Future<void> saveSettings(AnimeSettings settings);

  Future<void> upsertSubject(AnimeSubject subject);
  Future<AnimeSubject?> loadSubject(String subjectId);
  Future<void> upsertSeason(AnimeSeason season);
  Future<List<AnimeSeason>> listSeasons(String subjectId);
  Future<void> upsertEpisode(AnimeEpisode episode);
  Future<List<AnimeEpisode>> listEpisodes(String subjectId, {String? seasonId});

  /// 传入 none 时移除追番，保留观看进度。
  Future<void> saveFollow(AnimeFollowRecord record);
  Future<AnimeFollowRecord?> loadFollow(String subjectId);
  Future<void> deleteFollow(String subjectId);
  Future<List<AnimeFollowRecord>> listFollows([AnimeFollowQuery query = const AnimeFollowQuery()]);

  /// 每个番剧的每集只保留最后进度。无痕时不落库。
  Future<void> saveProgress(AnimeWatchProgress progress);
  Future<AnimeWatchProgress?> loadProgress(String subjectId, String episodeId);
  Future<List<AnimeWatchProgress>> listHistory({String keyword = '', int offset = 0, int limit = 50});
  Future<void> deleteHistory(String subjectId, String episodeId);
  Future<void> clearHistory();

  Future<void> saveSegment(AnimeOpEdSegment segment);
  Future<AnimeOpEdSegment?> loadSegment(String subjectId, String seasonId, String cutKey);
  Future<void> saveSourceBinding(AnimeSourceBinding binding);
  Future<List<AnimeSourceBinding>> listSourceBindings(String subjectId);
  Future<void> saveRouteStat(AnimeRouteStat stat);
  Future<List<AnimeRouteStat>> listRouteStats(String sourceId);

  Future<void> saveSearchHistory(AnimeSearchHistoryItem item);
  Future<List<AnimeSearchHistoryItem>> listSearchHistory();
  Future<void> deleteSearchHistory(String keyword);
  Future<void> clearSearchHistory();
  Future<void> saveDanmakuMap(AnimeDanmakuMap mapping);
  Future<AnimeDanmakuMap?> loadDanmakuMap(String subjectId, String episodeId);
  Future<void> saveShieldRule(AnimeShieldRule rule);
  Future<List<AnimeShieldRule>> listShieldRules();
  Future<void> deleteShieldRule(String ruleId);

  Future<void> savePluginRepo(AnimePluginRepo repo);
  Future<List<AnimePluginRepo>> listPluginRepos();
  Future<void> deletePluginRepo(String repoId);
  Future<void> saveInstalledRule(AnimeInstalledRule rule);
  Future<List<AnimeInstalledRule>> listInstalledRules();
  Future<void> deleteInstalledRule(String ruleId);

  Future<AnimeWorkspaceStats> stats();
  Future<void> clearAll();
  Future<void> close();
}
