part of 'package:superxd/local/manga_database.dart';

const _verificationColumn = 'verification TEXT';
const _legacyManualVerify = '{"legacyManualVerify":true}';

const _m5Schema = [
  '''CREATE TABLE IF NOT EXISTS manga_reading_daily(
    day TEXT PRIMARY KEY NOT NULL, duration_ms INTEGER NOT NULL, pages_read INTEGER NOT NULL,
    chapters_completed INTEGER NOT NULL, sessions INTEGER NOT NULL
  )''',
  // 只在首次写入新日期时检查上限，日内累计不扫描其它日期。
  '''CREATE TRIGGER IF NOT EXISTS manga_daily_limit AFTER INSERT ON manga_reading_daily BEGIN
    DELETE FROM manga_reading_daily WHERE day <= (
      SELECT day FROM manga_reading_daily ORDER BY day DESC LIMIT 1 OFFSET 366
    );
  END''',
  '''CREATE TABLE IF NOT EXISTS manga_maintenance_pref(
    id INTEGER PRIMARY KEY CHECK(id=1), auto_track INTEGER NOT NULL,
    settings TEXT NOT NULL, update_cursor INTEGER NOT NULL DEFAULT 0
  )''',
  '''CREATE TABLE IF NOT EXISTS manga_track_intent(
    manga_id INTEGER NOT NULL, tracker_id INTEGER NOT NULL, target_chapter REAL NOT NULL,
    state TEXT NOT NULL CHECK(state IN ('pending','unknown','failed')),
    $_verificationColumn, updated_at INTEGER NOT NULL, PRIMARY KEY(manga_id,tracker_id)
  )''',
  '''CREATE INDEX IF NOT EXISTS manga_intent_queue ON manga_track_intent(updated_at,manga_id,tracker_id)
    WHERE state<>'failed' ''',
  '''CREATE TRIGGER IF NOT EXISTS manga_rebind_intent AFTER UPDATE OF media_id,media_id_int ON manga_track
    WHEN COALESCE(NULLIF(CAST(OLD.media_id_int AS TEXT),'0'),OLD.media_id,'0')
      <> COALESCE(NULLIF(CAST(NEW.media_id_int AS TEXT),'0'),NEW.media_id,'0') BEGIN
    DELETE FROM manga_track_intent WHERE manga_id=OLD.manga_id AND tracker_id=OLD.tracker_id;
  END''',
  '''CREATE TRIGGER IF NOT EXISTS manga_unlink_intent AFTER DELETE ON manga_track BEGIN
    DELETE FROM manga_track_intent WHERE manga_id=OLD.manga_id AND tracker_id=OLD.tracker_id;
  END''',
];

const _addDaily = '''
  INSERT INTO manga_reading_daily(day,duration_ms,pages_read,chapters_completed,sessions) VALUES(?,?,?,?,?)
  ON CONFLICT(day) DO UPDATE SET duration_ms=duration_ms+excluded.duration_ms,
    pages_read=pages_read+excluded.pages_read, chapters_completed=chapters_completed+excluded.chapters_completed,
    sessions=sessions+excluded.sessions''';

String _readingDay(int ms) => formatCampusDate(campusInstant(DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true)));

// 旧历史每章只有累计时长和最后一次阅读时间，只能归入最后阅读日。
Future<void> _backfillDaily(Database db) async {
  if ((await db.query('manga_reading_daily', limit: 1)).isNotEmpty) return;
  var cursor = 0;
  const size = 256;
  while (true) {
    final rows = await db.rawQuery(
      '''
      SELECT h.chapter_id,h.read_at,h.read_duration,c.last_page_read,c.is_read
      FROM history h LEFT JOIN chapter c ON c.id=h.chapter_id
      WHERE h.chapter_id>? AND h.read_at>0 ORDER BY h.chapter_id LIMIT ?''',
      [cursor, size],
    );
    if (rows.isEmpty) return;
    final daily = <String, List<int>>{};
    for (final row in rows) {
      final day = _readingDay(row['read_at'] as int);
      final totals = daily.putIfAbsent(day, () => [0, 0, 0, 0]);
      totals[0] += max(0, row['read_duration'] as int);
      totals[1] += max(0, row['last_page_read'] as int? ?? 0) + 1;
      totals[2] += row['is_read'] == 1 ? 1 : 0;
      totals[3]++;
    }
    final batch = db.batch();
    for (final entry in daily.entries) {
      batch.execute(_addDaily, [entry.key, ...entry.value]);
    }
    await batch.commit(noResult: true);
    if (rows.length < size) return;
    cursor = rows.last['chapter_id'] as int;
  }
}

String _mergeIntent({bool replaceTarget = false}) =>
    '''
  ON CONFLICT(manga_id,tracker_id) DO UPDATE SET
    target_chapter=${replaceTarget ? 'excluded.target_chapter' : 'MAX(target_chapter,excluded.target_chapter)'},
    updated_at=excluded.updated_at,
    verification=CASE WHEN excluded.state='pending' THEN verification ELSE excluded.verification END,
    state=CASE WHEN state='unknown' AND excluded.state='pending' THEN state ELSE excluded.state END''';

final _directTrackerIds = MangaTrackerProvider.values.where((p) => p.supportsAuth).map((p) => p.syncId).join(',');

void _recordDailyProgress(Batch batch, MangaReaderProgressCommit commit, Map<String, Object?> old) {
  final completed = commit.completed && old['is_read'] == 0;
  final first = (old['read_at'] as int? ?? 0) == 0;
  final delta = commit.anchor.pageIndex - (old['last_page_read'] as int);
  final pages = max(first || completed ? 1 : 0, delta);
  final session = first || commit.readDuration > 0;
  if (commit.readAt > 0 && (pages > 0 || session)) {
    batch.execute(_addDaily, [
      _readingDay(commit.readAt),
      commit.readDuration,
      pages,
      completed ? 1 : 0,
      session ? 1 : 0,
    ]);
  }
  final number = old['chapter_number'] as num;
  if (completed && number.isFinite && number >= 0) {
    batch.execute(
      '''
      INSERT INTO manga_track_intent(manga_id,tracker_id,target_chapter,state,updated_at)
      SELECT manga_id,tracker_id,?,'pending',? FROM manga_track
      WHERE manga_id=? AND tracker_id IN ($_directTrackerIds)
        AND EXISTS (SELECT 1 FROM manga_maintenance_pref WHERE id=1 AND auto_track=1)
      ${_mergeIntent()}''',
      [number, commit.readAt, old['manga_id']],
    );
  }
}

// 日期为 null 表示未提交，空串表示明确清空。核对的章号不随在途阅读推进。
typedef MangaTrackerVerification = ({
  double chapter, String? start, String? finish, int? status, double? score, bool? private,
});

typedef MangaTrackerIntent = ({
  int mangaId, int trackerId, double targetChapter, MangaTrackerSyncState state, MangaTrackerVerification? verification,
  bool legacyManualVerify,
});

extension MangaM5Database on MangaDatabase {
  Future<MangaStatsSummary> statsSummary() async {
    final row = (await raw.rawQuery('''
      SELECT COUNT(*) AS books,
        COUNT(CASE WHEN s.total_count>0 AND s.unread_count=0 THEN 1 END) AS finished,
        COALESCE(SUM(s.total_count),0) AS chapters,
        COALESCE(SUM(s.read_count),0) AS read_chapters
      FROM manga m LEFT JOIN manga_library_summary s ON s.manga_id=m.id
      WHERE m.favorite=1''')).single;
    return MangaStatsSummary(
      books: row['books'] as int,
      finished: row['finished'] as int,
      chapters: row['chapters'] as int,
      readChapters: row['read_chapters'] as int,
    );
  }

  Future<DateTime?> lastBackupExport() async {
    final rows = await raw.query('manga_update_pref', columns: ['last_export_at'], where: 'id=1');
    final ms = rows.firstOrNull?['last_export_at'] as int? ?? 0;
    return ms > 0 ? DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true) : null;
  }

  Future<DateTime?> lastSidecarExport() async {
    final value = (await MangaDatabase._moduleJson(raw))[_sidecarExportKey];
    if (value == null) return null;
    final date = value is String ? DateTime.tryParse(value) : null;
    if (date == null || !date.isUtc) throw const FormatException('侧车导出时间损坏');
    return date;
  }

  Future<void> recordSidecarExport() => raw.transaction((tx) async {
    final data = await MangaDatabase._moduleJson(tx);
    data[_sidecarExportKey] = DateTime.now().toUtc().toIso8601String();
    await MangaDatabase._saveModuleJson(tx, data);
  });

  Future<MangaReadingHeatmap> readingHeatmap(DateTime now, {int days = 366}) async {
    final count = days.clamp(1, 366);
    final today = campusInstant(now);
    final day = formatCampusDate(today);
    // UTC 仅用于无时区的公历加减，起点取校园日历。
    final start = DateTime.utc(today.year, today.month, today.day - count + 1);
    final rows = await raw.query(
      'manga_reading_daily',
      where: 'day BETWEEN ? AND ?',
      whereArgs: [formatCampusDate(start), day],
      limit: count,
    );
    final byDay = {for (final row in rows) row['day'] as String: row};
    var duration = 0, pages = 0, completed = 0, active = 0, current = 0, longest = 0;
    final grid = <MangaDailyReading>[];
    for (var i = 0; i < count; i++) {
      final date = formatCampusDate(start.add(Duration(days: i)));
      final row = byDay[date];
      if (row == null) {
        current = 0;
        grid.add(MangaDailyReading(day: date));
        continue;
      }
      final ms = row['duration_ms'] as int;
      final read = row['pages_read'] as int;
      final chapters = row['chapters_completed'] as int;
      final minutes = ms ~/ Duration.millisecondsPerMinute;
      final level = switch ((minutes, read, chapters)) {
        (>= 60, _, _) || (_, >= 120, _) || (_, _, >= 6) => 4,
        (>= 30, _, _) || (_, >= 60, _) || (_, _, >= 3) => 3,
        (>= 10, _, _) || (_, >= 20, _) || (_, _, >= 1) => 2,
        _ => 1,
      };
      grid.add(
        MangaDailyReading(
          day: date,
          durationMs: ms,
          pagesRead: read,
          chaptersCompleted: chapters,
          sessions: row['sessions'] as int,
          level: level,
        ),
      );
      duration += ms;
      pages += read;
      completed += chapters;
      active++;
      longest = max(longest, ++current);
    }
    return MangaReadingHeatmap(
      days: List.unmodifiable(grid),
      generatedDay: day,
      totalDurationMs: duration,
      totalPagesRead: pages,
      totalChaptersCompleted: completed,
      activeDays: active,
      currentStreak: current,
      longestStreak: longest,
    );
  }

  Future<int> highestChapterId() async =>
      (await raw.rawQuery('SELECT MAX(id) FROM chapter')).single.values.single as int? ?? 0;

  Future<List<int>> newChapterIds(int mangaId, int afterId, {int limit = 20}) async {
    final rows = await raw.rawQuery(
      '''
      SELECT c.id FROM remote_binding b JOIN chapter c ON c.id=b.chapter_id
      WHERE b.manga_id=? AND b.chapter_id>? AND c.is_read=0 AND c.content_access IN (0,1)
        AND NOT EXISTS (SELECT 1 FROM offline_chapter WHERE chapter_id=c.id)
        AND NOT EXISTS (SELECT 1 FROM download_task WHERE chapter_id=c.id)
      ORDER BY b.chapter_id LIMIT ?''',
      [mangaId, afterId, limit.clamp(1, 100)],
    );
    return [for (final row in rows) row['id'] as int];
  }

  Future<int> maintenanceCursor() async =>
      (await raw.query(
            'manga_maintenance_pref',
            columns: ['update_cursor'],
            where: 'id=1',
          )).firstOrNull?['update_cursor']
          as int? ??
      0;

  Future<MangaMaintenancePreferences> maintenancePreferences() => _readPreferences(raw);

  static Future<MangaMaintenancePreferences> _readPreferences(DatabaseExecutor db) async {
    final row = (await db.rawQuery('''
      SELECT (SELECT settings FROM manga_maintenance_pref WHERE id=1) AS settings,
        (SELECT auto_sync_enabled FROM manga_sync_state WHERE id=1) AS enabled,
        (SELECT last_synced_at FROM manga_sync_state WHERE id=1) AS synced
      ''')).single;
    final ms = row['synced'] as int? ?? 0;
    return MangaMaintenancePreferences.fromJson({
      ...jsonDecode(row['settings'] as String? ?? '{}') as Map<String, Object?>,
      'autoSyncEnabled': row['enabled'] == 1,
      'lastSyncedAt': ms > 0 ? DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true).toIso8601String() : null,
    });
  }

  Future<void> saveMaintenancePreferences(MangaMaintenancePreferences prefs) => _writePreferences(raw, prefs);

  static Future<void> _writePreferences(DatabaseExecutor db, MangaMaintenancePreferences prefs, {int? cursor}) =>
      db.execute(
        '''
        INSERT INTO manga_maintenance_pref(id,auto_track,settings,update_cursor) VALUES(1,?,?,COALESCE(?,0))
        ON CONFLICT(id) DO UPDATE SET auto_track=excluded.auto_track, settings=excluded.settings,
          update_cursor=COALESCE(?,update_cursor)''',
        [prefs.autoTrack ? 1 : 0, jsonEncode(prefs.toJson()), cursor, cursor],
      );

  Future<MangaMaintenancePreferences> recordMaintenanceRun({
    DateTime? lastUpdateAt,
    DateTime? lastTrackAt,
    DateTime? lastBackupAt,
    required String lastSummary,
    int? updateCursor,
  }) => raw.transaction((tx) async {
    final prefs = (await _readPreferences(tx)).copyWith(
      lastUpdateAt: lastUpdateAt,
      lastTrackAt: lastTrackAt,
      lastBackupAt: lastBackupAt,
      lastSummary: lastSummary,
    );
    await _writePreferences(tx, prefs, cursor: updateCursor);
    return prefs;
  });

  Future<List<MangaTrackerEntryView>> trackerEntries(int mangaId) async {
    final rows = await raw.rawQuery(
      '''
      SELECT t.*, i.state, i.verification=? AS legacy_manual_verify
      FROM manga_track t LEFT JOIN manga_track_intent i USING(manga_id,tracker_id)
      WHERE t.manga_id=? AND t.tracker_id BETWEEN 1 AND 12 ORDER BY t.tracker_id''',
      [_legacyManualVerify, mangaId],
    );
    DateTime? date(int value) =>
        value > 0 && value <= 8640000000000000 ? DateTime.fromMillisecondsSinceEpoch(value, isUtc: true) : null;
    return rows.map((row) {
      final track = trackFromRow(row);
      final provider = MangaTrackerProvider.fromSyncId(track.syncId)!;
      // 仅规范化追踪页的投影。旧库和标准备份保留原始链接与媒体编号字段。
      final baka = provider == MangaTrackerProvider.mangaBaka;
      final id = baka && track.effectiveMediaId == 0 ? mangaBakaMediaId(track.trackingUrl) ?? 0 : track.effectiveMediaId;
      return MangaTrackerEntryView(
        mangaId: mangaId,
        provider: provider,
        mediaId: id,
        libraryId: track.libraryId,
        title: track.title,
        trackingUrl: baka ? (id > 0 ? mangaBakaTrackingUrl(id) : '') : track.trackingUrl,
        lastChapterRead: track.lastChapterRead,
        totalChapters: track.totalChapters,
        score: track.score,
        status: track.status,
        startedAt: date(track.startedReadingDate),
        finishedAt: date(track.finishedReadingDate),
        private: track.private,
        syncState: MangaTrackerSyncState.values.byName(row['state'] as String? ?? 'synced'),
        legacyManualVerify: row['legacy_manual_verify'] == 1,
      );
    }).toList();
  }

  // 同值重绑也属于用户新建的关联。同步失效最近十次迁源中对应的摘要，撤销时保留并计数。
  Future<void> _invalidateMigratedTracker(Transaction tx, int mangaId, int trackerId) async {
    final rows = await tx.query(
      'manga_migration_log',
      columns: ['id', 'snapshot'],
      where: 'target_id=?',
      whereArgs: [mangaId],
    );
    final batch = tx.batch();
    for (final row in rows) {
      final undo = jsonDecode(row['snapshot'] as String) as Map<String, Object?>;
      final digests = undo['trackDigests'] as Map<String, Object?>?;
      if (digests == null || digests['$trackerId'] == null) continue;
      digests['$trackerId'] = null;
      batch.update('manga_migration_log', {'snapshot': jsonEncode(undo)}, where: 'id=?', whereArgs: [row['id']]);
    }
    if (batch.length > 0) await batch.commit(noResult: true);
  }

  Future<void> upsertTrackerEntry(MangaTrackerEntryView entry) => raw.transaction((tx) async {
    await _requireIds(tx, 'manga', [entry.mangaId]);
    final values = trackRow(
      BackupTracking(
        syncId: entry.provider.syncId,
        libraryId: entry.libraryId,
        mediaId: entry.mediaId,
        trackingUrl: entry.trackingUrl,
        title: entry.title,
        lastChapterRead: entry.lastChapterRead,
        totalChapters: entry.totalChapters,
        score: entry.score,
        status: entry.status,
        startedReadingDate: entry.startedAt?.millisecondsSinceEpoch,
        finishedReadingDate: entry.finishedAt?.millisecondsSinceEpoch,
        private: entry.private,
      ),
    );
    values['manga_id'] = entry.mangaId;
    await tx.execute('''
      INSERT INTO manga_track(${values.keys.join(',')}) VALUES(${mangaSlots(values.length)})
      ON CONFLICT(manga_id,tracker_id) DO UPDATE SET
      ${values.keys.map((key) => '$key=excluded.$key').join(',')}''', values.values.toList());
    await _invalidateMigratedTracker(tx, entry.mangaId, entry.provider.syncId);
    await MangaDatabase.recompute(tx, entry.mangaId);
  });

  Future<void> deleteTrackerEntry(int mangaId, int trackerId) => raw.transaction((tx) async {
    await tx.delete('manga_track', where: 'manga_id=? AND tracker_id=?', whereArgs: [mangaId, trackerId]);
    await _invalidateMigratedTracker(tx, mangaId, trackerId);
    await MangaDatabase.recompute(tx, mangaId);
  });

  Future<List<MangaTrackerIntent>> pendingTrackerIntents({int limit = 20}) async {
    final rows = await raw.query(
      'manga_track_intent',
      where: "state<>'failed'",
      orderBy: 'updated_at,manga_id,tracker_id',
      limit: limit.clamp(1, 100),
    );
    return rows.map(_intent).toList();
  }

  // 取回远端失败时让后面的书也有机会核对。只调整仍然匹配的旧项，不重建已解除的绑定。
  Future<void> deferTrackerIntents(List<MangaTrackerIntent> intents) async {
    final batch = raw.batch();
    final time = DateTime.now().millisecondsSinceEpoch;
    for (final intent in intents) {
      batch.update(
        'manga_track_intent',
        {'updated_at': time},
        where: 'manga_id=? AND tracker_id=? AND target_chapter=? AND state=?',
        whereArgs: [intent.mangaId, intent.trackerId, intent.targetChapter, intent.state.name],
      );
    }
    await batch.commit(noResult: true);
  }

  Future<MangaTrackerIntent?> trackerIntent(int mangaId, int trackerId) async {
    final rows = await raw.query(
      'manga_track_intent',
      where: 'manga_id=? AND tracker_id=?',
      whereArgs: [mangaId, trackerId],
    );
    return rows.isEmpty ? null : _intent(rows.single);
  }

  static MangaTrackerIntent _intent(Map<String, Object?> row) => (
    mangaId: row['manga_id'] as int,
    trackerId: row['tracker_id'] as int,
    targetChapter: (row['target_chapter'] as num).toDouble(),
    state: MangaTrackerSyncState.values.byName(row['state'] as String),
    legacyManualVerify: row['verification'] == _legacyManualVerify,
    verification: _verification(row['verification'] as String?),
  );

  static MangaTrackerVerification? _verification(String? encoded) {
    if (encoded == null || encoded == _legacyManualVerify) return null;
    final data = jsonDecode(encoded) as Map<String, Object?>;
    if (data['start'] == null && data['finish'] == null) throw const FormatException('待核对日期缺失');
    return (
      chapter: (data['chapter'] as num).toDouble(),
      start: data['start'] as String?,
      finish: data['finish'] as String?,
      status: data['status'] as int?,
      score: (data['score'] as num?)?.toDouble(),
      private: data['private'] as bool?,
    );
  }

  Future<void> upsertTrackerIntent(
    int mangaId,
    int trackerId,
    double targetChapter, {
    MangaTrackerSyncState state = MangaTrackerSyncState.pending,
    bool replaceTarget = false,
    MangaTrackerVerification? verification,
  }) {
    if (!targetChapter.isFinite || targetChapter < 0 || state == MangaTrackerSyncState.synced) {
      throw const FormatException('追踪进度无效');
    }
    return raw.execute(
      '''
      INSERT INTO manga_track_intent(manga_id,tracker_id,target_chapter,state,updated_at,verification)
      SELECT manga_id,tracker_id,?,?,?,? FROM manga_track WHERE manga_id=? AND tracker_id=?
      ${_mergeIntent(replaceTarget: replaceTarget)}''',
      [
        targetChapter, state.name, DateTime.now().millisecondsSinceEpoch,
        verification == null ? null : jsonEncode({
          'chapter': verification.chapter, 'start': verification.start, 'finish': verification.finish,
          'status': verification.status, 'score': verification.score, 'private': verification.private,
        }),
        mangaId, trackerId,
      ],
    );
  }

  Future<void> clearTrackerIntent(int mangaId, int trackerId, {double? throughChapter, bool verified = false}) async {
    if (verified && throughChapter != null) {
      // 写入期间有更高章号入队，只移除已核实的日期等字段，留下新的进度。
      await raw.update(
        'manga_track_intent', {'state': 'pending', 'verification': null},
        where: 'manga_id=? AND tracker_id=? AND target_chapter>? AND verification IS NOT NULL',
        whereArgs: [mangaId, trackerId, throughChapter],
      );
    }
    await raw.delete(
      'manga_track_intent',
      where: 'manga_id=? AND tracker_id=?${throughChapter == null ? '' : ' AND target_chapter<=?'}'
          '${throughChapter != null && !verified ? ' AND verification IS NULL' : ''}',
      whereArgs: [mangaId, trackerId, ?throughChapter],
    );
  }

  Future<void> clearProviderTrackerIntents(int trackerId) async {
    await raw.delete('manga_track_intent', where: 'tracker_id=?', whereArgs: [trackerId]);
  }
}
