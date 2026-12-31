import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';
import 'package:superxd_manga_native/superxd_manga_native.dart';
import 'package:uuid/uuid.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/endpoint_route.dart';
import 'package:superxd/domain/manga_challenge.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_maintenance_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_route_probe.dart';
import 'package:superxd/domain/manga_settings_models.dart';
import 'package:superxd/domain/manga_sidecar_models.dart';
import 'package:superxd/domain/manga_storage_location.dart';
import 'package:superxd/domain/manga_sync_models.dart';
import 'package:superxd/domain/manga_tracker_models.dart';
import 'package:superxd/domain/manga_widget.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/domain/share_card.dart';
import 'package:superxd/local/manga_auto_backup.dart';
import 'package:superxd/local/manga_backup_service.dart';
import 'package:superxd/local/manga_cover_cache.dart';
import 'package:superxd/local/manga_database.dart';
import 'package:superxd/local/manga_external_cache.dart';
import 'package:superxd/local/manga_local_files.dart';
import 'package:superxd/local/manga_local_source.dart';
import 'package:superxd/local/manga_native_adapter.dart';
import 'package:superxd/local/manga_offline_store.dart';
import 'package:superxd/local/manga_plugin_icon_cache.dart';
import 'package:superxd/local/manga_reader_codec.dart';
import 'package:superxd/local/manga_rows.dart';
import 'package:superxd/local/manga_sidecar_codec.dart';
import 'package:superxd/local/manga_sync_vault.dart';

/// 只把数据库访问交给工作区与影子恢复串行，网络请求和文件获取在队列外执行。
typedef MangaStorageGate = Future<T> Function<T>(Future<T> Function() action, {bool write});

// 在线页和外部下载都可能延迟取图，按整章记录实际取清单的来源。
enum MangaReaderSource { local, offline, online }

typedef MangaReaderFiles = ({List<MangaLocalPage> pages, MangaReaderSource source});

abstract interface class MangaWorkspaceRemote
    implements MangaEndpointPort, PluginCatalogProbe, MangaDownloadReceiptPort, MangaMigrationSessionPort,
        MangaServerEditorPort, MangaMigrationContinuationPort, MangaExtensionReviewPort, MangaExtensionUpdatePort,
        MangaTrackerWorkspacePort, MangaM6RemotePort {
  Future<MangaMaintenancePreferences> runMaintenanceNow({DateTime? deadline, bool Function()? keepGoing});
  void cancelMaintenance();
  void cancelLibraryUpdates(Set<int> mangaIds);
  Future<MangaReaderFiles> readerPages(
    MangaReaderLocation location,
    MangaRequest request, {
    required bool requireDownload,
    required bool verifyIndexedDownload,
  });
  Future<void> releaseChapter(int chapterId, {required bool completed});
  Future<void> applyModuleSettings(MangaModuleSettings settings);
  void cancelCovers();
  Future<void> resumeReadCleanup();
  Future<int> clearAllSourceSessions();
  Future<void> close();
}

// 同一引擎内从恢复上次中断的替换开始独占，到关闭或清除完成才结束。跨引擎交接由组合根完成。
final _activeDatabases = <String>{};

Future<MangaWorkspacePort> openLocalMangaWorkspace(
  Directory baseDirectory, {
  Directory? cacheDirectory,
  MangaExternalStoragePort? externalStorage,
  Future<MangaWorkspaceRemote> Function(
    MangaDatabase db,
    Directory base,
    Directory cache,
    MangaCoverCache covers,
    MangaPluginIconCache icons,
    MangaStorageGate gate,
    bool Function(int) isReading,
    MangaBackupService backup,
    MangaOfflineStore offline,
    MangaAutoBackupStore autoBackup,
    Future<void> Function(Set<int>)? onOfflineChanged,
  )?
  openRemote,
  Future<void> Function()? clearRemote,
  MangaSyncKeyVault? syncKeyVault,
  Future<void> Function(MangaWidgetSnapshot)? onWidgetChanged,
  Future<void> Function(MangaMaintenancePreferences)? onMaintenanceChanged,
}) async {
  final base = Directory(p.normalize(baseDirectory.absolute.path));
  // sqflite_ohos 的 customDir 相对 RDB 根解析。文件复制、回滚与清除必须用物理路径。
  final storage = campusIsOhos ? Directory(p.join(await getDatabasesPath(), 'toolbox', 'manga')) : base;
  if (!_activeDatabases.add(storage.path)) {
    throw StateError('漫画工作区已打开');
  }
  try {
    await _prepareDirectory(base);
    if (storage.path != base.path) await _prepareDirectory(storage);
    await _prepareDirectory(Directory(p.join(base.path, 'local')));
    await _prepareDirectory(Directory(p.join(base.path, 'local_import')), reset: true);
    await _prepareDirectory(Directory(p.join(base.path, 'covers')));
    final dbPath = p.join(storage.path, 'manga.db');
    // 仅回收本工作区的临时副本和页面租约，保留同一缓存目录下的其他导出。
    final key = sha256.convert(utf8.encode(storage.path));
    final cache = Directory(p.join(cacheDirectory?.path ?? base.path, 'manga_temp_$key'));
    final db = MangaDatabase(dbPath, baseDirectory: base.path);
    final backup = MangaBackupService(db, storage, cache);
    final bridge = externalStorage == null
        ? null
        : MangaExternalCache(externalStorage, Directory(p.join(base.path, 'cache', 'ext_bridge')));
    final source = MangaLocalSource(
      baseDirectory: base, cacheDirectory: cache, database: db, externalStorage: externalStorage, externalCache: bridge,
    );
    await backup.recover();
    await _prepareDirectory(cache, reset: true);
    final workspace = _LocalWorkspace(
      base,
      storage,
      cache,
      db,
      backup,
      source,
      externalStorage,
      bridge,
      clearRemote,
      onMaintenanceChanged,
      syncKeyVault,
      onWidgetChanged,
    );
    backup.beforeRestore = workspace._invalidateSessions;
    try {
      await db.open();
    } on DatabaseException catch (error, stack) {
      // 百宝箱清除数据前也会先取服务。仅当 SQLite 确认文件损坏时保留关闭和清除能力，
      // 不删库重建，读写均返回原错。鸿蒙把同类错误映射成无编号的固定消息。
      final code = (error.getResultCode() ?? 0) & 0xff;
      if (code != 11 &&
          code != 26 &&
          !(campusIsOhos && error.toString().startsWith('DatabaseException(file is not a database)'))) {
        rethrow;
      }
      workspace._corruption = (error, stack);
    }
    if (openRemote == null && workspace._corruption == null) {
      // 本地工作区没有下载队列，只恢复读图缓存，不参与离线章节对账。
      try {
        final settings = await db.moduleSettings();
        await workspace._offline.setPageCacheLimit(settings.pageCacheLimitBytes);
        await workspace._offline.initializePageCache();
      } catch (error, stack) {
        campusLog('[Manga] action=open_page_cache errorType=${error.runtimeType}\n$stack');
      }
    }
    if (openRemote != null && workspace._corruption == null) {
      try {
        workspace._remote = await openRemote(
          db, base, cache, workspace._covers, workspace._icons, workspace._gate, workspace._isReading, backup,
          workspace._offline, workspace._autoBackup,
          onWidgetChanged == null ? null : workspace._offlineChanged,
        );
      } catch (error, stack) {
        // 即使离线目录或任务索引损坏，仍须能打开本机书架并从百宝箱彻底清除凭据。
        workspace._remoteError = (error, stack);
        campusLog('[Manga] action=open_remote errorType=${error.runtimeType}\n$stack');
      }
    }
    return workspace;
  } catch (_) {
    _activeDatabases.remove(storage.path);
    rethrow;
  }
}

Future<void> _prepareDirectory(Directory directory, {bool reset = false}) async {
  if (await FileSystemEntity.isLink(directory.path)) {
    throw const FileSystemException('漫画目录不能是符号链接');
  }
  if (reset && await directory.exists()) await directory.delete(recursive: true);
  await directory.create(recursive: true);
}

final class _LocalWorkspace implements MangaWorkspacePort, MangaActivityWorkspacePort, MangaEndpointPort,
    MangaDownloadReceiptPort, MangaExtensionUpdatePort, PluginCatalogProbe, MangaServerEditorPort,
    MangaMigrationSessionPort, MangaMigrationContinuationPort, MangaExtensionReviewPort {
  _LocalWorkspace(
    this._base,
    this._storage,
    this._cache,
    this._db,
    this._backup,
    this._source,
    this._external,
    this._bridge,
    this._clearRemote,
    this._onMaintenanceChanged,
    this._syncKeyVault,
    this._onWidgetChanged,
  );

  final MangaSyncKeyVault? _syncKeyVault;
  final Future<void> Function(MangaWidgetSnapshot)? _onWidgetChanged;

  final Future<void> Function(MangaMaintenancePreferences)? _onMaintenanceChanged;
  final MangaExternalStoragePort? _external;
  final MangaExternalCache? _bridge;
  late final _autoBackup = MangaAutoBackupStore(_base, externalStorage: _external, externalCache: _bridge);
  late final _offline = MangaOfflineStore(_base, externalStorage: _external, externalCache: _bridge);

  final Future<void> Function()? _clearRemote;
  MangaWorkspaceRemote? _remote;

  @override
  EndpointRoutePort? get endpointRoutes => _closing == null ? _remote?.endpointRoutes : null;

  @override
  Future<void> probeCatalog(String repoId, EndpointHubMirrorId mirror, Future<void> cancel) =>
      _gateway.probeCatalog(repoId, mirror, cancel);

  @override
  Future<void> prepareRouteSnapshots(String instanceId) => _gateway.prepareRouteSnapshots(instanceId);

  @override
  List<EndpointGroupSnapshot> routeSnapshots(String instanceId) =>
      _closing == null ? _remote?.routeSnapshots(instanceId) ?? const [] : const [];

  @override
  Future<void> probeRouteCandidate(String instanceId, String groupId, String candidateId, {Future<void>? cancel}) =>
      _gateway.probeRouteCandidate(instanceId, groupId, candidateId, cancel: cancel);

  @override
  Future<void> resetSourceRoutes(String instanceId, {required MangaPluginVersion expectedVersion}) =>
      _gateway.resetSourceRoutes(instanceId, expectedVersion: expectedVersion);

  @override
  int coverRevision(String instanceId) => _closing == null ? _remote?.coverRevision(instanceId) ?? 0 : 0;

  (Object, StackTrace)? _remoteError;
  final _readers = <int, int>{};
  final _completed = <int>{};
  bool _isReading(int id) => _readers.containsKey(id);

  MangaWorkspaceRemote get _gateway {
    if (_closing != null) throw StateError('漫画工作区已关闭');
    if (_remoteError case (final error, final stack)) Error.throwWithStackTrace(error, stack);
    return _remote ?? (throw StateError('未启用远端漫画服务'));
  }

  @override
  Future<MangaWebDavSummary> webDavSummary() => _gateway.webDavSummary();

  @override
  Future<void> saveWebDavConfig(MangaWebDavConfig config) => _gateway.saveWebDavConfig(config);

  @override
  Future<void> removeWebDavConfig() => _gateway.removeWebDavConfig();

  @override
  Future<void> testWebDavConnection(MangaWebDavConfig config) => _gateway.testWebDavConnection(config);

  @override
  Future<MangaSyncKeyBackup> generateSyncKey() => _gateway.generateSyncKey();

  @override
  Future<void> importSyncKey(String recoveryCode) => _gateway.importSyncKey(recoveryCode);

  @override
  Future<MangaSyncOutcome> syncWebDav({
    bool pushOnly = false,
    bool pullOnly = false,
    MangaSyncResolution? resolution,
    MangaSyncConflict? confirmedConflict,
  }) => _gateway.syncWebDav(pushOnly: pushOnly, pullOnly: pullOnly, resolution: resolution, confirmedConflict: confirmedConflict);

  @override
  Future<void> syncEnhancedRemoteProgress(int mangaId, {bool automatic = false}) =>
      _gateway.syncEnhancedRemoteProgress(mangaId, automatic: automatic);

  @override
  Future<MangaWidgetSnapshot> readingWidgetSnapshot() => _run(_widgetSnapshot);

  Future<MangaWidgetSnapshot> _widgetSnapshot() async {
    if (await _syncKeyVault?.hasMangaPin() == true) return const MangaWidgetSnapshot(hasReading: false);
    return _db.loadReadingWidgetSnapshot();
  }

  // 离线副本只影响「仅限已下载」的续读目标，且只刷新桌面上最近阅读的那本。
  Future<void> _offlineChanged(Set<int> books) => _gate(() async {
    if (_remote == null || _closing != null) return;
    final recent = await _db.offlineResumeBook();
    if (recent != null && books.contains(recent)) await _publishWidget();
  });

  @override
  Future<void> syncReadingWidget() => _run(() => _publishWidget(strict: true));

  Future<void> _publishWidget({bool clear = false, bool strict = false, bool Function()? current}) async {
    final publish = _onWidgetChanged;
    if (publish == null) return;
    try {
      final snapshot = clear ? const MangaWidgetSnapshot(hasReading: false) : await _widgetSnapshot();
      if (current?.call() != false) await publish(snapshot);
    } catch (error, stack) {
      // 阅读已落库时卡片刷新失败只记日志。清除和主动同步必须回报失败。
      if (clear || strict) rethrow;
      campusLog('[Manga] action=publish_widget errorType=${error.runtimeType}\n$stack');
    }
  }

  @override
  Future<MangaReadingListShare> buildPublicReadingList(Iterable<int> mangaIds, {String listTitle = '我的漫画书单'}) {
    final ids = mangaIds.take(MangaReadingListShare.maxItems + 1).toList();
    return _run(() async {
      if (ids.isEmpty || ids.length > MangaReadingListShare.maxItems || ids.toSet().length != ids.length) {
        throw const ShareCardException('请选择 1 到 20 本不同的漫画');
      }
      // 不取备注、封面、凭据、追踪记录或本机路径。自托管服务器不披露引用地址。
      final rows = await _db.raw.rawQuery('''
        SELECT m.id,m.title,m.author,m.status,s.total_count,
          CASE WHEN m.source_id<>'0' AND r.instance_id IS NULL THEN m.remote_url END AS reference
        FROM manga m LEFT JOIN manga_library_summary s ON s.manga_id=m.id
        LEFT JOIN remote_source r ON r.source_id=m.source_id
        WHERE m.id IN (${mangaSlots(ids.length)})''', ids);
      if (rows.length != ids.length) throw const ShareCardException('选中的漫画已不存在');
      final items = <int, MangaReadingListItem>{};
      for (final row in rows) {
        final url = row['reference'] as String?;
        items[row['id'] as int] = MangaReadingListItem(
          title: row['title'] as String,
          author: row['author'] as String? ?? '',
          status: row['status'] as int,
          chapterCount: row['total_count'] as int? ?? 0,
          referenceUrl: url != null && isPublicMangaUrl(url) ? url : null,
        );
      }
      return MangaReadingListShare(
        listTitle: listTitle,
        items: [for (final id in ids) items[id]!],
        createdAt: DateTime.now().toUtc(),
      );
    });
  }

  static const _sidecar = MangaSidecarCodec();

  Future<Uint8List?> _sidecarKey(bool useSyncKey) async {
    if (!useSyncKey) return null;
    final record = await _syncKeyVault?.read();
    if (record == null) throw const MangaException(MangaErrorCode.unauthorized, '请先生成或导入同步密钥');
    return record.key;
  }

  @override
  Future<File> exportSidecar(File standardBackupFile, {String? passphrase, bool useSyncKey = false}) async {
    final hash = await _backup.verifiedDigest(standardBackupFile);
    final (payload, key) = await _run(() async => (await _db.extractSidecarPayload(), await _sidecarKey(useSyncKey)));
    final encoded = await _sidecar.encode(payload, backupSha256: hash, passphrase: passphrase, syncKey: key);
    return _run(() async {
      final target = File(p.join(_cache.path, '${const Uuid().v4()}.sxdsidecar'));
      try {
        return await target.writeAsBytes(encoded, flush: true);
      } catch (_) {
        if (await target.exists()) await target.delete();
        rethrow;
      }
    });
  }

  Future<MangaDecodedSidecar> _decodeSidecar(
    File file,
    String? passphrase,
    bool useSyncKey,
    String? expectedBackupSha256,
  ) async {
    final key = await _run(() => _sidecarKey(useSyncKey));
    await checkMangaSelection(file);
    try {
      return await _sidecar.decode(
        await readLocalFile(file, MangaSidecarCodec.maxFileBytes),
        passphrase: passphrase,
        syncKey: key,
        expectedBackupSha256: expectedBackupSha256,
      );
    } on FormatException {
      throw const MangaException(MangaErrorCode.corrupt, '漫画侧车文件大小异常');
    }
  }

  @override
  Future<MangaSidecarInspectReport> inspectSidecar(
    File sidecarFile, {
    String? passphrase,
    bool useSyncKey = false,
    String? expectedBackupSha256,
  }) async => (await _decodeSidecar(sidecarFile, passphrase, useSyncKey, expectedBackupSha256)).report;

  @override
  Future<MangaSidecarInspectReport> restoreSidecar(
    File sidecarFile, {
    String? passphrase,
    bool useSyncKey = false,
    String? expectedBackupSha256,
    bool allowHashMismatch = false,
  }) async {
    final result = await _decodeSidecar(sidecarFile, passphrase, useSyncKey, expectedBackupSha256);
    if (!result.report.backupSha256Matches && !allowHashMismatch) {
      throw const MangaException(MangaErrorCode.conflict, '漫画侧车与标准备份不匹配');
    }
    return _write(() async {
      _invalidateSessions();
      await _db.applySidecarPayload(result.payload);
      await _publishWidget();
      try {
        await _publishSchedule(await _db.maintenancePreferences());
      } catch (error, stack) {
        campusLog('[Manga] action=sidecar_schedule errorType=${error.runtimeType}\n$stack');
        return result.report.withScheduleFailure();
      }
      return result.report;
    });
  }

  @override
  bool hasBuiltInClientId(MangaTrackerProvider provider) => _gateway.hasBuiltInClientId(provider);

  @override
  Future<List<MangaTrackerAccountSummary>> trackerAccounts() => _gateway.trackerAccounts();

  @override
  Future<MangaTrackerOAuthChallenge> beginTrackerOAuth(MangaTrackerProvider provider, {String? clientId, Uri? redirectUri}) =>
      _gateway.beginTrackerOAuth(provider, clientId: clientId, redirectUri: redirectUri);

  @override
  Future<MangaTrackerAccountSummary> completeTrackerOAuth(MangaTrackerProvider provider, Uri callbackUri, {bool fromDeepLink = false}) =>
      _gateway.completeTrackerOAuth(provider, callbackUri, fromDeepLink: fromDeepLink);

  @override
  Future<MangaTrackerAccountSummary> connectTrackerToken(MangaTrackerProvider provider, String token) =>
      _gateway.connectTrackerToken(provider, token);

  @override
  Future<void> disconnectTracker(MangaTrackerProvider provider) => _gateway.disconnectTracker(provider);

  @override
  Future<List<MangaTrackerSearchItem>> searchTracker(MangaTrackerProvider provider, String query) =>
      _gateway.searchTracker(provider, query);

  @override
  Future<List<MangaTrackerEntryView>> trackerEntries(int mangaId) => _run(() => _db.trackerEntries(mangaId));

  @override
  Future<MangaTrackerEntryView> bindTracker(int mangaId, MangaTrackerSearchItem item) =>
      _gateway.bindTracker(mangaId, item);

  @override
  Future<MangaTrackerSyncOutcome> syncTrackerEntry(int mangaId, MangaTrackerProvider provider,
      {MangaTrackerUpdateDraft? draft, bool push = false}) =>
      _gateway.syncTrackerEntry(mangaId, provider, draft: draft, push: push);

  @override
  Future<void> unlinkTracker(int mangaId, MangaTrackerProvider provider) => _gateway.unlinkTracker(mangaId, provider);

  @override
  Future<int> flushTrackerIntents() => _gateway.flushTrackerIntents();

  @override
  Future<MangaMaintenancePreferences> maintenancePreferences() => _run(_db.maintenancePreferences);

  Future<void> _publishSchedule(MangaMaintenancePreferences prefs) async {
    await _autoBackup.writeSchedule(prefs);
    await _onMaintenanceChanged?.call(prefs);
  }

  @override
  Future<void> saveMaintenancePreferences(MangaMaintenancePreferences preferences) =>
      updateMaintenancePreferences((_) => preferences);

  @override
  Future<void> updateMaintenancePreferences(MangaMaintenanceEdit edit) {
    // 先中断沿用旧授权的维护，再排队写入。不能等大包导出释放工作区锁才取消。
    cancelMaintenance();
    return _write(() async {
      final latest = await _db.maintenancePreferences();
      await _db.saveMaintenancePreferences(edit(latest));
      await MangaScheduleException.afterCommit(() async => _publishSchedule(await _db.maintenancePreferences()));
    });
  }

  @override
  Future<MangaMaintenancePreferences> runMaintenanceNow({DateTime? deadline, bool Function()? keepGoing}) =>
      _gateway.runMaintenanceNow(deadline: deadline, keepGoing: keepGoing);

  @override
  void cancelMaintenance() => _remote?.cancelMaintenance();

  @override
  Future<List<MangaAutoBackupEntry>> autoBackups() => _run(_autoBackup.list);

  @override
  Future<MangaAutoBackupEntry> createAutoBackupNow() => _write(() async {
    final prefs = await _db.maintenancePreferences();
    final entry = await _autoBackup.createVerifiedBackup(
      _db, keepCount: prefs.backupKeepCount, keepGoing: () => _closing == null,
    );
    // index.json 已提交。后续记录与排程各自报告，避免因提示失败重复创建并轮换。
    late final MangaMaintenancePreferences updated;
    try {
      updated = await _db.recordMaintenanceRun(
        lastBackupAt: entry.createdAt, lastSummary: entry.registrationSummary('已创建私有备份'),
      );
    } catch (error, stack) {
      campusLog('[MangaBackup] action=record_run errorType=${error.runtimeType}\n$stack');
      return entry.copyWith(warning: MangaBackupWarning.record);
    }
    try {
      await _publishSchedule(updated);
    } catch (error, stack) {
      campusLog('[MangaBackup] action=schedule errorType=${error.runtimeType}\n$stack');
      return entry.copyWith(warning: MangaBackupWarning.schedule);
    }
    return entry;
  });

  @override
  Future<MangaBackupPlan> inspectAutoBackup(String fileName) =>
      _run(() => _autoBackup.inspect(fileName, _backup));

  @override
  Future<void> deleteAutoBackup(String fileName) => _run(() => _autoBackup.delete(fileName));

  @override
  Future<DateTime?> lastBackupExport() => _run(_db.lastBackupExport);

  @override
  Future<DateTime?> lastSidecarExport() => _run(_db.lastSidecarExport);

  @override
  Future<void> recordSidecarExport() => _run(_db.recordSidecarExport);

  @override
  Future<MangaStatsSummary> statsSummary() => _run(_db.statsSummary);

  @override
  Future<MangaReadingHeatmap> readingHeatmap({int days = 366, DateTime? now}) =>
      _run(() => _db.readingHeatmap(now ?? DateTime.now(), days: days));

  @override
  Future<List<MangaInstalledPluginSummary>> installedPlugins() => _remote == null && _remoteError == null
      ? _run(() async => const <MangaInstalledPluginSummary>[])
      : _gateway.installedPlugins();

  @override
  Future<List<MangaExtensionRepoSummary>> extensionRepos() => _gateway.extensionRepos();

  @override
  Future<MangaExtensionRepoPreview> inspectExtensionRepo(Uri url, {String? expectedFingerprint}) =>
      _gateway.inspectExtensionRepo(url, expectedFingerprint: expectedFingerprint);

  @override
  Future<void> addExtensionRepo(
    Uri url, {
    required bool consent,
    MangaRepoSigningKey? pinnedKey,
    MangaExtensionRepoPreview? preview,
  }) =>
      _gateway.addExtensionRepo(url, consent: consent, pinnedKey: pinnedKey, preview: preview);

  @override
  Future<void> removeExtensionRepo(String repoId) => _gateway.removeExtensionRepo(repoId);

  @override
  Future<void> refreshExtensionRepo(String repoId) => _gateway.refreshExtensionRepo(repoId);

  @override
  Future<MangaExtensionCheck> checkExtensionUpdates({bool automatic = false}) async {
    if (_remote == null && _remoteError == null) return (total: 0, failed: 0, changed: false);
    return _gateway.checkExtensionUpdates(automatic: automatic);
  }

  @override
  Future<void> installPlugin(String repoId, String pluginId, {MangaPluginVersion? expectedVersion}) =>
      _gateway.installPlugin(repoId, pluginId, expectedVersion: expectedVersion);

  @override
  Future<void> installCatalogPlugin(String repoId, MangaCatalogPlugin plugin, {bool batch = false}) =>
      _gateway.installCatalogPlugin(repoId, plugin, batch: batch);

  @override
  Future<void> reviewPlugin(MangaInstalledPluginSummary installed, {required bool rollback}) =>
      _gateway.reviewPlugin(installed, rollback: rollback);

  @override
  Future<void> setPluginEnabled(String pluginId, bool enabled, {MangaPluginVersion? expectedVersion}) =>
      _gateway.setPluginEnabled(pluginId, enabled, expectedVersion: expectedVersion);

  @override
  Future<void> approvePluginUpgrade(String pluginId, {MangaPluginVersion? expectedVersion}) =>
      _gateway.approvePluginUpgrade(pluginId, expectedVersion: expectedVersion);

  @override
  Future<void> rollbackPlugin(String pluginId) => _gateway.rollbackPlugin(pluginId);

  @override
  Future<void> uninstallPlugin(String pluginId) => _gateway.uninstallPlugin(pluginId);

  @override
  Future<Map<String, String>> sourcePreferences(String instanceId) => _gateway.sourcePreferences(instanceId);

  @override
  Future<MangaSourceRoutes> sourceRoutes(String instanceId) => _gateway.sourceRoutes(instanceId);

  @override
  Future<MangaSourceRouteProbeReport> probeSourceRoutes(String instanceId, {Future<void>? cancel}) =>
      _gateway.probeSourceRoutes(instanceId, cancel: cancel);

  @override
  Future<MangaSourceRouteProbeReport?> tryAutoFailoverRoute(String instanceId, {MangaRemoteException? failure, Future<void>? cancel}) =>
      _gateway.tryAutoFailoverRoute(instanceId, failure: failure, cancel: cancel);

  @override
  Future<void> revertSourceRoutes(MangaSourceRouteProbeReport report) => _gateway.revertSourceRoutes(report);

  @override
  Stream<MangaSourceHealthSummary> probeEnabledSources({Future<void>? cancel}) =>
      _gateway.probeEnabledSources(cancel: cancel);

  @override
  Future<List<MangaPluginFilterDef>> sourceFilters(String instanceId, {Future<void>? cancel}) =>
      _gateway.sourceFilters(instanceId, cancel: cancel);

  @override
  Future<void> saveSourcePreferences(
    String instanceId,
    Map<String, String> values, {
    MangaPluginVersion? expectedVersion,
  }) => _gateway.saveSourcePreferences(instanceId, values, expectedVersion: expectedVersion);

  @override
  Future<void> saveSourceSession(String sourceId, MangaChallengeSession session) =>
      _remote == null ? Future<void>.value() : _gateway.saveSourceSession(sourceId, session);

  @override
  Future<void> clearSourceSession(String sourceId) =>
      _remote == null ? Future<void>.value() : _gateway.clearSourceSession(sourceId);

  @override
  Future<bool> hasSourceSession(String sourceId) =>
      _remote == null ? Future<bool>.value(false) : _gateway.hasSourceSession(sourceId);

  @override
  Future<List<MangaSourceDescriptor>> allSources() => _gateway.allSources();

  @override
  Future<MangaRemoteCatalogPage> browseSource(
    String instanceId, {
    String query = '',
    String? cursor,
    Map<String, String> filters = const {},
    bool latest = false,
    bool readOnlyReplay = false,
    Future<void>? cancel,
  }) =>
      _gateway.browseSource(instanceId, query: query, cursor: cursor, filters: filters, latest: latest,
          readOnlyReplay: readOnlyReplay, cancel: cancel);

  @override
  Future<List<MangaAggregateSearchHit>> aggregateSearch(
    String query, {
    Set<String>? instanceIds,
    Future<void>? cancel,
    void Function(MangaAggregateSearchHit)? onResult,
  }) => _gateway.aggregateSearch(query, instanceIds: instanceIds, cancel: cancel, onResult: onResult);

  @override
  Future<String?> resolvePluginIcon(String repoId, MangaCatalogPlugin plugin, {Future<void>? cancel}) =>
      _closing == null && _remote != null
          ? _gateway.resolvePluginIcon(repoId, plugin, cancel: cancel)
          : Future.value();

  @override
  Future<String?> resolveRemoteCover(
    String instanceId,
    MangaRemoteCoverRef cover, {
    Future<void>? cancel,
    void Function(Uint8List)? onPreview,
    void Function()? onRelayAvailable,
  }) =>
      _closing == null && _remote != null
          ? _gateway.resolveRemoteCover(instanceId, cover, cancel: cancel, onPreview: onPreview,
              onRelayAvailable: onRelayAvailable)
          : Future.value();

  @override
  Future<int> syncSourceManga(String instanceId, MangaRemoteMangaItem item, {bool favorite = true}) =>
      _gateway.syncSourceManga(instanceId, item, favorite: favorite);

  @override
  Future<List<MangaMigrationCandidate>> findMigrationCandidates(int mangaId, {String? instanceId}) =>
      _gateway.findMigrationCandidates(mangaId, instanceId: instanceId);

  @override
  Future<List<MangaMigrationCandidate>> searchMigration(
    int mangaId, {
    String? instanceId,
    String? query,
    Future<void>? cancel,
    void Function(MangaAggregateSearchHit hit, List<MangaMigrationCandidate> candidates)? onResult,
  }) => _gateway.searchMigration(mangaId, instanceId: instanceId, query: query, cancel: cancel, onResult: onResult);

  @override
  Future<MangaMigrationDiff> previewMigration(
    int mangaId, MangaMigrationCandidate candidate, {
    Future<void>? cancel, MangaChallengeSession? session, bool Function()? authorized,
  }) =>
      _gateway.previewMigration(mangaId, candidate, cancel: cancel, session: session, authorized: authorized);

  @override
  Future<MangaMigrationResult?> checkMigrationResult(MangaMigrationDiff diff) => _gateway.checkMigrationResult(diff);

  @override
  Future<MangaMigrationCandidatePage> continueMigrationSearch(MangaAggregateSearchHit hit, {Future<void>? cancel}) =>
      _gateway.continueMigrationSearch(hit, cancel: cancel);

  @override
  Future<MangaMigrationResult> executeMigration(MangaMigrationDiff diff, MangaMigrationOptions options) =>
      _gateway.executeMigration(diff, options);

  @override
  Future<int> rollbackMigration(int migrationId) => _gateway.rollbackMigration(migrationId);

  @override
  Future<MangaUpdatePreferences> updatePreferences() => _run(_db.updatePreferences);

  @override
  Future<void> saveUpdatePreferences(MangaUpdatePreferences preferences) => _remote == null
      ? _write(() => _db.saveUpdatePreferences(preferences))
      : _gateway.saveUpdatePreferences(preferences);

  @override
  Future<MangaLibraryUpdateResult> updateLibrary({
    void Function(MangaLibraryUpdateProgress)? onProgress,
    Future<void>? cancel,
  }) => _gateway.updateLibrary(onProgress: onProgress, cancel: cancel);

  @override
  Future<MangaLibraryUpdateResult> updateDueLibrary({
    void Function(MangaLibraryUpdateProgress)? onProgress,
    Future<void>? cancel,
  }) => _gateway.updateDueLibrary(onProgress: onProgress, cancel: cancel);

  @override
  Future<List<MangaUpcomingEntry>> upcomingCalendar({int days = 30}) => _gateway.upcomingCalendar(days: days);

  @override
  Future<List<MangaRemoteServerSummary>> remoteServers() => _gateway.remoteServers();

  @override
  Future<MangaRemoteServerConfig?> editRemoteServer(String instanceId) => _gateway.editRemoteServer(instanceId);

  @override
  Future<void> saveRemoteServer(MangaRemoteServerConfig config) => _gateway.saveRemoteServer(config);

  @override
  Future<void> testRemoteServer(MangaRemoteServerConfig config, {Future<void>? cancel, MangaChallengeSession? session}) =>
      _gateway.testRemoteServer(config, cancel: cancel, session: session);

  @override
  Future<bool> checkRemoteServer(MangaRemoteServerConfig config) => _gateway.checkRemoteServer(config);

  @override
  Future<void> removeRemoteServer(String instanceId) => _gateway.removeRemoteServer(instanceId);

  @override
  Future<MangaRemoteCatalogPage> browseRemote(String instanceId, {String query = '', String? cursor}) =>
      _gateway.browseRemote(instanceId, query: query, cursor: cursor);

  @override
  Future<int> syncRemoteManga(String instanceId, MangaRemoteMangaItem item, {bool favorite = true}) =>
      _gateway.syncRemoteManga(instanceId, item, favorite: favorite);

  @override
  Future<void> refreshRemoteManga(int mangaId, {bool automatic = false}) =>
      _gateway.refreshRemoteManga(mangaId, automatic: automatic);

  @override
  Future<MangaDownloadPreferences> downloadPreferences() =>
      _remote == null ? _run(_db.downloadPreferences) : _gateway.downloadPreferences();

  @override
  Future<void> saveDownloadPreferences(MangaDownloadPreferences preferences) => _remote == null
      ? _run(() => _db.saveDownloadPreferences(preferences))
      : _gateway.saveDownloadPreferences(preferences);

  @override
  Future<MangaDownloadQuotaUsage> downloadQuota() => _gateway.downloadQuota();

  @override
  Future<List<MangaDownloadTask>> downloads() => _gateway.downloads();

  @override
  Stream<List<MangaDownloadTask>> watchDownloads() => _gateway.watchDownloads();

  @override
  Future<List<({int mangaId, String title, int chapters})>> offlineBooks({int afterMangaId = 0, int limit = 30}) =>
      _run(() => _db.offlineBooks(afterMangaId: afterMangaId, limit: limit));

  @override
  Future<({List<int> ids, bool limited})> unreadDownloads(Set<int> mangaIds) {
    final ids = Set.of(mangaIds);
    return _run(() => _db.unreadDownloads(ids));
  }

  @override
  Future<void> enqueueDownloads(Iterable<int> chapterIds, {void Function(Set<int>)? onAdded}) =>
      _gateway.enqueueDownloads(chapterIds, onAdded: onAdded);

  @override
  Future<void> pauseDownload(int chapterId) => _gateway.pauseDownload(chapterId);

  @override
  Future<void> resumeDownload(int chapterId) => _gateway.resumeDownload(chapterId);

  @override
  Future<void> pauseAllDownloads() => _gateway.pauseAllDownloads();

  @override
  Future<void> resumeAllDownloads() => _gateway.resumeAllDownloads();

  @override
  Future<void> cancelDownload(int chapterId) => _gateway.cancelDownload(chapterId);

  @override
  Future<void> cancelMangaDownloads(int mangaId) => _gateway.cancelMangaDownloads(mangaId);

  @override
  Future<void> retryDownload(int chapterId, {MangaDownloadTask? expected}) =>
      _gateway.retryDownload(chapterId, expected: expected);

  @override
  Future<void> retryFailedDownloads() => _gateway.retryFailedDownloads();

  @override
  Future<void> moveMangaDownloads(int mangaId, {required bool toTop}) =>
      _gateway.moveMangaDownloads(mangaId, toTop: toTop);

  @override
  Future<void> moveDownload(int chapterId, int delta) => _gateway.moveDownload(chapterId, delta);

  @override
  Future<void> clearFinishedDownloads() => _gateway.clearFinishedDownloads();

  @override
  Future<void> deleteOfflineChapter(int chapterId) => _gateway.deleteOfflineChapter(chapterId);

  @override
  Future<void> deleteOfflineManga(int mangaId) => _gateway.deleteOfflineManga(mangaId);

  @override
  Future<Set<int>> offlineChapterIds(int mangaId) => _gateway.offlineChapterIds(mangaId);

  final Directory _base;
  final Directory _storage;
  final Directory _cache;
  final MangaDatabase _db;
  final MangaBackupService _backup;
  final MangaLocalSource _source;
  late final _codec = MangaReaderCodec(_cache);
  late final _covers = MangaCoverCache(Directory(p.join(_base.path, 'cache')));
  late final _icons = MangaPluginIconCache(Directory(p.join(_base.path, 'cache')));
  // 物理页清单仅附着于本次会话，工作区不延长其寿命。重开章节时重新核对本机清单。
  final _pages = Expando<MangaReaderFiles>();
  final _sessions = <int, WeakReference<MangaReaderChapterSession>>{};
  final _opening = <Completer<void>, Completer<void>>{};
  final _fileTasks = <Completer<void>>{};
  Future<void> _tail = Future.value();
  Future<void>? _closing;
  Future<void>? _clearing;
  (DatabaseException, StackTrace)? _corruption;

  // 影子恢复会关闭并替换主库，查询也需要排队。单次失败只传回该调用者。
  Future<T> _run<T>(Future<T> Function() action, {bool write = false}) async {
    if (_closing != null) throw StateError('漫画工作区已关闭');
    return _gate(action, write: write);
  }

  // 关库期间仍允许已经接纳的任务写回暂停状态，等待网关收尾后再关闭数据库。
  Future<T> _gate<T>(Future<T> Function() action, {bool write = false}) async {
    if (_corruption case (final error, final stack)) {
      Error.throwWithStackTrace(error, stack);
    }
    final previous = _tail;
    final done = Completer<void>();
    _tail = done.future;
    try {
      await previous;
      if (write) _backup.invalidate();
      return await action();
    } finally {
      done.complete();
    }
  }

  Future<T> _write<T>(Future<T> Function() action) => _run(action, write: true);

  @override
  Future<MangaModuleSettings> moduleSettings() async {
    // 进入漫画后才补写后台备份和执行到期删除。直接清除数据不经过此处。
    if (_external != null && _closing == null) await (_firstAccess ??= _resumeExternalTasks());
    return _run(_db.moduleSettings);
  }

  Future<void>? _firstAccess;

  // 仅在工作区串行锁内调用。旧清单与排程快照都不能作为本次删除的依据。
  Future<int?> _mirrorKeepCount() async {
    try {
      return (await _db.maintenancePreferences()).backupKeepCount;
    } catch (error, stack) {
      campusLog('[MangaBackup] action=mirror_preferences errorType=${error.runtimeType}\n$stack');
      return null;
    }
  }

  Future<void> _resumeMirrors() async {
    final keep = await _mirrorKeepCount();
    if (keep != null) await _autoBackup.resumeMirrors(keepCount: keep);
  }

  Future<void> _resumeExternalTasks() async {
    await _run(_resumeMirrors);
    if (_closing != null) return;
    try {
      // 下载队列使用同一个数据库锁，须在工作区锁释放后再通知。
      await _remote?.resumeReadCleanup();
    } catch (error, stack) {
      campusLog('[Manga] action=resume_read_cleanup errorType=${error.runtimeType}\n$stack');
    }
  }

  @override
  Future<void> saveModuleSettings(MangaModuleSettings settings) async {
    final normalized = MangaModuleSettings.fromJson(settings.toJson());
    await _run(() async {
      final previous = await _db.saveModuleSettings(normalized);
      if (normalized.coverRelayEnabled != previous.coverRelayEnabled ||
          normalized.coverRelayConsentGiven != previous.coverRelayConsentGiven) {
        // 先在存储锁内作废旧授权，不能等页缓存驱逐或队列调度完成。
        _remote?.cancelCovers();
      }
      await _offline.setPageCacheLimit(normalized.pageCacheLimitBytes);
    });
    // 队列调度可再次访问数据库，必须等工作区串行锁释放后再通知。
    await _remote?.applyModuleSettings(normalized);
  }

  Future<int> _usage(String name, [String? child]) async {
    var bytes = 0;
    await for (final file in mangaStorageFiles(_base, [name, ?child])) {
      final stat = await file.stat();
      if (stat.type == FileSystemEntityType.file) bytes += stat.size;
    }
    return bytes;
  }

  Future<MangaStorageLocation> _location() async =>
      await _external?.currentLocation() ?? const MangaStorageLocation(mode: MangaStorageMode.private);

  @override
  Future<MangaStorageLocation> storageLocation() => _run(() async {
    final location = await _location();
    final warning = await _autoBackup.backupWarningRevision(location);
    return warning == null ? location : location.withBackupWarning(warning);
  });

  @override
  Future<void> acknowledgeBackupWarning(String revision) =>
      _run(() async => _autoBackup.acknowledgeWarning(await _location(), revision));

  // 发布和删除与换绑互斥。对话框取消时维持原有目录与阅读会话。
  Future<MangaStorageLocation?> _bind({required bool shortcut}) => _run(() => _offline.withStorageLock(() async {
    final storage = _external;
    if (storage == null) return null;
    final location = await (shortcut ? storage.bindAppPublicDirectory() : storage.pickExternalDirectory());
    if (location != null) {
      _invalidateSessions();
      await _bridge?.clear();
      await _resumeMirrors();
    }
    return location;
  }));

  @override
  Future<MangaStorageLocation?> pickExternalStorage() => _bind(shortcut: false);

  @override
  Future<MangaStorageLocation?> bindAppPublicStorage() => _bind(shortcut: true);

  @override
  Future<void> resetStorageLocation() => _run(() => _offline.withStorageLock(() async {
    await _external?.clearExternalDirectory();
    _invalidateSessions();
    await _bridge?.clear();
  }));

  // 计量与过期清理不占用开章和进度写入队列，关闭时等在途文件操作收尾。
  Future<T> _trackFiles<T>(Future<T> Function() action) async {
    if (_closing != null) throw StateError('漫画工作区已关闭');
    final done = Completer<void>();
    _fileTasks.add(done);
    try {
      return await action();
    } finally {
      _fileTasks.remove(done);
      done.complete();
    }
  }

  Future<T> _measure<T>(Future<T> Function(MangaExternalStoragePort? storage) action) => _trackFiles(() async {
    final location = await _location();
    return action(location.mode == MangaStorageMode.external && location.available ? _external : null);
  });

  Future<int> _combinedUsage(String name, MangaExternalStoragePort? storage) async {
    final root = name == 'offline' ? 'downloads' : name;
    return await _usage(name) + (await storage?.measureBytes([root]) ?? 0);
  }

  @override
  Future<int> localMangaBytes() => _measure((storage) => _combinedUsage('local', storage));

  @override
  Future<MangaStorageBreakdown> storageBreakdown() => _measure((storage) async {
    final [local, offline, staging, covers, pages, previews, icons, backups, database, bridge] = await Future.wait([
      _combinedUsage('local', storage),
      _combinedUsage('offline', storage),
      _usage('staging'),
      _usage('covers'),
      _usage('cache', 'pages'),
      _usage('cache', 'manga_cover_cache'),
      _usage('cache', MangaPluginIconCache.folder),
      _combinedUsage('autobackup', storage),
      _db.databaseBytes(),
      _bridge?.measureBytes() ?? _usage('cache', 'ext_bridge'),
    ]);
    return MangaStorageBreakdown(
      localBytes: local,
      offlineBytes: offline + staging,
      coverCacheBytes: covers + previews + icons,
      pageCacheBytes: pages + bridge,
      backupBytes: backups,
      databaseBytes: database,
    );
  });

  Future<int> _clearPreviews() async {
    _remote?.cancelCovers();
    if (await localType(p.join(_base.path, 'cache')) != FileSystemEntityType.directory) return 0;
    return await _covers.clear() + await _icons.clear();
  }

  @override
  Future<int> clearPageCache() => _run(() async {
    var bytes = await _offline.clearPageCache();
    if (_bridge case final bridge?) return bytes + await bridge.clear();
    // 当前没有外部目录端口，仍可回收以前在私有目录留下的物化副本。
    await for (final file in mangaStorageFiles(_base, const ['cache', 'ext_bridge'])) {
      final size = await file.length();
      await file.delete();
      bytes += size;
    }
    return bytes;
  });

  // 阅读器退场后清理，不占数据库队列。多个路由同时关闭时共用同一次扫描。
  Future<int>? _pruning;

  @override
  Future<int> pruneCaches() {
    if (_closing != null) return Future.value(0);
    return _pruning ??= _trackFiles(_offline.pruneExpiredPageCache).whenComplete(() {
      _pruning = null;
    });
  }

  @override
  Future<int> compactDatabase() => _write(_db.compactDatabase);

  @override
  Future<int> clearOrphanCovers() => clearCoverCache();

  @override
  Future<int> clearCoverCache() => _run(() async {
    var bytes = await _clearPreviews();
    final batch = <String, File>{};
    Future<void> flush() async {
      if (batch.isEmpty) return;
      final keep = await _db.referencedCovers(batch.keys.toList());
      for (final entry in batch.entries) {
        if (keep.contains(entry.key)) continue;
        final file = entry.value;
        if (await localType(file.path) != FileSystemEntityType.file) continue;
        final size = await file.length();
        await file.delete();
        bytes += size;
      }
      batch.clear();
    }

    await for (final file in mangaStorageFiles(_base, const ['covers'])) {
      batch[p.relative(file.path, from: _base.path)] = file;
      if (batch.length == 200) await flush();
    }
    await flush();
    return bytes;
  });

  @override
  Future<int> rebuildSearchIndex() => _run(_db.rebuildSearchIndex);

  @override
  Future<int> rebuildLibrarySummaries() => _run(_db.rebuildLibrarySummaries);

  @override
  Future<int> clearAllSourceSessions() => _remote == null && _remoteError == null
      ? _run(() async => 0)
      : _gateway.clearAllSourceSessions();

  @override
  Future<bool> hasMangaPin() => _run(() async => await _syncKeyVault?.hasMangaPin() ?? false);

  MangaSyncKeyVault get _pinVault => _syncKeyVault ?? (throw StateError('未配置漫画安全存储'));

  @override
  Future<void> setMangaPin(String pin) => _run(() async {
    // 先撤下桌面续读信息，避免写入密码后仍在锁外暴露旧书名。
    await _publishWidget(clear: true);
    await _pinVault.setMangaPin(pin);
  });

  @override
  Future<bool> verifyMangaPin(String pin) => _run(() => _pinVault.verifyMangaPin(pin));

  @override
  Future<void> clearMangaPin({bool Function()? current}) => _run(() async {
    if (current?.call() == false) return;
    await _pinVault.clearMangaPin(current: current, onCleared: () => _publishWidget(current: current));
    if (current?.call() == false) await _publishWidget(clear: true);
  });

  @override
  Future<MangaReaderPreferences> readerPreferences() => _run(_db.readerPreferences);

  @override
  Future<void> saveReaderPreferences(MangaReaderPreferences preferences) => _write(() async {
    await _db.saveReaderPreferences(preferences);
    _remote?.cancelCovers();
  });

  @override
  Future<MangaBookReaderSettings> bookReaderSettings(int mangaId) => _run(() => _db.bookReaderSettings(mangaId));

  @override
  Future<void> saveBookReaderSettings(int mangaId, MangaBookReaderSettings settings) =>
      _write(() => _db.saveBookReaderSettings(mangaId, settings));

  @override
  Future<MangaWriteOutcome> commitReadingProgress(MangaReaderProgressCommit commit) {
    if (commit.incognito) return Future.value(MangaWriteOutcome.applied);
    return _write(() async {
      // 只允许已打开的远端会话提交，进度定时器不能触发网络请求。
      final pages =
          _cachedPages(commit.chapterId) ?? await _localPages(await _db.readerLocation(commit.chapterId), null);
      final anchor = commit.anchor;
      if (pages.first.revision != anchor.revision || anchor.pageIndex < 0 || anchor.pageIndex >= pages.length) {
        return MangaWriteOutcome.rejected;
      }
      final outcome = await _db.commitReadingProgress(commit);
      if (outcome == MangaWriteOutcome.applied && commit.completed && _isReading(commit.chapterId)) {
        _completed.add(commit.chapterId);
      }
      if (outcome == MangaWriteOutcome.applied) await _publishWidget();
      return outcome;
    });
  }

  Future<MangaReaderFiles> _listPages(
    MangaReaderLocation location,
    MangaRequest request, {
    bool requireDownload = false,
    bool verifyIndexedDownload = false,
  }) async {
    if (location.instanceId != null) {
      return _gateway.readerPages(
        location,
        request,
        requireDownload: requireDownload,
        verifyIndexedDownload: verifyIndexedDownload,
      );
    }
    final pages = await _localPages(location, request, retainArchive: (release) {
      (_localArchives[location.chapterId] ??= {}).add(release);
    });
    return (pages: pages, source: MangaReaderSource.local);
  }

  final _localReaders = <int>{};
  final _localArchives = <int, Set<Future<void> Function()>>{};

  Future<List<MangaLocalPage>> _localPages(
    MangaReaderLocation location,
    MangaRequest? request, {
    void Function(Future<void> Function())? retainArchive,
  }) {
    if (location.instanceId != null) throw StateError('远端阅读会话已失效');
    return _source.readerPages(
      location.mangaUrl,
      location.chapterUrl,
      firstPageName: location.firstPageName,
      retainArchive: retainArchive,
      request: request,
    );
  }

  void _invalidateSessions() {
    _remote?.cancelCovers();
    _sessions.clear();
    for (final cancel in _opening.keys) {
      if (!cancel.isCompleted) cancel.complete();
    }
  }

  // 外部信号可能跨章节共用，不让已经结束的开章任务随信号常驻。
  static void _forwardCancel(Future<void> cancel, WeakReference<Completer<void>> signal) {
    void stop(Object? _) {
      final current = signal.target;
      if (current != null && !current.isCompleted) current.complete();
    }

    unawaited(cancel.then<void>(stop, onError: stop));
  }

  @override
  Future<MangaReaderChapterSession> openChapter(
    int chapterId, {
    MangaChapterFilter filter = const MangaChapterFilter(sort: MangaChapterSort.number),
    bool prefetch = false,
    bool requireDownload = false,
    bool verifyIndexedDownload = false,
    bool incognito = false,
    Future<void>? cancel,
  }) async {
    // 相邻章 EPUB 的枚举和 XML 提取可能较慢，数据库只排队查位置和生成会话。
    // 在这两步之间重扫、恢复或关库时让旧清单失效，晚到的结果不能进入新会话。
    final signal = Completer<void>();
    if (cancel != null) _forwardCancel(cancel, WeakReference(signal));
    final done = Completer<void>();
    final request = mangaLocalRequest(
      prefetch ? MangaPurpose.prefetch : MangaPurpose.read,
      incognito: incognito,
      cancel: signal.future,
    );
    void checkActive() {
      if (_closing != null || signal.isCompleted) throw const MangaNativeException(MangaNativeStatus.cancelled);
      if (request.remaining == Duration.zero) throw TimeoutException('漫画开章超时');
    }

    final location = await _run(() async {
      checkActive();
      final current = await _db.readerLocation(chapterId);
      _opening[signal] = done;
      if (current.instanceId == null && _external != null) _localReaders.add(chapterId);
      if (current.instanceId != null || _external != null) _readers.update(chapterId, (n) => n + 1, ifAbsent: () => 1);
      return current;
    });
    var handedOff = false;
    var released = false;
    Future<void> release() async {
      if (released || (location.instanceId == null && _external == null)) return;
      released = true;
      await _releaseReader(chapterId);
    }

    try {
      checkActive();
      final files = await _listPages(
        location,
        request,
        requireDownload: requireDownload,
        verifyIndexedDownload: verifyIndexedDownload,
      );
      final pages = files.pages;
      checkActive();
      final descriptors = List<MangaReaderPageDescriptor>.unmodifiable([
        for (final (index, page) in pages.indexed) MangaReaderPageDescriptor(pageIndex: index, name: page.name),
      ]);
      return await _run(() async {
        checkActive();
        final session = await _db.openChapter(
          chapterId,
          filter: filter,
          revision: pages.first.revision,
          pages: descriptors,
          onClose: location.instanceId == null && _external == null ? null : release,
          cacheLocalPreview: location.instanceId == null && !prefetch && !incognito,
        );
        checkActive();
        _pages[session] = files;
        _sessions.remove(chapterId);
        _sessions[chapterId] = WeakReference(session);
        if (_sessions.length > 3) _sessions.remove(_sessions.keys.first);
        handedOff = true;
        return session;
      });
    } finally {
      try {
        if (!handedOff) await release();
      } finally {
        _opening.remove(signal);
        done.complete();
      }
    }
  }

  @override
  FutureOr<bool> canReuseReaderPrefetch(MangaReaderChapterSession session) {
    final id = session.chapter.id;
    if (_sessions[id]?.target != session) return false;
    switch (_pages[session]?.source) {
      case MangaReaderSource.local:
        return true;
      case MangaReaderSource.offline:
      case null:
        return false;
      case MangaReaderSource.online:
        // 预读后可能改为仅限已下载，或刚好发布了该章。只查本章，沿用工作区串行锁。
        return _run(() async {
          final location = await _db.readerLocation(id);
          if (location.downloadedOnly || location.instanceId == null) return false;
          final downloaded = await _db.existingOfflineChapterIds([id]);
          return downloaded.isEmpty && _sessions[id]?.target == session;
        });
    }
  }

  @override
  Future<MangaReaderChapterSession> refreshReaderNeighbors(
    MangaReaderChapterSession session,
    MangaChapterFilter filter,
  ) => _run(() async {
    final id = session.chapter.id;
    final pages = _pages[session];
    if (pages == null || _sessions[id]?.target != session) throw StateError('阅读会话已失效');
    final updated = await _db.openChapter(
      id,
      pages: session.pages,
      revision: session.revision,
      filter: filter,
      onClose: session.onClose,
    );
    _pages[updated] = pages;
    _sessions.remove(id);
    _sessions[id] = WeakReference(updated);
    return updated;
  });

  List<MangaLocalPage>? _cachedPages(int chapterId, {int? mangaId}) {
    final reference = _sessions.remove(chapterId);
    final session = reference?.target;
    if (session == null) return null;
    _sessions[chapterId] = reference!;
    if (mangaId != null && session.chapter.mangaId != mangaId) throw StateError('章节不属于这本漫画');
    return _pages[session]?.pages;
  }

  Future<void> _releaseReader(int chapterId) async {
    final count = _readers[chapterId]!;
    if (count > 1) {
      _readers[chapterId] = count - 1;
      return;
    }
    _readers.remove(chapterId);
    _sessions.remove(chapterId);
    final releases = _localArchives.remove(chapterId);
    if (releases != null) await Future.wait(releases.map((release) => release()));
    final completed = _completed.remove(chapterId);
    if (!_localReaders.remove(chapterId) && _closing == null) {
      await _remote?.releaseChapter(chapterId, completed: completed);
    }
  }

  /// 单独开页、设封面和导出也要保护在读离线文件，并在失败时释放 OPDS 归档。
  Future<({MangaLocalPage page, Future<void> Function()? release})> _page(
    int chapterId,
    int index,
    MangaRequest request, {
    int? mangaId,
  }) async {
    final (pages, location, remote) = await _run(() async {
      final cached = _cachedPages(chapterId, mangaId: mangaId);
      final location = cached == null ? await _db.readerLocation(chapterId) : null;
      if (mangaId != null && location != null && location.mangaId != mangaId) {
        throw StateError('章节不属于这本漫画');
      }
      if (location != null && location.instanceId == null && _external != null) _localReaders.add(chapterId);
      final remote = location?.instanceId != null || _isReading(chapterId) || _external != null;
      if (remote) _readers.update(chapterId, (n) => n + 1, ifAbsent: () => 1);
      return (cached, location, remote);
    });
    try {
      final list = pages ?? (await _listPages(location!, request)).pages;
      return (page: list[index], release: remote ? () => _releaseReader(chapterId) : null);
    } catch (_) {
      if (remote) await _releaseReader(chapterId);
      rethrow;
    }
  }

  @override
  Future<MangaReaderPageHandle> openReaderPage(int chapterId, int pageIndex, MangaRequest request) async {
    final entry = await _page(chapterId, pageIndex, request);
    return _codec.open(entry.page, request, onClose: entry.release);
  }

  @override
  Future<void> setCoverFromPage(int mangaId, int chapterId, int pageIndex) async {
    final request = mangaLocalRequest(MangaPurpose.read, incognito: true);
    final entry = await _page(chapterId, pageIndex, request, mangaId: mangaId);
    await _codec.withPageFile(
      entry.page,
      request,
      (file, _, _) => _write(() => _source.setCover(mangaId, file)),
      onClose: entry.release,
    );
  }

  @override
  Future<File> stageReaderPageForExport(int chapterId, int pageIndex) async {
    final request = mangaLocalRequest(MangaPurpose.read, incognito: true);
    final entry = await _page(chapterId, pageIndex, request);
    File? staged;
    try {
      return await _codec.withPageFile(entry.page, request, (file, extension, probe) async {
        if (!const {'jpg', 'png', 'webp'}.contains(extension)) {
          throw const FormatException('只支持保存 JPG、PNG 和 WebP 图片');
        }
        // iOS 原生发布时会把 WebP 整图转码为 JPEG。
        if (campusIsIos && extension == 'webp' && probe.giant) {
          throw const FormatException('此 WebP 图片过大，无法安全保存');
        }
        final size = await checkLocalFile(file, const MangaArchiveLimits().maxEntryBytes);
        await checkLocalDirectory(_cache);
        final copy = File(p.join(_cache.path, 'page_${request.requestId}.$extension'));
        await copy.create(exclusive: true);
        staged = copy;
        await file.openRead(0, size).pipe(copy.openWrite());
        if (await copy.length() != size || await file.length() != size) {
          throw const FileSystemException('保存时漫画页已变化');
        }
        return copy;
      }, onClose: entry.release);
    } catch (_) {
      try {
        await staged?.delete();
      } catch (error, stack) {
        campusLog('[MangaReader] action=cleanup_export errorType=${error.runtimeType}\n$stack');
      }
      rethrow;
    }
  }

  @override
  Future<MangaLibraryPreferences> preferences() => _run(_db.preferences);

  @override
  Future<void> savePreferences(MangaLibraryPreferences preferences) => _write(() async {
    final refresh = _onWidgetChanged != null && (await _db.preferences()).downloadedOnly != preferences.downloadedOnly;
    await _db.savePreferences(preferences);
    _remote?.cancelCovers();
    if (refresh) await _publishWidget();
  });

  @override
  Future<MangaModuleOverview> overview() => _run(_db.overview);

  @override
  Future<List<MangaUpdateEntry>> recentUpdates({int days = 30, int offset = 0, int limit = 60}) =>
      _run(() => _db.recentUpdates(days: days, offset: offset, limit: limit));

  @override
  Future<MangaUpdatesPageResult> recentUpdatesPage({
    int days = 30,
    int limit = 60,
    MangaUpdateFilter filter = const MangaUpdateFilter(),
    MangaUpdateCursor? after,
    int? beforeMs,
  }) => _run(() => _db.recentUpdatesPage(days: days, limit: limit, filter: filter, after: after, beforeMs: beforeMs));

  @override
  Future<List<MangaUpdateEntry>> updatesForBookDay(
    DateTime campusDay,
    int mangaId, {
    int days = 30,
    MangaUpdateFilter filter = const MangaUpdateFilter(),
    int? beforeMs,
  }) => _run(() => _db.updatesForBookDay(campusDay, mangaId, days: days, filter: filter, beforeMs: beforeMs));

  @override
  Future<List<MangaUpcomingDaySummary>> upcomingDaySummaries({int days = 14, DateTime? now}) =>
      _run(() => _db.upcomingDaySummaries(now ?? DateTime.now().toUtc(), days: days));

  @override
  Future<MangaUpcomingDayPage> upcomingBooksForDay(DateTime day, {MangaUpcomingCursor? after, int limit = 60}) =>
      _run(() => _db.upcomingBooksForDay(day, after: after, limit: limit));

  @override
  Future<List<MangaSourceGroup>> librarySources() => _run(_db.librarySources);

  @override
  Future<List<MangaMigrationRecord>> migrationHistory() => _run(_db.migrationHistory);

  @override
  Future<void> setSourcePinned(String instanceId, bool pinned) => _run(() => _db.setSourcePinned(instanceId, pinned));

  @override
  Future<void> touchSource(String instanceId) => _run(() => _db.touchSource(instanceId));

  @override
  Future<void> recordBackupExport() => _run(_db.recordBackupExport);

  @override
  Future<List<MangaLibraryEntry>> library({
    MangaLibraryPreferences preferences = const MangaLibraryPreferences(),
    String query = '',
    bool favorite = true,
    bool downloadedOnly = false,
    MihonSourceId? sourceId,
    int? categoryId,
    int offset = 0,
    int limit = 100,
  }) => _run(
    () => _db.library(
      preferences: preferences,
      query: query,
      favorite: favorite,
      downloadedOnly: downloadedOnly,
      sourceId: sourceId,
      categoryId: categoryId,
      offset: offset,
      limit: limit,
    ),
  );

  @override
  Future<MangaRecord?> manga(int mangaId) => _run(() => _db.manga(mangaId));

  @override
  Future<int?> findLibraryManga(String title, {int? bangumiBookId}) =>
      _run(() => _db.findLibraryManga(title, bangumiBookId: bangumiBookId));

  @override
  Future<int?> findExactFavoriteByTitle(String title, {required int excludeMangaId}) =>
      _run(() => _db.findExactFavoriteByTitle(title, excludeMangaId: excludeMangaId));

  @override
  Future<List<MangaChapterRecord>> chapters(
    int mangaId, {
    MangaChapterFilter filter = const MangaChapterFilter(),
    int offset = 0,
    int limit = 100,
  }) => _run(() => _db.chapters(mangaId, filter: filter, offset: offset, limit: limit));

  @override
  Future<({int? rank, int total})> chapterRank(
    int mangaId,
    int chapterId, {
    MangaChapterFilter filter = const MangaChapterFilter(),
  }) => _run(() => _db.chapterRank(mangaId, chapterId, filter: filter));

  @override
  Future<void> setFavorite(Set<int> mangaIds, bool favorite, {Set<int>? categoryIds}) {
    final ids = Set.of(mangaIds);
    final categories = categoryIds == null ? null : Set.of(categoryIds);
    return _write(() async {
      await _db.setFavorite(ids, favorite, categoryIds: categories);
      if (!favorite) _remote?.cancelLibraryUpdates(ids);
    });
  }

  @override
  Future<void> setNotes(int mangaId, String notes) => _write(() => _db.setNotes(mangaId, notes));

  @override
  Future<void> setCover(int mangaId, File? file) => _write(() => _source.setCover(mangaId, file));

  Future<void> _writeReadingChange(Future<void> Function() change) => _write(() async {
    await change();
    await _publishWidget();
  });

  @override
  Future<void> setExcludedScanlators(int mangaId, Set<String> scanlators) {
    final groups = Set.of(scanlators);
    return _writeReadingChange(() => _db.setExcludedScanlators(mangaId, groups));
  }

  @override
  Future<void> saveMangaChapterFilter(int mangaId, MangaChapterFilter? filter, {Set<String>? excludedScanlators}) {
    if (excludedScanlators == null) return _write(() => _db.saveMangaChapterFilter(mangaId, filter));
    final groups = Set.of(excludedScanlators);
    return _writeReadingChange(() => _db.saveMangaChapterFilter(mangaId, filter, excludedScanlators: groups));
  }

  @override
  Future<void> setChapter(int chapterId, {bool? read, bool? bookmark}) =>
      setChapters({chapterId}, read: read, bookmark: bookmark, onApplied: (_) {});

  @override
  Future<void> setChapters(
    Set<int> chapterIds, {
    bool? read,
    bool? bookmark,
    required void Function(Iterable<int>) onApplied,
  }) {
    final ids = Set.of(chapterIds);
    return _write(() async {
      var applied = false;
      try {
        await _db.setChapters(ids, read: read, bookmark: bookmark, onApplied: (batch) {
          applied = true;
          onApplied(batch);
        });
      } finally {
        // 已提交的分片即使在后续失败时也会影响续读。整次操作只重发一次。
        if (applied && read != null) await _publishWidget();
      }
    });
  }

  @override
  Future<void> markPreviousRead(int chapterId) => _writeReadingChange(() => _db.markPreviousRead(chapterId));

  @override
  Future<void> markAllRead(Set<int> mangaIds, bool read) {
    final ids = Set.of(mangaIds);
    return _writeReadingChange(() => _db.markAllRead(ids, read));
  }

  @override
  Future<List<MangaCategory>> categories() => _run(_db.categories);

  @override
  Future<int> createCategory(String name) => _write(() => _db.createCategory(name));

  @override
  Future<void> renameCategory(int id, String name) => _write(() => _db.renameCategory(id, name));

  @override
  Future<void> moveCategory(int id, int delta) => _write(() => _db.moveCategory(id, delta));

  @override
  Future<void> reorderCategories(List<({int id, String name})> expectedOrder, List<int> orderedIds) {
    final expected = List.of(expectedOrder);
    final target = List.of(orderedIds);
    return _write(() => _db.reorderCategories(expected, target));
  }

  @override
  Future<void> deleteCategory(int id) => _write(() => _db.deleteCategory(id));

  @override
  Future<void> assignCategories(Set<int> mangaIds, {Set<int> add = const {}, Set<int> remove = const {}}) {
    final ids = Set.of(mangaIds), added = Set.of(add), removed = Set.of(remove);
    return _write(() => _db.assignCategories(ids, add: added, remove: removed));
  }

  @override
  Future<List<MangaHistoryRecord>> history({String query = '', int offset = 0, int limit = 100}) =>
      _run(() => _db.history(query: query, offset: offset, limit: limit));

  @override
  Future<void> resetHistory({int? chapterId, int? mangaId}) =>
      _write(() async {
        await _db.resetHistory(chapterId: chapterId, mangaId: mangaId);
        await _publishWidget();
      });

  @override
  Future<void> resetHistoryBooks(Set<int> mangaIds) {
    final ids = Set.of(mangaIds);
    return _write(() async {
      await _db.resetHistoryBooks(ids);
      await _publishWidget();
    });
  }

  @override
  Future<void> clearHistory() => _write(() async {
    await _db.clearHistory();
    try {
      await _publishWidget(clear: true);
    } catch (error, stack) {
      Error.throwWithStackTrace(MangaHistoryWidgetSyncException(error), stack);
    }
  });

  @override
  Future<MangaImportResult> scanLocal() => _write(() {
    _invalidateSessions();
    return _source.scanLocal();
  });

  @override
  Future<MangaImportResult> importArchive(File file, {required String title, required String fileName}) =>
      _write(() => _source.importArchive(file, title: title, fileName: fileName));

  @override
  Future<MangaImportResult> importArchives(
    List<({File file, String fileName})> archives, {
    required String title,
  }) {
    final selection = List.of(archives);
    return _write(() => _source.importArchives(selection, title: title));
  }

  @override
  Future<MangaImportResult> importDirectory(Directory directory, {String? title}) =>
      _write(() => _source.importDirectory(directory, title: title));

  @override
  Future<List<String>> localMangaTitles() => _run(_source.localMangaTitles);

  @override
  Future<Set<String>> existingLocalBookKeys(Iterable<String> titles, {Directory? autoDirectory}) async {
    final keys = titles.take(mangaPickFileLimit + 1).toList();
    if (keys.length > mangaPickFileLimit) throw const FormatException('导入书目过多');
    return _run(() => _source.existingLocalBookKeys(keys, autoDirectory: autoDirectory));
  }

  @override
  Future<MangaImportResult> importImages(List<File> files, {required String title, required String chapterName}) {
    final images = List.of(files);
    return _write(() => _source.importImages(images, title: title, chapterName: chapterName));
  }

  @override
  Future<MangaBackupPlan> inspectBackup(File file) => _run(() => _backup.inspectBackup(file));

  @override
  Future<MangaRestoreSummary> restoreBackup(MangaBackupPlan plan) => _run(() async {
    final summary = await _backup.restoreBackup(plan);
    await _publishWidget();
    return summary;
  });

  @override
  Future<void> discardBackup(MangaBackupPlan plan) => _run(() => _backup.discardBackup(plan));

  @override
  Future<List<MangaBackupReviewItem>> reviewItems({int offset = 0, int limit = 100}) =>
      _run(() => _db.reviewItems(offset: offset, limit: limit));

  @override
  Future<void> clearReviewItems({int? id}) => _write(() => _db.clearReviewItems(id: id));

  @override
  Future<File> exportBackup(MangaExportOptions options) async {
    final staged = await stageBackupDelivery(options);
    await staged.finish();
    return staged.file;
  }

  @override
  Future<({File file, Future<void> Function() finish})> stageBackupDelivery(MangaExportOptions options) => _run(() async {
    final file = await _backup.exportBackup(options);
    var result = MangaBackupMirrorResult.unbound;
    if (_external != null) {
      final keep = await _mirrorKeepCount();
      result = keep == null
          ? MangaBackupMirrorResult.notWritten
          : await _autoBackup.mirrorExport(file, keepCount: keep, holdForDelivery: true);
    }
    Future<void> finish() async {
      if (result == MangaBackupMirrorResult.unknown) {
        try {
          result = await _run(() async => _autoBackup.finishDelivery(file, keepCount: await _mirrorKeepCount()));
        } catch (error, stack) {
          campusLog('[MangaBackup] action=finish_delivery errorType=${error.runtimeType}\n$stack');
        }
      }
      try {
        options.onMirrorResult?.call(result);
      } catch (error, stack) {
        campusLog('[MangaBackup] action=report_mirror errorType=${error.runtimeType}\n$stack');
      }
    }

    Future<void>? finishing;
    return (file: file, finish: () => finishing ??= finish());
  });

  @override
  Future<void> close() => _closing ??= _shutdown(clear: false);

  @override
  Future<void> clearData() {
    if (_closing != null && _clearing == null) {
      return Future.error(StateError('漫画工作区已关闭'));
    }
    return _clearing ??= _closing = _shutdown(clear: true);
  }

  Future<void> _shutdown({required bool clear}) async {
    cancelMaintenance();
    await _tail;
    try {
      _invalidateSessions();
      try {
        await Future.wait([
          _codec.close(),
          if (_remote case final remote?) remote.close(),
          for (final done in _opening.values) done.future,
          for (final done in _fileTasks) done.future,
        ]);
      } finally {
        await _tail;
        await Future.wait([_backup.close(), _db.close(), ?_bridge?.close(clearData: clear)]);
      }
    } finally {
      // 任一资源收尾失败也要尝试清理其余资源，最后才解除工作区独占。
      try {
        await Future.wait([
          if (clear) ...[
            if (_clearRemote case final deleteAll?) Future.sync(deleteAll),
            if (_clearRemote == null && _syncKeyVault != null) _syncKeyVault.deleteAll(),
            _publishWidget(clear: true),
            if (_onMaintenanceChanged case final notify?) Future.sync(() => notify(const MangaMaintenancePreferences())),
            _clearStorage(),
            if (!p.isWithin(_base.path, _cache.path)) _removeDirectory(_cache),
          ] else ...[
            _removeDirectory(_cache),
            _removeDirectory(Directory(p.join(_base.path, 'local_import'))),
          ],
        ]);
      } finally {
        _activeDatabases.remove(_storage.path);
      }
    }
  }

  Future<void> _clearStorage() async {
    await _external?.clearExternalDirectory();
    try {
      if (_corruption != null) await databaseFactory.deleteDatabase(_db.dbPath);
    } finally {
      await Future.wait([if (_storage.path != _base.path) _removeDirectory(_storage), _removeDirectory(_base)]);
    }
  }

  static Future<void> _removeDirectory(Directory directory) async {
    if (await directory.exists()) await directory.delete(recursive: true);
  }
}
