// 依 Mihon e4329370 (Apache-2.0) 的书架语义独立实现。
// 筛选排序复用按书摘要，只有普通关键词检索和列表续读提示需要另查章节。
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

// 联合汉化只要有一个未被排除的组即保留。空名单用单个空串关联。
const mangaVisibleChapterSql = '''
  (NOT EXISTS (SELECT 1 FROM excluded_scanlator e WHERE e.manga_id = chapter.manga_id)
    OR EXISTS (
      SELECT 1 FROM chapter_scanlator cs WHERE cs.chapter_id=chapter.id AND
        NOT EXISTS (SELECT 1 FROM excluded_scanlator e
          WHERE e.manga_id=chapter.manga_id AND e.scanlator=cs.scanlator)
    ))''';

// 外部归档按需枚举，0 代表已扫描到文件。仅从备份恢复的占位章仍为 NULL。
const mangaLocalChapterSql = 'chapter.page_count>=0';
const mangaOfflineChapterSql = '''
  ((m.source_id='0' AND $mangaLocalChapterSql) OR
    EXISTS (SELECT 1 FROM offline_chapter o WHERE o.chapter_id=chapter.id))''';

final _chapterNumber = RegExp(r'^第?(\d+(?:\.\d+)?)[话章回]?$');

// 章号走既有复合索引。章名与本地原文件名按书取首个命中，远端 URL 不参与搜索。
String _chapterKeyword(String text, String input, List<Object?> args) {
  String exists(String condition) => '''
    EXISTS (SELECT 1 FROM chapter WHERE chapter.manga_id=m.id
      AND ($condition) AND $mangaVisibleChapterSql)''';
  final matches = <String>[];
  final number = double.tryParse(_chapterNumber.firstMatch(text)?[1] ?? '');
  if (number != null && number.isFinite) {
    args.add(number);
    matches.add(exists('chapter.chapter_number=?'));
  }
  // 章名与文件名原样入库，除折叠后的关键词外也保留用户输入的繁体字和片假名。
  final names = <String>[];
  for (final keyword in {text, input.trim().toLowerCase()}) {
    args.addAll([keyword, keyword]);
    names.add('''
      instr(lower(chapter.name),?)>0 OR (m.source_id='0' AND
        instr(lower(substr(chapter.remote_url,instr(chapter.remote_url,'/')+1)),?)>0)''');
  }
  matches.add(exists(names.join(' OR ')));
  return matches.join(' OR ');
}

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
  final offlineOnly = downloadedOnly || preferences.downloadedOnly;
  filter(
    offlineOnly ? MangaFilter.include : preferences.downloaded,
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
    final fields = groups.join(' OR ');
    // 字段、否定与组合表达式保留原有书目语义，普通关键词可包含空格。
    if (parsed.groups case [final terms] when terms.every((t) => t.field == MangaQueryField.any && !t.negated)) {
      final text = terms.map((t) => t.text).join(' ');
      where.add('($fields OR ${_chapterKeyword(text, query, args)})');
    } else {
      where.add('($fields)');
    }
  }

  final order = _sort(preferences, args);
  final list = preferences.view == MangaViewMode.list;
  final recent = list ? '''
    LEFT JOIN chapter ON chapter.id=a.recent_chapter_id AND chapter.manga_id=m.id
      AND chapter.is_read=0 AND chapter.content_access IN (0,1) AND $mangaVisibleChapterSql
      ${offlineOnly ? 'AND $mangaOfflineChapterSql' : ''}''' : '';
  final rows = await db.rawQuery(
    '''
    SELECT m.id,m.title,m.source_id,m.remote_url,m.author,m.artist,m.alt_titles,
      m.genre,m.notes,m.status,m.cover_path,m.custom_cover_path,m.favorite_at,
      $_sourceName AS source_name,$_updated AS updated,
      COALESCE(NULLIF(TRIM(m.language),''),s.language) AS language,
      ${list ? 'chapter.name AS recent_chapter_name,chapter.last_page_read,' : ''}
      a.categories_csv,a.total_count,a.read_count,a.unread_count,a.bookmark_count,
      (SELECT COUNT(*) FROM offline_chapter o WHERE o.manga_id=m.id) AS offline_count,
      a.latest_upload,a.chapter_fetched_at,a.last_read,a.tracker_mean
    FROM manga m
    JOIN manga_library_summary a ON a.manga_id=m.id
    LEFT JOIN source s ON s.id=m.source_id
    $recent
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
        recentChapterName: row['recent_chapter_name'] as String?,
        lastPageRead: row['last_page_read'] as int? ?? 0,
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
    for (final name in [row['custom_cover_path'], row['cover_path']]) {
      if (name is! String || !_name.hasMatch(name)) continue;
      if (!await _safe) return null;
      final path = p.join(root, name);
      if (await FileSystemEntity.type(path, followLinks: false) == FileSystemEntityType.file) return path;
    }
    return null;
  }
}
