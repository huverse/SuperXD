import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show Listenable;
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:synchronized/synchronized.dart';

import 'package:superxd/domain/anime_bangumi_routes.dart';
import 'package:superxd/domain/anime_danmaku_models.dart';
import 'package:superxd/domain/anime_media_resolve.dart';
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_plugin_models.dart';
import 'package:superxd/domain/anime_sync_models.dart';
import 'package:superxd/domain/anime_workspace_port.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/endpoint_route.dart';
import 'package:superxd/domain/manga_remote_models.dart' show MangaRemoteException, mangaHttpsOrigin;
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/domain/share_card.dart';
import 'package:superxd/gateway/anime/anime_bangumi_client.dart';
import 'package:superxd/gateway/anime/anime_bangumi_covers.dart';
import 'package:superxd/gateway/anime/anime_bangumi_sync.dart';
import 'package:superxd/gateway/anime/anime_dandan_client.dart';
import 'package:superxd/gateway/anime/anime_download_queue.dart';
import 'package:superxd/gateway/anime/anime_extension_search.dart';
import 'package:superxd/gateway/anime/anime_extension_service.dart';
import 'package:superxd/gateway/anime/anime_gateway_http.dart' show AnimeSourceCookieJar;
import 'package:superxd/gateway/anime/anime_kazumi_catalog.dart';
import 'package:superxd/gateway/anime/anime_media_gateway.dart';
import 'package:superxd/gateway/anime/anime_media_resolve_guard.dart';
import 'package:superxd/gateway/anime/anime_script_arbiter.dart';
import 'package:superxd/gateway/anime/anime_source_router.dart';
import 'package:superxd/gateway/anime/anime_syncplay_client.dart';
import 'package:superxd/gateway/anime/anime_trace_moe_client.dart';
import 'package:superxd/gateway/anime/anime_webdav_sync.dart';
import 'package:superxd/gateway/endpoint_route_hub.dart';
import 'package:superxd/local/anime_offline_store.dart';
import 'package:superxd/local/anime_plugin_store.dart';
import 'package:superxd/local/anime_sync_vault.dart';
import 'package:superxd/local/anime_tracker_vault.dart';
import 'package:superxd/local/anime_workspace.dart';

// 普通入口和快捷入口可能重叠。只串行交接设备资源，网络、数据库读写和下载不占用这把锁。
final _lifecycle = Lock();
final _devices = <String, _DeviceWorkspace>{};

Future<AnimeGatewayWorkspace> openAnimeGatewayWorkspace(
  Directory root, {
  required NetworkPolicy network,
  AnimeMediaResolvePort? mediaResolver,
  AnimeEnvelopeVerifier? envelopeVerifier,
  EndpointRouteHub? routeHub,
  int appBuild = 0,
  AnimeTrackerVault? trackerVault,
  AnimeSyncCredentialVault? syncCredentialVault,
  AnimeSyncKeyVault? syncKeyVault,
  // 仅供离线回放。各客户端独立关闭，生产环境沿用 CampusHttp.publicOnly。
  http.Client Function()? createClient,
  Future<void> Function(AnimeSettings)? onSaveSettings,
}) => _lifecycle.synchronized(() async {
  final path = p.normalize(root.absolute.path);
  var device = _devices[path];
  if (device == null) {
    final local = await openAnimeWorkspace(root);
    try {
      device = _DeviceWorkspace(
        root: Directory(path),
        local: local,
        network: network,
        routeHub: routeHub,
        createClient: createClient,
        onSaveSettings: onSaveSettings,
        appBuild: appBuild,
        verify: envelopeVerifier,
        tracker: trackerVault ?? SecureAnimeTrackerVault(),
        credentials: syncCredentialVault ?? SecureAnimeSyncCredentialVault(),
        keys: syncKeyVault ?? SecureAnimeSyncKeyVault(),
      );
      await device.start();
      _devices[path] = device;
    } catch (_) {
      await local.close();
      rethrow;
    }
  } else if (!identical(network, device.network) ||
      routeHub != null && !identical(device.routeHub, routeHub) ||
      createClient != device.createClient ||
      appBuild != device.appBuild ||
      envelopeVerifier != device.verify ||
      trackerVault != null && !identical(trackerVault, device.tracker) ||
      syncCredentialVault != null && !identical(syncCredentialVault, device.credentials) ||
      syncKeyVault != null && !identical(syncKeyVault, device.keys)) {
    throw StateError('同一动漫工作区必须共用联网、验签配置和凭据库');
  }
  final workspace = AnimeGatewayWorkspace._(device, mediaResolver);
  device.handles.add(workspace);
  return workspace;
});

final class _DeviceWorkspace {
  _DeviceWorkspace({
    required this.root,
    required this.local,
    required this.network,
    required this.routeHub,
    required this.createClient,
    this.onSaveSettings,
    required this.appBuild,
    required this.verify,
    required this.tracker,
    required this.credentials,
    required this.keys,
  });

  final Directory root;
  final AnimeWorkspace local;
  final NetworkPolicy network;
  final EndpointRouteHub? routeHub;
  late final bangumiHub = routeHub ?? EndpointRouteHub();
  final http.Client Function()? createClient;
  final Future<void> Function(AnimeSettings)? onSaveSettings;
  final settingLock = Lock();
  final int appBuild;
  final AnimeEnvelopeVerifier? verify;
  final AnimeTrackerVault tracker;
  final AnimeSyncCredentialVault credentials;
  final AnimeSyncKeyVault keys;
  final handles = <AnimeGatewayWorkspace>{};
  final _draining = <Future<void>>{};
  late _Engines engines;
  bool clearing = false;
  int syncGeneration = 0;

  Future<void> start() async {
    engines = _Engines(this, await readSettings());
    try {
      // 分片核算只阻塞下载操作。队列保留原始结果供调用者等待，清除或关闭也须等同一次对账收尾。
      unawaited(engines.downloads.start().catchError((Object error, StackTrace stack) {
        campusLog('[AnimeDownload] action=reconcile errorType=${error.runtimeType}\n$stack');
      }));
      if (network case final Listenable changes) changes.addListener(_networkChanged);
      credentials.addListener(_invalidateSync);
      keys.addListener(_invalidateSync);
    } catch (_) {
      await engines.close();
      if (routeHub == null) bangumiHub.dispose();
      rethrow;
    }
  }

  Future<AnimeSettings> readSettings() async => AnimeBangumiClient.restoredSettings(await local.loadSettings());

  void _invalidateSync() {
    syncGeneration++;
    engines.closeWebDav();
  }

  // 偏好回调不能阻塞通知。紧随其后的清除或关闭仍须等已发出的取消回执。
  void _track(Future<void> task) {
    _draining.add(task);
    unawaited(task.catchError((Object error, StackTrace stack) {
      campusLog('[Anime] action=stop_network errorType=${error.runtimeType}\n$stack');
    }).whenComplete(() {
      _draining.remove(task);
    }));
  }

  void _networkChanged() {
    if (clearing) return;
    if (!network.allows(NetworkService.animeBrowse)) {
      engines.bangumi.cancelPending();
      engines.covers.invalidate();
      engines.traceMoe.cancelPending();
    }
    if (!network.allows(NetworkService.animeExtensions)) {
      engines.kazumiCatalog.cancelPending();
      engines.extensions.cancelPending();
    }
    engines.media.cancelDeniedSidecars();
    if (!network.allows(NetworkService.animeDanmaku)) engines.downloads.cancelDanmaku();
    if (!network.allows(NetworkService.animeDownload)) _track(engines.downloads.pauseAll());
    if (!network.allows(NetworkService.animeTracker)) {
      engines.resetTracker();
    } else if (!network.allows(NetworkService.animeAuto)) {
      engines.stopAutoTracker();
    }
    // 长连接和原生窗口无法靠下一次 HTTP 请求的门禁停止。
    if (!network.allows(NetworkService.animeSync)) {
      _invalidateSync();
      _track(engines.leaveRoom());
    }
    if (!network.allows(NetworkService.animeWebResolve)) {
      for (final handle in handles) {
        _track(handle._stopResolver());
      }
    }
  }

  Future<void> clear(AnimeGatewayWorkspace owner) async {
    clearing = true;
    bangumiHub.bumpWorkspaceGeneration(EndpointScope.animeBangumi, root.path);
    for (final handle in handles) {
      if (handle != owner) handle._externalClears.add(null);
    }
    try {
      try {
        await Future.wait([engines.close(), ..._draining, for (final handle in handles) handle._stopResolver()]);
      } finally {
        // 单个存储失败也要尝试其余三处，全部收尾后向调用者报告失败。
        await Future.wait([local.clearAll(), tracker.deleteAll(), credentials.deleteAll(), keys.deleteAll()]);
      }
    } finally {
      // 页面清除后可继续使用，旧客户端和旧队列不得再写入新目录。
      engines = _Engines(this, const AnimeSettings());
      clearing = false;
    }
  }

  Future<void> release(AnimeGatewayWorkspace handle) async {
    handles.remove(handle);
    // 订阅者可能已暂停，不能占住设备锁等待它恢复。
    unawaited(handle._externalClears.close());
    unawaited(handle._routeChanges.close());
    if (engines.roomOwner == handle) await engines.leaveRoom();
    if (engines.webDavOwner == handle) engines.closeWebDav();
    if (handles.isNotEmpty) {
      await Future.wait([handle._stopResolver(), ..._draining]);
      return;
    }
    _devices.remove(root.path);
    bangumiHub.bumpWorkspaceGeneration(EndpointScope.animeBangumi, root.path);
    if (network case final Listenable changes) changes.removeListener(_networkChanged);
    credentials.removeListener(_invalidateSync);
    keys.removeListener(_invalidateSync);
    try {
      await Future.wait([engines.close(), handle._stopResolver(), ..._draining]);
    } finally {
      if (routeHub == null) bangumiHub.dispose();
      await local.close();
    }
  }
}

/// 同一代共用一份路由请求窗口、扩展仓库和离线配额。只有用户发起同步或一起看才建立对应会话。
final class _Engines {
  _Engines(this.device, this.settings) {
    final createClient = device.createClient;
    bool browse() => allows(NetworkService.animeBrowse);
    covers = AnimeBangumiCovers(device.bangumiHub, device.root.path, settings, browse, createClient);
    bangumi = AnimeBangumiClient(
      routeHub: device.bangumiHub,
      workspaceId: device.root.path,
      client: createClient?.call(),
      onBeforeRequest: browse,
      hostMode: settings.bangumiHostMode,
      pinnedApiCandidate: settings.bangumiPinnedApiCandidate,
      mirror: settings.bangumiMirror,
      showNsfw: settings.showNsfw,
    );
    traceMoe = AnimeTraceMoeClient(client: createClient?.call(), onBeforeRequest: browse);
    const appId = String.fromEnvironment('SUPERXD_DANDAN_APPID');
    const secret = String.fromEnvironment('SUPERXD_DANDAN_SECRET');
    danDan = const AnimeDanDanSigner(appId: appId, appSecret: secret).enabled
        ? AnimeDanDanClient(
            client: createClient?.call(),
            appId: appId,
            appSecret: secret,
            onBeforeRequest: () => allows(NetworkService.animeDanmaku),
          )
        : null;
    // [人工决策-2026-12-24 17:20:00] 交互验证仅在当前工作区内按来源共用，不写入偏好或同步快照。
    final cookies = AnimeSourceCookieJar();
    media = AnimeMediaGateway(client: createClient?.call(), onBeforeRequest: browse, cookieJar: cookies);
    kazumiCatalog = AnimeKazumiCatalog(
      client: createClient?.call(),
      onBeforeRequest: () => allows(NetworkService.animeExtensions),
    );
    plugins = AnimePluginStore(device.root);
    extensions = AnimeExtensionService(
      cookieJar: cookies,
      store: plugins,
      repositoryIndex: device.local,
      lookupRepo: device.local.loadPluginRepo,
      routeHub: device.routeHub,
      workspaceId: device.root.path,
      client: createClient?.call(),
      appBuild: device.appBuild,
      verify: device.verify ?? (_, {pinnedPublicKeyBase64}) async => throw const FormatException('未配置动漫验签'),
      onBeforeRequest: () => allows(NetworkService.animeExtensions),
    );
    final window = AnimeRequestWindow();
    router = AnimeSourceRouter(client: createClient?.call(), onBeforeRequest: browse, window: window);
    _extensionChanges = extensions.changes.listen((id) {
      router.cancelSource(id);
      media.cancelDeniedSidecars();
    });
    search = AnimeExtensionSearch(
      createClient: createClient,
      service: extensions,
      window: window,
      onBeforeRequest: browse,
    );
    offline = AnimeOfflineStore(
      Directory(p.join(device.root.path, 'toolbox', 'anime')),
      quotaBytes: settings.offlineQuotaBytes,
    );
    downloads = AnimeDownloadQueue(
      cookieJar: cookies,
      store: offline,
      client: createClient?.call(),
      episodeConcurrency: settings.readDefault(AnimeDefault.episodeConcurrency),
      segmentConcurrency: settings.readDefault(AnimeDefault.segmentConcurrency),
      onBeforeRequest: () => allows(NetworkService.animeDownload),
      onBeforeDanmakuRequest: () => settings.danmakuEnabled && allows(NetworkService.animeDanmaku),
      loadMetadata: device.local.loadDownloadMetadata,
      danDan: danDan,
    );
  }

  final _DeviceWorkspace device;
  AnimeSettings settings;
  late final AnimeBangumiClient bangumi;
  late final AnimeBangumiCovers covers;
  late final AnimeTraceMoeClient traceMoe;
  late final AnimeDanDanClient? danDan;
  late final AnimeMediaGateway media;
  late final StreamSubscription<String> _extensionChanges;
  late final AnimePluginStore plugins;
  late final AnimeExtensionService extensions;
  late final AnimeKazumiCatalog kazumiCatalog;
  late final AnimeSourceRouter router;
  late final AnimeExtensionSearch search;
  late final AnimeOfflineStore offline;
  late final AnimeDownloadQueue downloads;
  AnimeBangumiSync? _tracker;
  AnimeBangumiSync get bangumiSync => _tracker ??= AnimeBangumiSync(
    vault: device.tracker,
    client: device.createClient?.call(),
    onBeforeRequest: () => allows(NetworkService.animeTracker),
  );
  AnimeBangumiSync? _autoTracker;
  AnimeBangumiSync get autoBangumiSync => _autoTracker ??= AnimeBangumiSync(
    vault: device.tracker,
    client: device.createClient?.call(),
    onBeforeRequest: () async =>
        (await device.tracker.read())?.autoPush == true &&
        !settings.incognito &&
        allows(NetworkService.animeAuto) &&
        allows(NetworkService.animeTracker),
  );
  AnimeWebDavSync? webDav;
  AnimeGatewayWorkspace? webDavOwner;
  AnimeSyncPlayClient? room;
  AnimeGatewayWorkspace? roomOwner;
  bool _closed = false;

  bool allows(NetworkService purpose) => !_closed && device.network.allows(purpose);

  void closeWebDav() {
    webDav?.close();
    webDav = null;
    webDavOwner = null;
  }

  void stopAutoTracker() {
    _autoTracker?.close();
    _autoTracker = null;
  }

  void resetTracker() {
    stopAutoTracker();
    _tracker?.close();
    _tracker = null;
  }

  Future<void> leaveRoom() async {
    final current = room;
    room = null;
    roomOwner = null;
    await current?.close();
  }

  Future<void> close() async {
    _closed = true;
    final leases = media.close();
    bangumi.close();
    covers.invalidate();
    traceMoe.close();
    danDan?.close();
    resetTracker();
    closeWebDav();
    extensions.close();
    kazumiCatalog.close();
    await Future.wait([
      _extensionChanges.cancel(),
      leases,
      downloads.close().whenComplete(offline.close),
      leaveRoom(),
      search.close(),
      router.close(),
      // 等待已进入仓库互斥区的安装或撤回落盘，防止清除后重建旧目录。
      plugins.withRegistry(() async {}),
    ]);
  }
}

/// 工作区开关和本机操作均不联网，不受设备联网偏好变更影响。
final class AnimeGatewayWorkspace implements EndpointRouteProvider, PluginCatalogProbe, PluginCatalogVersion,
    AnimeBangumiRoutePort, AnimeRouteSettingsChanges,
    AnimeGatewayPort, AnimeSettingsUpdater, AnimeWorkspaceResets, AnimeWatchListPort, AnimeUndoPort {
  AnimeGatewayWorkspace._(this._device, this._resolver);

  final _DeviceWorkspace _device;
  final AnimeMediaResolvePort? _resolver;
  final _routeChanges = StreamController<void>.broadcast();
  @override
  Stream<void> get externalRouteSettings => _routeChanges.stream;

  final _externalClears = StreamController<void>.broadcast(sync: true);
  @override
  Stream<void> get externalClears => _externalClears.stream;

  AnimeMediaResolveGuard? _guard;
  Future<void>? _closing;

  _DeviceWorkspace get _active {
    if (_closing != null || _device.clearing) throw StateError('动漫工作区已关闭或正在清除');
    return _device;
  }

  // 播放结束可晚于另一个入口的清除。旧会话即使仍在退场也不能再写进度。
  bool Function() captureGeneration() {
    final engines = _engines;
    return () => _closing == null && !_device.clearing && identical(engines, _device.engines);
  }

  @override
  EndpointRoutePort? get endpointRoutes => _active.routeHub;

  @override
  Stream<void> get changes => _device.bangumiHub.changes;

  @override
  List<EndpointGroupSnapshot> get bangumiGroups => _closing != null || _device.clearing
      ? defaultBangumiGroups(const AnimeSettings()) : [bangumi.catalogSnapshot, _engines.covers.snapshot];

  Future<void> get coverCancel => _device.engines.covers.cancel;
  AnimeSettings get coverPolicySettings =>
      _device.clearing || _closing != null ? const AnimeSettings() : _device.engines.covers.policy;
  bool canSendCover(Uri target) => allows(NetworkService.animeBrowse) && _engines.covers.canSend(target);
  AnimeCoverObservation get onCoverNetwork => _device.engines.covers.onNetwork;

  final _probes = <Completer<void>>{};

  @override
  Future<void> probeBangumiRoutes({String? candidateId, required Future<void> cancel}) async {
    if (!allows(NetworkService.animeBrowse)) throw const AnimeGatewayException(AnimeGatewayError.denied);
    final engines = _engines;
    final stop = Completer<void>();
    _probes.add(stop);
    void abort(Object? _) {
      if (!stop.isCompleted) stop.complete();
    }
    final subscription = cancel.asStream().listen(abort, onError: abort);
    try {
      await Future<void>.value();
      if (stop.isCompleted || _closing != null || _device.clearing || engines._closed) return;
      // 各候选立即向同一个 Hub 报名，排队耗时包含在探测预算里。
      await Future.wait([
        for (final group in bangumiGroups)
          for (final row in group.candidates)
            if (candidateId == null || row.candidateId == candidateId)
              if (group.groupId == 'cover')
                engines.covers.probe(row.candidateId, stop.future)
              else
                engines.bangumi.probeCatalogCandidate(row.candidateId, stop.future),
      ]);
    } finally {
      _probes.remove(stop);
      await subscription.cancel();
    }
  }

  @override
  Future<int> verifiedCatalogVersion(String repoId) => extensions.verifiedCatalogVersion(repoId);

  @override
  Future<void> probeCatalog(String repoId, EndpointHubMirrorId mirror, Future<void> cancel) =>
      extensions.probeCatalog(repoId, mirror, cancel);

  AnimeWorkspace get _local => _active.local;
  _Engines get _engines => _active.engines;
  AnimeBangumiClient get bangumi => _engines.bangumi;
  AnimeTraceMoeClient get traceMoe => _engines.traceMoe;
  AnimeDanDanClient? get danDan => _engines.danDan;
  AnimeMediaGateway get media => _engines.media;
  AnimeExtensionService get extensions => _engines.extensions;
  AnimeKazumiCatalog get kazumiCatalog => _engines.kazumiCatalog;
  AnimeSourceRouter get router => _engines.router;
  AnimeExtensionSearch get extensionSearch => _engines.search;
  AnimeDownloadQueue get downloads => _engines.downloads;
  AnimeOfflineStore get offlineStore => _engines.offline;
  AnimeBangumiSync get bangumiSync => _engines.bangumiSync;
  AnimeBangumiSync get autoBangumiSync => _engines.autoBangumiSync;
  AnimeTrackerVault get trackerVault => _active.tracker;
  AnimeSyncCredentialVault get syncCredentialVault => _active.credentials;
  AnimeSyncKeyVault get syncKeyVault => _active.keys;

  @override
  bool get danDanConfigured => danDan != null;

  @override
  Future<List<AnimeDanmakuItem>> fetchDanmaku(int episodeId) async =>
      await danDan?.fetchComments(episodeId, chConvert: currentSettings.readDefault(AnimeDefault.chConvert)) ?? const [];

  @override
  AnimeMediaResolvePort get mediaResolver {
    final engines = _engines;
    return _guard ??= AnimeMediaResolveGuard(
      _resolver,
      canResolve: () => _closing == null && engines.allows(NetworkService.animeWebResolve),
    );
  }

  Future<void> _stopResolver() async {
    final guard = _guard;
    _guard = null;
    await guard?.close();
  }

  Future<AnimeSyncState> readSyncState() async {
    final sources = await extensions.installed();
    final rules = <AnimePendingRule>[];
    // 本机清单不记录安装时间，用固定起点以免每次读取都改变摘要。
    final unknown = DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    for (final source in sources) {
      if (source.revoked) continue;
      try {
        rules.add(AnimePendingRule(
          ruleId: source.id,
          name: source.name,
          kind: source.isKazumi ? AnimeRuleKind.kazumiJson.name : AnimeRuleKind.sxdAnime.name,
          version: source.package?.manifest.version.toString() ?? '',
          updatedAt: unknown,
        ));
      } on FormatException catch (error, stack) {
        // 自定义规则名可能带链接或令牌。只跳过这份摘要，不影响其他分区的备份。
        campusLog('[AnimeSync] action=omit_rule errorType=${error.runtimeType}\n$stack');
      }
    }
    return _local.readSyncState(installed: rules);
  }

  Future<void> validateSyncSnapshot(AnimeSyncState previous, AnimeSyncSnapshot snapshot) =>
      _local.validateSyncSnapshot(previous, snapshot);

  // 恢复与本机偏好的读改写共用一把锁。新偏好生效后才允许下一次局部更新。
  Future<void> commitSyncState(
    AnimeSyncState previous,
    AnimeSyncSnapshot snapshot, {
    AnimeWebDavSync? session,
    AnimeSyncCheckpoint? checkpoint,
  }) => _active.settingLock.synchronized(() async {
    final engines = _engines;
    if ((session == null) != (checkpoint == null) || session != null && session != engines.webDav) {
      throw const AnimeGatewayException(AnimeGatewayError.cancelled);
    }
    await _local.commitSyncState(previous, snapshot, checkpoint?.toJson());
    if (!identical(snapshot, previous.snapshot)) {
      final settings = await _active.readSettings();
      if (!engines._closed) _applySettings(engines, settings);
    }
  });

  Future<void> testWebDavConnection({(String, String)? expectedAccount}) async {
    final probe = await _webDav(probe: true, expectedAccount: expectedAccount);
    try {
      await probe.testConnection();
    } finally {
      final engines = _device.engines;
      if (engines.webDav == probe) engines.closeWebDav();
    }
  }

  Future<AnimeWebDavSync> openWebDavSync({(String, String)? expectedAccount, String? expectedFingerprint}) =>
      _webDav(probe: false, expectedAccount: expectedAccount, expectedFingerprint: expectedFingerprint);

  Future<AnimeWebDavSync> _webDav({
    required bool probe,
    (String, String)? expectedAccount,
    String? expectedFingerprint,
  }) async {
    final engines = _engines;
    final generation = _device.syncGeneration;
    bool allowed() => _closing == null && generation == _device.syncGeneration && engines.allows(NetworkService.animeSync);
    if (!allowed()) throw const AnimeGatewayException(AnimeGatewayError.denied);
    final config = await syncCredentialVault.read();
    final key = probe ? AnimeSyncKey.generate() : await syncKeyVault.read();
    if (_closing != null) throw const AnimeGatewayException(AnimeGatewayError.cancelled);
    if (!allowed()) throw const AnimeGatewayException(AnimeGatewayError.denied);
    if (config == null || key == null) throw StateError('尚未配置动漫同步账号或密钥');
    if (expectedAccount != null && expectedAccount != (config.endpointUrl, config.username) ||
        expectedFingerprint != null && expectedFingerprint != key.fingerprint) {
      throw StateError('当前配置已变更，请重新确认');
    }
    final next = AnimeWebDavSync(
      config: config,
      key: key,
      client: _device.createClient?.call(),
      onBeforeRequest: allowed,
    );
    engines.closeWebDav();
    engines.webDavOwner = this;
    return engines.webDav = next;
  }

  Future<AnimeSyncPlayClient> openSyncPlay({
    required Uri endpoint,
    required String username,
    required String room,
    required SyncPlayIdentity identity,
    String? password,
  }) => _lifecycle.synchronized(() async {
    final engines = _engines;
    await engines.leaveRoom();
    final client = AnimeSyncPlayClient(
      allowPlainTcp: endpoint.scheme == 'tcp',
      endpoint: endpoint,
      username: username,
      room: room,
      identity: identity,
      password: password,
      onBeforeConnect: () => _closing == null && engines.allows(NetworkService.animeSync),
    );
    engines.roomOwner = this;
    return engines.room = client;
  });

  // 迟到的退出只释放原会话，另一个入口已经加入的新房间不受影响。
  Future<void> leaveSyncPlay([AnimeSyncPlayClient? session]) => _lifecycle.synchronized(() async {
    if (_closing == null && _engines.roomOwner == this && (session == null || identical(_engines.room, session))) {
      await _engines.leaveRoom();
    } else {
      await session?.close();
    }
  });

  static const _services = {
    NetworkService.animeBrowse,
    NetworkService.animeDownload,
    NetworkService.animeExtensions,
    NetworkService.animeDanmaku,
    NetworkService.animeTracker,
    NetworkService.animeAuto,
    NetworkService.animeSync,
    NetworkService.animeWebResolve,
  };

  bool allows(NetworkService service, {bool userInitiated = true}) =>
      _closing == null &&
      !_device.clearing &&
      _services.contains(service) &&
      _engines.allows(service) &&
      (userInitiated || service != NetworkService.animeWebResolve && _engines.allows(NetworkService.animeAuto));

  // [人工决策-2026-12-23 19:05:06] D5 逐跳重问策略，自动任务还要获准后台联网，网页解析必须主动发起。
  // 此处只核对用途和公网 HTTPS 来源，连接阶段仍须由 CampusHttp.publicOnly 核对真实对端。
  bool allowsRequest(NetworkService service, Uri uri, {required bool userInitiated}) {
    if (_closing != null || _device.clearing || !_services.contains(service) || !_device.network.allows(service)) return false;
    if (!userInitiated && (service == NetworkService.animeWebResolve || !_device.network.allows(NetworkService.animeAuto))) {
      return false;
    }
    if (uri.scheme != 'https' || uri.host.isEmpty || uri.userInfo.isNotEmpty) return false;
    try {
      mangaHttpsOrigin(uri.origin);
      return true;
    } on MangaRemoteException {
      return false;
    } on FormatException {
      return false;
    }
  }

  @override
  AnimeSettings get currentSettings =>
      _device.clearing || _closing != null ? const AnimeSettings() : _device.engines.settings;

  void _applySettings(_Engines engines, AnimeSettings settings) {
    engines.bangumi.configure(
      hostMode: settings.bangumiHostMode,
      pinnedApiCandidate: settings.bangumiPinnedApiCandidate,
      mirror: settings.bangumiMirror,
      showNsfw: settings.showNsfw,
    );
    engines.covers.configure(settings);
    final previous = engines.settings;
    engines.settings = settings;
    if (previous.catalogConfiguration != settings.catalogConfiguration ||
        previous.coverConfiguration != settings.coverConfiguration) {
      for (final handle in _device.handles) {
        if (handle != this) handle._routeChanges.add(null);
      }
    }
    if (!settings.danmakuEnabled) engines.downloads.cancelDanmaku();
    engines.offline.quotaBytes = settings.offlineQuotaBytes > 0
        ? settings.offlineQuotaBytes
        : AnimeSettings.defaultOfflineQuotaBytes;
    engines.downloads.updateConcurrency(
      settings.readDefault(AnimeDefault.episodeConcurrency),
      settings.readDefault(AnimeDefault.segmentConcurrency),
    );
  }

  @override
  Future<AnimeSettings> loadSettings() => _active.settingLock.synchronized(() async {
    final engines = _engines;
    final settings = await _active.readSettings();
    if (!engines._closed) _applySettings(engines, settings);
    return settings;
  });

  @override
  Future<void> saveSettings(AnimeSettings settings) => updateSettings((_) => settings);

  @override
  Future<void> updateSettings(AnimeSettings Function(AnimeSettings) change) => _active.settingLock.synchronized(() async {
    final engines = _engines;
    final next = change(engines.settings);
    final settings = next.copyWith(
      bangumiMirror: AnimeBangumiClient.validateMirror(next.bangumiMirror),
      bangumiPinnedApiCandidate: next.bangumiPinnedApiCandidate,
    );
    if (settings.bangumiPinnedApiCandidate == BangumiCandidate.edge &&
        !engines.bangumi.supportsCandidate(BangumiCandidate.edge)) {
      throw const AnimeGatewayException(AnimeGatewayError.invalidInput);
    }
    final rollbackCover = engines.covers.beginRevocation(settings);
    try {
      await _device.onSaveSettings?.call(settings);
      await _local.saveSettings(settings);
    } catch (_) {
      rollbackCover();
      rethrow;
    }
    if (!engines._closed) _applySettings(engines, settings);
  });

  @override
  Future<void> upsertSubject(AnimeSubject subject) => _local.upsertSubject(subject);

  Future<List<String>> missingSubjectIds(String after, int limit) => _local.missingSubjectIds(after, limit);

  Future<int> hydrateSubjects(List<AnimeSubject> items) => _local.hydrateSubjects(items);
  @override
  Future<AnimeSubject?> loadSubject(String subjectId) => _local.loadSubject(subjectId);
  @override
  Future<void> upsertSeason(AnimeSeason season) => _local.upsertSeason(season);
  @override
  Future<List<AnimeSeason>> listSeasons(String subjectId) => _local.listSeasons(subjectId);
  Future<Map<int, String>> episodeSeasons(String subjectId, Map<int, String> localKeys) =>
      _local.episodeSeasons(subjectId, localKeys);
  Future<void> hydrateEpisodeSeasons(String subjectId, List<AnimeSeason> seasons, List<AnimeEpisode> episodes) =>
      _local.hydrateEpisodeSeasons(subjectId, seasons, episodes);
  @override
  Future<void> upsertEpisode(AnimeEpisode episode) => _local.upsertEpisode(episode);
  @override
  Future<List<AnimeEpisode>> listEpisodes(String subjectId, {String? seasonId}) =>
      _local.listEpisodes(subjectId, seasonId: seasonId);
  @override
  Future<Map<String, AnimeEpisode>> loadEpisodeIdentities(String subjectId, Set<String> episodeIds) =>
      _local.loadEpisodeIdentities(subjectId, episodeIds);

  @override
  Future<int> importWatchList(AnimeWatchListShare card) => _local.importWatchList(card);
  @override
  Future<void> saveFollow(AnimeFollowRecord record) => _local.saveFollow(record);
  @override
  Future<void> restoreDeletedFollow(AnimeFollowRecord record) => _local.restoreDeletedFollow(record);
  @override
  Future<void> commitTrackingFollow(
    AnimeFollowRecord record, {
    required AnimeFollowRecord? expected,
    required DateTime previewedAt,
    required bool Function() sessionCurrent,
  }) => _local.commitTrackingFollow(
    record, expected: expected, previewedAt: previewedAt, sessionCurrent: sessionCurrent,
  );
  @override
  Future<AnimeFollowRecord?> loadFollow(String subjectId) => _local.loadFollow(subjectId);
  @override
  Future<Map<String, AnimeFollowStatus>> loadFollowStatuses(Set<String> subjectIds) =>
      _local.loadFollowStatuses(subjectIds);
  @override
  Future<Map<AnimeFollowStatus?, int>> countFollowsByStatus() => _local.countFollowsByStatus();
  @override
  Future<List<AnimeFollowRecord>> listWatchingForTimeline() => _local.listWatchingForTimeline();
  @override
  Future<AnimeFollowStatus?> addWishIfMissing(AnimeSubject subject, {required DateTime requestedAt}) =>
      _local.addWishIfMissing(subject, requestedAt: requestedAt);
  @override
  Future<int> addHistoryFollows(Iterable<AnimeWatchProgress> history, {required DateTime requestedAt}) =>
      _local.addHistoryFollows(history, requestedAt: requestedAt);
  @override
  Future<void> deleteFollow(String subjectId) => _local.deleteFollow(subjectId);
  @override
  Future<void> renameLocalFollow(String subjectId, String title) => _local.renameLocalFollow(subjectId, title);
  @override
  Future<List<String>> listCustomGroups() => _local.listCustomGroups();
  @override
  Future<void> setFollowCustomGroup(String subjectId, String? group) => _local.setFollowCustomGroup(subjectId, group);
  @override
  Future<void> batchUpdateFollows(Iterable<String> subjectIds, {AnimeFollowStatus? status, String? customGroup}) =>
      _local.batchUpdateFollows(subjectIds, status: status, customGroup: customGroup);
  @override
  Future<void> batchDeleteFollows(Iterable<String> subjectIds) => _local.batchDeleteFollows(subjectIds);
  @override
  Future<void> renameCustomGroup(String group, String newGroup) => _local.renameCustomGroup(group, newGroup);
  @override
  Future<void> deleteCustomGroup(String group) => _local.deleteCustomGroup(group);
  @override
  Future<List<AnimeFollowRecord>> listFollows([AnimeFollowQuery query = const AnimeFollowQuery()]) =>
      _local.listFollows(query);

  @override
  Future<void> saveProgress(AnimeWatchProgress progress) => _local.saveProgress(progress);
  @override
  Future<Map<String, int>> countCompletedEpisodes(Set<String> subjectIds) =>
      _local.countCompletedEpisodes(subjectIds);
  @override
  Future<AnimeWatchProgress?> loadProgress(String subjectId, String episodeId) =>
      _local.loadProgress(subjectId, episodeId);
  @override
  Future<Map<String, AnimeWatchProgress?>> loadTrackingProgress(String subjectId, Set<String> episodeIds) =>
      _local.loadTrackingProgress(subjectId, episodeIds);
  @override
  Future<List<AnimeWatchProgress>> listHistory({String keyword = '', int offset = 0, int limit = 50}) =>
      _local.listHistory(keyword: keyword, offset: offset, limit: limit);
  @override
  Future<List<AnimeWatchProgress>> listContinueWatching(int limit) => _local.listContinueWatching(limit);
  @override
  Future<Map<String, AnimeTimelineProgress>> loadTimelineProgress(Set<String> subjectIds) =>
      _local.loadTimelineProgress(subjectIds);
  @override
  Future<void> deleteHistory(String subjectId, String episodeId) => _local.deleteHistory(subjectId, episodeId);
  @override
  Future<void> restoreDeletedHistory(AnimeWatchProgress progress) => _local.restoreDeletedHistory(progress);
  @override
  Future<void> clearHistory() => _local.clearHistory();

  @override
  Future<void> saveSegment(AnimeOpEdSegment segment) => _local.saveSegment(segment);
  @override
  Future<AnimeOpEdSegment?> loadSegment(String subjectId, String seasonId, String cutKey) =>
      _local.loadSegment(subjectId, seasonId, cutKey);
  @override
  Future<void> saveSourceBinding(AnimeSourceBinding binding) => _local.saveSourceBinding(binding);
  @override
  Future<List<AnimeSourceBinding>> listSourceBindings(String subjectId) => _local.listSourceBindings(subjectId);
  Future<Map<(String, String), AnimeSourceBinding>> loadDownloadBindings(Set<(String, String)> targets) =>
      _local.loadDownloadBindings(targets);
  @override
  Future<void> saveRouteStat(AnimeRouteStat stat) => _local.saveRouteStat(stat);
  @override
  Future<List<AnimeRouteStat>> listRouteStats(String sourceId) => _local.listRouteStats(sourceId);

  @override
  Future<void> saveSearchHistory(AnimeSearchHistoryItem item) => _local.saveSearchHistory(item);
  @override
  Future<List<AnimeSearchHistoryItem>> listSearchHistory() => _local.listSearchHistory();
  @override
  Future<void> deleteSearchHistory(String keyword) => _local.deleteSearchHistory(keyword);
  @override
  Future<void> clearSearchHistory() => _local.clearSearchHistory();
  @override
  Future<void> saveDanmakuMap(AnimeDanmakuMap mapping) => _local.saveDanmakuMap(mapping);
  @override
  Future<AnimeDanmakuMap?> loadDanmakuMap(String subjectId, String episodeId) =>
      _local.loadDanmakuMap(subjectId, episodeId);
  @override
  Future<void> saveShieldRule(AnimeShieldRule rule) => _local.saveShieldRule(rule);
  @override
  Future<List<AnimeShieldRule>> listShieldRules() => _local.listShieldRules();
  @override
  Future<void> deleteShieldRule(String ruleId) => _local.deleteShieldRule(ruleId);

  @override
  Future<void> savePluginRepo(AnimePluginRepo repo) => extensions.saveRepository(repo);
  @override
  Future<List<AnimePluginRepo>> listPluginRepos() => extensions.listRepositories();
  @override
  Future<void> deletePluginRepo(String repoId) => extensions.removePluginRepo(repoId);
  @override
  Future<void> saveInstalledRule(AnimeInstalledRule rule) => _local.saveInstalledRule(rule);
  @override
  Future<List<AnimeInstalledRule>> listInstalledRules() => _local.listInstalledRules();
  @override
  Future<void> deleteInstalledRule(String ruleId) => _local.deleteInstalledRule(ruleId);

  @override
  Future<List<AnimePendingRule>> listPendingRestoredRules({int offset = 0, int limit = 100}) =>
      _local.listPendingRestoredRules(offset: offset, limit: limit);

  @override
  Future<void> dismissPendingRestoredRule(AnimePendingRule rule) => _local.dismissPendingRestoredRule(rule);

  @override
  Future<AnimeWorkspaceStats> stats() => _local.stats();
  @override
  Future<void> clearAll() {
    if (_closing != null) return Future.error(StateError('动漫工作区已关闭'));
    return _lifecycle.synchronized(() => _device.clear(this));
  }

  @override
  Future<void> close() {
    for (final probe in _probes) {
      if (!probe.isCompleted) probe.complete();
    }
    return _closing ??= _lifecycle.synchronized(() => _device.release(this));
  }
}
