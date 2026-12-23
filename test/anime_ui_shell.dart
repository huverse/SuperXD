import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/anime_kazumi_rule.dart' as rule;
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_workspace_port.dart';
import 'package:superxd/theme/campus_navigation_bar.dart';
import 'package:superxd/toolbox/cinema/anime/anime_browse_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_downloads_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_extensions_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_history_view.dart';
import 'package:superxd/toolbox/cinema/anime/anime_search_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_settings_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_shell_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_sync_page.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

import 'anime_ui_support.dart';

final _today = DateTime.utc(2026);
final _sky = AnimeSubject(subjectId: 'bgm:15', title: '银河渡口', updatedAt: _today);
final _sea = AnimeSubject(subjectId: 'bgm:16', title: '海中灯塔', updatedAt: _today);

AnimeWatchProgress _watch(AnimeSubject item, {String episode = 'ep:sp:2'}) => AnimeWatchProgress(
  subjectId: item.subjectId,
  subject: item,
  episodeId: episode,
  episodeNumber: 2,
  episodeTitle: '番外',
  positionMs: 3567,
  durationMs: 72000,
  updatedAt: _today,
);

class _Local extends FakeAnimeWorkspace implements AnimeGatewayPort {
  final records = [_watch(_sky), _watch(_sky, episode: 'ep:main:2'), _watch(_sea)];
  final queries = <String>[];
  final saved = <String>[];
  int closed = 0;

  @override
  Future<void> close() async => closed++;

  @override
  Future<List<AnimeWatchProgress>> listHistory({String keyword = '', int offset = 0, int limit = 50}) async {
    queries.add(keyword);
    return records.where((row) => row.subject!.title.contains(keyword)).skip(offset).take(limit).toList();
  }

  @override
  Future<void> deleteHistory(String subjectId, String episodeId) async {
    records.removeWhere((row) => row.subjectId == subjectId && row.episodeId == episodeId);
  }

  @override
  Future<List<AnimeSearchHistoryItem>> listSearchHistory() async => const [];

  @override
  Future<void> saveSearchHistory(AnimeSearchHistoryItem item) async => saved.add(item.keyword);

  @override
  Future<void> clearAll() async => records.clear();
}

class _Catalogue extends Fake implements AnimeBrowsePort {
  @override
  bool get autoBrowseAllowed => true;

  @override
  Future<AnimeSubjectsPage> discover({String? tag, int offset = 0, bool refresh = false, bool ranked = false}) async =>
      (items: [_sea], hasMore: false, nextOffset: 1);
}

void shellTests() {
  testWidgets('五栏共享一次引擎绑定，续播正确保留番外身份和进度，退出后归还句柄', (tester) async {
    final local = _Local();
    final calls = <AnimePlayLaunchRequest>[];
    var bindings = 0;
    await animePump(tester, AnimeShellPage(
      runtime: ToolboxRuntime(catalog: (_) => [], openAnimeGatewayWorkspace: () async => local),
      onSwitchToNormal: () {},
      onOpenPlayer: (request) async => calls.add(request),
      bindUi: (workspace) {
        expect(workspace, same(local));
        bindings++;
        return AnimeUiPorts(browse: _Catalogue());
      },
    ));
    expect(find.text('热门新番'), findsOneWidget);
    await tester.tap(find.byKey(ValueKey(_sky.subjectId)));
    await tester.pumpAndSettle();
    expect(calls.single.episode.kind, AnimeEpisodeKind.sp);
    expect(calls.single.resumeMs, 3567);
    expect(bindings, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(local.closed, 1);
  });

  testWidgets('从已有历史换集后，推荐和历史同时展示新集', (tester) async {
    final local = _Local();
    await animePump(tester, AnimeShellPage(
      runtime: ToolboxRuntime(catalog: (_) => [], openAnimeGatewayWorkspace: () async => local),
      onSwitchToNormal: () {},
      onOpenPlayer: (request) async {
        local.records.insert(0, _watch(_sky, episode: 'ep:main:3'));
      },
    ));
    await tester.tap(find.byKey(ValueKey(_sky.subjectId)).first);
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(of: find.byType(CampusNavigationBar), matching: find.text('历史')));
    await tester.pumpAndSettle();
    final service = tester.widget<AnimeHistoryView>(
      find.byType(AnimeHistoryView, skipOffstage: false),
    ).service;
    expect(service.history.first.episodeId, 'ep:main:3');
    expect(service.recentHistory.first.episodeId, 'ep:main:3');
  });

  testWidgets('360dp 大字号五栏最末入口可点，二级页返回仍停在更多', (tester) async {
    final local = _Local();
    await animePump(tester, AnimeShellPage(
      runtime: ToolboxRuntime(catalog: (_) => [], openAnimeGatewayWorkspace: () async => local),
      onSwitchToNormal: () {},
    ), height: 640);
    final bar = find.byType(CampusNavigationBar);
    await tester.tap(find.descendant(of: bar, matching: find.text('更多')));
    await tester.pumpAndSettle();
    for (final (label, type) in [
      ('离线下载', AnimeDownloadsPage),
      ('扩展管理', AnimeExtensionsPage),
      ('账号与同步', AnimeSyncPage),
      ('动漫设置', AnimeSettingsPage),
    ]) {
      final item = find.text(label);
      await Scrollable.ensureVisible(tester.element(item), alignment: .5);
      await tester.pumpAndSettle();
      expect(tester.getCenter(item).dy, lessThan(tester.getTopLeft(bar).dy));
      await tester.tap(item);
      await tester.pumpAndSettle();
      expect(find.byType(type), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(tester.widget<CampusNavigationBar>(bar).selected, 4);
    }
  });

  testWidgets('未绑定在线目录时按本机追番和历史搜索，同一番剧只展示一次', (tester) async {
    final local = _Local();
    final service = AnimeService(workspace: local);
    try {
      await animePump(tester, AnimeSearchPage(service: service, onOpen: (_, _) {}));
      await tester.enterText(find.byType(TextField), '银河');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      expect(local.saved, ['银河']);
      expect(find.text(_sky.title), findsOneWidget);
      expect(find.text(_sea.title), findsNothing);
      expect(await service.setIncognito(true), isTrue);
      final page = await service.searchLocal('银河', offset: 0);
      expect(page.items, isEmpty);
      expect(local.queries, ['银河']);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await service.close();
    }
  });

  test('历史筛选中删除一集，推荐仍保留其他番剧，独立清空撤回旧记录', () async {
    final service = AnimeService(workspace: _Local());
    addTearDown(service.close);
    expect(await service.load(), isTrue);
    expect(service.recentHistory.map((e) => e.subject), [_sky, _sea]);
    expect(await service.searchHistory('银河'), isTrue);
    expect(await service.deleteHistory(service.history.first), isTrue);
    expect(service.history.single.subject, _sky);
    expect(service.recentHistory.map((e) => e.subject), [_sky, _sea]);
    final before = service.dataGeneration;
    expect(await service.clearAll(), isTrue);
    expect(service.recentHistory, isEmpty);
    expect(service.dataGeneration, greaterThan(before));
  });

  test('清空重新绑定引擎，上一代搜索结果不能回写历史', () async {
    final local = _Local();
    final service = AnimeService(workspace: local, bindUi: (_) => AnimeUiPorts(browse: _Catalogue()));
    addTearDown(service.close);
    expect(await service.load(), isTrue);
    final previous = service.ports;
    final generation = service.dataGeneration;
    final clearing = service.clearAll();
    final stale = service.rememberSearch('旧请求', generation);
    expect(await clearing, isTrue);
    await stale;
    expect(service.ports.browse, isNot(same(previous.browse)));
    expect(await service.rememberSearch('新请求', service.dataGeneration), isTrue);
    expect(local.saved, ['新请求']);
  });

  test('换线路保留相同分集身份，区分同号番外和重复集', () {
    const road = rule.AnimeRuleRoad('线路', [
      rule.AnimeRuleEpisode('正片', '', 1, rule.AnimeEpisodeKind.regular),
      rule.AnimeRuleEpisode('番外', '', 1, rule.AnimeEpisodeKind.special),
      rule.AnimeRuleEpisode('花絮', '', 1, rule.AnimeEpisodeKind.special),
    ]);
    AnimePlayLaunchRequest launch(int line, int index) => AnimePlayLaunchRequest(
      subject: _sky,
      sourceId: '合成来源',
      road: road,
      roadIndex: line,
      episodeIndex: index,
    );
    expect(launch(0, 0).roadKey, isNot(launch(1, 0).roadKey));
    expect(launch(0, 0).episodeId, launch(1, 0).episodeId);
    expect({for (var i = 0; i < 3; i++) launch(0, i).episodeId}, hasLength(3));
  });
}
