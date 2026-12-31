import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:superxd/domain/manga_backup.dart';
import 'package:superxd/domain/manga_maintenance_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/domain/manga_tracker_models.dart';
import 'package:superxd/local/manga_database.dart';
import 'package:superxd/local/manga_rows.dart';

void main() {
  final before = DateTime.utc(2024, 2, 28, 15, 59);
  final midnight = DateTime.utc(2024, 2, 28, 16);
  late MangaDatabase db;
  late int mangaId;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    final root = await Directory.systemTemp.createTemp('sxd-heatmap-');
    addTearDown(() => root.delete(recursive: true));
    db = MangaDatabase(p.join(root.path, 'manga.db'));
    await db.open();
    addTearDown(db.close);
    mangaId = await db.raw.insert(
      'manga',
      mangaRow(BackupManga(source: MihonSourceId.local, url: 'sample', title: '样本', favorite: true)),
    );
  });

  Future<int> chapter(double number) => db.raw.insert('chapter', {
    'manga_id': mangaId,
    ...chapterRow(BackupChapter(name: '第$number话', url: 'ch/$number', chapterNumber: number)),
  });

  Future<MangaWriteOutcome> read(
    int id, {
    int sequence = 1,
    int page = 0,
    int duration = 1000,
    DateTime? at,
    bool completed = false,
    bool incognito = false,
  }) => db.commitReadingProgress(
    MangaReaderProgressCommit(
      chapterId: id,
      anchor: MangaChapterAnchor(pageIndex: page, sequence: sequence, revision: 'v1'),
      readAt: (at ?? midnight).millisecondsSinceEpoch,
      readDuration: duration,
      completed: completed,
      incognito: incognito,
    ),
  );

  Future<void> bind(MangaTrackerProvider provider, {int mediaId = 42}) =>
      db.upsertTrackerEntry(MangaTrackerEntryView(mangaId: mangaId, provider: provider, mediaId: mediaId, title: '样本'));

  test('提交阅读进度后藏书摘要更新，清空历史不抹掉章节已读状态', () async {
    final id = await chapter(1);
    await MangaDatabase.recompute(db.raw, mangaId);
    final initial = await db.statsSummary();
    expect((initial.books, initial.finished, initial.chapters, initial.readChapters), (1, 0, 1, 0));
    expect(await read(id, completed: true), MangaWriteOutcome.applied);
    final completed = await db.statsSummary();
    expect((completed.finished, completed.readChapters), (1, 1));
    expect((await db.readingHeatmap(midnight)).activeDays, 1);
    await db.clearHistory();
    expect((await db.readingHeatmap(midnight)).activeDays, 0);
    final cleared = await db.statsSummary();
    expect((cleared.finished, cleared.readChapters), (1, 1));
  });

  test('v4 升级按校园日分批回填，忽略未读历史，重开不重复累计', () async {
    await db.raw.execute('DROP TRIGGER manga_unlink_intent');
    await db.raw.execute('DROP TRIGGER manga_rebind_intent');
    for (final table in ['manga_reading_daily', 'manga_track_intent', 'manga_maintenance_pref']) {
      await db.raw.execute('DROP TABLE $table');
    }
    final batch = db.raw.batch();
    for (var i = 1; i <= 302; i++) {
      batch.insert('chapter', {
        'manga_id': mangaId,
        'id': i,
        'remote_url': 'ch/$i',
        'name': '第$i话',
        'is_read': i == 301 ? 1 : 0,
        'last_page_read': 2,
      });
      batch.insert('history', {
        'chapter_id': i,
        'read_at': i == 302 ? 0 : (i <= 300 ? before : midnight).millisecondsSinceEpoch,
        'read_duration': 100,
      });
    }
    await batch.commit(noResult: true);
    await db.raw.setVersion(4);
    await db.close();
    await db.open(mustExist: true);
    expect(await db.raw.getVersion(), MangaDatabase.schemaVersion);
    final map = await db.readingHeatmap(midnight, days: 2);
    expect(map.days.map((d) => d.day), ['2024-02-28', '2024-02-29']);
    expect(map.days.map((d) => d.sessions), [300, 1]);
    expect(map.days.map((d) => d.durationMs), [30000, 100]);
    expect(map.days.map((d) => d.pagesRead), [900, 3]);
    expect(map.days.map((d) => d.chaptersCompleted), [0, 1]);
    expect((await db.maintenancePreferences()).enabled, isFalse);
    expect(await db.pendingTrackerIntents(), isEmpty);
    await db.close();
    await db.open(mustExist: true);
    expect((await db.readingHeatmap(midnight)).totalDurationMs, 30100);
  });

  test('UTC 15:59 与 16:00 分日，重复序号和回翻不累计页数，完成只算一次', () async {
    final id = await chapter(1);
    expect(await read(id, at: before), MangaWriteOutcome.applied);
    expect(await read(id, sequence: 2, page: 4, completed: true), MangaWriteOutcome.applied);
    expect(await read(id, sequence: 2, page: 8), MangaWriteOutcome.rejected);
    expect(await read(id, sequence: 3, page: 1, duration: 0, completed: true), MangaWriteOutcome.applied);
    final map = await db.readingHeatmap(midnight);
    expect(map.generatedDay, '2024-02-29');
    expect(map.days, hasLength(366));
    expect(map.days.first.day, '2023-03-01');
    expect(map.days.last.day, map.generatedDay);
    for (var i = 1; i < map.days.length; i++) {
      final delta = DateTime.parse('${map.days[i].day}T00:00Z')
          .difference(DateTime.parse('${map.days[i - 1].day}T00:00Z'));
      expect(delta, const Duration(days: 1));
    }
    expect(map.days[364].pagesRead, 1);
    expect(map.days.last.pagesRead, 4);
    expect(map.days.last.sessions, 1);
    expect(map.totalDurationMs, 2000);
    expect(map.totalPagesRead, 5);
    expect(map.totalChaptersCompleted, 1);
    expect(map.currentStreak, 2);
    expect((await db.readingHeatmap(before)).totalChaptersCompleted, 0);
  });

  test('强度有五档，空日中断连续阅读，窗口不会超过 366 天', () async {
    final id = await chapter(1);
    for (final (day, minutes) in [(1, 1), (2, 10), (3, 30), (5, 60)]) {
      await read(
        id,
        at: DateTime.utc(2024, 3, day),
        duration: Duration(minutes: minutes).inMilliseconds,
        sequence: day,
      );
    }
    final map = await db.readingHeatmap(DateTime.utc(2024, 3, 5), days: 5);
    expect(map.days.map((d) => d.level), [1, 2, 3, 0, 4]);
    expect((map.activeDays, map.currentStreak, map.longestStreak), (4, 1, 3));
    final next = await db.readingHeatmap(DateTime.utc(2024, 3, 6), days: 1000);
    expect(next.days, hasLength(366));
    expect(next.currentStreak, 0);
    expect(next.longestStreak, 3);
  });

  test('隐身零写入，开关关闭或章号无效时不排入追踪队列', () async {
    final id = await chapter(1);
    await bind(MangaTrackerProvider.bangumi);
    await read(id, completed: true);
    expect(await db.pendingTrackerIntents(), isEmpty);
    await db.saveMaintenancePreferences(const MangaMaintenancePreferences(autoTrack: true));
    final hidden = await chapter(2);
    final changes = await db.raw.rawQuery('SELECT total_changes()');
    expect(await read(hidden, incognito: true, completed: true), MangaWriteOutcome.applied);
    expect(await db.raw.rawQuery('SELECT total_changes()'), changes);
    expect((await db.readingHeatmap(midnight)).totalChaptersCompleted, 1);
    await read(await chapter(-1), completed: true);
    expect(await db.pendingTrackerIntents(), isEmpty);
    await read(hidden, completed: true);
    expect((await db.pendingTrackerIntents()).single.targetChapter, 2);
  });

  test('v15 未知推送升级后须人工核对，重开和按章清理都保留提醒', () async {
    const provider = MangaTrackerProvider.aniList;
    final id = provider.syncId;
    await bind(provider);
    await db.raw.execute('ALTER TABLE manga_track_intent DROP COLUMN verification');
    await db.raw.insert('manga_track_intent', {
      'manga_id': mangaId, 'tracker_id': id, 'target_chapter': 3, 'state': 'unknown', 'updated_at': 1,
    });
    await db.raw.setVersion(15);
    await db.close();
    await db.open(mustExist: true);
    expect(await db.raw.getVersion(), 16);
    final migrated = (await db.trackerIntent(mangaId, id))!;
    expect((migrated.state, migrated.targetChapter), (MangaTrackerSyncState.unknown, 3));
    expect(migrated.legacyManualVerify, isTrue);
    await db.close();
    await db.open(mustExist: true);
    await db.clearTrackerIntent(mangaId, id, throughChapter: 3);
    expect(await db.trackerIntent(mangaId, id), migrated);
    expect((await db.trackerEntries(mangaId)).single.legacyManualVerify, isTrue);
    await db.clearTrackerIntent(mangaId, id, throughChapter: 3, verified: true);
    expect(await db.trackerIntent(mangaId, id), isNull);

    // v16 新建的纯进度意向同样没有预期字段，普通重开不能把它误标为旧版。
    await db.upsertTrackerIntent(mangaId, id, 4, state: MangaTrackerSyncState.unknown);
    await db.close();
    await db.open(mustExist: true);
    expect((await db.trackerIntent(mangaId, id))!.legacyManualVerify, isFalse);
  });

  test('旧追踪意向升级保留进度，日期待核对跨重开和后续阅读，核实后只余较高进度', () async {
    await db.saveMaintenancePreferences(const MangaMaintenancePreferences(autoTrack: true));
    await bind(MangaTrackerProvider.aniList);
    final id = MangaTrackerProvider.aniList.syncId;
    await db.upsertTrackerIntent(mangaId, id, 2);
    await db.raw.execute('ALTER TABLE manga_track_intent DROP COLUMN verification');
    await db.raw.setVersion(15);
    await db.close();
    await db.open(mustExist: true);
    final pending = (await db.trackerIntent(mangaId, id))!;
    expect((pending.targetChapter, pending.legacyManualVerify), (2, false));
    const MangaTrackerVerification expected = (
      chapter: 3, start: '', finish: '2026-01-03', private: true, score: 80, status: 1,
    );
    await db.upsertTrackerIntent(mangaId, id, 3, state: MangaTrackerSyncState.unknown, verification: expected);
    // 已有列时重走升级，不覆盖新版写入的预期字段。
    await db.raw.setVersion(15);
    await db.close();
    await db.open(mustExist: true);
    await read(await chapter(4), completed: true);
    expect((await db.trackerIntent(mangaId, id))!.verification, expected);
    await db.clearTrackerIntent(mangaId, id, throughChapter: 3, verified: true);
    final remaining = (await db.trackerIntent(mangaId, id))!;
    expect((remaining.state, remaining.targetChapter, remaining.verification), (MangaTrackerSyncState.pending, 4, null));
  });

  test('追踪只排入直连服务，合并保持最远章号与待核对，重绑或解绑清除旧目标', () async {
    await db.saveMaintenancePreferences(const MangaMaintenancePreferences(autoTrack: true));
    for (final provider in MangaTrackerProvider.values) {
      await bind(provider);
    }
    await read(await chapter(12.5), completed: true);
    await db.upsertTrackerIntent(mangaId, 5, 12.5, state: MangaTrackerSyncState.unknown);
    await read(await chapter(3), completed: true);
    final intents = await db.pendingTrackerIntents();
    expect(intents.map((i) => i.trackerId), unorderedEquals([1, 2, 4, 5, 7, 11]));
    expect(intents.map((i) => i.targetChapter), everyElement(12.5));
    expect(intents.singleWhere((i) => i.trackerId == 5).state, MangaTrackerSyncState.unknown);
    await db.clearTrackerIntent(mangaId, 11, throughChapter: 12);
    expect(await db.pendingTrackerIntents(), hasLength(6));
    for (final id in [1, 2, 4, 7]) {
      await db.clearTrackerIntent(mangaId, id);
    }
    await bind(MangaTrackerProvider.bangumi, mediaId: 43);
    expect((await db.pendingTrackerIntents()).single.trackerId, 11);
    await db.deleteTrackerEntry(mangaId, 11);
    expect(await db.pendingTrackerIntents(), isEmpty);
  });

  test('头部服务不可用时保留旧目标并让后续意向先执行，已解绑的不会复活', () async {
    await db.saveMaintenancePreferences(const MangaMaintenancePreferences(autoTrack: true));
    await bind(MangaTrackerProvider.bangumi);
    await bind(MangaTrackerProvider.mangaBaka);
    await read(await chapter(2), completed: true);
    final first = await db.pendingTrackerIntents(limit: 1);
    expect(first.single.trackerId, 5);
    await db.deferTrackerIntents(first);
    expect((await db.pendingTrackerIntents(limit: 1)).single.trackerId, 11);
    await db.deleteTrackerEntry(mangaId, 5);
    await db.deferTrackerIntents(first);
    expect((await db.pendingTrackerIntents()).single.trackerId, 11);
  });

  test('追踪意图写入失败时，同一事务中的进度、历史和统计全部回滚', () async {
    await db.saveMaintenancePreferences(const MangaMaintenancePreferences(autoTrack: true));
    await bind(MangaTrackerProvider.mangaBaka);
    final id = await chapter(5);
    await db.raw.execute('''
      CREATE TRIGGER fail_intent BEFORE INSERT ON manga_track_intent
      BEGIN SELECT RAISE(ABORT, 'intent failure'); END''');
    await expectLater(read(id, completed: true), throwsA(isA<DatabaseException>()));
    for (final table in ['manga_track_intent', 'manga_reading_daily', 'chapter_anchor', 'history']) {
      expect(await db.raw.query(table), isEmpty, reason: table);
    }
    expect((await db.raw.query('chapter')).single['is_read'], 0);
  });
}
