import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';

const _invalid = MangaRemoteException('保存的图源配置不可用', code: MangaErrorCode.corrupt);
const _serverPrefix = 'server.';
const _pendingKey = 'pendingServer';
final _linkKeyPattern = RegExp(r'^[0-9a-f]{64}$');

String _serverKey(String id) {
  if (!validMangaInstanceId(id)) throw _invalid;
  return '$_serverPrefix$id';
}

String _linkKey(String id, String key) {
  if (!validMangaInstanceId(id) || !_linkKeyPattern.hasMatch(key)) throw _invalid;
  return 'link.$id.$key';
}

Uri _checkLink(Uri? uri) {
  if (uri == null ||
      uri.toString().length > 4096 ||
      !uri.hasAuthority ||
      uri.host.isEmpty ||
      uri.hasFragment ||
      uri.userInfo.isNotEmpty ||
      // [人工决策-2026-12-24 17:20:00] OPDS 可保存局域网 HTTP 目录，联网时再核对实例同源和私网开关。
      uri.scheme != 'https' && !(uri.scheme == 'http' && isMangaLocalHost(uri.host))) {
    throw _invalid;
  }
  return uri;
}

MangaRemoteServerConfig _decode(String id, String raw) {
  if (raw.length > 64 << 10) throw _invalid;
  try {
    final data = jsonDecode(raw);
    if (data is! Map<String, Object?> || data['version'] != 1) throw _invalid;
    final allowPrivate = data['allowPrivateNetwork'] as bool;
    final kind = MangaRemoteKind.values.byName(data['kind'] as String);
    return MangaRemoteServerConfig(
      instanceId: id,
      kind: kind,
      displayName: data['displayName'] as String,
      origin: parseMangaRemoteOrigin(
        data['origin'] as String,
        allowPrivateNetwork: allowPrivate,
        preserveDirectory: kind == MangaRemoteKind.opds,
      ),
      authKind: MangaRemoteAuthKind.values.byName(data['authKind'] as String),
      username: data['username'] as String,
      secret: data['secret'] as String,
      allowPrivateNetwork: allowPrivate,
      consentVersion: data['consentVersion'] as int,
      useRest: data['useRest'] as bool,
      cacheId: data['cacheId'] as String,
    )..validate();
  } catch (_) {
    // JSON 与枚举的原异常会附带输入。解析失败不覆盖、不删除原值。
    throw _invalid;
  }
}

abstract base class _Vault implements MangaRemoteVaultPort, MangaRemoteLinkVaultPort {
  Future<String?> _read(String key);
  Future<void> _write(String key, String value);
  Future<void> _delete(String key);
  Future<Map<String, String>> _all();

  @override
  Future<List<MangaRemoteServerSummary>> list() async => [
    for (final item in (await _all()).entries)
      if (item.key.startsWith(_serverPrefix)) _decode(item.key.substring(_serverPrefix.length), item.value).summary,
  ];

  @override
  Future<MangaRemoteServerConfig?> read(String instanceId) async {
    final raw = await _read(_serverKey(instanceId));
    return raw == null ? null : _decode(instanceId, raw);
  }

  String _encode(MangaRemoteServerConfig config) {
    config.validate();
    return jsonEncode({
        'version': 1,
        'kind': config.kind.name,
        'displayName': config.displayName,
        'origin': config.origin.toString(),
        'authKind': config.authKind.name,
        'username': config.username,
        'secret': config.secret,
        'allowPrivateNetwork': config.allowPrivateNetwork,
        'consentVersion': config.consentVersion,
        'useRest': config.useRest,
        'cacheId': config.cacheId,
      });
  }

  @override
  Future<void> save(MangaRemoteServerConfig config) => _write(_serverKey(config.instanceId), _encode(config));

  @override
  Future<MangaServerWrite?> pendingWrite() async {
    final raw = await _read(_pendingKey);
    if (raw == null) return null;
    try {
      if (raw.length > 256 << 10) throw _invalid;
      final data = jsonDecode(raw) as Map<String, Object?>;
      final id = data['id'] as String;
      if (data['version'] != 1 || !validMangaInstanceId(id)) throw _invalid;
      final old = data['old'] as String?;
      return (old: old == null ? null : _decode(id, old), next: _decode(id, data['next'] as String));
    } catch (_) {
      throw _invalid;
    }
  }

  @override
  Future<void> prepareWrite(MangaServerWrite write) async {
    final old = write.old;
    if (old != null && old.instanceId != write.next.instanceId) throw _invalid;
    await _write(_pendingKey, jsonEncode({
      'version': 1,
      'id': write.next.instanceId,
      'old': old == null ? null : _encode(old),
      'next': _encode(write.next),
    }));
  }

  @override
  Future<void> finishWrite() => _delete(_pendingKey);

  @override
  Future<void> removeUnpublished(String instanceId) => _delete(_serverKey(instanceId));

  @override
  Future<Uri?> readLink(String instanceId, String key, {String cacheId = ''}) async {
    final value = await _read(_linkKey(instanceId, key));
    // 带签名的目录入口绑定当时的授权代次。换账号后须重新选择该目录。
    if (value == null || !value.startsWith('$cacheId\n')) return null;
    return _checkLink(Uri.tryParse(value.substring(cacheId.length + 1)));
  }

  @override
  Future<void> saveLink(String instanceId, String key, Uri uri, {String cacheId = ''}) async {
    if (cacheId.isNotEmpty && !validMangaInstanceId(cacheId)) throw _invalid;
    await _write(_linkKey(instanceId, key), '$cacheId\n${_checkLink(uri)}');
  }

  @override
  Future<void> remove(String instanceId) async {
    final key = _serverKey(instanceId);
    // 仅主动删除实例时枚举其 OPDS 定位符。常规列表由书库提供，读章按不透明键单独取。
    final links = (await _all()).keys.where((k) => k.startsWith('link.$instanceId.')).toList();
    for (final link in links) {
      await _delete(link);
    }
    await _delete(key);
  }
}

final class SecureMangaRemoteVault extends _Vault {
  final _storage = const FlutterSecureStorage(
    aOptions: AndroidOptions(storageNamespace: 'superxd_manga_remote', resetOnError: false),
    iOptions: IOSOptions(accountName: 'superxd_manga_remote', accessibility: KeychainAccessibility.first_unlock_this_device),
  );

  @override
  Future<String?> _read(String key) => _storage.read(key: key);

  @override
  Future<void> _write(String key, String value) => _storage.write(key: key, value: value);

  @override
  Future<void> _delete(String key) => _storage.delete(key: key);

  @override
  Future<Map<String, String>> _all() => _storage.readAll();

  @override
  Future<void> deleteAll() => _storage.deleteAll();
}

final class MemoryMangaRemoteVault extends _Vault {
  final _values = <String, String>{};

  @override
  Future<String?> _read(String key) async => _values[key];

  @override
  Future<void> _write(String key, String value) async => _values[key] = value;

  @override
  Future<void> _delete(String key) async => _values.remove(key);

  @override
  Future<Map<String, String>> _all() async => _values;

  @override
  Future<void> deleteAll() async => _values.clear();
}
