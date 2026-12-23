import 'dart:async';

import 'package:flutter/services.dart';

import 'package:superxd/domain/anime_media_resolve.dart';
import 'package:superxd/domain/campus_platform.dart';

final class DeviceAnimeMediaResolver implements AnimeMediaResolvePort {
  DeviceAnimeMediaResolver({required this.canResolve, this.allowHttpMedia = false});

  /// 组合根实时核对前台、联网模式和来源的 WebView 授权。仅本机禁止嗅探。
  final bool Function() canResolve;
  final bool allowHttpMedia;

  static const _channel = MethodChannel('superxd/anime_resolve');
  // 同一引擎只有一个原生通道。换页重建适配器时也须交接前一个窗口。
  static _Session? _active;
  static Future<void>? _closing;

  @override
  bool get isSupported => campusIsAndroid || campusIsIos || campusIsOhos;

  @override
  Future<AnimeMediaResolveOutcome> resolve(AnimeMediaResolveRequest request) {
    final session = _Session(this, request);
    final previous = _active;
    if (previous != null) _abort(previous, AnimeMediaResolveStatus.cancelled);
    _active = session;
    if (!isSupported) {
      session.finish(AnimeMediaResolveStatus.unsupported);
    } else if (!request.isValid) {
      session.finish(AnimeMediaResolveStatus.blocked);
    } else {
      // 挂好回执和总预算再发原生请求。等待旧窗口清库也计入本集预算。
      session.timer = Timer(request.timeout, () => _abort(session, AnimeMediaResolveStatus.timedOut));
      unawaited(_start(session));
    }
    return session.outcome.future;
  }

  Future<void> _start(_Session session) async {
    try {
      final closing = _closing;
      if (closing != null) await closing;
      if (_active != session) return;
      final request = session.request;
      if (!canResolve()) return session.finish(AnimeMediaResolveStatus.blocked);
      final remaining = request.timeout.inMilliseconds - session.watch.elapsedMilliseconds;
      if (remaining <= 0) return session.finish(AnimeMediaResolveStatus.timedOut);
      session.started = true;
      final reply = await _channel.invokeMethod<Object?>('resolve', {
        'sessionId': session.id,
        'episodePageUrl': request.episodePageUrl.toString(),
        'allowedHosts': request.allowedHosts.toList(),
        'userAgent': ?request.userAgent,
        'referer': ?request.referer?.removeFragment().toString(),
        'useLegacyIframeParser': request.useLegacyIframeParser,
        if (allowHttpMedia) 'allowHttpMedia': true,
        'timeoutMs': remaining,
        'observerScript': animeMediaObserverScript,
      });
      if (_active != session) return;
      if (reply is! Map<Object?, Object?> || reply['sessionId'] is! String) {
        return _abort(session, AnimeMediaResolveStatus.error);
      }
      if (reply['sessionId'] != session.id) return;
      if (!canResolve()) return session.finish(AnimeMediaResolveStatus.blocked);
      final status = AnimeMediaResolveStatus.values.firstWhere(
        (item) => item.name == reply['status'],
        orElse: () => AnimeMediaResolveStatus.error,
      );
      if (status != AnimeMediaResolveStatus.found) return session.finish(status);
      final raw = reply['candidates'];
      if (raw is! List<Object?>) return session.finish(AnimeMediaResolveStatus.error);
      final candidates = sanitizeAnimeResolveCandidates(raw, request: request, allowHttpMedia: allowHttpMedia);
      if (session.watch.elapsed >= request.timeout) return session.finish(AnimeMediaResolveStatus.timedOut);
      session.finish(candidates.isEmpty ? AnimeMediaResolveStatus.blocked : status, candidates);
    } on MissingPluginException {
      session.finish(AnimeMediaResolveStatus.unsupported);
    } on PlatformException catch (error) {
      session.finish(switch (error.code) {
        'BUSY' || 'ARGUMENT' => AnimeMediaResolveStatus.blocked,
        'UNAVAILABLE' => AnimeMediaResolveStatus.unsupported,
        _ => AnimeMediaResolveStatus.error,
      });
    } catch (_) {
      _abort(session, AnimeMediaResolveStatus.error);
    }
  }

  @override
  Future<void> cancel(String sessionId) async {
    final session = _active;
    if (session != null && session.owner == this && session.request.sessionId == sessionId) {
      _abort(session, AnimeMediaResolveStatus.cancelled);
      // Dart 结果立即取消，清除工作区时还要等原生清理回执或 _closeNative 超时。
      await _closing;
    }
  }

  static void _abort(_Session session, AnimeMediaResolveStatus status) {
    if (_active != session) return;
    session.finish(status);
    if (session.started) _closing = _closeNative(session.id);
  }

  static Future<void> _closeNative(String id) async {
    try {
      await _channel.invokeMethod<void>('cancel', {'sessionId': id}).timeout(const Duration(seconds: 3));
    } catch (_) {
      // 通道关闭或失联时原生仍有自己的超时与退后台清理，不能让调用者一直等回执。
    } finally {
      _closing = null;
    }
  }
}

final class _Session {
  _Session(this.owner, this.request);

  final DeviceAnimeMediaResolver owner;
  final AnimeMediaResolveRequest request;
  final String id = newAnimeResolveSessionId();
  final watch = Stopwatch()..start();
  final outcome = Completer<AnimeMediaResolveOutcome>();
  Timer? timer;
  bool started = false;

  void finish(AnimeMediaResolveStatus status, [List<AnimeMediaCandidate> candidates = const []]) {
    if (DeviceAnimeMediaResolver._active != this) return;
    DeviceAnimeMediaResolver._active = null;
    timer?.cancel();
    watch.stop();
    outcome.complete(AnimeMediaResolveOutcome(
      status: status,
      candidates: candidates,
      elapsedMs: watch.elapsedMilliseconds,
      diagnosticCode: status == AnimeMediaResolveStatus.found ? null : status.name,
    ));
  }
}
