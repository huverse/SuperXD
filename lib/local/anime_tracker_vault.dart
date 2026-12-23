import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'package:superxd/domain/anime_sync_models.dart';
import 'package:superxd/domain/campus_crypto.dart';
import 'package:superxd/domain/manga_remote_models.dart' show safeMangaRemoteText;

const _invalid = FormatException('动漫追踪授权数据无效');

enum AnimeTrackerAuthMode { pat, oauthPkce }

/// 由网关核实账号后写入。联用来源只作标记，不在这里读取其它媒体的凭据。
final class AnimeTrackerTokenRecord {
  const AnimeTrackerTokenRecord({
    required this.accessToken,
    required this.username,
    required this.nickname,
    required this.authMode,
    this.refreshToken,
    this.expiresAt,
    this.clientId,
    this.linkedFromShared = false,
    this.needsReauth = false,
    this.autoPush = false,
  });

  final String accessToken;
  final String username;
  final String nickname;
  final AnimeTrackerAuthMode authMode;
  final String? refreshToken;
  final DateTime? expiresAt;
  final String? clientId;
  final bool linkedFromShared;
  final bool needsReauth;
  // 跟随本次授权保存。解除绑定、重新登录或切换账号均需重新开启。
  final bool autoPush;

  AnimeTrackerTokenRecord withAutoPush(bool enabled) => AnimeTrackerTokenRecord(
    accessToken: accessToken,
    username: username,
    nickname: nickname,
    authMode: authMode,
    refreshToken: refreshToken,
    expiresAt: expiresAt,
    clientId: clientId,
    linkedFromShared: linkedFromShared,
    needsReauth: needsReauth,
    autoPush: enabled,
  );

  void _validate() {
    if (!_visible(accessToken) ||
        !RegExp(r'^[a-zA-Z0-9_-]{1,128}$').hasMatch(username) ||
        username == '-' ||
        !safeMangaRemoteText(nickname) ||
        refreshToken != null && !_visible(refreshToken!) ||
        (authMode == AnimeTrackerAuthMode.pat ? clientId != null || refreshToken != null : !_visible(clientId, max: 512))) {
      throw _invalid;
    }
  }

  Map<String, Object?> _encode() => {
    'accessToken': accessToken,
    'username': username,
    'nickname': nickname,
    'authMode': authMode.name,
    'refreshToken': ?refreshToken,
    'expiresAt': ?expiresAt?.toUtc().toIso8601String(),
    'clientId': ?clientId,
    'linkedFromShared': linkedFromShared,
    'needsReauth': needsReauth,
    if (autoPush) 'autoPush': true,
  };

  factory AnimeTrackerTokenRecord._decode(Map<String, Object?> data) => AnimeTrackerTokenRecord(
    accessToken: data['accessToken'] as String,
    username: data['username'] as String,
    nickname: data['nickname'] as String,
    authMode: AnimeTrackerAuthMode.values.byName(data['authMode'] as String),
    refreshToken: data['refreshToken'] as String?,
    expiresAt: data['expiresAt'] == null ? null : DateTime.parse(data['expiresAt'] as String),
    clientId: data['clientId'] as String?,
    linkedFromShared: data['linkedFromShared'] as bool,
    needsReauth: data['needsReauth'] as bool,
    autoPush: data['autoPush'] as bool? ?? false,
  );
}

bool _visible(String? value, {int max = 16384}) =>
    value != null && value.isNotEmpty && value.length <= max && !RegExp(r'[^\x21-\x7e]').hasMatch(value);

/// 授权码、回调 URL 与 state 原文均不落盘。
typedef AnimeTrackerPendingAuth = ({String stateHash, String verifier, String clientId, DateTime expiresAt});

abstract interface class AnimeTrackerVault {
  Future<AnimeTrackerTokenRecord?> read();
  Future<void> save(AnimeTrackerTokenRecord record, {void Function()? beforeCommit});
  Future<bool> replaceIfCurrent(AnimeTrackerTokenRecord before, AnimeTrackerTokenRecord after);
  Future<void> savePending(AnimeTrackerPendingAuth pending);
  Future<AnimeTrackerPendingAuth?> takePending({String? matchingStateHash});
  Future<void> discardPending();
  Future<String?> readIntent(String username);
  Future<bool> compareAndSetIntent(String username, String? before, String? after);
  Future<void> remove();
  Future<void> deleteAll();
}

/// [人工决策-2026-12-23 19:05:06] 动漫追踪独立授权。账号与一份待核对意向
/// 在同一记录提交，进程中断不会让旧账号的写入落到新账号。意向正文由网关校验。
final class _TrackerState {
  AnimeTrackerTokenRecord? account;
  AnimeTrackerPendingAuth? pending;
  String? intent;

  String? intentFor(String username) {
    if (account?.username != username) throw StateError('追踪账号已变化');
    return intent;
  }

  String _encode() {
    account?._validate();
    final challenge = pending;
    if (challenge != null &&
        (!RegExp(r'^[0-9a-f]{64}$').hasMatch(challenge.stateHash) ||
            challenge.verifier.length != 43 ||
            tryDecodeBase64UrlNoPad(challenge.verifier, length: 32) == null ||
            !_visible(challenge.clientId, max: 512))) {
      throw _invalid;
    }
    final body = intent;
    if (body != null && (account == null || body.isEmpty || body.length > 32 << 10 || utf8.encode(body).length > 32 << 10)) {
      throw _invalid;
    }
    final raw = jsonEncode({
      'version': 1,
      'account': ?account?._encode(),
      if (challenge != null)
        'pending': {
          'stateHash': challenge.stateHash,
          'verifier': challenge.verifier,
          'clientId': challenge.clientId,
          'expiresAt': challenge.expiresAt.toUtc().toIso8601String(),
        },
      'intent': ?body,
    });
    if (raw.length > 128 << 10) throw _invalid;
    return raw;
  }

  _TrackerState();

  factory _TrackerState._decode(String raw) {
    try {
      if (raw.length > 128 << 10) throw _invalid;
      final data = jsonDecode(raw) as Map<String, Object?>;
      final state = _TrackerState()..intent = data['intent'] as String?;
      if (data['account'] case final value?) {
        state.account = AnimeTrackerTokenRecord._decode(value as Map<String, Object?>);
      }
      final pending = data['pending'] as Map<String, Object?>?;
      if (pending != null) {
        state.pending = (
          stateHash: pending['stateHash'] as String,
          verifier: pending['verifier'] as String,
          clientId: pending['clientId'] as String,
          expiresAt: DateTime.parse(pending['expiresAt'] as String),
        );
      }
      // 只读本库写出的规范形式。未知版本、额外字段、重复键和被归一化的时间一并拒收。
      if (state._encode() != raw || state.account == null && state.pending == null) throw _invalid;
      return state;
    } catch (_, stack) {
      Error.throwWithStackTrace(_invalid, stack);
    }
  }
}

abstract base class _TrackerVault implements AnimeTrackerVault {
  // 同一工作区的多个入口共用锁，取走挑战时等安全存储提交后才向调用方交付。
  static final _lock = AnimeSyncLock();

  Future<String?> _read();
  Future<void> _write(String? value);

  Future<_TrackerState> _load() async {
    final raw = await _read();
    return raw == null ? _TrackerState() : _TrackerState._decode(raw);
  }

  Future<void> _store(_TrackerState state) => _write(state.account == null && state.pending == null ? null : state._encode());

  @override
  Future<AnimeTrackerTokenRecord?> read() => _lock.synchronized(() async => (await _load()).account);

  @override
  Future<void> save(AnimeTrackerTokenRecord record, {void Function()? beforeCommit}) => _lock.synchronized(() async {
    final state = await _load();
    if (state.intent != null && state.account?.username != record.username) {
      throw StateError('切换账号前请核对待推送记录');
    }
    beforeCommit?.call();
    await _store(state..account = record);
  });

  @override
  Future<bool> replaceIfCurrent(AnimeTrackerTokenRecord before, AnimeTrackerTokenRecord after) => _lock.synchronized(() async {
    final state = await _load();
    final current = state.account;
    if (current == null || before.username != after.username || jsonEncode(before._encode()) != jsonEncode(current._encode())) {
      return false;
    }
    await _store(state..account = after);
    return true;
  });

  @override
  Future<void> savePending(AnimeTrackerPendingAuth pending) => _lock.synchronized(() async {
    final state = await _load();
    await _store(state..pending = pending);
  });

  @override
  Future<AnimeTrackerPendingAuth?> takePending({String? matchingStateHash}) => _lock.synchronized(() async {
    final state = await _load();
    final pending = state.pending;
    if (matchingStateHash != null && pending?.stateHash != matchingStateHash) return null;
    if (pending != null) await _store(state..pending = null);
    return pending;
  });

  @override
  Future<void> discardPending() async {
    await takePending();
  }

  @override
  Future<String?> readIntent(String username) => _lock.synchronized(() async => (await _load()).intentFor(username));

  @override
  Future<bool> compareAndSetIntent(String username, String? before, String? after) => _lock.synchronized(() async {
    final state = await _load();
    if (state.intentFor(username) != before) return false;
    await _store(state..intent = after);
    return true;
  });

  @override
  Future<void> remove() => deleteAll();
}

final class SecureAnimeTrackerVault extends _TrackerVault {
  static const _storage = FlutterSecureStorage(
    aOptions: AndroidOptions(storageNamespace: 'superxd_anime_tracker', resetOnError: false),
    iOptions: IOSOptions(accountName: 'superxd_anime_tracker', accessibility: KeychainAccessibility.first_unlock_this_device),
  );

  @override
  Future<String?> _read() => _storage.read(key: 'record');

  @override
  Future<void> _write(String? value) => value == null ? _storage.delete(key: 'record') : _storage.write(key: 'record', value: value);

  @override
  Future<void> deleteAll() => _TrackerVault._lock.synchronized(() => _storage.deleteAll());
}

final class MemoryAnimeTrackerVault extends _TrackerVault {
  MemoryAnimeTrackerVault({Map<String, String>? values}) : _values = values ?? {};
  final Map<String, String> _values;

  @override
  Future<String?> _read() async => _values['record'];

  @override
  Future<void> _write(String? value) async {
    if (value == null) {
      _values.remove('record');
    } else {
      _values['record'] = value;
    }
  }

  @override
  Future<void> deleteAll() => _TrackerVault._lock.synchronized(() async => _values.clear());
}
