import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:http/http.dart' as http;

import 'package:superxd/domain/anime_bangumi_routes.dart';
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/campus_http.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/endpoint_route.dart';
import 'package:superxd/gateway/anime/anime_gateway_http.dart';
import 'package:superxd/gateway/endpoint_route_hub.dart';

/// 主动探测用固定公开样本，不读取用户的条目、图片缓存或番源会话。
final class AnimeBangumiCovers {
  AnimeBangumiCovers(this._hub, this._workspace, this._settings, this._allowed, this._client) {
    _hub.restoreSelection(_key(_current), selectionRevision: _revision, origin: _origin);
  }

  final EndpointRouteHub _hub;
  final String _workspace;
  final bool Function() _allowed;
  final http.Client Function()? _client;
  AnimeSettings _settings;
  AnimeSettings? _pendingRevoke;
  AnimeSettings get policy => _pendingRevoke ?? _settings;
  int _revision = 0;
  Completer<void> _epoch = Completer<void>();
  Future<void> get cancel => _epoch.future;
  AnimeCoverObservation? _record;
  int? _network;

  String get _current => _settings.allowCoverRelay && _settings.bangumiPinnedCoverCandidate == BangumiCandidate.wsrv
      ? BangumiCandidate.wsrv : BangumiCandidate.lain;
  EndpointSelectionOrigin get _origin => _settings.bangumiPinnedCoverCandidate == _current
      ? EndpointSelectionOrigin.manual : EndpointSelectionOrigin.auto;

  EndpointRouteKey _key(String id) => EndpointRouteKey(
    scope: EndpointScope.animeBangumi, serviceId: 'bangumi', operation: 'cover', protocol: 'https',
    groupId: 'cover', candidateId: id, networkGeneration: _hub.networkGeneration,
    workspaceId: _workspace, workspaceGeneration: _hub.workspaceGeneration(EndpointScope.animeBangumi, _workspace),
  );

  EndpointGroupSnapshot get snapshot {
    final group = _hub.snapshot(_key(_current), currentCandidateId: _current,
        label: '封面', declared: bangumiCoverCandidates);
    if (policy.allowCoverRelay) return group;
    // 关闭中继后，旧错误不能阻止再次点选授权。原图床的读数与限流窗口继续有效。
    final native = group.candidates.first, relay = group.candidates.last;
    return EndpointGroupSnapshot(
      scope: group.scope, serviceId: group.serviceId, groupId: group.groupId, label: group.label,
      currentKey: group.currentKey, currentCandidateId: _current, selectionOrigin: _origin,
      selectionRevision: _revision, lastProbedAt: native.probedAt, candidates: [
        native,
        EndpointCandidateSnapshot(candidateId: relay.candidateId, label: relay.label, host: relay.host),
      ],
    );
  }

  void Function() beginRevocation(AnimeSettings next) {
    final current = policy;
    final restricts = (current.allowCoverRelay && !next.allowCoverRelay) ||
        (current.bangumiHostMode != AnimeBangumiHostMode.official && next.bangumiHostMode == AnimeBangumiHostMode.official);
    if (!restricts) return () {};
    _pendingRevoke = next;
    invalidate();
    return () {
      if (identical(_pendingRevoke, next)) {
        _pendingRevoke = null;
        invalidate();
      }
    };
  }

  void configure(AnimeSettings next) {
    final hadPending = _pendingRevoke != null;
    _pendingRevoke = null;
    if (!hadPending &&
        next.bangumiHostMode == _settings.bangumiHostMode &&
        next.bangumiPinnedCoverCandidate == _settings.bangumiPinnedCoverCandidate &&
        next.allowCoverRelay == _settings.allowCoverRelay) {
      return;
    }
    final previous = _current, origin = _origin;
    _settings = next;
    invalidate();
    if (previous != _current || origin != _origin) {
      _hub.select(_key(_current), origin: _origin, previousCandidateId: previous, selectionRevision: ++_revision);
    }
  }

  void invalidate() {
    _epoch.complete();
    _epoch = Completer<void>();
    _record = null;
    _hub.onBindingsChanged();
  }

  bool allowTarget(Uri target) => allowAnimePoster(target, policy);

  bool canSend(Uri target) {
    if (!allowTarget(target)) return false;
    final route = bangumiCoverCandidates.where((c) => c.$3 == target.authority).firstOrNull;
    return route == null || !_hub.isRateLimited(_key(route.$1));
  }

  // ImageProvider 可能长期留在内存缓存。回调仅弱引用工作区，且只接受同一轮权限和网络下的结果。
  AnimeCoverObservation get onNetwork {
    if (_network != _hub.networkGeneration) {
      _record = null;
      _network = _hub.networkGeneration;
    }
    return _record ??= _report(WeakReference(this), _epoch, _hub.networkGeneration);
  }

  static AnimeCoverObservation _report(WeakReference<AnimeBangumiCovers> owner, Completer<void> epoch, int network) =>
      (target, elapsed, failure, status, retryAfter) {
    final covers = owner.target;
    if (covers == null || epoch.isCompleted || covers._hub.networkGeneration != network ||
        !covers._allowed() || !covers.allowTarget(target)) {
      return;
    }
    final route = bangumiCoverCandidates.where((c) => c.$3 == target.authority).firstOrNull;
    if (route == null) return;
    final key = covers._key(route.$1);
    covers._hub.record(key, rttMs: elapsed.inMilliseconds, label: route.$2, host: route.$3,
        failureClass: failure, statusCode: status, retryAfter: status == 429 ? covers._hub.retryAt(animeRetryAfter(retryAfter)) : null,
        evidence: failure == EndpointFailureClass.none ? EndpointEvidenceLevel.contentVerified : EndpointEvidenceLevel.none);
  };

  static final _sample = Uri.parse('https://lain.bgm.tv/r/800/pic/cover/l/13/c5/400602_ZI8Y9.jpg');
  static const _cancelled = EndpointObservation(failureClass: EndpointFailureClass.cancelled);

  Future<void> probe(String id, Future<void> stop) async {
    if (!BangumiCandidate.coverIds.contains(id)) return;
    final target = id == BangumiCandidate.lain ? _sample : animeCoverRelayUri(_sample)!;
    final epoch = _epoch;
    bool active() => !epoch.isCompleted && _allowed() && allowTarget(target);
    if (!active()) return;
    final progress = EndpointProbeProgress();
    final end = Completer<void>();
    void abort(Object? _) {
      if (!end.isCompleted) end.complete();
    }
    final subscriptions = [for (final signal in [stop, epoch.future]) signal.asStream().listen(abort, onError: abort)];
    try {
      await _hub.probe(_key(id), host: target.host, budget: const Duration(seconds: 6),
          cancel: end.future, progress: progress, run: (remaining, cancel) async {
        if (!active()) return _cancelled;
        final client = _client?.call();
        final transport = client == null ? CampusHttp.publicOnly('AnimeCover') : CampusHttp('AnimeCover', client: client);
        try {
          progress.sending();
          // 样本必须由该站直接提供，拒绝所有重定向，避免把别站的读数记给首站。
          final bytes = BytesBuilder(copy: false);
          DateTime? retry;
          final response = await transport.sendStream('GET', target, timeout: remaining, limit: 1 << 20,
              logUri: Uri(path: '/cover_probe'), cancel: cancel, prefixLimit: 8192, onChunk: bytes.add, onHeaders: (head) {
            final status = head.statusCode;
            if (status == 429) retry = _hub.retryAt(animeRetryAfter(animeHeader(head.headers, 'retry-after')));
            final challenge = animeChallengeHeader(head.headers);
            progress.received(status, challenge: challenge, retryAfter: retry);
            if (challenge) return CampusHttpStreamDecision.reject;
            if (status == 503) return CampusHttpStreamDecision.prefix;
            return status == 200 ? CampusHttpStreamDecision.accept : CampusHttpStreamDecision.reject;
          });
          if (!active()) return _cancelled;
          final head = response.head, status = head.statusCode;
          final data = bytes.takeBytes();
          final challenge = animeChallengeHeader(head.headers) || data.isNotEmpty &&
              animeRequiresVerification(status, head.headers,
                  utf8.decode(Uint8List.sublistView(data, 0, data.length.clamp(0, 8192)), allowMalformed: true));
          if (status != 200 || challenge) {
            final error = AnimeGatewayException(status == 429 ? AnimeGatewayError.rateLimited : AnimeGatewayError.http,
                statusCode: status, requiresVerification: challenge);
            return EndpointObservation(statusCode: status, failureClass: error.failureClass, retryAfter: retry);
          }
          await _decodeSample(data);
          return active() ? const EndpointObservation(statusCode: 200, evidence: EndpointEvidenceLevel.contentVerified)
              : _cancelled;
        } catch (error, stack) {
          if (!active() || error is http.RequestAbortedException) return _cancelled;
          campusLog('[AnimeCover] action=probe errorType=${error.runtimeType}\n$stack');
          return EndpointObservation(failureClass: switch (error) {
            CampusHttpPrivateAddress() => EndpointFailureClass.privateHostDenied,
            TimeoutException() => EndpointFailureClass.timeout,
            http.ClientException() || SocketException() || TlsException() || HttpException() => EndpointFailureClass.transportError,
            _ => EndpointFailureClass.corruptContent,
          });
        } finally {
          transport.close();
        }
      });
    } finally {
      for (final subscription in subscriptions) {
        await subscription.cancel();
      }
    }
  }

  static Future<void> _decodeSample(Uint8List bytes) async {
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    ui.ImageDescriptor? image;
    ui.Codec? codec;
    try {
      image = await ui.ImageDescriptor.encoded(buffer);
      if (image.width * image.height > (4 << 20)) throw const FormatException('封面过大');
      codec = await image.instantiateCodec(targetWidth: 48, targetHeight: 48);
      (await codec.getNextFrame()).image.dispose();
    } finally {
      codec?.dispose();
      image?.dispose();
      buffer.dispose();
    }
  }
}
