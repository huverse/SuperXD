// 依 Mihon e4329370 (Apache-2.0) 备份协议独立实现的 Dart 交换模型。
// [人工决策-2026-12-18 17:20:23] 4A 只承诺冻结基线的安全字段双向互通。
// 保留原始值，合并时才做归一化。带非空缺省值的标量以 xxxInFile
// 区分未写与显式写入缺省值，xxx 则给出 Mihon 读取该字段的值。

import 'dart:typed_data';

import 'package:superxd/domain/manga_models.dart';

Uint8List _immutableBytes(List<int> bytes) =>
    Uint8List.fromList(bytes).asUnmodifiableView();

final class Backup {
  Backup({
    Iterable<BackupManga> backupManga = const [],
    Iterable<BackupCategory> backupCategories = const [],
    Iterable<BackupSource> backupSources = const [],
    Iterable<BackupPreference> backupPreferences = const [],
    Iterable<BackupSourcePreferences> backupSourcePreferences = const [],
    Iterable<BackupExtensionStore> backupExtensionStores = const [],
  }) : backupManga = List.unmodifiable(backupManga),
       backupCategories = List.unmodifiable(backupCategories),
       backupSources = List.unmodifiable(backupSources),
       backupPreferences = List.unmodifiable(backupPreferences),
       backupSourcePreferences = List.unmodifiable(backupSourcePreferences),
       backupExtensionStores = List.unmodifiable(backupExtensionStores);

  final List<BackupManga> backupManga;
  final List<BackupCategory> backupCategories;
  final List<BackupSource> backupSources;
  final List<BackupPreference> backupPreferences;
  final List<BackupSourcePreferences> backupSourcePreferences;
  final List<BackupExtensionStore> backupExtensionStores;

  Iterable<BackupPreference> get preferencesForReview sync* {
    yield* backupPreferences;
    for (final source in backupSourcePreferences) {
      yield* source.prefs;
    }
  }
}

final class BackupCategory {
  const BackupCategory({required this.name, int? order, int? id, int? flags})
    : orderInFile = order,
      idInFile = id,
      flagsInFile = flags;

  final String name;
  final int? orderInFile;
  final int? idInFile;
  final int? flagsInFile;

  int get order => orderInFile ?? 0;
  int get id => idInFile ?? 0;
  int get flags => flagsInFile ?? 0;
}

final class BackupChapter {
  BackupChapter({
    required this.url,
    required this.name,
    this.scanlator,
    bool? read,
    bool? bookmark,
    int? lastPageRead,
    int? dateFetch,
    int? dateUpload,
    double? chapterNumber,
    int? sourceOrder,
    List<int>? memo,
    this.volume,
    this.number,
    Iterable<String> scanlators = const [],
    this.language,
    int? contentAccess,
    this.note,
    this.unlockAt,
    this.thumbnailUrl,
    double? thumbnailAspectRatio,
    this.views,
    this.likes,
    bool? hasMusic,
  }) : readInFile = read,
       bookmarkInFile = bookmark,
       lastPageReadInFile = lastPageRead,
       dateFetchInFile = dateFetch,
       dateUploadInFile = dateUpload,
       chapterNumberInFile = chapterNumber,
       sourceOrderInFile = sourceOrder,
       memoInFile = memo == null ? null : _immutableBytes(memo),
       scanlators = List.unmodifiable(scanlators),
       contentAccessInFile = contentAccess,
       thumbnailAspectRatioInFile = thumbnailAspectRatio,
       hasMusicInFile = hasMusic;

  final String url;
  final String name;
  final String? scanlator;
  final bool? readInFile;
  final bool? bookmarkInFile;
  final int? lastPageReadInFile;
  final int? dateFetchInFile;
  final int? dateUploadInFile;
  final double? chapterNumberInFile;
  final int? sourceOrderInFile;
  final List<int>? memoInFile;
  final String? volume;
  final String? number;
  final List<String> scanlators;
  final String? language;
  final int? contentAccessInFile;
  final String? note;
  final int? unlockAt;
  final String? thumbnailUrl;
  final double? thumbnailAspectRatioInFile;
  final int? views;
  final int? likes;
  final bool? hasMusicInFile;

  bool get read => readInFile ?? false;
  bool get bookmark => bookmarkInFile ?? false;
  int get lastPageRead => lastPageReadInFile ?? 0;
  int get dateFetch => dateFetchInFile ?? 0;
  int get dateUpload => dateUploadInFile ?? 0;
  double get chapterNumber => chapterNumberInFile ?? 0;
  int get sourceOrder => sourceOrderInFile ?? 0;
  List<int> get memo => memoInFile ?? const [0x7b, 0x7d];
  int get contentAccess => contentAccessInFile ?? 0;
  double get thumbnailAspectRatio => thumbnailAspectRatioInFile ?? 1.0;
  bool get hasMusic => hasMusicInFile ?? false;
}

final class BackupExtensionStore {
  const BackupExtensionStore({
    required this.indexUrl,
    required this.name,
    this.badgeLabel,
    required this.contactWebsite,
    required this.signingKey,
    this.contactDiscord,
    this.isLegacy,
    this.extensionListUrl,
    this.iconUrl,
  });

  final String indexUrl;
  final String name;
  final String? badgeLabel;
  final String contactWebsite;
  final String signingKey;
  final String? contactDiscord;
  final bool? isLegacy;
  final String? extensionListUrl;
  final String? iconUrl;

  // 名称、地址、签名键均来自未授权的输入。
  BackupReview get review => BackupReview.pending;
}

final class BackupExternalLink {
  const BackupExternalLink({
    required this.label,
    required this.url,
    this.language,
  });

  final String label;
  final String url;
  final String? language;
}

final class BackupExtraInfo {
  const BackupExtraInfo({required this.label, required this.value});

  final String label;
  final String value;
}

final class BackupHistory {
  const BackupHistory({
    required this.url,
    required this.lastRead,
    int? readDuration,
  }) : readDurationInFile = readDuration;

  final String url;
  final int lastRead;
  final int? readDurationInFile;

  int get readDuration => readDurationInFile ?? 0;
}

final class BackupManga {
  BackupManga({
    required this.source,
    required this.url,
    String? title,
    this.artist,
    this.author,
    this.description,
    Iterable<String> genre = const [],
    int? status,
    this.thumbnailUrl,
    int? dateAdded,
    int? viewer,
    Iterable<BackupChapter> chapters = const [],
    Iterable<int> categories = const [],
    Iterable<BackupTracking> tracking = const [],
    bool? favorite,
    int? chapterFlags,
    this.viewerFlags,
    Iterable<BackupHistory> history = const [],
    UpdateStrategy? updateStrategy,
    this.favoriteModifiedAt,
    Iterable<String> excludedScanlators = const [],
    String? notes,
    bool? initialized,
    List<int>? memo,
    int? nextUpdate,
    Iterable<String> altTitles = const [],
    this.banner,
    this.language,
    this.contentRating,
    this.score,
    this.readingMode,
    this.votes,
    this.originalLanguage,
    Iterable<BackupExternalLink> externalLinks = const [],
    Map<String, String> trackers = const {},
    this.views,
    this.likes,
    this.followers,
    Iterable<BackupExtraInfo> extraInfo = const [],
  }) : titleInFile = title,
       genre = List.unmodifiable(genre),
       statusInFile = status,
       dateAddedInFile = dateAdded,
       viewerInFile = viewer,
       chapters = List.unmodifiable(chapters),
       categories = List.unmodifiable(categories),
       tracking = List.unmodifiable(tracking),
       favoriteInFile = favorite,
       chapterFlagsInFile = chapterFlags,
       history = List.unmodifiable(history),
       updateStrategyInFile = updateStrategy,
       excludedScanlators = List.unmodifiable(excludedScanlators),
       notesInFile = notes,
       initializedInFile = initialized,
       memoInFile = memo == null ? null : _immutableBytes(memo),
       nextUpdateInFile = nextUpdate,
       altTitles = List.unmodifiable(altTitles),
       externalLinks = List.unmodifiable(externalLinks),
       trackers = Map.unmodifiable(trackers),
       extraInfo = List.unmodifiable(extraInfo);

  final MihonSourceId source;
  final String url;
  final String? titleInFile;
  final String? artist;
  final String? author;
  final String? description;
  final List<String> genre;
  final int? statusInFile;
  final String? thumbnailUrl;
  final int? dateAddedInFile; // #13 毫秒
  final int? viewerInFile;
  final List<BackupChapter> chapters;
  final List<int> categories;
  final List<BackupTracking> tracking;
  final bool? favoriteInFile;
  final int? chapterFlagsInFile;
  final int? viewerFlags; // #103 viewer_flags
  final List<BackupHistory> history;
  final UpdateStrategy? updateStrategyInFile;
  final int? favoriteModifiedAt; // #107 秒
  final List<String> excludedScanlators;
  final String? notesInFile;
  final bool? initializedInFile;
  final List<int>? memoInFile;
  final int? nextUpdateInFile;
  final List<String> altTitles;
  final String? banner;
  final String? language;
  final int? contentRating;
  final int? score;
  final int? readingMode;
  final int? votes;
  final String? originalLanguage;
  final List<BackupExternalLink> externalLinks;
  final Map<String, String> trackers;
  final int? views;
  final int? likes;
  final int? followers;
  final List<BackupExtraInfo> extraInfo;

  String get title => titleInFile ?? '';
  int get status => statusInFile ?? 0;
  int get dateAdded => dateAddedInFile ?? 0;
  int get viewer => viewerInFile ?? 0;
  bool get favorite => favoriteInFile ?? true;
  int get chapterFlags => chapterFlagsInFile ?? 0;
  UpdateStrategy get updateStrategy =>
      updateStrategyInFile ?? UpdateStrategy.alwaysUpdate;
  String get notes => notesInFile ?? '';
  bool get initialized => initializedInFile ?? false;
  List<int> get memo => memoInFile ?? const [0x7b, 0x7d];
  int get nextUpdate => nextUpdateInFile ?? 0;

  int get effectiveViewerFlags => viewerFlags ?? viewer;
}

final class BackupPreference {
  const BackupPreference({required this.key, required this.value});

  final String key;
  final PreferenceValue value;

  // 本阶段没有允许自动恢复的键。私有值与应用状态另标为敏感。
  BackupReview get review =>
      key.startsWith('__PRIVATE_') || key.startsWith('__APP_STATE_')
      ? BackupReview.sensitive
      : BackupReview.pending;
}

final class BackupSourcePreferences {
  BackupSourcePreferences({
    required this.sourceKey,
    Iterable<BackupPreference> prefs = const [],
  }) : prefs = List.unmodifiable(prefs);

  final String sourceKey;
  final List<BackupPreference> prefs;
}

final class BackupSource {
  const BackupSource({String? name, required this.sourceId, String? language})
    : nameInFile = name,
      languageInFile = language;

  final String? nameInFile;
  final MihonSourceId sourceId;
  final String? languageInFile;

  String get name => nameInFile ?? '';
  String get language => languageInFile ?? '';
}

final class BackupTracking {
  const BackupTracking({
    required this.syncId,
    required this.libraryId,
    int? mediaIdInt,
    String? trackingUrl,
    String? title,
    double? lastChapterRead,
    int? totalChapters,
    double? score,
    int? status,
    int? startedReadingDate,
    int? finishedReadingDate,
    bool? private,
    int? mediaId,
  }) : mediaIdIntInFile = mediaIdInt,
       trackingUrlInFile = trackingUrl,
       titleInFile = title,
       lastChapterReadInFile = lastChapterRead,
       totalChaptersInFile = totalChapters,
       scoreInFile = score,
       statusInFile = status,
       startedReadingDateInFile = startedReadingDate,
       finishedReadingDateInFile = finishedReadingDate,
       privateInFile = private,
       mediaIdInFile = mediaId;

  final int syncId;
  final int libraryId;
  final int? mediaIdIntInFile;
  final String? trackingUrlInFile;
  final String? titleInFile;
  final double? lastChapterReadInFile;
  final int? totalChaptersInFile;
  final double? scoreInFile;
  final int? statusInFile;
  final int? startedReadingDateInFile;
  final int? finishedReadingDateInFile;
  final bool? privateInFile;
  final int? mediaIdInFile;

  int get mediaIdInt => mediaIdIntInFile ?? 0;
  String get trackingUrl => trackingUrlInFile ?? '';
  String get title => titleInFile ?? '';
  double get lastChapterRead => lastChapterReadInFile ?? 0;
  int get totalChapters => totalChaptersInFile ?? 0;
  double get score => scoreInFile ?? 0;
  int get status => statusInFile ?? 0;
  int get startedReadingDate => startedReadingDateInFile ?? 0;
  int get finishedReadingDate => finishedReadingDateInFile ?? 0;
  bool get private => privateInFile ?? false;
  int get mediaId => mediaIdInFile ?? 0;

  int get effectiveMediaId => mediaIdInt != 0 ? mediaIdInt : mediaId;
}

sealed class PreferenceValue {
  const PreferenceValue();
}

final class IntPreferenceValue extends PreferenceValue {
  const IntPreferenceValue(this.value);
  final int value;
}

final class LongPreferenceValue extends PreferenceValue {
  const LongPreferenceValue(this.value);
  final int value;
}

final class FloatPreferenceValue extends PreferenceValue {
  const FloatPreferenceValue(this.value);
  final double value;
}

final class StringPreferenceValue extends PreferenceValue {
  const StringPreferenceValue(this.value);
  final String value;
}

final class BooleanPreferenceValue extends PreferenceValue {
  const BooleanPreferenceValue(this.value);
  final bool value;
}

final class StringSetPreferenceValue extends PreferenceValue {
  StringSetPreferenceValue(Iterable<String> value)
    : value = Set.unmodifiable(value);
  final Set<String> value;
}

enum BackupReview { pending, sensitive }

/// 元数据只供隔离区预览。预检通过不授予任何仓库信任或后台调度权限。
final class BackupInspectReport {
  BackupInspectReport({
    required this.metadata,
    required this.mangaCount,
    required this.chapterCount,
    required this.isGzip,
    required this.expandedBytes,
    required Iterable<MihonSourceId> sourceIds,
    required Iterable<int> trackerIds,
  }) : sourceIds = Set.unmodifiable(sourceIds),
       trackerIds = Set.unmodifiable(trackerIds);

  final Backup metadata;
  final int mangaCount;
  final int chapterCount;
  final bool isGzip;
  final int expandedBytes;
  final Set<MihonSourceId> sourceIds;
  final Set<int> trackerIds;

  int get pendingStoreCount => metadata.backupExtensionStores.length;
  int get pendingPreferenceCount => metadata.preferencesForReview.length;
  int get sensitivePreferenceCount => metadata.preferencesForReview
      .where((p) => p.review == BackupReview.sensitive)
      .length;
}

/// 解压累计量、常驻元数据与单条峰值分别设限。字段数防止短消息放大成大量对象。
final class BackupLimits {
  const BackupLimits({
    this.maxCompressedBytes = 128 << 20,
    this.maxExpandedBytes = 512 << 20,
    this.maxEntryBytes = 16 << 20,
    this.maxMetadataBytes = 8 << 20,
    this.maxDepth = 8,
    this.maxFieldsPerEntry = 200000,
    this.maxMetadataFields = 100000,
    this.maxManga = 100000,
    this.maxDistinctIds = 10000,
  });

  final int maxCompressedBytes;
  final int maxExpandedBytes;
  final int maxEntryBytes;
  final int maxMetadataBytes;
  final int maxDepth;
  final int maxFieldsPerEntry;
  final int maxMetadataFields;
  final int maxManga;
  final int maxDistinctIds;
}

/// [人工决策-2026-12-18 17:20:23] 4A 增强数据另存独立加密侧车。
/// 摘要绑定原标准包。这里仅定义元数据，密钥与恢复材料不得写入任一文件。
final class MangaSidecarMeta {
  MangaSidecarMeta({
    required this.version,
    required this.backupSha256,
    required this.cipherSuite,
    required this.keyDerivation,
    required List<int> salt,
    required List<int> nonce,
    required List<int> authenticationTag,
    required DateTime createdAt,
  }) : salt = _immutableBytes(salt),
       nonce = _immutableBytes(nonce),
       authenticationTag = _immutableBytes(authenticationTag),
       createdAtUtc = createdAt.toUtc();

  final int version;
  final String backupSha256;
  final String cipherSuite;
  final String keyDerivation;
  final List<int> salt;
  final List<int> nonce;
  final List<int> authenticationTag;
  final DateTime createdAtUtc;
}
