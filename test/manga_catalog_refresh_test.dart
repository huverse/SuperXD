import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/endpoint_route.dart';
import 'package:superxd/domain/manga_challenge.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_settings_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/gateway/endpoint_route_hub.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/toolbox/manga/manga_catalog.dart';
import 'package:superxd/toolbox/manga/manga_detail_page.dart';
import 'package:superxd/toolbox/manga/manga_global_search_page.dart';
import 'package:superxd/toolbox/manga/manga_server_editor.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';

import 'manga_native_image_support.dart';
import 'manga_ui_support.dart';
import 'toolbox_test_support.dart';

final _source = MangaPluginSourceDef(
  pluginId: 'sample.routes', stableId: 'book', name: '图书馆', language: 'zh',
  capabilities: {MangaPluginCapability.popular}, rating: ContentRating.everyone,
  routes: [
    for (final (id, kind) in [
      ('site', MangaPluginRouteKind.site), ('reader', MangaPluginRouteKind.reader),
      ('cover', MangaPluginRouteKind.image), ('page', MangaPluginRouteKind.image),
    ]) MangaPluginRouteGroupDef(prefId: id, label: id, kind: kind, options: const []),
  ],
);

class _Workspace extends Fake implements MangaWorkspacePort, EndpointRouteProvider, MangaChallengeBridgePort {
  @override
  final EndpointRouteHub endpointRoutes = EndpointRouteHub();
  int calls = 0, covers = 0, clears = 0;
  bool fail = false, post = false, relayAvailable = false;
  String site = 'A';
  MangaChallengeRequest? challenge;
  final reads = <(String, bool)>[];
  Completer<void>? hold;
  int filterReads = 0, settingsReads = 0;
  Completer<void>? settingsHold;
  final successfulCovers = <String>{}, failedCovers = <String>{};

  void select(String group, int revision, {String? candidate, bool reset = false}) {
    final value = candidate ?? 'option$revision';
    if (group == 'site') site = value;
    endpointRoutes.select(EndpointRouteKey(
      scope: EndpointScope.mangaSource, serviceId: _source.instanceId, operation: 'metadata', protocol: 'https',
      groupId: group, candidateId: value, networkGeneration: 0,
    ), selectionRevision: revision, origin: reset ? EndpointSelectionOrigin.auto : EndpointSelectionOrigin.manual);
  }

  @override
  Future<MangaModuleSettings> moduleSettings() async {
    settingsReads++;
    await settingsHold?.future;
    return const MangaModuleSettings();
  }

  @override
  Future<List<MangaPluginFilterDef>> sourceFilters(String instanceId, {Future<void>? cancel}) async {
    filterReads++;
    return const [MangaPluginFilterDef(id: 'keyword', label: '动态关键词', type: MangaPluginFilterType.text)];
  }

  @override
  Future<void> clearSourceSession(String instanceId) async { clears++; }

  @override
  Future<MangaLibraryPreferences> preferences() async => const MangaLibraryPreferences();

  @override
  Future<String?> resolveRemoteCover(String instanceId, MangaRemoteCoverRef cover, {
    Future<void>? cancel, void Function(Uint8List)? onPreview, void Function()? onRelayAvailable,
  }) async {
    covers++;
    if (successfulCovers.contains(cover.uri.path)) {
      onPreview?.call(mangaStrip(8, 12));
    } else if (relayAvailable || failedCovers.contains(cover.uri.path)) {
      onRelayAvailable?.call();
    }
    return null;
  }

  @override
  Future<MangaRemoteCatalogPage> browseSource(String instanceId, {
    String query = '', String? cursor, Map<String, String> filters = const {}, bool latest = false,
    bool readOnlyReplay = false, Future<void>? cancel,
  }) async {
    calls++;
    final candidate = site;
    reads.add((candidate, readOnlyReplay));
    await hold?.future;
    if (challenge != null) {
      throw MangaRemoteException('需验证', code: MangaErrorCode.challengeRequired, challenge: challenge);
    }
    if (fail) throw const MangaRemoteException('模拟', code: MangaErrorCode.timeout);
    return MangaRemoteCatalogPage(hasPost: post, sendPhase: MangaSendPhase.postSend, nextCursor: 'next',
        provenance: MangaCatalogProvenance('popular', '', 0, EndpointRouteKey(
          scope: EndpointScope.mangaSource, serviceId: instanceId, operation: 'metadata', protocol: 'https',
          groupId: 'site', candidateId: candidate, networkGeneration: 0,
        )), items: [
      for (int i = 0; i < 60; i++) MangaRemoteMangaItem(
        id: '$i', title: const {'B', 'C', 'D'}.contains(candidate) ? '$candidate 星图$i' : '星图$i',
        cover: i < 2 ? MangaRemoteCoverRef(uri: Uri.https('public.example.org', '/cover/$i')) : null,
      ),
    ]);
  }
}

class _Opds extends _Workspace {
  var config = MangaRemoteServerConfig(
    instanceId: 'opds', kind: MangaRemoteKind.opds, displayName: '合成书库', origin: Uri.https('shelf.example.org', '/feed'),
    authKind: MangaRemoteAuthKind.bearer, secret: 'initial', allowPrivateNetwork: true,
  );
  final visits = <(String?, String)>[];
  bool saved = false;
  bool multi = false;
  int otherCalls = 0;
  Completer<void>? latePage;
  bool cancelled = false;

  @override
  Future<void> touchSource(String instanceId) async {}

  @override
  Future<List<MangaSourceDescriptor>> allSources() async => [
    MangaSourceDescriptor(instanceId: config.instanceId, sourceId: config.summary.sourceId, name: config.displayName,
        kind: MangaRuntimeKind.https, remoteKind: config.kind),
    if (multi) const MangaSourceDescriptor(instanceId: 'second', sourceId: MihonSourceId(2), name: '另一源',
        kind: MangaRuntimeKind.https),
  ];

  @override
  Future<List<MangaAggregateSearchHit>> aggregateSearch(String query, {
    Set<String>? instanceIds, Future<void>? cancel, void Function(MangaAggregateSearchHit)? onResult,
  }) async {
    final page = await browseSource(config.instanceId, query: query);
    final hit = MangaAggregateSearchHit(source: (await allSources()).single, items: page.items);
    onResult?.call(hit);
    await hold?.future;
    return [hit];
  }

  @override
  Future<MangaRemoteServerConfig> editRemoteServer(String instanceId) async => config;

  @override
  Future<void> testRemoteServer(MangaRemoteServerConfig config) async {}

  @override
  Future<void> saveRemoteServer(MangaRemoteServerConfig config) async {
    this.config = config;
    saved = true;
  }

  @override
  Future<MangaRemoteCatalogPage> browseSource(String instanceId, {
    String query = '', String? cursor, Map<String, String> filters = const {}, bool latest = false,
    bool readOnlyReplay = false, Future<void>? cancel,
  }) async {
    if (instanceId == 'second') {
      otherCalls++;
      return const MangaRemoteCatalogPage(items: [MangaRemoteMangaItem(id: 'keep', title: '保留项')]);
    }
    visits.add((cursor, query));
    if (cursor == 'late') {
      unawaited(cancel!.then((_) => cancelled = true));
      await latePage!.future;
      return const MangaRemoteCatalogPage(items: [MangaRemoteMangaItem(id: 'late', title: '迟到旧项')]);
    }
    if (saved) {
      if (cursor != null) throw const MangaRemoteException('旧目录已失效', code: MangaErrorCode.sourceMissing);
      return const MangaRemoteCatalogPage(items: [MangaRemoteMangaItem(id: 'new', title: '新目录')]);
    }
    return MangaRemoteCatalogPage(nextCursor: multi && visits.length == 1 ? 'late' : null, items: [
      switch (cursor) {
        null => const MangaRemoteMangaItem(id: 'books', title: '书目', navigationCursor: 'books'),
        'books' => const MangaRemoteMangaItem(id: 'shelf', title: '书架目录', navigationCursor: 'shelf'),
        _ => const MangaRemoteMangaItem(id: 'book', title: '旧目录'),
      },
    ]);
  }
}

void main() {
  Future<_Workspace> open(WidgetTester tester, {
    bool private = false, bool post = false, bool relay = false,
    MangaPluginSourceDef? source, _Workspace? fake, bool global = false,
  }) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 740);
    addTearDown(tester.view.reset);
    final workspace = (fake ?? _Workspace())..post = post..relayAvailable = relay;
    final service = MangaService(workspace: workspace, publisher: FakePublisher(), challengeBridge: workspace)
      ..confirmReaderMode(private);
    service.reportAccess(workspace, unlocked: true);
    addTearDown(workspace.endpointRoutes.dispose);
    addTearDown(service.dispose);
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(), home: const Scaffold(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: const TextScaler.linear(1.3)), child: child!,
      ),
    ));
    final context = tester.element(find.byType(Scaffold));
    final runtime = MangaTestRuntime(service);
    if (global) {
      unawaited(Navigator.push(context, CampusPageRoute<void>(builder: (_) =>
          MangaGlobalSearchPage(detailBuilder: MangaDetailPage.new, service: service, runtime: runtime, initialQuery: '样本'))));
    } else {
      final server = workspace is _Opds ? workspace.config.summary : null;
      unawaited(openMangaCatalog(context, service, runtime,
          server?.instanceId ?? _source.instanceId, server?.displayName ?? _source.name,
          detailBuilder: MangaDetailPage.new,
          source: server == null ? source ?? _source : null, server: server, remember: false));
    }
    await tester.pumpAndSettle();
    return workspace;
  }

  for (final credentials in [true, false]) {
    testWidgets('OPDS 二级目录更新${credentials ? "凭据" : "私网授权"}后退回本实例根页，旧游标和查询不复用', (tester) async {
      final workspace = _Opds();
      await open(tester, fake: workspace);
      await tester.enterText(find.byType(TextField), '样本');
      await tester.tapWhenReady(find.text('搜索'));
      await tester.tapWhenReady(find.text('书目'));
      await tester.tapWhenReady(find.text('书架目录'));
      await tester.see(find.text('旧目录'));
      await tester.tapWhenReady(find.byTooltip('线路与测速'));
      await tester.tapWhenReady(find.text('编辑图源'));
      await tester.see(find.text('连接并保存'));
      final service = tester.widget<MangaServerEditor>(find.byType(MangaServerEditor)).service..mangaPinEnabled = true;
      if (credentials) {
        await tester.enterText(find.byWidgetPredicate((w) => w is TextField && w.obscureText), 'updated');
      } else {
        await tester.tapWhenReady(find.text('允许局域网访问'));
      }
      await tester.tapWhenReady(find.text('连接并保存'));
      expect(workspace.saved, isTrue);
      // 凭据已提交但编辑器尚未退场。PIN 变代不能丢掉已提交的授权变化。
      service.reportAccess(workspace, unlocked: false);
      if (credentials) {
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      } else {
        service.reportAccess(workspace, unlocked: true);
      }
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 500));
      if (credentials) {
        expect(workspace.visits, hasLength(4));
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await tester.pump();
        expect(workspace.visits, hasLength(4));
        service.reportAccess(workspace, unlocked: true);
      }
      await tester.see(find.text('新目录'));
      expect(workspace.visits, [(null, ''), (null, '样本'), ('books', ''), ('shelf', ''), (null, '')]);
      expect(find.text('合成书库'), findsOneWidget);
      await tester.tapWhenReady(find.byTooltip('返回'));
      await tester.pumpAndSettle();
      expect(find.byType(AppBar), findsNothing);
    });
  }

  for (final drill in [false, true]) {
    for (final credentials in [false, true]) {
      testWidgets('查看全部${drill ? "下钻" : "根页"}更换${credentials ? "凭据" : "私网授权"}只清对应组', (tester) async {
        final workspace = _Opds()..multi = true..latePage = Completer<void>();
        await open(tester, fake: workspace, global: true);
        await tester.tapWhenReady(find.text('继续加载'));
        await tester.tapWhenReady(find.text('查看全部').first);
        await tester.see(find.text('书目'));
        if (drill) {
          await tester.tapWhenReady(find.text('书目'));
          await tester.see(find.text('书架目录'));
        }
        await tester.tapWhenReady(find.byTooltip('线路与测速'));
        await tester.tapWhenReady(find.text('编辑图源'));
        await tester.see(find.text('连接并保存'));
        if (credentials) {
          await tester.enterText(find.byWidgetPredicate((w) => w is TextField && w.obscureText), 'updated');
        } else {
          await tester.tapWhenReady(find.text('允许局域网访问'));
        }
        await tester.tapWhenReady(find.text('连接并保存'));
        await tester.see(find.text('新目录'));
        expect(workspace.cancelled, isTrue);
        expect(workspace.visits, [(null, '样本'), ('late', '样本'), (null, '样本'), if (drill) ('books', ''), (null, '')]);
        workspace.latePage!.complete();
        await tester.tapWhenReady(find.byTooltip('返回'));
        await tester.pumpAndSettle();
        expect(find.text('书目'), findsNothing);
        expect(find.text('迟到旧项'), findsNothing);
        expect(find.text('保留项'), findsOneWidget);
        expect(workspace.visits.last, (null, ''));
        await tester.tapWhenReady(find.byTooltip('搜索'));
        await tester.see(find.text('新目录'));
        expect(workspace.visits.last, (null, '样本'));
        expect(workspace.otherCalls, 1);
      });
    }
  }

  testWidgets('全局搜源下钻 OPDS 换凭据，重开根页后旧的聚合结果不能回填', (tester) async {
    final workspace = _Opds()..hold = Completer<void>();
    await open(tester, fake: workspace, global: true);
    await tester.tapWhenReady(find.text('书目'));
    await tester.see(find.text('书架目录'));
    await tester.tapWhenReady(find.byTooltip('线路与测速'));
    await tester.tapWhenReady(find.text('编辑图源'));
    await tester.see(find.text('连接并保存'));
    await tester.enterText(find.byWidgetPredicate((w) => w is TextField && w.obscureText), 'updated');
    await tester.tapWhenReady(find.text('连接并保存'));
    await tester.see(find.text('新目录'));
    expect(workspace.visits, [(null, '样本'), ('books', ''), (null, '')]);
    workspace.hold!.complete();
    await tester.tapWhenReady(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    expect(find.text('全局搜源'), findsOneWidget);
    expect(find.text('书目'), findsNothing);
  });

  testWidgets('连续切主站只重读最后一次选择，旧 GET 返回时不替换原目录', (tester) async {
    final workspace = await open(tester);
    final b = workspace.hold = Completer<void>();
    workspace.select('site', 1, candidate: 'B');
    await tester.pump();
    final d = workspace.hold = Completer<void>();
    workspace.select('site', 2, candidate: 'C');
    workspace.select('site', 3, candidate: 'D');
    await tester.pump();
    expect(workspace.reads, [('A', false), ('B', true)]);
    b.complete();
    await tester.pumpAndSettle();
    expect(workspace.reads, [('A', false), ('B', true), ('D', true)]);
    expect(find.text('B 星图0'), findsNothing);
    expect(find.text('星图0'), findsOneWidget);
    d.complete();
    await tester.pumpAndSettle();
    expect(find.text('D 星图0'), findsOneWidget);
  });

  testWidgets('主站手选回 A 再切封面，恢复自动保留 A 的通知但不重读目录', (tester) async {
    final workspace = await open(tester);
    workspace.select('site', 1, candidate: 'B');
    await tester.pumpAndSettle();
    workspace.select('site', 2, candidate: 'A');
    await tester.pumpAndSettle();
    workspace.select('cover', 3);
    await tester.pumpAndSettle();
    final restored = workspace.endpointRoutes.selections.first;
    workspace.select('site', 4, candidate: 'A', reset: true);
    await tester.pumpAndSettle();
    final event = await restored;
    expect((event.previousCandidateId, event.candidateId, event.origin), ('A', 'A', EndpointSelectionOrigin.auto));
    expect(workspace.reads, [('A', false), ('B', true), ('A', true)]);
  });

  testWidgets('连续换线后旧站迟到的挑战不能提供过期验证入口', (tester) async {
    final workspace = await open(tester);
    final b = workspace.hold = Completer<void>();
    workspace.select('site', 1, candidate: 'B');
    await tester.pump();
    workspace.select('site', 2, candidate: 'C');
    await tester.pump();
    workspace.challenge = MangaChallengeRequest(sourceId: _source.instanceId, sourceName: _source.name,
        targetUrl: Uri.https('b.example.org', '/verify'), reason: MangaChallengeReason.protectedPage);
    b.complete();
    await tester.pumpAndSettle();
    expect(find.text('线路已更改，请手动刷新'), findsOneWidget);
    expect(find.text('进行验证'), findsNothing);
    expect(workspace.reads, [('A', false), ('B', true)]);
    workspace.challenge = null;
    await tester.tapWhenReady(find.text('重试'));
    await tester.see(find.text('C 星图0'));
    expect(workspace.reads.last, ('C', false));
  });

  testWidgets('同修订按组刷新，封面只换图、正文和阅读站不回读，深滚失败和重试不挪动目录', (tester) async {
    final workspace = await open(tester);
    expect(workspace.covers, 2);
    workspace.select('reader', 1);
    workspace.select('page', 2);
    await tester.pumpAndSettle();
    expect(workspace.covers, 2);
    workspace.select('cover', 3);
    await tester.pumpAndSettle();
    expect(workspace.covers, 4);
    expect(workspace.calls, 1);

    final scroll = Scrollable.of(tester.element(find.text('星图0'))).position;
    scroll.jumpTo(1600);
    await tester.pumpAndSettle();
    final offset = scroll.pixels;
    workspace.fail = true;
    workspace.select('site', 4);
    workspace.select('site', 4);
    await tester.pumpAndSettle();
    expect(workspace.calls, 2);
    final banner = find.byType(MangaRefreshBanner);
    expect(tester.getTopLeft(banner).dy, tester.getBottomLeft(find.byType(AppBar)).dy + 8);
    expect(scroll.pixels, offset);
    expect(find.text('切线').hitTestable(), findsOneWidget);
    expect(tester.widgetList<CampusSurface>(find.byType(CampusSurface)).every((row) => row.onTap == null), isTrue);
    workspace.hold = Completer<void>();
    await tester.tap(find.text('重试'));
    await tester.pump();
    expect(find.text('停止').hitTestable(), findsOneWidget);
    expect(scroll.pixels, offset);
    await tester.tapWhenReady(find.text('停止'));
    await tester.pumpAndSettle();
    expect(find.text('重试').hitTestable(), findsOneWidget);
    expect(scroll.pixels, offset);
    workspace.fail = false;
    workspace.hold!.complete();
    await tester.pumpAndSettle();
    expect(banner, findsOneWidget);
    await tester.tapWhenReady(find.text('重试'));
    await tester.pumpAndSettle();
    expect(banner, findsNothing);
    expect(scroll.pixels, offset);
    expect(workspace.calls, 4);
  });

  testWidgets('含 POST 的旧目录换主站后只允许手动重读，搜索与标签无痕且超限提示留在字段下', (tester) async {
    final workspace = await open(tester, private: true, post: true, relay: true);
    expect(find.text('开启中继'), findsNothing);
    expect(tester.widget<TextField>(find.byType(TextField)).enableIMEPersonalizedLearning, isFalse);
    workspace.select('site', 1);
    await tester.pumpAndSettle();
    expect(workspace.calls, 1);
    await tester.tapWhenReady(find.text('重试'));
    await tester.pumpAndSettle();
    await tester.tapWhenReady(find.byTooltip('筛选'));
    await tester.see(find.text('只筛当前这一页'));
    final field = find.descendant(of: find.byType(MangaSheet), matching: find.byType(TextField));
    expect(tester.widget<TextField>(field).enableIMEPersonalizedLearning, isFalse);
    await tester.enterText(field, List.generate(13, (i) => '$i').join(','));
    await tester.tapWhenReady(find.text('应用筛选'));
    await tester.see(find.text('最多 12 个标签'));
    await tester.enterText(field, '无匹配');
    await tester.tapWhenReady(find.text('应用筛选'));
    await tester.see(find.text('本页没有符合的漫画'));
    expect(find.text('下一页'), findsOneWidget);
    await tester.tapWhenReady(find.text('本页 · 无匹配'));
    await tester.see(find.text('星图0'));
    expect(workspace.calls, 2);
  });

  for (final dynamicFilters in [false, true]) {
    final label = dynamicFilters ? '动态关键词' : '静态关键词';
    testWidgets('无痕目录的图源文本筛选「$label」关闭输入法个性化学习', (tester) async {
      final source = MangaPluginSourceDef(
        pluginId: _source.pluginId, stableId: _source.stableId, name: _source.name,
        language: _source.language, rating: _source.rating,
        capabilities: {..._source.capabilities, if (dynamicFilters) MangaPluginCapability.filters},
        filters: const [MangaPluginFilterDef(id: 'keyword', label: '静态关键词', type: MangaPluginFilterType.text)],
      );
      final workspace = await open(tester, private: true, source: source);
      await tester.tapWhenReady(find.byTooltip('筛选'));
      await tester.see(find.text(label));
      expect(workspace.filterReads, dynamicFilters ? 1 : 0);
      final input = find.byWidgetPredicate((w) => w is TextField && w.decoration?.labelText == label);
      expect(tester.widget<TextField>(input).enableIMEPersonalizedLearning, isFalse);
    });
  }

  testWidgets('普通模式图源偏好只允许非敏感字段参与输入法学习', (tester) async {
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: const Scaffold()));
    final form = showMangaSourceForm(tester.element(find.byType(Scaffold)), '图源偏好', const [
      MangaPluginPreferenceDef(id: 'tag', label: '标签', type: MangaPluginPreferenceType.text),
      MangaPluginPreferenceDef(id: 'secret', label: '口令', type: MangaPluginPreferenceType.text, sensitive: true),
    ], const {}, incognito: false);
    await tester.pumpAndSettle();
    final fields = tester.widgetList<TextField>(find.byType(TextField));
    expect(fields.map((field) => field.enableIMEPersonalizedLearning), [true, false]);
    Navigator.of(tester.element(find.byType(MangaSheet))).pop();
    await tester.pumpAndSettle();
    await form;
  });

  testWidgets('页面被覆盖和退后台期只记换线，恢复各合并一次，在途 POST 未明时禁止重派', (tester) async {
    final workspace = await open(tester);
    final navigator = Navigator.of(tester.element(find.text('星图0')));
    unawaited(navigator.push(CampusPageRoute<void>(builder: (_) => const Scaffold())));
    await tester.pumpAndSettle();
    workspace.select('site', 1);
    workspace.select('site', 2);
    await tester.pumpAndSettle();
    expect(workspace.calls, 1);
    navigator.pop();
    await tester.pumpAndSettle();
    expect(workspace.calls, 2);
    final lifecycle = tester.binding.handleAppLifecycleStateChanged;
    lifecycle(AppLifecycleState.inactive);
    workspace.select('site', 3);
    await tester.pump();
    expect(workspace.calls, 2);
    workspace.hold = Completer<void>();
    lifecycle(AppLifecycleState.resumed);
    await tester.pump();
    expect(workspace.calls, 3);
    workspace.select('site', 4);
    await tester.pump();
    expect(workspace.calls, 3);
    workspace.post = true;
    workspace.hold!.complete();
    await tester.pumpAndSettle();
    expect(workspace.calls, 3);
    expect(find.text('线路已更改，请手动刷新'), findsOneWidget);
  });

  testWidgets('全部原生封面失败才提供中继说明，取消后同页换图不再打扰', (tester) async {
    final workspace = await open(tester, relay: true);
    await tester.tapWhenReady(find.text('开启中继'));
    await tester.see(find.text('开启封面大陆中继？'));
    await tester.tapWhenReady(find.text('取消'));
    workspace.select('cover', 1);
    await tester.pumpAndSettle();
    expect(workspace.covers, 4);
    expect(find.text('开启中继'), findsNothing);
  });

  for (final pending in [false, true]) {
    testWidgets('首张失败后离屏重载成功，其余失败不提示中继（${pending ? '回读授权期间' : '回读授权前'}）', (tester) async {
      final fake = _Workspace()..failedCovers.add('/cover/0');
      if (pending) {
        fake.failedCovers.add('/cover/1');
        fake.settingsHold = Completer<void>();
      }
      final workspace = await open(tester, fake: fake);
      expect(workspace.covers, 2);
      expect(workspace.settingsReads, pending ? 1 : 0);
      final scroll = Scrollable.of(tester.element(find.text('星图0'))).position;
      scroll.jumpTo(1600);
      await tester.pumpAndSettle();
      expect(find.text('星图0'), findsNothing);
      workspace.successfulCovers.add('/cover/0');
      workspace.failedCovers.add('/cover/1');
      scroll.jumpTo(0);
      await tester.pumpAndSettle();
      expect(workspace.covers, 4);
      expect(tester.widget<MangaCover>(find.byType(MangaCover).first).preview, isNotNull);
      workspace.settingsHold?.complete();
      await tester.pumpAndSettle();
      expect(workspace.settingsReads, pending ? 1 : 0);
      expect(find.text('封面图床连不上'), findsNothing);
      expect(find.text('开启中继'), findsNothing);
    });
  }

  testWidgets('清除验证会话确认期间锁屏再解锁，原确认失效', (tester) async {
    final workspace = await open(tester);
    final cover = find.byType(MangaRemoteCover).first;
    final service = tester.widget<MangaRemoteCover>(cover).service..mangaPinEnabled = true;
    final action = clearMangaSession(tester.element(cover), service, _source.instanceId);
    await tester.pumpAndSettle();
    service.reportAccess(workspace, unlocked: false);
    service.reportAccess(workspace, unlocked: true);
    await tester.tapWhenReady(find.text('清除'));
    await tester.pumpAndSettle();
    await action;
    expect(workspace.clears, 0);
  });
}
