import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive.dart' show Archive, ArchiveFile, CompressionType, InputMemoryStream, ZipDirectory, ZipEncoder;
import 'package:cryptography/cryptography.dart';
import 'package:http/http.dart' as http;

import 'package:superxd/domain/anime_sync_models.dart';
import 'package:superxd/domain/campus_crypto.dart';
import 'package:superxd/domain/campus_http.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/compact_storage.dart';
import 'package:superxd/gateway/anime/anime_gateway_http.dart';
import 'package:superxd/local/anime_sync_vault.dart';

enum AnimeWebDavError { corrupt, wrongKey, invalidValidator, strongEtagRequired, writeUnknown }

final class AnimeWebDavException implements Exception {
  const AnimeWebDavException(this.code);

  final AnimeWebDavError code;
  @override
  String toString() => 'AnimeWebDavException(${code.name})';
}

const _corrupt = AnimeWebDavException(AnimeWebDavError.corrupt);
const _unknown = AnimeWebDavException(AnimeWebDavError.writeUnknown);
const _invalidValidator = AnimeWebDavException(AnimeWebDavError.invalidValidator);
const _snapshotFile = 'snapshot.sxdw';
const _manifestFile = 'manifest.json';
final _sha256 = Sha256().toSync();

String _hex(Hash digest) => digest.bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

/// 在序列化过程中限制明文大小。只比对本机摘要时无需持有整份明文或压缩数据。
final class _Payload extends ByteConversionSinkBase {
  _Payload({bool compress = false}) {
    if (compress) {
      _gzip = gzip.encoder.startChunkedConversion(ByteConversionSink.withCallback((bytes) => packed = bytes));
    }
  }

  final _sink = _sha256.newHashSink();
  ByteConversionSink? _gzip;
  late final List<int> packed;
  late final Hash digest;

  @override
  void add(List<int> chunk) {
    if (_sink.length + chunk.length > AnimeWebDavCodec.maxExpandedBytes) throw _corrupt;
    _sink.add(chunk);
    _gzip?.add(chunk);
  }

  @override
  void close() {
    _gzip?.close();
    _sink.close();
    digest = _sink.hashSync();
  }

  void encode(AnimeSyncSnapshot snapshot) {
    JsonUtf8Encoder(null, null, 32 << 10).startChunkedConversion(this)
      ..add(snapshot.toJson())
      ..close();
  }
}

/// [人工决策-2026-12-23 19:05:06] D9 动漫独立派生域与远端目录。
/// SXDW1 | 版本 | 指纹(16) | 载荷摘要(32) | 盐(32) | nonce(12) | 密文 | MAC(16)。
/// AAD 包含原始头、密文字节数（大端 uint32）和完整远端文件路径（含反代目录）。
abstract final class AnimeWebDavCodec {
  static const maxExpandedBytes = 64 << 20;
  static const maxFileBytes = 64 << 20;
  static const _header = 98;
  static const _tag = 16;
  static final _magic = ascii.encode('SXDW1');
  static final _cipher = AesGcm.with256bits();
  static final _kdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);

  static Future<SecretKey> _derive(AnimeSyncKey key, List<int> salt) =>
      _kdf.deriveKey(secretKey: SecretKey(key.key), nonce: salt, info: ascii.encode('SXD1-anime-webdav-v1'));

  static List<int> _aad(List<int> header, String path, int ciphertextBytes) {
    if (!path.startsWith('/') || path.length > 8192) throw _corrupt;
    final size = ByteData(4)..setUint32(0, ciphertextBytes);
    return [...header, ...size.buffer.asUint8List(), ...utf8.encode(path)];
  }

  static Future<String> _digest(AnimeSyncSnapshot snapshot) =>
      Isolate.run(() => _hex((_Payload()..encode(snapshot)).digest));

  // 不可移植的本机追番不上传、不覆盖，对应的远端记录不删除。
  // 落库和下次检查的摘要只包含实际写回本机的部分，避免同一冲突反复出现。
  static Future<({AnimeSyncSnapshot upload, AnimeSyncSnapshot apply, String localHash, bool changed})> _resolve(
    AnimeSyncSnapshot local,
    AnimeSyncSnapshot remote,
    AnimeSyncResolution choice,
    Set<String> skipped,
  ) => Isolate.run(() {
    final upload = switch (choice) {
      AnimeSyncResolution.merge => local.merge(remote),
      AnimeSyncResolution.useLocal => local.replaceFollows(skipped, from: remote),
      AnimeSyncResolution.useRemote => remote,
    };
    final apply = upload.replaceFollows(skipped);
    String digest(AnimeSyncSnapshot value) => _hex((_Payload()..encode(value)).digest);
    final outgoing = digest(upload);
    return (
      upload: upload,
      apply: apply,
      localHash: identical(apply, upload) ? outgoing : digest(apply),
      changed: !identical(upload, remote) && outgoing != digest(remote),
    );
  });

  static Future<({AnimeSyncMergePreview counts, AnimeSyncSnapshot merged})> _preview(
    AnimeSyncSnapshot local,
    AnimeSyncSnapshot remote,
    Set<String> skippedFollows,
  ) => Isolate.run(() {
    final merged = local.merge(remote);
    return (
      counts: (local: merged.changesFrom(local, skippedFollows: skippedFollows), remote: merged.changesFrom(remote)),
      merged: merged,
    );
  });

  static Future<Uint8List> encode(
    AnimeSyncSnapshot snapshot, {
    required AnimeSyncKey key,
    required String remotePath,
  }) async => (await _seal(snapshot, key, remotePath)).bytes;

  static Future<({Uint8List bytes, String sha256})> _seal(AnimeSyncSnapshot snapshot, AnimeSyncKey key, String path) =>
      Isolate.run(() async {
        final payload = _Payload(compress: true)..encode(snapshot);
        final packed = payload.packed;
        if (packed.length + _header + _tag > maxFileBytes) throw _corrupt;
        final salt = secureRandomBytes(32);
        final nonce = secureRandomBytes(12);
        final prefix = [..._magic, 1, ...ascii.encode(key.fingerprint), ...payload.digest.bytes, ...salt, ...nonce];
        final box = await _cipher.encrypt(
          packed,
          secretKey: await _derive(key, salt),
          nonce: nonce,
          aad: _aad(prefix, path, packed.length),
        );
        final bytes = Uint8List(_header + packed.length + _tag)
          ..setAll(0, prefix)
          ..setAll(_header, box.cipherText)
          ..setAll(_header + packed.length, box.mac.bytes);
        return (bytes: bytes, sha256: _hex(_sha256.hashSync(bytes)));
      });

  static Future<AnimeSyncSnapshot> decode(Uint8List bytes, {required AnimeSyncKey key, required String remotePath}) =>
      Isolate.run(() async {
        try {
          if (bytes.length <= _header + _tag ||
              bytes.length > maxFileBytes ||
              ascii.decode(bytes.sublist(0, 5)) != 'SXDW1' ||
              bytes[5] != 1) {
            throw _corrupt;
          }
          if (ascii.decode(bytes.sublist(6, 22)) != key.fingerprint) {
            throw const AnimeWebDavException(AnimeWebDavError.wrongKey);
          }
          final end = bytes.length - _tag;
          final packed = await _cipher.decrypt(
            SecretBox(
              Uint8List.sublistView(bytes, _header, end),
              nonce: bytes.sublist(86, _header),
              mac: Mac(bytes.sublist(end)),
            ),
            secretKey: await _derive(key, bytes.sublist(54, 86)),
            aad: _aad(bytes.sublist(0, _header), remotePath, end - _header),
          );
          if (packed.length < 18 || packed[0] != 0x1f || packed[1] != 0x8b) throw _corrupt;
          final plain = decodeCompactFileBytes(packed, maxExpandedBytes: maxExpandedBytes);
          if (_sha256.hashSync(plain) != Hash(bytes.sublist(22, 54))) throw _corrupt;
          return AnimeSyncSnapshot.fromJson(decodeAnimeSyncJson(utf8.decode(plain), snapshot: true));
        } on AnimeWebDavException {
          rethrow;
        } catch (_) {
          // JSON 解析异常可能含明文片段，认证失败也不返回底层实现细节。
          throw _corrupt;
        }
      });
}

/// 一次性文件导出沿用三端已有的 ZIP 通道。包内只有一个未再压缩的 SXDW1，
/// 使用固定本地路径做认证，备份与恢复均无需网盘地址。
abstract final class AnimeLocalBackup {
  static const _path = 'SuperXD/anime/snapshot.sxdw';
  static const maxBytes = AnimeWebDavCodec.maxFileBytes + 1024;

  static Future<Uint8List> encode(AnimeSyncSnapshot snapshot, AnimeSyncKey key) async {
    final bytes = await AnimeWebDavCodec.encode(snapshot, key: key, remotePath: '/$_path');
    return Isolate.run(() {
      final archive = Archive()..add(ArchiveFile.bytes(_path, bytes)..compression = CompressionType.none);
      return ZipEncoder().encodeBytes(archive, level: 0);
    });
  }

  static Future<AnimeSyncSnapshot> decode(Uint8List bytes, AnimeSyncKey key) async {
    if (bytes.length > maxBytes) throw _corrupt;
    final sealed = await Isolate.run(() {
      try {
        final entry = ZipDirectory().headers(InputMemoryStream(bytes), verify: true).single;
        final file = entry.file;
        if (file == null || entry.filename != _path || entry.compressionMethod != 0 ||
            file.flags.isOdd || file.isCompressed || entry.uncompressedSize > AnimeWebDavCodec.maxFileBytes ||
            entry.uncompressedSize != entry.compressedSize) {
          throw _corrupt;
        }
        return file.getStream(decompress: false).toUint8List();
      } catch (_) {
        throw _corrupt;
      }
    });
    return AnimeWebDavCodec.decode(sealed, key: key, remotePath: '/$_path');
  }
}

final _etag = RegExp(r'^(?:W/)?"[\x21\x23-\x7e\x80-\xff]*"$');
final _hash = RegExp(r'^[a-f0-9]{64}$');

String? _tag(String? raw) {
  final value = raw?.trim();
  if (value != null && (value.length > 512 || !_etag.hasMatch(value))) throw _invalidValidator;
  return value;
}

bool _strong(String? etag) => etag != null && etag.startsWith('"');

typedef _Version = ({String? etag, String? sha256, String? modified});
typedef _Read = ({_Version version, Uint8List? bytes, bool identical});

/// 只在本机与快照同事务保存。绑定目录、账号和密钥，避免把旧授权带到另一处同名 ETag。
final class AnimeSyncCheckpoint {
  const AnimeSyncCheckpoint._(this._target, this._remote, this.localSha256);
  final String _target;
  final _Version _remote;
  final String localSha256;

  String? get etag => _remote.etag;
  String get snapshotSha256 => _remote.sha256!;

  Map<String, Object?> toJson() => {
    'version': 1,
    'target': _target,
    'etag': etag,
    'modified': _remote.modified,
    'snapshotSha256': snapshotSha256,
    'localSha256': localSha256,
  };

  factory AnimeSyncCheckpoint.fromJson(Map<String, Object?> data) {
    try {
      final target = data['target'] as String;
      final local = data['localSha256'] as String;
      final digest = data['snapshotSha256'] as String;
      final modified = data['modified'] as String?;
      if (data['version'] != 1 ||
          !_hash.hasMatch(target) ||
          !_hash.hasMatch(local) ||
          !_hash.hasMatch(digest) ||
          modified != null && (modified.length != 29 || HttpDate.format(HttpDate.parse(modified)) != modified)) {
        throw _invalidValidator;
      }
      return AnimeSyncCheckpoint._(target, (
        etag: _tag(data['etag'] as String?),
        sha256: digest,
        modified: modified,
      ), local);
    } catch (_) {
      throw _invalidValidator;
    }
  }
}

enum AnimeSyncResolution { merge, useLocal, useRemote }

enum AnimeSyncConflictReason {
  remoteExists,
  remoteChanged,
  remoteDeleted,
  diverged,
  staleConfirmation,
  preconditionFailed,
  readBackFailed,
}

enum AnimeWebDavStatus { upToDate, uploaded, downloaded, merged }

sealed class AnimeSyncResult {
  const AnimeSyncResult();
}

final class AnimeSyncSuccess extends AnimeSyncResult {
  const AnimeSyncSuccess._(this.status, this.snapshot, this.checkpoint, {this.manifestWarning = false});
  final AnimeWebDavStatus status;
  final AnimeSyncSnapshot snapshot;
  final AnimeSyncCheckpoint checkpoint;
  final bool manifestWarning;
}

/// UI 只原样交回这次冲突。未知远端版本不能作为强制覆盖的依据，须先重新同步。
final class AnimeSyncConflict extends AnimeSyncResult {
  const AnimeSyncConflict._(
    this.reason,
    this._observed,
    this._localDigest,
    this._previous,
    this.canConfirm,
    this.preview,
    this.mergeBlocked,
    this._downloadBlocked,
    this._skippedFollows,
  );

  final AnimeSyncConflictReason reason;
  final _Version? _observed;
  final String _localDigest;
  final AnimeSyncCheckpoint? _previous;
  final bool canConfirm;
  final AnimeSyncMergePreview? preview;
  final bool mergeBlocked;
  final bool _downloadBlocked;
  final Set<String> _skippedFollows;

  String? get previousEtag => _previous?.etag;
  String? get remoteEtag => _observed?.etag;
  String? get remoteSnapshotSha256 => _observed?.sha256;
  bool get canDownload => canConfirm && _observed != null && !_downloadBlocked;
}

class _PreconditionFailed implements Exception {
  const _PreconditionFailed();
}

/// 一个实例对应一份凭据和密钥。切换账号、换密钥或取消联网时关闭旧实例。
/// 调用方保存本机结果前须复核本机修订号，失败时保留旧基线供下次检测分叉。
final class AnimeWebDavSync {
  AnimeWebDavSync({
    required AnimeWebDavConfig config,
    required this._key,
    required this.onBeforeRequest,
    http.Client? client,
  }) : _config = config {
    config.validate();
    // 明文局域网授权只覆盖原地址，不能把 Basic 认证交给系统 HTTP 代理。
    if (client == null &&
        config.isLan &&
        config.endpointUri.scheme == 'http' &&
        HttpClient.findProxyFromEnvironment(config.endpointUri) != 'DIRECT') {
      throw const AnimeGatewayException(AnimeGatewayError.denied);
    }
    _http = client != null || config.isLan
        ? CampusHttp('animeSync', client: client)
        : CampusHttp.publicOnly('animeSync');
  }

  final AnimeWebDavConfig _config;
  final AnimeSyncKey _key;
  final AnimeBeforeRequest onBeforeRequest;
  late final CampusHttp _http;
  late final _snapshot = _config.collectionUri.resolve(_snapshotFile);
  late final _manifest = _config.collectionUri.resolve(_manifestFile);
  late final _target = _hex(
    _sha256.hashSync(utf8.encode(jsonEncode([_snapshot.toString(), _config.username, _key.fingerprint]))),
  );
  // 设备级单个动漫工作区可能有多个入口，避免弱标签的检查与写入在实例间交错。
  static final _lock = AnimeSyncLock();
  Completer<void>? _stop;
  AnimeSyncConflict? _pending;
  var _closed = false;

  void close() {
    if (_closed) return;
    _closed = true;
    _pending = null;
    _stop?.complete();
    _http.close();
  }

  void _check() {
    if (_closed) throw const AnimeGatewayException(AnimeGatewayError.cancelled);
  }

  /// 仅读取已配置目录自身的属性。无需创建同步目录、读取快照或持有已有主密钥。
  Future<void> testConnection() => _lock.synchronized(() async {
    _check();
    final stop = _stop = Completer<void>();
    try {
      await _send('PROPFIND', _config.endpointUri);
    } finally {
      if (!stop.isCompleted) stop.complete();
      _stop = null;
    }
  });

  Future<CampusHttpStreamHead> _send(
    String method,
    Uri uri, {
    Uint8List? body,
    _Version? replace,
    void Function(List<int>)? collect,
  }) async {
    _check();
    if (uri.origin != _config.endpointUri.origin) throw const AnimeGatewayException(AnimeGatewayError.denied);
    final cancel = _stop!.future;
    await checkAnimeAccess(onBeforeRequest, cancel, const Duration(seconds: 10));
    _check();
    final preview = uri == _manifest;
    final resource = preview
        ? 'manifest'
        : uri == _snapshot
        ? 'snapshot'
        : 'collection';
    try {
      final result = await _http.sendStream(
        method,
        uri,
        headers: {
          if (_config.username.isNotEmpty)
            'Authorization': 'Basic ${base64.encode(utf8.encode('${_config.username}:${_config.password}'))}',
          if (method == 'GET' || method == 'HEAD') 'Cache-Control': 'no-cache',
          if (method == 'PROPFIND') 'Depth': '0',
          if (body != null) 'Content-Type': preview ? 'application/json' : 'application/octet-stream',
          if (body != null && replace == null) 'If-None-Match': '*',
          if (_strong(replace?.etag))
            'If-Match': replace!.etag!
          else if (body != null && replace != null)
            if (replace.modified != null) 'If-Unmodified-Since': replace.modified! else 'If-Match': '*',
        },
        bodyBytes: body,
        cancel: cancel,
        timeout: const Duration(seconds: 90),
        idleTimeout: const Duration(seconds: 15),
        limit: AnimeWebDavCodec.maxFileBytes,
        followRedirects: false,
        logUri: Uri(path: '/anime/webdav/$resource'),
        // HEAD 只读头，PUT 和错误页也不读正文，避免 412 被超大错误页掩盖。
        onHeaders: (head) => collect != null && head.statusCode == 200
            ? CampusHttpStreamDecision.accept
            : CampusHttpStreamDecision.reject,
        onChunk: collect ?? (_) {},
      );
      if (_closed && body != null) throw _unknown;
      _check();
      final status = result.head.statusCode;
      if (status == 412) throw const _PreconditionFailed();
      if (status == 404 && (method == 'GET' || method == 'HEAD') ||
          status == 405 && method == 'MKCOL' ||
          (method == 'PROPFIND' ? status == 207 : status == 200) ||
          body != null && (status == 201 || status == 204) ||
          method == 'MKCOL' && status == 201) {
        return result.head;
      }
      if (body != null && (status >= 500 || status == 408 || status == 202)) throw _unknown;
      throw AnimeGatewayException(AnimeGatewayError.http, statusCode: status);
    } on _PreconditionFailed {
      rethrow;
    } on AnimeGatewayException {
      rethrow;
    } on AnimeWebDavException {
      rethrow;
    } catch (error, stack) {
      if (body != null) Error.throwWithStackTrace(_unknown, stack);
      final code = switch (error) {
        TimeoutException() => AnimeGatewayError.timeout,
        CampusHttpPrivateAddress() => AnimeGatewayError.denied,
        CampusHttpTooLarge() => AnimeGatewayError.tooLarge,
        http.RequestAbortedException() => AnimeGatewayError.cancelled,
        _ => AnimeGatewayError.network,
      };
      Error.throwWithStackTrace(AnimeGatewayException(code), stack);
    }
  }

  _Version _version(CampusHttpStreamHead head, [String? sha256]) {
    final etag = _tag(animeHeader(head.headers, 'etag'));
    if (!_strong(etag) && !_config.allowWeakEtag) {
      throw const AnimeWebDavException(AnimeWebDavError.strongEtagRequired);
    }
    final raw = animeHeader(head.headers, 'last-modified');
    String? modified;
    if (raw != null && !_strong(etag)) {
      try {
        if (raw.length > 128) throw _invalidValidator;
        modified = HttpDate.format(HttpDate.parse(raw));
      } on HttpException {
        throw _invalidValidator;
      }
    }
    return (etag: etag, sha256: sha256, modified: modified);
  }

  // 预检只流式摘要。写后逐字节核对，实际恢复时才保留完整密文。
  Future<_Read?> _read({_Version? match, bool keep = false, Uint8List? expected}) async {
    final sink = _sha256.newHashSink();
    final bytes = keep ? BytesBuilder(copy: false) : null;
    var same = true;
    var count = 0;
    final response = await _send(
      'GET',
      _snapshot,
      replace: match,
      collect: (chunk) {
        if (expected != null && same) {
          for (var i = 0; i < chunk.length; i++) {
            if (count + i >= expected.length || chunk[i] != expected[count + i]) {
              same = false;
              break;
            }
          }
        }
        sink.add(chunk);
        count += chunk.length;
        bytes?.add(chunk);
      },
    );
    sink.close();
    if (response.statusCode == 404) return null;
    return (
      version: _version(response, _hex(await sink.hash())),
      bytes: bytes?.takeBytes(),
      identical: expected != null && same && count == expected.length,
    );
  }

  Future<_Version?> _inspect() async {
    if (_config.allowWeakEtag) return (await _read())?.version;
    final response = await _send('HEAD', _snapshot);
    return response.statusCode == 404 ? null : _version(response);
  }

  bool _same(_Version? old, _Version? current) {
    if (old == null || current == null) return old == current;
    if (_config.allowWeakEtag) return old == current;
    return _strong(old.etag) && old.etag == current.etag;
  }

  Future<AnimeSyncResult> sync(
    AnimeSyncSnapshot local, {
    AnimeSyncCheckpoint? previous,
    AnimeSyncResolution? resolution,
    AnimeSyncConflict? confirmedConflict,
    bool includeConflictPreview = false,
    Set<String> skippedFollows = const {},
    Future<void> Function(AnimeSyncSnapshot snapshot)? validateMerge,
  }) => _lock.synchronized(() async {
    _check();
    final pending = _pending;
    _pending = null;
    final stop = _stop = Completer<void>();
    try {
      campusLog('[AnimeSync] action=start resolution=${resolution?.name ?? 'none'}');
      final digest = await AnimeWebDavCodec._digest(local);
      _check();
      // 只有交互入口需要读取冲突快照。对话框只保留统计和校验器，不持有整份明文。
      Future<AnimeSyncConflict> conflict(AnimeSyncConflictReason reason, _Version? remote, {bool known = true}) async {
        AnimeSyncMergePreview? preview;
        var mergeBlocked = false;
        var downloadBlocked = false;
        if (includeConflictPreview && known && remote != null) {
          final read = await _read(match: remote, keep: true);
          if (read == null) {
            reason = AnimeSyncConflictReason.remoteDeleted;
            remote = null;
          } else {
            if (!_same(remote, read.version)) reason = AnimeSyncConflictReason.remoteChanged;
            remote = read.version;
            final downloaded = await AnimeWebDavCodec.decode(read.bytes!, key: _key, remotePath: _snapshot.path);
            try {
              final plan = await AnimeWebDavCodec._preview(local, downloaded, skippedFollows);
              await validateMerge?.call(plan.merged);
              preview = plan.counts;
            } on FormatException catch (error, stack) {
              // 单份快照合法，但两份合并可能超过限额或指向不同分集，保留明确覆盖的选择。
              campusLog('[AnimeSync] action=merge_blocked errorType=${error.runtimeType}\n$stack');
              mergeBlocked = true;
              try {
                await validateMerge?.call(downloaded);
              } on FormatException catch (error, stack) {
                campusLog('[AnimeSync] action=download_blocked errorType=${error.runtimeType}\n$stack');
                downloadBlocked = true;
              }
            }
          }
        }
        _check();
        campusLog('[AnimeSync] action=conflict reason=${reason.name}');
        return _pending = AnimeSyncConflict._(
          reason,
          remote,
          digest,
          previous,
          known,
          preview,
          mergeBlocked,
          downloadBlocked,
          Set.unmodifiable(skippedFollows),
        );
      }

      try {
        final remote = await _inspect();
        if (resolution != null || confirmedConflict != null) {
          if (resolution == null ||
              pending == null ||
              !identical(pending, confirmedConflict) ||
              !pending.canConfirm ||
              pending.mergeBlocked && resolution == AnimeSyncResolution.merge ||
              !pending.canDownload && resolution == AnimeSyncResolution.useRemote ||
              pending._localDigest != digest ||
              pending._skippedFollows.length != skippedFollows.length ||
              !pending._skippedFollows.containsAll(skippedFollows) ||
              !_same(pending._observed, remote) ||
              pending._previous?._target != previous?._target ||
              pending._previous?.localSha256 != previous?.localSha256 ||
              pending._previous?._remote != previous?._remote ||
              remote == null && resolution != AnimeSyncResolution.useLocal) {
            return await conflict(AnimeSyncConflictReason.staleConfirmation, remote);
          }
        } else if (previous != null && previous._target != _target) {
          return await conflict(AnimeSyncConflictReason.staleConfirmation, remote);
        } else if (!_same(previous?._remote, remote)) {
          final reason = remote == null
              ? AnimeSyncConflictReason.remoteDeleted
              : previous == null
              ? AnimeSyncConflictReason.remoteExists
              : previous.localSha256 == digest
              ? AnimeSyncConflictReason.remoteChanged
              : AnimeSyncConflictReason.diverged;
          return await conflict(reason, remote);
        } else if (remote != null && skippedFollows.isNotEmpty && previous?.localSha256 != digest) {
          // 跳过的旧追番可能与远端同编号，不能将其缺席当作授权删除。
          return await conflict(AnimeSyncConflictReason.diverged, remote);
        } else if (previous != null && previous.localSha256 == digest) {
          return AnimeSyncSuccess._(AnimeWebDavStatus.upToDate, local, previous);
        }

        var snapshot = local;
        var upload = local;
        var localHash = digest;
        if (resolution != null && remote != null &&
            (resolution != AnimeSyncResolution.useLocal || skippedFollows.isNotEmpty)) {
          final read = await _read(match: remote, keep: true);
          final previewHash = pending?._observed?.sha256;
          if (read == null ||
              !_same(remote, read.version) ||
              previewHash != null && previewHash != read.version.sha256) {
            return await conflict(AnimeSyncConflictReason.remoteChanged, read?.version);
          }
          final downloaded = await AnimeWebDavCodec.decode(read.bytes!, key: _key, remotePath: _snapshot.path);
          final result = await AnimeWebDavCodec._resolve(local, downloaded, resolution, skippedFollows);
          upload = result.upload;
          if (resolution != AnimeSyncResolution.useLocal) {
            snapshot = result.apply;
            localHash = result.localHash;
          }
          _check();
          if (!result.changed) {
            return AnimeSyncSuccess._(
              switch (resolution) {
                AnimeSyncResolution.merge => AnimeWebDavStatus.merged,
                AnimeSyncResolution.useRemote => AnimeWebDavStatus.downloaded,
                AnimeSyncResolution.useLocal => AnimeWebDavStatus.upToDate,
              },
              snapshot,
              AnimeSyncCheckpoint._(_target, read.version, localHash),
            );
          }
        }
        final sealed = await AnimeWebDavCodec._seal(upload, _key, _snapshot.path);
        if (remote == null) {
          await _send('MKCOL', _config.endpointUri.resolve('SuperXD/'));
          await _send('MKCOL', _config.collectionUri);
        }
        final preview = await _inspectManifest();
        // 无强条件可用时，在真正写入前重新读密文，不把 W/ 标签冒充强校验器。
        if (_config.allowWeakEtag) {
          final current = await _inspect();
          if (!_same(remote, current)) return await conflict(AnimeSyncConflictReason.remoteChanged, current);
        }
        // 本机可能只有分集缓存而没有播放历史，不能先上传本机一定无法恢复的合并结果。
        if (resolution == AnimeSyncResolution.merge) await validateMerge?.call(snapshot);
        final response = await _send('PUT', _snapshot, body: sealed.bytes, replace: remote);
        final verified = await _confirmUpload(response, sealed.bytes, sealed.sha256);
        if (verified == null || _strong(verified.etag) && verified.etag == remote?.etag) {
          return await conflict(AnimeSyncConflictReason.readBackFailed, null, known: false);
        }
        final warning = preview == null || !await _publishManifest(sealed.sha256, preview.previous);
        return AnimeSyncSuccess._(
          resolution == AnimeSyncResolution.merge ? AnimeWebDavStatus.merged : AnimeWebDavStatus.uploaded,
          snapshot,
          AnimeSyncCheckpoint._(_target, verified, localHash),
          manifestWarning: warning,
        );
      } on _PreconditionFailed {
        // 412 绝不去条件重发。重新检查失败也不能当成不存在。
        _Version? current;
        try {
          current = await _inspect();
        } catch (error, stack) {
          campusLog('[AnimeSync] action=inspect errorType=${error.runtimeType}\n$stack');
          return await conflict(AnimeSyncConflictReason.preconditionFailed, null, known: false);
        }
        return await conflict(AnimeSyncConflictReason.preconditionFailed, current);
      }
    } catch (error, stack) {
      campusLog('[AnimeSync] action=sync errorType=${error.runtimeType}\n$stack');
      rethrow;
    } finally {
      if (!stop.isCompleted) stop.complete();
      _stop = null;
      campusLog('[AnimeSync] action=finish');
    }
  });

  Future<_Version?> _confirmUpload(CampusHttpStreamHead response, Uint8List bytes, String digest) async {
    try {
      final putTag = _tag(animeHeader(response.headers, 'etag'));
      if (!_config.allowWeakEtag && putTag != null) return _version(response, digest);
      final read = await _read(expected: bytes);
      if (read == null ||
          !read.identical ||
          read.version.sha256 != digest ||
          putTag != null && putTag != read.version.etag) {
        return null;
      }
      return read.version;
    } on _PreconditionFailed {
      rethrow;
    } catch (_, stack) {
      Error.throwWithStackTrace(_unknown, stack);
    }
  }

  // 在快照写入前绑定清单版本，避免旧操作拿到并覆盖后来者的清单。
  Future<({_Version? previous})?> _inspectManifest() async {
    try {
      final head = await _send('HEAD', _manifest);
      return (previous: head.statusCode == 404 ? null : _version(head));
    } catch (error, stack) {
      if (error is AnimeGatewayException &&
          (error.code == AnimeGatewayError.denied || error.code == AnimeGatewayError.cancelled)) {
        rethrow;
      }
      campusLog('[AnimeSync] action=inspect_manifest errorType=${error.runtimeType}\n$stack');
      return null;
    }
  }

  Future<bool> _publishManifest(String digest, _Version? previous) async {
    // 清单只用于预览，不能反向授权覆盖。快照已确认后，清单失败也不能重发快照。
    try {
      await _send(
        'PUT',
        _manifest,
        replace: previous,
        body: utf8.encode(jsonEncode({'version': 1, 'snapshotSha256': digest})),
      );
      return true;
    } catch (error, stack) {
      campusLog('[AnimeSync] action=manifest errorType=${error.runtimeType}\n$stack');
      return false;
    }
  }
}
