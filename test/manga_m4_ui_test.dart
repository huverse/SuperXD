import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:synchronized/synchronized.dart';

import 'package:superxd/application/network_preference.dart';
import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/display_orientation.dart';
import 'package:superxd/domain/endpoint_route.dart';
import 'package:superxd/domain/manga_backup.dart';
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
import 'package:superxd/domain/manga_storage_location.dart';
import 'package:superxd/domain/manga_tracker_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/gateway/endpoint_route_hub.dart';
import 'package:superxd/local/network_mode_memory.dart';
import 'package:superxd/theme/campus_batch_bar.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_navigation_bar.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_search_field.dart';
import 'package:superxd/theme/campus_segmented.dart';
import 'package:superxd/theme/campus_setting_row.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/native_glass.dart';
import 'package:superxd/toolbox/endpoint_route_sheet.dart';
import 'package:superxd/toolbox/manga/manga_backup_page.dart';
import 'package:superxd/toolbox/manga/manga_browse_view.dart';
import 'package:superxd/toolbox/manga/manga_categories_page.dart';
import 'package:superxd/toolbox/manga/manga_category_picker.dart';
import 'package:superxd/toolbox/manga/manga_detail_page.dart';
import 'package:superxd/toolbox/manga/manga_downloads_page.dart';
import 'package:superxd/toolbox/manga/manga_extensions_page.dart';
import 'package:superxd/toolbox/manga/manga_global_search_page.dart';
import 'package:superxd/toolbox/manga/manga_library_view.dart';
import 'package:superxd/toolbox/manga/manga_migration_page.dart';
import 'package:superxd/toolbox/manga/manga_page.dart';
import 'package:superxd/toolbox/manga/manga_parts.dart';
import 'package:superxd/toolbox/manga/manga_pin_lock.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_settings_page.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';
import 'package:superxd/toolbox/manga/manga_upcoming_page.dart';
import 'package:superxd/toolbox/manga/manga_updates_page.dart';
import 'package:superxd/toolbox/plugin_hub_sheet.dart';
import 'package:superxd/toolbox/toolbox_models.dart';

import 'manga_ui_support.dart';
import 'text_fit_support.dart';

class _ShelfPolicy extends NetworkPreference {
  _ShelfPolicy() : super(memory: FileNetworkModeMemory.memory());
  bool _allowAuto = true;

  @override
  bool allows(NetworkService service) => (_allowAuto || service != NetworkService.mangaAuto) && super.allows(service);

  void revokeAuto() {
    _allowAuto = false;
    notifyListeners();
  }
}

class _Publisher extends Fake implements ToolboxFilePublisher {}

class _BrowseService extends MangaService {
  _BrowseService(_BatchExtensions workspace) : super(workspace: workspace, publisher: _Publisher());

  bool get listening => hasListeners;
}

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

class _Workspace extends Fake with MangaBatchWrites implements EndpointRouteProvider, PluginCatalogProbe {
  @override
  EndpointRouteHub? endpointRoutes;
  final probes = <EndpointHubMirrorId>[];
  @override
  Future<void> probeCatalog(String repoId, EndpointHubMirrorId mirror, Future<void> cancel) async {
    probes.add(mirror);
    final hub = endpointRoutes!;
    hub.record(hub.mirrorKey(mirror, 'manga/catalog'), probing: true,
        rttMs: 730, evidence: EndpointEvidenceLevel.contentVerified);
  }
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
  MangaExtensionRepoPreview? inspected;
  String installedRepo = 'catalog';
  int refreshed = 0;
  Completer<void>? repoRefresh;
  MangaRemoteException? repoRefreshError;
  bool completeUpdate = false;
  Completer<MangaLibraryUpdateResult>? pendingUpdate;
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

  Completer<void>? finishingChapters;
  @override
  Future<void> setChapters(
    Set<int> chapterIds, {
    bool? read,
    bool? bookmark,
    required void Function(Iterable<int>) onApplied,
  }) async {
    await super.setChapters(chapterIds, read: read, bookmark: bookmark, onApplied: onApplied);
    if (finishingChapters case final pending?) {
      finishingChapters = null;
      await pending.future;
    }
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
          pendingSha256: pending ? '0' * 64 : null,
          pendingExpandedScope: update?.scope.difference(manifest.scope),
          previousVersion: approved ? const MangaPluginVersion(1, 0, 0) : null,
          previousManifest: approved ? _manifest(1) : null,
        ),
    ];
  }

  @override
  Future<MangaExtensionRepoPreview> inspectExtensionRepo(Uri url, {String? expectedFingerprint}) async {
    inspections++;
    this.expectedFingerprint = expectedFingerprint;
    if (inspectionError case final error?) throw error;
    return inspected = MangaExtensionRepoPreview(
      url: url,
      name: official ? null : '合成仓库',
      version: 2,
      pluginCount: 1,
      signingKey: signer,
      official: official,
      trustedRepoId: repos.contains(url) && signer == pinnedKey ? 'catalog' : null,
    );
  }

  @override
  Future<void> addExtensionRepo(
    Uri url, {
    required bool consent,
    MangaRepoSigningKey? pinnedKey,
    MangaExtensionRepoPreview? preview,
  }) async {
    expect(consent, isTrue);
    expect(preview, same(inspected));
    if (preview?.trustedRepoId case final id?) return refreshExtensionRepo(id);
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
        verifiedSigner: cached ? pinnedKey ?? signer : null,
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
  Future<void> refreshExtensionRepo(String repoId) async {
    refreshed++;
    await repoRefresh?.future;
    if (repoRefreshError case final error?) throw error;
    cached = true;
  }
  @override
  Future<void> installPlugin(String repoId, String pluginId, {MangaPluginVersion? expectedVersion}) async {
    expect(repoId, 'catalog');
    expect(pluginId, 'sample.catalog');
    expect(expectedVersion, const MangaPluginVersion(2, 0, 0));
    if (removed) {
      removed = false;
      enabled = true;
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
  Future<Map<String, String>> sourcePreferences(String instanceId) async => {'auth': 'synthetic', ...saved};
  @override
  Future<void> saveSourcePreferences(String instanceId, Map<String, String> values, {MangaPluginVersion? expectedVersion}) async {
    expect(expectedVersion, const MangaPluginVersion(1, 0, 0));
    saved = {...saved, ...values};
  }

  @override
  Future<MangaUpdatePreferences> updatePreferences() async => settings;
  @override
  Future<void> saveUpdatePreferences(MangaUpdatePreferences preferences) async {
    await ratingWrite?.future;
    settings = preferences;
    if (failRatingCleanup) throw StateError('合成清理失败');
  }
  Completer<void>? ratingWrite;
  bool failRatingCleanup = false;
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
  Future<DateTime?> lastBackupExport() async => null;
  @override
  Future<DateTime?> lastSidecarExport() async => null;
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
  Completer<void>? pendingSync;
  bool searching = false;
  final searchSources = <String>[];
  final remoteQueries = <String>[];
  late var search = Completer<void>();
  MangaRemoteCoverRef? cover;
  final cursors = <String?>[];
  final catalogQueries = <String>[];
  Completer<void>? holdCatalog;
  final covers = <({String id, MangaRemoteCoverRef ref, Completer<String?> result})>[];
  final cancelledCovers = <int>[];

  @override
  Future<String?> resolveRemoteCover(
    String instanceId,
    MangaRemoteCoverRef cover, {
    Future<void>? cancel,
    void Function(Uint8List)? onPreview,
    void Function()? onRelayAvailable,
  }) {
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
  Future<MangaSourceRoutes> sourceRoutes(String instanceId) async {
    final manifest = _manifest(1, dynamicFilters: dynamicFilters != null);
    return MangaSourceRoutes(source: manifest.sources.single, groups: const [], values: const {}, version: manifest.version);
  }

  @override
  Future<List<MangaPluginFilterDef>> sourceFilters(String instanceId, {Future<void>? cancel}) {
    filterRequests.add(instanceId);
    if (cancel != null) unawaited(cancel.then((_) => filtersCancelled = true));
    return dynamicFilters!.future;
  }

  @override
  Future<List<MangaSourceDescriptor>> allSources() async => [
    _local,
    if (challengeSource case final instance?)
      MangaSourceDescriptor(
        name: '合成书库', instanceId: instance, kind: MangaRuntimeKind.javascript,
        sourceId: _manifest(1).sources.single.sourceId,
      )
    else if (dynamicFilters != null)
      const MangaSourceDescriptor(
        name: '星图书库', instanceId: 'js_99', kind: MangaRuntimeKind.javascript,
        sourceId: MihonSourceId(99), dynamicFilters: true,
      )
    else if (!localOnly || enabled)
      _source,
  ];
  @override
  Future<MangaRemoteCatalogPage> browseSource(
    String instanceId, {
    String query = '',
    String? cursor,
    Map<String, String> filters = const {},
    bool latest = false,
    bool readOnlyReplay = false,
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
    if (searching && filters.isEmpty) {
      searchSources.add(instanceId);
      if (cancel != null) unawaited(cancel.then((_) => searchCancelled = true));
      if (instanceId == 'local') {
        if (cover != null) await search.future;
        return const MangaRemoteCatalogPage(items: [MangaRemoteMangaItem(id: '7', title: '本机星图')]);
      }
      final first = remoteQueries.isEmpty;
      remoteQueries.add(query);
      if (cover == null) {
        await search.future;
        if (first) throw const MangaRemoteException('合成超时', code: MangaErrorCode.timeout);
      }
      // 与本机结果同编号，入架状态仍须按图源隔离。
      return MangaRemoteCatalogPage(items: [MangaRemoteMangaItem(id: '7', title: '远端星图', cover: cover)]);
    }
    if (cover != null) {
      cursors.add(cursor);
      catalogQueries.add(query);
      if (holdCatalog case final pending?) await pending.future;
      return MangaRemoteCatalogPage(
        items: [MangaRemoteMangaItem(id: cursor ?? '1', title: cursor == null ? '上册' : '下册', cover: cover)],
        nextCursor: cursor == null ? 'opaque-2' : null,
      );
    }
    return MangaRemoteCatalogPage(items: [
      if (filters['rank'] == 'week') const MangaRemoteMangaItem(id: 'week', title: '本周星图'),
    ]);
  }

  @override
  Future<int> syncSourceManga(String instanceId, MangaRemoteMangaItem item, {bool favorite = true}) async {
    this.favorite = favorite;
    if (pendingSync case final sync?) await sync.future;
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
      for (final (index, offset) in [0, 1, 1, 4].indexed)
        MangaUpcomingEntry(
          mangaId: 7 + index,
          title: '连载 $offset',
          nextUpdate: today.add(Duration(days: offset)),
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
    if (pendingUpdate case final result?) return result.future;
    await cancel!;
    updateCancelled = true;
    return const MangaLibraryUpdateResult(updated: 1, cancelled: true);
  }
}

class _NavigationWorkspace extends _Workspace {
  final removedBooks = <int?>[];
  final shelfWrites = <int>[];

  @override
  Future<List<MangaHistoryRecord>> history({String query = '', int offset = 0, int limit = 100}) async => [
    if (removedBooks.isEmpty)
      const MangaHistoryRecord(
        mangaId: 2, chapterId: 22, title: '合成乙书', chapterName: '第二章', readAt: 1700000000000, readDuration: 880,
      ),
  ];

  @override
  Future<void> resetHistory({int? chapterId, int? mangaId}) async => removedBooks.add(mangaId);

  @override
  Future<void> markAllRead(Set<int> mangaIds, bool read) async => shelfWrites.addAll(mangaIds);

  @override
  Future<void> setFavorite(Set<int> mangaIds, bool favorite, {Set<int>? categoryIds}) async => shelfWrites.addAll(mangaIds);

  @override
  Future<void> assignCategories(Set<int> mangaIds, {Set<int> add = const {}, Set<int> remove = const {}}) async =>
      shelfWrites.addAll(mangaIds);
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
  Completer<void>? catalogPause;
  Completer<void>? togglePause;
  String? fail;
  String? toggleFail;
  bool useSampleRepo = true;
  bool failAfterRevocation = false;
  bool batchEligible = true;
  int reviewVersion = 2;
  final otherRepos = <MangaExtensionRepoSummary>[];
  String reviewDigest = '0' * 64;
  String reviewChangelog = '';
  int rollbacks = 0;
  final minAppBuilds = <String, int>{};
  final apiVersions = <String, int>{};
  Set<String>? compatiblePluginIds;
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

  void stageReview({bool revoked = false}) {
    final current = installed['sample.review']!;
    final next = _manifest(2, id: 'sample.review', name: '新月', language: 'zh');
    installed['sample.review'] = MangaInstalledPluginSummary(
      repoId: current.repoId,
      revoked: revoked,
      manifest: current.manifest,
      pendingUpgrade: next,
      pendingSha256: '0' * 64,
      pendingExpandedScope: next.scope.difference(current.manifest.scope),
    );
  }

  @override
  Future<List<MangaInstalledPluginSummary>> installedPlugins() async => installed.values.toList();

  @override
  Future<void> refreshExtensionRepo(String repoId) async {
    await super.refreshExtensionRepo(repoId);
    if (!failAfterRevocation) return;
    final plugin = installed['sample.books']!;
    installed[plugin.id] = MangaInstalledPluginSummary(
      repoId: repoId, manifest: plugin.manifest, revoked: true,
    );
    throw StateError('合成目录写入失败');
  }

  @override
  Future<List<MangaExtensionRepoSummary>> extensionRepos() async {
    reads++;
    if (catalogPause case final pending?) await pending.future;
    if (!useSampleRepo) return super.extensionRepos();
    return [
      MangaExtensionRepoSummary(
        id: 'catalog',
        url: Uri.parse('https://repo.example.com/catalog.json'),
        verifiedSigner: signer,
        batchEligible: batchEligible,
        compatiblePluginIds: compatiblePluginIds,
        plugins: [
          for (final (id, name, language) in entries)
            MangaCatalogPlugin(
              id: id, name: name, languages: [language],
              minAppBuild: minAppBuilds[id] ?? 0,
              apiVersion: apiVersions[id] ?? 1,
              version: MangaPluginVersion(id == 'sample.review' ? reviewVersion : 2, 0, 0),
              url: Uri.parse('https://repo.example.com/$id.sxdmanga'),
              sha256: id == 'sample.review' ? reviewDigest : '0' * 64, size: 200,
              summary: id == 'sample.ocean' ? '收录海洋主题漫画' : '',
              changelog: id == 'sample.library' ? '新增分类筛选\n修复翻页\n修复章节排序\n更新封面'
                  : id == 'sample.review' ? reviewChangelog : '',
            ),
        ],
      ),
      ...otherRepos,
    ];
  }

  @override
  Future<void> installPlugin(String repoId, String pluginId, {MangaPluginVersion? expectedVersion}) async {
    calls.add(pluginId);
    if (calls.length == 2) await pause.future;
    if (fail == pluginId) throw StateError('不可回显的合成错误');
    final old = installed[pluginId]!.manifest;
    final next = _manifest(
      pluginId == 'sample.review' ? reviewVersion : 2,
      id: old.id, name: old.name, language: old.sources.single.language, expand: pluginId == 'sample.review',
    );
    if (repoId != 'catalog' || next.version != expectedVersion) throw StateError('目录已更改');
    final diff = next.scope.difference(old.scope);
    installed[pluginId] = MangaInstalledPluginSummary(
      repoId: repoId, enabled: true, manifest: diff.isEmpty ? next : old,
      sha256: diff.isEmpty ? '0' * 64 : null, pendingSha256: diff.isEmpty ? null : reviewDigest,
      pendingUpgrade: diff.isEmpty ? null : next, pendingExpandedScope: diff.isEmpty ? null : diff,
    );
  }

  @override
  Future<void> approvePluginUpgrade(String pluginId, {MangaPluginVersion? expectedVersion}) async => approvals++;

  @override
  Future<void> rollbackPlugin(String pluginId) async => rollbacks++;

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
      pendingSha256: current.pendingSha256,
      pendingExpandedScope: current.pendingExpandedScope,
      previousVersion: current.previousVersion,
      revoked: current.revoked,
      corrupted: current.corrupted,
    );
  }
}

class _CheckingExtensions extends _Extensions implements MangaExtensionUpdatePort {
  _CheckingExtensions({this.incognito = false});

  final bool incognito;
  final updateChecks = <bool>[];
  final manualCheck = Completer<MangaExtensionCheck>();

  @override
  Future<MangaModuleSettings> moduleSettings() async => const MangaModuleSettings(
    secureScreenMode: MangaSecureScreenMode.off,
  );

  @override
  Future<MangaReaderPreferences> readerPreferences() async => MangaReaderPreferences(incognito: incognito);

  @override
  Future<MangaExtensionCheck> checkExtensionUpdates({bool automatic = false}) async {
    updateChecks.add(automatic);
    if (automatic) return (total: 1, failed: 0, changed: false);
    return manualCheck.future;
  }
}

// 和网关一样，安装、启停和读取共用逐项锁。第二项写入时排队的读取先于第三项执行。
class _BatchExtensions extends _Extensions {
  final _changes = Lock();
  final lastWrite = Completer<void>();
  Completer<void>? pinPause;
  Completer<void>? probePause;
  String? failCleanup;
  bool failNextPluginRead = false;
  int sourceReads = 0;
  int pluginReads = 0;
  int sessionClears = 0;

  @override
  Future<List<MangaRemoteServerSummary>> remoteServers() async {
    sourceReads++;
    return super.remoteServers();
  }

  @override
  Future<List<MangaInstalledPluginSummary>> installedPlugins() {
    pluginReads++;
    if (failNextPluginRead) {
      failNextPluginRead = false;
      return Future.error(StateError('合成回读失败'));
    }
    return _changes.synchronized(super.installedPlugins);
  }

  @override
  Future<void> setPluginEnabled(String pluginId, bool enabled, {MangaPluginVersion? expectedVersion}) =>
      _changes.synchronized(() async {
        if (togglePause != null && toggleCalls.length == 2) await lastWrite.future;
        await super.setPluginEnabled(pluginId, enabled, expectedVersion: expectedVersion);
        if (!enabled && failCleanup == pluginId) throw StateError('不可回显的会话错误');
      });

  @override
  Future<void> installPlugin(String repoId, String pluginId, {MangaPluginVersion? expectedVersion}) =>
      _changes.synchronized(() async {
        if (pluginId != 'sample.review') {
          await super.installPlugin(repoId, pluginId, expectedVersion: expectedVersion);
          return;
        }
        // 最后一项只改图源名，权限不变，升级后应在图源栏直接可见。
        calls.add(pluginId);
        await lastWrite.future;
        final old = installed[pluginId]!.manifest;
        installed[pluginId] = MangaInstalledPluginSummary(
          repoId: repoId, enabled: true,
          manifest: MangaPluginManifest.decode({
            ...old.toJson(),
            'version': expectedVersion.toString(),
            'sources': [{...old.sources.single.toJson(), 'name': '新月书库'}],
          }),
        );
      });

  @override
  Future<void> setSourcePinned(String instanceId, bool value) async {
    await super.setSourcePinned(instanceId, value);
    await pinPause?.future;
  }

  @override
  Future<void> clearSourceSession(String sourceId) async => sessionClears++;

  @override
  Stream<MangaSourceHealthSummary> probeEnabledSources({Future<void>? cancel}) async* {
    for (final (index, source) in installed.values.single.manifest.sources.indexed) {
      // 模拟在途探测无法撤回，取消后仍交付最后一项。
      if (index > 0 && probePause != null) await probePause!.future;
      yield MangaSourceHealthSummary(
        instanceId: source.instanceId, sourceName: source.name, health: MangaRouteHealth.available,
        bestRttMs: 142, availableRoutes: 1, totalRoutes: 1, summary: '142ms', checkedAt: DateTime.utc(2026),
      );
    }
  }
}

class _CategoryWorkspace extends _Workspace {
  static const names = {0: '默认', 8: '星图', 3: '林海', 9: '云端'};
  var order = [8, 3, 9];
  final saving = Completer<void>();
  final reorders = <({List<({int id, String name})> before, List<int> after})>[];
  int reads = 0;
  int summaries = 0;
  Completer<void>? pendingRead;
  _RetryRead? pickerRead;
  final assignments = <({Set<int> ids, Set<int> add, Set<int> remove})>[];

  @override
  Future<List<MangaCategory>> categories() async {
    reads++;
    await pendingRead?.future;
    await pickerRead?.read();
    return [
      for (final (index, id) in [0, ...order].indexed)
        MangaCategory(id: id, name: names[id]!, order: index),
    ];
  }

  @override
  Future<MangaModuleOverview> overview() async {
    summaries++;
    return const MangaModuleOverview(totalCount: 14, categoryCounts: {0: 2, 8: 12});
  }

  @override
  Future<void> reorderCategories(List<({int id, String name})> expectedOrder, List<int> orderedIds) async {
    reorders.add((before: List.of(expectedOrder), after: List.of(orderedIds)));
    await saving.future;
    order = List.of(orderedIds);
  }

  @override
  Future<void> assignCategories(Set<int> mangaIds, {Set<int> add = const {}, Set<int> remove = const {}}) async {
    assignments.add((ids: mangaIds, add: add, remove: remove));
  }
}

class _QueueWorkspace extends Fake implements MangaWorkspacePort {
  final events = StreamController<List<MangaDownloadTask>>.broadcast();
  final moves = <(int, int)>[];
  final bookMoves = <(int, bool)>[];
  final cancellations = <int>[];
  final retries = <int>[];
  int retryBatches = 0;
  int subscriptions = 0;
  Completer<void>? moving;
  final tasks = [
    for (var i = 1; i <= 3; i++)
      MangaDownloadTask(
        chapterId: i, mangaId: i == 2 ? 8 : 7, instanceId: 'js_99', title: i == 2 ? '云海' : '星图', chapterName: '第$i话',
        updatedAt: DateTime.utc(2026), completedPages: i == 1 ? 12 : 0, totalPages: 25,
        status: i == 1 ? MangaDownloadStatus.downloading : MangaDownloadStatus.queued,
      ),
  ];

  @override
  Stream<List<MangaDownloadTask>> watchDownloads() {
    subscriptions++;
    return events.stream;
  }
  @override
  Future<List<MangaDownloadTask>> downloads() async => tasks.toList();
  @override
  Future<void> retryFailedDownloads() async => retryBatches++;
  @override
  Future<void> retryDownload(int chapterId, {MangaDownloadTask? expected}) async => retries.add(chapterId);
  @override
  Future<void> moveMangaDownloads(int mangaId, {required bool toTop}) async {
    bookMoves.add((mangaId, toTop));
    tasks.setAll(0, groupMangaDownloadOrder(tasks, mangaId, toTop: toTop));
    events.add(tasks.toList());
  }
  @override
  Future<void> cancelMangaDownloads(int mangaId) async {
    cancellations.add(mangaId);
    for (final (i, task) in tasks.indexed) {
      if (task.mangaId == mangaId && !task.isFinished) {
        tasks[i] = task.copyWith(status: MangaDownloadStatus.cancelled);
      }
    }
    events.add(tasks.toList());
  }
  @override
  Future<MangaModuleSettings> moduleSettings() async => const MangaModuleSettings();
  @override
  Future<MangaMaintenancePreferences> maintenancePreferences() async => const MangaMaintenancePreferences();
  @override
  Future<List<MangaCategory>> categories() async => const [];
  @override
  Future<MangaStorageLocation> storageLocation() async =>
      const MangaStorageLocation(mode: MangaStorageMode.external, available: false);
  @override
  Future<MangaStorageBreakdown> storageBreakdown() async => const MangaStorageBreakdown();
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
    moves.add((chapterId, delta));
    await moving?.future;
    tasks.setAll(0, moveMangaDownloadOrder(tasks, chapterId, delta));
    events.add(tasks.toList());
  }

  void _setStatus(MangaDownloadStatus status) {
    for (var i = 0; i < tasks.length; i++) {
      final current = tasks[i];
      if (status == MangaDownloadStatus.paused ? current.running : current.status == MangaDownloadStatus.paused) {
        tasks[i] = current.copyWith(status: status);
      }
    }
    events.add(tasks.toList());
  }
}

// 首次失败后挂起同一个入口的下一次读取，其他调用照常返回。
class _RetryRead {
  final pending = Completer<void>();
  int attempts = 0;

  Future<void> read() async {
    if (++attempts == 1) throw StateError('合成读取失败');
    await pending.future;
  }
}

class _RetryWorkspace extends _Workspace {
  _RetryRead? sources, reposRead, session, categoriesRead, settingsRead, review;
  Completer<MangaLibraryPreferences>? pendingPreferences;
  late final afterWrite = Completer<void>();
  String? renamed;
  bool cleared = false;

  @override
  Future<List<MangaRemoteServerSummary>> remoteServers() async {
    await sources?.read();
    return super.remoteServers();
  }

  @override
  Future<List<MangaExtensionRepoSummary>> extensionRepos() async {
    await reposRead?.read();
    return super.extensionRepos();
  }

  @override
  Future<bool> hasSourceSession(String sourceId) async {
    await session?.read();
    return super.hasSourceSession(sourceId);
  }

  @override
  Future<List<MangaCategory>> categories() async {
    await categoriesRead?.read();
    if (renamed case final name?) {
      await afterWrite.future;
      return [MangaCategory(id: 2, name: name, order: 2)];
    }
    return super.categories();
  }

  @override
  Future<void> renameCategory(int id, String name) async {
    expect(id, 2);
    renamed = name;
  }

  @override
  Future<MangaLibraryPreferences> preferences() => pendingPreferences?.future ?? super.preferences();

  @override
  Future<MangaDownloadPreferences> downloadPreferences() async {
    await settingsRead?.read();
    return const MangaDownloadPreferences();
  }

  @override
  Future<List<MangaBackupReviewItem>> reviewItems({int offset = 0, int limit = 100}) async {
    await review?.read();
    if (cleared) {
      await afterWrite.future;
      return const [];
    }
    return const [MangaBackupReviewItem(id: 1, kind: MangaReviewKind.preference, label: '合成偏好')];
  }

  @override
  Future<void> clearReviewItems({int? id}) async {
    expect(id, 1);
    cleared = true;
  }
}

class _RetryDisplay extends Fake implements DisplayOrientationPort {
  final protection = _RetryRead();

  @override
  Future<void> setPrivacyCaptureSuppressed(Object owner, bool suppressed) async {
    if (suppressed) await protection.read();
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

  Future<void> open(WidgetTester tester, {bool narrow = false, bool pushRoute = false}) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = narrow ? const Size(360, 730) : const Size(411, 870);
    addTearDown(tester.view.reset);
    final page = MangaPage(runtime: runtime);
    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(narrow ? 1.3 : 1)),
          child: child!,
        ),
        home: pushRoute
            ? Builder(builder: (context) => TextButton(
                onPressed: () => Navigator.push(context, CampusPageRoute<void>(builder: (_) => page)),
                child: const Text('百宝箱'),
              ))
            : page,
      ),
    );
    if (pushRoute) await tester.tap(find.text('百宝箱'));
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, String label, {bool tooltip = false}) async {
    final target = tooltip ? find.byTooltip(label) : find.text(label);
    if (!tooltip && target.evaluate().isEmpty) {
      final nativeBars = find.byType(NativeTabBar).evaluate();
      if (nativeBars.isNotEmpty) {
        final bar = nativeBars.first.widget as NativeTabBar;
        final index = bar.items.indexWhere((item) => item.title == label);
        if (index >= 0) {
          await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
            'superxd/tab_bar',
            const StandardMethodCodec().encodeMethodCall(MethodCall('select', index)),
            (_) {},
          );
          await tester.pumpAndSettle();
          return;
        }
      }
    }
    if (target.hitTestable().evaluate().isEmpty) {
      await tester.ensureVisible(target);
      await tester.pumpAndSettle();
    }
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  Future<void> updateMenu(WidgetTester tester, String label) async {
    await tap(tester, '更新操作', tooltip: true);
    expect(find.text('下载队列').hitTestable(), findsOneWidget);
    await tester.tap(find.text(label).hitTestable());
    await tester.pumpAndSettle();
  }

  Finder batchButton(String label) => find.byWidgetPredicate((w) => w is CampusBatchButton && w.label == label);

  CampusBatchButton batchAction(WidgetTester tester, String label) => tester.widget<CampusBatchButton>(batchButton(label));

  group('首错重试', () {
    late _RetryWorkspace reads;
    setUp(() {
      reads = _RetryWorkspace()..enabled = true;
      runtime = MangaTestRuntime(MangaService(workspace: reads, publisher: _Publisher()));
      addTearDown(runtime.manga.dispose);
    });

    Future<void> retry(WidgetTester tester, _RetryRead read, String ready) async {
      final button = find.text('重试');
      await tester.ensureVisible(button);
      await tester.pumpAndSettle();
      final target = tester.element(find.ancestor(
        of: button, matching: find.bySubtype<FutureBuilder<dynamic>>(),
      ).first);
      Finder inTarget(Finder child) => find.descendant(
        of: find.byElementPredicate((element) => identical(element, target)),
        matching: child,
      );
      await tester.tap(button);
      await tester.pump();
      await tester.pump();
      expect(read.attempts, 2);
      expect(inTarget(find.byType(CampusLoading)), findsOneWidget);
      expect(inTarget(find.byType(CampusLoadError)), findsNothing);
      expect(inTarget(button), findsNothing);
      read.pending.complete();
      await tester.pumpAndSettle();
      expect(inTarget(find.text(ready)), findsOneWidget);
    }

    testWidgets('密码锁重试屏幕保护时不挂载密码键盘', (tester) async {
      final display = _RetryDisplay();
      await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: MangaPinLockView(
        service: runtime.manga, display: display, onBack: () {}, onAccepted: (_) {},
      )));
      await tester.pumpAndSettle();
      expect(find.text('屏幕保护开启失败'), findsOneWidget);
      expect(find.text('漫画已锁定'), findsNothing);
      await retry(tester, display.protection, '漫画已锁定');
    });

    testWidgets('设置摘要重试时撤下原错误', (tester) async {
      final settings = reads.settingsRead = _RetryRead();
      await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: MangaSettingsPage(
        service: runtime.manga, runtime: runtime, onClearData: (_) async {},
      )));
      await tester.pumpAndSettle();
      expect(find.text('当前设置读取失败'), findsOneWidget);
      await retry(tester, settings, '书架');
    });

    testWidgets('设置滚到底部进高级再返回，摘要回读保留原位置并禁用旧入口', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(400, 480);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: MangaSettingsPage(
        service: runtime.manga, runtime: runtime, onClearData: (_) async {},
      )));
      await tester.pumpAndSettle();
      final list = find.descendant(of: find.byType(ListView), matching: find.byType(Scrollable));
      final scroll = tester.state<ScrollableState>(list);
      scroll.position.jumpTo(scroll.position.maxScrollExtent);
      await tester.pumpAndSettle();
      final offset = scroll.position.pixels;
      expect(offset, greaterThan(0));
      final advanced = find.widgetWithText(CampusSettingRow, '高级');
      await tester.tap(advanced);
      await tester.pumpAndSettle();
      expect(find.byType(MangaAdvancedSettingsPage), findsOneWidget);
      final pending = reads.pendingPreferences = Completer<MangaLibraryPreferences>();
      await tester.tap(find.byTooltip('返回'));
      await tester.pumpAndSettle();
      expect(find.byType(CampusLoading), findsNothing);
      expect(tester.widget<CampusSettingRow>(advanced).subtitle, '无筛选 · 升序');
      expect(advanced.hitTestable(), findsNothing);
      expect(tester.state<ScrollableState>(list), same(scroll));
      expect(scroll.position.pixels, offset);
      pending.complete(const MangaLibraryPreferences(descending: true));
      await tester.pumpAndSettle();
      expect(tester.widget<CampusSettingRow>(advanced).subtitle, '无筛选 · 降序');
      expect(advanced.hitTestable(), findsOneWidget);
      expect(tester.state<ScrollableState>(list), same(scroll));
      expect(scroll.position.pixels, offset);
    });

    testWidgets('分类首错重试，改名后回读保留旧行并同时阻断列表与顶栏操作', (tester) async {
      final categories = reads.categoriesRead = _RetryRead();
      await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: MangaCategoriesPage(service: runtime.manga)));
      await tester.pumpAndSettle();
      expect(find.text('无法读取分类'), findsOneWidget);
      await retry(tester, categories, '科幻');
      await tap(tester, '科幻');
      await tester.enterText(find.byType(TextField), '星空');
      await tap(tester, '保存');
      expect(reads.renamed, '星空');
      expect(find.text('科幻'), findsOneWidget);
      expect(find.text('科幻').hitTestable(), findsNothing);
      expect(find.byTooltip('分类操作').hitTestable(), findsNothing);
      expect(find.byTooltip('新建分类').hitTestable(), findsNothing);
      reads.afterWrite.complete();
      await tester.pumpAndSettle();
      expect(find.text('星空').hitTestable(), findsOneWidget);
      expect(find.byTooltip('新建分类').hitTestable(), findsOneWidget);
    });

    testWidgets('备份待审项目首错重试，忽略后回读保留待审项且不能重复操作', (tester) async {
      final review = reads.review = _RetryRead();
      await tester.binding.setSurfaceSize(const Size(480, 1200));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: MangaBackupPage(service: runtime.manga, runtime: runtime)));
      await tester.pumpAndSettle();
      expect(find.text('待审项目'), findsOneWidget);
      await retry(tester, review, '合成偏好');
      await tap(tester, '待审项目操作', tooltip: true);
      await tap(tester, '忽略此项');
      await tap(tester, '忽略');
      expect(reads.cleared, isTrue);
      expect(find.text('合成偏好'), findsOneWidget);
      expect(find.byTooltip('待审项目操作').hitTestable(), findsNothing);
      expect(find.byTooltip('待审项目管理').hitTestable(), findsNothing);
      reads.afterWrite.complete();
      await tester.pumpAndSettle();
      expect(find.text('合成偏好'), findsNothing);
      expect(find.text('待审项目'), findsNothing);
    });

    testWidgets('图源首错重试撤下原错误', (tester) async {
      final sources = reads.sources = _RetryRead();
      await open(tester);
      await tap(tester, '浏览');
      expect(find.text('无法读取图源'), findsOneWidget);
      await retry(tester, sources, '合成书库');
    });

    testWidgets('扩展目录及扩展详情的验证会话分别重试', (tester) async {
      final repos = reads.reposRead = _RetryRead();
      await open(tester);
      await tap(tester, '浏览');
      await tap(tester, '扩展');
      expect(find.text('读取扩展失败'), findsOneWidget);
      await retry(tester, repos, '合成扩展');
      final session = reads.session = _RetryRead();
      reads.sessions.add(_manifest(1).sources.single.instanceId);
      await tap(tester, '合成扩展');
      expect(find.text('读取验证会话失败'), findsOneWidget);
      await retry(tester, session, '已保存验证会话');
    });

    testWidgets('检查范围重试时不能重复读取分类', (tester) async {
      await open(tester);
      await tap(tester, '更新');
      final categories = reads.categoriesRead = _RetryRead();
      await updateMenu(tester, '检查范围');
      expect(find.text('无法读取更新设置'), findsOneWidget);
      await retry(tester, categories, '智能更新');
    });
  });

  Future<TestGesture> dragCategory(WidgetTester tester) async {
    final handles = find.byType(ReorderableDragStartListener);
    final first = tester.getCenter(handles.first);
    final step = (tester.getCenter(handles.last) - first) / 2;
    expect(step.dy, closeTo(56 + 8, .1));
    final gesture = await tester.startGesture(first);
    await tester.pump(const Duration(milliseconds: 100));
    // 连续跨过每行中点，让拖动代理和插入空位逐帧更新。直接跳到下一行正中会命中它前面的插槽。
    for (var i = 0; i < 16; i++) {
      await gesture.moveBy(step / 8);
      await tester.pump(const Duration(milliseconds: 16));
    }
    return gesture;
  }

  for (final conflict in [false, true]) {
    testWidgets('分类仅把手可拖，松手只提交一次，${conflict ? "冲突后按最新顺序恢复" : "可跨两行移动"}', (tester) async {
      final categories = _CategoryWorkspace();
      final service = MangaService(workspace: categories, publisher: _Publisher());
      addTearDown(service.dispose);
      await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: MangaCategoriesPage(service: service)));
      await tester.pumpAndSettle();
      final handles = find.byType(ReorderableDragStartListener);
      void checkOrder(List<int> ids) {
        expect(handles, findsNWidgets(ids.length));
        for (final (index, id) in ids.indexed) {
          expect(tester.getCenter(find.text(_CategoryWorkspace.names[id]!)).dy,
              closeTo(tester.getCenter(handles.at(index)).dy, 1));
        }
      }
      checkOrder([8, 3, 9]);
      expect(find.text('12本'), findsOneWidget);
      expect(categories.summaries, 1);
      final first = tester.getCenter(handles.first);
      expect(tester.getSize(handles.first).shortestSide, greaterThanOrEqualTo(48));
      expect(tester.getCenter(find.text('默认')).dy, lessThan(first.dy));
      await tester.drag(find.text('星图'), tester.getCenter(handles.last) - first);
      await tester.pumpAndSettle();
      expect(categories.reorders, isEmpty);
      final gesture = await dragCategory(tester);
      expect(categories.reorders, isEmpty);
      await gesture.up();
      await tester.until(() => categories.reorders.isNotEmpty, '等待分类拖动回落');
      await tester.pump();
      expect(categories.reorders.single.before, [
        (id: 8, name: '星图'), (id: 3, name: '林海'), (id: 9, name: '云端'),
      ]);
      expect(categories.reorders.single.after, [3, 9, 8]);
      checkOrder([3, 9, 8]);
      expect(tester.widgetList<ReorderableDragStartListener>(handles).any((handle) => handle.enabled), isFalse);
      final actions = find.byWidgetPredicate((w) => w is IconButton && w.tooltip == '分类操作');
      expect(actions, findsNWidgets(3));
      expect(tester.widgetList<IconButton>(actions).any((button) => button.onPressed != null), isFalse);
      if (conflict) {
        // 另一入口已经提交了不同顺序，既不能沿用拖动前快照，也不能覆盖它。
        categories.order = [9, 8, 3];
        final pendingRead = categories.pendingRead = Completer<void>();
        categories.saving.completeError(StateError('顺序已变化'));
        await tester.pump();
        await tester.pump();
        checkOrder([8, 3, 9]);
        expect(handles.hitTestable(), findsNothing);
        expect(find.byTooltip('分类操作').hitTestable(), findsNothing);
        expect(find.text('分类未保存，请重试'), findsOneWidget);
        pendingRead.complete();
      } else {
        categories.saving.complete();
      }
      await tester.pumpAndSettle();
      expect(categories.reads, 2);
      expect(categories.summaries, 2);
      expect(categories.reorders, hasLength(1));
      final expected = conflict ? [9, 8, 3] : [3, 9, 8];
      expect(categories.order, expected);
      checkOrder(expected);
      expect(tester.widgetList<ReorderableDragStartListener>(handles).every((handle) => handle.enabled), isTrue);
      await tester.tap(find.byTooltip('分类操作').at(1));
      await tester.pumpAndSettle();
      expect(find.text('上移').hitTestable(), findsOneWidget);
      expect(find.text('下移').hitTestable(), findsOneWidget);
    });
  }

  testWidgets('分类拖动跨锁屏后立即解锁，旧指针松手不能提交', (tester) async {
    final categories = _CategoryWorkspace();
    categories.saving.complete();
    final service = MangaService(workspace: categories, publisher: _Publisher())..mangaPinEnabled = true;
    addTearDown(service.dispose);
    final owner = Object();
    service.reportAccess(owner, unlocked: true);
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: MangaCategoriesPage(service: service)));
    await tester.pumpAndSettle();
    final handles = find.byType(ReorderableDragStartListener);
    final gesture = await dragCategory(tester);
    service.reportAccess(owner, unlocked: false);
    service.reportAccess(owner, unlocked: true);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(categories.reorders, isEmpty);
    expect(categories.order, [8, 3, 9]);
    expect(tester.widgetList<ReorderableDragStartListener>(handles).every((handle) => handle.enabled), isTrue);
  });

  testWidgets('管理返回回读分类失败禁用旧草稿，重试成功保留三态且只提交主动变更', (tester) async {
    final categories = _CategoryWorkspace();
    final service = MangaService(workspace: categories, publisher: _Publisher());
    addTearDown(service.dispose);
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      home: Scaffold(body: Builder(
        builder: (context) => TextButton(
          onPressed: () => pickMangaCategories(context, service, {
            11: {8, 3}, 12: {3},
          }),
          child: const Text('选择分类'),
        ),
      )),
    ));
    await tap(tester, '选择分类');
    await tap(tester, '林海');
    await tap(tester, '云端');
    await tap(tester, '管理');
    expect(find.byType(MangaCategoriesPage), findsOneWidget);
    final retry = categories.pickerRead = _RetryRead();
    await tap(tester, '返回', tooltip: true);
    expect(find.text('无法读取分类'), findsOneWidget);
    final save = mangaActionButton('保存');
    expect(tester.widget<ButtonStyleButton>(save).enabled, isFalse);
    await tester.tap(find.text('重试'));
    await tester.pump();
    expect(retry.attempts, 2);
    expect(tester.widget<ButtonStyleButton>(save).enabled, isFalse);
    expect(tester.widgetList<CheckboxListTile>(find.byType(CheckboxListTile)).every((tile) => tile.onChanged == null), isTrue);
    expect(categories.assignments, isEmpty);
    retry.pending.complete();
    await tester.pumpAndSettle();
    bool? checked(String name) => tester.widget<CheckboxListTile>(find.widgetWithText(CheckboxListTile, name)).value;
    expect(checked('星图'), isNull);
    expect(checked('林海'), isFalse);
    expect(checked('云端'), isTrue);
    await tap(tester, '保存');
    expect(categories.assignments.single.ids, {11, 12});
    expect(categories.assignments.single.add, {9});
    expect(categories.assignments.single.remove, {3});
  });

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
    port.events.add(link);
    await tester.pumpAndSettle();
    expect(find.text('信任第三方扩展仓库？'), findsNothing);
    expect(workspace.refreshed, 1);
    expect(workspace.repos, [Uri.parse(address)]);
  });

  testWidgets('仓库深链先解锁再检查，后台返回复用现有锁，不重复询问密码', (tester) async {
    final locked = _LockedRepoWorkspace()..official = false;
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
    expect(find.text('信任第三方扩展仓库？'), findsOneWidget);
    await tap(tester, '信任并添加');
    expect(locked.repos, [Uri.parse(address)]);
    expect(locked.pinnedKey, locked.signer);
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

  Future<void> openBatchMenu(WidgetTester tester) async {
    await tap(tester, '批量操作', tooltip: true);
    expect(find.text('批量选择').hitTestable(), findsOneWidget);
  }

  Future<void> startUpdates(WidgetTester tester, _Extensions plugins, int count) async {
    expect(plugins.calls, isEmpty);
    await tester.tap(find.text('全部更新 ($count)'));
    await tester.pump();
    await tester.pump();
    expect(find.text('全部更新？'), findsNothing);
    expect(plugins.calls, isNotEmpty);
  }

  testWidgets('按住书架甲书时另一指切历史，迟到长按不能抢占乙书的批量栏', (tester) async {
    final books = _NavigationWorkspace();
    runtime = MangaTestRuntime(MangaService(workspace: books, publisher: _Publisher()));
    addTearDown(runtime.manga.dispose);
    await open(tester);
    final shelf = tester.widget<MangaLibraryView>(find.byType(MangaLibraryView));
    final held = await tester.startGesture(tester.getCenter(find.text('星图')));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.text('历史'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 700));
    await held.up();
    await tester.pumpAndSettle();
    expect(shelf.batch.active, isFalse);
    expect(find.byType(MangaBatchBar), findsNothing);
    await tester.longPress(find.text('合成乙书'));
    await tester.pumpAndSettle();
    // 除指针取消外再直接模拟离屏分支的迟到回调，宿主应拒绝它并同步清掉书架选择。
    shelf.batch.select(true, const MangaLibraryEntry(id: 7, title: '星图'));
    expect(shelf.batch.active, isFalse);
    await tester.pumpAndSettle();
    expect(find.byType(MangaBatchBar), findsNothing);
    final bar = tester.widget<CampusBatchBar>(find.byType(CampusBatchBar));
    expect(bar.count, 1);
    expect(bar.actions.map((action) => action.label), ['加入书架', '移除历史']);
    await tap(tester, '移除历史');
    await tap(tester, '移除');
    expect(books.removedBooks, [2]);
    expect(books.shelfWrites, isEmpty);
    expect(books.downloaded, isEmpty);
  });

  testWidgets('未进入多选时全部更新不阻断底栏切换和系统返回书架', (tester) async {
    final plugins = await extensions(tester);
    await startUpdates(tester, plugins, 3);
    final nav = find.byType(CampusNavigationBar);
    void checkShelf() {
      expect(tester.widget<CampusNavigationBar>(nav).selected, 0);
      expect(find.byTooltip('筛选与排序').hitTestable(), findsOneWidget);
    }
    expect(find.text('更新中 1/3'), findsOneWidget);
    await tap(tester, '书架');
    checkShelf();
    await tap(tester, '浏览');
    expect(tester.widget<CampusNavigationBar>(nav).selected, 3);
    expect(find.text('更新中 1/3'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    checkShelf();
    plugins.pause.complete();
    await tester.pumpAndSettle();
    expect(plugins.calls, ['sample.books', 'sample.library', 'sample.review']);
  });

  testWidgets('图源筛选只在图源栏显示，切栏保留语言与显示停用项，扩展仍可独立筛选', (tester) async {
    await extensions(tester, setup: (plugins) {
      final english = plugins.installed['sample.library']!;
      plugins.installed[english.id] = MangaInstalledPluginSummary(repoId: english.repoId, manifest: english.manifest);
    });
    final filter = find.byTooltip('图源筛选');
    expect(filter, findsNothing);
    expect(find.text('搜索扩展'), findsOneWidget);
    await tap(tester, '中文');
    expect(find.text('星图'), findsOneWidget);
    expect(find.text('North'), findsNothing);
    await tap(tester, '图源');
    expect(filter, findsOneWidget);
    await tap(tester, '图源筛选', tooltip: true);
    await tap(tester, '全部语言');
    await tap(tester, '英语');
    await tap(tester, '显示停用项');
    await tap(tester, '关闭', tooltip: true);
    expect(find.text('合成书库'), findsOneWidget);
    expect(find.text('扩展已停用'), findsOneWidget);

    await tap(tester, '迁移');
    expect(filter, findsNothing);
    await tap(tester, '扩展');
    expect(filter, findsNothing);
    expect(find.text('星图'), findsOneWidget);
    expect(find.text('North'), findsNothing);
    await tap(tester, '图源');
    expect(filter, findsOneWidget);
    expect(find.text('合成书库'), findsOneWidget);
    expect(find.text('扩展已停用'), findsOneWidget);
  });

  testWidgets('扩展多选锁住正文横拖和分栏点按、横拖，关闭后恢复切栏', (tester) async {
    await extensions(tester);
    await openBatchMenu(tester);
    await tap(tester, '批量选择');
    final pages = find.byType(PageView);
    final tabs = find.byWidgetPredicate((w) => w is MangaTabs && w.equal);
    final source = tester.getCenter(find.text('图源'));
    final extensionsTab = tester.getCenter(find.text('扩展'));
    void checkLocked() {
      expect(tester.widget<PageView>(pages).controller!.page, closeTo(1, .001));
      expect(tester.widget<MangaTabs>(tabs).selected, 1);
      expect(find.text('已选 0 项'), findsOneWidget);
    }

    // 选中数为零仍在多选模式。用坐标操作被锁住的分栏，拖动途中也不能带动正文。
    await tester.tapAt(source);
    await tester.pumpAndSettle();
    checkLocked();
    for (final (start, end) in [
      (extensionsTab, source),
      (tester.getCenter(pages) + const Offset(150, 0), tester.getCenter(pages) - const Offset(150, 0)),
    ]) {
      final drag = await tester.startGesture(start);
      await drag.moveBy(const Offset(-30, 0));
      await drag.moveTo(end);
      await tester.pump();
      checkLocked();
      await drag.up();
      await tester.pumpAndSettle();
      checkLocked();
    }
    await tap(tester, '关闭', tooltip: true);
    await tester.drag(pages, const Offset(-300, 0));
    await tester.pumpAndSettle();
    expect(tester.widget<MangaTabs>(tabs).selected, 2);
    await tap(tester, '图源');
    expect(tester.widget<MangaTabs>(tabs).selected, 0);
  });

  testWidgets('扩展批量停用提交中，旧切栏与返回不能提前释放底栏', (tester) async {
    final plugins = await extensions(tester);
    final pending = plugins.togglePause = Completer<void>();
    CampusAdaptiveNavigationBar shell() => tester.widget<CampusAdaptiveNavigationBar>(find.byType(CampusAdaptiveNavigationBar));
    final switchTab = shell().onSelected;
    await tester.longPress(find.text('星图'));
    await tester.pumpAndSettle();
    await tap(tester, 'North');
    await tester.tap(batchButton('停用 (2)'));
    await tester.pump();
    await tester.pump();
    expect(plugins.toggleCalls, hasLength(2));
    switchTab(2);
    await tester.binding.handlePopRoute();
    await tester.pump(const Duration(milliseconds: 500));
    expect(shell().selected, 3);
    expect(shell().showReplacement, isTrue);
    final batch = tester.widget<CampusBatchBar>(find.byType(CampusBatchBar));
    expect(batch.count, 2);
    expect(batch.actions.every((button) => button.onTap == null), isTrue);
    expect(batchAction(tester, '停用 (2)').busy, isTrue);
    expect(find.text('已选 2 项'), findsOneWidget);
    pending.complete();
    await tester.pumpAndSettle();
    expect(plugins.toggleCalls, hasLength(2));
    expect(find.text('已停用 2 个扩展'), findsOneWidget);
    expect(shell().showReplacement, isFalse);
    expect(find.byType(CampusBatchBar), findsNothing);
  });

  testWidgets('iOS 扩展多选时在分栏和正文右滑均只退出多选', (tester) async {
    await open(tester, pushRoute: true);
    await tap(tester, '浏览');
    await tap(tester, '扩展');
    final pages = find.byType(PageView);
    for (final area in [find.text('扩展'), pages]) {
      await tester.longPress(find.text('合成扩展'));
      await tester.pumpAndSettle();
      expect(find.text('已选 1 项'), findsOneWidget);
      final start = Offset(24, tester.getCenter(area).dy);
      await tester.timedDragFrom(start, const Offset(300, 0), const Duration(milliseconds: 450));
      await tester.pumpAndSettle();
      expect(find.text('已选 1 项'), findsNothing);
      expect(tester.widget<PageView>(pages).controller!.page, closeTo(1, .001));
      expect(find.text('合成扩展').hitTestable(), findsOneWidget);
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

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
    final book = find.byKey(const ValueKey('sample.books'));
    expect(find.descendant(of: book, matching: find.text('v1.0.0')), findsOneWidget);
    expect(find.descendant(of: book, matching: find.textContaining('repo.example.com')), findsNothing);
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

  void expectDisabled(WidgetTester tester, Finder label) {
    final button = find.ancestor(of: label, matching: find.byWidgetPredicate((w) => w is ButtonStyleButton));
    expect(tester.widget<ButtonStyleButton>(button).onPressed, isNull);
  }

  testWidgets('多仓同编号标出签名指纹尾四位，其他仓库按钮只查看当前安装', (tester) async {
    final hubKey = MangaRepoSigningKey(keyId: kOfficialPluginHubKeyId, publicKey: kOfficialPluginHubPublicKey);
    final plugins = await extensions(tester, narrow: true, setup: (plugins) {
      plugins.otherRepos.add(MangaExtensionRepoSummary(
        id: 'hub',
        url: Uri.parse(kOfficialPluginHubMangaCatalogUrl),
        signingKey: hubKey,
        verifiedSigner: hubKey,
        plugins: [
          MangaCatalogPlugin(
            id: 'sample.books', name: '星图', languages: const ['zh'],
            version: const MangaPluginVersion(3, 0, 0),
            url: Uri.parse('https://hub.example.org/books.sxdmanga'),
            sha256: '1' * 64, size: 200,
          ),
        ],
      ));
    });
    Finder dotted(String label) => find.byWidgetPredicate((w) => w is DotSeparatedText && w.text == label);
    expect(dotted('v1.0.0 · repo.example.com'), findsWidgets);
    await tester.enterText(find.byType(TextField), '星图');
    await tester.pumpAndSettle();
    final suffix = plugins.signer.fingerprint.substring(60);
    expect(dotted('v1.0.0 · repo.example.com · $suffix'), findsOneWidget);
    expect(dotted('v3.0.0 · 插件中心 · ${hubKey.fingerprint.substring(60)}'), findsOneWidget);
    expect(find.text('全部更新 (1)'), findsOneWidget);
    await tap(tester, '已从repo.example.com安装');
    expect(find.bySemanticsLabel('sample.books · repo.example.com · $suffix'), findsOneWidget);
    expect(find.text('启用扩展'), findsOneWidget);
    expect(find.text('安装'), findsNothing);
    expect(plugins.calls, isEmpty);
  });

  testWidgets('同址换公钥不接管旧安装，检查失败的仓库退出批量更新', (tester) async {
    final plugins = await extensions(tester, setup: (plugins) {
      final old = plugins.installed['sample.books']!;
      plugins.installed[old.id] = MangaInstalledPluginSummary(
        repoId: old.repoId, repoIdentityKey: 'former', manifest: old.manifest,
      );
    });
    expect(find.text('全部更新 (2)'), findsOneWidget);
    plugins.batchEligible = false;
    runtime.manga.refreshExtensions();
    await tester.pumpAndSettle();
    expect(find.textContaining('全部更新 ('), findsNothing);
    await tester.enterText(find.byType(TextField), '星图');
    await tester.pumpAndSettle();
    await tap(tester, '已从其他仓库安装');
    expect(find.text('启用扩展'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, '更新'), findsNothing);
    expect(plugins.calls, isEmpty);
  });

  testWidgets('同摘要待审权限默认收起未变项，更新说明在其后并可展开', (tester) async {
    const changes = '新增图片线路\n更新目录适配\n调整章节顺序\n修复封面';
    final plugins = await extensions(tester, narrow: true, setup: (plugins) {
      plugins.stageReview();
      plugins.reviewChangelog = changes;
    });
    await tap(tester, '新月');
    await tap(tester, '核对 v2.0.0 新权限');
    final unchanged = find.textContaining('未变 ');
    final changelog = find.text(changes);
    expect(tester.getBottomLeft(unchanged).dy, lessThan(tester.getTopLeft(changelog).dy));
    expect(tester.widget<Text>(changelog).maxLines, 3);
    expect(find.text('目录 GET https://example.com/books'), findsNothing);
    await tap(tester, tester.widget<Text>(unchanged).data!);
    expect(find.text('目录 GET https://example.com/books'), findsOneWidget);
    await tap(tester, '展开更新说明');
    expect(tester.widget<Text>(changelog).maxLines, isNull);
    await tap(tester, '暂不更新');
    expect(plugins.approvals, 0);
  });

  for (final changeVersion in [true, false]) {
    testWidgets('待审版本的${changeVersion ? "版本" : "摘要"}变化后只能重新获取', (tester) async {
      final plugins = await extensions(tester, setup: (plugins) {
        plugins.stageReview();
        if (changeVersion) {
          plugins.reviewVersion = 3;
        } else {
          plugins.reviewDigest = '2' * 64;
        }
      });
      await tap(tester, '新月');
      await tap(tester, '核对 v2.0.0 新权限');
      expect(find.text(changeVersion ? '仓库已有 v3.0.0，请重新核对' : '同版本内容已变化，请重新核对'), findsOneWidget);
      expect(find.text('允许并更新'), findsNothing);
      await tap(tester, '重新获取');
      expect(plugins.approvals, 0);
      expect(plugins.calls, ['sample.review']);
    });
  }

  testWidgets('回退扩权先列出新增权限和放弃的待审版本，确认前保留现状', (tester) async {
    final plugins = await extensions(tester, setup: (plugins) {
      const id = 'sample.review';
      final previous = _manifest(2, id: id, name: '新月');
      final current = _manifest(3, id: id, name: '新月', expand: false);
      final pending = _manifest(4, id: id, name: '新月');
      plugins.reviewVersion = 4;
      plugins.installed[id] = MangaInstalledPluginSummary(
        repoId: 'catalog', enabled: true, manifest: current,
        previousVersion: previous.version, previousManifest: previous,
        pendingUpgrade: pending, pendingSha256: '0' * 64,
        pendingExpandedScope: pending.scope.difference(current.scope),
      );
    });
    await tap(tester, '新月');
    await tap(tester, '回退至 2.0.0');
    expect(find.text('新月  v3.0.0 → v2.0.0'), findsOneWidget);
    expect(find.text('将放弃待审的 v4.0.0'), findsOneWidget);
    expect(find.bySemanticsLabel('新增 目录 GET https://repo.example.com/books'), findsOneWidget);
    await tap(tester, '取消');
    expect(plugins.rollbacks, 0);
    expect(plugins.toggleCalls, isEmpty);
    await tap(tester, '回退至 2.0.0');
    await tap(tester, '允许并回退');
    expect(plugins.rollbacks, 1);
    expect(plugins.approvals, 0);
  });

  testWidgets('360×800 1.3倍下权限差异弹层更新、回退与重新获取的按钮均固定首屏可见，竖排主操作在上', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 1.3;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    Future<void> verifyButtons(String trigger, String primary, String secondary, {void Function(_Extensions)? setup}) async {
      await extensions(tester, narrow: true, setup: setup);
      await tap(tester, '新月');
      await tap(tester, trigger);
      final sheetRect = tester.getRect(find.byType(MangaSheet));
      final primaryBtn = find.ancestor(of: find.text(primary), matching: find.byWidgetPredicate((w) => w is ButtonStyleButton));
      final secondaryBtn = find.ancestor(of: find.text(secondary), matching: find.byWidgetPredicate((w) => w is ButtonStyleButton));
      final primaryRect = tester.getRect(primaryBtn);
      final secondaryRect = tester.getRect(secondaryBtn);
      expect(primaryRect.top, greaterThanOrEqualTo(sheetRect.top));
      expect(primaryRect.bottom, lessThanOrEqualTo(sheetRect.bottom));
      expect(secondaryRect.top, greaterThanOrEqualTo(sheetRect.top));
      expect(secondaryRect.bottom, lessThanOrEqualTo(sheetRect.bottom));
      if (primaryRect.top != secondaryRect.top) {
        expect(primaryRect.bottom, lessThanOrEqualTo(secondaryRect.top));
      }
      await tap(tester, secondary);
      await tap(tester, '关闭', tooltip: true);
    }
    await verifyButtons('核对 v2.0.0 新权限', '允许并更新', '暂不更新', setup: (plugins) {
      plugins.stageReview();
      plugins.reviewChangelog = '第一行变更\n第二行变更\n第三行变更\n第四行变更';
    });
    await verifyButtons('核对 v2.0.0 新权限', '重新获取', '暂不更新', setup: (plugins) {
      plugins.stageReview();
      plugins.reviewVersion = 3;
    });
    await verifyButtons('回退至 2.0.0', '允许并回退', '取消', setup: (plugins) {
      const id = 'sample.review';
      final previous = _manifest(2, id: id, name: '新月');
      final current = _manifest(3, id: id, name: '新月', expand: false);
      final pending = _manifest(4, id: id, name: '新月');
      plugins.reviewVersion = 4;
      plugins.installed[id] = MangaInstalledPluginSummary(
        repoId: 'catalog', enabled: true, manifest: current,
        previousVersion: previous.version, previousManifest: previous,
        pendingUpgrade: pending, pendingSha256: '0' * 64,
        pendingExpandedScope: pending.scope.difference(current.scope),
      );
    });
  });

  testWidgets('不兼容扩展在目录与详情提示更新应用，不能安装或更新，全部更新只提交兼容项', (tester) async {
    final plugins = await extensions(tester, setup: (plugins) {
      plugins.minAppBuilds['sample.books'] = 42;
      plugins.minAppBuilds['sample.library'] = 43;
      plugins.apiVersions['sample.ocean'] = 2;
      plugins.compatiblePluginIds = {'sample.books', 'sample.review'};
      plugins.pause.complete();
    });
    expect(find.text('全部更新 (2)'), findsOneWidget);
    expect(find.text('可安装'), findsNothing);
    expect(find.text('暂不可安装'), findsOneWidget);
    for (final (key, name, action) in [
      (const ValueKey('sample.library'), 'North', '更新'),
      (const ValueKey(('catalog', 'sample.ocean')), 'Ocean', '安装'),
    ]) {
      final row = find.byKey(key);
      expect(find.descendant(of: row, matching: find.textContaining('更新应用')), findsOneWidget);
      expect(find.descendant(of: row, matching: find.text('可$action')), findsNothing);
      await tap(tester, name);
      final sheet = find.byType(MangaSheet);
      expect(find.descendant(of: sheet, matching: find.textContaining('更新应用')), findsOneWidget);
      expectDisabled(tester, find.descendant(of: sheet, matching: find.text(action)));
      if (action == '更新') expect(find.text('启用扩展'), findsOneWidget);
      await tap(tester, '关闭', tooltip: true);
      expect(plugins.calls, isEmpty);
    }
    await startUpdates(tester, plugins, 2);
    await tester.pumpAndSettle();
    expect(plugins.calls, ['sample.books', 'sample.review']);
    expect(plugins.installed['sample.library']!.manifest.version.major, 1);
    expect(plugins.installed.containsKey('sample.ocean'), isFalse);
    expect(find.textContaining('全部更新 ('), findsNothing);
    expect(plugins.approvals, 0);
  });

  testWidgets('同版本目录标记为不兼容后不能批准待审升级，仍可管理当前版本', (tester) async {
    final plugins = await extensions(tester, setup: (plugins) {
      plugins.stageReview();
      plugins.apiVersions['sample.review'] = 2;
      plugins.compatiblePluginIds = {'sample.books', 'sample.library', 'sample.ocean'};
    });
    await tap(tester, '新月');
    expect(find.descendant(of: find.byType(MangaSheet), matching: find.textContaining('更新应用')), findsWidgets);
    expect(find.text('启用扩展'), findsOneWidget);
    await tap(tester, '核对 v2.0.0 新权限');
    expect(find.text('此版本需更新应用'), findsOneWidget);
    expectDisabled(tester, find.text('允许并更新'));
    expect(plugins.approvals, 0);
    expect(plugins.calls, isEmpty);
  });

  for (final (name, action) in [
    ('Ocean', '安装'),
    ('星图', '启用扩展'),
    ('新月', '允许并更新'),
  ]) {
    testWidgets('扩展详情兼容性或吊销状态变化后「$action」旧回调不写入', (tester) async {
      final plugins = await extensions(tester, setup: (plugins) {
        plugins.stageReview();
        final books = plugins.installed['sample.books']!;
        plugins.installed[books.id] = MangaInstalledPluginSummary(repoId: books.repoId, manifest: books.manifest);
      });
      await tap(tester, name);
      if (name == '新月') await tap(tester, '核对 v2.0.0 新权限');
      final service = runtime.manga;
      service.refresh();
      await tester.pumpAndSettle();
      final VoidCallback press;
      if (action == '启用扩展') {
        final toggle = tester.widget<CampusSwitchTile>(find.widgetWithText(CampusSwitchTile, action));
        press = () => toggle.onChanged(true);
      } else {
        press = tester.widget<ButtonStyleButton>(mangaActionButton(action)).onPressed!;
      }
      final revision = service.extensionRevision;
      final books = plugins.installed['sample.books']!;
      plugins.installed[books.id] = MangaInstalledPluginSummary(
        repoId: books.repoId, manifest: books.manifest, revoked: true,
      );
      plugins.apiVersions['sample.review'] = 2;
      plugins.apiVersions['sample.ocean'] = 2;
      plugins.compatiblePluginIds = {'sample.library'};
      service.refreshExtensions();
      await tester.pumpAndSettle();
      final sheet = find.byType(MangaSheet);
      expect(find.descendant(of: sheet, matching: find.textContaining('重新核对')), findsOneWidget);
      expect(find.descendant(of: sheet, matching: find.text(action)), findsNothing);
      press();
      await tester.pumpAndSettle();
      expect(plugins.calls, isEmpty);
      expect(plugins.toggleCalls, isEmpty);
      expect(plugins.approvals, 0);
      expect(service.extensionRevision, revision + 1);
      expect(find.textContaining('重新核对'), findsOneWidget);
      await tap(tester, '关闭', tooltip: true);
      await tap(tester, name);
      if (name == '新月') await tap(tester, '核对 v2.0.0 新权限');
      if (name == '星图') {
        expect(find.text('已吊销，无法启用'), findsOneWidget);
        expect(find.text(action), findsNothing);
      } else {
        expectDisabled(tester, find.descendant(of: sheet, matching: find.text(action)));
      }
    });
  }

  Future<void> unlockExtensions(WidgetTester tester) async {
    for (final digit in '6789'.split('')) {
      await tap(tester, digit);
    }
    await tap(tester, '解锁');
    expect(runtime.manga.mangaUnlocked, isTrue);
  }

  Future<_Extensions> openPinExtensions(WidgetTester tester) async {
    final plugins = _LockedExtensions();
    runtime = MangaTestRuntime(MangaService(workspace: plugins, publisher: _Publisher()));
    addTearDown(runtime.manga.dispose);
    await open(tester);
    await unlockExtensions(tester);
    await tap(tester, '浏览');
    await tap(tester, '扩展');
    return plugins;
  }

  Future<void> lockExtensions(WidgetTester tester) async {
    expect(runtime.manga.mangaUnlocked, isTrue);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.see(find.text('漫画已锁定'));
    expect(runtime.manga.mangaUnlocked, isFalse);
    expect(find.byType(MangaExtensionsPage, skipOffstage: false), findsOneWidget);
  }

  void expectNoBatchToast() {
    // 提示条有可关闭的实时区域，密码键盘本身也有实时区域。
    expect(find.byWidgetPredicate((w) =>
        w is Semantics && w.properties.liveRegion == true && w.properties.onDismiss != null), findsNothing);
  }

  testWidgets('iOS 锁定期间全部更新旧回调无效，解锁后一键更新无需原生确认', (tester) async {
    final plugins = await openPinExtensions(tester);
    plugins.pause.complete();
    final service = runtime.manga;
    final revision = service.extensionRevision;
    final update = mangaActionButton('全部更新 (3)');
    final press = tester.widget<ButtonStyleButton>(update).onPressed!;
    const channel = MethodChannel('superxd/native_ui');
    final messenger = tester.binding.defaultBinaryMessenger;
    final titles = <Object?>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'alert') titles.add(call.arguments['title']);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    await lockExtensions(tester);
    press();
    await tester.pumpAndSettle();
    expect(plugins.calls, isEmpty);
    expect(service.extensionUpdates.value, isNull);
    expect(service.extensionRevision, revision);
    expectNoBatchToast();
    await unlockExtensions(tester);
    await tester.tap(update);
    await tester.pumpAndSettle();
    expect(plugins.calls, ['sample.books', 'sample.library', 'sample.review']);
    expect(service.extensionRevision, revision + 1);
    expect(titles, isEmpty);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  for (final action in ['更新', '停用']) {
    testWidgets('全部$action进行中切后台锁定，批次结束不在锁屏显示结果', (tester) async {
      final plugins = await openPinExtensions(tester);
      final service = runtime.manga;
      final revision = service.extensionRevision;
      if (action == '更新') {
        await startUpdates(tester, plugins, 3);
      } else {
        plugins.togglePause = plugins.pause;
        await openBatchMenu(tester);
        await tester.tap(find.text('全部停用 (3)'));
        await tester.until(() => find.text('停用中 1/3').evaluate().isNotEmpty, '等待第二项停用');
      }
      expect(find.text('$action中 1/3'), findsOneWidget);
      await lockExtensions(tester);
      plugins.pause.complete();
      await tester.pumpAndSettle();
      expect(service.extensionRevision, revision + 1);
      expect(service.extensionUpdates.value, isNull);
      expect(service.extensionToggles.value, isNull);
      expect(find.text('漫画已锁定'), findsOneWidget);
      expectNoBatchToast();
    });
  }

  testWidgets('全部更新逐个下载，两个生效，一个新增权限保留旧版待审', (tester) async {
    final plugins = await extensions(tester);
    final reads = plugins.reads;
    final revision = runtime.manga.extensionRevision;
    await startUpdates(tester, plugins, 3);
    expect(find.text('更新中 1/3'), findsOneWidget);
    await tester.tap(find.text('更新中 1/3'));
    await tester.tap(find.text('星图'));
    await tester.pump();
    expect(find.text('启用扩展'), findsNothing);
    expect(plugins.calls, ['sample.books', 'sample.library']);
    expect(runtime.manga.extensionRevision, revision);
    plugins.pause.complete();
    await tester.pumpAndSettle();
    expect(plugins.calls, ['sample.books', 'sample.library', 'sample.review']);
    expect(plugins.reads, reads + 1);
    expect(runtime.manga.extensionRevision, revision + 1);
    runtime.manga.refresh();
    await tester.pumpAndSettle();
    expect(plugins.reads, reads + 1, reason: '普通通知不重复验签目录');
    expect(plugins.approvals, 0);
    expect(find.text('待审更新'), findsOneWidget);
    expect(findDotted('已更新 2 · 待审 1 · 失败 0'), findsOneWidget);
    expect(find.text('重试失败项'), findsNothing);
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
    await startUpdates(tester, plugins, 2);
    await tester.pumpAndSettle();
    expect(plugins.calls, ['sample.books', 'sample.review']);
    expect(findDotted('已更新 0 · 待审 1 · 失败 1'), findsOneWidget);
    expect(find.text('全部更新 (1)'), findsOneWidget);
    expect(find.textContaining('合成错误'), findsNothing);
    expect(plugins.approvals, 0);
    plugins.fail = null;
    await tap(tester, '重试失败项');
    expect(plugins.calls, ['sample.books', 'sample.review', 'sample.books']);
    expect(findDotted('已更新 1 · 待审 0 · 失败 0'), findsOneWidget);
    expect(find.text('重试失败项'), findsNothing);
  });

  testWidgets('全部停用与全部启用只处理筛选结果，直接清验证标记、部分失败不阻断且不批准待审权限', (tester) async {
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
    await openBatchMenu(tester);
    expect(find.text('全部停用 (2)'), findsOneWidget);
    expect(find.textContaining('全部启用'), findsNothing);

    expect(runtime.manga.needsVerification(booksSource), isTrue);
    plugins.togglePause = Completer<void>();
    await tester.tap(find.text('全部停用 (2)'));
    await tester.until(
      () => find.text('停用中 1/2').evaluate().isNotEmpty && find.text('星图').hitTestable().evaluate().isNotEmpty,
      '等待第二项停用和菜单退场',
    );
    expect(find.text('停用 2 个扩展？'), findsNothing);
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
    await openBatchMenu(tester);
    expect(find.text('全部启用 (2)'), findsOneWidget);
    expect(find.textContaining('全部停用'), findsNothing);

    plugins.togglePause = null;
    plugins.toggleCalls.clear();
    plugins.toggleFail = 'sample.books';
    await tap(tester, '全部启用 (2)');
    expect(find.text('启用 2 个扩展？'), findsNothing);
    expect(find.text('已启用 1 个扩展，1 个启用失败'), findsOneWidget);
    expect(find.textContaining('不可回显的启停错误'), findsNothing);
    expect(plugins.approvals, 0);
    expect(plugins.installed['sample.review']!.enabled, isTrue);
    expect(plugins.installed['sample.review']!.manifest.version.major, 1);
    expect(plugins.installed['sample.review']!.pendingUpgrade?.version.major, 2);
    expect(plugins.installed['sample.books']!.enabled, isFalse);
    await openBatchMenu(tester);
    expect(find.text('全部启用 (1)'), findsOneWidget);
    expect(find.text('全部停用 (1)'), findsOneWidget);
  });

  for (final enable in [false, true]) {
    final action = enable ? '启用' : '停用';
    testWidgets('扩展多选按${enable ? "搜索" : "语言"}筛选后只$action当前匹配的扩展', (tester) async {
      final plugins = await extensions(tester, setup: (plugins) {
        if (!enable) return;
        for (final id in ['sample.books', 'sample.library']) {
          final current = plugins.installed[id]!;
          plugins.installed[id] = MangaInstalledPluginSummary(repoId: current.repoId, manifest: current.manifest);
        }
      });
      await tester.longPress(find.text('星图'));
      await tester.pumpAndSettle();
      expect(find.text('已选 1 项'), findsOneWidget);
      if (enable) {
        await tester.enterText(find.byType(TextField), 'NOR');
        await tester.pumpAndSettle();
      } else {
        await tap(tester, '英语');
      }
      expect(find.text('星图'), findsNothing);
      expect(find.text('已选 0 项'), findsOneWidget);
      await tap(tester, 'North');
      expect(find.text('已选 1 项'), findsOneWidget);
      await tap(tester, '$action (1)');
      expect(find.text('$action 1 个扩展？'), findsNothing);
      expect(plugins.toggleCalls, [('sample.library', enable, const MangaPluginVersion(1, 0, 0))]);
      expect(plugins.installed['sample.books']!.enabled, !enable);
      expect(plugins.installed['sample.library']!.enabled, enable);
    });
  }

  testWidgets('扩展多选筛到零匹配时不能提交隐藏项', (tester) async {
    final plugins = await extensions(tester);
    await tester.longPress(find.text('星图'));
    await tester.pumpAndSettle();
    expect(find.text('停用 (1)'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '没有这个扩展');
    await tester.pumpAndSettle();
    expect(find.text('没有匹配的已安装扩展'), findsOneWidget);
    expect(find.text('已选 0 项'), findsOneWidget);
    for (final label in ['启用 (0)', '停用 (0)']) {
      expect(batchAction(tester, label).onTap, isNull);
    }
    expect(plugins.toggleCalls, isEmpty);
  });

  testWidgets('切换扩展筛选会清空多选，恢复筛选后不可提交先前隐藏项', (tester) async {
    final plugins = await extensions(tester);
    await tester.longPress(find.text('星图'));
    await tester.pumpAndSettle();
    expect(find.text('已选 1 项'), findsOneWidget);
    await tap(tester, '英语');
    expect(find.text('已选 0 项'), findsOneWidget);
    await tap(tester, '全部');
    expect(find.text('已选 0 项'), findsOneWidget);
    expect(plugins.toggleCalls, isEmpty);
    expect(find.text('停用 (0)'), findsOneWidget);
    expect(batchAction(tester, '停用 (0)').onTap, isNull);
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
    await openBatchMenu(tester);
    expect(find.text('全部启用 (2)'), findsOneWidget);
    expect(find.text('全部停用 (1)'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('批量选择'), findsNothing);

    await tester.longPress(find.text('星图'));
    await tester.pumpAndSettle();
    expect(find.text('已选 1 项'), findsOneWidget);
    expect(find.text('启用 (1)'), findsOneWidget);
    expect(find.text('停用 (0)'), findsOneWidget);
    expect(find.text('签名仓库'), findsNothing);

    await tap(tester, '吊销源');
    await tap(tester, 'sample.broken');
    expect(find.text('已选 1 项'), findsOneWidget);

    await tap(tester, '全选', tooltip: true);
    expect(find.text('已选 3 项'), findsOneWidget);
    expect(find.text('启用 (2)'), findsOneWidget);
    expect(find.text('停用 (1)'), findsOneWidget);
    expect(find.byTooltip('取消全选'), findsOneWidget);

    await tap(tester, '反选', tooltip: true);
    expect(find.text('已选 0 项'), findsOneWidget);
    expect(find.byTooltip('全选'), findsOneWidget);

    await tap(tester, '全选', tooltip: true);
    expect(find.text('已选 3 项'), findsOneWidget);
    await tap(tester, '取消全选', tooltip: true);
    expect(find.text('已选 0 项'), findsOneWidget);

    await tap(tester, '星图');
    await tap(tester, 'North');
    expect(find.text('已选 2 项'), findsOneWidget);
    expect(find.text('启用 (1)'), findsOneWidget);
    expect(find.text('停用 (1)'), findsOneWidget);

    await tap(tester, '启用 (1)');
    expect(find.text('启用 1 个扩展？'), findsNothing);
    expect(find.text('已启用 1 个扩展'), findsOneWidget);
    expect(plugins.installed['sample.books']!.enabled, isTrue);
    expect(plugins.installed['sample.review']!.enabled, isFalse);
    expect(plugins.installed['sample.library']!.enabled, isTrue);
    expect(find.text('已选 0 项'), findsNothing);

    await openBatchMenu(tester);
    await tap(tester, '批量选择');
    expect(find.text('已选 0 项'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('已选 0 项'), findsNothing);
    expect(find.byType(MangaExtensionsPage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final migration in [false, true]) {
    testWidgets('${migration ? "迁移独立扩展页" : "浏览扩展栏"}目录回读时禁用全选、反选和旧回调，仍可关闭多选', (tester) async {
      final plugins = _Extensions()
        ..localOnly = true
        ..useSampleRepo = false;
      final incoming = plugins.installed.remove('sample.review')!;
      runtime = MangaTestRuntime(MangaService(workspace: plugins, publisher: _Publisher()));
      addTearDown(runtime.manga.dispose);
      await open(tester);
      for (final label in ['浏览', if (migration) ...['迁移', '本地', '星图', '前往扩展管理'] else '扩展']) {
        await tap(tester, label);
      }
      await openBatchMenu(tester);
      await tap(tester, '批量选择');
      Finder button(String label) => find.byWidgetPredicate((w) => w is CampusGlassCircleButton && w.label == label);
      VoidCallback? callback(String label) => tester.widget<CampusGlassCircleButton>(button(label)).onPressed;
      final selectAll = callback('全选')!;
      final invert = callback('反选')!;
      final paused = plugins.catalogPause = Completer<void>();
      plugins.installed.remove('sample.library');
      plugins.installed[incoming.id] = incoming;
      final reads = plugins.reads;
      runtime.manga.refreshExtensions();
      // 重绘前就可能收到旧回调，重绘后仍能看见旧列表，但两项操作都应已禁用。
      selectAll();
      await tester.pump();
      expect(plugins.reads, greaterThan(reads));
      expect(find.text('North'), findsOneWidget);
      expect(find.text('新月'), findsNothing);
      expect(find.text('已选 0 项'), findsOneWidget);
      for (final label in ['全选', '反选']) {
        expect(callback(label), isNull);
        await tester.tapAt(tester.getCenter(button(label)));
        await tester.pump();
        expect(find.text('已选 0 项'), findsOneWidget);
      }
      invert();
      await tester.pumpAndSettle();
      expect(find.text('已选 0 项'), findsOneWidget);
      paused.complete();
      await tester.pumpAndSettle();
      expect(find.text('North'), findsNothing);
      expect(find.text('新月'), findsOneWidget);
      expect(find.text('已选 0 项'), findsOneWidget);
      await tap(tester, '全选', tooltip: true);
      expect(find.text('已选 2 项'), findsOneWidget);
      await tap(tester, '反选', tooltip: true);
      expect(find.text('已选 0 项'), findsOneWidget);

      final closing = plugins.catalogPause = Completer<void>();
      runtime.manga.refreshExtensions();
      await tester.pump();
      expect(callback('全选'), isNull);
      await tap(tester, '关闭', tooltip: true);
      expect(find.text('已选 0 项'), findsNothing);
      closing.complete();
      await tester.pumpAndSettle();
      expect(find.byTooltip('批量操作').hitTestable(), findsOneWidget);
      expect(plugins.toggleCalls, isEmpty);
    });
  }

  testWidgets('批量菜单打开期间目录变更，旧数量不触发提交，重开只包含可操作项', (tester) async {
    final plugins = await extensions(tester);
    await openBatchMenu(tester);
    expect(find.text('全部停用 (3)'), findsOneWidget);
    plugins.stageReview(revoked: true);
    runtime.manga.refreshExtensions();
    await tester.pumpAndSettle();
    await tap(tester, '全部停用 (3)');
    expect(find.textContaining('个扩展？'), findsNothing);
    expect(plugins.toggleCalls, isEmpty);
    await openBatchMenu(tester);
    expect(find.text('全部停用 (2)'), findsOneWidget);
    expect(find.text('全部停用 (3)'), findsNothing);
  });

  testWidgets('全部更新进行中阻止并发批量启停与进入批量选择', (tester) async {
    final plugins = await extensions(tester);
    final menu = find.byWidgetPredicate((w) => w is IconButton && w.tooltip == '批量操作');
    expect(tester.widget<IconButton>(menu).onPressed, isNotNull);
    await startUpdates(tester, plugins, 3);
    expect(find.text('更新中 1/3'), findsOneWidget);
    expect(tester.widget<IconButton>(menu).onPressed, isNull);
    await tester.tapAt(tester.getCenter(menu));
    await tester.pump();
    expect(find.text('全部停用 (3)'), findsNothing);
    expect(find.text('批量选择'), findsNothing);
    await tester.longPress(find.text('星图'));
    await tester.pump();
    expect(find.text('停用 3 个扩展？'), findsNothing);
    expect(find.text('已选 0 项'), findsNothing);
    expect(find.text('已选 1 项'), findsNothing);
    expect(plugins.toggleCalls, isEmpty);
    plugins.pause.complete();
    await tester.pumpAndSettle();
    await openBatchMenu(tester);
    expect(find.text('全部停用 (3)'), findsOneWidget);
  });

  testWidgets('扩展启用与更新保留原流程，扩权升级和回退共用权限差异，卸载仍需确认', (tester) async {
    await open(tester);
    final service = runtime.manga;
    var revision = service.extensionRevision;
    await tap(tester, '浏览');
    await tap(tester, '扩展');
    expect(find.byType(MangaExtensionsPage), findsOneWidget);
    expect(find.text('启用扩展'), findsNothing);
    await tap(tester, '合成扩展');
    expect(workspace.enabled, isFalse);
    await tap(tester, '启用扩展');
    expect(find.text('同意启用'), findsNothing);
    expect(workspace.enabled, isTrue);
    expect(service.extensionRevision, ++revision);
    await tap(tester, '添加签名仓库');
    await tester.enterText(find.widgetWithText(TextField, '仓库地址'), 'https://repo.example.com/catalog.json');
    await tap(tester, '检查仓库');
    expect(find.text('添加官方扩展仓库？'), findsNothing);
    expect(workspace.repos, hasLength(1));
    expect(service.extensionRevision, ++revision);
    expect(workspace.pinnedKey, isNull);
    expect(workspace.expectedFingerprint, isNull);
    await tap(tester, 'repo.example.com');
    expect(find.text('官方签名'), findsOneWidget);
    await tap(tester, '公钥指纹');
    expect(find.text(workspace.signer.formattedFingerprint), findsOneWidget);
    await tap(tester, '关闭', tooltip: true);
    await tap(tester, '刷新仓库', tooltip: true);
    expect(workspace.refreshed, 1);
    expect(service.extensionRevision, ++revision);
    await tap(tester, '合成扩展');
    await tester.tap(find.widgetWithText(FilledButton, '更新'));
    await tester.pumpAndSettle();
    expect(find.text('更新扩展'), findsNothing);
    expect(service.extensionRevision, ++revision);
    expect(find.text('待审更新'), findsOneWidget);
    expect(find.text('新增权限'), findsOneWidget);
    await tap(tester, '合成扩展');
    await tap(tester, '核对 v2.0.0 新权限');
    expect(find.text('确认新权限'), findsOneWidget);
    expect(find.text('合成扩展  v1.0.0 → v2.0.0'), findsOneWidget);
    expect(find.text('新增 1项'), findsOneWidget);
    expect(find.text('移除 0项'), findsOneWidget);
    expect(find.bySemanticsLabel('新增 目录 GET https://repo.example.com/books'), findsOneWidget);
    expect(find.textContaining('repo.example.com/books'), findsOneWidget);
    expect(workspace.approved, isFalse);
    await tap(tester, '关闭', tooltip: true);
    expect(workspace.approved, isFalse);
    await tap(tester, '合成扩展');
    await tap(tester, '核对 v2.0.0 新权限');
    await tap(tester, '允许并更新');
    expect(workspace.approved, isTrue);
    expect(service.extensionRevision, ++revision);
    await tap(tester, '合成扩展');
    await tap(tester, '回退至 1.0.0');
    expect(find.text('确认新权限'), findsOneWidget);
    expect(find.text('新增 0项'), findsOneWidget);
    expect(find.text('移除 1项'), findsOneWidget);
    expect(find.bySemanticsLabel('移除 目录 GET https://repo.example.com/books'), findsOneWidget);
    expect(workspace.approved, isTrue);
    await tap(tester, '回退');
    expect(workspace.approved, isFalse);
    expect(service.extensionRevision, ++revision);
    await tap(tester, '合成扩展');
    await tap(tester, '卸载扩展');
    expect(workspace.removed, isFalse);
    await tap(tester, '卸载');
    expect(workspace.removed, isTrue);
    expect(service.extensionRevision, ++revision);
  });

  const hubAddress = 'https://huverse.github.io/superxd-plugins-hub/catalog.json';

  Future<void> openRepositories(WidgetTester tester) async {
    await tap(tester, '更多');
    // 窄屏大字号时管理组尚在懒加载区域，先从首屏滚到管理组。
    if (find.text('扩展仓库').evaluate().isEmpty) {
      await tester.drag(find.text('下载队列'), const Offset(0, -450));
      await tester.pumpAndSettle();
    }
    await tap(tester, '扩展仓库');
  }

  testWidgets('仓库详情刷新期间屏蔽关闭、返回、遮罩和下滑，成功后原位补齐已验签指纹', (tester) async {
    workspace
      ..cached = false
      ..repos.add(Uri.parse('https://repo.example.com/catalog.json'));
    await open(tester);
    await openRepositories(tester);
    await tap(tester, 'repo.example.com');
    await tap(tester, '公钥指纹');
    expect(find.text('刷新仓库后可查看签名公钥'), findsOneWidget);
    final pending = workspace.repoRefresh = Completer<void>();
    final refresh = find.text('刷新目录');
    await tester.ensureVisible(refresh);
    await tester.tap(refresh);
    await tester.pump();
    expect(find.text('正在刷新'), findsOneWidget);
    final close = find.ancestor(of: find.byTooltip('关闭'), matching: find.byType(IconButton));
    expect(tester.widget<IconButton>(close).onPressed, isNull);
    await tester.binding.handlePopRoute();
    await tester.tapAt(const Offset(20, 35));
    await tester.tap(find.byTooltip('关闭'), warnIfMissed: false);
    final panel = find.byType(CampusSheetPanel);
    await tester.flingFrom(tester.getRect(panel).topCenter + const Offset(0, 13), const Offset(0, 490), 1600);
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(PluginRepoSheet), findsOneWidget);
    expect(workspace.refreshed, 1);
    pending.complete();
    await tester.pumpAndSettle();
    expect(find.text('目录已刷新'), findsOneWidget);
    expect(find.text(workspace.signer.formattedFingerprint), findsOneWidget);
    expect(find.textContaining('密钥 ID  demo'), findsOneWidget);
    expect(find.text('刷新仓库后可查看签名公钥'), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(PluginRepoSheet), findsNothing);
  });

  testWidgets('第三方仓库拒绝无效签名，保留可信指纹，下一次超时不沿用验签错误', (tester) async {
    workspace
      ..official = false
      ..pinnedKey = workspace.signer
      ..repos.add(Uri.parse('https://repo.example.com/catalog.json'))
      ..repoRefreshError = MangaRepoErrors.invalidCatalog;
    await open(tester);
    await openRepositories(tester);
    await tap(tester, '合成仓库');
    await tap(tester, '刷新目录');
    final rejected = find.text('校验未通过，已拒绝新目录');
    expect(rejected, findsOneWidget);
    expect(tester.widget<Text>(rejected).style?.color, CampusPalette.of(tester.element(rejected)).danger);
    expect(find.text('下载线路'), findsNothing);
    await tap(tester, '刷新目录失败');
    await tap(tester, '公钥指纹');
    expect(find.text(workspace.signer.formattedFingerprint), findsOneWidget);
    workspace.repoRefreshError = const MangaRemoteException('工作区已变化', code: MangaErrorCode.conflict);
    await tap(tester, '刷新目录');
    expect(rejected, findsNothing);
    await tap(tester, '刷新目录失败');
    workspace.repoRefreshError = const MangaPluginDigestMismatch();
    await tap(tester, '刷新目录');
    expect(tester.widget<Text>(rejected).style?.color, CampusPalette.of(tester.element(rejected)).danger);
    await tap(tester, '刷新目录失败');
    workspace.repoRefreshError = const MangaRemoteException('超时', code: MangaErrorCode.timeout);
    await tap(tester, '刷新目录');
    expect(rejected, findsNothing);
    expect(find.text('本次刷新失败：连接超时，仍用已核验目录'), findsOneWidget);
    await tap(tester, '刷新目录失败');
    workspace.repoRefreshError = null;
    await tap(tester, '刷新目录');
    expect(find.textContaining('本次刷新失败'), findsNothing);
    expect(find.text('目录已刷新'), findsOneWidget);
  });

  for (final mirrors in [false, true]) {
    testWidgets('仓库详情锁屏撤销旧弹层，解锁后按新身份重新打开并可操作（镜像层 $mirrors）', (tester) async {
      final plugins = await openPinExtensions(tester);
      final hub = EndpointRouteHub();
      addTearDown(hub.dispose);
      plugins
        ..useSampleRepo = false
        ..endpointRoutes = hub
        ..official = false
        ..pinnedKey = MangaRepoSigningKey(keyId: kOfficialPluginHubKeyId, publicKey: kOfficialPluginHubPublicKey)
        ..repos.add(Uri.parse(hubAddress));
      runtime.manga.refreshExtensions();
      await tester.pumpAndSettle();
      await tap(tester, '合成仓库');
      if (mirrors) {
        await tap(tester, '下载线路');
        await tester.ensureVisible(find.text('刷新目录').last);
        await tester.pumpAndSettle();
      }
      final old = tester.widget<FilledButton>(find.ancestor(
        of: find.text('刷新目录').hitTestable(), matching: find.bySubtype<FilledButton>(),
      )).onPressed!;
      plugins
        ..pinnedKey = plugins.signer
        ..repos[0] = Uri.parse('https://new.example.com/catalog.json');
      await lockExtensions(tester);
      await unlockExtensions(tester);
      expect(find.byType(EndpointRouteSheet), findsNothing);
      expect(find.byType(PluginRepoSheet), findsNothing);
      old();
      await tester.pumpAndSettle();
      expect(plugins.refreshed, 0);
      await tap(tester, '合成仓库');
      expect(find.text('下载线路'), findsNothing);
      await tap(tester, '公钥指纹');
      expect(find.text(plugins.signer.formattedFingerprint), findsOneWidget);
      await tap(tester, '刷新目录');
      expect(find.text('目录已刷新'), findsOneWidget);
      expect(plugins.refreshed, 1);
    });
  }

  testWidgets('手输插件中心地址时也核对内置公钥，异钥不可通过第三方确认加入', (tester) async {
    workspace.official = false;
    await open(tester);
    await tap(tester, '浏览');
    await tap(tester, '扩展');
    await tap(tester, '添加签名仓库');
    await tester.enterText(find.widgetWithText(TextField, '仓库地址'), hubAddress);
    await tap(tester, '检查仓库');
    expect(find.text(MangaRepoErrors.fingerprintMismatch.message), findsOneWidget);
    expect(find.text('信任并添加'), findsNothing);
    expect(workspace.repos, isEmpty);
  });

  testWidgets('插件中心详情共用镜像快照，单独复测、选线和刷新分开执行', (tester) async {
    final hub = EndpointRouteHub();
    addTearDown(hub.dispose);
    workspace
      ..endpointRoutes = hub
      ..official = false
      ..pinnedKey = MangaRepoSigningKey(keyId: kOfficialPluginHubKeyId, publicKey: kOfficialPluginHubPublicKey)
      ..repos.add(Uri.parse(hubAddress));
    hub.record(hub.mirrorKey(EndpointHubMirrorId.pages, 'manga/catalog'), rttMs: 8,
        failureClass: EndpointFailureClass.signatureOrHashInvalid);
    await open(tester, narrow: true);
    await openRepositories(tester);
    await tap(tester, '合成仓库');
    expect(find.text('校验未通过，已拒绝新目录'), findsOneWidget);
    await tap(tester, '下载线路');
    expect(find.byType(EndpointRouteSheet), findsOneWidget);
    expect(find.text('C97F…BA6E'), findsOneWidget);
    expect(workspace.probes, isEmpty);
    await tap(tester, '官方 Pages');
    expect(hub.preferredMirror, isNull);
    await tap(tester, '重新测速 大陆镜像 2', tooltip: true);
    expect(workspace.probes, [EndpointHubMirrorId.cdn]);
    expect(find.text('730ms'), findsOneWidget);
    await tap(tester, '大陆镜像 2');
    expect(hub.preferredMirror, EndpointHubMirrorId.cdn);
    expect(workspace.refreshed, 0);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tap(tester, '刷新目录');
    expect(workspace.refreshed, 1);
    expect(find.text('下载线路'), findsOneWidget);
    expect(find.text('校验未通过，已拒绝新目录'), findsNothing);
  });

  testWidgets('扩展空态一键添加插件中心，仅绑定内置指纹，不预览或自动安装', (tester) async {
    workspace.removed = true;
    await open(tester, narrow: true);
    await tap(tester, '浏览');
    await tap(tester, '扩展');
    const label = '一键添加 SuperXD 插件中心';
    await tap(tester, label);
    expect(workspace.repos, [Uri.parse(hubAddress)]);
    expect(workspace.pinnedKey?.keyId, 'superxd-community');
    expect(workspace.pinnedKey?.fingerprint, 'C97F8C8463F85B16F5D86CB8D7A22B1D6361DA253246F3D2E3176FE91E5ABA6E');
    expect(workspace.inspections, 0);
    expect(workspace.removed, isTrue);
    expect(find.text('合成扩展'), findsOneWidget);
    expect(find.text(label), findsNothing);
    expect(find.text('信任第三方扩展仓库？'), findsNothing);
  });

  testWidgets('首次打开静默检查一次，无变化不重读，手动检查有变化仅回读目录', (tester) async {
    final plugins = _CheckingExtensions();
    final service = MangaService(workspace: plugins, publisher: _Publisher());
    addTearDown(service.dispose);
    runtime = MangaTestRuntime(service);
    await open(tester);
    expect(plugins.updateChecks, [true]);
    expect(service.extensionRevision, 0);
    await tester.pumpWidget(const SizedBox.shrink());
    await open(tester);
    await tap(tester, '浏览');
    await tap(tester, '扩展');
    expect(plugins.updateChecks, [true]);
    final reads = plugins.reads;
    final check = find.byTooltip('检查扩展更新');
    await tester.ensureVisible(check);
    await tester.pumpAndSettle();
    await tester.tap(check);
    await tester.pump();
    expect(plugins.updateChecks, [true, false]);
    expect(service.checkingExtensions.value, isTrue);
    expectDisabled(tester, find.text('全部更新 (3)'));
    expect(await service.checkExtensionUpdates(), isNull);
    expect(plugins.updateChecks, [true, false]);
    expect(service.extensionRevision, 0);
    expect(plugins.reads, reads);
    plugins.manualCheck.complete((total: 1, failed: 0, changed: true));
    await tester.pumpAndSettle();
    expect(service.checkingExtensions.value, isFalse);
    expect(service.extensionRevision, 1);
    expect(plugins.reads, reads + 1);
    expect(plugins.calls, isEmpty);
    expect(find.text('全部更新 (3)'), findsOneWidget);
  });

  testWidgets('无痕启动不检查扩展更新', (tester) async {
    final plugins = _CheckingExtensions(incognito: true);
    runtime = MangaTestRuntime(MangaService(workspace: plugins, publisher: _Publisher()));
    addTearDown(runtime.manga.dispose);
    await open(tester);
    await tap(tester, '浏览');
    await tap(tester, '扩展');
    expect(plugins.updateChecks, isEmpty);
    expect(plugins.calls, isEmpty);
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
    expect(findDotted('第三方 · 已固定公钥 · v2 · 指纹 ${key.fingerprint.substring(0, 4)}…${key.fingerprint.substring(60)}'), findsOneWidget);
    await openRepositories(tester);
    await tap(tester, '合成仓库');
    expect(find.text('第三方 · 已固定公钥'), findsOneWidget);
    expect(find.text('下载线路'), findsNothing);
    await tap(tester, '公钥指纹');
    expect(find.textContaining('demo'), findsOneWidget);
    expect(find.text(address), findsOneWidget);
    expect(find.text(key.formattedFingerprint), findsOneWidget);
    await tap(tester, '复制指纹');
    expect(copied, key.formattedFingerprint);
    await tap(tester, '已复制公钥指纹');
    await tap(tester, '刷新目录');
    expect(workspace.refreshed, 1);
    await tap(tester, '目录已刷新');
    await tap(tester, '移除仓库');
    final revision = runtime.manga.extensionRevision;
    await tap(tester, '取消');
    expect(workspace.repos, isNotEmpty);
    expect(runtime.manga.extensionRevision, revision);
    await tap(tester, '移除仓库');
    await tap(tester, '移除');
    expect(workspace.repos, isEmpty);
    expect(runtime.manga.extensionRevision, revision + 1);
    expect(workspace.removed, isFalse);
    expect(find.text('合成仓库'), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tap(tester, '浏览');
    expect(find.text('合成仓库'), findsNothing);
    expect(find.text('合成扩展'), findsOneWidget);
  });

  testWidgets('从更多刷新仓库，在吊销生效后保存目录失败，回到扩展栏仍能看到吊销结果', (tester) async {
    final plugins = await extensions(tester, setup: (plugins) => plugins.failAfterRevocation = true);
    expect(find.text('已吊销'), findsNothing);
    await openRepositories(tester);
    await tap(tester, '刷新仓库', tooltip: true);
    expect(plugins.refreshed, 1);
    expect(plugins.installed['sample.books']!.revoked, isTrue);
    expect(find.text('刷新仓库失败'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tap(tester, '浏览');
    expect(find.text('已吊销'), findsOneWidget);
    await openBatchMenu(tester);
    expect(find.text('全部停用 (2)'), findsOneWidget);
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
    expect(find.text('第三方 · 已固定公钥'), findsOneWidget);
    expect(find.text('下载线路'), findsNothing);
    await tap(tester, '公钥指纹');
    expect(find.text('未知'), findsOneWidget);
    expect(find.text(workspace.signer.formattedFingerprint), findsOneWidget);
    expect(find.text('移除仓库'), findsOneWidget);
  });

  testWidgets('其他仓库即使同名同编号也不能提供已安装扩展的升级', (tester) async {
    workspace.installedRepo = 'other';
    workspace.repos.add(Uri.parse('https://catalog.example.org/list'));
    await open(tester);
    await tap(tester, '浏览');
    await tap(tester, '扩展');
    expect(find.text('合成扩展'), findsNWidgets(2));
    expect(find.text('可更新'), findsNothing);
    await tap(tester, '已从其他仓库安装');
    expect(find.text('启用扩展'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, '更新'), findsNothing);
  });

  testWidgets('空扩展态展示首次引导且不展示内置源、搜索栏与批量操作，可回图源和添加仓库', (tester) async {
    final plugins = await extensions(tester, narrow: true, setup: (plugins) {
      plugins.useSampleRepo = false;
      plugins.installed.clear();
    });
    expect(find.text('已安装'), findsNothing);
    expect(find.text('公开漫画目录'), findsNothing);
    expect(find.byType(CampusSearchField), findsNothing);
    expect(find.byTooltip('批量操作'), findsNothing);
    expect(find.text('一键添加 SuperXD 插件中心'), findsOneWidget);
    expect(find.text('安装签名扩展'), findsOneWidget);
    expect(find.text('添加自托管服务'), findsOneWidget);
    await tap(tester, '添加自托管服务');
    expect(find.text('本地图源'), findsOneWidget);
    await tap(tester, '扩展');
    await tap(tester, '安装签名扩展');
    await tester.enterText(find.widgetWithText(TextField, '仓库地址'), address);
    await tap(tester, '检查仓库');
    expect(find.text('同意并添加'), findsNothing);
    expect(plugins.repos, [Uri.parse(address)]);
    expect(find.text('安装签名扩展'), findsNothing);
    expect(find.text('添加自托管服务'), findsNothing);
    expect(plugins.toggleCalls, isEmpty);
    expect(plugins.calls, isEmpty);
  });

  for (final official in [true, false]) {
    testWidgets('无已安装扩展且仅有空的${official ? "官方" : "第三方"}仓库时按仓库类型显示首次引导，保留仓库管理', (tester) async {
      await extensions(tester, setup: (plugins) {
        plugins.useSampleRepo = false;
        plugins.installed.clear();
        plugins.repos.add(Uri.parse(address));
        plugins.cached = false;
        plugins.official = official;
        if (!official) plugins.pinnedKey = plugins.signer;
      });
      expect(find.text('安装签名扩展'), official ? findsOneWidget : findsNothing);
      expect(find.text('已安装'), findsNothing);
      expect(find.byTooltip('刷新仓库'), findsOneWidget);
      await tap(tester, official ? 'repo.example.com' : '合成仓库');
      expect(find.text('移除仓库'), findsOneWidget);
    });
  }

  testWidgets('移除仓库后仍有已安装扩展时不显示首次引导，多个已停用扩展可一起启用且均支持卸载', (tester) async {
    final plugins = await extensions(tester, setup: (plugins) {
      plugins.useSampleRepo = false;
      final books = plugins.installed['sample.books']!;
      final library = plugins.installed['sample.library']!;
      plugins.installed.clear();
      plugins.installed[books.id] = MangaInstalledPluginSummary(repoId: books.repoId, manifest: books.manifest);
      plugins.installed[library.id] = MangaInstalledPluginSummary(repoId: library.repoId, manifest: library.manifest);
    });
    expect(find.text('安装签名扩展'), findsNothing);
    expect(find.text('添加自托管服务'), findsNothing);
    await tap(tester, '星图');
    expect(find.text('卸载扩展'), findsOneWidget);
    await tap(tester, '关闭', tooltip: true);
    await openBatchMenu(tester);
    await tap(tester, '全部启用 (2)');
    expect(find.text('同意启用'), findsNothing);
    expect(plugins.toggleCalls.map((call) => (call.$1, call.$2)), unorderedEquals([
      ('sample.books', true), ('sample.library', true),
    ]));
    await openBatchMenu(tester);
    expect(find.text('全部停用 (2)'), findsOneWidget);
  });

  testWidgets('无扩展时引导回图源或经签名仓库一键安装并启用', (tester) async {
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
    await tap(tester, '合成扩展');
    expect(workspace.removed, isTrue);
    final revision = runtime.manga.extensionRevision;
    await tap(tester, '安装');
    expect(find.text('安装扩展'), findsNothing);
    expect(runtime.manga.extensionRevision, revision + 1);
    expect(workspace.removed, isFalse);
    expect(workspace.enabled, isTrue);
    expect(find.text('已安装'), findsOneWidget);
  });

  testWidgets('扩展当前版已吊销时标明旧版状态，不能直接启用但可审核安全新版', (tester) async {
    final plugins = await extensions(tester, setup: (plugins) => plugins.stageReview(revoked: true));
    final row = find.byKey(const ValueKey('sample.review'));
    expect(find.descendant(of: row, matching: find.textContaining('已吊销')), findsOneWidget);
    expect(find.descendant(of: row, matching: find.textContaining('1.0.0')), findsOneWidget);
    expect(find.text('待审更新'), findsOneWidget);
    await tap(tester, '新月');
    expect(find.text('启用扩展'), findsNothing);
    expect(find.text('批准新增权限？'), findsNothing);
    await tap(tester, '核对 v2.0.0 新权限');
    expect(find.textContaining('repo.example.com/books'), findsOneWidget);
    expect(plugins.approvals, 0);
    await tap(tester, '允许并更新');
    expect(plugins.approvals, 1);
    expect(plugins.toggleCalls, isEmpty);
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
    final toggle = find.widgetWithText(CampusSwitchTile, '彩色');
    expect(tester.widget<CampusSwitchTile>(toggle).value, isFalse);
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
    await tap(tester, '图源偏好', tooltip: true);
    expect(tester.widget<CampusSwitchTile>(toggle).value, isTrue);
    await tap(tester, '彩色');
    await tap(tester, '保存');
    expect(workspace.saved, {'auth': 'synthetic-new', 'color': 'false', 'language': 'ja'});
  });

  Future<void> selectRemote(WidgetTester tester) async {
    await tap(tester, '图源 2');
    await tester.tap(find.text('仅此源').last);
    await tester.pumpAndSettle();
    expect(find.text('图源 1'), findsOneWidget);
  }

  testWidgets('全局搜源即时分组，单源重试不丢其他结果，支持入架和详情', (tester) async {
    await open(tester);
    await tap(tester, '浏览');
    workspace.searching = true;
    await tap(tester, '全局搜源', tooltip: true);
    expect(find.byType(MangaGlobalSearchPage), findsOneWidget);
    expect(find.byIcon(CampusIcons.search), findsOneWidget);
    expect(workspace.searchSources, isEmpty);
    await tester.enterText(find.byType(TextField), 'ｘｔ');
    await tester.tap(find.byTooltip('搜索'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 220));
    expect(find.text('本机星图'), findsOneWidget);
    expect(find.text('停止'), findsOneWidget);
    workspace.search.complete();
    await tester.pumpAndSettle();
    await tap(tester, '重试');
    expect(workspace.searchSources, ['local', 'js_99', 'js_99']);
    expect(find.text('本机星图'), findsOneWidget);
    await tester.tap(find.text('加入书架').last);
    await tester.pumpAndSettle();
    expect(workspace.favorite, isTrue);
    expect(find.text('已在书架'), findsOneWidget);
    expect(find.text('加入书架'), findsOneWidget);
    await tap(tester, '远端星图');
    expect(find.byType(MangaDetailPage), findsOneWidget);
    await tap(tester, '返回', tooltip: true);
    await selectRemote(tester);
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

  Future<void> applyDynamicSearch(WidgetTester tester) async {
    workspace.dynamicFilters = Completer<List<MangaPluginFilterDef>>()..complete([dynamicSort]);
    await open(tester);
    await tap(tester, '浏览');
    workspace.searching = true;
    await tap(tester, '全局搜源', tooltip: true);
    await tester.enterText(find.byType(TextField), '星图');
    await tester.tap(find.byTooltip('搜索'));
    await tester.pump();
    expect(workspace.searchSources, ['local', 'js_99']);
    await tap(tester, '停止');
    await selectRemote(tester);
    expect(workspace.searchCancelled, isTrue);
    expect(workspace.filterRequests, isEmpty);
    await tap(tester, '筛选');
    expect(workspace.filterRequests, ['js_99']);
    expect(find.text('按热度排名'), findsOneWidget);
    await tap(tester, '不限');
    await tap(tester, '本周热门');
    await tap(tester, '应用筛选');
    expect(workspace.filters, {'rank': 'week'});
    expect(find.text('本周星图'), findsOneWidget);
  }

  testWidgets('全局搜源加载动态定义同帧点加入书架，定义变空仍按当前关键词重搜', (tester) async {
    await applyDynamicSearch(tester);
    workspace.search.complete();
    workspace.search = Completer<void>();
    workspace.pendingSync = Completer<void>();
    workspace.dynamicFilters = Completer<List<MangaPluginFilterDef>>();
    await tester.enterText(find.byType(TextField), ' 新星图 ');
    await tester.tap(find.text('已筛选'));
    expect(workspace.filterRequests, ['js_99', 'js_99']);
    // 不 pump，旧结果的入架按钮还没重建为禁用。
    await tester.tap(find.text('加入书架').hitTestable());
    workspace.dynamicFilters!.complete([]);
    await tester.pump();
    expect(workspace.favorite, isFalse);
    expect(find.text('本周星图'), findsNothing);
    expect(find.text('已筛选'), findsNothing);
    expect(workspace.remoteQueries, ['星图', '新星图']);
    expect(workspace.searchSources.last, 'js_99');
    workspace.pendingSync!.complete();
    workspace.search.complete();
    await tester.pumpAndSettle();
    expect(find.text('远端星图'), findsOneWidget);
  });

  testWidgets('全局搜源按需加载动态选项，定义变空时立即撤下旧结果并按当前关键词重搜', (tester) async {
    await applyDynamicSearch(tester);
    workspace.dynamicFilters = Completer<List<MangaPluginFilterDef>>()..complete([]);
    final cancelled = workspace.search;
    workspace.search = Completer<void>();
    await tester.enterText(find.byType(TextField), ' 新星图 ');
    await tester.tap(find.text('已筛选'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 180));
    expect(find.text('已筛选'), findsNothing);
    expect(find.text('暂无筛选项'), findsOneWidget);
    expect(find.text('本周星图'), findsNothing);
    expect(workspace.remoteQueries, ['星图', '新星图']);
    expect(workspace.searchSources.last, 'js_99');
    // 新请求尚无结果，旧回调与旧请求收尾都不能占用同一图源的分组或取消入口。
    cancelled.complete();
    await tester.pump();
    expect(find.text('停止').hitTestable(), findsOneWidget);
    expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, '停止')).onPressed, isNotNull);
    expect(find.text('连接超时，请重试'), findsNothing);
    expect(find.text('重试'), findsNothing);
    expect(find.text('远端星图'), findsNothing);
    workspace.search.complete();
    await tester.pumpAndSettle();
    expect(find.text('远端星图'), findsOneWidget);
    expect(find.text('停止'), findsNothing);
    expect(find.text('重试'), findsNothing);
    await tap(tester, '筛选');
    expect(workspace.remoteQueries, hasLength(2));
    expect(find.text('远端星图'), findsOneWidget);
  });

  for (final empty in [true, false]) {
    testWidgets('全局搜源${empty ? '动态定义变空' : '手动恢复不限'}且关键词为空时清除分组，不发起空搜索', (tester) async {
      await applyDynamicSearch(tester);
      workspace.search.complete();
      if (empty) workspace.dynamicFilters = Completer<List<MangaPluginFilterDef>>()..complete([]);
      await tester.enterText(find.byType(TextField), '   ');
      await tap(tester, '已筛选');
      if (empty) {
        expect(find.text('暂无筛选项'), findsOneWidget);
      } else {
        await tap(tester, '本周热门');
        await tap(tester, '不限');
        await tap(tester, '应用筛选');
      }
      expect(find.text('已筛选'), findsNothing);
      expect(find.text('本周星图'), findsNothing);
      expect(find.text('图源 1'), findsOneWidget);
      expect(workspace.remoteQueries, ['星图']);
    });
  }

  for (final global in [true, false]) {
    testWidgets('${global ? '全局搜源' : '目录'}布尔筛选可单独从开改为关再恢复不限，保留其他筛选', (tester) async {
      final fields = [
        _source.filters.single,
        const MangaPluginFilterDef(id: 'color', label: '彩色', type: MangaPluginFilterType.toggle),
      ];
      if (global) {
        workspace.dynamicFilters = Completer<List<MangaPluginFilterDef>>()..complete(fields);
        await open(tester, narrow: true);
        await tap(tester, '浏览');
        workspace.searching = true;
        await tap(tester, '全局搜源', tooltip: true);
        await selectRemote(tester);
        await tap(tester, '筛选');
      } else {
        await openDynamicFilters(tester);
        workspace.dynamicFilters!.complete(fields);
        await tester.pumpAndSettle();
      }
      final toggle = find.byType(CampusSegmented<String>);
      expect(tester.widget<CampusSegmented<String>>(toggle).selected, isEmpty);
      await tester.tap(find.widgetWithText(CampusMenuField<String>, '不限'));
      await tester.pumpAndSettle();
      await tap(tester, '连载');
      for (final (label, value) in const [('开', 'true'), ('关', 'false'), ('不限', '')]) {
        await tap(tester, label);
        await tap(tester, '应用筛选');
        expect(workspace.filters, {'state': 'ongoing', if (value.isNotEmpty) 'color': value});
        if (value.isNotEmpty) {
          await tap(tester, global ? '已筛选' : '筛选', tooltip: !global);
          expect(tester.widget<CampusSegmented<String>>(toggle).selected, value);
          expect(find.text('连载'), findsOneWidget);
        }
      }
    });
  }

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

  testWidgets('目录上下翻页只使用已提交的关键词，保留输入框里的新草稿', (tester) async {
    workspace.enabled = true;
    workspace.cover = remote;
    await open(tester);
    await tap(tester, '浏览');
    await tap(tester, '合成书库');
    final field = find.byType(TextField);
    await tester.enterText(field, ' 星图 ');
    await tap(tester, '搜索', tooltip: true);
    await tester.enterText(field, '草稿甲');
    await tap(tester, '下一页');
    expect(tester.widget<TextField>(field).controller!.text, '草稿甲');
    await tester.enterText(field, '草稿乙');
    await tap(tester, '上一页');
    expect(tester.widget<TextField>(field).controller!.text, '草稿乙');
    expect(workspace.catalogQueries, ['', '星图', '星图', '星图']);
    expect(workspace.cursors, [null, null, 'opaque-2', null]);
    await tester.showKeyboard(field);
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(workspace.catalogQueries.last, '草稿乙');
  });

  testWidgets('扩展目录透传翻页游标，切页和离页撤销封面，忽略迟到结果', (tester) async {
    workspace.enabled = true;
    workspace.cover = remote;
    await open(tester);
    await tap(tester, '浏览');
    await tap(tester, '合成书库');
    expect(find.text('上册'), findsOneWidget);
    expect(workspace.covers.single.ref, same(remote));
    expect(workspace.covers.single.id, _manifest(1).sources.single.instanceId);
    final next = workspace.holdCatalog = Completer<void>();
    await tester.tap(find.text('下一页'));
    await tester.pump();
    expect(find.text('上册'), findsNothing);
    expect(find.text('下一页'), findsNothing);
    expect(find.text('正在读取目录'), findsOneWidget);
    next.complete();
    await tester.pumpAndSettle();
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
    workspace.searching = true;
    await tap(tester, '全局搜源', tooltip: true);
    await tester.tap(find.byTooltip('搜索'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 180));
    expect(workspace.covers.single.id, 'js_99');
    await tap(tester, '停止');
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
    workspace.searching = true;
    await tap(tester, '全局搜源', tooltip: true);
    await tester.tap(find.byTooltip('搜索'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 180));
    await tap(tester, '停止');
    expect(workspace.searchCancelled, isTrue);
    workspace.search.complete();
    await tester.pumpAndSettle();
    expect(find.text('本机星图'), findsOneWidget);
    expect(find.text('重试'), findsNothing);
  });

  for (final cleanupFails in [false, true]) {
    testWidgets('分级写入时提前关闭筛选，提交后仍回读图源，清理失败=$cleanupFails', (tester) async {
      workspace.enabled = true;
      workspace.failRatingCleanup = cleanupFails;
      final write = workspace.ratingWrite = Completer<void>();
      await open(tester);
      await tap(tester, '浏览');
      expect(find.text('合成书库'), findsOneWidget);
      await tap(tester, '图源筛选', tooltip: true);
      await tap(tester, '青少年');
      await tester.tap(find.text('全年龄'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('保存中'), findsOneWidget);
      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();
      expect(find.text('合成书库'), findsOneWidget);
      write.complete();
      await tester.pumpAndSettle();
      expect(workspace.settings.maxContentRating, ContentRating.everyone);
      expect(find.text('合成书库'), findsNothing);
      expect(find.text('没有符合筛选的图源'), findsOneWidget);
    });
  }

  testWidgets('分级收紧直接保存，离开前台更新页时取消在途请求', (tester) async {
    await open(tester, narrow: true);
    await tap(tester, '浏览');
    await tap(tester, '图源筛选', tooltip: true);
    await tap(tester, '青少年');
    await tap(tester, '全年龄');
    expect(find.text('降低分级上限？'), findsNothing);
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

  testWidgets('书架下拉切换仅本机仍在检查，撤销漫画自动联网后取消检查并只重扫本地', (tester) async {
    final network = _ShelfPolicy();
    addTearDown(network.dispose);
    runtime = MangaTestRuntime(runtime.manga, network: network);
    await open(tester);
    await pullLibrary(tester);
    await tester.see(find.byTooltip('停止'));
    expect(workspace.checks, 1);
    expect(workspace.updateCancelled, isFalse);
    await network.setMode(NetworkMode.local);
    await tester.pump();
    expect(workspace.updateCancelled, isFalse);
    network.revokeAuto();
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

  testWidgets('书架菜单发起的检查也响应撤权，撤权后只保留本地重扫', (tester) async {
    final network = _ShelfPolicy();
    addTearDown(network.dispose);
    runtime = MangaTestRuntime(runtime.manga, network: network);
    await open(tester);
    await tap(tester, '书架操作', tooltip: true);
    await tester.tap(find.text('检查更新'));
    await tester.see(find.byTooltip('停止'));
    expect(workspace.checks, 1);
    expect(workspace.updateCancelled, isFalse);
    network.revokeAuto();
    await tester.pumpAndSettle();
    expect(workspace.updateCancelled, isTrue);
    await tap(tester, '书架操作', tooltip: true);
    expect(find.text('检查更新'), findsNothing);
    await tap(tester, '重扫本地漫画');
    expect(workspace.scans, 1);
    expect(workspace.checks, 1);
  });

  for (final menu in [true, false]) {
    testWidgets('书架${menu ? "操作菜单" : "读取收藏来源"}跨锁屏解锁后，只有重新发起的检查可以联网', (tester) async {
      workspace.completeUpdate = true;
      await open(tester);
      final service = runtime.manga..mangaPinEnabled = true;
      final lock = service.lockRevision;
      final pending = menu ? null : (workspace.pendingSources = Completer<List<MangaSourceGroup>>());
      if (menu) {
        await tap(tester, '书架操作', tooltip: true);
        expect(find.text('检查更新').hitTestable(), findsOneWidget);
      } else {
        await pullLibrary(tester);
        await tester.until(() => workspace.pendingSources == null, '等待读取收藏来源');
      }

      // 全程保留前台路由，单独验证锁定代次，防止后台取消掩盖迟到的操作。
      service.reportAccess(workspace, unlocked: false);
      expect(service.mangaUnlocked, isFalse);
      service.reportAccess(workspace, unlocked: true);
      expect(service.mangaUnlocked, isTrue);
      expect(service.lockRevision, lock + 1);
      if (pending == null) {
        await tester.tap(find.text('检查更新'));
      } else {
        pending.complete(await workspace.librarySources());
      }
      await tester.pumpAndSettle();
      expect(workspace.checks, 0);
      expect(workspace.scans, 0);
      expect(find.byTooltip('停止'), findsNothing);
      await tap(tester, '书架操作', tooltip: true);
      await tap(tester, '检查更新');
      expect(workspace.checks, 1);
      expect(workspace.scans, 0);
    });
  }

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
    expect(find.byTooltip('检查更新'), findsNothing);
    await tap(tester, '重扫本地文件', tooltip: true);
    expect(workspace.scans, 1);
    expect(workspace.checks, 0);
    expect(find.textContaining('更新 0 本'), findsNothing);
    await tap(tester, '重扫本地文件');
    expect(workspace.scans, 2);
    expect(find.text('共 1 本，6 章'), findsOneWidget);
  });

  Future<void> openUpdates(WidgetTester tester, {bool pushRoute = false}) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    workspace.updates.addAll([
      for (final id in [1, 2, 3])
        MangaUpdateEntry(
          mangaId: id, title: '星图 $id', chapterId: id, chapterName: '第 $id 话',
          fetchedAt: now, local: id == 1, offline: id == 2, downloadable: id == 3,
        ),
    ]);
    await open(tester, narrow: true, pushRoute: pushRoute);
    await tap(tester, '更新');
  }

  for (final action in ['左上返回', '系统返回', 'iOS 侧滑']) {
    final platform = TargetPlatformVariant.only(action == 'iOS 侧滑' ? TargetPlatform.iOS : TargetPlatform.android);

    Future<void> triggerBack(WidgetTester tester) async {
      switch (action) {
        case '左上返回':
          // 多选时左上按钮为「关闭」，退出多选后恢复「返回」。
          await tester.tap(find.byWidget(tester.widget<AppBar>(find.byType(AppBar)).leading!));
          break;
        case '系统返回':
          await tester.binding.handlePopRoute();
          break;
        case 'iOS 侧滑':
          await tester.timedDragFrom(const Offset(24, 36), const Offset(300, 0), const Duration(milliseconds: 450));
          break;
      }
    }

    Future<void> back(WidgetTester tester) async {
      await triggerBack(tester);
      await tester.pumpAndSettle();
    }

    Future<void> exitSelection(WidgetTester tester, String item, String selected, Type page) async {
      await tester.longPress(find.text(item));
      await tester.pumpAndSettle();
      expect(find.text(selected), findsOneWidget);
      final appBar = find.byType(AppBar);
      expect(find.descendant(of: appBar, matching: find.text(selected)), findsOneWidget);
      expect(find.descendant(of: appBar, matching: find.byTooltip('关闭')), findsOneWidget);
      expect(find.descendant(of: appBar, matching: find.byTooltip('反选')), findsOneWidget);
      if (page == MangaExtensionsPage) {
        // 两条入口都只装了一项。清空后仍能用顶栏操作，随后恢复选中再验证返回。
        await tap(tester, '反选', tooltip: true);
        expect(find.descendant(of: appBar, matching: find.text('已选 0 项')), findsOneWidget);
        expect(find.text('已选 0 项'), findsOneWidget);
        await tap(tester, '全选', tooltip: true);
        expect(find.descendant(of: appBar, matching: find.text(selected)), findsOneWidget);
      }
      await back(tester);
      expect(find.text(selected), findsNothing);
      expect(find.descendant(of: appBar, matching: find.byTooltip('返回')), findsOneWidget);
      expect(find.byType(page), findsOneWidget);
      expect(find.text(item).hitTestable(), findsOneWidget);
    }

    Future<void> leaveHome(WidgetTester tester) async {
      expect(find.byType(MangaPage), findsOneWidget);
      await back(tester);
      if (action == '系统返回') {
        expect(find.byTooltip('书架操作'), findsOneWidget);
        await back(tester);
      }
      expect(find.byType(MangaPage), findsNothing);
      expect(find.text('百宝箱'), findsOneWidget);
    }

    testWidgets('浏览扩展多选时$action先退出多选，再按普通规则返回', (tester) async {
      await open(tester, pushRoute: true);
      await tap(tester, '浏览');
      await tap(tester, '扩展');
      await exitSelection(tester, '合成扩展', '已选 1 项', MangaExtensionsPage);
      await leaveHome(tester);
    }, variant: platform);

    testWidgets('更新章节多选时$action先退出多选，再按普通规则返回', (tester) async {
      await openUpdates(tester, pushRoute: true);
      await exitSelection(tester, '第 1 话', '已选 1 章', MangaUpdatesPage);
      expect(find.byTooltip('检查更新'), findsOneWidget);
      await leaveHome(tester);
    }, variant: platform);

    testWidgets('更新标已读最后一批提交后等待收尾，$action仍由多选消费', (tester) async {
      await openUpdates(tester, pushRoute: true);
      await tester.longPress(find.text('第 1 话'));
      await tester.pumpAndSettle();
      await tap(tester, '全选', tooltip: true);
      final pending = workspace.finishingChapters = Completer<void>();
      await tester.tap(batchButton('标已读'));
      await tester.pump();
      expect(workspace.finishingChapters, isNull);
      expect(workspace.readChapters, [1, 2, 3]);
      expect(find.byTooltip('关闭'), findsOneWidget);
      final shell = find.byType(CampusAdaptiveNavigationBar);
      tester.widget<CampusAdaptiveNavigationBar>(shell).onSelected(2);
      await triggerBack(tester);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(MangaUpdatesPage), findsOneWidget);
      expect(find.text('已选 3 章'), findsOneWidget);
      expect(tester.widget<CampusAdaptiveNavigationBar>(shell).showReplacement, isTrue);
      expect(batchAction(tester, '标已读').busy, isTrue);
      pending.complete();
      await tester.pumpAndSettle();
      expect(find.byTooltip('检查更新'), findsOneWidget);
      expect(find.text('已选 3 章'), findsNothing);
      await leaveHome(tester);
    }, variant: platform);

    testWidgets('迁移推入的扩展管理多选时$action先退出多选，再回到迁移', (tester) async {
      workspace.localOnly = true;
      await open(tester);
      for (final label in ['浏览', '迁移', '本地', '星图', '前往扩展管理']) {
        await tap(tester, label);
      }
      await exitSelection(tester, '合成扩展', '已选 1 项', MangaExtensionsPage);
      await back(tester);
      expect(find.byType(MangaExtensionsPage), findsNothing);
      expect(find.byType(MangaMigrationPage), findsOneWidget);
      expect(find.text('前往扩展管理'), findsOneWidget);
    }, variant: platform);
  }

  testWidgets('标已读全部提交后收尾失败，退出多选且不提示重试已提交的章节', (tester) async {
    await openUpdates(tester);
    await tester.longPress(find.text('第 1 话'));
    await tester.pumpAndSettle();
    final pending = workspace.finishingChapters = Completer<void>();
    await tester.tap(batchButton('标已读'));
    await tester.pump();
    expect(workspace.finishingChapters, isNull);
    pending.completeError(StateError('合成续读卡发布失败'));
    await tester.pumpAndSettle();
    expect(workspace.readChapters, [1]);
    expect(find.text('已更新 1 章，后续处理失败'), findsOneWidget);
    expect(find.byTooltip('检查更新'), findsOneWidget);
  });

  testWidgets('更新全选可取消，反选与单项取消清空后退出，批量下载只取可下载项', (tester) async {
    await openUpdates(tester);
    Future<void> selectFirst() async {
      await tester.longPress(find.text('第 1 话'));
      await tester.pumpAndSettle();
      expect(find.text('已选 1 章'), findsOneWidget);
      expect(find.byTooltip('全选'), findsOneWidget);
    }
    for (final action in ['取消全部选择', '反选']) {
      await selectFirst();
      await tap(tester, '全选', tooltip: true);
      expect(find.text('已选 3 章'), findsOneWidget);
      expect(find.byTooltip('取消全部选择'), findsOneWidget);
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
      // [人工决策-2026-12-29 21:46:00] 五格固定，只有可下载项才激活下载格。
      expect(tester.widget<CampusBatchBar>(find.byType(CampusBatchBar)).actions.map((button) => button.label),
          ['下载', '标已读', '标未读', '书签', '删除离线']);
      expect(batchAction(tester, '下载').onTap, isNull);
      await tap(tester, '第 2 话');
      expect(batchAction(tester, '下载').onTap, isNull);
      await tap(tester, '第 3 话');
      expect(batchAction(tester, '下载').onTap, isNotNull);
      expect(find.text('已选 3 章'), findsOneWidget);
    }
    await select();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byTooltip('检查更新'), findsOneWidget);
    await select();
    workspace.failChapter = 2;
    await tester.tap(batchButton('标已读'));
    await tester.pumpAndSettle();
    expect(workspace.readChapters, [1]);
    expect(find.text('已选 2 章'), findsOneWidget);
    workspace.failChapter = null;
    await tester.tap(batchButton('标已读'));
    await tester.pumpAndSettle();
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
    await updateMenu(tester, '预计日历');
    expect(find.byType(MangaUpcomingPage), findsOneWidget);
    expect(find.text('今天'), findsOneWidget);
    expect(find.text('明天'), findsOneWidget);
    expect(find.text('连载 0'), findsOneWidget);
    await tap(tester, '明天');
    expect(find.text('连载 1'), findsNWidgets(2));
    await tap(tester, '返回', tooltip: true);
    await updateMenu(tester, '检查范围');
    expect(find.text('智能更新'), findsOneWidget);
    expect(find.text('仅用于自动检查'), findsOneWidget);
    await tap(tester, '科幻');
    await tap(tester, '跳过未读');
    await tap(tester, '跳过未开始');
    await tap(tester, '同步刷新元数据');
    expect(workspace.settings.excludedCategoryIds, {2});
    expect(workspace.settings.skipUnread, isTrue);
    expect(workspace.settings.skipUnstarted, isTrue);
    expect(workspace.settings.refreshMetadata, isTrue);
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

  testWidgets('检查期间推入预计日历，检查完成后返回仍保留结果摘要', (tester) async {
    final pending = workspace.pendingUpdate = Completer<MangaLibraryUpdateResult>();
    await open(tester);
    await tap(tester, '更新');
    await tap(tester, '检查更新', tooltip: true);
    expect(find.text('已处理 1 / 2 本'), findsOneWidget);
    await updateMenu(tester, '预计日历');
    expect(find.byType(MangaUpcomingPage), findsOneWidget);
    pending.complete(const MangaLibraryUpdateResult(updated: 2, failed: 1, skipped: 4));
    await tester.pumpAndSettle();
    expect(find.byType(MangaUpcomingPage), findsOneWidget);
    await tap(tester, '返回', tooltip: true);
    expect(find.text('更新 2 本，跳过 4 本，失败 1 本'), findsOneWidget);
    expect(find.byTooltip('检查更新'), findsOneWidget);
    expect(workspace.checks, 1);
  });

  testWidgets('同书跨日分组，长按选中当日全组，收起时保留半选，取消全部选择清空折叠项', (tester) async {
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
    expect(find.text('第 3 话'), findsNothing);
    // [人工决策-2026-12-29 21:46:00] 折叠组长按选整组，取消全部选择包含折叠项。
    await tester.longPress(find.text('星图').first);
    await tester.pumpAndSettle();
    expect(find.text('已选 2 章'), findsOneWidget);
    expect(find.text('已选2/2章'), findsOneWidget);
    await tap(tester, '展开', tooltip: true);
    expect(find.text('第 2 话'), findsOneWidget);
    await tap(tester, '第 3 话');
    await tap(tester, '收起', tooltip: true);
    expect(find.text('第 2 话'), findsNothing);
    expect(find.text('已选1/2章'), findsOneWidget);
    await tap(tester, '书签');
    expect(workspace.bookmarks, [2]);

    await tester.longPress(find.text('第 1 话'));
    await tester.pumpAndSettle();
    await tap(tester, '全选', tooltip: true);
    expect(find.text('已选 3 章'), findsOneWidget);
    expect(find.text('已选2/2章'), findsOneWidget);
    await tap(tester, '取消全部选择', tooltip: true);
    expect(find.byType(CampusBatchBar), findsNothing);
    expect(find.byTooltip('检查更新'), findsOneWidget);
    await tester.longPress(find.text('第 1 话'));
    await tester.pumpAndSettle();
    expect(find.text('已选 1 章'), findsOneWidget);
    await tap(tester, '书签');
    expect(workspace.bookmarks, [2, 1]);
  });

  testWidgets('浏览换绑同修订号的服务后只监听新工作区，销毁释放监听', (tester) async {
    final old = _BrowseService(_BatchExtensions());
    final plugins = _BatchExtensions()..installed.remove('sample.review');
    final current = _BrowseService(plugins);
    final controller = ScrollController();
    addTearDown(old.dispose);
    addTearDown(current.dispose);
    addTearDown(controller.dispose);
    Future<void> bind(MangaService service) async {
      await tester.pumpWidget(MaterialApp(
        theme: campusTheme(),
        home: MangaBrowseView(
          runtime: MangaTestRuntime(service), service: service, controller: controller,
          active: true, incognito: false, onBack: () {},
        ),
      ));
      await tester.pumpAndSettle();
    }

    await bind(old);
    expect(find.text('合成书库'), findsNWidgets(3));
    expect(old.listening, isTrue);
    await bind(current);
    expect(old.listening, isFalse);
    expect(current.listening, isTrue);
    expect(find.text('合成书库'), findsNWidgets(2));
    final reads = plugins.sourceReads;
    old.refreshExtensions();
    await tester.pumpAndSettle();
    expect(plugins.sourceReads, reads);
    await current.setExtensionsEnabled([plugins.installed.values.first], enabled: false);
    await tester.pumpAndSettle();
    expect(plugins.sourceReads, reads + 1);
    expect(find.text('合成书库'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(current.listening, isFalse);
  });

  Future<void> openSources(WidgetTester tester, _BatchExtensions plugins) async {
    runtime = MangaTestRuntime(MangaService(workspace: plugins, publisher: _Publisher(), challengeBridge: bridge));
    addTearDown(runtime.manga.dispose);
    await open(tester);
    await tap(tester, '浏览');
  }

  Future<void> openSourceMenu(WidgetTester tester, String id) async {
    final button = find.descendant(of: find.byKey(ValueKey(id)), matching: find.byTooltip('图源操作'));
    await tester.tap(button);
    await tester.pumpAndSettle();
  }

  for (final action in ['停用', '启用', '更新']) {
    testWidgets('全部$action中切回图源，第二项写完后的快照在批末只补读一次', (tester) async {
      final plugins = _BatchExtensions();
      final updating = action == '更新';
      final enabling = action == '启用';
      if (enabling) {
        plugins.installed.updateAll((_, plugin) => MangaInstalledPluginSummary(
          repoId: plugin.repoId, manifest: plugin.manifest,
        ));
      }
      final secondWrite = updating ? plugins.pause : (plugins.togglePause = Completer<void>());
      await openSources(tester, plugins);
      await tap(tester, '扩展');
      final reads = plugins.pluginReads;
      if (updating) {
        await startUpdates(tester, plugins, 3);
      } else {
        await openBatchMenu(tester);
        await tester.tap(find.text('全部$action (3)'));
      }
      await tester.until(
        () => find.text('$action中 1/3').evaluate().isNotEmpty && find.text('图源').hitTestable().evaluate().isNotEmpty,
        '等待第二项写入和菜单退场',
      );
      await tester.tap(find.text('图源'));
      await tester.until(() => plugins.pluginReads > reads, '等待图源读取排到第二项写入之后');
      secondWrite.complete();
      final intermediate = updating ? 3 : enabling ? 2 : 1;
      await tester.until(
        () => (runtime.manga.extensionUpdates.value?.done ?? runtime.manga.extensionToggles.value?.done) == 2 &&
            find.text('合成书库').evaluate().length == intermediate,
        '第三项写入前应看到前两项已生效的图源快照',
      );
      expect(find.text('新月书库'), findsNothing);
      plugins.lastWrite.complete();
      await tester.pumpAndSettle();

      const ids = ['sample.books', 'sample.library', 'sample.review'];
      if (updating) {
        expect(plugins.calls, ids);
        expect(plugins.installed['sample.review']!.manifest.version.major, 2);
        expect(find.text('新月书库'), findsOneWidget);
        expect(find.text('合成书库'), findsNWidgets(2));
      } else {
        expect(plugins.toggleCalls, [for (final id in ids) (id, enabling, const MangaPluginVersion(1, 0, 0))]);
        expect(plugins.installed.values.map((plugin) => plugin.enabled), everyElement(enabling));
        expect(find.text('合成书库'), findsNWidgets(enabling ? 3 : 0));
      }
      expect(plugins.pluginReads, reads + 2);
    });
  }

  testWidgets('图源置顶期间和离开图源栏期间的扩展变更分别合并补读，普通刷新不读图源', (tester) async {
    final plugins = _BatchExtensions()..pinPause = Completer<void>();
    await openSources(tester, plugins);
    final service = runtime.manga;
    final reads = plugins.sourceReads;
    service.refresh();
    await tester.pumpAndSettle();
    expect(plugins.sourceReads, reads);

    await openSourceMenu(tester, 'local');
    await tester.tap(find.text('置顶'));
    await tester.until(() => plugins.pinned.isNotEmpty && find.text('置顶').evaluate().isEmpty, '等待置顶开始且菜单退场');
    expect(plugins.pinned, {'local'});
    for (final id in ['sample.books', 'sample.library']) {
      await service.setExtensionsEnabled([plugins.installed[id]!], enabled: false);
    }
    await tester.pump();
    expect(plugins.sourceReads, reads);
    plugins.pinPause!.complete();
    await tester.pumpAndSettle();
    expect(find.text('合成书库'), findsOneWidget);
    expect(plugins.sourceReads, reads + 1);

    await tap(tester, '扩展');
    await service.setExtensionsEnabled(plugins.installed.values.where((p) => !p.enabled).toList(), enabled: true);
    await tester.pumpAndSettle();
    expect(plugins.sourceReads, reads + 1);
    await tap(tester, '图源');
    expect(find.text('合成书库'), findsNWidgets(3));
    expect(plugins.sourceReads, reads + 2);

    await tap(tester, '书架');
    await service.setExtensionsEnabled([plugins.installed['sample.review']!], enabled: false);
    await tester.pumpAndSettle();
    expect(plugins.sourceReads, reads + 2);
    await tap(tester, '浏览');
    expect(find.text('合成书库'), findsNWidgets(2));
    expect(plugins.sourceReads, reads + 3);
  });

  MangaPluginManifest twoSources(_BatchExtensions plugins, {bool only = true}) {
    final base = plugins.installed['sample.books']!.manifest;
    final source = base.sources.single.toJson();
    final manifest = MangaPluginManifest.decode({
      ...base.toJson(),
      'sources': [source, {...source, 'stableId': 'second', 'name': '第二书库'}],
    });
    if (only) plugins.installed.clear();
    plugins.installed[base.id] = MangaInstalledPluginSummary(repoId: 'catalog', manifest: manifest, enabled: true);
    return manifest;
  }

  testWidgets('待验证图源停用整个扩展，所有图源清验证标记和体检结果，重新启用不复现', (tester) async {
    final plugins = _BatchExtensions();
    final manifest = twoSources(plugins);
    await openSources(tester, plugins);
    final service = runtime.manga;
    for (final source in manifest.sources) {
      service.setNeedsVerification(source.instanceId, true);
    }
    await tap(tester, '图源体检', tooltip: true);
    expect(find.text('需要网页验证'), findsNWidgets(2));
    expect(find.text('142ms'), findsNWidgets(2));
    await tap(tester, '合成书库');
    final revision = service.extensionRevision;
    final reads = plugins.sourceReads;
    await tap(tester, '停用扩展');
    expect(service.extensionRevision, revision + 1);
    expect(plugins.sourceReads, reads + 1);
    final disabled = plugins.installed[manifest.id]!;
    expect(disabled.enabled, isFalse);
    expect(plugins.sessionClears, 0, reason: '持久会话由网关清理，界面无需重复提交');
    for (final source in manifest.sources) {
      expect(service.needsVerification(source.instanceId), isFalse, reason: source.name);
    }
    // 留在图源栏重新启用，单独核对扩展修订失效。
    await service.setExtensionsEnabled([disabled], enabled: true);
    await tester.pumpAndSettle();
    expect(find.text('合成书库'), findsOneWidget);
    expect(find.text('第二书库'), findsOneWidget);
    expect(find.text('需要网页验证'), findsNothing);
    expect(find.text('142ms'), findsNothing);
  });

  for (final fromSource in [true, false]) {
    testWidgets('${fromSource ? "图源菜单" : "扩展详情"}停用落库后清会话失败，清同包验证标记并提示部分失败', (tester) async {
      final plugins = _BatchExtensions()..failCleanup = 'sample.books';
      final manifest = twoSources(plugins);
      await openSources(tester, plugins);
      final service = runtime.manga;
      for (final source in manifest.sources) {
        service.setNeedsVerification(source.instanceId, true);
      }
      await tap(tester, '图源体检', tooltip: true);
      expect(find.text('142ms'), findsNWidgets(2));
      if (fromSource) {
        await tap(tester, '合成书库');
        await tap(tester, '停用扩展');
      } else {
        await tap(tester, '扩展');
        await tap(tester, '星图');
        await tap(tester, '启用扩展');
      }
      expect(find.text('扩展已停用，验证会话清理失败'), findsOneWidget);
      expect(find.textContaining('不可回显'), findsNothing);
      expect(plugins.sessionClears, 0);
      expect(plugins.toggleCalls, hasLength(1));
      final disabled = plugins.installed[manifest.id]!;
      expect(disabled.enabled, isFalse);
      for (final source in manifest.sources) {
        expect(service.needsVerification(source.instanceId), isFalse);
      }
      if (!fromSource) {
        await tap(tester, '关闭', tooltip: true);
        await tap(tester, '图源');
      }
      await service.setExtensionsEnabled([disabled], enabled: true);
      await tester.pumpAndSettle();
      expect(find.text('第二书库'), findsOneWidget);
      expect(find.text('需要网页验证'), findsNothing);
      expect(find.text('142ms'), findsNothing);
    });
  }

  testWidgets('批量停用区分会话清理失败与未停用，保留仍启用图源的验证状态', (tester) async {
    final plugins = _BatchExtensions()
      ..failCleanup = 'sample.books'
      ..toggleFail = 'sample.library';
    twoSources(plugins, only: false);
    await openSources(tester, plugins);
    final service = runtime.manga;
    for (final plugin in plugins.installed.values) {
      for (final source in plugin.manifest.sources) {
        service.setNeedsVerification(source.instanceId, true);
      }
    }
    await tap(tester, '扩展');
    await openBatchMenu(tester);
    await tap(tester, '全部停用 (3)');
    expect(find.text('已停用 2 个扩展，1 个停用失败，1 个扩展的验证会话清理失败'), findsOneWidget);
    expect(find.textContaining('不可回显'), findsNothing);
    expect(plugins.toggleCalls, hasLength(3));
    expect(plugins.sessionClears, 0);
    for (final plugin in plugins.installed.values) {
      expect(plugin.enabled, plugin.id == 'sample.library');
      for (final source in plugin.manifest.sources) {
        expect(service.needsVerification(source.instanceId), plugin.enabled);
      }
    }
  });

  testWidgets('清会话报错且首次核对失败，批末目录仍能确认停用并清验证标记', (tester) async {
    final plugins = _BatchExtensions()..failCleanup = 'sample.books';
    final manifest = twoSources(plugins, only: false);
    await openSources(tester, plugins);
    await tap(tester, '扩展');
    for (final source in manifest.sources) {
      runtime.manga.setNeedsVerification(source.instanceId, true);
    }
    await openBatchMenu(tester);
    plugins.failNextPluginRead = true;
    await tap(tester, '全部停用 (3)');
    expect(plugins.failNextPluginRead, isFalse);
    expect(find.text('已停用 3 个扩展，1 个扩展的验证会话清理失败'), findsOneWidget);
    expect(plugins.sessionClears, 0);
    for (final source in manifest.sources) {
      expect(runtime.manga.needsVerification(source.instanceId), isFalse);
    }
  });

  testWidgets('迁移独立扩展管理保存偏好，只清除所改图源的体检结果', (tester) async {
    final plugins = _BatchExtensions()..localOnly = true;
    final sources = twoSources(plugins).sources;
    await openSources(tester, plugins);
    await tap(tester, '图源体检', tooltip: true);
    expect(find.text('142ms'), findsNWidgets(2));
    for (final label in ['迁移', '本地', '星图', '前往扩展管理', '星图']) {
      await tap(tester, label);
    }
    await tester.tap(find.byTooltip('图源偏好').first);
    await tester.pumpAndSettle();
    await tap(tester, '彩色');
    await tap(tester, '保存');
    expect(plugins.saved['color'], 'true');
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tap(tester, '返回', tooltip: true);
    await tap(tester, '返回', tooltip: true);
    await tap(tester, '图源');
    for (final (index, source) in sources.indexed) {
      final row = find.byKey(ValueKey(source.instanceId));
      expect(row, findsOneWidget);
      expect(find.descendant(of: row, matching: find.text('142ms')), index == 0 ? findsNothing : findsOneWidget);
    }
  });

  testWidgets('从迁移进入独立扩展管理，停用再启用后不恢复原体检结果', (tester) async {
    final plugins = _BatchExtensions()..localOnly = true;
    final manifest = twoSources(plugins);
    await openSources(tester, plugins);
    await tap(tester, '图源体检', tooltip: true);
    expect(find.text('142ms'), findsNWidgets(2));
    for (final label in ['迁移', '本地', '星图', '前往扩展管理', '星图', '启用扩展']) {
      await tap(tester, label);
    }
    expect(plugins.installed[manifest.id]!.enabled, isFalse);
    await tap(tester, '星图');
    await tap(tester, '启用扩展');
    expect(plugins.installed[manifest.id]!.enabled, isTrue);
    await tap(tester, '返回', tooltip: true);
    await tap(tester, '返回', tooltip: true);
    await tap(tester, '图源');
    expect(find.text('第二书库'), findsOneWidget);
    expect(find.text('142ms'), findsNothing);
  });

  testWidgets('扩展修订到达后体检已完成项失效，迟到的旧结果也不能回填', (tester) async {
    final plugins = _BatchExtensions()..probePause = Completer<void>();
    twoSources(plugins);
    await openSources(tester, plugins);
    await tester.tap(find.byTooltip('图源体检'));
    await tester.until(() => find.text('142ms').evaluate().length == 1, '等待第一项体检');
    runtime.manga.refreshExtensions();
    await tester.pump();
    expect(find.text('142ms'), findsNothing);
    plugins.probePause!.complete();
    await tester.pumpAndSettle();
    expect(find.text('第二书库'), findsOneWidget);
    expect(find.text('142ms'), findsNothing);
    expect(find.textContaining('图源可用'), findsNothing);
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
    final id = _manifest(1).sources.single.instanceId;
    await openSourceMenu(tester, id);
    await tap(tester, '置顶');
    expect(workspace.pinned, {id});
    expect(find.text('已置顶'), findsOneWidget);
    expect(find.text('合成书库'), findsOneWidget);
    expect(find.text('扩展图源'), findsNothing);
    await tap(tester, '扩展');
    await tap(tester, '图源');
    expect(find.text('已置顶'), findsOneWidget);
    expect(find.text('合成书库'), findsOneWidget);
    await openSourceMenu(tester, id);
    await tap(tester, '取消置顶');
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
    expect(find.text('图源需要验证'), findsNothing);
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
    expect(find.text('已连接 0 个'), findsOneWidget);
    expect(find.text('Bangumi 等进度同步'), findsOneWidget);
    expect(find.textContaining('绑定'), findsNothing);
    final row = find.widgetWithText(CampusSettingRow, '追踪服务');
    // 窄屏状态超过余宽 45% 时允许换行，在能并排时核对行尾中心。
    tester.view.physicalSize = const Size(720, 960);
    await tester.pumpAndSettle();
    await tester.ensureVisible(row);
    await tester.pumpAndSettle();
    final summaryCenterY = tester.getCenter(find.descendant(of: row, matching: find.text('已连接 0 个'))).dy;
    final chevronCenterY = tester.getCenter(find.descendant(of: row, matching: find.byIcon(CampusIcons.next))).dy;
    expect((summaryCenterY - chevronCenterY).abs(), lessThanOrEqualTo(1.5));
  });

  Future<MangaService> openQueue(WidgetTester tester, _QueueWorkspace queue, {Size size = const Size(360, 760)}) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    addTearDown(queue.events.close);
    final service = MangaService(workspace: queue, publisher: _Publisher());
    addTearDown(service.dispose);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        home: MangaDownloadsPage(runtime: MangaTestRuntime(service), service: service),
      ),
    );
    await tester.pump();
    expect(queue.events.hasListener, isTrue);
    queue.events.add(queue.tasks.toList());
    await tester.pumpAndSettle();
    return service;
  }

  Future<void> taskMenu(WidgetTester tester, int chapterId) async {
    final menu = find.descendant(of: find.byKey(ValueKey(chapterId)), matching: find.byTooltip('任务操作'));
    await tester.ensureVisible(menu);
    await tester.pumpAndSettle();
    await tester.tap(menu);
    await tester.pumpAndSettle();
  }

  testWidgets('已结束仅收纳各代首份快照的终态，取消后重新入队及再次结束都留在原位', (tester) async {
    final queue = _QueueWorkspace();
    queue.tasks[0] = queue.tasks[0].copyWith(status: MangaDownloadStatus.cancelled);
    queue.tasks[2] = queue.tasks[2].copyWith(status: MangaDownloadStatus.published);
    final service = await openQueue(tester, queue, size: const Size(390, 1080));
    expect(find.text('已结束'), findsOneWidget);
    expect(find.text('第1话'), findsNothing);
    expect(find.text('第2话'), findsOneWidget);
    expect(find.text('第3话'), findsNothing);
    queue.tasks[0] = queue.tasks[0].copyWith(status: MangaDownloadStatus.queued);
    queue.events.add(queue.tasks.toList());
    await tester.pumpAndSettle();
    final first = tester.getTopLeft(find.text('第1话'));
    final second = tester.getTopLeft(find.text('第2话'));
    expect(first.dy, lessThan(second.dy));
    queue.tasks[0] = queue.tasks[0].copyWith(status: MangaDownloadStatus.cancelled);
    queue.tasks[1] = queue.tasks[1].copyWith(status: MangaDownloadStatus.published);
    queue.events.add(queue.tasks.toList());
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.text('第1话')), first);
    expect(tester.getTopLeft(find.text('第2话')), second);
    expect(find.text('第3话'), findsNothing);
    await tap(tester, '已结束');
    expect(find.text('第3话'), findsOneWidget);
    service.refresh(restored: true);
    await tester.pump();
    expect(queue.subscriptions, 2);
    queue.events.add(queue.tasks.toList());
    await tester.pumpAndSettle();
    expect(find.text('已结束'), findsOneWidget);
    expect(find.byTooltip('任务操作'), findsNothing);
    await tap(tester, '已结束');
    expect(find.byTooltip('任务操作'), findsNWidgets(3));
    queue.events.add(const []);
    await tester.pumpAndSettle();
    expect(find.text('已结束'), findsNothing);
    expect(find.text('暂无下载任务'), findsOneWidget);
  });

  testWidgets('首份空快照冻结空集合，同代加载重试不会收走新完成任务', (tester) async {
    final queue = _QueueWorkspace();
    final completed = queue.tasks.first.copyWith(status: MangaDownloadStatus.published);
    queue.tasks.clear();
    await openQueue(tester, queue);
    expect(find.text('暂无下载任务'), findsOneWidget);
    queue.events.add([completed]);
    await tester.pumpAndSettle();
    expect(find.text('第1话'), findsOneWidget);
    queue.events.addError(StateError('合成订阅异常'), StackTrace.current);
    await tester.pumpAndSettle();
    await tester.tap(find.text('重试'));
    await tester.pump();
    expect(queue.subscriptions, 2);
    queue.events.add([completed]);
    await tester.pumpAndSettle();
    expect(find.text('第1话'), findsOneWidget);
    expect(find.text('已结束'), findsNothing);
  });

  testWidgets('队列按书操作传书号，取消本书须确认且重锁后旧确认失效', (tester) async {
    final queue = _QueueWorkspace();
    final service = await openQueue(tester, queue);
    service
      ..mangaPinEnabled = true
      ..reportAccess(queue, unlocked: true);
    await taskMenu(tester, 2);
    await tap(tester, '本书置顶');
    expect(queue.tasks.map((task) => task.chapterId), [2, 1, 3]);
    await taskMenu(tester, 2);
    await tap(tester, '本书置底');
    expect(queue.bookMoves, [(8, true), (8, false)]);
    expect(queue.tasks.map((task) => task.chapterId), [1, 3, 2]);
    expect(queue.moves, isEmpty);
    await taskMenu(tester, 3);
    await tap(tester, '取消本书全部');
    expect(queue.cancellations, isEmpty);
    await tap(tester, '取消');
    expect(queue.cancellations, isEmpty);
    await taskMenu(tester, 1);
    await tap(tester, '取消本书全部');
    service
      ..reportAccess(queue, unlocked: false)
      ..reportAccess(queue, unlocked: true);
    await tap(tester, '取消下载');
    expect(queue.cancellations, isEmpty);
    await taskMenu(tester, 1);
    await tap(tester, '取消本书全部');
    await tap(tester, '取消下载');
    expect(queue.cancellations, [7]);
  });

  testWidgets('队列取消本书确认期间发起章已发布，仍取消同书剩余章节并保留离线章', (tester) async {
    final queue = _QueueWorkspace();
    await openQueue(tester, queue);
    await taskMenu(tester, 1);
    await tap(tester, '取消本书全部');
    expect(find.text('取消本书全部下载？'), findsOneWidget);
    queue.tasks[0] = queue.tasks[0].copyWith(status: MangaDownloadStatus.published);
    queue.events.add(queue.tasks.toList());
    await tester.pumpAndSettle();
    expect(queue.cancellations, isEmpty);
    await tap(tester, '取消下载');
    expect(queue.cancellations, [7]);
    expect(queue.tasks.map((task) => task.status), [
      MangaDownloadStatus.published, MangaDownloadStatus.queued, MangaDownloadStatus.cancelled,
    ]);
    expect(find.byTooltip('打开'), findsOneWidget);
    expect(find.text('已取消'), findsOneWidget);
  });

  testWidgets('队列仅有认证及验证失败时隐藏全部重试，旧确认不能重试已换原因的任务', (tester) async {
    final queue = _QueueWorkspace();
    queue.tasks[0] = queue.tasks[0].copyWith(status: MangaDownloadStatus.authRequired);
    queue.tasks[1] = queue.tasks[1].copyWith(
      status: MangaDownloadStatus.failed, failureReason: MangaDownloadFailureReason.challengeRequired,
    );
    queue.tasks[2] = queue.tasks[2].copyWith(
      status: MangaDownloadStatus.failed, failureReason: MangaDownloadFailureReason.timeout,
    );
    await openQueue(tester, queue, size: const Size(390, 1040));
    expect(find.text('3章需要处理'), findsOneWidget);
    expect(find.text('1章可批量重试'), findsOneWidget);
    expect(find.byTooltip('更新登录'), findsOneWidget);
    expect(find.byTooltip('进行验证'), findsOneWidget);
    await tap(tester, '全部重试');
    expect(queue.retryBatches, 1);
    expect(queue.retries, isEmpty);
    await tap(tester, '重试', tooltip: true);
    expect(find.text('重试下载'), findsOneWidget);
    queue.tasks[2] = queue.tasks[2].copyWith(failureReason: MangaDownloadFailureReason.unauthorized);
    queue.events.add(queue.tasks.toList());
    await tester.pumpAndSettle();
    await tap(tester, '重试下载');
    expect(queue.retries, isEmpty);
    expect(find.byTooltip('更新登录'), findsNWidgets(2));
    expect(find.text('3章需要处理'), findsOneWidget);
    expect(find.text('全部重试'), findsNothing);
  });

  for (final (reason, action, title, status) in [
    (MangaDownloadFailureReason.noSpace, '调高配额', '配额上限', '空间不足'),
    (MangaDownloadFailureReason.externalStorageUnavailable, '检查目录', '存储位置', '目录失效'),
    (MangaDownloadFailureReason.conflict, '检查目录', '存储位置', '目录冲突'),
    (MangaDownloadFailureReason.writeUnknown, '检查目录', '存储位置', '待核对'),
  ]) {
    testWidgets('队列 ${reason.name} 不依赖 90% 预警，$action 直接定位$title', (tester) async {
      final queue = _QueueWorkspace();
      queue.tasks[0] = queue.tasks[0].copyWith(status: MangaDownloadStatus.failed, failureReason: reason);
      await openQueue(tester, queue);
      expect(find.text('全部重试'), findsNothing);
      expect(find.text(status), findsOneWidget);
      await tap(tester, action, tooltip: true);
      final highlight = find.byKey(const ValueKey('manga-setting-highlight'));
      expect(find.descendant(of: highlight, matching: find.text(title)).hitTestable(), findsOneWidget);
      if (reason == MangaDownloadFailureReason.noSpace) {
        expect(find.byType(MangaDownloadSettingsPage), findsOneWidget);
      } else {
        expect(find.byType(MangaStorageSettingsPage), findsOneWidget);
        expect(find.text('授权已失效，请重新选择目录'), findsOneWidget);
      }
      expect(queue.retries, isEmpty);
      expect(queue.retryBatches, 0);
    });
  }

  testWidgets('读屏上下移跨过本页新终态，调序失败只回滚尚未被新快照替换的乐观顺序', (tester) async {
    final queue = _QueueWorkspace();
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(accessibleNavigation: true);
    await openQueue(tester, queue, size: const Size(390, 1040));
    queue.tasks[1] = queue.tasks[1].copyWith(status: MangaDownloadStatus.published);
    queue.events.add(queue.tasks.toList());
    await tester.pumpAndSettle();
    double y(int chapter) => tester.getTopLeft(find.text('第$chapter话')).dy;
    final second = y(2);
    for (final fresh in [false, true]) {
      final gate = queue.moving = Completer<void>();
      await taskMenu(tester, 1);
      expect(find.text('上移'), findsNothing);
      await tester.tap(find.text('下移'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      expect(queue.moves.last, (1, 1));
      expect(y(3), lessThan(y(1)));
      expect(y(2), second);
      if (fresh) {
        queue.events.add(queue.tasks.reversed.toList());
        await tester.pump();
      }
      gate.completeError(StateError('合成调序失败'));
      await tester.pumpAndSettle();
      expect(y(3) < y(1), fresh);
      expect(y(2), second);
    }
    queue.moving = null;
    queue.tasks.setAll(0, queue.tasks.reversed.toList());
    await taskMenu(tester, 1);
    expect(find.text('下移'), findsNothing);
    await tap(tester, '上移');
    expect(queue.moves.last, (1, -1));
    expect(y(1), lessThan(y(3)));
    expect(y(2), second);
  });

  Future<TestGesture> beginQueueDrag(WidgetTester tester) async {
    final handles = find.byType(ReorderableDragStartListener);
    final delta = tester.getCenter(handles.at(1)) - tester.getCenter(handles.first);
    final gesture = await tester.startGesture(tester.getCenter(handles.first));
    await tester.pump(const Duration(milliseconds: 100));
    await gesture.moveBy(delta / 2);
    await tester.pump();
    await gesture.moveBy(delta / 2);
    await tester.pump();
    return gesture;
  }

  for (final state in ['源章节完成', '锁屏再解锁']) {
    testWidgets('队列拖动时$state，松手不改变其他任务顺序', (tester) async {
      final queue = _QueueWorkspace();
      final service = await openQueue(tester, queue);
      service
        ..mangaPinEnabled = true
        ..reportAccess(queue, unlocked: true);
      final gesture = await beginQueueDrag(tester);
      if (state == '源章节完成') {
        queue.tasks[0] = queue.tasks[0].copyWith(status: MangaDownloadStatus.published);
        queue.events.add(queue.tasks.toList());
      } else {
        service
          ..reportAccess(queue, unlocked: false)
          ..reportAccess(queue, unlocked: true);
      }
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();
      expect(queue.moves, isEmpty);
      expect(queue.tasks.map((task) => task.chapterId), [1, 2, 3]);
      expect(find.byTooltip('打开'), state == '源章节完成' ? findsOneWidget : findsNothing);
      expect(tester.getTopLeft(find.text('第1话')).dy, lessThan(tester.getTopLeft(find.text('第2话')).dy));
    });
  }

  testWidgets('下载队列实时显示页数，全部暂停、继续队列、置顶置底与拖动调序', (tester) async {
    final queue = _QueueWorkspace();
    await openQueue(tester, queue);
    expect(find.text('下载中'), findsOneWidget);
    expect(find.text('12 / 25 页'), findsOneWidget);
    final second = tester.getTopLeft(find.text('第2话'));
    queue.tasks[0] = queue.tasks[0].copyWith(completedPages: 13);
    queue.events.add(queue.tasks.toList());
    await tester.pumpAndSettle();
    expect(find.text('13 / 25 页'), findsOneWidget);
    expect(tester.getTopLeft(find.text('第2话')), second);
    await tap(tester, '全部暂停');
    expect(find.byTooltip('继续'), findsNWidgets(3));
    expect(tester.getTopLeft(find.text('第2话')), second);
    await tap(tester, '继续队列');
    expect(find.byTooltip('暂停'), findsNWidgets(3));
    await tester.tap(find.byTooltip('任务操作').first);
    await tester.pumpAndSettle();
    expect(find.text('下移'), findsNothing);
    expect(find.text('查看漫画'), findsOneWidget);
    await tap(tester, '置底');
    expect(queue.tasks.map((task) => task.chapterId), [2, 3, 1]);
    await tester.tap(find.byTooltip('任务操作').last);
    await tester.pumpAndSettle();
    await tap(tester, '置顶');
    expect(queue.tasks.map((task) => task.chapterId), [1, 2, 3]);
    final gesture = await beginQueueDrag(tester);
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

class _LockedExtensions extends _Extensions {
  @override
  Future<bool> hasMangaPin() async => true;
  @override
  Future<bool> verifyMangaPin(String pin) async => pin == '6789';
}
