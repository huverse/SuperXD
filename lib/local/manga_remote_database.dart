part of 'package:superxd/local/manga_database.dart';

const _externalPathColumn = 'external_path TEXT';

// 本机授权和下载状态只随主库复制到影子库。相同的 Mihon 源编号不能赋予备份内的书章联网能力。
const _bindingOwner = 'migration_receipt TEXT';
const _retainSyncedBinding = '''ON CONFLICT(manga_id,chapter_id) DO UPDATE SET migration_receipt=NULL
    WHERE excluded.migration_receipt IS NULL AND remote_binding.migration_receipt IS NOT NULL''';
const _pendingLinkSchema = '''CREATE TABLE IF NOT EXISTS manga_pending_link(
  instance_id TEXT PRIMARY KEY NOT NULL, receipt TEXT NOT NULL, cache_id TEXT NOT NULL, book_key TEXT NOT NULL
)''';

void _retainBinding(Batch batch, int book, int chapter) {
  batch.execute('''UPDATE remote_binding SET migration_receipt=NULL
    WHERE manga_id=? AND chapter_id IN (0,?) AND migration_receipt IS NOT NULL''', [book, chapter]);
}

const _remoteSchema = [
  _pendingLinkSchema,
  '''CREATE TABLE IF NOT EXISTS remote_source(
    instance_id TEXT PRIMARY KEY NOT NULL, source_id TEXT UNIQUE NOT NULL CHECK(source_id<>'0'),
    kind TEXT NOT NULL, display_name TEXT NOT NULL, consent_version INTEGER NOT NULL
  )''',
  // chapter_id=0 表示书籍本身（服务器可返回空章节列表）。绑定只在明确同步时创建。
  '''CREATE TABLE IF NOT EXISTS remote_binding(
    manga_id INTEGER NOT NULL, chapter_id INTEGER NOT NULL, $_bindingOwner, PRIMARY KEY(manga_id, chapter_id)
  )''',
  '''CREATE TABLE IF NOT EXISTS download_task(
    chapter_id INTEGER PRIMARY KEY, instance_id TEXT NOT NULL, status TEXT NOT NULL,
    position INTEGER NOT NULL, completed_pages INTEGER NOT NULL CHECK(completed_pages>=0),
    total_pages INTEGER NOT NULL CHECK(total_pages>=0), bytes INTEGER NOT NULL CHECK(bytes>=0),
    error TEXT, updated_at TEXT NOT NULL
  )''',
  'CREATE INDEX IF NOT EXISTS download_order ON download_task(position,chapter_id)',
  '''CREATE TABLE IF NOT EXISTS offline_chapter(
    chapter_id INTEGER PRIMARY KEY, manga_id INTEGER NOT NULL,
    page_count INTEGER NOT NULL CHECK(page_count>0), bytes INTEGER NOT NULL CHECK(bytes>0),
    as_cbz INTEGER NOT NULL, pinned INTEGER NOT NULL, published_at TEXT NOT NULL, revision TEXT NOT NULL DEFAULT '',
    $_externalPathColumn
  )''',
  'CREATE INDEX IF NOT EXISTS offline_book ON offline_chapter(manga_id,chapter_id)',
  '''CREATE TABLE IF NOT EXISTS manga_pending_delete(
    chapter_id INTEGER PRIMARY KEY, due_at TEXT NOT NULL
  )''',
  'CREATE INDEX IF NOT EXISTS manga_delete_due ON manga_pending_delete(due_at)',
  '''CREATE TABLE IF NOT EXISTS manga_download_pref(
    id INTEGER PRIMARY KEY CHECK(id=1), quota_bytes INTEGER NOT NULL CHECK(quota_bytes>0),
    save_as_cbz INTEGER NOT NULL, delete_after_read INTEGER NOT NULL
  )''',
];

typedef MangaRemoteChapterLocation = ({
  int chapterId,
  int mangaId,
  String instanceId,
  String sourceName,
  String mangaTitle,
  String chapterName,
  String mangaKey,
  String chapterKey,
  bool bookmark,
  bool read,
});

typedef MangaRemoteReadingProgress = ({
  String instanceId,
  String mangaKey,
  String title,
  String chapterKey,
  double number,
  int page,
  bool read,
  int total,
  bool complete,
});

// 同步和日历共用按书的有界采样。每轮每本至多取剩余天数那么多行。
// 若同日连发占满该批，直接从最早已见日的零点前续查，最多取 _uploadDayLimit 批。
Future<Map<int, List<int>>> _sampleUploadDates(DatabaseExecutor db, List<int> ids, int nowMs) async {
  final samples = {for (final id in ids) id: <int>[]};
  var pending = {for (final id in ids) id: nowMs};
  while (pending.isNotEmpty) {
    final batch = db.batch();
    final books = pending.keys.toList();
    for (final id in books) {
      batch.rawQuery('''
        SELECT date_upload FROM chapter INDEXED BY chapter_uploaded
        WHERE manga_id=? AND date_upload>0 AND date_upload<=? ORDER BY date_upload DESC LIMIT ?''',
        [id, pending[id], _uploadDayLimit - samples[id]!.length],
      );
    }
    final result = await batch.commit();
    pending = {};
    for (final (index, id) in books.indexed) {
      final rows = result[index] as List<Map<String, Object?>>;
      final dates = _latestByDay(rows.map((row) => row['date_upload'] as int));
      final sample = samples[id]!;
      final full = rows.length == _uploadDayLimit - sample.length;
      sample.addAll(dates.values);
      if (full && sample.length < _uploadDayLimit) {
        pending[id] = _dayStartMs(dates.keys.last) - 1;
      }
    }
  }
  return samples;
}

extension MangaRemoteDatabase on MangaDatabase {
  // 只回写本机已经同步过的书和章节。恢复的原始 URL、追踪编号不能代替绑定。
  Future<MangaRemoteReadingProgress?> enhancedProgress(int mangaId) async {
    final rows = await raw.rawQuery(
      '''
      SELECT r.instance_id,m.remote_url AS manga_key,m.title,c.remote_url,c.chapter_number,
             c.last_page_read,c.is_read,s.total_count,s.unread_count
      FROM manga m JOIN remote_source r ON r.source_id=m.source_id
      JOIN remote_binding book ON book.manga_id=m.id AND book.chapter_id=0
      JOIN manga_library_summary s ON s.manga_id=m.id
      JOIN chapter c ON c.manga_id=m.id AND c.id=COALESCE(s.recent_chapter_id,(
        SELECT id FROM chapter WHERE manga_id=m.id AND is_read=1 ORDER BY chapter_number DESC,id DESC LIMIT 1
      ))
      JOIN remote_binding b ON b.manga_id=m.id AND b.chapter_id=c.id
      WHERE m.id=? AND c.content_access IN (0,1)''',
      [mangaId],
    );
    if (rows.isEmpty) return null;
    final row = rows.single;
    return (
      instanceId: row['instance_id'] as String,
      mangaKey: row['manga_key'] as String,
      title: row['title'] as String,
      chapterKey: row['remote_url'] as String,
      number: (row['chapter_number'] as num).toDouble(),
      page: row['last_page_read'] as int,
      read: row['is_read'] == 1,
      total: row['total_count'] as int,
      complete: row['unread_count'] == 0,
    );
  }

  Future<List<MangaRemoteServerSummary>> remoteServers() async {
    final rows = await raw.query('remote_source', orderBy: 'rowid');
    return rows.map(_remoteServer).toList();
  }

  Future<MangaRemoteServerSummary?> remoteServer(String instanceId) async {
    final rows = await raw.query('remote_source', where: 'instance_id=?', whereArgs: [instanceId]);
    return rows.isEmpty ? null : _remoteServer(rows.single);
  }

  Future<void> saveRemoteServer(MangaRemoteServerSummary summary, {String? cacheId}) => raw.transaction((tx) async {
    final sourceId = summary.sourceId.decimal;
    final instanceId = summary.instanceId;
    final name = summary.displayName;
    if (!validMangaInstanceId(instanceId) || instanceId == 'local' || RegExp(r'^js_[0-9]+$').hasMatch(instanceId)) {
      throw const FormatException('图源标识无效');
    }
    _checkRemoteText(name);
    checkMangaName(name);
    if (cacheId != null && summary.kind == MangaRemoteKind.opds) {
      // 换授权后旧账户的目录不得发布到新账户，旧回执核对仍会因代次不符而拒绝。
      await tx.delete('manga_pending_link', where: 'instance_id=? AND cache_id<>?', whereArgs: [instanceId, cacheId]);
    }
    final previous = await tx.query('remote_source', where: 'instance_id=?', whereArgs: [instanceId]);
    if (previous.isNotEmpty) {
      if (previous.single['kind'] != summary.kind.name || previous.single['source_id'] != sourceId) {
        throw StateError('图源类型已变化，请新增图源');
      }
    } else {
      final plugins = await tx.query('manga_plugin_source', where: 'source_id=?', whereArgs: [sourceId], limit: 1);
      if (plugins.isNotEmpty) throw StateError('图源标识冲突');
      final used = await tx.rawQuery(
        '''
        SELECT 1 FROM manga m JOIN remote_binding b ON b.manga_id=m.id AND b.chapter_id=0
        WHERE m.source_id=? LIMIT 1''',
        [sourceId],
      );
      if (used.isNotEmpty) throw StateError('图源编号已停用');
    }
    await tx.execute(
      '''
      INSERT INTO remote_source(instance_id,source_id,kind,display_name,consent_version)
      VALUES(?,?,?,?,?) ON CONFLICT(instance_id) DO UPDATE SET
        display_name=excluded.display_name,consent_version=excluded.consent_version''',
      [instanceId, sourceId, summary.kind.name, name, summary.consentVersion],
    );
    await tx.execute(
      '''
      INSERT INTO source(id,name,search_name) VALUES(?,?,?)
      ON CONFLICT(id) DO UPDATE SET name=excluded.name,search_name=excluded.search_name''',
      [
        sourceId,
        name,
        mangaSearchIndexText([name]),
      ],
    );
  });

  Future<void> removeRemoteServer(String instanceId) => raw.transaction((tx) async {
    // 未收录书目的实例无需保留占位。已有书目仍可按原编号查看进度、管理离线章节。
    await tx.execute(
      '''
      DELETE FROM source WHERE id=(SELECT source_id FROM remote_source WHERE instance_id=?)
        AND NOT EXISTS (SELECT 1 FROM manga WHERE manga.source_id=source.id)''',
      [instanceId],
    );
    await tx.execute(
      '''
      UPDATE source SET name=?, search_name=?
      WHERE id=(SELECT source_id FROM remote_source WHERE instance_id=?)''',
      [
        '已移除图源',
        mangaSearchIndexText(['已移除图源']),
        instanceId,
      ],
    );
    await tx.delete('manga_pending_link', where: 'instance_id=?', whereArgs: [instanceId]);
    await tx.delete('remote_source', where: 'instance_id=?', whereArgs: [instanceId]);
    await tx.delete('manga_source_state', where: 'instance_id=?', whereArgs: [instanceId]);
  });

  Future<({String instanceId, MangaRemoteMangaItem manga})> remoteManga(int mangaId) async {
    final rows = await raw.rawQuery(
      '''
      SELECT r.instance_id,m.remote_url,m.title FROM manga m
      JOIN remote_binding b ON b.manga_id=m.id AND b.chapter_id=0
      JOIN $_boundSources r ON r.source_id=m.source_id WHERE m.id=?''',
      [mangaId],
    );
    if (rows.isEmpty) throw StateError('漫画未关联图源');
    final row = rows.single;
    return (
      instanceId: row['instance_id'] as String,
      manga: MangaRemoteMangaItem(id: row['remote_url'] as String, title: row['title'] as String),
    );
  }

  Future<MangaRemoteChapterLocation> remoteChapter(int chapterId) async {
    final chapters = await remoteChapters([chapterId]);
    return chapters[chapterId] ?? (throw StateError('章节未关联图源'));
  }

  Future<Map<int, MangaRemoteChapterLocation>> remoteChapters(Iterable<int> chapterIds) async {
    final result = <int, MangaRemoteChapterLocation>{};
    for (final ids in mangaChunks(chapterIds)) {
      final rows = await raw.rawQuery('''
        SELECT c.id,c.manga_id,c.remote_url,c.name,c.bookmark,c.is_read,m.title,
               m.remote_url AS manga_url,r.instance_id,s.name AS source_name
        FROM chapter c JOIN manga m ON m.id=c.manga_id
        JOIN source s ON s.id=m.source_id
        JOIN remote_binding b ON b.manga_id=m.id AND b.chapter_id=c.id
        JOIN $_boundSources r ON r.source_id=m.source_id
        WHERE c.id IN (${mangaSlots(ids.length)}) AND c.content_access IN (0,1)''', ids);
      for (final row in rows) {
        final id = row['id'] as int;
        result[id] = (
          chapterId: id,
          mangaId: row['manga_id'] as int,
          instanceId: row['instance_id'] as String,
          sourceName: row['source_name'] as String,
          mangaTitle: row['title'] as String,
          chapterName: row['name'] as String,
          mangaKey: row['manga_url'] as String,
          chapterKey: row['remote_url'] as String,
          bookmark: row['bookmark'] == 1,
          read: row['is_read'] == 1,
        );
      }
    }
    return result;
  }

  /// 远端只能更新它提供的展示字段和章序。缺章不删除，刷新不撤销收藏，也不覆盖本机阅读状态。
  Future<int> syncRemoteManga(
    String instanceId,
    MangaRemoteMangaItem manga,
    List<MangaRemoteChapterItem> chapters, {
    bool favorite = true,
  }) => _syncBoundManga(instanceId, manga, chapters, favorite: favorite, status: manga.status);

  Future<int> _syncBoundManga(
    String instanceId,
    MangaRemoteMangaItem manga,
    List<MangaRemoteChapterItem> chapters, {
    required bool favorite,
    bool plugin = false,
    List<int> uploadDates = const [],
    MangaStatus? status,
    UpdateStrategy? strategy,
  }) => raw.transaction((tx) => _syncBoundMangaIn(
    tx, instanceId, manga, chapters, favorite: favorite, plugin: plugin,
    uploadDates: uploadDates, status: status, strategy: strategy,
  ));

  // 确认迁移时复用同一套书章校验和增量写入，与迁移日志、进度处于同一个事务。
  Future<int> _syncBoundMangaIn(
    Transaction tx,
    String instanceId,
    MangaRemoteMangaItem manga,
    List<MangaRemoteChapterItem> chapters, {
    required bool favorite,
    required bool plugin,
    required List<int> uploadDates,
    required MangaStatus? status,
    required UpdateStrategy? strategy,
    String? migrationReceipt,
    void Function()? authorized,
  }) async {
    if (uploadDates.isNotEmpty && uploadDates.length != chapters.length) {
      throw const FormatException('章节日期数量不符');
    }
    final server = await tx.query(
      plugin ? 'manga_plugin_source' : 'remote_source',
      where: plugin ? 'instance_id=? AND enabled=1 AND revoked=0' : 'instance_id=?',
      whereArgs: [instanceId],
    );
    if (server.isEmpty) throw StateError('图源不存在');
    final source = server.single['source_id'] as String;
    _checkRemoteKey(manga.id);
    _checkRemoteText(manga.title);
    if (manga.author case final author?) _checkRemoteText(author);
    if (manga.tags.length > 64) throw const FormatException('标签过多');
    manga.tags.forEach(_checkRemoteText);
    final now = DateTime.now().toUtc().millisecondsSinceEpoch;
    final previous = (await tx.query(
      'manga',
      where: 'source_id=? AND remote_url=?',
      whereArgs: [source, manga.id],
    )).firstOrNull;
    final fields = <String, Object?>{
      'title': manga.title,
      if (manga.description case final text? when safeMangaTitle(text.replaceAll('\n', ' '), maxLength: 4096))
        'description': text,
      if (manga.author case final author?) ...{
        'author': author,
        'search_author': mangaSearchIndexText([author]),
      },
      if (manga.tags.isNotEmpty) ...{
        'genre': jsonEncode(manga.tags.toList()),
        'search_genre': mangaSearchIndexText(manga.tags),
      },
      'search_title': mangaSearchTitle(
        manga.title,
        previous == null ? const [] : mangaRowStrings(previous['alt_titles']),
      ),
      'initialized': 1,
      if (status != null) 'status': status.index,
      if (strategy != null) 'update_strategy': strategy.index,
      if (favorite && previous?['favorite'] != 1) ...{
        'favorite': 1,
        'favorite_at': now,
        'favorite_modified_at': now ~/ 1000,
      },
    };
    authorized?.call();
    final int mangaId;
    if (previous == null) {
      mangaId = await tx.insert('manga', {
        'source_id': source,
        'remote_url': manga.id,
        'favorite': 0,
        ...fields,
        'last_updated': now,
      });
    } else {
      mangaId = previous['id'] as int;
      fields.removeWhere((k, v) => previous[k] == v);
      checkMangaRow({...previous, ...fields}, book: true);
    }
    // 在首次插入时标记所有权，已有书章绑定不被迁移认领。后续独立同步只保留实际触达的绑定。
    await tx.execute('''INSERT INTO remote_binding(manga_id,chapter_id,migration_receipt)
      VALUES(?,0,?) $_retainSyncedBinding''', [mangaId, migrationReceipt]);
    var changed = false;
    final seen = <String>{};
    for (final page in mangaChunks(chapters.indexed)) {
      for (final (_, chapter) in page) {
        _checkRemoteKey(chapter.id);
        _checkRemoteText(chapter.name);
        if (chapter.scanlator case final group?) {
          _checkRemoteText(group, maxLength: MangaRemoteChapterItem.maxScanlatorLength);
        }
        if (!seen.add(chapter.id) || !chapter.number.isFinite) {
          throw const FormatException('远端章节数据无效');
        }
      }
      final where = 'manga_id=? AND remote_url IN (${mangaSlots(page.length)})';
      final args = [mangaId, for (final (_, chapter) in page) chapter.id];
      final old = <String, Map<String, Object?>>{};
      if (previous != null) {
        for (final row in await tx.query(
          'chapter',
          columns: ['id', 'name', 'remote_url', 'chapter_number', 'source_order', 'page_count', 'date_upload', 'scanlator'],
          where: where,
          whereArgs: args,
        )) {
          old[row['remote_url'] as String] = row;
        }
      }
      final batch = tx.batch();
      final regroupedIds = <int>[];
      final groupKeys = <String>[];
      for (final (index, chapter) in page) {
        final saved = old[chapter.id];
        final data = <String, Object?>{
          'name': chapter.name,
          'scanlator': chapter.scanlator,
          'chapter_number': chapter.number,
          'source_order': index,
          if (uploadDates.isNotEmpty && uploadDates[index] > 0) 'date_upload': uploadDates[index],
          if (chapter.pageCount != null) 'page_count': chapter.pageCount,
        };
        if (saved == null) {
          batch.insert('chapter', {'manga_id': mangaId, 'remote_url': chapter.id, 'date_fetch': now, ...data});
        } else {
          data.removeWhere((k, v) => saved[k] == v);
          if (data.isEmpty) continue;
          if (data.containsKey('scanlator')) {
            // 从备份恢复的多组列表优先于单组显示，换组时一并清除旧值。
            data['scanlators'] = '[]';
            regroupedIds.add(saved['id'] as int);
          }
          batch.update('chapter', data, where: 'id=?', whereArgs: [saved['id']]);
        }
        if (data.containsKey('scanlator')) groupKeys.add(chapter.id);
      }
      if (regroupedIds.isNotEmpty) {
        batch.delete('chapter_scanlator', where: 'chapter_id IN (${mangaSlots(regroupedIds.length)})', whereArgs: regroupedIds);
      }
      if (groupKeys.isNotEmpty) {
        batch.execute('''
          INSERT INTO chapter_scanlator(chapter_id,scanlator)
          SELECT id,COALESCE(scanlator,'') FROM chapter
          WHERE manga_id=? AND remote_url IN (${mangaSlots(groupKeys.length)})''', [mangaId, ...groupKeys]);
      }
      if (batch.length > 0) changed = true;
      batch.execute('''
        INSERT INTO remote_binding(manga_id,chapter_id,migration_receipt)
        SELECT manga_id,id,? FROM chapter WHERE $where $_retainSyncedBinding''', [migrationReceipt, ...args]);
      await batch.commit(noResult: true);
    }
    if (plugin && chapters.isNotEmpty) {
      final dates = await _sampleUploadDates(tx, [mangaId], now);
      final next = computeSmartNextUpdate(
        dates[mangaId]!,
        status: status ?? _status(previous?['status']),
        strategy: strategy ?? _strategy(previous?['update_strategy']),
        now: DateTime.fromMillisecondsSinceEpoch(now, isUtc: true),
      );
      if (previous == null) {
        if (next > 0) await tx.update('manga', {'next_update': next}, where: 'id=?', whereArgs: [mangaId]);
      } else if (next != previous['next_update']) {
        fields['next_update'] = next;
      }
    }
    if (previous != null && (changed || fields.isNotEmpty)) {
      await tx.update('manga', {...fields, 'last_updated': now}, where: 'id=?', whereArgs: [mangaId]);
    }
    if (previous == null || changed) await MangaDatabase.recompute(tx, mangaId);
    return mangaId;
  }

  Future<MangaDownloadPreferences> downloadPreferences() async {
    final rows = await raw.query('manga_download_pref', where: 'id=1');
    if (rows.isEmpty) return const MangaDownloadPreferences();
    final row = rows.single;
    return MangaDownloadPreferences(
      quotaBytes: row['quota_bytes'] as int,
      saveAsCbz: row['save_as_cbz'] == 1,
      deleteAfterRead: row['delete_after_read'] == 1,
    );
  }

  Future<void> saveDownloadPreferences(MangaDownloadPreferences preferences) async {
    RangeError.checkValueInInterval(preferences.quotaBytes, 1, 16 << 30, 'quotaBytes');
    final batch = raw.batch();
    batch.insert('manga_download_pref', {
      'id': 1,
      'quota_bytes': preferences.quotaBytes,
      'save_as_cbz': preferences.saveAsCbz ? 1 : 0,
      'delete_after_read': preferences.deleteAfterRead ? 1 : 0,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    if (!preferences.deleteAfterRead) batch.delete('manga_pending_delete');
    await batch.commit(noResult: true);
  }

  Future<List<MangaDownloadTask>> downloads() async {
    final rows = await raw.rawQuery('''
      SELECT t.*, c.manga_id,m.title,c.name FROM download_task t
      JOIN chapter c ON c.id=t.chapter_id JOIN manga m ON m.id=c.manga_id
      ORDER BY t.position,t.chapter_id''');
    return [
      for (final row in rows)
        MangaDownloadTask(
          chapterId: row['chapter_id'] as int,
          instanceId: row['instance_id'] as String,
          mangaId: row['manga_id'] as int,
          title: row['title'] as String,
          chapterName: row['name'] as String,
          position: row['position'] as int,
          completedPages: row['completed_pages'] as int,
          totalPages: row['total_pages'] as int,
          status: MangaDownloadStatus.values.byName(row['status'] as String),
          bytes: row['bytes'] as int,
          error: row['error'] as String?,
          updatedAt: DateTime.parse(row['updated_at'] as String).toUtc(),
        ),
    ];
  }

  Future<void> saveDownloadTasks(List<MangaDownloadTask> tasks) => raw.transaction((tx) async {
    for (final chunk in mangaChunks(tasks)) {
      final batch = tx.batch();
      for (final task in chunk) {
        _retainBinding(batch, task.mangaId, task.chapterId);
        batch.insert('download_task', _taskRow(task), conflictAlgorithm: ConflictAlgorithm.replace);
      }
      await batch.commit(noResult: true);
    }
  });

  Future<void> clearFinishedDownloads() async {
    await raw.delete(
      'download_task',
      where: 'status IN (?,?)',
      whereArgs: [MangaDownloadStatus.published.name, MangaDownloadStatus.cancelled.name],
    );
  }

  /// 文件完成原子改名后再提交离线索引和任务终态。二者不能分别生效。
  Future<void> publishOfflineChapter(MangaOfflineChapter chapter, MangaDownloadTask task) =>
      raw.transaction((tx) async {
        if (chapter.chapterId != task.chapterId ||
            chapter.mangaId != task.mangaId ||
            task.status != MangaDownloadStatus.published) {
          throw StateError('离线章节与任务不匹配');
        }
        await tx.insert('offline_chapter', {
          'chapter_id': chapter.chapterId,
          'manga_id': chapter.mangaId,
          'page_count': chapter.pageCount,
          'bytes': chapter.bytes,
          'as_cbz': chapter.asCbz ? 1 : 0,
          'pinned': chapter.pinned ? 1 : 0,
          'revision': chapter.revision,
          'external_path': _offlinePath(chapter.externalPath),
          'published_at': chapter.publishedAt.toUtc().toIso8601String(),
        });
        await tx.insert('download_task', _taskRow(task), conflictAlgorithm: ConflictAlgorithm.replace);
      });

  Future<MangaOfflineChapter?> offlineChapter(int chapterId) async {
    final rows = await raw.query('offline_chapter', where: 'chapter_id=?', whereArgs: [chapterId]);
    return rows.isEmpty ? null : _offlineChapter(rows.single);
  }

  /// 按 offline_book 游标聚合本页再取书名。非收藏、已清空下载记录的离线书仍可管理。
  Future<List<({int mangaId, String title, int chapters})>> offlineBooks({
    int afterMangaId = 0,
    int limit = 30,
  }) async {
    RangeError.checkValueInInterval(limit, 1, 100, 'limit');
    final rows = await raw.rawQuery('''
      SELECT b.manga_id,m.title,b.chapters FROM (
        SELECT manga_id,COUNT(*) AS chapters FROM offline_chapter
        WHERE manga_id>? GROUP BY manga_id ORDER BY manga_id LIMIT ?
      ) b JOIN manga m ON m.id=b.manga_id ORDER BY b.manga_id''', [afterMangaId, limit]);
    return [
      for (final row in rows)
        (mangaId: row['manga_id'] as int, title: row['title'] as String, chapters: row['chapters'] as int),
    ];
  }

  Future<List<MangaOfflineChapter>> offlineChapters({int? mangaId}) async {
    final result = <MangaOfflineChapter>[];
    var after = 0;
    const size = 500;
    while (true) {
      final rows = await raw.query(
        'offline_chapter',
        where: mangaId == null ? 'chapter_id>?' : 'manga_id=? AND chapter_id>?',
        whereArgs: [?mangaId, after],
        orderBy: 'chapter_id',
        limit: size,
      );
      result.addAll(rows.map(_offlineChapter));
      if (rows.length < size) return result;
      after = result.last.chapterId;
    }
  }

  Future<Set<int>> existingOfflineChapterIds(Iterable<int> chapterIds) async {
    final result = <int>{};
    for (final ids in mangaChunks(chapterIds)) {
      final rows = await raw.query(
        'offline_chapter',
        columns: ['chapter_id'],
        where: 'chapter_id IN (${mangaSlots(ids.length)})',
        whereArgs: ids,
      );
      result.addAll(rows.map((row) => row['chapter_id'] as int));
    }
    return result;
  }

  Future<Set<int>> offlineChapterIds(int mangaId) async {
    final rows = await raw.query('offline_chapter', columns: ['chapter_id'], where: 'manga_id=?', whereArgs: [mangaId]);
    return {for (final row in rows) row['chapter_id'] as int};
  }

  Future<void> deleteOfflineChapter(int chapterId) => deleteOfflineChapters([chapterId]);

  // 统一用毫秒精度，UTC 字符串可直接按索引排序。
  static String _deletionTime(DateTime value) =>
      DateTime.fromMillisecondsSinceEpoch(value.millisecondsSinceEpoch, isUtc: true).toIso8601String();

  Future<void> scheduleReadDeletion(int chapterId, DateTime dueAt) async {
    await raw.execute('''
      INSERT OR REPLACE INTO manga_pending_delete(chapter_id,due_at)
      SELECT o.chapter_id,? FROM offline_chapter o JOIN chapter c ON c.id=o.chapter_id
      WHERE o.chapter_id=? AND o.pinned=0 AND c.is_read=1 AND c.bookmark=0''',
      [_deletionTime(dueAt), chapterId],
    );
  }

  Future<DateTime?> nextReadDeletion() async {
    final next = await raw.query('manga_pending_delete', columns: ['due_at'], orderBy: 'due_at', limit: 1);
    return next.isEmpty ? null : DateTime.parse(next.single['due_at'] as String).toUtc();
  }

  // 同一工作区锁内检查在读租约和保护标记，再移除索引。在读章稍后复查。
  Future<List<MangaOfflineChapter>> takeReadDeletions(
    DateTime now,
    bool Function(int) isReading, {
    Future<bool> Function(MangaOfflineChapter)? deleteExternal,
  }) async {
    final due = await raw.query(
      'manga_pending_delete', columns: ['chapter_id'], where: 'due_at<=?',
      whereArgs: [_deletionTime(now)], orderBy: 'due_at', limit: 64,
    );
    if (due.isEmpty) return const [];
    final ids = [for (final row in due) row['chapter_id'] as int];
    final locations = await remoteChapters(ids);
    final rows = await raw.query('offline_chapter', where: 'chapter_id IN (${mangaSlots(ids.length)})', whereArgs: ids);
    final remove = <MangaOfflineChapter>[];
    final later = <int>{};
    for (final row in rows) {
      final chapter = _offlineChapter(row);
      final location = locations[chapter.chapterId];
      if (chapter.pinned || location == null || !location.read || location.bookmark) continue;
      if (isReading(chapter.chapterId)) {
        later.add(chapter.chapterId);
      } else if (chapter.externalPath == null || (await deleteExternal?.call(chapter) ?? false)) {
        // 外部文件删除失败时只撤销计划，保留离线索引，不按分钟重试。
        remove.add(chapter);
      }
    }
    await raw.transaction((tx) async {
      if (later.isNotEmpty) {
        await tx.update(
          'manga_pending_delete', {'due_at': _deletionTime(now.add(const Duration(minutes: 1)))},
          where: 'chapter_id IN (${mangaSlots(later.length)})', whereArgs: later.toList(),
        );
      }
      final discard = ids.toSet().difference(later)..removeAll(remove.map((item) => item.chapterId));
      if (discard.isNotEmpty) {
        await tx.delete(
          'manga_pending_delete', where: 'chapter_id IN (${mangaSlots(discard.length)})', whereArgs: discard.toList(),
        );
      }
      await _deleteOffline(tx, remove.map((chapter) => chapter.chapterId));
    });
    return remove;
  }

  Future<void> deleteOfflineChapters(Iterable<int> chapterIds) => raw.transaction((tx) => _deleteOffline(tx, chapterIds));

  Future<void> _deleteOffline(Transaction tx, Iterable<int> chapterIds) async {
    for (final ids in mangaChunks(chapterIds)) {
      final where = 'chapter_id IN (${mangaSlots(ids.length)})';
      final batch = tx.batch();
      batch.delete(
        'download_task',
        where: '$where AND status=?',
        whereArgs: [...ids, MangaDownloadStatus.published.name],
      );
      batch.delete('offline_chapter', where: where, whereArgs: ids);
      batch.delete('manga_pending_delete', where: where, whereArgs: ids);
      await batch.commit(noResult: true);
    }
  }
}

MangaRemoteServerSummary _remoteServer(Map<String, Object?> row) {
  final summary = MangaRemoteServerSummary(
    instanceId: row['instance_id'] as String,
    displayName: row['display_name'] as String,
    kind: MangaRemoteKind.values.byName(row['kind'] as String),
    consentVersion: row['consent_version'] as int,
  );
  if (!validMangaInstanceId(summary.instanceId) || summary.sourceId.decimal != row['source_id']) {
    throw const FormatException('漫画图源身份异常');
  }
  _checkRemoteText(summary.displayName);
  return summary;
}

// 离线索引也用于读后删除。损坏的路径不能指向整本书、图源目录或其它防护范围。
String? _offlinePath(String? path) {
  if (path == null) return null;
  final parts = path.split('/');
  if (parts.length != 4) throw const FormatException('离线章节路径无效');
  try {
    MangaExternalPaths.validateRelativePath(parts, allowedRoots: const {'downloads'});
  } on ArgumentError {
    throw const FormatException('离线章节路径无效');
  }
  return path;
}

MangaOfflineChapter _offlineChapter(Map<String, Object?> row) => MangaOfflineChapter(
  chapterId: row['chapter_id'] as int,
  mangaId: row['manga_id'] as int,
  pageCount: row['page_count'] as int,
  bytes: row['bytes'] as int,
  asCbz: row['as_cbz'] == 1,
  pinned: row['pinned'] == 1,
  revision: row['revision'] as String,
  externalPath: _offlinePath(row['external_path'] as String?),
  publishedAt: DateTime.parse(row['published_at'] as String).toUtc(),
);

Map<String, Object?> _taskRow(MangaDownloadTask task) {
  if (!validMangaInstanceId(task.instanceId)) throw const FormatException('图源标识无效');
  if (task.error != null && !safeMangaRemoteText(task.error!)) throw const FormatException('图源内容无效');
  return {
    'chapter_id': task.chapterId,
    'instance_id': task.instanceId,
    'status': task.status.name,
    'position': task.position,
    'completed_pages': task.completedPages,
    'total_pages': task.totalPages,
    'bytes': task.bytes,
    'error': task.error,
    'updated_at': task.updatedAt.toUtc().toIso8601String(),
  };
}

final _keyFormat = RegExp(r'^[a-zA-Z0-9_:.~-]{1,512}$');

void _checkRemoteKey(String key) {
  if (!_keyFormat.hasMatch(key)) throw const FormatException('图源内容标识无效');
}

void _checkRemoteText(String text, {int maxLength = 512}) {
  if (!safeMangaTitle(text, maxLength: maxLength)) {
    throw const FormatException('图源内容无效');
  }
}
