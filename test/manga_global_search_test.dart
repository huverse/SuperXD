import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_settings_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/endpoint_route_sheet.dart';
import 'package:superxd/toolbox/manga/manga_catalog.dart';
import 'package:superxd/toolbox/manga/manga_detail_page.dart';
import 'package:superxd/toolbox/manga/manga_global_search_page.dart';
import 'package:superxd/toolbox/manga/manga_search_progress.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';

import 'manga_ui_support.dart';
import 'toolbox_test_support.dart';

const _pinned = MangaSourceDescriptor(
  instanceId: 'a', sourceId: MihonSourceId(1), name: '已置顶书库', kind: MangaRuntimeKind.https, pinned: true,
);
const _other = MangaSourceDescriptor(
  instanceId: 'b', sourceId: MihonSourceId(2), name: '海图书库', kind: MangaRuntimeKind.https, language: 'en',
);
const _manben = MangaSourceDescriptor(
  instanceId: 'js_3', sourceId: MihonSourceId(3), name: '漫本', kind: MangaRuntimeKind.javascript,
  pluginId: 'community.zh.manben', language: 'zh',
);

typedef _Call = ({String source, String query, String? cursor});

MangaRemoteCatalogPage _page(String prefix, int count, {String? next}) => MangaRemoteCatalogPage(
  nextCursor: next,
  items: [for (var i = 0; i < count; i++) MangaRemoteMangaItem(id: '$prefix$i', title: '$prefix$i')],
);

class _Workspace extends Fake implements MangaWorkspacePort {
  _Workspace(this.sources);
  final List<MangaSourceDescriptor> sources;
  final calls = <_Call>[];
  final filtersSent = <Map<String, String>>[];
  final cancelled = <String>[];
  var writes = 0;
  var concurrency = 4;
  Future<MangaRemoteCatalogPage> Function(_Call) fetch = (call) async => _page(call.source, 1);

  @override
  Future<MangaModuleSettings> moduleSettings() async => MangaModuleSettings(globalSearchConcurrency: concurrency);

  @override
  Future<List<MangaSourceDescriptor>> allSources() async => sources;

  @override
  Future<void> touchSource(String instanceId) async {}

  @override
  Future<int> syncSourceManga(String instanceId, MangaRemoteMangaItem item, {bool favorite = true}) async => ++writes;

  @override
  Future<MangaRemoteCatalogPage> browseSource(
    String instanceId, {
    String query = '',
    String? cursor,
    Map<String, String> filters = const {},
    bool latest = false,
    bool readOnlyReplay = false,
    Future<void>? cancel,
  }) {
    final call = (source: instanceId, query: query, cursor: cursor);
    calls.add(call);
    filtersSent.add(Map.of(filters));
    if (cancel != null) unawaited(cancel.then((_) => cancelled.add(instanceId)));
    return fetch(call);
  }
}

void main() {
  Future<void> open(WidgetTester tester, _Workspace workspace, {bool private = false, double scale = 1}) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 760);
    addTearDown(tester.view.reset);
    final service = MangaService(workspace: workspace, publisher: FakePublisher())..confirmReaderMode(private);
    service.reportAccess(workspace, unlocked: true);
    addTearDown(service.dispose);
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)), child: child!,
      ),
      home: MangaGlobalSearchPage(detailBuilder: MangaDetailPage.new, runtime: MangaTestRuntime(service), service: service,
          initialQuery: 'Alpha Beta C3 Delta', searchOnOpen: false),
    ));
    await tester.pumpAndSettle();
    expect(workspace.calls, isEmpty);
  }

  Future<void> search(WidgetTester tester) async {
    await tester.tap(find.byTooltip('搜索'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
  }

  testWidgets('第二页 POST 无验证入口时保留首批和慢源，仅手动重试原组一次', (tester) async {
    final slow = Completer<MangaRemoteCatalogPage>();
    var attempts = 0;
    final workspace = _Workspace([_pinned, _other])..fetch = (call) async {
      if (call.source == 'b') return slow.future;
      if (call.cursor == null) return _page('首批', 1, next: 'second');
      if (++attempts == 1) {
        throw const MangaRemoteException('需验证', code: MangaErrorCode.challengeRequired, hasPost: true);
      }
      return _page('续页', 1);
    };
    await open(tester, workspace);
    await search(tester);
    await tester.tapWhenReady(find.text('继续加载'));
    await tester.see(find.text('重试'));
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('进行验证'), findsNothing);
    expect(find.text('线路'), findsOneWidget);
    expect(find.text('首批0'), findsOneWidget);
    expect(workspace.calls, hasLength(3));
    expect(attempts, 1);
    await tester.enterText(find.byType(TextField), '未提交');
    await tester.tapWhenReady(find.text('重试'));
    await tester.see(find.text('续页0'));
    expect(workspace.calls, hasLength(4));
    expect(workspace.calls.last, (source: 'a', query: 'Alpha Beta C3 Delta', cursor: 'second'));
    expect(workspace.calls.last, workspace.calls[2]);
    expect(workspace.filtersSent.last, workspace.filtersSent[2]);
    expect(find.text('首批0'), findsOneWidget);
    slow.complete(_page('慢源', 1));
    await tester.see(find.text('慢源0'));
    expect(attempts, 2);
  });

  testWidgets('范围固定单行，无痕关闭学习，按图源补搜，重复提交和有结果不发请求', (tester) async {
    final workspace = _Workspace([_pinned, _other, _manben])
      ..fetch = (call) async => _page(call.source, call.source == 'b' ? 0 : 1);
    await open(tester, workspace, private: true, scale: 1.3);
    final input = find.byType(TextField);
    expect(tester.widget<TextField>(input).enableIMEPersonalizedLearning, isFalse);
    final center = tester.getCenter(find.text('全部')).dy;
    for (final label in ['已置顶', '有结果', '图源 3']) {
      expect(tester.getCenter(find.text(label)).dy, closeTo(center, 1));
      expect(tester.getSize(find.widgetWithText(FilledButton, label)).height, greaterThanOrEqualTo(48));
    }
    await tester.tap(find.text('已置顶'));
    await tester.pumpAndSettle();
    await search(tester);
    await search(tester);
    await tester.showKeyboard(input);
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(workspace.calls.single, (source: 'a', query: 'Alpha Beta C3 Delta', cursor: null));
    await tester.tap(find.text('全部'));
    await tester.pumpAndSettle();
    expect(workspace.calls.map((c) => c.source), ['a', 'b', 'js_3']);
    expect(workspace.calls.last.query, 'Alpha Beta C3');
    expect(tester.widget<TextField>(input).controller!.text, 'Alpha Beta C3 Delta');
    expect(find.text('漫本仅搜前三词，结果更宽'), findsOneWidget);
    expect(find.text('3个图源 · 2个有结果'), findsOneWidget);
    expect(find.text('未找到漫画'), findsOneWidget);
    await tester.ensureVisible(find.text('有结果'));
    await tester.tap(find.text('有结果'));
    await tester.pumpAndSettle();
    expect(find.text('未找到漫画'), findsNothing);
    await tester.ensureVisible(find.text('已置顶'));
    await tester.tap(find.text('已置顶'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('全部'));
    await tester.tap(find.text('全部'));
    await tester.pumpAndSettle();
    expect(workspace.calls, hasLength(3));
    expect(tester.takeException(), isNull);
  });

  testWidgets('多选弹层保留语言与检索交集，仅此源在手动提交前不联网', (tester) async {
    final workspace = _Workspace([_pinned, _other, _manben]);
    await open(tester, workspace, private: true);
    await tester.tap(find.text('图源 3'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('清空'));
    await tester.tap(find.text('英语').first);
    await tester.pumpAndSettle();
    final field = find.byType(TextField).last;
    expect(tester.widget<TextField>(field).enableIMEPersonalizedLearning, isFalse);
    await tester.enterText(field, '书库');
    await tester.pumpAndSettle();
    expect(find.text('海图书库'), findsOneWidget);
    expect(find.text('已置顶书库'), findsNothing);
    await tester.tap(find.text('仅此源'));
    await tester.pumpAndSettle();
    expect(workspace.calls, isEmpty);
    await search(tester);
    expect(workspace.calls.single.source, 'b');
  });

  testWidgets('独立翻页先展开五本外的缓存，下一页、带词目录与返回位置沿用已提交条件', (tester) async {
    final workspace = _Workspace([_pinned])
      ..fetch = (call) async => call.cursor == null ? _page('甲', 6, next: 'opaque') : _page('乙', 1);
    await open(tester, workspace);
    await search(tester);
    expect(find.text('甲5'), findsNothing);
    await tester.enterText(find.byType(TextField), '未提交');
    final controller = tester.widget<CustomScrollView>(find.byType(CustomScrollView)).controller!;
    Future<void> showEnd() async {
      controller.jumpTo(controller.position.maxScrollExtent);
      await tester.pumpAndSettle();
    }
    await showEnd();
    await tester.tap(find.text('继续加载'));
    await tester.pumpAndSettle();
    await showEnd();
    expect(find.text('甲5'), findsOneWidget);
    expect(workspace.calls, hasLength(1));
    await tester.tap(find.text('继续加载'));
    await tester.pumpAndSettle();
    await showEnd();
    expect(workspace.calls.last, (source: 'a', query: 'Alpha Beta C3 Delta', cursor: 'opaque'));
    expect(find.text('已全部显示'), findsOneWidget);
    expect(find.text('乙0'), findsOneWidget);
    controller.jumpTo(15);
    await tester.pump();
    final saved = controller.offset;
    expect(find.bySemanticsLabel('在已置顶书库中查看全部'), findsOneWidget);
    await tester.tap(find.text('查看全部'));
    await tester.pumpAndSettle();
    expect(find.byType(MangaCatalogPage), findsOneWidget);
    expect(workspace.calls.last, (source: 'a', query: 'Alpha Beta C3 Delta', cursor: null));
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    expect(controller.offset, saved);
    expect(find.text('未提交'), findsOneWidget);
  });

  testWidgets('慢源不阻塞失败源打开线路或重试，滚动后仍可停止和继续，旧回包无效', (tester) async {
    final pending = Completer<MangaRemoteCatalogPage>();
    final workspace = _Workspace([_pinned, _other]);
    var attempts = 0;
    workspace.fetch = (call) async {
      if (call.source == 'a') {
        if (++attempts == 1) throw const MangaRemoteException('失败', code: MangaErrorCode.timeout);
        return _page('甲', 6);
      }
      if (workspace.calls.where((c) => c.source == 'b').length == 1) return pending.future;
      return _page('乙', 1);
    };
    await open(tester, workspace);
    await search(tester);
    expect(find.text('已完成 1/2'), findsOneWidget);
    expect(find.text('搜索'), findsOneWidget);
    await tester.tap(find.text('线路'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(EndpointRouteSheet), findsOneWidget);
    expect(workspace.calls, hasLength(2));
    await tester.tap(find.byTooltip('关闭'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(find.text('重试'));
    await tester.pump();
    await tester.pump();
    expect(attempts, 2);
    final progress = find.byType(MangaSearchProgress);
    final saved = tester.getRect(progress);
    final scope = tester.getRect(find.text('全部'));
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -400));
    await tester.pump();
    expect(tester.getRect(progress), saved);
    expect(tester.getRect(find.text('全部')), scope);
    await tester.tap(find.text('停止'));
    await tester.pumpAndSettle();
    expect(workspace.cancelled, ['b']);
    expect(find.text('已停止 · 完成 1/2'), findsOneWidget);
    await tester.tap(find.descendant(of: progress, matching: find.text('继续')));
    await tester.pumpAndSettle();
    expect(workspace.calls.map((c) => c.source), ['a', 'b', 'a', 'b']);
    pending.complete(_page('旧', 1));
    await tester.pumpAndSettle();
    expect(find.text('旧0'), findsNothing);
    expect(find.text('2个图源 · 2个有结果'), findsOneWidget);
  });

  testWidgets('迟到的上方组在布局阶段补偿高度，视口下方书名不跳动', (tester) async {
    final pending = Completer<MangaRemoteCatalogPage>();
    final workspace = _Workspace([_pinned, _other, _manben])
      ..fetch = (call) async => call.source == 'a' ? pending.future : _page(call.source, 5);
    await open(tester, workspace);
    await search(tester);
    final controller = tester.widget<CustomScrollView>(find.byType(CustomScrollView)).controller!;
    controller.jumpTo(250);
    await tester.pump();
    final title = find.text('b2');
    final before = tester.getTopLeft(title).dy;
    pending.complete(_page('甲', 5));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(title).dy, closeTo(before, .01));
  });

  testWidgets('单路按序派发，限流到期才能重试，第二指切换范围撤销旧书手势', (tester) async {
    final pending = Completer<MangaRemoteCatalogPage>();
    final until = DateTime.now().toUtc().add(const Duration(seconds: 30));
    final workspace = _Workspace([_pinned, _other])..concurrency = 1;
    workspace.fetch = (call) async {
      if (call.source == 'a') return pending.future;
      throw MangaRemoteException('限流', code: MangaErrorCode.rateLimited, retryAt: until);
    };
    await open(tester, workspace);
    await search(tester);
    expect(find.text('等待中'), findsOneWidget);
    expect(workspace.calls, hasLength(1));
    pending.complete(_page('甲', 1));
    await tester.pumpAndSettle();
    final retry = find.widgetWithText(OutlinedButton, '重试');
    expect(find.text('${formatCampusClock(until)} 后可重试'), findsOneWidget);
    expect(tester.widget<OutlinedButton>(retry).onPressed, isNull);
    await tester.pump(const Duration(seconds: 31));
    expect(tester.widget<OutlinedButton>(retry).onPressed, isNotNull);
    final hold = await tester.startGesture(tester.getCenter(find.text('加入书架')), pointer: 7);
    await tester.tap(find.text('图源 2'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('仅此源').last);
    await tester.pumpAndSettle();
    await hold.up();
    await tester.pumpAndSettle();
    expect(workspace.writes, 0);
  });

  test('漫本范围只对超过三词的纯字母数字查询生效', () {
    for (final query in ['one two 三 four', 'one two 3', 'a b c d!', 'https://example.org/a/b/c/d']) {
      expect(effectiveMangaSearchQuery('community.zh.manben', query), query);
    }
    expect(effectiveMangaSearchQuery('community.zh.manben', 'a b   3 d'), 'a b 3');
    expect(effectiveMangaSearchQuery('community.zh.other', 'a b   3 d'), 'a b   3 d');
    expect(const MangaAggregateSearchHit(source: _pinned, nextCursor: 'page').hasMore, isTrue);
  });
}
