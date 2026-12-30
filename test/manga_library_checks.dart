import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/domain/manga_settings_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/theme/campus_batch_bar.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/manga/manga_import.dart';
import 'package:superxd/toolbox/manga/manga_library_tiles.dart';
import 'package:superxd/toolbox/manga/manga_library_view.dart';
import 'package:superxd/toolbox/manga/manga_paged_list.dart';
import 'package:superxd/toolbox/manga/manga_parts.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';
import 'package:superxd/toolbox/toolbox_models.dart';

import 'manga_ui_support.dart';

class _Publisher extends Fake implements ToolboxFilePublisher {}

class _Workspace extends Fake implements MangaWorkspacePort, MangaFilePickerPort {
  final imported = Completer<MangaImportResult>();
  final enqueued = <int>[];
  final checkedTitles = <String>[];

  @override
  Future<List<MangaPickedFile>> pickFiles({bool multiple = false}) async =>
      [MangaPickedFile(file: File('合成归档.cbz'), name: '星图 第1话.cbz')];

  @override
  Future<List<String>> localMangaTitles() async => [];

  @override
  Future<Set<String>> existingLocalBookKeys(Iterable<String> titles, {Directory? autoDirectory}) async {
    checkedTitles.addAll(titles);
    return {};
  }

  @override
  Future<MangaImportResult> importArchive(File file, {required String title, required String fileName}) => imported.future;

  @override
  Future<({List<int> ids, bool limited})> unreadDownloads(Set<int> mangaIds) async {
    expect(mangaIds.toList(), [1, 2, 3]);
    return (ids: [23, 31, 33], limited: false);
  }

  @override
  Future<void> enqueueDownloads(Iterable<int> chapterIds) async => enqueued.addAll(chapterIds);
}

void main() {
  Future<MangaService> open(
    WidgetTester tester,
    Future<List<String>> Function(String query, int offset, int limit) load, {
    ValueChanged<List<String>>? onItemsChanged,
  }) async {
    final service = MangaService(workspace: _Workspace(), publisher: _Publisher());
    addTearDown(service.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        home: Scaffold(
          body: MangaPagedList<String>(
            service: service,
            searching: true,
            hint: '搜索书架',
            load: load,
            onItemsChanged: onItemsChanged,
            sliverBuilder: (_, items) =>
                SliverFixedExtentList.builder(itemExtent: 60, itemCount: items.length, itemBuilder: (_, index) => Text(items[index])),
            emptyBuilder: (_, _) => const Text('没有数据'),
          ),
        ),
      ),
    );
    await tester.pump();
    return service;
  }

  testWidgets('归档导入在原确认面板等待，写入完成后再刷新书架并关闭', (tester) async {
    final workspace = _Workspace();
    final service = MangaService(workspace: workspace, publisher: _Publisher(), filePicker: workspace);
    addTearDown(service.dispose);
    var refreshed = 0;
    service.addListener(() => refreshed++);
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      home: Scaffold(body: Builder(
        builder: (context) => FilledButton(
          onPressed: () => importMangaFiles(context, service, MangaImportKind.archive),
          child: const Text('选择文件'),
        ),
      )),
    ));
    await tester.tap(find.text('选择文件'));
    await tester.pumpAndSettle();
    expect(workspace.checkedTitles, contains('星图'));
    await tester.tap(find.text('导入'));
    await tester.pump();
    expect(find.text('正在导入...'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(MangaSheet), findsOneWidget);
    expect(refreshed, 0);
    workspace.imported.complete(const MangaImportResult(mangaCount: 1, chapterCount: 1));
    await tester.pumpAndSettle();
    expect(find.byType(MangaSheet), findsNothing);
    expect(refreshed, 1);
  });

  testWidgets('书架多选下载未读，按预览结果确认后一次入队', (tester) async {
    final workspace = _Workspace();
    final service = MangaService(workspace: workspace, publisher: _Publisher());
    addTearDown(service.dispose);
    final batch = MangaLibraryBatch()..select(true);
    addTearDown(batch.dispose);
    batch.selectAll([
      const MangaLibraryEntry(id: 1, title: '本地书'),
      for (var i = 2; i <= 3; i++) MangaLibraryEntry(id: i, title: '图源书$i', source: const MihonSourceId(9)),
    ]);
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      home: Scaffold(body: SizedBox(
        width: 320, height: 64,
        child: ListenableBuilder(listenable: batch, builder: (_, _) => MangaBatchBar(batch: batch, service: service)),
      )),
    ));
    await tester.tap(find.byTooltip('下载未读'));
    await tester.pumpAndSettle();
    expect(find.text('按话号顺序下载 3 章。'), findsOneWidget);
    expect(workspace.enqueued, isEmpty);
    await tester.tap(find.widgetWithText(FilledButton, '下载'));
    await tester.pumpAndSettle();
    expect(workspace.enqueued, [23, 31, 33]);
    expect(batch.active, isFalse);
  });

  testWidgets('分页列表首次加载、失败和重试后的空态都能下拉', (tester) async {
    final first = Completer<List<String>>();
    await open(tester, (_, _, _) async => first.isCompleted ? <String>[] : first.future);
    void check(String label) {
      final marker = find.text(label);
      final fill = find.ancestor(of: marker, matching: find.byType(SliverFillRemaining));
      expect(tester.widget<SliverFillRemaining>(fill).hasScrollBody, isFalse);
      final position = Scrollable.of(tester.element(marker), axis: Axis.vertical).position;
      expect(position.physics.shouldAcceptUserOffset(position), isTrue, reason: label);
    }
    check('加载中');
    first.completeError(StateError('模拟读取失败'));
    await tester.pumpAndSettle();
    check('读取失败');
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    check('没有数据');
  });

  testWidgets('详情更新后刷新已加载条目，保留书架滚动位置', (tester) async {
    var label = '原书';
    final service = await open(tester, (_, offset, limit) async {
      return [for (int i = offset; i < offset + limit && i < 85; i++) '$label$i'];
    });
    final scroll = tester.widget<CustomScrollView>(find.byType(CustomScrollView)).controller!;
    for (var i = 0; i < 2; i++) {
      scroll.jumpTo(scroll.position.maxScrollExtent);
      await tester.pumpAndSettle();
    }
    expect(find.text('原书84'), findsOneWidget);
    final before = scroll.offset;
    label = '新书';
    service.refresh();
    await tester.pumpAndSettle();
    expect(scroll.offset, before);
    expect(find.text('新书84'), findsOneWidget);
  });

  testWidgets('书架与历史只加载滚动需要的页，到末页后停止取数', (tester) async {
    final offsets = <int>[];
    final selections = <List<String>>[];
    await open(tester, (_, offset, limit) async {
      offsets.add(offset);
      return [for (int i = offset; i < offset + limit && i < 85; i++) '条目$i'];
    }, onItemsChanged: selections.add);
    expect(offsets, [0]);
    final scroll = tester.widget<CustomScrollView>(find.byType(CustomScrollView)).controller!;
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pumpAndSettle();
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(find.text('条目84'), findsOneWidget);
    expect(offsets, [0, 60]);
    expect(selections.map((items) => items.length), [60, 85]);
  });

  testWidgets('连续输入合并查询，较早的响应不会覆盖新书架', (tester) async {
    final first = Completer<List<String>>();
    final requests = <String>[];
    await open(tester, (query, offset, _) async {
      requests.add(query);
      return query.isEmpty ? first.future : ['结果$query'];
    });
    final field = find.byType(TextField);
    await tester.enterText(field, '山');
    await tester.pump(const Duration(milliseconds: 100));
    await tester.enterText(field, '山川');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();
    first.complete(['过期结果']);
    await tester.pumpAndSettle();
    expect(requests, ['', '山川']);
    expect(find.text('过期结果'), findsNothing);
    expect(find.text('结果山川'), findsOneWidget);
  });

  testWidgets('切换查询范围时先停用旧列表的全选，迟到结果不能重开旧范围', (tester) async {
    final pending = Completer<List<String>>();
    List<String> visible = const [];
    await open(tester, (query, _, _) async {
      if (query == '慢') return pending.future;
      return [query.isEmpty ? '原书' : query];
    }, onItemsChanged: (items) => visible = items);
    expect(visible, ['原书']);
    final field = find.byType(TextField);
    await tester.enterText(field, '慢');
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('原书'), findsOneWidget);
    expect(visible, isEmpty);
    await tester.enterText(field, '新书');
    await tester.pump(const Duration(milliseconds: 300));
    pending.complete(['过期结果']);
    await tester.pumpAndSettle();
    expect(visible, ['新书']);
  });

  testWidgets('窄屏大字号书架布局可辨认无封面漫画，保留多选操作', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 730);
    addTearDown(tester.view.reset);
    const book = MangaLibraryEntry(id: 8, title: '山河与天际线', totalCount: 10000, unreadCount: 10000);
    for (final mode in MangaViewMode.values) {
      MangaLibraryEntry? tapped;
      await tester.pumpWidget(
        MaterialApp(
          theme: campusTheme(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: const TextScaler.linear(1.3)),
            child: child!,
          ),
          home: Scaffold(
            body: Builder(
              builder: (context) => CustomScrollView(
                slivers: [
                  mangaLibraryTiles(
                    context,
                    mode: mode,
                    selected: {8},
                    items: const [book],
                    onTap: (entry) => tapped = entry,
                    onLongPress: null,
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      expect(find.text(book.title), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey(8)));
      await tester.pumpAndSettle();
      expect(tapped, same(book));
      expect(tester.takeException(), isNull);
    }
  });
}

class _ShelfWorkspace extends _Workspace {
  MangaModuleSettings settings = const MangaModuleSettings();
  String shelfTitle = '合成星河';
  final resumeRequests = <int>[];
  Map<int?, List<int>>? catalog;
  final requests = <(int?, int)>[];
  Completer<void>? shortRead;
  bool failNextCategories = false;
  List<MangaCategory> groups = const [
    MangaCategory(id: 0, name: '默认', order: 0),
    MangaCategory(id: 7, name: '短篇', order: 1),
    MangaCategory(id: 8, name: '长篇', order: 2),
  ];
  final favorites = <int, Set<int>?>{};
  bool failSecond = false;
  Completer<MangaImportResult>? scan;
  Completer<void>? pendingWrite;
  Completer<List<MangaLibraryEntry>>? random;
  Completer<void>? preview;
  int previews = 0;
  int writes = 0;

  Future<void> _write() async {
    writes++;
    await pendingWrite?.future;
  }

  @override
  Future<MangaModuleSettings> moduleSettings() async => settings;

  @override
  Future<void> saveModuleSettings(MangaModuleSettings value) async {
    await _write();
    settings = value;
  }

  @override
  Future<void> savePreferences(MangaLibraryPreferences preferences) => _write();

  @override
  Future<List<MangaCategory>> categories() async {
    if (failNextCategories) {
      failNextCategories = false;
      throw StateError('模拟分类回读失败');
    }
    return groups;
  }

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
    if (preferences.sort == MangaSort.random) return (random = Completer<List<MangaLibraryEntry>>()).future;
    if (catalog case final books?) {
      requests.add((categoryId, offset));
      if (categoryId == 7) await shortRead?.future;
      return [
        for (final id in (books[categoryId] ?? const <int>[]).skip(offset).take(limit))
          MangaLibraryEntry(id: id, title: '书卷$id'),
      ];
    }
    return [MangaLibraryEntry(id: 1, title: shelfTitle)];
  }

  @override
  Future<MangaRecord?> manga(int mangaId) async {
    resumeRequests.add(mangaId);
    return null;
  }

  @override
  Future<({List<int> ids, bool limited})> unreadDownloads(Set<int> mangaIds) async {
    previews++;
    await preview?.future;
    return (ids: [23], limited: false);
  }

  @override
  Future<void> enqueueDownloads(Iterable<int> chapterIds) async {
    await _write();
    enqueued.addAll(chapterIds);
  }

  @override
  Future<void> setFavorite(Set<int> mangaIds, bool favorite, {Set<int>? categoryIds}) async {
    await _write();
    if (failSecond && mangaIds.contains(2)) throw StateError('模拟第二批失败');
    expect(favorite, isTrue);
    for (final id in mangaIds) {
      expect(favorites.containsKey(id), isFalse, reason: '不重复提交已生效的书');
      favorites[id] = categoryIds;
    }
  }

  @override
  Future<MangaImportResult> scanLocal() => (scan = Completer<MangaImportResult>()).future;
}

void mangaShelfBehaviorChecks() {
  late _ShelfWorkspace workspace;
  late MangaService service;
  late MangaLibraryBatch batch;

  setUp(() {
    workspace = _ShelfWorkspace();
    service = MangaService(workspace: workspace, publisher: _Publisher());
    batch = MangaLibraryBatch();
  });
  tearDown(() {
    batch.dispose();
    service.dispose();
  });

  Future<void> shelf(WidgetTester tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 860);
    addTearDown(tester.view.reset);
    final controller = ScrollController();
    addTearDown(controller.dispose);
    final runtime = MangaTestRuntime(service);
    final catalog = workspace.catalog;
    final overview = MangaModuleOverview(
      totalCount: catalog?[null]?.length ?? 1,
      categoryCounts: {for (final group in workspace.groups) group.id: catalog?[group.id]?.length ?? 0},
    );
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      home: ListenableBuilder(
        listenable: batch,
        builder: (_, _) => Scaffold(
          body: MangaLibraryView(
            service: service, runtime: runtime, controller: controller, batch: batch,
            active: true, searching: false, incognito: false, overview: overview,
            onBack: batch.close, onSearch: () {}, onImport: () {}, onBrowse: () {}, onMore: () {},
          ),
          bottomNavigationBar: batch.active ? MangaBatchBar(batch: batch, service: service) : null,
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text(catalog == null ? '合成星河' : '书卷1'), findsOneWidget);
  }

  Future<void> tap(WidgetTester tester, Finder target) async {
    await tester.ensureVisible(target);
    await tester.pumpAndSettle();
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  testWidgets('M3 分类翻页保留独立滚动，淘汰第二窗后按起点、消费数回填并恢复上一组锚点', (tester) async {
    workspace.catalog = {
      null: List.generate(690, (i) => i + 1),
      7: [1, 3, 5],
      8: [2, 4, 6],
    };
    await shelf(tester);
    ScrollController current() => tester.state<MangaLibraryViewState>(find.byType(MangaLibraryView)).activeController;
    final all = current();
    Future<void> end() async {
      all.jumpTo(all.position.maxScrollExtent);
      await tester.pumpAndSettle();
    }

    for (var page = 0; page < 10; page++) {
      await end();
    }
    final tail = all.offset;
    expect(find.text('下一组').hitTestable(), findsOneWidget);
    await tester.tap(find.text('下一组'));
    await tester.pumpAndSettle();
    expect(all.offset, 0);
    expect(find.text('书卷601'), findsOneWidget);
    await end();
    await end();
    expect(find.text('书卷690'), findsOneWidget);
    final saved = all.offset - 48;
    all.jumpTo(saved);
    await tester.pumpAndSettle();
    await tap(tester, find.text('长篇'));
    expect(current(), isNot(same(all)));
    expect(current().positions, hasLength(1));
    expect(current().offset, 0);
    expect(all.hasClients, isFalse, reason: '离开两页后不再保活全部页');
    workspace.requests.clear();
    await tap(tester, find.text('全部'));
    expect(current(), same(all));
    expect(all.positions, hasLength(1));
    expect(all.offset, saved);
    expect(workspace.requests.where((r) => r.$1 == null).map((r) => r.$2), [600, 660]);
    expect(find.text('书卷690'), findsOneWidget);
    all.jumpTo(0);
    await tester.pumpAndSettle();
    await tester.tap(find.text('上一组'));
    await tester.pumpAndSettle();
    expect(all.offset, closeTo(tail, 1));
    expect(find.text('书卷600'), findsOneWidget);

    await tester.longPress(find.byKey(const ValueKey(600)).hitTestable());
    await tester.pumpAndSettle();
    await end();
    await tester.tap(find.text('下一组'));
    await tester.pumpAndSettle();
    await tester.longPress(find.byKey(const ValueKey(605)).hitTestable());
    await tester.pumpAndSettle();
    int count() => tester.widget<CampusBatchBar>(find.byType(CampusBatchBar)).count;
    expect(count(), 2);
    await tap(tester, find.byTooltip('全选'));
    expect(count(), 61, reason: '只全选第二窗已加载的 60 本，保留第一窗的选择');
    await tap(tester, find.byTooltip('反选'));
    expect(count(), 1);
    expect(batch.allSelected(const [MangaLibraryEntry(id: 600, title: '书卷600')]), isTrue);
  });

  testWidgets('M3 全部页同号快速恢复后可长按，续读只查询新书', (tester) async {
    workspace.settings = workspace.settings.copyWith(showContinueButton: true);
    await shelf(tester);
    workspace.shelfTitle = '合成晚霞';
    service.refresh(restored: true);
    // 快速本机回读在下一帧前完成，外层随后重建不能再清空已返回的活动窗口。
    await tester.idle();
    await tester.pumpAndSettle();
    expect(find.text('合成星河'), findsNothing);
    expect(find.text('合成晚霞'), findsOneWidget);
    await tester.longPress(find.byKey(const ValueKey(1)).hitTestable());
    await tester.pumpAndSettle();
    expect(tester.widget<CampusBatchBar>(find.byType(CampusBatchBar)).count, 1);
    expect(find.byTooltip('取消全选'), findsOneWidget);
    await tap(tester, find.byTooltip('关闭'));
    await tap(tester, find.byKey(const ValueKey('manga-continue-1')));
    expect(workspace.resumeRequests, [1]);
    expect(find.text('暂无可阅读章节'), findsOneWidget);
  });

  testWidgets('M3 分类回读失败后重试，恢复原分类、正文页码和可操作选区', (tester) async {
    workspace.catalog = {null: [1, 2, 3, 4], 7: [1, 2], 8: [3, 4]};
    await shelf(tester);
    await tap(tester, find.text('长篇'));
    expect(tester.widget<MangaTabs>(find.byType(MangaTabs)).selected, 2);
    workspace.failNextCategories = true;
    service.refresh();
    await tester.pumpAndSettle();
    expect(find.text('书架加载失败'), findsOneWidget);
    expect(find.text('书卷3').hitTestable(), findsNothing);
    await tap(tester, find.text('重试'));
    expect(tester.widget<MangaTabs>(find.byType(MangaTabs)).selected, 2);
    expect(tester.widget<PageView>(find.byType(PageView)).controller!.page, closeTo(2, .001));
    expect(find.text('书卷1').hitTestable(), findsNothing);
    await tester.longPress(find.byKey(const ValueKey(3)).hitTestable());
    await tester.pumpAndSettle();
    await tap(tester, find.byTooltip('全选'));
    expect(tester.widget<CampusBatchBar>(find.byType(CampusBatchBar)).count, 2);
    expect(batch.allSelected(const [
      MangaLibraryEntry(id: 3, title: '书卷3'),
      MangaLibraryEntry(id: 4, title: '书卷4'),
    ]), isTrue);
  });

  testWidgets('M3 长按补选已加载区间，锁正文仍可点分类，切换时清锚点并按当前页全选和反选', (tester) async {
    workspace.catalog = {null: [1, 2, 3, 4, 5, 6], 7: [4, 5, 6], 8: [1, 2, 3]};
    await shelf(tester);
    int count() => tester.widget<CampusBatchBar>(find.byType(CampusBatchBar)).count;
    Future<void> press(int number) async {
      await tester.longPress(find.byKey(ValueKey(number)).hitTestable());
      await tester.pumpAndSettle();
    }
    await press(1);
    await press(4);
    expect(count(), 4);
    await tester.drag(find.byType(PageView), const Offset(-300, 0));
    await tester.pumpAndSettle();
    expect(tester.widget<MangaTabs>(find.byType(MangaTabs)).selected, 0);
    await tap(tester, find.text('短篇'));
    await press(6);
    expect(count(), 5, reason: '刚切到短篇，不能把上一页的第四本当作锚点');
    await tap(tester, find.byTooltip('全选'));
    expect(count(), 6);
    await tap(tester, find.byTooltip('反选'));
    expect(count(), 3);
    await tap(tester, find.text('长篇'));
    expect(find.byTooltip('取消全选'), findsOneWidget);
    await tap(tester, find.byTooltip('取消全选'));
    expect(batch.active, isFalse);
  });

  testWidgets('M3 邻页查询迟到不改活动选区，提交中冻结分类，重排按编号定位，删除后回全部', (tester) async {
    workspace.catalog = {null: [1, 2, 3, 4, 5, 6], 7: [1, 2], 8: [3, 4, 5, 6]};
    workspace.shortRead = Completer<void>();
    await shelf(tester);
    await tester.tap(find.text('短篇'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
    expect(workspace.requests, contains((7, 0)));
    await tester.tap(find.text('长篇'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
    workspace.shortRead!.complete();
    await tester.pumpAndSettle();
    await tester.longPress(find.byKey(const ValueKey(3)).hitTestable());
    await tester.pumpAndSettle();
    await tap(tester, find.byTooltip('全选'));
    expect(tester.widget<CampusBatchBar>(find.byType(CampusBatchBar)).count, 4);
    workspace.preview = Completer<void>();
    await tester.tap(find.byTooltip('下载未读'));
    await tester.pump();
    expect(workspace.previews, 1);
    await tester.tapAt(tester.getCenter(find.text('短篇')));
    await tester.pump(const Duration(milliseconds: 500));
    int selected() => tester.widget<MangaTabs>(find.byType(MangaTabs)).selected;
    expect(selected(), 2);
    workspace.preview!.complete();
    await tester.pumpAndSettle();
    await tap(tester, find.text('取消'));
    await tap(tester, find.byTooltip('关闭'));
    workspace.groups = [workspace.groups[0], workspace.groups[2], workspace.groups[1]];
    service.refresh();
    await tester.pumpAndSettle();
    expect(selected(), 1);
    expect(find.text('书卷3').hitTestable(), findsOneWidget);
    workspace.groups = [workspace.groups.first, workspace.groups.last];
    service.refresh();
    await tester.pumpAndSettle();
    expect(find.byType(MangaTabs), findsNothing);
    expect(find.text('书卷1').hitTestable(), findsOneWidget);
    expect(find.text('书卷6').hitTestable(), findsOneWidget);
  });

  testWidgets('M1 保活书架仅写弹层改过的显示字段，连续保存不回滚线路或其他显示项', (tester) async {
    await shelf(tester);
    workspace.settings = workspace.settings.copyWith(autoSwitchFastestRoute: true, showLocalBadge: false);
    await tap(tester, find.byTooltip('筛选与排序'));
    await tap(tester, find.text('显示'));
    await tap(tester, find.text('未读角标'));
    expect(workspace.settings.showUnreadBadge, isFalse);
    expect(workspace.settings.autoSwitchFastestRoute, isTrue);
    expect(workspace.settings.showLocalBadge, isFalse);
    workspace.settings = workspace.settings.copyWith(defaultCategoryId: 7, showUnreadBadge: true);
    await tap(tester, find.byTooltip('增加列数'));
    expect(workspace.settings.portraitColumns, 2);
    expect(workspace.settings.showUnreadBadge, isTrue);
    expect(workspace.settings.showLocalBadge, isFalse);
    expect(workspace.settings.defaultCategoryId, 7);
    expect(workspace.settings.autoSwitchFastestRoute, isTrue);
  });

  Object enablePin() {
    final owner = Object();
    service.mangaPinEnabled = true;
    service.reportAccess(owner, unlocked: true);
    return owner;
  }

  Future<void> startScan(WidgetTester tester) async {
    await shelf(tester);
    await tap(tester, find.byTooltip('书架操作'));
    await tester.tap(find.text('重扫本地漫画'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(workspace.scan?.isCompleted, isFalse);
  }

  void checkScanFinished(WidgetTester tester) {
    expect(tester.widget<CampusGlassCircleButton>(
      find.ancestor(of: find.byTooltip('书架操作'), matching: find.byType(CampusGlassCircleButton)),
    ).busy, isFalse);
    expect(find.textContaining('共 37 本'), findsNothing);
    expect(find.textContaining('89 章'), findsNothing);
    expect(find.text('刷新书架失败'), findsNothing);
  }

  testWidgets('M2 书架重扫期间锁定，迟到结果不在锁屏上显示本数和章数', (tester) async {
    final owner = enablePin();
    await startScan(tester);
    service.reportAccess(owner, unlocked: false);
    workspace.scan!.complete(const MangaImportResult(mangaCount: 37, chapterCount: 89));
    await tester.pumpAndSettle();
    checkScanFinished(tester);
  });

  for (final fail in [false, true]) {
    testWidgets('M2 无 PIN 书架后台重扫${fail ? "失败" : "成功"}不插入迟到提示', (tester) async {
      await startScan(tester);
      expect(service.mangaPinEnabled, isFalse);
      final change = tester.binding.handleAppLifecycleStateChanged;
      change(AppLifecycleState.inactive);
      change(AppLifecycleState.hidden);
      change(AppLifecycleState.paused);
      if (fail) {
        workspace.scan!.completeError(StateError('模拟扫描失败'));
      } else {
        workspace.scan!.complete(const MangaImportResult(mangaCount: 37, chapterCount: 89));
      }
      await tester.idle();
      change(AppLifecycleState.hidden);
      change(AppLifecycleState.inactive);
      change(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      checkScanFinished(tester);
    });
  }

  for (final display in [false, true]) {
    testWidgets('M2 书架${display ? "显示" : "筛选"}设置保存失败，锁定后不提示', (tester) async {
      final owner = enablePin();
      await shelf(tester);
      await tap(tester, find.byTooltip('筛选与排序'));
      if (display) await tap(tester, find.text('显示'));
      final option = find.text(display ? '未读角标' : '未读');
      await tester.ensureVisible(option);
      await tester.pumpAndSettle();
      workspace.pendingWrite = Completer<void>();
      await tester.tap(option);
      await tester.pump();
      expect(workspace.writes, 1);
      service.reportAccess(owner, unlocked: false);
      workspace.pendingWrite!.completeError(StateError('模拟保存失败'));
      await tester.pumpAndSettle();
      expect(find.textContaining('设置未保存'), findsNothing);
    });
  }

  testWidgets('M2 随机选书失败，锁定后不提示', (tester) async {
    final owner = enablePin();
    await shelf(tester);
    await tap(tester, find.byTooltip('书架操作'));
    await tester.tap(find.text('随机来一本'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(workspace.random?.isCompleted, isFalse);
    service.reportAccess(owner, unlocked: false);
    workspace.random!.completeError(StateError('模拟选书失败'));
    await tester.pumpAndSettle();
    expect(find.text('随机选书失败'), findsNothing);
  });

  final join = find.widgetWithText(FilledButton, '加入书架');
  final picker = find.byWidgetPredicate((w) => w is MangaSheet && w.title == '加入书架');

  Future<void> confirm(WidgetTester tester) async {
    await tap(tester, find.byTooltip('加入书架'));
    await tap(tester, join);
  }

  Future<void> mountBatch(WidgetTester tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      home: Scaffold(body: SizedBox(
        width: 320, height: 64,
        child: ListenableBuilder(listenable: batch, builder: (_, _) => MangaBatchBar(batch: batch, service: service)),
      )),
    ));
  }

  Future<void> addBooks(WidgetTester tester, {bool onlyCategorized = false}) async {
    batch.select(false);
    batch.selectAll([
      if (!onlyCategorized) const MangaLibraryEntry(id: 1, title: '河流'),
      const MangaLibraryEntry(id: 2, title: '山川', categoryIds: {8}),
    ]);
    await mountBatch(tester);
    await confirm(tester);
  }

  for (final fail in [false, true]) {
    testWidgets('M2/M9 分类保存期间锁定，${fail ? "失败" : "成功"}时不提示且不继续写第二批', (tester) async {
      final owner = enablePin();
      await addBooks(tester);
      await tap(tester, find.text('短篇'));
      workspace.pendingWrite = Completer<void>();
      await tester.tap(join);
      await tester.pump();
      expect(workspace.writes, 1);
      service.reportAccess(owner, unlocked: false);
      if (fail) {
        workspace.pendingWrite!.completeError(StateError('模拟分类保存失败'));
      } else {
        workspace.pendingWrite!.complete();
      }
      await tester.pumpAndSettle();
      expect(workspace.writes, 1);
      expect(workspace.favorites, fail ? isEmpty : equals({1: {7}}));
      expect(find.text('已加入书架'), findsNothing);
      expect(find.text('操作失败，请重试'), findsNothing);
      expect(picker, fail ? findsOneWidget : findsNothing);
      expect(batch.active, isTrue);
      workspace.pendingWrite = null;
      service.reportAccess(owner, unlocked: true);
      if (fail) {
        await tap(tester, join);
      } else {
        await confirm(tester);
      }
      expect(workspace.favorites, {1: {7}, 2: null});
      expect(batch.active, isFalse);
    });
  }

  for (final phase in ['预览', '确认', '入队']) {
    testWidgets('M2 批量下载未读在$phase期间锁定，阻断后续操作和结果提示', (tester) async {
      final owner = enablePin();
      batch.select(true, const MangaLibraryEntry(id: 1, title: '河流'));
      await mountBatch(tester);
      workspace.preview = Completer<void>();
      await tester.tap(find.byTooltip('下载未读'));
      await tester.pump();
      expect(workspace.previews, 1);
      if (phase == '预览') service.reportAccess(owner, unlocked: false);
      workspace.preview!.complete();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 500));
      if (phase != '预览') {
        expect(find.text('下载未读章节？'), findsOneWidget);
        if (phase == '确认') service.reportAccess(owner, unlocked: false);
        workspace.pendingWrite = Completer<void>();
        await tester.tap(find.widgetWithText(FilledButton, '下载'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expect(workspace.writes, phase == '入队' ? 1 : 0);
        service.reportAccess(owner, unlocked: false);
        workspace.pendingWrite!.complete();
      }
      await tester.pumpAndSettle();
      expect(find.text('下载未读章节？'), findsNothing);
      expect(find.text('已加入下载队列'), findsNothing);
      expect(find.text('已提交，新增数量请查看下载队列'), findsNothing);
      expect(workspace.enqueued, phase == '入队' ? [23] : isEmpty);
    });
  }

  testWidgets('M9 自建默认分类只分给无分类书，已分类书保留原分类', (tester) async {
    workspace.settings = const MangaModuleSettings(defaultCategoryId: 7);
    await addBooks(tester);
    expect(workspace.favorites, {1: {7}, 2: null});
    expect(batch.active, isFalse);
  });

  testWidgets('M9 每次询问仅面向未分类书，取消时两组都不写', (tester) async {
    await addBooks(tester);
    expect(picker, findsOneWidget);
    expect(workspace.favorites, isEmpty);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(workspace.favorites, isEmpty);
    expect(batch.active, isTrue);
    await confirm(tester);
    await tap(tester, find.text('短篇'));
    await tap(tester, join);
    expect(workspace.favorites, {1: {7}, 2: null});
  });

  testWidgets('M9 失效的自建默认分类改为询问，不能传入已删除编号', (tester) async {
    workspace.settings = const MangaModuleSettings(defaultCategoryId: 99);
    await addBooks(tester);
    expect(workspace.favorites, isEmpty);
    await tap(tester, find.text('短篇'));
    await tap(tester, join);
    expect(workspace.favorites, {1: {7}, 2: null});
  });

  testWidgets('M9 只有已分类书时跳过询问', (tester) async {
    await addBooks(tester, onlyCategorized: true);
    expect(workspace.favorites, {2: null});
    expect(batch.active, isFalse);
  });

  for (final target in <int?>[0, null, 99]) {
    testWidgets('M9 系统默认或没有自建分类时直接加入（$target）', (tester) async {
      workspace.settings = MangaModuleSettings(defaultCategoryId: target);
      if (target != 0) workspace.groups = [workspace.groups.first];
      await addBooks(tester);
      expect(workspace.favorites, {1: null, 2: null});
      expect(batch.active, isFalse);
    });
  }

  testWidgets('M9 混合分类第二批失败时只保留待处理项', (tester) async {
    workspace.settings = const MangaModuleSettings(defaultCategoryId: 7);
    workspace.failSecond = true;
    await addBooks(tester);
    expect(workspace.favorites, {1: {7}});
    expect(batch.active, isTrue);
    workspace.failSecond = false;
    await tap(tester, find.byTooltip('加入书架'));
    expect(find.text('将所选 1 本漫画加入书架？'), findsOneWidget);
    await tap(tester, join);
    expect(workspace.favorites, {1: {7}, 2: null});
  });
}

void mangaPagedInteractionChecks() {
  testWidgets('#11 输入期间立刻锁旧行，清空搜索后迟到的查询不重开旧组', (tester) async {
    final service = MangaService(workspace: _Workspace(), publisher: _Publisher());
    addTearDown(service.dispose);
    final pending = Completer<List<String>>();
    final queries = <String>[];
    final taps = <String>[];
    List<String> visible = [];
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      home: Scaffold(body: MangaPagedList<String>(
        service: service, searching: true, hint: '搜索历史',
        load: (query, _, _) async {
          queries.add(query);
          return query.isEmpty ? ['原书'] : pending.future;
        },
        onItemsChanged: (items) => visible = items,
        sliverBuilder: (_, rows) => SliverToBoxAdapter(
          child: TextButton(onPressed: () => taps.add(rows.first), child: Text(rows.first)),
        ),
        emptyBuilder: (_, _) => const Text('空'),
      )),
    ));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '山川');
    await tester.pump(const Duration(milliseconds: 100));
    expect(queries, ['']);
    expect(visible, isEmpty);
    expect(find.text('原书'), findsOneWidget);
    await tester.tapAt(tester.getCenter(find.text('原书')));
    expect(taps, isEmpty);
    await tester.pump(const Duration(milliseconds: 200));
    final clear = find.byWidgetPredicate((w) => w is IconButton && w.tooltip == '清空搜索');
    expect(tester.getSize(clear).shortestSide, greaterThanOrEqualTo(48));
    await tester.tap(clear);
    await tester.pump(const Duration(milliseconds: 300));
    pending.complete(['山川']);
    await tester.pumpAndSettle();
    expect(queries, ['', '山川', '']);
    expect(visible, ['原书']);
    await tester.tap(find.text('原书'));
    expect(taps, ['原书']);
  });

  for (final changeFilter in [true, false]) {
    testWidgets('#11 ${changeFilter ? "换组" : "原地回读"}中与失败时锁定旧行，保留滚动，重试只激活新行', (tester) async {
      final service = MangaService(workspace: _Workspace(), publisher: _Publisher());
      final scroll = ScrollController();
      final focus = FocusNode();
      final filter = ValueNotifier<int>(0);
      addTearDown(service.dispose);
      addTearDown(scroll.dispose);
      addTearDown(focus.dispose);
      addTearDown(filter.dispose);
      List<String> visible = [];
      final taps = <String>[];
      final pending = Completer<List<String>>();
      var call = 0;
      await tester.pumpWidget(MaterialApp(
        theme: campusTheme(),
        home: Scaffold(
          body: ValueListenableBuilder(
            valueListenable: filter,
            builder: (_, value, _) => MangaPagedList<String>(
              service: service, searching: false, hint: '', controller: scroll, filter: value,
              load: (_, _, _) async {
                call++;
                if (call == 2) return pending.future;
                return [for (var i = 0; i < 24; i++) '${call == 1 ? "旧" : "新"}书$i'];
              },
              onItemsChanged: (items) => visible = items,
              sliverBuilder: (_, items) => SliverFixedExtentList.builder(
                itemExtent: 60, itemCount: items.length,
                itemBuilder: (_, index) {
                  final label = items[index];
                  return TextButton(
                    focusNode: index == 5 ? focus : null,
                    onPressed: () => taps.add(label),
                    child: Text(label),
                  );
                },
              ),
              emptyBuilder: (_, _) => const Text('空'),
            ),
          ),
        ),
      ));
      await tester.pumpAndSettle();
      scroll.jumpTo(180);
      focus.requestFocus();
      await tester.pumpAndSettle();
      expect(focus.hasFocus, isTrue);
      expect(visible, hasLength(24));
      final point = tester.getCenter(find.text('旧书5'));
      final gesture = await tester.startGesture(point);
      if (changeFilter) {
        filter.value++;
      } else {
        service.refresh();
        expect(visible, isEmpty);
      }
      await tester.pump();
      await gesture.up();
      expect(taps, isEmpty);
      Future<void> blocked() async {
        await tester.pump();
        await tester.pump();
        expect(visible, isEmpty);
        expect(find.text('旧书5'), findsOneWidget);
        expect(scroll.offset, 180);
        expect(focus.hasFocus, isFalse);
        await tester.tapAt(point);
        focus.requestFocus();
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        expect(taps, isEmpty);
        expect(call, 2);
      }
      await blocked();
      pending.completeError(StateError('读取失败'));
      await blocked();
      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect(scroll.offset, changeFilter ? 0 : 180);
      expect(visible.first, '新书0');
      await tester.tap(find.text('新书5'));
      expect(taps, ['新书5']);
    });
  }

  testWidgets('#11 追加失败时原有行还能操作，重试从失败页继续', (tester) async {
    final service = MangaService(workspace: _Workspace(), publisher: _Publisher());
    final scroll = ScrollController();
    addTearDown(service.dispose);
    addTearDown(scroll.dispose);
    final offsets = <int>[];
    var visible = 0;
    var tapped = '';
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      home: Scaffold(body: MangaPagedList<String>(
        service: service, searching: false, hint: '', controller: scroll,
        load: (_, offset, limit) async {
          offsets.add(offset);
          if (offsets.length == 2) throw StateError('模拟追加失败');
          return [for (var i = offset; i < offset + limit && i < 75; i++) '书$i'];
        },
        onItemsChanged: (items) => visible = items.length,
        sliverBuilder: (_, items) => SliverFixedExtentList.builder(
          itemExtent: 60, itemCount: items.length,
          itemBuilder: (_, index) => TextButton(
            onPressed: () => tapped = items[index], child: Text(items[index]),
          ),
        ),
        emptyBuilder: (_, _) => const Text('空'),
      )),
    ));
    await tester.pumpAndSettle();
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pumpAndSettle();
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(visible, 60);
    await tester.tap(find.text('书59'));
    expect(tapped, '书59');
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(offsets, [0, 60, 60]);
    expect(visible, 75);
  });
}
