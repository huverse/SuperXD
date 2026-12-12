import 'package:sqflite/sqflite.dart';

import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/toolbox/toolbox_store.dart';

// 短视频自己的本机库 short_video.db：偏好（解析来源、参与自动解析的来源、历史开关）与解析历史。
// 以前这两张表在百宝箱框架库里，第一次打开时从框架库搬过来（见 ToolboxStore.legacyShortVideoData）。
class ShortVideoStore {
  ShortVideoStore._(this._database);
  final Database _database;
  final _preferences = <String, String>{};
  List<Map<String, Object?>> _recent = const [];
  bool _closed = false;

  static const historyLimit = 80;
  static const recentLimit = 5;
  static const historyLifetime = Duration(days: 30);

  String? peekPreference(String key) => _preferences[key];

  List<Map<String, Object?>> get recentHistory {
    if (_recent.isEmpty) return const [];
    final cutoff = DateTime.now().toUtc().subtract(historyLifetime).millisecondsSinceEpoch;
    return [for (final row in _recent) if ((row['created_at'] as int) >= cutoff) row];
  }

  static Future<ShortVideoStore> open(String path, {required ToolboxStore legacy}) async {
    // 单实例并回滚遗留的事务：退出再进入时接回旧引擎留下的连接（人工决策见 local/account_store.dart 的 open）。
    final store = ShortVideoStore._(
      await databaseFactory.openDatabase(
        path,
        options: OpenDatabaseOptions(version: 1, rollbackActiveTransactionOnOpen: true,
        onConfigure: (database) async {
          if (!campusIsOhos && path != inMemoryDatabasePath && !path.startsWith(':memory:')) {
            await database.rawQuery('PRAGMA journal_mode = WAL');
            await database.execute('PRAGMA synchronous = NORMAL');
          }
        },
        onCreate: (database, _) async {
          await database.execute('CREATE TABLE preferences (key TEXT PRIMARY KEY, value TEXT NOT NULL)');
          await database.execute(
            'CREATE TABLE parse_history (id TEXT PRIMARY KEY, source_url TEXT NOT NULL, provider_id TEXT NOT NULL, title TEXT NOT NULL, kind TEXT NOT NULL, created_at INTEGER NOT NULL)',
          );
          await database.execute('CREATE INDEX parse_history_time ON parse_history (created_at DESC, id DESC)');
        },
      )),
    );
    await store._migrate(legacy);
    for (final row in await store._database.query('preferences')) {
      store._preferences[row['key'] as String] = row['value'] as String;
    }
    // 先只读扫描一趟：未超上限且无过期记录时跳过两次 DELETE 写事务，避免每次冷启动冲刷 WAL 页。
    final cutoff = DateTime.now().toUtc().subtract(historyLifetime).millisecondsSinceEpoch;
    final loaded = await store._database.query(
      'parse_history',
      orderBy: 'created_at DESC, id DESC',
      limit: historyLimit + 1,
    );
    final needsPrune = loaded.length > historyLimit || loaded.any((row) => (row['created_at'] as int) < cutoff);
    if (needsPrune) {
      await _pruneHistory(store._database);
      store._recent = List<Map<String, Object?>>.unmodifiable(await store.history(limit: recentLimit));
    } else {
      store._recent = List<Map<String, Object?>>.unmodifiable(loaded.take(recentLimit));
    }
    return store;
  }

  // 先把旧行写进本库（已有的不覆盖），提交后才删框架库里的旧表：中途失败下次打开重搬，不丢也不重复。
  Future<void> _migrate(ToolboxStore legacy) async {
    final data = await legacy.legacyShortVideoData();
    if (data == null) return;
    final batch = _database.batch();
    for (final row in data.preferences) {
      batch.insert('preferences', {'key': row['key'], 'value': row['value']}, conflictAlgorithm: ConflictAlgorithm.ignore);
    }
    for (final row in data.history) {
      batch.insert('parse_history', row, conflictAlgorithm: ConflictAlgorithm.ignore);
    }
    await batch.commit(noResult: true);
    await legacy.dropLegacyShortVideoTables();
  }

  Future<String?> preference(String key) async {
    final cached = _preferences[key];
    if (cached != null) return cached;
    final loaded = (await _database.query('preferences', where: 'key = ?', whereArgs: [key], limit: 1)).firstOrNull?['value'] as String?;
    if (loaded != null) _preferences[key] = loaded;
    return loaded;
  }

  Future<void> setPreference(String key, String value) async {
    _preferences[key] = value;
    await _database.insert('preferences', {'key': key, 'value': value}, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  // [人工决策-2026-09-29 16:41:32] 历史默认开启：未设置视为开启，用户手动关闭的保持关闭；仅本机80条/30天；不保存签名媒体地址，删历史不删下载文件。
  Future<void> addHistory({
    required String id,
    required Uri sourceUrl,
    required String providerId,
    required String title,
    required String kind,
  }) async {
    if (await preference('history_enabled') == 'false') return;
    final nowMs = DateTime.now().toUtc().millisecondsSinceEpoch;
    final inserted = <String, Object?>{
      'id': id,
      'source_url': sourceUrl.toString(),
      'provider_id': providerId,
      'title': title,
      'kind': kind,
      'created_at': nowMs,
    };
    await _database.transaction((transaction) async {
      await transaction.insert('parse_history', inserted, conflictAlgorithm: ConflictAlgorithm.replace);
      await _pruneHistory(transaction);
    });
    final cutoff = nowMs - historyLifetime.inMilliseconds;
    _recent = List<Map<String, Object?>>.unmodifiable([
      Map<String, Object?>.unmodifiable(inserted),
      for (final row in _recent)
        if (row['id'] != id && (row['created_at'] as int) >= cutoff) row,
    ].take(recentLimit));
  }

  static Future<void> _pruneHistory(DatabaseExecutor database) async {
    await database.delete(
      'parse_history',
      where: 'created_at < ?',
      whereArgs: [DateTime.now().toUtc().subtract(historyLifetime).millisecondsSinceEpoch],
    );
    await database.rawDelete(
      'DELETE FROM parse_history WHERE id NOT IN (SELECT id FROM parse_history ORDER BY created_at DESC, id DESC LIMIT $historyLimit)',
    );
  }

  // 读取只做索引扫描过滤过期项，不在读路径触发 DELETE 写事务冲刷 WAL（清理已在打开与写入时完成）。
  Future<List<Map<String, Object?>>> history({int limit = historyLimit}) async {
    final cutoff = DateTime.now().toUtc().subtract(historyLifetime).millisecondsSinceEpoch;
    final capped = limit > historyLimit ? historyLimit : limit;
    final rows = await _database.query(
      'parse_history',
      where: 'created_at >= ?',
      whereArgs: [cutoff],
      orderBy: 'created_at DESC, id DESC',
      limit: capped,
    );
    if (limit >= recentLimit) _recent = List<Map<String, Object?>>.unmodifiable(rows.take(recentLimit));
    return rows;
  }

  Future<void> deleteHistory(String id) async {
    await _database.delete('parse_history', where: 'id = ?', whereArgs: [id]);
    if (_recent.any((row) => row['id'] == id)) {
      _recent = List<Map<String, Object?>>.unmodifiable(await history(limit: recentLimit));
    }
  }

  Future<void> clearHistory() async {
    await _database.delete('parse_history');
    _recent = const [];
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _database.close();
  }

  // 清除数据时用：关库并删掉库文件（含日志文件），下次打开是一份空库。
  Future<void> destroy() async {
    final path = _database.path;
    await close();
    await deleteDatabase(path);
  }
}
