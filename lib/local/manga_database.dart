// 依 Mihon e4329370 (Apache-2.0) 的书库语义独立实现。
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/endpoint_route.dart';
import 'package:superxd/domain/manga_backup.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_maintenance_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_settings_models.dart';
import 'package:superxd/domain/manga_sidecar_models.dart';
import 'package:superxd/domain/manga_storage_location.dart';
import 'package:superxd/domain/manga_sync_models.dart';
import 'package:superxd/domain/manga_text_normalize.dart';
import 'package:superxd/domain/manga_tracker_models.dart';
import 'package:superxd/domain/manga_widget.dart';
import 'package:superxd/local/manga_library_query.dart';
import 'package:superxd/local/manga_plugin_store.dart';
import 'package:superxd/local/manga_rows.dart';

part 'package:superxd/local/manga_extension_database.dart';
part 'package:superxd/local/manga_m5_database.dart';
part 'package:superxd/local/manga_m6_database.dart';
part 'package:superxd/local/manga_remote_database.dart';
part 'package:superxd/local/manga_shelf_insights.dart';

const _defaultCategoryName = '默认';
const _localSourceName = '本地';
const mangaLocalPreviewLimit = 10;

// 与 BackupTracking.effectiveMediaId 一致，旧记录的非零整数编号优先于新字段。
const _mediaIdSql = "COALESCE(NULLIF(CAST(media_id_int AS TEXT),'0'),media_id)";
const _mediaIndex = 'CREATE INDEX IF NOT EXISTS manga_track_media ON manga_track(tracker_id,$_mediaIdSql,manga_id)';

typedef MangaReaderLocation = ({
  int chapterId,
  bool downloadedOnly,
  String? instanceId,
  int mangaId,
  String mangaUrl,
  String chapterUrl,
  String? firstPageName,
});

const _chapterFilterColumn = 'chapter_filter_override INTEGER';
// 旧书与复位都是 NULL。仅显式复位的书需要在侧车同步清除意图，每书至多一条。
const _chapterFilterSchema = [
  'CREATE TABLE IF NOT EXISTS manga_chapter_filter_reset(manga_id INTEGER PRIMARY KEY)',
  'CREATE INDEX IF NOT EXISTS manga_filtered_books ON manga(id) WHERE chapter_filter_override IS NOT NULL',
];

final _schema = [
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
    $_chapterFilterColumn,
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
  ..._chapterFilterSchema,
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
  _mediaIndex,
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
    bookmarked TEXT NOT NULL, completed TEXT NOT NULL, random_seed INTEGER NOT NULL,
    ${_shelfColumns['manga_pref']!.join(',')}
  )''',
  ..._readerSchema,
  ..._remoteSchema,
  ..._extensionSchema,
  ..._m5Schema,
  ..._m6Schema,
  _sourceStateSchema,
  _moduleSchema,
];

const _moduleSchema = '''CREATE TABLE IF NOT EXISTS manga_app_pref(
  id INTEGER PRIMARY KEY CHECK(id=1), settings TEXT NOT NULL
)''';

const _sidecarExportKey = 'lastSidecarExportAt';

const _updateColumns = [
  'skip_unstarted INTEGER NOT NULL DEFAULT 0',
  'refresh_metadata INTEGER NOT NULL DEFAULT 0',
];

// 每台设备一组全局设置，每书一组覆盖项，每章只保留最后一个原图锚点。
const _readerSchema = [
  '''CREATE TABLE IF NOT EXISTS manga_reader_pref (
    id INTEGER PRIMARY KEY CHECK(id=1), settings TEXT NOT NULL
  )''',
  '''CREATE TABLE IF NOT EXISTS manga_book_reader_pref (
    manga_id INTEGER PRIMARY KEY, double_page_shift INTEGER NOT NULL DEFAULT 0,
    auto_scroll_seconds INTEGER
  )''',
  '''CREATE TABLE IF NOT EXISTS chapter_anchor (
    chapter_id INTEGER PRIMARY KEY, page_index INTEGER NOT NULL,
    x REAL NOT NULL, y REAL NOT NULL, half TEXT,
    revision TEXT NOT NULL, sequence INTEGER NOT NULL
  )''',
];

const _visible = mangaVisibleChapterSql;
const _downloadedOnly = 'EXISTS(SELECT 1 FROM manga_pref WHERE id=1 AND downloaded_only=1)';
const _readable = 'chapter.content_access IN (0,1) AND $_visible';
const _offlineNeighbor = '''
  AND content_access IN (0,1)
  AND EXISTS(SELECT 1 FROM manga m WHERE m.id=chapter.manga_id AND $mangaOfflineChapterSql)''';

// 常态按摘要主键一次取得最近进度。只有最近章被排除时才在本书内重找有效历史。
const _resumeColumns = '''
  summary.recent_chapter_id, summary.unread_count, $_downloadedOnly AS downloaded_only,
  chapter.id AS recent_id, chapter.name AS recent_name, chapter.chapter_number AS recent_number,
  chapter.is_read AS recent_read, chapter.last_page_read AS recent_page''';
const _resumeJoin = '''
  LEFT JOIN chapter ON chapter.id=summary.recent_chapter_id AND $_readable
    AND (NOT $_downloadedOnly OR $mangaOfflineChapterSql)''';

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

  static const schemaVersion = 16;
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
        version: schemaVersion,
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
          await _install(database, _schema);
          await _installPluginTrust(database);
          await database.update(
            'source',
            {'search_name': mangaSearchIndexText([_localSourceName])},
            where: "id='0'",
          );
        },
        onUpgrade: (database, from, to) async {
          if (from < 2) await _install(database, _readerSchema);
          if (from < 3) await _install(database, _remoteSchema);
          if (from < 4) {
            await _install(database, _extensionSchema);
            await _upgradeMangaIndexes(database);
          }
          if (from < 5) {
            await _install(database, _m5Schema);
            await _backfillDaily(database);
          }
          if (from < 6) await _install(database, _m6Schema);
          if (from < 7) await _upgradeSyncValidators(database);
          if (from < 8) {
            await database.execute(_sourceStateSchema);
            await _addShelfColumns(database);
          }
          if (from < 9) {
            await _install(database, [_moduleSchema, ..._remoteSchema]);
            await _addColumns(database, 'manga_update_pref', _updateColumns);
          }
          if (from < 10) await _addColumns(database, 'manga_plugin_repo', _repoColumns);
          if (from < 11) await _addColumns(database, 'offline_chapter', const [_externalPathColumn]);
          if (from < 12) await database.execute(_mediaIndex);
          if (from < 13) await _installPluginTrust(database);
          if (from < 14) {
            await _addColumns(database, 'remote_binding', const [_bindingOwner]);
            await database.execute(_pendingLinkSchema);
          }
          if (from < 15) {
            await _addColumns(database, 'manga', const [_chapterFilterColumn]);
            await _install(database, _chapterFilterSchema);
          }
          if (from < 16) {
            await _addColumns(database, 'manga_track_intent', const [_verificationColumn]);
            // 旧版没有保存日期、私密等预期值，无法用章号证明整次推送已生效。
            await database.update(
              'manga_track_intent', {'verification': _legacyManualVerify},
              where: "state='unknown' AND verification IS NULL",
            );
          }
        },
      ),
    );
  }

  // 水位独立于可移除的仓库和安装槽。旧库的信封摘要须由网关重新验签后填入。
  static Future<void> _installPluginTrust(Database db) async {
    await _addColumns(db, 'manga_plugin_pref', const ['selection_revision INTEGER NOT NULL DEFAULT 0']);
    for (final table in ['manga_plugin_repo', 'manga_plugin_source']) {
      await _addColumns(db, table, const ['repo_identity_key TEXT']);
    }
    await _install(db, const [
      '''CREATE TABLE IF NOT EXISTS manga_repo_watermark(
        repo_identity_key TEXT PRIMARY KEY NOT NULL, canonical_url_hash TEXT NOT NULL,
        signature_domain TEXT NOT NULL, key_id TEXT NOT NULL, public_key_hex TEXT NOT NULL,
        max_catalog_version INTEGER NOT NULL, envelope_sha256 TEXT, updated_at TEXT NOT NULL
      )''',
      '''CREATE TABLE IF NOT EXISTS manga_plugin_watermark(
        repo_identity_key TEXT NOT NULL, plugin_id TEXT NOT NULL, max_semver TEXT NOT NULL,
        package_sha256 TEXT NOT NULL, withdrawn INTEGER NOT NULL DEFAULT 0, withdrawn_version TEXT,
        updated_at TEXT NOT NULL, PRIMARY KEY(repo_identity_key,plugin_id)
      )''',
      '''CREATE TABLE IF NOT EXISTS manga_plugin_journal(
        op_id TEXT PRIMARY KEY NOT NULL, repo_identity_key TEXT NOT NULL, plugin_id TEXT,
        op_kind TEXT NOT NULL, payload_json TEXT NOT NULL, created_at TEXT NOT NULL
      )''',
    ]);
  }

  static Future<void> _install(Database db, List<String> schema) async {
    final batch = db.batch();
    for (final sql in schema) {
      batch.execute(sql);
    }
    await batch.commit(noResult: true);
  }

  static Future<void> _addColumns(Database db, String table, List<String> definitions) async {
    final columns = await db.rawQuery("SELECT name FROM pragma_table_info('$table')");
    final existing = columns.map((row) => row['name']).toSet();
    final batch = db.batch();
    for (final definition in definitions) {
      if (!existing.contains(definition.split(' ').first)) {
        batch.execute('ALTER TABLE $table ADD COLUMN $definition');
      }
    }
    await batch.commit(noResult: true);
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

  Future<int> databaseBytes() async {
    var bytes = 0;
    for (final path in [dbPath, '$dbPath-wal', '$dbPath-shm']) {
      if (await FileSystemEntity.type(path, followLinks: false) != FileSystemEntityType.file) continue;
      final stat = await FileStat.stat(path);
      if (stat.type == FileSystemEntityType.file) bytes += stat.size;
    }
    return bytes;
  }

  // 工作区串行写锁内执行。VACUUM 不能放进事务，重写产生的 WAL 也须落盘再计量。
  Future<int> compactDatabase() async {
    final before = await databaseBytes();
    await checkpoint();
    await raw.execute('VACUUM');
    await checkpoint();
    return max(0, before - await databaseBytes());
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
    return MangaLibraryPreferences.fromJson(row).copyWith(downloadedOnly: row['downloaded_only'] == 1);
  }

  Future<void> savePreferences(MangaLibraryPreferences preferences) async {
    await raw.insert('manga_pref', {
      'id': 1,
      ...preferences.toJson(),
      'downloaded_only': preferences.downloadedOnly ? 1 : 0,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<MangaModuleSettings> moduleSettings() async => MangaModuleSettings.fromJson(await _moduleJson(raw));

  static Future<Map<String, Object?>> _moduleJson(DatabaseExecutor db) async {
    final rows = await db.query('manga_app_pref', where: 'id=1');
    if (rows.isEmpty) return {};
    try {
      final data = jsonDecode(rows.single['settings'] as String);
      if (data is Map<String, Object?>) return data;
    } on FormatException {
      throw const FormatException('漫画设置损坏');
    }
    throw const FormatException('漫画设置损坏');
  }

  /// 在同一事务内返回写入前的设置，供工作区判断封面中继授权是否有变。
  Future<MangaModuleSettings> saveModuleSettings(MangaModuleSettings value) => raw.transaction((tx) async {
    final previous = await _moduleJson(tx);
    await _saveModuleSettings(tx, value, previous);
    return MangaModuleSettings.fromJson(previous);
  });

  static Future<void> _saveModuleSettings(
    DatabaseExecutor db,
    MangaModuleSettings value,
    Map<String, Object?> previous,
  ) {
    // 侧车交付时间不进入可编辑设置。事务内取最新值，旧页面保存和删除分类均不得回滚它。
    return _saveModuleJson(db, {...value.toJson(), _sidecarExportKey: ?previous[_sidecarExportKey]});
  }

  static Future<void> _saveModuleJson(DatabaseExecutor db, Map<String, Object?> data) async {
    final row = {'id': 1, 'settings': jsonEncode(data)};
    checkMangaRow(row);
    await db.insert('manga_app_pref', row, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<int> rebuildSearchIndex() => raw.transaction(_upgradeMangaIndexes);

  Future<int> rebuildLibrarySummaries() => raw.transaction((tx) async {
    var cursor = 0;
    var count = 0;
    await tx.execute('DELETE FROM manga_library_summary WHERE manga_id NOT IN (SELECT id FROM manga)');
    while (true) {
      final rows = await tx.rawQuery('SELECT id FROM manga WHERE id>? ORDER BY id LIMIT 200', [cursor]);
      if (rows.isEmpty) return count;
      await recomputeAll(tx, rows.map((row) => row['id'] as int));
      count += rows.length;
      cursor = rows.last['id'] as int;
    }
  });

  Future<MangaReaderPreferences> readerPreferences() async {
    final rows = await raw.query('manga_reader_pref', where: 'id=1');
    if (rows.isEmpty) return const MangaReaderPreferences();
    // 避免损坏的整份设置静默降级为非隐身阅读，也不带出原始 JSON。
    try {
      final settings = jsonDecode(rows.single['settings'] as String);
      if (settings is Map<String, Object?>) {
        return MangaReaderPreferences.fromJson(settings);
      }
    } on FormatException {
      throw const FormatException('阅读偏好损坏');
    }
    throw const FormatException('阅读偏好损坏');
  }

  Future<void> saveReaderPreferences(MangaReaderPreferences preferences) async {
    await raw.insert('manga_reader_pref', {
      'id': 1,
      'settings': jsonEncode(preferences.toJson()),
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<MangaBookReaderSettings> bookReaderSettings(int mangaId) async {
    final rows = await raw.rawQuery(
      '''
      SELECT COALESCE(m.viewer_flags, m.viewer) AS flags, p.double_page_shift, p.auto_scroll_seconds
      FROM manga m LEFT JOIN manga_book_reader_pref p ON p.manga_id=m.id WHERE m.id=?''',
      [mangaId],
    );
    if (rows.isEmpty) throw StateError('漫画不存在');
    final row = rows.single;
    return MangaBookReaderSettings(
      viewerFlags: row['flags'] as int,
      doublePageShift: row['double_page_shift'] == 1,
      autoScrollSeconds: switch (row['auto_scroll_seconds']) {
        int seconds when seconds >= 1 && seconds <= 120 => seconds,
        _ => null,
      },
    );
  }

  Future<void> saveBookReaderSettings(
    int mangaId,
    MangaBookReaderSettings settings,
  ) => raw.transaction((tx) async {
    // 仅覆盖模式和窗口方向。旧包仅有 viewer，沿用其余位，含 int32 符号位。
    final changed = await tx.rawUpdate(
      '''
          UPDATE manga SET viewer_flags=(COALESCE(viewer_flags,viewer) & ~63) | ?
          WHERE id=?''',
      [settings.viewerFlags & 0x3f, mangaId],
    );
    if (changed != 1) throw StateError('漫画不存在');
    await tx.insert('manga_book_reader_pref', {
      'manga_id': mangaId,
      'double_page_shift': settings.doublePageShift ? 1 : 0,
      'auto_scroll_seconds': settings.autoScrollSeconds,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  });

  // 同名但追踪编号冲突的作品不可代替原作。两条查找路径分别用追踪和书架索引。
  Future<int?> findLibraryManga(String title, {int? bangumiBookId}) async {
    final provider = MangaTrackerProvider.bangumi.syncId;
    final id = bangumiBookId != null && bangumiBookId > 0 ? bangumiBookId.toString() : null;
    final rows = await raw.rawQuery('''
      SELECT COALESCE(
        (SELECT t.manga_id FROM manga_track t CROSS JOIN manga m ON m.id=t.manga_id
          WHERE t.tracker_id=? AND $_mediaIdSql=? AND m.favorite=1
          ORDER BY t.manga_id LIMIT 1),
        (SELECT m.id FROM manga m LEFT JOIN manga_track t ON t.manga_id=m.id AND t.tracker_id=?
          WHERE m.favorite=1 AND m.title=? COLLATE NOCASE AND m.title<>''
            AND (? IS NULL OR COALESCE($_mediaIdSql,'0')='0')
          ORDER BY m.id LIMIT 1)
      ) AS id''', [provider, id, provider, title.trim(), id]);
    return rows.single['id'] as int?;
  }

  Future<int?> findExactFavoriteByTitle(String title, {required int excludeMangaId}) async {
    // NOCASE 只缩小 manga_shelf 候选，原始书名按 BINARY 区分大小写和空格。
    final rows = await raw.rawQuery('''
      SELECT id FROM manga
      WHERE favorite=1 AND title=? COLLATE NOCASE AND title=? COLLATE BINARY AND id<>?
      ORDER BY id LIMIT 1''', [title, title, excludeMangaId]);
    return rows.firstOrNull?['id'] as int?;
  }

  Future<List<MangaLibraryEntry>> library({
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
    _checkPage(offset, limit);
    return queryMangaLibrary(
      raw,
      baseDirectory,
      preferences: preferences,
      catalog: catalog,
      query: query,
      favorite: favorite,
      downloadedOnly: downloadedOnly,
      sourceId: sourceId,
      categoryId: categoryId,
      offset: offset,
      limit: limit,
    );
  }

  Future<({MangaResumeCandidate? recent, MangaResume? target})> _resume(Map<String, Object?> row) async {
    final id = row['id'] as int;
    final offline = row['downloaded_only'] == 1;
    final downloaded = offline && row['source_id'] != '0';
    // 远端书可能数千章只下载一章。从 offline_book 取已发布的本书章节，不逐章核对。
    final source = downloaded ? 'offline_chapter o CROSS JOIN chapter ON chapter.id=o.chapter_id' : 'chapter';
    final book = downloaded ? 'o.manga_id' : 'chapter.manga_id';
    MangaResumeCandidate candidate(Map<String, Object?> data) => (
      id: data['recent_id'] as int,
      name: data['recent_name'] as String,
      number: (data['recent_number'] as num).toDouble(),
      read: data['recent_read'] == 1,
      lastPageRead: data['recent_page'] as int,
    );

    Future<MangaResumeCandidate?> lookup({
      bool history = false,
      bool unread = false,
      MangaResumeCandidate? after,
    }) async {
      final rows = await raw.rawQuery('''
        SELECT chapter.id AS recent_id,chapter.name AS recent_name,chapter.chapter_number AS recent_number,
          chapter.is_read AS recent_read,chapter.last_page_read AS recent_page
        FROM $source
        ${history ? 'CROSS JOIN history h ON h.chapter_id=chapter.id AND h.read_at>0' : ''}
        WHERE $book=? AND $_readable
          ${offline && !downloaded ? 'AND $mangaLocalChapterSql' : ''}
          ${unread ? 'AND chapter.is_read=0' : ''}
          ${after == null ? '' : 'AND (chapter.chapter_number,chapter.id)>(?,?)'}
        ORDER BY ${history ? 'h.read_at DESC,chapter.id DESC' : 'chapter.chapter_number,chapter.id'} LIMIT 1''',
        [id, if (after != null) ...[after.number, after.id]],
      );
      return rows.isEmpty ? null : candidate(rows.single);
    }

    final recent = switch (row['recent_id']) {
      int() => candidate(row),
      _ when row['recent_chapter_id'] == null => null,
      _ => await lookup(history: true),
    };
    final target = await MangaResume.decide(recent: recent, hasUnread: row['unread_count'] != 0, first: lookup);
    return (recent: recent, target: target);
  }

  Future<MangaRecord?> manga(int mangaId) async {
    final rows = await raw.rawQuery(
      '''
      SELECT m.*, COALESCE(NULLIF(s.name,''),m.source_id) AS source_name,
        CASE WHEN r.instance_id IS NOT NULL THEN r.instance_id
             WHEN EXISTS (SELECT 1 FROM offline_chapter o WHERE o.manga_id=m.id) THEN ''
        END AS remote_instance_id,
        summary.total_count, $_resumeColumns
      FROM manga m LEFT JOIN source s ON m.source_id=s.id
      LEFT JOIN remote_binding b ON b.manga_id=m.id AND b.chapter_id=0
      LEFT JOIN $_boundSources r ON r.source_id=m.source_id AND b.manga_id IS NOT NULL
      LEFT JOIN manga_library_summary summary ON summary.manga_id=m.id
      $_resumeJoin
      WHERE m.id=?''',
      [mangaId],
    );
    if (rows.isEmpty) return null;
    final row = rows.single;
    final resume = await _resume(row);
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
      chapterFilterOverride: row['chapter_filter_override'] as int?,
      data: mangaFromRow(
        row,
        excludedScanlators: excluded.map((r) => r['scanlator'] as String),
      ),
      sourceName: row['source_name'] as String,
      remoteInstanceId: row['remote_instance_id'] as String?,
      coverPath: await mangaCoverPath(baseDirectory, row),
      customCover: row['custom_cover_path'] != null,
      recentChapterId: resume.recent?.id,
      recentChapterName: resume.recent?.name,
      recentChapterNumber: resume.recent?.number,
      downloadedOnly: row['downloaded_only'] == 1,
      resume: resume.target,
      totalCount: row['total_count'] as int? ?? 0,
      unreadCount: row['unread_count'] as int? ?? 0,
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
    final sort = _chapterSort(filter);
    final direction = filter.descending ? 'DESC' : 'ASC';
    final rows = await raw.rawQuery('''
      SELECT chapter.*, EXISTS(SELECT 1 FROM offline_chapter o WHERE o.chapter_id=chapter.id) AS offline
      FROM chapter WHERE ${_chapterFilter(filter)}
      ORDER BY $sort $direction, id $direction LIMIT ? OFFSET ?''', [mangaId, limit, offset]);
    return rows.map(_chapterRecord).toList();
  }

  Future<({int? rank, int total})> chapterRank(
    int mangaId,
    int chapterId, {
    MangaChapterFilter filter = const MangaChapterFilter(),
  }) async {
    // 同一条查询核对目标是否可见、目标前的行数与总数。同排序键时按相同方向比较主键。
    final sort = _chapterSort(filter);
    final comparison = filter.descending ? '>' : '<';
    final rows = await raw.rawQuery('''
      SELECT CASE WHEN MAX(id = ?) = 1 THEN
               COUNT(CASE WHEN ($sort, id) $comparison (
                 SELECT $sort, id FROM chapter WHERE id = ?
               ) THEN 1 END)
             END AS pos,
             COUNT(*) AS total
      FROM chapter WHERE ${_chapterFilter(filter)}''', [chapterId, chapterId, mangaId]);
    return (rank: rows.single['pos'] as int?, total: rows.single['total'] as int);
  }

  // 只向界面传章节主键，不逐书加载封面、笔记、追踪和分页明细。
  Future<({List<int> ids, bool limited})> unreadDownloads(Set<int> mangaIds) async {
    final tasks = await raw.rawQuery('SELECT COUNT(*) AS total, SUM(status=?) AS reusable FROM download_task',
        [MangaDownloadStatus.cancelled.name]);
    var free = MangaDownloadPreferences.maxTasks - (tasks.single['total'] as int);
    var reusable = tasks.single['reusable'] as int? ?? 0;
    final ids = <int>[];
    var limited = false;
    for (final books in mangaChunks(mangaIds)) {
      final selected = [for (var i = 0; i < books.length; i++) '(?,$i)'].join(',');
      final rows = await raw.rawQuery('''
        WITH selected(id,pos) AS (VALUES $selected)
        SELECT chapter.id,t.chapter_id AS reuse FROM selected
        CROSS JOIN manga m ON m.id=selected.id
        CROSS JOIN chapter ON chapter.manga_id=m.id
        JOIN remote_binding b ON b.manga_id=m.id AND b.chapter_id=chapter.id
        LEFT JOIN download_task t ON t.chapter_id=chapter.id
        WHERE m.source_id IN (SELECT source_id FROM $_boundSources)
          AND chapter.is_read=0 AND $_readable
          AND (t.chapter_id IS NULL OR t.status=?)
          AND NOT EXISTS (SELECT 1 FROM offline_chapter o WHERE o.chapter_id=chapter.id)
        ORDER BY selected.pos,chapter.chapter_number,chapter.id LIMIT ?''',
        [...books, MangaDownloadStatus.cancelled.name, free + reusable + 1],
      );
      for (final row in rows) {
        // 重新加入已取消的章会复用旧任务，不占新名额。
        if (row['reuse'] != null) {
          reusable--;
        } else if (free > 0) {
          free--;
        } else {
          limited = true;
          continue;
        }
        ids.add(row['id'] as int);
      }
      if (limited) break;
    }
    return (ids: ids, limited: limited);
  }

  Future<MangaReaderLocation> readerLocation(int chapterId) async {
    final rows = await raw.rawQuery(
      '''
      SELECT c.manga_id,m.source_id,m.remote_url AS manga_url,c.remote_url,c.page_names,c.content_access,
             r.instance_id, o.chapter_id AS offline, $_downloadedOnly AS downloaded_only
      FROM chapter c JOIN manga m ON m.id=c.manga_id
      LEFT JOIN remote_binding b ON b.manga_id=m.id AND b.chapter_id=c.id
      LEFT JOIN $_boundSources r ON r.source_id=m.source_id AND b.manga_id IS NOT NULL
      LEFT JOIN offline_chapter o ON o.chapter_id=c.id WHERE c.id=?''',
      [chapterId],
    );
    if (rows.isEmpty) throw StateError('章节不存在');
    final row = rows.single;
    final local = row['source_id'] == MihonSourceId.local.decimal;
    if (!local && row['instance_id'] == null && row['offline'] == null) {
      throw StateError('章节未关联图源');
    }
    final access = ChapterAccessState.fromCode(row['content_access'] as int);
    if (access != ChapterAccessState.open &&
        access != ChapterAccessState.unlocked) {
      throw StateError('章节尚未解锁');
    }
    return (
      chapterId: chapterId,
      downloadedOnly: row['downloaded_only'] == 1,
      instanceId: local ? null : row['instance_id'] as String? ?? '',
      mangaId: row['manga_id'] as int,
      mangaUrl: row['manga_url'] as String,
      chapterUrl: row['remote_url'] as String,
      firstPageName: mangaRowStrings(row['page_names']).firstOrNull,
    );
  }

  Future<MangaReaderChapterSession> openChapter(
    int chapterId, {
    required List<MangaReaderPageDescriptor> pages,
    required String revision,
    Future<void> Function()? onClose,
    bool cacheLocalPreview = false,
    MangaChapterFilter filter = const MangaChapterFilter(
      sort: MangaChapterSort.number,
    ),
  }) async {
    if (pages.isEmpty) throw StateError('章节没有可读图片');
    final rows = await raw.rawQuery(
      '''
      SELECT chapter.*, a.page_index,a.x,a.y,a.half,a.revision,a.sequence, $_downloadedOnly AS downloaded_only,
             EXISTS(SELECT 1 FROM excluded_scanlator e WHERE e.manga_id=chapter.manga_id) AS filtered
      FROM chapter LEFT JOIN chapter_anchor a ON a.chapter_id=chapter.id WHERE chapter.id=?''',
      [chapterId],
    );
    if (rows.isEmpty) throw StateError('章节不存在');
    var row = rows.single;
    if (cacheLocalPreview && row['page_count'] == 0) {
      // 外部归档扫描时只记录位置。首次正常打开后补足页数和预览，隐身及预取不写库。
      final preview = {
        'page_count': pages.length,
        'page_names': jsonEncode([for (final page in pages.take(mangaLocalPreviewLimit)) page.name]),
      };
      row = {...row, ...preview};
      checkMangaRow(row);
      await raw.update('chapter', preview, where: 'id=? AND page_count=0', whereArgs: [chapterId]);
    }
    final chapter = _chapterRecord(row);
    // 当前章可能刚标为已读而不再符合筛选。以其排序键和主键为游标，各方向仅取一章。
    final sort = _chapterSort(filter);
    final skipSame = filter.skipDuplicates && chapter.chapterNumber > 0;
    Future<MangaChapterRecord?> neighbor(bool descending) async {
      final direction = descending ? 'DESC' : 'ASC';
      final comparison = descending ? '<' : '>';
      final result = await raw.query(
        'chapter',
        where: '${_chapterFilter(filter)} AND ($sort,id) $comparison (?,?)'
            "${row['downloaded_only'] == 1 ? _offlineNeighbor : ''}"
            '${skipSame ? ' AND chapter_number<>?' : ''}',
        whereArgs: [chapter.mangaId, row[sort], chapterId, if (skipSame) chapter.chapterNumber],
        orderBy: '$sort $direction, id $direction',
        limit: 1,
      );
      return result.isEmpty ? null : _chapterRecord(result.single);
    }

    final before = await neighbor(!filter.descending);
    final after = await neighbor(filter.descending);
    final offline = await existingOfflineChapterIds([?before?.id, chapterId, ?after?.id]);
    final checkGaps =
        filter.unread == MangaFilter.any &&
        filter.bookmarked == MangaFilter.any &&
        !filter.skipRead &&
        (filter.includeExcluded || row['filtered'] == 0);
    return MangaReaderChapterSession(
      chapter: chapter,
      onClose: onClose,
      pages: pages,
      revision: revision,
      anchor: _readerAnchor(row, revision, pages.length),
      previous: before,
      next: after,
      offlineChapterIds: Set.unmodifiable(offline),
      missingBefore: checkGaps && before != null
          ? mangaMissingChapters(before, chapter)
          : 0,
      missingAfter: checkGaps && after != null
          ? mangaMissingChapters(chapter, after)
          : 0,
    );
  }

  Future<MangaWriteOutcome> commitReadingProgress(
    MangaReaderProgressCommit commit,
  ) async {
    if (commit.incognito) return MangaWriteOutcome.applied;
    final anchor = commit.anchor;
    if (anchor.pageIndex < 0 ||
        anchor.pageIndex > 0x7fffffff ||
        anchor.sequence < 0 ||
        anchor.revision.isEmpty ||
        !(anchor.x >= 0 && anchor.x <= 1 && anchor.y >= 0 && anchor.y <= 1) ||
        commit.readDuration < 0 ||
        commit.readAt < 0 ||
        commit.readAt > 99999999 * Duration.millisecondsPerDay) {
      return MangaWriteOutcome.rejected;
    }
    final chapterId = commit.chapterId;
    return raw.transaction((tx) async {
      final rows = await tx.rawQuery(
        '''
        SELECT chapter.manga_id,chapter.is_read,chapter.last_page_read,chapter.chapter_number, $_visible AS visible,
               a.sequence,h.read_at,h.read_duration,s.recent_read_at,s.recent_chapter_id
        FROM chapter LEFT JOIN chapter_anchor a ON a.chapter_id=chapter.id
        LEFT JOIN history h ON h.chapter_id=chapter.id
        LEFT JOIN manga_library_summary s ON s.manga_id=chapter.manga_id
        WHERE chapter.id=?''',
        [chapterId],
      );
      if (rows.isEmpty) return MangaWriteOutcome.rejected;
      final old = rows.single;
      if ((old['sequence'] as int? ?? -1) >= anchor.sequence) {
        return MangaWriteOutcome.rejected;
      }
      final mangaId = old['manga_id'] as int;
      final readAt = max(old['read_at'] as int? ?? 0, commit.readAt);
      final duration =
          (old['read_duration'] as int? ?? 0) + commit.readDuration;
      if (duration < 0) return MangaWriteOutcome.rejected;
      final batch = tx.batch();
      _retainBinding(batch, mangaId, chapterId);
      // 重新读到迁入的同一页也属于新进度。按最近迁移和章节联合主键检索，不扫描全部章节。
      batch.rawUpdate('''
        UPDATE manga_migration_chapter SET old_page=new_page,page_index=NULL
        ${commit.completed ? ',old_read=new_read' : ''}
        WHERE migration_id IN (SELECT id FROM manga_migration_log WHERE target_id=?) AND chapter_id=?''',
        [mangaId, chapterId]);
      batch.update(
        'chapter',
        {
          'last_page_read': anchor.pageIndex,
          if (commit.completed) 'is_read': 1,
        },
        where: 'id=?',
        whereArgs: [chapterId],
      );
      batch.insert('chapter_anchor', {
        'chapter_id': chapterId,
        'page_index': anchor.pageIndex,
        'x': anchor.x,
        'y': anchor.y,
        'half': anchor.half?.name,
        'revision': anchor.revision,
        'sequence': anchor.sequence,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      batch.insert('history', {
        'chapter_id': chapterId,
        'read_at': readAt,
        'read_duration': duration,
      }, conflictAlgorithm: ConflictAlgorithm.replace);

      _recordDailyProgress(batch, commit, old);

      // 进度高频提交只会增加已读数或推进时间，按 _summarySql 的可见性和同刻顺序
      // 直接重算受影响字段，避免为每次定位重新遍历一本书的全部章节。
      final previous = old['recent_read_at'] as int?;
      if (previous != null) {
        final visible = old['visible'] == 1;
        final newlyRead = visible && commit.completed && old['is_read'] == 0
            ? 1
            : 0;
        final latest =
            readAt > previous ||
            (readAt > 0 &&
                readAt == previous &&
                chapterId > (old['recent_chapter_id'] as int? ?? 0));
        batch.rawUpdate(
          '''
          UPDATE manga_library_summary SET read_count=read_count+?, unread_count=unread_count-?,
            last_read=MAX(last_read,?), recent_read_at=MAX(recent_read_at,?),
            recent_chapter_id=? WHERE manga_id=?''',
          [
            newlyRead,
            newlyRead,
            visible ? readAt : 0,
            readAt,
            latest ? chapterId : old['recent_chapter_id'],
            mangaId,
          ],
        );
      }
      await batch.commit(noResult: true);
      if (previous == null) await recompute(tx, mangaId);
      return MangaWriteOutcome.applied;
    });
  }

  Future<bool> isFavorite(int mangaId) async =>
      (await raw.query('manga', columns: ['id'], where: 'id=? AND favorite=1', whereArgs: [mangaId])).isNotEmpty;

  Future<void> setFavorite(Set<int> mangaIds, bool favorite, {Set<int>? categoryIds}) =>
      raw.transaction((tx) async {
        final now = DateTime.now().toUtc().millisecondsSinceEpoch;
        if (categoryIds != null) {
          if (!favorite) throw ArgumentError('移出书架时不能设置分类');
          await invalidateMigratedCategories(tx, books: mangaIds);
          for (final id in categoryIds) {
            _requireUserCategory(id);
          }
          for (final group in mangaChunks(categoryIds)) {
            await _requireIds(tx, 'category', group);
          }
        }
        for (final ids in mangaChunks(mangaIds)) {
          await _requireIds(tx, 'manga', ids);
          if (categoryIds != null) {
            final slots = mangaSlots(ids.length);
            await tx.delete('manga_category', where: 'manga_id IN ($slots)', whereArgs: ids);
            await _addCategories(tx, ids, categoryIds);
          }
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
    final update = {'notes': notes, 'search_notes': mangaSearchIndexText([notes])};
    checkMangaRow({...rows.single, ...update}, book: true);
    await invalidateMigratedNotes(tx, mangaId);
    await tx.update('manga', update, where: 'id=?', whereArgs: [mangaId]);
  });

  Future<void> saveMangaChapterFilter(
    int mangaId,
    MangaChapterFilter? filter, {
    Set<String>? excludedScanlators,
  }) => raw.transaction((tx) async {
    final batch = tx.batch();
    _writeChapterFilter(batch, filter == null ? null : MangaChapterFilterCodec.encode(filter), mangaId: mangaId);
    if ((await batch.commit()).first != 1) throw StateError('漫画不存在');
    if (excludedScanlators != null) await _replaceExcluded(tx, mangaId, excludedScanlators);
  });

  Future<void> setExcludedScanlators(int mangaId, Set<String> scanlators) => raw.transaction((tx) async {
    await _requireIds(tx, 'manga', [mangaId]);
    await _replaceExcluded(tx, mangaId, scanlators);
  });

  Future<void> _replaceExcluded(Transaction tx, int mangaId, Set<String> scanlators) async {
    await tx.delete('excluded_scanlator', where: 'manga_id=?', whereArgs: [mangaId]);
    for (final names in mangaChunks(scanlators)) {
      final batch = tx.batch();
      for (final name in names) {
        checkMangaRow({'scanlator': name});
        batch.insert('excluded_scanlator', {'manga_id': mangaId, 'scanlator': name});
      }
      await batch.commit(noResult: true);
    }
    await recompute(tx, mangaId);
  }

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

  Future<void> setChapter(int chapterId, {bool? read, bool? bookmark}) =>
      setChapters({chapterId}, read: read, bookmark: bookmark);

  Future<void> setChapters(
    Set<int> chapterIds, {
    bool? read,
    bool? bookmark,
    void Function(Iterable<int>)? onApplied,
  }) async {
    if (read == null && bookmark == null) return;
    final values = {
      if (read != null) 'is_read': read ? 1 : 0,
      if (read == false) 'last_page_read': 0,
      if (bookmark != null) 'bookmark': bookmark ? 1 : 0,
    };
    for (final ids in mangaChunks(chapterIds)) {
      final slots = mangaSlots(ids.length);
      await raw.transaction((tx) async {
        final rows = await tx.rawQuery('SELECT manga_id FROM chapter WHERE id IN ($slots)', ids);
        if (rows.length != ids.length) throw StateError('章节不存在');
        await _invalidateProgress(tx, slots, ids, read: read, bookmark: bookmark);
        await tx.update('chapter', values, where: 'id IN ($slots)', whereArgs: ids);
        await recomputeAll(tx, {for (final row in rows) row['manga_id'] as int});
      });
      onApplied?.call(ids);
    }
  }

  // 用户同值重写也撤销该字段的回拨资格。批量入口与实际写入共用可见章节条件。
  Future<void> _invalidateProgress(
    Transaction tx, String chapterIds, List<Object?> args, {bool? read, bool? bookmark}
  ) async {
    final preserve = [
      if (read != null) 'old_read=new_read',
      if (read == false) 'old_page=new_page,page_index=NULL',
      if (bookmark != null) 'old_bookmark=new_bookmark',
    ];
    if (read == false) {
      await tx.execute('DELETE FROM chapter_anchor WHERE chapter_id IN ($chapterIds)', args);
    }
    await tx.execute('''
      UPDATE manga_migration_chapter SET ${preserve.join(',')}
      WHERE migration_id IN (SELECT id FROM manga_migration_log) AND chapter_id IN ($chapterIds)''', args);
  }

  Future<void> markPreviousRead(int chapterId) => raw.transaction((tx) async {
    final chapter = await _chapter(tx, chapterId);
    final mangaId = chapter['manga_id'] as int;
    final number = chapter['chapter_number'] as num;
    final order = chapter['source_order'] as int;
    // 话号不明确或相同，按图源从新到旧的次序判断。
    const where = '''manga_id=? AND is_read=0 AND $_visible AND
        CASE WHEN ? > 0 AND chapter_number > 0 AND chapter_number <> ?
             THEN chapter_number < ? ELSE source_order > ? END''';
    final args = [mangaId, number, number, number, order];
    await _invalidateProgress(tx, 'SELECT id FROM chapter WHERE $where', args, read: true);
    await tx.rawUpdate('UPDATE chapter SET is_read=1 WHERE $where', args);
    await recompute(tx, mangaId);
  });

  Future<void> markAllRead(Set<int> mangaIds, bool read) =>
      raw.transaction((tx) async {
        for (final ids in mangaChunks(mangaIds)) {
          await _requireIds(tx, 'manga', ids);
          final where = 'manga_id IN (${mangaSlots(ids.length)}) AND $_visible';
          await _invalidateProgress(tx, 'SELECT id FROM chapter WHERE $where', ids, read: read);
          await tx.update(
            'chapter',
            {'is_read': read ? 1 : 0, if (!read) 'last_page_read': 0},
            where: where,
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

  Future<void> reorderCategories(List<({int id, String name})> expectedOrder, List<int> orderedIds) {
    final expected = List.of(expectedOrder);
    final target = List.of(orderedIds);
    return raw.transaction((tx) async {
      final current = await tx.query('category', columns: ['id', 'name'], where: 'id>0', orderBy: 'sort_order, id');
      final remaining = target.toSet();
      if (expected.length != current.length || target.length != current.length ||
          remaining.length != target.length || remaining.any((id) => id <= 0)) {
        throw StateError('分类顺序无效');
      }
      for (final (index, row) in current.indexed) {
        final category = expected[index];
        if (category.id != row['id'] || category.name != row['name'] || !remaining.remove(category.id)) {
          throw StateError('分类已变化，请重新排序');
        }
      }
      for (final group in mangaChunks(target.indexed)) {
        final batch = tx.batch();
        for (final (index, id) in group) {
          batch.update('category', {'sort_order': index + 1}, where: 'id=? AND id>0', whereArgs: [id]);
        }
        if ((await batch.commit()).any((count) => count != 1)) throw StateError('分类更新失败');
      }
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
      await invalidateMigratedCategories(tx, categories: {id});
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
      // SQLite 可能复用刚删除的最大分类编号，避免把规则转给下一位同号分类。
      final previous = await _moduleJson(tx);
      final settings = MangaModuleSettings.fromJson(previous);
      if (settings.defaultCategoryId == id || settings.autoDownloadExcludedCategories.contains(id)) {
        await _saveModuleSettings(tx, settings.copyWith(
          defaultCategoryId: settings.defaultCategoryId == id ? null : settings.defaultCategoryId,
          autoDownloadExcludedCategories: settings.autoDownloadExcludedCategories.difference({id}),
        ), previous);
      }
      final prefs = await tx.query('manga_update_pref', columns: ['excluded_categories'], where: 'id=1');
      if (prefs.isNotEmpty) {
        final excluded = jsonDecode(prefs.single['excluded_categories'] as String) as List<Object?>;
        if (excluded.remove(id)) {
          await tx.update('manga_update_pref', {'excluded_categories': jsonEncode(excluded)}, where: 'id=1');
        }
      }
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
      if (remove.isNotEmpty) await invalidateMigratedCategories(tx, books: mangaIds, categories: remove);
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
        await _addCategories(tx, books, add);
      }
    });
  }

  static Future<void> _addCategories(DatabaseExecutor tx, List<int> books, Set<int> add) async {
    final slots = mangaSlots(books.length);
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

  Future<List<MangaHistoryRecord>> history({
    String query = '',
    int offset = 0,
    int limit = 100,
  }) async {
    _checkPage(offset, limit);
    final search = normalizeMangaSearchText(query);
    // SQLite 的 lower 只折叠 ASCII，全角大写等字形仍须按原文匹配。
    final original = query.trim();
    final names = {search, original.toLowerCase()};
    final matchOriginal = !names.contains(original);
    final matches = [
      'instr(${mangaSearchColumn('m.search_title')},?)>0',
      for (final _ in names) 'instr(lower(c.name),?)>0',
      if (matchOriginal) 'instr(c.name,?)>0',
    ];
    final rows = await raw.rawQuery(
      '''
      SELECT h.chapter_id, c.manga_id, m.title, c.name, c.last_page_read, h.read_at, h.read_duration,
             c.is_read, m.favorite, m.custom_cover_path, m.cover_path,
             CASE WHEN m.source_id='0' THEN EXISTS (
               SELECT 1 FROM chapter WHERE chapter.manga_id=m.id AND $mangaLocalChapterSql AND $_readable
             ) ELSE EXISTS (
               SELECT 1 FROM offline_chapter o INDEXED BY offline_book CROSS JOIN chapter ON chapter.id=o.chapter_id
               WHERE o.manga_id=m.id AND $_readable
             ) END AS offline_readable
      FROM manga_library_summary s
      JOIN chapter c ON c.id=s.recent_chapter_id
      JOIN manga m ON s.manga_id=m.id
      JOIN history h ON h.chapter_id=s.recent_chapter_id
      WHERE s.recent_read_at>0
      ${search.isEmpty ? '' : 'AND (${matches.join(' OR ')})'}
      ORDER BY s.recent_read_at DESC,s.recent_chapter_id DESC LIMIT ? OFFSET ?''',
      [
        if (search.isNotEmpty) ...[search, ...names, if (matchOriginal) original],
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
        lastPageRead: row['last_page_read'] as int,
        read: row['is_read'] == 1,
        favorite: row['favorite'] == 1,
        offlineReadable: row['offline_readable'] == 1,
        // 预留时区换算边界，备份原始时刻不改写。
        readAt: (row['read_at'] as int).clamp(0, 8639999913600000),
        readDuration: row['read_duration'] as int,
        coverPath: await mangaCoverPath(baseDirectory, row),
      );

  Future<void> resetHistory({int? chapterId, int? mangaId}) async {
    if ((chapterId == null) == (mangaId == null)) {
      throw ArgumentError('请选择一章或一本漫画');
    }
    if (mangaId != null) return resetHistoryBooks({mangaId});
    await raw.transaction((tx) async {
      final book = (await _chapter(tx, chapterId!))['manga_id'] as int;
      await tx.update('history', {'read_at': 0}, where: 'chapter_id=?', whereArgs: [chapterId]);
      await recompute(tx, book);
    });
  }

  Future<void> resetHistoryBooks(Set<int> mangaIds) => raw.transaction((tx) async {
    for (final ids in mangaChunks(mangaIds)) {
      await _requireIds(tx, 'manga', ids);
      await tx.execute('''
        UPDATE history SET read_at=0 WHERE chapter_id IN (
          SELECT id FROM chapter WHERE manga_id IN (${mangaSlots(ids.length)})
        )''', ids);
      await recomputeAll(tx, ids);
    }
  });

  Future<void> clearHistory() => raw.transaction((tx) async {
    await tx.delete('history');
    await tx.delete('manga_reading_daily');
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

// 本机按主键写，侧车只匹配已有的稳定书键。首条更新的影响行数用于核实本机写入。
void _writeChapterFilter(Batch batch, int? value, {int? mangaId, List<String>? bookKey}) {
  assert((mangaId == null) != (bookKey == null));
  final filter = value == null ? null : MangaChapterFilterCodec.decode(value);
  final where = mangaId == null ? 'source_id=? AND remote_url=?' : 'id=?';
  final args = bookKey ?? <Object>[mangaId!];
  // 新书从标准包降级的字母排序等可能无法反向还原。回放相同偏好时保留原始交换位。
  final skipIfUnchanged = bookKey != null && value != null;
  batch.rawUpdate('''
    UPDATE manga SET chapter_filter_override=?, chapter_flags=(chapter_flags & ~?) | ?
    WHERE $where ${skipIfUnchanged ? 'AND chapter_filter_override IS NOT ?' : ''}''', [
    value, MangaChapterFilterCodec.mihonMask(filter), MangaChapterFilterCodec.mihonBits(filter),
    ...args, if (skipIfUnchanged) value,
  ]);
  final select = 'SELECT id FROM manga WHERE $where';
  if (value == null) {
    batch.execute('INSERT OR IGNORE INTO manga_chapter_filter_reset(manga_id) $select', args);
  } else {
    batch.delete('manga_chapter_filter_reset', where: 'manga_id=($select)', whereArgs: args);
  }
}

String _chapterFilter(MangaChapterFilter filter) => [
  'manga_id=?',
  if (!filter.includeExcluded) _visible,
  if (filter.skipRead) 'is_read=0',
  if (filter.unread != MangaFilter.any)
    filter.unread == MangaFilter.include ? 'is_read=0' : 'is_read=1',
  if (filter.bookmarked != MangaFilter.any)
    filter.bookmarked == MangaFilter.include ? 'bookmark=1' : 'bookmark=0',
].join(' AND ');

String _chapterSort(MangaChapterFilter filter) => switch (filter.sort) {
  MangaChapterSort.sourceOrder => 'source_order',
  MangaChapterSort.number => 'chapter_number',
  MangaChapterSort.uploadDate => 'date_upload',
  MangaChapterSort.fetchDate => 'date_fetch',
};

MangaChapterRecord _chapterRecord(Map<String, Object?> row) =>
    MangaChapterRecord(
      id: row['id'] as int,
      mangaId: row['manga_id'] as int,
      data: chapterFromRow(row),
      offline: row['offline'] == 1,
      pageCount: row['page_count'] == 0 ? null : row['page_count'] as int?,
      pageNames: mangaRowStrings(row['page_names']),
    );

MangaChapterAnchor? _readerAnchor(
  Map<String, Object?> row,
  String revision,
  int pageCount,
) {
  final sequence = row['sequence'] as int?;
  if (sequence == null) return null;
  final page = row['page_index'] as int;
  final x = row['x'] as num, y = row['y'] as num;
  // 清单发生变化或坐标损坏时只恢复页码，保留序号以免旧写入覆盖新会话。
  if (revision != row['revision'] ||
      page < 0 ||
      page >= pageCount ||
      !(x >= 0 && x <= 1 && y >= 0 && y <= 1)) {
    return MangaChapterAnchor(
      pageIndex: (row['last_page_read'] as int).clamp(0, pageCount - 1),
      revision: revision,
      sequence: sequence,
    );
  }
  return MangaChapterAnchor(
    pageIndex: page,
    x: x.toDouble(),
    y: y.toDouble(),
    half: PageHalf.values.where((half) => half.name == row['half']).firstOrNull,
    revision: revision,
    sequence: sequence,
  );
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
