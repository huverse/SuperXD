import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:superxd/domain/anime_kazumi_rule.dart';
import 'package:superxd/domain/anime_plugin_models.dart';
import 'package:superxd/domain/anime_workspace_port.dart';
import 'package:superxd/domain/campus_crypto.dart';
import 'package:superxd/domain/campus_http.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/gateway/anime/anime_gateway_http.dart';
import 'package:superxd/local/anime_plugin_package.dart';
import 'package:superxd/local/anime_plugin_store.dart';

typedef AnimeEnvelopeVerifier = Future<Uint8List> Function(
  Uint8List envelope, {
  String? pinnedPublicKeyBase64,
});

typedef _Json = Map<String, Object?>;
const _invalid = FormatException('动漫仓库签名或数据无效');
const _maxEnvelope = 2 << 20;
const _timeout = Duration(seconds: 20);
final _keyId = RegExp(r'^[a-z0-9][a-z0-9._-]{0,31}$');
final _hash = RegExp(r'^[0-9a-f]{64}$');

_Json _object(Object? raw) => raw is _Json ? raw : throw _invalid;
String _string(Object? raw) => raw is String && raw.isNotEmpty ? raw : throw _invalid;

int _integer(Object? raw, {int min = 1, int max = 0x7fffffff}) {
  if (raw is! int || raw < min || raw > max) throw _invalid;
  return raw;
}

String _id(Object? raw) {
  if (raw is! String || !validAnimePluginId(raw)) throw _invalid;
  return raw;
}

DateTime _time(Object? raw) {
  final input = _string(raw);
  if (!RegExp(r'^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d{1,6})?Z$').hasMatch(input)) {
    throw _invalid;
  }
  // DateTime.tryParse 会把超出的月、日和小时进位，签名有效期必须拒收这种输入。
  final value = DateTime.tryParse(input);
  if (value == null || !input.startsWith(value.toIso8601String().substring(0, 19))) throw _invalid;
  return value;
}

String _digest(List<int> bytes) => sha256.convert(bytes).toString();

/// 用户确认的第三方仓库身份。公钥沿用项目的无填充 base64url 编码。
final class AnimeRepoKey {
  AnimeRepoKey({required this.keyId, required this.publicKey}) {
    if (!_keyId.hasMatch(keyId) || tryDecodeBase64UrlNoPad(publicKey, length: 32) == null) {
      throw _invalid;
    }
  }
  final String keyId, publicKey;

  static AnimeRepoKey? _read(Object? raw) {
    if (raw == null) return null;
    final data = _object(raw);
    return AnimeRepoKey(keyId: _string(data['keyId']), publicKey: _string(data['publicKey']));
  }
}

/// [人工决策-2026-12-23 19:05:06] 独立签名域，信封内自荐的公钥没有授权效力。
/// 官方公钥由组合根提供。第三方的单个签名还须由服务核对固定的 keyId。
final class AnimeEd25519Verifier {
  AnimeEd25519Verifier(Map<String, String> officialKeys)
    : _keys = Map.unmodifiable(
        officialKeys.map((id, key) {
          final checked = AnimeRepoKey(keyId: id, publicKey: key);
          return MapEntry(checked.keyId, checked.publicKey);
        }),
      );

  final Map<String, String> _keys;

  Future<Uint8List> call(Uint8List envelope, {String? pinnedPublicKeyBase64}) async {
    if (envelope.length > _maxEnvelope) throw _invalid;
    final root = _object(jsonDecode(utf8.decode(envelope)));
    final payload = tryDecodeBase64UrlNoPad(_string(root['signed']));
    final signatures = root['signatures'];
    if (payload == null ||
        payload.length > 1 << 20 ||
        signatures is! List<Object?> ||
        signatures.isEmpty ||
        signatures.length > 4 ||
        pinnedPublicKeyBase64 != null && signatures.length != 1) {
      throw _invalid;
    }
    final message =
        (BytesBuilder(copy: false)
              ..add(utf8.encode('SXD1-animeplugin\n'))
              ..add(payload))
            .takeBytes();
    final seen = <String>{};
    var verified = false;
    for (final raw in signatures) {
      final row = _object(raw);
      final id = _string(row['keyId']);
      final signature = tryDecodeBase64UrlNoPad(_string(row['sig']), length: 64);
      if (!_keyId.hasMatch(id) || !seen.add(id) || signature == null) throw _invalid;
      final key = pinnedPublicKeyBase64 ?? _keys[id];
      if (!verified && key != null) {
        final bytes = tryDecodeBase64UrlNoPad(key, length: 32) ?? (throw _invalid);
        verified = await verifyEd25519(bytes, message, signature);
      }
    }
    if (!verified) throw _invalid;
    return payload;
  }
}

final class AnimeCatalogPlugin {
  const AnimeCatalogPlugin._(this.id, this.version, this.url, this.size, this.sha256, this.minAppBuild);
  final String id, sha256;
  final Uri url;
  final int version, size, minAppBuild;

  void _checkPackage(AnimePluginPackage package, int appBuild) {
    final manifest = package.manifest;
    if (package.sha256 != sha256 ||
        manifest.id != id ||
        manifest.version != version ||
        package.bytes.length != size ||
        manifest.minAppBuild > appBuild ||
        minAppBuild > appBuild) {
      throw _invalid;
    }
  }
}

final class _Catalog {
  _Catalog(_Json data, String repoId, DateTime now)
    : version = _integer(data['version'], max: 0x1fffffffffffff) {
    if (_integer(data['format']) != 1 || _id(data['repoId']) != repoId) throw _invalid;
    final published = _time(data['publishedAt']);
    final expiry = data['expiresAt'] == null ? null : _time(data['expiresAt']);
    if (published.isAfter(now.add(const Duration(minutes: 5))) ||
        expiry != null && (!expiry.isAfter(published) || !expiry.isAfter(now))) {
      throw _invalid;
    }
    final plugins = data['plugins'];
    if (plugins is! List<Object?> || plugins.length > 200) throw _invalid;
    final seen = <(String, int)>{};
    for (final raw in plugins) {
      final row = _object(raw);
      final id = _id(row['id']);
      final version = _integer(row['version']);
      if (!seen.add((id, version))) throw _invalid;
      if (row['withdrawn'] == true) {
        (withdrawn[id] ??= {}).add(version);
        continue;
      }
      if (row.containsKey('withdrawn') && row['withdrawn'] != false || current.containsKey(id)) {
        throw _invalid;
      }
      final uri = animePublicUri(_string(row['url']));
      final hash = _string(row['sha256']);
      if (uri == null || !_hash.hasMatch(hash)) throw _invalid;
      current[id] = AnimeCatalogPlugin._(
        id,
        version,
        uri,
        _integer(row['size'], max: animePluginByteLimit),
        hash,
        _integer(row['minAppBuild'] ?? 0, min: 0),
      );
    }
    // 仓库撤回最新版后可能重新推荐旧版。先执行吊销，降版仅能由用户手动回滚本机上版。
    current.removeWhere((id, item) => withdrawn[id]?.any((v) => v > item.version) ?? false);
  }

  final int version;
  final current = <String, AnimeCatalogPlugin>{};
  final withdrawn = <String, Set<int>>{};

  // 每个曾出现的包只存最高版本和摘要。撤回最高版时以空摘要永久封住这一版。
  // 未安装、已卸载、目录暂时省略条目时也不能通过升目录号降包版本。
  _Json advance(Object? previous) {
    final history = {..._object(previous)};
    for (final entry in withdrawn.entries) {
      final old = history[entry.key];
      final latest = old == null ? 0 : _integer(_object(old)['version']);
      final highest = entry.value.reduce((a, b) => a > b ? a : b);
      if (highest >= latest) history[entry.key] = {'version': highest};
    }
    for (final item in current.values) {
      final old = history[item.id];
      if (old != null) {
        final row = _object(old);
        final latest = _integer(row['version']);
        if (item.version < latest || item.version == latest && row['sha256'] != item.sha256) {
          throw StateError('扩展版本回退、已吊销或内容变化');
        }
      }
      history[item.id] = {'version': item.version, 'sha256': item.sha256};
    }
    if (history.length > 1024) throw StateError('仓库历史条目已达上限');
    return history;
  }
}

/// [rule] 同时覆盖导入的 Kazumi 数据和已签名的声明式扩展，后者仍受清单授权约束。
final class AnimeInstalledSource {
  const AnimeInstalledSource._({
    required this.id,
    required this.name,
    required this.enabled,
    this.revoked = false,
    this.canRollback = false,
    this.repoId,
    this.package,
    this.pending,
    this.rule,
  });

  final String id, name;
  final String? repoId;
  final bool enabled, revoked, canRollback;
  final AnimePluginPackage? package, pending;
  final AnimeKazumiRule? rule;

  bool get isKazumi => repoId == null && rule != null;
}

/// 在仓库互斥区内复核用户确认时的目标。只读本次要修改的来源，缺失项不在列表中。
typedef AnimeSourceCheck = void Function(List<AnimeInstalledSource> sources);

String _kazumiId(AnimeKazumiRule rule) {
  final name = rule.name.trim().toLowerCase();
  if (name.isEmpty ||
      name.length > 128 ||
      RegExp(r'[\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069]').hasMatch(name)) {
    throw const FormatException('动漫规则名称无效');
  }
  return 'kazumi:${_digest(utf8.encode(name))}';
}

final class _Registry {
  _Registry(_Json data) : repos = _object(data['repos']), rules = _object(data['rules']) {
    if (data['format'] != 1 || repos.length > 20 || rules.length > 100) throw _invalid;
  }

  final _Json repos, rules;

  _Json get json => {'format': 1, 'repos': repos, 'rules': rules};

  AnimeInstalledSource imported(String id) {
    final row = _object(rules[id]);
    final rule = AnimeKazumiRule.fromJson(_object(row['rule']));
    final enabled = row['enabled'];
    if (_kazumiId(rule) != id || enabled is! bool || exportRuleForShare(rule).warnings.isNotEmpty) {
      throw _invalid;
    }
    return AnimeInstalledSource._(
      id: id,
      name: rule.name,
      enabled: enabled && !rule.requiresNewerEngine,
      rule: rule,
    );
  }
}

/// [人工决策-2026-12-23 19:05:06] 两轨分开授权。安装、启停、扩权批准互相独立。
/// 同一设备工作区共用一个实例。下载和策略等待在互斥区外，落盘前再检查当前签名目录。
final class AnimeExtensionService {
  AnimeExtensionService({
    required this._store,
    required this.appBuild,
    required this._verify,
    this._repositoryIndex,
    http.Client? client,
    this.onBeforeRequest,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now,
       _http = client == null
           ? CampusHttp.publicOnly('animeExtensions')
           : CampusHttp('animeExtensions', client: client);

  final AnimePluginStore _store;
  final AnimeWorkspacePort? _repositoryIndex;
  final int appBuild;
  final AnimeEnvelopeVerifier _verify;
  final DateTime Function() _now;
  final CampusHttp _http;

  /// 未提供门禁时只开放本地安装、验签和管理，不发起目录或包请求。
  final AnimeBeforeRequest? onBeforeRequest;
  final _changes = StreamController<String>.broadcast(sync: true);
  final _pending = <Completer<void>>{};
  final _grants = <String, Object>{};
  bool _closed = false;

  Stream<String> get changes => _changes.stream;

  /// 在 requireEnabled 成功后取本轮授权。停用再启用也不能恢复旧媒体租约。
  bool Function() validWhileUnchanged(String id) {
    final grant = _grants[id];
    return () => !_closed && grant != null && identical(_grants[id], grant);
  }

  void _changed(String id) {
    _grants.remove(id);
    if (!_closed) _changes.add(id);
  }

  void _checkOpen() {
    if (_closed) throw StateError('动漫扩展服务已关闭');
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _grants.clear();
    for (final cancel in _pending) {
      cancel.complete();
    }
    _http.close();
    unawaited(_changes.close());
  }

  Future<Uint8List> _fetch(Uri uri, int limit) async {
    _checkOpen();
    if (!animePublicHttps(uri)) throw _invalid;
    final cancel = Completer<void>();
    _pending.add(cancel);
    try {
      final guard = onBeforeRequest;
      if (guard == null) throw const AnimeGatewayException(AnimeGatewayError.denied);
      await checkAnimeAccess(guard, cancel.future, _timeout);
      _checkOpen();
      final response = await _http.send(
        'GET',
        uri,
        limit: limit,
        timeout: _timeout,
        followRedirects: false,
        cancel: cancel.future,
        logUri: Uri(path: '/anime/extensions'),
      );
      if (response.statusCode != 200) {
        throw AnimeGatewayException(AnimeGatewayError.http, statusCode: response.statusCode);
      }
      return response.bodyBytes;
    } on AnimeGatewayException {
      rethrow;
    } catch (error, stack) {
      campusLog('[Anime] action=fetchExtension errorType=${error.runtimeType}\n$stack');
      final code = switch (error) {
        CampusHttpPrivateAddress() => AnimeGatewayError.denied,
        CampusHttpTooLarge() => AnimeGatewayError.tooLarge,
        TimeoutException() => AnimeGatewayError.timeout,
        http.RequestAbortedException() => AnimeGatewayError.cancelled,
        _ => AnimeGatewayError.network,
      };
      Error.throwWithStackTrace(AnimeGatewayException(code), stack);
    } finally {
      _pending.remove(cancel);
    }
  }

  Future<T> _run<T>(Future<T> Function(_Registry registry) action) => _store.withRegistry(() async {
    _checkOpen();
    final data = await _store.readRegistry();
    final registry = _Registry(
      data.isEmpty ? {'format': 1, 'repos': <String, Object?>{}, 'rules': <String, Object?>{}} : data,
    );
    await _finishCommit(registry, data);
    _checkOpen();
    return action(registry);
  });

  AnimeWorkspacePort get _index => _repositoryIndex ?? (throw StateError('未配置动漫仓库列表'));

  Future<List<AnimePluginRepo>> listRepositories() => _run((_) => _index.listPluginRepos());

  // 身份、目录和待办一次原子替换。进程中断后，任何查询或启用都先重放撤回和登记。
  Future<void> _finishCommit(_Registry registry, _Json data) async {
    if (!data.containsKey('revocations') && !data.containsKey('registration')) return;
    if (data.containsKey('revocations')) await _revoke(registry, _object(data['revocations']));
    if (data.containsKey('registration')) {
      final repo = AnimePluginRepo.fromJson(_object(data['registration']));
      final row = _object(registry.repos[_id(repo.repoId)]);
      if (!row.containsKey('pin') || repo.trust == AnimeExtensionTrust.userImported ||
          repo.pinnedPublicKey != AnimeRepoKey._read(row['pin'])?.publicKey) {
        throw _invalid;
      }
      // SQLite 可能已提交，回读后只补缺失项，不覆盖同名仓库。
      final existing = (await _index.listPluginRepos()).where((item) => item.repoId == repo.repoId).firstOrNull;
      if (existing == null) {
        await _index.savePluginRepo(repo);
      } else if (existing.url != repo.url || existing.trust != repo.trust ||
          existing.pinnedPublicKey != repo.pinnedPublicKey) {
        throw StateError('仓库登记冲突');
      }
    }
    await _store.writeRegistry(registry.json);
  }

  Future<void> _revoke(_Registry registry, _Json intent) async {
    final repo = _id(intent['repo']);
    if (!registry.repos.containsKey(repo)) throw _invalid;
    final versions = _object(intent['versions']);
    for (final id in await _store.list()) {
      final raw = versions[id];
      if (raw == null) continue;
      if (raw is! List<Object?> || raw.isEmpty || raw.length > 200) throw _invalid;
      final revoked = raw.map(_integer).toSet();
      final AnimePluginState? state;
      try {
        state = await _store.read(id);
      } on FormatException catch (error, stack) {
        // 损坏的槽位已经不可运行。不能让它阻止其余来源的撤回或用户卸载。
        _changed(id);
        campusLog('[Anime] action=readRevokedExtension errorType=${error.runtimeType}\n$stack');
        continue;
      }
      if (state == null || state.repoId != repo) continue;
      if ([state.current, state.pending, state.previous].any((p) => revoked.contains(p?.manifest.version))) {
        _changed(id);
      }
      await _store.withdrawAll(id, revoked, repoId: repo);
    }
  }

  Future<_Catalog> _open(String repoId, Uint8List bytes, AnimeRepoKey? key) async {
    try {
      // jsonDecode 会接受 UTF-8 BOM，但原始字节必须可按原样回读并匹配摘要。
      if (bytes.length > _maxEnvelope || bytes.isEmpty || bytes.first == 0xef) throw _invalid;
      // 回调只接收公钥，在入口核对唯一的签名标识，禁止通过夹带其他签名换 keyId。
      if (key != null) {
        final envelope = _object(jsonDecode(utf8.decode(bytes)));
        final signatures = envelope['signatures'];
        if (signatures is! List<Object?> ||
            signatures.length != 1 ||
            _object(signatures.single)['keyId'] != key.keyId) {
          throw _invalid;
        }
      }
      final payload = await _verify(bytes, pinnedPublicKeyBase64: key?.publicKey).timeout(_timeout);
      if (payload.length > 1 << 20) throw _invalid;
      return _Catalog(_object(jsonDecode(utf8.decode(payload))), repoId, _now().toUtc());
    } catch (error, stack) {
      campusLog('[Anime] action=verifyExtensionCatalog errorType=${error.runtimeType}\n$stack');
      Error.throwWithStackTrace(_invalid, stack);
    }
  }

  /// 第一次绑定时不传 [pinnedKey] 只尝试官方公钥，之后始终沿用已绑定的身份。
  Future<void> refreshRepository(
    String repoId,
    Uint8List envelope, {
    AnimeRepoKey? pinnedKey,
    AnimePluginRepo? registration,
    void Function(AnimeRepoKey?)? checkIdentity,
  }) async {
    _id(repoId);
    if (envelope.length > _maxEnvelope) throw _invalid;
    final bytes = Uint8List.fromList(envelope).asUnmodifiableView();
    await _run((registry) async {
      final old = registry.repos.containsKey(repoId) ? _object(registry.repos[repoId]) : null;
      if (old == null && registry.repos.length >= 20) throw StateError('动漫仓库已满');
      if (old != null && !old.containsKey('pin')) throw _invalid;
      final key = old == null ? pinnedKey : AnimeRepoKey._read(old['pin']);
      if (pinnedKey != null && (key?.keyId != pinnedKey.keyId || key?.publicKey != pinnedKey.publicKey)) {
        throw StateError('仓库签名身份冲突');
      }
      final catalog = await _open(repoId, bytes, key);
      final digest = _digest(bytes);
      if (old == null) {
        // 索引丢失时不能把遗留授权迁移给自称同一 repoId 的新签名者。
        for (final id in await _store.list()) {
          if ((await _store.read(id))?.repoId == repoId) {
            throw StateError('仓库身份记录丢失，请先卸载遗留扩展');
          }
        }
      } else {
        final prior = _integer(old['version'], max: 0x1fffffffffffff);
        if (catalog.version < prior || catalog.version == prior && old['digest'] != digest) {
          throw StateError('扩展目录回退或同版本内容变化');
        }
      }
      registry.repos[repoId] = {
        'pin': key == null ? null : {'keyId': key.keyId, 'publicKey': key.publicKey},
        'version': catalog.version,
        'digest': digest,
        'envelope': utf8.decode(bytes),
        'latest': catalog.advance(old == null ? const <String, Object?>{} : old['latest']),
      };
      final intent = {
        'repo': repoId,
        'versions': {for (final entry in catalog.withdrawn.entries) entry.key: entry.value.toList()},
      };
      if (registration != null) {
        if (registration.repoId != repoId || registration.trust == AnimeExtensionTrust.userImported ||
            registration.pinnedPublicKey != key?.publicKey) {
          throw _invalid;
        }
        if ((await _index.listPluginRepos()).any((item) => item.repoId == repoId)) {
          throw StateError('同名仓库已存在');
        }
      }
      final data = {
        ...registry.json,
        if (catalog.withdrawn.isNotEmpty) 'revocations': intent,
        if (registration != null) 'registration': registration.toJson(),
      };
      _checkOpen();
      checkIdentity?.call(key);
      await _store.writeRegistry(data);
      await _finishCommit(registry, data);
    });
  }

  Future<void> fetchRepository(
    String repoId,
    Uri uri, {
    AnimeRepoKey? pinnedKey,
    AnimePluginRepo? registration,
    void Function(AnimeRepoKey?)? checkIdentity,
  }) async {
    _id(repoId);
    if (registration != null && registration.url != uri) throw _invalid;
    await refreshRepository(
      repoId,
      await _fetch(uri, _maxEnvelope),
      pinnedKey: pinnedKey,
      registration: registration,
      checkIdentity: checkIdentity,
    );
  }

  Future<_Catalog> _cached(_Registry registry, String repoId) async {
    final row = _object(registry.repos[repoId]);
    final bytes = utf8.encode(_string(row['envelope']));
    if (!row.containsKey('pin') || _digest(bytes) != row['digest']) throw _invalid;
    final catalog = await _open(repoId, bytes, AnimeRepoKey._read(row['pin']));
    if (catalog.version != row['version']) throw _invalid;
    final history = _object(row['latest']);
    for (final item in catalog.current.values) {
      final latest = _object(history[item.id]);
      if (latest['version'] != item.version || latest['sha256'] != item.sha256) throw _invalid;
    }
    return catalog;
  }

  Future<List<AnimeCatalogPlugin>> catalog(String repoId) =>
      _run((registry) async => List.unmodifiable((await _cached(registry, repoId)).current.values));

  Future<AnimeCatalogPlugin> _offer(_Registry registry, String repoId, String id) async {
    final item = (await _cached(registry, repoId)).current[id];
    if (item == null || item.minAppBuild > appBuild) throw StateError('没有兼容的动漫扩展版本');
    return item;
  }

  Future<void> install(
    String repoId,
    String pluginId, {
    Uint8List? bytes,
    AnimeSourceCheck? check,
    void Function(AnimeCatalogPlugin)? checkOffer,
  }) async {
    if (bytes != null && bytes.length > animePluginByteLimit) throw _invalid;
    final Uint8List input;
    String? original;
    if (bytes == null) {
      final offered = await _run((registry) async {
        final item = await _offer(registry, repoId, pluginId);
        checkOffer?.call(item);
        final old = await _target(registry, pluginId, check);
        if (old != null && old.repoId != repoId) throw StateError('动漫扩展仓库不符');
        original = old?.package?.sha256;
        return item;
      });
      input = await _fetch(offered.url, offered.size);
    } else {
      input = Uint8List.fromList(bytes);
    }
    await _run((registry) async {
      final item = await _offer(registry, repoId, pluginId);
      checkOffer?.call(item);
      final old = await _target(registry, pluginId, check);
      // 下载期间可能已卸载或回滚，旧请求不能在完成后重新安装。
      if (bytes == null && old?.package?.sha256 != original) {
        throw StateError('动漫扩展已变化');
      }
      if (input.length != item.size || _digest(input) != item.sha256) throw _invalid;
      final package = parseAnimePluginPackage(input);
      item._checkPackage(package, appBuild);
      _checkOpen();
      await _store.install(package, repoId: repoId);
      _changed(pluginId);
    });
  }

  Future<void> approvePending(
    String id, {
    required String expectedSha256,
    AnimeSourceCheck? check,
  }) => _run((registry) async {
    final state = await _target(registry, id, check);
    final pending = state?.pending;
    final repo = state?.repoId;
    if (repo == null || pending == null || pending.sha256 != expectedSha256) {
      throw StateError('待审扩展已变化');
    }
    final offered = await _offer(registry, repo, id);
    offered._checkPackage(pending, appBuild);
    _checkOpen();
    await _store.approvePending(id, expectedSha256: expectedSha256);
    _changed(id);
  });

  Future<void> rollback(String id, {AnimeSourceCheck? check}) => _run((registry) async {
    final source = await _target(registry, id, check);
    if (source?.canRollback != true) throw StateError('没有可回滚版本');
    await _store.rollback(id);
    _changed(id);
  });

  Future<List<String>> importKazumi(String input, {AnimeSourceCheck? check}) => _run((registry) async {
    final rules = importKazumiRules(input);
    await _checkTargets(registry, rules.map(_kazumiId).toSet(), check);
    final ids = <String>[];
    for (final rule in rules) {
      final id = _kazumiId(rule);
      // 数据规则也必须清理凭据头和不可执行的验证码脚本。覆盖同名规则重新征得启用同意。
      registry.rules[id] = {'rule': jsonDecode(exportRuleForShare(rule).json), 'enabled': false};
      ids.add(id);
    }
    if (registry.rules.length > 100) throw StateError('动漫规则数量已满');
    await _store.writeRegistry(registry.json);
    ids.forEach(_changed);
    return ids;
  });

  Future<AnimeInstalledSource?> _find(_Registry registry, String id) async {
    if (id.startsWith('kazumi:')) return registry.rules.containsKey(id) ? registry.imported(id) : null;
    final state = await _store.read(id);
    if (state == null) return null;
    final package = state.current;
    final repo = registry.repos[state.repoId];
    final latest = repo is _Json && repo.containsKey('pin') ? _object(repo['latest'])[id] : null;
    final known =
        latest is _Json &&
        (_integer(latest['version']) > package.manifest.version ||
            latest['version'] == package.manifest.version && latest['sha256'] == package.sha256);
    return AnimeInstalledSource._(
      id: id,
      name: package.manifest.name,
      repoId: state.repoId,
      package: package,
      rule: package.rule,
      pending: state.pending,
      canRollback: state.previous != null && state.previous!.manifest.minAppBuild <= appBuild,
      enabled: known && state.enabled && !state.revoked && package.manifest.minAppBuild <= appBuild,
      revoked: state.revoked || !known,
    );
  }

  Future<AnimeInstalledSource> _installed(_Registry registry, String id) async =>
      await _find(registry, id) ?? (throw StateError('动漫扩展未安装'));

  Future<AnimeInstalledSource?> _target(_Registry registry, String id, AnimeSourceCheck? check) async {
    final source = await _find(registry, id);
    check?.call([?source]);
    _checkOpen();
    return source;
  }

  Future<List<AnimeInstalledSource>> _sources(_Registry registry, Iterable<String> ids) async {
    final result = <AnimeInstalledSource>[];
    for (final id in ids) {
      try {
        final source = await _find(registry, id);
        if (source != null) result.add(source);
      } on FormatException catch (error, stack) {
        // 单个坏包仍可卸载，不进入可运行列表，也不影响其他来源。
        campusLog('[Anime] action=quarantineExtension errorType=${error.runtimeType}\n$stack');
        result.add(AnimeInstalledSource._(id: id, name: id, enabled: false, revoked: true));
      }
    }
    return List.unmodifiable(result);
  }

  Future<void> _checkTargets(_Registry registry, Iterable<String> ids, AnimeSourceCheck? check) async {
    if (check == null) return;
    check(await _sources(registry, ids));
    _checkOpen();
  }

  Future<List<AnimeInstalledSource>> installed() =>
      _run((registry) async => _sources(registry, [...await _store.list(), ...registry.rules.keys]));

  Future<AnimeInstalledSource> requireEnabled(String id) => _run((registry) async {
    final source = await _installed(registry, id);
    _checkOpen();
    if (!source.enabled) throw StateError('动漫来源未启用');
    _grants.putIfAbsent(id, Object.new);
    return source;
  });

  Future<void> setEnabled(String id, bool enabled) => setEnabledAll([id], enabled);

  Future<void> setEnabledAll(Iterable<String> ids, bool enabled, {AnimeSourceCheck? check}) => _run((registry) async {
    final plugins = <String>[];
    final imported = <String>[];
    final targets = ids.toSet();
    final sources = await _sources(registry, targets);
    check?.call(sources);
    _checkOpen();
    if (sources.length != targets.length) throw StateError('动漫扩展未安装');
    // 先检查整批。即使存在待审版，也只处理当前版的启用位。
    for (final source in sources) {
      final id = source.id;
      if (enabled &&
          (source.revoked ||
              source.rule?.requiresNewerEngine == true ||
              (source.package?.manifest.minAppBuild ?? 0) > appBuild)) {
        throw StateError('动漫来源已撤回或不兼容');
      }
      if (source.isKazumi) {
        _object(registry.rules[id])['enabled'] = enabled;
        imported.add(id);
      } else {
        plugins.add(id);
      }
    }
    for (final id in plugins) {
      await _store.setEnabled(id, enabled);
      _changed(id);
    }
    if (imported.isNotEmpty) {
      await _store.writeRegistry(registry.json);
      imported.forEach(_changed);
    }
  });

  Future<void> uninstall(String id, {AnimeSourceCheck? check}) => _run((registry) async {
    await _checkTargets(registry, [id], check);
    if (id.startsWith('kazumi:')) {
      registry.rules.remove(id);
      await _store.writeRegistry(registry.json);
    } else {
      await _store.uninstall(id);
    }
    _changed(id);
  });
}
