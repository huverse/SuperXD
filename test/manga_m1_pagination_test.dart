import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/manga/manga_paged_list.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/toolbox_models.dart';

class _Workspace extends Fake implements MangaWorkspacePort {}
class _Publisher extends Fake implements ToolboxFilePublisher {}

typedef _Cursor = ({int upper, int offset});

void main() {
  late MangaService service;
  late ScrollController scroll;
  late List<int> visible;
  late bool hasMore;

  setUp(() {
    service = MangaService(workspace: _Workspace(), publisher: _Publisher());
    scroll = ScrollController();
    visible = const [];
    hasMore = false;
  });

  tearDown(() {
    service.dispose();
    scroll.dispose();
  });

  Widget list({
    Future<MangaPagedCursorPage<int>> Function(Object?, int)? cursor,
    Future<List<int>> Function(String, int, int)? load,
    bool paused = false,
    String? query,
    bool showField = false,
    bool incognito = false,
  }) => MaterialApp(
    theme: campusTheme(),
    home: Scaffold(
      body: MangaPagedList<int>(
        service: service,
        controller: scroll,
        hint: '搜索',
        searching: showField || query != null,
        showSearchField: showField,
        externalQuery: query,
        incognito: incognito,
        appendPaused: paused,
        load: load ?? (_, _, _) => throw StateError('不应回退到旧分页'),
        loadCursor: cursor,
        idOf: (value) => value,
        onItemsChanged: (items) => visible = items,
        sliverBuilder: (context, items) {
          hasMore = mangaListHasMore(context);
          return SliverFixedExtentList.builder(
            itemExtent: 60,
            itemCount: items.length,
            itemBuilder: (_, index) => Text('章节${items[index]}'),
          );
        },
        emptyBuilder: (_, _) => const Text('没有记录'),
      ),
    ),
  );

  Future<void> end(WidgetTester tester) async {
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pumpAndSettle();
  }

  for (final byCursor in [true, false]) {
    testWidgets('M1 ${byCursor ? "游标" : "偏移"}分页回到上一组补齐整窗并回到尾部锚点', (tester) async {
      final requests = <int>[];
      final snapshots = <int>[];
      var now = 42;
      List<int> page(int offset, int limit) {
        requests.add(offset);
        return [for (var i = offset; i < offset + limit && i < 676; i++) i];
      }
      Future<MangaPagedCursorPage<int>> cursor(Object? after, int limit) async {
        final value = after as _Cursor?;
        final upper = value?.upper ?? now;
        snapshots.add(upper);
        final offset = value?.offset ?? 0;
        final items = page(offset, limit);
        final next = offset + items.length;
        return MangaPagedCursorPage(
          items: items, hasMore: next < 676,
          firstCursor: (upper: upper, offset: 0),
          nextCursor: next < 676 ? (upper: upper, offset: next) : null,
        );
      }
      await tester.pumpWidget(list(
        cursor: byCursor ? cursor : null, load: byCursor ? null : (_, offset, limit) async => page(offset, limit),
      ));
      await tester.pumpAndSettle();
      now = 99;
      expect(visible, hasLength(60));
      expect(hasMore, isTrue);
      for (var i = 0; i < 10; i++) {
        await end(tester);
      }
      expect(visible, hasLength(600));
      final tail = scroll.offset;
      await tester.tap(find.text('下一组'));
      await tester.pumpAndSettle();
      expect(visible.first, 600);
      expect(scroll.offset, 0);
      await end(tester);
      expect(visible.last, 675);
      expect(hasMore, isFalse);
      scroll.jumpTo(0);
      await tester.pumpAndSettle();
      service.refresh();
      await tester.pumpAndSettle();
      expect(visible, List.generate(76, (i) => i + 600));
      requests.clear();
      await tester.tap(find.text('上一组'));
      await tester.pumpAndSettle();
      expect(requests, List.generate(10, (i) => i * 60));
      expect(visible, List.generate(600, (i) => i));
      expect(scroll.offset, tail);
      expect(find.text('章节599'), findsOneWidget);
      expect(find.text('下一组'), findsOneWidget);
      if (byCursor) {
        expect(snapshots, everyElement(42));
        service.refresh();
        await tester.pumpAndSettle();
        expect(snapshots.last, 99);
      }
    });
  }

  testWidgets('M1 去重按实际读取数推进，暂停时丢弃在途追加，恢复从同一断点继续', (tester) async {
    final calls = <int>[];
    final delayed = Completer<List<int>>();
    Future<List<int>> load(String query, int offset, int limit) async {
      calls.add(offset);
      if (calls.length == 2) return delayed.future;
      return [for (var i = offset; i < offset + limit && i < 135; i++) i == 60 ? 59 : i];
    }
    await tester.pumpWidget(list(load: load));
    await tester.pumpAndSettle();
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pump();
    expect(calls, [0, 60]);
    await tester.pumpWidget(list(load: load, paused: true));
    delayed.complete([999]);
    await tester.pumpAndSettle();
    await end(tester);
    expect(visible, hasLength(60));
    expect(calls, [0, 60]);
    await tester.pumpWidget(list(load: load));
    await tester.pumpAndSettle();
    expect(visible, hasLength(119));
    expect(visible.toSet(), hasLength(119));
    await end(tester);
    expect(calls, [0, 60, 60, 120]);
    expect(visible, hasLength(134));
    expect(visible.last, 134);
    expect(hasMore, isFalse);
  });

  testWidgets('M1 外部搜索没有第二个输入框，慢回读 150 毫秒后显示动画并保留旧行', (tester) async {
    final queries = <String>[];
    final pending = Completer<List<int>>();
    Future<List<int>> load(String query, int offset, int limit) async {
      queries.add(query);
      return query == '山川' ? pending.future : [1];
    }
    await tester.pumpWidget(list(query: '天空', load: load));
    await tester.pumpAndSettle();
    await tester.pumpWidget(list(query: '山', load: load));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pumpWidget(list(query: '山川', load: load));
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.byType(TextField), findsNothing);
    expect(queries, ['天空', '山川']);
    final animation = find.byWidgetPredicate((w) => w is CustomPaint && w.painter is CurveLoaderPainter);
    await tester.pump(const Duration(milliseconds: 149));
    expect(animation, findsNothing);
    await tester.pump(const Duration(milliseconds: 1));
    expect(animation, findsOneWidget);
    expect(visible, isEmpty);
    expect(find.text('章节1'), findsOneWidget);
    pending.complete([2]);
    await tester.pumpAndSettle();
    expect(animation, findsNothing);
    expect(visible, [2]);
  });

  testWidgets('M1 内置搜索切入无痕时停用输入法学习并保留文本', (tester) async {
    Future<List<int>> load(String query, int offset, int limit) async => [1];
    await tester.pumpWidget(list(showField: true, load: load));
    await tester.pumpAndSettle();
    final field = find.byType(TextField);
    final normal = tester.widget<TextField>(field);
    expect(normal.enableIMEPersonalizedLearning, isTrue);
    await tester.enterText(field, '星空');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpWidget(list(showField: true, load: load, incognito: true));
    await tester.pumpAndSettle();
    final private = tester.widget<TextField>(field);
    expect(private.enableIMEPersonalizedLearning, isFalse);
    expect(private.key, isNot(normal.key));
    expect(private.controller?.text, '星空');
  });
}
