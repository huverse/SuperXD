import 'package:sqflite/sqflite.dart';

import 'package:superxd/domain/campus_platform.dart';

/// 一个设备一份动漫库。工作区负责分配物理路径、共享连接和清理目录。
final class AnimeDatabase {
  AnimeDatabase(this.dbPath);

  static const version = 2;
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
        },
      ),
    );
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
    data TEXT NOT NULL, PRIMARY KEY(subject_id, episode_id)
  )''',
  'CREATE INDEX anime_episode_order ON anime_episode(subject_id, sort_order, episode_id)',
  'CREATE INDEX anime_season_episode_order ON anime_episode(subject_id, season_id, sort_order, episode_id)',
  '''CREATE TABLE anime_follow (
    subject_id TEXT PRIMARY KEY NOT NULL, status TEXT NOT NULL, updated_at INTEGER NOT NULL,
    search TEXT NOT NULL, data TEXT NOT NULL
  )''',
  'CREATE INDEX anime_follow_recent ON anime_follow(updated_at DESC, subject_id)',
  'CREATE INDEX anime_follow_group ON anime_follow(status, updated_at DESC, subject_id)',
  '''CREATE TABLE anime_progress (
    subject_id TEXT NOT NULL, episode_id TEXT NOT NULL, updated_at INTEGER NOT NULL,
    completed INTEGER NOT NULL, search TEXT NOT NULL, data TEXT NOT NULL,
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
];

const _syncSchema = [
  'CREATE TABLE anime_sync_state (id INTEGER PRIMARY KEY CHECK(id=1), data TEXT NOT NULL)',
  '''CREATE TABLE anime_sync_pending (
    kind TEXT NOT NULL, id TEXT NOT NULL, data TEXT NOT NULL, PRIMARY KEY(kind, id)
  )''',
];
