part of 'package:superxd/local/manga_database.dart';

const _validatorColumns = [
  'allow_weak_etag_compat INTEGER NOT NULL DEFAULT 0',
  'remote_validator_kind TEXT',
  'remote_last_modified TEXT',
  'remote_snapshot_sha256 TEXT',
  'remote_bytes_length INTEGER',
];

final _m6Schema = [
  '''CREATE TABLE IF NOT EXISTS manga_sync_state(
    id INTEGER PRIMARY KEY CHECK(id=1),
    server_url TEXT NOT NULL DEFAULT '', remote_path TEXT NOT NULL DEFAULT '/superxd-manga/',
    username TEXT NOT NULL DEFAULT '', allow_private_network INTEGER NOT NULL DEFAULT 0,
    auto_sync_enabled INTEGER NOT NULL DEFAULT 0,
    last_etag TEXT, last_synced_at INTEGER NOT NULL DEFAULT 0, last_snapshot_sha256 TEXT,
    last_status TEXT NOT NULL DEFAULT 'idle', last_error TEXT NOT NULL DEFAULT '',
    ${_validatorColumns.join(',')}
  )''',
];

Future<void> _upgradeSyncValidators(DatabaseExecutor database) async {
  final columns = await database.rawQuery("SELECT name FROM pragma_table_info('manga_sync_state')");
  final existing = columns.map((row) => row['name']).toSet();
  final batch = database.batch();
  for (final definition in _validatorColumns) {
    if (!existing.contains(definition.split(' ').first)) {
      batch.execute('ALTER TABLE manga_sync_state ADD COLUMN $definition');
    }
  }
  // v6 只存强 ETag 和本机明文摘要。绝不能将旧摘要用作远端密文的覆盖凭证。
  batch.execute("UPDATE manga_sync_state SET remote_validator_kind='strongEtag' "
      "WHERE last_etag IS NOT NULL AND remote_validator_kind IS NULL");
  await batch.commit(noResult: true);
}

// 仅转义与分隔符冲突的冒号及转义符，保留普通 HTTPS 地址的可读性。
String _component(String text) => text.replaceAll('%', '%25').replaceAllMapped(RegExp(r'^:|:(?=:)|:$'), (_) => '%3A');

List<String> _keyParts(String key, int length) {
  final parts = key.split('::');
  if (parts.length != length) throw const FormatException('侧车标识无效');
  return [for (final part in parts) part.replaceAll('%3A', ':').replaceAll('%25', '%')];
}

const _mergeDaily = '''
  INSERT INTO manga_reading_daily(day,duration_ms,pages_read,chapters_completed,sessions) VALUES(?,?,?,?,?)
  ON CONFLICT(day) DO UPDATE SET duration_ms=MAX(duration_ms,excluded.duration_ms),
    pages_read=MAX(pages_read,excluded.pages_read),
    chapters_completed=MAX(chapters_completed,excluded.chapters_completed),
    sessions=MAX(sessions,excluded.sessions)''';

const _syncTable = 'manga_sync_state';

extension MangaM6Database on MangaDatabase {
  // 安全存储和书库里的目标必须一致。两处只写成一处时不保留联网权限。
  Future<({MangaWebDavSummary summary, String? digest})> syncState(
    MangaWebDavConfig? config, {
    String fingerprint = '',
  }) async {
    final row = (await raw.query(_syncTable, where: 'id=1')).firstOrNull;
    if (config == null ||
        row == null ||
        row['server_url'] != config.serverUrl ||
        row['remote_path'] != config.remotePath ||
        row['username'] != config.username ||
        config.allowWeakEtagCompat != (row['allow_weak_etag_compat'] == 1) ||
        config.allowPrivateNetwork != (row['allow_private_network'] == 1)) {
      return (summary: MangaWebDavSummary(keyFingerprint: fingerprint), digest: null);
    }
    final ms = row['last_synced_at'] as int;
    final kind = row['remote_validator_kind'] as String?;
    final modified = row['remote_last_modified'] as String?;
    return (
      summary: MangaWebDavSummary(
        configured: true,
        serverUrl: config.serverUrl,
        serverOrigin: config.collectionUri.origin,
        remotePath: config.remotePath,
        username: config.username,
        allowPrivateNetwork: config.allowPrivateNetwork,
        autoSyncEnabled: config.autoSyncEnabled && row['auto_sync_enabled'] == 1,
        keyFingerprint: fingerprint,
        allowWeakEtagCompat: config.allowWeakEtagCompat,
        remote: kind == null ? null : MangaRemoteValidator(
          kind: MangaRemoteValidatorKind.values.byName(kind),
          etag: row['last_etag'] as String?,
          lastModified: modified == null ? null : DateTime.parse(modified).toUtc(),
          snapshotSha256: row['remote_snapshot_sha256'] as String?,
          bytesLength: row['remote_bytes_length'] as int?,
        ),
        lastSyncedAt: ms > 0 ? DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true) : null,
        lastStatus: MangaSyncStatus.values.byName(row['last_status'] as String),
        lastError: row['last_error'] as String,
      ),
      digest: row['last_snapshot_sha256'] as String?,
    );
  }

  Future<void> saveSyncTarget(MangaWebDavConfig config) => raw.transaction((tx) async {
    final consent = {
      'allow_private_network': config.allowPrivateNetwork ? 1 : 0,
      'auto_sync_enabled': config.autoSyncEnabled ? 1 : 0,
      'allow_weak_etag_compat': config.allowWeakEtagCompat ? 1 : 0,
    };
    final updated = await tx.update(
      _syncTable,
      consent,
      where: 'server_url=? AND remote_path=? AND username=?',
      whereArgs: [config.serverUrl, config.remotePath, config.username],
    );
    if (updated == 0) {
      await tx.insert(_syncTable, {
        'id': 1,
        'server_url': config.serverUrl,
        'remote_path': config.remotePath,
        'username': config.username,
        ...consent,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    }
  });

  Future<void> removeSyncTarget() async {
    await raw.delete(_syncTable);
  }

  Future<void> resetSyncKeyState() async {
    await raw.update(_syncTable, {
      'auto_sync_enabled': 0,
      'last_etag': null,
      'remote_validator_kind': null,
      'remote_last_modified': null,
      'remote_snapshot_sha256': null,
      'remote_bytes_length': null,
      'last_synced_at': 0,
      'last_snapshot_sha256': null,
      'last_status': MangaSyncStatus.idle.name,
      'last_error': '',
    }, where: 'id=1');
  }

  Future<void> recordSync(MangaSyncOutcome result, String? digest) async {
    await raw.update(_syncTable, {
      'last_status': result.status.name,
      'last_error': result.message,
      if (result.syncedAt case final now?) ...{
        'last_etag': result.etag,
        'remote_validator_kind': result.remote!.kind.name,
        'remote_last_modified': result.remote!.lastModified?.toUtc().toIso8601String(),
        'remote_snapshot_sha256': result.remote!.snapshotSha256,
        'remote_bytes_length': result.remote!.bytesLength,
        'last_synced_at': now.millisecondsSinceEpoch,
        'last_snapshot_sha256': digest,
      },
    }, where: 'id=1');
  }

  Future<({int books, int chapters})> syncCounts() async {
    final counts = (await raw.rawQuery('''
      SELECT (SELECT COUNT(*) FROM manga) AS books,(SELECT COUNT(*) FROM chapter) AS chapters
    ''')).single;
    return (books: counts['books'] as int, chapters: counts['chapters'] as int);
  }

  Future<int?> offlineResumeBook() async => Sqflite.firstIntValue(await raw.rawQuery('''
    SELECT manga_id FROM manga_library_summary
    WHERE $_downloadedOnly AND recent_read_at>0
    ORDER BY recent_read_at DESC,recent_chapter_id DESC LIMIT 1'''));

  Future<MangaWidgetSnapshot> loadReadingWidgetSnapshot() async {
    final row = (await raw.rawQuery('''
      SELECT m.id,m.source_id,substr(m.title,1,128) AS title,summary.recent_read_at,$_resumeColumns
      FROM manga_library_summary summary JOIN manga m ON m.id=summary.manga_id
      $_resumeJoin
      WHERE summary.recent_read_at>0
      ORDER BY summary.recent_read_at DESC,summary.recent_chapter_id DESC LIMIT 1''')).firstOrNull;
    if (row == null) return const MangaWidgetSnapshot(hasReading: false);
    final target = (await _resume(row)).target;
    if (target == null) {
      return MangaWidgetSnapshot(hasReading: false, emptyHint: row['downloaded_only'] == 1 ? '暂无可读的离线章节' : '暂无可阅读章节');
    }
    String label(String text) => safeMangaTitle(text) ? String.fromCharCodes(text.runes.take(128)) : '';

    final page = target.lastPageRead.clamp(0, 0x7fffffff) + 1;
    return MangaWidgetSnapshot(
      hasReading: true,
      title: label(row['title'] as String),
      chapterName: label(target.chapterName),
      pageLabel: target.restart ? '重读' : '第 $page 页',
      mangaId: row['id'] as int,
      updatedAtMs: row['recent_read_at'] as int,
    );
  }

  Future<MangaSidecarPayload> extractSidecarPayload() async {
    final settings = <String, MangaBookReaderSettings>{};
    final filters = <String, int?>{};
    final anchors = <String, MangaChapterAnchor>{};
    var budget = 16 << 20;
    Future<void> collect(String sql, {required bool anchor}) async {
      var cursor = 0;
      while (true) {
        final rows = await raw.rawQuery(sql, [cursor]);
        if (rows.isEmpty) return;
        for (final row in rows) {
          final book = _component(row['book'] as String);
          final key = [row['source_id'], book, if (anchor) _component(row['chapter'] as String)].join('::');
          final keyBytes = utf8.encode(key).length;
          if (anchor) {
            budget -= keyBytes + 64 + utf8.encode(row['revision'] as String).length;
            anchors[key] = MangaChapterAnchor(
              pageIndex: row['page_index'] as int,
              revision: row['revision'] as String,
              sequence: row['sequence'] as int,
              x: (row['x'] as num).toDouble(),
              y: (row['y'] as num).toDouble(),
              half: row['half'] == null ? null : PageHalf.values.byName(row['half'] as String),
            );
          } else if (row.containsKey('chapter_filter_override')) {
            budget -= keyBytes + 8;
            final value = row['chapter_filter_override'] as int?;
            if (value != null) MangaChapterFilterCodec.decode(value);
            filters[key] = value;
          } else {
            budget -= keyBytes + 48;
            settings[key] = MangaBookReaderSettings(
              viewerFlags: row['flags'] as int,
              doublePageShift: row['double_page_shift'] == 1,
              autoScrollSeconds: row['auto_scroll_seconds'] as int?,
            );
          }
          if (budget < 0) throw const MangaException(MangaErrorCode.budgetExceeded, '漫画侧车超过限额');
        }
        cursor = rows.last['cursor'] as int;
      }
    }

    await collect('''
      SELECT p.manga_id AS cursor,m.source_id,m.remote_url AS book,COALESCE(m.viewer_flags,m.viewer) AS flags,
        p.double_page_shift,p.auto_scroll_seconds
      FROM manga_book_reader_pref p JOIN manga m ON m.id=p.manga_id
      WHERE p.manga_id>? ORDER BY p.manga_id LIMIT 64''', anchor: false);
    // 章节筛选和明确复位各走自己的稀疏索引，未改阅读器偏好的书也能单独导出。
    await collect('''
      SELECT id AS cursor,source_id,remote_url AS book,chapter_filter_override
      FROM manga WHERE id>? AND chapter_filter_override IS NOT NULL ORDER BY id LIMIT 64''', anchor: false);
    await collect('''
      SELECT r.manga_id AS cursor,m.source_id,m.remote_url AS book,NULL AS chapter_filter_override
      FROM manga_chapter_filter_reset r JOIN manga m ON m.id=r.manga_id
      WHERE r.manga_id>? ORDER BY r.manga_id LIMIT 64''', anchor: false);
    await collect('''
      SELECT a.chapter_id AS cursor,m.source_id,m.remote_url AS book,c.remote_url AS chapter,
        a.page_index,a.revision,a.sequence,a.x,a.y,a.half
      FROM chapter_anchor a JOIN chapter c ON c.id=a.chapter_id JOIN manga m ON m.id=c.manga_id
      WHERE a.chapter_id>? ORDER BY a.chapter_id LIMIT 64''', anchor: true);
    final daily = await raw.query('manga_reading_daily', orderBy: 'day', limit: 366);
    return MangaSidecarPayload(
      libraryPref: (await preferences()).copyWith(downloadedOnly: false),
      readerPref: await readerPreferences(),
      bookReaderSettings: settings,
      chapterFilterOverrides: filters,
      chapterAnchors: anchors,
      readingDaily: [
        for (final row in daily)
          MangaDailyReading(
            day: row['day'] as String,
            durationMs: row['duration_ms'] as int,
            pagesRead: row['pages_read'] as int,
            chaptersCompleted: row['chapters_completed'] as int,
            sessions: row['sessions'] as int,
          ),
      ],
      safeMaintenancePref: MangaSafeMaintenancePreferences.fromPreferences(await maintenancePreferences()),
    );
  }

  Future<void> applySidecarPayload(MangaSidecarPayload payload) => raw.transaction((tx) => mergeSidecar(tx, payload));

  /// WebDAV 复用影子事务，手动恢复独立开事务。只按稳定标识查找已有书章。
  static Future<void> mergeSidecar(DatabaseExecutor tx, MangaSidecarPayload payload) async {
    if (payload.libraryPref case final pref?) {
      final current = await tx.query('manga_pref', columns: ['downloaded_only'], where: 'id=1');
      await tx.insert('manga_pref', {
        'id': 1,
        ...pref.toJson(),
        'downloaded_only': current.firstOrNull?['downloaded_only'] ?? 0,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    }
    if (payload.readerPref case final pref?) {
      final current = await tx.query('manga_reader_pref', where: 'id=1');
      final incognito =
          current.isNotEmpty &&
          (jsonDecode(current.single['settings'] as String) as Map<String, Object?>)['incognito'] == true;
      await tx.insert('manga_reader_pref', {
        'id': 1,
        'settings': jsonEncode(pref.copyWith(incognito: incognito || pref.incognito).toJson()),
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    }
    if (payload.safeMaintenancePref case final pref?) {
      final current = await MangaM5Database._readPreferences(tx);
      await MangaM5Database._writePreferences(
        tx,
        current.copyWith(
          wifiOnly: pref.wifiOnly,
          backupKeepCount: pref.backupRetention,
          backupIntervalHours: pref.backupIntervalHours,
          updateIntervalHours: pref.updateIntervalHours,
        ),
      );
    }
    for (final group in mangaChunks(payload.readingDaily)) {
      final batch = tx.batch();
      for (final day in group) {
        batch.execute(_mergeDaily, [day.day, day.durationMs, day.pagesRead, day.chaptersCompleted, day.sessions]);
      }
      await batch.commit(noResult: true);
    }
    for (final group in mangaChunks(payload.bookReaderSettings.entries)) {
      final batch = tx.batch();
      for (final item in group) {
        final parts = _keyParts(item.key, 2);
        final pref = item.value;
        batch.execute(
          '''
          UPDATE manga SET viewer_flags=(COALESCE(viewer_flags,viewer) & ~63) | ?
          WHERE source_id=? AND remote_url=?''',
          [pref.viewerFlags & 63, ...parts],
        );
        batch.execute(
          '''
          INSERT OR REPLACE INTO manga_book_reader_pref(manga_id,double_page_shift,auto_scroll_seconds)
          SELECT id,?,? FROM manga WHERE source_id=? AND remote_url=?''',
          [pref.doublePageShift ? 1 : 0, pref.autoScrollSeconds, ...parts],
        );
      }
      await batch.commit(noResult: true);
    }
    for (final group in mangaChunks(payload.chapterFilterOverrides.entries)) {
      final batch = tx.batch();
      for (final item in group) {
        _writeChapterFilter(batch, item.value, bookKey: _keyParts(item.key, 2));
      }
      await batch.commit(noResult: true);
    }
    for (final group in mangaChunks(payload.chapterAnchors.entries)) {
      final batch = tx.batch();
      for (final item in group) {
        final parts = _keyParts(item.key, 3);
        final a = item.value;
        // 保留本机更靠后的页码，同页只接纳较新的坐标。
        batch.execute(
          '''
          INSERT INTO chapter_anchor(chapter_id,page_index,x,y,half,revision,sequence)
          SELECT c.id,?,?,?,?,?,? FROM manga m JOIN chapter c ON c.manga_id=m.id
          WHERE m.source_id=? AND m.remote_url=? AND c.remote_url=? AND c.last_page_read<=?
          ON CONFLICT(chapter_id) DO UPDATE SET page_index=excluded.page_index,
            x=excluded.x,y=excluded.y,half=excluded.half,revision=excluded.revision,
            sequence=MAX(sequence,excluded.sequence)
          WHERE page_index<excluded.page_index OR
            (page_index=excluded.page_index AND sequence<excluded.sequence)''',
          [a.pageIndex, a.x, a.y, a.half?.name, a.revision, a.sequence, ...parts, a.pageIndex],
        );
      }
      await batch.commit(noResult: true);
    }
  }
}
