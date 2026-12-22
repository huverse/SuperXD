import 'dart:io';

export 'package:superxd/domain/manga_remote_models.dart' show MangaExternalWriteNotPublished;

enum MangaStorageMode { private, external }

/// 提供方可能已另名发布。不能视为拒写，也不能按请求名认领或删除文件。
final class MangaExternalWriteUnconfirmed implements Exception {
  const MangaExternalWriteUnconfirmed();
}

/// 授权失效时保留外部模式，方便用户重新选择原目录。展示路径不得用来读写文件。
final class MangaStorageLocation {
  const MangaStorageLocation({
    required this.mode,
    this.displayPath = '',
    this.available = true,
    this.supportsCustomPicker = true,
    this.supportsAppDocumentsShortcut = false,
    this.error,
    this.bindingId,
    this.backupWarningRevision,
  });

  final MangaStorageMode mode;
  final String displayPath;
  final bool available;
  final bool supportsCustomPicker;
  final bool supportsAppDocumentsShortcut;
  final String? error;

  /// 仅本机区分目录，供离线章与缓存核对。不得展示、写日志或导出。
  final String? bindingId;

  /// 工作区记录过无法确认归属的外部标准副本。空串表示暂时无法核对清单。
  final String? backupWarningRevision;

  MangaStorageLocation withBackupWarning(String revision) => MangaStorageLocation(
    mode: mode,
    displayPath: displayPath,
    available: available,
    supportsCustomPicker: supportsCustomPicker,
    supportsAppDocumentsShortcut: supportsAppDocumentsShortcut,
    error: error,
    bindingId: bindingId,
    backupWarningRevision: revision,
  );
}

final class MangaExternalEntry {
  const MangaExternalEntry({
    required this.relativePath,
    required this.name,
    required this.isDirectory,
    this.size = -1,
    this.modifiedMs = 0,
  });

  final List<String> relativePath;
  final String name;
  final bool isDirectory;

  /// 文件大小未知时为 -1，零字节表示确实为空。
  final int size;
  final int modifiedMs;
}

/// 桥接缓存由系统指定目录时，工作区只在此专用目录内回收物化副本。
abstract interface class MangaExternalCacheOwner {
  Future<Directory> externalCacheDirectory();
}

/// 支持单项查询的设备直接读取元数据，批量核对章节时避免反复遍历同级目录。
abstract interface class MangaExternalStatPort {
  Future<MangaExternalEntry?> statEntry(List<String> relativePath);
}

extension MangaExternalStat on MangaExternalStoragePort {
  Future<MangaExternalEntry?> lookupEntry(List<String> relativePath) async {
    if (this case MangaExternalStatPort storage) return storage.statEntry(relativePath);
    MangaExternalPaths.validateRelativePath(relativePath, allowedRoots: MangaExternalPaths.roots);
    final parent = relativePath.sublist(0, relativePath.length - 1);
    final name = relativePath.last;
    final entries = await listEntries(parent, maxDepth: 1);
    return entries.where((entry) => entry.name == name).firstOrNull;
  }
}

abstract interface class MangaExternalStoragePort {
  Future<MangaStorageLocation> currentLocation();

  /// 取消选择时返回空值，已有授权保持不变。
  Future<MangaStorageLocation?> pickExternalDirectory();
  Future<MangaStorageLocation?> bindAppPublicDirectory();

  /// 只解除授权和绑定，不改动用户的目录。
  Future<void> clearExternalDirectory();
  Future<List<MangaExternalEntry>> listEntries(List<String> relativeDir, {int maxDepth = 3});

  /// 只读访问，可能直接返回用户原件，调用方不得覆盖或删除。
  Future<File> materializeFile(
    List<String> relativePath,
    Directory cacheDir, {
    int? expectedSize,
    int? expectedModifiedMs,
  });

  Future<void> writeFile(List<String> relativePath, File sourceFile);
  Future<void> writeDirectory(List<String> relativeDir, Directory sourceDir);
  Future<bool> exists(List<String> relativePath);
  Future<void> deleteEntry(List<String> relativePath);
  Future<int> measureBytes(List<String> relativeDir);
}

abstract final class MangaExternalPaths {
  static const roots = {'local', 'downloads', 'autobackup'};
  // Unicode 模式按码点匹配，合法的 emoji 代理对不会被当成孤立代理项。
  static final _unsafe = RegExp(r'[/\\\x00-\x1f\x7f-\x9f\ud800-\udfff]', unicode: true);
  static final _forbidden = RegExp(r'[:*?"<>|]');
  static final _edges = RegExp(r'^[.\s]+|[.\s]+$');
  static final _reserved = RegExp(
    r'^(?:con|prn|aux|nul|conin\$|conout\$|(?:com|lpt)[1-9¹²³]) *(?:\.|$)',
    caseSensitive: false,
  );

  /// 只清洗新建文件的名字。已有目录按原始相对路径识别，避免多个名字指向同一文件。
  static String sanitizeSegment(String raw, {String fallback = 'untitled', int maxBytes = 96}) {
    if (maxBytes < 1) throw ArgumentError('文件名字节上限必须大于零');
    for (final candidate in [raw, fallback, 'untitled']) {
      final name = candidate.replaceAll(_unsafe, '').replaceAll(_forbidden, '').replaceAll(_edges, '');
      final buffer = StringBuffer();
      var remaining = maxBytes;
      for (final rune in name.runes) {
        remaining -= switch (rune) {
          <= 0x7f => 1,
          <= 0x7ff => 2,
          <= 0xffff => 3,
          _ => 4,
        };
        if (remaining < 0) break;
        buffer.writeCharCode(rune);
      }
      final safe = buffer.toString().replaceAll(_edges, '');
      if (safe.isNotEmpty && !_reserved.hasMatch(safe)) return safe;
    }
    return '_';
  }

  static List<String> downloadPath({
    required String sourceName,
    required String mangaTitle,
    required String chapterName,
    required int chapterId,
    required bool asCbz,
  }) => [
    'downloads',
    sanitizeSegment(sourceName),
    sanitizeSegment(mangaTitle),
    '${sanitizeSegment(chapterName)}${asCbz ? '.cbz' : ''}',
  ];

  static List<String> downloadPathDisambiguated({
    required String sourceName,
    required String mangaTitle,
    required String chapterName,
    required int chapterId,
    required bool asCbz,
  }) {
    final segments = downloadPath(
      sourceName: sourceName,
      mangaTitle: mangaTitle,
      chapterName: chapterName,
      chapterId: chapterId,
      asCbz: false,
    );
    segments.last = '${segments.last} [$chapterId]${asCbz ? '.cbz' : ''}';
    return segments;
  }

  static void validateRelativePath(List<String> segments, {required Set<String> allowedRoots}) {
    if (segments.isEmpty || !allowedRoots.contains(segments.first)) {
      throw ArgumentError('漫画外部目录无效');
    }
    for (final segment in segments) {
      if (segment.isEmpty ||
          segment == '.' ||
          segment == '..' ||
          _unsafe.hasMatch(segment) ||
          (Platform.isWindows &&
              (_forbidden.hasMatch(segment) ||
                  _reserved.hasMatch(segment) ||
                  segment.endsWith('.') ||
                  segment.endsWith(' ')))) {
        throw ArgumentError('漫画外部路径无效');
      }
    }
  }

  static void validateDeletePath(List<String> segments) {
    validateRelativePath(segments, allowedRoots: const {'downloads', 'autobackup'});
    if (segments.length < 2) throw ArgumentError('不能删除漫画外部目录');
  }
}
