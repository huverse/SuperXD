import 'dart:convert';
import 'dart:io';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_backup.dart';
import 'package:superxd/domain/manga_models.dart';

/// 仅移动端交付缓存副本。调用方读完后按会话去重回收，不得删除桌面原件。
final class MangaPickedFile {
  const MangaPickedFile({required this.file, required this.name, this.sessionDirectory});

  final File file;
  final String name;
  final Directory? sessionDirectory;
}

final class MangaPickedDirectory {
  const MangaPickedDirectory({required this.directory, required this.name, required this.fileCount, this.sessionDirectory});

  final Directory directory;
  final String name;
  final int fileCount;
  final Directory? sessionDirectory;
}

abstract interface class MangaFilePickerPort {
  Future<List<MangaPickedFile>> pickFiles({bool multiple = false});
  Future<MangaPickedDirectory?> pickDirectory();
}

/// 仅接收选择器已校验的会话。桌面原件没有会话目录。
Future<void> discardMangaPickSession(Directory? session) async {
  if (session == null) return;
  try {
    if (await FileSystemEntity.type(session.parent.path, followLinks: false) != FileSystemEntityType.directory ||
        await FileSystemEntity.type(session.path, followLinks: false) != FileSystemEntityType.directory) {
      return;
    }
    await session.delete(recursive: true);
  } catch (error, stack) {
    campusLog('[Manga] action=discardSelectorCopy errorType=${error.runtimeType}\n$stack');
  }
}

/// 先订阅热启动回调，再取一次原生侧留存的冷启动回调。
abstract interface class MangaOAuthCallbackPort {
  Future<Uri?> takePendingCallback();
  Stream<Uri> get callbacks;
}

// 请求代次与内容 revision 独立。每一步（含排队）共用单调时限，回写前复核授权与会话。
final class MangaRequest {
  MangaRequest({
    required this.requestId,
    required this.sessionGeneration,
    required this.authorizationGeneration,
    required this.purpose,
    required this.userInitiated,
    this.incognito = false,
    this.forceRefresh = false,
    required this._timeout,
    required this.cancel,
  });

  final String requestId;
  final int sessionGeneration;
  final int authorizationGeneration;
  final MangaPurpose purpose;
  final bool userInitiated;
  final bool incognito;

  /// 仅手动重试在线单页时绕过已缓存的原图。
  final bool forceRefresh;

  // 同一次目录读取可跨多个脚本步骤，任一步发起 POST 后禁止自动重放整次操作。
  bool _hasPost = false;
  bool get hasPost => _hasPost;
  void markPost() => _hasPost = true;
  final Future<void> cancel;
  final Duration _timeout;
  final _elapsed = Stopwatch()..start();
  Duration get remaining {
    final left = _timeout - _elapsed.elapsed;
    return left.isNegative ? Duration.zero : left;
  }
}

enum MangaPurpose { browse, read, download, prefetch, maintenance, track, backup, restore }

final class MangaBatch<T> {
  MangaBatch({required Iterable<T> items, required this.complete, required this.revision, this.nextCursor})
    : items = List.unmodifiable(items);

  final List<T> items;
  final bool complete;
  final String revision;
  final String? nextCursor;
}

typedef MangaSummary = ({MangaBookKey key, String title, MangaStatus status, ContentRating? rating});
typedef MangaChapter = ({
  MangaChapterKey key,
  String title,
  String? number,
  ChapterAccessState access,
  DateTime? unlockAt,
});
typedef MangaField = ({String id, String label, bool sensitive});
typedef MangaSnapshot = ({MangaBatch<MangaSummary> books, MangaBatch<MangaChapter> chapters});

// 过滤与偏好只用宿主审核的字段。缺页、缺源、版本变化及远端意外空结果均不得用于删除旧章。
abstract interface class MangaSourcePort {
  Future<MangaBatch<MangaSourceKey>> listSources(MangaRequest request, {String? cursor});
  Future<MangaBatch<MangaField>> filterSchema(MangaRequest request, MangaSourceKey source);
  Future<MangaBatch<MangaSummary>> catalog(
    MangaRequest request,
    MangaSourceKey source, {
    String? query,
    Map<String, String> filters = const {},
    String? cursor,
  });
  Future<MangaBookKey?> resolveLink(MangaRequest request, MangaSourceKey source, Uri link);
  Future<MangaSnapshot> updateManga(MangaRequest request, MangaBookKey book, {String? cursor});
  Future<MangaBatch<PageRef>> pages(MangaRequest request, MangaChapterKey chapter, {String? cursor});
  Future<MangaBatch<MangaField>> preferenceSchema(MangaRequest request, MangaSourceKey source);
  Future<void> performPreferenceAction(MangaRequest request, MangaSourceKey source, String actionId);
}

// 每个订阅者独立取消，最后一位离开才断流；完整性校验通过才交付只读租约。
abstract interface class PageAssetPort {
  Future<PageTransfer> openPage(MangaRequest request, PageRef page, {int? offset, String? validator});
}

abstract interface class PageTransfer {
  Stream<({int received, int? total})> get progress;
  Future<PageLease> acquireSeekable();
  Future<void> cancel();
}

enum MangaDecodeMode { region, scanline, boundedFull }

typedef MangaImageInfo = ({int width, int height, MangaDecodeMode mode});
typedef MangaRect = ({int x, int y, int width, int height});
typedef MangaTile = ({
  MangaRect source,
  int width,
  int height,
  int stride,
  int textureId,
  Future<void> Function() release,
});

abstract interface class ReaderCodecPort {
  Future<MangaImageInfo> probe(MangaRequest request, PageLease page);
  Future<MangaTile> decodeTile(
    MangaRequest request,
    PageLease page,
    MangaRect source, {
    required int sampleSize,
    required String colorSpace,
    required int maxBytes,
  });
  Future<void> cancel(String requestId);
  Future<void> close();
}

enum MangaWriteOutcome { applied, rejected, partial, unknown }

typedef MangaMigrationPreview = ({String revision, int matched, int missing, int conflicts});

abstract interface class MangaLibraryPort {
  Future<MangaWriteOutcome> commitProgress(MangaRequest request, ReadingAnchor anchor);
  Future<MangaWriteOutcome> applyChapterSnapshot(
    MangaRequest request,
    MangaBookKey book,
    MangaBatch<MangaChapter> chapters,
  );
  Future<MangaMigrationPreview> previewMigration(MangaRequest request, MangaBookKey original, MangaBookKey target);
}

typedef MangaTrackerAccount = ({String provider, String instance, String accountId});
typedef MangaTrack = ({
  MangaTrackerAccount account,
  String mediaId,
  String? libraryId,
  String? chapter,
  String? score,
  String? scale,
  String? timeZone,
  bool? private,
});

// 读取不创建远端记录。结果未知先回读核实，解除绑定只改本机。
abstract interface class MangaTrackerPort {
  Future<MangaTrackerAccount> authorize(MangaRequest request, String provider, String instance);
  Future<MangaBatch<MangaTrack>> lookup(
    MangaRequest request,
    MangaTrackerAccount account,
    String query, {
    String? cursor,
  });
  Future<MangaTrack?> fetch(MangaRequest request, MangaTrackerAccount account, String mediaId);
  Future<MangaWriteOutcome> bind(MangaRequest request, MangaBookKey book, MangaTrack track);
  Future<MangaWriteOutcome> apply(MangaRequest request, MangaTrack track);
  Future<MangaWriteOutcome> unlink(MangaRequest request, MangaBookKey book, MangaTrackerAccount account);
}

// 不可变输入副本只用句柄引用。提交前重验 SHA-256、活动代次和本机 revision。
typedef MangaBackupInput = ({String opaqueHandle, String sha256});
typedef MangaRestorePlan = ({
  MangaBackupInput input,
  String revision,
  int generation,
  int estimatedBytes,
  int records,
  int missingSources,
  int conflicts,
  int conversions,
});

abstract interface class MangaBackupPort {
  Future<BackupInspectReport> inspect(
    MangaRequest request,
    MangaBackupInput input, {
    BackupLimits limits = const BackupLimits(),
  });
  Future<MangaRestorePlan> plan(MangaRequest request, MangaBackupInput input, BackupInspectReport report);
  Future<MangaWriteOutcome> apply(MangaRequest request, MangaRestorePlan plan);
  Stream<List<int>> export(MangaRequest request, String snapshotId, {bool gzip = true});
}

typedef MangaArchiveEntry = ({String entryId, String displayName, int? size});

abstract interface class MangaArchivePort {
  Future<MangaBatch<MangaArchiveEntry>> list(MangaRequest request, String archiveHandle, {String? cursor});
  Future<PageLease> open(MangaRequest request, String archiveHandle, String entryId, {required int maxBytes});
}

// 请求计划是脚本建议。宿主按清单与授权复核方法、路径、请求头和限额，脚本无法读取宿主凭据。
final class MangaHttpPlan {
  MangaHttpPlan({
    required this.method,
    required this.uri,
    Map<String, String> headers = const {},
    this.body,
    this.responseEncoding = 'utf-8',
    bool image = false,
  }) : headers = Map.unmodifiable(headers) {
    // [人工决策-2026-12-24 17:20:00] 允许图床 GET 使用 HTTP，保留页面锚点供用户在验证窗口打开。
    final httpImage = image && method == 'GET' && uri.isScheme('http');
    if (!uri.isScheme('https') && !httpImage || uri.host.isEmpty || uri.userInfo.isNotEmpty) {
      throw const FormatException('漫画脚本请求地址无效');
    }
    if (!const {'utf-8', 'utf-8-lossy', 'latin1', 'base64'}.contains(responseEncoding)) {
      throw const FormatException('漫画脚本响应编码无效');
    }
  }
  final String method;
  final Uri uri;
  final Map<String, String> headers;
  final String? body;
  final String responseEncoding;
}

sealed class MangaScriptStepResult {
  const MangaScriptStepResult();
}

final class NeedHttp extends MangaScriptStepResult {
  NeedHttp(this.plan, this.continuation) {
    if (continuation.length > _maxBytes || utf8.encode(continuation).length > _maxBytes) {
      throw const FormatException('漫画续跑状态过大');
    }
    try {
      jsonDecode(continuation);
    } on FormatException {
      throw const FormatException('漫画续跑状态无效');
    }
  }

  static const _maxBytes = 64 << 10;
  final MangaHttpPlan plan;
  final String continuation;
}

final class NeedInteraction extends MangaScriptStepResult {
  const NeedInteraction(this.handle);
  final String handle;
}

final class Done extends MangaScriptStepResult {
  const Done(this.value);
  final String value;
}

final class Fail extends MangaScriptStepResult {
  const Fail(this.code);
  final MangaErrorCode code;
}

// 只执行一步纯计算，每次返回前关闭引擎并交还槽位。网络与前台交互由调用方另行发起。
abstract interface class MangaScriptArbiter {
  Future<MangaScriptStepResult> step(
    MangaRequest request,
    MangaSourceKey source,
    String entrypoint, {
    required String inputJson,
    String? continuation,
  });
  Future<void> cancel(String requestId);
}
