import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/endpoint_route.dart';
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
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';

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

class _Workspace extends Fake implements MangaWorkspacePort, EndpointRouteProvider {
  @override
  final EndpointRouteHub endpointRoutes = EndpointRouteHub();
  int calls = 0, covers = 0, clears = 0;
  bool fail = false, post = false, relayAvailable = false;
  Completer<void>? hold;

  void select(String group, int revision) => endpointRoutes.select(EndpointRouteKey(
    scope: EndpointScope.mangaSource, serviceId: _source.instanceId, operation: 'metadata', protocol: 'https',
    groupId: group, candidateId: 'option$revision', networkGeneration: 0,
  ), selectionRevision: revision);

  @override
  Future<MangaModuleSettings> moduleSettings() async => const MangaModuleSettings();

  @override
  Future<void> clearSourceSession(String instanceId) async { clears++; }

  @override
  Future<MangaLibraryPreferences> preferences() async => const MangaLibraryPreferences();

  @override
  Future<String?> resolveRemoteCover(String instanceId, MangaRemoteCoverRef cover, {
    Future<void>? cancel, void Function(Uint8List)? onPreview, void Function()? onRelayAvailable,
  }) async {
    covers++;
    if (relayAvailable) onRelayAvailable?.call();
    return null;
  }

  @override
  Future<MangaRemoteCatalogPage> browseSource(String instanceId, {
    String query = '', String? cursor, Map<String, String> filters = const {}, bool latest = false, Future<void>? cancel,
  }) async {
    calls++;
    await hold?.future;
    if (fail) throw const MangaRemoteException('模拟', code: MangaErrorCode.timeout);
    return MangaRemoteCatalogPage(hasPost: post, sendPhase: MangaSendPhase.postSend, nextCursor: 'next',
        provenance: MangaCatalogProvenance('popular', '', 0, EndpointRouteKey(
          scope: EndpointScope.mangaSource, serviceId: instanceId, operation: 'metadata', protocol: 'https',
          groupId: 'site', candidateId: 'synthetic', networkGeneration: 0,
        )), items: [
      for (int i = 0; i < 60; i++) MangaRemoteMangaItem(
        id: '$i', title: '星图$i',
        cover: i < 2 ? MangaRemoteCoverRef(uri: Uri.https('public.example.org', '/cover/$i')) : null,
      ),
    ]);
  }
}

void main() {
  Future<_Workspace> open(WidgetTester tester, {bool private = false, bool post = false, bool relay = false}) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 740);
    addTearDown(tester.view.reset);
    final workspace = _Workspace()..post = post..relayAvailable = relay;
    final service = MangaService(workspace: workspace, publisher: FakePublisher())..confirmReaderMode(private);
    service.reportAccess(workspace, unlocked: true);
    addTearDown(workspace.endpointRoutes.dispose);
    addTearDown(service.dispose);
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(), home: const Scaffold(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: const TextScaler.linear(1.3)), child: child!,
      ),
    ));
    unawaited(openMangaCatalog(tester.element(find.byType(Scaffold)), service, MangaTestRuntime(service),
        _source.instanceId, _source.name, source: _source, remember: false));
    await tester.pumpAndSettle();
    return workspace;
  }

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
