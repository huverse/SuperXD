// 依 Mihon e4329370 (Apache-2.0) 的书架语义独立实现。
// 筛选、排序和分页仅用漫画及已维护的按书摘要，不访问章节和历史明细。
import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_query.dart';
import 'package:superxd/domain/manga_settings_models.dart';
import 'package:superxd/domain/manga_text_normalize.dart';
import 'package:superxd/local/manga_rows.dart';

const _sourceName = "COALESCE(NULLIF(s.name,''),m.source_id)";
const _updated = 'COALESCE(NULLIF(m.last_updated,0),a.chapter_fetched_at)';

Future<List<MangaLibraryEntry>> queryMangaLibrary(
  DatabaseExecutor db,
  String baseDirectory, {
  MangaLibraryPreferences preferences = const MangaLibraryPreferences(),
  MangaCatalogFilter catalog = const MangaCatalogFilter(),
  String query = '',
  bool favorite = true,
  bool downloadedOnly = false,
  MihonSourceId? sourceId,
  int? categoryId,
  int offset = 0,
  int limit = 100,
}) async {
  final args = <Object?>[];
  final where = [favorite ? 'm.favorite=1' : 'm.favorite=0'];
  if (sourceId != null) {
    where.add('m.source_id=?');
    args.add(sourceId.decimal);
  }
  if (categoryId == 0) {
    where.add("a.categories_csv='0'");
  } else if (categoryId != null) {
    where.add('m.id IN (SELECT manga_id FROM manga_category WHERE category_id=?)');
    args.add(categoryId);
  }

  void filter(MangaFilter state, String condition) {
    if (state == MangaFilter.include) where.add(condition);
    if (state == MangaFilter.exclude) where.add('NOT ($condition)');
  }

  filter(preferences.unread, 'a.unread_count>0');
  filter(preferences.started, 'a.read_count>0');
  filter(
    downloadedOnly || preferences.downloadedOnly ? MangaFilter.include : preferences.downloaded,
    "(m.source_id='0' OR EXISTS (SELECT 1 FROM offline_chapter o WHERE o.manga_id=m.id))",
  );
  filter(preferences.bookmarked, 'a.bookmark_count>0');
  filter(preferences.completed, 'm.status=${MangaStatus.completed.index}');

  // 目录条件独立于检索表达式。标签按字面值匹配，与整个 OR 表达式取交集后再分页。
  if (catalog.status case final status?) {
    where.add('m.status=?');
    args.add(status.index);
  }
  for (final tag in catalog.tags) {
    where.add("instr(${mangaSearchColumn('m.search_genre')},?)>0");
    args.add(normalizeMangaSearchText(tag));
  }

  final parsed = MangaQuery.parse(query);
  if (parsed.groups.isNotEmpty) {
    final groups = parsed.groups.map((terms) => terms.map((term) => _condition(term, args)).join(' AND '));
    where.add("(${groups.join(' OR ')})");
  }

  final order = _sort(preferences, args);
  final rows = await db.rawQuery(
    '''
    SELECT m.id,m.title,m.source_id,m.remote_url,m.author,m.artist,m.alt_titles,
      m.genre,m.notes,m.status,m.cover_path,m.custom_cover_path,m.favorite_at,
      $_sourceName AS source_name,$_updated AS updated,
      COALESCE(NULLIF(TRIM(m.language),''),s.language) AS language,
      a.categories_csv,a.total_count,a.read_count,a.unread_count,a.bookmark_count,
      (SELECT COUNT(*) FROM offline_chapter o WHERE o.manga_id=m.id) AS offline_count,
      a.latest_upload,a.chapter_fetched_at,a.last_read,a.tracker_mean
    FROM manga m
    JOIN manga_library_summary a ON a.manga_id=m.id
    LEFT JOIN source s ON s.id=m.source_id
    WHERE ${where.join(' AND ')}
    ORDER BY $order LIMIT ? OFFSET ?''',
    [...args, limit, offset],
  );
  final covers = _CoverDirectory(baseDirectory);
  return Future.wait(
    rows.map((row) async {
      final ids = row['categories_csv'] as String;
      return MangaLibraryEntry(
        id: row['id'] as int,
        title: row['title'] as String,
        source: MihonSourceId.parse(row['source_id'] as String),
        url: row['remote_url'] as String,
        sourceName: row['source_name'] as String,
        language: row['language'] as String?,
        author: row['author'] as String?,
        artist: row['artist'] as String?,
        genre: mangaRowStrings(row['genre']),
        altTitles: mangaRowStrings(row['alt_titles']),
        notes: row['notes'] as String,
        status: row['status'] as int,
        coverPath: await covers.read(row),
        categoryIds: ids == '0' ? const {} : ids.split(',').map(int.parse).toSet(),
        totalCount: row['total_count'] as int,
        readCount: row['read_count'] as int,
        unreadCount: row['unread_count'] as int,
        offlineCount: row['offline_count'] as int,
        bookmarkCount: row['bookmark_count'] as int,
        latestUpload: row['latest_upload'] as int,
        chapterFetchedAt: row['chapter_fetched_at'] as int,
        lastRead: row['last_read'] as int,
        favoriteAt: row['favorite_at'] as int? ?? 0,
        lastUpdated: row['updated'] as int,
        trackerMean: (row['tracker_mean'] as num).toDouble(),
      );
    }),
  );
}

// 字段和比较符来自领域解析器的有限集合。instr 按原文匹配，包括 % 和 _。
String _condition(MangaQueryTerm term, List<Object?> args) {
  String compare(String field) {
    args.add(term.number);
    return '$field ${term.comparator} ?';
  }

  String contains(String field) {
    args.add(term.text);
    return 'instr(${field.startsWith('m.search_') ? mangaSearchColumn(field) : field},?)>0';
  }

  const source = "COALESCE(NULLIF(s.search_name,''),lower($_sourceName))";
  final clause = switch (term.field) {
    MangaQueryField.any => [
      'm.search_title',
      'm.search_author',
      'm.search_artist',
      'm.search_genre',
      source,
      'm.search_notes',
    ].map(contains).join(' OR '),
    MangaQueryField.title => contains('m.search_title'),
    MangaQueryField.author => contains('m.search_author'),
    MangaQueryField.artist => contains('m.search_artist'),
    MangaQueryField.genre => contains('m.search_genre'),
    MangaQueryField.source => term.isLocalSource ? "m.source_id='0'" : contains(source),
    MangaQueryField.notes => contains('m.search_notes'),
    MangaQueryField.status => compare('m.status'),
    MangaQueryField.unread => compare('a.unread_count'),
    MangaQueryField.chapters => compare('a.total_count'),
    MangaQueryField.read => compare('a.read_count'),
    MangaQueryField.score => compare('a.tracker_mean'),
  };
  return term.negated ? 'NOT ($clause)' : '($clause)';
}

String _sort(MangaLibraryPreferences preferences, List<Object?> args) {
  // 同一种子每一页使用同一排列，避免 SQL 逐次随机造成漏项和重复。
  String shuffled() {
    final random = Random(preferences.randomSeed);
    args.add(random.nextInt(1 << 30) * 2 + 1);
    args.add(random.nextInt(1 << 31));
    return '((m.id * ? + ?) & 2147483647)';
  }

  const title = 'm.title COLLATE NOCASE';
  final direction = preferences.descending ? 'DESC' : 'ASC';
  final field = switch (preferences.sort) {
    MangaSort.alphabetical => title,
    MangaSort.lastRead => 'a.last_read',
    MangaSort.lastUpdated => _updated,
    MangaSort.unreadCount => '(a.unread_count=0),a.unread_count',
    MangaSort.totalChapters => 'a.total_count',
    MangaSort.latestChapter => 'a.latest_upload',
    MangaSort.chapterFetchDate => 'a.chapter_fetched_at',
    MangaSort.dateAdded => 'm.favorite_at',
    MangaSort.trackerMean => 'a.tracker_mean',
    MangaSort.random => shuffled(),
  };
  if (field == title) return '$title $direction,m.id $direction';
  return '$field $direction,$title,m.id';
}

Future<String?> mangaCoverPath(String baseDirectory, Map<String, Object?> row) =>
    _CoverDirectory(baseDirectory).read(row);

final class _CoverDirectory {
  _CoverDirectory(String baseDirectory) : root = p.absolute(baseDirectory);

  static final _name = RegExp(r'^covers/[a-f0-9]{64}\.[a-z0-9]{3,4}$');
  final String root;
  late final Future<bool> _safe = _checkDirectory();

  Future<bool> _checkDirectory() async {
    for (final dir in [root, p.join(root, 'covers')]) {
      if (await FileSystemEntity.type(dir, followLinks: false) != FileSystemEntityType.directory) {
        return false;
      }
    }
    return true;
  }

  Future<String?> read(Map<String, Object?> row) async {
    final name = row['custom_cover_path'] ?? row['cover_path'];
    if (name is! String || !_name.hasMatch(name) || !await _safe) return null;
    final path = p.join(root, name);
    final type = await FileSystemEntity.type(path, followLinks: false);
    return type == FileSystemEntityType.file ? path : null;
  }
}
