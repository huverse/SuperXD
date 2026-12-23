import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show Listenable;
import 'package:path/path.dart' as p;
import 'package:synchronized/synchronized.dart';

import 'package:superxd/domain/anime_danmaku_models.dart';
import 'package:superxd/domain/anime_media_resolve.dart';
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_plugin_models.dart';
import 'package:superxd/domain/anime_workspace_port.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_remote_models.dart' show MangaRemoteException, mangaHttpsOrigin;
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/gateway/anime/anime_bangumi_client.dart';
import 'package:superxd/gateway/anime/anime_bangumi_sync.dart';
import 'package:superxd/gateway/anime/anime_dandan_client.dart';
import 'package:superxd/gateway/anime/anime_download_queue.dart';
import 'package:superxd/gateway/anime/anime_extension_search.dart';
import 'package:superxd/gateway/anime/anime_extension_service.dart';
import 'package:superxd/gateway/anime/anime_media_gateway.dart';
import 'package:superxd/gateway/anime/anime_media_resolve_guard.dart';
import 'package:superxd/gateway/anime/anime_script_arbiter.dart';
import 'package:superxd/gateway/anime/anime_source_router.dart';
import 'package:superxd/gateway/anime/anime_syncplay_client.dart';
import 'package:superxd/gateway/anime/anime_trace_moe_client.dart';
import 'package:superxd/gateway/anime/anime_webdav_sync.dart';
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
  int appBuild = 0,
  AnimeTrackerVault? trackerVault,
  AnimeSyncCredentialVault? syncCredentialVault,
  AnimeSyncKeyVault? syncKeyVault,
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
    required this.appBuild,
    required this.verify,
    required this.tracker,
    required this.credentials,
    required this.keys,
  });

  final Directory root;
  final AnimeWorkspace local;
  final NetworkPolicy network;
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
    engines = _Engines(this, (await local.loadSettings()).offlineQuotaBytes);
    try {
      // 只对账私有文件，恢复为暂停状态，不恢复上轮的网络地址和授权。
      await engines.downloads.start();
      if (network case final Listenable changes) changes.addListener(_networkChanged);
      credentials.addListener(_invalidateSync);
      keys.addListener(_invalidateSync);
    } catch (_) {
      await engines.close();
      rethrow;
    }
  }

  void _invalidateSync() {
    syncGeneration++;
    engines.webDav?.close();
    engines.webDav = null;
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
    if (!network.allows(NetworkService.animeTracker)) engines.resetTracker();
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

  Future<void> clear() async {
    clearing = true;
    try {
      try {
        await Future.wait([engines.close(), ..._draining, for (final handle in handles) handle._stopResolver()]);
      } finally {
        // 单个存储失败也要尝试其余三处，全部收尾后向调用者报告失败。
        await Future.wait([local.clearAll(), tracker.deleteAll(), credentials.deleteAll(), keys.deleteAll()]);
      }
    } finally {
      // 页面清除后可继续使用，旧客户端和旧队列不得再写入新目录。
      engines = _Engines(this, AnimeSettings.defaultOfflineQuotaBytes);
      clearing = false;
    }
  }

  Future<void> release(AnimeGatewayWorkspace handle) async {
    handles.remove(handle);
    if (handles.isNotEmpty) {
      await Future.wait([handle._stopResolver(), ..._draining]);
      return;
    }
    _devices.remove(root.path);
    if (network case final Listenable changes) changes.removeListener(_networkChanged);
    credentials.removeListener(_invalidateSync);
    keys.removeListener(_invalidateSync);
    try {
      await Future.wait([engines.close(), handle._stopResolver(), ..._draining]);
    } finally {
      await local.close();
    }
  }
}

/// 同一代共用一份路由请求窗口、扩展仓库和离线配额。只有用户发起同步或一起看才建立对应会话。
final class _Engines {
  _Engines(this.device, int quota) {
    bool browse() => allows(NetworkService.animeBrowse);
    bangumi = AnimeBangumiClient(onBeforeRequest: browse);
    traceMoe = AnimeTraceMoeClient(onBeforeRequest: browse);
    const appId = String.fromEnvironment('SUPERXD_DANDAN_APPID');
    const secret = String.fromEnvironment('SUPERXD_DANDAN_SECRET');
    danDan = const AnimeDanDanSigner(appId: appId, appSecret: secret).enabled
        ? AnimeDanDanClient(
            appId: appId,
            appSecret: secret,
            onBeforeRequest: () => allows(NetworkService.animeDanmaku),
          )
        : null;
    media = AnimeMediaGateway(onBeforeRequest: browse);
    plugins = AnimePluginStore(device.root);
    extensions = AnimeExtensionService(
      store: plugins,
      appBuild: device.appBuild,
      verify: device.verify ?? (_, {pinnedPublicKeyBase64}) async => throw const FormatException('未配置动漫验签'),
      onBeforeRequest: () => allows(NetworkService.animeExtensions),
    );
    final window = AnimeRequestWindow();
    router = AnimeSourceRouter(onBeforeRequest: browse, window: window);
    search = AnimeExtensionSearch(service: extensions, window: window, onBeforeRequest: browse);
    offline = AnimeOfflineStore(Directory(p.join(device.root.path, 'toolbox', 'anime')), quotaBytes: quota);
    downloads = AnimeDownloadQueue(store: offline, onBeforeRequest: () => allows(NetworkService.animeDownload));
  }

  final _DeviceWorkspace device;
  late final AnimeBangumiClient bangumi;
  late final AnimeTraceMoeClient traceMoe;
  late final AnimeDanDanClient? danDan;
  late final AnimeMediaGateway media;
  late final AnimePluginStore plugins;
  late final AnimeExtensionService extensions;
  late final AnimeSourceRouter router;
  late final AnimeExtensionSearch search;
  late final AnimeOfflineStore offline;
  late final AnimeDownloadQueue downloads;
  AnimeBangumiSync? _tracker;
  AnimeBangumiSync get bangumiSync => _tracker ??= AnimeBangumiSync(
    vault: device.tracker,
    onBeforeRequest: () => allows(NetworkService.animeTracker),
  );
  AnimeWebDavSync? webDav;
  AnimeSyncPlayClient? room;
  bool _closed = false;

  bool allows(NetworkService purpose) => !_closed && device.network.allows(purpose);

  void resetTracker() {
    _tracker?.close();
    _tracker = null;
  }

  Future<void> leaveRoom() async {
    final current = room;
    room = null;
    await current?.close();
  }

  Future<void> close() async {
    _closed = true;
    final leases = media.close();
    bangumi.close();
    traceMoe.close();
    danDan?.close();
    resetTracker();
    webDav?.close();
    extensions.close();
    await Future.wait([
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
final class AnimeGatewayWorkspace implements AnimeGatewayPort {
  AnimeGatewayWorkspace._(this._device, this._resolver);

  final _DeviceWorkspace _device;
  final AnimeMediaResolvePort? _resolver;
  AnimeMediaResolveGuard? _guard;
  Future<void>? _closing;

  _DeviceWorkspace get _active {
    if (_closing != null || _device.clearing) throw StateError('动漫工作区已关闭或正在清除');
    return _device;
  }

  AnimeWorkspace get _local => _active.local;
  _Engines get _engines => _active.engines;
  AnimeBangumiClient get bangumi => _engines.bangumi;
  AnimeTraceMoeClient get traceMoe => _engines.traceMoe;
  AnimeDanDanClient? get danDan => _engines.danDan;
  AnimeMediaGateway get media => _engines.media;
  AnimeExtensionService get extensions => _engines.extensions;
  AnimeSourceRouter get router => _engines.router;
  AnimeExtensionSearch get extensionSearch => _engines.search;
  AnimeDownloadQueue get downloads => _engines.downloads;
  AnimeOfflineStore get offlineStore => _engines.offline;
  AnimeBangumiSync get bangumiSync => _engines.bangumiSync;
  AnimeTrackerVault get trackerVault => _active.tracker;
  AnimeSyncCredentialVault get syncCredentialVault => _active.credentials;
  AnimeSyncKeyVault get syncKeyVault => _active.keys;

  @override
  bool get danDanConfigured => danDan != null;

  @override
  Future<List<AnimeDanmakuItem>> fetchDanmaku(int episodeId) async =>
      await danDan?.fetchComments(episodeId) ?? const [];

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

  Future<AnimeWebDavSync> openWebDavSync() async {
    final engines = _engines;
    final generation = _device.syncGeneration;
    bool allowed() => generation == _device.syncGeneration && engines.allows(NetworkService.animeSync);
    if (!allowed()) throw const AnimeGatewayException(AnimeGatewayError.denied);
    final config = await syncCredentialVault.read();
    final key = await syncKeyVault.read();
    if (_closing != null) throw const AnimeGatewayException(AnimeGatewayError.cancelled);
    if (!allowed()) throw const AnimeGatewayException(AnimeGatewayError.denied);
    engines.webDav?.close();
    if (config == null || key == null) throw StateError('尚未配置动漫同步账号或密钥');
    return engines.webDav = AnimeWebDavSync(config: config, key: key, onBeforeRequest: allowed);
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
    return engines.room = AnimeSyncPlayClient(
      endpoint: endpoint,
      username: username,
      room: room,
      identity: identity,
      password: password,
      onBeforeConnect: () => engines.allows(NetworkService.animeSync),
    );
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
  Future<AnimeSettings> loadSettings() => _local.loadSettings();
  @override
  Future<void> saveSettings(AnimeSettings settings) async {
    final store = offlineStore;
    await _local.saveSettings(settings);
    store.quotaBytes = settings.offlineQuotaBytes > 0 ? settings.offlineQuotaBytes : AnimeSettings.defaultOfflineQuotaBytes;
  }

  @override
  Future<void> upsertSubject(AnimeSubject subject) => _local.upsertSubject(subject);
  @override
  Future<AnimeSubject?> loadSubject(String subjectId) => _local.loadSubject(subjectId);
  @override
  Future<void> upsertSeason(AnimeSeason season) => _local.upsertSeason(season);
  @override
  Future<List<AnimeSeason>> listSeasons(String subjectId) => _local.listSeasons(subjectId);
  @override
  Future<void> upsertEpisode(AnimeEpisode episode) => _local.upsertEpisode(episode);
  @override
  Future<List<AnimeEpisode>> listEpisodes(String subjectId, {String? seasonId}) =>
      _local.listEpisodes(subjectId, seasonId: seasonId);

  @override
  Future<void> saveFollow(AnimeFollowRecord record) => _local.saveFollow(record);
  @override
  Future<AnimeFollowRecord?> loadFollow(String subjectId) => _local.loadFollow(subjectId);
  @override
  Future<void> deleteFollow(String subjectId) => _local.deleteFollow(subjectId);
  @override
  Future<List<AnimeFollowRecord>> listFollows([AnimeFollowQuery query = const AnimeFollowQuery()]) =>
      _local.listFollows(query);

  @override
  Future<void> saveProgress(AnimeWatchProgress progress) => _local.saveProgress(progress);
  @override
  Future<AnimeWatchProgress?> loadProgress(String subjectId, String episodeId) =>
      _local.loadProgress(subjectId, episodeId);
  @override
  Future<List<AnimeWatchProgress>> listHistory({String keyword = '', int offset = 0, int limit = 50}) =>
      _local.listHistory(keyword: keyword, offset: offset, limit: limit);
  @override
  Future<void> deleteHistory(String subjectId, String episodeId) => _local.deleteHistory(subjectId, episodeId);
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
  Future<void> savePluginRepo(AnimePluginRepo repo) => _local.savePluginRepo(repo);
  @override
  Future<List<AnimePluginRepo>> listPluginRepos() => _local.listPluginRepos();
  @override
  Future<void> deletePluginRepo(String repoId) => _local.deletePluginRepo(repoId);
  @override
  Future<void> saveInstalledRule(AnimeInstalledRule rule) => _local.saveInstalledRule(rule);
  @override
  Future<List<AnimeInstalledRule>> listInstalledRules() => _local.listInstalledRules();
  @override
  Future<void> deleteInstalledRule(String ruleId) => _local.deleteInstalledRule(ruleId);

  @override
  Future<AnimeWorkspaceStats> stats() => _local.stats();
  @override
  Future<void> clearAll() {
    if (_closing != null) return Future.error(StateError('动漫工作区已关闭'));
    return _lifecycle.synchronized(_device.clear);
  }

  @override
  Future<void> close() => _closing ??= _lifecycle.synchronized(() => _device.release(this));
}
