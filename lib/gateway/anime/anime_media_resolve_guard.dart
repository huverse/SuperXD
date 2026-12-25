import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'package:superxd/domain/anime_media_resolve.dart';

/// 原生通道负责换集时的窗口交接。工作区在发起和交付时各核对一次授权。
final class AnimeMediaResolveGuard implements AnimeSourceVerificationPort {
  AnimeMediaResolveGuard(this._delegate, {required this._canResolve});

  final AnimeMediaResolvePort? _delegate;
  final bool Function() _canResolve;
  static const _blocked = AnimeMediaResolveOutcome(status: AnimeMediaResolveStatus.blocked, elapsedMs: 0);
  static const _cancelled = AnimeMediaResolveOutcome(status: AnimeMediaResolveStatus.cancelled, elapsedMs: 0);

  ({String id, Completer<void> stop})? _active;
  final _stopping = <Future<void>>{};
  bool _closed = false;
  final _partition = newAnimeResolveSessionId();

  @override
  bool get isSupported => !_closed && (_delegate?.isSupported ?? false);

  @override
  Future<AnimeMediaResolveOutcome> resolve(AnimeMediaResolveRequest request) async {
    if (_closed) return _cancelled;
    if (!_canResolve() || !request.isValid) return _blocked;
    final delegate = _delegate;
    if (delegate == null || !delegate.isSupported) {
      return const AnimeMediaResolveOutcome(status: AnimeMediaResolveStatus.unsupported, elapsedMs: 0);
    }
    // 同一工作区、番源和验证会话才能复用无痕页。工作区清除时，下次观察换用新分区。
    final scope = sha256.convert(utf8.encode(jsonEncode([_partition, request.sourceId, request.cookie])));
    final scoped = AnimeMediaResolveRequest(
      sessionId: request.sessionId,
      episodePageUrl: request.episodePageUrl,
      allowedHosts: request.allowedHosts,
      sourceId: scope.toString(),
      cookie: request.cookie,
      userAgent: request.userAgent,
      referer: request.referer,
      useLegacyIframeParser: request.useLegacyIframeParser,
      timeout: request.timeout,
    );
    return _run(request.sessionId, () => delegate.resolve(scoped), _cancelled, _blocked);
  }

  @override
  Future<AnimeSourceVerification?> verifySource(Uri url, {String? sessionId, void Function()? onBackground}) async {
    final delegate = _delegate;
    if (!isSupported ||
        !_canResolve() ||
        delegate is! AnimeSourceVerificationPort ||
        campusPublicUrl(url.toString()) == null) {
      return null;
    }
    final id = sessionId ?? newAnimeResolveSessionId();
    return _run<AnimeSourceVerification?>(
      id,
      () => delegate.verifySource(url, sessionId: id, onBackground: onBackground),
      null,
      null,
    );
  }

  // 同一编号可以复用。按本次回执区分会话，旧请求不能移除新请求或交付迟到的候选或凭据。
  Future<T> _run<T>(String id, Future<T> Function() action, T cancelled, T blocked) async {
    _active?.stop.complete();
    final session = (id: id, stop: Completer<void>());
    _active = session;
    try {
      final result = await Future.any<T>([action(), session.stop.future.then((_) => cancelled)]);
      if (_active != session) return cancelled;
      return _canResolve() ? result : blocked;
    } finally {
      if (_active == session) _active = null;
    }
  }

  @override
  Future<void> cancel(String sessionId) async {
    final session = _active;
    if (session == null || session.id != sessionId) return;
    _active = null;
    session.stop.complete();
    final task = _delegate!.cancel(sessionId);
    _stopping.add(task);
    try {
      await task;
    } finally {
      _stopping.remove(task);
    }
  }

  Future<void> close() async {
    _closed = true;
    await Future.wait([..._stopping, if (_active case final session?) cancel(session.id)]);
  }
}
