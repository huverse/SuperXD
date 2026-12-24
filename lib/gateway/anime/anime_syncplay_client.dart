import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/gateway/anime/anime_gateway_http.dart';

typedef _Json = Map<String, dynamic>;

enum SyncPlayFailure { closed, timeout, transport, tls, protocol, rejected }

final class SyncPlayException implements Exception {
  const SyncPlayException(this.failure);
  final SyncPlayFailure failure;

  @override
  String toString() => 'SyncPlayException(${failure.name})';
}

const _closed = SyncPlayException(SyncPlayFailure.closed);
const _protocol = SyncPlayException(SyncPlayFailure.protocol);
const _timeout = SyncPlayException(SyncPlayFailure.timeout);
const _tls = SyncPlayException(SyncPlayFailure.tls);
const _transport = SyncPlayException(SyncPlayFailure.transport);

bool _chat(Object? value) =>
    value is String &&
    value.length <= 1000 &&
    value.trim().isNotEmpty &&
    !RegExp(r'[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]').hasMatch(value);
bool _label(Object? value, int max) =>
    value is String && value.length <= max && value.trim().isNotEmpty && !RegExp(r'[\x00-\x1f\x7f]').hasMatch(value);

/// 邀请卡只交付一次。跨设备的消费与防重放由私信投递层负责。
final class SyncPlayInvitation {
  SyncPlayInvitation({required this.room, required this.title, required this.episode}) {
    final link = RegExp(
      r'://|www\.|(?:^|\s)//|%3a%2f%2f|(?:^|[\s?&;])(?:bearer\s+|(?:token|access_token|password|key|authorization|cookie)\s*[:=])',
      caseSensitive: false,
    );
    if (!_label(room, 128) ||
        !_label(title, 160) ||
        !_label(episode, 64) ||
        [room, title, episode].any(link.hasMatch)) {
      throw ArgumentError('无效的一起看邀请');
    }
  }

  final String room;
  final String title;
  final String episode;
  bool _used = false;

  Map<String, String> take() {
    if (_used) throw StateError('邀请已分享');
    _used = true;
    return Map.unmodifiable({'room': room, 'title': title, 'episode': episode});
  }
}

/// 文件名是稳定的跨番源身份，完全不携带播放地址、标题或本机文件路径。
final class SyncPlayIdentity {
  SyncPlayIdentity({required this.subjectId, required this.episodeId, required this.cutDurationMs}) {
    if (!_id.hasMatch(subjectId) ||
        !_id.hasMatch(episodeId) ||
        cutDurationMs <= 0 ||
        cutDurationMs > const Duration(days: 1).inMilliseconds) {
      throw ArgumentError('无效的剧集身份');
    }
  }

  static final _id = RegExp(r'^[A-Za-z0-9._:-]{1,64}$');
  static const _prefix = 'sxd1-';
  final String subjectId;
  final String episodeId;
  final int cutDurationMs;

  Map<String, Object> get file => {
    'name': _prefix + base64Url.encode(utf8.encode(jsonEncode([subjectId, episodeId, cutDurationMs]))),
    'duration': cutDurationMs / 1000,
    'size': 0,
  };

  static SyncPlayIdentity? fromFile(Object? file) {
    if (file is! _Json) return null;
    final name = file['name'];
    if (name is! String || name.length > 256 || !name.startsWith(_prefix)) {
      return null;
    }
    try {
      final tuple = jsonDecode(utf8.decode(base64Url.decode(name.substring(_prefix.length))));
      if (tuple case [String subject, String episode, int duration]) {
        final id = SyncPlayIdentity(subjectId: subject, episodeId: episode, cutDurationMs: duration);
        final seconds = file['duration'];
        if (seconds != null && (seconds is! num || !seconds.isFinite || (seconds - duration / 1000).abs() > 0.0005)) {
          return null;
        }
        return id;
      }
    } on FormatException {
      return null;
    } on ArgumentError {
      return null;
    }
    return null;
  }

  @override
  bool operator ==(Object other) =>
      other is SyncPlayIdentity &&
      subjectId == other.subjectId &&
      episodeId == other.episodeId &&
      cutDurationMs == other.cutDurationMs;

  @override
  int get hashCode => Object.hash(subjectId, episodeId, cutDurationMs);
}

enum SyncPlayEventType { connected, disconnected, reconnecting, mismatch, episode, playback, users, error }

final class SyncPlayEvent {
  const SyncPlayEvent(
    this.type, {
    this.username,
    this.identity,
    this.positionMs,
    this.paused,
    this.speed = 1,
    this.doSeek = false,
    this.users = const [],
    this.failure,
    this.retryAfter,
  });

  final SyncPlayEventType type;
  final String? username;
  final SyncPlayIdentity? identity;
  final List<String> users;
  final int? positionMs;
  final bool? paused;
  final double speed;
  final bool doSeek;
  final SyncPlayFailure? failure;
  final Duration? retryAfter;
  bool get fromRemote => type == SyncPlayEventType.playback || type == SyncPlayEventType.episode;
}

final class SyncPlayChat {
  const SyncPlayChat(this.username, this.message);
  final String username;
  final String message;
}

bool _privateLiteral(String host) {
  final ip = InternetAddress.tryParse(host);
  if (ip == null) return false;
  if (ip.isLoopback || ip.isLinkLocal) return true;
  final bytes = ip.rawAddress;
  if (bytes.length == 16) return bytes.first & 0xfe == 0xfc;
  return bytes[0] == 10 || bytes[0] == 172 && bytes[1] >> 4 == 1 || bytes[0] == 192 && bytes[1] == 168;
}

/// starttls 与 syncplay 地址使用协议升级，tls 与 https 地址直接建立 TLS。
/// HTTPS 只描述主机与端口，线上仍是 SyncPlay 的 TCP 行协议。
final class AnimeSyncPlayClient {
  AnimeSyncPlayClient({
    required this.endpoint,
    required this.username,
    required this.room,
    required this._identity,
    String? password,
    bool allowInsecureLan = false,
    this.securityContext,
    this.onBeforeConnect,
    this.autoReconnect = true,
    this.heartbeat = const Duration(seconds: 2),
    this.retryBase = const Duration(seconds: 1),
    this.timeout = const Duration(seconds: 10),
    DateTime Function()? now,
    Stopwatch? playbackClock,
  }) : _now = now ?? DateTime.now,
       _playing = playbackClock ?? Stopwatch(),
       _password = password == null || password.isEmpty ? null : md5.convert(utf8.encode(password)).toString() {
    // [人工决策-2026-12-23 19:05:06] 默认 TLS，明文仅供显式选择的局域网测试。
    if (!const {'syncplay', 'starttls', 'tls', 'https', 'tcp'}.contains(endpoint.scheme) ||
        endpoint.host.isEmpty ||
        endpoint.userInfo.isNotEmpty ||
        endpoint.hasQuery ||
        endpoint.hasFragment ||
        !{'', '/'}.contains(endpoint.path) ||
        endpoint.hasPort && (endpoint.port < 1 || endpoint.port > 65535) ||
        endpoint.scheme == 'tcp' && (!allowInsecureLan || !_privateLiteral(endpoint.host) || _password != null) ||
        !_label(username, 128) ||
        !_label(room, 128) ||
        heartbeat.inMilliseconds <= 0 ||
        timeout.inMilliseconds <= 0 ||
        retryBase.inMilliseconds <= 0) {
      throw ArgumentError('无效的一起看连接配置');
    }
  }

  final Uri endpoint;
  final String username;
  final String room;
  final String? _password;
  final SecurityContext? securityContext;
  final AnimeBeforeRequest? onBeforeConnect;
  final Duration heartbeat;
  final Duration retryBase;
  final Duration timeout;
  final bool autoReconnect;
  final DateTime Function() _now;
  final _events = StreamController<SyncPlayEvent>.broadcast();
  final _chats = StreamController<SyncPlayChat>.broadcast();
  Stream<SyncPlayEvent> get events => _events.stream;
  Stream<SyncPlayChat> get chats => _chats.stream;

  _Wire? _wire;
  Timer? _heartbeatTimer;
  Timer? _retryTimer;
  var _retries = 0;
  String? _self;
  bool _disposed = false;
  bool get connected => _self != null;
  final _idle = Stopwatch();
  final _peers = <String, SyncPlayIdentity?>{};
  List<SyncPlayIdentity?> _playlist = const [];
  final _pendingPings = <double>{};
  double? _rttMs;
  double? _lastEcho;
  double? get rttMs => _rttMs;
  SyncPlayIdentity _identity;
  SyncPlayIdentity get identity => _identity;
  int _positionMs = 0;
  bool _paused = true;
  double _rate = 1;
  final Stopwatch _playing;
  int _clientAck = 0;

  Future<void> connect() {
    if (_disposed || _wire != null || _retryTimer != null) {
      throw StateError('一起看客户端已连接或关闭');
    }
    return _join(retrying: false);
  }

  Future<void> _join({required bool retrying}) async {
    final wire = _Wire(timeout);
    _wire = wire;
    try {
      if (onBeforeConnect case final guard?) {
        await checkAnimeAccess(guard, wire.cancelled.future, timeout);
        if (_wire != wire) throw _closed;
      }
      await wire.open(endpoint, securityContext, (frame) => _receive(wire, frame), (failure) => _lost(wire, failure));
      if (_wire != wire) throw _closed;
      await wire.send({
        'Hello': {
          'username': username,
          'room': {'name': room},
          'version': '1.7.0',
          'realversion': '1.7.0',
          if (_password != null) 'password': _password,
          'features': {
            'chat': true,
            'featureList': true,
            'readiness': true,
            'sharedPlaylists': false,
            'managedRooms': false,
          },
        },
      });
      if (!await wire.joined.future || _wire != wire) {
        throw wire.failure ?? _closed;
      }
    } catch (error, stack) {
      final failure = _failureOf(error);
      if (_wire == wire) {
        _lost(wire, failure);
      }
      if (retrying) {
        if (!_disposed) {
          campusLog('[SyncPlay] action=reconnect errorType=${failure.failure.name}\n$stack');
          _retry(failure);
        }
      } else {
        Error.throwWithStackTrace(failure, stack);
      }
    }
  }

  void _lost(_Wire wire, SyncPlayException failure) {
    if (wire != _wire) return;
    final wasConnected = connected;
    _wire = null;
    _self = null;
    _heartbeatTimer?.cancel();
    _pendingPings.clear();
    _lastEcho = null;
    _clientAck = 0;
    _peers.clear();
    _playlist = const [];
    _rttMs = null;
    unawaited(wire.stop(failure));
    if (_disposed) return;
    _events.add(SyncPlayEvent(SyncPlayEventType.error, failure: failure.failure));
    if (wasConnected) {
      _events.add(SyncPlayEvent(SyncPlayEventType.disconnected, failure: failure.failure));
      _retry(failure);
    }
  }

  void _retry(SyncPlayException error) {
    if (_disposed ||
        !autoReconnect ||
        _retryTimer != null ||
        !{SyncPlayFailure.transport, SyncPlayFailure.timeout}.contains(error.failure)) {
      return;
    }
    final delay = Duration(milliseconds: math.min(30000, retryBase.inMilliseconds << math.min(_retries++, 8)));
    _events.add(SyncPlayEvent(SyncPlayEventType.reconnecting, retryAfter: delay));
    _retryTimer = Timer(delay, () {
      _retryTimer = null;
      unawaited(_join(retrying: true));
    });
  }

  Future<void>? _closing;
  Future<void> close() => _closing ??= _close();

  Future<void> _close() async {
    _disposed = true;
    _retryTimer?.cancel();
    _heartbeatTimer?.cancel();
    final wire = _wire;
    _wire = null;
    _self = null;
    _peers.clear();
    _playlist = const [];
    _pendingPings.clear();
    await wire?.stop(_closed);
    // 已断开套接字。页面暂停订阅不应阻塞工作区退出。
    unawaited(_events.close());
    unawaited(_chats.close());
  }

  _Wire get _session {
    if (!connected) throw _closed;
    return _wire!;
  }

  Future<void> sendChat(String message) async {
    if (!_chat(message)) throw ArgumentError('聊天内容无效');
    await _session.send({'Chat': message});
  }

  Future<void> requestList() async => _session.send({'List': null});

  Future<void> setReady(bool ready) async => _session.send({
    'Set': {
      'ready': {'isReady': ready, 'manuallyInitiated': true},
    },
  });

  Future<void> setIdentity(SyncPlayIdentity identity) async {
    final session = _session;
    _identity = identity;
    _clientAck = 0;
    _setPlayback(0, true);
    await session.send({
      'Set': {'file': identity.file},
    });
  }

  /// 播放器应用远端建议后也要回填本地进度。只有用户操作发起状态变更。
  Future<void> updatePlayback({
    required int positionMs,
    required bool paused,
    double? rate,
    bool buffering = false,
    bool doSeek = false,
    bool fromRemote = false,
  }) async {
    if (positionMs < 0 || positionMs > identity.cutDurationMs) {
      throw ArgumentError('播放位置越界');
    }
    final applied = rate ?? _rate;
    if (!applied.isFinite || applied <= 0) throw ArgumentError.value(rate, 'rate');
    if (_disposed) throw _closed;
    final changed = doSeek || _paused != paused;
    _setPlayback(positionMs, paused, rate: applied, buffering: buffering);
    if (fromRemote || !connected) return;
    if (changed) _clientAck++;
    await _session.send(_state(doSeek: doSeek, positionMs: positionMs));
  }

  void _setPlayback(int position, bool paused, {double rate = 1, bool buffering = false}) {
    _positionMs = position;
    _paused = paused;
    _rate = rate;
    _playing
      ..stop()
      ..reset();
    // 缓冲或切到后台只冻结本机时钟，不能向整个房间发出暂停命令。
    if (!paused && !buffering) _playing.start();
  }

  int get _localMs {
    final advanced = _playing.elapsedMicroseconds * _rate / Duration.microsecondsPerMillisecond;
    return math.min(_identity.cutDurationMs, _positionMs + advanced).round();
  }

  void _receive(_Wire wire, _Json frame) {
    if (_wire != wire) return;
    _idle
      ..reset()
      ..start();
    if (frame.containsKey('Error')) {
      throw const SyncPlayException(SyncPlayFailure.rejected);
    }
    if (!connected) {
      final hello = frame['Hello'];
      if (hello is! _Json ||
          !_label(hello['username'], 128) ||
          hello['room'] is! _Json ||
          hello['room']['name'] != room) {
        throw _protocol;
      }
      _self = hello['username'] as String;
      wire.push({
        'Set': {'file': _identity.file},
      });
      wire.push({'List': null});
      wire.accept();
      _heartbeatTimer = Timer.periodic(heartbeat, (timer) {
        if (_wire != wire) return;
        if (_idle.elapsed >= timeout) {
          _lost(wire, _timeout);
        } else {
          wire.push(_state());
        }
      });
      _events.add(SyncPlayEvent(SyncPlayEventType.connected, username: _self));
      return;
    }
    if (frame.containsKey('Hello') || frame.containsKey('TLS')) throw _protocol;
    _retries = 0;
    final set = frame['Set'];
    if (frame.containsKey('Set') && set is! _Json) throw _protocol;
    if (set is _Json) {
      final destination = set['room'];
      if (set.containsKey('room') && (destination is! _Json || destination['name'] != room)) {
        // 用户只同意加入指定房间，不向服务端重新分配的房间继续发消息。
        throw const SyncPlayException(SyncPlayFailure.rejected);
      }
      final changes = set['user'];
      if (set.containsKey('user') && changes is! _Json) throw _protocol;
      if (changes is _Json) _members(changes);
      _playlistEvent(set);
    }
    final list = frame['List'];
    if (frame.containsKey('List') && list is! _Json) throw _protocol;
    if (list is _Json) {
      _peers.clear();
      final users = list[room];
      _members(users is _Json ? users : const {});
    }
    final chat = frame['Chat'];
    if (chat is _Json && _label(chat['username'], 128) && _chat(chat['message'])) {
      _chats.add(SyncPlayChat(chat['username'] as String, chat['message'] as String));
    }
    final state = frame['State'];
    if (state is _Json) _handleState(wire, state);
  }

  /// 服务端可能同步共享列表。只识别我方编码的文件名，不打开列表中的路径或网址。
  void _playlistEvent(_Json set) {
    final change = set['playlistChange'];
    if (change is _Json) {
      final files = change['files'];
      _playlist = files is List<Object?> && files.length <= 512
          ? [
              for (final file in files) SyncPlayIdentity.fromFile({'name': file}),
            ]
          : const [];
    }
    final selected = set['playlistIndex'];
    if (selected is! _Json || selected['user'] == _self) return;
    final user = selected['user'];
    final name = _label(user, 128) ? user as String : null;
    final index = selected['index'];
    final id = index is int && index >= 0 && index < _playlist.length ? _playlist[index] : null;
    if (id != _identity) {
      if (name != null) {
        _peers.remove(name);
      } else {
        _peers.clear();
        _session.push({'List': null});
      }
      _identityWarning(name, id);
    }
  }

  void _members(_Json users) {
    for (final entry in users.entries) {
      final name = entry.key;
      final info = entry.value;
      if (name == _self || !_label(name, 128)) continue;
      if (info is! _Json) {
        _peers.remove(name);
        continue;
      }
      final event = info['event'];
      final group = info['room'];
      if (event is _Json && event['left'] == true || group != null && (group is! _Json || group['name'] != room)) {
        _peers.remove(name);
        continue;
      }
      if (_peers.length >= 512 && !_peers.containsKey(name)) throw _protocol;
      if (info.containsKey('file')) {
        final id = SyncPlayIdentity.fromFile(info['file']);
        _peers[name] = id;
        if (id != _identity) _identityWarning(name, id);
      } else if (event is _Json && event['joined'] == true) {
        _peers[name] = null;
      } else {
        _peers.putIfAbsent(name, () => null);
      }
    }
    _events.add(SyncPlayEvent(SyncPlayEventType.users, users: List.unmodifiable(_peers.keys)));
  }

  void _identityWarning(String? name, SyncPlayIdentity? id) {
    final change = id != null && id.subjectId == _identity.subjectId && id.episodeId != _identity.episodeId;
    _events.add(
      SyncPlayEvent(change ? SyncPlayEventType.episode : SyncPlayEventType.mismatch, username: name, identity: id),
    );
  }

  double get _nowSeconds => _now().microsecondsSinceEpoch / Duration.microsecondsPerSecond;

  _Json _state({
    int? positionMs,
    bool? paused,
    bool doSeek = false,
    int? serverAck,
    num? echo,
    bool includePlayback = true,
  }) {
    final stamp = _nowSeconds;
    if (_pendingPings.length >= 32) _pendingPings.remove(_pendingPings.first);
    _pendingPings.add(stamp);
    return {
      'State': {
        if (serverAck != null || _clientAck > 0)
          'ignoringOnTheFly': {'server': ?serverAck, if (_clientAck > 0) 'client': _clientAck},
        'ping': {'clientLatencyCalculation': stamp, 'clientRtt': (_rttMs ?? 0) / 1000, 'latencyCalculation': ?echo},
        if (includePlayback)
          'playstate': {
            'position': (positionMs ?? _localMs) / 1000,
            'paused': paused ?? _paused,
            'doSeek': doSeek,
            'setBy': _self,
          },
      },
    };
  }

  void _measureRtt(num timestamp) {
    final now = _nowSeconds;
    final echo = timestamp.toDouble();
    if (!echo.isFinite || echo > now || _lastEcho != null && echo <= _lastEcho!) return;
    // 服务端可在回声中扣除排队时间，或把秒数截断到毫秒。
    // 只接受当前会话的在途窗口，按 TCP 顺序一次消费该时间点及之前的请求。
    final sent = _pendingPings.where((value) => value <= echo + 0.001).lastOrNull;
    if (sent == null || sent > now || now - sent > timeout.inMicroseconds / Duration.microsecondsPerSecond) return;
    _pendingPings.removeWhere((value) => value <= sent);
    _lastEcho = echo;
    final sample = (now - math.max(sent, echo)) * 1000;
    _rttMs = _rttMs == null ? sample : _rttMs! * 0.85 + sample * 0.15;
  }

  void _handleState(_Wire wire, _Json state) {
    final ping = state['ping'];
    num? echo;
    if (ping is _Json) {
      final timestamp = ping['clientLatencyCalculation'];
      final serverStamp = ping['latencyCalculation'];
      if (serverStamp is num && serverStamp.isFinite) echo = serverStamp;
      if (timestamp is num) _measureRtt(timestamp);
    }
    final ack = state['ignoringOnTheFly'];
    int? server;
    if (ack is _Json) {
      if (ack['server'] is int) server = ack['server'] as int;
      if (server != null || ack['client'] == _clientAck) _clientAck = 0;
    }
    final remote = state['playstate'];
    var valid = true;
    int? targetMs;
    bool? targetPaused;
    if (remote is _Json && remote['setBy'] != _self) {
      final by = remote['setBy'];
      final sender = by is String ? by : null;
      final id = _peers[sender];
      final position = remote['position'];
      final paused = remote['paused'];
      // 状态可以否决旧文件声明，但不能代替 Set 或 List 授权新身份。
      final conflict = [
        remote,
        state,
      ].where((data) => data.containsKey('file') && SyncPlayIdentity.fromFile(data['file']) != _identity).firstOrNull;
      if (conflict != null) {
        _peers.remove(sender);
        _identityWarning(sender, SyncPlayIdentity.fromFile(conflict['file']));
        valid = false;
      } else if (id != _identity) {
        _identityWarning(sender, id);
        valid = false;
      } else if (position is! num ||
          !position.isFinite ||
          position < 0 ||
          position > _identity.cutDurationMs / 1000 ||
          paused is! bool) {
        throw _protocol;
      } else if (_clientAck == 0) {
        final offset = paused ? 0 : (_rttMs ?? 0) / 2;
        final target = math.min(_identity.cutDurationMs, (position * 1000 + offset).round());
        targetMs = target;
        targetPaused = paused;
        final delta = target - _localMs;
        final seek = remote['doSeek'] == true || delta.abs() > 1000;
        _events.add(
          SyncPlayEvent(
            SyncPlayEventType.playback,
            username: sender,
            identity: id,
            positionMs: target,
            paused: paused,
            doSeek: seek,
            speed: paused || seek || delta.abs() < 300 ? 1 : (delta > 0 ? 1.05 : 0.95),
          ),
        );
      }
    }
    // 回执不得把应用建议之前的旧暂停状态广播回去，也不能重复发出 doSeek。
    wire.push(
      _state(serverAck: server, echo: echo, includePlayback: valid, positionMs: targetMs, paused: targetPaused),
    );
  }
}

SyncPlayException _failureOf(Object error) => switch (error) {
  SyncPlayException failure => failure,
  TlsException() => _tls,
  TimeoutException() => _timeout,
  AnimeGatewayException(code: AnimeGatewayError.timeout) => _timeout,
  AnimeGatewayException(code: AnimeGatewayError.cancelled) => _closed,
  AnimeGatewayException() => const SyncPlayException(SyncPlayFailure.rejected),
  FormatException() => _protocol,
  _ => _transport,
};

/// 连接同时持有原始 TCP 和 TLS 层，握手卡住也能从底层取消。
/// 每条写入有回执，部分写入仅在下次可写通知时继续。
final class _Wire {
  _Wire(this.timeout);

  static const _maxLine = 64 << 10;
  final Duration timeout;
  final cancelled = Completer<void>();
  final joined = Completer<bool>();
  final _startTls = Completer<bool>();
  final _ready = Completer<bool>();
  final _outgoing = Queue<_Packet>();
  final _buffer = BytesBuilder(copy: false);
  late final void Function(_Json) _receive;
  late final void Function(SyncPlayException) _lost;
  SyncPlayException? failure;
  ConnectionTask<RawSocket>? _attempt;
  RawSocket? _tcp;
  RawSocket? _channel;
  Timer? _deadline;
  Timer? _writeTimer;
  bool _waitingForTls = false;

  Future<void> open(
    Uri endpoint,
    SecurityContext? context,
    void Function(_Json) receive,
    void Function(SyncPlayException) lost,
  ) async {
    _receive = receive;
    _lost = lost;
    _deadline = Timer(timeout, () => _lost(_timeout));
    unawaited(_dial(endpoint, context));
    if (!await _ready.future) throw failure ?? _closed;
  }

  void accept() {
    _deadline?.cancel();
    if (!joined.isCompleted) joined.complete(true);
  }

  Future<void> _dial(Uri endpoint, SecurityContext? context) async {
    try {
      final port = endpoint.hasPort || endpoint.scheme == 'https' ? endpoint.port : 8999;
      final attempt = await RawSocket.startConnect(
        endpoint.scheme == 'tcp' ? InternetAddress(endpoint.host) : endpoint.host,
        port,
      );
      _attempt = attempt;
      if (failure != null) attempt.cancel();
      final tcp = await attempt.socket;
      _attempt = null;
      if (failure != null) {
        await tcp.close();
        return;
      }
      _tcp = _channel = tcp;
      tcp.setOption(SocketOption.tcpNoDelay, true);
      final startTls = endpoint.scheme == 'starttls' || endpoint.scheme == 'syncplay';
      StreamSubscription<RawSocketEvent>? subscription;
      if (startTls) {
        _waitingForTls = true;
        subscription = _listen(tcp);
        await send({
          'TLS': {'startTLS': 'send'},
        });
        if (!await _startTls.future || failure != null) return;
        _waitingForTls = false;
      }
      if (endpoint.scheme != 'tcp') {
        final secure = await RawSecureSocket.secure(
          tcp,
          subscription: subscription,
          host: endpoint.host,
          context: context,
        );
        if (failure != null) {
          await secure.close();
          return;
        }
        _channel = secure;
      }
      _listen(_channel!);
      _ready.complete(true);
    } catch (error) {
      if (failure == null) _lost(_failureOf(error));
    }
  }

  StreamSubscription<RawSocketEvent> _listen(RawSocket socket) => socket.listen(
    (event) {
      if (_channel != socket || failure != null) return;
      try {
        switch (event) {
          case RawSocketEvent.read:
            final data = socket.read(_maxLine);
            if (data != null) _split(data);
          case RawSocketEvent.write:
            _drain();
          case RawSocketEvent.closed:
          case RawSocketEvent.readClosed:
            _lost(_transport);
        }
      } catch (error) {
        _lost(_failureOf(error));
      }
    },
    onError: (Object e) => _lost(_failureOf(e)),
    onDone: () => _lost(_transport),
  );

  // CR 和 LF 可落在两个独立数据包。先拼齐字节再作严格 UTF-8 和 JSON 解码。
  void _split(Uint8List bytes) {
    var start = 0;
    while (start < bytes.length && failure == null) {
      final lf = bytes.indexOf(10, start);
      final end = lf < 0 ? bytes.length : lf;
      if (_buffer.length + end - start > _maxLine) throw _protocol;
      if (end != start) _buffer.add(Uint8List.sublistView(bytes, start, end));
      if (lf < 0) return;
      start = lf + 1;
      final line = _buffer.takeBytes();
      if (line.length < 3 || line.last != 13) throw _protocol;
      final frame = jsonDecode(utf8.decode(Uint8List.sublistView(line, 0, line.length - 1)));
      if (frame is! _Json) throw _protocol;
      if (_waitingForTls) {
        final response = frame['TLS'];
        if (frame.length != 1 ||
            response is! _Json ||
            response['startTLS'] != 'true' ||
            start != bytes.length ||
            _startTls.isCompleted) {
          throw _tls;
        }
        _channel!.readEventsEnabled = false;
        _startTls.complete(true);
      } else {
        _receive(frame);
      }
    }
  }

  /// 协议回执和心跳的失败统一进入断线出口，公开发送接口另向调用方传递。
  void push(_Json message) {
    unawaited(send(message).onError<SyncPlayException>((error, _) => _lost(error)));
  }

  Future<void> send(_Json message) async {
    if (failure != null) throw failure!;
    if (_outgoing.length >= 64) throw _transport;
    final packet = _Packet(utf8.encode('${jsonEncode(message)}\r\n'));
    _outgoing.add(packet);
    _drain();
    if (!await packet.sent.future) throw failure ?? _transport;
  }

  void _drain() {
    try {
      final socket = _channel!;
      while (_outgoing.isNotEmpty) {
        final packet = _outgoing.first;
        packet.offset += socket.write(packet.data, packet.offset);
        if (packet.offset < packet.data.length) {
          socket.writeEventsEnabled = true;
          _writeTimer ??= Timer(timeout, () => _lost(_timeout));
          return;
        }
        _outgoing.removeFirst().sent.complete(true);
        _writeTimer?.cancel();
        _writeTimer = null;
      }
    } catch (error) {
      _lost(_failureOf(error));
    }
  }

  Future<void> stop(SyncPlayException reason) async {
    if (failure != null) return;
    failure = reason;
    cancelled.complete();
    _deadline?.cancel();
    _writeTimer?.cancel();
    _attempt?.cancel();
    for (final waiter in [_ready, _startTls, joined]) {
      if (!waiter.isCompleted) waiter.complete(false);
    }
    while (_outgoing.isNotEmpty) {
      _outgoing.removeFirst().sent.complete(false);
    }
    // 先终止 TCP，避免对端不再读时等待 TLS 的关闭通知。
    final tcp = _tcp;
    final socket = _channel;
    tcp?.shutdown(SocketDirection.both);
    await tcp?.close();
    if (socket != tcp) await socket?.close();
  }
}

final class _Packet {
  _Packet(this.data);
  final Uint8List data;
  final sent = Completer<bool>();
  int offset = 0;
}
