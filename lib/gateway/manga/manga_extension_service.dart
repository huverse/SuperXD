part of 'package:superxd/gateway/manga/manga_gateway_workspace.dart';

const _invalid = MangaRemoteException('漫画扩展或图源数据无效', code: MangaErrorCode.corrupt);
const _restricted = MangaRemoteException('当前策略或授权不允许本次操作', code: MangaErrorCode.restricted);
const _changed = MangaRemoteException('数据已变化，请重新核对', code: MangaErrorCode.conflict);
bool _isJs(String id) => RegExp(r'^js_[0-9]+$').hasMatch(id);
final _linkPrefix = RegExp(r'^https?://', caseSensitive: false);
const _retiredBuiltinId = 'superxd.builtin.json_catalog';
const _reservedBuiltinPrefix = 'superxd.builtin.';
const _retirePendingMarker = '.retire_builtin_pending';
final _retiredBuiltinInstanceId =
    'js_${MihonSourceId.computeDefaultId('superxd.js.$_retiredBuiltinId.feed', 'all', 1).decimal}';

typedef _Installation = ({
  MangaPluginPackage current,
  MangaPluginPackage? previous,
  MangaPluginPackage? pending,
  bool enabled,
  bool revoked,
  String repoId,
});

/// 脚本由已授权的摘要定位。目录中的新包、待审包、仅存在磁盘上的包都不能直接执行。
abstract class _ExtensionService implements MangaExtensionWorkspacePort, MangaExtensionUpdatePort {
  _ExtensionService(
    this._db,
    this._gate,
    this._http,
    this._packages,
    this._preferences,
    this._verifier,
    this._appBuild,
  ) : _executor = MangaScriptExecutor.shared(_http);

  final MangaDatabase _db;
  final MangaStorageGate _gate;
  final MangaRemoteHttp _http;
  final MangaPluginStore _packages;
  final MangaSourceVault _preferences;
  final MangaSignedEnvelopeVerifier? _verifier;
  final int _appBuild;
  final MangaScriptExecutor _executor;
  final _filterCache = _FilterCache();
  final _bindings = <String, _Binding>{};
  final _revoking = <String>{};
  final _changes = Lock();
  final _checks = Lock();
  final _checkingRepos = <String, Completer<void>>{};
  final _stop = Completer<void>();
  bool _closed = false;
  bool _legacyBuiltinClean = false;

  // 只给已验签目录交出的不可变条目授权，避免每行重复读盘验签或接收界面拼装的地址。
  final _iconScopes = <String, Object>{};
  final _iconGrants = Expando<({Object scope, DateTime? expiresAt})>();
  void _invalidateIcons(String repoId);

  MangaDownloadQueue get _queue;
  Future<_Binding> _binding(String instanceId);

  // 书架批量更新按 refreshMetadata 选择是否替换书目。单书操作传 null，直接使用用户打开的详情。
  Future<int> _sync(
    String id,
    MangaRemoteMangaItem item,
    bool favorite,
    MangaPurpose purpose, {
    Future<void>? cancel,
    bool Function()? keepGoing,
    bool? refreshMetadata,
    bool persistCover = false,
  });

  Future<void> _stopDistribution() async {
    _stop.complete();
    for (final cancel in _checkingRepos.values) {
      cancel.complete();
    }
    _checkingRepos.clear();
    await _checks.synchronized(() {});
    await _changes.synchronized(() {});
  }

  Future<T> _changeExtension<T>(Future<T> Function() action) => _changes.synchronized(() async {
    if (_closed) throw _cancelled;
    return action();
  });

  Future<Uint8List> _fetch(Uri uri, int limit, {bool automatic = false, Future<void>? cancel}) async {
    if (_closed) throw _cancelled;
    if (_verifier == null) throw _restricted;
    // [人工决策-2026-12-24 17:20:00] 与图标共用无凭据、公网 HTTPS 逐跳检查，支持发行页跳转到 CDN。
    return _http.extensionFile(uri, limit, cancel ?? _stop.future, automatic: automatic);
  }

  Future<T> _readEnvelope<T>(Uint8List bytes, Future<T> Function(Object?) read) async {
    try {
      return await read(jsonDecode(utf8.decode(bytes)));
    } catch (error, stack) {
      campusLog('[Manga] action=verify_catalog errorType=${error.runtimeType}\n$stack');
      throw MangaRepoErrors.invalidCatalog;
    }
  }

  Future<MangaExtensionCatalog> _verify(
    Uint8List bytes, {
    MangaRepoSigningKey? pinnedKey,
    void Function(MangaRepoSigningKey)? onVerified,
  }) => _readEnvelope(bytes, (envelope) async {
    final verifier = _verifier!;
    final Uint8List payload;
    if (pinnedKey != null) {
      payload = await verifier.verifyPinned(envelope, pinnedKey);
    } else if (onVerified != null && verifier is MangaOfficialSignerVerifier) {
      payload = await verifier.verify(envelope, onVerified: onVerified);
    } else {
      payload = await verifier.verify(envelope);
    }
    return MangaExtensionCatalog.decode(payload);
  });

  void _checkExpiry(MangaExtensionCatalog catalog) {
    final now = DateTime.now().toUtc();
    if (catalog.publishedAt.isAfter(now.add(const Duration(minutes: 5))) ||
        catalog.expiresAt != null && !catalog.expiresAt!.isAfter(now)) {
      throw MangaRepoErrors.expired;
    }
  }

  Future<MangaExtensionRepoSummary> _repo(String id) async =>
      (await _gate(_db.pluginRepos)).where((r) => r.id == id).firstOrNull ?? (throw _missing);

  Future<MangaExtensionCatalog> _catalog(
    MangaExtensionRepoSummary repo, {
    void Function(MangaRepoSigningKey)? onVerified,
  }) async {
    final bytes = await _packages.readCatalog(repo.id);
    if (bytes == null) throw _invalid;
    final catalog = await _verify(bytes, pinnedKey: repo.signingKey, onVerified: onVerified);
    if (catalog.version != repo.version) throw _changed;
    _checkExpiry(catalog);
    return catalog;
  }

  @override
  Future<List<MangaExtensionRepoSummary>> extensionRepos() => _changeExtension(() async {
    final repos = <MangaExtensionRepoSummary>[];
    for (final repo in await _gate(_db.pluginRepos)) {
      try {
        MangaRepoSigningKey? signer;
        final scope = _iconScopes.putIfAbsent(repo.id, Object.new);
        final catalog = await _catalog(repo, onVerified: (key) => signer = key);
        // [人工决策-2026-12-22 17:39:57] 不兼容的扩展仍在目录提示需更新应用，禁止安装和更新。
        final compatiblePluginIds = <String>{};
        for (final item in catalog.current.values) {
          if (item.supportsAppBuild(_appBuild)) compatiblePluginIds.add(item.id);
          if (item.iconUrl != null) _iconGrants[item] = (scope: scope, expiresAt: catalog.expiresAt);
        }
        repos.add(
          MangaExtensionRepoSummary(
            id: repo.id,
            url: repo.url,
            name: repo.name,
            signingKey: repo.signingKey,
            verifiedSigner: repo.signingKey ?? signer,
            version: repo.version,
            expiresAt: repo.expiresAt,
            plugins: catalog.current.values.toList(),
            compatiblePluginIds: Set.unmodifiable(compatiblePluginIds),
          ),
        );
      } catch (error, stack) {
        // 失效的缓存只保留手动刷新入口。
        _invalidateIcons(repo.id);
        campusLog('[Manga] action=cached_catalog errorType=${error.runtimeType}\n$stack');
        repos.add(repo);
      }
    }
    return repos;
  });

  // HTTPS 空路径与根路径会请求同一份目录，保留旧仓库的原始地址和安装关联。
  MangaExtensionRepoSummary? _existingRepo(List<MangaExtensionRepoSummary> repos, Uri url) {
    Uri address(Uri uri) => uri.path.isEmpty ? uri.replace(path: '/') : uri;
    final target = address(url);
    return repos.where((r) => address(r.url) == target).firstOrNull;
  }

  @override
  Future<MangaExtensionRepoPreview> inspectExtensionRepo(Uri url, {String? expectedFingerprint}) async {
    String? expected;
    if (expectedFingerprint != null && expectedFingerprint.trim().isNotEmpty) {
      expected = MangaRepoSigningKey.normalizeFingerprint(expectedFingerprint);
      if (expected == null) throw MangaRepoErrors.invalidFingerprint;
    }
    final bytes = await _fetch(url, 2 << 20);
    final (verified, catalog) = await _readEnvelope(bytes, (envelope) async {
      final verified = await _verifier!.inspect(envelope);
      return (verified, MangaExtensionCatalog.decode(verified.payload));
    });
    _checkExpiry(catalog);
    if (expected != null && verified.signer.fingerprint != expected) {
      throw MangaRepoErrors.fingerprintMismatch;
    }
    // [人工决策-2026-12-24 17:20:00] 同一地址和签名绑定直接刷新。授权被移除时不能据预览重新建仓。
    final stored = await _changeExtension(() => _gate(_db.pluginRepos));
    final existing = _existingRepo(stored, url);
    final signer = verified.official ? null : verified.signer;
    return MangaExtensionRepoPreview(
      url: url,
      name: catalog.name,
      website: catalog.website,
      version: catalog.version,
      pluginCount: catalog.current.length,
      expiresAt: catalog.expiresAt,
      signingKey: verified.signer,
      official: verified.official,
      trustedRepoId: existing?.signingKey == signer ? existing?.id : null,
    );
  }

  // [人工决策-2026-12-20 18:09:20] 不预置第三方仓库。首次检查只展示签名者，确认后按地址固定公钥，换钥须移除后重加。
  @override
  Future<void> addExtensionRepo(
    Uri url, {
    required bool consent,
    MangaRepoSigningKey? pinnedKey,
  }) => _changeExtension(() async {
    if (!consent) throw _restricted;
    final repos = await _gate(_db.pluginRepos);
    final existing = _existingRepo(repos, url);
    if (existing != null) {
      if (existing.signingKey != pinnedKey) throw MangaRepoErrors.keyConflict;
      return _refresh(existing);
    }
    if (repos.length >= mangaRepositoryLimit) throw _restricted;
    final id = sha256.convert(utf8.encode(url.toString())).toString();
    await _refresh(MangaExtensionRepoSummary(id: id, url: url, signingKey: pinnedKey));
  });

  @override
  Future<void> removeExtensionRepo(String repoId) => _changeExtension(() async {
    final repo = await _repo(repoId);
    _checkingRepos.remove(repo.id)?.complete();
    _invalidateIcons(repo.id);
    await _packages.removeCatalog(repo.id);
    await _gate(() => _db.removePluginRepo(repo.id), write: true);
  });

  @override
  Future<void> refreshExtensionRepo(String repoId) => _changeExtension(() async => _refresh(await _repo(repoId)));

  // [人工决策-2026-12-24 17:20:00] 启动检查只取已安装扩展的可信目录。手动可检查全部，不下载包。
  @override
  Future<MangaExtensionCheck> checkExtensionUpdates({bool automatic = false}) => _checks.synchronized(() async {
    if (_closed) throw _cancelled;
    if (_verifier == null || !_http.network.allows(NetworkService.mangaExtensions) ||
        automatic && !_http.network.allows(NetworkService.mangaAuto)) {
      if (automatic) return (total: 0, failed: 0, changed: false);
      throw _restricted;
    }
    // 和移除仓库共用写锁登记本轮请求，排队中撤销的仓库不再发请求，重新添加也不恢复旧检查。
    final repos = await _changeExtension(() => _gate(() async {
      final all = await _db.pluginRepos();
      if (automatic && all.isNotEmpty) {
        final installed = {for (final source in await _db.pluginSources()) source.repoId};
        all.removeWhere((repo) => !installed.contains(repo.id));
      }
      if (_closed) throw _cancelled;
      for (final repo in all) {
        _checkingRepos[repo.id] = Completer<void>();
      }
      return all;
    }));
    var index = 0, failed = 0;
    var changed = false;
    Future<void> worker() async {
      while (!_closed && index < repos.length) {
        final repo = repos[index++];
        final cancel = _checkingRepos[repo.id];
        if (cancel == null) {
          failed++;
          continue;
        }
        try {
          // 网络等待不占扩展写锁。取回后复核仓库仍在、签名绑定未变，避免重新写回已移除的仓库。
          final bytes = await _fetch(repo.url, 2 << 20, automatic: automatic, cancel: cancel.future);
          final catalog = await _verify(bytes, pinnedKey: repo.signingKey);
          await _changeExtension(() async {
            if (cancel.isCompleted) throw _cancelled;
            final current = await _repo(repo.id);
            if (current.url != repo.url || current.signingKey != repo.signingKey) throw _changed;
            await _applyCatalog(current, bytes, catalog, onChange: () => changed = true);
          });
        } catch (error, stack) {
          if (_closed) return;
          failed++;
          if (!cancel.isCompleted) campusLog('[Manga] action=check_extension errorType=${error.runtimeType}\n$stack');
        } finally {
          _checkingRepos.remove(repo.id);
        }
      }
    }
    await Future.wait(List.generate(min(4, repos.length), (_) => worker()));
    if (_closed) throw _cancelled;
    return (total: repos.length, failed: failed, changed: changed);
  });

  Future<void> _refresh(MangaExtensionRepoSummary repo) async {
    final bytes = await _fetch(repo.url, 2 << 20);
    final catalog = await _verify(bytes, pinnedKey: repo.signingKey);
    await _applyCatalog(repo, bytes, catalog);
  }

  Future<void> _applyCatalog(
    MangaExtensionRepoSummary repo,
    Uint8List bytes,
    MangaExtensionCatalog catalog, {
    void Function()? onChange,
  }) async {
    _checkExpiry(catalog);
    if (catalog.version < repo.version) throw _changed;
    if (catalog.version == repo.version) {
      final cached = await _packages.readCatalog(repo.id);
      if (cached != null) {
        if (sha256.convert(bytes) != sha256.convert(cached)) throw _changed;
        return;
      }
    }
    // 撤销、移除旧包及保存目录可能部分生效，批末也须回读本机状态。
    onChange?.call();
    // 先撤销已运行的源，再公布新目录。曾经撤销的槽位即使后续目录不再列出也不会恢复。
    var rows = await _gate(_db.pluginSources);
    if (await _retireLegacyBuiltin(rows)) rows = await _gate(_db.pluginSources);
    for (final id in rows.where((s) => s.repoId == repo.id && s.pluginId != _retiredBuiltinId).map((s) => s.pluginId).toSet()) {
      final old = await _inspect(id, rows);
      if (old == null) continue;
      bool withdrawn(MangaPluginPackage? p) => p != null && catalog.withdrawn(id, p.manifest.version);
      final revoked = old.revoked || withdrawn(old.current);
      if (revoked != old.revoked || withdrawn(old.previous) || withdrawn(old.pending)) {
        await _persist(old, (
          repoId: repo.id,
          current: old.current,
          enabled: old.enabled && !revoked,
          revoked: revoked,
          previous: withdrawn(old.previous) ? null : old.previous,
          pending: withdrawn(old.pending) ? null : old.pending,
        ));
      }
    }
    _invalidateIcons(repo.id);
    await _packages.writeCatalog(repo.id, bytes);
    await _gate(
      () => _db.savePluginRepo(
        MangaExtensionRepoSummary(
          id: repo.id,
          url: repo.url,
          name: catalog.name ?? repo.name,
          signingKey: repo.signingKey,
          version: catalog.version,
          expiresAt: catalog.expiresAt,
        ),
      ),
      write: true,
    );
  }

  MangaPluginPackage _checked(Uint8List bytes, String id) {
    final package = parseMangaPluginPackage(bytes);
    final manifest = package.manifest;
    // 解析包时已校验 API 版本和许可声明。
    if (manifest.id != id || manifest.minAppBuild > _appBuild) throw _restricted;
    return package;
  }

  Future<MangaPluginPackage?> _read(String id, String slot, String? digest) async {
    if (digest == null) return null;
    final bytes = await _packages.read(id, slot: slot);
    if (bytes == null || sha256.convert(bytes).toString() != digest) {
      // 两次文件替换之间中断时，数据库仍指向旧版。
      if (slot == 'current') return _read(id, 'previous', digest);
      return null;
    }
    // 同包提供多个源时复用已核对的脚本和字节，不按图源复制整个压缩包。
    for (final binding in _bindings.values) {
      if (binding.connector case _ScriptConnector(:final package)
          when package.sha256 == digest && package.manifest.id == id) {
        return package;
      }
    }
    return _checked(bytes, id);
  }

  /// 升级清理已退役的内置参考源遗留记录，不隔离、不动书架书目与已离线章节。
  /// 外围安全库或包文件清理失败时写入待办标记并隔离记录，绝不阻断其余扩展与离线阅读，下次开库自动续清。
  Future<bool> _retireLegacyBuiltin([List<MangaSavedPluginSource>? rows]) async {
    if (_legacyBuiltinClean) return false;
    Set<String> sourceIds = const {};
    var orphanState = false;
    var pendingDownload = false;
    try {
      final result = await _gate(() async {
        final current = rows ?? await _db.pluginSources();
        final ids = {
          for (final row in current)
            if (row.pluginId == _retiredBuiltinId) row.instanceId,
        };
        final checkIds = ids.isEmpty ? [_retiredBuiltinInstanceId] : ids.toList();
        final slots = List.filled(checkIds.length, '?').join(',');
        final pref = ids.isNotEmpty
            ? const <Map<String, Object?>>[]
            : await _db.raw.query(
                'manga_plugin_pref',
                columns: ['instance_id'],
                where: 'instance_id=?',
                whereArgs: [_retiredBuiltinInstanceId],
                limit: 1,
              );
        final state = ids.isNotEmpty || pref.isNotEmpty
            ? const <Map<String, Object?>>[]
            : await _db.raw.query(
                'manga_source_state',
                columns: ['instance_id'],
                where: 'instance_id=?',
                whereArgs: [_retiredBuiltinInstanceId],
                limit: 1,
              );
        final tasks = await _db.raw.query(
          'download_task',
          columns: ['chapter_id'],
          where: 'instance_id IN ($slots) AND status NOT IN (?, ?)',
          whereArgs: [
            ...checkIds,
            MangaDownloadStatus.published.name,
            MangaDownloadStatus.cancelled.name,
          ],
          limit: 1,
        );
        return (ids, pref.isNotEmpty || state.isNotEmpty, tasks.isNotEmpty);
      });
      sourceIds = result.$1;
      orphanState = result.$2;
      pendingDownload = result.$3;
    } catch (error, stack) {
      campusLog('[Manga] action=retire_builtin step=inspect errorType=${error.runtimeType}\n$stack');
      return false;
    }

    String? markerText;
    var hasMarker = false;
    var hasPackageFiles = false;
    try {
      markerText = await _packages.readMarker(_retirePendingMarker);
      hasMarker = markerText != null;
    } catch (error, stack) {
      campusLog('[Manga] action=retire_builtin step=read_marker errorType=${error.runtimeType}\n$stack');
    }
    try {
      hasPackageFiles = await _packages.hasAnyPackageFile(_retiredBuiltinId);
    } catch (error, stack) {
      campusLog('[Manga] action=retire_builtin step=check_files errorType=${error.runtimeType}\n$stack');
    }

    if (sourceIds.isEmpty && !orphanState && !pendingDownload && !hasMarker && !hasPackageFiles) {
      _legacyBuiltinClean = true;
      return false;
    }

    final cleanupIds = <String>{...sourceIds, _retiredBuiltinInstanceId};
    if (markerText != null && markerText.isNotEmpty) {
      try {
        final decoded = jsonDecode(markerText);
        if (decoded is List) {
          for (final item in decoded) {
            if (item is String && validMangaInstanceId(item)) cleanupIds.add(item);
          }
        }
      } catch (_) {}
    }

    var allSucceeded = true;
    var markerWritten = false;
    try {
      await _packages.writeMarker(_retirePendingMarker, jsonEncode(cleanupIds.toList()..sort()));
      markerWritten = true;
    } catch (error, stack) {
      allSucceeded = false;
      campusLog('[Manga] action=retire_builtin step=write_marker errorType=${error.runtimeType}\n$stack');
    }

    _revoking.addAll(cleanupIds);
    try {
      for (final id in cleanupIds) {
        try {
          await _bindings.remove(id)?.close();
        } catch (error, stack) {
          allSucceeded = false;
          campusLog('[Manga] action=retire_builtin step=binding errorType=${error.runtimeType}\n$stack');
        }
        try {
          await _queue.cancelServerPersisted(id);
        } catch (error, stack) {
          allSucceeded = false;
          campusLog('[Manga] action=retire_builtin step=downloads errorType=${error.runtimeType}\n$stack');
        }
      }

      var externalSucceeded = true;
      for (final id in cleanupIds) {
        try {
          await _preferences.remove(id);
        } catch (error, stack) {
          allSucceeded = false;
          externalSucceeded = false;
          campusLog('[Manga] action=retire_builtin step=vault errorType=${error.runtimeType}\n$stack');
          // 偏好删除失败时仍尽力清理会话键，不因前一项抛错跳过。
          try {
            await _preferences.clearSession(id);
          } catch (sessionError, sessionStack) {
            campusLog(
              '[Manga] action=retire_builtin step=vault_session errorType=${sessionError.runtimeType}\n$sessionStack',
            );
          }
        }
      }

      try {
        await _packages.remove(_retiredBuiltinId);
      } catch (error, stack) {
        allSucceeded = false;
        externalSucceeded = false;
        campusLog('[Manga] action=retire_builtin step=packages errorType=${error.runtimeType}\n$stack');
      }

      // 仅当待办标记已可靠落盘或外围清理全部成功时才删除数据库遗留行，避免双重故障丢失下次续清依据；
      // 期间旧源已被 _summaries/_load/_source/_applyCatalog 严格屏蔽，不可见亦不可运行。
      if ((sourceIds.isNotEmpty || orphanState) && (markerWritten || externalSucceeded)) {
        try {
          await _gate(() async {
            if (sourceIds.isNotEmpty) {
              await _db.removePluginSources(_retiredBuiltinId);
            }
            for (final id in cleanupIds) {
              await _db.raw.delete('manga_plugin_pref', where: 'instance_id=?', whereArgs: [id]);
              await _db.raw.delete('manga_source_state', where: 'instance_id=?', whereArgs: [id]);
            }
          }, write: true);
        } catch (error, stack) {
          allSucceeded = false;
          campusLog('[Manga] action=retire_builtin step=db errorType=${error.runtimeType}\n$stack');
        }
      }

      if (allSucceeded) {
        try {
          await _packages.removeMarker(_retirePendingMarker);
          _legacyBuiltinClean = true;
        } catch (error, stack) {
          campusLog('[Manga] action=retire_builtin step=clear_marker errorType=${error.runtimeType}\n$stack');
        }
      }
    } finally {
      _revoking.removeAll(cleanupIds);
    }
    return true;
  }

  Future<_Installation?> _load(String id, [List<MangaSavedPluginSource>? rows]) async {
    if (id == _retiredBuiltinId) {
      await _retireLegacyBuiltin(rows);
      return null;
    }
    return _gate(() async {
      final row = (rows ?? await _db.pluginSources()).where((s) => s.pluginId == id).firstOrNull;
      if (row == null) return null;
      return (
        current: await _read(id, 'current', row.sha256) ?? (throw _invalid),
        previous: await _read(id, 'previous', row.previousSha256),
        pending: await _read(id, 'pending', row.pendingSha256),
        enabled: row.enabled,
        revoked: row.revoked,
        repoId: row.repoId,
      );
    });
  }

  // 损坏包必须停止运行，但不能阻断其余图源的搜索和撤回。保留卸载入口。
  Future<_Installation?> _inspect(String id, List<MangaSavedPluginSource> rows) async {
    try {
      return await _load(id, rows);
    } catch (error, stack) {
      if (rows.any((s) => s.pluginId == id && s.revoked && s.previousSha256 == null && s.pendingSha256 == null)) {
        return null;
      }
      campusLog('[Manga] action=quarantine_extension errorType=${error.runtimeType}\n$stack');
      final ids = {
        for (final row in rows)
          if (row.pluginId == id) row.instanceId,
      };
      await _invalidate(ids, () => _db.quarantinePlugin(id));
      return null;
    }
  }

  @override
  Future<List<MangaInstalledPluginSummary>> installedPlugins() => _changeExtension(_summaries);

  Future<List<MangaInstalledPluginSummary>> _summaries() async {
    var rows = await _gate(_db.pluginSources);
    if (await _retireLegacyBuiltin(rows)) rows = await _gate(_db.pluginSources);
    // 移除仓库后仍保留已安装的扩展，但没有可复验的目录就不能确认待审升级。
    final activeRepos = rows.any((row) => row.pendingSha256 != null)
        ? {for (final repo in await _gate(_db.pluginRepos)) repo.id}
        : const <String>{};
    final ids = {
      for (final row in rows)
        if (row.pluginId != _retiredBuiltinId) row.pluginId,
    };
    final result = <MangaInstalledPluginSummary>[];
    for (final id in ids) {
      final state = await _inspect(id, rows);
      if (state == null) {
        result.add(MangaInstalledPluginSummary.corrupted(id));
        continue;
      }
      final current = state.current.manifest;
      final pending = activeRepos.contains(state.repoId) ? state.pending?.manifest : null;
      result.add(
        MangaInstalledPluginSummary(
          manifest: current,
          iconPath: await _packages.iconPath(state.current) ??
              await _packages.iconPath(state.current, slot: 'previous'),
          pendingIconPath: pending == null ? null : await _packages.iconPath(state.pending!, slot: 'pending'),
          repoId: state.repoId,
          enabled: state.enabled,
          revoked: state.revoked,
          previousVersion: state.previous?.manifest.version,
          pendingUpgrade: pending,
          pendingExpandedScope: pending?.scope.difference(current.scope),
        ),
      );
    }
    return result;
  }

  Future<void> _invalidate(Set<String> ids, Future<void> Function() change) async {
    _revoking.addAll(ids);
    try {
      for (final id in ids) {
        await _bindings.remove(id)?.close();
        await _queue.cancelServer(id);
      }
      await _gate(change, write: true);
    } finally {
      _revoking.removeAll(ids);
    }
  }

  Future<void> _persist(_Installation? old, _Installation next) async {
    final manifest = next.current.manifest;
    final id = manifest.id;
    final replaced = next.current.sha256 != old?.current.sha256;
    final staging = next.pending != null && next.pending?.sha256 != old?.pending?.sha256;
    if (replaced) await _packages.validateIcon(next.current);
    if (staging) await _packages.validateIcon(next.pending!);
    final invalidate = replaced || old?.enabled != next.enabled || old?.revoked != next.revoked;
    await _invalidate(
      {
        if (invalidate) ...[
          for (final source in old?.current.manifest.sources ?? const <MangaPluginSourceDef>[]) source.instanceId,
          for (final source in manifest.sources) source.instanceId,
        ],
      },
      () async {
        if (next.previous != null && next.previous?.sha256 != old?.previous?.sha256) {
          await _packages.writePackage(next.previous!, slot: 'previous');
        }
        if (staging) await _packages.writePackage(next.pending!, slot: 'pending');
        if (replaced) await _packages.writePackage(next.current);
        if (replaced && old != null) {
          for (final source in old.current.manifest.sources) {
            final retained = manifest.sources.where((s) => s.instanceId == source.instanceId).firstOrNull;
            // 升降版都不在两种存储之间搬运值。字段被删除或改变敏感标识时清理旧值。
            final key = source.instanceId;
            final fields = retained?.preferences ?? const <MangaPluginPreferenceDef>[];
            for (final secret in [true, false]) {
              final keep = {
                for (final f in fields)
                  if (f.sensitive == secret) f.id,
              };
              if (!source.preferences.any((f) => f.sensitive == secret && !keep.contains(f.id))) continue;
              if (secret && keep.isEmpty) {
                await _preferences.remove(key);
              } else if (retained != null) {
                final values = secret ? await _preferences.read(key) : await _db.pluginPreferences(key);
                values.removeWhere((name, _) => !keep.contains(name));
                await (secret ? _preferences.save(key, values) : _db.savePluginPreferences(key, values));
              }
            }
          }
        }
        await _db.savePluginSources(
          manifest,
          repoId: next.repoId,
          enabled: next.enabled,
          revoked: next.revoked,
          sha256: next.current.sha256,
          previousSha256: next.previous?.sha256,
          pendingSha256: next.pending?.sha256,
        );
        if (!next.enabled || next.revoked) {
          // 停用已提交，单个会话删除失败不能阻断同包其他图源的清理。
          (Object, StackTrace)? failure;
          for (final source in manifest.sources) {
            try {
              await _preferences.clearSession(source.instanceId);
            } catch (error, stack) {
              if (failure == null) {
                failure = (error, stack);
              } else {
                campusLog('[Manga] action=clearExtensionSession errorType=${error.runtimeType}\n$stack');
              }
            }
          }
          if (failure case (final error, final stack)) Error.throwWithStackTrace(error, stack);
        }
        if (next.previous == null && old?.previous != null) await _packages.remove(id, slot: 'previous');
        if (next.pending == null && old?.pending != null) await _packages.remove(id, slot: 'pending');
      },
    );
  }

  @override
  Future<void> installPlugin(String repoId, String pluginId, {MangaPluginVersion? expectedVersion}) =>
      _changeExtension(() async {
        if (pluginId.startsWith(_reservedBuiltinPrefix)) throw _restricted;
        final catalog = await _catalog(await _repo(repoId));
        final offered = catalog.current[pluginId];
        if (offered == null || !offered.supportsAppBuild(_appBuild) || catalog.withdrawn(pluginId, offered.version)) {
          throw _restricted;
        }
        if (expectedVersion != null && expectedVersion != offered.version) throw _changed;
        final old = await _load(pluginId);
        if (old != null && (old.repoId != repoId || offered.version.compareTo(old.current.manifest.version) <= 0)) {
          throw _changed;
        }
        final bytes = await _fetch(offered.url, offered.size);
        if (bytes.length != offered.size || sha256.convert(bytes).toString() != offered.sha256) throw _invalid;
        final next = _checked(bytes, pluginId);
        if (next.manifest.version != offered.version) throw _invalid;
        if (next.iconBytes != null && offered.iconSha256 != null &&
            sha256.convert(next.iconBytes!).toString() != offered.iconSha256) {
          throw _invalid;
        }
        _checkExpiry(catalog);
        if (old != null && next.manifest.scope.difference(old.current.manifest.scope).isNotEmpty) {
          await _persist(old, (
            repoId: repoId,
            current: old.current,
            previous: old.previous,
            pending: next,
            enabled: old.enabled,
            revoked: old.revoked,
          ));
        } else {
          await _activate(old, next, repoId);
        }
      });

  Future<void> _activate(_Installation? old, MangaPluginPackage next, String repoId) => _persist(old, (
    current: next,
    previous: old?.revoked == true ? old?.previous : old?.current,
    pending: null,
    repoId: repoId,
    // [人工决策-2026-12-24 17:20:00] 新安装立即启用，升级保留用户此前的停用选择。
    enabled: old?.enabled ?? true,
    revoked: false,
  ));

  @override
  Future<void> approvePluginUpgrade(String pluginId, {MangaPluginVersion? expectedVersion}) =>
      _changeExtension(() async {
        final old = await _load(pluginId) ?? (throw _missing);
        final pending = old.pending ?? (throw _missing);
        if (expectedVersion != null && expectedVersion != pending.manifest.version) throw _changed;
        final catalog = await _catalog(await _repo(old.repoId));
        final offered = catalog.current[pluginId];
        if (offered == null ||
            offered.sha256 != pending.sha256 ||
            catalog.withdrawn(pluginId, pending.manifest.version)) {
          throw _changed;
        }
        if (!offered.supportsAppBuild(_appBuild)) throw _restricted;
        await _activate(old, pending, old.repoId);
      });

  @override
  Future<void> rollbackPlugin(String pluginId) => _changeExtension(() async {
    final old = await _load(pluginId) ?? (throw _missing);
    final previous = old.previous ?? (throw _restricted);
    await _persist(old, (
      current: previous,
      previous: null,
      pending: null,
      repoId: old.repoId,
      enabled: old.enabled,
      revoked: false,
    ));
  });

  @override
  Future<void> setPluginEnabled(String pluginId, bool enabled, {MangaPluginVersion? expectedVersion}) =>
      _changeExtension(() async {
        final old = await _load(pluginId) ?? (throw _missing);
        if (expectedVersion != null && expectedVersion != old.current.manifest.version) throw _changed;
        if (enabled && old.revoked) throw _restricted;
        await _persist(old, (
          current: old.current,
          previous: old.previous,
          pending: old.pending,
          repoId: old.repoId,
          enabled: enabled,
          revoked: old.revoked,
        ));
      });

  @override
  Future<void> uninstallPlugin(String pluginId) => _changeExtension(() async {
    final ids = {
      for (final s in await _gate(_db.pluginSources))
        if (s.pluginId == pluginId) s.instanceId,
    };
    if (ids.isEmpty) throw _missing;
    await _invalidate(ids, () async {
      for (final id in ids) {
        await _preferences.remove(id);
      }
      await _db.removePluginSources(pluginId);
      await _packages.remove(pluginId);
    });
  });

  // 调用方已进入 _gate。禁用的包可以修改偏好，但不产生可联网的连接器。
  Future<(MangaPluginPackage, MangaPluginSourceDef)> _source(String id, {bool running = false}) async {
    final row = (await _db.pluginSources()).where((s) => s.instanceId == id).firstOrNull;
    if (row == null || row.pluginId == _retiredBuiltinId) throw _missing;
    if (row.revoked || running && !row.enabled) throw _restricted;
    final package = await _read(row.pluginId, 'current', row.sha256) ?? (throw _invalid);
    final source = package.manifest.sources.where((s) => s.instanceId == id).firstOrNull ?? (throw _missing);
    if (running && source.rating.index > (await _db.updatePreferences()).maxContentRating.index) throw _restricted;
    return (package, source);
  }

  @override
  Future<Map<String, String>> sourcePreferences(String instanceId) => _gate(() async {
    final (_, source) = await _source(instanceId);
    return _values(source, includeSensitive: true);
  });

  Future<Map<String, String>> _values(MangaPluginSourceDef source, {required bool includeSensitive}) async {
    final instanceId = source.instanceId;
    final plain = await _db.pluginPreferences(instanceId);
    final secret = includeSensitive && source.preferences.any((field) => field.sensitive)
        ? await _preferences.read(instanceId)
        : <String, String>{};
    final result = <String, String>{};
    for (final field in source.preferences) {
      if (!includeSensitive && field.sensitive) continue;
      final value = (field.sensitive ? secret : plain)[field.id];
      result[field.id] = value != null && field.accepts(value) ? value : field.defaultValue;
    }
    return result;
  }

  @override
  Future<void> saveSourceSession(String sourceId, MangaChallengeSession session) => _gate(() async {
    await _preferences.saveSession(sourceId, session);
  }, write: true);

  @override
  Future<void> clearSourceSession(String sourceId) => _gate(() async {
    await _preferences.clearSession(sourceId);
  }, write: true);

  @override
  Future<bool> hasSourceSession(String sourceId) => _gate(() => _preferences.hasSession(sourceId));

  @override
  Future<void> saveSourcePreferences(
    String instanceId,
    Map<String, String> values, {
    MangaPluginVersion? expectedVersion,
  }) => _changeExtension(() async {
    final (package, source) = await _gate(() => _source(instanceId));
    if (expectedVersion != null && expectedVersion != package.manifest.version) throw _changed;
    final plain = <String, String>{}, secret = <String, String>{};
    for (final entry in values.entries) {
      final field = source.preferences.where((f) => f.id == entry.key).firstOrNull;
      if (field == null || !field.accepts(entry.value)) throw _invalid;
      (field.sensitive ? secret : plain)[entry.key] = entry.value;
    }
    if (secret.isEmpty && plain.isNotEmpty) {
      final routes = mangaSourceRouteChoices(package.manifest, source);
      if (plain.keys.every((id) => routes.any((group) => group.prefId == id))) {
        await _gate(() => _saveRoutes(source, plain), write: true);
        return;
      }
    }
    await _invalidate({instanceId}, () async {
      if (secret.isNotEmpty) {
        final stored = await _preferences.read(instanceId);
        await _preferences.save(instanceId, {...stored, ...secret});
      }
      await _db.savePluginPreferences(instanceId, {...await _db.pluginPreferences(instanceId), ...plain});
    });
  });

  // 在工作区存储锁内更新。线路不改变授权，保留绑定和下载队列，已取到旧连接器的任务继续用原快照。
  Future<void> _saveRoutes(MangaPluginSourceDef source, Map<String, String> changes, {void Function()? check}) async {
    final id = source.instanceId;
    final stored = await _db.pluginPreferences(id);
    check?.call();
    await _db.savePluginPreferences(id, {...stored, ...changes});
    final binding = _bindings[id];
    if (binding == null) return;
    if (binding.connector case final _ScriptConnector previous) {
      final next = _ScriptConnector(
        _executor, previous.package, previous.source, {...previous.preferences, ...changes}, _filterCache,
      );
      // 用户已提交的动态筛选仍可校验。下次手动展开时按新线路取最新定义。
      if (source.capabilities.contains(MangaPluginCapability.filters)) {
        final old = _filterCache.read(previous._filterKey);
        if (old != null && _filterCache.read(next._filterKey) == null) {
          _filterCache.put(next._filterKey, (filters: old.filters, refreshAt: DateTime.utc(1970)));
        }
      }
      binding.connector = next;
    }
  }

  Future<_Binding> _scriptBinding(String id) async {
    final (package, source) = await _source(id, running: true);
    final preferences = await _values(source, includeSensitive: false);
    final script = _ScriptConnector(_executor, package, source, preferences, _filterCache);
    return _Binding.script(script, package.manifest.network.firstOrNull?.origin.host ?? id);
  }
}

typedef _FilterKey = (String, String);
typedef _FilterEntry = ({List<MangaPluginFilterDef> filters, DateTime refreshAt});

// 工作区内按最近访问保留。过期值仍可校验已选项，刷新失败时继续展示。
final class _FilterCache {
  final _entries = <_FilterKey, _FilterEntry>{};

  _FilterEntry? read(_FilterKey key) {
    final hit = _entries.remove(key);
    if (hit != null) _entries[key] = hit;
    return hit;
  }

  void put(_FilterKey key, _FilterEntry entry) {
    _entries.remove(key);
    _entries[key] = entry;
    if (_entries.length > 32) _entries.remove(_entries.keys.first);
  }

  void removeSource(String id) => _entries.removeWhere((key, _) => key.$1 == id);
}

/// 只让经过校验的展示名和不透明键进入书库，临时页链接留在当前会话。
final class _ScriptConnector implements MangaRemoteConnector, MangaImageResolver {
  _ScriptConnector(this.executor, this.package, this.source, this.preferences, this._filterCache);
  final MangaScriptExecutor executor;
  final MangaPluginPackage package;
  final MangaPluginSourceDef source;
  final Map<String, String> preferences;
  final _FilterCache _filterCache;
  late final _filterLock = Lock();
  // _values 按清单顺序填充默认值，且只包含脚本可见的偏好。
  late final _filterKey = (source.instanceId, sha256.convert(utf8.encode(jsonEncode(preferences))).toString());
  bool _closed = false;

  Future<List<MangaPluginFilterDef>> loadFilters(Future<void> cancel, DateTime Function() clock) =>
      _filterLock.synchronized(() async {
        final previous = _filterCache.read(_filterKey);
        if (previous != null && clock().isBefore(previous.refreshAt)) return previous.filters;
        try {
          final raw = await _run(_request(MangaPurpose.browse, cancel), 'filters', const {});
          final filters = MangaPluginFilterDef.parseList(raw, fallback: source.filters);
          final refreshAt = clock().toUtc().add(const Duration(hours: 6));
          _filterCache.put(_filterKey, (filters: filters, refreshAt: refreshAt));
          return filters;
        } catch (error, stack) {
          if (error is MangaRemoteException && error.code == MangaErrorCode.cancelled) rethrow;
          campusLog('[Manga] action=source_filters errorType=${error.runtimeType}\n$stack');
          final retryAt = error is MangaRemoteException ? error.retryAt : null;
          final refreshAt = retryAt ?? clock().toUtc().add(const Duration(seconds: 30));
          final filters = previous?.filters ?? source.filters;
          _filterCache.put(_filterKey, (filters: filters, refreshAt: refreshAt));
          return filters;
        }
      });

  @override
  bool get resolvesImages => source.capabilities.contains(MangaPluginCapability.resolveImage);

  @override
  bool canRepeatDownload({required bool image}) =>
      image && !resolvesImages ||
      !package.manifest.network.any((rule) => rule.purpose == 'metadata' && rule.methods.contains('POST'));

  MangaRequest _request(MangaPurpose purpose, Future<void>? cancel) {
    if (_closed) throw _cancelled;
    return mangaLocalRequest(purpose, cancel: cancel, timeout: const Duration(seconds: 45));
  }

  Future<Object?> _run(
    MangaRequest request,
    String action,
    Map<String, Object?> input, {
    MangaSnapshotCache? cache,
  }) => executor.execute(request, package, source, action, {...input, 'preferences': preferences}, cache: cache);

  @override
  Future<MangaRemoteCatalogPage> browse({
    String query = '',
    String? cursor,
    MangaPurpose purpose = MangaPurpose.browse,
    Future<void>? cancel,
    bool latest = false,
    Map<String, String> filters = const {},
  }) async {
    final text = query.trim();
    final link = _linkPrefix.hasMatch(text);
    final manifest = package.manifest;
    final uri = link ? parseMangaScriptLink(manifest, text) : null;
    if (link && (uri == null || !source.capabilities.contains(MangaPluginCapability.resolveLink))) {
      return const MangaRemoteCatalogPage(items: []);
    }
    if (filters.isNotEmpty) {
      final cached = _filterCache.read(_filterKey)?.filters;
      for (final filter in filters.entries) {
        bool accepts(MangaPluginFilterDef field) => field.id == filter.key && field.accepts(filter.value);
        if (!source.filters.any(accepts) && cached?.any(accepts) != true) throw _invalid;
      }
    }
    final request = _request(purpose, cancel);
    try {
      if (uri != null) {
        final resolved = decodeMangaScriptLink(manifest, await _run(request, 'resolveLink', {
          'url': uri.toString(),
          'cursor': ?cursor,
        }));
        if (resolved.catalog case final catalog?) return catalog;
        final key = resolved.mangaKey!;
        final book = await _details(request, MangaRemoteMangaItem(id: key, title: key));
        return MangaRemoteCatalogPage(items: [book]);
      }
      final action = query.isNotEmpty
          ? 'search'
          : latest
          ? 'latest'
          : 'popular';
      final result = await _run(request, action, {
        'query': query,
        'cursor': cursor,
        'filters': filters,
      });
      return decodeMangaScriptCatalog(manifest, result);
    } on MangaRemoteException catch (error, stack) {
      if (!request.hasPost) rethrow;
      Error.throwWithStackTrace(MangaRemoteException(
        error.message, code: error.code, statusCode: error.statusCode, retryAt: error.retryAt,
        challenge: error.challenge, hasPost: true,
      ), stack);
    }
  }

  Future<MangaRemoteMangaItem> _details(
    MangaRequest request,
    MangaRemoteMangaItem item, {
    MangaSnapshotCache? cache,
  }) async {
    if (!source.capabilities.contains(MangaPluginCapability.details)) return item;
    final raw = await _run(request, 'details', {'mangaKey': item.id}, cache: cache);
    final book = decodeMangaScriptItem(package.manifest, raw, summary: item);
    if (book.id != item.id) throw _invalid;
    return book;
  }

  Future<({MangaRemoteMangaItem book, List<MangaRemoteChapterItem> chapters, List<int> dates})>
  snapshot(MangaRemoteMangaItem item, MangaPurpose purpose, Future<void>? cancel) async {
    if (!validMangaScriptKey(item.id) || !safeMangaTitle(item.title)) throw _invalid;
    final request = _request(purpose, cancel);
    final cache = MangaSnapshotCache(request, source.instanceId);
    try {
      final book = await _details(request, item, cache: cache);
      final dates = <int>[];
      final chapters = await _chapters(request, {'mangaKey': item.id}, dates: dates, cache: cache);
      return (book: book, chapters: chapters, dates: dates);
    } finally {
      cache.dispose();
    }
  }

  Future<List<MangaRemoteChapterItem>> _chapters(
    MangaRequest request,
    Map<String, String> args, {
    List<int>? dates,
    MangaSnapshotCache? cache,
  }) async {
    final raw = await _run(request, 'chapters', args, cache: cache);
    return decodeMangaScriptChapters(package.manifest, raw, dates: dates);
  }

  @override
  Future<List<MangaRemoteChapterItem>> chapters(
    String mangaKey, {
    MangaPurpose purpose = MangaPurpose.browse,
    Future<void>? cancel,
  }) => _chapters(_request(purpose, cancel), {'mangaKey': mangaKey});

  @override
  Future<List<MangaRemotePageItem>> pages(
    String mangaKey,
    String chapterKey, {
    MangaPurpose purpose = MangaPurpose.read,
    Future<void>? cancel,
  }) async {
    final raw = await _run(_request(purpose, cancel), 'pages', {'mangaKey': mangaKey, 'chapterKey': chapterKey});
    return decodeMangaScriptPages(package.manifest, raw);
  }

  @override
  Future<MangaRemotePageItem> resolvePage(
    MangaRemotePageItem page, {
    required MangaPurpose purpose,
    Future<void>? cancel,
  }) => executor.resolveImage(_request(purpose, cancel), package, source, page, preferences: preferences);

  @override
  Future<Uint8List> resolvedImage(
    MangaRemotePageItem page, {
    required MangaPurpose purpose,
    Future<void>? cancel,
  }) => _image(_request(purpose, cancel), page);

  Future<Uint8List> _image(MangaRequest request, MangaRemotePageItem page) =>
      executor.image(request, package, source, page.uri, headers: page.headers, decrypt: page.decrypt);

  @override
  Future<Uint8List> page(
    MangaRemotePageItem page, {
    MangaPurpose purpose = MangaPurpose.read,
    Future<void>? cancel,
  }) async {
    final request = _request(purpose, cancel);
    final resolved = await executor.resolveImage(request, package, source, page, preferences: preferences);
    return _image(request, resolved);
  }

  // 封面声明已经给出最终地址，不调用仅针对章节页的 resolveImage。
  @override
  Future<Uint8List> cover(
    MangaRemoteCoverRef cover, {
    MangaPurpose purpose = MangaPurpose.browse,
    Future<void>? cancel,
  }) => executor.image(
    _request(purpose, cancel),
    package,
    source,
    cover.uri,
    headers: cover.headers,
    decrypt: cover.decrypt,
  );

  @override
  Future<void> close() async {
    _closed = true;
    if (source.capabilities.contains(MangaPluginCapability.filters)) _filterCache.removeSource(source.instanceId);
  }
}
