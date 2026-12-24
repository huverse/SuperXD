import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/campus_platform.dart';

/// 一个设备一份动漫库。工作区负责分配物理路径、共享连接和清理目录。
final class AnimeDatabase {
  AnimeDatabase(this.dbPath);

  static const version = 3;
  final String dbPath;
  Database? _database;
  Database get raw => _database ?? (throw StateError('动漫库尚未打开'));

  Future<void> open() async {
    _database ??= await databaseFactory.openDatabase(
      dbPath,
      options: OpenDatabaseOptions(
        version: version,
        rollbackActiveTransactionOnOpen: true,
        onConfigure: (db) async {
          // sqflite_ohos 交给 RDB 管理日志和同步策略。
          if (campusIsOhos || dbPath.startsWith(inMemoryDatabasePath)) return;
          await db.rawQuery('PRAGMA journal_mode = WAL');
          await db.execute('PRAGMA synchronous = NORMAL');
        },
        onCreate: (db, _) async {
          final batch = db.batch();
          for (final sql in _schema) {
            batch.execute(sql);
          }
          await batch.commit(noResult: true);
        },
        onUpgrade: (db, from, _) async {
          if (from < 2) {
            for (final sql in _syncSchema) {
              await db.execute(sql);
            }
          }
          if (from < 3) {
            await db.execute("ALTER TABLE anime_follow ADD COLUMN custom_group TEXT NOT NULL DEFAULT ''");
            await db.execute('ALTER TABLE anime_progress ADD COLUMN last_played_at INTEGER');
            await db.execute('ALTER TABLE anime_progress ADD COLUMN next_episode_id TEXT');
            await db.execute('ALTER TABLE anime_episode ADD COLUMN bangumi_episode_id INTEGER');
            await db.execute('ALTER TABLE anime_progress ADD COLUMN playback_completed INTEGER NOT NULL DEFAULT 0');
            await db.execute('UPDATE anime_progress SET playback_completed=completed');
            await _backfill(db, 'anime_follow');
            await _backfill(db, 'anime_progress');
            await _backfill(db, 'anime_episode');
            for (final sql in _historyAndSyncSchema) {
              await db.execute(sql);
            }
          }
        },
      ),
    );
  }

  // 旧版只在 JSON 里保留分组、分集编号和进度来源。与普通读取共用旧记录判定，按 rowid
  // 分批补索引列，避免鸿蒙 RDB 与 Android 11 依赖额外的 JSON 函数。
  static Future<void> _backfill(Database db, String table) async {
    var cursor = 0;
    const limit = 256;
    while (true) {
      final rows = await db.rawQuery(
        'SELECT rowid AS rid, data FROM $table WHERE rowid > ? ORDER BY rowid LIMIT ?',
        [cursor, limit],
      );
      if (rows.isEmpty) return;
      final batch = db.batch();
      for (final row in rows) {
        final data = jsonDecode(row['data'] as String) as Map<String, Object?>;
        if (table == 'anime_follow') {
          final group = data['customGroup'];
          if (group is String && group.isNotEmpty) {
            batch.rawUpdate('UPDATE anime_follow SET custom_group=? WHERE rowid=?', [group, row['rid']]);
          }
        } else if (table == 'anime_episode') {
          final id = data['bangumiEpisodeId'];
          if (id is int && id > 0) {
            batch.rawUpdate('UPDATE anime_episode SET bangumi_episode_id=? WHERE rowid=?', [id, row['rid']]);
          }
        } else {
          final played = AnimeWatchProgress.fromJson(data).lastPlayedAt;
          if (played != null) {
            batch.rawUpdate('UPDATE anime_progress SET last_played_at=? WHERE rowid=?', [
              played.microsecondsSinceEpoch, row['rid'],
            ]);
          }
        }
      }
      if (batch.length > 0) await batch.commit(noResult: true);
      if (rows.length < limit) return;
      cursor = rows.last['rid'] as int;
    }
  }

  Future<void> close() async {
    await _database?.close();
    _database = null;
  }
}

// 身份、检索和排序字段单独建列，其余模型数据随单行保存，不要求 SQLite 支持 JSON 函数。
const _schema = [
  '''CREATE TABLE anime_subject (
    subject_id TEXT PRIMARY KEY NOT NULL, title TEXT NOT NULL, rating REAL NOT NULL,
    air_date INTEGER, updated_at INTEGER NOT NULL, search TEXT NOT NULL, data TEXT NOT NULL
  )''',
  '''CREATE TABLE anime_season (
    subject_id TEXT NOT NULL, season_id TEXT NOT NULL, season_number INTEGER NOT NULL, data TEXT NOT NULL,
    PRIMARY KEY(subject_id, season_id)
  )''',
  'CREATE INDEX anime_season_order ON anime_season(subject_id, season_number, season_id)',
  '''CREATE TABLE anime_episode (
    subject_id TEXT NOT NULL, episode_id TEXT NOT NULL, season_id TEXT NOT NULL, sort_order INTEGER NOT NULL,
    data TEXT NOT NULL, bangumi_episode_id INTEGER, PRIMARY KEY(subject_id, episode_id)
  )''',
  'CREATE INDEX anime_episode_order ON anime_episode(subject_id, sort_order, episode_id)',
  'CREATE INDEX anime_season_episode_order ON anime_episode(subject_id, season_id, sort_order, episode_id)',
  '''CREATE TABLE anime_follow (
    subject_id TEXT PRIMARY KEY NOT NULL, status TEXT NOT NULL, updated_at INTEGER NOT NULL,
    search TEXT NOT NULL, data TEXT NOT NULL, custom_group TEXT NOT NULL DEFAULT ''
  )''',
  'CREATE INDEX anime_follow_recent ON anime_follow(updated_at DESC, subject_id)',
  'CREATE INDEX anime_follow_group ON anime_follow(status, updated_at DESC, subject_id)',
  '''CREATE TABLE anime_progress (
    subject_id TEXT NOT NULL, episode_id TEXT NOT NULL, updated_at INTEGER NOT NULL,
    completed INTEGER NOT NULL, search TEXT NOT NULL, data TEXT NOT NULL,
    last_played_at INTEGER, next_episode_id TEXT, playback_completed INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY(subject_id, episode_id)
  )''',
  'CREATE INDEX anime_progress_recent ON anime_progress(updated_at DESC, subject_id, episode_id)',
  'CREATE INDEX anime_progress_completed ON anime_progress(completed) WHERE completed=1',
  '''CREATE TABLE anime_segment (
    subject_id TEXT NOT NULL, season_id TEXT NOT NULL, cut_key TEXT NOT NULL, data TEXT NOT NULL,
    PRIMARY KEY(subject_id, season_id, cut_key)
  )''',
  '''CREATE TABLE anime_source_binding (
    subject_id TEXT NOT NULL, source_id TEXT NOT NULL, data TEXT NOT NULL,
    PRIMARY KEY(subject_id, source_id)
  )''',
  '''CREATE TABLE anime_route_stat (
    source_id TEXT NOT NULL, road_key TEXT NOT NULL, data TEXT NOT NULL,
    PRIMARY KEY(source_id, road_key)
  )''',
  '''CREATE TABLE anime_danmaku_map (
    subject_id TEXT NOT NULL, episode_id TEXT NOT NULL, data TEXT NOT NULL,
    PRIMARY KEY(subject_id, episode_id)
  )''',
  'CREATE TABLE anime_shield_rule (rule_id TEXT PRIMARY KEY NOT NULL, data TEXT NOT NULL)',
  '''CREATE TABLE anime_search_history (
    keyword TEXT PRIMARY KEY NOT NULL, updated_at INTEGER NOT NULL, data TEXT NOT NULL
  )''',
  'CREATE INDEX anime_search_recent ON anime_search_history(updated_at DESC, keyword)',
  'CREATE TABLE anime_plugin_repo (repo_id TEXT PRIMARY KEY NOT NULL, data TEXT NOT NULL)',
  'CREATE TABLE anime_rule (rule_id TEXT PRIMARY KEY NOT NULL, data TEXT NOT NULL)',
  'CREATE TABLE anime_setting (id INTEGER PRIMARY KEY CHECK(id=1), data TEXT NOT NULL)',
  ..._syncSchema,
  ..._historyAndSyncSchema,
];

const _historyAndSyncSchema = [
  'CREATE INDEX anime_episode_bangumi ON anime_episode(subject_id, bangumi_episode_id)',
  'CREATE INDEX anime_follow_custom_group ON anime_follow(custom_group, subject_id)',
  '''CREATE INDEX anime_progress_played ON anime_progress(last_played_at DESC, subject_id, episode_id)
     WHERE last_played_at IS NOT NULL''',
  '''CREATE INDEX anime_progress_subject_played ON anime_progress(subject_id, playback_completed, last_played_at DESC, episode_id)
     WHERE last_played_at IS NOT NULL''',
  '''CREATE TABLE anime_sync_tombstone (
    kind TEXT NOT NULL, subject_id TEXT NOT NULL, episode_id TEXT NOT NULL, updated_at INTEGER NOT NULL,
    PRIMARY KEY(kind, subject_id, episode_id)
  )''',
  'CREATE INDEX anime_sync_tombstone_recent ON anime_sync_tombstone(updated_at DESC, kind, subject_id, episode_id)',
];

const _syncSchema = [
  'CREATE TABLE anime_sync_state (id INTEGER PRIMARY KEY CHECK(id=1), data TEXT NOT NULL)',
  '''CREATE TABLE anime_sync_pending (
    kind TEXT NOT NULL, id TEXT NOT NULL, data TEXT NOT NULL, PRIMARY KEY(kind, id)
  )''',
];
