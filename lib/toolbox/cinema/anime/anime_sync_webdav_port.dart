import 'dart:typed_data';

import 'package:superxd/domain/anime_sync_models.dart' show AnimePendingRule, AnimeSyncMergePreview;

/// 只读摘要不含密码、密钥或恢复码。
final class AnimeWebDavProfile {
  const AnimeWebDavProfile({
    this.endpointUrl = '',
    this.username = '',
    this.allowWeakEtag = false,
    this.lanConsentOrigin,
    this.keyFingerprint = '',
    this.syncAllowed = true,
  });

  final String endpointUrl;
  final String username;
  final bool allowWeakEtag;
  final String? lanConsentOrigin;
  final String keyFingerprint;
  final bool syncAllowed;
}

enum AnimeWebDavChoice { merge, useLocal, useRemote }

enum AnimeWebDavReason { remoteExists, remoteChanged, remoteDeleted, diverged, staleConfirmation, preconditionFailed }

enum AnimeWebDavStatus { upToDate, uploaded, downloaded, merged, wrongKey, strongEtagRequired, writeUnknown, denied }

sealed class AnimeWebDavResult {
  const AnimeWebDavResult();
}

final class AnimeWebDavReport extends AnimeWebDavResult {
  const AnimeWebDavReport(this.status, {this.manifestWarning = false, this.skippedFollows = 0});

  final AnimeWebDavStatus status;
  final bool manifestWarning;
  final int skippedFollows;
}

/// 回调只绑定本次冲突与原会话。版本未知时直接报告 writeUnknown，不能授权覆盖。
final class AnimeWebDavConflict extends AnimeWebDavResult {
  const AnimeWebDavConflict({
    required this.reason,
    required this.canDownload,
    required this.resolve,
    this.preview,
    this.mergeBlocked = false,
    this.skippedFollows = 0,
  });

  final AnimeWebDavReason reason;
  final bool canDownload;
  final AnimeSyncMergePreview? preview;
  final bool mergeBlocked;
  final int skippedFollows;
  final Future<AnimeWebDavResult> Function(AnimeWebDavChoice choice) resolve;
}

/// [人工决策-2026-12-23 19:05:06] D9 只处理动漫凭据与 SuperXD/anime/ 下的 SXDW1 快照。
abstract interface class AnimeWebDavPort {
  Future<AnimeWebDavProfile> readWebDavProfile();

  /// 恢复的规则只有标识和摘要。忽略时不改变已安装来源或授予执行权限。
  Future<List<AnimePendingRule>> listPendingRestoredRules({int offset = 0, int limit = 100});
  Future<void> dismissPendingRestoredRule(AnimePendingRule rule);

  /// 仅当地址、目录和用户名完全相同时允许 password 传 null 沿用原密码。
  Future<void> saveWebDavConfig({
    required String endpointUrl,
    required String username,
    required String? password,
    required bool allowWeakEtag,
    required String? lanConsentOrigin,
  });

  Future<void> forgetWebDavConfig();

  /// 生成候选码，不改动当前密钥。用户确认已保存后才请求导入。
  Future<String> generateWebDavCode();

  /// 导入前核对当前指纹，空串表示当前不应存在密钥。
  Future<void> importWebDavCode(String code, {required String expectedFingerprint});

  Future<AnimeWebDavResult> syncWebDav();
}

/// 连接测试只读服务器目录。本机文件只在密钥指纹匹配时处理，确认前不落库。
abstract interface class AnimeBackupPort {
  Future<void> testWebDavConnection();
  int get maxBackupBytes;
  /// 跳过的追番保留在本机，只把编号交给当前操作的发起方。
  Future<Uint8List> exportBackup(String expectedFingerprint, {void Function(Set<String>)? onSkipped});
  Future<bool> exportBackupToFile(
    String expectedFingerprint, {
    required bool Function() current,
    void Function(Set<String>)? onSkipped,
  });
  Future<Future<void> Function()> previewBackup(
    Uint8List bytes,
    String expectedFingerprint, {
    void Function(Set<String>)? onSkipped,
  });
}
