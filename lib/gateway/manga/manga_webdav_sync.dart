part of 'package:superxd/gateway/manga/manga_gateway_workspace.dart';

const _snapshotFile = 'superxd-manga-snapshot.sxdenc';
const _manifestFile = 'superxd-manga-manifest.json';
const _snapshotLimit = 64 << 20;
const _sidecarLimit = MangaSidecarCodec.maxExpandedBytes;
const _badSnapshot = MangaRemoteException('加密快照无效或损坏', code: MangaErrorCode.corrupt);
const _noValidator = MangaRemoteException('网盘未提供强 ETag，可手动开启「兼容弱 ETag 网盘」');
const _noKey = MangaRemoteException('请先生成或导入同步密钥', code: MangaErrorCode.unauthorized);
const _blocked = MangaSyncOutcome(status: MangaSyncStatus.blockedLocalMode, message: '仅本机模式已停用 WebDAV');
final _strongTag = RegExp(r'^"[\x21\x23-\x7e\x80-\xff]*"$');

String? _etag(String? value) => value != null && value.length <= 512 && _strongTag.hasMatch(value) ? value : null;

// 强校验依赖服务器执行条件请求。兼容模式还会把时间、长度和密文摘要绑定到冲突弹窗。
String _davVersion(MangaRemoteValidator? value, {required bool compat}) {
  if (value == null) return 'missing';
  if (!compat) return value.etag!;
  return jsonEncode([value.etag, value.lastModified?.toIso8601String(), value.bytesLength, value.snapshotSha256]);
}

bool _davMatches(MangaRemoteValidator? current, MangaRemoteValidator? previous, {required bool compat}) {
  if (current == null || previous == null) return current == previous;
  if (current.etag != previous.etag) return false;
  if (!compat) return previous.kind == MangaRemoteValidatorKind.strongEtag;
  // v6 的记录没有远端密文摘要，开启兼容后必须重新确认一次。
  if (previous.snapshotSha256 == null || current.snapshotSha256 != previous.snapshotSha256 ||
      current.bytesLength != previous.bytesLength) {
    return false;
  }
  return current.lastModified == previous.lastModified ||
      previous.kind == MangaRemoteValidatorKind.strongEtag && previous.lastModified == null;
}

typedef _DavRead = ({MangaRemoteValidator version, Uint8List? data, bool identical});

class _DavSession {
  _DavSession(this.config, http.Client? client, this.check, this.cancel)
    : collection = config.collectionUri,
      _owns = client == null {
    // [人工决策-2026-12-24 17:20:00] HTTP 使用和自托管图源相同的局域网对端校验。
    _transport = collection.isScheme('http')
        ? mangaLanHttp('manga_sync', client: client)
        : client != null || config.allowPrivateNetwork
        ? CampusHttp('manga_sync', client: client)
        : CampusHttp.publicOnly('manga_sync');
  }

  final MangaWebDavConfig config;
  final Uri collection;
  final void Function() check;
  final Future<void> cancel;
  late final CampusHttp _transport;
  final bool _owns;

  void close() {
    if (_owns) _transport.close();
  }

  Future<http.Response> send(
    String method,
    String file, {
    Uint8List? body,
    String? match,
    DateTime? unmodifiedSince,
    bool create = false,
    Future<List<int>> Function(Stream<List<int>>, int)? collect,
  }) async {
    check();
    final uri = collection.resolve(file);
    // 只请求已确认的精确来源，不向任何重定向地址转发认证头或正文。
    if (uri.origin != collection.origin || uri.userInfo.isNotEmpty) throw _restricted;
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
        if (unmodifiedSince != null) 'If-Unmodified-Since': HttpDate.format(unmodifiedSince),
        if (method == 'GET' || method == 'HEAD') 'Cache-Control': 'no-cache',
        if (create) 'If-None-Match': '*',
        if (body != null) 'Content-Type': file == _manifestFile ? 'application/json' : 'application/octet-stream',
      },
      bodyBytes: body,
      collect: collect,
      followRedirects: false,
      cancel: cancel,
      logUri: Uri(path: '/manga/webdav/$resource'),
      limit: file == _snapshotFile && method != 'PUT' ? _snapshotLimit : 16 << 10,
      timeout: const Duration(seconds: 90),
      idleTimeout: const Duration(seconds: 15),
    );
    check();
    if (response.statusCode == 401 || response.statusCode == 403) {
      throw MangaRemoteException(
        '请核对 WebDAV 账号及目录权限',
        code: MangaErrorCode.unauthorized,
        statusCode: response.statusCode,
      );
    }
    return response;
  }

  MangaRemoteValidator validator(http.Response response, {String? digest, int? length, bool fallback = false}) {
    final raw = response.headers['etag']?.trim();
    final strong = _etag(raw);
    if (strong == null && !config.allowWeakEtagCompat) throw _noValidator;
    final weak = raw != null && raw.startsWith('W/') && raw.length <= 512 && _etag(raw.substring(2)) != null;
    if (raw != null && strong == null && !weak) throw const MangaRemoteException('网盘返回的 ETag 无效');
    final modified = response.headers['last-modified'];
    return MangaRemoteValidator(
      kind: strong == null || fallback ? MangaRemoteValidatorKind.weakCompat : MangaRemoteValidatorKind.strongEtag,
      etag: raw,
      lastModified: modified == null ? null : _parseModified(modified, strong: strong != null),
      snapshotSha256: digest,
      bytesLength: length,
    );
  }

  DateTime? _parseModified(String value, {required bool strong}) {
    try {
      return HttpDate.parse(value).toUtc();
    } on HttpException {
      if (strong) return null;
      throw const MangaRemoteException('网盘返回的修改时间无效');
    }
  }

  Future<MangaRemoteValidator?> inspect() async {
    if (config.allowWeakEtagCompat) return (await read())?.version;
    final response = await send('HEAD', _snapshotFile);
    if (response.statusCode == 404) return null;
    if (response.statusCode != 200) throw const MangaRemoteException('无法读取远端快照信息');
    return validator(response);
  }

  // 预检和写后回读流式计算摘要。只有明确拉取需要持有一份完整密文。
  Future<_DavRead?> read({String? match, bool keep = false, Uint8List? expected, bool fallback = false}) async {
    var count = 0;
    var same = true;
    late String digest;
    final response = await send('GET', _snapshotFile, match: match, collect: (stream, limit) async {
      final bytes = keep ? BytesBuilder(copy: false) : null;
      final hash = await sha256.bind(stream.map((chunk) {
        check();
        if (count + chunk.length > limit) throw CampusHttpTooLarge(limit);
        if (expected != null && same) {
          for (var i = 0; i < chunk.length; i++) {
            if (count + i >= expected.length || expected[count + i] != chunk[i]) {
              same = false;
              break;
            }
          }
        }
        count += chunk.length;
        bytes?.add(chunk);
        return chunk;
      })).first;
      digest = hash.toString();
      return bytes?.takeBytes() ?? const [];
    });
    if (response.statusCode == 404 || match != null && response.statusCode == 412) return null;
    if (response.statusCode != 200) throw const MangaRemoteException('无法读取远端快照，请核对远端');
    return (
      version: validator(response, digest: digest, length: count, fallback: fallback),
      data: keep ? response.bodyBytes : null,
      identical: expected != null && same && count == expected.length,
    );
  }

  // PUT 仅回 204 时不能接受随后 HEAD 的版本。兼容模式无论 PUT 回什么都必须逐字节回读。
  Future<MangaRemoteValidator?> confirmUpload(
    http.Response response,
    Uint8List encrypted,
    String digest, {
    required bool fallback,
  }) async {
    if (!config.allowWeakEtagCompat && response.headers['etag'] != null) {
      return validator(response, digest: digest, length: encrypted.length);
    }
    final stored = await read(expected: encrypted, fallback: fallback);
    if (stored == null || !stored.identical || stored.version.snapshotSha256 != digest) return null;
    final putTag = response.headers['etag']?.trim();
    if (putTag != null && stored.version.etag != putTag) return null;
    return stored.version;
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

  Future<({String digest, Uint8List? encrypted, String? encryptedDigest})> prepare(MangaSyncKey key, String path, String? previous) =>
      Isolate.run(() async {
        final plain = bundle();
        final digest = sha256.convert(plain).toString();
        if (previous == digest) return (digest: digest, encrypted: null, encryptedDigest: null);
        final encrypted = await _encrypt(key, path, plain);
        return (digest: digest, encrypted: encrypted, encryptedDigest: sha256.convert(encrypted).toString());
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
      allowWeakEtagCompat: config.allowWeakEtagCompat,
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
      _pendingConflict = null;
      await MangaScheduleException.afterCommit(_refreshSyncSchedule);
    });
  }

  Future<void> _removeWebDavConfig() {
    _cancelWebDav();
    return _syncLock.synchronized(() async {
      await _gate(_db.removeSyncTarget, write: true);
      await _syncVault.deleteAll();
      _pendingConflict = null;
      await MangaScheduleException.afterCommit(_refreshSyncSchedule);
    });
  }

  Future<void> _installKey(MangaSyncKey key) {
    _cancelWebDav();
    return _syncLock.synchronized(() async {
      // 先撤掉旧密钥对应的自动写权限和覆盖凭据。新密钥第一次遇到远端数据须再次确认。
      await _gate(_db.resetSyncKeyState, write: true);
      _pendingConflict = null;
      await MangaScheduleException.afterCommit(_refreshSyncSchedule);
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
          throw MangaRemoteException('请核对远端目录或访问权限', statusCode: response.statusCode);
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
    MangaSyncConflict? confirmedConflict,
    bool automatic = false,
    bool Function()? active,
  }) => _syncLock.synchronized(() async {
    final currentDialog = confirmedConflict == null || identical(confirmedConflict, _pendingConflict);
    if (resolution == MangaSyncResolution.cancel) {
      if (currentDialog) _pendingConflict = null;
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
        final compat = config.allowWeakEtagCompat;
        final last = state.summary.remote;
        final preferRemote = resolution == MangaSyncResolution.useRemote;
        final pull = pullOnly || resolution == MangaSyncResolution.applyRemoteMerge || preferRemote;
        // 兼容拉取直接使用本次 GET 的字节和版本，避免再下载同一份快照。
        final read = pull && compat ? await dav.read(keep: true) : null;
        final remote = pull && compat ? read?.version : await dav.inspect();
        // 同一工作区可能有多个前台入口。旧弹窗不能沿用后一次同步确认过的版本。
        if (resolution != null && (!currentDialog || _pendingConflict?.confirmationVersion != _davVersion(remote, compat: compat))) {
          return _conflict(dav, remote, last);
        }
        if (pull) {
          if (remote == null) throw const MangaRemoteException('远端还没有快照');
          return _pullSnapshot(dav, key, remote, last, (value) => digest = value, read, preferRemote);
        }
        final force = resolution == MangaSyncResolution.keepLocalForcePush;
        if (!force && !_davMatches(remote, last, compat: compat)) return _conflict(dav, remote, last);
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
          return MangaSyncOutcome(status: MangaSyncStatus.upToDate, remote: last, syncedAt: _clock().toUtc());
        }
        final weak = remote?.kind == MangaRemoteValidatorKind.weakCompat;
        if (automatic && weak) {
          return const MangaSyncOutcome(status: MangaSyncStatus.failed, message: '网盘仅支持弱校验，请手动推送');
        }
        if (remote == null) {
          final directory = await dav.send('MKCOL', '');
          if (!const {201, 405, 301}.contains(directory.statusCode)) {
            throw const MangaRemoteException('无法创建 WebDAV 目录');
          }
        }
        // 本机打包可能耗时。没有强 ETag 时，务必在真正写入前重新检查一次密文。
        if (compat && (weak || remote == null)) {
          final current = await dav.inspect();
          if (!_davMatches(current, remote, compat: true)) return _conflict(dav, current, last);
        }
        // If-Match 按强比较，不能把弱 ETag 去掉 W/ 当成强凭证。
        final modified = weak ? remote?.lastModified : null;
        var response = await dav.send(
          'PUT',
          _snapshotFile,
          body: encrypted,
          match: weak ? (modified == null ? '*' : null) : remote?.etag,
          unmodifiedSince: modified,
          create: remote == null,
        );
        // 没有随 412 返回原弱标签时，不能区分条件不成立与不支持条件请求。
        final rejectedTag = response.headers['etag']?.trim();
        final rejected = const {400, 501}.contains(response.statusCode) ||
            response.statusCode == 412 && weak && rejectedTag != null && rejectedTag == remote?.etag;
        final fallback = rejected && compat && !automatic;
        if (fallback) {
          // 只有明确拒收条件头且仍是同一份密文时才允许手动降级一次。超时、强校验 412 均不重发。
          final current = await dav.inspect();
          if (rejectedTag != null && rejectedTag != remote?.etag ||
              _davVersion(current, compat: true) != _davVersion(remote, compat: true)) {
            return _conflict(dav, current, last);
          }
          response = await dav.send('PUT', _snapshotFile, body: encrypted);
        }
        if (response.statusCode == 412) return _preconditionFailed(dav, last);
        if (rejected && !fallback) {
          throw MangaRemoteException(compat ? '网盘不支持条件写入，请手动同步' : '网盘拒绝条件写入，可手动开启「兼容弱 ETag 网盘」');
        }
        if (!const {200, 201, 204}.contains(response.statusCode)) throw const MangaRemoteException('上传未确认，请核对远端');
        final confirmed = await dav.confirmUpload(response, encrypted, prepared.encryptedDigest!, fallback: fallback);
        if (confirmed == null) return _preconditionFailed(dav, last);
        final now = _clock().toUtc();
        var warning = '';
        try {
          final manifest = await dav.send(
            'PUT',
            _manifestFile,
            body: utf8.encode(
              jsonEncode({
                'version': 1,
                'etag': confirmed.etag,
                'snapshotSha256': confirmed.snapshotSha256,
                'createdAtUtc': now.toIso8601String(),
                'mangaCount': local.mangaCount,
                'chapterCount': local.chapterCount,
                'keyFingerprint': key.fingerprint,
              }),
            ),
          );
          if (!const {200, 201, 204}.contains(manifest.statusCode)) throw _badSnapshot;
        } catch (error, stack) {
          // 清单只用于预览，不影响已经确认的快照提交。
          campusLog('[MangaSync] action=manifest errorType=${error.runtimeType}\n$stack');
          warning = '快照已上传，预览清单未确认';
        }
        return MangaSyncOutcome(status: MangaSyncStatus.uploaded, remote: confirmed, syncedAt: now, message: warning);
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
    if (!automatic) _pendingConflict = result.conflict;
    var recorded = false;
    try {
      await _gate(() => _db.recordSync(result, digest));
      recorded = true;
      if (!automatic && result.syncedAt != null) await _refreshSyncSchedule();
    } catch (error, stack) {
      if (result.syncedAt == null) rethrow;
      // 快照已确认或合并，不能改报同步失败或重发。保留预览警告和合并摘要。
      final action = recorded ? 'schedule' : 'record';
      campusLog('[MangaSync] action=$action errorType=${error.runtimeType}\n$stack');
      final committed = result.message.isNotEmpty ? result.message : switch (result.status) {
        MangaSyncStatus.uploaded => '已推送',
        MangaSyncStatus.downloaded => '已合并远端快照',
        _ => '已是最新',
      };
      final warning = recorded ? '排程更新失败' : '本机同步记录和排程未确认';
      result = MangaSyncOutcome(
        status: result.status,
        remote: result.remote,
        syncedAt: result.syncedAt,
        restoreSummary: result.restoreSummary,
        message: '$committed，$warning',
      );
    }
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

  Future<MangaSyncOutcome> _preconditionFailed(_DavSession dav, MangaRemoteValidator? last) async {
    MangaRemoteValidator? current;
    try {
      current = await dav.inspect();
    } catch (error, stack) {
      campusLog('[MangaSync] action=conflict_check errorType=${error.runtimeType}\n$stack');
      // 竞争后的新版本未知，不能把读取失败误作已删除，不能授权本机强推。
      return const MangaSyncOutcome(status: MangaSyncStatus.conflict, message: '快照冲突，请核对远端后重新同步');
    }
    return _conflict(dav, current, last);
  }

  Future<MangaSyncOutcome> _conflict(_DavSession dav, MangaRemoteValidator? remote, MangaRemoteValidator? last) async {
    var manifest = <String, Object?>{};
    if (remote != null) {
      try {
        final response = await dav.send('GET', _manifestFile);
        if (response.statusCode == 200) {
          final info = jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, Object?>;
          final matches = remote.kind == MangaRemoteValidatorKind.strongEtag
              ? info['etag'] == remote.etag
              : info['snapshotSha256'] == remote.snapshotSha256;
          if (matches) manifest = info;
        }
      } catch (error, stack) {
        campusLog('[MangaSync] action=preview errorType=${error.runtimeType}\n$stack');
      }
    }
    dav.check();
    // UI 以创建时间判断是否有可比较的摘要。缺项时不能把未知数量当成空书库。
    int? count(Object? value) => value is int && value >= 0 && value <= 0x7fffffff ? value : null;
    final books = count(manifest['mangaCount']);
    final chapters = count(manifest['chapterCount']);
    final fingerprint = manifest['keyFingerprint'];
    final created = manifest['createdAtUtc'];
    final instant = created is String && created.length <= 40 ? DateTime.tryParse(created) : null;
    final known = instant != null && instant.isUtc && books != null && chapters != null;
    final counts = await _gate(_db.syncCounts);
    return MangaSyncOutcome(
      status: MangaSyncStatus.conflict,
      conflict: MangaSyncConflict(
        remoteEtag: remote?.etag ?? '',
        localEtag: last?.etag,
        remoteSnapshotSha256: remote?.snapshotSha256,
        confirmationVersion: _davVersion(remote, compat: dav.config.allowWeakEtagCompat),
        remoteCreatedAt: known ? instant : null,
        remoteMangaCount: known ? books : 0,
        remoteChapterCount: known ? chapters : 0,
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
    MangaRemoteValidator remote,
    MangaRemoteValidator? last,
    void Function(String) verified,
    _DavRead? preflight,
    bool preferRemote,
  ) async {
    final read = preflight ?? await dav.read(match: remote.etag, keep: true);
    if (read == null) return _preconditionFailed(dav, last);
    if (read.version.etag != remote.etag) return _conflict(dav, read.version, last);
    final snapshot = await _DavSnapshot.decrypt(key, dav.collection.path, read.data!);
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
          return await _backupService.restoreBackup(plan, sidecar: snapshot.sidecar, preferRemote: preferRemote);
        } finally {
          await _backupService.discardBackup(plan);
        }
      } finally {
        await file.delete();
      }
    }, write: true);
    if (_onWidgetChanged case final publish?) {
      try {
        await _gate(() async {
          final locked = await _syncKeyVault.hasMangaPin();
          await publish(locked ? const MangaWidgetSnapshot(hasReading: false) : await _db.loadReadingWidgetSnapshot());
        });
      } catch (error, stack) {
        campusLog('[MangaSync] action=widget errorType=${error.runtimeType}\n$stack');
      }
    }
    return MangaSyncOutcome(
      status: MangaSyncStatus.downloaded,
      remote: read.version,
      syncedAt: _clock().toUtc(),
      restoreSummary: summary,
    );
  }
}
