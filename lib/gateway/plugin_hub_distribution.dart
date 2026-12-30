import 'dart:async';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:superxd/domain/anime_catalog.dart' show AnimeCatalogFailure;
import 'package:superxd/domain/endpoint_route.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_remote_models.dart' show MangaRemoteException;
import 'package:superxd/gateway/endpoint_route_hub.dart';

/// 只有验签通过且目录低于可信水位才允许继续查下一镜像。保留业务层原有错误。
final class PluginHubRollback implements Exception {
  const PluginHubRollback(this.cause);
  final Object cause;
}

enum _Repository {
  manga(kOfficialPluginHubMangaCatalogUrl, 'SXD1-mangaplugin\n', kOfficialPluginHubMangaFloor),
  anime(kOfficialPluginHubAnimeCatalogUrl, 'SXD1-animeplugin\n', kOfficialPluginHubAnimeFloor);

  const _Repository(this.catalog, this.signatureDomain, this.floor);
  final String catalog, signatureDomain;
  final int floor;
}

/// 每次由仓库绑定构造。只重写实际发出的请求，不改信封、包地址或本地仓库 ID。
final class PluginHubDistribution {
  PluginHubDistribution.manga(EndpointRouteHub? hub, Uri? url, {String? keyId, String? publicKey, bool preview = false})
    : this._(hub, _Repository.manga, url, keyId, publicKey, null, preview);

  PluginHubDistribution.anime(EndpointRouteHub? hub, Uri? url, {
    String? keyId, String? publicKey, String? repoId, bool preview = false,
  }) : this._(hub, _Repository.anime, url, keyId, publicKey, repoId, preview);

  PluginHubDistribution._(this._hub, this._type, Uri? url, String? keyId, String? publicKey, String? repoId, bool preview)
    : _catalog = url?.toString() {
    if (!isOfficial) return;
    if (preview && keyId == null && publicKey == null && repoId == null) return;
    if (keyId != kOfficialPluginHubKeyId || publicKey != kOfficialPluginHubPublicKey ||
        MangaRepoSigningKey(keyId: keyId!, publicKey: publicKey!).fingerprint != kOfficialPluginHubPinnedKeyHex ||
        _type == _Repository.anime && repoId != kOfficialPluginHubAnimeRepoId) {
      throw const FormatException('插件中心签名身份不符');
    }
  }

  final EndpointRouteHub? _hub;
  final _Repository _type;
  final String? _catalog;

  String? get canonicalCatalogUrl => _catalog;
  bool get isOfficial => _catalog == _type.catalog;
  int get minimumVersion => isOfficial ? _type.floor : 0;
  String get signatureDomain => _type.signatureDomain;

  String _resource(String raw, String? hash) {
    checkPluginHubRawUrl(raw);
    if (hash == null && raw != _catalog) throw const FormatException('仓库目录地址不符');
    if (!isOfficial) return raw;
    final base = _type == _Repository.anime ? '${kOfficialPluginHubCanonicalBase}anime/' : kOfficialPluginHubCanonicalBase;
    if (hash != null && (!RegExp(r'^[0-9a-f]{64}$').hasMatch(hash) ||
        raw != '${base}plugins/$hash.sxd${_type.name}' &&
        raw != '${base}icons/$hash.png' && raw != '${base}icons/$hash.webp')) {
      throw const FormatException('插件中心资源地址与摘要不符');
    }
    return raw.substring(kOfficialPluginHubCanonicalBase.length);
  }

  Future<T> run<T>(String rawUrl, {
    String? sha256,
    int authGeneration = 0,
    required Future<Uint8List> Function(Uri uri, Duration remaining) fetch,
    required FutureOr<T> Function(Uint8List bytes) verify,
    required EndpointFailureClass Function(Object error) classify,
    Duration timeout = const Duration(seconds: 30),
  }) async {
    final resource = _resource(rawUrl, sha256);
    final hub = isOfficial ? _hub : null;
    final elapsed = Stopwatch()..start();
    if (hub != null) await hub.ready;
    final preferred = hub?.preferredMirror;
    final candidates = isOfficial
        ? [?preferred, ...EndpointHubMirrorId.values.where((id) => id != preferred)]
        : <EndpointHubMirrorId?>[null];
    final kind = sha256 == null ? 'catalog' : resource.endsWith('.sxd${_type.name}') ? 'package' : 'icon';
    final generation = hub?.networkGeneration;
    (Object, StackTrace)? last;
    for (final (index, mirror) in candidates.indexed) {
      final remaining = timeout - elapsed.elapsed;
      if (remaining <= Duration.zero || hub?.networkGeneration != generation) break;
      final uri = Uri.parse(mirror == null ? resource : '${mirror.baseUrl}$resource');
      final key = hub?.mirrorKey(mirror!, '${_type.name}/$kind', packageRevision: sha256 ?? '', authGeneration: authGeneration);
      if (key != null && !hub!.tryBegin(key)) continue;
      final watch = Stopwatch()..start();
      var received = false;
      try {
        // 给后续候选保留时间。每一跳共用传入的余量，验签及本机提交不做超时重放。
        final bytes = await fetch(uri, remaining ~/ (candidates.length - index));
        watch.stop();
        received = true;
        if (sha256 != null && crypto.sha256.convert(bytes).toString() != sha256) {
          throw const FormatException('扩展资源摘要不符');
        }
        final result = await verify(bytes);
        if (key != null) {
          hub!.record(key, rttMs: watch.elapsedMilliseconds, statusCode: 200, evidence: EndpointEvidenceLevel.contentVerified);
        }
        return result;
      } catch (error, stack) {
        final category = error is PluginHubRollback ? EndpointFailureClass.rollbackDetected : classify(error);
        final failure = switch (category) {
          EndpointFailureClass.cancelled || EndpointFailureClass.policyDenied ||
          EndpointFailureClass.privateHostDenied || EndpointFailureClass.localQueueExhausted => category,
          _ when received && error is! PluginHubRollback => EndpointFailureClass.signatureOrHashInvalid,
          _ => category,
        };
        if (key != null) {
          final (status, retry) = switch (error) {
            MangaRemoteException() => (error.statusCode, error.retryAt),
            AnimeCatalogFailure() => (error.statusCode, error.statusCode == 429 ? hub!.retryAt(error.retryAfter) : null),
            _ => (received ? 200 : null, null),
          };
          hub!.record(key, rttMs: watch.elapsedMilliseconds, failureClass: failure, statusCode: status, retryAfter: retry);
        }
        last = (error is PluginHubRollback ? error.cause : error, stack);
        if (!failure.transient && error is! PluginHubRollback && !(sha256 != null && failure == EndpointFailureClass.notFound)) break;
      }
    }
    if (last != null) Error.throwWithStackTrace(last.$1, last.$2);
    throw StateError('插件中心线路暂不可用');
  }
}
