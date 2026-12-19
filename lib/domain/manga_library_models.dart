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

final class MangaExportOptions {
  const MangaExportOptions({
    this.categories = true,
    this.chapters = true,
    this.history = true,
    this.tracking = true,
    this.notes = true,
    this.includeNonFavorites = false,
  });

  final bool categories;
  final bool chapters;
  final bool history;
  final bool tracking;
  final bool notes;
  final bool includeNonFavorites;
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
    this.bookmarked = MangaFilter.any,
    this.completed = MangaFilter.any,
    this.randomSeed = 0,
  });

  final MangaViewMode view;
  final MangaSort sort;
  final bool descending;
  final MangaFilter unread;
  final MangaFilter started;
  final MangaFilter bookmarked;
  final MangaFilter completed;
  final int randomSeed;

  Map<String, Object> toJson() => {
    'view_mode': view.name,
    'sorting': sort.name,
    'descending': descending ? 1 : 0,
    'unread': unread.name,
    'started': started.name,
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
    MangaFilter? bookmarked,
    MangaFilter? completed,
    int? randomSeed,
  }) => MangaLibraryPreferences(
    view: view ?? this.view,
    sort: sort ?? this.sort,
    descending: descending ?? this.descending,
    unread: unread ?? this.unread,
    started: started ?? this.started,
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
  });

  final MangaFilter unread;
  final MangaFilter bookmarked;
  final MangaChapterSort sort;
  final bool descending;
}

final class MangaLibraryEntry {
  const MangaLibraryEntry({
    required this.id,
    required this.title,
    this.source = MihonSourceId.local,
    this.url = '',
    this.sourceName = '本地',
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
    this.bookmarkCount = 0,
    this.latestUpload = 0,
    this.chapterFetchedAt = 0,
    this.lastRead = 0,
    this.favoriteAt = 0,
    this.lastUpdated = 0,
    this.trackerMean = 0,
  });

  final int id;
  final MihonSourceId source;
  final String url;
  final String title;
  final String sourceName;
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
  final int bookmarkCount;

  /// 时间以 UTC 毫秒表示，0 表示暂无记录。
  final int latestUpload;
  final int chapterFetchedAt;
  final int lastRead;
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

final class MangaRecord {
  const MangaRecord({
    required this.id,
    required this.data,
    this.sourceName = '本地',
    this.remoteInstanceId,
    this.coverPath,
    this.customCover = false,
    this.recentChapterId,
    this.categoryIds = const {},
    this.scanlators = const {},
    this.tracks = const [],
  });

  final int id;

  /// 只含漫画自身字段与排除列表。章节和历史另行分页查询。
  final BackupManga data;
  final String sourceName;

  /// 本机同步后才有实例。空串表示图源已移除、仍有离线章，null 表示本地书或未绑定的备份。
  final String? remoteInstanceId;
  final String? coverPath;
  final bool customCover;

  /// 最近阅读的可见章节，可能不在详情页当前加载的范围内。
  final int? recentChapterId;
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
  });

  final int id;
  final int mangaId;
  final BackupChapter data;
  final int? pageCount;

  /// 预览只提供有限数量的页名。
  final List<String> pageNames;
  String get name => data.name;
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
    this.coverPath,
  });

  final int chapterId;
  final int mangaId;
  final String title;
  final String chapterName;
  final int readAt;
  final int readDuration;
  final String? coverPath;
}
