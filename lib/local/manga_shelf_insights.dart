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

const _updateOrder = 'chapter.date_fetch DESC,m.id ASC,chapter.chapter_number DESC,chapter.id DESC';

List<int> _updateWindow(int days, int beforeMs, {DateTime? day, MangaUpdateCursor? after}) {
  RangeError.checkValueInInterval(days, 1, 365, 'days');
  final today = _campusDay(DateTime.fromMillisecondsSinceEpoch(beforeMs, isUtc: true));
  var start = _dayStartMs(today.subtract(Duration(days: days - 1)));
  var end = beforeMs;
  if (day != null) {
    start = max(start, _dayStartMs(day));
    end = min(end, _dayStartMs(DateTime.utc(day.year, day.month, day.day + 1)) - 1);
  }
  // 续页也收紧 chapter_fetched 的索引上界，同毫秒的条目再按完整游标比较。
  if (after != null) end = min(end, after.fetchedAt);
  return [start, start, end];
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
        (SELECT last_export_at FROM manga_update_pref) AS exported''', _updateWindow(30, DateTime.now().millisecondsSinceEpoch));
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
    final rows = await _updateRows(days, DateTime.now().millisecondsSinceEpoch, limit: limit, offset: offset);
    return _updateEntries(rows);
  }

  Future<MangaUpdatesPageResult> recentUpdatesPage({
    int days = 30,
    int limit = 60,
    MangaUpdateFilter filter = const MangaUpdateFilter(),
    MangaUpdateCursor? after,
    int? beforeMs,
  }) async {
    _checkPage(0, limit);
    final before = beforeMs ?? DateTime.now().millisecondsSinceEpoch;
    final rows = await _updateRows(days, before, filter: filter, after: after, limit: limit + 1);
    final items = await _updateEntries(rows.take(limit));
    final more = rows.length > limit;
    return MangaUpdatesPageResult(
      items: items,
      beforeMs: before,
      hasMore: more,
      nextCursor: more ? MangaUpdateCursor(
        fetchedAt: items.last.fetchedAt,
        mangaId: items.last.mangaId,
        chapterNumber: items.last.chapterNumber,
        chapterId: items.last.chapterId,
      ) : null,
    );
  }

  Future<List<MangaUpdateEntry>> updatesForBookDay(
    DateTime campusDay,
    int mangaId, {
    int days = 30,
    MangaUpdateFilter filter = const MangaUpdateFilter(),
    int? beforeMs,
  }) async {
    final rows = await _updateRows(days, beforeMs ?? DateTime.now().millisecondsSinceEpoch,
        day: campusDay, mangaId: mangaId, filter: filter);
    return _updateEntries(rows);
  }

  Future<List<Map<String, Object?>>> _updateRows(
    int days,
    int beforeMs, {
    MangaUpdateFilter filter = const MangaUpdateFilter(),
    MangaUpdateCursor? after,
    int? limit,
    int offset = 0,
    DateTime? day,
    int? mangaId,
  }) {
    final category = filter.categoryId;
    final where = [
      if (mangaId != null) 'AND m.id=?',
      if (filter.unread || filter.started) 'AND chapter.is_read=0',
      if (filter.started) 'AND chapter.last_page_read>0',
      if (filter.downloaded) 'AND $mangaOfflineChapterSql',
      if (filter.bookmarked) 'AND chapter.bookmark=1',
      if (category == 0) "AND a.categories_csv='0'"
      else if (category != null) 'AND EXISTS(SELECT 1 FROM manga_category mc WHERE mc.manga_id=m.id AND mc.category_id=?)',
      if (filter.sourceId != null) 'AND m.source_id=?',
      if (after != null) '''
        AND (chapter.date_fetch<? OR (chapter.date_fetch=? AND
          (m.id>? OR (m.id=? AND (chapter.chapter_number<? OR (chapter.chapter_number=? AND chapter.id<?))))))''',
    ];
    // 先裁到本页主键，再取封面、来源与下载资格。整组只读指定书在该校园日内的章节。
    return raw.rawQuery('''
      SELECT m.id,m.source_id,m.title,m.cover_path,m.custom_cover_path,COALESCE(NULLIF(s.name,''),m.source_id) AS source_name,
        chapter.id AS chapter_id,chapter.name,chapter.is_read,chapter.date_fetch,chapter.chapter_number,
        chapter.bookmark,chapter.last_page_read,o.chapter_id IS NOT NULL AS offline,
        m.source_id<>'0' AND s.id IS NOT NULL AND o.chapter_id IS NULL AND chapter.content_access IN (0,1)
          AND EXISTS(SELECT 1 FROM remote_binding b WHERE b.manga_id=m.id AND b.chapter_id=chapter.id)
          AND EXISTS(SELECT 1 FROM $_boundSources r WHERE r.source_id=m.source_id) AS downloadable
      FROM (SELECT chapter.id $_updates ${where.join(' ')} ORDER BY $_updateOrder
        ${limit == null ? '' : 'LIMIT ?'} ${offset == 0 ? '' : 'OFFSET ?'}) selected
      CROSS JOIN chapter ON chapter.id=selected.id
      CROSS JOIN manga m ON m.id=chapter.manga_id
      LEFT JOIN source s ON s.id=m.source_id
      LEFT JOIN offline_chapter o ON o.chapter_id=chapter.id
      ORDER BY $_updateOrder''', [
      ..._updateWindow(days, beforeMs, day: day, after: after),
      ?mangaId,
      if (category != null && category != 0) category,
      ?filter.sourceId,
      if (after != null) ...[
        after.fetchedAt, after.fetchedAt, after.mangaId, after.mangaId,
        after.chapterNumber, after.chapterNumber, after.chapterId,
      ],
      ?limit,
      if (offset != 0) offset,
    ]);
  }

  Future<List<MangaUpdateEntry>> _updateEntries(Iterable<Map<String, Object?>> rows) {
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
        bookmarked: row['bookmark'] == 1,
        lastPageRead: row['last_page_read'] as int,
        downloadable: row['downloadable'] == 1,
        chapterNumber: (row['chapter_number'] as num).toDouble(),
        sourceId: row['source_id'] as String,
        sourceName: row['source_name'] as String,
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
