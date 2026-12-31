import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart' as crypt;
import 'package:flutter/foundation.dart' show Listenable;
import 'package:http/http.dart' as http;
import 'package:pool/pool.dart';
import 'package:synchronized/synchronized.dart';
import 'package:uuid/uuid.dart';
import 'package:superxd_manga_native/superxd_manga_native.dart' show MangaNativeException, MangaNativeStatus;

import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_crypto.dart';
import 'package:superxd/domain/campus_http.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/endpoint_route.dart';
import 'package:superxd/domain/manga_challenge.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_maintenance_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_route_probe.dart';
import 'package:superxd/domain/manga_settings_models.dart';
import 'package:superxd/domain/manga_sidecar_models.dart';
import 'package:superxd/domain/manga_storage_location.dart';
import 'package:superxd/domain/manga_sync_models.dart';
import 'package:superxd/domain/manga_text_normalize.dart';
import 'package:superxd/domain/manga_tracker_models.dart';
import 'package:superxd/domain/manga_widget.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/gateway/endpoint_route_hub.dart';
import 'package:superxd/gateway/maintenance_network.dart';
import 'package:superxd/gateway/manga/manga_download_queue.dart';
import 'package:superxd/gateway/manga/manga_opds.dart' show OpdsConnector, OpdsMigrationLink;
import 'package:superxd/gateway/manga/manga_remote_connectors.dart';
import 'package:superxd/gateway/manga/manga_remote_http.dart';
import 'package:superxd/gateway/manga/manga_route_probe_service.dart';
import 'package:superxd/gateway/manga/manga_script_arbiter.dart';
import 'package:superxd/gateway/plugin_hub_distribution.dart';
import 'package:superxd/local/manga_auto_backup.dart';
import 'package:superxd/local/manga_backup_service.dart';
import 'package:superxd/local/manga_cover_cache.dart';
import 'package:superxd/local/manga_database.dart';
import 'package:superxd/local/manga_library_query.dart' show mangaCoverPath;
import 'package:superxd/local/manga_local_files.dart';
import 'package:superxd/local/manga_local_source.dart';
import 'package:superxd/local/manga_native_adapter.dart';
import 'package:superxd/local/manga_offline_store.dart';
import 'package:superxd/local/manga_plugin_icon_cache.dart';
import 'package:superxd/local/manga_plugin_package.dart';
import 'package:superxd/local/manga_plugin_store.dart';
import 'package:superxd/local/manga_remote_vault.dart';
import 'package:superxd/local/manga_sidecar_codec.dart';
import 'package:superxd/local/manga_source_vault.dart';
import 'package:superxd/local/manga_sync_vault.dart';
import 'package:superxd/local/manga_tracker_vault.dart';
import 'package:superxd/local/manga_workspace.dart';

part 'package:superxd/gateway/manga/manga_enhanced_tracker.dart';
part 'package:superxd/gateway/manga/manga_extension_service.dart';
part 'package:superxd/gateway/manga/manga_maintenance.dart';
part 'package:superxd/gateway/manga/manga_route_workspace.dart';
part 'package:superxd/gateway/manga/manga_search_migration.dart';
part 'package:superxd/gateway/manga/manga_tracker_service.dart';
part 'package:superxd/gateway/manga/manga_webdav_sync.dart';

/// 本地工作区管理数据库、影子恢复和文件生命周期。打开时只对账，未完成的 OPDS 迁移按实例核对安全库，不联网。
Future<MangaWorkspacePort> openMangaGatewayWorkspace(
  Directory baseDirectory, {
  Directory? cacheDirectory,
  MangaExternalStoragePort? externalStorage,
  required NetworkPolicy? network,
  MangaRemoteVaultPort? vault,
  MangaSourceVault? sourceVault,
  MangaTrackerVault? trackerVault,
  MangaSyncCredentialVault? syncVault,
  MangaSyncKeyVault? syncKeyVault,
  Future<void> Function(MangaWidgetSnapshot)? onWidgetChanged,
  DateTime Function()? now,
  Future<bool> Function(Uri)? launchExternal,
  Future<bool> Function()? wifiConnected,
  Future<void> Function(MangaMaintenancePreferences)? onMaintenanceChanged,
  bool background = false,
  bool Function()? isForeground,
  MangaSignedEnvelopeVerifier? envelopeVerifier,
  int appBuild = 1,
  EndpointRouteHub? routeHub,
  http.Client? client,
}) {
  final credentials = vault ?? SecureMangaRemoteVault();
  final preferences =
      sourceVault ?? (credentials is MemoryMangaRemoteVault ? MemoryMangaSourceVault() : SecureMangaSourceVault());
  final trackers =
      trackerVault ?? (credentials is MemoryMangaRemoteVault ? MemoryMangaTrackerVault() : SecureMangaTrackerVault());
  final sync =
      syncVault ??
      (credentials is MemoryMangaRemoteVault ? MemoryMangaSyncCredentialVault() : SecureMangaSyncCredentialVault());
  final keys =
      syncKeyVault ?? (credentials is MemoryMangaRemoteVault ? MemoryMangaSyncKeyVault() : SecureMangaSyncKeyVault());
  final policy = network ?? const OnlineNetworkPolicy();
  return openLocalMangaWorkspace(
    baseDirectory,
    cacheDirectory: cacheDirectory,
    externalStorage: externalStorage,
    onMaintenanceChanged: onMaintenanceChanged,
    syncKeyVault: keys,
    onWidgetChanged: onWidgetChanged,
    clearRemote: () async {
      await Future.wait([
        credentials.deleteAll(),
        preferences.deleteAll(),
        trackers.deleteAll(),
        sync.deleteAll(),
        keys.deleteAll(),
      ]);
    },
    openRemote: (db, base, cache, covers, icons, gate, isReading, backup, offline, autoBackup, onOfflineChanged) async {
      final gateway = _RemoteWorkspace(
        db,
        gate,
        cache,
        covers,
        icons,
        credentials,
        offline,
        isReading,
        MangaRemoteHttp(
          network: policy,
          client: client,
          now: now,
          readSession: (id) => preferences.peekSession(id, now: (now ?? DateTime.now)()),
          readBoundSession: (id, cacheId, readOnly) => readOnly
              ? preferences.peekSession(id, cacheId: cacheId, now: (now ?? DateTime.now)())
              : preferences.readSession(id, cacheId: cacheId, now: (now ?? DateTime.now)()),
        ),
        MangaPluginStore(base),
        preferences,
        envelopeVerifier,
        appBuild,
        routeHub ?? EndpointRouteHub(clock: now),
        routeHub == null,
        trackers,
        client == null ? CampusHttp.publicOnly('manga_tracker') : CampusHttp('manga_tracker', client: client),
        now ?? DateTime.now,
        launchExternal,
        autoBackup,
        onMaintenanceChanged,
        wifiConnected ?? maintenanceWifiConnected,
        background,
        isForeground,
        sync,
        keys,
        backup,
        onWidgetChanged,
        onOfflineChanged,
        client,
      );
      try {
        // 先重放已提交的撤回和注册，再让队列或脚本读取安装槽。
        await gateway._changeExtension(gateway._seedLegacyCatalogs);
        if (!background) await gateway._recoverMigrationLinks();
        // 无界面维护只在确需下载新章节时对账离线文件。
        if (!background) {
          await gateway._queue.start(deferExternalCleanup: externalStorage != null);
          if (policy case final Listenable changes) changes.addListener(gateway._networkChanged);
        }
        try {
          await gateway._changeExtension(gateway._retireLegacyBuiltin);
        } catch (error, stack) {
          campusLog('[Manga] action=retire_builtin errorType=${error.runtimeType}\n$stack');
        }
        return gateway;
      } catch (_) {
        await gateway.close();
        rethrow;
      }
    },
  );
}

const _cancelled = MangaRemoteException('图源已关闭或配置已更改', code: MangaErrorCode.cancelled);
const _missing = MangaRemoteException('请重新配置图源', code: MangaErrorCode.sourceMissing);

/// 每个实例复用一个连接器。撤销授权时先阻止新请求、取消并收回在途请求，再清理凭据。
final class _Binding {
  _Binding(MangaRemoteServerConfig value, this.connector)
    : config = value,
      host = value.origin.host,
      cacheId = value.cacheId;
  _Binding.script(this.connector, this.host) : config = null, cacheId = const Uuid().v4();

  final MangaRemoteServerConfig? config;
  final String host;
  final String cacheId;
  MangaRemoteConnector connector;
  final _pending = <Completer<void>, Completer<void>>{};
  bool _closed = false;

  void check() {
    if (_closed) throw _cancelled;
  }

  Future<T> use<T>(Future<T> Function(Future<void> stop) action, {MangaRequest? request, Future<void>? cancel}) async {
    check();
    if (request?.remaining == Duration.zero) {
      throw const MangaRemoteException('读图超时', code: MangaErrorCode.timeout);
    }
    final stop = Completer<void>();
    final done = _pending[stop] = Completer<void>();
    if (request != null) _forward(request.cancel, WeakReference(stop));
    if (cancel != null) _forward(cancel, WeakReference(stop));
    final timer = request == null
        ? null
        : Timer(request.remaining, () {
            if (!stop.isCompleted) stop.complete();
          });
    try {
      return await action(stop.future);
    } finally {
      timer?.cancel();
      _pending.remove(stop);
      done.complete();
    }
  }

  static void _forward(Future<void> signal, WeakReference<Completer<void>> target) {
    void cancel(Object? _) {
      final stop = target.target;
      if (stop != null && !stop.isCompleted) stop.complete();
    }

    unawaited(signal.then<void>(cancel, onError: cancel));
  }

  void revoke() {
    _closed = true;
    if (connector case final _ScriptConnector script) script.revoke();
    for (final stop in _pending.keys) {
      if (!stop.isCompleted) stop.complete();
    }
  }

  Future<void> close() async {
    revoke();
    await Future.wait(_pending.values.map((done) => done.future));
    await connector.close();
  }
}

// 搜索与目录可以同时订阅同一张封面。最后一个订阅者离开时才停止网络和解码。
final class _CoverLoad {
  final stop = Completer<void>();
  final elapsed = Stopwatch()..start();
  bool relayAvailable = false;
  late final Future<String?> result;
  Uint8List? preview;
  int readers = 0;

  void cancel() {
    if (!stop.isCompleted) stop.complete();
  }

  Future<String?> read(Completer<void>? cancelled, void Function(Uint8List)? onPreview, void Function()? onRelayAvailable) async {
    readers++;
    try {
      final path = cancelled == null
          ? await result
          : await Future.any([result, cancelled.future.then<String?>((_) => null)]);
      if (stop.isCompleted || cancelled?.isCompleted == true) return null;
      if (preview case final bytes?) onPreview?.call(bytes);
      if (relayAvailable) onRelayAvailable?.call();
      return path;
    } finally {
      if (--readers == 0) cancel();
    }
  }
}

final class _RemoteWorkspace extends _ExtensionService
    with _SearchMigration, _TrackerService, _EnhancedTracker, _Maintenance, _RouteWorkspace
    implements MangaWorkspaceRemote {
  @override
  EndpointRoutePort get endpointRoutes => _routeHub;

  _RemoteWorkspace(
    super.db,
    super.gate,
    this._cache,
    this._covers,
    this._icons,
    this._vault,
    this._store,
    this._isReading,
    super.remoteHttp,
    super.packages,
    super.preferences,
    super.verifier,
    super.appBuild,
    super.routeHub,
    this._ownsHub,
    this._trackerVault,
    this._trackerHttp,
    this._clock,
    this._launchExternal,
    this._backups,
    this._onMaintenanceChanged,
    this._wifi,
    this._background,
    this._isForeground,
    this._syncVault,
    this._syncKeyVault,
    this._backupService,
    this._onWidgetChanged,
    this._onOfflineChanged,
    this._syncClient,
  );

  final bool _ownsHub;
  final MangaSyncCredentialVault _syncVault;
  final MangaSyncKeyVault _syncKeyVault;
  final MangaBackupService _backupService;
  final Future<void> Function(MangaWidgetSnapshot)? _onWidgetChanged;
  final Future<void> Function(Set<int>)? _onOfflineChanged;
  final http.Client? _syncClient;
  final _syncLock = Lock();
  Completer<void>? _syncStop;
  MangaSyncConflict? _pendingConflict;
  @override
  Future<MangaSyncOutcome> _runAutomaticWebDav(bool Function() active) async {
    // 维护不占用用户手动同步的时间预算，也不在变更配置期间排入旧任务。
    if (_syncLock.locked) return const MangaSyncOutcome(status: MangaSyncStatus.idle);
    return _syncWebDav(automatic: true, active: active);
  }

  @override
  void _cancelWebDav() {
    final stop = _syncStop;
    if (stop != null && !stop.isCompleted) stop.complete();
  }

  @override
  Future<MangaWebDavSummary> webDavSummary() => _webDavSummary();

  @override
  Future<void> saveWebDavConfig(MangaWebDavConfig config) => _saveWebDavConfig(config);

  @override
  Future<void> removeWebDavConfig() => _removeWebDavConfig();

  @override
  Future<void> testWebDavConnection(MangaWebDavConfig config) => _testWebDavConnection(config);

  @override
  Future<MangaSyncKeyBackup> generateSyncKey() => _generateSyncKey();

  @override
  Future<void> importSyncKey(String recoveryCode) => _importSyncKey(recoveryCode);

  @override
  Future<MangaSyncOutcome> syncWebDav({
    bool pushOnly = false,
    bool pullOnly = false,
    MangaSyncResolution? resolution,
    MangaSyncConflict? confirmedConflict,
  }) => _syncWebDav(pushOnly: pushOnly, pullOnly: pullOnly, resolution: resolution, confirmedConflict: confirmedConflict);

  @override
  final MangaTrackerVault _trackerVault;
  @override
  final CampusHttp _trackerHttp;
  @override
  final DateTime Function() _clock;
  @override
  final Future<bool> Function(Uri)? _launchExternal;
  @override
  final MangaAutoBackupStore _backups;
  @override
  final Future<void> Function(MangaMaintenancePreferences)? _onMaintenanceChanged;
  @override
  final Future<bool> Function() _wifi;
  @override
  final bool _background;
  @override
  final bool Function()? _isForeground;

  final Directory _cache;
  final MangaCoverCache _covers;
  final MangaPluginIconCache _icons;
  final _loadingCovers = <String, _CoverLoad>{};
  // 从请求到缩略图写入共用槽位，避免解码排队期间积累完整响应。
  final _coverPool = Pool(3);
  Future<({bool offline, bool incognito, bool relay})>? _coverPolicy;
  final _coverRevisions = <String, int>{};
  int _coverGeneration = 0, _nextCoverRevision = 0;
  @override
  final MangaRemoteVaultPort _vault;
  final MangaOfflineStore _store;
  final bool Function(int) _isReading;
  final _changing = <String, Completer<void>>{};
  final _archives = <int, Set<Future<void> Function()>>{};
  final _testing = <_Binding>{};
  @override
  late final _queue = MangaDownloadQueue(
    database: _db,
    store: _store,
    connector: (id) async => (await _binding(id)).connector,
    // 冷启动可能先点重试，再访问图源。清除错误前须冻结尚未确认凭据的实例。
    beforeResume: () async {
      if (!_serverWriteLoaded) await _gate(_loadServerWrite);
    },
    serverGeneration: (id) {
      // 旧授权尚未变更时沿用原暂存修订，避免升级本身清掉半章。
      final cacheId = _bindings[id]?.config?.cacheId;
      return cacheId != null && cacheId.startsWith(_serverCachePrefix) ? cacheId : null;
    },
    host: (id) async => (await _binding(id)).host,
    isReading: _isReading,
    gate: _gate,
    wifi: _wifi,
    clock: _clock,
    onOfflineChanged: _onOfflineChanged,
  );

  @override
  Future<void> applyModuleSettings(MangaModuleSettings settings) => _queue.applySettings(settings);

  @override
  Future<int> clearAllSourceSessions() => _gate(() {
    cancelCovers();
    _bindings.keys.forEach(_renewSessionRoute);
    return _preferences.clearAllSessions();
  });

  @override
  Future<void> resumeReadCleanup() => _queue.resumeReadCleanup();

  @override
  void cancelCovers() {
    _coverGeneration = ++_nextCoverRevision;
    _coverRevisions.clear();
    _coverPolicy = null;
    for (final load in _loadingCovers.values) {
      load.cancel();
    }
  }

  @override
  int coverRevision(String instanceId) => _coverRevisions[instanceId] ?? _coverGeneration;

  @override
  void _invalidateSourceCovers(String id) {
    _coverRevisions[id] = ++_nextCoverRevision;
    if (_coverRevisions.length > 256) {
      _coverRevisions.remove(_coverRevisions.keys.first);
      _coverGeneration = ++_nextCoverRevision;
    }
    for (final entry in _loadingCovers.entries) {
      if (entry.key.startsWith('cover:$id:')) entry.value.cancel();
    }
  }

  @override
  void _networkChanged() {
    super._networkChanged();
    final auth = _distributionGeneration;
    if (!_http.network.allows(NetworkService.mangaExtensions) || !_http.network.allows(NetworkService.mangaBrowse)) {
      _distributionGeneration++;
      _stop.complete();
      _stop = Completer<void>();
      for (final check in _checkingRepos.values) {
        if (!check.isCompleted) check.complete();
      }
      _checkingRepos.clear();
      for (final repo in _iconScopes.keys.toList()) {
        _invalidateIcons(repo);
      }
    }
    if (!_http.allowsProbe) {
      _cancelRouteProbes();
      cancelCovers();
    }
    if (!_http.allowsProbe || auth != _distributionGeneration) {
      for (final id in _bindings.keys) {
        _renewSessionRoute(id, auth: auth);
      }
    }
  }

  @override
  void _invalidateIcons(String repoId) {
    _iconScopes.remove(repoId);
    for (final entry in _loadingCovers.entries) {
      if (entry.key.startsWith('icon:$repoId:')) entry.value.cancel();
    }
  }

  Future<({bool offline, bool incognito, bool relay})> _previewPolicy() => _coverPolicy ??= _gate(() async {
    final settings = await _db.moduleSettings();
    return (
      offline: (await _db.preferences()).downloadedOnly,
      incognito: (await _db.readerPreferences()).incognito,
      relay: settings.coverRelayEnabled && settings.coverRelayConsentGiven,
    );
  });

  @override
  Future<String?> resolvePluginIcon(String repoId, MangaCatalogPlugin plugin, {Future<void>? cancel}) async {
    final grant = _iconGrants[plugin];
    bool authorized() => !_closed && !_background && grant != null && grant.scope == _iconScopes[repoId] &&
        (grant.expiresAt?.isAfter(DateTime.now().toUtc()) ?? true);
    if (!authorized()) return null;
    return _preview('icon:$repoId:${plugin.id}', cancel, (load) async {
      bool stopped() => load.stop.isCompleted || !authorized();
      try {
        final policy = await _previewPolicy();
        if (stopped() || policy.incognito) return null;
        return await _coverPool.withResource<String?>(() async {
          if (stopped()) return null;
          final path = await _icons.resolve(
            plugin,
            network: _http.network,
            cancel: load.stop.future,
            offline: policy.offline,
            fetch: (url, stop) {
              if (stopped()) throw _cancelled;
              if (plugin.iconSha256 == null) {
                if (grant!.distribution.isOfficial) throw _invalid;
                return _http.pluginIcon(url, stop);
              }
              return grant!.distribution.run(url.toString(), purpose: PluginHubPurpose.icon,
                sha256: plugin.iconSha256, classify: _classify, cancelled: stopped,
                authGeneration: _distributionGeneration, timeout: const Duration(seconds: 15),
                fetch: (candidate, remaining) {
                  if (stopped()) throw _cancelled;
                  return _http.pluginIcon(candidate, stop, timeout: remaining);
                },
                verify: (bytes) {
                  if (stopped()) throw _cancelled;
                  return bytes;
                },
              );
            },
          );
          return stopped() ? null : path;
        });
      } catch (error, stack) {
        if (!stopped()) campusLog('[Manga] action=resolve_plugin_icon errorType=${error.runtimeType}\n$stack');
        return null;
      }
    });
  }

  @override
  Future<String?> resolveRemoteCover(
    String instanceId,
    MangaRemoteCoverRef cover, {
    Future<void>? cancel,
    void Function(Uint8List)? onPreview,
    void Function()? onRelayAvailable,
  }) => _resolveCovers(instanceId, cover, cancel: cancel, onPreview: onPreview, onRelayAvailable: onRelayAvailable);

  Future<String?> _resolveCovers(String id, MangaRemoteCoverRef cover, {
    MangaRemoteCoverRef? summary, Future<void>? cancel,
    void Function(Uint8List)? onPreview, void Function()? onRelayAvailable,
  }) async {
    if (_closed || _background || id == 'local' || _revoking.contains(id)) return null;
    final key = cover.cacheKey(id), search = summary?.cacheKey(id);
    final fallback = key == search ? null : summary;
    return _preview('cover:$id:$key:${fallback == null ? '' : search}', cancel,
        (load) => _loadCover(id, [cover, ?fallback], load), onPreview: onPreview, onRelayAvailable: onRelayAvailable);
  }

  Future<String?> _preview(
    String key,
    Future<void>? cancel,
    Future<String?> Function(_CoverLoad) start, {
    void Function(Uint8List)? onPreview,
    void Function()? onRelayAvailable,
  }) async {
    final cancelled = cancel == null ? null : Completer<void>();
    if (cancelled != null) _Binding._forward(cancel!, WeakReference(cancelled));
    final pending = _loadingCovers[key];
    if (pending != null && !pending.stop.isCompleted) return pending.read(cancelled, onPreview, onRelayAvailable);
    if (_loadingCovers.length >= 128) return null;
    final load = _loadingCovers[key] = _CoverLoad();
    final timer = Timer(MangaRemoteCoverRef.timeout, load.cancel);
    load.result = start(load).whenComplete(() {
      timer.cancel();
      if (_loadingCovers[key] == load) _loadingCovers.remove(key);
    });
    return load.read(cancelled, onPreview, onRelayAvailable);
  }

  bool _canTryAnotherCover(Object error) => switch (error) {
    MangaRemoteException(code: MangaErrorCode.challengeRequired) => false,
    MangaRemoteException(code: MangaErrorCode.corrupt) || FormatException() ||
        MangaNativeException(status: MangaNativeStatus.corrupt || MangaNativeStatus.unsupported) => true,
    MangaRemoteException(:final statusCode, :final sendPhase) =>
      statusCode == 404 || sendPhase == MangaSendPhase.postSend && _classify(error).transient,
    _ => false,
  };

  Future<String?> _loadCover(String id, List<MangaRemoteCoverRef> covers, _CoverLoad load) async {
    final auth = _distributionGeneration, network = _routeHub.networkGeneration;
    int generation() => _routeHub.workspaceGeneration(EndpointScope.mangaSource, _db.dbPath);
    final workspace = generation();
    bool stopped() => _closed || load.stop.isCompleted || _revoking.contains(id) || _withdrawing.contains(id);
    try {
      final policy = await _previewPolicy();
      if (stopped()) return null;
      final binding = await _binding(id);
      final connector = binding.connector;
      final script = connector is _ScriptConnector ? connector : null;
      final manifest = script?.package.manifest;
      final session = script == null ? null : await _gate(() => _preferences.peekSession(id, now: _clock()));
      // 私服换凭据后使用新的授权代次。脚本升级或验证会话改变后不复用旧预览。
      final scope = script == null ? '$id:${binding.cacheId}' :
          '$id:${script.package.sha256}:${session?.capturedAt.microsecondsSinceEpoch ?? 0}';
      // 先排选中图床、其余备图和原图，再按实际请求去重。选 B 时仍能依次回退到 C 和 A。
      final selected = [for (final ref in covers) script?.coverRoute(ref) ?? ref];
      final candidates = <String, MangaRemoteCoverRef>{
        for (final ref in [...selected, for (final item in covers) ...item.alternates, ...covers])
          ref.imageKey(scope): ref,
      };
      bool public(MangaRemoteCoverRef ref) => !policy.incognito && session == null &&
          ref.headers.isEmpty && ref.decrypt == null && script != null &&
          ref.verifiedPluginHubDigest == script.package.sha256 && manifest!.allowsPublicCover(id, ref.uri);
      final relay = candidates.values.where(public).firstOrNull;
      final relayKey = relay?.imageKey('relay:$scope');
      // [人工决策-2026-12-24 17:20:00] 用户浏览时可读封面。无痕不写缓存、访问时间或书库封面。
      final switched = selected.first != covers.first && !policy.offline && _http.allowsProbe;
      for (final key in switched ? [candidates.keys.first] : [...candidates.keys, if (policy.relay) ?relayKey]) {
        if (stopped()) return null;
        final path = await binding.use((_) => _covers.lookup(key, readOnly: policy.incognito));
        binding.check();
        if (path != null && !stopped()) return path;
      }
      bool allowed() => !stopped() && !binding._closed && !policy.offline && _http.allowsProbe;
      if (!allowed()) return null;
      // 所有候选共用一份排队和取图截止时间、一个槽位。解码通过后才算成功。
      return await _coverPool.withResource(() => binding.use<String?>((stop) async {
        var remaining = candidates.length + (policy.relay && relay != null ? 1 : 0);
        for (final entry in candidates.entries) {
          if (!allowed()) return null;
          try {
            // 手选切换时，旧图缓存只能在新图床失败后补位。
            if (switched && entry.key != candidates.keys.first) {
              final cached = await _covers.lookup(entry.key, readOnly: policy.incognito);
              if (!allowed()) return null;
              if (cached != null) return cached;
            }
            final budget = MangaRemoteCoverRef.requestBudget(load.elapsed.elapsed, remaining--);
            if (budget == Duration.zero) return null;
            final bytes = await (script?.cover(entry.value, cancel: stop, timeout: budget) ??
                connector.cover(entry.value, cancel: stop));
            if (!allowed()) return null;
            if (policy.incognito) {
              final preview = await _covers.preview(bytes, cancel: stop);
              if (allowed()) load.preview = preview;
              return null;
            }
            final path = await _covers.store(entry.key, bytes, cancel: stop, allowed: allowed);
            return allowed() ? path : null;
          } catch (error, stack) {
            if (!_canTryAnotherCover(error)) rethrow;
            campusLog('[Manga] action=native_cover errorType=${error.runtimeType}\n$stack');
          }
        }
        if (relay == null || relayKey == null || manifest == null || !allowed()) return null;
        if (!policy.relay) {
          load.relayAvailable = true;
          return null;
        }
        bool canRelay() => allowed() && policy.relay && public(relay) &&
            auth == _distributionGeneration && network == _routeHub.networkGeneration && workspace == generation();
        if (switched) {
          final cached = await _covers.lookup(relayKey, readOnly: policy.incognito);
          if (!canRelay()) return null;
          if (cached != null) return cached;
        }
        final bytes = await _http.relayCover(relay.uri, sourceId: id, manifest: manifest,
            allowed: canRelay, timeout: MangaRemoteCoverRef.requestBudget(load.elapsed.elapsed, 1), cancel: stop);
        if (!canRelay() || await _preferences.peekSession(id, now: _clock()) != null) return null;
        final path = await _covers.store(relayKey, bytes, cancel: stop, allowed: canRelay);
        return canRelay() ? path : null;
      }, cancel: load.stop.future));
    } catch (error, stack) {
      if (!stopped()) campusLog('[Manga] action=resolve_cover errorType=${error.runtimeType}\n$stack');
      return null;
    }
  }

  // 同步书目已经成功。封面只补空缺，失败时保留书目，不重放详情或章节请求。
  Future<void> _persistCover(_Binding binding, String id, int mangaId,
      MangaRemoteCoverRef? cover, Future<void> stop, {MangaRemoteCoverRef? summary,
      Future<MangaRemoteCoverRef?> Function()? missingCover}) async {
    try {
      final revision = coverRevision(id);
      final policy = await _previewPolicy();
      if (policy.incognito || policy.offline) return;
      final missing = await _gate(() async {
        final rows = await _db.raw.query(
          'manga', columns: ['cover_path', 'custom_cover_path'], where: 'id=?', whereArgs: [mangaId],
        );
        return rows.isNotEmpty && await mangaCoverPath(_db.baseDirectory, rows.single) == null;
      });
      if (!missing || revision != coverRevision(id)) return;
      binding.check();
      cover ??= await missingCover?.call();
      if (cover == null || revision != coverRevision(id)) return;
      final path = await _resolveCovers(id, cover, summary: summary, cancel: stop);
      if (path == null) return;
      await _gate(() async {
        binding.check();
        if (revision != coverRevision(id) || (await _db.readerPreferences()).incognito ||
            (await _db.preferences()).downloadedOnly) {
          return;
        }
        await _covers.saveToLibrary(_db, mangaId, path);
      }, write: true);
    } catch (error, stack) {
      campusLog('[Manga] action=save_cover errorType=${error.runtimeType}\n$stack');
    }
  }

  // 访问自托管服务或恢复下载前读取单个待核对槽。启动不枚举安全库，也不发起探测。
  Future<void> _loadServerWrite() async {
    if (_serverWriteLoaded) return;
    final pending = await _vault.pendingWrite();
    _unconfirmed = pending;
    if (pending != null) {
      _revoking.add(pending.next.instanceId);
      _queue.blockServer(pending.next.instanceId);
    }
    _serverWriteLoaded = true;
  }

  Future<void> _recoverServerWrite() async {
    if (!_serverWriteLoaded) await _gate(_loadServerWrite);
    final pending = _unconfirmed;
    if (pending == null || _changing.containsKey(pending.next.instanceId)) return;
    await _checkServer(pending.next, restoreRunning: false);
  }

  @override
  Future<List<MangaRemoteServerSummary>> remoteServers() async {
    // 后台维护只读已落库的自托管列表，不主动触发安全库恢复；实际连站时仍由 _binding 核对挂起写入。
    if (!_background) await _recoverServerWrite();
    return _gate(_db.remoteServers);
  }

  @override
  Future<MangaRemoteServerConfig?> editRemoteServer(String instanceId) async {
    await _recoverServerWrite();
    if (_revoking.contains(instanceId)) throw _unknownServer;
    return _gate(() => _vault.read(instanceId));
  }

  _Binding _create(MangaRemoteServerConfig config, MangaRemoteVaultPort vault) =>
      _Binding(config, createMangaRemoteConnector(_http, config, cacheDirectory: _cache, vault: vault));

  @override
  Future<_Binding> _binding(String instanceId) async {
    void check() {
      if (_closed || _revoking.contains(instanceId) || _withdrawing.contains(instanceId)) throw _cancelled;
    }

    check();
    final existing = _bindings[instanceId];
    if (existing != null) return existing;
    if (instanceId.isEmpty) throw _missing;
    return _gate(() async {
      check();
      final current = _bindings[instanceId];
      if (current != null) return current;
      if (_isJs(instanceId)) {
        final binding = await _scriptBinding(instanceId);
        check();
        return _bindings[instanceId] = binding;
      }
      await _loadServerWrite();
      check();
      final config = await _vault.read(instanceId);
      if (config == null || config.instanceId != instanceId) throw _missing;
      // 单有安全存储中的条目或单有书库记录都不能作为联网授权。
      final summary = await _db.remoteServer(instanceId);
      // [人工决策-2026-12-24 17:20:00] 旧同意版本不影响已配对的书库与安全存储。
      if (summary == null || summary.kind != config.kind) {
        throw _missing;
      }
      check();
      if (config.kind == MangaRemoteKind.opds) {
        await _recoverMigrationLinks(instanceId);
        check();
      }
      return _bindings[instanceId] = _create(config, _vault);
    });
  }

  @override
  Future<void> testRemoteServer(
    MangaRemoteServerConfig config, {Future<void>? cancel, MangaChallengeSession? session}
  ) async {
    if (!_serverWriteLoaded) await _gate(_loadServerWrite);
    if (_closed || _changing.containsKey(config.instanceId) || _revoking.contains(config.instanceId)) {
      throw _cancelled;
    }
    final old = await _gate(() => _vault.read(config.instanceId));
    final inherit = old != null && old.origin == config.origin && old.kind == config.kind &&
        old.useRest == config.useRest && old.sameCredentialsAs(config);
    final draft = config.copyWith(cacheId: inherit ? old.cacheId : '');
    final binding = _create(draft, MemoryMangaRemoteVault());
    _testing.add(binding);
    try {
      await _http.withTestSession(draft, session, () async {
        await binding.use((stop) => binding.connector.browse(cancel: stop), cancel: cancel);
      }, inherit: inherit);
    } finally {
      if (_testing.remove(binding)) await binding.close();
    }
  }

  // 写入和结果核对共用单一安全槽，凭据不写数据库或日志。未核实前冻结该实例。
  final _serverWrites = Lock();
  MangaServerWrite? _unconfirmed;
  bool _serverWriteLoaded = false;
  static const _serverCachePrefix = 'v2_';
  static const _unknownServer = MangaRemoteException('图源配置状态待核对', code: MangaErrorCode.writeUnknown);

  Future<T> _serverChange<T>(String id, Future<T> Function() change) async {
    if (_closed || _changing.containsKey(id)) throw _cancelled;
    final done = _changing[id] = Completer<void>();
    try {
      return await _serverWrites.synchronized(() async {
        if (!_serverWriteLoaded) await _gate(_loadServerWrite);
        return change();
      });
    } finally {
      _changing.remove(id);
      done.complete();
    }
  }

  // 核对安全存储完整配置（包含随机授权代次）和公开摘要。只在确认摘要未提交时补偿凭据。
  Future<bool> _readServerWrite(MangaRemoteServerConfig? old, MangaRemoteServerConfig next) async {
    final id = next.instanceId;
    final current = await _db.remoteServer(id);
    final saved = await _vault.read(id);
    final written = next.sameConfigurationAs(saved) && next.cacheId == saved!.cacheId;
    if (written && next.matchesSummary(current)) return true;
    if (current != null && old?.matchesSummary(current) != true) throw _unknownServer;
    if (!written) {
      if (old == null ? saved == null : old.sameConfigurationAs(saved) && old.cacheId == saved!.cacheId) return false;
      throw _unknownServer;
    }
    if (old == null) {
      await _vault.removeUnpublished(id);
    } else {
      await _vault.save(old);
    }
    return false;
  }

  // 下载协程在 gate 外收尾。只有换凭据已经提交时，才丢弃属于旧授权的半章。
  Future<void> _finishServerWrite(String id, bool saved, {required bool restoreRunning}) async {
    final change = _unconfirmed!;
    if (saved && change.old != null && !change.old!.sameCredentialsAs(change.next)) {
      await _queue.cancelServer(id, keepFailures: true);
    }
    await _vault.finishWrite();
    _unconfirmed = null;
    _revoking.remove(id);
    await _queue.releaseServer(id, restore: !saved && restoreRunning);
  }

  @override
  Future<bool> checkRemoteServer(MangaRemoteServerConfig config) => _checkServer(config, restoreRunning: true);

  Future<bool> _checkServer(MangaRemoteServerConfig config, {required bool restoreRunning}) =>
      _serverChange(config.instanceId, () async {
    final id = config.instanceId;
    final pending = _unconfirmed;
    if (pending == null) {
      return _gate(() async => config.matchesSummary(await _db.remoteServer(id)) &&
          config.sameConfigurationAs(await _vault.read(id)));
    }
    if (!config.sameConfigurationAs(pending.next)) throw _unknownServer;
    final saved = await _gate(() => _readServerWrite(pending.old, pending.next));
    await _finishServerWrite(id, saved, restoreRunning: restoreRunning);
    return saved;
  });

  Future<void> _change(String id, MangaRemoteServerConfig? config) => _serverChange(id, () async {
    if (_unconfirmed != null) throw _unknownServer;
    if (config == null) {
      _revoking.add(id);
      try {
        _invalidateSourceCovers(id);
        await _queue.cancelServer(id);
        await _bindings.remove(id)?.close();
        await _gate(() async {
          await _vault.remove(id);
          await _preferences.clearSession(id);
          await _db.removeRemoteServer(id);
        }, write: true);
      } finally {
        _revoking.remove(id);
      }
      return;
    }
    final old = await _gate(() => _vault.read(id));
    // 仅剩摘要时无法确认原地址，同一编号不可重新绑定另一个书库。
    if (old == null && await _gate(() => _db.remoteServer(id)) != null) throw _missing;
    if (old != null && (old.origin != config.origin || old.kind != config.kind || old.useRest != config.useRest)) {
      throw const MangaRemoteException('变更图源类型或地址请新增实例', code: MangaErrorCode.conflict);
    }
    final reauthorize = old == null || !old.sameCredentialsAs(config);
    final next = config.copyWith(cacheId: reauthorize ? '$_serverCachePrefix${const Uuid().v4()}' : old.cacheId);
    final isolate = reauthorize || old.allowPrivateNetwork != config.allowPrivateNetwork;
    try {
      if (isolate) {
        if (old != null) await _queue.holdServer(id);
        _revoking.add(id);
        _invalidateSourceCovers(id);
        await _bindings.remove(id)?.close();
      }
    } catch (_) {
      _revoking.remove(id);
      await _queue.releaseServer(id, restore: true);
      rethrow;
    }
    final pending = _unconfirmed = (old: old, next: next);
    late (Object, StackTrace) failure;
    try {
      final saved = await _gate(() async {
        try {
          await _vault.prepareWrite(pending);
          await _vault.save(next);
          await _db.saveRemoteServer(next.summary, cacheId: next.cacheId);
          return true;
        } catch (error, stack) {
          failure = (error, stack);
          campusLog('[Manga] action=verify_server_write errorType=${error.runtimeType}\n$stack');
          return _readServerWrite(old, next);
        }
      }, write: true);
      await _finishServerWrite(id, saved, restoreRunning: true);
      if (!saved) Error.throwWithStackTrace(failure.$1, failure.$2);
    } catch (error, stack) {
      if (_unconfirmed == null) rethrow;
      _revoking.add(id);
      _queue.blockServer(id);
      Error.throwWithStackTrace(_unknownServer, stack);
    }
  });

  @override
  Future<void> saveRemoteServer(MangaRemoteServerConfig config) async {
    config.validate();
    if (_isJs(config.instanceId) || config.instanceId == 'local') throw _invalid;
    await _change(config.instanceId, config);
  }

  @override
  Future<void> removeRemoteServer(String instanceId) => _change(instanceId, null);

  @override
  Future<List<MangaPluginFilterDef>> sourceFilters(String instanceId, {Future<void>? cancel}) async {
    if (!_isJs(instanceId)) return const [];
    final binding = await _binding(instanceId);
    final connector = binding.connector as _ScriptConnector;
    if (!connector.source.capabilities.contains(MangaPluginCapability.filters)) return connector.source.filters;
    return binding.use((stop) => connector.loadFilters(stop, _clock), cancel: cancel);
  }

  @override
  Future<MangaRemoteCatalogPage> browseRemote(String instanceId, {String query = '', String? cursor}) async {
    if (query.length > 512) {
      throw const MangaRemoteException('搜索内容过长', code: MangaErrorCode.budgetExceeded);
    }
    final binding = await _binding(instanceId);
    final connector = binding.connector;
    return binding.use((stop) => connector is _ScriptConnector
        ? _browseScript(connector, query, cursor, const {}, false, stop, readOnlyReplay: false)
        : connector.browse(query: query, cursor: cursor, cancel: stop));
  }

  @override
  Future<int> syncRemoteManga(String instanceId, MangaRemoteMangaItem item, {bool favorite = true}) =>
      _sync(instanceId, item, favorite, MangaPurpose.browse);

  @override
  Future<int> _sync(
    String id,
    MangaRemoteMangaItem item,
    bool favorite,
    MangaPurpose purpose, {
    Future<void>? cancel,
    bool Function()? keepGoing,
    bool? refreshMetadata,
    bool persistCover = false,
    bool repairCover = false,
  }) async {
    final binding = await _binding(id);
    if (keepGoing?.call() == false) throw _cancelled;
    final config = binding.config;
    return binding.use((stop) async {
      const invalid = MangaRemoteException('图源返回的书目信息无效', code: MangaErrorCode.corrupt);
      if (binding.connector case final _ScriptConnector script) {
        final snapshot = await script.snapshot(item, purpose, stop);
        final mangaId = await _gate(() {
          binding.check();
          if (keepGoing?.call() == false) throw _cancelled;
          return _db.syncPluginManga(
            id,
            // 章节更新仍需读取连载状态来计算下次检查。未开启元数据刷新时保留书目。
            refreshMetadata == false ? item : snapshot.book,
            snapshot.chapters,
            favorite: favorite,
            status: snapshot.book.status,
            strategy: script.source.updateStrategy,
            uploadDates: snapshot.dates,
          );
        }, write: true);
        if (persistCover && snapshot.book.cover != null) {
          await _persistCover(binding, id, mangaId, snapshot.book.cover!, stop, summary: item.cover);
        }
        return mangaId;
      }
      if (config == null || !config.safeLabel(item.title) || !config.safeLabel(item.id)) throw invalid;
      final chapters = await binding.connector.chapters(item.id, purpose: purpose, cancel: stop);
      if (chapters.isEmpty || chapters.any((c) => !config.safeLabel(c.name) || !config.safeLabel(c.id))) {
        throw invalid;
      }
      if (keepGoing?.call() == false) throw _cancelled;
      final book = refreshMetadata == true
          ? await binding.connector.readMetadata(item.id, chapters, purpose, stop)
          : item;
      if (book.id != item.id ||
          !config.safeLabel(book.title) ||
          book.author != null && !config.safeLabel(book.author!) ||
          !book.tags.every(config.safeLabel)) {
        throw invalid;
      }
      final mangaId = await _gate(() {
        binding.check();
        if (keepGoing?.call() == false) throw _cancelled;
        return _db.syncRemoteManga(id, book, chapters, favorite: favorite);
      }, write: true);
      if (persistCover && (book.cover != null || repairCover)) {
        // 私服的本机条目不保存图片地址。仅在手动刷新缺图时取同书元数据，不改书名和标签。
        await _persistCover(binding, id, mangaId, book.cover, stop, missingCover: () async {
          final detail = await binding.connector.readMetadata(item.id, chapters, purpose, stop);
          return detail.id == item.id ? detail.cover : null;
        });
      }
      return mangaId;
    }, cancel: cancel);
  }

  @override
  Future<void> refreshRemoteManga(int mangaId, {bool automatic = false}) async {
    final book = await _gate(() => _db.remoteManga(mangaId));
    await _sync(book.instanceId, book.manga, false, automatic ? MangaPurpose.maintenance : MangaPurpose.browse,
        persistCover: !automatic, repairCover: !automatic);
  }

  @override
  Future<MangaReaderFiles> readerPages(
    MangaReaderLocation location,
    MangaRequest request, {
    required bool requireDownload,
    required bool verifyIndexedDownload,
  }) async {
    final chapterId = location.chapterId;
    final offline = await _gate(() => _db.offlineChapter(chapterId));
    if (offline != null && await _store.hasPublished(offline)) {
      final pages = await _store.readerPages(
        offline,
        request: request,
        retainArchive: (release) => (_archives[chapterId] ??= {}).add(release),
      );
      return (pages: pages, source: MangaReaderSource.offline);
    }
    // 邻章游标缺少离线标记。整章移走后按同一次索引查询拒开，避免预读时机决定是否联网。
    if (offline != null && (requireDownload || verifyIndexedDownload)) {
      throw const MangaException(MangaErrorCode.conflict, '离线文件已变更');
    }
    // 队列索引与文件可能在点击和开章之间失配。仅限已下载时禁止回退至图源。
    if (requireDownload || location.downloadedOnly) {
      throw const MangaException(MangaErrorCode.restricted, '暂无可读的离线章节');
    }
    final binding = await _binding(location.instanceId!);
    return binding.use((stop) async {
      final pages = await binding.connector.pages(
        location.mangaUrl,
        location.chapterUrl,
        purpose: request.purpose,
        cancel: stop,
      );
      if (pages.isEmpty) throw const MangaRemoteException('章节没有可读页面', code: MangaErrorCode.corrupt);
      if (pages.first.releaseArchive case final release?) {
        (_archives[chapterId] ??= {}).add(release);
      }
      // 阅读器、进度锚点和导出只见页序与清单摘要，短期授权参数不参与书库身份。
      final revision = mangaRemoteRevision(location.instanceId!, location.mangaUrl, location.chapterUrl, pages);
      final incognito = request.incognito;
      return (
        source: MangaReaderSource.online,
        pages: [
          for (final (index, page) in pages.indexed)
            MangaLocalPage.deferred(
              name: '${index + 1}',
              revision: revision,
              descramble: page.descramble,
              resolve: (job) => _resolve(binding, incognito, revision, index, page, job),
            ),
        ],
      );
    }, request: request);
  }

  Future<MangaLocalPage> _resolve(
    _Binding binding,
    bool incognitoChapter,
    String revision,
    int index,
    MangaRemotePageItem page,
    MangaRequest job,
  ) => binding.use((stop) async {
    final incognito = incognitoChapter || job.incognito || (await _gate(_db.readerPreferences)).incognito;
    binding.check();
    final resolver = switch (binding.connector) {
      final MangaImageResolver source when source.resolvesImages => source,
      _ => null,
    };
    final image = await resolver?.resolvePage(page, purpose: job.purpose, cancel: stop) ?? page;
    binding.check();
    final key = image.headers.isEmpty && image.decrypt == null && resolver == null
        ? image.uri
        : image.cacheKey(binding.cacheId);
    final layout = resolver == null ? '' : jsonEncode(image.descramble?.toJson(forStorage: true));
    final lease = await _store.acquirePage(
      '${binding.cacheId}:$revision:$index:$key$layout${image.guardRevision}',
      () => resolver?.resolvedImage(image, purpose: job.purpose, cancel: stop) ??
          binding.connector.page(image, purpose: job.purpose, cancel: stop),
      incognito: incognito,
      forceRefresh: job.forceRefresh && job.userInitiated && job.purpose == MangaPurpose.read,
      cancel: stop,
    );
    try {
      binding.check();
      return MangaLocalPage(
        file: lease.file, name: '${index + 1}', revision: revision, release: lease.release, descramble: image.descramble,
      );
    } catch (_) {
      await lease.release();
      rethrow;
    }
  }, request: job);

  Future<void> _releaseArchives(int chapterId) async {
    final releases = _archives.remove(chapterId);
    if (releases != null) await Future.wait(releases.map((release) => release()));
  }

  @override
  Future<void> releaseChapter(int chapterId, {required bool completed}) async {
    await _releaseArchives(chapterId);
    if (completed && !_closed) await _queue.deleteAfterRead(chapterId);
  }

  @override
  Future<MangaDownloadPreferences> downloadPreferences() => _queue.downloadPreferences();
  @override
  Future<void> saveDownloadPreferences(MangaDownloadPreferences preferences) =>
      _queue.saveDownloadPreferences(preferences);
  @override
  Future<MangaDownloadQuotaUsage> downloadQuota() => _queue.downloadQuota();
  @override
  Future<List<MangaDownloadTask>> downloads() => _queue.downloads();
  @override
  Stream<List<MangaDownloadTask>> watchDownloads() => _queue.watchDownloads();
  @override
  Future<void> enqueueDownloads(Iterable<int> chapterIds, {void Function(Set<int>)? onAdded}) =>
      _queue.enqueueDownloads(chapterIds, onAdded: onAdded);
  @override
  Future<void> pauseDownload(int chapterId) => _queue.pauseDownload(chapterId);
  @override
  Future<void> resumeDownload(int chapterId) => _queue.resumeDownload(chapterId);
  @override
  Future<void> pauseAllDownloads() => _queue.pauseAll();
  @override
  Future<void> resumeAllDownloads() => _queue.resumeAll();
  @override
  Future<void> cancelDownload(int chapterId) => _queue.cancelDownload(chapterId);
  @override
  Future<void> cancelMangaDownloads(int mangaId) => _queue.cancelMangaDownloads(mangaId);
  @override
  Future<void> retryDownload(int chapterId, {MangaDownloadTask? expected}) =>
      _queue.retryDownload(chapterId, expected: expected);
  @override
  Future<void> retryFailedDownloads() => _queue.retryFailedDownloads();
  @override
  Future<void> moveMangaDownloads(int mangaId, {required bool toTop}) => _queue.moveMangaDownloads(mangaId, toTop: toTop);
  @override
  Future<void> moveDownload(int chapterId, int delta) => _queue.moveDownload(chapterId, delta);
  @override
  Future<void> clearFinishedDownloads() => _queue.clearFinishedDownloads();
  @override
  Future<void> deleteOfflineChapter(int chapterId) => _queue.deleteOfflineChapter(chapterId);
  @override
  Future<void> deleteOfflineManga(int mangaId) => _queue.deleteOfflineManga(mangaId);
  @override
  Future<Set<int>> offlineChapterIds(int mangaId) => _queue.offlineChapterIds(mangaId);

  @override
  Future<void> close() async {
    _closed = true;
    _routeHub.bumpWorkspaceGeneration(EndpointScope.mangaSource, _db.dbPath);
    if (!_background) {
      if (_http.network case final Listenable changes) changes.removeListener(_networkChanged);
    }
    cancelCovers();
    _cancelRouteProbes();
    _cancelWebDav();
    cancelMaintenance();
    try {
      await Future.wait([
        _syncLock.synchronized(() async {}),
        _stopDistribution(),
        _routeProbes.close(),
        _stopTrackers(),
        if (_maintenanceDone != null) _maintenanceDone!.future,
        ?_pausingAutomatic,
      ]);
      await Future.wait(_changing.values.map((change) => change.future));
      await _queue.close();
    } finally {
      if (_ownsHub) _routeHub.dispose();
      _http.close();
      await _executor.close();
      final bindings = [..._bindings.values, ..._testing];
      _unconfirmed = null;
      _bindings.clear();
      _testing.clear();
      await Future.wait(bindings.map((binding) => binding.close()));
      await _coverPool.close();
      await Future.wait(_archives.keys.toList().map(_releaseArchives));
    }
  }
}
