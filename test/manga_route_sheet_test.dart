import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/display_orientation.dart';
import 'package:superxd/domain/endpoint_route.dart';
import 'package:superxd/domain/font_pack.dart';
import 'package:superxd/domain/manga_backup.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_route_probe.dart';
import 'package:superxd/domain/manga_settings_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/gateway/endpoint_route_hub.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/endpoint_route_sheet.dart';
import 'package:superxd/toolbox/manga/manga_browse_view.dart';
import 'package:superxd/toolbox/manga/manga_route_sheet.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';

import 'form_layout_support.dart';
import 'manga_ui_support.dart';
import 'text_fit_support.dart';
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
DateTime get _now => DateTime.now().toUtc();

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
  final replays = <bool>[];
  bool backupUsesPost = false;
  final writes = <Map<String, String>>[];
  final failures = <MangaErrorCode>[];
  Completer<void>? holdRead, holdWrite;
  int itemCount = 1;
  final synced = <(String, bool)>[];
  int probes = 0, cancelled = 0, failovers = 0, checks = 0, reverts = 0, fullReads = 0;
  bool waitForCancel = false, skipped = false;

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
    await holdWrite?.future;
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
    bool readOnlyReplay = false,
    Future<void>? cancel,
  }) async {
    final candidate = current;
    reads.add(candidate);
    replays.add(readOnlyReplay);
    if (backupUsesPost && candidate == _backup && readOnlyReplay) {
      throw const MangaRemoteException('只读重放', code: MangaErrorCode.restricted, hasPost: true);
    }
    if (holdRead case final hold?) await hold.future;
    final key = EndpointRouteKey(
      scope: EndpointScope.mangaSource, serviceId: instanceId, operation: 'metadata', protocol: 'https',
      groupId: 'apiHost', candidateId: candidate, networkGeneration: 0,
    );
    final provenance = MangaCatalogProvenance('metadata', '', 0, key);
    if (failures.isNotEmpty) {
      throw MangaRemoteException('模拟失败', code: failures.removeAt(0), sendPhase: MangaSendPhase.postSend,
          failoverRoute: key, provenance: provenance);
    }
    return MangaRemoteCatalogPage(sendPhase: MangaSendPhase.postSend, provenance: provenance, items: [
      MangaRemoteMangaItem(
        id: '1', title: candidate == _primary ? '星图' : '潮汐', tags: const {'科幻'}, status: MangaStatus.completed,
      ),
      for (var i = 2; i <= itemCount; i++) MangaRemoteMangaItem(id: '$i', title: '卷$i'),
    ]);
  }

  @override
  Future<int> syncSourceManga(String instanceId, MangaRemoteMangaItem item, {bool favorite = true}) async {
    synced.add((item.id, favorite));
    return int.parse(item.id);
  }

  @override
  Future<MangaRecord> manga(int mangaId) async => MangaRecord(
    id: mangaId,
    data: BackupManga(source: MihonSourceId.remote(1), url: 'book/$mangaId', title: '卷$mangaId', favorite: true),
    coverPath: 'test/fixtures/manga_native/page.png',
  );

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
              evidence: EndpointEvidenceLevel.protocolValid,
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
  Future<MangaSourceRouteProbeReport?> tryAutoFailoverRoute(String instanceId, {MangaRemoteException? failure, Future<void>? cancel}) async {
    expect(failure?.failoverRoute?.candidateId, current);
    failovers++;
    if (!settings.autoSwitchFastestRoute || current == _backup) return null;
    if (waitForCancel) {
      await cancel!;
      cancelled++;
      throw const MangaRemoteException('已取消', code: MangaErrorCode.cancelled);
    }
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
      instanceId: _source.instanceId, sourceName: _source.name,
      health: skipped ? MangaRouteHealth.unfinished : MangaRouteHealth.available,
      bestRttMs: skipped ? null : 142, availableRoutes: skipped ? 0 : 1, totalRoutes: 1,
      summary: skipped ? '未测完' : '142ms', checkedAt: _now,
    );
    if (waitForCancel) {
      await cancel!;
      cancelled++;
    }
  }
}

class _RelayWorkspace extends _Workspace {
  _RelayWorkspace({required bool trusted}) : manifest = MangaPluginManifest.decode({
    ..._manifest.toJson(), 'id': 'community.zh.komiic',
    'sources': [{..._source.toJson(), 'stableId': 'komiic'}],
  }, verifiedPluginHubDigest: trusted ? 'a' * 64 : null);
  final MangaPluginManifest manifest;
  bool failCleanup = true, failBeforeCommit = false;
  int submissions = 0;
  Completer<void>? cleanup;
  final holds = <Completer<MangaModuleSettings>>[];

  @override
  Future<MangaModuleSettings> moduleSettings() => holds.isEmpty ? super.moduleSettings() : holds.removeAt(0).future;

  @override
  Future<MangaSourceRoutes> sourceRoutes(String instanceId) async {
    final source = manifest.sources.single;
    expect(instanceId, source.instanceId);
    return MangaSourceRoutes(source: source, groups: source.routes, version: manifest.version, values: {'apiHost': current});
  }

  @override
  Future<void> saveModuleSettings(MangaModuleSettings settings) async {
    submissions++;
    if (failBeforeCommit) throw StateError('模拟未写入');
    this.settings = settings;
    await cleanup?.future;
    if (failCleanup) throw StateError('模拟页缓存驱逐失败');
  }
}

class _LiveWorkspace extends _Workspace implements MangaEndpointPort {
  @override
  final EndpointRouteHub endpointRoutes = EndpointRouteHub();
  final singles = <(String, String)>[];
  int configuration = 0;
  MangaRouteHealth health = MangaRouteHealth.challengeRequired;
  static const server = MangaRemoteServerSummary(instanceId: 'server', kind: MangaRemoteKind.komga, displayName: '合成私服');

  EndpointRouteKey key(String id, String candidate) => EndpointRouteKey(
    scope: EndpointScope.mangaSource, serviceId: id, operation: 'metadata', protocol: 'https',
    groupId: id == server.instanceId ? 'entry' : 'apiHost', candidateId: candidate,
    configurationRevision: configuration, networkGeneration: endpointRoutes.networkGeneration,
  );

  @override
  Stream<MangaSourceHealthSummary> probeEnabledSources({Future<void>? cancel}) async* {
    checks++;
    final routeKey = key(_source.instanceId, current);
    final failure = switch (health) {
      MangaRouteHealth.challengeRequired => EndpointFailureClass.challengeRequired,
      MangaRouteHealth.rateLimited => EndpointFailureClass.rateLimited,
      MangaRouteHealth.timeout => EndpointFailureClass.timeout,
      _ => EndpointFailureClass.localQueueExhausted,
    };
    endpointRoutes.record(routeKey, rttMs: 120, failureClass: failure);
    yield MangaSourceHealthSummary(
      instanceId: _source.instanceId, sourceName: _source.name, health: health, routeKey: routeKey,
      availableRoutes: 0, totalRoutes: 1, summary: health.label, checkedAt: _now,
    );
  }

  @override
  Future<void> prepareRouteSnapshots(String instanceId) async {}
  @override
  int coverRevision(String instanceId) => 0;
  @override
  List<EndpointGroupSnapshot> routeSnapshots(String instanceId) => [
    if (instanceId == server.instanceId)
      endpointRoutes.snapshot(key(instanceId, 'entry'), label: '局域网', currentCandidateId: 'entry',
          declared: [('entry', server.displayName, 'books.lan')])
    else
      endpointRoutes.snapshot(key(instanceId, current), label: 'API 线路', currentCandidateId: current,
          declared: [(_primary, '主线路', _primary), (_backup, '备用线路', _backup)]),
  ];

  @override
  Future<void> probeRouteCandidate(String instanceId, String groupId, String candidateId, {Future<void>? cancel}) async {
    singles.add((groupId, candidateId));
    endpointRoutes.record(key(instanceId, candidateId), rttMs: 95, evidence: EndpointEvidenceLevel.protocolValid);
  }
}

class _ManualWorkspace extends _LiveWorkspace {
  String host = '';

  EndpointRouteKey get entry => EndpointRouteKey(
    scope: EndpointScope.mangaSource, serviceId: _source.instanceId, operation: 'metadata',
    protocol: host.isEmpty ? '' : 'https', groupId: 'entry', candidateId: 'entry', networkGeneration: 0,
  );

  @override
  Future<MangaSourceRoutes> sourceRoutes(String instanceId) async => MangaSourceRoutes(
    source: _source, version: _manifest.version, values: {'apiHost': current},
    groups: const [
      MangaPluginRouteGroupDef(prefId: 'apiHost', label: '地区', kind: MangaPluginRouteKind.other, options: [
        MangaPluginRouteOptionDef(value: _primary), MangaPluginRouteOptionDef(value: _backup),
      ]),
    ],
  );

  @override
  List<EndpointGroupSnapshot> routeSnapshots(String instanceId) => [
    endpointRoutes.snapshot(entry, label: '公网', currentCandidateId: 'entry', declared: [('entry', _source.name, host)]),
    ...super.routeSnapshots(instanceId),
  ];

  @override
  Future<void> probeRouteCandidate(String instanceId, String groupId, String candidateId, {Future<void>? cancel}) async {
    singles.add((groupId, candidateId));
    endpointRoutes.record(entry, rttMs: 95, evidence: EndpointEvidenceLevel.connectivity);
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
    await tester.see(find.byType(EndpointRouteSheet));
    expect(find.text('API 线路'), findsOneWidget);
    expect(workspace.probes, 0);
  }

  testWidgets('面板零请求读取 Hub，单条复测只更新对应读数并保留其他候选', (tester) async {
    final live = _LiveWorkspace();
    workspace = live;
    addTearDown(live.endpointRoutes.dispose);
    live.endpointRoutes.record(live.key(_source.instanceId, _primary), rttMs: 735);
    await routes(tester);
    expect(find.text('735ms'), findsWidgets);
    expect(live.singles, isEmpty);
    await tester.tapWhenReady(find.byTooltip('重新测速 备用线路'));
    await tester.pumpAndSettle();
    expect(find.text('95ms'), findsOneWidget);
    expect(find.text('735ms'), findsWidgets);
    await tester.tapWhenReady(find.byTooltip('关闭'));
    await tester.tapWhenReady(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    final row = find.byKey(ValueKey(_source.instanceId));
    expect(find.descendant(of: row, matching: find.text('735ms')), findsOneWidget);
    live.endpointRoutes.select(live.key(_source.instanceId, _backup), previousCandidateId: _primary);
    await tester.tapWhenReady(find.descendant(of: row, matching: find.text('95ms')));
    await tester.see(find.byType(EndpointRouteSheet));
    expect(find.text('恢复自动'), findsOneWidget);
    expect(find.descendant(of: find.byType(EndpointRouteSheet), matching: find.text('95ms')), findsOneWidget);
    expect(live.singles, [('apiHost', _backup)]);
    expect(live.probes, 0);
    expect(live.checks, 0);
    expect(live.reads, [_primary]);
  });

  testWidgets('会话换代后浏览和已打开面板均不回填旧挑战、限流、超时或未测完', (tester) async {
    final live = _LiveWorkspace();
    workspace = live;
    addTearDown(live.endpointRoutes.dispose);
    await open(tester, catalog: false);
    final row = find.byKey(ValueKey(_source.instanceId));
    final sheet = find.byType(EndpointRouteSheet);
    for (final health in [MangaRouteHealth.challengeRequired, MangaRouteHealth.rateLimited,
        MangaRouteHealth.timeout, MangaRouteHealth.unfinished]) {
      live.health = health;
      await tester.tapWhenReady(find.byTooltip('图源体检'));
      final label = find.text(health.label);
      final pill = find.descendant(of: row, matching: label);
      await tester.tapWhenReady(pill);
      await tester.see(find.descendant(of: sheet, matching: label));
      live.configuration++;
      live.endpointRoutes.onBindingsChanged();
      await tester.pumpAndSettle();
      expect(find.descendant(of: sheet, matching: label), findsNothing);
      expect(find.descendant(of: sheet, matching: find.text('未测速')), findsNWidgets(2));
      await tester.tapWhenReady(find.byTooltip('关闭'));
      await tester.pumpAndSettle();
      expect(pill, findsNothing);
    }
    expect(live.singles, isEmpty);
    expect(live.probes, 0);
  });

  testWidgets('手选偏好与独立入口分开，缺目标显示未测速，有目标仅复测入口', (tester) async {
    final manual = _ManualWorkspace();
    workspace = manual;
    addTearDown(manual.endpointRoutes.dispose);
    await open(tester);
    await tester.tapWhenReady(find.byTooltip('线路与测速'));
    await tester.see(find.text('未测速'));
    expect(find.text('仅手动'), findsNWidgets(2));
    expect(find.text('不可达'), findsNothing);
    expect(find.text('重新测速'), findsNothing);
    expect(manual.singles, isEmpty);
    manual.host = 'books.example.org';
    manual.endpointRoutes.onBindingsChanged();
    await tester.tapWhenReady(find.text('重新测速'));
    await tester.see(find.text('95ms'));
    expect(manual.singles, [('entry', 'entry')]);
    expect(manual.probes, 0);
  });

  testWidgets('自托管使用单端点匿名诊断，编辑先关闭面板', (tester) async {
    final live = _LiveWorkspace();
    workspace = live;
    addTearDown(live.endpointRoutes.dispose);
    await open(tester, catalog: false);
    final browse = tester.widget<MangaBrowseView>(find.byType(MangaBrowseView));
    var edited = false;
    const server = _LiveWorkspace.server;
    final sheet = showMangaRouteSheet(tester.element(find.byType(MangaBrowseView)), browse.service,
        server.instanceId, server.displayName, server: server, onEdit: () => edited = true);
    await tester.see(find.text('只检查能否连上，不验证账号'));
    expect(find.textContaining('局域网', findRichText: true), findsOneWidget);
    expect(find.text('books.lan'), findsOneWidget);
    expect(find.text('恢复自动'), findsNothing);
    expect(live.singles, isEmpty);
    await tester.tapWhenReady(find.text('重新测速'));
    await tester.see(find.text('95ms'));
    expect(live.singles, [('entry', 'entry')]);
    await tester.tapWhenReady(find.text('编辑图源'));
    await tester.pumpAndSettle();
    await sheet;
    expect(edited, isTrue);
    expect(find.byType(EndpointRouteSheet), findsNothing);
  });

  Future<MangaService> relaySheet(WidgetTester tester, _RelayWorkspace relay, {bool wait = true}) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final service = MangaService(workspace: relay, publisher: FakePublisher());
    addTearDown(service.dispose);
    final source = relay.manifest.sources.single;
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: const Scaffold(body: SizedBox())));
    unawaited(showMangaRouteSheet(tester.element(find.byType(Scaffold)), service, source.instanceId, source.name, source: source));
    if (wait) await tester.see(find.text('自动切至最快线路'));
    return service;
  }

  testWidgets('同包名的第三方图源在线路面板没有中继开关', (tester) async {
    await relaySheet(tester, _RelayWorkspace(trusted: false));
    expect(find.text('封面大陆中继'), findsNothing);
  });

  testWidgets('扩展变更后线路面板撤下旧包的中继开关，在途点击不能沿用原资格', (tester) async {
    final relay = _RelayWorkspace(trusted: true)..settings = const MangaModuleSettings(coverRelayConsentGiven: true);
    final service = await relaySheet(tester, relay);
    final label = find.text('封面大陆中继');
    final tile = tester.widget<CampusSwitchTile>(find.ancestor(of: label, matching: find.byType(CampusSwitchTile)));
    service.refreshExtensions();
    tile.onChanged(true);
    await tester.pumpAndSettle();
    expect(label, findsNothing);
    expect(relay.submissions, 0);
  });

  testWidgets('面板初读与回前台回读交错，旧结果不生效，首次核对不推进修订', (tester) async {
    final first = Completer<MangaModuleSettings>(), resumed = Completer<MangaModuleSettings>();
    final relay = _RelayWorkspace(trusted: true)..holds.addAll([first, resumed]);
    final service = await relaySheet(tester, relay, wait: false);
    await tester.until(() => relay.holds.length == 1, '首次读取已开始');
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    expect(relay.holds, isEmpty);
    first.complete(const MangaModuleSettings());
    await tester.see(find.text('自动切至最快线路'));
    expect(service.coverRelay.value, isNull);
    resumed.complete(const MangaModuleSettings(coverRelayEnabled: true, coverRelayConsentGiven: true));
    final label = find.text('封面大陆中继');
    await tester.see(label);
    final tile = find.ancestor(of: label, matching: find.byType(CampusSwitchTile));
    expect((tester.widget<CampusSwitchTile>(tile).value, service.coverRelayRevision), (true, 0));
  });

  testWidgets('中继提交后清理报错按存储更新开关，未提交不推进修订，不重试写入', (tester) async {
    final relay = _RelayWorkspace(trusted: true)..settings = const MangaModuleSettings(coverRelayConsentGiven: true);
    final service = await relaySheet(tester, relay);
    final label = find.text('封面大陆中继');
    final tile = find.ancestor(of: label, matching: find.byType(CampusSwitchTile));
    bool enabled() => tester.widget<CampusSwitchTile>(tile).value;
    expect(enabled(), isFalse);
    await tester.tapWhenReady(label);
    await tester.pumpAndSettle();
    expect((enabled(), relay.settings.coverRelayEnabled, service.coverRelayRevision, relay.submissions), (true, true, 1, 1));
    relay.failBeforeCommit = true;
    await tester.tapWhenReady(label);
    await tester.pumpAndSettle();
    expect((enabled(), relay.settings.coverRelayEnabled, service.coverRelayRevision, relay.submissions), (true, true, 1, 2));
  });

  testWidgets('中继保存期间退到后台，恢复按最新授权刷新，值相同时不重复推进修订', (tester) async {
    final relay = _RelayWorkspace(trusted: true)
      ..settings = const MangaModuleSettings(coverRelayConsentGiven: true)
      ..failCleanup = false
      ..cleanup = Completer<void>();
    final service = await relaySheet(tester, relay);
    final label = find.text('封面大陆中继');
    final tile = find.ancestor(of: label, matching: find.byType(CampusSwitchTile));
    bool enabled() => tester.widget<CampusSwitchTile>(tile).value;
    await tester.tapWhenReady(label);
    expect(relay.settings.coverRelayEnabled, isTrue);
    final lifecycle = tester.binding.handleAppLifecycleStateChanged;
    lifecycle(AppLifecycleState.inactive);
    lifecycle(AppLifecycleState.hidden);
    lifecycle(AppLifecycleState.inactive);
    lifecycle(AppLifecycleState.resumed);
    await tester.pump();
    await tester.pump();
    expect((enabled(), service.coverRelayRevision), (true, 1));
    relay.cleanup!.complete();
    await tester.pumpAndSettle();
    expect((enabled(), service.coverRelayRevision), (true, 1));
    lifecycle(AppLifecycleState.inactive);
    relay.settings = relay.settings.copyWith(coverRelayEnabled: false);
    lifecycle(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect((enabled(), service.coverRelayRevision, relay.submissions), (false, 2, 1));
  });

  testWidgets('保存中阻止整层下滑和系统返回，提交后才更新当前行', (tester) async {
    await routes(tester);
    final save = workspace.holdWrite = Completer<void>();
    await tester.tapWhenReady(find.text('备用线路'));
    await tester.pump();
    expect(workspace.current, _primary);
    await tester.flingFrom(tester.getCenter(find.text('主线路')), const Offset(0, 520), 1800);
    await tester.binding.handlePopRoute();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(EndpointRouteSheet), findsOneWidget);
    save.complete();
    await tester.pumpAndSettle();
    expect(workspace.current, _backup);
    await tester.tapWhenReady(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    expect(find.byType(EndpointRouteSheet), findsNothing);
  });

  testWidgets('目录直达线路，测速后只写所选偏好并原地重读', (tester) async {
    await routes(tester);
    expect(find.text('主线路'), findsOneWidget);
    expect(find.text(_primary), findsOneWidget);
    expect(find.text('当前'), findsOneWidget);
    expect(find.text('更多图源设置'), findsOneWidget);
    expect(tester.widget<CampusSwitchTile>(find.byType(CampusSwitchTile)).value, isFalse);
    await tester.tapWhenReady(find.text('重新测速'));
    await tester.see(find.text('142ms'));
    expect(find.text('推荐'), findsOneWidget);
    expect(find.text('需验证'), findsOneWidget);
    expect(find.text('需要网页验证（403）'), findsOneWidget);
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

  testWidgets('手动换线回读保留目录与滚动控件，旧条目不能打开或入架', (tester) async {
    await routes(tester);
    final hold = workspace.holdRead = Completer<void>();
    await tester.tapWhenReady(find.text('备用线路'));
    await tester.pumpAndSettle();
    expect(workspace.reads, [_primary, _backup]);
    await tester.tapWhenReady(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    final title = find.text('星图');
    final add = find.text('加入书架');
    final scroll = Scrollable.of(tester.element(title));
    expect(title.hitTestable(), findsNothing);
    expect(add.hitTestable(), findsNothing);
    expect(tester.getSemantics(add), isSemantics(hasTapAction: false));
    expect(find.byType(CampusLoading), findsNothing);
    hold.complete();
    await tester.pumpAndSettle();
    expect(title, findsNothing);
    expect(Scrollable.of(tester.element(find.text('潮汐'))), same(scroll));
    expect(add.hitTestable(), findsOneWidget);
  });

  testWidgets('连续换线保留非零滚动位置、入架和封面，仅最新目录成功替换时清除覆盖', (tester) async {
    workspace.itemCount = 24;
    await open(tester);
    final title = find.text('卷5');
    final row = find.ancestor(of: title, matching: find.byType(CampusSurface)).first;
    final add = find.descendant(of: row, matching: find.text('加入书架'));
    final badge = find.descendant(of: row, matching: find.text('已在书架'));
    String? cover() => tester.widget<MangaRemoteCover>(find.descendant(of: row, matching: find.byType(MangaRemoteCover))).localPath;
    final scroll = Scrollable.of(tester.element(title));
    scroll.position.jumpTo(280);
    await tester.pumpAndSettle();
    expect(cover(), isNull);
    await tester.tap(add);
    await tester.pumpAndSettle();
    // 同步后从本机书目读到已经入架，还有目录里没有的封面。
    expect(workspace.synced, [('5', false)]);
    expect(badge, findsOneWidget);
    expect(cover(), 'test/fixtures/manga_native/page.png');
    final offset = scroll.position.pixels;
    expect(offset, greaterThan(0));

    await tester.tapWhenReady(find.byTooltip('线路与测速'));
    final first = workspace.holdRead = Completer<void>();
    await tester.tapWhenReady(find.text('备用线路'));
    expect(workspace.reads, [_primary, _backup]);
    final last = workspace.holdRead = Completer<void>();
    await tester.tapWhenReady(find.text('主线路'));
    await tester.tapWhenReady(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    // 在途请求的读写性质仍未知，确认其为可重放的目录 GET 后再按最新选择重读。
    expect(workspace.reads, [_primary, _backup]);
    first.complete();
    await tester.pumpAndSettle();
    expect(workspace.reads, [_primary, _backup, _primary]);
    expect(Scrollable.of(tester.element(title)), same(scroll));
    expect(scroll.position.pixels, offset);
    expect(badge, findsOneWidget);
    expect(cover(), 'test/fixtures/manga_native/page.png');
    expect(add, findsNothing);
    expect(tester.widget<CampusSurface>(row).onTap, isNull);

    // 同一编号在新快照中未收藏，不能继续沿用旧的入架标记。
    last.complete();
    await tester.pumpAndSettle();
    expect(Scrollable.of(tester.element(title)), same(scroll));
    expect(scroll.position.pixels, offset);
    expect(badge, findsNothing);
    expect(cover(), isNull);
    expect(add.hitTestable(), findsOneWidget);
  });

  testWidgets('远端目录本页排序、标签和状态筛选及重置均保留入架标记与本机封面', (tester) async {
    workspace.itemCount = 2;
    await open(tester);
    final title = find.text('星图');
    final other = find.text('卷2');
    final row = find.ancestor(of: title, matching: find.byType(CampusSurface)).first;
    final add = find.descendant(of: row, matching: find.text('加入书架'));
    final filter = find.byTooltip('筛选');
    final apply = find.text('应用筛选');
    void expectAdded() {
      expect(find.descendant(of: row, matching: find.text('已在书架')), findsOneWidget);
      expect(add, findsNothing);
      final cover = find.descendant(of: row, matching: find.byType(MangaRemoteCover));
      expect(tester.widget<MangaRemoteCover>(cover).localPath, 'test/fixtures/manga_native/page.png');
      expect(workspace.reads, [_primary]);
    }

    await tester.tap(add);
    await tester.pumpAndSettle();
    expectAdded();
    expect(tester.getTopLeft(title).dy, lessThan(tester.getTopLeft(other).dy));

    await tester.tapWhenReady(filter);
    await tester.tapWhenReady(find.text('默认排序'));
    await tester.tapWhenReady(find.text('标题'));
    await tester.tapWhenReady(apply);
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(title).dy, greaterThan(tester.getTopLeft(other).dy));
    expectAdded();

    await tester.tapWhenReady(filter);
    final tags = find.descendant(of: find.byType(MangaSheet), matching: find.byType(TextField));
    await tester.see(tags);
    await tester.enterText(tags, '科幻');
    await tester.tapWhenReady(apply);
    await tester.pumpAndSettle();
    expect(other, findsNothing);
    expectAdded();

    await tester.tapWhenReady(filter);
    await tester.tapWhenReady(find.text('重置'));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(title).dy, lessThan(tester.getTopLeft(other).dy));
    expectAdded();

    await tester.tapWhenReady(filter);
    await tester.tapWhenReady(find.text('全部状态'));
    await tester.tapWhenReady(find.text('已完结'));
    await tester.tapWhenReady(apply);
    await tester.pumpAndSettle();
    expect(other, findsNothing);
    expectAdded();
  });

  testWidgets('同页回读失败和重试期间保留入架覆盖，改词立即清空', (tester) async {
    workspace.settings = workspace.settings.copyWith(defaultCategoryId: 0);
    await open(tester);
    await tester.tap(find.text('加入书架'));
    await tester.pumpAndSettle();
    final badge = find.text('已在书架');
    expect(badge, findsOneWidget);
    workspace.failures.add(MangaErrorCode.network);
    await tester.tap(find.text('搜索'));
    await tester.pumpAndSettle();
    expect(find.text('刷新失败，仍显示上次结果'), findsOneWidget);
    expect(badge, findsOneWidget);
    final row = find.ancestor(of: badge, matching: find.byType(CampusSurface)).first;
    expect(tester.widget<CampusSurface>(row).onTap, isNull);
    final retry = workspace.holdRead = Completer<void>();
    await tester.tap(find.text('重试'));
    await tester.pump();
    expect(find.text('刷新失败，仍显示上次结果'), findsOneWidget);
    expect(find.text('停止'), findsOneWidget);
    expect(find.text('重试'), findsNothing);
    expect(badge, findsOneWidget);
    workspace.failures.add(MangaErrorCode.network);
    retry.complete();
    await tester.pumpAndSettle();
    expect(find.text('重试'), findsOneWidget);
    expect(badge, findsOneWidget);
    await tester.tapWhenReady(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('刷新失败，仍显示上次结果'), findsNothing);
    final changed = workspace.holdRead = Completer<void>();
    await tester.enterText(find.byType(TextField), '新词');
    await tester.tap(find.text('搜索'));
    await tester.pump();
    expect(badge, findsNothing);
    expect(find.text('星图'), findsNothing);
    expect(find.byType(CampusLoading), findsOneWidget);
    changed.complete();
    await tester.pumpAndSettle();
    expect(find.text('加入书架').hitTestable(), findsOneWidget);
  });

  testWidgets('同词回读禁用按住的入架按钮，新快照不接受旧行操作', (tester) async {
    workspace.settings = workspace.settings.copyWith(defaultCategoryId: 0);
    await open(tester);
    await tester.enterText(find.byType(TextField), '星');
    await tester.tap(find.text('搜索'));
    await tester.pumpAndSettle();
    final row = find.ancestor(of: find.text('星图'), matching: find.byType(CampusSurface)).first;
    final add = mangaActionButton('加入书架');
    final oldOpen = tester.widget<CampusSurface>(row).onTap!;
    final oldAdd = tester.widget<ButtonStyleButton>(add).onPressed!;
    final hold = workspace.holdRead = Completer<void>();
    final finger = await tester.startGesture(tester.getCenter(add), pointer: 1);
    await tester.tap(find.text('搜索'), pointer: 2);
    oldOpen();
    await tester.pump();
    expect(workspace.reads, [_primary, _primary, _primary]);
    expect(tester.widget<CampusSurface>(row).onTap, isNull);
    expect(tester.widget<ButtonStyleButton>(add).onPressed, isNull);
    await finger.up();
    await tester.pump();
    expect(workspace.synced, isEmpty);

    hold.complete();
    await tester.pumpAndSettle();
    oldAdd();
    oldOpen();
    await tester.pump();
    expect(workspace.synced, isEmpty);
    await tester.tap(add);
    await tester.pumpAndSettle();
    expect(workspace.synced, [('1', true)]);

    final refresh = workspace.holdRead = Completer<void>();
    await tester.tap(find.text('搜索'));
    await tester.pump();
    expect(find.text('已在书架'), findsOneWidget);
    expect(add, findsNothing);
    refresh.complete();
    await tester.pumpAndSettle();
    expect(find.text('已在书架'), findsNothing);
    expect(add.hitTestable(), findsOneWidget);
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
    await tester.tapWhenReady(find.text('重新测速'));
    await tester.tapWhenReady(find.text('切回'));
    await tester.pumpAndSettle();
    expect(workspace.reverts, 1);
    expect(workspace.reads, [_primary, _backup, _primary]);
    expect(workspace.probes, 1);
  });

  // 和扩展的只读批次进度不同，测速中的 mangaAction 必须仍能点按。
  Future<void> stopProbe(WidgetTester tester, String label) async {
    final text = find.text(label);
    await tester.see(text);
    final button = find.ancestor(of: text, matching: find.byWidgetPredicate((w) => w is ButtonStyleButton));
    expect(tester.widget<ButtonStyleButton>(button).onPressed, isNotNull);
    expect(find.descendant(of: button, matching: find.byType(CampusLoader)), findsOneWidget);
    expect(button.hitTestable(), findsOneWidget);
    await tester.tap(button);
    await tester.pump();
  }

  testWidgets('停止与退到后台都取消在途测速，恢复前台不重启', (tester) async {
    workspace.waitForCancel = true;
    await routes(tester);
    await tester.tapWhenReady(find.text('重新测速'));
    await tester.see(find.text('停止 0/2'));
    expect(tester.getSemantics(find.text('停止 0/2')), isSemantics(hasTapAction: true));
    await tester.tapWhenReady(find.text('停止 0/2'));
    await tester.see(find.text('重新测速'));
    expect(workspace.cancelled, 1);
    await tester.tapWhenReady(find.text('重新测速'));
    await tester.see(find.text('停止 0/2'));
    final change = tester.binding.handleAppLifecycleStateChanged;
    change(AppLifecycleState.inactive);
    change(AppLifecycleState.hidden);
    change(AppLifecycleState.inactive);
    change(AppLifecycleState.resumed);
    await tester.see(find.text('重新测速'));
    expect(workspace.cancelled, 2);
    expect(workspace.probes, 2);
    expect(workspace.reads, [_primary]);
  });

  testWidgets('锁屏与关闭都取消测速，解锁不恢复旧任务', (tester) async {
    workspace.waitForCancel = true;
    await routes(tester);
    final service = tester.widget<MangaRouteSheet>(find.byType(MangaRouteSheet)).service;
    service.mangaPinEnabled = true;
    service.reportAccess(service, unlocked: true);
    await tester.tapWhenReady(find.text('重新测速'));
    service.reportAccess(service, unlocked: false);
    await tester.see(find.text('重新测速'));
    expect(workspace.cancelled, 1);
    service.reportAccess(service, unlocked: true);
    await tester.tapWhenReady(find.text('重新测速'));
    await tester.tapWhenReady(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    expect(workspace.cancelled, 2);
    expect(workspace.probes, 2);
  });

  testWidgets('同一目录回读超时保留旧行，顶栏可以停止测速', (tester) async {
    workspace.settings = workspace.settings.copyWith(autoSwitchFastestRoute: true);
    await open(tester);
    workspace.failures.add(MangaErrorCode.timeout);
    workspace.waitForCancel = true;
    await tester.tapWhenReady(find.text('搜索'));
    final stop = find.byTooltip('停止测速');
    await tester.see(stop);
    expect(find.text('星图'), findsOneWidget);
    expect(find.text('加入书架').hitTestable(), findsNothing);
    await tester.tap(stop);
    await tester.see(find.text('重试'));
    expect(workspace.cancelled, 1);
    expect(workspace.reads, [_primary, _primary]);
  });

  testWidgets('目录超时自动测速时可点停止，取消一次并保留原错误和重试入口', (tester) async {
    workspace.settings = workspace.settings.copyWith(autoSwitchFastestRoute: true);
    workspace.failures.add(MangaErrorCode.timeout);
    workspace.waitForCancel = true;
    await open(tester, catalog: false);
    await tester.tapWhenReady(find.text(_source.name));
    final stop = find.text('停止测速');
    await tester.see(stop);
    expect(tester.getSemantics(stop), isSemantics(hasTapAction: true));
    expect(workspace.failovers, 1);
    expect(workspace.cancelled, 0);
    await stopProbe(tester, '停止测速');
    await tester.see(find.text('重试'));
    expect(stop, findsNothing);
    expect(find.text('连接超时，请重试'), findsOneWidget);
    expect(find.text('线路与测速'), findsOneWidget);
    expect(workspace.cancelled, 1);
    expect(workspace.failovers, 1);
    expect(workspace.current, _primary);
    expect(workspace.reads, [_primary]);
    expect(workspace.writes, isEmpty);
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
    await tester.tapWhenReady(find.text('切线'));
    await tester.see(find.byType(EndpointRouteSheet));
  });

  testWidgets('GET 自动切到需 POST 的备站后提示手动刷新，点击重试才解除只读限制', (tester) async {
    workspace.settings = workspace.settings.copyWith(autoSwitchFastestRoute: true);
    workspace.failures.add(MangaErrorCode.timeout);
    workspace.backupUsesPost = true;
    await open(tester);
    expect(workspace.replays, [false, true]);
    expect(find.text('线路已更改，请手动刷新'), findsOneWidget);
    await tester.tapWhenReady(find.text('重试'));
    await tester.see(find.text('潮汐'));
    expect(workspace.replays, [false, true, false]);
    expect(workspace.failovers, 1);
  });

  testWidgets('限流后保留原线路，不自动探测或重读', (tester) async {
    workspace.settings = workspace.settings.copyWith(autoSwitchFastestRoute: true);
    workspace.failures.add(MangaErrorCode.rateLimited);
    await open(tester);
    expect(find.text('重试'), findsOneWidget);
    expect(workspace.reads, [_primary]);
    expect(workspace.failovers, 0);
  });

  testWidgets('开启自动切换也不因认证失败自动测速', (tester) async {
    workspace.settings = workspace.settings.copyWith(autoSwitchFastestRoute: true);
    workspace.failures.add(MangaErrorCode.unauthorized);
    await open(tester);
    expect(find.text('重试'), findsOneWidget);
    expect(workspace.reads, [_primary]);
    expect(workspace.failovers, 0);
  });

  testWidgets('仅本机模式主动浏览超时，已开启自动切换时可以测速并换线', (tester) async {
    workspace.settings = workspace.settings.copyWith(autoSwitchFastestRoute: true);
    workspace.failures.add(MangaErrorCode.timeout);
    await open(tester, network: _Local());
    expect(find.text('潮汐'), findsOneWidget);
    expect(workspace.reads, [_primary, _backup]);
    expect(workspace.failovers, 1);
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

  testWidgets('图源体检仅在点击时启动，行内显示延迟，从图源操作进入线路与测速', (tester) async {
    await open(tester, catalog: false);
    await tester.tapWhenReady(find.byTooltip('图源体检'));
    final row = find.byKey(ValueKey(_source.instanceId));
    await tester.see(find.descendant(of: row, matching: find.text('142ms')));
    expect(find.byType(EndpointRouteSheet), findsNothing);
    await tester.tapWhenReady(find.descendant(of: row, matching: find.byTooltip('图源操作')));
    await tester.tapWhenReady(find.text('线路与测速'));
    await tester.see(find.byType(EndpointRouteSheet));
    expect(find.text('API 线路'), findsOneWidget);
    expect(workspace.checks, 1);
    expect(workspace.probes, 0);
    expect(workspace.reads, isEmpty);
  });

  testWidgets('体检未发出的图源独立计数，行内不显示联网限制', (tester) async {
    workspace.skipped = true;
    await open(tester, catalog: false);
    await tester.tapWhenReady(find.byTooltip('图源体检'));
    final row = find.byKey(ValueKey(_source.instanceId));
    await tester.see(find.descendant(of: row, matching: find.text('未测完')));
    expect(find.text('1 个未测完'), findsOneWidget);
    expect(find.text('联网已限制'), findsNothing);
    expect(find.text('图源可用 0/1'), findsNothing);
  });

  testWidgets('图源体检逐项显示，停止后保留已完成结果', (tester) async {
    workspace.waitForCancel = true;
    await open(tester, catalog: false);
    await tester.tapWhenReady(find.byTooltip('图源体检'));
    await tester.see(find.text('142ms'));
    await tester.tapWhenReady(find.byTooltip('停止体检'));
    await tester.see(find.byTooltip('图源体检'));
    expect(workspace.cancelled, 1);
    expect(find.text('142ms'), findsOneWidget);
  });

  testWidgets('线路面板在真实字体和窄屏大字下完整展示域名、测速和验证状态', (tester) async {
    await loadCampusFonts(tester);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final service = MangaService(workspace: workspace, publisher: FakePublisher());
    addTearDown(service.dispose);
    for (final family in ['Maple Mono NF CN', fontPacks['serif']!.family]) {
      for (final width in [320.0, 360.0, 411.0]) {
        tester.view.physicalSize = Size(width, 720);
        for (final scale in [1.0, 1.3, 2.0]) {
          final scene = '$family ${width}dp ×$scale';
          await tester.pumpWidget(MaterialApp(
            theme: campusTheme(fontFamily: family),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
              child: child!,
            ),
            home: Scaffold(
              body: Align(
                alignment: Alignment.bottomCenter,
                child: MangaRouteSheet(service: service, instanceId: _source.instanceId, sourceName: _source.name),
              ),
            ),
          ));
          await tester.pumpAndSettle();
          await tester.tap(find.text('重新测速'));
          await tester.pumpAndSettle();
          for (final (host, labels) in [
            (_primary, ['主线路', '当前', '需验证', '需要网页验证（403）']),
            (_backup, ['备用线路', '推荐', '142ms']),
          ]) {
            final row = find.byKey(ValueKey(('apiHost', host)));
            await tester.scrollUntilVisible(row, 120);
            await tester.pumpAndSettle();
            final rect = tester.getRect(row);
            expect(rect.height, greaterThanOrEqualTo(kMinInteractiveDimension), reason: scene);
            for (final label in [host, ...labels]) {
              final item = find.descendant(of: row, matching: find.byWidgetPredicate(
                (w) => w is Text && w.data?.replaceAll('\u200b', '') == label,
              ));
              final box = tester.getRect(item);
              expect(rect.contains(box.topLeft) && rect.contains(box.bottomRight), isTrue, reason: '$scene $label');
              final paragraph = find.descendant(of: item, matching: find.byType(RichText));
              expect(tester.renderObject<RenderParagraph>(paragraph).didExceedMaxLines, isFalse, reason: '$scene $label');
            }
            expect(scanTexts(tester).where((issue) => issue.text == host || labels.contains(issue.text)), isEmpty, reason: scene);
          }
          expect(tester.takeException(), isNull, reason: scene);
          await tester.pumpWidget(const SizedBox.shrink());
        }
      }
    }
    expect(workspace.writes, isEmpty);
  });
}
