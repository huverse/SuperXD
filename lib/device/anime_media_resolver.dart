import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener, AppLifecycleState, WidgetsBinding;

import 'package:superxd/domain/anime_media_resolve.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/campus_platform.dart';

final class DeviceAnimeMediaResolver implements AnimeSourceVerificationPort {
  DeviceAnimeMediaResolver({required this.canResolve, this.allowHttpMedia = true});

  /// 组合根实时核对前台、联网模式和来源的 WebView 授权。
  final bool Function() canResolve;
  final bool allowHttpMedia;

  static const _channel = MethodChannel('superxd/anime_resolve');
  // 同一引擎只有一个原生通道。换页重建适配器时也须交接前一个窗口。
  static _Session? _active;
  static Future<void>? _closing;
  static bool _nativeHandlerAttached = false;

  static void _ensureNativeHandler() {
    if (_nativeHandlerAttached) return;
    _nativeHandlerAttached = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method != 'verifyBackgrounded') return null;
      final args = call.arguments;
      final id = args is Map<Object?, Object?> ? args['sessionId'] : null;
      final session = _active;
      if (session != null && session.interactive && id is String && id == session.id) {
        session.onBackground?.call();
      }
      return null;
    });
  }

  @override
  bool get isSupported => campusIsAndroid || campusIsIos || campusIsOhos;

  @override
  Future<AnimeMediaResolveOutcome> resolve(AnimeMediaResolveRequest request) {
    final session = _Session(this, request);
    _open(session);
    return session.outcome.future;
  }

  @override
  Future<AnimeSourceVerification?> verifySource(Uri url, {String? sessionId, void Function()? onBackground}) async {
    final request = AnimeMediaResolveRequest(sessionId: sessionId, episodePageUrl: url, allowedHosts: {url.host});
    final session = _Session(this, request, interactive: true, onBackground: onBackground);
    _open(session);
    await session.outcome.future;
    return session.verification;
  }

  void _open(_Session session) {
    _ensureNativeHandler();
    final previous = _active;
    if (previous != null) _abort(previous, AnimeMediaResolveStatus.cancelled);
    _active = session;
    if (!isSupported) {
      session.finish(AnimeMediaResolveStatus.unsupported);
    } else if (!session.request.isValid || !allowHttpMedia && session.request.episodePageUrl.scheme == 'http') {
      session.finish(AnimeMediaResolveStatus.blocked);
    } else {
      // 挂好回执和总预算再发原生请求。等待上一集交接也计入总预算。
      session.timer = Timer(session.timeout, () => _abort(session, AnimeMediaResolveStatus.timedOut));
      unawaited(_start(session));
    }
  }

  static int _lifecycleRank(AppLifecycleState? state) => switch (state) {
    AppLifecycleState.paused => 0,
    AppLifecycleState.hidden => 1,
    AppLifecycleState.inactive => 2,
    AppLifecycleState.resumed => 3,
    _ => -1,
  };

  // [人工决策-2026-12-24 17:20:00] 系统弹窗切焦点会先回送验证结果，稍后才通知 resumed。
  // 交接仍计入当前会话预算。若实际进入后台、撤权或取消，不再交付候选与凭据。
  Future<void> _waitForFocus(_Session session, {bool androidActivityReturn = false}) async {
    final changed = Completer<void>();
    var highest = _lifecycleRank(WidgetsBinding.instance.lifecycleState);
    final listener = AppLifecycleListener(
      onStateChange: (state) {
        if (changed.isCompleted) return;
        if (androidActivityReturn) {
          // Android 独立验证 Activity 关闭后宿主按 paused -> hidden -> inactive -> resumed 单调回升；
          // 若回程中发生退回后台（阶次回退或 detached），立即结束等待并由 canResolve 拒绝交付。
          final rank = _lifecycleRank(state);
          if (state == AppLifecycleState.resumed || state == AppLifecycleState.detached || rank < highest) {
            changed.complete();
          } else {
            highest = rank;
          }
        } else if (state != AppLifecycleState.inactive) {
          changed.complete();
        }
      },
    );
    Timer? handoff;
    if (androidActivityReturn) {
      handoff = Timer(const Duration(seconds: 3), () {
        if (!changed.isCompleted) changed.complete();
      });
    }
    try {
      await Future.any([changed.future, session.outcome.future.then((_) {})]);
    } finally {
      handoff?.cancel();
      listener.dispose();
    }
  }

  Future<void> _start(_Session session) async {
    try {
      final closing = _closing;
      if (closing != null) await closing;
      if (_active != session) return;
      final request = session.request;
      if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.inactive) {
        await _waitForFocus(session);
        if (_active != session) return;
      }
      if (!canResolve()) return session.finish(AnimeMediaResolveStatus.blocked);
      final remaining = session.timeout.inMilliseconds - session.watch.elapsedMilliseconds;
      if (remaining <= 0) return session.finish(AnimeMediaResolveStatus.timedOut);
      session.started = true;
      final reply = await _channel.invokeMethod<Object?>(session.interactive ? 'verifySource' : 'resolve', {
        'sessionId': session.id,
        'timeoutMs': remaining,
        if (session.interactive)
          'url': request.episodePageUrl.toString()
        else ...{
          'sourceId': ?request.sourceId,
          'cookie': ?request.cookie,
          'episodePageUrl': request.episodePageUrl.toString(),
          'allowedHosts': request.allowedHosts.toList(),
          'userAgent': ?request.userAgent,
          'referer': ?request.refererHeader,
          'useLegacyIframeParser': request.useLegacyIframeParser,
          'allowHttpMedia': allowHttpMedia,
          'observerScript': animeMediaObserverScript,
        },
      });
      if (_active != session) return;
      if (reply is! Map<Object?, Object?> || reply['sessionId'] is! String) {
        return _abort(session, AnimeMediaResolveStatus.error);
      }
      if (reply['sessionId'] != session.id) return;
      final lifecycle = WidgetsBinding.instance.lifecycleState;
      final androidReturn = session.interactive && campusIsAndroid;
      if (androidReturn
          ? lifecycle != null && lifecycle != AppLifecycleState.resumed && lifecycle != AppLifecycleState.detached
          : lifecycle == AppLifecycleState.inactive) {
        await _waitForFocus(session, androidActivityReturn: androidReturn);
        if (_active != session) return;
      }
      if (!canResolve()) return session.finish(AnimeMediaResolveStatus.blocked);
      final status = AnimeMediaResolveStatus.values.firstWhere(
        (item) => item.name == reply['status'],
        orElse: () => AnimeMediaResolveStatus.error,
      );
      if (status != AnimeMediaResolveStatus.found) {
        if (session.interactive && status != AnimeMediaResolveStatus.cancelled) {
          campusLog('[AnimeResolve] action=verify_source errorType=${status.name}');
        }
        return session.finish(status);
      }
      if (session.interactive) {
        if (session.watch.elapsed >= session.timeout) return session.finish(AnimeMediaResolveStatus.timedOut);
        session.verification = AnimeSourceVerification.fromReply(reply);
        return session.finish(session.verification == null ? AnimeMediaResolveStatus.error : status);
      }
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
  _Session(this.owner, this.request, {this.interactive = false, this.onBackground});

  final bool interactive;
  final void Function()? onBackground;
  AnimeSourceVerification? verification;
  Duration get timeout => interactive ? const Duration(minutes: 5) : request.timeout;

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
    outcome.complete(
      AnimeMediaResolveOutcome(
        status: status,
        candidates: candidates,
        elapsedMs: watch.elapsedMilliseconds,
        diagnosticCode: status == AnimeMediaResolveStatus.found ? null : status.name,
      ),
    );
  }
}
