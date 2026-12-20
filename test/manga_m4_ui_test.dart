import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/manga_backup.dart';
import 'package:superxd/domain/manga_challenge.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_settings_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/manga/manga_detail_page.dart';
import 'package:superxd/toolbox/manga/manga_extensions_page.dart';
import 'package:superxd/toolbox/manga/manga_global_search_page.dart';
import 'package:superxd/toolbox/manga/manga_migration_page.dart';
import 'package:superxd/toolbox/manga/manga_page.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_upcoming_page.dart';
import 'package:superxd/toolbox/manga/manga_updates_page.dart';
import 'package:superxd/toolbox/toolbox_models.dart';

import 'manga_ui_support.dart';

class _Publisher extends Fake implements ToolboxFilePublisher {}

const _local = MangaSourceDescriptor(name: '本地', instanceId: 'local', kind: MangaRuntimeKind.local, sourceId: MihonSourceId.local);
const _source = MangaSourceDescriptor(
  name: '星图书库',
  instanceId: 'js_99',
  kind: MangaRuntimeKind.javascript,
  sourceId: MihonSourceId(99),
  filters: [
    MangaPluginFilterDef(id: 'state', label: '状态', type: MangaPluginFilterType.select, options: ['连载', '完结']),
  ],
);

MangaPluginManifest _manifest(int version) => MangaPluginManifest.decode({
  'id': 'sample.catalog',
  'name': '合成扩展',
  'apiVersion': 1,
  'version': '$version.0.0',
  'license': 'MIT',
  'network': [
    for (final origin in ['https://a.example.org', if (version > 1) 'https://b.example.org'])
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
      'language': 'all',
      'capabilities': ['search'],
      'preferences': [
        {'id': 'auth', 'label': '认证', 'sensitive': true, 'type': 'text'},
        {'id': 'color', 'label': '彩色', 'type': 'toggle'},
        {
          'id': 'language',
          'label': '语言',
          'type': 'choice',
          'options': ['中文', '日文'],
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
        rawCookies: const {'a.example.org': 'synthetic'},
        allowedHosts: request.allowedHosts,
      ),
    );
  }
}

class _Workspace extends Fake implements MangaWorkspacePort {
  MangaUpdatePreferences settings = const MangaUpdatePreferences();
  bool enabled = false;
  bool corrupted = false;
  bool approved = false;
  bool removed = false;
  bool pending = false;
  Map<String, String> saved = {};
  final repos = <Uri>[];
  String installedRepo = 'catalog';
  int refreshed = 0;
  bool completeUpdate = false;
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
  Stream<List<MangaDownloadTask>> watchDownloads() => const Stream.empty();
  @override
  Future<Set<int>> offlineChapterIds(int mangaId) async => {};
  @override
  Future<List<MangaRemoteServerSummary>> remoteServers() async => const [];
  @override
  Future<void> touchSource(String instanceId) async {}
  @override
  Future<void> saveSourceSession(String sourceId, MangaChallengeSession session) async {
    expect(session.cookieForHost('a.example.org'), 'synthetic');
    sessions.add(sourceId);
  }
  @override
  Future<void> clearSourceSession(String sourceId) async => sessions.remove(sourceId);
  @override
  Future<bool> hasSourceSession(String sourceId) async => sessions.contains(sourceId);
  @override
  Future<List<MangaSourceGroup>> librarySources() async => const [
    MangaSourceGroup(sourceId: MihonSourceId.local, name: '本地', count: 1),
  ];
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
    final manifest = _manifest(approved ? 2 : 1);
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
  Future<void> addExtensionRepo(Uri url, {required bool consent}) async {
    expect(consent, isTrue);
    repos.add(url);
  }

  @override
  Future<List<MangaExtensionRepoSummary>> extensionRepos() async => [
    for (final url in repos)
      MangaExtensionRepoSummary(
        id: 'catalog',
        url: url,
        version: 2,
        plugins: [
          MangaCatalogPlugin(
            id: 'sample.catalog',
            name: '合成扩展',
            version: const MangaPluginVersion(2, 0, 0),
            url: Uri.parse('https://a.example.org/item'),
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
  bool searchCancelled = false;
  bool updateCancelled = false;
  Map<String, String> filters = {};
  @override
  Future<List<MangaSourceDescriptor>> allSources() async => [_local, _source];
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
            targetUrl: Uri.parse('https://a.example.org/books'),
            reason: MangaChallengeReason.interaction,
          ),
        );
      }
    }
    this.filters = filters;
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

  @override
  Future<void> rollbackMigration(int migrationId) async => rolledBack = migrationId;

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
    if (completeUpdate) return const MangaLibraryUpdateResult(updated: 2, failed: 1, skipped: 4);
    onProgress!(const MangaLibraryUpdateProgress(completed: 1, total: 2));
    await cancel!;
    updateCancelled = true;
    return const MangaLibraryUpdateResult(updated: 1, cancelled: true);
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
    await tester.enterText(find.byType(TextField), 'https://catalog.example.org/list');
    await tap(tester, '添加仓库');
    await tap(tester, '取消');
    expect(workspace.repos, isEmpty);
    await tap(tester, '添加仓库');
    await tap(tester, '同意连接');
    expect(workspace.repos, hasLength(1));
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
    expect(find.textContaining('b.example.org'), findsOneWidget);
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
    await tester.enterText(find.byType(TextField), 'https://catalog.example.org/list');
    await tap(tester, '添加仓库');
    await tap(tester, '同意连接');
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
    await tester.enterText(input, 'synthetic-new');
    await tap(tester, '彩色');
    await tap(tester, '中文');
    await tap(tester, '日文');
    await tap(tester, '保存');
    expect(workspace.saved, {'auth': 'synthetic-new', 'color': 'true', 'language': '日文'});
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
    await tap(tester, '不限');
    await tap(tester, '连载');
    await tap(tester, '应用筛选');
    expect(workspace.filters, {'state': '连载'});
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
    await tap(tester, '停止', tooltip: true);
    expect(find.textContaining('已取消'), findsOneWidget);
    expect(find.text('更新到期'), findsNothing);
    workspace.completeUpdate = true;
    await tap(tester, '检查更新', tooltip: true);
    expect(find.text('更新 2 本，跳过 4 本，失败 1 本'), findsOneWidget);
  });

  testWidgets('更新按日合并同书相邻章节，展开后可再次收起', (tester) async {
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
    await tap(tester, '另有 1 章');
    expect(find.text('第 2 话'), findsOneWidget);
    await tap(tester, '收起');
    expect(find.text('第 2 话'), findsNothing);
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
}
