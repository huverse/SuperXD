// 依 Mihon e4329370 (Apache-2.0) 的备份模型独立实现行映射。
// 仅映射交换字段。封面路径、本地页清单等设备状态不进入标准备份。
import 'dart:convert';
import 'dart:typed_data';

import 'package:superxd/domain/manga_backup.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_text_normalize.dart';

// Android 游标窗口须能容纳整行，联接摘要与来源字段还需额外空间。
// 按单行 UTF-8 文本加二进制的总量限制。短文本先用 UTF-8 长度上界判断。
const mangaBookByteLimit = 512 << 10;
const mangaRowByteLimit = 128 << 10;
const mangaNameByteLimit = 1 << 10;

void checkMangaName(String name) {
  if (name.contains('\x00') ||
      name.length > mangaNameByteLimit ||
      utf8.encode(name).length > mangaNameByteLimit) {
    throw const FormatException('漫画分类或图源名称无效');
  }
}

void checkMangaRow(Map<String, Object?> values, {bool book = false}) {
  final limit = book ? mangaBookByteLimit : mangaRowByteLimit;
  var textLength = 0;
  var binaryLength = 0;
  for (final value in values.values) {
    if (value is String) {
      if (value.contains('\x00')) throw const FormatException('漫画字段包含空字符');
      textLength += value.length;
    } else if (value is List<int>) {
      binaryLength += value.length;
    }
  }
  if (3 * textLength + binaryLength <= limit) return;
  var remaining = limit - binaryLength;
  if (textLength <= remaining) {
    for (final value in values.values.whereType<String>()) {
      remaining -= utf8.encode(value).length;
      if (remaining < 0) break;
    }
    if (remaining >= 0) return;
  }
  throw const FormatException('漫画记录超过单行大小限制');
}

Map<String, Object?> _checked(
  Map<String, Object?> values, {
  bool book = false,
}) {
  checkMangaRow(values, book: book);
  return values;
}

/// 收藏状态由 null 区分。时间未知仍是收藏，旧的 #107 为秒，#13 为毫秒。
int? effectiveFavoriteAt(BackupManga manga) {
  if (!manga.favorite) return null;
  if (manga.dateAdded > 0) return manga.dateAdded;
  final seconds = manga.favoriteModifiedAt ?? 0;
  if (seconds <= 0 || seconds > 0x7fffffffffffffff ~/ 1000) return 0;
  return seconds * 1000;
}

List<String> chapterScanlators(BackupChapter chapter) {
  final groups = chapter.scanlators.isNotEmpty
      ? chapter.scanlators
      : [if (chapter.scanlator != null) chapter.scanlator!];
  if (groups.any((name) => name.contains('\x00'))) {
    throw const FormatException('漫画汉化组名称无效');
  }
  return {
    for (final name in groups)
      if (name.trim().isNotEmpty) name.trim(),
  }.toList();
}

// 不把原始 JSON 带到上层的异常或日志中。
Object? _decode(Object? value) {
  try {
    return jsonDecode(value as String);
  } on FormatException {
    throw const FormatException('漫画库字段损坏');
  }
}

List<String> mangaRowStrings(Object? value) =>
    List<String>.from(_decode(value) as List<Object?>);

double _real(num value) {
  if (!value.isFinite) throw const FormatException('漫画库数值无效');
  return value.toDouble();
}

// 常规字段直接读，只有从旧库迁移的超长索引才按字节顺序还原。column 仅接受查询内部列名。
String mangaSearchColumn(String column) => '''
  CASE WHEN $column GLOB '\n*' THEN
    (SELECT group_concat(value,'') FROM (
      SELECT value FROM manga_search_overflow WHERE ref=$column ORDER BY part))
  ELSE $column END''';

String mangaSearchTitle(String title, Iterable<String> altTitles) =>
    mangaSearchIndexText([title, ...altTitles]);

Map<String, Object?> mangaRow(BackupManga manga) => _checked({
  'source_id': manga.source.decimal,
  'remote_url': manga.url,
  'title': manga.title,
  'artist': manga.artist,
  'author': manga.author,
  'description': manga.description,
  'genre': jsonEncode(manga.genre),
  'status': manga.status,
  'thumbnail_url': manga.thumbnailUrl,
  'favorite_at': effectiveFavoriteAt(manga),
  'favorite': manga.favorite ? 1 : 0,
  'viewer': manga.viewer,
  'chapter_flags': manga.chapterFlags,
  'viewer_flags': manga.viewerFlags,
  'update_strategy': manga.updateStrategy.index,
  'favorite_modified_at': manga.favoriteModifiedAt,
  'notes': manga.notes,
  'initialized': manga.initialized ? 1 : 0,
  'memo': Uint8List.fromList(manga.memo),
  'next_update': manga.nextUpdate,
  'alt_titles': jsonEncode(manga.altTitles),
  'banner': manga.banner,
  'language': manga.language,
  'content_rating': manga.contentRating,
  'score': manga.score,
  'reading_mode': manga.readingMode,
  'votes': manga.votes,
  'original_language': manga.originalLanguage,
  'external_links': jsonEncode([
    for (final link in manga.externalLinks)
      {'label': link.label, 'url': link.url, 'language': link.language},
  ]),
  'trackers': jsonEncode(manga.trackers),
  'views': manga.views,
  'likes': manga.likes,
  'followers': manga.followers,
  'extra_info': jsonEncode([
    for (final info in manga.extraInfo)
      {'label': info.label, 'value': info.value},
  ]),
  'search_title': mangaSearchTitle(manga.title, manga.altTitles),
  'search_genre': mangaSearchIndexText(manga.genre),
  'search_author': mangaSearchIndexText([manga.author ?? '']),
  'search_artist': mangaSearchIndexText([manga.artist ?? '']),
  'search_notes': mangaSearchIndexText([manga.notes]),
}, book: true);

BackupManga mangaFromRow(
  Map<String, Object?> row, {
  Iterable<BackupChapter> chapters = const [],
  Iterable<BackupHistory> history = const [],
  Iterable<int> categories = const [],
  Iterable<String> excludedScanlators = const [],
  Iterable<BackupTracking> tracking = const [],
}) => BackupManga(
  source: MihonSourceId.parse(row['source_id'] as String),
  url: row['remote_url'] as String,
  title: row['title'] as String,
  artist: row['artist'] as String?,
  author: row['author'] as String?,
  description: row['description'] as String?,
  genre: mangaRowStrings(row['genre']),
  status: row['status'] as int,
  thumbnailUrl: row['thumbnail_url'] as String?,
  dateAdded: row['favorite_at'] as int?,
  viewer: row['viewer'] as int,
  chapters: chapters,
  categories: categories,
  tracking: tracking,
  favorite: row['favorite'] == 1,
  chapterFlags: row['chapter_flags'] as int,
  viewerFlags: row['viewer_flags'] as int?,
  history: history,
  updateStrategy: UpdateStrategy.values[row['update_strategy'] as int],
  favoriteModifiedAt: row['favorite_modified_at'] as int?,
  excludedScanlators: excludedScanlators,
  notes: row['notes'] as String?,
  initialized: row['initialized'] == 1,
  memo: _memo(row['memo']),
  nextUpdate: row['next_update'] as int,
  altTitles: mangaRowStrings(row['alt_titles']),
  banner: row['banner'] as String?,
  language: row['language'] as String?,
  contentRating: row['content_rating'] as int?,
  score: row['score'] as int?,
  readingMode: row['reading_mode'] as int?,
  votes: row['votes'] as int?,
  originalLanguage: row['original_language'] as String?,
  externalLinks: [
    for (final link in (_decode(
      row['external_links'],
    ) as List<Object?>).cast<Map<String, Object?>>())
      BackupExternalLink(
        label: link['label'] as String,
        url: link['url'] as String,
        language: link['language'] as String?,
      ),
  ],
  trackers: Map<String, String>.from(
    _decode(row['trackers']) as Map<String, Object?>,
  ),
  views: row['views'] as int?,
  likes: row['likes'] as int?,
  followers: row['followers'] as int?,
  extraInfo: [
    for (final info in (_decode(
      row['extra_info'],
    ) as List<Object?>).cast<Map<String, Object?>>())
      BackupExtraInfo(
        label: info['label'] as String,
        value: info['value'] as String,
      ),
  ],
);

Map<String, Object?> chapterRow(BackupChapter chapter) => _checked({
  'remote_url': chapter.url,
  'name': chapter.name,
  'scanlator': chapter.scanlator,
  'is_read': chapter.read ? 1 : 0,
  'bookmark': chapter.bookmark ? 1 : 0,
  'last_page_read': chapter.lastPageRead.clamp(0, 0x7fffffff),
  'date_fetch': chapter.dateFetch,
  'date_upload': chapter.dateUpload,
  'chapter_number': _real(chapter.chapterNumber),
  'source_order': chapter.sourceOrder,
  'memo': Uint8List.fromList(chapter.memo),
  'volume': chapter.volume,
  'number': chapter.number,
  'scanlators': jsonEncode(chapterScanlators(chapter)),
  'language': chapter.language,
  'content_access': chapter.contentAccess,
  'note': chapter.note,
  'unlock_at': chapter.unlockAt,
  'thumbnail_url': chapter.thumbnailUrl,
  'thumbnail_aspect_ratio': _real(chapter.thumbnailAspectRatio),
  'views': chapter.views,
  'likes': chapter.likes,
  'has_music': chapter.hasMusic ? 1 : 0,
});

// 稀疏备份里每章可能只有 URL 和名称。省略与冻结协议默认值相等的字段，
// 避免重新导出时单本字段数平白超过 BackupLimits。
T? _nonDefault<T>(T value, T fallback) => value == fallback ? null : value;

Uint8List? _memo(Object? value) {
  final bytes = value as Uint8List?;
  return bytes != null &&
          bytes.length == 2 &&
          bytes.first == 0x7b &&
          bytes.last == 0x7d
      ? null
      : bytes;
}

BackupChapter chapterFromRow(Map<String, Object?> row) => BackupChapter(
  url: row['remote_url'] as String,
  name: row['name'] as String,
  scanlator: row['scanlator'] as String?,
  read: row['is_read'] == 1 ? true : null,
  bookmark: row['bookmark'] == 1 ? true : null,
  lastPageRead: _nonDefault(row['last_page_read'] as int, 0),
  dateFetch: _nonDefault(row['date_fetch'] as int, 0),
  dateUpload: _nonDefault(row['date_upload'] as int, 0),
  chapterNumber: _nonDefault(_real(row['chapter_number'] as num), 0.0),
  sourceOrder: _nonDefault(row['source_order'] as int, 0),
  memo: _memo(row['memo']),
  volume: row['volume'] as String?,
  number: row['number'] as String?,
  scanlators: mangaRowStrings(row['scanlators']),
  language: row['language'] as String?,
  contentAccess: _nonDefault(row['content_access'] as int, 0),
  note: row['note'] as String?,
  unlockAt: row['unlock_at'] as int?,
  thumbnailUrl: row['thumbnail_url'] as String?,
  thumbnailAspectRatio: _nonDefault(
    _real(row['thumbnail_aspect_ratio'] as num),
    1.0,
  ),
  views: row['views'] as int?,
  likes: row['likes'] as int?,
  hasMusic: row['has_music'] == 1 ? true : null,
);

// 鸿蒙查询首行媒体 ID 可能为空，长整数按十进制字符串过桥，避免后续行丢精度。
Map<String, Object?> trackRow(BackupTracking track) => _checked({
  'tracker_id': track.syncId,
  'library_id': track.libraryId.toString(),
  'media_id_int': track.mediaIdIntInFile,
  'tracking_url': track.trackingUrl,
  'title': track.title,
  'last_chapter_read': _real(track.lastChapterRead),
  'total_chapters': track.totalChapters,
  'score': _real(track.score),
  'status': track.status,
  'started_reading_date': track.startedReadingDate,
  'finished_reading_date': track.finishedReadingDate,
  'private': track.private ? 1 : 0,
  'media_id': track.mediaIdInFile?.toString(),
});

BackupTracking trackFromRow(Map<String, Object?> row) => BackupTracking(
  syncId: row['tracker_id'] as int,
  libraryId: int.parse(row['library_id'] as String),
  mediaIdInt: row['media_id_int'] as int?,
  trackingUrl: row['tracking_url'] as String,
  title: row['title'] as String,
  lastChapterRead: _real(row['last_chapter_read'] as num),
  totalChapters: row['total_chapters'] as int,
  score: _real(row['score'] as num),
  status: row['status'] as int,
  startedReadingDate: row['started_reading_date'] as int,
  finishedReadingDate: row['finished_reading_date'] as int,
  private: row['private'] == 1,
  mediaId: row['media_id'] == null
      ? null
      : int.parse(row['media_id'] as String),
);

String mangaSlots(int size) => List.filled(size, '?').join(',');

// 分类批量更新可能同时绑定两组 ID，保持在旧 SQLite 的 999 个参数以内。
Iterable<List<T>> mangaChunks<T>(Iterable<T> values) sync* {
  var chunk = <T>[];
  for (final value in values) {
    chunk.add(value);
    if (chunk.length == 200) {
      yield chunk;
      chunk = [];
    }
  }
  if (chunk.isNotEmpty) yield chunk;
}
