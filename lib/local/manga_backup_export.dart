// 依 Mihon e4329370 (Apache-2.0) 的备份语义独立实现。
// 工作区持有排他锁。只投影交换字段，设备路径、页清单和隔离区不参与导出。
import 'package:sqflite/sqflite.dart';

import 'package:superxd/domain/manga_backup.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/local/manga_rows.dart';

typedef _Row = Map<String, Object?>;

const _limits = BackupLimits();

void _check(bool valid) {
  if (!valid) throw const FormatException('漫画备份超出限额');
}

Future<Backup> exportMetadata(DatabaseExecutor db, MangaExportOptions options, {void Function()? checkActive}) async {
  final categories = <BackupCategory>[];
  final sources = <BackupSource>[];
  var remaining = _limits.maxMetadataBytes;
  if (options.categories) {
    // 每条分类至少占用顶层标签、名称、顺位、编号与标志五个字段。
    final max = _limits.maxMetadataFields ~/ 5;
    checkActive?.call();
    final rows = await db.query('category', where: 'id > 0', orderBy: 'sort_order,id', limit: max + 1);
    _check(rows.length <= max);
    for (final row in rows) {
      final name = row['name'] as String;
      remaining -= name.length;
      _check(remaining >= 0);
      categories.add(
        BackupCategory(id: row['id'] as int, name: name, order: row['sort_order'] as int, flags: row['flags'] as int),
      );
    }
  }

  checkActive?.call();
  final rows = await db.rawQuery(
    '''
    SELECT used.source_id, CASE WHEN r.source_id IS NULL AND p.source_id IS NULL THEN s.name ELSE '' END AS name,
           CASE WHEN p.source_id IS NULL THEN s.language ELSE '' END AS language FROM (
      SELECT DISTINCT source_id FROM manga
      ${options.includeNonFavorites ? '' : 'WHERE favorite=1'}
      ORDER BY source_id LIMIT ?
    ) used LEFT JOIN source s ON s.id=used.source_id
    LEFT JOIN remote_source r ON r.source_id=used.source_id
    LEFT JOIN manga_plugin_source p ON p.source_id=used.source_id
    ''',
    [_limits.maxDistinctIds + 1],
  );
  _check(rows.length <= _limits.maxDistinctIds);
  for (final row in rows) {
    final name = row['name'] as String? ?? '';
    final language = row['language'] as String? ?? '';
    remaining -= name.length + language.length;
    _check(remaining >= 0);
    sources.add(
      BackupSource(sourceId: MihonSourceId.parse(row['source_id'] as String), name: name, language: language),
    );
  }
  return Backup(backupSources: sources, backupCategories: categories);
}

// 每张关联表独立按 (manga_id, 次键) 索引向前读。跨书复用同一批，
// 不对每本书单独发查询，也不把整批书的全部章节同时装进内存。
final class _RelatedRows {
  _RelatedRows(this.db, MangaExportOptions options, String columns, String from, String key)
    : _sql =
          '''
        SELECT r.manga_id,r.$key${columns.isEmpty ? '' : ',$columns'} FROM $from
        WHERE (r.manga_id,r.$key) > (?,?)
        ${options.includeNonFavorites ? '' : 'AND EXISTS (SELECT 1 FROM manga m WHERE m.id=r.manga_id AND m.favorite=1)'}
        ORDER BY r.manga_id,r.$key LIMIT ?
      ''',
      _key = key;

  static const _size = 128;
  final DatabaseExecutor db;
  final String _sql;
  final String _key;
  List<_Row> _page = const [];
  int _offset = 0;
  bool _lastPage = false;

  Future<void> take(int id, void Function()? checkActive, void Function(_Row) consume) async {
    while (true) {
      if (_offset == _page.length) {
        if (_lastPage) return;
        checkActive?.call();
        final last = _page.lastOrNull;
        _page = await db.rawQuery(_sql, [last?['manga_id'] ?? 0, last?[_key] ?? 0, _size]);
        _lastPage = _page.length < _size;
        _offset = 0;
        if (_page.isEmpty) return;
      }
      final row = _page[_offset];
      final owner = row['manga_id'] as int;
      if (owner > id) return;
      if (owner == id) consume(row);
      _offset++;
    }
  }
}

Stream<BackupManga> exportManga(
  DatabaseExecutor db,
  MangaExportOptions options, {
  void Function()? checkActive,
}) async* {
  final exclusions = _RelatedRows(db, options, '', 'excluded_scanlator r', 'scanlator');
  final categories = options.categories
      ? _RelatedRows(
          db,
          options,
          'c.sort_order',
          'manga_category r JOIN category c ON c.id=r.category_id',
          'category_id',
        )
      : null;
  final tracks = options.tracking
      ? _RelatedRows(
          db,
          options,
          '''
        r.library_id,r.media_id_int,r.tracking_url,r.title,r.last_chapter_read,
        r.total_chapters,r.score,r.status,r.started_reading_date,r.finished_reading_date,
        r.private,r.media_id
      ''',
          'manga_track r',
          'tracker_id',
        )
      : null;
  final chapters = options.chapters || options.history
      ? _RelatedRows(
          db,
          options,
          [
            if (options.chapters)
              '''
            r.name,r.scanlator,r.is_read,r.bookmark,r.last_page_read,r.date_fetch,r.date_upload,
            r.chapter_number,r.source_order,r.memo,r.volume,r.number,r.scanlators,r.language,
            r.content_access,${options.notes ? 'r.note' : 'NULL AS note'},r.unlock_at,r.thumbnail_url,
            r.thumbnail_aspect_ratio,r.views,r.likes,r.has_music''',
            if (options.history) 'h.read_at,h.read_duration',
          ].join(','),
          options.history
              ? 'chapter r ${options.chapters ? 'LEFT JOIN' : 'JOIN'} history h ON h.chapter_id=r.id'
              : 'chapter r',
          'remote_url',
        )
      : null;

  const size = 32;
  var after = 0;
  while (true) {
    checkActive?.call();
    // 强制按主键推进，避免 SQLite 为每批重复按书架标题索引取数后重排。
    final books = await db.rawQuery(
      '''
      SELECT id,source_id,remote_url,title,artist,author,description,genre,status,thumbnail_url,
        favorite_at,viewer,favorite,chapter_flags,viewer_flags,update_strategy,favorite_modified_at,
        ${options.notes ? 'notes' : 'NULL AS notes'},initialized,memo,next_update,alt_titles,banner,
        language,content_rating,score,reading_mode,votes,original_language,external_links,trackers,
        views,likes,followers,extra_info
      FROM manga NOT INDEXED WHERE id>? ${options.includeNonFavorites ? '' : 'AND favorite=1'}
      ORDER BY id LIMIT ?
    ''',
      [after, size],
    );
    for (final book in books) {
      after = book['id'] as int;
      final groups = <String>[];
      final orders = <int>[];
      final tracking = <BackupTracking>[];
      final entries = <BackupChapter>[];
      final history = <BackupHistory>[];
      // 存储侧先按必需字段和最小字节数限流。精确的编码预算由 M0 编解码器检查。
      var fields = _limits.maxFieldsPerEntry;
      var bytes = _limits.maxEntryBytes;
      void count(int requiredFields, int minimumBytes) {
        fields -= requiredFields;
        bytes -= minimumBytes;
        _check(fields >= 0 && bytes >= 0);
      }

      await exclusions.take(after, checkActive, (row) {
        final name = row['scanlator'] as String;
        count(1, name.length);
        groups.add(name);
      });
      await categories?.take(after, checkActive, (row) {
        count(1, 0);
        orders.add(row['sort_order'] as int);
      });
      await tracks?.take(after, checkActive, (row) {
        final track = trackFromRow(row);
        count(3, track.trackingUrl.length + track.title.length);
        tracking.add(track);
      });
      await chapters?.take(after, checkActive, (row) {
        final url = row['remote_url'] as String;
        if (options.chapters) {
          final chapter = chapterFromRow(row);
          count(
            3 + chapter.scanlators.length,
            url.length +
                chapter.name.length +
                (chapter.volume?.length ?? 0) +
                (chapter.number?.length ?? 0) +
                (chapter.language?.length ?? 0) +
                (chapter.scanlator?.length ?? 0) +
                (chapter.memoInFile?.length ?? 0) +
                (chapter.note?.length ?? 0) +
                (chapter.thumbnailUrl?.length ?? 0) +
                chapter.scanlators.fold<int>(0, (n, name) => n + name.length),
          );
          entries.add(chapter);
        }
        if (row['read_at'] case final int readAt) {
          final duration = row['read_duration'] as int;
          count(duration == 0 ? 3 : 4, url.length);
          history.add(BackupHistory(url: url, lastRead: readAt, readDuration: duration == 0 ? null : duration));
        }
      });
      yield mangaFromRow(
        book,
        excludedScanlators: groups,
        categories: orders,
        tracking: tracking,
        chapters: entries,
        history: history,
      );
    }
    if (books.length < size) return;
  }
}
