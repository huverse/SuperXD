import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/gateway/anime/anime_bangumi_client.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_progress_ring.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/toolbox/cinema/anime/anime_browse_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_search_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';

import 'anime_ui_support.dart';
import 'text_fit_support.dart';

AnimeSubject _subject(int id) => AnimeSubject(
  subjectId: 'bgm:$id',
  title: '合成番剧$id',
  bangumiId: id,
  updatedAt: DateTime.utc(2026),
);

/// 高级搜索和图搜在测试层共用同一个真实 Bangumi 客户端适配。
Future<AnimeSubjectsPage> searchBangumiPage(
  AnimeBangumiClient gateway,
  AnimeBangumiSearchQuery parsed,
  int offset,
) async {
  final page = await gateway.searchSubjects(parsed, offset: offset);
  return AnimeSubjectsPage(
    items: [
      for (final hit in page)
        AnimeSubject(
          subjectId: 'bgm:${hit.id}',
          bangumiId: hit.id,
          title: hit.title,
          ratingScore: hit.score,
          updatedAt: DateTime.utc(2026),
        ),
    ],
    nextOffset: page.nextOffset,
    hasMore: page.hasMore,
  );
}

// MockClient 请求流的收尾需要实际事件循环，先等待结果再等待页面动效结束。
Future<void> awaitAnimeSearchResult(WidgetTester tester, String title) async {
  for (var i = 0; i < 250 && find.text(title).evaluate().isEmpty; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 8)));
    await tester.pump(const Duration(milliseconds: 16));
  }
  expect(find.text(title), findsOneWidget);
  await tester.pumpAndSettle();
}

class _SearchWorkspace extends FakeAnimeWorkspace implements AnimeBrowsePort {
  _SearchWorkspace(this.client);

  final AnimeBangumiClient? client;
  final history = <String>[];
  final queries = <(String, int)>[];
  final filters = <AnimeBangumiSearchQuery>[];
  final tags = <(String?, int)>[];
  final slow = Completer<AnimeSubjectsPage>();
  bool slowCancelled = false;
  int writes = 0;
  int reads = 0;
  String? opened;
  bool fail = false;

  @override
  Future<List<AnimeSearchHistoryItem>> listSearchHistory() async {
    reads++;
    return [for (final word in history) AnimeSearchHistoryItem(keyword: word, updatedAt: DateTime.utc(2026))];
  }

  @override
  Future<void> saveSearchHistory(AnimeSearchHistoryItem item) async {
    writes++;
    history.remove(item.keyword);
    history.insert(0, item.keyword);
  }

  @override
  Future<void> clearSearchHistory() async => history.clear();

  @override
  Future<void> deleteSearchHistory(String keyword) async => history.remove(keyword);

  @override
  Future<AnimeSubjectsPage> discover({
    String? tag,
    int offset = 0,
    bool refresh = false,
    bool ranked = false,
    bool userInitiated = true,
    AnimeCatalogSource? source,
    Future<void>? cancel,
  }) async {
    tags.add((tag, offset));
    return AnimeSubjectsPage(items: [_subject(offset + 1)], nextOffset: offset + 1, hasMore: offset == 0);
  }

  @override
  Future<AnimeSubjectsPage> searchSubjects(
    String query, {
    int offset = 0,
    AnimeBangumiSearchQuery? structured,
    Future<void>? cancel,
  }) async {
    queries.add((query, offset));
    final parsed = structured ?? AnimeBangumiSearchQuery.parse(query);
    filters.add(parsed);
    if (client case final gateway?) {
      return searchBangumiPage(gateway, parsed, offset);
    }
    if (fail) throw StateError('合成故障');
    if (query == '旧') {
      unawaited(cancel?.then<void>((_) => slowCancelled = true));
      return slow.future;
    }
    if (query == '分页' && offset == 0) {
      return AnimeSubjectsPage(items: [_subject(1)], nextOffset: 7, hasMore: true);
    }
    return AnimeSubjectsPage(items: [_subject(1), _subject(2)], nextOffset: offset + 2, hasMore: false);
  }
}

Future<_SearchWorkspace> _open(
  WidgetTester tester, {
  AnimeBangumiClient? client,
  String initial = '',
  String? literalTag,
  bool literalTitle = false,
  bool incognito = false,
  bool history = false,
}) async {
  final workspace = _SearchWorkspace(client);
  if (history) workspace.history.addAll([for (var i = 1; i <= 12; i++) '记录$i']);
  final service = AnimeService(workspace: workspace);
  addTearDown(service.dispose);
  if (incognito) expect(await service.setIncognito(true), isTrue);
  await animePump(tester, AnimeSearchPage(
    service: service,
    initialQuery: initial,
    literalTag: literalTag,
    literalTitle: literalTitle,
    onOpen: (context, item) => workspace.opened = item.subjectId,
  ));
  return workspace;
}

Future<void> _search(WidgetTester tester, String raw) async {
  await tester.enterText(find.byType(TextField), raw);
  await tester.testTextInput.receiveAction(TextInputAction.search);
  await tester.pump();
}

Finder _action(String name) => find.byWidgetPredicate((w) => w is CampusGlassCircleButton && w.label == name);

void _layout(WidgetTester tester) {
  expect(tester.takeException(), isNull);
  expect(scanTexts(tester).where((i) => i.kind.contains('clip')), isEmpty);
}

void main() => searchTests();

void searchTests() {
  testWidgets('可视化条件经 Bangumi 客户端生成检索请求，精确编号改查详情', (tester) async {
    final requests = <http.Request>[];
    final client = AnimeBangumiClient(client: MockClient((request) async {
      requests.add(request);
      final response = request.method == 'POST'
          ? {
              'total': 2,
              'data': [
                {'id': 42, 'name_cn': '合成晨星', 'air_weekday': 1, 'rating': {'score': 8.6}},
                {'id': 43, 'name_cn': '合成暮星', 'air_weekday': 2},
              ],
            }
          : {'id': 67, 'name': '合成星云'};
      return http.Response.bytes(utf8.encode(jsonEncode(response)), 200);
    }));
    addTearDown(client.close);
    final workspace = await _open(tester, client: client);
    await tester.enterText(
      find.byType(TextField),
      '合成 tag:校园,治愈 season:2024Q1 date:2024-01-01..2024-02-29 rank:..100 score:8..',
    );
    await tester.tap(_action('筛选条件'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('评分'));
    await tester.tap(find.text('周一'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('应用筛选'));
    await awaitAnimeSearchResult(tester, '合成晨星');
    expect(requests.single.method, 'POST');
    expect(requests.single.url.path, '/v0/search/subjects');
    expect(jsonDecode(requests.single.body), {
      'keyword': '合成',
      'sort': 'score',
      'filter': {
        'type': [2],
        'nsfw': false,
        'tag': ['校园', '治愈'],
        'air_weekday': [1],
        'air_date': ['>=2024-01-01', '<2024-04-01', '>=2024-01-01', '<=2024-02-29'],
        'rank': ['<=100'],
        'rating': ['>=8'],
      },
    });
    expect(find.text('合成晨星'), findsOneWidget);
    expect(find.text('8.6'), findsOneWidget);
    expect(find.text('合成暮星'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('bgm:42')));
    expect(workspace.opened, 'bgm:42');
    await _search(tester, 'id:67');
    await awaitAnimeSearchResult(tester, '合成星云');
    expect(requests, hasLength(2));
    expect(requests.last.method, 'GET');
    expect(requests.last.url.path, '/p1/subjects/67');
    expect(find.text('合成星云'), findsOneWidget);
    _layout(tester);
  });

  testWidgets('含指令片段的标签按字面查询和翻页，改词后恢复表达式搜索', (tester) async {
    const label = '校园,治愈 id:1';
    final workspace = await _open(tester, initial: 'tag:$label', literalTag: label);
    await tester.tap(find.text('加载更多'));
    await tester.pumpAndSettle();
    expect(workspace.tags, [(label, 0), (label, 1)]);
    expect(workspace.queries, isEmpty);
    expect(workspace.history, isEmpty);
    await _search(tester, 'id:100');
    await tester.pumpAndSettle();
    expect(workspace.queries.single, ('id:100', 0));
    expect(workspace.history, ['id:100']);
  });

  testWidgets('详情的字面标签经过筛选往返及翻页仍是同一标签', (tester) async {
    const label = '校园,治愈 id:1';
    final requests = <http.Request>[];
    final client = AnimeBangumiClient(client: MockClient((request) async {
      requests.add(request);
      return http.Response.bytes(utf8.encode(jsonEncode({
        'total': 2,
        'data': [{'id': requests.length, 'name': '合成晨星${requests.length}'}],
      })), 200);
    }));
    addTearDown(client.close);
    final workspace = await _open(tester, client: client, initial: 'tag:$label', literalTag: label);
    await tester.tap(_action('筛选条件'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('评分'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('应用筛选'));
    await awaitAnimeSearchResult(tester, '合成晨星1');
    await tester.tap(find.text('加载更多'));
    await awaitAnimeSearchResult(tester, '合成晨星2');
    await tester.tap(_action('筛选条件'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('热度'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('应用筛选'));
    await awaitAnimeSearchResult(tester, '合成晨星3');
    expect(requests.map((r) => r.url.queryParameters['offset']), ['0', '1', '0']);
    for (final request in requests) {
      expect(request.method, 'POST');
      final body = jsonDecode(request.body);
      expect(body['filter']['tag'], [label]);
      expect(body['keyword'], isEmpty);
    }
    expect(workspace.history, isEmpty);
  });

  testWidgets('邀请片名中的检索指令按字面保留，应用筛选不把片名写入表达式历史', (tester) async {
    const title = '星海 id:1 tag:校园';
    final workspace = await _open(tester, initial: title, literalTitle: true);
    await tester.tap(_action('筛选条件'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('评分'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('应用筛选'));
    await tester.pumpAndSettle();
    expect(workspace.filters.map((query) => query.sort), ['heat', 'score']);
    for (final query in workspace.filters) {
      expect(query.id, isNull);
      expect(query.tags, isEmpty);
      expect(query.keyword, title);
    }
    expect(workspace.history, isEmpty);
  });

  testWidgets('搜索表达式原样提交、打开结果并保存历史', (tester) async {
    const all = '合成 tag:日常 sort:heat season:2024Q1 date:2024-01-01..2024-02-29 rank:..100 score:8.. weekday:2,4';
    final workspace = await _open(tester);
    _layout(tester);
    await _search(tester, all);
    await tester.pumpAndSettle();
    expect(workspace.queries, [(all, 0)]);
    await tester.tap(find.byKey(const ValueKey('bgm:1')));
    expect(workspace.opened, 'bgm:1');
    await _search(tester, 'id:23');
    await tester.pumpAndSettle();
    expect(workspace.history, ['id:23', all]);
    await tester.tap(find.byTooltip('清空搜索'));
    await tester.pumpAndSettle();
    expect(find.text(all), findsOneWidget);
    _layout(tester);
  });

  testWidgets('360dp 大字号筛选排序与多个放送日，保留已有标签', (tester) async {
    final workspace = await _open(tester, initial: '合成 tag:校园 weekday:4');
    await tester.tap(_action('筛选条件'));
    await tester.pumpAndSettle();
    expect(tester.widget<CampusGlassChip>(find.widgetWithText(CampusGlassChip, '周四')).selected, isTrue);
    await tester.tap(find.text('周一'));
    await tester.tap(find.text('评分'));
    await tester.pumpAndSettle();
    _layout(tester);
    await tester.tap(find.text('应用筛选'));
    await tester.pumpAndSettle();
    expect(workspace.queries.last.$1, '合成 tag:校园 sort:score weekday:1,4');
    expect(find.text('合成番剧1'), findsOneWidget);
    _layout(tester);
  });

  testWidgets('筛选弹层快捷条件可叠加，重置时保留番名', (tester) async {
    final workspace = await _open(tester, initial: '合成 tag:校园');
    await tester.tap(_action('筛选条件'));
    await tester.pumpAndSettle();
    for (final preset in ['8 分以上', '前 100 名']) {
      final choice = find.text(preset);
      await tester.ensureVisible(choice);
      await tester.pumpAndSettle();
      await tester.tap(choice);
      await tester.pumpAndSettle();
    }
    await tester.ensureVisible(find.text('Bangumi 编号'));
    await tester.pumpAndSettle();
    _layout(tester);
    await tester.tap(find.text('应用筛选'));
    await tester.pumpAndSettle();
    expect(workspace.queries.last.$1, '合成 tag:校园 rank:..100 score:8..');
    await tester.tap(_action('筛选条件'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('重置'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('应用筛选'));
    await tester.pumpAndSettle();
    expect(workspace.queries.last.$1, '合成');
  });

  testWidgets('最近搜索只展示十条，点击词条重搜后置顶', (tester) async {
    final workspace = await _open(tester, history: true);
    expect(find.text('记录10'), findsOneWidget);
    expect(find.text('记录11'), findsNothing);
    await tester.tap(find.text('记录2'));
    await tester.pumpAndSettle();
    expect(workspace.queries.single, ('记录2', 0));
    expect(workspace.history.first, '记录2');
  });

  testWidgets('单删搜索记录经确认，保留其他记录并补入下一条', (tester) async {
    final workspace = await _open(tester, history: true);
    for (final action in ['取消', '删除']) {
      await tester.tap(_action('管理搜索历史'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('删除单条记录'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('删除这条搜索记录').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text(action));
      await tester.pumpAndSettle();
      expect(workspace.history.contains('记录1'), action == '取消');
    }
    expect(find.text('记录11'), findsOneWidget);
    expect(find.text('记录1'), findsNothing);
    expect(workspace.history, [for (var i = 2; i <= 12; i++) '记录$i']);
  });

  testWidgets('清空搜索必须确认，取消保留原搜索词', (tester) async {
    final workspace = await _open(tester, history: true);
    for (final action in ['取消', '清空']) {
      await tester.tap(_action('管理搜索历史'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('清空搜索历史'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(action));
      await tester.pumpAndSettle();
      expect(workspace.history.isEmpty, action == '清空');
    }
    expect(find.text('最近搜索'), findsNothing);
  });

  testWidgets('无痕搜索不读写历史，图搜回填词也不写', (tester) async {
    final workspace = await _open(tester, history: true, incognito: true, initial: '合成');
    expect(find.text('合成番剧1'), findsOneWidget);
    await _search(tester, '星');
    await tester.pumpAndSettle();
    expect(workspace.reads, 0);
    expect(workspace.writes, 0);
  });

  testWidgets('翻页沿用原始游标，合并同一条目且不重复写历史', (tester) async {
    final workspace = await _open(tester, initial: '分页');
    await tester.tap(find.text('加载更多'));
    await tester.pumpAndSettle();
    expect(workspace.queries, [('分页', 0), ('分页', 7)]);
    expect(find.text('合成番剧1'), findsOneWidget);
    expect(find.text('合成番剧2'), findsOneWidget);
    expect(find.text('加载更多'), findsNothing);
    expect(workspace.writes, 1);
  });

  testWidgets('慢查询原地提示，过期响应不覆盖新词也不补写旧记录', (tester) async {
    final workspace = await _open(tester);
    await _search(tester, '旧');
    expect(find.byType(CampusProgressRing), findsOneWidget);
    await _search(tester, '新');
    expect(workspace.slowCancelled, isTrue);
    workspace.slow.complete(AnimeSubjectsPage(items: [_subject(99)], nextOffset: 1, hasMore: false));
    await tester.pumpAndSettle();
    expect(find.text('合成番剧99'), findsNothing);
    expect(find.text('合成番剧2'), findsOneWidget);
    expect(workspace.history, ['新']);
  });

  testWidgets('退出动画开始即取消搜索，迟到结果不写入历史', (tester) async {
    final workspace = _SearchWorkspace(null);
    final service = AnimeService(workspace: workspace);
    addTearDown(service.dispose);
    await animePump(tester, const Scaffold());
    final route = CampusPageRoute<void>(
      name: 'AnimeSearchPage',
      builder: (_) => AnimeSearchPage(service: service, onOpen: (_, _) {}),
    );
    unawaited(service.pushPage(tester.element(find.byType(Scaffold)), route));
    await tester.pumpAndSettle();
    await _search(tester, '旧');
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(find.byType(AnimeSearchPage, skipOffstage: false), findsOneWidget);
    workspace.slow.complete(AnimeSubjectsPage(items: [_subject(99)], nextOffset: 1, hasMore: false));
    await tester.pump();
    expect(workspace.history, isEmpty);
    expect(workspace.slowCancelled, isTrue);
    await tester.pumpAndSettle();
    expect(workspace.writes, 0);
  });

  testWidgets('检索条件无效和网络失败分开提示，手动重试可恢复', (tester) async {
    final workspace = await _open(tester, initial: 'score:10..5');
    expect(find.text('请检查检索条件和区间格式'), findsOneWidget);
    workspace.fail = true;
    await _search(tester, '合成');
    await tester.pumpAndSettle();
    expect(find.text('搜索失败，请稍后重试'), findsOneWidget);
    expect(workspace.writes, 0);
    workspace.fail = false;
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('合成番剧2'), findsOneWidget);
    expect(workspace.writes, 1);
  });
}
