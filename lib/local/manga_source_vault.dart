import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'package:superxd/domain/manga_challenge.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';

const _invalid = MangaRemoteException('漫画图源偏好损坏', code: MangaErrorCode.corrupt);

abstract base class MangaSourceVault {
  Future<String?> _read(String key);
  Future<void> _save(String key, String value);
  Future<void> _remove(String key);
  Future<List<String>> _keys();
  Future<void> deleteAll();

  String _key(String id) {
    if (!validMangaInstanceId(id)) throw _invalid;
    return 'prefs.$id';
  }

  String _sessionKey(String id) {
    if (!validMangaInstanceId(id)) throw _invalid;
    return 'session.$id';
  }

  Future<Map<String, String>> read(String sourceId) async {
    final data = await _read(_key(sourceId));
    if (data == null) return {};
    try {
      if (data.length > 64 << 10) throw _invalid;
      final row = jsonDecode(data) as Map<String, Object?>;
      if (row['version'] != 1) throw _invalid;
      return Map<String, String>.from(row['values'] as Map<String, Object?>);
    } catch (_) {
      // 原值损坏时保持不动，解码错误不带出原文。
      throw _invalid;
    }
  }

  Future<void> save(String sourceId, Map<String, String> values) async {
    final data = jsonEncode({'version': 1, 'values': values});
    if (data.length > 64 << 10) throw _invalid;
    await _save(_key(sourceId), data);
  }

  Future<void> remove(String sourceId) async {
    await _remove(_key(sourceId));
    await _remove(_sessionKey(sourceId));
  }

  Future<MangaChallengeSession?> peekSession(String sourceId, {DateTime? now, String cacheId = ''}) =>
      _loadSession(sourceId, now, cacheId, cleanup: false);

  Future<MangaChallengeSession?> readSession(String sourceId, {DateTime? now, String cacheId = ''}) =>
      _loadSession(sourceId, now, cacheId, cleanup: true);

  Future<MangaChallengeSession?> _loadSession(String id, DateTime? now, String cacheId, {required bool cleanup}) async {
    final key = _sessionKey(id);
    final data = await _read(key);
    if (data == null) return null;
    try {
      if (data.length <= 32 << 10) {
        final row = jsonDecode(data) as Map<String, Object?>;
        // 旧请求不能清掉另一授权代次刚保存的会话。
        if ((row['cacheId'] ?? '') != cacheId) return null;
        final session = MangaChallengeSession.fromJson(row);
        if (session != null && session.isValidAt(now ?? DateTime.now())) return session;
      }
    } catch (_) {
      // 格式错误视作失效。预览只读，不清理原件。
    }
    if (cleanup) await _remove(key);
    return null;
  }

  Future<void> saveSession(String sourceId, MangaChallengeSession session, {String cacheId = ''}) async {
    if (session.isEmpty) {
      await _remove(_sessionKey(sourceId));
      return;
    }
    final data = jsonEncode({...session.toJson(), if (cacheId.isNotEmpty) 'cacheId': cacheId});
    if (data.length > 32 << 10) throw _invalid;
    await _save(_sessionKey(sourceId), data);
  }

  Future<void> clearSession(String sourceId) => _remove(_sessionKey(sourceId));

  // 也回收已经撤销或卸载的来源会话，保留同一安全库内的敏感偏好。
  Future<int> clearAllSessions() async {
    var count = 0;
    for (final key in await _keys()) {
      if (!key.startsWith('session.')) continue;
      await _remove(key);
      count++;
    }
    return count;
  }

  Future<bool> hasSession(String sourceId, {DateTime? now}) async =>
      await readSession(sourceId, now: now) != null;
}

final class SecureMangaSourceVault extends MangaSourceVault {
  final _storage = const FlutterSecureStorage(
    aOptions: AndroidOptions(storageNamespace: 'superxd_manga_source', resetOnError: false),
    iOptions: IOSOptions(accountName: 'superxd_manga_source', accessibility: KeychainAccessibility.first_unlock_this_device),
  );

  @override
  Future<String?> _read(String key) => _storage.read(key: key);

  @override
  Future<void> _save(String key, String value) => _storage.write(key: key, value: value);

  @override
  Future<void> _remove(String key) => _storage.delete(key: key);

  @override
  Future<List<String>> _keys() async => (await _storage.readAll()).keys.toList();

  @override
  Future<void> deleteAll() => _storage.deleteAll();
}

final class MemoryMangaSourceVault extends MangaSourceVault {
  MemoryMangaSourceVault([Map<String, String>? storage]) : _values = storage ?? {};

  final Map<String, String> _values;

  @override
  Future<String?> _read(String key) async => _values[key];

  @override
  Future<void> _save(String key, String value) async => _values[key] = value;

  @override
  Future<void> _remove(String key) async => _values.remove(key);

  @override
  Future<List<String>> _keys() async => _values.keys.toList();

  @override
  Future<void> deleteAll() async => _values.clear();
}
