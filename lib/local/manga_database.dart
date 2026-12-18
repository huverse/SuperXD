// 依 Mihon e4329370 (Apache-2.0) 的书库语义独立实现。
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/local/manga_library_query.dart';
import 'package:superxd/local/manga_rows.dart';

const _defaultCategoryName = '默认';
const _localSourceName = '本地';

const _schema = [
  '''CREATE TABLE source (
    id TEXT PRIMARY KEY NOT NULL,
    name TEXT NOT NULL, search_name TEXT,
    language TEXT NOT NULL DEFAULT ''
  )''',
  "INSERT INTO source(id, name) VALUES ('0','$_localSourceName')",
  '''CREATE TABLE category (
    id INTEGER PRIMARY KEY,
    name TEXT NOT NULL UNIQUE,
    sort_order INTEGER NOT NULL,
    flags INTEGER NOT NULL DEFAULT 0
  )''',
  "INSERT INTO category(id,name,sort_order) VALUES (0,'',0)",
  '''CREATE TRIGGER protect_default_update BEFORE UPDATE ON category
    WHEN OLD.id=0 OR NEW.id=0 OR NEW.name='' BEGIN SELECT RAISE(ABORT,'default category'); END''',
  '''CREATE TRIGGER protect_default_delete BEFORE DELETE ON category
    WHEN OLD.id=0 BEGIN SELECT RAISE(ABORT,'default category'); END''',
  '''CREATE TRIGGER protect_default_replace BEFORE INSERT ON category
    WHEN NEW.id=0 OR NEW.name='' BEGIN SELECT RAISE(ABORT,'default category'); END''',
  '''CREATE TABLE manga (
    id INTEGER PRIMARY KEY, source_id TEXT NOT NULL, remote_url TEXT NOT NULL,
    title TEXT NOT NULL DEFAULT '', artist TEXT, author TEXT, description TEXT,
    genre TEXT NOT NULL DEFAULT '[]', status INTEGER NOT NULL DEFAULT 0,
    thumbnail_url TEXT, favorite_at INTEGER, viewer INTEGER NOT NULL DEFAULT 0,
    favorite INTEGER NOT NULL DEFAULT 1, chapter_flags INTEGER NOT NULL DEFAULT 0,
    viewer_flags INTEGER, update_strategy INTEGER NOT NULL DEFAULT 0,
    favorite_modified_at INTEGER, notes TEXT NOT NULL DEFAULT '',
    initialized INTEGER NOT NULL DEFAULT 0, memo BLOB, next_update INTEGER NOT NULL DEFAULT 0,
    alt_titles TEXT NOT NULL DEFAULT '[]', banner TEXT, language TEXT,
    content_rating INTEGER, score INTEGER, reading_mode INTEGER, votes INTEGER,
    original_language TEXT, external_links TEXT NOT NULL DEFAULT '[]',
    trackers TEXT NOT NULL DEFAULT '{}', views INTEGER, likes INTEGER, followers INTEGER,
    extra_info TEXT NOT NULL DEFAULT '[]', last_updated INTEGER NOT NULL DEFAULT 0,
    cover_path TEXT, custom_cover_path TEXT,
    search_title TEXT NOT NULL DEFAULT '', search_author TEXT NOT NULL DEFAULT '',
    search_artist TEXT NOT NULL DEFAULT '', search_genre TEXT NOT NULL DEFAULT '',
    search_notes TEXT NOT NULL DEFAULT '',
    UNIQUE(source_id, remote_url)
  )''',
  'CREATE INDEX manga_shelf ON manga(favorite, title COLLATE NOCASE, id)',
  '''CREATE TABLE manga_category (
    manga_id INTEGER NOT NULL, category_id INTEGER NOT NULL CHECK(category_id > 0),
    PRIMARY KEY(manga_id,category_id)
  )''',
  'CREATE INDEX category_members ON manga_category(category_id,manga_id)',
  '''CREATE TABLE chapter (
    id INTEGER PRIMARY KEY, manga_id INTEGER NOT NULL, remote_url TEXT NOT NULL,
    name TEXT NOT NULL, scanlator TEXT, is_read INTEGER NOT NULL DEFAULT 0,
    bookmark INTEGER NOT NULL DEFAULT 0, last_page_read INTEGER NOT NULL DEFAULT 0,
    date_fetch INTEGER NOT NULL DEFAULT 0, date_upload INTEGER NOT NULL DEFAULT 0,
    chapter_number REAL NOT NULL DEFAULT 0, source_order INTEGER NOT NULL DEFAULT 0,
    memo BLOB, volume TEXT, number TEXT, scanlators TEXT NOT NULL DEFAULT '[]',
    language TEXT, content_access INTEGER NOT NULL DEFAULT 0, note TEXT, unlock_at INTEGER,
    thumbnail_url TEXT, thumbnail_aspect_ratio REAL NOT NULL DEFAULT 1,
    views INTEGER, likes INTEGER, has_music INTEGER NOT NULL DEFAULT 0,
    page_count INTEGER, page_names TEXT NOT NULL DEFAULT '[]',
    UNIQUE(manga_id, remote_url)
  )''',
  'CREATE INDEX chapter_order ON chapter(manga_id,source_order,id)',
  'CREATE INDEX chapter_number_order ON chapter(manga_id,chapter_number,id)',
  'CREATE INDEX chapter_uploaded ON chapter(manga_id,date_upload,id)',
  'CREATE INDEX chapter_fetched ON chapter(manga_id,date_fetch,id)',
  '''CREATE TABLE chapter_scanlator (
    chapter_id INTEGER NOT NULL, scanlator TEXT NOT NULL,
    PRIMARY KEY(chapter_id,scanlator)
  )''',
  '''CREATE TABLE excluded_scanlator (
    manga_id INTEGER NOT NULL, scanlator TEXT NOT NULL,
    PRIMARY KEY(manga_id,scanlator)
  )''',
  '''CREATE TABLE history (
    chapter_id INTEGER PRIMARY KEY, read_at INTEGER NOT NULL DEFAULT 0,
    read_duration INTEGER NOT NULL DEFAULT 0
  )''',
  '''CREATE TABLE manga_track (
    manga_id INTEGER NOT NULL, tracker_id INTEGER NOT NULL, library_id TEXT NOT NULL,
    media_id_int INTEGER, tracking_url TEXT NOT NULL DEFAULT '', title TEXT NOT NULL DEFAULT '',
    last_chapter_read REAL NOT NULL DEFAULT 0, total_chapters INTEGER NOT NULL DEFAULT 0,
    score REAL NOT NULL DEFAULT 0, status INTEGER NOT NULL DEFAULT 0,
    started_reading_date INTEGER NOT NULL DEFAULT 0, finished_reading_date INTEGER NOT NULL DEFAULT 0,
    private INTEGER NOT NULL DEFAULT 0, media_id TEXT,
    PRIMARY KEY(manga_id,tracker_id)
  )''',
  '''CREATE TABLE manga_library_summary (
    manga_id INTEGER PRIMARY KEY,
    total_count INTEGER NOT NULL, read_count INTEGER NOT NULL, unread_count INTEGER NOT NULL,
    bookmark_count INTEGER NOT NULL, latest_upload INTEGER NOT NULL,
    chapter_fetched_at INTEGER NOT NULL, last_read INTEGER NOT NULL,
    categories_csv TEXT NOT NULL, tracker_mean REAL NOT NULL,
    recent_chapter_id INTEGER, recent_read_at INTEGER NOT NULL
  )''',
  'CREATE INDEX recent_by_book ON manga_library_summary(recent_read_at,recent_chapter_id)',
  '''CREATE TABLE backup_review_item (
    id INTEGER PRIMARY KEY, digest TEXT NOT NULL UNIQUE, kind TEXT NOT NULL,
    label TEXT NOT NULL, sensitive INTEGER NOT NULL DEFAULT 0
  )''',
  '''CREATE TABLE manga_pref (
    id INTEGER PRIMARY KEY CHECK(id=1), view_mode TEXT NOT NULL, sorting TEXT NOT NULL,
    descending INTEGER NOT NULL, unread TEXT NOT NULL, started TEXT NOT NULL,
    bookmarked TEXT NOT NULL, completed TEXT NOT NULL, random_seed INTEGER NOT NULL
  )''',
];

// 联合汉化只要有一个未被排除的组即保留。空名单用单个空串关联。
const _visible = '''
  (NOT EXISTS (SELECT 1 FROM excluded_scanlator e WHERE e.manga_id = chapter.manga_id)
    OR EXISTS (
      SELECT 1 FROM chapter_scanlator cs WHERE cs.chapter_id=chapter.id AND
        NOT EXISTS (SELECT 1 FROM excluded_scanlator e
          WHERE e.manga_id=chapter.manga_id AND e.scanlator=cs.scanlator)
    ))''';

const _categoriesCsv = '''
  COALESCE((SELECT group_concat(category_id) FROM (
    SELECT category_id FROM manga_category WHERE manga_id=? ORDER BY category_id
  )), '0')''';

// 书架最近阅读只计可见章，历史页则按书取全部章节最近一次，时间相同取较大章节 ID。
// Mihon get10PointScore 将 AniList、MangaBaka 的百分制与 Kitsu 的二十分制换算为十分制。
const _summarySql =
    '''
  INSERT OR REPLACE INTO manga_library_summary(
    manga_id, total_count, read_count, unread_count, bookmark_count,
    latest_upload, chapter_fetched_at, last_read, categories_csv, tracker_mean,
    recent_chapter_id, recent_read_at
  )
  SELECT ?, COUNT(*), COALESCE(SUM(is_read),0), COUNT(*)-COALESCE(SUM(is_read),0),
    COALESCE(SUM(bookmark),0), COALESCE(MAX(date_upload),0),
    COALESCE(MAX(date_fetch),0), COALESCE(MAX(h.read_at),0), $_categoriesCsv,
    COALESCE((SELECT AVG(CASE WHEN tracker_id IN (2,11) THEN score / 10.0
      WHEN tracker_id=3 THEN score / 2.0 ELSE score END) FROM manga_track WHERE manga_id=? AND score>0),0),
    (SELECT chapter_id FROM chapter c CROSS JOIN history ON chapter_id=c.id
      WHERE c.manga_id=? AND read_at>0 ORDER BY read_at DESC, chapter_id DESC LIMIT 1),
    COALESCE((SELECT MAX(read_at) FROM chapter c CROSS JOIN history ON chapter_id=c.id
      WHERE c.manga_id=?),0)
  FROM chapter LEFT JOIN history h ON h.chapter_id=chapter.id
  WHERE chapter.manga_id=? AND $_visible''';

final class MangaDatabase {
  MangaDatabase(this.dbPath, {String? baseDirectory})
    : baseDirectory = baseDirectory ?? p.dirname(dbPath);

  final String dbPath;
  final String baseDirectory;
  Database? _database;
  Database get raw => _database ?? (throw StateError('漫画库尚未打开'));

  bool get _useWal =>
      !campusIsOhos &&
      dbPath != inMemoryDatabasePath &&
      !dbPath.startsWith(':memory:');

  Future<void> open({bool mustExist = false}) async {
    // 影子库与替换后的主库不能自动补建，否则丢失的文件会被误认成有效空库。
    if (mustExist &&
        (!await File(dbPath).exists() || await File(dbPath).length() == 0)) {
      throw StateError('漫画库文件缺失');
    }
    _database ??= await databaseFactory.openDatabase(
      dbPath,
      options: OpenDatabaseOptions(
        version: 1,
        rollbackActiveTransactionOnOpen: true,
        onConfigure: (database) async {
          await database.execute('PRAGMA foreign_keys = ON');
          if (_useWal) {
            await database.rawQuery('PRAGMA journal_mode = WAL');
            await database.execute('PRAGMA synchronous = NORMAL');
          }
        },
        onCreate: (database, version) async {
          if (mustExist) throw StateError('漫画库未初始化');
          final batch = database.batch();
          for (final sql in _schema) {
            batch.execute(sql);
          }
          await batch.commit(noResult: true);
        },
      ),
    );
  }

  Future<void> close() async {
    await _database?.close();
    _database = null;
  }

  Future<void> checkpoint() async {
    if (!_useWal) return;
    final result = await raw.rawQuery('PRAGMA wal_checkpoint(TRUNCATE)');
    if (result.single.values.first != 0) throw StateError('漫画库仍被占用');
  }

  static Future<void> recompute(DatabaseExecutor tx, int mangaId) =>
      tx.execute(_summarySql, List.filled(6, mangaId));

  // 调用方已按书去重，跨端分批发送，全部仍在同一写事务。
  static Future<void> recomputeAll(
    DatabaseExecutor tx,
    Iterable<int> ids,
  ) async {
    for (final page in mangaChunks(ids)) {
      final batch = tx.batch();
      for (final id in page) {
        batch.execute(_summarySql, List.filled(6, id));
      }
      await batch.commit(noResult: true);
    }
  }

  Future<MangaLibraryPreferences> preferences() async {
    final rows = await raw.query('manga_pref', where: 'id=1');
    if (rows.isEmpty) return const MangaLibraryPreferences();
    final row = rows.single;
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

  Future<void> savePreferences(MangaLibraryPreferences preferences) async {
    await raw.insert('manga_pref', {
      'id': 1,
      'view_mode': preferences.view.name,
      'sorting': preferences.sort.name,
      'descending': preferences.descending ? 1 : 0,
      'unread': preferences.unread.name,
      'started': preferences.started.name,
      'bookmarked': preferences.bookmarked.name,
      'completed': preferences.completed.name,
      'random_seed': preferences.randomSeed,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<List<MangaLibraryEntry>> library({
    MangaLibraryPreferences preferences = const MangaLibraryPreferences(),
    String query = '',
    bool favorite = true,
    int? categoryId,
    int offset = 0,
    int limit = 100,
  }) async {
    _checkPage(offset, limit);
    return queryMangaLibrary(
      raw,
      baseDirectory,
      preferences: preferences,
      query: query,
      favorite: favorite,
      categoryId: categoryId,
      offset: offset,
      limit: limit,
    );
  }

  Future<MangaRecord?> manga(int mangaId) async {
    final rows = await raw.rawQuery(
      '''
      SELECT m.*, COALESCE(NULLIF(s.name,''),m.source_id) AS source_name
      FROM manga m LEFT JOIN source s ON m.source_id=s.id WHERE m.id=?''',
      [mangaId],
    );
    if (rows.isEmpty) return null;
    final row = rows.single;
    final args = [mangaId];
    final groups = await raw.rawQuery('''
      SELECT DISTINCT cs.scanlator FROM chapter c JOIN chapter_scanlator cs ON cs.chapter_id=c.id
      WHERE c.manga_id=? ORDER BY cs.scanlator''', args);
    final excluded = await raw.query(
      'excluded_scanlator',
      where: 'manga_id=?',
      whereArgs: args,
      orderBy: 'scanlator',
    );
    final categories = await raw.query(
      'manga_category',
      where: 'manga_id=?',
      whereArgs: args,
    );
    final tracks = await raw.query(
      'manga_track',
      where: 'manga_id=?',
      whereArgs: args,
      orderBy: 'tracker_id',
    );
    return MangaRecord(
      id: mangaId,
      data: mangaFromRow(
        row,
        excludedScanlators: excluded.map((r) => r['scanlator'] as String),
      ),
      sourceName: row['source_name'] as String,
      coverPath: await mangaCoverPath(baseDirectory, row),
      customCover: row['custom_cover_path'] != null,
      categoryIds: {for (final r in categories) r['category_id'] as int},
      scanlators: {for (final r in groups) r['scanlator'] as String},
      tracks: [
        for (final r in tracks)
          MangaTrackRecord(mangaId: mangaId, data: trackFromRow(r)),
      ],
    );
  }

  Future<List<MangaChapterRecord>> chapters(
    int mangaId, {
    MangaChapterFilter filter = const MangaChapterFilter(),
    int offset = 0,
    int limit = 100,
  }) async {
    _checkPage(offset, limit);
    final where = [
      'manga_id=?',
      _visible,
      if (filter.unread != MangaFilter.any)
        filter.unread == MangaFilter.include ? 'is_read=0' : 'is_read=1',
      if (filter.bookmarked != MangaFilter.any)
        filter.bookmarked == MangaFilter.include ? 'bookmark=1' : 'bookmark=0',
    ];
    final sort = switch (filter.sort) {
      MangaChapterSort.sourceOrder => 'source_order',
      MangaChapterSort.number => 'chapter_number',
      MangaChapterSort.uploadDate => 'date_upload',
      MangaChapterSort.fetchDate => 'date_fetch',
    };
    final direction = filter.descending ? 'DESC' : 'ASC';
    final rows = await raw.query(
      'chapter',
      where: where.join(' AND '),
      whereArgs: [mangaId],
      orderBy: '$sort $direction, id $direction',
      limit: limit,
      offset: offset,
    );
    return [
      for (final row in rows)
        MangaChapterRecord(
          id: row['id'] as int,
          mangaId: mangaId,
          data: chapterFromRow(row),
          pageCount: row['page_count'] as int?,
          pageNames: mangaRowStrings(row['page_names']),
        ),
    ];
  }

  Future<void> setFavorite(Set<int> mangaIds, bool favorite) =>
      raw.transaction((tx) async {
        final now = DateTime.now().toUtc().millisecondsSinceEpoch;
        for (final ids in mangaChunks(mangaIds)) {
          await _requireIds(tx, 'manga', ids);
          await tx.update(
            'manga',
            {
              'favorite': favorite ? 1 : 0,
              'favorite_at': favorite ? now : null,
              'favorite_modified_at': now ~/ 1000,
            },
            where: 'id IN (${mangaSlots(ids.length)}) AND favorite<>?',
            whereArgs: [...ids, favorite ? 1 : 0],
          );
        }
      });

  Future<void> setNotes(int mangaId, String notes) => raw.transaction((
    tx,
  ) async {
    final rows = await tx.query('manga', where: 'id=?', whereArgs: [mangaId]);
    if (rows.isEmpty) throw StateError('漫画不存在');
    final update = {'notes': notes, 'search_notes': notes.toLowerCase()};
    checkMangaRow({...rows.single, ...update}, book: true);
    await tx.update('manga', update, where: 'id=?', whereArgs: [mangaId]);
  });

  Future<void> setExcludedScanlators(int mangaId, Set<String> scanlators) =>
      raw.transaction((tx) async {
        await _requireIds(tx, 'manga', [mangaId]);
        await tx.delete(
          'excluded_scanlator',
          where: 'manga_id=?',
          whereArgs: [mangaId],
        );
        for (final names in mangaChunks(scanlators)) {
          final batch = tx.batch();
          for (final name in names) {
            checkMangaRow({'scanlator': name});
            batch.insert('excluded_scanlator', {
              'manga_id': mangaId,
              'scanlator': name,
            });
          }
          await batch.commit(noResult: true);
        }
        await recompute(tx, mangaId);
      });

  Future<Map<String, Object?>> _chapter(
    DatabaseExecutor tx,
    int chapterId,
  ) async {
    final rows = await tx.query(
      'chapter',
      columns: ['manga_id', 'chapter_number', 'source_order'],
      where: 'id=?',
      whereArgs: [chapterId],
    );
    if (rows.isEmpty) throw StateError('章节不存在');
    return rows.single;
  }

  Future<void> setChapter(int chapterId, {bool? read, bool? bookmark}) async {
    if (read == null && bookmark == null) return;
    await raw.transaction((tx) async {
      final chapter = await _chapter(tx, chapterId);
      await tx.update(
        'chapter',
        {
          if (read != null) 'is_read': read ? 1 : 0,
          if (read == false) 'last_page_read': 0,
          if (bookmark != null) 'bookmark': bookmark ? 1 : 0,
        },
        where: 'id=?',
        whereArgs: [chapterId],
      );
      await recompute(tx, chapter['manga_id'] as int);
    });
  }

  Future<void> markPreviousRead(int chapterId) => raw.transaction((tx) async {
    final chapter = await _chapter(tx, chapterId);
    final mangaId = chapter['manga_id'] as int;
    final number = chapter['chapter_number'] as num;
    final order = chapter['source_order'] as int;
    // 话号不明确或相同，按图源从新到旧的次序判断。
    await tx.rawUpdate(
      '''
      UPDATE chapter SET is_read=1
      WHERE manga_id=? AND is_read=0 AND $_visible AND
        CASE WHEN ? > 0 AND chapter_number > 0 AND chapter_number <> ?
             THEN chapter_number < ? ELSE source_order > ? END''',
      [mangaId, number, number, number, order],
    );
    await recompute(tx, mangaId);
  });

  Future<void> markAllRead(Set<int> mangaIds, bool read) =>
      raw.transaction((tx) async {
        for (final ids in mangaChunks(mangaIds)) {
          await _requireIds(tx, 'manga', ids);
          await tx.update(
            'chapter',
            {'is_read': read ? 1 : 0, if (!read) 'last_page_read': 0},
            where: 'manga_id IN (${mangaSlots(ids.length)}) AND $_visible',
            whereArgs: ids,
          );
          await recomputeAll(tx, ids);
        }
      });

  Future<List<MangaCategory>> categories() async {
    final rows = await raw.query('category', orderBy: 'sort_order, id');
    return [
      for (final row in rows)
        MangaCategory(
          id: row['id'] as int,
          name: row['id'] == 0 ? _defaultCategoryName : row['name'] as String,
          order: row['sort_order'] as int,
          flags: row['flags'] as int,
        ),
    ];
  }

  Future<int> createCategory(String name) async {
    final clean = _categoryName(name);
    return raw.rawInsert(
      '''
      INSERT INTO category(name,sort_order)
      SELECT ?, MAX(sort_order)+1 FROM category''',
      [clean],
    );
  }

  Future<void> renameCategory(int id, String name) async {
    _requireUserCategory(id);
    final changed = await raw.update(
      'category',
      {'name': _categoryName(name)},
      where: 'id=?',
      whereArgs: [id],
    );
    if (changed != 1) throw StateError('分类不存在');
  }

  Future<void> moveCategory(int id, int delta) async {
    _requireUserCategory(id);
    if (delta != -1 && delta != 1) throw ArgumentError.value(delta);
    await raw.transaction((tx) async {
      final sign = delta > 0 ? '>' : '<';
      final direction = delta > 0 ? 'ASC' : 'DESC';
      final rows = await tx.rawQuery(
        '''
        SELECT a.sort_order AS old_order, b.id, b.sort_order
        FROM category a JOIN category b ON b.sort_order $sign a.sort_order
        WHERE a.id=? AND b.id>0 ORDER BY b.sort_order $direction LIMIT 1''',
        [id],
      );
      if (rows.isEmpty) return;
      final target = rows.single;
      await tx.rawUpdate(
        '''
        UPDATE category SET sort_order=CASE WHEN id=? THEN ? ELSE ? END
        WHERE id IN (?,?)''',
        [id, target['sort_order'], target['old_order'], id, target['id']],
      );
    });
  }

  Future<void> deleteCategory(int id) async {
    _requireUserCategory(id);
    await raw.transaction((tx) async {
      final deleted = await tx.delete(
        'category',
        where: 'id=?',
        whereArgs: [id],
      );
      if (deleted != 1) throw StateError('分类不存在');
      // 删除关联前仅更新命中书籍的摘要，不重扫章节。
      await tx.execute(
        '''
        UPDATE manga_library_summary SET categories_csv=COALESCE((
          SELECT group_concat(category_id) FROM manga_category mc
          WHERE mc.manga_id=manga_library_summary.manga_id AND category_id<>?
        ), '0')
        WHERE manga_id IN (SELECT manga_id FROM manga_category WHERE category_id=?)''',
        [id, id],
      );
      await tx.delete(
        'manga_category',
        where: 'category_id=?',
        whereArgs: [id],
      );
    });
  }

  Future<void> assignCategories(
    Set<int> mangaIds, {
    Set<int> add = const {},
    Set<int> remove = const {},
  }) async {
    if (mangaIds.isEmpty || (add.isEmpty && remove.isEmpty)) return;
    if (add.any(remove.contains)) throw ArgumentError('分类操作冲突');
    final changed = {...add, ...remove};
    for (final id in changed) {
      _requireUserCategory(id);
    }
    await raw.transaction((tx) async {
      for (final ids in mangaChunks(changed)) {
        await _requireIds(tx, 'category', ids);
      }
      for (final books in mangaChunks(mangaIds)) {
        await _requireIds(tx, 'manga', books);
        final slots = mangaSlots(books.length);
        for (final ids in mangaChunks(remove)) {
          await tx.delete(
            'manga_category',
            where:
                'manga_id IN ($slots) AND category_id IN (${mangaSlots(ids.length)})',
            whereArgs: [...books, ...ids],
          );
        }
        for (final ids in mangaChunks(add)) {
          await tx.execute(
            '''
            INSERT OR IGNORE INTO manga_category(manga_id,category_id)
            SELECT m.id,c.id FROM manga m CROSS JOIN category c
            WHERE m.id IN ($slots) AND c.id IN (${mangaSlots(ids.length)})''',
            [...books, ...ids],
          );
        }
        await tx.execute('''
          UPDATE manga_library_summary SET categories_csv=COALESCE((
            SELECT group_concat(category_id) FROM manga_category mc
            WHERE mc.manga_id=manga_library_summary.manga_id
          ), '0') WHERE manga_id IN ($slots)''', books);
      }
    });
  }

  Future<List<MangaHistoryRecord>> history({
    String query = '',
    int offset = 0,
    int limit = 100,
  }) async {
    _checkPage(offset, limit);
    final search = query.trim().toLowerCase();
    final rows = await raw.rawQuery(
      '''
      SELECT h.chapter_id, c.manga_id, m.title, c.name, h.read_at, h.read_duration,
             m.custom_cover_path, m.cover_path
      FROM manga_library_summary s
      JOIN chapter c ON c.id=s.recent_chapter_id
      JOIN manga m ON s.manga_id=m.id
      JOIN history h ON h.chapter_id=s.recent_chapter_id
      WHERE s.recent_read_at>0
      ${search.isEmpty ? '' : 'AND (instr(m.search_title,?)>0 OR instr(lower(c.name),?)>0)'}
      ORDER BY s.recent_read_at DESC,s.recent_chapter_id DESC LIMIT ? OFFSET ?''',
      [
        if (search.isNotEmpty) ...[search, search],
        limit,
        offset,
      ],
    );
    return Future.wait([for (final row in rows) _historyRecord(row)]);
  }

  Future<MangaHistoryRecord> _historyRecord(Map<String, Object?> row) async =>
      MangaHistoryRecord(
        chapterId: row['chapter_id'] as int,
        mangaId: row['manga_id'] as int,
        title: row['title'] as String,
        chapterName: row['name'] as String,
        // 预留时区换算边界，备份原始时刻不改写。
        readAt: (row['read_at'] as int).clamp(0, 8639999913600000),
        readDuration: row['read_duration'] as int,
        coverPath: await mangaCoverPath(baseDirectory, row),
      );

  Future<void> resetHistory({int? chapterId, int? mangaId}) async {
    if ((chapterId == null) == (mangaId == null)) {
      throw ArgumentError('请选择一章或一本漫画');
    }
    await raw.transaction((tx) async {
      final book =
          mangaId ?? (await _chapter(tx, chapterId!))['manga_id'] as int;
      if (chapterId != null) {
        await tx.update(
          'history',
          {'read_at': 0},
          where: 'chapter_id=?',
          whereArgs: [chapterId],
        );
      } else {
        await _requireIds(tx, 'manga', [book]);
        await tx.execute(
          '''
          UPDATE history SET read_at=0 WHERE chapter_id IN (
            SELECT id FROM chapter WHERE manga_id=?
          )''',
          [book],
        );
      }
      await recompute(tx, book);
    });
  }

  Future<void> clearHistory() => raw.transaction((tx) async {
    await tx.delete('history');
    await tx.execute('''
      UPDATE manga_library_summary SET last_read=0, recent_chapter_id=NULL, recent_read_at=0
      WHERE recent_read_at>0''');
  });

  Future<List<MangaBackupReviewItem>> reviewItems({
    int offset = 0,
    int limit = 100,
  }) async {
    _checkPage(offset, limit);
    final rows = await raw.query(
      'backup_review_item',
      orderBy: 'id',
      limit: limit,
      offset: offset,
    );
    return [
      for (final row in rows)
        MangaBackupReviewItem(
          id: row['id'] as int,
          kind: MangaReviewKind.values.byName(row['kind'] as String),
          label: row['label'] as String,
          sensitive: row['sensitive'] == 1,
        ),
    ];
  }

  Future<void> clearReviewItems({int? id}) async {
    await raw.delete(
      'backup_review_item',
      where: id == null ? null : 'id=?',
      whereArgs: id == null ? null : [id],
    );
  }
}

void _checkPage(int offset, int limit) {
  RangeError.checkNotNegative(offset, 'offset');
  RangeError.checkValueInInterval(limit, 1, 500, 'limit');
}

String _categoryName(String value) {
  final name = value.trim();
  if (name.isEmpty) throw ArgumentError('分类名无效');
  checkMangaName(name);
  return name;
}

void _requireUserCategory(int id) {
  if (id <= 0) throw ArgumentError('默认分类不可更改');
}

Future<void> _requireIds(
  DatabaseExecutor db,
  String table,
  List<int> ids,
) async {
  final rows = await db.rawQuery(
    'SELECT COUNT(*) FROM $table WHERE id IN (${mangaSlots(ids.length)})',
    ids,
  );
  if (Sqflite.firstIntValue(rows) != ids.length) throw StateError('条目不存在');
}
