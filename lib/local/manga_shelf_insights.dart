part of 'package:superxd/local/manga_database.dart';

const _sourceStateSchema = '''CREATE TABLE IF NOT EXISTS manga_source_state(
  instance_id TEXT PRIMARY KEY NOT NULL, pinned INTEGER NOT NULL DEFAULT 0,
  last_used INTEGER NOT NULL DEFAULT 0
)''';

// [人工决策-2026-12-19 18:48:53] 保留 v7 的 WebDAV 校验信息，书架变更从 v8 起升级。
// 旧撤销快照没有可靠时间，保持 0，仍按原自增主键逆序列出。
const _shelfColumns = {
  'manga_pref': ["downloaded TEXT NOT NULL DEFAULT 'any'", 'downloaded_only INTEGER NOT NULL DEFAULT 0'],
  'manga_update_pref': ['last_checked_at INTEGER NOT NULL DEFAULT 0', 'last_export_at INTEGER NOT NULL DEFAULT 0'],
  'manga_migration_log': ['migrated_at INTEGER NOT NULL DEFAULT 0'],
};

Future<void> _addShelfColumns(DatabaseExecutor db) async {
  final batch = db.batch();
  for (final MapEntry(key: table, value: definitions) in _shelfColumns.entries) {
    final rows = await db.rawQuery("SELECT name FROM pragma_table_info('$table')");
    final existing = rows.map((row) => row['name']).toSet();
    for (final definition in definitions) {
      if (!existing.contains(definition.split(' ').first)) {
        batch.execute('ALTER TABLE $table ADD COLUMN $definition');
      }
    }
  }
  await batch.commit(noResult: true);
}

// 首次入架抓到的目录时间等于 favorite_at，不能算新章。更新流与角标共用同一可见范围。
// 先按摘要筛出书，再按书和抓取时刻在 chapter_fetched 中限范围读取。
const _updates = '''
  FROM manga m JOIN manga_library_summary a ON a.manga_id=m.id
  CROSS JOIN chapter INDEXED BY chapter_fetched ON chapter.manga_id=m.id
  WHERE m.favorite=1 AND m.favorite_at>0 AND a.chapter_fetched_at>m.favorite_at
    AND a.chapter_fetched_at>=? AND chapter.date_fetch BETWEEN MAX(?,m.favorite_at+1) AND ?
    AND $_visible''';

List<int> _updateWindow(int days) {
  RangeError.checkValueInInterval(days, 1, 365, 'days');
  final now = campusInstant();
  final first = DateTime.utc(now.year, now.month, now.day - days + 1);
  final start = campusMoment(formatCampusDate(first), 0).millisecondsSinceEpoch;
  return [start, start, now.millisecondsSinceEpoch];
}

extension MangaShelfInsights on MangaDatabase {
  Future<MangaModuleOverview> overview() async {
    final batch = raw.batch();
    batch.rawQuery('''
      SELECT (SELECT COUNT(*) FROM manga WHERE favorite=1) AS total,
        (SELECT COUNT(*) $_updates AND a.unread_count>0 AND chapter.is_read=0) AS unread,
        (SELECT last_checked_at FROM manga_update_pref) AS checked,
        (SELECT last_status FROM manga_sync_state) AS sync_status,
        (SELECT last_synced_at FROM manga_sync_state) AS synced,
        (SELECT last_export_at FROM manga_update_pref) AS exported''', _updateWindow(30));
    batch.rawQuery('''
      SELECT c.id,COALESCE(n.books,0) AS books FROM category c LEFT JOIN (
        SELECT COALESCE(mc.category_id,0) AS id,COUNT(*) AS books FROM manga m
        LEFT JOIN manga_category mc ON mc.manga_id=m.id WHERE m.favorite=1 GROUP BY 1
      ) n ON n.id=c.id''');
    batch.query('manga_source_state', columns: ['instance_id'], where: 'pinned=1');
    batch.query(
      'manga_source_state',
      columns: ['instance_id'],
      where: 'last_used>0',
      orderBy: 'last_used DESC, instance_id',
      limit: 5,
    );
    final result = await batch.commit();
    List<Map<String, Object?>> rows(int index) => result[index] as List<Map<String, Object?>>;
    final row = rows(0).single;
    return MangaModuleOverview(
      totalCount: row['total'] as int,
      categoryCounts: {for (final row in rows(1)) row['id'] as int: row['books'] as int},
      lastCheckedAt: row['checked'] as int? ?? 0,
      lastSyncedAt: row['synced'] as int? ?? 0,
      syncConflict: row['sync_status'] == MangaSyncStatus.conflict.name,
      lastExportAt: row['exported'] as int? ?? 0,
      unreadUpdates: row['unread'] as int,
      pinnedSourceIds: {for (final row in rows(2)) row['instance_id'] as String},
      recentSourceIds: [for (final row in rows(3)) row['instance_id'] as String],
    );
  }

  Future<void> recordBackupExport() => _recordTime('last_export_at');

  Future<void> recordLibraryCheck() => _recordTime('last_checked_at');

  Future<void> _recordTime(String field) => raw.execute(
    'INSERT INTO manga_update_pref(id,$field) VALUES(1,?) ON CONFLICT(id) DO UPDATE SET $field=excluded.$field',
    [DateTime.now().toUtc().millisecondsSinceEpoch],
  );

  Future<List<MangaUpdateEntry>> recentUpdates({int days = 30, int offset = 0, int limit = 60}) async {
    _checkPage(offset, limit);
    final rows = await raw.rawQuery('''
      SELECT m.id, m.source_id, m.title, m.cover_path, m.custom_cover_path,
        chapter.id AS chapter_id, chapter.name, chapter.is_read, chapter.date_fetch,
        EXISTS(SELECT 1 FROM offline_chapter o WHERE o.chapter_id=chapter.id) AS offline
      $_updates
      ORDER BY chapter.date_fetch DESC,m.id,chapter.chapter_number DESC,chapter.id DESC LIMIT ? OFFSET ?''',
      [..._updateWindow(days), limit, offset],
    );
    final covers = <int, Future<String?>>{};
    return Future.wait(rows.map((row) async {
      final id = row['id'] as int;
      return MangaUpdateEntry(
        mangaId: id,
        chapterId: row['chapter_id'] as int,
        title: row['title'] as String,
        chapterName: row['name'] as String,
        fetchedAt: row['date_fetch'] as int,
        coverPath: await covers.putIfAbsent(id, () => mangaCoverPath(baseDirectory, row)),
        read: row['is_read'] == 1,
        offline: row['offline'] == 1,
        local: row['source_id'] == '0',
      );
    }));
  }

  Future<List<MangaSourceGroup>> librarySources() async {
    final rows = await raw.rawQuery('''
      SELECT m.source_id,COALESCE(NULLIF(s.name,''),m.source_id) AS name,COUNT(*) AS books
      FROM manga m LEFT JOIN source s ON s.id=m.source_id
      WHERE m.favorite=1 GROUP BY m.source_id ORDER BY name COLLATE NOCASE,m.source_id''');
    return [
      for (final row in rows)
        MangaSourceGroup(
          sourceId: MihonSourceId.parse(row['source_id'] as String),
          name: row['name'] as String,
          count: row['books'] as int,
        ),
    ];
  }

  Future<List<MangaMigrationRecord>> migrationHistory() async {
    final rows = await raw.rawQuery('''
      SELECT l.id,l.original_id,l.target_id,l.migrated_at,a.title,
        COALESCE(NULLIF(s.name,''),a.source_id) AS old_source,
        COALESCE(NULLIF(t.name,''),b.source_id) AS new_source
      FROM manga_migration_log l JOIN manga a ON a.id=l.original_id JOIN manga b ON b.id=l.target_id
      LEFT JOIN source s ON s.id=a.source_id LEFT JOIN source t ON t.id=b.source_id
      ORDER BY l.id DESC LIMIT 10''');
    return [
      for (final row in rows)
        MangaMigrationRecord(
          migrationId: row['id'] as int,
          originalId: row['original_id'] as int,
          targetId: row['target_id'] as int,
          title: row['title'] as String,
          fromSource: row['old_source'] as String,
          toSource: row['new_source'] as String,
          migratedAt: row['migrated_at'] as int,
        ),
    ];
  }

  Future<Set<String>> pinnedSources() async => {
    for (final row in await raw.query('manga_source_state', columns: ['instance_id'], where: 'pinned=1'))
      row['instance_id'] as String,
  };

  Future<void> setSourcePinned(String instanceId, bool pinned) =>
      _saveSourceState(instanceId, pinned: pinned);

  Future<void> touchSource(String instanceId) async {
    if ((await readerPreferences()).incognito) return;
    await _saveSourceState(instanceId);
  }

  Future<void> _saveSourceState(String instanceId, {bool? pinned}) => raw.transaction((tx) async {
    // 清除后迟到的请求不能重建孤立状态。鸿蒙 INSERT 返回行号，不以其判断影响行数。
    if (instanceId != 'local') {
      final found = await tx.rawQuery('''
        SELECT 1 FROM remote_source WHERE instance_id=?
        UNION ALL SELECT 1 FROM manga_plugin_source WHERE instance_id=? LIMIT 1''', [instanceId, instanceId]);
      if (found.isEmpty) throw StateError('图源不存在');
    }
    // 同一毫秒内按使用先后递增，保存置顶时保留使用顺序，反之亦然。
    final field = pinned == null ? 'last_used' : 'pinned';
    final value = pinned == null ? 'MAX(?,COALESCE((SELECT MAX(last_used)+1 FROM manga_source_state),0))' : '?';
    await tx.execute(
      '''
      INSERT INTO manga_source_state(instance_id,$field) VALUES(?,$value)
      ON CONFLICT(instance_id) DO UPDATE SET $field=excluded.$field''',
      [instanceId, pinned == null ? DateTime.now().toUtc().millisecondsSinceEpoch : pinned ? 1 : 0],
    );
  });
}
