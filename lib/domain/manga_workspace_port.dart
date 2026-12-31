import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:superxd/domain/manga_challenge.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_maintenance_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_route_probe.dart';
import 'package:superxd/domain/manga_settings_models.dart';
import 'package:superxd/domain/manga_sidecar_models.dart';
import 'package:superxd/domain/manga_storage_location.dart';
import 'package:superxd/domain/manga_sync_models.dart';
import 'package:superxd/domain/manga_tracker_models.dart';
import 'package:superxd/domain/manga_widget.dart';
import 'package:superxd/domain/share_card.dart';

/// baseDirectory 是设备独立的 toolbox/manga 目录。
typedef MangaWorkspaceFactory = Future<MangaWorkspacePort> Function(
  Directory baseDirectory, {
  Directory? cacheDirectory,
});

abstract interface class MangaRemoteWorkspacePort {
  Future<List<MangaRemoteServerSummary>> remoteServers();
  Future<MangaRemoteServerConfig?> editRemoteServer(String instanceId);
  Future<void> saveRemoteServer(MangaRemoteServerConfig config);
  Future<void> testRemoteServer(MangaRemoteServerConfig config);
  Future<void> removeRemoteServer(String instanceId);
  Future<MangaRemoteCatalogPage> browseRemote(
    String instanceId, {
    String query = '',
    String? cursor,
  });
  /// 返回核验过的本机缩略图路径。无痕模式未命中时仅向 onPreview 交付内存缩略图。
  Future<String?> resolveRemoteCover(
    String instanceId,
    MangaRemoteCoverRef cover, {
    Future<void>? cancel,
    void Function(Uint8List)? onPreview,
    void Function()? onRelayAvailable,
  });
  Future<int> syncRemoteManga(String instanceId, MangaRemoteMangaItem item, {bool favorite = true});
  Future<void> refreshRemoteManga(int mangaId, {bool automatic = false});

  Future<MangaDownloadPreferences> downloadPreferences();
  Future<void> saveDownloadPreferences(MangaDownloadPreferences preferences);
  Future<MangaDownloadQuotaUsage> downloadQuota();
  Future<List<MangaDownloadTask>> downloads();
  Stream<List<MangaDownloadTask>> watchDownloads();
  Future<void> enqueueDownloads(Iterable<int> chapterIds);
  Future<void> pauseDownload(int chapterId);
  Future<void> resumeDownload(int chapterId);
  Future<void> pauseAllDownloads();
  Future<void> resumeAllDownloads();
  Future<void> cancelDownload(int chapterId);

  /// 一次圈定本书未结束任务，锁外等在途任务收尾。已发布的离线章节不受影响。
  Future<void> cancelMangaDownloads(int mangaId);

  /// 交互引导完成后，在队列锁内核对原失败任务，避免重新排队同章的新任务。
  Future<void> retryDownload(int chapterId, {MangaDownloadTask? expected});

  /// 只重试锁内复核仍为普通失败的任务。
  Future<void> retryFailedDownloads();

  /// delta 按未结束任务的序号计算。调序保留终态槽位。
  Future<void> moveDownload(int chapterId, int delta);
  Future<void> moveMangaDownloads(int mangaId, {required bool toTop});
  Future<void> clearFinishedDownloads();
  Future<void> deleteOfflineChapter(int chapterId);
  Future<void> deleteOfflineManga(int mangaId);
  Future<Set<int>> offlineChapterIds(int mangaId);
}

abstract interface class MangaServerEditorPort implements MangaRemoteWorkspacePort {
  @override
  Future<void> testRemoteServer(MangaRemoteServerConfig config, {Future<void>? cancel, MangaChallengeSession? session});
  Future<bool> checkRemoteServer(MangaRemoteServerConfig config);
}

/// 确认时传回弹层核对过的安装槽和目录包，拒绝同版本换包或换仓。
abstract interface class MangaExtensionReviewPort {
  Future<void> installCatalogPlugin(String repoId, MangaCatalogPlugin plugin, {bool batch = false});
  Future<void> reviewPlugin(MangaInstalledPluginSummary installed, {required bool rollback});
}

typedef MangaMigrationCandidatePage = ({MangaAggregateSearchHit hit, List<MangaMigrationCandidate> candidates});

abstract interface class MangaMigrationContinuationPort {
  Future<MangaMigrationCandidatePage> continueMigrationSearch(MangaAggregateSearchHit hit, {Future<void>? cancel});
}

abstract interface class MangaMigrationSessionPort implements MangaExtensionWorkspacePort {
  Future<List<MangaMigrationCandidate>> searchMigration(
    int mangaId, {
    String? instanceId,
    String? query,
    Future<void>? cancel,
    void Function(MangaAggregateSearchHit hit, List<MangaMigrationCandidate> candidates)? onResult,
  });
  @override
  Future<MangaMigrationDiff> previewMigration(
    int mangaId, MangaMigrationCandidate candidate, {
    Future<void>? cancel, MangaChallengeSession? session, bool Function()? authorized,
  });

  /// 核对本次事务回执，按需补齐 OPDS 安全库发布。明确未提交时返回空，无法核实时抛错。
  Future<MangaMigrationResult?> checkMigrationResult(MangaMigrationDiff diff);
}

/// 可选的入队回执。串行去重并落库后、调度前同步交回本次新增的章节，调度失败不撤销回执。
abstract interface class MangaDownloadReceiptPort implements MangaRemoteWorkspacePort {
  @override
  Future<void> enqueueDownloads(Iterable<int> chapterIds, {void Function(Set<int>)? onAdded});
}

typedef MangaExtensionCheck = ({int total, int failed, bool changed});

/// 只刷新可信目录，不自动安装扩展。启动检查只访问已安装扩展所属的仓库。
abstract interface class MangaExtensionUpdatePort {
  Future<MangaExtensionCheck> checkExtensionUpdates({bool automatic = false});
}

abstract interface class MangaExtensionWorkspacePort {
  Future<List<MangaInstalledPluginSummary>> installedPlugins();
  Future<List<MangaExtensionRepoSummary>> extensionRepos();
  /// 只解析已确认仓库当前签名目录的图标。仅本机时限已有缓存。
  Future<String?> resolvePluginIcon(String repoId, MangaCatalogPlugin plugin, {Future<void>? cancel});
  Future<MangaExtensionRepoPreview> inspectExtensionRepo(Uri url, {String? expectedFingerprint});
  Future<void> addExtensionRepo(
    Uri url, {
    required bool consent,
    MangaRepoSigningKey? pinnedKey,
    MangaExtensionRepoPreview? preview,
  });
  Future<void> removeExtensionRepo(String repoId);
  Future<void> refreshExtensionRepo(String repoId);
  Future<void> installPlugin(String repoId, String pluginId, {MangaPluginVersion? expectedVersion});
  Future<void> setPluginEnabled(String pluginId, bool enabled, {MangaPluginVersion? expectedVersion});
  Future<void> approvePluginUpgrade(String pluginId, {MangaPluginVersion? expectedVersion});
  Future<void> rollbackPlugin(String pluginId);
  Future<void> uninstallPlugin(String pluginId);
  Future<Map<String, String>> sourcePreferences(String instanceId);

  /// 线路面板只读非敏感偏好。测速和体检仅由前台操作发起，体检不会修改线路。
  Future<MangaSourceRoutes> sourceRoutes(String instanceId);
  Future<MangaSourceRouteProbeReport> probeSourceRoutes(String instanceId, {Future<void>? cancel});
  Future<MangaSourceRouteProbeReport?> tryAutoFailoverRoute(String instanceId, {MangaRemoteException? failure, Future<void>? cancel});
  Future<void> revertSourceRoutes(MangaSourceRouteProbeReport report);
  Stream<MangaSourceHealthSummary> probeEnabledSources({Future<void>? cancel});

  /// 仅在手动打开筛选时读取。动态筛选不可用时保留上次结果或清单定义。
  Future<List<MangaPluginFilterDef>> sourceFilters(String instanceId, {Future<void>? cancel});

  Future<void> saveSourcePreferences(
    String instanceId,
    Map<String, String> values, {
    MangaPluginVersion? expectedVersion,
  });
  Future<void> saveSourceSession(String sourceId, MangaChallengeSession session);
  Future<void> clearSourceSession(String sourceId);
  Future<bool> hasSourceSession(String sourceId);
  Future<List<MangaSourceDescriptor>> allSources();

  /// 换线重读只能执行 GET，即使新线路上的脚本计划发生变化。
  Future<MangaRemoteCatalogPage> browseSource(
    String instanceId, {
    String query = '',
    String? cursor,
    Map<String, String> filters = const {},
    bool latest = false,
    bool readOnlyReplay = false,
    Future<void>? cancel,
  });
  Future<List<MangaAggregateSearchHit>> aggregateSearch(
    String query, {
    Set<String>? instanceIds,
    Future<void>? cancel,
    void Function(MangaAggregateSearchHit)? onResult,
  });
  Future<int> syncSourceManga(String instanceId, MangaRemoteMangaItem item, {bool favorite = true});
  Future<List<MangaMigrationCandidate>> findMigrationCandidates(int mangaId, {String? instanceId});
  Future<MangaMigrationDiff> previewMigration(int mangaId, MangaMigrationCandidate candidate);
  Future<MangaMigrationResult> executeMigration(MangaMigrationDiff diff, MangaMigrationOptions options);
  /// 返回因迁源后改动或无法核对而保留的追踪绑定数量。
  Future<int> rollbackMigration(int migrationId);
  Future<MangaUpdatePreferences> updatePreferences();
  Future<void> saveUpdatePreferences(MangaUpdatePreferences preferences);
  Future<MangaLibraryUpdateResult> updateLibrary({
    void Function(MangaLibraryUpdateProgress)? onProgress,
    Future<void>? cancel,
  });
  Future<MangaLibraryUpdateResult> updateDueLibrary({
    void Function(MangaLibraryUpdateProgress)? onProgress,
    Future<void>? cancel,
  });
  Future<List<MangaUpcomingEntry>> upcomingCalendar({int days = 30});
}

abstract interface class MangaTrackerWorkspacePort {
  bool hasBuiltInClientId(MangaTrackerProvider provider);
  Future<List<MangaTrackerAccountSummary>> trackerAccounts();
  Future<MangaTrackerOAuthChallenge> beginTrackerOAuth(
    MangaTrackerProvider provider, {
    String? clientId,
    Uri? redirectUri,
  });
  Future<MangaTrackerAccountSummary> completeTrackerOAuth(MangaTrackerProvider provider, Uri callbackUri, {bool fromDeepLink = false});
  Future<MangaTrackerAccountSummary> connectTrackerToken(MangaTrackerProvider provider, String token);
  Future<void> disconnectTracker(MangaTrackerProvider provider);
  Future<List<MangaTrackerSearchItem>> searchTracker(MangaTrackerProvider provider, String query);
  Future<MangaTrackerEntryView> bindTracker(int mangaId, MangaTrackerSearchItem item);
  Future<MangaTrackerSyncOutcome> syncTrackerEntry(
    int mangaId,
    MangaTrackerProvider provider, {
    MangaTrackerUpdateDraft? draft,
    bool push = false,
  });

  /// 仅解除本机绑定。远端记录保持不变。
  Future<void> unlinkTracker(int mangaId, MangaTrackerProvider provider);
  Future<int> flushTrackerIntents();
}

/// 在工作区写锁内同步修改最新偏好，避免页面快照覆盖后台维护结果。
typedef MangaMaintenanceEdit = MangaMaintenancePreferences Function(MangaMaintenancePreferences latest);

abstract interface class MangaM5WorkspacePort implements MangaTrackerWorkspacePort {
  Future<List<MangaTrackerEntryView>> trackerEntries(int mangaId);
  Future<MangaMaintenancePreferences> maintenancePreferences();

  /// 整体写入包含维护结果的快照。界面修改单项时使用 [updateMaintenancePreferences]。
  Future<void> saveMaintenancePreferences(MangaMaintenancePreferences preferences);
  Future<void> updateMaintenancePreferences(MangaMaintenanceEdit edit);
  Future<MangaMaintenancePreferences> runMaintenanceNow({DateTime? deadline, bool Function()? keepGoing});
  void cancelMaintenance();
  Future<List<MangaAutoBackupEntry>> autoBackups();
  Future<MangaAutoBackupEntry> createAutoBackupNow();

  /// 用户核对原目录后只解除这一版提醒，不认领或删除任何外部文件。
  Future<void> acknowledgeBackupWarning(String revision);

  /// 与手动导入共用 restoreBackup、discardBackup 和预检副本生命周期。
  Future<MangaBackupPlan> inspectAutoBackup(String fileName);
  Future<void> deleteAutoBackup(String fileName);

  /// 仅系统交付成功后记时。两种手动导出与自动备份各自独立。
  Future<DateTime?> lastBackupExport();
  Future<DateTime?> lastSidecarExport();
  Future<void> recordSidecarExport();
  Future<MangaStatsSummary> statsSummary();
  Future<MangaReadingHeatmap> readingHeatmap({int days = 366, DateTime? now});
}

abstract interface class MangaM6RemotePort {
  Future<MangaWebDavSummary> webDavSummary();
  Future<void> saveWebDavConfig(MangaWebDavConfig config);
  Future<void> removeWebDavConfig();
  Future<void> testWebDavConnection(MangaWebDavConfig config);
  Future<MangaSyncKeyBackup> generateSyncKey();
  Future<void> importSyncKey(String recoveryCode);
  Future<MangaSyncOutcome> syncWebDav({
    bool pushOnly = false,
    bool pullOnly = false,
    MangaSyncResolution? resolution,
    MangaSyncConflict? confirmedConflict,
  });
  Future<void> syncEnhancedRemoteProgress(int mangaId, {bool automatic = false});
}

abstract interface class MangaM6WorkspacePort implements MangaM6RemotePort {
  /// 返回的临时文件由调用方在导出后删除。
  Future<File> exportSidecar(File standardBackupFile, {String? passphrase, bool useSyncKey = false});
  Future<MangaSidecarInspectReport> inspectSidecar(
    File sidecarFile, {
    String? passphrase,
    bool useSyncKey = false,
    String? expectedBackupSha256,
  });
  Future<MangaSidecarInspectReport> restoreSidecar(
    File sidecarFile, {
    String? passphrase,
    bool useSyncKey = false,
    String? expectedBackupSha256,
    bool allowHashMismatch = false,
  });
  Future<MangaReadingListShare> buildPublicReadingList(Iterable<int> mangaIds, {String listTitle = '我的漫画书单'});
  Future<MangaWidgetSnapshot> readingWidgetSnapshot();
}

abstract interface class MangaShelfInsightPort {
  Future<MangaModuleOverview> overview();
  Future<List<MangaUpdateEntry>> recentUpdates({int days = 30, int offset = 0, int limit = 60});
  Future<List<MangaSourceGroup>> librarySources();
  Future<List<MangaMigrationRecord>> migrationHistory();
  Future<void> setSourcePinned(String instanceId, bool pinned);
  Future<void> touchSource(String instanceId);

  /// 手动备份发布成功后记录，不改变私有备份排程。
  Future<void> recordBackupExport();
}

/// 历史、更新与预计日历的可选能力。日期参数取校园年月日，时刻游标用 UTC 毫秒。
abstract interface class MangaActivityWorkspacePort {
  /// 续页和整组查询沿用首页的 beforeMs、days 和 filter。
  Future<MangaUpdatesPageResult> recentUpdatesPage({
    int days = 30,
    int limit = 60,
    MangaUpdateFilter filter = const MangaUpdateFilter(),
    MangaUpdateCursor? after,
    int? beforeMs,
  });

  Future<List<MangaUpdateEntry>> updatesForBookDay(
    DateTime campusDay,
    int mangaId, {
    int days = 30,
    MangaUpdateFilter filter = const MangaUpdateFilter(),
    int? beforeMs,
  });

  Future<List<MangaUpcomingDaySummary>> upcomingDaySummaries({int days = 14, DateTime? now});
  Future<MangaUpcomingDayPage> upcomingBooksForDay(DateTime day, {MangaUpcomingCursor? after, int limit = 60});
  Future<void> resetHistoryBooks(Set<int> mangaIds);

  /// 重新发布最新快照，密码锁开启时只发空卡片。失败交给调用方。
  Future<void> syncReadingWidget();
}

abstract interface class MangaWorkspacePort
    implements MangaRemoteWorkspacePort, MangaExtensionWorkspacePort, MangaM5WorkspacePort, MangaM6WorkspacePort,
        MangaShelfInsightPort {
  Future<MangaModuleSettings> moduleSettings();
  Future<void> saveModuleSettings(MangaModuleSettings settings);
  Future<MangaStorageLocation> storageLocation();
  Future<MangaStorageLocation?> pickExternalStorage();
  Future<MangaStorageLocation?> bindAppPublicStorage();

  /// 只释放目录授权，外部漫画、下载与备份保留原位。
  Future<void> resetStorageLocation();
  Future<MangaStorageBreakdown> storageBreakdown();
  Future<int> localMangaBytes();

  /// 完整离线索引，包含未收藏及已清除下载记录的书。按书号升序续页。
  Future<List<({int mangaId, String title, int chapters})>> offlineBooks({int afterMangaId = 0, int limit = 30});

  /// 按选书次序和章号预览可加入队列的未读章。确认前不发起下载。
  Future<({List<int> ids, bool limited})> unreadDownloads(Set<int> mangaIds);

  /// 返回实际释放的字节数。
  Future<int> clearPageCache();
  Future<int> pruneCaches();
  Future<int> clearCoverCache();
  Future<int> clearOrphanCovers();
  Future<int> compactDatabase();

  /// 返回实际处理的记录数。
  Future<int> rebuildSearchIndex();
  Future<int> rebuildLibrarySummaries();
  Future<int> clearAllSourceSessions();

  Future<bool> hasMangaPin();
  Future<void> setMangaPin(String pin);
  Future<bool> verifyMangaPin(String pin);
  Future<void> clearMangaPin({bool Function()? current});

  Future<MangaReaderPreferences> readerPreferences();
  Future<void> saveReaderPreferences(MangaReaderPreferences preferences);
  Future<MangaBookReaderSettings> bookReaderSettings(int mangaId);
  Future<void> saveBookReaderSettings(
    int mangaId,
    MangaBookReaderSettings settings,
  );
  /// 邻章预读和切换传 verifyIndexedDownload，仍有离线索引时须读下载原件。
  /// 已明确使用下载的会话传 requireDownload，即使索引消失也不能回落图源。
  Future<MangaReaderChapterSession> openChapter(
    int chapterId, {
    MangaChapterFilter filter = const MangaChapterFilter(
      sort: MangaChapterSort.number,
    ),
    bool prefetch = false,
    bool requireDownload = false,
    bool verifyIndexedDownload = false,
    bool incognito = false,
    Future<void>? cancel,
  });
  /// 仅在预读来源与当前限制均允许时接管。返回 false 时须以 requireDownload 重新开章。
  FutureOr<bool> canReuseReaderPrefetch(MangaReaderChapterSession session);
  /// 仅重查本机相邻章，沿用原会话的图片清单和阅读租约。
  Future<MangaReaderChapterSession> refreshReaderNeighbors(
    MangaReaderChapterSession session,
    MangaChapterFilter filter,
  );
  Future<MangaReaderPageHandle> openReaderPage(
    int chapterId,
    int pageIndex,
    MangaRequest request,
  );
  Future<MangaWriteOutcome> commitReadingProgress(
    MangaReaderProgressCommit commit,
  );
  Future<void> setCoverFromPage(int mangaId, int chapterId, int pageIndex);

  /// 返回供发布的临时副本，用完后由调用方负责删除。
  Future<File> stageReaderPageForExport(int chapterId, int pageIndex);

  Future<MangaLibraryPreferences> preferences();
  Future<void> savePreferences(MangaLibraryPreferences preferences);
  Future<List<MangaLibraryEntry>> library({
    MangaLibraryPreferences preferences = const MangaLibraryPreferences(),
    String query = '',
    bool favorite = true,
    bool downloadedOnly = false,
    MihonSourceId? sourceId,
    int? categoryId,
    int offset = 0,
    int limit = 100,
  });
  Future<MangaRecord?> manga(int mangaId);
  /// 仅查当前书架。优先按 Bangumi 书籍编号，其次按完整书名查找。
  Future<int?> findLibraryManga(String title, {int? bangumiBookId});
  /// [人工决策-2026-12-30 21:04:24] 入架只提示书名完全一致的收藏。保留大小写和空格，排除当前书。
  Future<int?> findExactFavoriteByTitle(String title, {required int excludeMangaId});
  Future<List<MangaChapterRecord>> chapters(
    int mangaId, {
    MangaChapterFilter filter = const MangaChapterFilter(),
    int offset = 0,
    int limit = 100,
  });
  /// 与 [chapters] 同序的零基位置和筛选后总数。章节不在结果中时 rank 为 null。
  Future<({int? rank, int total})> chapterRank(
    int mangaId,
    int chapterId, {
    MangaChapterFilter filter = const MangaChapterFilter(),
  });
  /// 入架时可同时覆盖分类。null 保持原分类，空集合表示默认分类。
  Future<void> setFavorite(Set<int> mangaIds, bool favorite, {Set<int>? categoryIds});
  Future<void> setNotes(int mangaId, String notes);
  Future<void> setCover(int mangaId, File? file);
  Future<void> setExcludedScanlators(int mangaId, Set<String> scanlators);
  /// [人工决策-2026-12-30 21:04:24] 章节筛选和排序按书记忆。
  /// null 重置本书章节偏好。未传排除组时保留原值，传空集合时清空。
  Future<void> saveMangaChapterFilter(int mangaId, MangaChapterFilter? filter, {Set<String>? excludedScanlators});
  Future<void> setChapter(int chapterId, {bool? read, bool? bookmark});
  /// 每批提交后通知已生效的章节。后续批次失败时仅重试剩余项。
  Future<void> setChapters(
    Set<int> chapterIds, {
    bool? read,
    bool? bookmark,
    required void Function(Iterable<int>) onApplied,
  });
  Future<void> markPreviousRead(int chapterId);
  Future<void> markAllRead(Set<int> mangaIds, bool read);

  Future<List<MangaCategory>> categories();
  Future<int> createCategory(String name);
  Future<void> renameCategory(int id, String name);
  Future<void> moveCategory(int id, int delta);
  /// [人工决策-2026-12-30 21:04:24] 用户分类支持拖动排序，保留读屏上移和下移。
  /// 按拖动前有序快照校验整组身份，两份列表均不含默认分类。
  Future<void> reorderCategories(List<({int id, String name})> expectedOrder, List<int> orderedIds);
  Future<void> deleteCategory(int id);

  /// 未指定的分类保持不变。默认分类由未分配任何用户分类推导。
  Future<void> assignCategories(
    Set<int> mangaIds, {
    Set<int> add = const {},
    Set<int> remove = const {},
  });
  Future<List<MangaHistoryRecord>> history({
    String query = '',
    int offset = 0,
    int limit = 100,
  });
  Future<void> resetHistory({int? chapterId, int? mangaId});
  Future<void> clearHistory();

  Future<MangaImportResult> scanLocal();
  Future<MangaImportResult> importArchive(
    File file, {
    required String title,
    required String fileName,
  });
  Future<MangaImportResult> importArchives(
    List<({File file, String fileName})> archives, {
    required String title,
  });

  /// 默认按目录层级分书。指定书名时合入同一本，保留子目录名以区分同名章节。
  Future<MangaImportResult> importDirectory(Directory directory, {String? title});

  /// 返回书架上本地图源的目录名。元数据中的显示名可能与落盘身份不同。
  Future<List<String>> localMangaTitles();

  /// 按导入使用的目录键核对本地书目与实际目录。自动分书时传入待扫描目录。
  Future<Set<String>> existingLocalBookKeys(Iterable<String> titles, {Directory? autoDirectory});
  Future<MangaImportResult> importImages(
    List<File> files, {
    required String title,
    required String chapterName,
  });

  /// 预检时持有独立副本。调用方在使用结束或取消后统一释放。
  Future<MangaBackupPlan> inspectBackup(File file);
  Future<MangaRestoreSummary> restoreBackup(MangaBackupPlan plan);
  Future<void> discardBackup(MangaBackupPlan plan);
  Future<List<MangaBackupReviewItem>> reviewItems({
    int offset = 0,
    int limit = 100,
  });
  Future<void> clearReviewItems({int? id});

  /// 文件只在导出期间有效，发布完成后由调用方负责删除。
  Future<File> exportBackup(MangaExportOptions options);

  /// 系统交付在工作区锁外执行。成功、取消和异常均须等待 finish 复核外部副本。
  Future<({File file, Future<void> Function() finish})> stageBackupDelivery(MangaExportOptions options);

  /// 关闭工作区并清除该模块的本机数据，清理完成后才允许重新打开。
  Future<void> clearData();
  Future<void> close();
}
