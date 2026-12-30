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

import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_crypto.dart';
import 'package:superxd/domain/campus_http.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/endpoint_route.dart';
import 'package:superxd/domain/manga_challenge.dart';
import 'package:superxd/domain/manga_chapter_recognition.dart';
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

/// 本地工作区管理数据库、影子恢复和文件生命周期。打开时只对账，不读取密钥或联系图源。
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
          readSession: (id) => preferences.readSession(id, now: (now ?? DateTime.now)()),
        ),
        MangaPluginStore(base),
        preferences,
        envelopeVerifier,
        appBuild,
        routeHub,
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
  late final Future<String?> result;
  Uint8List? preview;
  int readers = 0;

  void cancel() {
    if (!stop.isCompleted) stop.complete();
  }

  Future<String?> read(Completer<void>? cancelled, void Function(Uint8List)? onPreview) async {
    readers++;
    try {
      final path = cancelled == null
          ? await result
          : await Future.any([result, cancelled.future.then<String?>((_) => null)]);
      if (stop.isCompleted || cancelled?.isCompleted == true) return null;
      if (preview case final bytes?) onPreview?.call(bytes);
      return path;
    } finally {
      if (--readers == 0) cancel();
    }
  }
}

final class _RemoteWorkspace extends _ExtensionService
    with _SearchMigration, _TrackerService, _EnhancedTracker, _Maintenance, _RouteWorkspace
    implements MangaWorkspaceRemote, EndpointRouteProvider {
  @override
  EndpointRoutePort? get endpointRoutes => _routeHub;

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
  Future<({bool offline, bool incognito})>? _coverPolicy;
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
  Future<int> clearAllSourceSessions() => _gate(_preferences.clearAllSessions);

  @override
  Future<void> resumeReadCleanup() => _queue.resumeReadCleanup();

  @override
  void cancelCovers() {
    _coverPolicy = null;
    for (final load in _loadingCovers.values) {
      load.cancel();
    }
  }

  @override
  void _networkChanged() {
    super._networkChanged();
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
    if (!_http.allowsProbe) _cancelRouteProbes();
    if (!_http.network.allows(NetworkService.mangaBrowse)) cancelCovers();
  }

  @override
  void _invalidateIcons(String repoId) {
    _iconScopes.remove(repoId);
    for (final entry in _loadingCovers.entries) {
      if (entry.key.startsWith('icon:$repoId:')) entry.value.cancel();
    }
  }

  Future<({bool offline, bool incognito})> _previewPolicy() => _coverPolicy ??= _gate(() async => (
    offline: (await _db.preferences()).downloadedOnly,
    incognito: (await _db.readerPreferences()).incognito,
  ));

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
  }) async {
    if (_closed || _background || instanceId == 'local' || _revoking.contains(instanceId)) return null;
    return _preview(cover.cacheKey(instanceId), cancel, (load) => _loadCover(instanceId, cover, load), onPreview: onPreview);
  }

  Future<String?> _preview(
    String key,
    Future<void>? cancel,
    Future<String?> Function(_CoverLoad) start, {
    void Function(Uint8List)? onPreview,
  }) async {
    final cancelled = cancel == null ? null : Completer<void>();
    if (cancelled != null) _Binding._forward(cancel!, WeakReference(cancelled));
    final pending = _loadingCovers[key];
    if (pending != null && !pending.stop.isCompleted) return pending.read(cancelled, onPreview);
    if (_loadingCovers.length >= 128) return null;
    final load = _loadingCovers[key] = _CoverLoad();
    final timer = Timer(const Duration(seconds: 45), load.cancel);
    load.result = start(load).whenComplete(() {
      timer.cancel();
      if (_loadingCovers[key] == load) _loadingCovers.remove(key);
    });
    return load.read(cancelled, onPreview);
  }

  Future<String?> _loadCover(String id, MangaRemoteCoverRef cover, _CoverLoad load) async {
    bool stopped() => _closed || load.stop.isCompleted || _revoking.contains(id);
    try {
      final policy = await _previewPolicy();
      if (stopped()) return null;
      final binding = await _binding(id);
      if (stopped()) return null;
      // 私服换凭据后使用新的授权代次。脚本升级后不复用旧清单的结果。
      final scope = switch (binding.connector) {
        _ScriptConnector script => script.package.sha256,
        _ => binding.cacheId,
      };
      final key = cover.cacheKey('$id:$scope');
      // [人工决策-2026-12-24 17:20:00] 用户浏览时可读封面。无痕不写缓存、访问时间或书库封面。
      final path = await binding.use((_) => _covers.lookup(key, readOnly: policy.incognito));
      binding.check();
      if (stopped()) return null;
      if (path != null || policy.offline || !_http.network.allows(NetworkService.mangaBrowse)) return path;
      // 等全局槽位时不占图源租约。换账号、停用图源或关库时旧连接器拒绝接单。
      return await _coverPool.withResource(() async {
        if (stopped() || !_http.network.allows(NetworkService.mangaBrowse)) return null;
        binding.check();
        return binding.use<String?>((stop) async {
          final bytes = await binding.connector.cover(cover, cancel: stop);
          binding.check();
          if (stopped()) return null;
          if (policy.incognito) {
            final preview = await _covers.preview(bytes, cancel: stop);
            binding.check();
            if (!stopped()) load.preview = preview;
            return null;
          }
          final path = await _covers.store(key, bytes, cancel: stop);
          binding.check();
          return stopped() ? null : path;
        }, cancel: load.stop.future);
      });
    } catch (error, stack) {
      if (!stopped()) campusLog('[Manga] action=resolve_cover errorType=${error.runtimeType}\n$stack');
      return null;
    }
  }

  // 同步书目已经成功。封面只补空缺，失败时保留书目，不重放详情或章节请求。
  Future<void> _persistCover(_Binding binding, String id, int mangaId, MangaRemoteCoverRef cover, Future<void> stop) async {
    try {
      if ((await _previewPolicy()).incognito) return;
      final missing = await _gate(() async {
        final rows = await _db.raw.query(
          'manga', columns: ['cover_path', 'custom_cover_path'], where: 'id=?', whereArgs: [mangaId],
        );
        return rows.isNotEmpty && await mangaCoverPath(_db.baseDirectory, rows.single) == null;
      });
      if (!missing) return;
      binding.check();
      final path = await resolveRemoteCover(id, cover, cancel: stop);
      if (path == null) return;
      await _gate(() async {
        binding.check();
        if ((await _db.readerPreferences()).incognito) return;
        await _covers.saveToLibrary(_db, mangaId, path);
      }, write: true);
    } catch (error, stack) {
      campusLog('[Manga] action=save_cover errorType=${error.runtimeType}\n$stack');
    }
  }

  @override
  Future<List<MangaRemoteServerSummary>> remoteServers() => _gate(_db.remoteServers);

  @override
  Future<MangaRemoteServerConfig?> editRemoteServer(String instanceId) => _gate(() => _vault.read(instanceId));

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
      final config = await _vault.read(instanceId);
      if (config == null || config.instanceId != instanceId) throw _missing;
      // 单有安全存储中的条目或单有书库记录都不能作为联网授权。
      final summary = await _db.remoteServer(instanceId);
      // [人工决策-2026-12-24 17:20:00] 旧同意版本不影响已配对的书库与安全存储。
      if (summary == null || summary.kind != config.kind) {
        throw _missing;
      }
      check();
      return _bindings[instanceId] = _create(config, _vault);
    });
  }

  @override
  Future<void> testRemoteServer(MangaRemoteServerConfig config) async {
    final binding = _create(config, MemoryMangaRemoteVault());
    _testing.add(binding);
    try {
      await binding.use((stop) => binding.connector.browse(cancel: stop));
    } finally {
      if (_testing.remove(binding)) await binding.close();
    }
  }

  Future<void> _change(String id, MangaRemoteServerConfig? config) async {
    if (_closed || _changing.containsKey(id)) throw _cancelled;
    final done = _changing[id] = Completer<void>();
    try {
      final old = config == null ? null : await editRemoteServer(id);
      // 仅剩摘要时无法确认原地址，同一编号不可重新绑定另一个书库。
      if (config != null && old == null && await _gate(() => _db.remoteServer(id)) != null) throw _missing;
      if (config != null &&
          old != null &&
          (old.origin != config.origin || old.kind != config.kind || old.useRest != config.useRest)) {
        throw const MangaRemoteException('变更图源类型或地址请新增实例', code: MangaErrorCode.conflict);
      }
      // 账号变化时不能将上次授权下载的半章拼进新文件。
      final reauthorize =
          old == null ||
          config == null ||
          old.authKind != config.authKind ||
          old.username != config.username ||
          old.secret != config.secret;
      if (reauthorize || old.allowPrivateNetwork != config.allowPrivateNetwork) {
        _revoking.add(id);
        if (config == null || old != null && reauthorize) {
          await _queue.cancelServer(id, keepFailures: config != null);
        } else if (old != null) {
          await _queue.pauseServer(id);
        }
        await _bindings.remove(id)?.close();
      }
      await _gate(() async {
        if (config == null) {
          await _vault.remove(id);
          await _preferences.clearSession(id);
          await _db.removeRemoteServer(id);
          return;
        }
        // 文件缓存按随机授权代次隔离，文件名不含凭据或其摘要。
        final cacheId = reauthorize ? const Uuid().v4() : old.cacheId;
        await _vault.save(config.copyWith(cacheId: cacheId));
        try {
          await _db.saveRemoteServer(config.summary);
        } catch (writeError, writeStack) {
          // 提交后连接也可能报错，先回读摘要。只有确认未生效才撤回凭据写入。
          try {
            final current = await _db.remoteServer(id);
            if (current != null &&
                current.kind == config.kind &&
                current.displayName == config.displayName &&
                current.consentVersion == config.consentVersion) {
              campusLog('[Manga] action=confirmed_server_write errorType=${writeError.runtimeType}\n$writeStack');
              return;
            }
            if (old == null) {
              await _vault.remove(id);
            } else {
              await _vault.save(old);
            }
          } catch (error, stack) {
            campusLog('[Manga] action=restore_credentials errorType=${error.runtimeType}\n$stack');
            throw const MangaRemoteException('图源配置状态待核对', code: MangaErrorCode.writeUnknown);
          }
          rethrow;
        }
      }, write: true);
    } finally {
      _revoking.remove(id);
      _changing.remove(id);
      done.complete();
    }
  }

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
    return binding.use((stop) => binding.connector.browse(query: query, cursor: cursor, cancel: stop));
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
          await _persistCover(binding, id, mangaId, snapshot.book.cover!, stop);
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
      if (persistCover && book.cover != null) await _persistCover(binding, id, mangaId, book.cover!, stop);
      return mangaId;
    }, cancel: cancel);
  }

  @override
  Future<void> refreshRemoteManga(int mangaId, {bool automatic = false}) async {
    final book = await _gate(() => _db.remoteManga(mangaId));
    await _sync(book.instanceId, book.manga, false, automatic ? MangaPurpose.maintenance : MangaPurpose.browse);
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
      '${binding.cacheId}:$revision:$index:$key$layout',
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
  Future<void> retryDownload(int chapterId) => _queue.retryDownload(chapterId);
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
    _routeHub?.bumpWorkspaceGeneration(EndpointScope.mangaSource, _db.dbPath);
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
      _http.close();
      await _executor.close();
      final bindings = [..._bindings.values, ..._testing];
      _bindings.clear();
      _testing.clear();
      await Future.wait(bindings.map((binding) => binding.close()));
      await _coverPool.close();
      await Future.wait(_archives.keys.toList().map(_releaseArchives));
    }
  }
}
