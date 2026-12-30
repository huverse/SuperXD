import 'dart:async';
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
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/toolbox/manga/manga_browse_view.dart';
import 'package:superxd/toolbox/manga/manga_cover.dart';
import 'package:superxd/toolbox/manga/manga_detail_page.dart';
import 'package:superxd/toolbox/manga/manga_global_search_page.dart';
import 'package:superxd/toolbox/manga/manga_library_settings.dart';
import 'package:superxd/toolbox/manga/manga_library_tiles.dart';
import 'package:superxd/toolbox/manga/manga_page.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_page.dart';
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
    bool readOnlyReplay = false,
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
    const book = MangaLibraryEntry(
      id: 8, title: '星图', totalCount: 13, unreadCount: 11, offlineCount: 2, language: 'zh',
      recentChapterName: '第66话', lastPageRead: 1,
    );
    const enabled = MangaModuleSettings(portraitColumns: 2, showLanguageBadge: true, showContinueButton: true);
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

    final badges = [find.text('11'), find.byIcon(CampusIcons.download), find.byIcon(CampusIcons.folder), find.text('中')];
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
    expect(find.text('11'), findsOneWidget);
    final progress = tester.widget<DotSeparatedText>(find.byType(DotSeparatedText));
    expect(progress.text, '第66话 · 第 2 页');
    expect(progress.style!.color, CampusPalette.of(tester.element(find.byType(DotSeparatedText))).onSurfaceVariant);
    expect(tester.getSize(find.byKey(const ValueKey('manga-continue-8'))), const Size.square(48));
    await tester.tap(find.byTooltip('继续阅读'));
    expect(resumed, same(book));
    await show(enabled, list: true, selecting: true);
    expect(find.byTooltip('继续阅读'), findsNothing);
    await show(enabled, selecting: true);
    expect(find.byTooltip('继续阅读'), findsNothing);
    await show(const MangaModuleSettings());
    expect(find.byTooltip('继续阅读'), findsNothing);
  });

  testWidgets('未读与本地各有独立角标，极窄列从末尾整枚省略并保留读屏', (tester) async {
    Future<void> show(double width) async {
      await tester.pumpWidget(MaterialApp(
        theme: campusTheme(),
        home: Scaffold(body: Center(child: SizedBox(
          width: width,
          child: const MangaCoverTile(path: null, unread: 1, local: true),
        ))),
      ));
    }
    await show(110);
    final cover = find.byType(MangaCoverTile);
    Finder pill(Finder child) => find.ancestor(of: child, matching: find.byType(Container)).first;
    final number = pill(find.text('1'));
    final folder = pill(find.byIcon(CampusIcons.folder));
    expect(tester.getRect(folder).left - tester.getRect(number).right, 3);
    expect(tester.getCenter(folder).dy, tester.getCenter(number).dy);
    final palette = CampusPalette.of(tester.element(cover));
    expect((tester.widget<Container>(number).decoration! as BoxDecoration).color, palette.accent);
    expect((tester.widget<Container>(folder).decoration! as BoxDecoration).color, Colors.black.withValues(alpha: .68));
    await show(42);
    final scroll = find.descendant(of: cover, matching: find.byType(SingleChildScrollView));
    expect(scroll, findsNothing);
    expect(number, findsOneWidget);
    expect(find.byIcon(CampusIcons.folder), findsNothing);
    expect(find.bySemanticsLabel('未读 1，本地'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('书架写入期间跨栏连点，关闭弹层后仍分别保存最后的筛选排序与显示设置', (tester) async {
    narrow(tester);
    final first = Completer<bool>();
    final filters = <MangaLibraryPreferences>[];
    final settings = <MangaModuleSettings>[];
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      home: Scaffold(body: MangaLibrarySettings(
        initial: const MangaLibraryPreferences(downloadedOnly: true),
        moduleSettings: const MangaModuleSettings(),
        favorite: true,
        onChanged: (value, _) async {
          filters.add(value);
          return filters.length == 1 ? first.future : true;
        },
        onModuleSettingsChanged: (value) async {
          settings.add(value);
          return true;
        },
      )),
    ));
    await tester.tapWhenReady(find.text('已离线'));
    expect(filters, isEmpty);
    await tester.tapWhenReady(find.text('未读'));
    await tester.tapWhenReady(find.text('未读'));
    await tester.tapWhenReady(find.text('排序'));
    expect(find.byType(MangaSortRow), findsNWidgets(MangaSort.values.length));
    await tester.tapWhenReady(find.text('最近阅读'));
    await tester.tapWhenReady(find.text('最近阅读'));
    await tester.tapWhenReady(find.text('显示'));
    await tester.tapWhenReady(find.byTooltip('增加列数'));
    await tester.tapWhenReady(find.byTooltip('增加列数'));
    await tester.tapWhenReady(find.text('未读角标'));
    expect(filters.single.unread, MangaFilter.include);
    expect(settings, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
    first.complete(true);
    await tester.pump();
    expect(filters, hasLength(2));
    expect(filters.last.unread, MangaFilter.exclude);
    expect(filters.last.sort, MangaSort.lastRead);
    expect(filters.last.descending, isTrue);
    expect(settings.single.portraitColumns, 3);
    expect(settings.single.showUnreadBadge, isFalse);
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

  checkShelf('书架检索普通词可从有结果和空结果直接搜源，筛选表达式只留本机', (tester, runtime, workspace) async {
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: MangaPage(runtime: runtime)));
    await tester.see(find.text('星图'));
    await tester.tapWhenReady(find.byTooltip('搜索'));
    final field = find.byType(TextField);
    await tester.see(field);
    expect(tester.widget<TextField>(field).decoration?.hintText, '搜索书名或章节');
    Future<void> query(String text) async {
      await tester.enterText(field, text);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
    }
    await query('title:星图');
    await tester.until(() => find.text('潮汐').evaluate().isEmpty, '等待本机表达式生效');
    await tester.see(find.text('星图'));
    expect(find.textContaining('在图源中搜索'), findsNothing);
    await query('title:深空');
    await tester.see(find.text('书架里没有找到'));
    expect(find.textContaining('在图源中搜索'), findsNothing);
    expect(find.text('清除搜索').hitTestable(), findsOneWidget);
    // 每次在命中和空结果之间切换，确保核对的是本次查询落地后的入口。
    for (final (hit, miss) in [
      ('星 AND 图', '星 AND 海'),
      ('星 && 图', '星 && 海'),
      ('title：星图', 'title：深空'),
      ('星 ＡＮＤ 图', 'notes:私密 AND'),
    ]) {
      await query(hit);
      await tester.see(find.text('星图'));
      expect(find.text('潮汐'), findsNothing);
      expect(find.textContaining('在图源中搜索'), findsNothing, reason: hit);
      await query(miss);
      await tester.see(find.text('书架里没有找到'));
      expect(find.textContaining('在图源中搜索'), findsNothing, reason: miss);
      expect(find.text('清除搜索').hitTestable(), findsOneWidget);
    }
    await query('星 图');
    await tester.see(find.text('在图源中搜索「星 图」'));
    expect(find.text('星图'), findsOneWidget);
    await query('星 海');
    await tester.see(find.text('书架里没有找到'));
    expect(find.text('在图源中搜索').hitTestable(), findsOneWidget);
    // 不完整的条件会在本机退回原文匹配。即使命中笔记，也不能带出搜索词。
    final book = (await tester.resolve(workspace.library(query: '星图'))).single;
    await tester.resolve(workspace.setNotes(book.id, 'notes:私密 AND'));
    await query('notes:私密 AND');
    await tester.see(find.text('星图'));
    expect(find.textContaining('在图源中搜索'), findsNothing);
    await query('星');
    await tester.see(find.text('在图源中搜索「星」'));
    expect(find.text('星图'), findsOneWidget);
    await query('深空');
    await tester.see(find.text('书架里没有找到'));
    await tester.tapWhenReady(find.text('在图源中搜索'));
    await tester.see(find.byType(MangaGlobalSearchPage));
    expect(tester.widget<MangaGlobalSearchPage>(find.byType(MangaGlobalSearchPage)).initialQuery, '深空');
  });

  checkShelf('从书架打开详情，首帧沿用已解码的同书封面', (tester, runtime, workspace) async {
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: MangaPage(runtime: runtime)));
    await tester.see(find.text('星图'));
    final tile = find.ancestor(of: find.text('星图'), matching: find.byType(MangaCoverTile));
    bool painted(Finder parent) => tester.widgetList<RawImage>(
      find.descendant(of: parent, matching: find.byType(RawImage, skipOffstage: false), skipOffstage: false),
    ).any((image) => image.image != null);
    await tester.until(() => painted(tile), '等待书架封面首次解码');
    await tester.tap(tile);
    await tester.pump();
    // 推入路由的首帧先在屏幕外布局，不等详情查询返回。
    final detail = find.byType(MangaDetailPage, skipOffstage: false);
    expect(detail, findsOneWidget);
    expect(painted(detail), isTrue);
    await tester.see(find.byTooltip('漫画操作'));
  });

  checkShelf('仅限已下载显示在书架，清除筛选不变更排序、方向和随机种子', (tester, runtime, workspace) async {
    await tester.resolve(workspace.savePreferences(const MangaLibraryPreferences(
      sort: MangaSort.lastRead, descending: true, randomSeed: 7,
      downloadedOnly: true, completed: MangaFilter.include,
    )));
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: MangaPage(runtime: runtime)));
    await tester.see(find.text('仅限已下载'));
    await tester.tapWhenReady(find.text('清除筛选'));
    await tester.see(find.text('星图'));
    final saved = await tester.resolve(workspace.preferences());
    expect(saved.sort, MangaSort.lastRead);
    expect(saved.descending, isTrue);
    expect(saved.randomSeed, 7);
    expect(saved.downloadedOnly, isTrue);
    expect(saved.completed, MangaFilter.any);
  });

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

  checkShelf('显示页即时保存布局、列数、角标和续读，筛选重置不改显示设置', (tester, runtime, workspace) async {
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: MangaPage(runtime: runtime)));
    await tester.see(find.text('星图'));
    expect(find.byIcon(CampusIcons.folder), findsNWidgets(2));
    await tester.tapWhenReady(find.byTooltip('筛选与排序'));
    await tester.see(find.text('筛选'));
    final top = tester.getTopLeft(find.text('筛选')).dy;
    final header = find.descendant(of: find.byType(MangaFilterPanel), matching: find.text('筛选与排序'));
    final origin = tester.getTopLeft(header);
    final clear = find.descendant(of: find.byType(MangaFilterPanel), matching: find.text('清除筛选'));
    expect(tester.widget<MangaFilterPanel>(find.byType(MangaFilterPanel)).onReset, isNull);
    for (final tab in ['排序', '显示']) {
      await tester.tapWhenReady(find.text(tab));
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(find.text('筛选')).dy, top);
      expect(tester.getTopLeft(header), origin);
      expect(clear.hitTestable(), findsNothing);
    }
    Offset center(String label) => tester.getCenter(find.text(label));
    expect(center('紧凑网格').dy, center('宽松网格').dy);
    expect(center('纯封面').dy, center('列表').dy);
    expect(center('紧凑网格').dy, lessThan(center('纯封面').dy));
    expect(center('纯封面').dx, lessThan(center('列表').dx));
    await tester.tapWhenReady(find.text('紧凑网格'));
    await tester.tapWhenReady(find.text('纯封面'));
    await tester.until(() => find.text('星图').evaluate().isEmpty, '实时切换纯封面');
    await tester.tapWhenReady(find.byTooltip('增加列数'));
    await tester.tapWhenReady(find.text('本地角标'));
    // M3 显示页把分类栏和书架数量作为独立开关，必须与布局字段一起差量保存。
    await tester.see(find.text('分类栏'));
    await tester.see(find.text('分类标签栏'));
    await tester.see(find.text('数量'));
    await tester.tapWhenReady(find.text('分类标签栏'));
    await tester.tapWhenReady(find.text('数量'));
    await tester.tapWhenReady(find.text('列表'));
    expect(find.text('竖屏列数'), findsNothing);
    await tester.tapWhenReady(find.text('纯封面'));
    await tester.tapWhenReady(find.text('快捷续读按钮'));
    await tester.until(() => find.byTooltip('继续阅读').evaluate().length == 2, '书架仍在弹层下方实时刷新');
    expect(find.byIcon(CampusIcons.folder), findsNothing);
    expect(find.descendant(of: find.byType(AppBar), matching: find.text('2')), findsNothing);
    final grid = tester.widget<SliverGrid>(find.byType(SliverGrid));
    expect((grid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount).crossAxisCount, 2);
    await tester.tapWhenReady(find.text('筛选'));
    for (final state in ['包含', '排除']) {
      await tester.tapWhenReady(find.text('未读'));
      expect(find.text(state), findsOneWidget);
    }
    await tester.tapWhenReady(find.text('未读'));
    expect(find.text('排除'), findsNothing);
    await tester.tapWhenReady(find.text('已完结'));
    await tester.see(find.text('没有符合条件的漫画'));
    await tester.tapWhenReady(clear);
    await tester.until(() => find.byTooltip('继续阅读').evaluate().length == 2, '清除筛选后恢复书目');
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    final prefs = await tester.resolve(workspace.preferences());
    final settings = await tester.resolve(workspace.moduleSettings());
    expect(prefs.view, MangaViewMode.coverOnly);
    expect(prefs.completed, MangaFilter.any);
    expect(settings.portraitColumns, 2);
    expect(settings.showLocalBadge, isFalse);
    expect(settings.showContinueButton, isTrue);
    expect(settings.showCategoryTabs, isFalse);
    expect(settings.showLibraryCount, isFalse);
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
    await tester.see(find.text('没有未收藏的漫画'));
    final top = find.byType(AppBar);
    expect(find.descendant(of: top, matching: find.text('未收藏')), findsOneWidget);
    expect(find.descendant(of: top, matching: find.text('2')), findsNothing);
    runtime.manga.resetLibraryFilters();
    await tester.see(find.text('潮汐'));
    expect(find.text('星图'), findsOneWidget);
  });

  checkShelf('快捷续读优先最近未读完章节，读完末章后回到最早未读', (tester, runtime, workspace) async {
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
    await tester.resolve(workspace.setChapter(chapters.last.id, read: false));
    expect((await tester.resolve(workspace.manga(book.id)))!.recentChapterId, chapters.last.id);
    await read(chapters.last.id);
    await tester.resolve(workspace.setChapter(chapters.last.id, read: true));
    await read(chapters.first.id);
  });

  checkShelf('重读在仅未读和倒序目录下仍从第一章开始，阅读器沿用正向章序', (tester, runtime, workspace) async {
    final book = (await tester.resolve(workspace.library(query: '星图'))).single;
    final chapters = await tester.resolve(workspace.chapters(book.id, filter: const MangaChapterFilter(sort: MangaChapterSort.number)));
    await tester.resolve(workspace.markAllRead({book.id}, true));
    await tester.resolve(workspace.saveReaderPreferences(const MangaReaderPreferences(keepScreenOn: false)));
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      home: MangaDetailPage(runtime: runtime, service: runtime.manga, mangaId: book.id),
    ));
    await tester.tapWhenReady(find.byTooltip('筛选与排序'));
    for (final label in ['未读', '排序', '话号', '应用']) {
      await tester.tapWhenReady(find.text(label));
    }
    await tester.see(find.text('没有符合条件的章节'));
    await tester.tapWhenReady(find.text('重读'));
    final viewport = find.byType(MangaReaderViewport);
    await tester.see(viewport);
    final page = tester.widget<MangaReaderPage>(find.byType(MangaReaderPage));
    expect(page.restart, isTrue);
    expect(page.filter.unread, MangaFilter.any);
    expect(page.filter.sort, MangaChapterSort.number);
    expect(page.filter.descending, isFalse);
    final reader = tester.widget<MangaReaderViewport>(viewport).controller;
    expect(reader.session?.chapter.id, chapters.first.id);
    expect(reader.session?.next?.id, chapters.last.id);
    await tester.tapWhenReady(find.byTooltip('返回'));
    await tester.until(() => reader.session == null, '释放章节');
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
        final sheet = find.byWidgetPredicate((w) => w is MangaSheet && w.title == '加入书架');
        await tester.see(sheet);
        expect((await tester.resolve(workspace.manga(book.id)))!.favorite, isFalse);
        await tester.tapWhenReady(find.text('短篇'));
        await tester.tapWhenReady(find.descendant(of: sheet, matching: find.widgetWithText(FilledButton, '加入书架')));
      }
      await tester.see(find.text('已入架'));
      expect((await tester.resolve(workspace.manga(book.id)))!.categoryIds, {category});
    }
  });

  testWidgets('默认图源语言、最新快捷入口、热门切换、状态和标签筛选、标题排序与重置', (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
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
    final source = find.byKey(ValueKey(workspace.manifest.sources.first.instanceId));
    expect(find.descendant(of: source, matching: find.byTooltip('图源操作')), findsOneWidget);
    await tester.tapWhenReady(find.descendant(of: source, matching: find.text('最新')));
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
