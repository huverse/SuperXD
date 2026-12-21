import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/display_orientation.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_route_probe.dart';
import 'package:superxd/domain/manga_settings_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/manga/manga_browse_view.dart';
import 'package:superxd/toolbox/manga/manga_route_sheet.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';

import 'manga_ui_support.dart';
import 'toolbox_test_support.dart';

const _primary = 'primary.example.com';
const _backup = 'backup.example.com';
const _hosts = [_primary, _backup];
final _manifest = MangaPluginManifest.decode({
  'id': 'sample.routes', 'name': '合成扩展', 'apiVersion': 1, 'version': '1.0.0', 'license': 'MIT',
  'network': [
    for (final host in _hosts)
      {'origin': 'https://$host', 'pathPrefix': '/books', 'methods': ['GET'], 'purpose': 'metadata'},
  ],
  'sources': [
    {
      'name': '星图书库', 'stableId': 'stars', 'rating': 'everyone', 'language': 'zh', 'capabilities': ['popular'],
      'preferences': [
        {
          'id': 'apiHost', 'type': 'choice', 'label': '接口', 'options': _hosts,
          'optionLabels': {_primary: '主线路', _backup: '备用线路'},
        },
        {'id': 'color', 'type': 'toggle', 'label': '彩色'},
        {'id': 'auth', 'type': 'text', 'label': '认证', 'sensitive': true},
      ],
      'routes': [
        {
          'prefId': 'apiHost', 'kind': 'api', 'label': 'API 线路',
          'options': [
            for (final host in _hosts)
              {'value': host, 'probeUri': 'https://$host/books', 'purpose': 'metadata'},
          ],
        },
      ],
    },
  ],
});
final _source = _manifest.sources.single;
final _now = DateTime.utc(2026, 12, 21);

class _Local implements NetworkPolicy {
  @override
  bool allows(NetworkService service) => networkModeAllows(NetworkMode.local, service);
}

class _Display extends Fake implements DisplayOrientationPort {
  final protection = <bool>[];

  @override
  Future<void> setPrivacyCaptureSuppressed(Object owner, bool suppressed) async => protection.add(suppressed);
}

class _Workspace extends Fake implements MangaWorkspacePort {
  var settings = const MangaModuleSettings(globalSearchConcurrency: 2);
  String current = _primary;
  final reads = <String>[];
  final writes = <Map<String, String>>[];
  final failures = <MangaErrorCode>[];
  Completer<void>? holdRead;
  int probes = 0, cancelled = 0, failovers = 0, checks = 0, reverts = 0, fullReads = 0;
  bool waitForCancel = false;

  @override
  Future<List<MangaInstalledPluginSummary>> installedPlugins() async => [
    MangaInstalledPluginSummary(manifest: _manifest, enabled: true),
  ];
  @override
  Future<List<MangaRemoteServerSummary>> remoteServers() async => const [];
  @override
  Future<MangaModuleOverview> overview() async => const MangaModuleOverview();
  @override
  Future<MangaUpdatePreferences> updatePreferences() async => const MangaUpdatePreferences();
  @override
  Future<bool> hasSourceSession(String sourceId) async => false;
  @override
  Future<void> touchSource(String instanceId) async {}
  @override
  Future<MangaModuleSettings> moduleSettings() async => settings;
  @override
  Future<void> saveModuleSettings(MangaModuleSettings settings) async {
    this.settings = settings;
  }

  @override
  Future<MangaSourceRoutes> sourceRoutes(String instanceId) async => MangaSourceRoutes(
    source: _source, groups: _source.routes, version: _manifest.version, values: {'apiHost': current, 'color': 'true'},
  );

  @override
  Future<Map<String, String>> sourcePreferences(String instanceId) async {
    fullReads++;
    return {'apiHost': current, 'color': 'true', 'auth': 'synthetic'};
  }

  @override
  Future<void> saveSourcePreferences(
    String instanceId,
    Map<String, String> values, {
    MangaPluginVersion? expectedVersion,
  }) async {
    expect(instanceId, _source.instanceId);
    expect(expectedVersion, _manifest.version);
    writes.add({...values});
    current = values['apiHost'] ?? current;
  }

  @override
  Future<MangaRemoteCatalogPage> browseSource(
    String instanceId, {
    String query = '',
    String? cursor,
    Map<String, String> filters = const {},
    bool latest = false,
    Future<void>? cancel,
  }) async {
    reads.add(current);
    if (holdRead case final hold?) await hold.future;
    if (failures.isNotEmpty) throw MangaRemoteException('模拟失败', code: failures.removeAt(0));
    return MangaRemoteCatalogPage(items: [
      MangaRemoteMangaItem(id: '1', title: current == _primary ? '星图' : '潮汐'),
    ]);
  }

  MangaSourceRouteProbeReport _report({required bool switched}) {
    final initial = current;
    if (switched) current = _backup;
    return MangaSourceRouteProbeReport(
      instanceId: _source.instanceId, sourceName: _source.name, version: _manifest.version,
      checkedAt: _now, autoSwitched: switched,
      groups: [
        MangaRouteGroupReport(
          group: _source.routes.single, currentValue: initial, recommendedValue: _backup,
          previousValue: switched ? initial : null, switchedToValue: switched ? _backup : null,
          results: [
            MangaRouteProbeResult(
              prefId: 'apiHost', optionValue: _primary, optionLabel: '主线路', isCurrent: initial == _primary,
              health: MangaRouteHealth.challengeRequired, statusCode: 403, checkedAt: _now,
            ),
            MangaRouteProbeResult(
              prefId: 'apiHost', optionValue: _backup, optionLabel: '备用线路', isCurrent: initial == _backup,
              health: MangaRouteHealth.available, isRecommended: true, statusCode: 200, rttMs: 142, checkedAt: _now,
            ),
          ],
        ),
      ],
    );
  }

  @override
  Future<MangaSourceRouteProbeReport> probeSourceRoutes(String instanceId, {Future<void>? cancel}) async {
    probes++;
    if (waitForCancel) {
      await cancel!;
      cancelled++;
      throw const MangaRemoteException('已取消', code: MangaErrorCode.cancelled);
    }
    return _report(switched: settings.autoSwitchFastestRoute && current != _backup);
  }

  @override
  Future<MangaSourceRouteProbeReport?> tryAutoFailoverRoute(String instanceId, {Future<void>? cancel}) async {
    failovers++;
    if (!settings.autoSwitchFastestRoute || current == _backup) return null;
    return _report(switched: true);
  }

  @override
  Future<void> revertSourceRoutes(MangaSourceRouteProbeReport report) async {
    reverts++;
    current = report.groups.single.previousValue!;
  }

  @override
  Stream<MangaSourceHealthSummary> probeEnabledSources({Future<void>? cancel}) async* {
    checks++;
    yield MangaSourceHealthSummary(
      instanceId: _source.instanceId, sourceName: _source.name, health: MangaRouteHealth.available,
      bestRttMs: 142, availableRoutes: 1, totalRoutes: 1, summary: '142 ms', checkedAt: _now,
    );
    if (waitForCancel) {
      await cancel!;
      cancelled++;
    }
  }
}

void main() {
  late _Workspace workspace;
  setUp(() {
    workspace = _Workspace();
  });

  Future<void> open(WidgetTester tester, {bool catalog = true, _Display? display, NetworkPolicy? network}) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 870);
    addTearDown(tester.view.reset);
    final service = MangaService(workspace: workspace, publisher: FakePublisher());
    final controller = ScrollController();
    addTearDown(service.dispose);
    addTearDown(controller.dispose);
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      home: MangaBrowseView(
        runtime: MangaTestRuntime(service, displayOrientation: display, network: network),
        service: service, controller: controller,
        active: true, incognito: false, onBack: () {},
      ),
    ));
    await tester.see(find.text(_source.name));
    expect(workspace.checks, 0);
    if (!catalog) return;
    await tester.tap(find.text(_source.name));
    await tester.pumpAndSettle();
    expect(find.byTooltip('线路与测速'), findsOneWidget);
  }

  Future<void> routes(WidgetTester tester, {_Display? display}) async {
    await open(tester, display: display);
    await tester.tapWhenReady(find.byTooltip('线路与测速'));
    await tester.see(find.byType(MangaRouteSheet));
    expect(find.text('API 线路'), findsOneWidget);
    expect(workspace.probes, 0);
  }

  testWidgets('目录直达线路，测速后只写所选偏好并原地重读', (tester) async {
    await routes(tester);
    expect(find.text('主线路'), findsOneWidget);
    expect(find.text(_primary), findsOneWidget);
    expect(find.text('当前'), findsOneWidget);
    expect(find.text('更多图源设置'), findsOneWidget);
    expect(tester.widget<CampusSwitchTile>(find.byType(CampusSwitchTile)).value, isFalse);
    await tester.tapWhenReady(find.text('全部测速'));
    await tester.see(find.text('142 ms'));
    expect(find.text('最快'), findsOneWidget);
    expect(find.text('需验证'), findsOneWidget);
    expect(find.text('403'), findsOneWidget);
    expect(workspace.probes, 1);
    expect(workspace.writes, isEmpty);
    expect(workspace.reads, [_primary]);
    await tester.tapWhenReady(find.text('备用线路'));
    await tester.pumpAndSettle();
    expect(workspace.writes, [{'apiHost': _backup}]);
    expect(workspace.reads, [_primary, _backup]);
    expect(workspace.fullReads, 0);
    await tester.tapWhenReady(find.byTooltip('关闭'));
    await tester.see(find.text('潮汐'));
  });

  testWidgets('更多图源设置仅编辑其他字段，不回写线路', (tester) async {
    final display = _Display();
    await routes(tester, display: display);
    expect(workspace.fullReads, 0);
    await tester.tapWhenReady(find.text('更多图源设置'));
    await tester.tapWhenReady(find.text('彩色'));
    expect(display.protection, [true]);
    final auth = find.descendant(of: find.byType(TextFormField), matching: find.byType(TextField));
    expect(tester.widget<TextField>(auth).obscureText, isTrue);
    expect(find.text('接口'), findsNothing);
    await tester.tapWhenReady(find.text('保存'));
    await tester.pumpAndSettle();
    expect(workspace.writes, [{'color': 'false'}]);
    expect(workspace.fullReads, 1);
    expect(display.protection, [true, false]);
    expect(workspace.reads, [_primary, _primary]);
    expect(workspace.probes, 0);
  });

  testWidgets('缺少快照保护时只打开非敏感字段', (tester) async {
    await routes(tester);
    await tester.tapWhenReady(find.text('更多图源设置'));
    await tester.see(find.text('彩色'));
    expect(find.text('认证（敏感）'), findsNothing);
    expect(workspace.fullReads, 0);
  });

  testWidgets('面板开启自动切换不立即测速，主动测速后可一键切回', (tester) async {
    await routes(tester);
    await tester.tapWhenReady(find.text('自动切至最快线路'));
    await tester.pumpAndSettle();
    expect(workspace.settings.autoSwitchFastestRoute, isTrue);
    expect(workspace.settings.globalSearchConcurrency, 2);
    expect(workspace.probes, 0);
    await tester.tapWhenReady(find.text('全部测速'));
    await tester.tapWhenReady(find.text('切回'));
    await tester.pumpAndSettle();
    expect(workspace.reverts, 1);
    expect(workspace.reads, [_primary, _backup, _primary]);
    expect(workspace.probes, 1);
  });

  testWidgets('停止与退到后台都取消在途测速，恢复前台不重启', (tester) async {
    workspace.waitForCancel = true;
    await routes(tester);
    await tester.tapWhenReady(find.text('全部测速'));
    await tester.tapWhenReady(find.text('停止'));
    await tester.see(find.text('全部测速'));
    expect(workspace.cancelled, 1);
    await tester.tapWhenReady(find.text('全部测速'));
    await tester.see(find.text('停止'));
    final change = tester.binding.handleAppLifecycleStateChanged;
    change(AppLifecycleState.inactive);
    change(AppLifecycleState.hidden);
    change(AppLifecycleState.inactive);
    change(AppLifecycleState.resumed);
    await tester.see(find.text('全部测速'));
    expect(workspace.cancelled, 2);
    expect(workspace.probes, 2);
    expect(workspace.reads, [_primary]);
  });

  testWidgets('目录超时只切换一次，切回后再次失败保留重试和测速入口', (tester) async {
    workspace.settings = workspace.settings.copyWith(autoSwitchFastestRoute: true);
    workspace.failures.add(MangaErrorCode.timeout);
    await open(tester);
    expect(workspace.reads, [_primary, _backup]);
    expect(find.text('潮汐'), findsOneWidget);
    expect(find.text('已切至 备用线路（142ms）'), findsOneWidget);
    workspace.failures.add(MangaErrorCode.network);
    await tester.tapWhenReady(find.text('切回'));
    await tester.see(find.text('重试'));
    expect(workspace.reverts, 1);
    expect(workspace.failovers, 1);
    expect(workspace.reads, [_primary, _backup, _primary]);
    await tester.tapWhenReady(find.text('线路与测速'));
    await tester.see(find.byType(MangaRouteSheet));
  });

  testWidgets('限流后切换再失败不循环探测', (tester) async {
    workspace.settings = workspace.settings.copyWith(autoSwitchFastestRoute: true);
    workspace.failures.addAll([MangaErrorCode.rateLimited, MangaErrorCode.network]);
    await open(tester);
    expect(find.text('重试'), findsOneWidget);
    expect(workspace.reads, [_primary, _backup]);
    expect(workspace.failovers, 1);
  });

  testWidgets('开启自动切换也不因认证失败自动测速', (tester) async {
    workspace.settings = workspace.settings.copyWith(autoSwitchFastestRoute: true);
    workspace.failures.add(MangaErrorCode.unauthorized);
    await open(tester);
    expect(find.text('重试'), findsOneWidget);
    expect(workspace.reads, [_primary]);
    expect(workspace.failovers, 0);
  });

  testWidgets('仅本机模式可手动浏览，超时后不触发自动测速', (tester) async {
    workspace.settings = workspace.settings.copyWith(autoSwitchFastestRoute: true);
    workspace.failures.add(MangaErrorCode.timeout);
    await open(tester, network: _Local());
    expect(find.text('重试'), findsOneWidget);
    expect(workspace.reads, [_primary]);
    expect(workspace.failovers, 0);
  });

  testWidgets('读取目录时退到后台，回前台再收到超时也不触发自动测速', (tester) async {
    workspace.settings = workspace.settings.copyWith(autoSwitchFastestRoute: true);
    workspace.failures.add(MangaErrorCode.timeout);
    final hold = workspace.holdRead = Completer<void>();
    await open(tester, catalog: false);
    await tester.tapWhenReady(find.text(_source.name));
    await tester.see(find.byTooltip('线路与测速'));
    expect(workspace.reads, [_primary]);
    final change = tester.binding.handleAppLifecycleStateChanged;
    change(AppLifecycleState.inactive);
    change(AppLifecycleState.hidden);
    change(AppLifecycleState.inactive);
    change(AppLifecycleState.resumed);
    hold.complete();
    await tester.see(find.text('重试'));
    expect(workspace.failovers, 0);
    expect(workspace.reads, [_primary]);
  });

  testWidgets('图源体检仅在点击时启动，点行内延迟直达线路面板', (tester) async {
    await open(tester, catalog: false);
    await tester.tapWhenReady(find.byTooltip('图源体检'));
    await tester.tapWhenReady(find.text('142 ms'));
    await tester.see(find.byType(MangaRouteSheet));
    expect(workspace.checks, 1);
    expect(workspace.probes, 0);
    expect(workspace.reads, isEmpty);
  });

  testWidgets('图源体检逐项显示，停止后保留已完成结果', (tester) async {
    workspace.waitForCancel = true;
    await open(tester, catalog: false);
    await tester.tapWhenReady(find.byTooltip('图源体检'));
    await tester.see(find.text('142 ms'));
    await tester.tapWhenReady(find.byTooltip('停止体检'));
    await tester.see(find.byTooltip('图源体检'));
    expect(workspace.cancelled, 1);
    expect(find.text('142 ms'), findsOneWidget);
  });
}
