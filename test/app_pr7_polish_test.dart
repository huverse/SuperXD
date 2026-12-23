import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/local/diagnostic_log.dart';
import 'package:superxd/page/developer_page.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_progress_ring.dart';
import 'package:superxd/theme/campus_search_field.dart';
import 'package:superxd/theme/campus_symbols.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/express/express_page.dart';
import 'package:superxd/toolbox/life/pangguai/pangguai_page.dart';
import 'package:superxd/toolbox/life/zhuli/zhuli_page.dart';
import 'package:superxd/toolbox/manga/manga_page.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';
import 'package:superxd/toolbox/short_video/parse_history_page.dart';
import 'package:superxd/toolbox/short_video/short_video_store.dart';
import 'package:superxd/toolbox/toolbox_page.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

class _Runtime extends ToolboxRuntime {
  _Runtime(this.read) : super(catalog: (_) => const []);
  final Future<void> Function() read;

  @override
  Future<void> initialize() => read();
}

class _Logs extends Fake implements DiagnosticLog {
  _Logs(this.read);
  final Future<void> Function() read;
  List<DiagnosticRecord> records = const [];
  final errors = Completer<List<DiagnosticErrorKind>>();

  @override
  Future<List<DiagnosticRecord>> recent({required bool errorsOnly}) async {
    await read();
    return records;
  }

  @override
  Future<List<DiagnosticErrorKind>> errorKinds() => errors.future;
}

class _History extends Fake implements ShortVideoStore {
  _History(this.read);
  final Future<void> Function() read;
  List<Map<String, Object?>> rows = const [];

  @override
  Future<List<Map<String, Object?>>> history({int limit = ShortVideoStore.historyLimit}) async {
    await read();
    return rows;
  }

  @override
  Future<void> deleteHistory(String id) async {
    rows = rows.where((row) => row['id'] != id).toList();
  }
}

Widget _app(Widget home) => MaterialApp(theme: campusTheme(), home: home);

ScrollableState _listScroll(WidgetTester tester) => tester.state<ScrollableState>(
  find.descendant(of: find.byType(ListView), matching: find.byType(Scrollable)),
);

void main() {
  test('原生菜单能解析停止与多选符号', () {
    expect(campusSymbol(CampusIcons.stop), 'stop.fill');
    expect(campusSymbol(CampusIcons.selectMultiple), 'checklist');
  });

  testWidgets('回读期间保留文字和元素，阻断指针、焦点和读屏点击，结束后恢复', (tester) async {
    final focus = FocusNode();
    addTearDown(focus.dispose);
    var taps = 0;
    Widget page(bool loading) => _app(Scaffold(
      body: CampusReloadGuard(
        loading: loading,
        child: FilledButton(focusNode: focus, onPressed: () => taps++, child: const Text('审批')),
      ),
    ));
    await tester.pumpWidget(page(false));
    final label = find.text('审批');
    final element = tester.element(label);
    focus.requestFocus();
    await tester.pump();
    expect(focus.hasFocus, isTrue);
    expect(tester.getSemantics(label), isSemantics(hasTapAction: true));
    await tester.pumpWidget(page(true));
    await tester.pump();
    expect(tester.element(label), same(element));
    expect(tester.getSemantics(label), isSemantics(label: '审批', hasTapAction: false));
    focus.requestFocus();
    await tester.pump();
    expect(focus.hasFocus, isFalse);
    await tester.tapAt(tester.getCenter(label));
    expect(taps, 0);
    await tester.pumpWidget(page(false));
    focus.requestFocus();
    await tester.pump();
    expect(focus.hasFocus, isTrue);
    tester.semantics.tap(find.semantics.byLabel('审批'));
    expect(taps, 1);
  });

  testWidgets('顶栏菜单以自身圆钮定位，刷新中保留内圈并拒绝再次刷新', (tester) async {
    Rect? anchor;
    int? selected;
    var refreshes = 0;
    Widget page(bool busy) => _app(Scaffold(
      appBar: AppBar(actions: [
        CampusMenuButton(
          label: '更多操作',
          onOpen: (context) async {
            final box = context.findRenderObject()! as RenderBox;
            anchor = box.localToGlobal(Offset.zero) & box.size;
            selected = await showCampusMenu<int>(context, items: const [
              CampusMenuItem(value: 1, label: '批量选择', icon: CampusIcons.selectMultiple),
            ]);
          },
        ),
        CampusRefreshButton(label: '刷新', busy: busy, onPressed: () => refreshes++),
      ]),
    ));
    await tester.pumpWidget(page(false));
    expect(find.byType(CampusGlassCircleButton), findsNWidgets(2));
    final menu = find.byType(CampusMenuButton);
    final rect = tester.getRect(menu);
    await tester.tap(menu);
    await tester.pumpAndSettle();
    expect(anchor, rect);
    await tester.tap(find.text('批量选择'));
    await tester.pumpAndSettle();
    expect(selected, 1);
    final refresh = find.byType(CampusRefreshButton);
    await tester.tap(refresh);
    expect(refreshes, 1);
    await tester.pumpWidget(page(true));
    expect(find.descendant(of: refresh, matching: find.byType(CampusProgressRing)), findsOneWidget);
    await tester.tapAt(tester.getCenter(refresh));
    expect(refreshes, 1);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('空搜索框保持原高与前缀，输入后清空钮有完整 48dp 触区', (tester) async {
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(_app(Scaffold(
      body: Center(child: CampusSearchField(controller: controller, hint: '搜索课程')),
    )));
    final field = find.byType(TextField);
    final empty = tester.getRect(field);
    final decoration = tester.widget<TextField>(field).decoration!;
    expect(decoration.prefixIconConstraints, const BoxConstraints(minWidth: 44, minHeight: 40));
    expect(decoration.suffixIconConstraints, decoration.prefixIconConstraints);
    expect(decoration.suffixIcon, isNull);
    expect(empty.height, 40);
    await tester.enterText(field, '课程');
    await tester.pump();
    final clear = find.byWidgetPredicate((w) => w is IconButton && w.tooltip == '清空搜索');
    final rect = tester.getRect(clear);
    expect(rect.shortestSide, greaterThanOrEqualTo(kMinInteractiveDimension));
    await tester.tapAt(rect.deflate(1).bottomCenter);
    await tester.pumpAndSettle();
    expect(controller.text, isEmpty);
    expect(clear, findsNothing);
    expect(tester.getRect(field), empty);
    await tester.pumpWidget(const SizedBox());
  });

  final pages = <String, Widget Function(_Runtime)>{
    '百宝箱': (runtime) => ToolboxPage(runtime: runtime),
    '快递': (runtime) => ExpressPage(runtime: runtime),
    '住理生活': (runtime) => ZhuliPage(runtime: runtime),
    '胖乖生活': (runtime) => PangguaiPage(runtime: runtime),
    '漫画': (runtime) => MangaPage(runtime: runtime),
    '开发者日志': (runtime) => DeveloperLogPage(logs: _Logs(runtime.read)),
    '解析历史': (runtime) => ParseHistoryPage(store: _History(runtime.read), providers: const {}),
  };
  for (final page in pages.entries) {
    testWidgets('${page.key}首错重试立即撤下旧错误与重试入口', (tester) async {
      final attempts = <Completer<void>>[];
      final runtime = _Runtime(() {
        attempts.add(Completer<void>());
        return attempts.last.future;
      });
      await tester.pumpWidget(_app(page.value(runtime)));
      expect(find.byType(CampusLoading), findsOneWidget);
      attempts.single.completeError(StateError('首次读取失败'));
      await tester.pumpAndSettle();
      final retry = find.text('重试');
      final point = tester.getCenter(retry);
      await tester.tap(retry);
      await tester.pump();
      expect(find.byType(CampusLoading), findsOneWidget);
      expect(find.byType(CampusLoadError), findsNothing);
      expect(retry, findsNothing);
      await tester.tapAt(point);
      await tester.pump();
      expect(attempts, hasLength(2));
      attempts.last.completeError(StateError('重试失败'));
      await tester.pumpAndSettle();
      expect(retry, findsOneWidget);
    });
  }

  testWidgets('解析历史删除后原位回读，旧条目不可操作，新列表保留滚动位置', (tester) async {
    final pending = Completer<void>();
    var reads = 0;
    final store = _History(() async {
      if (++reads > 1) await pending.future;
    })..rows = [
      for (var i = 0; i < 30; i++)
        {'id': 'item$i', 'title': '历史 $i', 'provider_id': '合成来源', 'kind': 'video', 'created_at': DateTime.utc(2026).millisecondsSinceEpoch},
    ];
    await tester.pumpWidget(_app(ParseHistoryPage(store: store, providers: const {})));
    await tester.pumpAndSettle();
    final scroll = _listScroll(tester);
    scroll.position.jumpTo(220);
    await tester.pumpAndSettle();
    final row = find.widgetWithText(ParseHistoryTile, '历史 5');
    final remove = find.descendant(of: row, matching: find.byTooltip('删除此条'));
    await tester.tap(remove);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '删除'));
    await tester.pumpAndSettle();
    expect(reads, 2);
    expect(find.byType(CampusLoading), findsNothing);
    expect(row, findsOneWidget);
    expect(remove.hitTestable(), findsNothing);
    expect(_listScroll(tester), same(scroll));
    expect(scroll.position.pixels, 220);
    pending.complete();
    await tester.pumpAndSettle();
    expect(row, findsNothing);
    expect(find.text('历史 6').hitTestable(), findsOneWidget);
    expect(_listScroll(tester), same(scroll));
    expect(scroll.position.pixels, 220);
  });

  testWidgets('日志同段刷新保留非零滚动位置，切到错误时先撤下全部日志', (tester) async {
    final pending = Completer<void>();
    var reads = 0;
    final time = DateTime.utc(2026);
    List<DiagnosticRecord> records(String prefix) => [
      for (var i = 0; i < 30; i++) (time: time, text: '$prefix $i'),
    ];
    final logs = _Logs(() async {
      if (++reads > 1) await pending.future;
    })..records = records('旧日志');
    await tester.pumpWidget(_app(DeveloperLogPage(logs: logs)));
    await tester.pumpAndSettle();
    final scroll = _listScroll(tester);
    scroll.position.jumpTo(220);
    await tester.pumpAndSettle();
    final refresh = find.byType(CampusRefreshButton);
    final old = find.text('旧日志 5');
    expect(old.hitTestable(), findsOneWidget);
    await tester.tap(refresh);
    await tester.pump();
    expect(reads, 2);
    expect(tester.widget<CampusRefreshButton>(refresh).busy, isTrue);
    expect(find.byType(CampusLoading), findsNothing);
    expect(old, findsOneWidget);
    expect(old.hitTestable(), findsNothing);
    expect(_listScroll(tester), same(scroll));
    expect(scroll.position.pixels, 220);
    logs.records = records('新日志');
    pending.complete();
    await tester.pumpAndSettle();
    expect(old, findsNothing);
    expect(find.text('新日志 5').hitTestable(), findsOneWidget);
    expect(_listScroll(tester), same(scroll));
    expect(scroll.position.pixels, 220);

    await tester.tap(find.text('错误'));
    await tester.pump();
    expect(find.byType(CampusLoading), findsOneWidget);
    expect(find.textContaining('新日志'), findsNothing);
    expect(find.byType(ListView), findsNothing);
    logs.errors.complete([(signature: 'sample', count: 2, last: time, text: '合成错误')]);
    await tester.pumpAndSettle();
    expect(find.text('合成错误'), findsOneWidget);
    expect(find.textContaining('新日志'), findsNothing);
  });

  testWidgets('错误日志未返回就切回全部，旧快照和迟到的错误都不提前上屏', (tester) async {
    final pending = Completer<void>();
    final time = DateTime.utc(2026);
    var reads = 0;
    final logs = _Logs(() async {
      if (++reads > 1) await pending.future;
    })..records = [(time: time, text: '切段前')];
    await tester.pumpWidget(_app(DeveloperLogPage(logs: logs)));
    await tester.pumpAndSettle();
    expect(find.text('切段前'), findsOneWidget);
    await tester.tap(find.text('错误'));
    await tester.pump();
    await tester.tap(find.text('全部'));
    await tester.pump();
    expect(reads, 2);
    expect(find.byType(CampusLoading), findsOneWidget);
    expect(find.text('切段前'), findsNothing);
    logs.errors.complete([(signature: 'sample', count: 1, last: time, text: '迟到的错误')]);
    await tester.pump();
    expect(find.byType(CampusLoading), findsOneWidget);
    expect(find.text('迟到的错误'), findsNothing);
    logs.records = [(time: time, text: '切回后')];
    pending.complete();
    await tester.pumpAndSettle();
    expect(find.text('切回后'), findsOneWidget);
  });

  testWidgets('漫画工具页没有可用快照时，重试显示加载态，成功后恢复操作', (tester) async {
    final first = Completer<String>();
    final next = Completer<String>();
    var future = first.future;
    await tester.pumpWidget(_app(StatefulBuilder(builder: (_, rebuild) => MangaToolPage<String>(
      title: '授权',
      future: future,
      retry: () => rebuild(() {
        future = next.future;
      }),
      content: (data) => TextButton(onPressed: () {}, child: Text(data)),
    ))));
    first.completeError(StateError('读取失败'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('重试'));
    await tester.pump();
    expect(find.byType(CampusLoading), findsOneWidget);
    expect(find.byType(CampusLoadError), findsNothing);
    next.complete('确认授权');
    await tester.pumpAndSettle();
    expect(find.text('确认授权').hitTestable(), findsOneWidget);
  });
}
