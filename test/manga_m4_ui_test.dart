import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/manga_backup.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/manga/manga_detail_page.dart';
import 'package:superxd/toolbox/manga/manga_extensions_page.dart';
import 'package:superxd/toolbox/manga/manga_global_search_page.dart';
import 'package:superxd/toolbox/manga/manga_migration_page.dart';
import 'package:superxd/toolbox/manga/manga_page.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_updates_page.dart';
import 'package:superxd/toolbox/toolbox_models.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

class _Publisher extends Fake implements ToolboxFilePublisher {}

class _Runtime extends ToolboxRuntime {
  _Runtime(this.manga) : super(catalog: (_) => const []);
  final MangaService manga;

  @override
  Future<void> initialize() async {}

  @override
  Future<T> service<T extends ToolboxService>(String id) async => manga as T;
}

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

class _Workspace extends Fake implements MangaWorkspacePort {
  MangaUpdatePreferences settings = const MangaUpdatePreferences();
  bool enabled = false;
  bool corrupted = false;
  bool approved = false;
  bool removed = false;
  bool pending = false;
  Map<String, String> saved = {};
  final repos = <Uri>[];
  int refreshed = 0;

  @override
  Future<List<MangaInstalledPluginSummary>> installedPlugins() async {
    if (corrupted) return [MangaInstalledPluginSummary.corrupted('sample.catalog')];
    final manifest = _manifest(approved ? 2 : 1);
    final update = pending ? _manifest(2) : null;
    return [
      if (!removed)
        MangaInstalledPluginSummary(
          manifest: manifest,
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
  Future<void> installPlugin(String repoId, String pluginId, {MangaPluginVersion? expectedVersion}) async => pending = true;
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
    int? categoryId,
    int offset = 0,
    int limit = 100,
  }) async => const [MangaLibraryEntry(id: 7, title: '星图')];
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
            items: [MangaRemoteMangaItem(id: 'external', title: '远端星图')],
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
    onProgress!(const MangaLibraryUpdateProgress(completed: 1, total: 2));
    await cancel!;
    updateCancelled = true;
    return const MangaLibraryUpdateResult(updated: 1, cancelled: true);
  }

  @override
  Future<MangaLibraryUpdateResult> updateDueLibrary({
    void Function(MangaLibraryUpdateProgress)? onProgress,
    Future<void>? cancel,
  }) async => const MangaLibraryUpdateResult(updated: 2, failed: 1, skipped: 4);
}

void main() {
  late _Workspace workspace;
  late _Runtime runtime;

  setUp(() {
    workspace = _Workspace();
    runtime = _Runtime(MangaService(workspace: workspace, publisher: _Publisher()));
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
    await tap(tester, '更多', tooltip: true);
    await tap(tester, '扩展图源');
    expect(find.byType(MangaExtensionsPage), findsOneWidget);
    expect(workspace.enabled, isFalse);
    await tap(tester, '启用扩展');
    await tap(tester, '取消');
    expect(workspace.enabled, isFalse);
    await tap(tester, '启用扩展');
    await tap(tester, '同意启用');
    expect(workspace.enabled, isTrue);
    await tester.enterText(find.byType(TextField), 'https://catalog.example.org/list');
    await tap(tester, '添加仓库', tooltip: true);
    await tap(tester, '取消');
    expect(workspace.repos, isEmpty);
    await tap(tester, '添加仓库', tooltip: true);
    await tap(tester, '同意连接');
    expect(workspace.repos, hasLength(1));
    await tap(tester, '刷新仓库', tooltip: true);
    await tap(tester, '同意连接');
    expect(workspace.refreshed, 1);
    await tap(tester, '仓库扩展', tooltip: true);
    await tap(tester, '更新');
    await tap(tester, '更新扩展');
    await tap(tester, '审核 2.0.0 新增权限');
    expect(find.textContaining('b.example.org'), findsOneWidget);
    await tap(tester, '取消');
    expect(workspace.approved, isFalse);
    await tap(tester, '审核 2.0.0 新增权限');
    await tap(tester, '批准升级');
    expect(workspace.approved, isTrue);
    await tap(tester, '回退至 1.0.0');
    expect(workspace.approved, isFalse);
    await tap(tester, '扩展操作', tooltip: true);
    await tap(tester, '卸载扩展');
    await tap(tester, '卸载');
    expect(workspace.removed, isTrue);
  });

  testWidgets('损坏扩展只展示稳定标识和卸载，不显示授权或偏好', (tester) async {
    workspace.corrupted = true;
    await open(tester);
    await tap(tester, '更多', tooltip: true);
    await tap(tester, '扩展图源');
    expect(find.text('sample.catalog'), findsOneWidget);
    expect(find.text('扩展损坏，请卸载后重装'), findsOneWidget);
    expect(find.text('启用扩展'), findsNothing);
    expect(find.byTooltip('图源偏好'), findsNothing);
    await tap(tester, '扩展操作', tooltip: true);
    await tap(tester, '卸载扩展');
    await tap(tester, '卸载');
    expect(workspace.removed, isTrue);
  });

  testWidgets('管理页可进扩展，敏感偏好遮罩并与非敏感选项一起保存', (tester) async {
    await open(tester, narrow: true);
    await tap(tester, '管理');
    await tap(tester, '扩展图源');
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
    await tap(tester, '更多', tooltip: true);
    await tap(tester, '全局搜源');
    expect(find.byType(MangaGlobalSearchPage), findsOneWidget);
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
    await tap(tester, '管理');
    await tap(tester, '全局搜源');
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
    await tap(tester, '更多', tooltip: true);
    await tap(tester, '更新与日历');
    await tap(tester, '青少年');
    await tap(tester, '全年龄');
    await tap(tester, '取消');
    expect(workspace.settings.maxContentRating, ContentRating.teen);
    await tap(tester, '青少年');
    await tap(tester, '全年龄');
    await tap(tester, '确认调整');
    expect(workspace.settings.maxContentRating, ContentRating.everyone);
    await tap(tester, '更新全部');
    await tap(tester, '返回', tooltip: true);
    expect(workspace.updateCancelled, isTrue);
  });

  testWidgets('详情迁源对比和低置信警示，取消后未写入，确认后可撤销', (tester) async {
    await open(tester, narrow: true);
    await tap(tester, '星图');
    await tap(tester, '漫画操作', tooltip: true);
    await tap(tester, '迁源');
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
    await tap(tester, '撤销迁源');
    expect(workspace.rolledBack, 42);
  });

  testWidgets('管理页进入日历，修改排除分类和更新偏好，显示进度、取消和分类汇总', (tester) async {
    await open(tester);
    await tap(tester, '管理');
    await tap(tester, '更新与日历');
    expect(find.byType(MangaUpdatesPage), findsOneWidget);
    expect(find.text('今天'), findsOneWidget);
    expect(find.text('明天'), findsOneWidget);
    await tap(tester, '科幻');
    await tap(tester, '跳过未读');
    expect(workspace.settings.excludedCategoryIds, {2});
    expect(workspace.settings.skipUnread, isTrue);
    await tap(tester, '更新全部');
    expect(find.text('已处理 1 / 2 本'), findsOneWidget);
    await tap(tester, '取消更新');
    expect(find.textContaining('已取消'), findsOneWidget);
    await tap(tester, '更新到期');
    expect(find.text('更新 2 本，跳过 4 本，失败 1 本'), findsOneWidget);
  });
}
