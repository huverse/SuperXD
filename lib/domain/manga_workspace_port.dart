import 'dart:io';

import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';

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
  Future<void> cancelDownload(int chapterId);
  Future<void> retryDownload(int chapterId);
  Future<void> moveDownload(int chapterId, int delta);
  Future<void> clearFinishedDownloads();
  Future<void> deleteOfflineChapter(int chapterId);
  Future<void> deleteOfflineManga(int mangaId);
  Future<Set<int>> offlineChapterIds(int mangaId);
}

abstract interface class MangaExtensionWorkspacePort {
  Future<List<MangaInstalledPluginSummary>> installedPlugins();
  Future<List<MangaExtensionRepoSummary>> extensionRepos();
  Future<void> addExtensionRepo(Uri url, {required bool consent});
  Future<void> refreshExtensionRepo(String repoId);
  Future<void> installPlugin(String repoId, String pluginId, {MangaPluginVersion? expectedVersion});
  Future<void> setPluginEnabled(String pluginId, bool enabled, {MangaPluginVersion? expectedVersion});
  Future<void> approvePluginUpgrade(String pluginId, {MangaPluginVersion? expectedVersion});
  Future<void> rollbackPlugin(String pluginId);
  Future<void> uninstallPlugin(String pluginId);
  Future<Map<String, String>> sourcePreferences(String instanceId);
  Future<void> saveSourcePreferences(
    String instanceId,
    Map<String, String> values, {
    MangaPluginVersion? expectedVersion,
  });
  Future<List<MangaSourceDescriptor>> allSources();
  Future<MangaRemoteCatalogPage> browseSource(
    String instanceId, {
    String query = '',
    String? cursor,
    Map<String, String> filters = const {},
    bool latest = false,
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
  Future<void> rollbackMigration(int migrationId);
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

abstract interface class MangaWorkspacePort implements MangaRemoteWorkspacePort, MangaExtensionWorkspacePort {
  Future<MangaReaderPreferences> readerPreferences();
  Future<void> saveReaderPreferences(MangaReaderPreferences preferences);
  Future<MangaBookReaderSettings> bookReaderSettings(int mangaId);
  Future<void> saveBookReaderSettings(
    int mangaId,
    MangaBookReaderSettings settings,
  );
  Future<MangaReaderChapterSession> openChapter(
    int chapterId, {
    MangaChapterFilter filter = const MangaChapterFilter(
      sort: MangaChapterSort.number,
    ),
    bool prefetch = false,
    bool incognito = false,
    Future<void>? cancel,
  });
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
    int? categoryId,
    int offset = 0,
    int limit = 100,
  });
  Future<MangaRecord?> manga(int mangaId);
  Future<List<MangaChapterRecord>> chapters(
    int mangaId, {
    MangaChapterFilter filter = const MangaChapterFilter(),
    int offset = 0,
    int limit = 100,
  });
  Future<void> setFavorite(Set<int> mangaIds, bool favorite);
  Future<void> setNotes(int mangaId, String notes);
  Future<void> setCover(int mangaId, File? file);
  Future<void> setExcludedScanlators(int mangaId, Set<String> scanlators);
  Future<void> setChapter(int chapterId, {bool? read, bool? bookmark});
  Future<void> markPreviousRead(int chapterId);
  Future<void> markAllRead(Set<int> mangaIds, bool read);

  Future<List<MangaCategory>> categories();
  Future<int> createCategory(String name);
  Future<void> renameCategory(int id, String name);
  Future<void> moveCategory(int id, int delta);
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

  /// 关闭工作区并清除该模块的本机数据，清理完成后才允许重新打开。
  Future<void> clearData();
  Future<void> close();
}
