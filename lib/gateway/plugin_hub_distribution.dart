import 'dart:async';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:superxd/domain/anime_catalog.dart' show AnimeCatalogFailure;
import 'package:superxd/domain/campus_http.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/endpoint_route.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_remote_models.dart' show MangaRemoteException;
import 'package:superxd/gateway/endpoint_route_hub.dart';

/// 只有验签通过且目录低于可信水位才允许继续查下一镜像。保留业务层原有错误。
final class PluginHubRollback implements Exception {
  const PluginHubRollback(this.cause);
  final Object cause;
}

enum PluginHubPurpose { catalog, package, icon }

// 本机写入故障不触发镜像切换，不影响验签状态，调用方仍收到原错误及堆栈。
final class _LocalFailure implements Exception {
  const _LocalFailure(this.cause);
  final Object cause;
}

Future<T> commitPluginHubLocally<T>(Future<T> Function() commit) async {
  try {
    return await commit();
  } on PluginHubRollback {
    rethrow;
  } catch (error, stack) {
    Error.throwWithStackTrace(_LocalFailure(error), stack);
  }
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
  PluginHubDistribution.manga(EndpointRouteHub? hub, Uri? url, {String? keyId, String? publicKey, bool preview = false, String? workspaceId})
    : this._(hub, _Repository.manga, url, keyId, publicKey, null, preview, workspaceId);

  PluginHubDistribution.anime(EndpointRouteHub? hub, Uri? url, {
    String? keyId, String? publicKey, String? repoId, bool preview = false, String? workspaceId,
  }) : this._(hub, _Repository.anime, url, keyId, publicKey, repoId, preview, workspaceId);

  PluginHubDistribution._(this._hub, this._type, Uri? url, String? keyId, String? publicKey, String? repoId,
      bool preview, this._workspaceId)
    : _catalog = url?.toString(),
      _workspaceGeneration = _workspaceId == null ? null : _hub?.workspaceGeneration(
          _type == _Repository.manga ? EndpointScope.mangaSource : EndpointScope.animeBangumi, _workspaceId) {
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
  final String? _catalog, _workspaceId;
  final int? _workspaceGeneration;

  String? get canonicalCatalogUrl => _catalog;
  bool get isOfficial => _catalog == _type.catalog;
  int get minimumVersion => isOfficial ? _type.floor : 0;
  String get signatureDomain => _type.signatureDomain;

  /// 复测只取指定镜像的签名目录。与正式分发共用冷却和验签记录，不提交也不回退。
  Future<void> probeCatalog(EndpointHubMirrorId mirror, Future<void> cancel, {
    required int authGeneration, required EndpointFailureClass Function(Object) classify,
    required Future<void> Function(Uri, Duration, Future<void>, EndpointProbeProgress) request,
    Duration budget = const Duration(seconds: 15),
  }) async {
    final hub = _hub;
    if (hub == null || !isOfficial) throw StateError('没有可测速的插件中心');
    final key = hub.mirrorKey(mirror, '${_type.name}/catalog', authGeneration: authGeneration,
        workspaceId: _workspaceId, workspaceGeneration: _workspaceGeneration);
    final uri = Uri.parse(mirror.baseUrl + _type.catalog.substring(kOfficialPluginHubCanonicalBase.length));
    final progress = EndpointProbeProgress();
    await hub.probe(key, host: uri.host, budget: budget, cancel: cancel, progress: progress,
        run: (remaining, stop) async {
      try {
        await request(uri, remaining, stop, progress);
        return const EndpointObservation(statusCode: 200, evidence: EndpointEvidenceLevel.contentVerified);
      } catch (error, stack) {
        if (error is _LocalFailure) {
          campusLog('[PluginHub] action=probeLocal errorType=${error.cause.runtimeType}\n$stack');
          return const EndpointObservation(failureClass: EndpointFailureClass.cancelled);
        }
        final category = error is PluginHubRollback ? EndpointFailureClass.rollbackDetected : classify(error);
        if (category != EndpointFailureClass.cancelled) {
          campusLog('[PluginHub] action=probeCatalog errorType=${error.runtimeType}\n$stack');
        }
        final (status, retry) = _responseInfo(error, hub);
        return EndpointObservation(statusCode: status, retryAfter: retry,
            failureClass: category == EndpointFailureClass.corruptContent ? EndpointFailureClass.signatureOrHashInvalid : category);
      }
    });
  }

  static (int?, DateTime?) _responseInfo(Object error, EndpointRouteHub hub, {bool received = false}) => switch (error) {
    MangaRemoteException() => (error.statusCode, error.retryAt),
    AnimeCatalogFailure() => (error.statusCode, error.statusCode == 429 ? hub.retryAt(error.retryAfter) : null),
    _ => (received ? 200 : null, null),
  };

  void validateResource(String raw, PluginHubPurpose purpose, {String? sha256}) {
    checkPluginHubRawUrl(raw);
    if (purpose == PluginHubPurpose.catalog) {
      if (sha256 != null || raw != _catalog) throw const FormatException('仓库目录地址不符');
      return;
    }
    if (sha256 == null || !RegExp(r'^[0-9a-f]{64}$').hasMatch(sha256)) {
      throw const FormatException('扩展资源摘要无效');
    }
    if (!isOfficial) return;
    final base = _type == _Repository.anime ? '${kOfficialPluginHubCanonicalBase}anime/' : kOfficialPluginHubCanonicalBase;
    final valid = purpose == PluginHubPurpose.package
        ? raw == '${base}plugins/$sha256.sxd${_type.name}'
        : raw == '${base}icons/$sha256.png' || raw == '${base}icons/$sha256.webp';
    if (!valid) throw const FormatException('插件中心资源用途、地址与摘要不符');
  }

  Future<T> run<T>(String rawUrl, {
    required PluginHubPurpose purpose,
    bool Function()? cancelled,
    String? sha256,
    int authGeneration = 0,
    required Future<Uint8List> Function(Uri uri, Duration remaining) fetch,
    required FutureOr<T> Function(Uint8List bytes) verify,
    required EndpointFailureClass Function(Object error) classify,
    Duration timeout = const Duration(seconds: 30),
  }) async {
    validateResource(rawUrl, purpose, sha256: sha256);
    final resource = isOfficial ? rawUrl.substring(kOfficialPluginHubCanonicalBase.length) : rawUrl;
    final hub = isOfficial ? _hub : null;
    final generation = hub?.networkGeneration;
    final elapsed = Stopwatch()..start();
    if (hub != null) await hub.ready;
    final preferred = hub?.preferredMirror;
    final candidates = isOfficial
        ? [?preferred, ...EndpointHubMirrorId.values.where((id) => id != preferred)]
        : <EndpointHubMirrorId?>[null];
    (Object, StackTrace)? last;
    for (final (index, mirror) in candidates.indexed) {
      final remaining = timeout - elapsed.elapsed;
      if (remaining <= Duration.zero || hub?.networkGeneration != generation) break;
      final uri = Uri.parse(mirror == null ? resource : '${mirror.baseUrl}$resource');
      final key = hub?.mirrorKey(mirror!, '${_type.name}/${purpose.name}', packageRevision: sha256 ?? '',
          authGeneration: authGeneration, workspaceId: _workspaceId, workspaceGeneration: _workspaceGeneration);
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
        if (error is _LocalFailure) {
          // 释放半开探测资格，保留本次尝试前的镜像读数。
          if (key != null) hub!.record(key, rttMs: 0, failureClass: EndpointFailureClass.cancelled);
          Error.throwWithStackTrace(error.cause, stack);
        }
        final category = cancelled?.call() == true ? EndpointFailureClass.cancelled :
            error is PluginHubRollback ? EndpointFailureClass.rollbackDetected : classify(error);
        final failure = switch (category) {
          EndpointFailureClass.cancelled || EndpointFailureClass.policyDenied ||
          EndpointFailureClass.privateHostDenied || EndpointFailureClass.localQueueExhausted => category,
          _ when received && error is! PluginHubRollback => EndpointFailureClass.signatureOrHashInvalid,
          _ => category,
        };
        if (key != null) {
          final (status, retry) = _responseInfo(error, hub!, received: received);
          hub.record(key, rttMs: watch.elapsedMilliseconds, failureClass: failure, statusCode: status, retryAfter: retry);
        }
        last = (error is PluginHubRollback ? error.cause : error, stack);
        if (!failure.transient && failure != EndpointFailureClass.rollbackDetected &&
            !(purpose != PluginHubPurpose.catalog && failure == EndpointFailureClass.notFound)) {
          break;
        }
      }
    }
    if (last != null) Error.throwWithStackTrace(last.$1, last.$2);
    throw StateError('插件中心线路暂不可用');
  }

  /// 分发仅接收完整 200。已知的错误和跳转直接退订，403/503 只为识别验证页读取前缀。
  static Future<({CampusHttpStreamHead head, Uint8List bytes})> readResponse(
    CampusHttp transport,
    Uri uri, {
    required Duration timeout,
    required int limit,
    required Uri logUri,
    required Future<void> cancel,
    required bool Function(CampusHttpStreamHead head) isChallenge,
    Map<String, String> headers = const {},
    EndpointProbeProgress? progress,
  }) async {
    final bytes = BytesBuilder(copy: false);
    CampusHttpStreamHead? rejected;
    try {
      progress?.sending();
      final response = await transport.sendStream(
        'GET', uri, timeout: timeout, cancel: cancel, logUri: logUri,
        headers: headers, limit: limit, prefixLimit: 16 << 10,
        onHeaders: (head) {
          final status = head.statusCode;
          final challenge = isChallenge(head);
          progress?.received(status, challenge: challenge);
          if (status == 200 && !challenge) return CampusHttpStreamDecision.accept;
          rejected = head;
          return !challenge && (status == 403 || status == 503)
              ? CampusHttpStreamDecision.prefix
              : CampusHttpStreamDecision.reject;
        },
        onChunk: bytes.add,
      );
      return (head: response.head, bytes: bytes.takeBytes());
    } catch (error, stack) {
      // 错误页断流不能抹去已收到的状态和挑战标记。调用方返回前还要复核原请求的取消信号。
      final head = rejected;
      if (head == null) rethrow;
      campusLog('[PluginHub] action=readErrorResponse status=${head.statusCode} errorType=${error.runtimeType}\n$stack');
      return (head: head, bytes: bytes.takeBytes());
    }
  }
}
