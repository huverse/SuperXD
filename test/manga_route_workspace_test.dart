import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:superxd/device/manga_signed_verifier.dart';
import 'package:superxd/device/signed_content.dart';
import 'package:superxd/domain/endpoint_route.dart';
import 'package:superxd/domain/manga_challenge.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_route_probe.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/gateway/endpoint_route_hub.dart';
import 'package:superxd/gateway/manga/manga_gateway_workspace.dart';
import 'package:superxd/local/manga_remote_vault.dart';
import 'package:superxd/local/manga_source_vault.dart';

import 'content_signing_support.dart';

const _lines = ['primary', 'backup', 'spare'];
final _repo = Uri.https('repo.example.org', '/catalog.json');
final _package = _repo.resolve('routes.sxdmanga');
final _plainPackage = _repo.resolve('plain.sxdmanga');
final _manualPackage = _repo.resolve('manual.sxdmanga');
final _server = Uri.https('shelf.example.org', '/opds/feed');
final _plainManifest = MangaPluginManifest.decode({
  'id': 'org.example.plain', 'name': '无线路扩展', 'version': '1.0.0', 'apiVersion': 1, 'license': 'MIT',
  'pacing': {'requests': 30, 'windowMs': 1000},
  'network': [
    {'origin': 'https://plain.example.org', 'pathPrefix': '/feed', 'methods': ['GET'], 'purpose': 'metadata'},
  ],
  'sources': [
    {'stableId': 'feed', 'name': '无线路图源', 'language': 'zh', 'rating': 'teen', 'capabilities': ['popular']},
  ],
});
final _manualManifest = MangaPluginManifest.decode({
  ..._plainManifest.toJson(), 'id': 'org.example.manual',
  'sources': [
    {
      ..._plainManifest.sources.single.toJson(),
      'preferences': [
        {'id': 'region', 'type': 'choice', 'label': '地区', 'options': ['a', 'b']},
      ],
    },
  ],
});
const _plainScript = 'defineMangaSource({popular:()=>({type:"Done",value:{items:[]}})});';
final _manifest = MangaPluginManifest.decode({
  'id': 'org.example.routes', 'name': '合成线路', 'version': '1.0.0', 'apiVersion': 1, 'license': 'MIT',
  'pacing': {'requests': 30, 'windowMs': 1000},
  'network': [
    for (final line in _lines)
      {'origin': 'https://$line.example.org', 'pathPrefix': '/api', 'methods': ['GET', 'POST'], 'purpose': 'metadata'},
  ],
  'sources': [
    {
      'stableId': 'main', 'name': '合成图源', 'language': 'zh', 'rating': 'teen',
      'capabilities': ['popular', 'latest', 'search', 'chapters'],
      'preferences': [
        {'id': 'api', 'type': 'choice', 'label': '目录', 'options': _lines},
        {'id': 'variant', 'type': 'text', 'label': '文字'},
        {'id': 'token', 'type': 'text', 'label': '访问码', 'sensitive': true},
      ],
      'routes': [
        {
          'prefId': 'api', 'label': '目录线路', 'kind': 'api',
          'options': [
            for (final line in _lines)
              {
                'value': line, 'probeUri': 'https://$line.example.org/api/ping', 'purpose': 'metadata',
                'responseFormat': 'jsonItems',
              },
          ],
        },
      ],
    },
  ],
});
final _id = _manifest.sources.single.instanceId;
const _script = '''
const done = {type:"Done",value:{items:[{key:"book",title:"样本"}]}};
const get = line => ({type:"NeedHttp",plan:{method:"GET",uri:"https://"+line+".example.org/api/cate"},continuation:true});
const post = {type:"NeedHttp",plan:{method:"POST",uri:"https://primary.example.org/api/graphql",
  body:JSON.stringify({query:"query { list }"})},continuation:true};
defineMangaSource({
  popular:input=>({type:"Done",value:{items:[{key:"book",title:input.preferences.api}]}}),
  search:({query,preferences},state)=>{
    if (query==="changed") return state ? done : preferences.api==="primary" ? get("primary") : post;
    if (query==="fake" || state && query==="reported") return {type:"Fail",code:"network"};
    if (query==="mixed" || query==="graph") return state ? get("primary") : query==="mixed" ? get("backup") : post;
    return state ? done : get(query==="reported" ? "primary" : query);
  },
  latest:(_,state)=>state ? done : post,
  chapters:()=>({type:"Done",value:[{key:"first",title:"样本章"}]})
});
''';

class _Policy extends ChangeNotifier implements NetworkPolicy {
  NetworkMode _mode = NetworkMode.online;
  bool _browse = true;
  bool _extensions = true;
  void denyExtensions() {
    _extensions = false;
    notifyListeners();
  }
  void denyBrowse() {
    _browse = false;
    notifyListeners();
  }
  set mode(NetworkMode value) {
    _mode = value;
    notifyListeners();
  }

  @override
  bool allows(NetworkService service) =>
      (_extensions || service != NetworkService.mangaExtensions) &&
      (_browse || service != NetworkService.mangaBrowse) && networkModeAllows(_mode, service);
}

Matcher _error(MangaErrorCode code) => throwsA(isA<MangaRemoteException>().having((e) => e.code, 'code', code));

void main() {
  late TestSigning keys;
  late List<int> package;
  late List<int> plainPackage;
  late List<int> manualPackage;
  late List<int> catalog;
  setUpAll(() async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    keys = await TestSigning.create();
    package = ZipEncoder().encode(Archive()
      ..add(ArchiveFile.string('manifest.json', jsonEncode(_manifest.toJson())))
      ..add(ArchiveFile.string('index.js', _script))
      ..add(ArchiveFile.string('LICENSE', _manifest.license)));
    List<int> pack(MangaPluginManifest manifest) => ZipEncoder().encode(Archive()
      ..add(ArchiveFile.string('manifest.json', jsonEncode(manifest.toJson())))
      ..add(ArchiveFile.string('index.js', _plainScript))
      ..add(ArchiveFile.string('LICENSE', manifest.license)));
    plainPackage = pack(_plainManifest);
    manualPackage = pack(_manualManifest);
    catalog = utf8.encode(jsonEncode(await keys.seal({
      'format': 1, 'version': 1, 'publishedAt': '2025-01-01T00:00:00Z',
      'plugins': [
        {
          'id': _manifest.id, 'version': _manifest.version.toString(), 'url': _package.toString(),
          'sha256': sha256.convert(package).toString(), 'size': package.length,
        },
        {
          'id': _plainManifest.id, 'version': _plainManifest.version.toString(), 'url': _plainPackage.toString(),
          'sha256': sha256.convert(plainPackage).toString(), 'size': plainPackage.length,
        },
        {
          'id': _manualManifest.id, 'version': _manualManifest.version.toString(), 'url': _manualPackage.toString(),
          'sha256': sha256.convert(manualPackage).toString(), 'size': manualPackage.length,
        },
      ],
    }, SignedContent.mangaPlugin, [keys.offline])));
  });

  late Directory root;
  late EndpointRouteHub hub;
  late _Policy policy;
  late MemoryMangaRemoteVault vault;
  late MemoryMangaSourceVault sourceVault;
  late MangaWorkspacePort workspace;
  late bool foreground;
  final probes = <http.Request>[];
  Future<void> Function(Uri)? onRequest;
  http.Response Function(http.Request)? onCatalog;
  Future<void> Function()? onWidget;

  EndpointGroupSnapshot currentRoute() {
    final path = '${root.path}/manga.db';
    return hub.snapshot(EndpointRouteKey(
      scope: EndpointScope.mangaSource, serviceId: _id, workspaceId: path,
      workspaceGeneration: hub.workspaceGeneration(EndpointScope.mangaSource, path),
      operation: 'metadata', protocol: 'https', groupId: 'api', candidateId: 'primary',
      packageRevision: sha256.convert(package).toString(), configurationRevision: 1,
      networkGeneration: hub.networkGeneration,
    ));
  }

  Future<void> open({bool background = false}) async {
    workspace = await openMangaGatewayWorkspace(
      root, network: policy, routeHub: hub, vault: vault, sourceVault: sourceVault,
      background: background, isForeground: () => foreground,
      onWidgetChanged: (_) async => onWidget?.call(),
      envelopeVerifier: DeviceMangaSignedVerifier(keys: keys.keys),
      client: MockClient((request) async {
        if (request.url == _repo) return http.Response.bytes(catalog, 200);
        if (request.url == _package) return http.Response.bytes(package, 200);
        if (request.url == _plainPackage) return http.Response.bytes(plainPackage, 200);
        if (request.url == _manualPackage) return http.Response.bytes(manualPackage, 200);
        probes.add(request);
        await onRequest?.call(request.url);
        if (onCatalog != null && request.url.path != '/api/ping') return onCatalog!(request);
        if (request.url == _server) return http.Response('', 200);
        return http.Response('{"items":[]}', request.url.host == 'backup.example.org' ? 200 : 502);
      }),
    );
    addTearDown(workspace.close);
  }

  setUp(() async {
    root = await Directory.systemTemp.createTemp('manga-routes-');
    addTearDown(() => root.delete(recursive: true));
    hub = EndpointRouteHub();
    addTearDown(hub.dispose);
    policy = _Policy();
    addTearDown(policy.dispose);
    vault = MemoryMangaRemoteVault();
    sourceVault = MemoryMangaSourceVault();
    foreground = true;
    probes.clear();
    onRequest = null;
    onCatalog = null;
    onWidget = null;
    await open();
    await workspace.addExtensionRepo(_repo, consent: true);
    await workspace.installPlugin((await workspace.extensionRepos()).single.id, _manifest.id);
    await workspace.saveSourcePreferences(_id, {'variant': '简体', 'token': 'synthetic-source'});
    await workspace.saveSourceSession(_id, MangaChallengeSession.sanitize(
      rawCookies: {'primary.example.org': 'fixture=session'},
      allowedHosts: {'primary.example.org'}, rawUserAgent: 'fixture-browser',
    )!);
    expect(probes, isEmpty);
  });

  Future<void> enableAuto() async {
    await workspace.saveModuleSettings((await workspace.moduleSettings()).copyWith(autoSwitchFastestRoute: true));
  }

  Future<void> addServer() => workspace.saveRemoteServer(MangaRemoteServerConfig(
    instanceId: 'shelf', displayName: '自托管书库', kind: MangaRemoteKind.opds, origin: _server,
    authKind: MangaRemoteAuthKind.bearer, secret: 'synthetic-server',
  ));

  void checkAnonymous() {
    for (final request in probes) {
      expect(request.url.scheme, 'https');
      expect(request.url.hasQuery, isFalse);
      expect(request.followRedirects, isFalse);
      expect(request.headers.containsKey('cookie'), isFalse);
      expect(request.headers.containsKey('authorization'), isFalse);
      expect(request.headers.values, isNot(contains('fixture-browser')));
      expect(request.headers.values.join(' '), isNot(contains('synthetic-')));
      expect(request.bodyBytes, isEmpty);
    }
  }

  test('打开只读本机快照，复测只请求选中行，恢复自动清除手选且保留其它偏好', () async {
    await addServer();
    await workspace.installPlugin((await workspace.extensionRepos()).single.id, _plainManifest.id);
    final port = workspace as MangaEndpointPort;
    for (final id in [_id, 'shelf', _plainManifest.sources.single.instanceId]) {
      await port.prepareRouteSnapshots(id);
    }
    expect(probes, isEmpty);
    EndpointGroupSnapshot group() => port.routeSnapshots(_id).single;
    expect(group().candidates.map((e) => e.candidateId), _lines);
    await port.probeRouteCandidate(_id, 'api', 'backup');
    expect(probes.single.url.host, 'backup.example.org');
    expect(group().candidates[1].status, EndpointHealthStatus.available);
    expect(group().candidates.first.status, EndpointHealthStatus.unknown);
    for (final id in ['shelf', _plainManifest.sources.single.instanceId]) {
      expect(port.routeSnapshots(id).single.label, '公网');
      await port.probeRouteCandidate(id, 'entry', 'entry');
      expect(port.routeSnapshots(id).single.candidates.single.probedAt, isNotNull);
    }
    checkAnonymous();
    await workspace.saveSourcePreferences(_id, {'api': 'backup'});
    expect(group().selectionOrigin, EndpointSelectionOrigin.manual);
    await port.resetSourceRoutes(_id, expectedVersion: _manifest.version);
    expect(group().currentCandidateId, 'primary');
    await workspace.close();
    await open();
    final restored = workspace as MangaEndpointPort;
    await restored.prepareRouteSnapshots(_id);
    expect(restored.routeSnapshots(_id).single.selectionOrigin, EndpointSelectionOrigin.auto);
    expect((await workspace.sourcePreferences(_id))['variant'], '简体');
    expect(probes, hasLength(3));
  });

  test('手动测速默认只推荐，开启后切换重建连接器，重开库保留线路且可切回', () async {
    expect((workspace as EndpointRouteProvider).endpointRoutes, same(hub));
    final routes = await workspace.sourceRoutes(_id);
    expect(routes.groups.single.prefId, 'api');
    expect(routes.values, {'api': 'primary', 'variant': '简体'});
    expect(await workspace.tryAutoFailoverRoute(_id), isNull);
    expect(probes, isEmpty);
    final preview = await workspace.probeSourceRoutes(_id);
    expect(preview.autoSwitched, isFalse);
    expect(preview.groups.single.recommendedValue, 'backup');
    expect(preview.groups.single.switchedToValue, isNull);
    expect(probes.map((r) => (r.method, r.url)), unorderedEquals([
      for (final line in _lines) ('GET', Uri.https('$line.example.org', '/api/ping')),
    ]));
    checkAnonymous();
    Future<String> catalogRoute() async => (await workspace.browseSource(_id)).items.single.title;
    expect(await catalogRoute(), 'primary');
    await enableAuto();
    final report = await workspace.probeSourceRoutes(_id);
    expect(report.autoSwitched, isTrue);
    expect(report.groups.single.previousValue, 'primary');
    expect(report.groups.single.switchedToValue, 'backup');
    expect(await catalogRoute(), 'backup');
    await workspace.close();
    await open();
    expect((await workspace.moduleSettings()).autoSwitchFastestRoute, isTrue);
    expect((await workspace.sourceRoutes(_id)).values['api'], 'backup');
    await workspace.revertSourceRoutes(report);
    expect(await catalogRoute(), 'primary');
    expect(await workspace.sourcePreferences(_id), {'api': 'primary', 'variant': '简体', 'token': 'synthetic-source'});
    expect(await workspace.hasSourceSession(_id), isTrue);
    expect(probes, hasLength(6));
  });

  test('目录步骤请求了 POST 时不允许换线自动重放', () async {
    await enableAuto();
    await expectLater(workspace.browseSource(_id, latest: true), throwsA(
      isA<MangaRemoteException>().having((e) => e.statusCode, 'status', 502)
          .having((e) => e.canFailoverRoute, 'canFailoverRoute', isFalse),
    ));
    expect(probes.single.method, 'POST');
    expect(const MangaRemoteException('目录不存在', statusCode: 404).canFailoverRoute, isFalse);
    expect(const MangaRemoteException('临时失败', statusCode: 502).canFailoverRoute, isFalse);
  });

  Future<MangaRemoteException> failedSearch(String query) async {
    try {
      await workspace.browseSource(_id, query: query);
      fail('预期目录故障');
    } on MangaRemoteException catch (error) {
      return error;
    }
  }

  test('GET 故障换线后脚本改发 GraphQL，自动重读在派发前拒绝，仅手动重试允许 POST', () async {
    await enableAuto();
    final failure = await failedSearch('changed');
    expect(failure.canFailoverRoute, isTrue);
    final report = await workspace.tryAutoFailoverRoute(_id, failure: failure);
    expect(report?.groups.single.switchedToValue, 'backup');
    final before = probes.length;
    await expectLater(workspace.browseSource(_id, query: 'changed', readOnlyReplay: true), throwsA(
      isA<MangaRemoteException>().having((e) => e.hasPost, 'hasPost', isTrue)
          .having((e) => e.code, 'code', MangaErrorCode.restricted)
          .having((e) => e.canFailoverRoute, 'canFailoverRoute', isFalse),
    ));
    expect(probes, hasLength(before));
    expect(probes.every((r) => r.method == 'GET'), isTrue);
    onCatalog = (_) => http.Response('{}', 200);
    expect((await workspace.browseSource(_id, query: 'changed')).hasPost, isTrue);
    expect(probes.last.method, 'POST');
  });

  for (final status in [200, 502]) {
    test('从备用切至第三条时，备用 GET 返回 $status 保留历史来源且不能再换线', () async {
      await enableAuto();
      await workspace.saveSourcePreferences(_id, {'api': 'backup'});
      final sent = Completer<void>(), release = Completer<void>();
      onRequest = (_) {
        sent.complete();
        return release.future;
      };
      onCatalog = (_) => http.Response('{}', status);
      final reading = workspace.browseSource(_id, query: 'backup');
      try {
        await sent.future.timeout(const Duration(seconds: 5));
        await workspace.saveSourcePreferences(_id, {'api': 'spare'});
      } finally {
        release.complete();
      }
      if (status == 200) {
        final page = await reading;
        expect(page.provenance?.candidateId, 'backup');
        expect(page.replayEligible, isTrue);
      } else {
        await expectLater(reading, throwsA(isA<MangaRemoteException>()
            .having((e) => e.provenance?.candidateId, 'candidate', 'backup')
            .having((e) => e.replayEligible, 'replayEligible', isTrue)
            .having((e) => e.canFailoverRoute, 'canFailoverRoute', isFalse)));
      }
      expect(probes, hasLength(1));
    });
  }

  test('真实目录读取保留操作、包和线路，GraphQL 成功也不具备自动重放资格', () async {
    onCatalog = (_) => http.Response('{}', 200);
    final page = await workspace.browseSource(_id, query: 'primary');
    expect(page.replayEligible, isTrue);
    expect(page.sendPhase, MangaSendPhase.postSend);
    expect(page.provenance?.operation, 'search');
    expect(page.provenance?.packageRevision, sha256.convert(package).toString());
    expect(page.provenance?.configurationRevision, greaterThan(0));
    expect(page.provenance?.uniqueRouteGroup, 'api');
    expect(page.provenance?.candidateId, 'primary');
    await workspace.syncSourceManga(_id, page.items.single);
    final known = await workspace.browseSource(_id, latest: true);
    expect(known.items.single.inLibrary, isTrue);
    expect(known.hasPost, isTrue);
    expect(known.provenance?.operation, 'latest');
    expect(known.replayEligible, isFalse);
    expect((await failedSearch('reported')).replayEligible, isFalse);
  });

  test('跨组和先 POST 再 GET 的临时故障不自动重读', () async {
    await enableAuto();
    onCatalog = (r) => http.Response('{}', r.url.host == 'backup.example.org' || r.method == 'POST' ? 200 : 502);
    for (final query in ['graph', 'mixed']) {
      final failed = await failedSearch(query);
      expect(failed.statusCode, 502);
      expect(failed.hasPost, query == 'graph');
      if (query == 'mixed') expect(failed.provenance?.uniqueRouteGroup, isNull);
      expect(failed.replayEligible, isFalse);
      expect(await workspace.tryAutoFailoverRoute(_id, failure: failed), isNull);
    }
    expect(probes, hasLength(4));
  });

  test('收到认证、验证、限流或策略拒绝时不给换线凭据', () async {
    await enableAuto();
    for (final status in [401, 403, 500, 502, 503, 429]) {
      onCatalog = (_) => http.Response(switch (status) {
        500 => '<title>Just a moment</title>',
        503 => '<html>Verify</html>',
        _ => '',
      }, status, headers: {if (status == 502) 'cf-mitigated': 'challenge'});
      final failed = await failedSearch('primary');
      expect(failed.statusCode, status);
      expect(failed.sendPhase, MangaSendPhase.postSend);
      if (status >= 500) expect(failed.code, MangaErrorCode.challengeRequired);
      expect(failed.replayEligible, isFalse);
      expect(await workspace.tryAutoFailoverRoute(_id, failure: failed), isNull);
    }
    policy.denyBrowse();
    final denied = await failedSearch('primary');
    expect(denied.sendPhase, MangaSendPhase.preSend);
    expect(denied.replayEligible, isFalse);
    expect(probes, hasLength(6));
  });

  test('用户取消已发出的目录 GET，迟到的 502 不可触发重放', () async {
    await enableAuto();
    final sent = Completer<void>(), release = Completer<void>(), stop = Completer<void>();
    onRequest = (_) {
      sent.complete();
      return release.future;
    };
    final reading = workspace.browseSource(_id, query: 'primary', cancel: stop.future);
    const wait = Duration(seconds: 5);
    try {
      await sent.future.timeout(wait);
      stop.complete();
      await expectLater(reading.timeout(wait), throwsA(isA<MangaRemoteException>()
          .having((e) => e.code, 'code', MangaErrorCode.cancelled)
          .having((e) => e.replayEligible, 'replayEligible', isFalse)));
    } finally {
      release.complete();
    }
    expect(probes, hasLength(1));
  });

  test('脚本自报、非当前线路和无凭据的故障不能发起测速', () async {
    await enableAuto();
    final fake = await failedSearch('fake');
    expect(fake.code, MangaErrorCode.network);
    expect(fake.canFailoverRoute, isFalse);
    expect(await workspace.tryAutoFailoverRoute(_id, failure: fake), isNull);
    expect(await workspace.tryAutoFailoverRoute(_id), isNull);
    expect(probes, isEmpty);
    final wrong = await failedSearch('spare');
    expect(wrong.statusCode, 502);
    expect(wrong.canFailoverRoute, isFalse);
    expect(await workspace.tryAutoFailoverRoute(_id, failure: wrong), isNull);
    expect(probes, hasLength(1));
  });

  test('清会话保留手选，旧读数和旧 GET 的故障凭据失效', () async {
    final port = workspace as MangaEndpointPort;
    EndpointGroupSnapshot snapshot() => port.routeSnapshots(_id).single;
    await enableAuto();
    await workspace.saveSourcePreferences(_id, {'api': 'spare'});
    await port.probeRouteCandidate(_id, 'api', 'spare');
    final failure = await failedSearch('spare');
    expect(failure.replayEligible, isTrue);
    expect(snapshot().candidates.last.probedAt, isNotNull);
    await workspace.clearSourceSession(_id);
    expect(snapshot().selectionOrigin, EndpointSelectionOrigin.manual);
    expect(snapshot().currentCandidateId, 'spare');
    expect(snapshot().candidates.last.probedAt, isNull);
    expect(await workspace.tryAutoFailoverRoute(_id, failure: failure), isNull);
    expect(probes, hasLength(2));
  });

  test('网络换代、配置换代和手动回切都作废旧 GET 的故障凭据', () async {
    await enableAuto();
    for (final change in ['网络', '配置', '手动回切']) {
      final error = await failedSearch('primary');
      expect(error.canFailoverRoute, isTrue);
      switch (change) {
        case '网络': hub.onNetworkChanged();
        case '配置': await workspace.saveSourcePreferences(_id, {'variant': '繁体'});
        case '手动回切':
          await workspace.saveSourcePreferences(_id, {'api': 'spare'});
          await workspace.saveSourcePreferences(_id, {'api': 'primary'});
      }
      expect(await workspace.tryAutoFailoverRoute(_id, failure: error), isNull);
    }
    expect(probes, hasLength(3));
  });

  test('前台故障转移只在换线时回报，过期切回不覆盖后来的人工选择', () async {
    await enableAuto();
    final switched = hub.selections.first;
    final error = await failedSearch('primary');
    expect(error.canFailoverRoute, isTrue);
    expect(error.failoverRoute?.groupId, 'api');
    expect(error.failoverRoute?.candidateId, 'primary');
    expect(error.failoverRoute?.packageRevision, sha256.convert(package).toString());
    final report = await workspace.tryAutoFailoverRoute(_id, failure: error);
    expect(await workspace.tryAutoFailoverRoute(_id, failure: error), isNull);
    expect(report?.groups.single.switchedToValue, 'backup');
    final event = await switched;
    expect((event.previousCandidateId, event.candidateId, event.origin, event.selectionRevision),
        ('primary', 'backup', EndpointSelectionOrigin.autoSwitched, report!.selectionRevision));
    expect(await workspace.tryAutoFailoverRoute(_id), isNull);
    await workspace.saveSourcePreferences(_id, {'api': 'spare'});
    await expectLater(workspace.revertSourceRoutes(report), _error(MangaErrorCode.conflict));
    await workspace.close();
    await open();
    final manual = hub.selections.first;
    await workspace.saveSourcePreferences(_id, {'api': 'backup'});
    expect((await manual).selectionRevision, event.selectionRevision + 2);
    await expectLater(workspace.revertSourceRoutes(report), _error(MangaErrorCode.conflict));
    expect((await workspace.sourceRoutes(_id)).values['api'], 'backup');
  });

  test('同摘要卸载重装后手选同一路线，旧报告不能撤销新选择', () async {
    await enableAuto();
    final previous = await workspace.probeSourceRoutes(_id);
    expect(previous.autoSwitched, isTrue);
    await workspace.uninstallPlugin(_manifest.id);
    await workspace.close();
    await open();
    await workspace.installPlugin((await workspace.extensionRepos()).single.id, _manifest.id);
    expect((await workspace.sourcePreferences(_id))['api'], 'primary');
    final manual = hub.selections.first;
    await workspace.saveSourcePreferences(_id, {'api': 'backup'});
    expect((await manual).selectionRevision, greaterThan(previous.selectionRevision!));
    await expectLater(workspace.revertSourceRoutes(previous), _error(MangaErrorCode.conflict));
    expect((await workspace.sourceRoutes(_id)).values['api'], 'backup');
  });

  test('首个连接器恢复持久手选和修订，重开不再发布手选事件', () async {
    final changes = <EndpointSelectionEvent>[];
    final listener = hub.selections.listen(changes.add);
    addTearDown(listener.cancel);
    await workspace.saveSourcePreferences(_id, {'api': 'backup'});
    for (final reopen in [false, true]) {
      if (reopen) {
        await workspace.close();
        await open();
      }
      expect((await workspace.browseSource(_id)).items.single.title, 'backup');
      final snapshot = currentRoute();
      expect(snapshot.currentCandidateId, 'backup');
      expect(snapshot.selectionRevision, changes.single.selectionRevision);
      expect(snapshot.selectionOrigin, EndpointSelectionOrigin.manual);
    }
    expect(changes, hasLength(1));
  });

  for (final change in ['网络', '工作区', '授权']) {
    test('测速完成等待存储锁期间$change换代，迟到的自动选择不落库', () async {
      await enableAuto();
      final fetch = Completer<void>(), responses = Completer<void>();
      final locked = Completer<void>(), unlock = Completer<void>();
      onRequest = (_) {
        if (!fetch.isCompleted) fetch.complete();
        return responses.future;
      };
      onWidget = () {
        locked.complete();
        return unlock.future;
      };
      const timeout = Duration(seconds: 5);
      final pending = expectLater(workspace.probeSourceRoutes(_id), _error(MangaErrorCode.cancelled));
      await fetch.future.timeout(timeout);
      final hold = (workspace as MangaActivityWorkspacePort).syncReadingWidget();
      try {
        await locked.future.timeout(timeout);
        final measured = hub.changes.firstWhere((_) {
          final candidates = currentRoute().candidates;
          return candidates.length == _lines.length && candidates.every((item) => item.probedAt != null);
        });
        responses.complete();
        await measured.timeout(timeout);
        await Future<void>.delayed(Duration.zero);
        switch (change) {
          case '网络': hub.onNetworkChanged();
          case '工作区': hub.bumpWorkspaceGeneration(EndpointScope.mangaSource, '${root.path}/manga.db');
          case '授权': policy.denyExtensions();
        }
      } finally {
        if (!responses.isCompleted) responses.complete();
        unlock.complete();
      }
      await hold;
      await pending;
      expect((await workspace.sourcePreferences(_id))['api'], 'primary');
    });
  }

  test('图源体检逐个交付，只探测当前线路与授权私服，不带令牌且不自动换线', () async {
    await enableAuto();
    await addServer();
    final started = Completer<void>(), release = Completer<void>();
    onRequest = (uri) {
      if (uri == _server) return started.future;
      if (!started.isCompleted) started.complete();
      return release.future;
    };
    final stream = StreamIterator(workspace.probeEnabledSources());
    addTearDown(stream.cancel);
    try {
      expect(await stream.moveNext().timeout(const Duration(seconds: 5)), isTrue);
      expect(stream.current.instanceId, 'shelf');
      expect(stream.current.health, MangaRouteHealth.available);
      expect(stream.current.bestRttMs, isNotNull);
    } finally {
      release.complete();
    }
    expect(await stream.moveNext(), isTrue);
    expect(stream.current.instanceId, _id);
    expect(stream.current.health, MangaRouteHealth.unavailable);
    expect(await stream.moveNext(), isFalse);
    expect(probes.map((r) => r.url), unorderedEquals([_server, Uri.https('primary.example.org', '/api/ping')]));
    checkAnonymous();
    expect((await workspace.sourceRoutes(_id)).values['api'], 'primary');
    await workspace.setPluginEnabled(_manifest.id, false);
    probes.clear();
    onRequest = null;
    expect((await workspace.probeEnabledSources().single).instanceId, 'shelf');
    expect(probes.single.url, _server);
  });

  test('体检采用已保存的线路，无线路的扩展仅探测允许的目录前缀', () async {
    final repo = (await workspace.extensionRepos()).single.id;
    await workspace.installPlugin(repo, _plainManifest.id);
    await workspace.saveSourcePreferences(_id, {'api': 'backup'});
    final results = await workspace.probeEnabledSources().toList();
    expect(results.map((s) => s.instanceId), unorderedEquals([_id, _plainManifest.sources.single.instanceId]));
    expect(results.singleWhere((s) => s.instanceId == _id).health, MangaRouteHealth.available);
    final rule = _plainManifest.network.firstWhere((r) => r.purpose == 'metadata' && r.methods.contains('GET'));
    expect(probes.map((r) => r.url), unorderedEquals([
      Uri.https('backup.example.org', '/api/ping'), rule.origin.replace(path: rule.pathPrefix),
    ]));
    checkAnonymous();
  });

  test('纯手选组保留独立入口，体检与单测同一地址和快照', () async {
    final port = workspace as MangaEndpointPort;
    final id = _manualManifest.sources.single.instanceId;
    await workspace.installPlugin((await workspace.extensionRepos()).single.id, _manualManifest.id);
    await workspace.setPluginEnabled(_manifest.id, false);
    onCatalog = (_) => http.Response('', 200);
    final health = await workspace.probeEnabledSources().single;
    final groups = port.routeSnapshots(id);
    expect(groups.map((g) => g.groupId), ['entry', 'region']);
    expect(groups.first.currentKey, health.routeKey);
    expect(groups.first.candidates.single.status, EndpointHealthStatus.available);
    expect(groups.last.candidates.every((c) => c.probedAt == null), isTrue);
    await workspace.saveSourcePreferences(id, {'region': 'b'});
    expect(port.routeSnapshots(id).last.currentCandidateId, 'b');
    expect(port.routeSnapshots(id).first.candidates.single.status, EndpointHealthStatus.available);
    await port.probeRouteCandidate(id, 'entry', 'entry');
    expect(probes.map((r) => r.url), List.filled(2, Uri.https('plain.example.org', '/feed')));
    checkAnonymous();
  });

  test('体检临时结果跟随会话、网络及手选换代，清除与保存会话立即通知面板', () async {
    final port = workspace as MangaEndpointPort;
    final key = (await workspace.probeEnabledSources().single).routeKey!;
    EndpointRouteKey current() => port.routeSnapshots(_id).single.currentKey!;
    expect(current(), key);
    for (final clear in [true, false]) {
      final before = current();
      final change = hub.changes.firstWhere((_) => current() != before);
      if (clear) {
        await workspace.clearSourceSession(_id);
      } else {
        await workspace.saveSourceSession(_id, MangaChallengeSession.sanitize(
          rawCookies: {'primary.example.org': 'fixture=next'},
          allowedHosts: {'primary.example.org'}, rawUserAgent: 'fixture-browser',
        )!);
      }
      await change.timeout(const Duration(seconds: 2));
      expect(current().configurationRevision, greaterThan(before.configurationRevision));
      expect(current().candidateId, key.candidateId);
      expect(port.routeSnapshots(_id).single.candidates.first.status, EndpointHealthStatus.unknown);
    }
    hub.onNetworkChanged();
    expect(current().networkGeneration, greaterThan(key.networkGeneration));
    await workspace.saveSourcePreferences(_id, {'api': 'backup'});
    expect(current().candidateId, 'backup');
    expect(probes, hasLength(1));
  });

  test('仅本机模式下前台可以手动测速与体检，不附带登录或验证凭据', () async {
    await addServer();
    policy.mode = NetworkMode.local;
    final report = await workspace.probeSourceRoutes(_id);
    expect(report.groups.single.recommendedValue, 'backup');
    expect(report.autoSwitched, isFalse);
    final health = await workspace.probeEnabledSources().toList();
    expect(health.singleWhere((s) => s.instanceId == 'shelf').health, MangaRouteHealth.available);
    expect(probes, hasLength(_lines.length + 2));
    checkAnonymous();
  });

  test('转后台和无界面工作区均禁止测速、体检与故障转移', () async {
    await enableAuto();
    await addServer();
    Future<void> blocked() async {
      expect(await workspace.tryAutoFailoverRoute(_id), isNull);
      final report = await workspace.probeSourceRoutes(_id);
      expect(report.autoSwitched, isFalse);
      expect(report.groups.single.results.map((r) => r.health), List.filled(_lines.length, MangaRouteHealth.blocked));
      final health = await workspace.probeEnabledSources().toList();
      expect(health.map((s) => s.instanceId), unorderedEquals(['shelf', _id]));
      expect(health.map((s) => s.health), everyElement(MangaRouteHealth.blocked));
      expect(probes, isEmpty);
    }
    foreground = false;
    await blocked();
    foreground = true;
    await workspace.close();
    await open(background: true);
    await blocked();
  });

  test('测速途中手动换线，旧结果不能覆盖新选择', () async {
    await enableAuto();
    final started = Completer<void>(), release = Completer<void>();
    onRequest = (_) {
      if (!started.isCompleted) started.complete();
      return release.future;
    };
    final pending = expectLater(workspace.probeSourceRoutes(_id), _error(MangaErrorCode.conflict));
    try {
      await started.future.timeout(const Duration(seconds: 5));
      await workspace.saveSourcePreferences(_id, {'api': 'spare'});
    } finally {
      release.complete();
    }
    await pending;
    expect((await workspace.sourcePreferences(_id))['api'], 'spare');
  });

  for (final action in ['离开前台', '用户停止', '撤销浏览权限', '关闭工作区']) {
    test('测速中$action，迟到响应不能修改线路', () async {
      await enableAuto();
      final started = Completer<void>(), release = Completer<void>(), stop = Completer<void>();
      onRequest = (_) {
        if (!started.isCompleted) started.complete();
        return release.future;
      };
      const timeout = Duration(seconds: 5);
      final pending = expectLater(workspace.probeSourceRoutes(_id, cancel: stop.future), _error(MangaErrorCode.cancelled));
      try {
        await started.future.timeout(timeout);
        if (action == '离开前台') {
          foreground = false;
        } else {
          if (action == '用户停止') {
            stop.complete();
          } else if (action == '撤销浏览权限') {
            policy.denyBrowse();
          } else {
            await workspace.close().timeout(timeout);
          }
          // 传输迟迟不返回，也必须能停止本次测速。
          await pending.timeout(timeout);
        }
      } finally {
        release.complete();
      }
      await pending;
      if (action == '关闭工作区') await open();
      expect((await workspace.sourcePreferences(_id))['api'], 'primary');
    });
  }
}
