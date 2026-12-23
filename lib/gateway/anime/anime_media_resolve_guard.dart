import 'dart:async';

import 'package:superxd/domain/anime_media_resolve.dart';

/// 原生通道负责换集时的窗口交接。工作区在发起和交付时各核对一次授权。
final class AnimeMediaResolveGuard implements AnimeMediaResolvePort {
  AnimeMediaResolveGuard(this._delegate, {required this._canResolve});

  final AnimeMediaResolvePort? _delegate;
  final bool Function() _canResolve;
  static const _blocked = AnimeMediaResolveOutcome(status: AnimeMediaResolveStatus.blocked, elapsedMs: 0);
  static const _cancelled = AnimeMediaResolveOutcome(status: AnimeMediaResolveStatus.cancelled, elapsedMs: 0);

  ({String id, Completer<AnimeMediaResolveOutcome> stop})? _active;
  final _stopping = <Future<void>>{};
  bool _closed = false;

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

    // 同一编号可以复用。按本次回执区分会话，旧请求不能移除新请求或交付迟到的候选。
    _active?.stop.complete(_cancelled);
    final session = (id: request.sessionId, stop: Completer<AnimeMediaResolveOutcome>());
    _active = session;
    try {
      final result = await Future.any([delegate.resolve(request), session.stop.future]);
      if (_active != session) return _cancelled;
      return _canResolve() ? result : _blocked;
    } finally {
      if (_active == session) _active = null;
    }
  }

  @override
  Future<void> cancel(String sessionId) async {
    final session = _active;
    if (session == null || session.id != sessionId) return;
    _active = null;
    session.stop.complete(_cancelled);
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
    await Future.wait([
      ..._stopping,
      if (_active case final session?) cancel(session.id),
    ]);
  }
}
