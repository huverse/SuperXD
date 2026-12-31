import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/gateway/anime/anime_bangumi_client.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/toolbox/cinema/anime/anime_browse_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_routes.dart';
import 'package:superxd/toolbox/cinema/anime/anime_search_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_ui_kit.dart';
import 'package:superxd/toolbox/cinema/anime/anime_poster_card.dart';
import 'package:superxd/toolbox/cinema/anime/anime_image_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_image_search_page.dart';

import 'anime_ui_support.dart';
import 'text_fit_support.dart';

AnimeSubject _subject(int id) =>
    AnimeSubject(subjectId: 'bgm:$id', title: '合成番剧$id', bangumiId: id, updatedAt: DateTime.utc(2026));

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

class _SearchWorkspace extends FakeAnimeWorkspace implements AnimeBrowsePort, AnimeImagePort {
  _SearchWorkspace(this.client);

  final AnimeBangumiClient? client;
  final history = <String>[];
  final queries = <(String, int)>[];
  final filters = <AnimeBangumiSearchQuery>[];
  final refreshes = <bool>[];
  final tags = <(String?, int)>[];
  final tagSources = <AnimeCatalogSource?>[];
  final localOffsets = <int>[];
  Completer<AnimeSubjectsPage>? append;
  bool appendCancelled = false;
  bool failSettings = false;
  final slow = Completer<AnimeSubjectsPage>();
  bool slowCancelled = false;
  int writes = 0;
  int reads = 0;
  String? opened;
  bool fail = false;
  @override
  bool autoBrowseAllowed = true;
  final local = <String>[];
  AnimeFollowRecord? saved;

  @override
  Future<void> saveSettings(AnimeSettings settings) async {
    if (failSettings) throw StateError('合成写入失败');
    await super.saveSettings(settings);
  }

  @override
  Future<void> saveFollow(AnimeFollowRecord record) async => saved = record;
  @override
  Future<AnimeFollowRecord?> loadFollow(String subjectId) async => saved;

  @override
  Future<List<AnimeFollowRecord>> listFollows([AnimeFollowQuery query = const AnimeFollowQuery()]) async {
    local.add(query.keyword);
    localOffsets.add(query.offset);
    if (query.keyword == '本机分页') {
      return [
        for (var id = query.offset + 1; id <= 22 && id <= query.offset + query.limit; id++)
          AnimeFollowRecord(
            subjectId: 'bgm:$id',
            status: AnimeFollowStatus.wish,
            updatedAt: DateTime.utc(2026),
            subject: _subject(id),
          ),
      ];
    }
    if (query.keyword != '本机') return [];
    return [
      AnimeFollowRecord(
        subjectId: 'bgm:17',
        status: AnimeFollowStatus.wish,
        updatedAt: DateTime.utc(2026),
        subject: _subject(17),
      ),
    ];
  }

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
    tagSources.add(source);
    return AnimeSubjectsPage(
      items: [_subject(offset + 1)],
      nextOffset: offset + 1,
      hasMore: offset == 0,
      source: AnimeCatalogSource.api,
    );
  }

  @override
  Future<AnimeSubjectsPage> searchSubjects(
    String query, {
    int offset = 0,
    bool refresh = false,
    AnimeBangumiSearchQuery? structured,
    Future<void>? cancel,
  }) async {
    queries.add((query, offset));
    refreshes.add(refresh);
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
    if (parsed.keyword == '长列表') {
      if (offset == 0) {
        return AnimeSubjectsPage(items: List.generate(48, (i) => _subject(i + 1)), nextOffset: 60, hasMore: true);
      }
      if (append case final pending?) {
        unawaited(cancel?.then<void>((_) => appendCancelled = true));
        return pending.future;
      }
      return AnimeSubjectsPage(items: [_subject(48), _subject(61)], nextOffset: 62, hasMore: false);
    }
    if (query == '过滤') {
      return AnimeSubjectsPage(items: offset < 60 ? [] : [_subject(61)], nextOffset: offset + 20, hasMore: offset < 60);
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
  bool offline = false,
  double width = 360,
  double scale = 1.3,
}) async {
  final workspace = _SearchWorkspace(client)..autoBrowseAllowed = !offline;
  if (history) workspace.history.addAll([for (var i = 1; i <= 13; i++) '记录$i']);
  final service = AnimeService(workspace: workspace);
  addTearDown(service.dispose);
  if (incognito) expect(await service.setIncognito(true), isTrue);
  await animePump(
    tester,
    AnimeSearchPage(
      service: service,
      initialQuery: initial,
      literalTag: literalTag,
      literalTitle: literalTitle,
      onOpen: (context, item) => workspace.opened = item.subjectId,
    ),
    width: width,
    scale: scale,
  );
  return workspace;
}

Future<void> _search(WidgetTester tester, String raw) async {
  await tester.enterText(find.byType(TextField), raw);
  await tester.testTextInput.receiveAction(TextInputAction.search);
  await tester.pump();
}

ScrollPosition _position(WidgetTester tester) =>
    tester.widget<CustomScrollView>(find.byType(CustomScrollView)).controller!.position;

Future<void> _tap(WidgetTester tester, Finder target) async {
  await Scrollable.ensureVisible(tester.element(target), alignment: .5);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Future<void> _filters(WidgetTester tester) async {
  final trigger = find.byTooltip('筛选条件');
  await _tap(tester, trigger.evaluate().isNotEmpty ? trigger : find.text('按条件查找'));
  expect(find.byType(AnimeSearchFiltersSheet), findsOneWidget);
}

Future<void> _sort(WidgetTester tester, String choice) async {
  await _tap(tester, find.byType(CampusMenuField<String>));
  await _tap(tester, find.text(choice).last);
}

void _layout(WidgetTester tester, {Set<String> ellipsizedPills = const {}}) {
  expect(tester.takeException(), isNull);
  expect(
    scanTexts(tester).where((i) => i.kind.contains('clip') || (i.kind == 'truncate' && !ellipsizedPills.contains(i.text))),
    isEmpty,
  );
}

void main() => searchTests();

void searchTests() {
  testWidgets('添加或修改关键词保留筛选，重复条件采用胶囊值，清空后恢复普通检索', (tester) async {
    final workspace = await _open(tester, initial: 'tag:校园 score:8..');
    expect(find.text('添加关键词'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '合成');
    await tester.pumpAndSettle();
    expect(find.byTooltip('移除校园'), findsOneWidget);
    expect(find.byTooltip('移除评分 ≥ 8'), findsOneWidget);
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(workspace.queries.last, ('合成 tag:校园 score:8..', 0));
    await _search(tester, '银河 score:5..');
    await tester.pumpAndSettle();
    expect(workspace.filters.last.keyword, '银河');
    expect(workspace.filters.last.score, ['>=8']);
    expect(workspace.filters.last.tags, ['校园']);
    expect(find.text('相同条件已改用点选的值'), findsOneWidget);
    await _tap(tester, find.byTooltip('清空搜索'));
    await _search(tester, '清晨');
    await tester.pumpAndSettle();
    expect(workspace.queries.last, ('清晨', 0));
    expect(workspace.history.first, '清晨');
  });

  testWidgets('字面标签内的表达式片段在添加关键词后依旧只算一个标签', (tester) async {
    const tag = '奇幻 id:1,治愈';
    final workspace = await _open(tester, initial: 'tag:$tag', literalTag: tag);
    await _search(tester, '银河');
    await tester.pumpAndSettle();
    expect(workspace.filters.single.keyword, '银河');
    expect(workspace.filters.single.tags, [tag]);
    expect(workspace.filters.single.id, isNull);
    expect(workspace.history, isEmpty);
  });

  testWidgets('搜索、条件与空态在窄屏大字号与宽屏下换行', (tester) async {
    for (final (width, scale) in [
      (320.0, 1.3),
      (360.0, 2.0),
      (390.0, 1.0),
      (411.0, 1.3),
      (600.0, 1.3),
      (720.0, 1.0),
      (900.0, 1.3),
    ]) {
      final workspace = await _open(tester, width: width, scale: scale, history: true);
      _layout(tester);
      await _filters(tester);
      _layout(tester);
      await _tap(tester, find.text('前 500'));
      _layout(tester);
      await _tap(tester, find.text('使用搜索表达式'));
      _layout(tester);
      await tester.tap(find.text('查找番剧'));
      await tester.pumpAndSettle();
      expect(workspace.filters.single.rank, ['>=1', '<=500']);
      _layout(tester);
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  testWidgets('顶栏保留返回和图搜入口，输入框独立取焦，标签走字面查询', (tester) async {
    final workspace = await _open(tester, width: 320, scale: 1.0);
    expect(find.text('搜索番剧'), findsOneWidget);
    expect(find.text('番名、别名或标签'), findsNothing);
    expect(find.textContaining('tag:'), findsNothing);
    final field = find.byType(TextField);
    final image = find.byTooltip('以图搜番');
    final bar = find.byType(CampusModuleBar);
    expect(tester.widget<CampusModuleBar>(bar).search, isNull);
    expect(find.descendant(of: bar, matching: field), findsOneWidget);
    expect(find.descendant(of: bar, matching: image), findsOneWidget);
    expect(find.byTooltip('返回'), findsOneWidget);
    expect(tester.widget<TextField>(field).focusNode!.hasFocus, isTrue);
    expect(tester.getSize(field), const Size(200, 48));
    expect(tester.getSize(image), const Size.square(48));
    expect(tester.getRect(field).right, lessThanOrEqualTo(tester.getRect(image).left));
    await tester.tap(image);
    await tester.pumpAndSettle();
    expect(find.byType(AnimeImageSearchPage), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await _tap(tester, find.text(kAnimeSuggestedTags.first));
    expect(workspace.tags, [(kAnimeSuggestedTags.first, 0), (kAnimeSuggestedTags.first, 1)]);
    expect(workspace.history, isEmpty);
    _layout(tester);
  });

  testWidgets('iOS 推入后输入框横拖不退出，正文侧滑取消保留检索，过半退出才撤回请求', (tester) async {
    final workspace = _SearchWorkspace(null);
    final service = AnimeService(workspace: workspace);
    addTearDown(service.dispose);
    await animePump(tester, const Scaffold());
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    unawaited(AnimeRoutes.search(tester.element(find.byType(Scaffold)), service));
    await tester.pumpAndSettle();
    final page = find.byType(AnimeSearchPage);
    final field = find.byType(TextField);
    expect(tester.getSize(field).width, 240);
    await tester.enterText(field, '星河渡口与那些藏在月光下无人知晓的来信');
    await tester.pumpAndSettle();
    final edit = tester.getCenter(find.byType(EditableText));
    final drag = await tester.startGesture(edit);
    await drag.moveBy(const Offset(50, 0));
    await tester.pump();
    expect(navigator.userGestureInProgress, isFalse);
    expect(tester.getTopLeft(page).dx, 0);
    await drag.up();
    await tester.pumpAndSettle();
    await _search(tester, '旧');
    await tester.pump(const Duration(milliseconds: 240));
    const origin = Offset(90, 350);
    final back = await tester.startGesture(origin);
    await back.moveBy(const Offset(90, 0));
    await tester.pump();
    expect(navigator.userGestureInProgress, isTrue);
    expect(tester.getTopLeft(page).dx, closeTo(90, 1));
    await back.moveBy(const Offset(-20, 0));
    await tester.pump();
    await back.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    expect(tester.getTopLeft(page).dx, 0);
    expect(navigator.userGestureInProgress, isFalse);
    expect(workspace.slowCancelled, isFalse);
    await tester.timedDragFrom(origin, const Offset(216, 0), const Duration(seconds: 2));
    await tester.pump();
    expect(workspace.slowCancelled, isTrue);
    workspace.slow.complete(AnimeSubjectsPage(items: [_subject(99)], nextOffset: 1, hasMore: false));
    await tester.pumpAndSettle();
    expect(page, findsNothing);
    expect(workspace.history, isEmpty);
    expect(navigator.userGestureInProgress, isFalse);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('窄屏长标签只省略显示，读屏保留原文且移除按钮不挤出屏幕', (tester) async {
    const label = '校园里的夏夜和伙伴们一起等待星轨划过长空的故事';
    final workspace = await _open(tester, width: 320, initial: 'tag:$label', literalTag: label);
    final text = tester.widget<Text>(find.text(label));
    expect(text.maxLines, 1);
    expect(text.overflow, TextOverflow.ellipsis);
    expect(text.semanticsLabel, label);
    final remove = find.byTooltip('移除$label');
    expect(tester.getSize(remove), const Size.square(48));
    expect(tester.getRect(remove).right, lessThanOrEqualTo(320));
    expect(tester.getRect(remove).overlaps(tester.getRect(find.text(label))), isFalse);
    expect(workspace.tags, [(label, 0), (label, 1)]);
    _layout(tester, ellipsizedPills: {label});
    await tester.tap(remove);
    await tester.pumpAndSettle();
    expect(find.text(label), findsNothing);
    expect(workspace.history, isEmpty);
  });

  testWidgets('改海报密度只排版，长按加入想看，移除条件立即重搜', (tester) async {
    final workspace = await _open(tester, width: 900, initial: '光 tag:校园,日常 score:8..');
    expect(tester.widget<TextField>(find.byType(TextField)).focusNode!.hasFocus, isFalse);
    await _tap(tester, find.byTooltip('移除校园'));
    expect(workspace.filters.last.tags, ['日常']);
    expect(workspace.filters.last.score, ['>=8']);
    expect(workspace.filters.last.keyword, '光');
    for (final (label, density) in [
      ('宽松', AnimePosterDensity.comfortable),
      ('纯封面', AnimePosterDensity.cover),
      ('标准', AnimePosterDensity.grid),
    ]) {
      await _tap(tester, find.byTooltip('海报版式'));
      await _tap(tester, find.text(label));
      expect(tester.widget<AnimePosterGrid>(find.byType(AnimePosterGrid)).density, density);
      final settings = await workspace.loadSettings();
      expect(settings.readDefault(AnimeDefault.discoverDensity), density.index);
      expect(settings.followLayout, AnimeFollowLayout.grid);
      _layout(tester);
    }
    expect(workspace.queries, hasLength(2));
    await tester.longPress(find.byKey(const ValueKey('bgm:1')));
    await tester.pumpAndSettle();
    expect(find.text('复制番名'), findsOneWidget);
    await _tap(tester, find.text('加入想看'));
    expect(workspace.saved?.status, AnimeFollowStatus.wish);
    expect(workspace.saved?.subjectId, 'bgm:1');
  });

  testWidgets('搜索沿用推荐版式，保存失败保持原位置，成功后仍可见原首项', (tester) async {
    final workspace = _SearchWorkspace(null);
    final service = AnimeService(workspace: workspace);
    addTearDown(service.dispose);
    expect(await service.setDiscoverDensity(AnimePosterDensity.comfortable), isTrue);
    await animePump(tester, AnimeSearchPage(service: service, initialQuery: '长列表', onOpen: (_, _) {}));
    final grid = find.byType(AnimePosterGrid);
    expect(tester.widget<AnimePosterGrid>(grid).density, AnimePosterDensity.comfortable);
    final before = AnimePosterDensity.comfortable.gridDelegate(tester.element(grid), 360);
    final position = _position(tester);
    final offset = 3 * (before.mainAxisExtent! + before.mainAxisSpacing) + 5;
    position.jumpTo(offset);
    await tester.pumpAndSettle();
    final first = find.byKey(const ValueKey('bgm:7'));
    expect(first.hitTestable(), findsOneWidget);
    final layout = find.byTooltip('海报版式');
    workspace.failSettings = true;
    await tester.tap(layout);
    await tester.pumpAndSettle();
    await _tap(tester, find.text('标准'));
    expect(find.text('保存海报版式失败'), findsOneWidget);
    expect(_position(tester).pixels, offset);
    expect(service.discoverDensity, AnimePosterDensity.comfortable);
    workspace.failSettings = false;
    await tester.tap(layout);
    await tester.pumpAndSettle();
    await _tap(tester, find.text('标准'));
    expect(tester.widget<AnimePosterGrid>(grid).density, AnimePosterDensity.grid);
    expect(service.discoverDensity, AnimePosterDensity.grid);
    expect(first.hitTestable(), findsOneWidget);
    expect(workspace.queries, [('长列表', 0)]);
  });

  testWidgets('目录不可用时先查追番和历史，网络失败可以改搜本机', (tester) async {
    final workspace = await _open(tester, initial: '本机', offline: true);
    expect(workspace.local, ['本机']);
    expect(workspace.queries, isEmpty);
    expect(find.text('合成番剧17'), findsOneWidget);
    expect(find.text('仅搜索本机追番和历史'), findsOneWidget);
    await _tap(tester, find.text('联网搜索'));
    expect(workspace.queries, [('本机', 0)]);
    await _search(tester, '星河');
    await tester.pumpAndSettle();
    expect(workspace.queries, hasLength(1));
    await _search(tester, '本机');
    await tester.pumpAndSettle();
    workspace.fail = true;
    await _tap(tester, find.text('联网搜索'));
    await _tap(tester, find.text('搜本机记录'));
    expect(workspace.queries, hasLength(2));
    expect(find.text('合成番剧17'), findsOneWidget);
    _layout(tester);
  });

  testWidgets('空态不泄露无痕历史，按编号打开独立于关键词', (tester) async {
    final workspace = await _open(tester, incognito: true, history: true);
    expect(find.text('无痕中，不记录搜索'), findsOneWidget);
    expect(find.text('记录1'), findsNothing);
    await tester.enterText(find.byType(TextField), '合成');
    await _filters(tester);
    expect(find.textContaining('season:'), findsNothing);
    await _tap(tester, find.text('按番剧编号打开'));
    await tester.enterText(find.byType(TextField).last, 'a1');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(workspace.queries.single, ('id:1', 0));
    expect(workspace.opened, 'bgm:1');
    expect(workspace.history, hasLength(13));
  });

  testWidgets('可视筛选优先于同类表达式，未改的复合条件保留', (tester) async {
    final workspace = await _open(tester, width: 320, initial: '合成 season:2023Q4 rank:..500');
    await _filters(tester);
    final quarter = find.byType(CampusMenuField<int>).last;
    await _tap(tester, quarter);
    await _tap(tester, find.text('春'));
    await _tap(tester, find.text('前 100'));
    await _tap(tester, find.text('使用搜索表达式'));
    expect(find.textContaining('season:'), findsWidgets);
    await tester.enterText(find.byType(TextField).last, '合成 tag:奇幻 rank:..500 season:2023Q4');
    await tester.tap(find.text('查找番剧'));
    await tester.pumpAndSettle();
    expect(workspace.filters.last.rank, ['>=1', '<=100']);
    expect(workspace.filters.last.tags, ['奇幻']);
    expect(workspace.filters.last.airDate, ['>=2023-04-01', '<2023-07-01']);
    expect(find.text('相同条件已改用点选的值'), findsOneWidget);
    _layout(tester);
  });

  testWidgets('可视化条件经 Bangumi 客户端生成检索请求，精确编号改查详情', (tester) async {
    final requests = <http.Request>[];
    final client = AnimeBangumiClient(
      client: MockClient((request) async {
        requests.add(request);
        final response = request.method == 'POST'
            ? {
                'total': 2,
                'data': [
                  {
                    'id': 42,
                    'name_cn': '合成晨星',
                    'air_weekday': 1,
                    'rating': {'score': 8.6},
                  },
                  {'id': 43, 'name_cn': '合成暮星', 'air_weekday': 2},
                ],
              }
            : {'id': 67, 'name': '合成星云'};
        return http.Response.bytes(utf8.encode(jsonEncode(response)), 200);
      }),
    );
    addTearDown(client.close);
    final workspace = await _open(tester, client: client);
    await tester.enterText(
      find.byType(TextField),
      '合成 tag:校园,治愈 season:2024Q1 date:2024-01-01..2024-02-29 rank:..100 score:8..',
    );
    await _filters(tester);
    await _sort(tester, '评分');
    await _tap(tester, find.widgetWithText(CampusGlassChip, '周一'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('查找番剧'));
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
    expect(find.text('加载更多'), findsNothing);
    expect(workspace.tags, [(label, 0), (label, 1)]);
    expect(workspace.tagSources, [null, AnimeCatalogSource.api]);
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
    final client = AnimeBangumiClient(
      client: MockClient((request) async {
        requests.add(request);
        return http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'total': requests.length <= 2 ? 2 : 1,
              'data': [
                {'id': requests.length, 'name': '合成晨星${requests.length}'},
              ],
            }),
          ),
          200,
        );
      }),
    );
    addTearDown(client.close);
    final workspace = await _open(tester, client: client, initial: 'tag:$label', literalTag: label);
    await _filters(tester);
    await _sort(tester, '评分');
    await tester.pumpAndSettle();
    await tester.tap(find.text('查找番剧'));
    await awaitAnimeSearchResult(tester, '合成晨星2');
    expect(find.text('合成晨星1'), findsOneWidget);
    expect(find.text('加载更多'), findsNothing);
    await _filters(tester);
    await _sort(tester, '热度');
    await tester.pumpAndSettle();
    await tester.tap(find.text('查找番剧'));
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
    await _filters(tester);
    await _sort(tester, '评分');
    await tester.pumpAndSettle();
    await tester.tap(find.text('查找番剧'));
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
    final pill = tester.widget<Text>(find.text(all));
    expect(pill.maxLines, 1);
    expect(pill.overflow, TextOverflow.ellipsis);
    expect(pill.semanticsLabel, all);
    expect(tester.getSize(find.text(all)).width, lessThanOrEqualTo(360 - 32));
    _layout(tester, ellipsizedPills: {all});
    await _tap(tester, find.text(all));
    expect(workspace.queries.last, (all, 0));
  });

  testWidgets('360dp 大字号筛选排序与多个放送日，保留已有标签', (tester) async {
    final workspace = await _open(tester, initial: '合成 tag:校园 weekday:4');
    await _filters(tester);
    expect(tester.widget<CampusGlassChip>(find.widgetWithText(CampusGlassChip, '周四')).selected, isTrue);
    await _tap(tester, find.widgetWithText(CampusGlassChip, '周一'));
    await _sort(tester, '评分');
    await tester.pumpAndSettle();
    _layout(tester);
    await tester.tap(find.text('查找番剧'));
    await tester.pumpAndSettle();
    expect(workspace.queries.last.$1, '合成 tag:校园 sort:score weekday:1,4');
    expect(find.text('合成番剧1'), findsOneWidget);
    _layout(tester);
  });

  testWidgets('筛选弹层快捷条件可叠加，重置时保留番名', (tester) async {
    final workspace = await _open(tester, initial: '合成 tag:校园');
    await _filters(tester);
    final slider = find.byType(CampusSlider);
    await Scrollable.ensureVisible(tester.element(slider), alignment: .5);
    await tester.pumpAndSettle();
    tester.widget<CampusSlider>(slider).onChanged!(.8);
    await tester.pumpAndSettle();
    expect(find.text('不低于 8.0'), findsOneWidget);
    await _tap(tester, find.text('前 100'));
    await tester.ensureVisible(find.text('按番剧编号打开'));
    await tester.pumpAndSettle();
    _layout(tester);
    await tester.tap(find.text('查找番剧'));
    await tester.pumpAndSettle();
    expect(workspace.queries.last.$1, '合成 tag:校园 rank:1..100 score:8.0..');
    await _filters(tester);
    await tester.tap(find.text('重置'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('查找番剧'));
    await tester.pumpAndSettle();
    expect(workspace.queries.last.$1, '合成');
  });

  testWidgets('最近搜索只展示十二条，点击词条重搜后置顶', (tester) async {
    final workspace = await _open(tester, history: true);
    expect(find.text('记录12'), findsOneWidget);
    expect(find.text('记录13'), findsNothing);
    await tester.tap(find.text('记录2'));
    await tester.pumpAndSettle();
    expect(workspace.queries.single, ('记录2', 0));
    expect(workspace.history.first, '记录2');
  });

  testWidgets('管理态才显示删除，独立 48dp 触区单删后补入下一条', (tester) async {
    final workspace = await _open(tester, history: true);
    final remove = find.byTooltip('删除搜索记录「记录1」');
    expect(remove, findsNothing);
    await _tap(tester, find.text('管理'));
    expect(find.text('完成'), findsOneWidget);
    expect(tester.getSize(remove), const Size.square(48));
    expect(tester.getRect(remove).overlaps(tester.getRect(find.text('记录1'))), isFalse);
    await tester.tap(remove);
    await tester.pumpAndSettle();
    expect(find.text('记录13'), findsOneWidget);
    expect(find.text('记录1'), findsNothing);
    expect(workspace.history, [for (var i = 2; i <= 13; i++) '记录$i']);
    expect(workspace.queries, isEmpty);
    await _tap(tester, find.text('完成'));
    expect(find.byTooltip('删除搜索记录「记录2」'), findsNothing);
  });

  testWidgets('清空搜索必须确认，取消保留原搜索词', (tester) async {
    final workspace = await _open(tester, history: true);
    final clear = find.byTooltip('清空搜索历史');
    expect(clear, findsNothing);
    await _tap(tester, find.text('管理'));
    for (final action in ['取消', '清空']) {
      await tester.tap(clear);
      await tester.pumpAndSettle();
      await tester.tap(find.text(action).last);
      await tester.pumpAndSettle();
      expect(workspace.history.isEmpty, action == '清空');
    }
    expect(find.text('最近搜索'), findsNothing);
  });

  testWidgets('删除最近搜索后重新提交相同词仍然写入历史', (tester) async {
    final workspace = await _open(tester, initial: '新词');
    await _tap(tester, find.byTooltip('清空搜索'));
    await _tap(tester, find.text('管理'));
    await _tap(tester, find.byTooltip('删除搜索记录「新词」'));
    expect(workspace.history, isEmpty);
    await _search(tester, '新词');
    await tester.pumpAndSettle();
    expect(workspace.history, ['新词']);
    expect(workspace.writes, 2);
  });

  testWidgets('无痕搜索不读写历史，图搜回填词也不写', (tester) async {
    final workspace = await _open(tester, history: true, incognito: true, initial: '合成');
    expect(tester.widget<TextField>(find.byType(TextField)).enableIMEPersonalizedLearning, isFalse);
    expect(find.text('合成番剧1'), findsOneWidget);
    await _search(tester, '星');
    await tester.pumpAndSettle();
    expect(workspace.reads, 0);
    expect(workspace.writes, 0);
  });

  testWidgets('翻页沿用原始游标，合并同一条目且不重复写历史', (tester) async {
    final workspace = await _open(tester, initial: '分页');
    expect(workspace.queries, [('分页', 0), ('分页', 7)]);
    expect(find.text('2部'), findsOneWidget);
    expect(find.text('合成番剧1'), findsOneWidget);
    expect(find.text('合成番剧2'), findsOneWidget);
    expect(find.text('加载更多'), findsNothing);
    expect(workspace.writes, 1);
  });

  testWidgets('自动翻页以 1.5 屏为界，在途互斥，失败只在页尾重试原始偏移', (tester) async {
    const query = '长列表 tag:治愈 sort:score';
    final workspace = await _open(tester, initial: query);
    final pending = workspace.append = Completer<AnimeSubjectsPage>();
    final position = _position(tester);
    final threshold = position.maxScrollExtent - position.viewportDimension * 1.5;
    expect(threshold, greaterThan(2));
    position.jumpTo(threshold - 2);
    await tester.pump();
    expect(workspace.queries, [(query, 0)]);
    position.jumpTo(threshold + 2);
    position.jumpTo(threshold + 4);
    position.jumpTo(position.maxScrollExtent);
    await tester.pump();
    expect(workspace.queries, [(query, 0), (query, 60)]);
    pending.completeError(StateError('合成追加失败'));
    await tester.pumpAndSettle();
    workspace.append = null;
    position.jumpTo(position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(find.byType(AnimeErrorCard), findsNothing);
    expect(find.byKey(const ValueKey('bgm:48')), findsOneWidget);
    expect(workspace.queries, hasLength(2));
    await _tap(tester, find.text('加载失败，点按重试'));
    expect(workspace.queries, [(query, 0), (query, 60), (query, 60)]);
    expect(workspace.refreshes, [false, false, true]);
    expect(workspace.filters.every((f) => f.tags.single == '治愈' && f.sort == 'score'), isTrue);
    final results = tester.widget<AnimePosterGrid>(find.byType(AnimePosterGrid)).subjects;
    expect(results, hasLength(49));
    expect(results.last.subjectId, 'bgm:61');
    expect(workspace.writes, 1);
  });

  testWidgets('连续过滤空页仅主动补一页，上拖继续沿用原始游标', (tester) async {
    final workspace = await _open(tester, initial: '过滤');
    expect(workspace.queries, [('过滤', 0), ('过滤', 20)]);
    expect(find.text('加载更多'), findsNothing);
    final list = find.byType(CustomScrollView);
    final drag = await tester.startGesture(tester.getCenter(list));
    for (var i = 0; i < 5; i++) {
      await drag.moveBy(const Offset(0, -35));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await drag.up();
    await tester.pumpAndSettle();
    expect(workspace.queries, [('过滤', 0), ('过滤', 20), ('过滤', 40)]);
    await tester.drag(list, const Offset(0, -120));
    await tester.pumpAndSettle();
    expect(workspace.queries.last, ('过滤', 60));
    expect(find.byKey(const ValueKey('bgm:61')), findsOneWidget);
    expect(workspace.writes, 1);
  });

  testWidgets('本机翻页沿用本机条件，网络禁用时不会改查目录', (tester) async {
    final workspace = await _open(tester, initial: '本机分页', offline: true);
    final position = _position(tester);
    position.jumpTo(position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(workspace.localOffsets, [0, 20]);
    expect(workspace.local, ['本机分页', '本机分页']);
    expect(workspace.queries, isEmpty);
    expect(tester.widget<AnimePosterGrid>(find.byType(AnimePosterGrid)).subjects, hasLength(22));
    expect(workspace.writes, 1);
  });

  testWidgets('目录切线撤销在途翻页，旧线路迟到不混入新结果或重记历史', (tester) async {
    const query = '长列表';
    final workspace = await _open(tester, initial: query);
    final service = tester.widget<AnimeSearchPage>(find.byType(AnimeSearchPage)).service;
    final pending = workspace.append = Completer<AnimeSubjectsPage>();
    final position = _position(tester);
    position.jumpTo(position.maxScrollExtent);
    await tester.pump();
    expect(workspace.queries, [(query, 0), (query, 60)]);
    expect(await service.updateSettings((s) => s.copyWith(bangumiPinnedApiCandidate: 'api')), isTrue);
    await tester.pumpAndSettle();
    expect(workspace.appendCancelled, isTrue);
    pending.complete(AnimeSubjectsPage(items: [_subject(99)], nextOffset: 61, hasMore: false));
    await tester.pumpAndSettle();
    expect(workspace.queries, [(query, 0), (query, 60), (query, 0)]);
    expect(workspace.refreshes.last, isTrue);
    expect(tester.widget<AnimePosterGrid>(find.byType(AnimePosterGrid)).subjects, hasLength(48));
    expect(_position(tester).pixels, 0);
    expect(workspace.writes, 1);
  });

  testWidgets('慢查询原地提示，过期响应不覆盖新词也不补写旧记录', (tester) async {
    final workspace = await _open(tester);
    await _search(tester, '旧');
    await tester.pump(const Duration(milliseconds: 160));
    expect(find.byType(CampusSkeletonBox), findsWidgets);
    expect(find.bySemanticsLabel('正在加载搜索结果'), findsOneWidget);
    await _search(tester, '新');
    expect(workspace.slowCancelled, isTrue);
    workspace.slow.complete(AnimeSubjectsPage(items: [_subject(99)], nextOffset: 1, hasMore: false));
    await tester.pump(const Duration(milliseconds: 300));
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
    expect(find.text('筛选条件无效'), findsOneWidget);
    expect(find.text('检查「score:10..5」'), findsOneWidget);
    workspace.fail = true;
    await _search(tester, '合成');
    await tester.pumpAndSettle();
    expect(find.byType(AnimeErrorCard), findsOneWidget);
    expect(find.text('搜本机记录'), findsOneWidget);
    expect(workspace.writes, 0);
    workspace.fail = false;
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('合成番剧2'), findsOneWidget);
    expect(workspace.writes, 1);
  });

  testWidgets('按排名排序但未指定区间时自动补充 rank>=1，避免未上榜番剧排在最前', (tester) async {
    final workspace = await _open(tester, initial: '合成');
    expect(workspace.filters.single.rank, isEmpty);
    await _tap(tester, find.text('热度'));
    await _tap(tester, find.text('排名').last);
    expect(workspace.filters.last.sort, 'rank');
    expect(workspace.filters.last.rank, ['>=1']);
    expect(find.byTooltip('移除排名前 100'), findsNothing);
    _layout(tester);
  });
}
