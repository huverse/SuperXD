import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/anime_kazumi_rule.dart' as rule;
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_sync_models.dart';
import 'package:superxd/domain/anime_workspace_port.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/domain/share_card.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_navigation_bar.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/cinema/anime/anime_airing_card.dart';
import 'package:superxd/toolbox/cinema/anime/anime_browse_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_continue_strip.dart';
import 'package:superxd/toolbox/cinema/anime/anime_detail_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_discover_view.dart';
import 'package:superxd/toolbox/cinema/anime/anime_downloads_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_downloads_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_extensions_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_extensions_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_follow_view.dart';
import 'package:superxd/toolbox/cinema/anime/anime_history_row.dart';
import 'package:superxd/toolbox/cinema/anime/anime_history_view.dart';
import 'package:superxd/toolbox/cinema/anime/anime_search_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_settings_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_shell_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_storage_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_sync_bangumi_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_sync_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_sync_webdav_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_ui_kit.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_player_page.dart';
import 'package:superxd/toolbox/cinema/cinema_page.dart';
import 'package:superxd/toolbox/toolbox_mode_strip.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

import 'anime_player_flow.dart' show FlowFixture;
import 'anime_ui_support.dart';
import 'form_layout_support.dart';
import 'text_fit_support.dart';

final _today = DateTime.utc(2026);
final _sky = AnimeSubject(subjectId: 'bgm:15', title: '银河渡口', updatedAt: _today);
final _sea = AnimeSubject(subjectId: 'bgm:16', title: '海中灯塔', updatedAt: _today);

AnimeWatchProgress _watch(AnimeSubject item, {String episode = 'ep:sp:2'}) => AnimeWatchProgress(
  subjectId: item.subjectId,
  subject: item,
  episodeId: episode,
  episodeNumber: 2,
  episodeTitle: '番外',
  positionMs: 35670,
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

class _PendingSettings extends _Local {
  final writes = <bool>[];
  Completer<void>? pending;

  @override
  Future<void> saveSettings(AnimeSettings settings) async {
    writes.add(settings.incognito);
    if (pending case final gate?) await gate.future;
    await super.saveSettings(settings);
  }
}

class _Network extends ChangeNotifier implements NetworkPolicy {
  bool browse = false;

  @override
  bool allows(NetworkService service) => service != NetworkService.animeBrowse || browse;

  void online() {
    browse = true;
    notifyListeners();
  }
}

class _Catalogue extends Fake implements AnimeBrowsePort {
  _Catalogue([this.policy = const OnlineNetworkPolicy()]);
  final NetworkPolicy policy;
  final offsets = <int>[];

  @override
  bool get autoBrowseAllowed => policy.allows(NetworkService.animeBrowse);

  @override
  Future<AnimeCatalogCalendar<AnimeSubject>> calendar({
    int? year,
    int? quarter,
    bool refresh = false,
    bool userInitiated = true,
    Future<void>? cancel,
  }) async => AnimeCatalogCalendar({
    for (var i = 1; i <= 7; i++) i: [_sky, _sea],
  }, source: AnimeCatalogSource.api);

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
    offsets.add(offset);
    return AnimeSubjectsPage(items: [_sea], hasMore: offset == 0, nextOffset: offset + 1);
  }
}

class _InviteCatalogue extends _Catalogue {
  AnimeBangumiSearchQuery? submitted;

  @override
  Future<AnimeSubjectsPage> searchSubjects(
    String query, {
    int offset = 0,
    bool refresh = false,
    AnimeBangumiSearchQuery? structured,
    Future<void>? cancel,
  }) async {
    submitted = structured;
    final subject = AnimeSubject(subjectId: _sky.subjectId, title: _sky.title, aliases: [query], updatedAt: _today);
    return AnimeSubjectsPage(items: [_sea, subject], hasMore: false, nextOffset: 2);
  }
}

void main() => shellTests();

final _bar = find.byType(CampusNavigationBar);

Future<void> _tab(WidgetTester tester, String label) async {
  await tester.tap(find.descendant(of: _bar, matching: find.text(label)));
  await tester.pumpAndSettle();
}

Future<void> _back(WidgetTester tester) async {
  await tester.binding.handlePopRoute();
  await tester.pumpAndSettle();
}

AnimeShellPage _shell(_Local local, {VoidCallback? onSwitch, AnimeWorkspaceFactory? open}) => AnimeShellPage(
  runtime: ToolboxRuntime(catalog: (_) => [], openAnimeGatewayWorkspace: open ?? () async => local),
  onSwitchToNormal: onSwitch ?? () {},
);

void shellTests() {
  moreStatusTests();
  testWidgets('T1 开库、失败、重试后始终只有一个模式胶囊，三种状态都能切换', (tester) async {
    final pending = Completer<AnimeGatewayPort>();
    final local = _Local();
    var opened = 0, switched = 0;
    await animePump(
      tester,
      _shell(
        local,
        onSwitch: () => switched++,
        open: () async {
          if (++opened == 1) return pending.future;
          return local;
        },
      ),
    );
    Future<void> switchMode() async {
      expect(find.byType(CampusModuleBar), findsOneWidget);
      expect(find.byType(CinemaModeTitle), findsOneWidget);
      expect(find.byTooltip('切回普通模式'), findsNothing);
      expect(find.bySemanticsLabel(RegExp('动漫模式，切换')), findsOneWidget);
      await tester.tap(find.byType(CinemaModeTitle));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump();
      await tester.tap(find.text('普通模式（影视找片）'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump();
    }

    await switchMode();
    pending.completeError(StateError('模拟开库失败'));
    await tester.pumpAndSettle();
    expect(find.text('无法打开动漫库'), findsOneWidget);
    await switchMode();
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.byType(AnimeDiscoverView), findsOneWidget);
    await switchMode();
    expect(switched, 3);
  });

  testWidgets('一起看邀请按字面搜同名番剧，只让名称或别名匹配的条目进详情', (tester) async {
    final local = _Local()..records.clear();
    final catalog = _InviteCatalogue();
    const title = '星海 id:1 tag:校园';
    await animePump(
      tester,
      AnimeShellPage(
        runtime: ToolboxRuntime(catalog: (_) => [], openAnimeGatewayWorkspace: () async => local),
        bindUi: (_) => AnimeUiPorts(browse: catalog),
        invitation: AnimeSyncPlayShare(
          host: 'sync.example.com',
          port: 8999,
          room: '合成房间',
          title: title,
          episodeId: 'ep:main:2',
          episodeLabel: '第 2 集',
        ),
      ),
    );
    expect(catalog.submitted, isNull);
    await tester.tap(find.text('搜索番剧'));
    await tester.pumpAndSettle();
    expect(catalog.submitted?.keyword, title);
    expect(catalog.submitted?.id, isNull);
    expect(catalog.submitted?.tags, isEmpty);
    expect(local.saved, isEmpty);
    expect(find.text(_sea.title), findsNothing);
    await tester.tap(find.text(_sky.title));
    await tester.pumpAndSettle();
    expect(tester.widget<AnimeDetailPage>(find.byType(AnimeDetailPage)).subject.subjectId, _sky.subjectId);
  });

  testWidgets('等待开库时离开，迟到的工作区只归还一次', (tester) async {
    final pending = Completer<AnimeGatewayPort>();
    final local = _Local();
    await animePump(tester, _shell(local, open: () => pending.future));
    await tester.pumpWidget(const SizedBox.shrink());
    pending.complete(local);
    await tester.pumpAndSettle();
    expect(local.closed, 1);
    expect(local.queries, isEmpty);
  });

  testWidgets('保留历史搜索切到时间表，未命中的番剧仍有原本进度', (tester) async {
    final local = _Local();
    await animePump(
      tester,
      AnimeShellPage(
        runtime: ToolboxRuntime(catalog: (_) => [], openAnimeGatewayWorkspace: () async => local),
        onSwitchToNormal: () {},
        bindUi: (_) => AnimeUiPorts(browse: _Catalogue()),
      ),
    );
    await _tab(tester, '历史');
    await tester.tap(find.byTooltip('搜索历史'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '海中');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(find.byType(AnimeHistoryRow), findsOneWidget);
    await _tab(tester, '时间表');
    final cards = tester.widgetList<AnimeAiringCard>(find.byType(AnimeAiringCard));
    expect(cards.singleWhere((card) => card.subject == _sky).progress, same(local.records.first));
    await _tab(tester, '历史');
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, '海中');
  });

  testWidgets('T2 推荐进番剧库，追番和历史原地搜索，键盘收起底栏', (tester) async {
    final local = _Local();
    await animePump(tester, _shell(local));
    await tester.tap(find.byTooltip('搜索番剧'));
    await tester.pumpAndSettle();
    expect(find.byType(AnimeSearchPage), findsOneWidget);
    await _back(tester);
    expect(tester.widget<CampusNavigationBar>(_bar).selected, 0);
    for (final (label, index) in [('追番', 2), ('历史', 3)]) {
      await _tab(tester, label);
      final button = find.byTooltip('搜索$label');
      expect(find.byTooltip('切回普通模式'), findsNothing);
      expect(find.byType(CinemaModeTitle), findsOneWidget);
      if (index == 2) {
        expect(find.descendant(of: find.byType(CinemaModeTitle), matching: find.text('动漫')), findsOneWidget);
        expect(find.bySemanticsLabel(RegExp('动漫模式，切换')), findsOneWidget);
      }
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(find.byType(AnimeSearchPage), findsNothing);
      expect(find.byType(TextField), findsOneWidget);
      expect(tester.widget<CampusNavigationBar>(_bar).selected, index);
      tester.view.viewInsets = const FakeViewPadding(bottom: 240);
      await tester.pumpAndSettle();
      expect(_bar, findsNothing);
      tester.view.resetViewInsets();
      await tester.pumpAndSettle();
      await _back(tester);
      expect(find.byType(TextField), findsNothing);
      expect(tester.widget<CampusNavigationBar>(_bar).selected, index);
    }
  });

  testWidgets('T9 追番退出多选恢复底栏，关闭筛选弹层后仍停在追番', (tester) async {
    await animePump(tester, _shell(_Local()));
    await _tab(tester, '追番');
    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('选择多部'));
    await tester.pumpAndSettle();
    expect(tester.widget<CampusNavigationBar>(_bar).showReplacement, isTrue);
    expect(find.byType(CampusBatchBar), findsOneWidget);
    await _back(tester);
    expect(find.byType(CampusBatchBar), findsNothing);
    expect(tester.widget<CampusNavigationBar>(_bar).selected, 2);
    await tester.tap(find.byTooltip('排序与分组'));
    await tester.pumpAndSettle();
    expect(find.text('管理分组'), findsOneWidget);
    await _back(tester);
    expect(find.text('管理分组'), findsNothing);
    expect(find.byType(AnimeFollowView), findsOneWidget);
  });

  testWidgets('T9 历史搜索中长按，返回依次退出多选和搜索，最后才离开动漫', (tester) async {
    final local = _Local();
    await animePump(
      tester,
      Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.push<void>(context, MaterialPageRoute(builder: (_) => _shell(local))),
            child: const Text('进入动漫'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('进入动漫'));
    await tester.pumpAndSettle();
    await _tab(tester, '历史');
    await tester.tap(find.byTooltip('搜索历史'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '银河');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    await tester.longPress(find.byType(AnimeHistoryRow).first);
    await tester.pumpAndSettle();
    expect(find.byType(CampusBatchBar), findsOneWidget);
    expect(tester.widget<CampusNavigationBar>(_bar).showReplacement, isTrue);
    await _back(tester);
    expect(find.byType(CampusBatchBar), findsNothing);
    expect(find.byType(TextField), findsOneWidget);
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, '银河');
    await _back(tester);
    expect(find.byType(TextField), findsNothing);
    expect(find.byType(AnimeHistoryView), findsOneWidget);
    await _back(tester);
    expect(find.byType(AnimeDiscoverView), findsOneWidget);
    expect(tester.widget<CampusNavigationBar>(_bar).selected, 0);
    await _back(tester);
    expect(find.byType(AnimeShellPage), findsNothing);
  });

  testWidgets('继续观看「全部」直达历史，切走后未完成的长按不能抢占底栏', (tester) async {
    await animePump(tester, _shell(_Local()));
    await tester.tap(find.descendant(of: find.byType(AnimeContinueStrip), matching: find.text('全部')));
    await tester.pumpAndSettle();
    expect(tester.widget<CampusNavigationBar>(_bar).selected, 3);
    final held = await tester.startGesture(tester.getCenter(find.byType(AnimeHistoryRow).first));
    await _tab(tester, '推荐');
    await tester.pump(const Duration(seconds: 1));
    await held.up();
    await tester.pumpAndSettle();
    expect(tester.widget<CampusNavigationBar>(_bar).selected, 0);
    expect(find.byType(CampusBatchBar), findsNothing);
    await _tab(tester, '历史');
    expect(find.byType(CampusBatchBar), findsNothing);
    expect(tester.widget<AnimeHistoryRow>(find.byType(AnimeHistoryRow).first).selected, isNull);
  });

  testWidgets('五栏双开模式条固定在顶栏下，分别关闭时不重建正文', (tester) async {
    await loadCampusFonts(tester);
    await animePump(tester, _shell(_Local()), height: 640);
    final service = tester.widget<AnimeDiscoverView>(find.byType(AnimeDiscoverView)).service;
    expect(await service.setIncognito(true), isTrue);
    service.setOnlyDownloaded(true);
    await tester.pumpAndSettle();
    final private = find.byKey(const ValueKey('anime-mode-无痕模式'));
    final downloaded = find.byKey(const ValueKey('anime-mode-仅限已下载'));
    for (final label in ['推荐', '时间表', '追番', '历史', '更多']) {
      await _tab(tester, label);
      expect(find.byType(ToolboxModeStrip), findsOneWidget, reason: label);
      final top = tester.getBottomLeft(find.byType(CampusModuleBar)).dy;
      for (final fill in [private, downloaded]) {
        expect(tester.getRect(fill).top, top + 8, reason: label);
        expect(tester.getSize(fill).height, 32, reason: label);
      }
      final close = [for (final mode in ['无痕模式', '仅限已下载']) find.byTooltip('关闭$mode')];
      for (final button in close) {
        expect(tester.getSize(button), const Size.square(48), reason: label);
        expect(button.hitTestable(), findsOneWidget, reason: label);
      }
      expect(tester.getRect(close.first).overlaps(tester.getRect(close.last)), isFalse);
    }
    final body = find.descendant(
      of: find.byType(ToolboxModeStrip),
      matching: find.byWidgetPredicate((widget) => widget is ScrollView && widget.scrollDirection == Axis.vertical),
    );
    final element = tester.element(body);
    final y = tester.getTopLeft(private);
    await tester.drag(body, const Offset(0, -180));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(private), y);
    expect(tester.widget<ScrollView>(body).controller!.offset, greaterThan(0));
    await tester.tap(find.byTooltip('关闭仅限已下载'));
    await tester.pumpAndSettle();
    expect(service.onlyDownloaded, isFalse);
    expect(service.settings.incognito, isTrue);
    expect(downloaded, findsNothing);
    expect(tester.element(body), same(element));
    await tester.tap(find.byTooltip('关闭无痕模式'));
    await tester.pumpAndSettle();
    expect(service.settings.incognito, isFalse);
    expect(private, findsNothing);
    expect(tester.element(body), same(element));
    expect(tester.widget<CampusNavigationBar>(_bar).items.last.dot, isFalse);
  });

  testWidgets('关闭无痕等待写入，连点只写一次，保存失败保留橙点与关闭入口', (tester) async {
    final local = _PendingSettings();
    await animePump(tester, _shell(local));
    final service = tester.widget<AnimeDiscoverView>(find.byType(AnimeDiscoverView)).service;
    expect(await service.setIncognito(true), isTrue);
    await tester.pumpAndSettle();
    final close = find.byTooltip('关闭无痕模式');
    local.pending = Completer<void>();
    await tester.tap(close);
    await tester.pump();
    await tester.tap(close);
    await tester.pump();
    expect(local.writes, [true, false]);
    expect(service.settings.incognito, isTrue);
    local.pending!.completeError(StateError('模拟保存失败'));
    await tester.pumpAndSettle();
    expect(local.writes, [true, false]);
    expect(tester.widget<CampusNavigationBar>(_bar).items.last.dot, isTrue);
    expect(find.text('关闭无痕模式失败'), findsOneWidget);
    expect(close, findsOneWidget);
    local.pending = null;
    await tester.tap(close);
    await tester.pumpAndSettle();
    expect(local.writes, [true, false, false]);
    expect(close, findsNothing);
    expect(service.settings.incognito, isFalse);
  });

  testWidgets('仅看已下载只筛追番历史，更多指标直达状态，退出动漫时复位', (tester) async {
    final local = _Local();
    var switched = false;
    await animePump(tester, _shell(local, onSwitch: () => switched = true));
    final service = tester.widget<AnimeDiscoverView>(find.byType(AnimeDiscoverView)).service;
    expect(tester.widget<CampusNavigationBar>(_bar).items[2].icon, CampusIcons.follow);
    await _tab(tester, '更多');
    expect(find.text('记住上次'), findsNothing);
    await tester.tap(find.text('仅看已下载'));
    await tester.pumpAndSettle();
    expect(service.onlyDownloaded, isTrue);
    await _tab(tester, '历史');
    expect(find.byType(AnimeHistoryRow), findsNothing);
    await _tab(tester, '推荐');
    expect(find.text('继续观看'), findsOneWidget);
    for (final (label, status) in [('在看', AnimeFollowStatus.watching), ('追番', null)]) {
      await _tab(tester, '更多');
      await tester.tap(find.descendant(of: find.byType(CampusMetrics), matching: find.text(label)));
      await tester.pumpAndSettle();
      expect(find.byType(AnimeFollowView), findsOneWidget);
      expect(
        tester.widget<CampusTabs<AnimeFollowStatus?>>(find.byType(CampusTabs<AnimeFollowStatus?>)).selected,
        status,
      );
    }
    await tester.tap(find.byType(CinemaModeTitle));
    await tester.pumpAndSettle();
    await tester.tap(find.text('普通模式（影视找片）'));
    await tester.pumpAndSettle();
    expect(switched, isTrue);
    expect(service.onlyDownloaded, isFalse);
  });

  testWidgets('再点历史 320ms 回到顶部，已在顶部时不刷新', (tester) async {
    final local = _Local();
    local.records
      ..clear()
      ..addAll([for (var i = 0; i < 25; i++) _watch(_sky, episode: 'ep:main:$i')]);
    await animePump(tester, _shell(local));
    await _tab(tester, '历史');
    final list = find.descendant(of: find.byType(AnimeHistoryView), matching: find.byType(CustomScrollView));
    final scroll = tester.widget<CustomScrollView>(list).controller!;
    await tester.drag(list, const Offset(0, -850));
    await tester.pumpAndSettle();
    final before = scroll.offset;
    expect(before, greaterThan(0));
    final reads = local.queries.length;
    await tester.tap(find.descendant(of: _bar, matching: find.text('历史')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 160));
    expect(scroll.offset, inExclusiveRange(0, before));
    await tester.pump(const Duration(milliseconds: 160));
    await tester.pumpAndSettle();
    expect(scroll.offset, 0);
    await _tab(tester, '历史');
    expect(local.queries.length, reads);
  });

  testWidgets('五栏实装字体尺寸矩阵，含窄屏无痕、粗体与高对比度', (tester) async {
    await loadCampusFonts(tester);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final local = _Local();
    final shell = AnimeShellPage(
      runtime: ToolboxRuntime(catalog: (_) => [], openAnimeGatewayWorkspace: () async => local),
      onSwitchToNormal: () {},
      bindUi: (_) => AnimeUiPorts(browse: _Catalogue()),
    );
    for (final width in [320.0, 360.0, 390.0, 411.0, 600.0, 720.0, 900.0]) {
      tester.view.physicalSize = Size(width, 800);
      for (final scale in [1.0, 1.3, if (width == 360) 2.0]) {
        for (final palette in [CampusPalette.values.first, CampusPalette.darkValues.first]) {
          final large = scale > 1.3;
          await tester.pumpWidget(
            MaterialApp(
              theme: campusTheme(fontFamily: 'Maple Mono NF CN', palette: palette),
              themeAnimationDuration: Duration.zero,
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  disableAnimations: true,
                  boldText: large,
                  highContrast: large,
                  textScaler: TextScaler.linear(scale),
                ),
                child: child!,
              ),
              home: shell,
            ),
          );
          await tester.pumpAndSettle();
          final service = tester.widget<AnimeDiscoverView>(find.byType(AnimeDiscoverView, skipOffstage: false)).service;
          await service.setIncognito(palette.isDark);
          await tester.pumpAndSettle();
          for (final label in ['推荐', '时间表', '追番', '历史', '更多']) {
            await _tab(tester, label);
            final scene = '$label ${width}dp $scale× ${palette.brightness}';
            expect(tester.takeException(), isNull, reason: scene);
            expect(find.byType(CinemaModeTitle), findsOneWidget, reason: scene);
            expect(find.byTooltip('切回普通模式'), findsNothing);
            expect(scanTexts(tester).where((issue) => issue.kind.contains('clip')), isEmpty, reason: scene);
          }
        }
      }
    }
  });

  testWidgets('T17 从更多打开无痕，橙点常驻，推荐隐去续播，原历史可读，搜索不留痕', (tester) async {
    final local = _Local();
    await animePump(tester, _shell(local));
    await _tab(tester, '更多');
    await tester.tap(find.text('无痕模式'));
    await tester.pumpAndSettle();
    final more = tester.widget<CampusNavigationBar>(_bar).items.last;
    expect(more.dot, isTrue);
    expect(more.dotColor, CampusPalette.of(tester.element(_bar)).attention);
    expect(more.semanticHint, contains('无痕'));
    await _tab(tester, '历史');
    expect(find.byType(AnimeHistoryRow), findsWidgets);
    expect(find.byKey(const ValueKey('anime-mode-无痕模式')), findsOneWidget);
    expect(find.byTooltip('关闭无痕模式'), findsOneWidget);
    await _tab(tester, '推荐');
    expect(find.text('继续观看'), findsNothing);
    await tester.tap(find.byTooltip('搜索番剧'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '匿名搜索');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(local.saved, isEmpty);
    expect(local.records, hasLength(3));
  });

  for (final hidden in [false, true]) {
    testWidgets('T17 无痕=$hidden 完播写进度、历史与追踪回调对照', (tester) async {
      final flow = FlowFixture();
      final pushed = <AnimeWatchProgress>[];
      flow.workspace.settings = AnimeSettings(incognito: hidden);
      await tester.pumpWidget(
        MaterialApp(
          theme: campusTheme(),
          home: AnimePlayerPage(
            args: flow.args(),
            workspace: flow.workspace,
            createEngine: flow.createEngine,
            setAwake: flow.setAwake,
            onCompleted: (row) async => pushed.add(row),
          ),
        ),
      );
      for (var frame = 0; frame < 4; frame++) {
        await tester.pump();
      }
      flow.engine.move(flow.engine.duration);
      await tester.pump();
      await flow.close(tester);
      expect(flow.workspace.saved?.completed, hidden ? isNull : isTrue);
      expect(flow.workspace.history, hasLength(hidden ? 0 : 1));
      expect(pushed, hasLength(hidden ? 0 : 1));
    });
  }

  testWidgets('跨日续播后按播放顺序重排历史，保留已加载的多页和下一页边界', (tester) async {
    final local = _Local();
    AnimeWatchProgress row(int id, DateTime time) =>
        AnimeWatchProgress(subject: _sky, subjectId: _sky.subjectId, episodeId: 'ep:main:$id', updatedAt: time);
    local.records
      ..clear()
      ..addAll([for (var i = 1; i <= 81; i++) row(i, _today.subtract(Duration(days: i)))]);
    final service = AnimeService(
      workspace: local,
      onOpenPlayer: (request) async {
        local.records.removeWhere((entry) => entry.episodeId == request.episodeId);
        local.records.insert(0, row(57, _today));
      },
    );
    try {
      expect(await service.load(), isTrue);
      expect(await service.loadMoreHistory(), isTrue);
      expect(service.history, hasLength(80));
      await animePump(tester, const Scaffold());
      await service.resume(tester.element(find.byType(Scaffold)), service.history[56]);
      expect(service.history.first.episodeId, 'ep:main:57');
      expect(service.history.first.lastPlayedAt, _today);
      expect(service.history, hasLength(80));
      expect(service.hasMoreHistory, isTrue);
      expect(await service.loadMoreHistory(), isTrue);
      expect(service.history.map((item) => item.episodeId).toSet(), hasLength(81));
      expect(service.hasMoreHistory, isFalse);
    } finally {
      await service.close();
    }
  });

  testWidgets('恢复动漫浏览后活动栏自动读取，隐藏栏切换镜像后从头加载', (tester) async {
    final policy = _Network();
    addTearDown(policy.dispose);
    final catalog = _Catalogue(policy);
    final local = _Local()..records.clear();
    await animePump(
      tester,
      AnimeShellPage(
        runtime: ToolboxRuntime(catalog: (_) => [], network: policy, openAnimeGatewayWorkspace: () async => local),
        onSwitchToNormal: () {},
        bindUi: (_) => AnimeUiPorts(browse: catalog),
      ),
    );
    expect(catalog.offsets, isEmpty);
    policy.online();
    await tester.pumpAndSettle();
    expect(catalog.offsets, [0, 1]);
    final service = tester.widget<AnimeDiscoverView>(find.byType(AnimeDiscoverView)).service;
    final bar = find.byType(CampusNavigationBar);
    await tester.tap(find.descendant(of: bar, matching: find.text('历史')));
    await tester.pumpAndSettle();
    await service.updateSettings(
      (current) =>
          current.copyWith(bangumiHostMode: AnimeBangumiHostMode.apiFirst, bangumiMirror: 'https://mirror.example.org'),
    );
    await tester.pumpAndSettle();
    expect(catalog.offsets, [0, 1]);
    await tester.tap(find.descendant(of: bar, matching: find.text('推荐')));
    await tester.pumpAndSettle();
    expect(catalog.offsets, [0, 1, 0, 1]);
    await service.updateSettings((current) => current.copyWith(bangumiMirror: 'https://second.example.org'));
    await tester.pumpAndSettle();
    expect(catalog.offsets, [0, 1, 0, 1, 0, 1]);
    await service.updateSettings((current) => current.copyWith(showNsfw: true));
    await tester.pumpAndSettle();
    expect(catalog.offsets, [0, 1, 0, 1, 0, 1, 0, 1]);
    await service.updateSettings((current) => current.copyWith(showNsfw: false));
    await tester.pumpAndSettle();
    expect(catalog.offsets, [0, 1, 0, 1, 0, 1, 0, 1, 0, 1]);
    catalog.offsets.clear();
    await service.updateSettings((s) => s.copyWith(
      bangumiPinnedCoverCandidate: BangumiCandidate.wsrv, coverRelayEnabled: true, coverRelayConsentGiven: true,
    ));
    await tester.pumpAndSettle();
    expect(catalog.offsets, isEmpty);
    for (final pin in [BangumiCandidate.builtin, '']) {
      await service.updateSettings((s) => s.copyWith(bangumiPinnedApiCandidate: pin));
      await tester.pumpAndSettle();
      expect(catalog.offsets, [0, 1]);
      catalog.offsets.clear();
    }
  });

  testWidgets('五栏共享一次引擎绑定，续播正确保留番外身份和进度，退出后归还句柄', (tester) async {
    final local = _Local();
    final calls = <AnimePlayLaunchRequest>[];
    var bindings = 0;
    await animePump(
      tester,
      AnimeShellPage(
        runtime: ToolboxRuntime(catalog: (_) => [], openAnimeGatewayWorkspace: () async => local),
        onSwitchToNormal: () {},
        onOpenPlayer: (request) async => calls.add(request),
        bindUi: (workspace) {
          expect(workspace, same(local));
          bindings++;
          return AnimeUiPorts(browse: _Catalogue());
        },
      ),
    );
    expect(find.text('热门趋势'), findsOneWidget);
    await tester.tap(find.byKey(ValueKey(('continue', _sky.subjectId))));
    await tester.pumpAndSettle();
    expect(calls.single.episode.kind, AnimeEpisodeKind.sp);
    expect(calls.single.resumeMs, 35670);
    expect(bindings, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(local.closed, 1);
  });

  testWidgets('从已有历史换集后，推荐和历史同时展示新集', (tester) async {
    final local = _Local();
    await animePump(
      tester,
      AnimeShellPage(
        runtime: ToolboxRuntime(catalog: (_) => [], openAnimeGatewayWorkspace: () async => local),
        onSwitchToNormal: () {},
        onOpenPlayer: (request) async {
          local.records.insert(0, _watch(_sky, episode: 'ep:main:3'));
        },
      ),
    );
    await tester.tap(find.byKey(ValueKey(('continue', _sky.subjectId))).first);
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(of: find.byType(CampusNavigationBar), matching: find.text('历史')));
    await tester.pumpAndSettle();
    final service = tester.widget<AnimeHistoryView>(find.byType(AnimeHistoryView, skipOffstage: false)).service;
    expect(service.history.first.episodeId, 'ep:main:3');
    expect(service.recentHistory.first.episodeId, 'ep:main:3');
  });

  testWidgets('360dp 大字号五栏最末入口可点，二级页返回仍停在更多', (tester) async {
    final local = _Local();
    await animePump(
      tester,
      AnimeShellPage(
        runtime: ToolboxRuntime(catalog: (_) => [], openAnimeGatewayWorkspace: () async => local),
        onSwitchToNormal: () {},
      ),
      height: 640,
    );
    final bar = find.byType(CampusNavigationBar);
    await tester.tap(find.descendant(of: bar, matching: find.text('更多')));
    await tester.pumpAndSettle();
    for (final (label, type) in [
      ('离线下载', AnimeDownloadsPage),
      ('扩展管理', AnimeExtensionsPage),
      ('Bangumi', AnimeSyncPage),
      ('WebDAV', AnimeSyncPage),
      ('存储与缓存', AnimeStoragePage),
      ('设置', AnimeSettingsPage),
    ]) {
      final item = label == '设置' ? find.byTooltip(label) : find.text(label);
      if (label != '设置') {
        await tester.scrollUntilVisible(item, 150, scrollable: find.byType(Scrollable).first);
        await Scrollable.ensureVisible(tester.element(item), alignment: .5);
        await tester.pumpAndSettle();
      }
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
    final service = AnimeService(
      workspace: local,
      bindUi: (_) => AnimeUiPorts(browse: _Catalogue()),
    );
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
    AnimePlayLaunchRequest launch(int line, int index) =>
        AnimePlayLaunchRequest(subject: _sky, sourceId: '合成来源', road: road, roadIndex: line, episodeIndex: index);
    expect(launch(0, 0).roadKey, isNot(launch(1, 0).roadKey));
    expect(launch(0, 0).episodeId, launch(1, 0).episodeId);
    expect({for (var i = 0; i < 3; i++) launch(0, i).episodeId}, hasLength(3));
  });
}

class _MoreWorkspace extends _Local
    implements AnimeDownloadsPort, AnimeExtensionsPort, AnimeTrackingPort, AnimeWebDavPort {
  final changes = StreamController<void>.broadcast();
  var state = AnimeDownloadState.running;
  var pending = false;
  var reads = 0;

  @override
  Future<void> downloadsReady({bool retry = false}) async {}

  @override
  Stream<void> get downloadChanges => changes.stream;

  @override
  int get downloadUsedBytes => 1536 << 20;

  @override
  List<AnimeDownloadItem> get downloadTasks => [
    AnimeDownloadItem(
      taskKey: 'sample',
      subject: _sky,
      episodeId: 'ep:1',
      episodeTitle: '序章',
      sourceId: 'sample',
      roadKey: 'road:1',
      state: state,
    ),
  ];

  @override
  Future<List<AnimeExtensionItem>> installedSources() async => [
    const AnimeExtensionItem(id: 'sample', name: '合成来源', enabled: true),
  ];

  @override
  Future<AnimeTrackingAccount?> trackingAccount() async {
    reads++;
    return (
      nickname: '合成账号的长昵称 1234567890',
      username: 'sample',
      pkce: true,
      linkedFromShared: false,
      needsReauth: pending,
      pending: null,
    );
  }

  @override
  Future<List<AnimePendingRule>> listPendingRestoredRules({int offset = 0, int limit = 100}) async => [
    if (pending) AnimePendingRule(ruleId: 'sample', name: '合成来源', kind: 'kazumiJson', updatedAt: _today),
  ];

  @override
  Future<AnimeWebDavProfile> readWebDavProfile() async =>
      const AnimeWebDavProfile(endpointUrl: 'https://dav.example.org/');
}

void moreStatusTests() {
  testWidgets('更多状态摘要随下载刷新，隐藏时停止订阅，再次进入更新授权和待确认规则', (tester) async {
    final local = _MoreWorkspace();
    addTearDown(local.changes.close);
    await animePump(tester, _shell(local), height: 1200);
    await _tab(tester, '更多');
    CampusSettingRow row(String title) =>
        tester.widgetList<CampusSettingRow>(find.byType(CampusSettingRow)).singleWhere((row) => row.title == title);
    expect(tester.widget<CampusMetrics>(find.byType(CampusMetrics)).values.last.$2, '1.5 GB');
    expect(row('离线下载').status, '正在下载 1 集');
    expect(row('扩展管理').status, '1 个已启用');
    expect(row('Bangumi').status, '合成账号的长昵称 1234567890');
    expect(row('WebDAV').status, '已配置');
    expect(row('存储与缓存').status, startsWith('图片 '));
    expect(local.changes.hasListener, isTrue);
    final reads = local.reads;
    local.state = AnimeDownloadState.failed;
    local.changes.add(null);
    await tester.pump();
    await tester.pumpAndSettle();
    expect(row('离线下载').status, '1 集失败');
    expect(row('离线下载').statusWarning, isTrue);
    expect(local.reads, reads);
    await _tab(tester, '推荐');
    expect(local.changes.hasListener, isFalse);
    local.pending = true;
    local.state = AnimeDownloadState.completed;
    await _tab(tester, '更多');
    expect(row('离线下载').status, '1.5 GB / 8 GB');
    expect(row('Bangumi').status, '需重新授权');
    expect(row('Bangumi').statusWarning, isTrue);
    expect(row('WebDAV').status, '有规则待确认');
    expect(row('WebDAV').statusWarning, isTrue);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(local.changes.hasListener, isFalse);
  });
}
