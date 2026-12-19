part of 'package:superxd/gateway/manga/manga_gateway_workspace.dart';

const _snapshotFile = 'superxd-manga-snapshot.sxdenc';
const _manifestFile = 'superxd-manga-manifest.json';
const _snapshotLimit = 64 << 20;
const _sidecarLimit = MangaSidecarCodec.maxExpandedBytes;
const _badSnapshot = MangaRemoteException('加密快照无效或损坏', code: MangaErrorCode.corrupt);
const _noValidator = MangaRemoteException('服务器未提供强 ETag，已停止同步');
const _noKey = MangaRemoteException('请先生成或导入同步密钥', code: MangaErrorCode.unauthorized);
const _blocked = MangaSyncOutcome(status: MangaSyncStatus.blockedLocalMode, message: '仅本机模式已停用 WebDAV');
final _strongTag = RegExp(r'^"[\x21\x23-\x7e\x80-\xff]*"$');

String? _etag(String? value) => value != null && value.length <= 512 && _strongTag.hasMatch(value) ? value : null;

class _DavSession {
  _DavSession(this.config, http.Client? client, this.check, this.cancel)
    : collection = config.collectionUri,
      _owns = client == null,
      _transport = client != null
          ? CampusHttp('manga_sync', client: client)
          : config.allowPrivateNetwork
          ? CampusHttp('manga_sync')
          : CampusHttp.publicOnly('manga_sync');

  final MangaWebDavConfig config;
  final Uri collection;
  final void Function() check;
  final Future<void> cancel;
  final CampusHttp _transport;
  final bool _owns;

  void close() {
    if (_owns) _transport.close();
  }

  Future<http.Response> send(String method, String file, {Uint8List? body, String? match, bool create = false}) async {
    check();
    final uri = collection.resolve(file);
    // 只请求已确认的精确来源，不向任何重定向地址转发认证头或正文。
    if (uri.scheme != 'https' || uri.origin != collection.origin) throw _restricted;
    final resource = switch (file) {
      _snapshotFile => 'snapshot',
      _manifestFile => 'manifest',
      _ => 'collection',
    };
    final response = await _transport.send(
      method,
      uri,
      headers: {
        if (config.username.isNotEmpty)
          'Authorization': 'Basic ${base64.encode(utf8.encode('${config.username}:${config.password}'))}',
        'If-Match': ?match,
        if (create) 'If-None-Match': '*',
        if (body != null) 'Content-Type': file == _manifestFile ? 'application/json' : 'application/octet-stream',
      },
      bodyBytes: body,
      followRedirects: false,
      cancel: cancel,
      logUri: Uri(path: '/manga/webdav/$resource'),
      limit: file == _snapshotFile && method != 'PUT' ? _snapshotLimit : 16 << 10,
      timeout: const Duration(seconds: 90),
      idleTimeout: const Duration(seconds: 15),
    );
    check();
    if (response.statusCode == 401 || response.statusCode == 403) {
      throw const MangaRemoteException('请核对 WebDAV 账号及目录权限', code: MangaErrorCode.unauthorized);
    }
    return response;
  }

  Future<String?> head() async {
    final response = await send('HEAD', _snapshotFile);
    if (response.statusCode == 404) return null;
    if (response.statusCode != 200) throw const MangaRemoteException('无法读取远端快照信息');
    return _etag(response.headers['etag']) ?? (throw _noValidator);
  }

  // 某些服务器的 PUT 只返回 204。此时不能接受随后 HEAD 的版本，
  // 只有同一次 GET 返回的强 ETag 与逐字节一致的快照才能作为下次覆盖依据。
  Future<String?> confirmUpload(http.Response response, Uint8List encrypted) async {
    final tag = response.headers['etag'];
    if (tag != null) return _etag(tag) ?? (throw _noValidator);
    final read = await send('GET', _snapshotFile);
    if (read.statusCode != 200) throw const MangaRemoteException('上传结果未知，请核对远端');
    final stored = read.bodyBytes;
    if (stored.length != encrypted.length) return null;
    for (var i = 0; i < stored.length; i++) {
      if (stored[i] != encrypted[i]) return null;
    }
    return _etag(read.headers['etag']) ?? (throw _noValidator);
  }
}

// SXDW1 | 版本 | 指纹(16) | SHA-256(32) | 盐(32) | nonce(12) | 密文 | MAC(16)。
// 固定长度头和远端路径一起认证。路径只参与 AAD，不出现在信封或公开清单中。
final class _DavSnapshot {
  _DavSnapshot(this.backup, this.sidecar);

  final Uint8List backup;
  final Uint8List sidecar;
  static const _header = 98;
  static final _magic = ascii.encode('SXDW1');
  static final _cipher = crypt.AesGcm.with256bits();
  static final _kdf = crypt.Hkdf(hmac: crypt.Hmac.sha256(), outputLength: 32);

  static Future<crypt.SecretKey> _derive(MangaSyncKey key, List<int> salt) =>
      _kdf.deriveKey(secretKey: crypt.SecretKey(key.key), nonce: salt, info: utf8.encode('SXD1-manga-webdav-v1'));

  Uint8List bundle() {
    if (sidecar.length > _sidecarLimit || backup.length + sidecar.length + 4 > _snapshotLimit) throw _badSnapshot;
    final plain = Uint8List(4 + backup.length + sidecar.length);
    ByteData.sublistView(plain).setUint32(0, backup.length);
    plain.setRange(4, 4 + backup.length, backup);
    plain.setAll(4 + backup.length, sidecar);
    return plain;
  }

  Future<({String digest, Uint8List? encrypted})> prepare(MangaSyncKey key, String path, String? previous) =>
      Isolate.run(() async {
        final plain = bundle();
        final digest = sha256.convert(plain).toString();
        if (previous == digest) return (digest: digest, encrypted: null);
        return (digest: digest, encrypted: await _encrypt(key, path, plain));
      });

  Future<Uint8List> _encrypt(MangaSyncKey key, String path, Uint8List plain) async {
    final salt = secureRandomBytes(32);
    final nonce = secureRandomBytes(12);
    final header = [..._magic, 1, ...ascii.encode(key.fingerprint), ...sha256.convert(backup).bytes, ...salt, ...nonce];
    final packed = gzip.encode(plain);
    if (packed.length + _header + 16 > _snapshotLimit) throw _badSnapshot;
    final box = await _cipher.encrypt(
      packed,
      secretKey: await _derive(key, salt),
      nonce: nonce,
      aad: [...header, ...utf8.encode(path)],
    );
    return (BytesBuilder(copy: false)
          ..add(header)
          ..add(box.cipherText)
          ..add(box.mac.bytes))
        .takeBytes();
  }

  static Future<({Uint8List backup, MangaSidecarPayload sidecar, String hash, String digest})?> decrypt(
    MangaSyncKey key,
    String path,
    Uint8List bytes,
  ) => Isolate.run(() async {
    if (bytes.length <= _header + 16 ||
        bytes.length > _snapshotLimit ||
        ascii.decode(bytes.sublist(0, 5)) != 'SXDW1' ||
        bytes[5] != 1) {
      throw _badSnapshot;
    }
    if (ascii.decode(bytes.sublist(6, 22)) != key.fingerprint) return null;
    final packed = await _cipher.decrypt(
      crypt.SecretBox(
        Uint8List.sublistView(bytes, _header, bytes.length - 16),
        nonce: bytes.sublist(86, _header),
        mac: crypt.Mac(bytes.sublist(bytes.length - 16)),
      ),
      secretKey: await _derive(key, bytes.sublist(54, 86)),
      aad: [...bytes.take(_header), ...utf8.encode(path)],
    );
    final plain = await decompressMangaPayload(
      packed is Uint8List ? packed : Uint8List.fromList(packed),
      limit: _snapshotLimit,
    );
    if (plain.length < 5) throw _badSnapshot;
    final end = ByteData.sublistView(plain).getUint32(0) + 4;
    if (end <= 4 || end >= plain.length || plain.length - end > _sidecarLimit) throw _badSnapshot;
    final backup = Uint8List.sublistView(plain, 4, end);
    final hash = sha256.convert(backup);
    if (hash != Digest(bytes.sublist(22, 54))) throw _badSnapshot;
    final json = jsonDecode(utf8.decode(Uint8List.sublistView(plain, end))) as Map<String, Object?>;
    return (
      backup: backup,
      sidecar: MangaSidecarPayload.fromJson(json),
      hash: hash.toString(),
      digest: sha256.convert(plain).toString(),
    );
  });
}

extension _WebDav on _RemoteWorkspace {
  Future<MangaWebDavSummary> _webDavSummary() => _syncLock.synchronized(() async {
    final config = await _syncVault.read();
    final key = await _syncKeyVault.read();
    return (await _gate(() => _db.syncState(config, fingerprint: key?.fingerprint ?? ''))).summary;
  });

  MangaWebDavConfig _withCredentials(MangaWebDavConfig config, MangaWebDavConfig? previous) {
    config.validate();
    if (config.password.isNotEmpty || config.username.isEmpty) return config;
    if (previous == null ||
        previous.serverUrl != config.serverUrl ||
        previous.remotePath != config.remotePath ||
        previous.username != config.username) {
      throw const MangaRemoteException('请填写此账号的 WebDAV 密码', code: MangaErrorCode.unauthorized);
    }
    return MangaWebDavConfig(
      serverUrl: config.serverUrl,
      remotePath: config.remotePath,
      username: config.username,
      password: previous.password,
      allowPrivateNetwork: config.allowPrivateNetwork,
      autoSyncEnabled: config.autoSyncEnabled,
    );
  }

  Future<void> _refreshSyncSchedule() async {
    final prefs = await _gate(() async {
      final prefs = await _db.maintenancePreferences();
      await _backups.writeSchedule(prefs);
      return prefs;
    });
    await _onMaintenanceChanged?.call(prefs);
  }

  Future<void> _saveWebDavConfig(MangaWebDavConfig value) {
    _cancelWebDav();
    return _syncLock.synchronized(() async {
      final previous = await _syncVault.read();
      final config = _withCredentials(value, previous);
      if (config.autoSyncEnabled && await _syncKeyVault.read() == null) throw _noKey;
      await _syncVault.write(config);
      try {
        await _gate(() => _db.saveSyncTarget(config), write: true);
      } catch (_) {
        if (previous == null) {
          await _syncVault.deleteAll();
        } else {
          await _syncVault.write(previous);
        }
        rethrow;
      }
      _conflictEtag = null;
      await _refreshSyncSchedule();
    });
  }

  Future<void> _removeWebDavConfig() {
    _cancelWebDav();
    return _syncLock.synchronized(() async {
      await _gate(_db.removeSyncTarget, write: true);
      await _syncVault.deleteAll();
      _conflictEtag = null;
      await _refreshSyncSchedule();
    });
  }

  Future<void> _installKey(MangaSyncKey key) {
    _cancelWebDav();
    return _syncLock.synchronized(() async {
      // 先撤掉旧密钥对应的自动写权限和覆盖凭据。新密钥第一次遇到远端数据须再次确认。
      await _gate(_db.resetSyncKeyState, write: true);
      _conflictEtag = null;
      await _refreshSyncSchedule();
      await _syncKeyVault.write(key);
    });
  }

  Future<MangaSyncKeyBackup> _generateSyncKey() async {
    final key = MangaSyncKey.generate();
    await _installKey(key);
    return MangaSyncKeyBackup(recoveryCode: key.recoveryCode, fingerprint: key.fingerprint, createdAt: key.createdAt);
  }

  Future<void> _importSyncKey(String code) async => _installKey(MangaSyncKey.parse(code));

  Future<T> _withDav<T>(
    MangaWebDavConfig config,
    Future<T> Function(_DavSession) action, {
    bool Function()? active,
  }) async {
    final stop = _syncStop = Completer<void>();
    void check() {
      if (_closed || stop.isCompleted || !(active?.call() ?? true)) throw _cancelled;
      if (!_http.network.allows(NetworkService.mangaSync) ||
          active != null && !_http.network.allows(NetworkService.mangaAuto)) {
        throw _restricted;
      }
    }

    final session = _DavSession(
      config,
      _syncClient,
      check,
      active == null || _networkStop == null ? stop.future : Future.any([stop.future, _networkStop!.future]),
    );
    try {
      check();
      return await action(session);
    } finally {
      _syncStop = null;
      session.close();
    }
  }

  Future<void> _testWebDavConnection(MangaWebDavConfig value) => _syncLock.synchronized(() async {
    if (!_http.network.allows(NetworkService.mangaSync)) throw _restricted;
    final config = _withCredentials(value, await _syncVault.read());
    try {
      await _withDav(config, (dav) async {
        final response = await dav.send('HEAD', '');
        if (response.statusCode < 200 || response.statusCode >= 300) {
          throw const MangaRemoteException('请核对远端目录或访问权限');
        }
      });
    } on MangaRemoteException {
      rethrow;
    } catch (error, stack) {
      campusLog('[MangaSync] action=test errorType=${error.runtimeType}\n$stack');
      throw const MangaRemoteException('无法连接 WebDAV');
    }
  });

  Future<MangaSyncOutcome> _syncWebDav({
    bool pushOnly = false,
    bool pullOnly = false,
    MangaSyncResolution? resolution,
    bool automatic = false,
    bool Function()? active,
  }) => _syncLock.synchronized(() async {
    if (resolution == MangaSyncResolution.cancel) {
      _conflictEtag = null;
      return const MangaSyncOutcome(status: MangaSyncStatus.idle);
    }
    if (pushOnly && pullOnly) throw ArgumentError('不能同时指定仅推送和仅拉取');
    if (!_http.network.allows(NetworkService.mangaSync) ||
        automatic && !_http.network.allows(NetworkService.mangaAuto)) {
      return _blocked;
    }
    if (_closed || !(active?.call() ?? true)) return const MangaSyncOutcome(status: MangaSyncStatus.idle);
    campusLog('[MangaSync] action=start automatic=$automatic');
    late MangaSyncOutcome result;
    String? digest;
    try {
      final config = await _syncVault.read();
      final state = await _gate(() => _db.syncState(config));
      if (config == null || !state.summary.configured) {
        throw const MangaRemoteException('请先保存 WebDAV 设置');
      }
      if (automatic && !state.summary.autoSyncEnabled) {
        return const MangaSyncOutcome(status: MangaSyncStatus.idle);
      }
      final key = await _syncKeyVault.read() ?? (throw _noKey);
      result = await _withDav(config, (dav) async {
        final remote = await dav.head();
        final last = _etag(state.summary.lastEtag);
        final pull = pullOnly || resolution == MangaSyncResolution.applyRemoteMerge;
        // 覆盖授权只对用户刚才看到的那个版本有效。弹窗期间再次变化也要重新询问。
        if (resolution != null && _conflictEtag != null && _conflictEtag != (remote ?? '')) {
          return _conflict(dav, remote, last);
        }
        if (pull) {
          if (remote == null) throw const MangaRemoteException('远端还没有快照');
          return _pullSnapshot(dav, key, remote, last, (value) => digest = value);
        }
        final force = resolution == MangaSyncResolution.keepLocalForcePush;
        if (remote != last && !force) return _conflict(dav, remote, last);
        final local = await _buildSnapshot(dav.check);
        final prepared = await local.snapshot.prepare(
          key,
          dav.collection.path,
          !pushOnly && !force && remote != null ? state.digest : null,
        );
        dav.check();
        digest = prepared.digest;
        final encrypted = prepared.encrypted;
        if (encrypted == null) {
          return MangaSyncOutcome(status: MangaSyncStatus.upToDate, etag: remote, syncedAt: _clock().toUtc());
        }
        final directory = await dav.send('MKCOL', '');
        if (!const {201, 405, 301}.contains(directory.statusCode)) {
          throw const MangaRemoteException('无法创建 WebDAV 目录');
        }
        final response = await dav.send('PUT', _snapshotFile, body: encrypted, match: remote, create: remote == null);
        if (response.statusCode == 412) return _preconditionFailed(dav, last);
        if (!const {200, 201, 204}.contains(response.statusCode)) throw const MangaRemoteException('上传未确认，请核对远端');
        final etag = await dav.confirmUpload(response, encrypted);
        if (etag == null) return _preconditionFailed(dav, last);
        final now = _clock().toUtc();
        var warning = '';
        try {
          final manifest = await dav.send(
            'PUT',
            _manifestFile,
            body: utf8.encode(
              jsonEncode({
                'version': 1,
                'etag': etag,
                'createdAtUtc': now.toIso8601String(),
                'mangaCount': local.mangaCount,
                'chapterCount': local.chapterCount,
                'keyFingerprint': key.fingerprint,
              }),
            ),
          );
          if (!const {200, 201, 204}.contains(manifest.statusCode)) throw _badSnapshot;
        } catch (error, stack) {
          // 清单只用于预览，不影响已经成功且由强 ETag 确认的快照提交。
          campusLog('[MangaSync] action=manifest errorType=${error.runtimeType}\n$stack');
          warning = '快照已上传，预览清单未确认';
        }
        return MangaSyncOutcome(status: MangaSyncStatus.uploaded, etag: etag, syncedAt: now, message: warning);
      }, active: active);
    } catch (error, stack) {
      campusLog('[MangaSync] action=sync errorType=${error.runtimeType}\n$stack');
      result = !_http.network.allows(NetworkService.mangaSync)
          ? _blocked
          : MangaSyncOutcome(
              status: MangaSyncStatus.failed,
              message: error is MangaRemoteException ? error.message : '同步未完成，请核对密钥、远端快照及连接',
            );
    }
    // 后台任务只能更新持久化状态，不能替换前台弹窗正在确认的版本。
    if (!automatic) _conflictEtag = result.conflict?.remoteEtag;
    await _gate(() => _db.recordSync(result, digest));
    if (!automatic && result.syncedAt != null) await _refreshSyncSchedule();
    campusLog('[MangaSync] action=finish status=${result.status.name}');
    return result;
  });

  Future<({int mangaCount, int chapterCount, _DavSnapshot snapshot})> _buildSnapshot(void Function() check) =>
      _gate(() async {
        check();
        final file = File('${_cache.path}/${const Uuid().v4()}.tachibk');
        final report = await _backupService.exportVerified(
          file,
          const MangaExportOptions(includeNonFavorites: true),
          checkActive: check,
        );
        try {
          final backup = await readLocalFile(file, _snapshotLimit);
          final sidecar = utf8.encode(jsonEncode((await _db.extractSidecarPayload()).toJson()));
          check();
          return (
            mangaCount: report.mangaCount,
            chapterCount: report.chapterCount,
            snapshot: _DavSnapshot(backup, sidecar),
          );
        } finally {
          await file.delete();
        }
      });

  Future<MangaSyncOutcome> _preconditionFailed(_DavSession dav, String? last) async {
    String? current;
    try {
      current = await dav.head();
    } catch (error, stack) {
      campusLog('[MangaSync] action=conflict_head errorType=${error.runtimeType}\n$stack');
    }
    return _conflict(dav, current, last);
  }

  Future<MangaSyncOutcome> _conflict(_DavSession dav, String? remote, String? last) async {
    var manifest = <String, Object?>{};
    if (remote != null) {
      try {
        final response = await dav.send('GET', _manifestFile);
        if (response.statusCode == 200) {
          final info = jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, Object?>;
          if (info['etag'] == null || info['etag'] == remote) manifest = info;
        }
      } catch (error, stack) {
        campusLog('[MangaSync] action=preview errorType=${error.runtimeType}\n$stack');
      }
    }
    dav.check();
    int count(Object? value) => value is int && value >= 0 && value <= 0x7fffffff ? value : 0;
    final fingerprint = manifest['keyFingerprint'];
    final created = manifest['createdAtUtc'];
    final counts = await _gate(_db.syncCounts);
    return MangaSyncOutcome(
      status: MangaSyncStatus.conflict,
      conflict: MangaSyncConflict(
        remoteEtag: remote ?? '',
        localEtag: last,
        remoteCreatedAt: created is String && created.length <= 40 ? DateTime.tryParse(created)?.toUtc() : null,
        remoteMangaCount: count(manifest['mangaCount']),
        remoteChapterCount: count(manifest['chapterCount']),
        remoteKeyFingerprint: fingerprint is String && RegExp(r'^[0-9a-f]{16}$').hasMatch(fingerprint)
            ? fingerprint
            : '',
        localMangaCount: counts.books,
        localChapterCount: counts.chapters,
      ),
    );
  }

  Future<MangaSyncOutcome> _pullSnapshot(
    _DavSession dav,
    MangaSyncKey key,
    String remote,
    String? last,
    void Function(String) verified,
  ) async {
    final response = await dav.send('GET', _snapshotFile, match: remote);
    if (response.statusCode == 412) return _preconditionFailed(dav, last);
    if (response.statusCode != 200) throw const MangaRemoteException('无法下载快照');
    final etag = _etag(response.headers['etag']) ?? (throw _noValidator);
    if (etag != remote) return _conflict(dav, etag, last);
    final snapshot = await _DavSnapshot.decrypt(key, dav.collection.path, response.bodyBytes);
    if (snapshot == null) {
      return const MangaSyncOutcome(status: MangaSyncStatus.keyMismatch, message: '密钥指纹不同，请导入对应的恢复码');
    }
    verified(snapshot.digest);
    final summary = await _gate(() async {
      dav.check();
      final file = File('${_cache.path}/${const Uuid().v4()}.tachibk');
      await file.create(exclusive: true);
      try {
        await file.writeAsBytes(snapshot.backup, flush: true);
        final plan = await _backupService.inspectBackup(file, expectedSha256: snapshot.hash);
        try {
          dav.check();
          return await _backupService.restoreBackup(plan, sidecar: snapshot.sidecar);
        } finally {
          await _backupService.discardBackup(plan);
        }
      } finally {
        await file.delete();
      }
    }, write: true);
    if (_onWidgetChanged case final publish?) {
      try {
        await publish(await _gate(_db.loadReadingWidgetSnapshot));
      } catch (error, stack) {
        campusLog('[MangaSync] action=widget errorType=${error.runtimeType}\n$stack');
      }
    }
    return MangaSyncOutcome(
      status: MangaSyncStatus.downloaded,
      etag: etag,
      syncedAt: _clock().toUtc(),
      restoreSummary: summary,
    );
  }
}
