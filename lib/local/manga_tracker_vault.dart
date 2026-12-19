import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_tracker_models.dart';

const _invalid = MangaRemoteException('追踪授权数据损坏', code: MangaErrorCode.corrupt);

/// 进程被系统回收后仍可校验本次授权。state 只留摘要，回调和授权码不落盘。
typedef MangaTrackerPendingAuth = ({String stateHash, String verifier, String clientId, DateTime expiresAt});

/// 仅接收网关已核验的令牌。授权挑战与回调内容没有存储字段。
final class MangaTrackerTokenRecord {
  const MangaTrackerTokenRecord({
    required this.provider,
    required this.accountId,
    required this.displayName,
    required this.authMode,
    required this.accessToken,
    required this.connectedAt,
    this.refreshToken,
    this.expiresAt,
    this.clientId,
    this.redirectUri,
    this.needsReauth = false,
  });

  final MangaTrackerProvider provider;
  final String accountId;
  final String displayName;
  final MangaTrackerAuthMode authMode;
  final String accessToken;
  final String? refreshToken;
  final DateTime? expiresAt;
  final String? clientId;
  final Uri? redirectUri;
  final DateTime connectedAt;
  final bool needsReauth;

  MangaTrackerAccountSummary get summary => MangaTrackerAccountSummary(
    provider: provider,
    accountId: accountId,
    displayName: displayName,
    authMode: authMode,
    expiresAt: expiresAt,
    connectedAt: connectedAt,
    needsReauth: needsReauth,
  );

  String _encode() => jsonEncode({
    'version': 1,
    'provider': provider.syncId,
    'accountId': accountId,
    'displayName': displayName,
    'authMode': authMode.name,
    'accessToken': accessToken,
    'refreshToken': refreshToken,
    'expiresAt': expiresAt?.toUtc().toIso8601String(),
    'clientId': clientId,
    'redirectUri': redirectUri?.toString(),
    'connectedAt': connectedAt.toUtc().toIso8601String(),
    'needsReauth': needsReauth,
  });

  static MangaTrackerTokenRecord _decode(MangaTrackerProvider provider, String raw) {
    if (raw.length > 64 << 10) throw _invalid;
    try {
      final data = jsonDecode(raw) as Map<String, Object?>;
      if (data['version'] != 1 || data['provider'] != provider.syncId || !provider.supportsAuth) throw _invalid;
      final record = MangaTrackerTokenRecord(
        provider: provider,
        accountId: data['accountId'] as String,
        displayName: data['displayName'] as String,
        authMode: MangaTrackerAuthMode.values.byName(data['authMode'] as String),
        accessToken: data['accessToken'] as String,
        refreshToken: data['refreshToken'] as String?,
        expiresAt: data['expiresAt'] == null ? null : DateTime.parse(data['expiresAt'] as String),
        clientId: data['clientId'] as String?,
        redirectUri: data['redirectUri'] == null ? null : Uri.parse(data['redirectUri'] as String),
        connectedAt: DateTime.parse(data['connectedAt'] as String),
        needsReauth: data['needsReauth'] as bool,
      );
      bool validToken(String token) =>
          token.isNotEmpty && token.length <= 16384 && !RegExp(r'[^\x21-\x7e]').hasMatch(token);
      if (!record.connectedAt.isUtc ||
          record.expiresAt?.isUtc == false ||
          !RegExp(r'^[a-zA-Z0-9_-]{1,128}$').hasMatch(record.accountId) ||
          !safeMangaRemoteText(record.displayName) ||
          !validToken(record.accessToken) ||
          (record.refreshToken != null && !validToken(record.refreshToken!))) {
        throw _invalid;
      }
      if (record.authMode == MangaTrackerAuthMode.oauth2) {
        if (!provider.supportsOAuthPkce ||
            record.clientId == null ||
            record.clientId!.isEmpty ||
            record.clientId!.length > 512 ||
            RegExp(r'[\x00-\x20\x7f]').hasMatch(record.clientId!) ||
            record.redirectUri != provider.oauthRedirect) {
          throw _invalid;
        }
      } else if (record.clientId != null || record.redirectUri != null || record.refreshToken != null) {
        throw _invalid;
      }
      return record;
    } catch (_) {
      // 原异常可能携带原始令牌或 JSON。保留原件供用户主动解除授权。
      throw _invalid;
    }
  }
}

abstract base class MangaTrackerVault {
  Future<String?> _read(String key);
  Future<void> _write(String key, String raw);
  Future<void> _delete(String key);
  Future<void> deleteAll();

  String _key(MangaTrackerProvider provider) => 'tracker.${provider.syncId}';
  String _pendingKey(MangaTrackerProvider provider) => 'oauth.${provider.syncId}';

  Future<void> savePending(MangaTrackerProvider provider, MangaTrackerPendingAuth pending) =>
      _write(_pendingKey(provider), jsonEncode({
        'provider': provider.syncId,
        'stateHash': pending.stateHash,
        'verifier': pending.verifier,
        'clientId': pending.clientId,
        'expiresAt': pending.expiresAt.toUtc().toIso8601String(),
      }));

  Future<void> discardPending(MangaTrackerProvider provider) => _delete(_pendingKey(provider));

  // 网关在同一服务写锁内校验回调归属、删除待办后才换票。
  Future<MangaTrackerPendingAuth?> readPending(MangaTrackerProvider provider) async {
    final raw = await _read(_pendingKey(provider));
    if (raw == null) return null;
    if (raw.length > 4096) throw _invalid;
    try {
      final data = jsonDecode(raw) as Map<String, Object?>;
      final pending = (
        stateHash: data['stateHash'] as String,
        verifier: data['verifier'] as String,
        clientId: data['clientId'] as String,
        expiresAt: DateTime.parse(data['expiresAt'] as String),
      );
      if (data['provider'] != provider.syncId ||
          !provider.supportsOAuthPkce ||
          !RegExp(r'^[0-9a-f]{64}$').hasMatch(pending.stateHash) ||
          !RegExp(r'^[a-zA-Z0-9_-]{43}$').hasMatch(pending.verifier) ||
          pending.clientId.isEmpty || pending.clientId.length > 512 ||
          RegExp(r'[\x00-\x20\x7f]').hasMatch(pending.clientId) ||
          !pending.expiresAt.isUtc) {
        throw _invalid;
      }
      return pending;
    } catch (_) {
      throw _invalid;
    }
  }

  Future<MangaTrackerTokenRecord?> read(MangaTrackerProvider provider) async {
    final value = await _read(_key(provider));
    return value == null ? null : MangaTrackerTokenRecord._decode(provider, value);
  }

  Future<List<MangaTrackerAccountSummary>> list() async => [
    for (final provider in MangaTrackerProvider.values)
      if (provider.supportsAuth)
        if (await read(provider) case final record?) record.summary,
  ];

  Future<void> save(MangaTrackerTokenRecord record) async {
    final raw = record._encode();
    MangaTrackerTokenRecord._decode(record.provider, raw);
    await _write(_key(record.provider), raw);
  }

  Future<void> remove(MangaTrackerProvider provider) async {
    await discardPending(provider);
    await _delete(_key(provider));
  }
}

final class SecureMangaTrackerVault extends MangaTrackerVault {
  final _storage = const FlutterSecureStorage(
    aOptions: AndroidOptions(storageNamespace: 'superxd_manga_tracker', resetOnError: false),
    iOptions: IOSOptions(accountName: 'superxd_manga_tracker', accessibility: KeychainAccessibility.first_unlock_this_device),
  );

  @override
  Future<String?> _read(String key) => _storage.read(key: key);

  @override
  Future<void> _write(String key, String raw) => _storage.write(key: key, value: raw);

  @override
  Future<void> _delete(String key) => _storage.delete(key: key);

  @override
  Future<void> deleteAll() => _storage.deleteAll();
}

final class MemoryMangaTrackerVault extends MangaTrackerVault {
  MemoryMangaTrackerVault({Map<String, String>? values}) : _values = values ?? {};
  final Map<String, String> _values;

  @override
  Future<String?> _read(String key) async => _values[key];

  @override
  Future<void> _write(String key, String raw) async => _values[key] = raw;

  @override
  Future<void> _delete(String key) async => _values.remove(key);

  @override
  Future<void> deleteAll() async => _values.clear();
}
