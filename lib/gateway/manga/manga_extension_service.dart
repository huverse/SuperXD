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

typedef _CatalogPreview = ({MangaExtensionRepoPreview preview, String envelopeSha256, int generation});

typedef _Installation = ({
  MangaPluginPackage current,
  MangaPluginPackage? previous,
  MangaPluginPackage? pending,
  bool enabled,
  bool revoked,
  String repoId,
});

final class _ExtensionCleanupFailure implements Exception {
  _ExtensionCleanupFailure(this.failures);

  final List<AsyncError> failures;

  @override
  String toString() => '有${failures.length} 项扩展清理未完成';

  static void check(List<AsyncError> failures, String action) {
    if (failures.isEmpty) return;
    if (failures.length == 1) Error.throwWithStackTrace(failures.single.error, failures.single.stackTrace);
    for (final failure in failures) {
      campusLog('[Manga] action=$action errorType=${failure.error.runtimeType}\n${failure.stackTrace}');
    }
    throw _ExtensionCleanupFailure(failures);
  }
}

/// 脚本由已授权的摘要定位。目录中的新包、待审包、仅存在磁盘上的包都不能直接执行。
abstract class _ExtensionService implements MangaExtensionWorkspacePort, MangaExtensionUpdatePort,
    MangaExtensionReviewPort, PluginCatalogProbe {
  _ExtensionService(
    this._db,
    this._gate,
    this._http,
    this._packages,
    this._preferences,
    this._verifier,
    this._appBuild,
    this._routeHub,
  ) : _executor = MangaScriptExecutor.shared(_http);

  final MangaDatabase _db;
  final MangaStorageGate _gate;
  final MangaRemoteHttp _http;
  final MangaPluginStore _packages;
  final MangaSourceVault _preferences;
  MangaRemoteVaultPort get _vault;
  final MangaSignedEnvelopeVerifier? _verifier;
  final int _appBuild;
  final EndpointRouteHub _routeHub;
  final MangaScriptExecutor _executor;
  final _filterCache = _FilterCache();
  final _bindings = <String, _Binding>{};
  void _invalidateSourceCovers(String id);
  // 换包和授权会替换连接器。按对象分配修订号，避免把偏好值或令牌写进线路键。
  final _configurations = Expando<int>();
  int _nextConfiguration = 0;
  int _configuration(MangaRemoteConnector connector) => _configurations[connector] ??= ++_nextConfiguration;
  final _revoking = <String>{};
  final _changes = Lock();
  final _checks = Lock();
  final _checkingRepos = <String, Completer<void>>{};
  // 旧目录仍可查看。批更只使用本工作区中最近一次刷新成功的仓库。
  final _batchChecked = <String>{};
  final _probingRepos = <Completer<void>, String>{};
  final _removing = <String>{};
  (String, Completer<void>)? _manual;
  var _stop = Completer<void>();
  int _distributionGeneration = 0;
  bool _pendingCommit = true;
  // 运行时只拦正在撤回的实例。取消它的下载会唤醒其他图源，不能把后者标成失败。
  final _withdrawing = <String>{};
  final _registering = <String>{};
  bool _closed = false;
  bool _legacyBuiltinClean = false;

  // 图标与安装共用验签目录给不可变条目的授权。移除、换仓或换版后，旧页面不能提交。
  final _iconScopes = <String, Object>{};
  final _iconGrants = Expando<({Object scope, DateTime? expiresAt, PluginHubDistribution distribution})>();
  final _reviewGrants = Expando<int>();
  void _invalidateIcons(String repoId);

  // 每个地址只接受本工作区最近一次展示的预览，最多保留仓库数量上限，不缓存信封正文。
  final _catalogPreviews = <Uri, _CatalogPreview>{};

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

  Future<T> _changeExtension<T>(Future<T> Function() action, {bool distributing = false}) => _changes.synchronized(() async {
    if (_closed) throw _cancelled;
    if (_pendingCommit) {
      if (distributing) {
        await commitPluginHubLocally(_recoverCatalog);
      } else {
        await _recoverCatalog();
      }
    }
    return action();
  });

  EndpointFailureClass _classify(Object error) => switch (error) {
    MangaRemoteHttp.distributionQueueTimeout => EndpointFailureClass.localQueueExhausted,
    MangaRemoteException(code: MangaErrorCode.challengeRequired) => EndpointFailureClass.challengeRequired,
    MangaRemoteException(statusCode: 404) => EndpointFailureClass.notFound,
    MangaRemoteException(statusCode: 408 || 500 || 502 || 503 || 504) => EndpointFailureClass.serverTransient,
    MangaRemoteException(code: MangaErrorCode.network, statusCode: null) => EndpointFailureClass.transportError,
    MangaRemoteException(code: MangaErrorCode.timeout) => EndpointFailureClass.timeout,
    MangaRemoteException(code: MangaErrorCode.rateLimited) => EndpointFailureClass.rateLimited,
    MangaRemoteException(code: MangaErrorCode.cancelled) => EndpointFailureClass.cancelled,
    MangaRemoteException(code: MangaErrorCode.restricted) => EndpointFailureClass.policyDenied,
    MangaRemoteException(code: MangaErrorCode.unauthorized) => EndpointFailureClass.authRejected,
    MangaRemoteException(statusCode: final int status) when status >= 400 => EndpointFailureClass.httpRejected,
    _ => EndpointFailureClass.corruptContent,
  };

  PluginHubDistribution _distribution(MangaExtensionRepoSummary repo, {bool preview = false}) {
    try {
      return PluginHubDistribution.manga(_routeHub, repo.url, keyId: repo.signingKey?.keyId,
          publicKey: repo.signingKey?.publicKey, preview: preview, workspaceId: _db.dbPath);
    } on FormatException {
      throw MangaRepoErrors.fingerprintMismatch;
    }
  }

  String _repoIdentity(MangaExtensionRepoSummary repo) =>
      MangaExtensionDatabase.pluginRepoIdentity(repo, _distribution(repo).signatureDomain);

  late final _pluginHubIdentity = _repoIdentity(MangaExtensionRepoSummary(
    id: sha256.convert(utf8.encode(kOfficialPluginHubMangaCatalogUrl)).toString(),
    url: Uri.parse(kOfficialPluginHubMangaCatalogUrl),
    signingKey: MangaRepoSigningKey(keyId: kOfficialPluginHubKeyId, publicKey: kOfficialPluginHubPublicKey),
  ));

  bool _fromPluginHub(MangaSavedPluginSource row) =>
      row.signedByPluginHub && row.repoIdentityKey == _pluginHubIdentity && !row.revoked && row.enabled;

  void _checkAccess(int generation, {bool automatic = false}) {
    if (_closed || generation != _distributionGeneration) throw _cancelled;
    if (_verifier == null || !_http.network.allows(NetworkService.mangaExtensions) ||
        !_http.network.allows(automatic ? NetworkService.mangaAuto : NetworkService.mangaBrowse)) {
      throw _restricted;
    }
  }

  Future<T> _fetch<T>(
    PluginHubDistribution distribution, PluginHubPurpose purpose, Uri uri, int limit,
    FutureOr<T> Function(Uint8List, void Function()) verify, {
    bool automatic = false, Completer<void>? cancel, String? digest, String? repoId,
  }) async {
    final generation = _distributionGeneration;
    void check() {
      if (cancel?.isCompleted == true || _removing.contains(repoId)) throw _cancelled;
      _checkAccess(generation, automatic: automatic);
    }
    check();
    // 手动安装和刷新串行持有变更锁。移除请求先撤销在途下载，再进入同一把锁。
    if (repoId != null && cancel == null) {
      cancel = Completer<void>();
      _manual = (repoId, cancel);
      _Binding._forward(_stop.future, WeakReference(cancel));
    }
    try {
      return await distribution.run(uri.toString(), purpose: purpose, authGeneration: generation, sha256: digest,
        classify: _classify, cancelled: () => _closed || cancel?.isCompleted == true || generation != _distributionGeneration,
        fetch: (candidate, remaining) {
          check();
          // [人工决策-2026-12-24 17:20:00] 与图标共用无凭据、公网 HTTPS 逐跳检查，支持发行页跳转到 CDN。
          return _http.extensionFile(candidate, limit, cancel?.future ?? _stop.future, automatic: automatic, timeout: remaining);
        },
        verify: (bytes) {
          check();
          return verify(bytes, check);
        },
      );
    } on FormatException {
      throw _invalid;
    } finally {
      if (_manual?.$2 == cancel) _manual = null;
    }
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

  void _checkResources(PluginHubDistribution distribution, MangaExtensionCatalog catalog) {
    if (!distribution.isOfficial) return;
    for (final item in catalog.plugins) {
      distribution.validateResource(item.url.toString(), PluginHubPurpose.package, sha256: item.sha256);
      if (item.iconUrl case final url?) {
        distribution.validateResource(url.toString(), PluginHubPurpose.icon, sha256: item.iconSha256);
      }
    }
  }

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
    Uint8List? envelope, bool replay = false,
  }) async {
    final bytes = envelope ?? await _packages.readCatalog(repo.id);
    if (bytes == null) throw _invalid;
    final distribution = _distribution(repo);
    MangaRepoSigningKey? signer = repo.signingKey;
    final catalog = await _verify(bytes, pinnedKey: signer, onVerified: (key) => signer = key);
    _checkResources(distribution, catalog);
    if (signer != null) onVerified?.call(signer!);
    if (catalog.version != repo.version || !replay && catalog.version < distribution.minimumVersion ||
        !await _gate(() => _db.acceptPluginCatalog(repo, distribution.signatureDomain, signer, catalog, bytes,
            cached: true, replay: replay))) {
      throw _changed;
    }
    if (!replay) _checkExpiry(catalog);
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
        final distribution = _distribution(repo);
        for (final item in catalog.current.values) {
          if (item.supportsAppBuild(_appBuild)) compatiblePluginIds.add(item.id);
          _iconGrants[item] = (scope: scope, expiresAt: catalog.expiresAt, distribution: distribution);
        }
        repos.add(
          MangaExtensionRepoSummary(
            id: repo.id,
            url: repo.url,
            repoIdentityKey: repo.repoIdentityKey,
            batchEligible: _batchChecked.contains(repo.id),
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
  Uri _repoAddress(Uri uri) => uri.path.isEmpty ? uri.replace(path: '/') : uri;

  MangaExtensionRepoSummary? _existingRepo(List<MangaExtensionRepoSummary> repos, Uri url) {
    final target = _repoAddress(url);
    return repos.where((r) => _repoAddress(r.url) == target).firstOrNull;
  }

  @override
  Future<MangaExtensionRepoPreview> inspectExtensionRepo(Uri url, {String? expectedFingerprint}) async {
    String? expected;
    if (expectedFingerprint != null && expectedFingerprint.trim().isNotEmpty) {
      expected = MangaRepoSigningKey.normalizeFingerprint(expectedFingerprint);
      if (expected == null) throw MangaRepoErrors.invalidFingerprint;
    }
    final id = sha256.convert(utf8.encode(url.toString())).toString();
    final distribution = _distribution(MangaExtensionRepoSummary(id: id, url: url), preview: true);
    return _fetch(distribution, PluginHubPurpose.catalog, url, 2 << 20, (bytes, check) async {
      final (verified, catalog) = await _readEnvelope(bytes, (envelope) async {
        final verified = await _verifier!.inspect(envelope);
        return (verified, MangaExtensionCatalog.decode(verified.payload));
      });
      if (expected != null && verified.signer.fingerprint != expected ||
          distribution.isOfficial && (verified.signer.keyId != kOfficialPluginHubKeyId ||
            verified.signer.fingerprint != kOfficialPluginHubPinnedKeyHex)) {
        throw MangaRepoErrors.fingerprintMismatch;
      }
      // [人工决策-2026-12-24 17:20:00] 同一地址和签名绑定直接刷新。授权被移除时不能据预览重新建仓。
      final stored = await commitPluginHubLocally(() => _changeExtension(() => _gate(_db.pluginRepos)));
      final existing = _existingRepo(stored, url);
      final signer = verified.official ? null : verified.signer;
      final repo = existing != null && existing.signingKey == signer ? existing :
          MangaExtensionRepoSummary(id: id, url: url, signingKey: signer);
      _checkResources(distribution, catalog);
      await _checkCatalog(repo, distribution, verified.signer, catalog, bytes);
      _checkExpiry(catalog);
      check();
      final preview = MangaExtensionRepoPreview(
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
      final address = _repoAddress(url);
      _catalogPreviews.remove(address);
      if (_catalogPreviews.length >= mangaRepositoryLimit) _catalogPreviews.remove(_catalogPreviews.keys.first);
      _catalogPreviews[address] = (preview: preview, envelopeSha256: sha256.convert(bytes).toString(),
          generation: _distributionGeneration);
      return preview;
    });
  }

  // [人工决策-2026-12-20 18:09:20] 不预置第三方仓库。首次检查只展示签名者，确认后按地址固定公钥，换钥须移除后重加。
  @override
  Future<void> addExtensionRepo(
    Uri url, {
    required bool consent,
    MangaRepoSigningKey? pinnedKey,
    MangaExtensionRepoPreview? preview,
  }) => _changeExtension(() async {
    if (!consent) throw _restricted;
    final repos = await _gate(_db.pluginRepos);
    final existing = _existingRepo(repos, url);
    if (existing != null && existing.signingKey != pinnedKey) throw MangaRepoErrors.keyConflict;
    if (existing == null && repos.length >= mangaRepositoryLimit) throw _restricted;
    final address = _repoAddress(url);
    final proof = _catalogPreviews[address];
    if (preview != null && !identical(preview, proof?.preview)) throw _changed;
    if (proof != null) {
      _checkAccess(proof.generation);
      if (proof.preview.trustedRepoId != existing?.id) throw _changed;
      if ((proof.preview.official ? null : proof.preview.signingKey) != pinnedKey) {
        throw MangaRepoErrors.fingerprintMismatch;
      }
    }
    final repo = existing ?? MangaExtensionRepoSummary(
      id: sha256.convert(utf8.encode(url.toString())).toString(), url: url, signingKey: pinnedKey,
    );
    await _refresh(repo, expectedPreview: proof);
    if (proof == _catalogPreviews[address]) _catalogPreviews.remove(address);
  });

  @override
  Future<void> removeExtensionRepo(String repoId) async {
    if (!_removing.add(repoId)) throw _changed;
    try {
      if (_manual case (final id, final stop) when id == repoId && !stop.isCompleted) stop.complete();
      for (final probe in _probingRepos.entries) {
        if (probe.value == repoId && !probe.key.isCompleted) probe.key.complete();
      }
      _checkingRepos.remove(repoId)?.complete();
      _invalidateIcons(repoId);
      await _changeExtension(() async {
        final repo = await _repo(repoId);
        _catalogPreviews.remove(_repoAddress(repo.url));
        _checkingRepos.remove(repoId)?.complete();
        _invalidateIcons(repoId);
        await _packages.removeCatalog(repo.id);
        await _gate(() => _db.removePluginRepo(repo.id), write: true);
        _batchChecked.remove(repo.id);
      });
    } finally {
      _removing.remove(repoId);
    }
  }

  @override
  Future<void> refreshExtensionRepo(String repoId) => _changeExtension(() async => _refresh(await _repo(repoId)));

  @override
  Future<void> probeCatalog(String repoId, EndpointHubMirrorId mirror, Future<void> cancel) async {
    final generation = _distributionGeneration;
    final (repo, scope) = await _changeExtension(() async {
      final repo = await _repo(repoId);
      if (!_iconScopes.containsKey(repoId)) await _catalog(repo);
      return (repo, _iconScopes.putIfAbsent(repoId, Object.new));
    });
    final distribution = _distribution(repo);
    await distribution.probeCatalog(mirror, cancel, authGeneration: generation, classify: _classify,
      request: (uri, timeout, signal, progress) async {
        final stop = Completer<void>();
        _probingRepos[stop] = repoId;
        _Binding._forward(signal, WeakReference(stop));
        _Binding._forward(_stop.future, WeakReference(stop));
        void check() {
          if (stop.isCompleted || _removing.contains(repoId) || scope != _iconScopes[repoId]) throw _cancelled;
          _checkAccess(generation);
        }
        try {
          check();
          final bytes = await _http.extensionFile(uri, 2 << 20, stop.future, timeout: timeout, progress: progress);
          check();
          final catalog = await _verify(bytes, pinnedKey: repo.signingKey);
          check();
          _checkResources(distribution, catalog);
          await _checkCatalog(repo, distribution, repo.signingKey, catalog, bytes);
          _checkExpiry(catalog);
          check();
        } catch (_) {
          check();
          rethrow;
        } finally {
          _probingRepos.remove(stop);
        }
      },
    );
  }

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
      _batchChecked.retainAll(all.map((repo) => repo.id));
      if (automatic && all.isNotEmpty) {
        final installed = {for (final source in await _db.pluginSources()) source.repoIdentityKey};
        all.removeWhere((repo) => !installed.contains(_repoIdentity(repo)));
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
          _batchChecked.remove(repo.id);
          failed++;
          continue;
        }
        try {
          // 网络等待不占扩展写锁。取回后复核仓库仍在、签名绑定未变，避免重新写回已移除的仓库。
          await _refresh(repo, automatic: automatic, cancel: cancel, onChange: () => changed = true);
        } catch (error, stack) {
          if (_closed) return;
          _batchChecked.remove(repo.id);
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

  Future<void> _checkCatalog(MangaExtensionRepoSummary repo, PluginHubDistribution distribution,
      MangaRepoSigningKey? signer, MangaExtensionCatalog catalog, Uint8List bytes) async {
    if (catalog.version < distribution.minimumVersion ||
        !await _gate(() => _db.acceptPluginCatalog(repo, distribution.signatureDomain, signer, catalog, bytes))) {
      throw const PluginHubRollback(_changed);
    }
  }

  Future<void> _refresh(MangaExtensionRepoSummary repo, {
    bool automatic = false, Completer<void>? cancel, void Function()? onChange,
    _CatalogPreview? expectedPreview,
  }) async {
    _batchChecked.remove(repo.id);
    final distribution = _distribution(repo);
    await _fetch(distribution, PluginHubPurpose.catalog, repo.url, 2 << 20, (bytes, check) async {
      MangaRepoSigningKey? signer = repo.signingKey;
      final catalog = await _verify(bytes, pinnedKey: signer, onVerified: (key) => signer = key);
      _checkResources(distribution, catalog);
      if (expectedPreview != null) {
        final preview = expectedPreview.preview;
        if (signer != preview.signingKey) throw MangaRepoErrors.fingerprintMismatch;
        if (catalog.version < preview.version) throw const PluginHubRollback(_changed);
        if (catalog.version == preview.version && sha256.convert(bytes).toString() != expectedPreview.envelopeSha256) {
          throw _changed;
        }
      }
      void beforeCommit() {
        check();
        _checkExpiry(catalog);
        if (expectedPreview != null && _catalogPreviews[_repoAddress(repo.url)] != expectedPreview) throw _changed;
      }
      Future<void> apply() async {
        check();
        final current = cancel == null ? repo : await _repo(repo.id);
        if (current.url != repo.url || current.signingKey != repo.signingKey) throw _changed;
        await _checkCatalog(current, distribution, signer, catalog, bytes);
        beforeCommit();
        return commitPluginHubLocally(() async {
          if (current.version == catalog.version) {
            try {
              final cached = await _packages.readCatalog(repo.id);
              if (cached != null && sha256.convert(bytes) == sha256.convert(cached) &&
                  await _gate(() => _db.hasPluginDigest(repo.id))) {
                return;
              }
            } on FormatException {
              // 损坏缓存可由同一可信摘要恢复。
            }
          }
          final next = MangaExtensionRepoSummary(
            id: repo.id, url: repo.url, name: catalog.name ?? repo.name, signingKey: repo.signingKey,
            version: catalog.version, expiresAt: catalog.expiresAt,
          );
          check();
          final withdrawn = {for (final plugin in catalog.plugins) if (plugin.withdrawn) plugin.id};
          if (withdrawn.isNotEmpty) {
            final rows = await _gate(_db.pluginSources);
            final identity = _repoIdentity(repo);
            _withdrawing.addAll(rows.where((r) => r.repoIdentityKey == identity && withdrawn.contains(r.pluginId)).map((r) => r.instanceId));
          }
          _pendingCommit = true;
          try {
            await _gate(() async {
              final bool committed;
              try {
                committed = await _db.acceptPluginCatalog(next, distribution.signatureDomain, signer, catalog, bytes,
                    commit: true, authorized: beforeCommit);
              } catch (_) {
                // 可能仅丢失事务回执。在同一把锁内核对待办，结果未知也要先截住排队发布的任务。
                var pending = true;
                try {
                  pending = await _db.hasPendingCatalog(next.id);
                } finally {
                  if (pending) _interruptWithdrawals(catalog);
                }
                rethrow;
              }
              if (!committed) throw const PluginHubRollback(_changed);
              _interruptWithdrawals(catalog);
            }, write: true);
          } catch (_) {
            // 事务回执丢失时核对待办，不能放行可能已撤回的脚本。
            await _recoverCatalog();
            rethrow;
          }
          onChange?.call();
          await _finishCatalog(next, bytes, catalog);
        });
      }
      if (cancel == null) return apply();
      // 批量检查时到提交才取写锁。仓库被移除或授权换代后，迟到结果不能恢复信任。
      await _changeExtension(apply, distributing: true);
    }, automatic: automatic, cancel: cancel, repoId: repo.id);
    _batchChecked.add(repo.id);
  }

  Future<void> _recoverCatalog() async {
    await _gate(_finishRegistration, write: true);
    final pending = await _gate(_db.pendingPluginCatalog);
    if (pending != null) {
      final repo = await _repo(pending.id);
      final bytes = base64Decode(pending.envelope);
      final catalog = await _catalog(repo, envelope: bytes, replay: true);
      _interruptWithdrawals(catalog);
      await _finishCatalog(repo, bytes, catalog);
    }
    _withdrawing.clear();
    _pendingCommit = false;
  }

  Future<void> _seedLegacyCatalogs() async {
    final legacy = await _gate(_db.unboundPluginRepos);
    if (legacy.isEmpty) return;
    final rows = await _gate(_db.pluginSources);
    for (final repo in await _gate(_db.pluginRepos)) {
      if (!legacy.contains(repo.id)) continue;
      MangaRepoSigningKey? signer = repo.signingKey;
      Uint8List? envelope;
      MangaExtensionCatalog? catalog;
      try {
        final bytes = await _packages.readCatalog(repo.id);
        if (bytes != null && _verifier != null) {
          final verified = await _verify(bytes, pinnedKey: signer, onVerified: (key) => signer = key);
          _checkResources(_distribution(repo), verified);
          if (verified.version == repo.version) {
            catalog = verified;
            envelope = bytes;
          }
        }
      } catch (error, stack) {
        campusLog('[Manga] action=seed_catalog errorType=${error.runtimeType}\n$stack');
      }
      // v12 移除仓库并换钥后，旧安装仍携带同一地址的编号。只有重验后的目录能证明当前安装归属。
      final packages = <({String id, MangaPluginVersion version, String digest, bool withdrawn})>[];
      if (catalog != null && signer != null) {
        final repoIds = {repo.id};
        if (repo.url.path.isEmpty || repo.url.path == '/') {
          final alias = repo.url.replace(path: repo.url.path.isEmpty ? '/' : '');
          repoIds.add(sha256.convert(utf8.encode(alias.toString())).toString());
        }
        final signed = {for (final item in catalog.plugins) (item.id, item.version, item.sha256)};
        final seen = <String>{};
        for (final row in rows) {
          if (row.repoIdentityKey != null || !repoIds.contains(row.repoId) || !seen.add(row.pluginId)) continue;
          final state = await _inspect(row.pluginId, rows);
          if (state == null) continue;
          final current = state.current;
          if (!signed.contains((row.pluginId, current.manifest.version, current.sha256))) continue;
          packages.add((id: row.pluginId, version: current.manifest.version, digest: current.sha256, withdrawn: state.revoked));
        }
      }
      // 无法验签或版本不匹配只保留旧下限。不得根据普通缓存单独建立信任。
      final domain = _distribution(repo).signatureDomain;
      _pendingCommit = true;
      if (!await _gate(() => _db.acceptPluginCatalog(repo, domain, signer, catalog, envelope, commit: true, legacy: packages),
          write: true)) {
        throw _changed;
      }
      if (catalog != null) await _finishCatalog(repo, envelope!, catalog);
      _pendingCommit = false;
    }
  }

  // 下载也经 _binding 取连接器。使用正在运行的版本判定，撤回旧槽不打断当前版本。
  // 整批同步失效后才能让出存储锁，等待阅读、下载收尾必须在锁外。
  void _interruptWithdrawals(MangaExtensionCatalog catalog) {
    final active = <String>{};
    for (final id in _withdrawing) {
      final binding = _bindings[id];
      if (binding?.connector case final _ScriptConnector script) {
        final manifest = script.package.manifest;
        if (!catalog.withdrawn(manifest.id, manifest.version)) continue;
        binding!.revoke();
        active.add(id);
      }
    }
    if (active.isNotEmpty) _queue.interruptServers(active);
  }

  Future<void> _finishCatalog(MangaExtensionRepoSummary repo, Uint8List bytes, MangaExtensionCatalog catalog) async {
    // 曾经撤销的槽位即使后续目录不再列出也不会恢复。
    var rows = await _gate(_db.pluginSources);
    if (await _retireLegacyBuiltin(rows)) rows = await _gate(_db.pluginSources);
    final failures = <AsyncError>[];
    final identity = _repoIdentity(repo);
    for (final id in rows.where((s) => s.repoIdentityKey == identity && s.pluginId != _retiredBuiltinId).map((s) => s.pluginId).toSet()) {
      try {
        final old = await _inspect(id, rows);
        if (old == null) continue;
        bool withdrawn(MangaPluginPackage? p) => p != null && catalog.withdrawn(id, p.manifest.version);
        final revoked = old.revoked || withdrawn(old.current);
        // 上次可能已写 revoked，却在清理会话时中断。重放仍需逐源清理。
        if (withdrawn(old.current) || withdrawn(old.previous) || withdrawn(old.pending)) {
          await _persist(old, (
            repoId: repo.id,
            current: old.current,
            enabled: old.enabled && !revoked,
            revoked: revoked,
            previous: withdrawn(old.previous) ? null : old.previous,
            pending: withdrawn(old.pending) ? null : old.pending,
          ));
        } else if (catalog.plugins.any((item) => item.id == id && item.withdrawn)) {
          // 上次可能已清除撤回槽的数据库摘要，却未能删除包文件或图标。
          if (old.previous == null) await _packages.remove(id, slot: 'previous');
          if (old.pending == null) await _packages.remove(id, slot: 'pending');
        }
      } catch (error, stack) {
        // 每包独立收尾。保留整份已验签待办，下次开库幂等重放。
        failures.add(AsyncError(error, stack));
      }
    }
    _ExtensionCleanupFailure.check(failures, 'withdrawExtension');
    _invalidateIcons(repo.id);
    await _packages.writeCatalog(repo.id, bytes);
    await _gate(() => _db.raw.delete('manga_plugin_journal', where: 'op_id=?', whereArgs: [repo.id]), write: true);
    _withdrawing.clear();
    _pendingCommit = false;
  }

  MangaPluginPackage _checked(Uint8List bytes, String id, {bool metadataOnly = false, bool verifiedPluginHub = false}) {
    final package = parseMangaPluginPackage(bytes, verifiedPluginHub: verifiedPluginHub);
    final manifest = package.manifest;
    // 解析包时已校验 API 版本和许可声明。
    if (manifest.id != id || !metadataOnly && manifest.minAppBuild > _appBuild) throw _restricted;
    return package;
  }

  // 仅安装事务登记的当前包可使用仓库身份。先核对实际字节和安装摘要，同 ID 的其他仓库不能复用资格。
  Future<MangaPluginPackage?> _read(String id, String slot, String? digest,
      {bool metadataOnly = false, bool verifiedPluginHub = false}) async {
    if (digest == null) return null;
    final bytes = await _packages.read(id, slot: slot);
    if (bytes == null || sha256.convert(bytes).toString() != digest) {
      // 两次文件替换之间中断时，数据库仍指向旧版。
      if (slot == 'current') {
        return _read(id, 'previous', digest, metadataOnly: metadataOnly, verifiedPluginHub: verifiedPluginHub);
      }
      return null;
    }
    // 同包提供多个源时复用已核对的脚本和字节，不按图源复制整个压缩包。
    for (final binding in _bindings.values) {
      if (binding.connector case _ScriptConnector(:final package)
          when package.sha256 == digest && package.manifest.id == id &&
              package.manifest.verifiedPluginHub == verifiedPluginHub) {
        return package;
      }
    }
    return _checked(bytes, id, metadataOnly: metadataOnly, verifiedPluginHub: verifiedPluginHub);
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
      // 期间旧源已被 _summaries/_load/_source/_finishCatalog 严格屏蔽，不可见亦不可运行。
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

  Future<_Installation?> _load(String id, {
    List<MangaSavedPluginSource>? rows,
    MangaInstalledPluginSummary? reviewed,
  }) async {
    if (id == _retiredBuiltinId) {
      await _retireLegacyBuiltin(rows);
      return null;
    }
    return _gate(() async {
      final row = (rows ?? await _db.pluginSources()).where((s) => s.pluginId == id).firstOrNull;
      if (row == null) return null;
      // 权限差基于当前包和目标包，回退还会舍弃待审槽。三个槽必须仍属本次确认。
      if (reviewed != null && (_reviewGrants[reviewed] != _distributionGeneration ||
          row.repoIdentityKey != reviewed.repoIdentityKey || row.enabled != reviewed.enabled ||
          row.sha256 != reviewed.sha256 || row.previousSha256 != reviewed.previousSha256 ||
          row.pendingSha256 != reviewed.pendingSha256 || row.revoked != reviewed.revoked)) {
        throw _changed;
      }
      // 后台开库可能没有构建号。列举、迁移与撤回只验包身份，不能把构建不兼容当作损坏。
      Future<MangaPluginPackage?> read(String slot, String? digest) => _read(id, slot, digest,
          metadataOnly: rows != null, verifiedPluginHub: slot == 'current' && _fromPluginHub(row));
      return (
        current: await read('current', row.sha256) ?? (throw _invalid),
        previous: await read('previous', row.previousSha256),
        pending: await read('pending', row.pendingSha256),
        enabled: row.enabled,
        revoked: row.revoked,
        repoId: row.repoId,
      );
    });
  }

  // 损坏包必须停止运行，但不能阻断其余图源的搜索和撤回。保留卸载入口。
  Future<_Installation?> _inspect(String id, List<MangaSavedPluginSource> rows) async {
    try {
      return await _load(id, rows: rows);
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
    final identities = {for (final row in rows) row.pluginId: row.repoIdentityKey};
    final activeRepos = rows.any((row) => row.pendingSha256 != null)
        ? {for (final repo in await _gate(_db.pluginRepos)) repo.id: repo.repoIdentityKey}
        : const <String, String?>{};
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
      final identity = identities[id];
      final repoId = identity == null ? null : state.repoId;
      final pending = identity != null && activeRepos[repoId] == identity ? state.pending?.manifest : null;
      result.add(
        MangaInstalledPluginSummary(
          manifest: current,
          iconPath: await _packages.iconPath(state.current) ??
              await _packages.iconPath(state.current, slot: 'previous'),
          pendingIconPath: pending == null ? null : await _packages.iconPath(state.pending!, slot: 'pending'),
          repoId: repoId,
          repoIdentityKey: identity,
          sha256: state.current.sha256,
          previousSha256: state.previous?.sha256,
          pendingSha256: state.pending?.sha256,
          enabled: state.enabled && current.minAppBuild <= _appBuild,
          revoked: state.revoked,
          previousVersion: state.previous?.manifest.version,
          previousManifest: state.previous?.manifest,
          previousCompatible: state.previous == null ||
              state.previous!.manifest.apiVersion == 1 && state.previous!.manifest.minAppBuild <= _appBuild,
          pendingUpgrade: pending,
          pendingVersion: state.pending?.manifest.version,
          pendingExpandedScope: pending?.scope.difference(current.scope),
        ),
      );
      _reviewGrants[result.last] = _distributionGeneration;
    }
    return result;
  }

  Future<void> _invalidate(Set<String> ids, Future<void> Function() change, {bool commitFirst = false}) async {
    final detached = <String, _Binding>{};
    void detach() {
      _revoking.addAll(ids);
      for (final id in ids) {
        _invalidateSourceCovers(id);
        if (_bindings.remove(id) case final binding?) {
          detached[id] = binding;
          binding.revoke();
        }
      }
    }

    try {
      if (commitFirst) {
        // 收紧分级落库后才可打断任务。锁内同步摘除整批旧连接，锁外逐项收尾。
        await _gate(() async {
          await change();
          detach();
          if (ids.isNotEmpty) _queue.interruptServers(ids);
        }, write: true);
      } else {
        detach();
      }
      final failures = <AsyncError>[];
      for (final id in ids) {
        try {
          await detached[id]?.close();
        } catch (error, stack) {
          failures.add(AsyncError(error, stack));
        }
        try {
          if (_pendingCommit) {
            await _queue.cancelServerPersisted(id);
          } else {
            await _queue.cancelServer(id);
          }
        } catch (error, stack) {
          failures.add(AsyncError(error, stack));
        }
      }
      _ExtensionCleanupFailure.check(failures, 'invalidateSource');
      if (!commitFirst) await _gate(change, write: true);
    } finally {
      _revoking.removeAll(ids);
    }
  }

  MangaPluginRegistration _registration(_Installation? old, _Installation next, bool pending) {
    final plain = <String>{}, secret = <String>{};
    if (!pending && old != null) {
      final sources = {for (final source in next.current.manifest.sources) source.instanceId: source};
      for (final source in old.current.manifest.sources) {
        final id = source.instanceId;
        final retained = sources[id];
        if (retained == null) {
          // 已移除源的普通偏好由注册事务删除，安全库还需要清除会话。
          secret.add(id);
          continue;
        }
        for (final field in source.preferences) {
          if (!retained.preferences.any((f) => f.id == field.id && f.sensitive == field.sensitive)) {
            (field.sensitive ? secret : plain).add(id);
          }
        }
      }
    }
    return (pending: pending, plain: plain, secret: secret);
  }

  // 调用方持有存储锁。提交后只按数据库登记的摘要整理文件，清理失败可从任一步幂等续做。
  Future<void> _finishRegistration() async {
    final op = await _db.pendingPluginRegistration();
    if (op != null) {
      final (:row, :cleanup) = op;
      final id = row.pluginId;
      final digest = cleanup.pending ? row.pendingSha256! : row.sha256;
      final bytes = await _packages.stagedRegistration();
      if (sha256.convert(bytes).toString() != digest) throw _invalid;
      final package = _checked(bytes, id, metadataOnly: true);
      if (cleanup.pending) {
        await _packages.writePackage(package, slot: 'pending');
      } else {
        // 完成上版归档才覆盖当前槽，崩溃重放时上版可能已经归档。
        if (row.previousSha256 case final previous?) {
          final backup = await _read(id, 'current', previous, metadataOnly: true) ?? (throw _invalid);
          await _packages.writePackage(backup, slot: 'previous');
        }
        await _packages.writePackage(package);
        final sources = {for (final source in package.manifest.sources) source.instanceId: source};
        if (!row.enabled || row.revoked) await _clearDisabledSessions(package.manifest);
        for (final secret in [true, false]) {
          for (final key in secret ? cleanup.secret : cleanup.plain) {
            // 升降版都不在两种存储之间搬运值。字段被删除或改变敏感标识时清理旧值。
            final keep = {
              for (final field in sources[key]?.preferences ?? const <MangaPluginPreferenceDef>[])
                if (field.sensitive == secret) field.id,
            };
            if (secret && keep.isEmpty) {
              await _preferences.remove(key);
            } else {
              final values = secret ? await _preferences.read(key) : await _db.pluginPreferences(key);
              values.removeWhere((name, _) => !keep.contains(name));
              await (secret ? _preferences.save(key, values) : _db.savePluginPreferences(key, values));
            }
          }
        }
        if (row.previousSha256 == null) await _packages.remove(id, slot: 'previous');
        if (row.pendingSha256 == null) await _packages.remove(id, slot: 'pending');
      }
      await _db.finishPluginRegistration();
    }
    _registering.clear();
    await _packages.discardRegistration();
  }

  Future<void> _clearDisabledSessions(MangaPluginManifest manifest) async {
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

  Future<void> _persist(_Installation? old, _Installation next, {void Function()? authorized}) async {
    final manifest = next.current.manifest;
    final id = manifest.id;
    final replaced = next.current.sha256 != old?.current.sha256;
    final staging = next.pending != null && next.pending?.sha256 != old?.pending?.sha256;
    final registration = replaced || staging ? _registration(old, next, staging) : null;
    if (registration != null) {
      authorized?.call();
      // 注册之前不碰在用、上版和待审槽，撤权时旧包和两类偏好都保持原样。
      await _packages.stageRegistration(staging ? next.pending! : next.current);
    }
    final invalidate = replaced || old?.enabled != next.enabled || old?.revoked != next.revoked || next.revoked;
    final ids = {
      if (invalidate) ...[
        for (final source in old?.current.manifest.sources ?? const <MangaPluginSourceDef>[]) source.instanceId,
        for (final source in manifest.sources) source.instanceId,
      ],
    };
    await _invalidate(
      ids,
      () async {
        if (registration != null) {
          // 丢失提交回执时，先保留暂存与运行门禁，恢复入口会核对事务结果。
          _pendingCommit = true;
          _registering.addAll(ids);
        }
        try {
          authorized?.call();
          await _db.savePluginSources(
            manifest,
            repoId: next.repoId,
            enabled: next.enabled,
            revoked: next.revoked,
            sha256: next.current.sha256,
            previousSha256: next.previous?.sha256,
            pendingSha256: next.pending?.sha256,
            authorized: authorized,
            registration: registration,
          );
        } catch (_) {
          // 撤权回滚后立即恢复旧包可用性，若提交回执丢失，则按权威待办完成收尾。
          if (registration != null) {
            await _finishRegistration();
            _pendingCommit = false;
          }
          rethrow;
        }
        if (registration != null) {
          await _finishRegistration();
          _pendingCommit = false;
          return;
        }
        if (!next.enabled || next.revoked) await _clearDisabledSessions(manifest);
        if (next.previous == null && (_pendingCommit || old?.previous != null)) {
          await _packages.remove(id, slot: 'previous');
        }
        if (next.pending == null && (_pendingCommit || old?.pending != null)) {
          await _packages.remove(id, slot: 'pending');
        }
      },
    );
  }

  @override
  Future<void> installPlugin(String repoId, String pluginId, {MangaPluginVersion? expectedVersion}) =>
      _install(repoId, pluginId, expectedVersion);

  @override
  Future<void> installCatalogPlugin(String repoId, MangaCatalogPlugin plugin, {bool batch = false}) =>
      _install(repoId, plugin.id, plugin.version, offer: plugin, batch: batch);

  Future<void> _install(String repoId, String pluginId, MangaPluginVersion? expectedVersion,
      {MangaCatalogPlugin? offer, bool batch = false}) =>
      _changeExtension(() async {
        if (pluginId.startsWith(_reservedBuiltinPrefix)) throw _restricted;
        if (batch && (_checkingRepos.isNotEmpty || !_batchChecked.contains(repoId))) throw _changed;
        if (offer != null) {
          final grant = _iconGrants[offer];
          if (grant == null || grant.scope != _iconScopes[repoId]) throw _changed;
        }
        final repo = await _repo(repoId);
        final catalog = await _catalog(repo);
        final offered = catalog.current[pluginId];
        if (offered == null || !offered.supportsAppBuild(_appBuild) || catalog.withdrawn(pluginId, offered.version)) {
          throw _restricted;
        }
        if (expectedVersion != null && expectedVersion != offered.version) throw _changed;
        if (offer != null && offer.sha256 != offered.sha256) throw _changed;
        final old = await _load(pluginId);
        if (batch && (old == null || old.revoked || old.pending?.sha256 == offered.sha256)) throw _changed;
        if (old != null && (offered.version.compareTo(old.current.manifest.version) <= 0 ||
            !await _gate(() => _db.pluginBelongsToRepo(pluginId, repoId)))) {
          throw _changed;
        }
        final generation = _distributionGeneration;
        final next = await _fetch(_distribution(repo), PluginHubPurpose.package, offered.url, offered.size, (bytes, check) async {
          if (bytes.length != offered.size) throw _invalid;
          final package = _checked(bytes, pluginId);
          if (package.manifest.version != offered.version) throw _invalid;
          if (package.iconBytes != null && offered.iconSha256 != null &&
              sha256.convert(package.iconBytes!).toString() != offered.iconSha256) {
            throw _invalid;
          }
          await _packages.validateIcon(package);
          check();
          return package;
        }, digest: offered.sha256, repoId: repoId);
        void check() {
          if (_removing.contains(repoId)) throw _cancelled;
          _checkAccess(generation);
          _checkExpiry(catalog);
        }
        check();
        if (old != null && next.manifest.scope.difference(old.current.manifest.scope).isNotEmpty) {
          await _persist(old, (
            repoId: repoId,
            current: old.current,
            previous: old.previous,
            pending: next,
            enabled: old.enabled,
            revoked: old.revoked,
          ), authorized: check);
        } else {
          await _activate(old, next, repoId, authorized: check);
        }
      });

  Future<void> _activate(_Installation? old, MangaPluginPackage next, String repoId, {void Function()? authorized}) => _persist(old, (
    current: next,
    previous: old?.revoked == true ? old?.previous : old?.current,
    pending: null,
    repoId: repoId,
    // [人工决策-2026-12-24 17:20:00] 新安装立即启用，升级保留用户此前的停用选择。
    enabled: old?.enabled ?? true,
    revoked: false,
  ), authorized: authorized);

  @override
  Future<void> reviewPlugin(MangaInstalledPluginSummary installed, {required bool rollback}) => rollback
      ? _rollback(installed.id, installed)
      : _approve(installed.id, installed.pendingUpgrade?.version, installed);

  void _checkReview(String repoId, MangaInstalledPluginSummary? reviewed) {
    if (_closed || _removing.contains(repoId)) throw _cancelled;
    if (reviewed != null && _reviewGrants[reviewed] != _distributionGeneration) throw _changed;
  }

  @override
  Future<void> approvePluginUpgrade(String pluginId, {MangaPluginVersion? expectedVersion}) =>
      _approve(pluginId, expectedVersion, null);

  Future<void> _approve(String pluginId, MangaPluginVersion? expectedVersion, MangaInstalledPluginSummary? reviewed) =>
      _changeExtension(() async {
        final old = await _load(pluginId, reviewed: reviewed) ?? (throw _missing);
        final pending = old.pending ?? (throw _missing);
        if (reviewed != null && expectedVersion == null) throw _changed;
        if (expectedVersion != null && expectedVersion != pending.manifest.version) throw _changed;
        if (!await _gate(() => _db.pluginBelongsToRepo(pluginId, old.repoId))) throw _changed;
        final catalog = await _catalog(await _repo(old.repoId));
        final offered = catalog.current[pluginId];
        if (offered == null ||
            offered.version != pending.manifest.version ||
            offered.sha256 != pending.sha256 ||
            catalog.withdrawn(pluginId, pending.manifest.version)) {
          throw _changed;
        }
        if (!offered.supportsAppBuild(_appBuild)) throw _restricted;
        await _activate(old, pending, old.repoId, authorized: () {
          _checkReview(old.repoId, reviewed);
          _checkExpiry(catalog);
        });
      });

  @override
  Future<void> rollbackPlugin(String pluginId) => _rollback(pluginId, null);

  Future<void> _rollback(String pluginId, MangaInstalledPluginSummary? reviewed) => _changeExtension(() async {
    final old = await _load(pluginId, reviewed: reviewed) ?? (throw _missing);
    final previous = old.previous ?? (throw _restricted);
    if (reviewed != null && reviewed.previousManifest?.version != previous.manifest.version) throw _changed;
    if (reviewed != null && !reviewed.previousCompatible) throw _restricted;
    await _persist(old, (
      current: previous,
      previous: null,
      pending: null,
      repoId: old.repoId,
      enabled: old.enabled,
      revoked: false,
    ), authorized: () => _checkReview(old.repoId, reviewed));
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
    final row = (await _db.pluginSources(instanceId: id)).singleOrNull;
    if (row == null || row.pluginId == _retiredBuiltinId) throw _missing;
    if (_registering.contains(id) || _withdrawing.contains(id)) throw _restricted;
    if (row.revoked || running && !row.enabled) throw _restricted;
    final package = await _read(row.pluginId, 'current', row.sha256, verifiedPluginHub: _fromPluginHub(row)) ??
        (throw _invalid);
    final source = package.manifest.sources.where((s) => s.instanceId == id).firstOrNull ?? (throw _missing);
    if (running && source.rating.index > (await _db.updatePreferences()).maxContentRating.index) throw _restricted;
    return (package, source);
  }

  @override
  Future<Map<String, String>> sourcePreferences(String instanceId) => _gate(() async {
    final (_, source) = await _source(instanceId);
    return _values(source, includeSensitive: true);
  });

  Future<Map<String, String>> _values(MangaPluginSourceDef source, {
    required bool includeSensitive, Map<String, String>? stored,
  }) async {
    final instanceId = source.instanceId;
    final plain = stored ?? await _db.pluginPreferences(instanceId);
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

  Future<String?> _sessionGeneration(String id) async {
    if (_isJs(id)) return '';
    if (_revoking.contains(id)) return null;
    return (await _vault.read(id))?.cacheId;
  }

  @override
  Future<void> saveSourceSession(String sourceId, MangaChallengeSession session) => _gate(() async {
    _invalidateSourceCovers(sourceId);
    _renewSessionRoute(sourceId);
    final generation = await _sessionGeneration(sourceId) ?? (throw _missing);
    await _preferences.saveSession(sourceId, session, cacheId: generation);
  }, write: true);

  @override
  Future<void> clearSourceSession(String sourceId) => _gate(() async {
    _invalidateSourceCovers(sourceId);
    _renewSessionRoute(sourceId);
    await _preferences.clearSession(sourceId);
  }, write: true);

  @override
  Future<bool> hasSourceSession(String sourceId) => _gate(() async {
    final generation = await _sessionGeneration(sourceId);
    return generation != null && await _preferences.peekSession(sourceId, cacheId: generation) != null;
  });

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
    final routes = mangaSourceRouteChoices(package.manifest, source);
    if (secret.isEmpty && plain.isNotEmpty) {
      if (plain.keys.every((id) => routes.any((group) => group.prefId == id))) {
        await _gate(() => _saveRoutes(package, source, plain), write: true);
        return;
      }
    }
    await _invalidate({instanceId}, () async {
      if (secret.isNotEmpty) {
        final stored = await _preferences.read(instanceId);
        await _preferences.save(instanceId, {...stored, ...secret});
      }
      await _saveRoutes(package, source, plain, mixed: true);
    });
  });

  // 在工作区存储锁内更新。线路不改变授权，保留绑定和下载队列，已取到旧连接器的任务继续用原快照。
  Future<int> _saveRoutes(MangaPluginPackage package, MangaPluginSourceDef source, Map<String, String> changes,
      {void Function()? check, int? expectedRevision, bool mixed = false, bool reset = false}) async {
    final id = source.instanceId;
    final (:values, :revision) = await _db.pluginPreferenceSnapshot(id);
    if (expectedRevision != null && revision != expectedRevision) throw _changed;
    final routes = mangaSourceRouteChoices(package.manifest, source).where((group) =>
        changes.containsKey(group.prefId) && (!mixed || changes[group.prefId] != values[group.prefId]));
    check?.call();
    final updated = {...values, ...changes};
    if (reset) updated.removeWhere((key, _) => changes.containsKey(key));
    final committed = await _db.savePluginPreferences(id, updated,
        routeSelection: routes.isNotEmpty, check: check);
    final binding = _bindings[id];
    if (binding?.connector case final _ScriptConnector previous) {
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
      _configurations[next] = _configuration(previous);
      binding!.connector = next;
      if (routes.any((group) => group.isCover)) _invalidateSourceCovers(id);
    }
    final hub = _routeHub;
    for (final group in routes) {
      final pref = group.prefId;
      final option = group.options.firstWhere((item) => item.value == changes[pref]);
      hub.select(_routeKey(hub, package, id, group, option, binding?.connector), selectionRevision: committed,
          origin: reset ? EndpointSelectionOrigin.auto : check == null ? EndpointSelectionOrigin.manual : EndpointSelectionOrigin.autoSwitched,
          previousCandidateId: values[pref] ?? source.preferences.firstWhere((p) => p.id == pref).defaultValue);
    }
    return committed;
  }

  EndpointRouteKey _routeKey(EndpointRouteHub hub, MangaPluginPackage package, String id, MangaPluginRouteGroupDef group,
      MangaPluginRouteOptionDef option, MangaRemoteConnector? connector, {int? auth}) {
    final target = mangaRouteProtocol(group, option);
    return EndpointRouteKey(
      scope: EndpointScope.mangaSource, serviceId: id, workspaceId: _db.dbPath,
      workspaceGeneration: hub.workspaceGeneration(EndpointScope.mangaSource, _db.dbPath),
      operation: target.purpose, protocol: target.probeUri?.scheme ?? '', groupId: group.prefId, candidateId: option.value,
      packageRevision: package.sha256, configurationRevision: connector == null ? 0 : _configuration(connector),
      authGeneration: auth ?? _distributionGeneration, networkGeneration: hub.networkGeneration,
    );
  }

  Future<_Binding> _scriptBinding(String id) async {
    final (package, source) = await _source(id, running: true);
    final (:values, :revision) = await _db.pluginPreferenceSnapshot(id);
    final preferences = await _values(source, includeSensitive: false, stored: values);
    final script = _ScriptConnector(_executor, package, source, preferences, _filterCache);
    // 手选可能早于首次联网。绑定新连接器时恢复其选择，不重发提交事件。
    for (final key in _selectionKeys(script)) {
      _routeHub.restoreSelection(key, selectionRevision: revision,
          origin: values.containsKey(key.groupId) ? EndpointSelectionOrigin.manual : EndpointSelectionOrigin.auto);
    }
    return _Binding.script(script, package.manifest.network.firstOrNull?.origin.host ?? id);
  }

  Iterable<EndpointRouteKey> _selectionKeys(_ScriptConnector script, {int? auth}) sync* {
    final hub = _routeHub, id = script.source.instanceId;
    if (_closed || _revoking.contains(id) || _withdrawing.contains(id)) return;
    for (final group in script.routes) {
      final option = group.options.firstWhere((item) => item.value == script.preferences[group.prefId]);
      yield _routeKey(hub, script.package, id, group, option, script, auth: auth);
    }
  }

  // 会话改变后原测速、失败凭据和在途自动切换均失效。只保留已提交的选择。
  void _renewSessionRoute(String id, {int? auth}) {
    final connector = _bindings[id]?.connector;
    if (connector == null) return;
    final previous = {
      if (connector is _ScriptConnector)
        for (final key in _selectionKeys(connector, auth: auth)) key.groupId: _routeHub.snapshot(key),
    };
    // 配置和会话共用单调递增修订，切线保留它，清除或保存会话均换代。
    _configurations[connector] = ++_nextConfiguration;
    _routeHub.onBindingsChanged();
    if (connector is! _ScriptConnector) return;
    for (final key in _selectionKeys(connector)) {
      final stored = previous[key.groupId]!;
      _routeHub.restoreSelection(key, selectionRevision: stored.selectionRevision, origin: stored.selectionOrigin);
    }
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
  late final routes = mangaSourceRouteChoices(package.manifest, source);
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

  MangaRequest _request(MangaPurpose purpose, Future<void>? cancel, {Duration timeout = const Duration(seconds: 45)}) {
    if (_closed) throw _cancelled;
    return mangaLocalRequest(purpose, cancel: cancel, timeout: timeout);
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
    MangaRequest? catalogRequest,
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
    final request = catalogRequest ?? _request(purpose, cancel);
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
    final result = await _run(request, _catalogOperation(query, latest), {
      'query': query,
      'cursor': cursor,
      'filters': filters,
    });
    return decodeMangaScriptCatalog(manifest, result);
  }

  String _catalogOperation(String query, bool latest) =>
      _linkPrefix.hasMatch(query.trimLeft()) ? 'resolveLink' : query.isNotEmpty ? 'search' : latest ? 'latest' : 'popular';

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
    return executor.pages(_request(purpose, cancel), package, source, mangaKey, chapterKey, preferences: preferences);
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
      executor.image(request, package, source, page.uri, headers: page.headers, decrypt: page.decrypt, owner: page.owner);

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

  // 先用图源为目标图床给出的完整引用。旧目录没有该候选时，只能为无凭据地址推导同组图床。
  MangaRemoteCoverRef coverRoute(MangaRemoteCoverRef ref) {
    final uri = ref.uri;
    for (final group in routes) {
      if (!group.isCover || !group.options.any((o) => o.value == uri.host)) continue;
      final host = preferences[group.prefId];
      if (host == uri.host || host == null || !validMangaDnsHost(host)) return ref;
      final selected = ref.alternates.where((item) => item.uri.host == host).firstOrNull;
      if (selected != null) return selected;
      if (ref.headers.isNotEmpty || uri.scheme != 'https' || uri.hasQuery || uri.hasFragment || uri.hasPort) return ref;
      final next = uri.replace(host: host);
      if (package.manifest.network.any((rule) => rule.allows(next, 'GET', 'image'))) {
        return MangaRemoteCoverRef(uri: next, decrypt: ref.decrypt, verifiedPluginHubDigest: ref.verifiedPluginHubDigest);
      }
    }
    return ref;
  }

  // 封面声明已经给出最终地址，不调用仅针对章节页的 resolveImage。
  @override
  Future<Uint8List> cover(
    MangaRemoteCoverRef cover, {
    MangaPurpose purpose = MangaPurpose.browse,
    Future<void>? cancel,
    Duration timeout = MangaRemoteCoverRef.timeout,
  }) => executor.image(
    _request(purpose, cancel, timeout: timeout),
    package,
    source,
    cover.uri,
    headers: cover.headers,
    decrypt: cover.decrypt,
  );

  void revoke() {
    _closed = true;
  }

  @override
  Future<void> close() async {
    revoke();
    if (source.capabilities.contains(MangaPluginCapability.filters)) _filterCache.removeSource(source.instanceId);
  }
}
