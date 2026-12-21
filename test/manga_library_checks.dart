import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/manga/manga_import.dart';
import 'package:superxd/toolbox/manga/manga_library_tiles.dart';
import 'package:superxd/toolbox/manga/manga_library_view.dart';
import 'package:superxd/toolbox/manga/manga_paged_list.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';
import 'package:superxd/toolbox/toolbox_models.dart';

class _Publisher extends Fake implements ToolboxFilePublisher {}

class _Workspace extends Fake implements MangaWorkspacePort, MangaFilePickerPort {
  final imported = Completer<MangaImportResult>();
  final enqueued = <int>[];

  @override
  Future<List<MangaPickedFile>> pickFiles({bool multiple = false}) async =>
      [MangaPickedFile(file: File('合成归档.cbz'), name: '星图 第1话.cbz')];

  @override
  Future<List<String>> localMangaTitles() async => [];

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
    await tester.tap(find.text('下载未读'));
    await tester.pumpAndSettle();
    expect(find.text('按话号顺序下载 3 章。'), findsOneWidget);
    expect(workspace.enqueued, isEmpty);
    await tester.tap(find.text('下载'));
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
