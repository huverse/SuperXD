import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_settings_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/manga/manga_browse_view.dart';
import 'package:superxd/toolbox/manga/manga_cover.dart';
import 'package:superxd/toolbox/manga/manga_detail_page.dart';
import 'package:superxd/toolbox/manga/manga_library_tiles.dart';
import 'package:superxd/toolbox/manga/manga_page.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_viewport.dart';

import 'manga_ui_support.dart';
import 'toolbox_test_support.dart';

class _CatalogWorkspace extends Fake implements MangaWorkspacePort {
  final calls = <bool>[];
  final manifest = MangaPluginManifest.decode({
    'id': 'sample.catalog',
    'name': '合成扩展',
    'apiVersion': 1,
    'version': '1.0.0',
    'license': 'MIT',
    'network': <Map<String, Object?>>[],
    'sources': [
      for (final language in ['zh', 'en'])
        {
          'stableId': language,
          'name': '书库 $language',
          'language': language,
          'rating': 'everyone',
          'capabilities': ['popular', 'latest'],
        },
    ],
  });

  @override
  Future<List<MangaInstalledPluginSummary>> installedPlugins() async => [
    MangaInstalledPluginSummary(manifest: manifest, enabled: true),
  ];
  @override
  Future<List<MangaRemoteServerSummary>> remoteServers() async => const [];
  @override
  Future<MangaModuleOverview> overview() async => const MangaModuleOverview();
  @override
  Future<MangaModuleSettings> moduleSettings() async => const MangaModuleSettings(defaultSourceLanguages: {'zh'});
  @override
  Future<MangaUpdatePreferences> updatePreferences() async => const MangaUpdatePreferences();
  @override
  Future<bool> hasSourceSession(String sourceId) async => false;

  @override
  Future<MangaRemoteCatalogPage> browseSource(
    String instanceId, {
    String query = '',
    String? cursor,
    Map<String, String> filters = const {},
    bool latest = false,
    Future<void>? cancel,
  }) async {
    expect(instanceId, manifest.sources.first.instanceId);
    calls.add(latest);
    return MangaRemoteCatalogPage(items: [
      if (latest)
        const MangaRemoteMangaItem(id: 'new', title: '新作', status: MangaStatus.ongoing)
      else ...const [
        MangaRemoteMangaItem(id: 'z', title: 'Z 星图', status: MangaStatus.completed, tags: {'科幻'}),
        MangaRemoteMangaItem(id: 'a', title: 'A 星海', status: MangaStatus.completed, tags: {'科幻'}),
        MangaRemoteMangaItem(id: 'b', title: 'B 山谷', status: MangaStatus.completed, tags: {'日常'}),
        MangaRemoteMangaItem(id: 'c', title: 'C 潮汐', status: MangaStatus.ongoing, tags: {'科幻'}),
      ],
    ]);
  }
}

void registerMihonLibraryChecks() => group('漫画书架与目录', () {
  void narrow(WidgetTester tester) {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 760);
    addTearDown(tester.view.reset);
  }

  testWidgets('角标逐项跟随开关，列表也可续读，多选模式收起按钮', (tester) async {
    narrow(tester);
    const book = MangaLibraryEntry(id: 8, title: '星图', totalCount: 13, unreadCount: 11, offlineCount: 2, language: 'zh');
    const enabled = MangaModuleSettings(showLanguageBadge: true, showContinueButton: true);
    MangaLibraryEntry? resumed;
    Future<void> show(MangaModuleSettings settings, {bool list = false, bool selecting = false}) async {
      await tester.pumpWidget(MaterialApp(
        theme: campusTheme(),
        home: Scaffold(
          body: Builder(
            builder: (context) => CustomScrollView(slivers: [
              mangaLibraryTiles(
                context,
                items: const [book],
                mode: list ? MangaViewMode.list : MangaViewMode.compactGrid,
                settings: settings,
                selected: selecting ? {book.id} : null,
                onTap: (_) {},
                onLongPress: null,
                onResume: (item) => resumed = item,
              ),
            ]),
          ),
        ),
      ));
      await tester.pumpAndSettle();
    }

    final badges = [find.text('11'), find.byIcon(CampusIcons.download), find.byIcon(CampusIcons.folder), find.text('zh')];
    final switches = [
      enabled.copyWith(showUnreadBadge: false),
      enabled.copyWith(showDownloadedBadge: false),
      enabled.copyWith(showLocalBadge: false),
      enabled.copyWith(showLanguageBadge: false),
    ];
    for (final (index, settings) in switches.indexed) {
      await show(settings);
      for (final (i, badge) in badges.indexed) {
        expect(find.descendant(of: find.byType(MangaCoverTile), matching: badge), i == index ? findsNothing : findsOneWidget);
      }
    }
    await show(enabled, list: true);
    await tester.tap(find.byTooltip('继续阅读'));
    expect(resumed, same(book));
    await show(enabled, list: true, selecting: true);
    expect(find.byTooltip('继续阅读'), findsNothing);
    await show(enabled, selecting: true);
    expect(find.byTooltip('继续阅读'), findsNothing);
    await show(const MangaModuleSettings());
    expect(find.byTooltip('继续阅读'), findsNothing);
  });

  void checkShelf(String name, Future<void> Function(WidgetTester, MangaTestRuntime, MangaWorkspacePort) check) {
    testWidgets(name, (tester) async {
      narrow(tester);
      final runtime = await openMangaTestRuntime(tester);
      final workspace = runtime.manga.workspace;
      try {
        final page = File('test/fixtures/manga_native/page.png');
        for (final (title, chapter) in [('星图', '第1话'), ('星图', '第2话'), ('潮汐', '第1话')]) {
          await tester.resolve(workspace.importImages([page], title: title, chapterName: chapter));
        }
        await check(tester, runtime, workspace);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.resolve(runtime.manga.close());
      }
    });
  }

  checkShelf('横竖屏分别指定列数，分类栏、数量和角标随设置刷新', (tester, runtime, workspace) async {
    const settings = MangaModuleSettings(portraitColumns: 4, landscapeColumns: 7);
    await tester.resolve(workspace.saveModuleSettings(settings));
    await tester.resolve(workspace.createCategory('短篇'));
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: MangaPage(runtime: runtime)));
    await tester.see(find.text('星图'));
    final count = find.descendant(of: find.byType(AppBar), matching: find.text('2'));
    expect(count, findsOneWidget);
    expect(find.text('短篇'), findsOneWidget);
    expect(find.byIcon(CampusIcons.folder), findsNWidgets(2));
    int columns() {
      final grid = tester.widget<SliverGrid>(find.byType(SliverGrid));
      return (grid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount).crossAxisCount;
    }
    expect(columns(), 4);
    tester.view.physicalSize = const Size(760, 360);
    await tester.pumpAndSettle();
    expect(columns(), 7);
    await tester.resolve(workspace.saveModuleSettings(settings.copyWith(
      showCategoryTabs: false, showLibraryCount: false, showLocalBadge: false,
    )));
    runtime.manga.refresh();
    await tester.until(() => find.text('短篇').evaluate().isEmpty, '关闭分类栏');
    expect(count, findsNothing);
    expect(find.byIcon(CampusIcons.folder), findsNothing);
    expect(find.text('星图'), findsOneWidget);
  });

  checkShelf('高级重置同时清除临时分类和未收藏范围', (tester, runtime, workspace) async {
    final book = (await tester.resolve(workspace.library(query: '星图'))).single;
    final id = await tester.resolve(workspace.createCategory('短篇'));
    await tester.resolve(workspace.assignCategories({book.id}, add: {id}));
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: MangaPage(runtime: runtime)));
    await tester.tapWhenReady(find.text('短篇'));
    await tester.see(find.byType(MangaCoverTile));
    expect(find.text('潮汐'), findsNothing);
    runtime.manga.resetLibraryFilters();
    await tester.see(find.text('潮汐'));
    await tester.tapWhenReady(find.byTooltip('筛选与排序'));
    await tester.tapWhenReady(find.text('未收藏'));
    await tester.binding.handlePopRoute();
    await tester.see(find.text('没有符合条件的漫画'));
    runtime.manga.resetLibraryFilters();
    await tester.see(find.text('潮汐'));
    expect(find.text('星图'), findsOneWidget);
  });

  checkShelf('快捷续读直达首个未读章，有最近阅读时优先续读', (tester, runtime, workspace) async {
    final book = (await tester.resolve(workspace.library(query: '星图'))).single;
    final chapters = await tester.resolve(workspace.chapters(book.id, filter: const MangaChapterFilter(sort: MangaChapterSort.number)));
    expect(chapters, hasLength(2));
    await tester.resolve(workspace.setChapter(chapters.first.id, read: true));
    await tester.resolve(workspace.saveReaderPreferences(const MangaReaderPreferences(keepScreenOn: false)));
    await tester.resolve(workspace.saveModuleSettings(const MangaModuleSettings(showContinueButton: true)));
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: MangaPage(runtime: runtime)));
    final button = find.byKey(ValueKey('manga-continue-${book.id}'));
    Future<void> read(int expected) async {
      await tester.tapWhenReady(button);
      final viewport = find.byType(MangaReaderViewport);
      await tester.see(viewport);
      expect(find.byType(MangaDetailPage, skipOffstage: false), findsNothing);
      final reader = tester.widget<MangaReaderViewport>(viewport).controller;
      expect(reader.session!.chapter.id, expected);
      const spec = MangaReaderTileSpec(source: (x: 0, y: 0, width: 32, height: 24));
      await tester.until(() => reader.image(0, spec) != null, '等待本章图片显示并记录阅读位置');
      await tester.pump();
      await tester.tapWhenReady(find.byTooltip('返回'));
      await tester.until(() => reader.session == null, '退出后释放当前章');
      await tester.see(button);
    }
    await read(chapters.last.id);
    await tester.resolve(workspace.setChapter(chapters.first.id, read: false));
    expect((await tester.resolve(workspace.manga(book.id)))!.recentChapterId, chapters.last.id);
    await read(chapters.last.id);
  });

  checkShelf('随机来一本只从所选分类进入详情，保留书架原排序', (tester, runtime, workspace) async {
    final book = (await tester.resolve(workspace.library(query: '星图'))).single;
    final id = await tester.resolve(workspace.createCategory('短篇'));
    await tester.resolve(workspace.assignCategories({book.id}, add: {id}));
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: MangaPage(runtime: runtime)));
    await tester.tapWhenReady(find.text('短篇'));
    await tester.see(find.byType(MangaCoverTile));
    expect(find.text('潮汐'), findsNothing);
    await tester.tapWhenReady(find.byTooltip('书架操作'));
    await tester.tapWhenReady(find.text('随机来一本'));
    await tester.see(find.byTooltip('漫画操作'));
    expect(tester.widget<MangaDetailPage>(find.byType(MangaDetailPage)).mangaId, book.id);
    expect((await tester.resolve(workspace.preferences())).sort, MangaSort.alphabetical);
  });

  checkShelf('详情入架可自动分类，选择每次询问后先选分类再入架', (tester, runtime, workspace) async {
    final books = await tester.resolve(workspace.library());
    expect(books, hasLength(2));
    final category = await tester.resolve(workspace.createCategory('短篇'));
    await tester.resolve(workspace.setFavorite(books.map((book) => book.id).toSet(), false));
    for (final (index, book) in books.indexed) {
      final ask = index == 1;
      await tester.resolve(workspace.saveModuleSettings(MangaModuleSettings(defaultCategoryId: ask ? null : category)));
      await tester.pumpWidget(MaterialApp(
        key: ValueKey(book.id),
        theme: campusTheme(),
        home: MangaDetailPage(service: runtime.manga, runtime: runtime, mangaId: book.id),
      ));
      await tester.tapWhenReady(find.text('加入书架'));
      if (ask) {
        await tester.see(find.text('分配分类'));
        expect((await tester.resolve(workspace.manga(book.id)))!.favorite, isFalse);
        await tester.tapWhenReady(find.text('短篇'));
        await tester.tapWhenReady(find.descendant(of: find.byType(MangaSheet), matching: find.text('加入书架')));
      }
      await tester.see(find.text('已入架'));
      expect((await tester.resolve(workspace.manga(book.id)))!.categoryIds, {category});
    }
  });

  testWidgets('默认图源语言、最新快捷入口、热门切换、状态和标签筛选、标题排序与重置', (tester) async {
    narrow(tester);
    final workspace = _CatalogWorkspace();
    final service = MangaService(workspace: workspace, publisher: FakePublisher());
    addTearDown(service.dispose);
    final controller = ScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      home: MangaBrowseView(
        runtime: MangaTestRuntime(service),
        service: service,
        active: true,
        controller: controller,
        incognito: true,
        onBack: () {},
      ),
    ));
    await tester.see(find.text('书库 zh'));
    expect(find.text('书库 en'), findsNothing);
    expect(find.text('本地图源'), findsOneWidget);
    await tester.tapWhenReady(find.text('最新'));
    await tester.see(find.text('新作'));
    expect(workspace.calls, [true]);
    await tester.tapWhenReady(find.text('热门'));
    await tester.see(find.text('B 山谷'));
    expect(workspace.calls, [true, false]);
    await tester.tapWhenReady(find.text('最新'));
    await tester.see(find.text('新作'));
    expect(workspace.calls.last, isTrue);
    await tester.tapWhenReady(find.text('热门'));
    await tester.see(find.text('C 潮汐'));
    final a = find.text('A 星海');
    final z = find.text('Z 星图');
    expect(tester.getTopLeft(a).dy, greaterThan(tester.getTopLeft(z).dy));
    await tester.tapWhenReady(find.byTooltip('筛选'));
    await tester.tapWhenReady(find.text('全部状态'));
    await tester.tapWhenReady(find.text('已完结'));
    await tester.tapWhenReady(find.text('默认排序'));
    await tester.tapWhenReady(find.text('标题'));
    final tags = find.descendant(of: find.byType(MangaSheet), matching: find.byType(TextField));
    await tester.enterText(tags, '科幻');
    await tester.tapWhenReady(find.text('应用筛选'));
    await tester.see(a);
    expect(find.text('B 山谷'), findsNothing);
    expect(find.text('C 潮汐'), findsNothing);
    expect(tester.getTopLeft(a).dy, lessThan(tester.getTopLeft(z).dy));
    await tester.tapWhenReady(find.byTooltip('筛选'));
    await tester.tapWhenReady(find.text('重置'));
    await tester.see(find.text('B 山谷'));
    expect(find.text('C 潮汐'), findsOneWidget);
    expect(tester.getTopLeft(a).dy, greaterThan(tester.getTopLeft(z).dy));
  });
});
