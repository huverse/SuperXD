import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'package:superxd/domain/campus_crypto.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';

const mangaWebDavDefaultPath = '/superxd-manga/';

final class MangaWebDavConfig {
  const MangaWebDavConfig({
    required this.serverUrl,
    this.remotePath = mangaWebDavDefaultPath,
    this.username = '',
    this.password = '',
    this.allowPrivateNetwork = false,
    this.autoSyncEnabled = false,
    this.allowWeakEtagCompat = false,
  });

  final String serverUrl;
  final String remotePath;
  final String username;
  final String password;
  final bool allowPrivateNetwork;
  final bool autoSyncEnabled;
  final bool allowWeakEtagCompat;

  void validate() {
    collectionUri;
  }

  /// 服务地址可带反代目录，远端路径只能在该目录之下。
  Uri get collectionUri {
    const invalid = MangaException(MangaErrorCode.restricted, '请检查 WebDAV 地址、目录和登录信息');
    if (serverUrl.trim() != serverUrl ||
        remotePath.length > 2048 ||
        !remotePath.startsWith('/') ||
        !remotePath.endsWith('/') ||
        remotePath.contains('//') ||
        username.length > 1024 ||
        username.contains(':') ||
        username.trim().isEmpty && password.isNotEmpty ||
        password.length > 16384 ||
        RegExp(r'[\x00-\x1f\x7f]').hasMatch(username + password)) {
      throw invalid;
    }
    try {
      // [人工决策-2026-12-24 17:20:00] 仅开启私网的 WebDAV 目录允许局域网 HTTP。
      final base = allowPrivateNetwork
          ? parseMangaRemoteOrigin(serverUrl, allowPrivateNetwork: true)
          : mangaHttpsOrigin(serverUrl);
      for (final path in [serverUrl, remotePath]) {
        final decoded = Uri.decodeComponent(path);
        if (RegExp(r'%2[fF]|%25').hasMatch(path) ||
            RegExp(r'[\\?#\x00-\x1f\x7f]').hasMatch(decoded) ||
            decoded.split('/').any((part) => part == '.' || part == '..')) {
          throw invalid;
        }
      }
      return base.replace(path: '${base.path}$remotePath');
    } on MangaRemoteException {
      throw invalid;
    } on FormatException {
      throw invalid;
    }
  }
}

enum MangaRemoteValidatorKind { strongEtag, weakCompat }

/// 经确认的远端密文版本。旧库的强 ETag 没有随附的密文摘要，不能当作弱校验依据。
final class MangaRemoteValidator {
  const MangaRemoteValidator({required this.kind, this.etag, this.lastModified, this.snapshotSha256, this.bytesLength});

  final MangaRemoteValidatorKind kind;
  final String? etag;
  final DateTime? lastModified;
  final String? snapshotSha256;
  final int? bytesLength;
}

final class MangaWebDavSummary {
  const MangaWebDavSummary({
    this.configured = false,
    this.serverOrigin = '',
    this.serverUrl = '',
    this.remotePath = mangaWebDavDefaultPath,
    this.username = '',
    this.allowPrivateNetwork = false,
    this.autoSyncEnabled = false,
    this.allowWeakEtagCompat = false,
    this.keyFingerprint = '',
    this.remote,
    this.lastSyncedAt,
    this.lastStatus = MangaSyncStatus.idle,
    this.lastError = '',
  });

  final bool configured;
  final String serverOrigin;
  final String serverUrl;
  final String remotePath;
  final String username;
  final bool allowPrivateNetwork;
  final bool autoSyncEnabled;
  final bool allowWeakEtagCompat;
  final String keyFingerprint;
  final MangaRemoteValidator? remote;
  String? get lastEtag => remote?.etag;
  final DateTime? lastSyncedAt;
  final MangaSyncStatus lastStatus;
  final String lastError;
}

/// 仅在内存生成与校验，提交给工作区后才写入安全存储。
final class MangaSyncKey {
  MangaSyncKey._(Uint8List bytes, this.createdAt)
    : key = bytes.asUnmodifiableView(),
      fingerprint = _digest('fp', bytes).toString().substring(0, 16);

  factory MangaSyncKey.generate() => MangaSyncKey._(secureRandomBytes(32), DateTime.now().toUtc());

  factory MangaSyncKey.fromBytes(Uint8List bytes, DateTime createdAt) {
    if (bytes.length != 32 || !createdAt.isUtc) throw const FormatException('漫画同步密钥格式错误');
    return MangaSyncKey._(Uint8List.fromList(bytes), createdAt);
  }

  final Uint8List key;
  final DateTime createdAt;
  final String fingerprint;

  static Digest _digest(String purpose, Uint8List key) => sha256.convert([...ascii.encode('SXD1-manga-key-$purpose\n'), ...key]);

  String get recoveryCode {
    final checksum = _digest('check', key).bytes.take(4);
    final text = base64UrlNoPad([...key, ...checksum]);
    return 'SXDM${[for (var i = 0; i < text.length; i += 4) '-${text.substring(i, i + 4)}'].join()}';
  }

  factory MangaSyncKey.parse(String recoveryCode) {
    const error = MangaException(MangaErrorCode.unauthorized, '恢复码格式错误或校验失败');
    final code = recoveryCode.trim();
    // base64url 本身允许连字符，只能移除固定位置的分隔符。
    if (code.length != 64 || !code.startsWith('SXDM-')) throw error;
    final raw = [for (var i = 5; i < code.length; i += 5) code.substring(i, i + 4)].join();
    final bytes = tryDecodeBase64UrlNoPad(raw, length: 36);
    if (bytes == null) throw error;
    final result = MangaSyncKey._(Uint8List.sublistView(bytes, 0, 32), DateTime.now().toUtc());
    if (code != result.recoveryCode) throw error;
    return result;
  }
}

final class MangaSyncKeyBackup {
  const MangaSyncKeyBackup({required this.recoveryCode, required this.fingerprint, required this.createdAt});

  final String recoveryCode;
  final String fingerprint;
  final DateTime createdAt;
}

enum MangaSyncStatus { idle, uploaded, downloaded, upToDate, conflict, blockedLocalMode, keyMismatch, failed }

enum MangaSyncResolution { keepLocalForcePush, useRemote, applyRemoteMerge, cancel }

final class MangaSyncConflict {
  const MangaSyncConflict({
    required this.remoteEtag,
    this.remoteSnapshotSha256,
    this.confirmationVersion,
    this.localEtag,
    this.remoteCreatedAt,
    this.remoteMangaCount = 0,
    this.remoteChapterCount = 0,
    this.remoteKeyFingerprint = '',
    this.localMangaCount = 0,
    this.localChapterCount = 0,
  });

  final String remoteEtag;
  final String? remoteSnapshotSha256;
  final String? confirmationVersion;
  final String? localEtag;
  final DateTime? remoteCreatedAt;
  final int remoteMangaCount;
  final int remoteChapterCount;
  final String remoteKeyFingerprint;
  final int localMangaCount;
  final int localChapterCount;
}

final class MangaSyncOutcome {
  const MangaSyncOutcome({
    required this.status,
    this.remote,
    this.syncedAt,
    this.conflict,
    this.restoreSummary,
    this.message = '',
  });

  final MangaSyncStatus status;
  final MangaRemoteValidator? remote;
  String? get etag => remote?.etag;
  final DateTime? syncedAt;
  final MangaSyncConflict? conflict;
  final MangaRestoreSummary? restoreSummary;
  final String message;
}
