part of 'edu_plugins.dart';

enum EduUpdatePending { consent, update }

class EduDistribution {
  EduDistribution({
    required this.storage,
    required this.source,
    required this.appBuild,
    required this.canRefresh,
    required this.canDownload,
    this.readStored,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;
  final EduPluginReader? readStored;
  final EduDistributionStorage storage;
  final EduDistributionSource source;
  final int appBuild;
  final bool Function() canRefresh, canDownload;
  final DateTime Function() _now;
  late EduPlugins _owner;
  EduCatalogCopy? _copy;
  EduCatalog? get catalog => _copy?.catalog;
  String? _etag;
  DateTime? lastRefresh;
  DateTime? _retryAfter;
  String? refreshError;
  bool refreshing = false;
  static const failureCooldown = Duration(minutes: 15);
  final retained = <String, EduCatalogSchool>{};
  Future<void> retain(EduCatalogSchool school) async {
    await storage.retainSchool(school);
    retained[school.profile.id] = school;
  }

  final _versions = <String, EduSignedVersions>{};
  final _allowed = <String, EduPluginScope>{};
  final _candidates = <String, EduPluginNotice>{};
  final _abort = <String, Completer<void>>{};
  final _received = <String, int>{};
  List<EduCatalogPlugin> get discoverable => [
    for (final p in catalog?.current.values ?? const <EduCatalogPlugin>[])
      if (_owner.byId(p.id) == null) p,
  ];
  int? received(String id) => _received[id];
  void cancel(String id) {
    final abort = _abort[id];
    if (abort != null && !abort.isCompleted) abort.complete();
  }

  void dispose() {
    for (final id in _abort.keys) {
      cancel(id);
    }
  }

  void _notify() {
    if (!_owner._disposed) _owner._distributionChanged();
  }

  Future<void> _load(EduPlugins owner) async {
    _owner = owner;
    final local = await storage.catalog();
    for (final read in [() async => local.bytes, storage.snapshot]) {
      try {
        final bytes = await read();
        if (bytes == null) continue;
        final copy = await source.verify(bytes);
        if (copy.catalog.version > (catalog?.version ?? 0)) {
          _copy = copy;
          _etag = identical(bytes, local.bytes) ? local.etag : null;
          lastRefresh = identical(bytes, local.bytes) ? local.checkedAt : null;
        }
      } catch (error, stack) {
        campusLog(
          '[EduPlugins] action=load_catalog errorType=${error.runtimeType}\n$stack',
        );
      }
    }
    for (final versions in await storage.versions(readStored ?? owner.read)) {
      final id = versions.current.package.manifest.id;
      if (owner._installed.containsKey(id)) continue;
      final candidate = await storage.candidate(id);
      if (candidate != null &&
          candidate.digest == catalog?.current[id]?.sha256 &&
          candidate.digest != versions.current.package.digest) {
        _candidates[id] = candidate;
      }
      _versions[id] = versions;
      owner._installed[id] = versions.current;
    }
    for (final id in owner._installed.keys) {
      final consent = await storage.consent(id);
      if (consent != null) _allowed[id] = consent;
    }
  }

  Future<void> refresh({bool fromPage = false}) async {
    final now = _now().toUtc(), last = lastRefresh, retry = _retryAfter;
    if (refreshing ||
        !canRefresh() ||
        (!fromPage && retry != null && now.isBefore(retry)) ||
        last != null &&
            (fromPage
                ? now.difference(last) <= const Duration(hours: 1)
                : formatCampusDate(campusInstant(now)) ==
                      formatCampusDate(campusInstant(last)))) {
      return;
    }
    refreshing = true;
    refreshError = null;
    _notify();
    try {
      final result = await source.refresh(_etag);
      if (!canRefresh() || _owner._disposed) return;
      await _owner.mutationLock.synchronized(() async {
        final fetched = result.copy;
        if (fetched != null &&
            fetched.catalog.version < (catalog?.version ?? 0)) {
          throw const EduPluginInvalid('version', '目录版本低于本机');
        }
        final next =
            fetched != null && fetched.catalog.version > (catalog?.version ?? 0)
            ? fetched
            : _copy;
        if (next == null) throw const EduPluginInvalid('catalog', '本机没有可用目录');
        if (next != _copy) {
          for (final school in next.catalog.schools) {
            if (retained.containsKey(school.profile.id)) await retain(school);
          }
        }
        await storage.saveCatalog((
          bytes: next.envelope,
          etag: result.etag,
          checkedAt: now,
        ));
        _copy = next;
        _etag = result.etag;
        lastRefresh = now;
        _retryAfter = null;
        _candidates.removeWhere(
          (id, notice) => catalog?.current[id]?.sha256 != notice.digest,
        );
        _notify();
      });
      for (final id in _versions.keys.toList()) {
        if (!canRefresh() || _owner._disposed) break;
        if (_newVersion(id) != null && _candidates[id] == null) {
          final result = await _install(id, automatic: true);
          if (!result.ok) refreshError = result.error;
        }
      }
    } catch (error, stack) {
      _retryAfter = now.add(failureCooldown);
      if (error is EduPluginInvalid &&
          error.field == 'catalog' &&
          error.message.startsWith('目录服务器返回 ')) {
        campusLog('[EduPlugins] action=refresh state=unavailable detail=${error.message}');
        refreshError = error.message;
      } else {
        refreshError = _owner._error('refresh', error, stack).error;
      }
    } finally {
      refreshing = false;
      _notify();
    }
  }

  EduCatalogPlugin? _newVersion(String id) {
    final current = _versions[id]?.current.package.manifest.version,
        next = catalog?.current[id];
    return current != null &&
            next != null &&
            next.compatible(appBuild) &&
            next.version.compareTo(current) > 0
        ? next
        : null;
  }

  bool isAvailable(InstalledEduPlugin plugin) =>
      plugin.package.manifest.minAppBuild <= appBuild &&
      catalog?.withdrawn(
            plugin.package.manifest.id,
            plugin.package.manifest.version,
          ) !=
          true;
  bool consented(InstalledEduPlugin plugin) {
    final allowed = _allowed[plugin.package.manifest.id];
    return allowed != null &&
        EduPluginScope.of(plugin.package.manifest).difference(allowed).isEmpty;
  }

  EduPluginNotice _notice(EduPluginPackage package, bool reviewed) {
    final manifest = package.manifest, scope = EduPluginScope.of(manifest);
    return EduPluginNotice(
      manifest.id,
      package.digest,
      scope,
      scope.difference(_allowed[manifest.id] ?? const EduPluginScope({}, {})),
      [
        for (final maintainer in manifest.json['maintainers'] as List)
          maintainer['name'] as String,
      ],
      reviewed,
    );
  }

  EduPluginNotice? notice(String id) {
    if (_candidates[id] case final candidate?) return candidate;
    final installed = _owner.byId(id);
    return installed == null
        ? null
        : _notice(installed.package, !installed.unreviewed);
  }

  EduUpdatePending? pending(String id) {
    final next = _newVersion(id);
    if (next == null) return null;
    if (next.version.major !=
        _versions[id]!.current.package.manifest.version.major) {
      return EduUpdatePending.update;
    }
    return _candidates.containsKey(id) ? EduUpdatePending.consent : null;
  }

  Future<EduPluginAction> agree(String id, String digest) async {
    if (_candidates[id]?.digest == digest) {
      return _install(id, approved: digest);
    }
    return _owner.mutationLock.synchronized(() async {
      try {
        final item = _owner.byId(id);
        if (item == null ||
            item.package.digest != digest ||
            !_owner.isAvailable(item)) {
          return const EduPluginAction(error: '插件已变化，请重新查看');
        }
        final scope = EduPluginScope.of(item.package.manifest);
        await storage.saveConsent(id, scope);
        _allowed[id] = scope;
        _notify();
        return EduPluginAction(plugin: item);
      } catch (error, stack) {
        return _owner._error('consent', error, stack);
      }
    });
  }

  Future<EduPluginAction> install(String id) => _install(id);
  Future<EduPluginAction> _install(
    String id, {
    bool automatic = false,
    String? approved,
  }) async {
    final item = catalog?.current[id], old = _owner.byId(id);
    if (item == null) return const EduPluginAction(error: '目录中没有可安装的版本');
    if (!item.compatible(appBuild)) {
      return const EduPluginAction(error: '此版本与应用不兼容');
    }
    if (old?.unreviewed == true) {
      return const EduPluginAction(error: '已安装同名本机插件，请先卸载');
    }
    if (old == null && _versions.length >= eduSignedInstallLimit) {
      return const EduPluginAction(error: '签名插件已达到20个上限');
    }
    if (old != null &&
        item.version.compareTo(old.package.manifest.version) <= 0) {
      return const EduPluginAction(error: '没有更新的版本');
    }
    if (_abort.containsKey(id)) return const EduPluginAction(error: '正在下载这个插件');
    bool permitted() => canDownload() && (!automatic || canRefresh());
    if (!permitted()) return const EduPluginAction(error: '当前不允许下载');
    final abort = Completer<void>();
    _abort[id] = abort;
    _received[id] = 0;
    var lastReported = 0;
    final minStep = item.size > 0 ? (item.size ~/ 100).clamp(4096, 65536) : 16384;
    _notify();
    try {
      final bytes = await source.download(
        item,
        cancel: abort.future,
        progress: (n) {
          // 取消或超时后，底层仍可能送来进度；只接收当前这次下载的回调，且按百分之一或 64KB 节流避免每个 TCP 分片都刷界面。
          if (_owner._disposed ||
              abort.isCompleted ||
              !identical(_abort[id], abort)) {
            return;
          }
          _received[id] = n;
          if (n == 0 || n >= item.size || n - lastReported >= minStep) {
            lastReported = n;
            _notify();
          }
        },
      );
      if (bytes.length != item.size ||
          sha256.convert(bytes).toString() != item.sha256) {
        throw const EduPluginInvalid('包', '大小或哈希与目录不符');
      }
      final package = _owner.read(bytes);
      if (package.manifest.id != id ||
          package.manifest.version.compareTo(item.version) != 0) {
        throw const EduPluginInvalid('包', '清单与目录不符');
      }
      await _owner.checkPackage(package);
      return await _owner.mutationLock.synchronized(() async {
        if (abort.isCompleted || _owner._disposed || !permitted()) {
          return const EduPluginAction(error: '下载已取消');
        }
        if (catalog?.current[id]?.sha256 != item.sha256 ||
            _owner.byId(id) != old ||
            catalog?.current[id]?.version.toString() !=
                item.version.toString() ||
            catalog?.current[id]?.compatible(appBuild) != true ||
            (old == null && _versions.length >= eduSignedInstallLimit)) {
          return const EduPluginAction(error: '目录或安装状态已变化，请重试');
        }
        final notice = _notice(package, true);
        if (old != null &&
            (automatic &&
                    old.package.manifest.version.major != item.version.major ||
                !notice.added.isEmpty && approved != package.digest)) {
          // [人工决策-2026-12-03 21:45:17] 待办只保留候选权限与哈希。用户同意时重新下载，当前与上一版仍可回滚。
          await storage.saveCandidate(id, notice);
          _candidates[id] = notice;
          return const EduPluginAction();
        }
        if (approved != null) {
          final shown = _candidates[id];
          if (approved != package.digest ||
              shown == null ||
              shown.digest != approved ||
              !notice.scope.difference(shown.scope).isEmpty) {
            return const EduPluginAction(error: '插件已变化，请重新查看');
          }
          await storage.saveConsent(id, notice.scope);
          _allowed[id] = notice.scope;
        }
        final next = InstalledEduPlugin(
          package: package,
          installedAt: _now().toUtc(),
          source: EduPluginSource.catalog,
        );
        await _activate(EduSignedVersions(next, old));
        return EduPluginAction(plugin: next);
      });
    } catch (error, stack) {
      return _owner._error('download', error, stack);
    } finally {
      _received.remove(id);
      _abort.remove(id);
      _notify();
    }
  }

  Future<void> _activate(EduSignedVersions versions) async {
    final item = versions.current, id = item.package.manifest.id;
    await storage.saveVersions(versions);
    _versions[id] = versions;
    _owner._installed[id] = item;
    _candidates.remove(id);
    _notify();
  }

  bool canRollback(String id) {
    final previous = _versions[id]?.previous;
    return previous != null && isAvailable(previous);
  }

  // 界面写「回滚到 x.y.z」用；没有上一版为空。
  EduPluginVersion? previousVersion(String id) =>
      _versions[id]?.previous?.package.manifest.version;

  Future<EduPluginAction> rollback(String id) =>
      _owner.mutationLock.synchronized(() async {
        try {
          if (!canRollback(id)) return const EduPluginAction(error: '没有可回滚的版本');
          final versions = _versions[id]!;
          await _activate(
            EduSignedVersions(versions.previous!, versions.current),
          );
          return EduPluginAction(plugin: versions.previous);
        } catch (error, stack) {
          return _owner._error('rollback', error, stack);
        }
      });
  Future<void> _forget(String id) async {
    await storage.saveCandidate(id, null);
    await storage.saveConsent(id, null);
    _allowed.remove(id);
    _candidates.remove(id);
    cancel(id);
  }
}
