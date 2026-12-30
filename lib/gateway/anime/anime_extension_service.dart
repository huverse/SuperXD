import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:superxd/domain/anime_kazumi_rule.dart';
import 'package:superxd/domain/anime_media_resolve.dart' show newAnimeResolveSessionId;
import 'package:superxd/domain/anime_plugin_models.dart';
import 'package:superxd/domain/anime_workspace_port.dart';
import 'package:superxd/domain/campus_crypto.dart';
import 'package:superxd/domain/campus_http.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/endpoint_route.dart';
import 'package:superxd/domain/manga_plugin_models.dart' show MangaCatalogPlugin, MangaRepoSigningKey;
import 'package:superxd/gateway/anime/anime_gateway_http.dart';
import 'package:superxd/gateway/endpoint_route_hub.dart';
import 'package:superxd/gateway/plugin_hub_distribution.dart';
import 'package:superxd/local/anime_plugin_package.dart';
import 'package:superxd/local/anime_plugin_store.dart';
import 'package:superxd/local/manga_plugin_icon_cache.dart' show verifyMangaPluginIcon;

typedef AnimeEnvelopeVerifier = Future<Uint8List> Function(
  Uint8List envelope, {
  String? pinnedPublicKeyBase64,
});

typedef _Json = Map<String, Object?>;
const _invalid = FormatException('动漫仓库签名或数据无效');
const _maxEnvelope = 2 << 20;
// [人工决策-2026-12-24 17:20:00] 同步提升仓库、规则和对应的排序容量。
const _repoLimit = 50;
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

String _catalogName(Object? raw, String fallback) {
  if (raw == null) return fallback;
  if (raw is! String ||
      raw.isEmpty ||
      raw.length > 80 ||
      raw.trim() != raw ||
      RegExp(r'[\x00-\x1f\x7f-\x9f\u2028-\u202e\u2066-\u2069<>]').hasMatch(raw)) {
    throw _invalid;
  }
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

  static String _identity(AnimeRepoKey? key) =>
      _digest(utf8.encode(jsonEncode(key == null ? null : [key.keyId, key.publicKey])));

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
  const AnimeCatalogPlugin._({
    required this.id,
    required this.version,
    required this.url,
    required this.size,
    required this.sha256,
    required this.minAppBuild,
    required this.name,
    required this.summary,
    required this.changelog,
    required this.lang,
    required this.maxContentRating,
    this.iconUrl,
    this.iconSha256,
  });
  final String id, sha256;
  final String name, summary, changelog, lang, maxContentRating;
  final Uri url;
  final Uri? iconUrl;
  final String? iconSha256;
  final int version, size, minAppBuild;

  void _checkPackage(AnimePluginPackage package, int appBuild) {
    final manifest = package.manifest;
    if (package.sha256 != sha256 ||
        manifest.id != id ||
        manifest.version != version ||
        maxContentRating.isNotEmpty && maxContentRating != manifest.maxContentRating ||
        lang.isNotEmpty && lang != manifest.lang ||
        iconSha256 != null && package.iconBytes != null && _digest(package.iconBytes!) != iconSha256 ||
        package.bytes.length != size ||
        manifest.minAppBuild > appBuild ||
        minAppBuild > appBuild) {
      throw _invalid;
    }
  }
}

final class _Catalog {
  _Catalog(_Json data, String? expectedId, DateTime now, PluginHubDistribution distribution)
    : repoId = _id(data['repoId']),
      version = _integer(data['version'], max: 0x1fffffffffffff) {
    if (_integer(data['format']) != 1 || expectedId != null && repoId != expectedId) throw _invalid;
    name = _catalogName(data['name'], repoId);
    final published = _time(data['publishedAt']);
    final expiry = data['expiresAt'] == null ? null : _time(data['expiresAt']);
    expiresAt = expiry;
    if (published.isAfter(now.add(const Duration(minutes: 5))) || expiry != null && !expiry.isAfter(published)) {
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
      if (distribution.isOfficial) {
        if (row['url'] != null) {
          distribution.validateResource(_string(row['url']), PluginHubPurpose.package, sha256: _string(row['sha256']));
        }
        if (row['iconUrl'] != null) {
          distribution.validateResource(_string(row['iconUrl']), PluginHubPurpose.icon, sha256: _string(row['iconSha256']));
        }
      }
      if (row['withdrawn'] == true) {
        (withdrawn[id] ??= {}).add(version);
        continue;
      }
      if (row.containsKey('withdrawn') && row['withdrawn'] != false || current.containsKey(id)) {
        throw _invalid;
      }
      checkPluginHubRawUrl(_string(row['url']));
      if (row['iconUrl'] != null) checkPluginHubRawUrl(_string(row['iconUrl']));
      final uri = animePublicUri(_string(row['url']));
      final hash = _string(row['sha256']);
      if (uri == null || !_hash.hasMatch(hash)) throw _invalid;
      final notes = MangaCatalogPlugin.parseMetadata(row);
      final lang = row['lang'] ?? '';
      final rating = row['maxContentRating'] ?? '';
      if (lang is! String ||
          lang.length > 32 ||
          lang.isNotEmpty && !RegExp(r'^[a-zA-Z]{2,8}(?:-[a-zA-Z0-9]{1,8})*$').hasMatch(lang) ||
          rating is! String ||
          !const {'', 'everyone', 'teen', 'mature', 'adults'}.contains(rating)) {
        throw _invalid;
      }
      final iconUrl = row['iconUrl'] == null ? null : animePublicUri(_string(row['iconUrl'])) ?? (throw _invalid);
      final iconSha256 = row['iconSha256'];
      if (iconSha256 != null && (iconUrl == null || iconSha256 is! String || !_hash.hasMatch(iconSha256))) {
        throw _invalid;
      }
      current[id] = AnimeCatalogPlugin._(
        id: id,
        version: version,
        url: uri,
        size: _integer(row['size'], max: animePluginByteLimit),
        sha256: hash,
        minAppBuild: _integer(row['minAppBuild'] ?? 0, min: 0),
        name: _catalogName(row['name'], id),
        summary: notes['summary'] ?? '',
        changelog: notes['changelog'] ?? '',
        iconUrl: iconUrl,
        iconSha256: iconSha256 as String?,
        lang: lang,
        maxContentRating: rating,
      );
    }
    // 仓库撤回最新版后可能重新推荐旧版。先执行吊销，降版仅能由用户手动回滚本机上版。
    current.removeWhere((id, item) => withdrawn[id]?.any((v) => v > item.version) ?? false);
  }

  final String repoId;
  late final String name;
  late final DateTime? expiresAt;
  final int version;
  final current = <String, AnimeCatalogPlugin>{};
  final withdrawn = <String, Set<int>>{};

  // 先验签、核身份和结构，再比较水位。低于水位的旧镜像即使已过期也允许继续查下一站。
  void checkExpiry(DateTime now) {
    if (expiresAt case final expiry? when !expiry.isAfter(now)) throw _invalid;
  }

  void checkVersion(_Json? previous, String digest, PluginHubDistribution? distribution) {
    final prior = previous == null ? 0 : _integer(previous['version'], max: 0x1fffffffffffff);
    if (version < prior || version < (distribution?.minimumVersion ?? 0)) {
      final error = StateError('扩展目录回退');
      if (distribution?.isOfficial == true) throw PluginHubRollback(error);
      throw error;
    }
    if (version == prior && previous?['digest'] != digest) throw AnimePluginDigestMismatch();
  }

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
        if (item.version < latest || item.version == latest && row['sha256'] == '') {
          throw StateError('扩展版本回退或已吊销');
        }
        if (item.version == latest && row['sha256'] != item.sha256) throw AnimePluginDigestMismatch();
      }
      history[item.id] = {'version': item.version, 'sha256': item.sha256};
    }
    if (history.length > 1024) throw StateError('仓库历史条目已达上限');
    return history;
  }
}

typedef _IconCatalog = ({
  Object revision,
  _Catalog catalog,
  PluginHubDistribution distribution,
  (Uri, AnimeExtensionTrust, String?)? pin,
});

/// [rule] 同时覆盖导入的 Kazumi 数据和已签名的声明式扩展，后者仍受清单授权约束。
final class AnimeInstalledSource {
  const AnimeInstalledSource._({
    required this.id,
    required this.name,
    required this.enabled,
    this.pinned = false,
    this.revoked = false,
    this.canRollback = false,
    this.repoId,
    this.package,
    this.pending,
    this.rule,
  });

  final String id, name;
  final String? repoId;
  final bool enabled, revoked, canRollback, pinned;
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
  _Registry(_Json data)
    : repos = _object(data['repos']),
      rules = _object(data['rules']),
      detached = _object(data['detached'] ?? <String, Object?>{}),
      order = _ids(data['order']),
      pinned = _ids(data['pinned']) {
    if (data['format'] != 1 ||
        repos.length > _repoLimit ||
        rules.length > animeKazumiRuleLimit ||
        detached.length > animePluginInstallLimit) {
      throw _invalid;
    }
  }

  final _Json repos, rules, detached;
  // 只在一次注册表锁内复用。批量启用不能按每个扩展重新读一遍 SQLite 列表。
  Map<String, AnimePluginRepo>? indexed;
  final checkedPins = <String>{};
  final Set<String> order, pinned;

  static Set<String> _ids(Object? value) {
    if (value == null) return {};
    if (value is! List<Object?> || value.length > animePluginInstallLimit + animeKazumiRuleLimit) throw _invalid;
    final result = <String>{};
    for (final id in value) {
      if (id is! String || id.length > 128 || !result.add(id)) throw _invalid;
    }
    return result;
  }

  _Json get json => {
    'format': 1,
    'repos': repos,
    'rules': rules,
    if (detached.isNotEmpty) 'detached': detached,
    if (order.isNotEmpty) 'order': order.toList(),
    if (pinned.isNotEmpty) 'pinned': pinned.toList(),
  };

  List<String> sorted(Set<String> installed) {
    final ids = {...order.where(installed.contains), ...(installed.toList()..sort())};
    return [...ids.where(pinned.contains), ...ids.where((id) => !pinned.contains(id))];
  }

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
      pinned: pinned.contains(id),
      enabled: enabled && !rule.requiresNewerEngine,
      rule: rule,
    );
  }
}

/// [人工决策-2026-12-24 17:20:00] 两轨安装即启用，升级保留已有开关，扩权批准独立。
/// 同一设备工作区共用一个实例。下载和策略等待在互斥区外，落盘前再检查当前签名目录。
final class AnimeExtensionService {
  AnimeExtensionService({
    required this._store,
    required this.appBuild,
    required this._verify,
    this._repositoryIndex,
    this._lookupRepo,
    this._routeHub,
    this._workspaceId,
    AnimeSourceCookieJar? cookieJar,
    http.Client? client,
    this.onBeforeRequest,
    DateTime Function()? now,
  }) : cookieJar = cookieJar ?? AnimeSourceCookieJar(now: now),
       _now = now ?? DateTime.now,
       _http = client == null
           ? CampusHttp.publicOnly('animeExtensions')
           : CampusHttp('animeExtensions', client: client);

  final AnimePluginStore _store;
  final AnimeSourceCookieJar cookieJar;
  final AnimeWorkspacePort? _repositoryIndex;
  final Future<AnimePluginRepo?> Function(String repoId)? _lookupRepo;
  final EndpointRouteHub? _routeHub;
  final String? _workspaceId;
  final int appBuild;
  final AnimeEnvelopeVerifier _verify;
  final DateTime Function() _now;
  final CampusHttp _http;

  /// 未提供门禁时只开放本地安装、验签和管理，不发起目录或包请求。
  final AnimeBeforeRequest? onBeforeRequest;
  final _changes = StreamController<String>.broadcast(sync: true);
  int _authGeneration = 0;
  final _pending = <Completer<void>, ({String repo, int generation})>{};
  final _previews = Expando<({Uint8List bytes, int generation})>();
  static const _iconCatalogLimit = 4;
  final _iconCatalogs = <String, _IconCatalog>{};
  final _grants = <String, ({String? repo, Object token, String partition})>{};
  bool _closed = false;

  Stream<String> get changes => _changes.stream;

  /// 在 requireEnabled 成功后取本轮授权。停用再启用也不能恢复旧媒体租约。
  bool Function() validWhileUnchanged(String id) {
    final grant = _grants[id]?.token;
    return () => !_closed && grant != null && identical(_grants[id]?.token, grant);
  }

  /// WebView 只在同一来源的本轮授权内复用。换版、停用或关闭工作区后重新分区。
  String mediaPartition(String id) => _grants[id]?.partition ?? (throw StateError('动漫来源授权已失效'));

  void _changed(String id) {
    _grants.remove(id);
    cookieJar.clearSource(id);
    if (!_closed) _changes.add(id);
  }

  void _checkOpen() {
    if (_closed) throw StateError('动漫扩展服务已关闭');
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _grants.clear();
    _iconCatalogs.clear();
    cookieJar.clear();
    cancelPending();
    _http.close();
    unawaited(_changes.close());
  }

  void cancelPending() {
    _authGeneration++;
    for (final cancel in _pending.keys) {
      if (!cancel.isCompleted) cancel.complete();
    }
  }

  // 请求离开互斥区后，直到最终写入结束都隶属原仓库。移除再重加也不能恢复旧请求。
  Future<T> _request<T>(String repoId, Future<T> Function(Completer<void>) run) async {
    _checkOpen();
    final cancel = Completer<void>();
    _pending[cancel] = (repo: repoId, generation: _authGeneration);
    try {
      return await run(cancel);
    } catch (_) {
      _checkRequest(cancel);
      rethrow;
    } finally {
      _pending.remove(cancel);
    }
  }

  void _checkRequest(Completer<void> cancel) {
    if (_closed || cancel.isCompleted || _pending[cancel]?.generation != _authGeneration) {
      throw const AnimeGatewayException(AnimeGatewayError.cancelled);
    }
  }

  Future<void> _authorize(Completer<void> cancel, [Duration timeout = _timeout]) async {
    _checkRequest(cancel);
    final guard = onBeforeRequest;
    if (guard == null) throw const AnimeGatewayException(AnimeGatewayError.denied);
    try {
      await checkAnimeAccess(guard, cancel.future, timeout);
    } on AnimeGatewayException catch (error) {
      // 等待本机策略耗尽预算时没有上游传输证据，不参与换线。
      if (error.code == AnimeGatewayError.timeout) throw const AnimeGatewayException(AnimeGatewayError.denied);
      rethrow;
    }
    _checkRequest(cancel);
  }

  Future<Uint8List> _fetch(Uri uri, int limit, Completer<void> cancel, Duration timeout, {
    EndpointProbeProgress? progress,
  }) async {
    if (!animePublicHttps(uri)) throw _invalid;
    final elapsed = Stopwatch()..start();
    final visited = <Uri>{};
    try {
      // [人工决策-2026-12-24 17:20:00] 允许发行站转到包存储，实际连接仍由 publicOnly 核对。
      while (visited.length <= 5 && visited.add(uri)) {
        progress?.queued();
        await _authorize(cancel, timeout - elapsed.elapsed);
        final remaining = timeout - elapsed.elapsed;
        if (remaining <= Duration.zero) throw const AnimeGatewayException(AnimeGatewayError.timeout);
        // 先收响应头。非 200 只保留有限前缀，避免挑战页断流或大错误页抹掉状态码。
        final response = await PluginHubDistribution.readResponse(
          _http,
          uri,
          timeout: remaining,
          limit: limit,
          cancel: cancel.future,
          logUri: Uri(path: '/anime/extensions'),
          progress: progress,
          isChallenge: (head) => animeChallengeHeader(head.headers),
        );
        _checkRequest(cancel);
        final head = response.head;
        final status = head.statusCode;
        final bytes = response.bytes;
        final prefix = Uint8List.sublistView(bytes, 0, bytes.length.clamp(0, 16 << 10));
        if (animeRequiresVerification(status, head.headers, utf8.decode(prefix, allowMalformed: true))) {
          throw AnimeGatewayException(AnimeGatewayError.http, statusCode: status, requiresVerification: true,
              retryAfter: animeRetryAfter(animeHeader(head.headers, 'retry-after')));
        }
        if (status == 200) {
          // IOClient 可自动解压，压缩响应的 Content-Length 仍指线上字节数。
          final encoding = animeHeader(head.headers, 'content-encoding')?.toLowerCase();
          if ((encoding == null || encoding == 'identity') && head.contentLength != null && head.contentLength != bytes.length) {
            throw const AnimeGatewayException(AnimeGatewayError.network);
          }
          return bytes;
        }
        if (!animeRedirectStatuses.contains(status)) {
          throw AnimeGatewayException(status == 429 ? AnimeGatewayError.rateLimited : AnimeGatewayError.http,
              statusCode: status, retryAfter: animeRetryAfter(animeHeader(head.headers, 'retry-after')));
        }
        uri = resolveAnimeRedirect(uri, animeHeader(head.headers, 'location'), false) ??
            (throw AnimeGatewayException(AnimeGatewayError.denied, statusCode: status));
      }
      throw const AnimeGatewayException(AnimeGatewayError.denied);
    } on AnimeGatewayException {
      rethrow;
    } catch (error, stack) {
      _checkRequest(cancel);
      campusLog('[Anime] action=fetchExtension errorType=${error.runtimeType}\n$stack');
      final code = switch (error) {
        CampusHttpPrivateAddress() => AnimeGatewayError.denied,
        CampusHttpTooLarge() => AnimeGatewayError.tooLarge,
        TimeoutException() => AnimeGatewayError.timeout,
        http.RequestAbortedException() => AnimeGatewayError.cancelled,
        _ => AnimeGatewayError.network,
      };
      Error.throwWithStackTrace(AnimeGatewayException(code), stack);
    }
  }

  Future<T> _download<T>(PluginHubDistribution distribution, Uri url, int limit, Completer<void> cancel,
      FutureOr<T> Function(Uint8List) verify, {String? digest, required PluginHubPurpose purpose}) =>
      distribution.run(url.toString(), sha256: digest, purpose: purpose, authGeneration: _authGeneration, timeout: _timeout,
        cancelled: () => _closed || cancel.isCompleted || _pending[cancel]?.generation != _authGeneration,
        fetch: (uri, remaining) => _fetch(uri, limit, cancel, remaining),
        verify: verify,
        classify: _classify,
      );

  EndpointFailureClass _classify(Object error) => switch (error) {
    AnimeGatewayException(code: AnimeGatewayError.network) => EndpointFailureClass.transportError,
    AnimeGatewayException(code: AnimeGatewayError.timeout) => EndpointFailureClass.timeout,
    AnimeGatewayException(code: AnimeGatewayError.cancelled) => EndpointFailureClass.cancelled,
    AnimeGatewayException(code: AnimeGatewayError.denied) => EndpointFailureClass.policyDenied,
    AnimeGatewayException(requiresVerification: true) => EndpointFailureClass.challengeRequired,
    AnimeGatewayException(statusCode: 401 || 403) => EndpointFailureClass.authRejected,
    AnimeGatewayException(statusCode: 404) => EndpointFailureClass.notFound,
    AnimeGatewayException(statusCode: 429) => EndpointFailureClass.rateLimited,
    AnimeGatewayException(statusCode: 408 || 500 || 502 || 503 || 504) => EndpointFailureClass.serverTransient,
    AnimeGatewayException(statusCode: final int status) when status >= 400 => EndpointFailureClass.httpRejected,
    _ => EndpointFailureClass.corruptContent,
  };

  Future<_Registry> _loadRegistry() async {
    _checkOpen();
    final data = await _store.readRegistry();
    final registry = _Registry(
      data.isEmpty ? {'format': 1, 'repos': <String, Object?>{}, 'rules': <String, Object?>{}} : data,
    );
    await _finishCommit(registry, data);
    _checkOpen();
    return registry;
  }

  Future<T> _run<T>(Future<T> Function(_Registry registry) action, {bool distributing = false}) =>
      _store.withRegistry(() async {
        // 重放此前的登记或撤回失败时，不把本机故障记到本轮镜像上。
        final registry = distributing ? await commitPluginHubLocally(_loadRegistry) : await _loadRegistry();
        return action(registry);
      });

  AnimeWorkspacePort get _index => _repositoryIndex ?? (throw StateError('未配置动漫仓库列表'));

  // 其他句柄改 SQLite pin 时与图标交付的最终复核共用仓库锁。
  Future<void> saveRepository(AnimePluginRepo repo) => _run((_) => _index.savePluginRepo(repo));

  Future<List<AnimePluginRepo>> listRepositories() => _run((_) => _index.listPluginRepos());

  /// 用户主动检查时逐仓执行。单仓失败仍保留原目录，后续仓库独立核验，不自动安装。
  Future<Map<String, AnimeRepoRefreshStatus>> refreshAllRepos({
    bool Function()? isCurrent,
    Iterable<AnimePluginRepo>? expected,
  }) async {
    final confirmed = expected == null ? null : {for (final repo in expected) repo.repoId: jsonEncode(repo)};
    final result = <String, AnimeRepoRefreshStatus>{};
    for (final repo in await listRepositories()) {
      final id = repo.repoId;
      if (!repo.enabled ||
          repo.trust == AnimeExtensionTrust.userImported ||
          confirmed != null && confirmed[id] != jsonEncode(repo) ||
          isCurrent?.call() == false) {
        result[id] = AnimeRepoRefreshStatus.skipped;
        continue;
      }
      try {
        await fetchRepository(id, repo.url, existing: repo, checkIdentity: (_) {
          if (isCurrent?.call() == false) throw const AnimeGatewayException(AnimeGatewayError.cancelled);
        });
        result[id] = AnimeRepoRefreshStatus.refreshed;
      } catch (error, stack) {
        if (error is! AnimeGatewayException && error is! FormatException) {
          campusLog('[Anime] action=refreshRepository errorType=${error.runtimeType}\n$stack');
        }
        result[id] = switch (error) {
          AnimeGatewayException(code: AnimeGatewayError.denied) => AnimeRepoRefreshStatus.denied,
          AnimeGatewayException(code: AnimeGatewayError.cancelled) => AnimeRepoRefreshStatus.skipped,
          FormatException() || AnimePluginDigestMismatch() => AnimeRepoRefreshStatus.invalid,
          _ => AnimeRepoRefreshStatus.failed,
        };
      }
    }
    return result;
  }

  /// 先写移仓意向再动安装槽与 SQLite。重加同名仓库时不得把遗留扩展交给其他签名者。
  Future<void> removePluginRepo(String repoId, {AnimePluginRepo? expected}) => _run((registry) async {
    _id(repoId);
    if (expected != null) {
      final actual = (await _index.listPluginRepos()).where((item) => item.repoId == repoId).firstOrNull;
      if (actual == null || jsonEncode(actual) != jsonEncode(expected)) throw StateError('仓库已变化');
    }
    _checkOpen();
    // 先从移除意向剔除大信封，避免注册表接近容量上限时连移除也无法提交。
    final old = registry.repos[repoId];
    if (old != null) _object(old).remove('envelope');
    final data = {...registry.json, 'removal': repoId};
    await _store.writeRegistry(data);
    await _finishCommit(registry, data);
  });

  Future<void> _finishRemoval(_Registry registry, String repoId) async {
    for (final entry in _pending.entries) {
      if (entry.value.repo == repoId && !entry.key.isCompleted) entry.key.complete();
    }
    final ids = _grants.entries.where((e) => e.value.repo == repoId).map((e) => e.key).toList();
    ids.forEach(_changed);
    final old = registry.repos.remove(repoId);
    final latest = <String, Object?>{};
    for (final id in await _store.list()) {
      if (!await _store.detach(id, repoId: repoId)) continue;
      if (old != null) latest[id] = _object(_object(old)['latest'])[id];
    }
    if (old != null && latest.isNotEmpty) {
      final row = _object(old);
      registry.detached[repoId] = {
        'identity': AnimeRepoKey._identity(AnimeRepoKey._read(row['pin'])),
        'version': row['version'],
        'digest': row['digest'],
        'latest': latest,
      };
    }
    await _repositoryIndex?.deletePluginRepo(repoId);
  }

  // 身份、目录和待办一次原子替换。进程中断后，任何查询或启用都先重放撤回和登记。
  Future<void> _finishCommit(_Registry registry, _Json data) async {
    if (data.containsKey('removal')) {
      await _finishRemoval(registry, _id(data['removal']));
      return _store.writeRegistry(registry.json);
    }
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

  /// [人工决策-2026-12-24 17:20:00] 从信封读取候选公钥。预览必须先验签且不落盘，
  /// 只有用户确认后才按仓库 ID 同时固定 keyId 和公钥。后续刷新不再从网络取信任身份。
  Future<AnimeExtensionRepoPreview> inspectExtensionRepo(Uri url, {String? expectedFingerprint}) =>
      _request('', (cancel) async {
        if (url.hasQuery || url.toString().length > 2048) throw _invalid;
        final expected = expectedFingerprint == null ? null : MangaRepoSigningKey.normalizeFingerprint(expectedFingerprint);
        if (expectedFingerprint != null && expected == null) throw const FormatException('公钥指纹格式无效');
        final distribution = PluginHubDistribution.anime(_routeHub, url, preview: true, workspaceId: _workspaceId);
        if (distribution.isOfficial && expected != null && expected != kOfficialPluginHubPinnedKeyHex) throw _invalid;
        return _download(distribution, url, _maxEnvelope, cancel, (data) async {
          final bytes = data.asUnmodifiableView();
          final preview = await _inspect(bytes, url, expected, distribution);
          await _authorize(cancel);
          // 预览不落盘。确认时复核同一份目录，撤权再开启也不能沿用旧预览。
          _previews[preview.repo] = (bytes: bytes, generation: _authGeneration);
          return preview;
        }, purpose: PluginHubPurpose.catalog);
      });

  Future<AnimeExtensionRepoPreview> _inspect(Uint8List bytes, Uri url, String? expected,
      PluginHubDistribution distribution) async {
    final _Json envelope;
    try {
      envelope = _object(jsonDecode(utf8.decode(bytes)));
    } on FormatException {
      throw _invalid;
    }
    AnimeRepoKey? key;
    String? fingerprint;
    if (envelope.containsKey('signers')) {
      final signers = envelope['signers'];
      if (signers is! List<Object?> || signers.length != 1) throw _invalid;
      key = AnimeRepoKey._read(signers.single) ?? (throw _invalid);
      fingerprint = MangaRepoSigningKey(keyId: key.keyId, publicKey: key.publicKey).fingerprint;
    }
    if (expected != null && fingerprint != expected) throw const FormatException('仓库签名指纹与预期不一致');
    if (distribution.isOfficial && (fingerprint != kOfficialPluginHubPinnedKeyHex ||
        key?.keyId != kOfficialPluginHubKeyId)) {
      throw _invalid;
    }
    final catalog = await _open(distribution.isOfficial ? kOfficialPluginHubAnimeRepoId : null, bytes, key, distribution);
    await _run((registry) async {
      final id = catalog.repoId;
      final prior = registry.repos[id] ?? registry.detached[id];
      if (registry.repos.containsKey(id)) {
        await _distribution(registry, id, uri: url, pinnedKey: key);
      } else if (prior != null && _object(prior)['identity'] != AnimeRepoKey._identity(key)) {
        throw StateError('仓库签名身份冲突');
      }
      final previous = prior == null ? null : _object(prior);
      catalog.checkVersion(previous, _digest(bytes), distribution);
      catalog.checkExpiry(_now());
      if (previous != null) catalog.advance(previous['latest']);
    }, distributing: true);
    final repo = AnimePluginRepo(
      repoId: catalog.repoId,
      url: url,
      name: catalog.name,
      updatedAt: _now().toUtc(),
      trust: key == null ? AnimeExtensionTrust.officialSigned : AnimeExtensionTrust.thirdPartyPinned,
      pinnedPublicKey: key?.publicKey,
      enabled: true,
    );
    return AnimeExtensionRepoPreview(
      repo: repo,
      keyId: key?.keyId,
      fingerprint: fingerprint,
      version: catalog.version,
      pluginCount: catalog.current.length,
    );
  }

  // 签名回调只接收公钥，另核对唯一 keyId，禁止夹带其他签名换标识。
  void _checkSigner(_Json envelope, AnimeRepoKey key) {
    final signatures = envelope['signatures'];
    if (envelope.containsKey('signers')) {
      final signers = envelope['signers'];
      if (signers is! List<Object?> || signers.length != 1) throw _invalid;
      final signer = AnimeRepoKey._read(signers.single);
      if (signer?.keyId != key.keyId || signer?.publicKey != key.publicKey) throw _invalid;
    }
    if (signatures is! List<Object?> || signatures.length != 1 || _object(signatures.single)['keyId'] != key.keyId) {
      throw _invalid;
    }
  }

  Future<_Catalog> _open(String? repoId, Uint8List bytes, AnimeRepoKey? key, PluginHubDistribution distribution) async {
    try {
      // jsonDecode 会接受 UTF-8 BOM，但原始字节必须可按原样回读并匹配摘要。
      if (bytes.length > _maxEnvelope || bytes.isEmpty || bytes.first == 0xef) throw _invalid;
      if (key != null) _checkSigner(_object(jsonDecode(utf8.decode(bytes))), key);
      final payload = await _verify(bytes, pinnedPublicKeyBase64: key?.publicKey).timeout(_timeout);
      if (payload.length > 1 << 20) throw _invalid;
      return _Catalog(_object(jsonDecode(utf8.decode(payload))), repoId, _now().toUtc(), distribution);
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
  }) => _refresh(repoId, envelope, pinnedKey, registration, checkIdentity);

  Future<void> _refresh(String repoId, Uint8List envelope, AnimeRepoKey? pinnedKey,
      AnimePluginRepo? registration, void Function(AnimeRepoKey?)? checkIdentity,
      {PluginHubDistribution? distribution, Completer<void>? cancel}) async {
    _id(repoId);
    if (envelope.length > _maxEnvelope) throw _invalid;
    final bytes = Uint8List.fromList(envelope).asUnmodifiableView();
    await _run((registry) async {
      final old = registry.repos.containsKey(repoId) ? _object(registry.repos[repoId]) : null;
      if (old == null && registry.repos.length >= _repoLimit) throw StateError('动漫仓库已满');
      if (old != null && !old.containsKey('pin')) throw _invalid;
      final key = old == null ? pinnedKey : AnimeRepoKey._read(old['pin']);
      final retained = registry.detached.remove(repoId);
      final previous = old ?? (retained == null ? null : _object(retained));
      if (retained != null && _object(retained)['identity'] != AnimeRepoKey._identity(key)) {
        throw StateError('仓库签名身份冲突');
      }
      if (pinnedKey != null && (key?.keyId != pinnedKey.keyId || key?.publicKey != pinnedKey.publicKey)) {
        throw StateError('仓库签名身份冲突');
      }
      final origin = distribution?.canonicalCatalogUrl;
      final checked = await _distribution(registry, repoId,
          uri: origin == null ? registration?.url : Uri.parse(origin), pinnedKey: pinnedKey);
      final catalog = await _open(repoId, bytes, key, checked);
      final digest = _digest(bytes);
      catalog.checkVersion(previous, digest, checked);
      catalog.checkExpiry(_now());
      if (previous == null) {
        // 索引丢失时不能把遗留授权迁移给自称同一 repoId 的新签名者。
        for (final id in await _store.list()) {
          if ((await _store.read(id))?.repoId == repoId) {
            throw StateError('仓库身份记录丢失，请先卸载遗留扩展');
          }
        }
      }
      registry.repos[repoId] = {
        'catalogUrl': ?checked.canonicalCatalogUrl,
        'registered': registration != null || registry.indexed?.containsKey(repoId) == true,
        'pin': key == null ? null : {'keyId': key.keyId, 'publicKey': key.publicKey},
        'version': catalog.version,
        'digest': digest,
        'envelope': utf8.decode(bytes),
        'latest': catalog.advance(previous == null ? const <String, Object?>{} : previous['latest']),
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
      if (cancel != null) await _authorize(cancel);
      Future<void> commit() async {
        _checkOpen();
        checkIdentity?.call(key);
        if (cancel != null) _checkRequest(cancel);
        await _store.writeRegistry(data, beforeCommit: () {
          if (cancel != null) _checkRequest(cancel);
          catalog.checkExpiry(_now());
        });
        await _finishCommit(registry, data);
      }
      if (distribution == null) return commit();
      await commitPluginHubLocally(commit);
    }, distributing: distribution != null);
  }

  Future<void> fetchRepository(
    String repoId,
    Uri uri, {
    AnimeRepoKey? pinnedKey,
    AnimePluginRepo? registration,
    AnimePluginRepo? existing,
    void Function(AnimeRepoKey?)? checkIdentity,
  }) => _request(repoId, (cancel) async {
    _id(repoId);
    if (registration != null && (registration.url != uri || registration.repoId != repoId)) throw _invalid;
    final distribution = await _run((registry) => _distribution(registry, repoId,
        uri: uri, pinnedKey: pinnedKey, existing: existing));
    final preview = registration == null ? null : _previews[registration];
    if (preview != null) {
      _previews[registration!] = null;
      if (preview.generation != _authGeneration) throw const AnimeGatewayException(AnimeGatewayError.cancelled);
      return _refresh(repoId, preview.bytes, pinnedKey, registration, checkIdentity, cancel: cancel);
    }
    await _download(distribution, uri, _maxEnvelope, cancel, (bytes) =>
        _refresh(repoId, bytes, pinnedKey, registration, checkIdentity, distribution: distribution, cancel: cancel),
        purpose: PluginHubPurpose.catalog);
  });

  // 只有 SQLite 的规范目录、公钥和签名注册表同时匹配，才允许按插件中心身份改写传输地址。
  Future<PluginHubDistribution> _distribution(_Registry registry, String repoId, {
    Uri? uri, AnimeRepoKey? pinnedKey, AnimePluginRepo? existing,
  }) async {
    final raw = registry.repos[repoId];
    final row = raw == null ? null : _object(raw);
    if (row != null && !row.containsKey('pin')) throw _invalid;
    final key = row == null ? pinnedKey : AnimeRepoKey._read(row['pin']);
    final index = _repositoryIndex;
    if (index != null) registry.indexed ??= {for (final item in await index.listPluginRepos()) item.repoId: item};
    final repo = registry.indexed?[repoId];
    final recorded = row?['catalogUrl'];
    if (recorded != null) checkPluginHubRawUrl(_string(recorded));
    if (repo != null) {
      if (row == null || uri != null && uri != repo.url || repo.trust == AnimeExtensionTrust.userImported ||
          repo.pinnedPublicKey != key?.publicKey) {
        throw _invalid;
      }
    } else if (row != null && (row['registered'] == true ||
        index != null && row['registered'] != false && key != null)) {
      // 旧版固定仓库没有标记。不能把 SQLite 身份丢失的已登记仓库降为本机导入。
      throw _invalid;
    }
    if (existing != null && (row == null || uri != existing.url || repoId != existing.repoId ||
        existing.pinnedPublicKey != key?.publicKey || repo == null && recorded != existing.url.toString())) {
      throw _invalid;
    }
    if (pinnedKey != null && (pinnedKey.keyId != key?.keyId || pinnedKey.publicKey != key?.publicKey)) {
      throw _invalid;
    }
    final url = repo?.url ?? uri ?? (recorded == null ? null : Uri.parse(_string(recorded)));
    if (recorded != null && recorded != url.toString()) throw _invalid;
    return PluginHubDistribution.anime(_routeHub, url, workspaceId: _workspaceId, keyId: key?.keyId, publicKey: key?.publicKey,
        repoId: repoId);
  }

  Future<(_Catalog, PluginHubDistribution)> _cached(_Registry registry, String repoId) async {
    final distribution = await _distribution(registry, repoId);
    final row = _object(registry.repos[repoId]);
    final bytes = utf8.encode(_string(row['envelope']));
    if (!row.containsKey('pin') || _digest(bytes) != row['digest']) throw _invalid;
    final catalog = await _open(repoId, bytes, AnimeRepoKey._read(row['pin']), distribution);
    if (catalog.version != row['version'] || catalog.version < distribution.minimumVersion) throw _invalid;
    catalog.checkExpiry(_now());
    final history = _object(row['latest']);
    for (final item in catalog.current.values) {
      final latest = _object(history[item.id]);
      if (latest['version'] != item.version || latest['sha256'] != item.sha256) throw _invalid;
    }
    return (catalog, distribution);
  }

  Future<List<AnimeCatalogPlugin>> catalog(String repoId) =>
      _run((registry) async => List.unmodifiable((await _cached(registry, repoId)).$1.current.values));

  Future<int> verifiedCatalogVersion(String repoId) =>
      _run((registry) async => (await _cached(registry, repoId)).$1.version);

  Future<void> probeCatalog(String repoId, EndpointHubMirrorId mirror, Future<void> cancel) async {
    final generation = _authGeneration;
    final entry = await _store.withRegistry(() => _iconCatalog(repoId));
    if (entry == null) throw _invalid;
    await entry.distribution.probeCatalog(mirror, cancel, authGeneration: generation, classify: _classify,
      request: (uri, timeout, signal, progress) => _request(repoId, (stop) async {
        unawaited(signal.then((_) { if (!stop.isCompleted) stop.complete(); }));
        if (generation != _authGeneration || !await _iconCurrent(repoId, entry)) {
          throw const AnimeGatewayException(AnimeGatewayError.cancelled);
        }
        final bytes = await _fetch(uri, _maxEnvelope, stop, timeout, progress: progress);
        await _run((registry) async {
          _checkRequest(stop);
          if (!await _iconCurrent(repoId, entry)) throw const AnimeGatewayException(AnimeGatewayError.cancelled);
          final old = _object(registry.repos[repoId]);
          final catalog = await _open(repoId, bytes, AnimeRepoKey._read(old['pin']), entry.distribution);
          catalog.checkVersion(old, _digest(bytes), entry.distribution);
          catalog.checkExpiry(_now());
          catalog.advance(old['latest']);
          _checkRequest(stop);
        }, distributing: true);
      }),
    );
  }

  Future<(AnimeCatalogPlugin, PluginHubDistribution)> _offer(_Registry registry, String repoId, String id) async {
    final (catalog, distribution) = await _cached(registry, repoId);
    final item = catalog.current[id];
    if (item == null || item.minAppBuild > appBuild) throw StateError('没有兼容的动漫扩展版本');
    return (item, distribution);
  }

  static (Uri, AnimeExtensionTrust, String?)? _pin(AnimePluginRepo? repo) =>
      repo == null ? null : (repo.url, repo.trust, repo.pinnedPublicKey);

  // 仅在仓库锁内复用同一代已验签目录。每个目录至多 200 项，不在缓存里保留注册表或信封。
  Future<_IconCatalog?> _iconCatalog(String repoId) async {
    final revision = await _store.registryRevision();
    final prior = _iconCatalogs.remove(repoId);
    if (prior != null && prior.revision == revision) {
      prior.catalog.checkExpiry(_now());
      _iconCatalogs[repoId] = prior;
      return prior;
    }
    final registry = await _loadRegistry();
    if (!registry.repos.containsKey(repoId)) return null;
    final (catalog, distribution) = await _cached(registry, repoId);
    if (revision != await _store.registryRevision()) return null;
    _checkOpen();
    if (_iconCatalogs.length >= _iconCatalogLimit) _iconCatalogs.remove(_iconCatalogs.keys.first);
    return _iconCatalogs[repoId] = (
      revision: revision, catalog: catalog, distribution: distribution, pin: _pin(registry.indexed?[repoId]),
    );
  }

  Future<bool> _iconCurrent(String repoId, _IconCatalog entry) async {
    final index = _repositoryIndex;
    if (index != null) {
      final lookup = _lookupRepo;
      final repo = lookup != null
          ? await lookup(repoId)
          : (await index.listPluginRepos()).where((item) => item.repoId == repoId).firstOrNull;
      if (_pin(repo) != entry.pin) return false;
    }
    entry.catalog.checkExpiry(_now());
    return entry.revision == await _store.registryRevision();
  }

  Future<Uint8List?> resolvePluginIcon(String repoId, String pluginId, String expectedPackageSha, {
    Future<void>? cancel,
  }) => _request(repoId, (stop) async {
    if (cancel != null) {
      void abort() { if (!stop.isCompleted) stop.complete(); }
      unawaited(cancel.then((_) => abort(), onError: (Object _) => abort()));
    }
    final snapshot = await _store.withRegistry(() async {
      _checkRequest(stop);
      final entry = await _iconCatalog(repoId);
      if (entry == null) return null;
      final offer = entry.catalog.current[pluginId];
      if (offer == null) return null;
      final state = await _store.read(pluginId);
      final installed = state != null && state.repoId == repoId && !state.revoked ? state.current : null;
      if (installed?.iconBytes == null && (offer.iconUrl == null || offer.iconSha256 == null)) return null;
      if (!await _iconCurrent(repoId, entry)) return null;
      return (offer: offer, installed: installed, entry: entry);
    });
    if (snapshot == null) return null;
    final offer = snapshot.offer, installed = snapshot.installed;
    if (offer.sha256 != expectedPackageSha && installed?.sha256 != expectedPackageSha) return null;
    Future<Uint8List> decode(Uint8List bytes) async {
      _checkRequest(stop);
      if (animePluginIconExtension(bytes) == null) throw _invalid;
      try {
        await verifyMangaPluginIcon(bytes, cancel: stop.future);
      } catch (_, stack) {
        _checkRequest(stop);
        Error.throwWithStackTrace(_invalid, stack);
      }
      _checkRequest(stop);
      return bytes.asUnmodifiableView();
    }
    final local = installed?.iconBytes;
    final Uint8List bytes;
    if (local != null) {
      bytes = await decode(local);
    } else {
      final url = offer.iconUrl, digest = offer.iconSha256;
      if (url == null || digest == null || offer.sha256 != expectedPackageSha) return null;
      bytes = await _download(snapshot.entry.distribution, url, animePluginIconByteLimit, stop, (data) async {
        final verified = await decode(data);
        await _authorize(stop);
        return verified;
      }, digest: digest, purpose: PluginHubPurpose.icon);
    }
    return _store.withRegistry(() async {
      _checkRequest(stop);
      if (local != null) {
        final current = await _store.read(pluginId);
        if (current == null || current.revoked || current.repoId != repoId || current.current.sha256 != installed!.sha256) {
          return null;
        }
      }
      if (local == null) await _authorize(stop);
      if (!await _iconCurrent(repoId, snapshot.entry)) return null;
      _checkRequest(stop);
      return bytes;
    });
  });

  Future<void> install(
    String repoId,
    String pluginId, {
    Uint8List? bytes,
    AnimeSourceCheck? check,
    void Function(AnimeCatalogPlugin)? checkOffer,
  }) => _request(repoId, (cancel) async {
    if (bytes != null && bytes.length > animePluginByteLimit) throw _invalid;
    final AnimePluginPackage package;
    String? original;
    if (bytes == null) {
      final (offered, distribution) = await _run((registry) async {
        final (item, distribution) = await _offer(registry, repoId, pluginId);
        checkOffer?.call(item);
        final old = await _target(registry, pluginId, check);
        if (old != null && old.repoId != repoId) throw StateError('动漫扩展仓库不符');
        original = old?.package?.sha256;
        return (item, distribution);
      });
      package = await _download(distribution, offered.url, offered.size, cancel, (input) {
        final result = parseAnimePluginPackage(input);
        offered._checkPackage(result, appBuild);
        return result;
      }, digest: offered.sha256, purpose: PluginHubPurpose.package);
    } else {
      package = parseAnimePluginPackage(Uint8List.fromList(bytes));
    }
    await _run((registry) async {
      _checkRequest(cancel);
      final (item, _) = await _offer(registry, repoId, pluginId);
      checkOffer?.call(item);
      final old = await _target(registry, pluginId, check);
      // 下载期间可能已卸载或回滚，旧请求不能在完成后重新安装。
      if (bytes == null && old?.package?.sha256 != original) {
        throw StateError('动漫扩展已变化');
      }
      item._checkPackage(package, appBuild);
      if (bytes == null) await _authorize(cancel);
      _checkRequest(cancel);
      await _store.install(package, repoId: repoId, beforeCommit: () => _checkRequest(cancel));
      _changed(pluginId);
    });
  });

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
    final (offered, _) = await _offer(registry, repo, id);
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
      // [人工决策-2026-12-24 17:20:00] 首次导入启用，更新保留手动停用。公开请求头随规则保存。
      final previous = registry.rules[id];
      registry.rules[id] = {
        'rule': jsonDecode(exportRuleForShare(rule).json),
        'enabled': previous == null || _object(previous)['enabled'] == true,
      };
      ids.add(id);
    }
    if (registry.rules.length > animeKazumiRuleLimit) throw StateError('动漫规则数量已满');
    await _store.writeRegistry(registry.json);
    for (final (index, id) in ids.indexed) {
      _changed(id);
      if (!_closed && _object(registry.rules[id])['enabled'] == true && !rules[index].requiresNewerEngine) {
        cookieJar.rememberRule(id, rules[index]);
      }
    }
    return ids;
  });

  Future<AnimeInstalledSource?> _find(_Registry registry, String id) async {
    if (id.startsWith('kazumi:')) return registry.rules.containsKey(id) ? registry.imported(id) : null;
    final state = await _store.read(id);
    if (state == null) return null;
    final package = state.current;
    final repo = registry.repos[state.repoId];
    if (repo is _Json && !registry.checkedPins.contains(state.repoId)) {
      await _distribution(registry, state.repoId);
      final key = AnimeRepoKey._read(repo['pin']);
      if (key != null) _checkSigner(_object(jsonDecode(_string(repo['envelope']))), key);
      registry.checkedPins.add(state.repoId);
    }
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
      pinned: registry.pinned.contains(id),
      pending: state.pending,
      canRollback: repo != null && state.previous != null && state.previous!.manifest.minAppBuild <= appBuild,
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

  Future<Set<String>> _ids(_Registry registry) async => {...await _store.list(), ...registry.rules.keys};

  Future<List<AnimeInstalledSource>> installed() =>
      _run((registry) async => _sources(registry, registry.sorted(await _ids(registry))));

  Future<void> setSourceOrder(List<String> ids) async {
    final order = ids.toSet();
    if (order.length != ids.length) throw ArgumentError('来源顺序重复');
    await _run((registry) async {
      final installed = await _ids(registry);
      if (!installed.containsAll(order)) throw StateError('动漫来源已变化');
      registry.order
        ..clear()
        ..addAll(order);
      await _store.writeRegistry(registry.json);
    });
  }

  Future<void> pinSource(String id, [bool pinned = true]) => _run((registry) async {
    if (!(await _ids(registry)).contains(id)) throw StateError('动漫来源已变化');
    if (pinned ? registry.pinned.add(id) : registry.pinned.remove(id)) {
      await _store.writeRegistry(registry.json);
    }
  });

  Future<AnimeInstalledSource> requireEnabled(String id) => _run((registry) async {
    final source = await _installed(registry, id);
    _checkOpen();
    if (!source.enabled) throw StateError('动漫来源未启用');
    _grants.putIfAbsent(id, () => (repo: source.repoId, token: Object(), partition: newAnimeResolveSessionId()));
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
    registry.order.remove(id);
    registry.pinned.remove(id);
    if (id.startsWith('kazumi:')) {
      registry.rules.remove(id);
      await _store.writeRegistry(registry.json);
    } else {
      await _store.uninstall(id);
      _changed(id);
      registry.detached.removeWhere((_, value) {
        final latest = _object(_object(value)['latest'])..remove(id);
        return latest.isEmpty;
      });
      return _store.writeRegistry(registry.json);
    }
    _changed(id);
  });
}
