import 'package:superxd/domain/anime_danmaku_models.dart';
import 'package:superxd/domain/anime_media_resolve.dart';
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_plugin_models.dart';
import 'package:superxd/domain/anime_sync_models.dart' show AnimePendingRule;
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

/// 时间表分别展示最近真实播放和续播目标。后者可能是更早未看完的一集，也可能是已确认的下一集。
typedef AnimeTimelineProgress = ({AnimeWatchProgress latest, AnimeWatchProgress? resume});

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

/// 仅用于撤销刚刚执行的单条删除，在事务内移除对应墓碑并按原时刻恢复，不放宽外部写入保护。
abstract interface class AnimeUndoPort {
  Future<void> restoreDeletedFollow(AnimeFollowRecord record);
  Future<void> restoreDeletedHistory(AnimeWatchProgress progress);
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
  Future<Map<String, AnimeEpisode>> loadEpisodeIdentities(String subjectId, Set<String> episodeIds);

  /// 传入 none 时移除追番，保留观看进度。
  Future<void> saveFollow(AnimeFollowRecord record);
  Future<void> commitTrackingFollow(
    AnimeFollowRecord record, {
    required AnimeFollowRecord? expected,
    required DateTime previewedAt,
    required bool Function() sessionCurrent,
  });
  Future<AnimeFollowRecord?> loadFollow(String subjectId);
  Future<Map<String, AnimeFollowStatus>> loadFollowStatuses(Set<String> subjectIds);
  /// null 代表全部，其余为五种追番状态，未出现的状态计为零。
  Future<Map<AnimeFollowStatus?, int>> countFollowsByStatus();
  Future<List<AnimeFollowRecord>> listWatchingForTimeline();
  /// 从海报加入想看。新增成功返回 null，已有追番返回其原状态，排队期间删除则拒绝重新加入。
  Future<AnimeFollowStatus?> addWishIfMissing(AnimeSubject subject, {required DateTime requestedAt});
  /// 只为仍与选中历史一致、且未追的番新增想看。返回去重后实际新增部数。
  Future<int> addHistoryFollows(Iterable<AnimeWatchProgress> history, {required DateTime requestedAt});
  Future<void> deleteFollow(String subjectId);
  Future<void> renameLocalFollow(String subjectId, String title);
  Future<List<String>> listCustomGroups();
  Future<void> setFollowCustomGroup(String subjectId, String? group);

  /// null 保留原值，空分组名移出分组。传入 none 时同批量取消追番。
  Future<void> batchUpdateFollows(Iterable<String> subjectIds, {AnimeFollowStatus? status, String? customGroup});
  Future<void> batchDeleteFollows(Iterable<String> subjectIds);
  Future<void> renameCustomGroup(String group, String newGroup);
  Future<void> deleteCustomGroup(String group);
  Future<List<AnimeFollowRecord>> listFollows([AnimeFollowQuery query = const AnimeFollowQuery()]);

  /// 每个番剧的每集只保留最后进度。无痕时不落库。
  Future<void> saveProgress(AnimeWatchProgress progress);
  Future<AnimeWatchProgress?> loadProgress(String subjectId, String episodeId);
  /// 缺席表示无记录，有键且值为 null 表示用户已单独删除该集，不得拉回远端已看。
  Future<Map<String, AnimeWatchProgress?>> loadTrackingProgress(String subjectId, Set<String> episodeIds);
  Future<List<AnimeWatchProgress>> listHistory({String keyword = '', int offset = 0, int limit = 50});
  /// 按真实播放时间逐番取未完播分集或同一线路确认过的待看下一集。
  Future<List<AnimeWatchProgress>> listContinueWatching(int limit);
  /// 按指定番剧批读，只有同步已看而从未播放的番不返回。
  Future<Map<String, AnimeTimelineProgress>> loadTimelineProgress(Set<String> subjectIds);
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
  Future<List<AnimePendingRule>> listPendingRestoredRules({int offset = 0, int limit = 100});
  Future<void> dismissPendingRestoredRule(AnimePendingRule rule);

  Future<AnimeWorkspaceStats> stats();
  Future<void> clearAll();
  Future<void> close();
}
