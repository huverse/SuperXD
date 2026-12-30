// 依 Mihon e4329370 (Apache-2.0) 的书架和迁移语义独立实现。
import 'package:superxd/domain/manga_backup.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_ports.dart';

/// 本地图源扫描和导入时识别的文件后缀。实际格式与内容仍由原生适配器核验。
const mangaArchiveExtensions = {
  '.zip',
  '.cbz',
  '.rar',
  '.cbr',
  '.7z',
  '.cb7',
  '.tar',
  '.cbt',
  '.epub',
};

const mangaImageExtensions = {'.jpg', '.jpeg', '.png', '.webp', '.avif', '.jp2', '.j2k', '.jxl'};
const mangaPickFileLimit = 5000;
const mangaPickDepthLimit = 3;
const mangaPickByteLimit = 2 << 30;

/// 与移动端复制目录时的白名单一致，单选文件仍支持未识别的后缀。
bool isMangaImportFile(String name) {
  if (name.startsWith('.')) return false;
  final lower = name.toLowerCase();
  if (lower == 'comicinfo.xml' || lower == 'details.json' || (lower.startsWith('cover.') && lower.length > 6)) return true;
  final dot = lower.lastIndexOf('.');
  if (dot < 0) return false;
  final extension = lower.substring(dot);
  return mangaArchiveExtensions.contains(extension) || mangaImageExtensions.contains(extension);
}

/// 本次手动导出在外部 autobackup 目录的结果，独立于系统文件交付。
enum MangaBackupMirrorResult { unbound, notWritten, unknown, unverified, written, rotationFailed, unconfirmed, indexFailed }

final class MangaExportOptions {
  const MangaExportOptions({
    this.categories = true,
    this.chapters = true,
    this.history = true,
    this.tracking = true,
    this.notes = true,
    this.includeNonFavorites = false,
    this.onMirrorResult,
  });

  final bool categories;
  final bool chapters;
  final bool history;
  final bool tracking;
  final bool notes;
  final bool includeNonFavorites;

  /// 系统交付结束并核对外部副本后回报一次，不随备份序列化。
  final void Function(MangaBackupMirrorResult)? onMirrorResult;
}

final class MangaBackupPlan {
  const MangaBackupPlan({required this.report, required this.plan});

  final BackupInspectReport report;
  final MangaRestorePlan plan;
  int get conflicts => plan.conflicts;
}

final class MangaRestoreSummary {
  const MangaRestoreSummary({
    required this.mangaCount,
    required this.chapterCount,
    required this.historyCount,
    required this.trackingCount,
    required this.conflicts,
    required this.reviewCount,
    this.skippedHistory = 0,
  });

  final int mangaCount;
  final int chapterCount;
  final int historyCount;
  final int trackingCount;
  final int conflicts;
  final int reviewCount;
  final int skippedHistory;
}

enum MangaReviewKind { store, preference, sourcePreference }

/// 只提供展示用标识，偏好值和签名密钥均不暴露给页面。
final class MangaBackupReviewItem {
  const MangaBackupReviewItem({
    required this.id,
    required this.kind,
    required this.label,
    this.sensitive = false,
  });

  final int id;
  final MangaReviewKind kind;
  final String label;
  final bool sensitive;

  static final _safeLabel = RegExp(r'^[\p{L}\p{N}_. -]+$', unicode: true);

  /// 预检与隔离区共用。敏感项、网址及带控制符的标识不显示原文。
  static String safeLabel(String value, {bool sensitive = false}) {
    if (sensitive) return '敏感偏好';
    final name = value.trim();
    return name.length <= 80 && _safeLabel.hasMatch(name) ? name : '待审项目';
  }
}

final class MangaImportResult {
  const MangaImportResult({
    required this.mangaCount,
    required this.chapterCount,
    this.skipped = 0,
  });

  final int mangaCount;
  final int chapterCount;
  final int skipped;
}

enum MangaViewMode { compactGrid, comfortableGrid, list, coverOnly }

enum MangaSort {
  alphabetical,
  lastRead,
  lastUpdated,
  unreadCount,
  totalChapters,
  latestChapter,
  chapterFetchDate,
  dateAdded,
  trackerMean,
  random,
}

enum MangaFilter { any, include, exclude }

final class MangaLibraryPreferences {
  const MangaLibraryPreferences({
    this.view = MangaViewMode.compactGrid,
    this.sort = MangaSort.alphabetical,
    this.descending = false,
    this.unread = MangaFilter.any,
    this.started = MangaFilter.any,
    this.downloaded = MangaFilter.any,
    this.downloadedOnly = false,
    this.bookmarked = MangaFilter.any,
    this.completed = MangaFilter.any,
    this.randomSeed = 0,
  });

  final MangaViewMode view;
  final MangaSort sort;
  final bool descending;
  final MangaFilter unread;
  final MangaFilter started;
  final MangaFilter downloaded;

  /// 设备级开关优先于书架筛选。仅本机库单独读写，不参与侧车交换。
  final bool downloadedOnly;
  final MangaFilter bookmarked;
  final MangaFilter completed;
  final int randomSeed;

  Map<String, Object> toJson() => {
    'view_mode': view.name,
    'sorting': sort.name,
    'descending': descending ? 1 : 0,
    'unread': unread.name,
    'started': started.name,
    // 沿用旧侧车的默认字节，升级后首次检查不会因新字段误判本机变化。
    if (downloaded != MangaFilter.any) 'downloaded': downloaded.name,
    'bookmarked': bookmarked.name,
    'completed': completed.name,
    'random_seed': randomSeed,
  };

  factory MangaLibraryPreferences.fromJson(Map<String, Object?> row) {
    // 视图和排序偏好允许未来版本扩展，未知选项只回退对应字段。
    const defaults = MangaLibraryPreferences();
    T option<T extends Enum>(String key, List<T> values, T fallback) =>
        values.where((value) => value.name == row[key]).firstOrNull ?? fallback;
    return MangaLibraryPreferences(
      view: option('view_mode', MangaViewMode.values, defaults.view),
      sort: option('sorting', MangaSort.values, defaults.sort),
      descending: row['descending'] == 1,
      unread: option('unread', MangaFilter.values, defaults.unread),
      started: option('started', MangaFilter.values, defaults.started),
      downloaded: option('downloaded', MangaFilter.values, defaults.downloaded),
      bookmarked: option('bookmarked', MangaFilter.values, defaults.bookmarked),
      completed: option('completed', MangaFilter.values, defaults.completed),
      randomSeed: switch (row['random_seed']) {
        final int value => value,
        _ => defaults.randomSeed,
      },
    );
  }

  MangaLibraryPreferences copyWith({
    MangaViewMode? view,
    MangaSort? sort,
    bool? descending,
    MangaFilter? unread,
    MangaFilter? started,
    MangaFilter? downloaded,
    bool? downloadedOnly,
    MangaFilter? bookmarked,
    MangaFilter? completed,
    int? randomSeed,
  }) => MangaLibraryPreferences(
    view: view ?? this.view,
    sort: sort ?? this.sort,
    descending: descending ?? this.descending,
    unread: unread ?? this.unread,
    started: started ?? this.started,
    downloaded: downloaded ?? this.downloaded,
    downloadedOnly: downloadedOnly ?? this.downloadedOnly,
    bookmarked: bookmarked ?? this.bookmarked,
    completed: completed ?? this.completed,
    randomSeed: randomSeed ?? this.randomSeed,
  );
}

enum MangaChapterSort { sourceOrder, number, uploadDate, fetchDate }

final class MangaChapterFilter {
  const MangaChapterFilter({
    this.unread = MangaFilter.any,
    this.bookmarked = MangaFilter.any,
    this.sort = MangaChapterSort.sourceOrder,
    this.descending = false,
    this.includeExcluded = false,
    this.skipRead = false,
    this.skipDuplicates = false,
  });

  final MangaFilter unread;
  final MangaFilter bookmarked;
  final MangaChapterSort sort;
  final bool descending;
  final bool includeExcluded;
  final bool skipRead;

  /// 邻章查询才有当前话号作为比较基准，不合并目录内的重复章。
  final bool skipDuplicates;
}

/// Mihon 的 chapter_flags 只用于交换。未实现的过滤、显示选项及未知位原样保留。
abstract final class MihonChapterFlags {
  static const direction = 0x001;
  static const descending = 0;
  static const ascending = 0x001;
  static const readMask = 0x006;
  static const unread = 0x002;
  static const read = 0x004;
  static const downloadMask = 0x018;
  static const downloaded = 0x008;
  static const notDownloaded = 0x010;
  static const bookmarkMask = 0x060;
  static const bookmarked = 0x020;
  static const notBookmarked = 0x040;
  static const sortMask = 0x300;
  static const sourceOrder = 0;
  static const number = 0x100;
  static const uploadDate = 0x200;
  static const alphabetical = 0x300;
  static const display = 0x100000;
  static const thumbnail = 0x200000;
  static const filters = readMask | bookmarkMask;
  static const supported = filters | direction | sortMask;
}

/// 本机与加密侧车共用固定编码。空值表示未设置，0 是显式的图源顺序。
/// 只保存详情选择，阅读时的跳过策略和临时显示已排除组不参与交换。
abstract final class MangaChapterFilterCodec {
  static int encode(MangaChapterFilter filter) {
    final sort = switch (filter.sort) {
      MangaChapterSort.sourceOrder => 0,
      MangaChapterSort.number => 1,
      MangaChapterSort.uploadDate => 2,
      MangaChapterSort.fetchDate => 3,
    };
    return sort | (filter.descending ? 4 : 0) | (_state(filter.unread) << 3) | (_state(filter.bookmarked) << 5);
  }

  static int _state(MangaFilter filter) => switch (filter) {
    MangaFilter.any => 0,
    MangaFilter.include => 1,
    MangaFilter.exclude => 2,
  };

  static MangaChapterFilter decode(int value) {
    const invalid = FormatException('章节筛选设置无效');
    if (value < 0 || value > 0x7f) throw invalid;
    MangaFilter state(int bits) => switch (bits & 3) {
      0 => MangaFilter.any,
      1 => MangaFilter.include,
      2 => MangaFilter.exclude,
      _ => throw invalid,
    };
    return MangaChapterFilter(
      sort: switch (value & 3) {
        0 => MangaChapterSort.sourceOrder,
        1 => MangaChapterSort.number,
        2 => MangaChapterSort.uploadDate,
        _ => MangaChapterSort.fetchDate,
      },
      descending: value & 4 != 0,
      unread: state(value >> 3),
      bookmarked: state(value >> 5),
    );
  }

  /// 只用于标准包新书。旧库不会从原始交换位推断用户选择。
  static MangaChapterFilter? fromMihon(int? chapterFlagsInFile) {
    if (chapterFlagsInFile == null) return null;
    final flags = chapterFlagsInFile & MihonChapterFlags.supported;
    final unread = switch (flags & MihonChapterFlags.readMask) {
      MihonChapterFlags.unread => MangaFilter.include,
      MihonChapterFlags.read => MangaFilter.exclude,
      _ => MangaFilter.any,
    };
    final bookmarked = switch (flags & MihonChapterFlags.bookmarkMask) {
      MihonChapterFlags.bookmarked => MangaFilter.include,
      MihonChapterFlags.notBookmarked => MangaFilter.exclude,
      _ => MangaFilter.any,
    };
    final sort = switch (flags & MihonChapterFlags.sortMask) {
      MihonChapterFlags.sourceOrder => MangaChapterSort.sourceOrder,
      MihonChapterFlags.number => MangaChapterSort.number,
      MihonChapterFlags.uploadDate => MangaChapterSort.uploadDate,
      _ => null, // 字母排序没有对应项，不能解释成获取时间。
    };
    final ascending = flags & MihonChapterFlags.direction == MihonChapterFlags.ascending;
    if ((sort == null || sort == MangaChapterSort.sourceOrder && !ascending) &&
        unread == MangaFilter.any && bookmarked == MangaFilter.any) {
      return null;
    }
    // Mihon 的图源降序对应 SQL source_order ASC。目录和邻章均直接使用 SQL 方向。
    return MangaChapterFilter(
      sort: sort ?? MangaChapterSort.number,
      descending: sort != null && (sort == MangaChapterSort.sourceOrder ? ascending : !ascending),
      unread: unread,
      bookmarked: bookmarked,
    );
  }

  /// 获取时间只在本机和侧车表达，不改写标准包原有的排序和方向。
  static int mihonMask(MangaChapterFilter? filter) =>
      filter?.sort == MangaChapterSort.fetchDate ? MihonChapterFlags.filters : MihonChapterFlags.supported;

  static int mihonBits(MangaChapterFilter? filter) {
    if (filter == null) return 0;
    final unread = switch (filter.unread) {
      MangaFilter.any => 0,
      MangaFilter.include => MihonChapterFlags.unread,
      MangaFilter.exclude => MihonChapterFlags.read,
    };
    final bookmarked = switch (filter.bookmarked) {
      MangaFilter.any => 0,
      MangaFilter.include => MihonChapterFlags.bookmarked,
      MangaFilter.exclude => MihonChapterFlags.notBookmarked,
    };
    final sort = switch (filter.sort) {
      MangaChapterSort.sourceOrder => MihonChapterFlags.sourceOrder,
      MangaChapterSort.number => MihonChapterFlags.number,
      MangaChapterSort.uploadDate => MihonChapterFlags.uploadDate,
      MangaChapterSort.fetchDate => null,
    };
    if (sort == null) return unread | bookmarked;
    final ascending = filter.sort == MangaChapterSort.sourceOrder ? filter.descending : !filter.descending;
    return unread | bookmarked | sort | (ascending ? MihonChapterFlags.ascending : MihonChapterFlags.descending);
  }
}

final class MangaLibraryEntry {
  const MangaLibraryEntry({
    required this.id,
    required this.title,
    this.source = MihonSourceId.local,
    this.url = '',
    this.sourceName = '本地',
    this.language,
    this.author,
    this.artist,
    this.genre = const [],
    this.altTitles = const [],
    this.notes = '',
    this.status = 0,
    this.coverPath,
    this.categoryIds = const {},
    this.totalCount = 0,
    this.readCount = 0,
    this.unreadCount = 0,
    this.offlineCount = 0,
    this.bookmarkCount = 0,
    this.latestUpload = 0,
    this.chapterFetchedAt = 0,
    this.lastRead = 0,
    this.recentChapterName,
    this.lastPageRead = 0,
    this.favoriteAt = 0,
    this.lastUpdated = 0,
    this.trackerMean = 0,
  });

  final int id;
  final MihonSourceId source;
  final String url;
  final String title;
  final String sourceName;
  final String? language;
  final String? author;
  final String? artist;
  final List<String> genre;
  final List<String> altTitles;
  final String notes;
  final int status;
  final String? coverPath;
  final Set<int> categoryIds;
  final int totalCount;
  final int readCount;
  final int unreadCount;
  final int offlineCount;
  final int bookmarkCount;

  /// 时间以 UTC 毫秒表示，0 表示暂无记录。
  final int latestUpload;
  final int chapterFetchedAt;
  final int lastRead;
  final String? recentChapterName;
  final int lastPageRead;
  final int favoriteAt;
  final int lastUpdated;
  final double trackerMean;
}

final class MangaCategory {
  const MangaCategory({
    required this.id,
    required this.name,
    required this.order,
    this.flags = 0,
  });

  final int id;
  final String name;
  final int order;
  final int flags;
  bool get isDefault => id == 0;
}

typedef MangaResumeCandidate = ({int id, String name, double number, bool read, int lastPageRead});

/// 从可见、可读的章节中决定续读位置。重读才忽略原图锚点。
final class MangaResume {
  const MangaResume({
    required this.chapterId,
    required this.chapterName,
    required this.chapterNumber,
    this.lastPageRead = 0,
    this.started = false,
    this.restart = false,
  });

  final int chapterId;
  final String chapterName;
  final double chapterNumber;
  final int lastPageRead;
  final bool started;
  final bool restart;

  /// 按需查询首个候选。读完一章时先向前找，再从头补未读，全部读完才重读。
  static Future<MangaResume?> decide({
    required MangaResumeCandidate? recent,
    required bool hasUnread,
    required Future<MangaResumeCandidate?> Function({required bool unread, MangaResumeCandidate? after}) first,
  }) async {
    var target = recent;
    if (recent == null || recent.read) {
      target = hasUnread && recent != null ? await first(unread: true, after: recent) : null;
      if (hasUnread) target ??= await first(unread: true);
      target ??= await first(unread: false);
    }
    if (target == null) return null;
    return MangaResume(
      chapterId: target.id,
      chapterName: target.name,
      chapterNumber: target.number,
      lastPageRead: target.read ? 0 : target.lastPageRead,
      started: recent != null || target.lastPageRead > 0,
      restart: target.read,
    );
  }
}

final class MangaRecord {
  const MangaRecord({
    required this.id,
    required this.data,
    this.chapterFilterOverride,
    this.sourceName = '本地',
    this.remoteInstanceId,
    this.coverPath,
    this.customCover = false,
    this.recentChapterId,
    this.recentChapterName,
    this.recentChapterNumber,
    this.downloadedOnly = false,
    this.resume,
    this.totalCount = 0,
    this.unreadCount = 0,
    this.categoryIds = const {},
    this.scanlators = const {},
    this.tracks = const [],
  });

  final int id;

  /// 只含漫画自身字段与排除列表。章节和历史另行分页查询。
  final BackupManga data;
  final int? chapterFilterOverride;
  MangaChapterFilter? get savedChapterFilter =>
      chapterFilterOverride == null ? null : MangaChapterFilterCodec.decode(chapterFilterOverride!);
  final String sourceName;

  /// 本机同步后才有实例。空串表示图源已移除、仍有离线章，null 表示本地书或未绑定的备份。
  final String? remoteInstanceId;
  final String? coverPath;
  final bool customCover;

  /// 最近阅读的可见章节，可能不在详情页当前加载的范围内。
  final int? recentChapterId;
  final String? recentChapterName;
  final double? recentChapterNumber;
  final bool downloadedOnly;
  final MangaResume? resume;
  final int totalCount;
  final int unreadCount;
  final Set<int> categoryIds;
  final Set<String> scanlators;
  final List<MangaTrackRecord> tracks;
  String get title => data.title;
  bool get favorite => data.favorite;
  String get notes => data.notes;
  List<String> get excludedScanlators => data.excludedScanlators;
}

final class MangaTrackRecord {
  const MangaTrackRecord({required this.mangaId, required this.data});

  final int mangaId;
  final BackupTracking data;
  int get trackerId => data.syncId;
}

final class MangaChapterRecord {
  const MangaChapterRecord({
    required this.id,
    required this.mangaId,
    required this.data,
    this.pageCount,
    this.pageNames = const [],
    this.offline = false,
  });

  final int id;
  final int mangaId;
  final BackupChapter data;
  final int? pageCount;
  final bool offline;

  /// 预览只提供有限数量的页名。
  final List<String> pageNames;
  String get name => data.name;
  String get scanlatorLabel => data.scanlators.isNotEmpty ? data.scanlators.join('、') : data.scanlator ?? '';
  bool get read => data.read;
  bool get bookmark => data.bookmark;
  double get chapterNumber => data.chapterNumber;
}

final class MangaHistoryRecord {
  const MangaHistoryRecord({
    required this.chapterId,
    required this.mangaId,
    required this.title,
    required this.chapterName,
    required this.readAt,
    required this.readDuration,
    this.lastPageRead = 0,
    this.coverPath,
    this.read = false,
    this.favorite = false,
    this.offlineReadable = false,
  });

  final int chapterId;
  final int mangaId;
  final String title;
  final String chapterName;
  final int readAt;
  final int readDuration;
  final int lastPageRead;
  final String? coverPath;
  final bool read;
  final bool favorite;

  /// 整本书存在可离线续读的可见章，实际打开时仍须复验文件。
  final bool offlineReadable;
}

/// 历史已清空，只有桌面卡同步失败。重试时应读取最新续读快照。
final class MangaHistoryWidgetSyncException implements Exception {
  const MangaHistoryWidgetSyncException(this.cause);
  final Object cause;
}

/// 未筛选的收藏摘要。时刻按 UTC 毫秒，0 表示尚无记录。
final class MangaModuleOverview {
  const MangaModuleOverview({
    this.totalCount = 0,
    this.categoryCounts = const {},
    this.lastCheckedAt = 0,
    this.lastExportAt = 0,
    this.lastSyncedAt = 0,
    this.syncConflict = false,
    this.unreadUpdates = 0,
    this.pinnedSourceIds = const {},
    this.recentSourceIds = const [],
  });

  final int totalCount;
  final Map<int, int> categoryCounts;
  final int lastCheckedAt;
  final int lastExportAt;
  final int lastSyncedAt;
  final bool syncConflict;
  final int unreadUpdates;
  final Set<String> pinnedSourceIds;
  final List<String> recentSourceIds;
}

final class MangaUpdateEntry {
  const MangaUpdateEntry({
    required this.mangaId,
    required this.chapterId,
    required this.title,
    required this.chapterName,
    required this.fetchedAt,
    this.coverPath,
    this.read = false,
    this.offline = false,
    this.local = false,
    this.bookmarked = false,
    this.lastPageRead = 0,
    this.downloadable = false,
    this.chapterNumber = -1,
    this.sourceId = '',
    this.sourceName = '',
  });

  final int mangaId;
  final int chapterId;
  final String title;
  final String chapterName;
  final int fetchedAt;
  final String? coverPath;
  final bool read;
  final bool offline;
  final bool local;
  final bool bookmarked;
  final int lastPageRead;

  /// 仅限有可用图源和章节绑定、允许访问且尚未离线的远端章。
  final bool downloadable;
  final double chapterNumber;
  final String sourceId;
  final String sourceName;
}

final class MangaUpdateFilter {
  const MangaUpdateFilter({
    this.unread = false,
    this.started = false,
    this.downloaded = false,
    this.bookmarked = false,
    this.categoryId,
    this.sourceId,
  });

  final bool unread;
  final bool started;
  final bool downloaded;
  final bool bookmarked;
  final int? categoryId;
  final String? sourceId;

  bool get isEmpty => !unread && !started && !downloaded && !bookmarked && categoryId == null && sourceId == null;

  static const _unchanged = Object();

  MangaUpdateFilter copyWith({
    bool? unread,
    bool? started,
    bool? downloaded,
    bool? bookmarked,
    Object? categoryId = _unchanged,
    Object? sourceId = _unchanged,
  }) => MangaUpdateFilter(
    unread: unread ?? this.unread,
    started: started ?? this.started,
    downloaded: downloaded ?? this.downloaded,
    bookmarked: bookmarked ?? this.bookmarked,
    categoryId: identical(categoryId, _unchanged) ? this.categoryId : categoryId as int?,
    sourceId: identical(sourceId, _unchanged) ? this.sourceId : sourceId as String?,
  );

  @override
  bool operator ==(Object other) => other is MangaUpdateFilter &&
      unread == other.unread && started == other.started && downloaded == other.downloaded &&
      bookmarked == other.bookmarked && categoryId == other.categoryId && sourceId == other.sourceId;

  @override
  int get hashCode => Object.hash(unread, started, downloaded, bookmarked, categoryId, sourceId);
}

final class MangaUpdateCursor {
  const MangaUpdateCursor({
    required this.fetchedAt,
    required this.mangaId,
    required this.chapterNumber,
    required this.chapterId,
  });

  final int fetchedAt;
  final int mangaId;
  final double chapterNumber;
  final int chapterId;

  @override
  bool operator ==(Object other) => other is MangaUpdateCursor &&
      fetchedAt == other.fetchedAt && mangaId == other.mangaId &&
      chapterNumber == other.chapterNumber && chapterId == other.chapterId;

  @override
  int get hashCode => Object.hash(fetchedAt, mangaId, chapterNumber, chapterId);
}

final class MangaUpdatesPageResult {
  const MangaUpdatesPageResult({required this.items, required this.beforeMs, this.nextCursor, required this.hasMore});
  final List<MangaUpdateEntry> items;
  final int beforeMs;
  final MangaUpdateCursor? nextCursor;
  final bool hasMore;
}

final class MangaSourceGroup {
  const MangaSourceGroup({required this.sourceId, required this.name, required this.count});
  final MihonSourceId sourceId;
  final String name;
  final int count;
}

final class MangaMigrationRecord {
  const MangaMigrationRecord({
    required this.migrationId,
    required this.originalId,
    required this.targetId,
    required this.title,
    required this.fromSource,
    required this.toSource,
    required this.migratedAt,
  });

  final int migrationId;
  final int originalId;
  final int targetId;
  final String title;
  final String fromSource;
  final String toSource;
  final int migratedAt;
}
