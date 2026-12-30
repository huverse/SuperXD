import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter/foundation.dart' show ChangeNotifier, TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter/services.dart' show MethodCall, MethodChannel, PlatformException;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as path;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:superxd/app_anime_binding.dart';
import 'package:superxd/device/anime_media_resolver.dart';
import 'package:superxd/device/anime_signed_verifier.dart';
import 'package:superxd/device/signed_content.dart';
import 'package:superxd/domain/anime_bangumi_routes.dart' show allowAnimePoster, animeCoverRelayUri;
import 'package:superxd/domain/anime_media_resolve.dart';
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_plugin_models.dart' show AnimeExtensionTrust, AnimePluginRepo;
import 'package:superxd/domain/anime_sync_models.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/endpoint_route.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/gateway/anime/anime_download_queue.dart';
import 'package:superxd/gateway/anime/anime_extension_service.dart';
import 'package:superxd/gateway/anime/anime_gateway_http.dart';
import 'package:superxd/gateway/anime/anime_gateway_workspace.dart';
import 'package:superxd/gateway/anime/anime_source_router.dart';
import 'package:superxd/gateway/anime/anime_syncplay_client.dart';
import 'package:superxd/gateway/endpoint_route_hub.dart';
import 'package:superxd/local/anime_offline_store.dart';
import 'package:superxd/local/anime_plugin_package.dart';
import 'package:superxd/local/anime_plugin_store.dart';
import 'package:superxd/local/anime_sync_vault.dart';
import 'package:superxd/local/anime_tracker_vault.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';

import 'anime_extension_router_test.dart' show animeManifest;
import 'content_signing_support.dart';

class _Policy extends ChangeNotifier implements NetworkPolicy {
  NetworkMode mode = NetworkMode.online;
  final denied = <NetworkService>{};
  final checks = <NetworkService>[];

  void switchToLocal() {
    mode = NetworkMode.local;
    notifyListeners();
  }

  void deny(NetworkService service) {
    denied.add(service);
    notifyListeners();
  }

  @override
  bool allows(NetworkService service) {
    checks.add(service);
    return !denied.contains(service) && networkModeAllows(mode, service);
  }
}

// 三个动漫库使用同一个 record 键，模拟原生通道才能查出命名空间串用或误删。
class _Storage {
  static const anime = {'superxd_anime_tracker', 'superxd_anime_sync', 'superxd_anime_keys'};
  static const other = {
    'superxd_manga_tracker': 'tracker',
    'superxd_manga_sync': 'sync',
    'superxd_manga_keys': 'keys',
  };
  final records = {...other};
  final cleared = <String>{};
  String? failDelete;

  Future<Object?> handle(MethodCall call) async {
    final args = call.arguments as Map<Object?, Object?>;
    final options = args['options'] as Map<Object?, Object?>;
    if (debugCampusOsOverride == CampusOs.ios) {
      expect(options['accessibility'], 'first_unlock_this_device');
    }
    final namespace = (options['storageNamespace'] ?? options['accountName']) as String;
    switch (call.method) {
      case 'read':
        return records[namespace];
      case 'write':
        records[namespace] = args['value'] as String;
      case 'deleteAll':
        if (namespace == failDelete) throw PlatformException(code: 'storage');
        cleared.add(namespace);
        records.remove(namespace);
      default:
        throw UnsupportedError(call.method);
    }
    return null;
  }
}

const _episode = AnimeOfflineId(subjectId: 'a', episodeId: 'e', sourceId: 'demo', roadKey: 'main');
const _config = AnimeWebDavConfig(endpointUrl: 'https://dav.example.org/');
const _deadline = Duration(seconds: 5);
const _secureChannel = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
const _resolveChannel = MethodChannel('superxd/anime_resolve');
final _denied = throwsA(isA<AnimeGatewayException>().having((e) => e.code, 'code', AnimeGatewayError.denied));
final _cancelled = throwsA(isA<AnimeGatewayException>().having((e) => e.code, 'code', AnimeGatewayError.cancelled));

AnimeMediaResolveRequest _request() => AnimeMediaResolveRequest(
  episodePageUrl: Uri.parse('https://anime.example.org/watch'),
  allowedHosts: const {'anime.example.org'},
);

Future<AnimeSyncPlayClient> _room(AnimeGatewayWorkspace workspace) => workspace.openSyncPlay(
  endpoint: Uri.parse('tls://room.example.org'),
  username: 'demo',
  room: 'room',
  identity: SyncPlayIdentity(subjectId: 'a', episodeId: 'e', cutDurationMs: 60000),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory root;
  late _Policy policy;
  late _Storage storage;
  late DeviceAnimeMediaResolver resolver;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    root = await Directory.systemTemp.createTemp('anime-wiring-');
    addTearDown(() => root.delete(recursive: true));
    policy = _Policy();
    addTearDown(policy.dispose);
    storage = _Storage();
    resolver = DeviceAnimeMediaResolver(canResolve: () => true);
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    debugCampusOsOverride = CampusOs.android;
    messenger.setMockMethodCallHandler(_secureChannel, storage.handle);
    addTearDown(() {
      messenger.setMockMethodCallHandler(_secureChannel, null);
      messenger.setMockMethodCallHandler(_resolveChannel, null);
      debugCampusOsOverride = null;
      debugDefaultTargetPlatformOverride = null;
    });
  });

  Future<AnimeGatewayWorkspace> open({DeviceAnimeSignedVerifier verifier = const DeviceAnimeSignedVerifier()}) async {
    final workspace = await openAnimeGatewayWorkspace(
      root,
      network: policy,
      appBuild: 1,
      mediaResolver: resolver,
      envelopeVerifier: verifier.verify,
    );
    addTearDown(workspace.close);
    return workspace;
  }

  test('测速走 Hub，覆盖双组且只访问授权目标，进入和测速都不改偏好', () async {
    final hub = EndpointRouteHub();
    addTearDown(hub.dispose);
    final png = await File('test/fixtures/manga_native/page.png').readAsBytes();
    final calls = <Uri>[];
    final workspace = await openAnimeGatewayWorkspace(root, network: policy, routeHub: hub,
        createClient: () => MockClient((request) async {
      final uri = request.url;
      calls.add(uri);
      expect(request.headers.containsKey('Authorization'), isFalse);
      expect(request.headers.containsKey('Cookie'), isFalse);
      expect(request.followRedirects, isFalse);
      if (uri.host == 'wsrv.nl' || uri.host == 'lain.bgm.tv') return http.Response.bytes(png, 200);
      return http.Response('{"id":8,"type":2,"name":"demo"}', 200);
    }));
    addTearDown(workspace.close);
    final routes = bindAnimeGatewayUi(workspace).bangumiRoutes!;
    expect(routes, same(workspace));
    expect(AnimeUiPorts.fromWorkspace(workspace).bangumiRoutes, same(routes));
    expect(routes.bangumiGroups.map((group) => group.label), ['公共目录', '封面']);
    expect(calls, isEmpty);
    final observations = <List<EndpointCandidateSnapshot>>[];
    final subscription = routes.changes.listen((_) {
      observations.add(routes.bangumiGroups.expand((group) => group.candidates).toList());
    });
    addTearDown(subscription.cancel);
    final stop = Completer<void>();
    Future<void> probe(AnimeSettings settings, List<String> hosts) async {
      await workspace.saveSettings(settings);
      final before = workspace.currentSettings;
      calls.clear();
      observations.clear();
      await routes.probeBangumiRoutes(cancel: stop.future);
      await Future<void>.delayed(Duration.zero);
      expect(workspace.currentSettings, same(before));
      expect(calls.map((url) => url.host), unorderedEquals(hosts));
      expect(observations.any((rows) => rows.any((row) => row.isProbing)), isTrue);
      final finalRows = observations.last.where((row) => hosts.contains(row.host));
      expect(finalRows.every((row) => !row.isProbing && row.evidence == EndpointEvidenceLevel.contentVerified), isTrue);
    }

    const official = ['next.bgm.tv', 'api.bgm.tv', 'lain.bgm.tv'];
    final extended = [
      ...official, 'api.bgmapi.com', 'mirror.example.org',
      for (final row in routes.bangumiGroups.first.candidates)
        if (row.candidateId == BangumiCandidate.edge) row.host,
    ];
    const initial = AnimeSettings(bangumiMirror: 'https://mirror.example.org', bangumiPinnedApiCandidate: 'custom',
        bangumiPinnedCoverCandidate: 'wsrv', coverRelayEnabled: true);
    await probe(initial, extended);
    final enabled = initial.copyWith(coverRelayEnabled: true, coverRelayConsentGiven: true);
    await probe(enabled, [...extended, 'wsrv.nl']);
    expect(routes.bangumiGroups.map((group) => group.currentCandidateId), ['custom', 'wsrv']);
    final url = calls.singleWhere((url) => url.host == 'wsrv.nl');
    expect(url.queryParameters['url'], calls.singleWhere((url) => url.host == 'lain.bgm.tv').toString());
    await probe(enabled.copyWith(bangumiHostMode: AnimeBangumiHostMode.official), official);
    expect(routes.bangumiGroups.map((group) => group.currentCandidateId), ['next', 'lain']);
    calls.clear();
    for (final id in ['custom', 'edge', 'builtin', 'wsrv', 'invalid']) {
      await routes.probeBangumiRoutes(candidateId: id, cancel: stop.future);
    }
    await routes.probeBangumiRoutes(cancel: Future<void>.value());
    expect(calls, isEmpty);
    policy.deny(NetworkService.animeBrowse);
    await expectLater(routes.probeBangumiRoutes(cancel: stop.future), _denied);
    expect(calls, isEmpty);
  });

  test('另一入口手选后同步设置与海报授权，单独收到健康读数不刷新服务或桌面卡', () async {
    final first = await open(), second = await open();
    var publications = 0, notifications = 0;
    final service = AnimeService(workspace: first, bindUi: (_) => AnimeUiPorts(
      bangumiRoutes: first, publishAnimeWidget: () async { publications++; },
    ));
    addTearDown(service.close);
    expect(await service.load(), isTrue);
    service.addListener(() { notifications++; });
    final initialPublications = publications;
    await second.updateSettings((s) => s.copyWith(
      bangumiPinnedApiCandidate: BangumiCandidate.builtin,
      bangumiPinnedCoverCandidate: BangumiCandidate.wsrv,
      coverRelayEnabled: true, coverRelayConsentGiven: true,
    ));
    await Future<void>.delayed(Duration.zero);
    expect(service.settings.bangumiPinnedApiCandidate, BangumiCandidate.builtin);
    expect(service.settings.allowCoverRelay, isTrue);
    final afterSelection = notifications;
    expect(afterSelection, greaterThan(0));
    second.onCoverNetwork(Uri.parse('https://lain.bgm.tv/pic/m/1.jpg'),
        const Duration(milliseconds: 20), EndpointFailureClass.none, 200, null);
    await Future<void>.delayed(Duration.zero);
    expect(notifications, afterSelection);
    await second.updateSettings((s) => s.copyWith(bangumiHostMode: AnimeBangumiHostMode.official));
    await Future<void>.delayed(Duration.zero);
    expect(service.settings.allowCoverRelay, isFalse);
    expect(publications, initialPublications);
  });

  test('封面测速拒绝跨站跳转和坏首帧，不接受已失效的图片读数', () async {
    final hub = EndpointRouteHub();
    addTearDown(hub.dispose);
    final calls = <Uri>[];
    final workspace = await openAnimeGatewayWorkspace(root, network: policy, routeHub: hub,
        createClient: () => MockClient((request) async {
      calls.add(request.url);
      if (calls.length == 1) {
        return http.Response('', 302, headers: {'location': 'https://wsrv.nl/'}, isRedirect: true);
      }
      if (calls.length == 3) return http.Response('', 403);
      if (calls.length == 4) return http.Response('<html>captcha</html>', 503);
      return http.Response('invalid image', 200);
    }));
    addTearDown(workspace.close);
    await workspace.saveSettings(const AnimeSettings(bangumiHostMode: AnimeBangumiHostMode.official));
    final stop = Completer<void>();
    Future<void> probe() => workspace.probeBangumiRoutes(candidateId: 'lain', cancel: stop.future);
    EndpointCandidateSnapshot reading() => workspace.bangumiGroups.last.candidates.first;
    await probe();
    expect(reading().failureClass, EndpointFailureClass.httpRejected);
    await probe();
    expect(reading().failureClass, EndpointFailureClass.corruptContent);
    await probe();
    expect(reading().failureClass, EndpointFailureClass.authRejected);
    await probe();
    expect(reading().failureClass, EndpointFailureClass.challengeRequired);
    expect(calls.map((url) => url.host), List.filled(4, 'lain.bgm.tv'));
    final previous = workspace.onCoverNetwork;
    hub.onNetworkChanged();
    previous(calls.first, const Duration(milliseconds: 10), EndpointFailureClass.none, 200, null);
    expect(reading().invalidated, isTrue);
    workspace.onCoverNetwork(calls.first, const Duration(milliseconds: 950), EndpointFailureClass.none, 200, null);
    expect(reading().isSlow, isTrue);
    expect(reading().evidence, EndpointEvidenceLevel.contentVerified);
    await workspace.saveSettings(const AnimeSettings(coverRelayEnabled: true, coverRelayConsentGiven: true));
    await workspace.probeBangumiRoutes(candidateId: 'wsrv', cancel: stop.future);
    expect(workspace.bangumiGroups.last.candidates.last.status, EndpointHealthStatus.verificationFailed);
    await workspace.updateSettings((s) => s.copyWith(coverRelayEnabled: false));
    expect(workspace.bangumiGroups.last.candidates.last.status, EndpointHealthStatus.unknown);
  });

  test('封面 429 的冷却沿用 Retry-After，同站在途成功不重置冷却', () async {
    var now = DateTime.utc(2026);
    final hub = EndpointRouteHub(clock: () => now);
    addTearDown(hub.dispose);
    final sent = Completer<void>(), reply = Completer<http.Response>();
    final workspace = await openAnimeGatewayWorkspace(root, network: policy, routeHub: hub,
        createClient: () => MockClient((request) async {
      sent.complete();
      return reply.future;
    }));
    addTearDown(workspace.close);
    final catalog = AnimeCatalogBinding(workspace);
    final probe = workspace.probeBangumiRoutes(candidateId: 'lain', cancel: Completer<void>().future);
    await sent.future.timeout(_deadline);
    final target = Uri.parse('https://lain.bgm.tv/pic/m/1.jpg');
    expect(catalog.canSendCover(target), isTrue);
    catalog.onCoverNetwork(target, Duration.zero, EndpointFailureClass.rateLimited, 429, '80');
    catalog.onCoverNetwork(target, Duration.zero, EndpointFailureClass.none, 200, null);
    catalog.onCoverNetwork(target, Duration.zero, EndpointFailureClass.rateLimited, 429, '30');
    reply.complete(http.Response.bytes(await File('test/fixtures/manga_native/page.png').readAsBytes(), 200));
    await probe.timeout(_deadline);
    expect(workspace.bangumiGroups.last.candidates.first.isProbing, isFalse);
    await workspace.saveSettings(const AnimeSettings(coverRelayEnabled: true, coverRelayConsentGiven: true));
    now = now.add(const Duration(seconds: 79));
    expect(catalog.canSendCover(target.replace(path: '/pic/l/2.jpg')), isFalse);
    expect(workspace.bangumiGroups.last.candidates.first.retryAfter, now.add(const Duration(seconds: 1)));
    now = now.add(const Duration(seconds: 1));
    expect(catalog.canSendCover(target), isTrue);
  });

  test('另一句柄停用中继立即取消在途测速，迟到结果不能复活读数', () async {
    final sent = Completer<void>(), reply = Completer<http.Response>();
    http.Client client() => MockClient((request) async {
      expect(request.url.host, 'wsrv.nl');
      sent.complete();
      return reply.future;
    });
    final first = await openAnimeGatewayWorkspace(root, network: policy, createClient: client);
    final second = await openAnimeGatewayWorkspace(root, network: policy, createClient: client);
    addTearDown(first.close);
    addTearDown(second.close);
    await first.saveSettings(const AnimeSettings(coverRelayEnabled: true, coverRelayConsentGiven: true));
    final stopped = first.coverCancel;
    final observation = first.onCoverNetwork;
    final pending = first.probeBangumiRoutes(candidateId: 'wsrv', cancel: Completer<void>().future);
    await sent.future.timeout(_deadline);
    await second.updateSettings((s) => s.copyWith(coverRelayEnabled: false));
    await Future.wait([stopped, pending]).timeout(_deadline);
    reply.complete(http.Response('', 503));
    await second.updateSettings((s) => s.copyWith(coverRelayEnabled: true));
    observation(Uri.parse('https://lain.bgm.tv/pic/m/1.jpg'), Duration.zero, EndpointFailureClass.none, 200, null);
    await Future<void>.delayed(Duration.zero);
    expect(first.bangumiGroups.last.candidates.every((row) => row.status == EndpointHealthStatus.unknown), isTrue);
  });

  test('停用中继或切仅官方时在写盘完成前立即撤回在途请求，写盘失败自动恢复旧策略与代次', () async {
    final hub = EndpointRouteHub();
    addTearDown(hub.dispose);
    var wsrvRequests = 0;
    final sent = Completer<void>(), reply = Completer<http.Response>();
    Completer<void>? saveGate;
    var failSave = false;
    final workspace = await openAnimeGatewayWorkspace(
      root,
      network: policy,
      routeHub: hub,
      createClient: () => MockClient((request) async {
        if (request.url.host == 'wsrv.nl') wsrvRequests++;
        if (!sent.isCompleted) sent.complete();
        return reply.future;
      }),
      onSaveSettings: (_) async {
        if (saveGate case final gate?) await gate.future;
        if (failSave) throw StateError('disk full');
      },
    );
    addTearDown(workspace.close);
    await workspace.saveSettings(const AnimeSettings(coverRelayEnabled: true, coverRelayConsentGiven: true));
    final catalog = AnimeCatalogBinding(workspace);
    final wsrv = animeCoverRelayUri(Uri.parse('https://lain.bgm.tv/r/800/pic/cover/l/13/c5/400602_ZI8Y9.jpg'))!;
    expect(catalog.canSendCover(wsrv), isTrue);
    expect(allowAnimePoster(wsrv, catalog.currentSettings), isTrue);

    final stopped = workspace.coverCancel;
    final observation = workspace.onCoverNetwork;
    final probe = workspace.probeBangumiRoutes(candidateId: 'wsrv', cancel: Completer<void>().future);
    await sent.future.timeout(_deadline);
    expect(wsrvRequests, 1);

    // 延迟写盘：关闭中继必须在保存完成前立刻撤权与发取消信号。
    saveGate = Completer<void>();
    final saving = workspace.updateSettings((s) => s.copyWith(coverRelayEnabled: false));
    await stopped.timeout(_deadline);
    expect(catalog.canSendCover(wsrv), isFalse);
    expect(allowAnimePoster(wsrv, catalog.currentSettings), isFalse);
    observation(wsrv, const Duration(milliseconds: 50), EndpointFailureClass.none, 200, null);
    expect(workspace.bangumiGroups.last.candidates.last.status, EndpointHealthStatus.unknown);

    // 写盘失败：回滚旧策略并建立新的有效代次。
    failSave = true;
    saveGate.complete();
    await expectLater(saving, throwsStateError);
    expect(workspace.currentSettings.coverRelayEnabled, isTrue);
    expect(catalog.canSendCover(wsrv), isTrue);
    expect(allowAnimePoster(wsrv, catalog.currentSettings), isTrue);
    expect(wsrvRequests, 1);

    // 写盘成功切仅官方：保存前同样立即撤权，保存后保持一致。
    failSave = false;
    saveGate = Completer<void>();
    final officialStopped = workspace.coverCancel;
    final officialSave = workspace.updateSettings((s) => s.copyWith(bangumiHostMode: AnimeBangumiHostMode.official));
    await officialStopped.timeout(_deadline);
    expect(catalog.canSendCover(wsrv), isFalse);
    expect(allowAnimePoster(wsrv, catalog.currentSettings), isFalse);
    saveGate.complete();
    await officialSave.timeout(_deadline);
    reply.complete(http.Response('', 503));
    await probe.timeout(_deadline);
    expect(workspace.currentSettings.bangumiHostMode, AnimeBangumiHostMode.official);
    expect(catalog.canSendCover(wsrv), isFalse);
    expect(wsrvRequests, 1);
  });

  test('同目录句柄共用线路作用域，清除和最后释放换代，撤权立即终止签名分发', () async {
    final hub = EndpointRouteHub();
    addTearDown(hub.dispose);
    final sent = Completer<void>(), blocked = Completer<http.Response>();
    http.Client client() => MockClient((_) async {
      sent.complete();
      return blocked.future;
    });
    Future<AnimeGatewayWorkspace> handle() async {
      final workspace = await openAnimeGatewayWorkspace(root, network: policy, createClient: client, routeHub: hub);
      addTearDown(workspace.close);
      return workspace;
    }
    final first = await handle(), second = await handle();
    expect(first.endpointRoutes, same(hub));
    expect(second.endpointRoutes, same(hub));
    int generation() => hub.workspaceGeneration(EndpointScope.animeBangumi, root.absolute.path);
    final initial = generation();
    await first.close();
    expect(generation(), initial);
    final fetch = second.extensions.fetchRepository('demo', Uri.parse('https://repo.example.test/catalog'));
    final result = expectLater(fetch, _cancelled);
    await sent.future.timeout(_deadline);
    policy.deny(NetworkService.animeExtensions);
    await result.timeout(_deadline);
    blocked.complete(http.Response('', 200));
    await second.clearAll();
    expect(generation(), greaterThan(initial));
    final cleared = generation();
    await second.close();
    expect(generation(), greaterThan(cleared));
  });

  // 只拦一次对下载目录的本机查询，让首屏与写入测试不依赖机器快慢。
  Future<void> duringReconcile(Future<void> Function(AnimeGatewayWorkspace, Completer<void>) run) {
    final outer = Zone.current;
    final entered = Completer<void>(), resume = Completer<void>();
    final downloads = path.join(root.path, 'toolbox', 'anime', 'downloads');
    return IOOverrides.runZoned(() async {
      try {
        final opening = open();
        await entered.future.timeout(_deadline);
        final workspace = await opening.timeout(_deadline);
        await run(workspace, resume);
      } finally {
        if (!resume.isCompleted) resume.complete();
      }
    }, fseGetType: (file, follow) async {
      if (file == downloads && !entered.isCompleted) {
        entered.complete();
        await resume.future;
      }
      return outer.run(() => FileSystemEntity.type(file, followLinks: follow));
    });
  }

  test('离线对账不阻塞开库或首屏，队列和配额核算等待同一轮扫描', () async {
    final entry = Directory(path.join(root.path, 'toolbox', 'anime', 'downloads', 'a' * 64));
    await entry.create(recursive: true);
    await File(path.join(entry.path, 'seg_1.ts')).writeAsBytes(Uint8List(4096));
    await duringReconcile((workspace, resume) async {
      expect((await workspace.stats().timeout(_deadline)).followCount, 0);
      final other = await open().timeout(_deadline);
      final queue = workspace.downloads;
      expect(queue, same(other.downloads));
      expect(queue.start(), same(other.downloads.start()));
      other.offlineStore.quotaBytes = 4096;
      var enqueued = false, idle = false;
      final pending = queue.enqueue(AnimeDownloadRequest(
        id: _episode, kind: AnimeDownloadKind.mp4, url: Uri.parse('https://anime.example.org/demo.mp4'),
      )).then((_) => enqueued = true);
      final waiting = queue.waitIdle().then((_) => idle = true);
      await pumpEventQueue();
      expect((enqueued, idle), (false, false));
      resume.complete();
      await Future.wait([pending, waiting]).timeout(_deadline);
      expect(queue.tasks.single.error, AnimeDownloadError.quota);
      expect(other.offlineStore.usedBytes, 4096);
      expect(policy.checks, isEmpty);
    });
  });

  for (final clear in [true, false]) {
    test('${clear ? '清除' : '最后一个句柄关闭'}等待目录对账收尾，旧队列不能再写', () async {
      await duringReconcile((workspace, resume) async {
        final queue = workspace.downloads;
        var closed = false;
        final pending = (clear ? workspace.clearAll() : workspace.close()).then((_) => closed = true);
        await pumpEventQueue();
        expect(closed, isFalse);
        resume.complete();
        await pending.timeout(_deadline);
        await expectLater(queue.start(), throwsStateError);
        if (clear) {
          expect(await workspace.offlineStore.root.exists(), isFalse);
          await workspace.downloads.start();
          expect(workspace.downloads.tasks, isEmpty);
        }
      });
    });
  }

  test('离线目录损坏时保留本机浏览，写入前必须显式重试对账', () async {
    final invalid = File(path.join(root.path, 'toolbox', 'anime', 'downloads'));
    await invalid.create(recursive: true);
    final workspace = await open();
    final queue = workspace.downloads;
    await expectLater(queue.start(), throwsFormatException);
    expect((await workspace.stats()).followCount, 0);
    await invalid.delete();
    await expectLater(queue.enqueue(AnimeDownloadRequest(
      id: _episode, kind: AnimeDownloadKind.mp4, url: Uri.parse('https://anime.example.org/demo.mp4'),
    )), throwsFormatException);
    expect(policy.checks, isEmpty);
    await queue.start(retry: true);
    expect(queue.tasks, isEmpty);
    expect(await workspace.offlineStore.root.exists(), isTrue);
  });

  test('未配置弹弹play 时不联网，浏览、图搜和下载分别检查当前用途', () async {
    final workspace = await open();
    expect(workspace.danDanConfigured, isFalse);
    expect(await workspace.fetchDanmaku(123), isEmpty);
    expect(policy.checks, isEmpty);
    policy.denied.addAll({NetworkService.animeBrowse, NetworkService.animeDownload});
    await expectLater(workspace.bangumi.fetchSubjectDetail(1), _denied);
    expect(policy.checks.last, NetworkService.animeBrowse);
    policy.checks.clear();
    await expectLater(workspace.traceMoe.searchByImageUrl('https://image.example.org/demo.jpg'), _denied);
    expect(policy.checks.last, NetworkService.animeBrowse);
    policy.checks.clear();
    expect(await workspace.media.onBeforeRequest!(), isFalse);
    expect(policy.checks.single, NetworkService.animeBrowse);
    final queue = workspace.downloads;
    final failed = queue.changes.firstWhere((task) => task.status == AnimeDownloadStatus.failed);
    await queue.enqueue(AnimeDownloadRequest(
      id: _episode, kind: AnimeDownloadKind.mp4, url: Uri.parse('https://anime.example.org/episode.mp4'),
    ));
    expect((await failed.timeout(_deadline)).error, AnimeDownloadError.restricted);
    expect(policy.checks.last, NetworkService.animeDownload);
  });

  test('未通知策略变更时，已开的同步、追踪、一起看、扩展和网页解析仍重新检查相应用途', () async {
    final workspace = await open();
    await workspace.syncCredentialVault.write(_config);
    await workspace.syncKeyVault.generate();
    final sync = await workspace.openWebDavSync();
    final together = await _room(workspace);
    var nativeCalls = 0;
    messenger.setMockMethodCallHandler(_resolveChannel, (call) async {
      nativeCalls++;
      return null;
    });
    // 此处故意不发偏好变更通知，逐次门禁仍要生效。
    policy.denied.addAll({
      NetworkService.animeSync, NetworkService.animeTracker, NetworkService.animeExtensions, NetworkService.animeWebResolve,
    });
    policy.checks.clear();
    await expectLater(sync.sync(AnimeSyncSnapshot()), _denied);
    expect(policy.checks.last, NetworkService.animeSync);
    await expectLater(workspace.openWebDavSync(), _denied);
    await expectLater(together.connect(), throwsA(
      isA<SyncPlayException>().having((e) => e.failure, 'failure', SyncPlayFailure.rejected),
    ));
    await expectLater(workspace.bangumiSync.beginOAuth(clientId: 'demo'), _denied);
    expect(policy.checks.last, NetworkService.animeTracker);
    expect(await workspace.trackerVault.takePending(), isNull);
    await expectLater(workspace.extensions.fetchRepository('demo', Uri.parse('https://repo.example.org/')), _denied);
    expect(policy.checks.last, NetworkService.animeExtensions);
    final result = await workspace.mediaResolver.resolve(_request());
    expect(result.status, AnimeMediaResolveStatus.blocked);
    expect(policy.checks.last, NetworkService.animeWebResolve);
    expect(nativeCalls, 0);
  });

  test('观察期间撤回网页解析权限，原生返回的候选不再交付', () async {
    final workspace = await open();
    messenger.setMockMethodCallHandler(_resolveChannel, (call) async {
      final args = call.arguments as Map<Object?, Object?>;
      policy.denied.add(NetworkService.animeWebResolve);
      return {
        'sessionId': args['sessionId'],
        'status': 'found',
        'candidates': [
          {
            'url': 'https://anime.example.org/watch.mp4',
            'format': 'mp4',
            'httpMethod': 'GET',
            'discoveredBy': 'dom',
          },
        ],
      };
    });
    final result = await workspace.mediaResolver.resolve(_request());
    expect(policy.denied, {NetworkService.animeWebResolve});
    expect(result.status, AnimeMediaResolveStatus.blocked);
    expect(result.candidates, isEmpty);
  });

  test('偏好变更已发起原生取消，紧接着清除仍须等窗口交接完成', () async {
    final workspace = await open();
    final started = Completer<void>();
    final cancelling = Completer<void>();
    final acknowledged = Completer<void>();
    final reply = Completer<Object?>();
    messenger.setMockMethodCallHandler(_resolveChannel, (call) async {
      if (call.method == 'resolve') {
        started.complete();
        return reply.future;
      }
      cancelling.complete();
      await acknowledged.future;
      reply.complete(null);
      return null;
    });
    final active = workspace.mediaResolver.resolve(_request());
    await started.future.timeout(_deadline);
    policy.switchToLocal();
    await pumpEventQueue();
    expect(cancelling.isCompleted, isFalse);
    policy.deny(NetworkService.animeWebResolve);
    await cancelling.future.timeout(_deadline);
    expect((await active).status, AnimeMediaResolveStatus.cancelled);
    final clearing = workspace.clearAll();
    try {
      await pumpEventQueue();
      expect(storage.cleared, isEmpty);
    } finally {
      acknowledged.complete();
    }
    await clearing.timeout(_deadline);
    expect(storage.cleared, _Storage.anime);
  });

  test('房间只随发起入口离开，迟到的关闭不影响新入口', () async {
    final first = await open();
    final second = await open();
    final old = await _room(first);
    await first.close();
    expect(old.connect, throwsStateError);

    final current = await _room(second);
    await first.leaveSyncPlay(old);
    policy.denied.add(NetworkService.animeSync);
    await expectLater(current.connect(), throwsA(
      isA<SyncPlayException>().having((error) => error.failure, '联网门禁', SyncPlayFailure.rejected),
    ));
    await second.leaveSyncPlay();
    expect(current.connect, throwsStateError);
  });

  test('另一入口清除时，旧播放器立即失去写入资格且设置仍可读', () async {
    final first = await open();
    final other = await open();
    final current = first.captureGeneration();
    var events = 0;
    final resets = first.externalClears.listen((_) {
      events++;
      expect(current(), isFalse);
      expect(first.currentSettings.readDefault(AnimeDefault.playbackSpeed), 1);
    });
    addTearDown(resets.cancel);
    await first.updateSettings((settings) => settings.withDefault(AnimeDefault.playbackSpeed, 2.0));
    expect(current(), isTrue);
    await other.clearAll();
    expect(events, 1);
    expect(current(), isFalse);
    expect(first.captureGeneration()(), isTrue);
    expect(first.currentSettings.readDefault(AnimeDefault.playbackSpeed), 1);
  });

  test('下载与一起看的订阅暂停时工作区仍能关闭，恢复接收后各自收到结束事件', () async {
    final workspace = await open();
    final together = await _room(workspace);
    final paused = [
      for (final stream in <Stream<void>>[workspace.downloads.changes, together.events, together.chats, workspace.externalClears])
        stream.listen(null)..pause(),
    ];
    for (final subscription in paused) {
      addTearDown(subscription.cancel);
    }
    await workspace.close().timeout(_deadline);
    final ended = Future.wait(paused.map((subscription) => subscription.asFuture<void>()));
    for (final subscription in paused) {
      subscription.resume();
    }
    await ended.timeout(_deadline);
  });

  test('路由器通过已启用的规则搜索，浏览门禁拒绝时不发起请求', () async {
    final workspace = await open();
    final ids = await workspace.extensions.importKazumi(jsonEncode({
      'name': '合成动画',
      'api': 10,
      'baseURL': 'https://anime.example.org',
      'searchURL': '/search?q=@keyword',
      'searchList': '//a',
    }));
    final id = ids.single;
    await workspace.extensions.setEnabled(id, true);
    policy.denied.add(NetworkService.animeBrowse);
    final hit = await workspace.router.retrySource(id, '合成', workspace.extensionSearch.source(id));
    expect(hit.status, AnimeSearchStatus.denied);
    expect(policy.checks.last, NetworkService.animeBrowse);
  });

  test('图标交付前复核另一句柄修改的 SQLite pin、注册表和授权代次', () async {
    final signing = await TestSigning.create();
    final verifier = DeviceAnimeSignedVerifier(keys: signing.keys);
    final png = File('test/fixtures/manga_native/page.png').readAsBytesSync();
    const sha = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
    final pin = signing.keys.singleWhere((key) => key.keyId == 'offline-test');
    final repo = AnimePluginRepo(repoId: 'demo', url: Uri.parse('https://repo.example.test/catalog'),
        name: '合成仓库', updatedAt: DateTime.now().toUtc(), trust: AnimeExtensionTrust.thirdPartyPinned,
        pinnedPublicKey: pin.publicKey, enabled: true);
    final catalog = await signing.seal({
      'format': 1, 'version': 1, 'repoId': 'demo', 'publishedAt': '2025-01-01T00:00:00Z',
      'plugins': [{'id': 'sample', 'version': 1, 'url': 'https://repo.example.test/1.sxdanime',
          'size': 1024, 'sha256': sha, 'iconUrl': 'https://repo.example.test/1.png',
          'iconSha256': sha256.convert(png).toString()}],
    }, SignedContent.animePlugin, [signing.offline]);
    Future<void> Function()? during;
    http.Client client() => MockClient((_) async {
      await during?.call();
      return http.Response.bytes(png, 200);
    });
    Future<AnimeGatewayWorkspace> handle() async {
      final target = await openAnimeGatewayWorkspace(root, network: policy, createClient: client,
          envelopeVerifier: verifier.verify);
      addTearDown(target.close);
      return target;
    }
    final first = await handle(), second = await handle();
    await first.extensions.refreshRepository('demo', utf8.encode(jsonEncode(catalog)),
        pinnedKey: AnimeRepoKey(keyId: pin.keyId, publicKey: pin.publicKey), registration: repo);
    Future<Uint8List?> icon() => first.extensions.resolvePluginIcon('demo', 'sample', sha);
    expect(await icon(), png);
    during = () => second.savePluginRepo(
        AnimePluginRepo.fromJson({...repo.toJson(), 'pinnedPublicKey': signing.keys.first.publicKey}));
    expect(await icon(), isNull);
    await second.savePluginRepo(repo);
    during = () async {
      policy.deny(NetworkService.animeExtensions);
      policy.denied.remove(NetworkService.animeExtensions);
    };
    await expectLater(icon(), _cancelled);
    during = () async {
      final store = AnimePluginStore(root);
      final data = await store.readRegistry();
      data['repos']['demo']['pin']['keyId'] = 'other';
      await store.writeRegistry(data);
    };
    expect(await icon(), isNull);
  });

  test('关闭最后一个动漫句柄时首镜像在途分发按取消收尾，不污染共用镜像', () async {
    final hub = EndpointRouteHub();
    addTearDown(hub.dispose);
    final sent = Completer<void>(), blocked = Completer<http.Response>();
    final workspace = await openAnimeGatewayWorkspace(root, network: policy, routeHub: hub,
        createClient: () => MockClient((_) async {
          sent.complete();
          return blocked.future;
        }));
    addTearDown(workspace.close);
    final fetch = workspace.extensions.inspectExtensionRepo(Uri.parse(kOfficialPluginHubAnimeCatalogUrl));
    final cancelled = expectLater(fetch, _cancelled);
    await sent.future.timeout(_deadline);
    await workspace.close().timeout(_deadline);
    blocked.complete(http.Response('invalid', 200));
    await cancelled.timeout(_deadline);
    expect(hub.mirrorSnapshot.lastFailureClass, isNull);
    expect(hub.mirrorSnapshot.candidates.first.status, EndpointHealthStatus.unknown);
    await hub.selectMirror(EndpointHubMirrorId.testingCf);
  });

  test('已登记仓库须同时核对 SQLite 公钥和签名注册表 keyId，任一不符都不交付目录', () async {
    final signing = await TestSigning.create();
    final workspace = await open(verifier: DeviceAnimeSignedVerifier(keys: signing.keys));
    final bytes = packAnimePlugin(manifest: animeManifest(), script: 'defineAnimeSource({});', license: 'MIT');
    final catalog = await signing.seal({
      'format': 1, 'version': 1, 'repoId': 'demo', 'publishedAt': '2025-01-01T00:00:00Z',
      'plugins': [{'id': 'sample', 'version': 1, 'url': 'https://repo.example.test/1.sxdanime',
          'size': bytes.length, 'sha256': parseAnimePluginPackage(bytes).sha256}],
    }, SignedContent.animePlugin, [signing.offline]);
    final pin = signing.keys.singleWhere((key) => key.keyId == 'offline-test');
    final repo = AnimePluginRepo(repoId: 'demo', url: Uri.parse('https://repo.example.test/catalog'),
        name: '合成仓库', updatedAt: DateTime.now().toUtc(), trust: AnimeExtensionTrust.thirdPartyPinned,
        pinnedPublicKey: pin.publicKey, enabled: true);
    await workspace.extensions.refreshRepository('demo', utf8.encode(jsonEncode(catalog)),
        pinnedKey: AnimeRepoKey(keyId: pin.keyId, publicKey: pin.publicKey), registration: repo);
    await workspace.extensions.install('demo', 'sample', bytes: bytes);
    final store = AnimePluginStore(root);
    final registry = await store.readRegistry();
    registry['repos']['demo'].remove('registered'); // 旧版没有来源标记，仍须核对 SQLite。
    await store.writeRegistry(registry);
    await workspace.extensions.requireEnabled('sample');
    Future<void> rejected() async {
      await expectLater(workspace.extensions.catalog('demo'), throwsFormatException);
      await expectLater(workspace.extensions.requireEnabled('sample'), throwsFormatException);
      await expectLater(workspace.extensions.setEnabled('sample', true), throwsStateError);
    }
    await workspace.savePluginRepo(AnimePluginRepo.fromJson({...repo.toJson(), 'pinnedPublicKey': signing.keys.first.publicKey}));
    await rejected();
    await workspace.savePluginRepo(repo);
    registry['repos']['demo']['pin']['keyId'] = 'other';
    await store.writeRegistry(registry);
    await rejected();
  });

  test('扩展目录通过设备验签，官方与固定公钥都拒绝同一把钥签的漫画或影院信封', () async {
    final signing = await TestSigning.create();
    final verifier = DeviceAnimeSignedVerifier(keys: signing.keys);
    final workspace = await open(verifier: verifier);
    const payload = <String, Object?>{
      'format': 1, 'version': 1, 'repoId': 'demo', 'publishedAt': '2025-01-01T00:00:00Z', 'plugins': <Object?>[],
    };
    Future<Uint8List> seal(SignedContent content) async =>
        utf8.encode(jsonEncode(await signing.seal(payload, content, [signing.offline])));
    final signed = await seal(SignedContent.animePlugin);
    await workspace.extensions.refreshRepository('demo', signed);
    expect(await workspace.extensions.catalog('demo'), isEmpty);
    final pin = signing.keys.singleWhere((key) => key.keyId == 'offline-test').publicKey;
    const pinned = DeviceAnimeSignedVerifier(keys: []);
    expect(await pinned.verify(signed, pinnedPublicKeyBase64: pin), utf8.encode(jsonEncode(payload)));
    final unverified = throwsA(isA<SignedEnvelopeException>().having((e) => e.reason, 'reason', 'unverified'));
    await expectLater(verifier.verify(signed, pinnedPublicKeyBase64: signing.keys.first.publicKey), unverified);
    for (final content in [SignedContent.mangaPlugin, SignedContent.cinema]) {
      final foreign = await seal(content);
      await expectLater(verifier.verify(foreign), unverified);
      await expectLater(pinned.verify(foreign, pinnedPublicKeyBase64: pin), unverified);
      await expectLater(workspace.extensions.refreshRepository('demo', foreign), throwsFormatException);
    }
  });

  test('iOS 只清理带有仅本机保护的动漫钥匙串命名空间', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    debugCampusOsOverride = CampusOs.ios;
    final workspace = await open();
    await workspace.clearAll();
    expect(storage.cleared, _Storage.anime);
    expect(storage.records, _Storage.other);
  });

  test('复用工作区不允许更换验签信任表或构建号，关闭其中一个入口不撤销另一个入口', () async {
    final workspace = await open();
    await expectLater(open(verifier: const DeviceAnimeSignedVerifier(keys: [])), throwsStateError);
    await expectLater(openAnimeGatewayWorkspace(
      root, network: policy, appBuild: 2, envelopeVerifier: const DeviceAnimeSignedVerifier().verify,
    ), throwsStateError);
    final other = await open();
    final queue = workspace.downloads;
    await workspace.close();
    expect(other.downloads, same(queue));
    await queue.start();
    expect(() => workspace.bangumi, throwsStateError);
  });

  test('替换密钥或移除账号时立即撤销原有 WebDAV 会话', () async {
    final workspace = await open();
    await workspace.syncCredentialVault.write(_config);
    await workspace.syncKeyVault.generate();
    final beforeRotation = await workspace.openWebDavSync();
    await workspace.syncKeyVault.rotate();
    policy.denied.add(NetworkService.animeSync);
    await expectLater(beforeRotation.sync(AnimeSyncSnapshot()), _cancelled);
    policy.denied.remove(NetworkService.animeSync);
    final beforeRemoval = await workspace.openWebDavSync();
    await workspace.syncCredentialVault.deleteAll();
    policy.denied.add(NetworkService.animeSync);
    await expectLater(beforeRemoval.sync(AnimeSyncSnapshot()), _cancelled);
  });

  test('切到仅本机保留追踪会话，撤权后旧客户端不能撤销当前授权', () async {
    final workspace = await open();
    final tracker = workspace.bangumiSync;
    policy.switchToLocal();
    expect(workspace.bangumiSync, same(tracker));
    policy.deny(NetworkService.animeTracker);
    await expectLater(tracker.beginOAuth(clientId: 'demo'), _cancelled);
    await expectLater(workspace.bangumiSync.beginOAuth(clientId: 'demo'), _denied);
    await workspace.trackerVault.save(const AnimeTrackerTokenRecord(
      accessToken: 'sample', username: 'demo', nickname: '合成账号', authMode: AnimeTrackerAuthMode.pat,
    ));
    await expectLater(tracker.disconnect(), _cancelled);
    expect((await workspace.trackerVault.read())?.username, 'demo');
  });

  test('单个凭据库清理失败会报告错误，其余库照常清除，重试可以收尾', () async {
    final workspace = await open();
    await workspace.saveSettings(const AnimeSettings(incognito: true));
    await workspace.syncCredentialVault.write(_config);
    storage.failDelete = 'superxd_anime_sync';
    await expectLater(workspace.clearAll(), throwsA(isA<PlatformException>()));
    expect(storage.cleared, {'superxd_anime_tracker', 'superxd_anime_keys'});
    expect((await workspace.syncCredentialVault.read())?.endpointUrl, _config.endpointUrl);
    expect((await workspace.loadSettings()).incognito, isFalse);
    storage.failDelete = null;
    await workspace.clearAll();
    expect(storage.cleared, _Storage.anime);
    expect(storage.records, _Storage.other);
  });

  test('多个入口共用离线队列，清除会终止嗅探、撤销租约、清空动漫三库和离线文件，仍能继续使用', () async {
    final workspace = await open();
    final other = await open();
    final queue = workspace.downloads;
    final store = workspace.offlineStore;
    expect(other.downloads, same(queue));
    expect(other.offlineStore, same(store));
    await workspace.saveSettings(const AnimeSettings(incognito: true, offlineQuotaBytes: 2 << 30));
    expect(store.quotaBytes, 2 << 30);
    await queue.start();
    final key = _episode.taskKey;
    await store.stage(_episode);
    await store.write(key, 'video.mp4', [1, 2, 3]);
    await store.commit(key);
    final offline = (await store.readable(key))!;
    expect(store.usedBytes, greaterThan(0));

    final cinema = File(path.join(root.path, 'toolbox', 'cinema', 'cinema.db'));
    await cinema.parent.create();
    await cinema.writeAsString('keep');
    await workspace.trackerVault.save(const AnimeTrackerTokenRecord(
      accessToken: 'sample', username: 'demo', nickname: '合成账号', authMode: AnimeTrackerAuthMode.pat,
    ));
    await workspace.syncCredentialVault.write(_config);
    await workspace.syncKeyVault.generate();
    expect(storage.records.keys.toSet(), {..._Storage.other.keys, ..._Storage.anime});
    final sync = await workspace.openWebDavSync();

    final media = workspace.media;
    Future<Object> lease() => media.registerStream(
      Uri.parse('https://anime.example.org/episode.mp4'), allowedHosts: {'anime.example.org'}, generation: 1,
    );
    await lease();
    final started = Completer<void>();
    final reply = Completer<Object?>();
    final calls = <String>[];
    messenger.setMockMethodCallHandler(_resolveChannel, (call) async {
      calls.add(call.method);
      if (call.method == 'resolve') {
        started.complete();
        return reply.future;
      }
      reply.complete(null);
      return null;
    });
    final active = workspace.mediaResolver.resolve(_request());
    await started.future.timeout(_deadline);
    await other.clearAll();
    expect((await active).status, AnimeMediaResolveStatus.cancelled);
    expect(calls, ['resolve', 'cancel']);
    await expectLater(lease(), throwsStateError);
    await expectLater(queue.start(), throwsStateError);
    await expectLater(sync.sync(AnimeSyncSnapshot()), _cancelled);
    await expectLater(store.deleteEpisode(key), throwsStateError);
    expect(await offline.exists(), isFalse);
    expect(storage.cleared, _Storage.anime);
    expect(storage.records, _Storage.other);
    expect(await cinema.readAsString(), 'keep');
    expect((await workspace.loadSettings()).incognito, isFalse);
    expect(await workspace.offlineStore.readable(key), isNull);
    expect(workspace.offlineStore.usedBytes, 0);
    expect(other.downloads, same(workspace.downloads));
  });
}
