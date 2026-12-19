import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/manga/manga_library_tiles.dart';
import 'package:superxd/toolbox/manga/manga_paged_list.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/toolbox_models.dart';

class _Publisher extends Fake implements ToolboxFilePublisher {}

class _Workspace extends Fake implements MangaWorkspacePort {}

void main() {
  Future<MangaService> open(WidgetTester tester, Future<List<String>> Function(String query, int offset, int limit) load) async {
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
    await open(tester, (_, offset, limit) async {
      offsets.add(offset);
      return [for (int i = offset; i < offset + limit && i < 85; i++) '条目$i'];
    });
    expect(offsets, [0]);
    final scroll = tester.widget<CustomScrollView>(find.byType(CustomScrollView)).controller!;
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pumpAndSettle();
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(find.text('条目84'), findsOneWidget);
    expect(offsets, [0, 60]);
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
