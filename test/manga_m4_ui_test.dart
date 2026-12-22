import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/application/network_preference.dart';
import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/manga_backup.dart';
import 'package:superxd/domain/manga_challenge.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_maintenance_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_settings_models.dart';
import 'package:superxd/domain/manga_tracker_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/local/network_mode_memory.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/manga/manga_detail_page.dart';
import 'package:superxd/toolbox/manga/manga_downloads_page.dart';
import 'package:superxd/toolbox/manga/manga_extensions_page.dart';
import 'package:superxd/toolbox/manga/manga_global_search_page.dart';
import 'package:superxd/toolbox/manga/manga_migration_page.dart';
import 'package:superxd/toolbox/manga/manga_page.dart';
import 'package:superxd/toolbox/manga/manga_parts.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';
import 'package:superxd/toolbox/manga/manga_upcoming_page.dart';
import 'package:superxd/toolbox/manga/manga_updates_page.dart';
import 'package:superxd/toolbox/toolbox_models.dart';

import 'manga_ui_support.dart';
import 'text_fit_support.dart';

class _Publisher extends Fake implements ToolboxFilePublisher {}

const _local = MangaSourceDescriptor(name: '本地', instanceId: 'local', kind: MangaRuntimeKind.local, sourceId: MihonSourceId.local);
const _source = MangaSourceDescriptor(
  name: '星图书库',
  instanceId: 'js_99',
  kind: MangaRuntimeKind.javascript,
  sourceId: MihonSourceId(99),
  filters: [
    MangaPluginFilterDef(
      id: 'state', label: '状态', type: MangaPluginFilterType.select,
      options: ['ongoing', '完结'], optionLabels: {'ongoing': '连载'}, hint: '按连载状态查找',
    ),
  ],
);

MangaPluginManifest _manifest(int version, {
  String id = 'sample.catalog',
  String name = '合成扩展',
  String language = 'all',
  bool expand = true,
  bool dynamicFilters = false,
}) => MangaPluginManifest.decode({
  'id': id,
  'name': name,
  'apiVersion': 1,
  'version': '$version.0.0',
  'license': 'MIT',
  'network': [
    for (final origin in ['https://example.com', if (version > 1 && expand) 'https://repo.example.com'])
      {
        'origin': origin,
        'pathPrefix': '/books',
        'methods': ['GET'],
        'purpose': 'metadata',
      },
  ],
  'sources': [
    {
      'name': '合成书库',
      'stableId': 'books',
      'rating': 'teen',
      'language': language,
      'capabilities': ['search', if (dynamicFilters) 'filters'],
      'preferences': [
        {'id': 'auth', 'label': '认证', 'sensitive': true, 'type': 'text'},
        {'id': 'color', 'label': '彩色', 'type': 'toggle'},
        {
          'id': 'language',
          'label': '语言',
          'type': 'choice',
          'options': ['zh', 'ja'],
          'optionLabels': {'zh': '中文', 'ja': '日文'},
          'hint': '选择译本语言',
        },
      ],
    },
  ],
});

class _Bridge implements MangaChallengeBridgePort {
  int opens = 0;

  @override
  Future<MangaChallengeOutcome> open(MangaChallengeRequest request) async {
    opens++;
    return MangaChallengeOutcome(
      completed: true,
      session: MangaChallengeSession.sanitize(
        rawCookies: const {'example.com': 'synthetic'},
        allowedHosts: request.allowedHosts,
      ),
    );
  }
}

class _Workspace extends Fake with MangaBatchWrites {
  MangaUpdatePreferences settings = const MangaUpdatePreferences();
  bool enabled = false;
  bool corrupted = false;
  bool approved = false;
  bool removed = false;
  bool pending = false;
  Map<String, String> saved = {};
  final repos = <Uri>[];
  final signer = MangaRepoSigningKey(keyId: 'demo', publicKey: 'A' * 43);
  bool official = true;
  bool cached = true;
  String? expectedFingerprint;
  MangaRepoSigningKey? pinnedKey;
  MangaRemoteException? inspectionError;
  int inspections = 0;
  String installedRepo = 'catalog';
  int refreshed = 0;
  bool completeUpdate = false;
  bool localOnly = false;
  Completer<List<MangaSourceGroup>>? pendingSources;
  int scans = 0;
  int checks = 0;
  final downloaded = <int>[];
  final bookmarks = <int>[];
  final readChapters = <int>[];
  int? failChapter;
  MihonSourceId? queriedSource;
  String? challengeSource;
  int challengeRequests = 0;
  final sessions = <String>{};
  final pinned = <String>{};
  final updates = <MangaUpdateEntry>[];

  @override
  Future<MangaModuleOverview> overview() async => MangaModuleOverview(totalCount: 1, pinnedSourceIds: {...pinned});
  @override
  Future<void> setSourcePinned(String instanceId, bool value) async {
    if (value) {
      pinned.add(instanceId);
    } else {
      pinned.remove(instanceId);
    }
  }
  @override
  Future<List<MangaUpdateEntry>> recentUpdates({int days = 30, int offset = 0, int limit = 60}) async =>
      updates.skip(offset).take(limit).toList();
  @override
  Future<MangaReaderPreferences> readerPreferences() async => const MangaReaderPreferences();
  @override
  Future<bool> hasMangaPin() async => false;
  @override
  Future<MangaModuleSettings> moduleSettings() async => const MangaModuleSettings(defaultCategoryId: 0);
  @override
  Stream<List<MangaDownloadTask>> watchDownloads() => Stream.value(const []);
  @override
  Future<MangaDownloadQuotaUsage> downloadQuota() async => const MangaDownloadQuotaUsage(quotaBytes: 2 << 30, usedBytes: 0);
  @override
  Future<int> localMangaBytes() async => 115 << 20;
  @override
  Future<MangaMaintenancePreferences> maintenancePreferences() async => const MangaMaintenancePreferences();
  @override
  Future<List<MangaTrackerAccountSummary>> trackerAccounts() async => [];
  @override
  Future<MangaReadingHeatmap> readingHeatmap({int days = 366, DateTime? now}) async => const MangaReadingHeatmap(
    days: [], totalDurationMs: 0, totalPagesRead: 0, totalChaptersCompleted: 0, activeDays: 0, currentStreak: 0,
    longestStreak: 0, generatedDay: '2026-12-20',
  );
  @override
  Future<Set<int>> offlineChapterIds(int mangaId) async => {};
  @override
  Future<List<MangaRemoteServerSummary>> remoteServers() async => const [];
  @override
  Future<void> touchSource(String instanceId) async {}
  @override
  Future<void> saveSourceSession(String sourceId, MangaChallengeSession session) async {
    expect(session.cookieForHost('example.com'), 'synthetic');
    sessions.add(sourceId);
  }
  @override
  Future<void> clearSourceSession(String sourceId) async => sessions.remove(sourceId);
  @override
  Future<bool> hasSourceSession(String sourceId) async => sessions.contains(sourceId);
  @override
  Future<List<MangaSourceGroup>> librarySources() async {
    if (pendingSources case final pending?) {
      pendingSources = null;
      return pending.future;
    }
    return [
      const MangaSourceGroup(sourceId: MihonSourceId.local, name: '本地', count: 1),
      if (!localOnly) const MangaSourceGroup(sourceId: MihonSourceId(99), name: '远端', count: 1),
    ];
  }
  @override
  Future<MangaImportResult> scanLocal() async {
    scans++;
    return const MangaImportResult(mangaCount: 1, chapterCount: 6);
  }
  @override
  Future<void> setChapter(int chapterId, {bool? read, bool? bookmark}) async {
    if (failChapter == chapterId) throw StateError('模拟写入失败');
    if (read == true) readChapters.add(chapterId);
    if (bookmark == true) bookmarks.add(chapterId);
  }
  @override
  Future<void> enqueueDownloads(Iterable<int> chapterIds) async => downloaded.addAll(chapterIds);
  @override
  Future<List<MangaMigrationRecord>> migrationHistory() async => [
    if (options != null && rolledBack == null)
      const MangaMigrationRecord(
        migrationId: 42, originalId: 7, targetId: 8, title: '星图',
        fromSource: '本地', toSource: '星图书库', migratedAt: 1000,
      ),
  ];

  @override
  Future<List<MangaInstalledPluginSummary>> installedPlugins() async {
    if (corrupted) return [MangaInstalledPluginSummary.corrupted('sample.catalog')];
    final manifest = _manifest(approved ? 2 : 1, dynamicFilters: dynamicFilters != null);
    final update = pending ? _manifest(2) : null;
    return [
      if (!removed)
        MangaInstalledPluginSummary(
          manifest: manifest,
          repoId: installedRepo,
          enabled: enabled,
          pendingUpgrade: update,
          pendingExpandedScope: update?.scope.difference(manifest.scope),
          previousVersion: approved ? const MangaPluginVersion(1, 0, 0) : null,
        ),
    ];
  }

  @override
  Future<MangaExtensionRepoPreview> inspectExtensionRepo(Uri url, {String? expectedFingerprint}) async {
    inspections++;
    this.expectedFingerprint = expectedFingerprint;
    if (inspectionError case final error?) throw error;
    return MangaExtensionRepoPreview(
      url: url,
      name: official ? null : '合成仓库',
      version: 2,
      pluginCount: 1,
      signingKey: signer,
      official: official,
    );
  }

  @override
  Future<void> addExtensionRepo(Uri url, {required bool consent, MangaRepoSigningKey? pinnedKey}) async {
    expect(consent, isTrue);
    this.pinnedKey = pinnedKey;
    repos.add(url);
  }

  @override
  Future<void> removeExtensionRepo(String repoId) async {
    expect(repoId, 'catalog');
    repos.clear();
    pinnedKey = null;
  }

  @override
  Future<List<MangaExtensionRepoSummary>> extensionRepos() async => [
    for (final url in repos)
      MangaExtensionRepoSummary(
        id: 'catalog',
        url: url,
        name: official ? null : '合成仓库',
        signingKey: pinnedKey,
        verifiedSigner: cached ? signer : null,
        version: 2,
        plugins: [
          if (cached) MangaCatalogPlugin(
            id: 'sample.catalog',
            name: '合成扩展',
            version: const MangaPluginVersion(2, 0, 0),
            url: Uri.parse('https://example.com/item'),
            sha256: '0' * 64,
            size: 200,
          ),
        ],
      ),
  ];

  @override
  Future<void> refreshExtensionRepo(String repoId) async => refreshed++;
  @override
  Future<void> installPlugin(String repoId, String pluginId, {MangaPluginVersion? expectedVersion}) async {
    expect(repoId, 'catalog');
    expect(pluginId, 'sample.catalog');
    expect(expectedVersion, const MangaPluginVersion(2, 0, 0));
    if (removed) {
      removed = false;
      approved = true;
    } else {
      pending = true;
    }
  }
  @override
  Future<void> approvePluginUpgrade(String pluginId, {MangaPluginVersion? expectedVersion}) async {
    expect(expectedVersion, const MangaPluginVersion(2, 0, 0));
    pending = false;
    approved = true;
  }

  @override
  Future<void> rollbackPlugin(String pluginId) async => approved = false;
  @override
  Future<void> setPluginEnabled(String pluginId, bool enabled, {MangaPluginVersion? expectedVersion}) async =>
      this.enabled = enabled;
  @override
  Future<void> uninstallPlugin(String pluginId) async => removed = true;
  @override
  Future<Map<String, String>> sourcePreferences(String instanceId) async => {'auth': 'synthetic'};
  @override
  Future<void> saveSourcePreferences(String instanceId, Map<String, String> values, {MangaPluginVersion? expectedVersion}) async {
    expect(expectedVersion, const MangaPluginVersion(1, 0, 0));
    saved = values;
  }

  @override
  Future<MangaUpdatePreferences> updatePreferences() async => settings;
  @override
  Future<void> saveUpdatePreferences(MangaUpdatePreferences preferences) async => settings = preferences;
  @override
  Future<List<MangaCategory>> categories() async => const [MangaCategory(id: 2, name: '科幻', order: 2)];
  @override
  Future<MangaLibraryPreferences> preferences() async => const MangaLibraryPreferences();
  @override
  Future<List<MangaLibraryEntry>> library({
    MangaLibraryPreferences preferences = const MangaLibraryPreferences(),
    String query = '',
    bool favorite = true,
    bool downloadedOnly = false,
    MihonSourceId? sourceId,
    int? categoryId,
    int offset = 0,
    int limit = 100,
  }) async {
    queriedSource = sourceId;
    return const [MangaLibraryEntry(id: 7, title: '星图')];
  }

  @override
  Future<List<MangaBackupReviewItem>> reviewItems({int offset = 0, int limit = 100}) async => const [];
  @override
  Future<MangaRecord> manga(int mangaId) async => MangaRecord(
    id: mangaId,
    data: BackupManga(source: MihonSourceId.local, url: 'local', title: '星图', favorite: true),
  );
  @override
  Future<List<MangaChapterRecord>> chapters(
    int mangaId, {
    MangaChapterFilter filter = const MangaChapterFilter(),
    int offset = 0,
    int limit = 100,
  }) async => const [];

  bool favorite = false;
  final scopes = <Set<String>?>[];
  late final search = Completer<void>();
  MangaRemoteCoverRef? cover;
  final cursors = <String?>[];
  final covers = <({String id, MangaRemoteCoverRef ref, Completer<String?> result})>[];
  final cancelledCovers = <int>[];

  @override
  Future<String?> resolveRemoteCover(String instanceId, MangaRemoteCoverRef cover, {Future<void>? cancel}) {
    final request = covers.length;
    final result = Completer<String?>();
    covers.add((id: instanceId, ref: cover, result: result));
    unawaited(cancel!.then((_) => cancelledCovers.add(request)));
    return result.future;
  }

  bool searchCancelled = false;
  bool updateCancelled = false;
  Map<String, String> filters = {};
  Completer<List<MangaPluginFilterDef>>? dynamicFilters;
  final filterRequests = <String>[];
  bool filtersCancelled = false;
  @override
  Future<List<MangaPluginFilterDef>> sourceFilters(String instanceId, {Future<void>? cancel}) {
    filterRequests.add(instanceId);
    if (cancel != null) unawaited(cancel.then((_) => filtersCancelled = true));
    return dynamicFilters!.future;
  }

  @override
  Future<List<MangaSourceDescriptor>> allSources() async => [
    _local,
    if (dynamicFilters != null)
      const MangaSourceDescriptor(
        name: '星图书库', instanceId: 'js_99', kind: MangaRuntimeKind.javascript,
        sourceId: MihonSourceId(99), dynamicFilters: true,
      )
    else if (!localOnly || enabled)
      _source,
  ];
  @override
  Future<List<MangaAggregateSearchHit>> aggregateSearch(
    String query, {
    Set<String>? instanceIds,
    Future<void>? cancel,
    void Function(MangaAggregateSearchHit)? onResult,
  }) async {
    scopes.add(instanceIds);
    if (cancel != null) unawaited(cancel.then((_) => searchCancelled = true));
    if (instanceIds!.contains('local')) {
      onResult!(
        const MangaAggregateSearchHit(
          source: _local,
          items: [MangaRemoteMangaItem(id: '7', title: '本机星图')],
        ),
      );
    }
    if (cover != null && instanceIds.contains('js_99')) {
      onResult!(MangaAggregateSearchHit(source: _source, items: [
        MangaRemoteMangaItem(id: '7', title: '远端星图', cover: cover),
      ]));
      await search.future;
      return const [];
    }
    await search.future;
    return [
      if (instanceIds.contains('js_99'))
        if (scopes.length == 1)
          const MangaAggregateSearchHit(source: _source, error: MangaErrorCode.timeout)
        else
          const MangaAggregateSearchHit(
            source: _source,
            // 与本机结果同编号，入架状态仍须按图源隔离。
            items: [MangaRemoteMangaItem(id: '7', title: '远端星图')],
          ),
    ];
  }

  @override
  Future<MangaRemoteCatalogPage> browseSource(
    String instanceId, {
    String query = '',
    String? cursor,
    Map<String, String> filters = const {},
    bool latest = false,
    Future<void>? cancel,
  }) async {
    if (instanceId == challengeSource) {
      challengeRequests++;
      if (!sessions.contains(instanceId)) {
        throw MangaRemoteException(
          '验证',
          code: MangaErrorCode.challengeRequired,
          challenge: MangaChallengeRequest(
            sourceId: instanceId,
            sourceName: '合成书库',
            targetUrl: Uri.parse('https://example.com/books'),
            reason: MangaChallengeReason.interaction,
          ),
        );
      }
    }
    this.filters = filters;
    if (cover != null) {
      cursors.add(cursor);
      return MangaRemoteCatalogPage(
        items: [MangaRemoteMangaItem(id: cursor ?? '1', title: cursor == null ? '上册' : '下册', cover: cover)],
        nextCursor: cursor == null ? 'opaque-2' : null,
      );
    }
    return const MangaRemoteCatalogPage(items: []);
  }

  @override
  Future<int> syncSourceManga(String instanceId, MangaRemoteMangaItem item, {bool favorite = true}) async {
    this.favorite = favorite;
    return 7;
  }

  MangaMigrationOptions? options;
  int? rolledBack;
  @override
  Future<List<MangaMigrationCandidate>> findMigrationCandidates(int mangaId, {String? instanceId}) async => const [
    MangaMigrationCandidate(
      source: _source,
      item: MangaRemoteMangaItem(id: 'book', title: '异名书'),
      score: 0.2,
    ),
  ];
  @override
  Future<MangaMigrationDiff> previewMigration(int mangaId, MangaMigrationCandidate candidate) async => const MangaMigrationDiff(
    originalId: 7,
    targetId: 8,
    titleSimilarity: 0.2,
    score: 0.5,
    chapterCountDelta: -1,
    matches: [],
    reasons: ['部分话号缺失'],
    originalLatest: 7,
    targetLatest: 6,
  );
  @override
  Future<MangaMigrationResult> executeMigration(MangaMigrationDiff diff, MangaMigrationOptions options) async {
    this.options = options;
    return const MangaMigrationResult(migrationId: 42, originalId: 7, targetId: 8);
  }

  int skippedBindings = 0;
  @override
  Future<int> rollbackMigration(int migrationId) async {
    rolledBack = migrationId;
    return skippedBindings;
  }

  @override
  Future<List<MangaUpcomingEntry>> upcomingCalendar({int days = 30}) async {
    expect(days, 14);
    final today = campusInstant();
    return [
      for (final offset in [0, 1, 1, 4])
        MangaUpcomingEntry(
          mangaId: 7,
          title: '连载 $offset',
          nextUpdate: today,
          day: today.add(Duration(days: offset)),
        ),
    ];
  }

  @override
  Future<MangaLibraryUpdateResult> updateLibrary({
    void Function(MangaLibraryUpdateProgress)? onProgress,
    Future<void>? cancel,
  }) async {
    checks++;
    if (completeUpdate) return const MangaLibraryUpdateResult(updated: 2, failed: 1, skipped: 4);
    onProgress!(const MangaLibraryUpdateProgress(completed: 1, total: 2));
    await cancel!;
    updateCancelled = true;
    return const MangaLibraryUpdateResult(updated: 1, cancelled: true);
  }
}

class _Extensions extends _Workspace {
  static const entries = [
    ('sample.books', '星图', 'zh'),
    ('sample.library', 'North', 'en'),
    ('sample.review', '新月', 'zh'),
    ('sample.ocean', 'Ocean', 'en'),
  ];
  final calls = <String>[];
  final toggleCalls = <(String id, bool enabled, MangaPluginVersion? version)>[];
  final installed = <String, MangaInstalledPluginSummary>{};
  final pause = Completer<void>();
  Completer<void>? togglePause;
  String? fail;
  String? toggleFail;
  int reads = 0;
  int approvals = 0;

  _Extensions() {
    for (final (id, name, language) in entries.take(3)) {
      installed[id] = MangaInstalledPluginSummary(
        repoId: 'catalog', enabled: true,
        manifest: _manifest(1, id: id, name: name, language: language),
      );
    }
  }

  @override
  Future<List<MangaInstalledPluginSummary>> installedPlugins() async => installed.values.toList();

  @override
  Future<List<MangaExtensionRepoSummary>> extensionRepos() async {
    reads++;
    return [
      MangaExtensionRepoSummary(
        id: 'catalog',
        url: Uri.parse('https://repo.example.com/catalog.json'),
        plugins: [
          for (final (id, name, language) in entries)
            MangaCatalogPlugin(
              id: id, name: name, languages: [language],
              version: const MangaPluginVersion(2, 0, 0),
              url: Uri.parse('https://repo.example.com/$id.sxdmanga'),
              sha256: '0' * 64, size: 200,
              summary: id == 'sample.ocean' ? '收录海洋主题漫画' : '',
              changelog: id == 'sample.library' ? '新增分类筛选\n修复翻页\n修复章节排序\n更新封面' : '',
            ),
        ],
      ),
    ];
  }

  @override
  Future<void> installPlugin(String repoId, String pluginId, {MangaPluginVersion? expectedVersion}) async {
    calls.add(pluginId);
    if (calls.length == 2) await pause.future;
    if (fail == pluginId) throw StateError('不可回显的合成错误');
    final old = installed[pluginId]!.manifest;
    final next = _manifest(
      2, id: old.id, name: old.name, language: old.sources.single.language, expand: pluginId == 'sample.review',
    );
    if (repoId != 'catalog' || next.version != expectedVersion) throw StateError('目录已更改');
    final diff = next.scope.difference(old.scope);
    installed[pluginId] = MangaInstalledPluginSummary(
      repoId: repoId, enabled: true, manifest: diff.isEmpty ? next : old,
      pendingUpgrade: diff.isEmpty ? null : next, pendingExpandedScope: diff.isEmpty ? null : diff,
    );
  }

  @override
  Future<void> approvePluginUpgrade(String pluginId, {MangaPluginVersion? expectedVersion}) async => approvals++;

  @override
  Future<void> setPluginEnabled(String pluginId, bool enabled, {MangaPluginVersion? expectedVersion}) async {
    toggleCalls.add((pluginId, enabled, expectedVersion));
    if (toggleCalls.length == 2 && togglePause != null) await togglePause!.future;
    if (toggleFail == pluginId) throw StateError('不可回显的启停错误');
    final current = installed[pluginId]!;
    if (current.manifest.version != expectedVersion) throw StateError('版本已更改');
    installed[pluginId] = MangaInstalledPluginSummary(
      repoId: current.repoId,
      enabled: enabled,
      manifest: current.manifest,
      pendingUpgrade: current.pendingUpgrade,
      pendingExpandedScope: current.pendingExpandedScope,
      previousVersion: current.previousVersion,
      bundled: current.bundled,
      revoked: current.revoked,
      corrupted: current.corrupted,
    );
  }
}

class _QueueWorkspace extends Fake implements MangaWorkspacePort {
  final events = StreamController<List<MangaDownloadTask>>();
  final tasks = [
    for (var i = 1; i <= 3; i++)
      MangaDownloadTask(
        chapterId: i, mangaId: 7, instanceId: 'js_99', title: '星图', chapterName: '第$i话',
        updatedAt: DateTime.utc(2026), completedPages: i == 1 ? 12 : 0, totalPages: 25,
        status: i == 1 ? MangaDownloadStatus.downloading : MangaDownloadStatus.queued,
      ),
  ];

  @override
  Stream<List<MangaDownloadTask>> watchDownloads() => events.stream;
  @override
  Future<MangaDownloadPreferences> downloadPreferences() async => const MangaDownloadPreferences();
  @override
  Future<MangaDownloadQuotaUsage> downloadQuota() async => const MangaDownloadQuotaUsage(quotaBytes: 2 << 30, usedBytes: 0);
  @override
  Future<void> pauseAllDownloads() async => _setStatus(MangaDownloadStatus.paused);
  @override
  Future<void> resumeAllDownloads() async => _setStatus(MangaDownloadStatus.queued);
  @override
  Future<void> moveDownload(int chapterId, int delta) async {
    final from = tasks.indexWhere((task) => task.chapterId == chapterId);
    tasks.insert((from + delta).clamp(0, tasks.length - 1), tasks.removeAt(from));
    events.add(tasks.toList());
  }

  void _setStatus(MangaDownloadStatus status) {
    for (var i = 0; i < tasks.length; i++) {
      tasks[i] = tasks[i].copyWith(status: status);
    }
    events.add(tasks.toList());
  }
}

void main() {
  late _Workspace workspace;
  late MangaTestRuntime runtime;
  late _Bridge bridge;

  setUp(() {
    workspace = _Workspace();
    bridge = _Bridge();
    runtime = MangaTestRuntime(MangaService(workspace: workspace, publisher: _Publisher(), challengeBridge: bridge));
    addTearDown(runtime.manga.dispose);
  });

  Future<void> open(WidgetTester tester, {bool narrow = false}) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = narrow ? const Size(360, 730) : const Size(411, 870);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(narrow ? 1.3 : 1)),
          child: child!,
        ),
        home: MangaPage(runtime: runtime),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, String label, {bool tooltip = false}) async {
    final target = tooltip ? find.byTooltip(label) : find.text(label);
    if (target.hitTestable().evaluate().isEmpty) {
      await tester.ensureVisible(target);
      await tester.pumpAndSettle();
    }
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  const address = 'https://repo.example.com/catalog.json';
  Future<void> listenForRepo(WidgetTester tester, MangaTestRuntime runtime, _RepoLinks port) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final context = tester.element(find.byType(Navigator).first);
    final inbox = MangaOAuthInbox(
      canConsume: () => tester.binding.lifecycleState == AppLifecycleState.resumed,
      openService: () async => runtime.manga,
      onResult: (message) => fail('不应当作授权回调'),
      onAddRepo: (link) => openMangaAddRepoLink(
        context, runtime, runtime.manga, link,
        canConsume: () => tester.binding.lifecycleState == AppLifecycleState.resumed,
      ),
    );
    addTearDown(port.events.close);
    addTearDown(inbox.dispose);
    await inbox.listen(port);
  }

  testWidgets('仓库深链取消不写入，明确确认后才固定本次验签公钥', (tester) async {
    workspace.official = false;
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: const Scaffold(body: Text('原页面'))));
    final port = _RepoLinks();
    await listenForRepo(tester, runtime, port);
    final link = Uri(scheme: 'superxd-manga', host: 'add-repo', queryParameters: {
      'url': address, 'fingerprint': workspace.signer.fingerprint.toLowerCase(),
    });
    port.events.add(link);
    await tester.pumpAndSettle();
    expect(workspace.expectedFingerprint, workspace.signer.fingerprint);
    expect(find.text('信任第三方扩展仓库？'), findsOneWidget);
    expect(find.text('合成仓库'), findsOneWidget);
    expect(find.text('包含 1 个扩展'), findsOneWidget);
    expect(find.text(workspace.signer.formattedFingerprint), findsOneWidget);
    expect(workspace.repos, isEmpty);
    port.events.add(link);
    await tap(tester, '取消');
    expect(find.text('原页面'), findsOneWidget);
    expect(workspace.inspections, 1);
    expect(workspace.repos, isEmpty);
    expect(workspace.pinnedKey, isNull);
    port.events.add(link);
    await tester.pumpAndSettle();
    await tap(tester, '信任并添加');
    expect(workspace.repos, [Uri.parse(address)]);
    expect(workspace.pinnedKey, workspace.signer);
    expect(find.text('已添加扩展仓库'), findsOneWidget);
    expect(find.text('原页面'), findsOneWidget);
  });

  testWidgets('仓库深链先解锁再检查，后台返回复用现有锁，不重复询问密码', (tester) async {
    final locked = _LockedRepoWorkspace();
    final runtime = MangaTestRuntime(MangaService(workspace: locked, publisher: _Publisher()));
    addTearDown(runtime.manga.dispose);
    final port = _RepoLinks();
    final link = Uri(scheme: 'superxd-manga', host: 'add-repo', queryParameters: {'url': address});
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: const Scaffold()));
    await listenForRepo(tester, runtime, port);
    port.events.add(link);
    await tester.pumpAndSettle();
    expect(find.text('漫画已锁定'), findsOneWidget);
    expect(locked.inspections, 0);
    for (final digit in '0000'.split('')) {
      await tap(tester, digit);
    }
    await tap(tester, '解锁');
    expect(find.text('密码错误，请重试'), findsOneWidget);
    expect(locked.inspections, 0);
    Future<void> unlock() async {
      for (final digit in '6789'.split('')) {
        await tap(tester, digit);
      }
      await tap(tester, '解锁');
    }
    await unlock();
    expect(locked.inspections, 1);
    await tap(tester, '取消');
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: MangaPage(runtime: runtime)));
    await tester.pumpAndSettle();
    await unlock();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    port.events.add(link);
    await tester.pumpAndSettle();
    expect(find.text('漫画已锁定'), findsOneWidget);
    expect(locked.inspections, 1);
    await unlock();
    expect(locked.inspections, 2);
    expect(find.text('添加官方扩展仓库？'), findsOneWidget);
    await tap(tester, '同意并添加');
    expect(locked.repos, [Uri.parse(address)]);
    expect(locked.pinnedKey, isNull);
    expect(find.byType(MangaPage), findsOneWidget);
  });

  Future<_Extensions> extensions(WidgetTester tester, {bool narrow = false, void Function(_Extensions)? setup}) async {
    final plugins = _Extensions();
    setup?.call(plugins);
    runtime = MangaTestRuntime(MangaService(workspace: plugins, publisher: _Publisher()));
    addTearDown(runtime.manga.dispose);
    await open(tester, narrow: narrow);
    await tap(tester, '浏览');
    await tap(tester, '扩展');
    return plugins;
  }

  testWidgets('扩展支持中文、拼音首字母、英文、编号和已安装图源搜索，按语言筛选并重置', (tester) async {
    final plugins = await extensions(tester);
    final reads = plugins.reads;
    Future<void> search(String value) async {
      await tester.enterText(find.byType(TextField), value);
      await tester.pumpAndSettle();
    }
    expect(find.text('搜索扩展'), findsOneWidget);
    await tap(tester, '中文');
    expect(find.text('星图'), findsOneWidget);
    expect(find.text('North'), findsNothing);
    expect(find.text('Ocean'), findsNothing);
    expect(find.text('全部更新 (2)'), findsOneWidget);
    await tap(tester, '英语');
    expect(find.text('星图'), findsNothing);
    expect(find.text('North'), findsOneWidget);
    expect(find.text('Ocean'), findsOneWidget);
    await tap(tester, '全部');
    for (final keyword in ['星圖', 'ｘｔ', 'sample.books']) {
      await search(keyword);
      expect(find.text('星图'), findsOneWidget);
      expect(find.text('North'), findsNothing);
      expect(find.text('Ocean'), findsNothing);
    }
    await search('合成书库');
    expect(find.text('North'), findsOneWidget);
    expect(find.text('Ocean'), findsNothing);
    await search('OCEAN');
    expect(find.text('Ocean'), findsOneWidget);
    await tap(tester, '中文');
    expect(find.text('没有匹配的扩展'), findsOneWidget);
    await tap(tester, '重置筛选');
    expect(find.text('星图'), findsOneWidget);
    expect(find.text('Ocean'), findsOneWidget);
    expect(plugins.reads, reads);
  });

  testWidgets('可安装扩展显示简介，升级前在详情预览多行更新说明', (tester) async {
    final plugins = await extensions(tester);
    await tap(tester, '英语');
    final summary = find.text('收录海洋主题漫画');
    expect(summary, findsOneWidget);
    expect(tester.getTopLeft(summary).dy, greaterThan(tester.getTopLeft(find.text('Ocean')).dy));
    final changes = find.text('新增分类筛选\n修复翻页\n修复章节排序\n更新封面');
    expect(changes, findsNothing);
    await tap(tester, 'North');
    expect(tester.widget<Text>(changes).maxLines, 3);
    await tap(tester, '展开更新说明');
    expect(tester.widget<Text>(changes).maxLines, isNull);
    await tap(tester, '收起');
    expect(tester.widget<Text>(changes).maxLines, 3);
    expect(find.widgetWithText(FilledButton, '更新'), findsOneWidget);
    expect(plugins.calls, isEmpty);
  });

  testWidgets('全部更新逐个下载，两个生效，一个新增权限保留旧版待审', (tester) async {
    final plugins = await extensions(tester);
    final reads = plugins.reads;
    await tester.tap(find.text('全部更新 (3)'));
    await tester.pump();
    await tester.pump();
    expect(find.text('更新中 1/3'), findsOneWidget);
    await tester.tap(find.text('更新中 1/3'));
    await tester.tap(find.text('星图'));
    await tester.pump();
    expect(find.text('启用扩展'), findsNothing);
    expect(plugins.calls, ['sample.books', 'sample.library']);
    plugins.pause.complete();
    await tester.pumpAndSettle();
    expect(plugins.calls, ['sample.books', 'sample.library', 'sample.review']);
    expect(plugins.reads, reads + 1);
    expect(plugins.approvals, 0);
    expect(find.text('待审更新'), findsOneWidget);
    expect(find.text('已更新 2 个扩展，1 个需确认新增权限'), findsOneWidget);
    expect(plugins.installed['sample.review']!.manifest.version.major, 1);
    expect(plugins.installed['sample.review']!.pendingUpgrade!.version.major, 2);
    await tester.enterText(find.byType(TextField), 'NORTH');
    await tester.pumpAndSettle();
    expect(find.text('待审更新'), findsNothing);
    expect(find.text('North'), findsOneWidget);
  });

  testWidgets('全部更新只处理筛选结果，部分失败继续并保留失败项', (tester) async {
    final plugins = await extensions(tester);
    plugins.fail = 'sample.books';
    plugins.pause.complete();
    await tap(tester, '中文');
    await tap(tester, '全部更新 (2)');
    expect(plugins.calls, ['sample.books', 'sample.review']);
    expect(find.text('已更新 0 个扩展，1 个需确认新增权限，1 个更新失败'), findsOneWidget);
    expect(find.text('全部更新 (1)'), findsOneWidget);
    expect(find.textContaining('合成错误'), findsNothing);
    expect(plugins.approvals, 0);
  });

  testWidgets('全部停用与全部启用只处理筛选结果，须确认、清验证标记、部分失败不阻断且不批准待审权限', (tester) async {
    final plugins = await extensions(tester, setup: (plugins) {
      final review = plugins.installed['sample.review']!;
      final next = _manifest(2, id: 'sample.review', name: '新月', language: 'zh', expand: true);
      plugins.installed['sample.review'] = MangaInstalledPluginSummary(
        repoId: review.repoId,
        enabled: true,
        manifest: review.manifest,
        pendingUpgrade: next,
        pendingExpandedScope: next.scope.difference(review.manifest.scope),
      );
    });
    final booksSource = plugins.installed['sample.books']!.manifest.sources.single.instanceId;
    runtime.manga.setNeedsVerification(booksSource, true);
    await tap(tester, '中文');
    expect(find.text('全部停用 (2)'), findsOneWidget);
    expect(find.textContaining('全部启用'), findsNothing);

    await tap(tester, '全部停用 (2)');
    expect(find.text('停用 2 个扩展？'), findsOneWidget);
    expect(find.text('这些扩展未完成的下载会取消。'), findsOneWidget);
    await tap(tester, '取消');
    expect(plugins.toggleCalls, isEmpty);
    expect(runtime.manga.needsVerification(booksSource), isTrue);

    plugins.togglePause = Completer<void>();
    await tap(tester, '全部停用 (2)');
    await tester.tap(find.widgetWithText(FilledButton, '停用'));
    await tester.pump();
    await tester.pump();
    expect(find.text('停用中 1/2'), findsOneWidget);
    await tester.tap(find.text('星图'));
    await tester.pump();
    expect(find.text('启用扩展'), findsNothing);
    plugins.togglePause!.complete();
    await tester.pumpAndSettle();

    expect(plugins.toggleCalls.map((call) => (call.$1, call.$2, call.$3?.major)).toList(), [
      ('sample.review', false, 1),
      ('sample.books', false, 1),
    ]);
    expect(find.text('已停用 2 个扩展'), findsOneWidget);
    expect(runtime.manga.needsVerification(booksSource), isFalse);
    expect(plugins.installed['sample.library']!.enabled, isTrue);
    expect(find.text('全部启用 (2)'), findsOneWidget);
    expect(find.textContaining('全部停用'), findsNothing);

    plugins.togglePause = null;
    plugins.toggleCalls.clear();
    plugins.toggleFail = 'sample.books';
    await tap(tester, '全部启用 (2)');
    expect(find.text('启用 2 个扩展？'), findsOneWidget);
    expect(find.text('所选图源可收到搜索词和阅读、下载请求。'), findsOneWidget);
    expect(find.text('含待审更新的扩展仅启用当前版本，新增权限需单独批准。'), findsOneWidget);
    expect(find.text('星图 1.0.0'), findsOneWidget);
    expect(find.text('新月 1.0.0'), findsOneWidget);
    expect(find.textContaining('example.com/books'), findsWidgets);
    expect(find.textContaining('repo.example.com/books'), findsNothing);
    await tap(tester, '同意启用');

    expect(find.text('已启用 1 个扩展，1 个启用失败'), findsOneWidget);
    expect(find.textContaining('不可回显的启停错误'), findsNothing);
    expect(plugins.approvals, 0);
    expect(plugins.installed['sample.review']!.enabled, isTrue);
    expect(plugins.installed['sample.review']!.manifest.version.major, 1);
    expect(plugins.installed['sample.review']!.pendingUpgrade?.version.major, 2);
    expect(plugins.installed['sample.books']!.enabled, isFalse);
    expect(find.text('全部启用 (1)'), findsOneWidget);
    expect(find.text('全部停用 (1)'), findsOneWidget);
  });

  testWidgets('扩展批量选择支持长按、全选取消全选与反选，排除损坏与吊销项，窄屏大字不溢出且返回先退出多选', (tester) async {
    final plugins = await extensions(tester, narrow: true, setup: (plugins) {
      for (final id in ['sample.books', 'sample.review']) {
        final current = plugins.installed[id]!;
        plugins.installed[id] = MangaInstalledPluginSummary(
          repoId: current.repoId,
          enabled: false,
          manifest: current.manifest,
        );
      }
      plugins.installed['sample.revoked'] = MangaInstalledPluginSummary(
        repoId: 'catalog',
        enabled: false,
        revoked: true,
        manifest: _manifest(1, id: 'sample.revoked', name: '吊销源', language: 'zh'),
      );
      plugins.installed['sample.broken'] = MangaInstalledPluginSummary(
        repoId: 'catalog',
        enabled: false,
        corrupted: true,
        manifest: _manifest(1, id: 'sample.broken', name: '损坏源', language: 'zh'),
      );
    });
    expect(find.text('全部启用 (2)'), findsOneWidget);
    expect(find.text('全部停用 (1)'), findsOneWidget);
    expect(find.text('批量选择'), findsOneWidget);

    await tester.longPress(find.text('星图'));
    await tester.pumpAndSettle();
    expect(find.text('已选 1 项'), findsOneWidget);
    expect(find.text('启用 (1)'), findsOneWidget);
    expect(find.text('停用 (0)'), findsOneWidget);
    expect(find.text('签名仓库'), findsNothing);

    await tap(tester, '吊销源');
    await tap(tester, 'sample.broken');
    expect(find.text('已选 1 项'), findsOneWidget);

    await tap(tester, '全选');
    expect(find.text('已选 3 项'), findsOneWidget);
    expect(find.text('启用 (2)'), findsOneWidget);
    expect(find.text('停用 (1)'), findsOneWidget);
    expect(find.text('取消全选'), findsOneWidget);

    await tap(tester, '反选');
    expect(find.text('已选 0 项'), findsOneWidget);
    expect(find.text('全选'), findsOneWidget);

    await tap(tester, '全选');
    expect(find.text('已选 3 项'), findsOneWidget);
    await tap(tester, '取消全选');
    expect(find.text('已选 0 项'), findsOneWidget);

    await tap(tester, '星图');
    await tap(tester, 'North');
    expect(find.text('已选 2 项'), findsOneWidget);
    expect(find.text('启用 (1)'), findsOneWidget);
    expect(find.text('停用 (1)'), findsOneWidget);

    await tap(tester, '启用 (1)');
    expect(find.text('启用 1 个扩展？'), findsOneWidget);
    await tap(tester, '同意启用');
    expect(find.text('已启用 1 个扩展'), findsOneWidget);
    expect(plugins.installed['sample.books']!.enabled, isTrue);
    expect(plugins.installed['sample.review']!.enabled, isFalse);
    expect(plugins.installed['sample.library']!.enabled, isTrue);
    expect(find.text('已选 0 项'), findsNothing);

    await tap(tester, '批量选择');
    expect(find.text('已选 0 项'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('已选 0 项'), findsNothing);
    expect(find.byType(MangaExtensionsPage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('全部更新进行中阻止并发批量启停与进入批量选择', (tester) async {
    final plugins = await extensions(tester);
    await tester.tap(find.text('全部更新 (3)'));
    await tester.pump();
    await tester.pump();
    expect(find.text('更新中 1/3'), findsOneWidget);
    await tester.tap(find.text('全部停用 (3)'));
    await tester.tap(find.text('批量选择'));
    await tester.longPress(find.text('星图'));
    await tester.pump();
    expect(find.text('停用 3 个扩展？'), findsNothing);
    expect(find.text('已选 0 项'), findsNothing);
    expect(find.text('已选 1 项'), findsNothing);
    expect(plugins.toggleCalls, isEmpty);
    plugins.pause.complete();
    await tester.pumpAndSettle();
  });

  testWidgets('扩展安装、启用、权限扩大均须用户确认，支持回退与卸载', (tester) async {
    await open(tester);
    await tap(tester, '浏览');
    await tap(tester, '扩展');
    expect(find.byType(MangaExtensionsPage), findsOneWidget);
    expect(find.text('启用扩展'), findsNothing);
    await tap(tester, '合成扩展');
    expect(workspace.enabled, isFalse);
    await tap(tester, '启用扩展');
    await tap(tester, '取消');
    expect(workspace.enabled, isFalse);
    await tap(tester, '启用扩展');
    await tap(tester, '同意启用');
    expect(workspace.enabled, isTrue);
    await tap(tester, '添加签名仓库');
    await tester.enterText(find.widgetWithText(TextField, '仓库地址'), 'https://repo.example.com/catalog.json');
    await tap(tester, '检查仓库');
    expect(find.text('添加官方扩展仓库？'), findsOneWidget);
    expect(find.text('官方签名'), findsOneWidget);
    expect(find.text(workspace.signer.formattedFingerprint), findsOneWidget);
    await tap(tester, '取消');
    expect(workspace.repos, isEmpty);
    await tap(tester, '检查仓库');
    await tap(tester, '同意并添加');
    expect(workspace.repos, hasLength(1));
    expect(workspace.pinnedKey, isNull);
    expect(workspace.expectedFingerprint, isNull);
    await tap(tester, 'repo.example.com');
    expect(find.text('官方签名'), findsOneWidget);
    expect(find.text(workspace.signer.formattedFingerprint), findsOneWidget);
    await tap(tester, '关闭', tooltip: true);
    await tap(tester, '刷新仓库', tooltip: true);
    await tap(tester, '同意连接');
    expect(workspace.refreshed, 1);
    await tap(tester, '合成扩展');
    await tester.tap(find.widgetWithText(FilledButton, '更新'));
    await tester.pumpAndSettle();
    await tap(tester, '更新扩展');
    expect(find.text('待审更新'), findsOneWidget);
    expect(find.text('新增权限'), findsOneWidget);
    await tap(tester, '合成扩展');
    await tap(tester, '审核 2.0.0 新增权限');
    expect(find.textContaining('repo.example.com/books'), findsOneWidget);
    await tap(tester, '取消');
    expect(workspace.approved, isFalse);
    await tap(tester, '审核 2.0.0 新增权限');
    await tap(tester, '批准升级');
    expect(workspace.approved, isTrue);
    await tap(tester, '合成扩展');
    await tap(tester, '回退至 1.0.0');
    await tap(tester, '回退');
    expect(workspace.approved, isFalse);
    await tap(tester, '合成扩展');
    await tap(tester, '卸载扩展');
    await tap(tester, '卸载');
    expect(workspace.removed, isTrue);
  });

  testWidgets('第三方仓库核对指纹后才固定公钥，可在更多页复制、刷新和确认移除', (tester) async {
    workspace.official = false;
    final key = workspace.signer;
    const address = 'https://repo.example.com/catalog.json';
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = call.arguments['text'] as String;
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await open(tester, narrow: true);
    await tap(tester, '浏览');
    await tap(tester, '扩展');
    await tap(tester, '添加签名仓库');
    await tester.enterText(find.widgetWithText(TextField, '仓库地址'), 'http://repo.example.com/catalog.json');
    await tap(tester, '检查仓库');
    expect(workspace.inspections, 0);
    await tap(tester, '请填写不含凭据或查询参数的公网 HTTPS 地址');
    await tester.enterText(find.widgetWithText(TextField, '仓库地址'), address);
    await tester.enterText(find.byType(TextField).last, '0' * 64);
    workspace.inspectionError = MangaRepoErrors.fingerprintMismatch;
    await tap(tester, '检查仓库');
    expect(find.text(MangaRepoErrors.fingerprintMismatch.message), findsOneWidget);
    expect(find.text('信任并添加'), findsNothing);
    expect(workspace.repos, isEmpty);
    await tap(tester, MangaRepoErrors.fingerprintMismatch.message);
    workspace.inspectionError = null;
    await tester.enterText(find.byType(TextField).last, key.formattedFingerprint);
    await tap(tester, '检查仓库');
    expect(workspace.expectedFingerprint, key.formattedFingerprint);
    expect(find.text('信任第三方扩展仓库？'), findsOneWidget);
    expect(find.text('合成仓库'), findsOneWidget);
    expect(find.text('第三方仓库'), findsOneWidget);
    expect(find.text('非官方审核'), findsOneWidget);
    expect(find.text('包含 1 个扩展'), findsOneWidget);
    expect(find.text('目录版本 v2'), findsOneWidget);
    expect(find.widgetWithText(SelectableText, key.formattedFingerprint), findsOneWidget);
    await tap(tester, '取消');
    expect(workspace.repos, isEmpty);
    await tap(tester, '检查仓库');
    await tap(tester, '信任并添加');
    expect(workspace.repos, [Uri.parse(address)]);
    expect(workspace.pinnedKey, key);
    expect(findDotted('第三方 · v2 · 指纹 ${key.fingerprint.substring(0, 4)}…${key.fingerprint.substring(60)}'), findsOneWidget);
    await tap(tester, '更多');
    await tap(tester, '扩展仓库');
    await tap(tester, '合成仓库');
    expect(find.text('第三方已固定公钥'), findsOneWidget);
    expect(find.textContaining('demo'), findsOneWidget);
    expect(find.text(address), findsOneWidget);
    expect(find.text(key.formattedFingerprint), findsOneWidget);
    await tap(tester, '复制指纹');
    expect(copied, key.formattedFingerprint);
    await tap(tester, '已复制公钥指纹');
    await tap(tester, '刷新仓库');
    await tap(tester, '同意连接');
    expect(workspace.refreshed, 1);
    await tap(tester, '合成仓库');
    await tap(tester, '移除仓库');
    await tap(tester, '取消');
    expect(workspace.repos, isNotEmpty);
    await tap(tester, '移除仓库');
    await tap(tester, '移除');
    expect(workspace.repos, isEmpty);
    expect(workspace.removed, isFalse);
    expect(find.text('合成仓库'), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tap(tester, '浏览');
    expect(find.text('合成仓库'), findsNothing);
    expect(find.text('合成扩展'), findsOneWidget);
  });

  testWidgets('缓存失效后详情仍可核对本机固定的公钥，扩展数量标为未知', (tester) async {
    workspace.official = false;
    workspace.cached = false;
    workspace.repos.add(Uri.parse('https://repo.example.com/catalog.json'));
    workspace.pinnedKey = workspace.signer;
    await open(tester);
    await tap(tester, '浏览');
    await tap(tester, '扩展');
    await tap(tester, '合成仓库');
    expect(find.text('第三方已固定公钥'), findsOneWidget);
    expect(find.text('扩展数量未知'), findsOneWidget);
    expect(find.text(workspace.signer.formattedFingerprint), findsOneWidget);
    expect(find.text('移除仓库'), findsOneWidget);
  });

  testWidgets('其他仓库即使同名同编号也不能提供已安装扩展的升级', (tester) async {
    workspace.installedRepo = 'other';
    workspace.repos.add(Uri.parse('https://catalog.example.org/list'));
    await open(tester);
    await tap(tester, '浏览');
    await tap(tester, '扩展');
    expect(find.text('合成扩展'), findsOneWidget);
    expect(find.text('可更新'), findsNothing);
    await tap(tester, '合成扩展');
    expect(find.widgetWithText(FilledButton, '更新'), findsNothing);
  });

  testWidgets('无扩展时引导回图源或经签名仓库安装，未确认前不安装', (tester) async {
    workspace.removed = true;
    await open(tester, narrow: true);
    await tap(tester, '浏览');
    await tap(tester, '扩展');
    await tap(tester, '添加自托管服务');
    expect(find.text('本地图源'), findsOneWidget);
    await tap(tester, '扩展');
    await tap(tester, '安装签名扩展');
    await tester.enterText(find.byType(TextField).first, 'https://repo.example.com/catalog.json');
    await tap(tester, '检查仓库');
    await tap(tester, '同意并添加');
    await tap(tester, '合成扩展');
    await tap(tester, '安装');
    expect(workspace.removed, isTrue);
    await tap(tester, '安装扩展');
    expect(workspace.removed, isFalse);
    expect(workspace.enabled, isFalse);
    expect(find.text('已安装'), findsOneWidget);
  });

  testWidgets('损坏扩展只展示稳定标识和卸载，不显示授权或偏好', (tester) async {
    workspace.corrupted = true;
    await open(tester);
    await tap(tester, '浏览');
    await tap(tester, '扩展');
    expect(find.text('sample.catalog'), findsOneWidget);
    await tap(tester, 'sample.catalog');
    expect(find.text('扩展损坏，请卸载后重装'), findsOneWidget);
    expect(find.text('启用扩展'), findsNothing);
    expect(find.byTooltip('图源偏好'), findsNothing);
    await tap(tester, '卸载扩展');
    await tap(tester, '卸载');
    expect(workspace.removed, isTrue);
  });

  testWidgets('浏览页可进扩展，敏感偏好遮罩并与非敏感选项一起保存', (tester) async {
    await open(tester, narrow: true);
    await tap(tester, '浏览');
    await tap(tester, '扩展');
    await tap(tester, '合成扩展');
    await tap(tester, '图源偏好', tooltip: true);
    final input = find.byWidgetPredicate((w) => w is TextField && w.obscureText);
    expect(input, findsOneWidget);
    expect(find.text('选择译本语言'), findsOneWidget);
    expect(find.text('zh'), findsNothing);
    await tester.enterText(input, 'synthetic-new');
    await tap(tester, '彩色');
    await tap(tester, '中文');
    expect(find.text('ja'), findsNothing);
    await tap(tester, '日文');
    await tap(tester, '保存');
    expect(workspace.saved, {'auth': 'synthetic-new', 'color': 'true', 'language': 'ja'});
  });

  testWidgets('全局搜源即时分组，单源重试不丢其他结果，支持入架和详情', (tester) async {
    await open(tester);
    await tap(tester, '浏览');
    await tap(tester, '全局搜源', tooltip: true);
    expect(find.byType(MangaGlobalSearchPage), findsOneWidget);
    expect(find.byIcon(CampusIcons.search), findsOneWidget);
    expect(workspace.scopes, isEmpty);
    await tester.enterText(find.byType(TextField), 'ｘｔ');
    await tester.tap(find.byTooltip('搜索'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 220));
    expect(find.text('本机星图'), findsOneWidget);
    expect(find.byTooltip('取消搜索'), findsOneWidget);
    workspace.search.complete();
    await tester.pumpAndSettle();
    await tap(tester, '重试');
    expect(workspace.scopes, [
      {'local', 'js_99'},
      {'js_99'},
    ]);
    expect(find.text('本机星图'), findsOneWidget);
    await tester.tap(find.text('加入书架').last);
    await tester.pumpAndSettle();
    expect(workspace.favorite, isTrue);
    expect(find.text('已在书架'), findsOneWidget);
    expect(find.text('加入书架'), findsOneWidget);
    await tap(tester, '远端星图');
    expect(find.byType(MangaDetailPage), findsOneWidget);
    await tap(tester, '返回', tooltip: true);
    await tester.tap(find.text('本地').first);
    await tester.pumpAndSettle();
    await tap(tester, '筛选');
    expect(find.text('按连载状态查找'), findsOneWidget);
    await tap(tester, '不限');
    expect(find.text('ongoing'), findsNothing);
    expect(find.text('完结'), findsOneWidget);
    await tap(tester, '连载');
    await tap(tester, '应用筛选');
    expect(workspace.filters, {'state': 'ongoing'});
    expect(workspace.filterRequests, isEmpty);
  });

  Future<void> openDynamicFilters(WidgetTester tester) async {
    workspace.enabled = true;
    workspace.dynamicFilters = Completer<List<MangaPluginFilterDef>>();
    await open(tester, narrow: true);
    await tap(tester, '浏览');
    await tap(tester, '合成书库');
    expect(workspace.filterRequests, isEmpty);
    await tester.tap(find.byTooltip('筛选'));
    await tester.pump();
    expect(workspace.filterRequests, [_manifest(1).sources.single.instanceId]);
  }

  const dynamicSort = MangaPluginFilterDef(
    id: 'rank', label: '站内排名', type: MangaPluginFilterType.sort,
    options: ['week'], optionLabels: {'week': '本周热门'}, hint: '按热度排名',
  );

  testWidgets('全局搜源不预取动态选项，单选图源后点筛选才加载', (tester) async {
    workspace.dynamicFilters = Completer<List<MangaPluginFilterDef>>()..complete([dynamicSort]);
    workspace.search.complete();
    await open(tester);
    await tap(tester, '浏览');
    await tap(tester, '全局搜源', tooltip: true);
    await tester.enterText(find.byType(TextField), '星图');
    await tap(tester, '搜索', tooltip: true);
    expect(workspace.scopes.single, {'local', 'js_99'});
    await tester.tap(find.text('本地').first);
    await tester.pumpAndSettle();
    expect(workspace.filterRequests, isEmpty);
    await tap(tester, '筛选');
    expect(workspace.filterRequests, ['js_99']);
    expect(find.text('按热度排名'), findsOneWidget);
    await tap(tester, '不限');
    await tap(tester, '本周热门');
    await tap(tester, '应用筛选');
    expect(workspace.filters, {'rank': 'week'});
    workspace.dynamicFilters = Completer<List<MangaPluginFilterDef>>()..complete([]);
    await tap(tester, '已筛选');
    expect(find.text('已筛选'), findsNothing);
    expect(find.text('暂无筛选项'), findsOneWidget);
  });

  testWidgets('无静态筛选的目录按需加载选项，显示说明和选项名，向图源传原始值', (tester) async {
    await openDynamicFilters(tester);
    workspace.dynamicFilters!.complete([dynamicSort]);
    await tester.pumpAndSettle();
    expect(find.text('按热度排名'), findsOneWidget);
    await tap(tester, '不限');
    expect(find.text('week'), findsNothing);
    await tap(tester, '本周热门');
    await tap(tester, '应用筛选');
    expect(workspace.filters, {'rank': 'week'});
    expect(workspace.filterRequests, hasLength(1));
  });

  testWidgets('加载动态筛选时离开目录会取消请求，迟到结果不弹窗', (tester) async {
    await openDynamicFilters(tester);
    await tap(tester, '返回', tooltip: true);
    expect(workspace.filtersCancelled, isTrue);
    workspace.dynamicFilters!.complete([dynamicSort]);
    await tester.pumpAndSettle();
    expect(find.text('应用筛选'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  final remote = MangaRemoteCoverRef(
    uri: Uri.parse('https://cdn.example.com/book.png'),
    headers: const {'Referer': 'https://example.com/books'},
  );
  const path = 'test/fixtures/manga_native/page.png';

  testWidgets('扩展目录透传翻页游标，切页和离页撤销封面，忽略迟到结果', (tester) async {
    workspace.enabled = true;
    workspace.cover = remote;
    await open(tester);
    await tap(tester, '浏览');
    await tap(tester, '合成书库');
    expect(find.text('上册'), findsOneWidget);
    expect(workspace.covers.single.ref, same(remote));
    expect(workspace.covers.single.id, _manifest(1).sources.single.instanceId);
    await tap(tester, '下一页');
    expect(find.text('下册'), findsOneWidget);
    expect(find.text('下一页'), findsNothing);
    expect(workspace.cancelledCovers, [0]);
    await tap(tester, '上一页');
    expect(workspace.cursors, [null, 'opaque-2', null]);
    await tap(tester, '返回', tooltip: true);
    expect(workspace.cancelledCovers, [0, 1, 2]);
    for (final request in workspace.covers) {
      request.result.complete(path);
    }
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('已有书封跳过解析，替换图源时撤销旧请求，同源同请求头首帧复用路径', (tester) async {
    Future<void> show(String id, {String? local, MangaRemoteCoverRef? ref}) => tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        home: MangaRemoteCover(service: runtime.manga, instanceId: id, remote: ref ?? remote, localPath: local),
      ),
    );
    String? current() => tester.widget<MangaCover>(find.byType(MangaCover)).path;
    await show('first', local: path);
    expect(current(), path);
    expect(workspace.covers, isEmpty);
    await show('first');
    expect(current(), isNull);
    await show('second');
    expect(workspace.cancelledCovers, [0]);
    workspace.covers.first.result.complete(path);
    await tester.pump();
    expect(current(), isNull);
    workspace.covers.last.result.complete(path);
    await tester.pump();
    expect(current(), path);
    await show('second', ref: MangaRemoteCoverRef(uri: remote.uri));
    expect(current(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await show('second', ref: MangaRemoteCoverRef(uri: remote.uri, headers: remote.headers));
    expect(current(), path);
    workspace.covers.last.result.complete(null);
    await tester.pump();
    expect(current(), isNull);
    final keyA = MangaImageDecryptSpec.fromJson({'algorithm': 'aes-cbc', 'key': 'key-a', 'ivPrefixBytes': 16});
    final keyB = MangaImageDecryptSpec.fromJson({'algorithm': 'aes-cbc', 'key': 'key-b', 'ivPrefixBytes': 16});
    await show('second', ref: MangaRemoteCoverRef(uri: remote.uri, headers: remote.headers, decrypt: keyA));
    workspace.covers.last.result.complete(path);
    await tester.pump();
    expect(current(), path);
    final beforeKeyChange = workspace.covers.length;
    await show('second', ref: MangaRemoteCoverRef(uri: remote.uri, headers: remote.headers, decrypt: keyB));
    expect(workspace.covers.length, beforeKeyChange + 1);
    expect(current(), isNull);
    await show('first');
    expect(current(), isNull);
  });

  testWidgets('取消全局搜源时保留已到达书名并停止该分组的封面请求', (tester) async {
    workspace.cover = remote;
    await open(tester);
    await tap(tester, '浏览');
    await tap(tester, '全局搜源', tooltip: true);
    await tester.tap(find.byTooltip('搜索'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 180));
    expect(workspace.covers.single.id, 'js_99');
    await tap(tester, '取消搜索', tooltip: true);
    expect(workspace.cancelledCovers, [0]);
    workspace.search.complete();
    workspace.covers.single.result.complete(path);
    await tester.pumpAndSettle();
    expect(find.text('远端星图'), findsOneWidget);
    expect(tester.widgetList<MangaCover>(find.byType(MangaCover)).every((cover) => cover.path == null), isTrue);
  });

  testWidgets('取消搜索后保留已到达结果，迟到的图源失败不覆盖页面', (tester) async {
    await open(tester, narrow: true);
    await tap(tester, '浏览');
    await tap(tester, '全局搜源', tooltip: true);
    await tester.tap(find.byTooltip('搜索'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 180));
    await tap(tester, '取消搜索', tooltip: true);
    expect(workspace.searchCancelled, isTrue);
    workspace.search.complete();
    await tester.pumpAndSettle();
    expect(find.text('本机星图'), findsOneWidget);
    expect(find.text('重试'), findsNothing);
  });

  testWidgets('分级收紧须确认，离开前台更新页时取消在途请求', (tester) async {
    await open(tester, narrow: true);
    await tap(tester, '浏览');
    await tap(tester, '图源筛选', tooltip: true);
    await tap(tester, '青少年');
    await tap(tester, '全年龄');
    await tap(tester, '取消');
    expect(workspace.settings.maxContentRating, ContentRating.teen);
    await tap(tester, '青少年');
    await tap(tester, '全年龄');
    await tap(tester, '确认调整');
    expect(workspace.settings.maxContentRating, ContentRating.everyone);
    await tap(tester, '关闭', tooltip: true);
    await tap(tester, '更新');
    await tap(tester, '检查更新', tooltip: true);
    await tap(tester, '浏览');
    expect(workspace.updateCancelled, isTrue);
  });

  testWidgets('按图源选书迁移对比和低置信警示，取消后未写入，确认后可撤销', (tester) async {
    await open(tester, narrow: true);
    await tap(tester, '浏览');
    await tap(tester, '迁移');
    await tap(tester, '本地');
    expect(workspace.queriedSource, MihonSourceId.local);
    await tap(tester, '星图');
    expect(find.byType(MangaMigrationPage), findsOneWidget);
    await tap(tester, '按书名搜索');
    await tap(tester, '异名书');
    expect(find.text('低置信'), findsOneWidget);
    expect(find.text('部分话号缺失'), findsOneWidget);
    expect(find.text('标题相似度 20%'), findsOneWidget);
    await tap(tester, '保留原书收藏');
    await tap(tester, '迁移到此书');
    await tap(tester, '取消');
    expect(workspace.options, isNull);
    await tap(tester, '迁移到此书');
    await tap(tester, '确认迁源');
    expect(workspace.options?.keepOriginal, isFalse);
    await tap(tester, '完成');
    expect(find.text('最近迁移'), findsOneWidget);
    await tap(tester, '撤销');
    await tap(tester, '取消');
    expect(workspace.rolledBack, isNull);
    await tap(tester, '撤销');
    await tap(tester, '确认撤销');
    expect(find.text('最近迁移'), findsNothing);
    expect(workspace.rolledBack, 42);
  });

  Future<void> pullLibrary(WidgetTester tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.drag(find.text('星图'), const Offset(0, 330));
  }

  testWidgets('书架下拉按收藏来源选择本地重扫或远端更新', (tester) async {
    workspace.localOnly = true;
    workspace.completeUpdate = true;
    await open(tester);
    await pullLibrary(tester);
    await tester.pumpAndSettle();
    expect(workspace.scans, 1);
    expect(workspace.checks, 0);
    expect(find.text('共 1 本，6 章'), findsOneWidget);

    workspace.localOnly = false;
    runtime.manga.refresh();
    await tester.pumpAndSettle();
    await pullLibrary(tester);
    await tester.pumpAndSettle();
    expect(workspace.scans, 1);
    expect(workspace.checks, 1);
    expect(find.text('更新 2 本，跳过 4 本，失败 1 本'), findsOneWidget);
  });

  testWidgets('书架下拉期间切换仅本机取消远端检查，再次下拉只重扫本地', (tester) async {
    final network = NetworkPreference(memory: FileNetworkModeMemory.memory());
    addTearDown(network.dispose);
    runtime = MangaTestRuntime(runtime.manga, network: network);
    await open(tester);
    await pullLibrary(tester);
    await tester.see(find.byTooltip('停止'));
    expect(workspace.checks, 1);
    expect(workspace.updateCancelled, isFalse);
    await network.setMode(NetworkMode.local);
    await tester.pumpAndSettle();
    expect(workspace.updateCancelled, isTrue);
    await pullLibrary(tester);
    await tester.pumpAndSettle();
    expect(workspace.scans, 1);
    expect(workspace.checks, 1);
  });

  testWidgets('书架下拉期间显示停止操作，离开书架取消远端检查', (tester) async {
    await open(tester);
    await pullLibrary(tester);
    await tester.see(find.byTooltip('停止'));
    expect(workspace.checks, 1);
    expect(workspace.updateCancelled, isFalse);
    await tap(tester, '浏览');
    expect(workspace.updateCancelled, isTrue);
  });

  testWidgets('书架下拉等待读取收藏来源时退到后台，回到前台后也不发起远端检查', (tester) async {
    await open(tester);
    final pending = workspace.pendingSources = Completer<List<MangaSourceGroup>>();
    workspace.completeUpdate = true;
    await pullLibrary(tester);
    await tester.until(() => workspace.pendingSources == null, '等待读取收藏来源');
    final change = tester.binding.handleAppLifecycleStateChanged;
    change(AppLifecycleState.inactive);
    change(AppLifecycleState.hidden);
    change(AppLifecycleState.inactive);
    change(AppLifecycleState.resumed);
    pending.complete(await workspace.librarySources());
    await tester.pumpAndSettle();
    expect(workspace.checks, 0);
    expect(workspace.scans, 0);
  });

  testWidgets('更新空列表下拉与顶栏共用检查流程', (tester) async {
    workspace.completeUpdate = true;
    await open(tester);
    await tap(tester, '更新');
    await tester.drag(find.text('最近没有更新'), const Offset(0, 330));
    await tester.pumpAndSettle();
    expect(workspace.checks, 1);
    expect(find.text('更新 2 本，跳过 4 本，失败 1 本'), findsOneWidget);
    await tap(tester, '检查更新', tooltip: true);
    expect(workspace.checks, 2);
  });

  testWidgets('更新页仅本地书时提示重扫，不触发远端更新', (tester) async {
    workspace.localOnly = true;
    await open(tester, narrow: true);
    await tap(tester, '更新');
    expect(find.text('暂无远端更新'), findsOneWidget);
    expect(find.text('书架里当前仅有 1 本本地漫画'), findsOneWidget);
    expect(find.text('浏览图源'), findsOneWidget);
    await tap(tester, '检查更新', tooltip: true);
    expect(workspace.checks, 0);
    expect(find.textContaining('更新 0 本'), findsNothing);
    await tap(tester, '重扫本地文件');
    expect(workspace.scans, 1);
    expect(find.text('共 1 本，6 章'), findsOneWidget);
  });

  Future<void> openUpdates(WidgetTester tester) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    workspace.updates.addAll([
      for (final id in [1, 2, 3])
        MangaUpdateEntry(
          mangaId: id, title: '星图 $id', chapterId: id, chapterName: '第 $id 话',
          fetchedAt: now, local: id == 1, offline: id == 2,
        ),
    ]);
    await open(tester, narrow: true);
    await tap(tester, '更新');
  }

  testWidgets('更新全选可取消，反选与单项取消清空后退出，批量下载只取可下载项', (tester) async {
    await openUpdates(tester);
    Future<void> selectFirst() async {
      await tester.longPress(find.text('第 1 话'));
      await tester.pumpAndSettle();
      expect(find.text('已选 1 章'), findsOneWidget);
      expect(find.byTooltip('全选'), findsOneWidget);
    }
    for (final action in ['取消全选', '反选']) {
      await selectFirst();
      await tap(tester, '全选', tooltip: true);
      expect(find.text('已选 3 章'), findsOneWidget);
      expect(find.byTooltip('取消全选'), findsOneWidget);
      await tap(tester, action, tooltip: true);
      expect(find.byTooltip('检查更新'), findsOneWidget);
      expect(find.byTooltip('反选'), findsNothing);
    }
    await selectFirst();
    await tap(tester, '第 1 话');
    expect(find.byTooltip('检查更新'), findsOneWidget);
    await selectFirst();
    await tap(tester, '反选', tooltip: true);
    expect(find.text('已选 2 章'), findsOneWidget);
    await tap(tester, '下载');
    expect(workspace.downloaded, [3]);
  });

  testWidgets('更新长按多选先消费返回，标已读失败只重试剩余项，书签与下载区分本地和已离线', (tester) async {
    await openUpdates(tester);
    Future<void> select() async {
      await tester.longPress(find.text('第 1 话'));
      await tester.pumpAndSettle();
      expect(find.text('已选 1 章'), findsOneWidget);
      expect(find.text('下载'), findsNothing);
      await tap(tester, '第 2 话');
      expect(find.text('下载'), findsNothing);
      await tap(tester, '第 3 话');
      expect(find.text('已选 3 章'), findsOneWidget);
    }
    await select();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byTooltip('检查更新'), findsOneWidget);
    await select();
    workspace.failChapter = 2;
    await tap(tester, '标已读');
    expect(workspace.readChapters, [1]);
    expect(find.text('已选 2 章'), findsOneWidget);
    workspace.failChapter = null;
    await tap(tester, '标已读');
    expect(workspace.readChapters, [1, 2, 3]);
    await select();
    await tap(tester, '书签');
    expect(workspace.bookmarks, [1, 2, 3]);
    await select();
    await tap(tester, '下载');
    expect(workspace.downloaded, [3]);
  });

  testWidgets('更新页进入日历，修改排除分类和更新偏好，显示进度、取消和分类汇总', (tester) async {
    await open(tester);
    await tap(tester, '更新');
    expect(find.byType(MangaUpdatesPage), findsOneWidget);
    await tap(tester, '预计日历', tooltip: true);
    expect(find.byType(MangaUpcomingPage), findsOneWidget);
    expect(find.text('今天'), findsOneWidget);
    expect(find.text('明天'), findsOneWidget);
    expect(find.text('连载 0'), findsOneWidget);
    await tap(tester, '明天');
    expect(find.text('连载 1'), findsNWidgets(2));
    await tap(tester, '返回', tooltip: true);
    await tap(tester, '更新范围', tooltip: true);
    await tap(tester, '科幻');
    await tap(tester, '跳过未读');
    expect(workspace.settings.excludedCategoryIds, {2});
    expect(workspace.settings.skipUnread, isTrue);
    await tap(tester, '关闭', tooltip: true);
    await tap(tester, '检查更新', tooltip: true);
    expect(find.text('已处理 1 / 2 本'), findsOneWidget);
    final stop = tester.widget<CampusGlassCircleButton>(
      find.ancestor(of: find.byTooltip('停止'), matching: find.byType(CampusGlassCircleButton)),
    );
    expect(stop.busy, isTrue);
    expect(stop.progress, .5);
    await tap(tester, '停止', tooltip: true);
    expect(find.textContaining('已取消'), findsOneWidget);
    expect(find.text('更新到期'), findsNothing);
    workspace.completeUpdate = true;
    await tap(tester, '检查更新', tooltip: true);
    expect(find.text('更新 2 本，跳过 4 本，失败 1 本'), findsOneWidget);
  });

  testWidgets('更新按日合并同书相邻章节，全选仅作用于展开可见的章节并保留收起前的选择', (tester) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    workspace.updates.addAll([
      for (final id in [3, 2, 1])
        MangaUpdateEntry(
          mangaId: 7, title: '星图', chapterId: id, chapterName: '第 $id 话', local: true,
          fetchedAt: id == 1 ? now - const Duration(days: 1).inMilliseconds : now,
        ),
    ]);
    await open(tester, narrow: true);
    await tap(tester, '更新');
    expect(find.text('第 1 话'), findsOneWidget);
    expect(find.text('第 2 话'), findsNothing);
    await tester.longPress(find.text('第 3 话'));
    await tester.pumpAndSettle();
    await tap(tester, '全选', tooltip: true);
    expect(find.text('已选 2 章'), findsOneWidget);
    expect(find.byTooltip('取消全选'), findsOneWidget);
    await tap(tester, '另有 1 章');
    expect(find.text('第 2 话'), findsOneWidget);
    await tap(tester, '全选', tooltip: true);
    expect(find.text('已选 3 章'), findsOneWidget);
    await tap(tester, '收起');
    expect(find.text('第 2 话'), findsNothing);
    await tap(tester, '取消全选', tooltip: true);
    expect(find.text('已选 1 章'), findsOneWidget);
    await tap(tester, '书签');
    expect(workspace.bookmarks, [2]);
  });

  testWidgets('显示停用图源后可进入扩展，置顶跨子栏保留且没有重复行', (tester) async {
    await open(tester, narrow: true);
    await tap(tester, '浏览');
    expect(find.text('合成书库'), findsNothing);
    await tap(tester, '图源筛选', tooltip: true);
    await tap(tester, '显示停用项');
    await tap(tester, '关闭', tooltip: true);
    expect(find.text('扩展已停用'), findsOneWidget);
    await tap(tester, '合成书库');
    expect(find.text('合成扩展'), findsOneWidget);
    await tap(tester, '图源');
    await tester.tap(find.byTooltip('置顶').last);
    await tester.pumpAndSettle();
    expect(workspace.pinned, {_manifest(1).sources.single.instanceId});
    expect(find.text('已置顶'), findsOneWidget);
    expect(find.text('合成书库'), findsOneWidget);
    expect(find.text('扩展图源'), findsNothing);
    await tap(tester, '扩展');
    await tap(tester, '图源');
    expect(find.text('已置顶'), findsOneWidget);
    expect(find.text('合成书库'), findsOneWidget);
    await tap(tester, '取消置顶', tooltip: true);
    expect(workspace.pinned, isEmpty);
    expect(find.text('已置顶'), findsNothing);
    expect(find.text('扩展图源'), findsOneWidget);
  });

  testWidgets('扩展详情启动前台验证，只重读一次并能清除当前图源的会话', (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    workspace.enabled = true;
    final id = _manifest(1).sources.single.instanceId;
    workspace.challengeSource = id;
    await open(tester);
    await tap(tester, '浏览');
    await tap(tester, '合成书库');
    expect(find.text('进行验证'), findsOneWidget);
    expect(workspace.challengeRequests, 1);
    expect(bridge.opens, 0);
    await tap(tester, '返回', tooltip: true);
    expect(find.text('需要网页验证'), findsOneWidget);
    await tap(tester, '扩展');
    expect(find.text('需要网页验证'), findsOneWidget);
    await tap(tester, '合成扩展');
    await tap(tester, '进行验证');
    expect(find.text('图源需要验证'), findsOneWidget);
    expect(bridge.opens, 0);
    await tap(tester, '进行验证');
    expect(bridge.opens, 1);
    expect(workspace.challengeRequests, 3);
    expect(workspace.sessions, {id});
    await tap(tester, '返回', tooltip: true);
    await tap(tester, '合成扩展');
    expect(find.text('已保存验证会话'), findsOneWidget);
    await tap(tester, '清除验证会话');
    await tap(tester, '清除');
    expect(workspace.sessions, isEmpty);
    expect(find.text('已保存验证会话'), findsNothing);
  });

  testWidgets('迁移没有目标时可直达自托管编辑和扩展管理，返回即刷新候选图源', (tester) async {
    workspace.localOnly = true;
    await open(tester, narrow: true);
    await tap(tester, '浏览');
    await tap(tester, '迁移');
    await tap(tester, '本地');
    await tap(tester, '星图');
    expect(find.text('按书名搜索'), findsNothing);
    await tap(tester, '添加自托管服务器');
    expect(find.text('Komga'), findsOneWidget);
    await tap(tester, '返回', tooltip: true);
    await tap(tester, '前往扩展管理');
    expect(find.byType(MangaExtensionsPage), findsOneWidget);
    await tap(tester, '合成扩展');
    await tap(tester, '启用扩展');
    await tap(tester, '同意启用');
    expect(workspace.enabled, isTrue);
    await tap(tester, '返回', tooltip: true);
    expect(find.text('按书名搜索'), findsOneWidget);
    expect(find.text('添加自托管服务器'), findsNothing);
  });

  testWidgets('撤销迁移后提示有改动而保留的追踪绑定数量', (tester) async {
    workspace.options = const MangaMigrationOptions();
    workspace.skippedBindings = 1;
    await open(tester);
    await tap(tester, '浏览');
    await tap(tester, '迁移');
    await tap(tester, '撤销');
    await tap(tester, '确认撤销');
    expect(find.text('已撤销迁移，保留了 1 条已修改或无法核实的追踪绑定'), findsOneWidget);
  });

  testWidgets('更多分列本地漫画和离线缓存，追踪服务文案克制且状态与箭头垂直居中对齐', (tester) async {
    await open(tester, narrow: true);
    await tap(tester, '更多');
    expect(find.textContaining(RegExp(r'^115 ?MiB$')), findsOneWidget);
    expect(find.textContaining(RegExp(r'^0 ?B$')), findsOneWidget);
    expect(find.bySemanticsLabel('本地漫画，115 MiB'), findsOneWidget);
    expect(find.bySemanticsLabel('离线缓存，0 B'), findsOneWidget);
    await tester.ensureVisible(find.text('追踪服务'));
    await tester.pumpAndSettle();
    expect(find.text('未绑定'), findsOneWidget);
    expect(find.text('Bangumi 等进度同步'), findsOneWidget);
    expect(find.textContaining('已连'), findsNothing);
    final row = find.ancestor(of: find.text('追踪服务'), matching: find.byType(MangaSettingRow));
    final summaryCenterY = tester.getCenter(find.descendant(of: row, matching: find.text('未绑定'))).dy;
    final chevronCenterY = tester.getCenter(find.descendant(of: row, matching: find.byIcon(CampusIcons.next))).dy;
    expect((summaryCenterY - chevronCenterY).abs(), lessThanOrEqualTo(1.5));
  });

  testWidgets('下载队列实时显示页数，全部暂停、继续队列、置顶置底与拖动调序', (tester) async {
    final queue = _QueueWorkspace();
    addTearDown(queue.events.close);
    final service = MangaService(workspace: queue, publisher: _Publisher());
    addTearDown(service.dispose);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 760);
    addTearDown(tester.view.reset);
    queue.events.add(queue.tasks.toList());
    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        home: MangaDownloadsPage(runtime: MangaTestRuntime(service), service: service),
      ),
    );
    await tester.pumpAndSettle();
    expect(findDotted('下载中 · 12 / 25 页'), findsOneWidget);
    queue.tasks[0] = queue.tasks[0].copyWith(completedPages: 13);
    queue.events.add(queue.tasks.toList());
    await tester.pumpAndSettle();
    expect(findDotted('下载中 · 13 / 25 页'), findsOneWidget);
    await tap(tester, '全部暂停');
    expect(find.text('继续'), findsNWidgets(3));
    await tap(tester, '继续队列');
    expect(find.text('暂停'), findsNWidgets(3));
    await tester.tap(find.byTooltip('任务操作').first);
    await tester.pumpAndSettle();
    await tap(tester, '置底');
    expect(queue.tasks.map((task) => task.chapterId), [2, 3, 1]);
    await tester.tap(find.byTooltip('任务操作').last);
    await tester.pumpAndSettle();
    await tap(tester, '置顶');
    expect(queue.tasks.map((task) => task.chapterId), [1, 2, 3]);
    final handles = find.byType(ReorderableDragStartListener);
    final delta = tester.getCenter(handles.at(1)) - tester.getCenter(handles.first);
    final gesture = await tester.startGesture(tester.getCenter(handles.first));
    await tester.pump(const Duration(milliseconds: 100));
    await gesture.moveBy(delta / 2);
    await tester.pump();
    await gesture.moveBy(delta / 2);
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
    expect(queue.tasks.map((task) => task.chapterId), [2, 1, 3]);
  });
}

class _RepoLinks implements MangaOAuthCallbackPort {
  final events = StreamController<Uri>.broadcast();
  @override
  Stream<Uri> get callbacks => events.stream;
  @override
  Future<Uri?> takePendingCallback() async => null;
}

class _LockedRepoWorkspace extends _Workspace {
  @override
  Future<bool> hasMangaPin() async => true;
  @override
  Future<bool> verifyMangaPin(String pin) async => pin == '6789';
  @override
  Future<MangaModuleSettings> moduleSettings() async => const MangaModuleSettings(lockTimeoutMinutes: 0);
}
