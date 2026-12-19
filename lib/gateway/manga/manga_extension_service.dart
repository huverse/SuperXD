part of 'package:superxd/gateway/manga/manga_gateway_workspace.dart';

const _invalid = MangaRemoteException('漫画扩展或图源数据无效', code: MangaErrorCode.corrupt);
const _restricted = MangaRemoteException('当前策略或授权不允许本次操作', code: MangaErrorCode.restricted);
const _changed = MangaRemoteException('数据已变化，请重新核对', code: MangaErrorCode.conflict);
bool _isJs(String id) => RegExp(r'^js_[0-9]+$').hasMatch(id);
String get _builtinId => bundledMangaPlugin.manifest.id;

typedef _Installation = ({
  MangaPluginPackage current,
  MangaPluginPackage? previous,
  MangaPluginPackage? pending,
  bool enabled,
  bool revoked,
  String repoId,
});

/// 脚本由已授权的摘要定位。目录中的新包、待审包、仅存在磁盘上的包都不能直接执行。
abstract class _ExtensionService implements MangaExtensionWorkspacePort {
  _ExtensionService(
    this._db,
    this._gate,
    this._http,
    this._packages,
    this._preferences,
    this._verifier,
    this._appBuild,
    http.Client? client,
  ) : _distribution = client == null ? CampusHttp.publicOnly('manga') : CampusHttp('manga', client: client),
      _executor = MangaScriptExecutor.shared(_http);

  final MangaDatabase _db;
  final MangaStorageGate _gate;
  final MangaRemoteHttp _http;
  final MangaPluginStore _packages;
  final MangaSourceVault _preferences;
  final MangaSignedEnvelopeVerifier? _verifier;
  final int _appBuild;
  final CampusHttp _distribution;
  final MangaScriptExecutor _executor;
  final _bindings = <String, _Binding>{};
  final _revoking = <String>{};
  final _changes = Lock();
  final _stop = Completer<void>();
  bool _closed = false;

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
  });

  Future<void> _stopDistribution() async {
    _stop.complete();
    _distribution.close();
    await _changes.synchronized(() {});
  }

  Future<T> _changeExtension<T>(Future<T> Function() action) => _changes.synchronized(() async {
    if (_closed) throw _cancelled;
    return action();
  });

  Future<Uint8List> _fetch(Uri uri, int limit) async {
    if (_closed) throw _cancelled;
    if (!_http.network.allows(NetworkService.mangaExtensions) ||
        _verifier == null ||
        uri.scheme != 'https' ||
        uri.host.endsWith('.') ||
        uri.host == 'localhost' ||
        uri.host == '127.0.0.1') {
      throw _restricted;
    }
    parseMangaRemoteOrigin(uri.toString(), allowPrivateNetwork: false);
    try {
      final result = await _distribution.send(
        'GET',
        uri,
        followRedirects: false,
        limit: limit,
        timeout: const Duration(seconds: 30),
        cancel: _stop.future,
        logUri: Uri(path: '/manga/extensions'),
      );
      if (result.statusCode != 200) throw const MangaRemoteException('扩展下载失败');
      return result.bodyBytes;
    } catch (error, stack) {
      campusLog('[Manga] action=fetch_extension errorType=${error.runtimeType}\n$stack');
      throw _closed ? _cancelled : const MangaRemoteException('扩展下载失败');
    }
  }

  Future<MangaExtensionCatalog> _verify(Uint8List bytes) async {
    try {
      final payload = await _verifier!.verify(jsonDecode(utf8.decode(bytes)));
      return MangaExtensionCatalog.decode(payload);
    } catch (error, stack) {
      campusLog('[Manga] action=verify_catalog errorType=${error.runtimeType}\n$stack');
      throw const MangaRemoteException('扩展目录验签或格式检查失败', code: MangaErrorCode.corrupt);
    }
  }

  void _checkExpiry(MangaExtensionCatalog catalog) {
    final now = DateTime.now().toUtc();
    if (catalog.publishedAt.isAfter(now.add(const Duration(minutes: 5))) ||
        catalog.expiresAt != null && !catalog.expiresAt!.isAfter(now)) {
      throw const MangaRemoteException('扩展目录不在有效期内', code: MangaErrorCode.restricted);
    }
  }

  Future<MangaExtensionRepoSummary> _repo(String id) async =>
      (await _gate(_db.pluginRepos)).where((r) => r.id == id).firstOrNull ?? (throw _missing);

  Future<MangaExtensionCatalog> _catalog(MangaExtensionRepoSummary repo) async {
    final bytes = await _packages.readCatalog(repo.id);
    if (bytes == null) throw _invalid;
    final catalog = await _verify(bytes);
    if (catalog.version != repo.version) throw _changed;
    _checkExpiry(catalog);
    return catalog;
  }

  @override
  Future<List<MangaExtensionRepoSummary>> extensionRepos() async {
    final repos = <MangaExtensionRepoSummary>[];
    for (final repo in await _gate(_db.pluginRepos)) {
      try {
        final catalog = await _catalog(repo);
        repos.add(
          MangaExtensionRepoSummary(
            id: repo.id,
            url: repo.url,
            version: repo.version,
            expiresAt: repo.expiresAt,
            plugins: catalog.current.values.toList(),
          ),
        );
      } catch (error, stack) {
        // 失效的缓存只保留手动刷新入口。
        campusLog('[Manga] action=cached_catalog errorType=${error.runtimeType}\n$stack');
        repos.add(repo);
      }
    }
    return repos;
  }

  @override
  Future<void> addExtensionRepo(Uri url, {required bool consent}) => _changeExtension(() async {
    if (!consent) throw _restricted;
    final id = sha256.convert(utf8.encode(url.toString())).toString();
    final repos = await _gate(_db.pluginRepos);
    final existing = repos.where((r) => r.id == id).firstOrNull;
    if (existing == null && repos.length >= mangaRepositoryLimit) throw _restricted;
    await _refresh(existing ?? MangaExtensionRepoSummary(id: id, url: url));
  });

  @override
  Future<void> refreshExtensionRepo(String repoId) => _changeExtension(() async => _refresh(await _repo(repoId)));

  Future<void> _refresh(MangaExtensionRepoSummary repo) async {
    final bytes = await _fetch(repo.url, 2 << 20);
    final catalog = await _verify(bytes);
    _checkExpiry(catalog);
    if (catalog.version < repo.version) throw _changed;
    if (catalog.version == repo.version) {
      final cached = await _packages.readCatalog(repo.id);
      if (cached != null && sha256.convert(bytes) != sha256.convert(cached)) throw _changed;
    }
    // 先撤销已运行的源，再公布新目录。曾经撤销的槽位即使后续目录不再列出也不会恢复。
    final rows = await _gate(_db.pluginSources);
    for (final id in rows.where((s) => s.repoId == repo.id).map((s) => s.pluginId).toSet()) {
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
    await _packages.writeCatalog(repo.id, bytes);
    await _gate(
      () => _db.savePluginRepo(
        MangaExtensionRepoSummary(id: repo.id, url: repo.url, version: catalog.version, expiresAt: catalog.expiresAt),
      ),
      write: true,
    );
  }

  MangaPluginPackage _checked(Uint8List bytes, String id) {
    final package = parseMangaPluginPackage(bytes);
    final manifest = package.manifest;
    // 解析包时已校验 API 版本和许可证白名单。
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

  Future<_Installation?> _load(String id, [List<MangaSavedPluginSource>? rows]) => _gate(() async {
    final row = (rows ?? await _db.pluginSources()).where((s) => s.pluginId == id).firstOrNull;
    if (row == null && id != _builtinId) return null;
    return (
      current: id == _builtinId ? bundledMangaPlugin : (await _read(id, 'current', row!.sha256) ?? (throw _invalid)),
      previous: await _read(id, 'previous', row?.previousSha256),
      pending: await _read(id, 'pending', row?.pendingSha256),
      enabled: row?.enabled ?? false,
      revoked: row?.revoked ?? false,
      repoId: row?.repoId ?? '',
    );
  });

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
    final rows = await _gate(_db.pluginSources);
    final ids = {_builtinId, for (final row in rows) row.pluginId};
    final result = <MangaInstalledPluginSummary>[];
    for (final id in ids) {
      final state = await _inspect(id, rows);
      if (state == null) {
        result.add(MangaInstalledPluginSummary.corrupted(id));
        continue;
      }
      final current = state.current.manifest;
      final pending = state.pending?.manifest;
      result.add(
        MangaInstalledPluginSummary(
          manifest: current,
          repoId: id == _builtinId ? null : state.repoId,
          enabled: state.enabled,
          bundled: id == _builtinId,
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
    final invalidate = replaced || old?.enabled != next.enabled || old?.revoked != next.revoked;
    await _invalidate(
      {
        if (invalidate) ...[
          for (final source in old?.current.manifest.sources ?? const <MangaPluginSourceDef>[]) source.instanceId,
          for (final source in manifest.sources) source.instanceId,
        ],
      },
      () async {
        if (id != _builtinId) {
          if (next.previous != null && next.previous?.sha256 != old?.previous?.sha256) {
            await _packages.write(id, next.previous!.bytes, slot: 'previous');
          }
          if (next.pending != null && next.pending?.sha256 != old?.pending?.sha256) {
            await _packages.write(id, next.pending!.bytes, slot: 'pending');
          }
          if (replaced) await _packages.write(id, next.current.bytes);
        }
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
          for (final source in manifest.sources) {
            await _preferences.clearSession(source.instanceId);
          }
        }
        if (next.previous == null && old?.previous != null) await _packages.remove(id, slot: 'previous');
        if (next.pending == null && old?.pending != null) await _packages.remove(id, slot: 'pending');
      },
    );
  }

  @override
  Future<void> installPlugin(String repoId, String pluginId, {MangaPluginVersion? expectedVersion}) =>
      _changeExtension(() async {
        if (pluginId == _builtinId) throw _restricted;
        final catalog = await _catalog(await _repo(repoId));
        final offered = catalog.current[pluginId];
        if (offered == null ||
            offered.minAppBuild > _appBuild ||
            offered.apiVersion != 1 ||
            catalog.withdrawn(pluginId, offered.version)) {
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
    enabled: old?.enabled ?? false,
    revoked: false,
  ));

  @override
  Future<void> approvePluginUpgrade(String pluginId, {MangaPluginVersion? expectedVersion}) =>
      _changeExtension(() async {
        final old = await _load(pluginId) ?? (throw _missing);
        final pending = old.pending ?? (throw _missing);
        if (expectedVersion != null && expectedVersion != pending.manifest.version) throw _changed;
        final catalog = await _catalog(await _repo(old.repoId));
        if (catalog.current[pluginId]?.sha256 != pending.sha256 ||
            catalog.withdrawn(pluginId, pending.manifest.version)) {
          throw _changed;
        }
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
    if (pluginId == _builtinId) throw _restricted;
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
    if (row?.revoked == true || running && row?.enabled != true) throw _restricted;
    final package = row == null || row.pluginId == _builtinId
        ? bundledMangaPlugin
        : await _read(row.pluginId, 'current', row.sha256) ?? (throw _invalid);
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
    await _invalidate({instanceId}, () async {
      if (secret.isNotEmpty) {
        final stored = await _preferences.read(instanceId);
        await _preferences.save(instanceId, {...stored, ...secret});
      }
      await _db.savePluginPreferences(instanceId, {...await _db.pluginPreferences(instanceId), ...plain});
    });
  });

  Future<_Binding> _scriptBinding(String id) async {
    final (package, source) = await _source(id, running: true);
    final script = _ScriptConnector(_executor, package, source, await _values(source, includeSensitive: false));
    return _Binding.script(script, package.manifest.network.firstOrNull?.origin.host ?? id);
  }
}

final _safeKey = RegExp(r'^[a-zA-Z0-9_:.~-]{1,512}$');

/// 只让经过校验的展示名和不透明键进入书库，临时页链接留在当前会话。
final class _ScriptConnector implements MangaRemoteConnector {
  _ScriptConnector(this.executor, this.package, this.source, this.preferences);
  final MangaScriptExecutor executor;
  final MangaPluginPackage package;
  final MangaPluginSourceDef source;
  final Map<String, String> preferences;
  bool _closed = false;

  @override
  bool canRepeatDownload({required bool image}) =>
      image && !source.capabilities.contains(MangaPluginCapability.resolveImage) ||
      !package.manifest.network.any((rule) => rule.purpose == 'metadata' && rule.methods.contains('POST'));

  MangaRequest _request(MangaPurpose purpose, Future<void>? cancel) {
    if (_closed) throw _cancelled;
    return mangaLocalRequest(purpose, cancel: cancel, timeout: const Duration(seconds: 45));
  }

  Future<Object?> _run(MangaRequest request, String action, Map<String, Object?> input) =>
      executor.execute(request, package, source, action, {...input, 'preferences': preferences});

  static final _html = RegExp(r'<[^>]+>');

  static bool _validText(String text) => safeMangaRemoteText(text) && !_html.hasMatch(text);

  static MangaRemoteMangaItem _item(Object? raw, {bool chapter = false}) {
    if (raw case {'key': final String key, 'title': final String title}
        when _safeKey.hasMatch(key) && _validText(title)) {
      if (chapter) return MangaRemoteMangaItem(id: key, title: title);
      final author = raw['author'];
      final tags = raw['tags'] ?? raw['genre'];
      return MangaRemoteMangaItem(
        id: key,
        title: title,
        author: author is String && _validText(author) ? author : null,
        status: MangaStatus.values.where((s) => s.name == raw['status']).firstOrNull,
        tags: {
          if (tags is List<Object?>)
            for (final tag in tags.take(64).whereType<String>())
              if (_validText(tag)) tag,
        },
      );
    }
    throw _invalid;
  }

  @override
  Future<MangaRemoteCatalogPage> browse({
    String query = '',
    String? cursor,
    MangaPurpose purpose = MangaPurpose.browse,
    Future<void>? cancel,
    bool latest = false,
    Map<String, String> filters = const {},
  }) async {
    for (final filter in filters.entries) {
      if (!source.filters.any((f) => f.id == filter.key && f.accepts(filter.value))) throw _invalid;
    }
    final action = query.isNotEmpty
        ? 'search'
        : latest
        ? 'latest'
        : 'popular';
    final result = await _run(_request(purpose, cancel), action, {
      'query': query,
      'cursor': cursor,
      'filters': filters,
    });
    if (result is! Map<String, Object?> || result['items'] is! List<Object?>) throw _invalid;
    final items = result['items'] as List<Object?>;
    final next = result['nextCursor'];
    if (items.length > 500 || next != null && (next is! String || !safeMangaRemoteText(next))) throw _invalid;
    return MangaRemoteCatalogPage(items: items.map(_item).toList(), nextCursor: next as String?);
  }

  Future<({MangaRemoteMangaItem book, List<MangaRemoteChapterItem> chapters, List<int> dates})>
  snapshot(MangaRemoteMangaItem item, MangaPurpose purpose, Future<void>? cancel) async {
    if (!_safeKey.hasMatch(item.id) || !safeMangaRemoteText(item.title)) throw _invalid;
    final request = _request(purpose, cancel);
    final args = {'mangaKey': item.id};
    var book = item;
    if (source.capabilities.contains(MangaPluginCapability.details)) {
      book = _item(await _run(request, 'details', args));
      if (book.id != item.id) throw _invalid;
    }
    final dates = <int>[];
    final chapters = await _chapters(request, args, dates);
    return (book: book, chapters: chapters, dates: dates);
  }

  Future<List<MangaRemoteChapterItem>> _chapters(
    MangaRequest request,
    Map<String, String> args,
    List<int> dates,
  ) async {
    final raw = await _run(request, 'chapters', args);
    if (raw is! List<Object?> || raw.isEmpty || raw.length > mangaLocalEntries) throw _invalid;
    final result = <MangaRemoteChapterItem>[];
    for (final row in raw) {
      if (row is! Map<String, Object?>) throw _invalid;
      final item = _item(row, chapter: true);
      final number = double.tryParse('${row['number']}') ?? recognizeChapter(item.title).chapterNumber;
      final date = row['uploadDate'] ?? 0;
      if (!number.isFinite || date is! int || date < 0 || date > 8640000000000000) throw _invalid;
      dates.add(date);
      result.add(MangaRemoteChapterItem(id: item.id, name: item.title, number: number));
    }
    return result;
  }

  @override
  Future<List<MangaRemoteChapterItem>> chapters(
    String mangaKey, {
    MangaPurpose purpose = MangaPurpose.browse,
    Future<void>? cancel,
  }) => _chapters(_request(purpose, cancel), {'mangaKey': mangaKey}, []);

  @override
  Future<List<MangaRemotePageItem>> pages(
    String mangaKey,
    String chapterKey, {
    MangaPurpose purpose = MangaPurpose.read,
    Future<void>? cancel,
  }) async {
    final raw = await _run(_request(purpose, cancel), 'pages', {'mangaKey': mangaKey, 'chapterKey': chapterKey});
    if (raw is! List<Object?> || raw.isEmpty || raw.length >= mangaLocalEntries) throw _invalid;
    return raw.map(package.manifest.decodePage).toList(growable: false);
  }

  @override
  Future<Uint8List> page(
    MangaRemotePageItem page, {
    MangaPurpose purpose = MangaPurpose.read,
    Future<void>? cancel,
  }) async {
    final request = _request(purpose, cancel);
    final uri = source.capabilities.contains(MangaPluginCapability.resolveImage)
        ? package.manifest.imageUri(await _run(request, 'resolveImage', {'uri': page.uri.toString()}))
        : page.uri;
    return executor.image(request, package, source, uri);
  }

  @override
  Future<void> close() async {
    _closed = true;
  }
}
