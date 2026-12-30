import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/local/manga_database.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  test('只取最近十二个有效校园日，跨零点算一天，同日连发保留最后上传时刻', () {
    final now = campusMoment('2026-12-31', 60);
    final latest = now.millisecondsSinceEpoch;
    final midnight = campusMoment('2026-12-31', 0).millisecondsSinceEpoch;
    const day = Duration.millisecondsPerDay;
    int? interval(List<int> dates) => computeSmartIntervalDays(dates, now: now);
    int next(List<int> dates) => computeSmartNextUpdate(
      dates,
      status: MangaStatus.ongoing,
      strategy: UpdateStrategy.alwaysUpdate,
      now: now,
    );

    for (final dates in [
      <int>[],
      [0, -1, latest + 1, latest + day],
      [midnight, latest, latest, latest + 1, 0],
    ]) {
      expect(interval(dates), isNull);
      expect(next(dates), 0);
    }
    expect(next([midnight - 1, midnight]), midnight + day);
    expect(interval([latest, latest - 7 * day, latest - 15 * day]), 8);
    expect(interval([latest, latest - 180 * day]), 90);
    final dates = [
      for (var i = 1; i < 12; i++) latest - 7 * i * day,
      for (var i = 0; i < 30; i++) latest - (84 + i) * day,
      for (var i = 0; i < 24; i++) latest + i,
      for (var i = 1; i < 36; i++) latest - i,
    ];
    expect(interval(dates), 7);
    expect(next(dates), latest + 7 * day);
  });

  group('预计日历', () {
    late MangaDatabase db;
    setUp(() async {
      final root = await Directory.systemTemp.createTemp('manga-upcoming-');
      addTearDown(() => root.delete(recursive: true));
      db = MangaDatabase(p.join(root.path, 'manga.db'));
      await db.open();
      addTearDown(db.close);
    });

    test('校园零点含左不含右，完整统计同毫秒千本和空日，按时刻和书号翻页', () async {
      final start = campusMoment('2026-12-31', 0);
      final lo = start.millisecondsSinceEpoch;
      final hi = campusMoment('2027-01-01', 0).millisecondsSinceEpoch;
      final batch = db.raw.batch();
      void book(int id, int ms, {bool favorite = true, bool ended = false, bool once = false}) {
        batch.insert('manga', {
          'id': id,
          'title': '样本$id',
          'source_id': '17',
          'remote_url': 'book$id',
          'status': (ended ? MangaStatus.completed : MangaStatus.ongoing).index,
          'update_strategy': (once ? UpdateStrategy.onlyFetchOnce : UpdateStrategy.alwaysUpdate).index,
          'favorite': favorite ? 1 : 0,
          'next_update': ms,
        });
      }

      for (var id = 1; id <= 1001; id++) {
        book(id, lo);
      }
      book(1002, lo - 1);
      book(1003, hi + 1);
      book(1004, hi);
      book(1005, lo, favorite: false);
      book(1006, lo, ended: true);
      book(1007, lo, once: true);
      book(1008, campusMoment('2027-01-14', 0).millisecondsSinceEpoch);
      await batch.commit(noResult: true);

      final summaries = await db.upcomingDaySummaries(start);
      expect(summaries.map((s) => s.day), [for (var i = 0; i < 14; i++) DateTime.utc(2026, 12, 31 + i)]);
      expect(summaries.map((s) => s.count), [1001, 2, ...List.filled(12, 0)]);
      final ids = <int>[];
      MangaUpcomingCursor? after;
      for (final size in [500, 500, 1]) {
        final page = await db.upcomingBooksForDay(summaries.first.day, after: after, limit: 500);
        expect(page.day, summaries.first.day);
        expect(page.items, hasLength(size));
        expect(page.items.first.day, page.day);
        expect(page.items.first.sourceName, '17');
        expect(page.items.first.intervalDays, isNull);
        expect(page.items.first.coverPath, isNull);
        ids.addAll(page.items.map((e) => e.mangaId));
        expect(page.hasMore, ids.length < 1001);
        after = page.nextCursor;
        expect(after, page.hasMore ? MangaUpcomingCursor(nextUpdate: lo, mangaId: ids.last) : null);
      }
      expect(ids, [for (var id = 1; id <= 1001; id++) id]);

      final tomorrow = summaries[1].day;
      final first = await db.upcomingBooksForDay(tomorrow, limit: 1);
      expect(first.items.single.mangaId, 1004);
      final last = await db.upcomingBooksForDay(tomorrow, after: first.nextCursor, limit: 1);
      expect(last.items.single.mangaId, 1003);
      expect((last.hasMore, last.nextCursor), (false, null));
      final empty = await db.upcomingBooksForDay(summaries.last.day);
      expect(empty.items, isEmpty);
      expect((empty.hasMore, empty.nextCursor), (false, null));
      await expectLater(db.upcomingBooksForDay(tomorrow, limit: 0), throwsRangeError);
      await expectLater(db.upcomingDaySummaries(start, days: 0), throwsRangeError);
    });

    test('同步先排未来上传再采样，同日连发不挤掉周更，旧日历和单日页共用周期与本机封面', () async {
      await db.raw.insert('source', {'id': '17', 'name': '样本图源'});
      await db.raw.insert('manga_plugin_source', {
        'instance_id': 'js_17', 'source_id': '17', 'plugin_id': 'demo', 'repo_id': 'demo',
        'enabled': 1, 'revoked': 0, 'sha256': '',
      });
      final now = campusMoment(campusToday(), 0);
      final latest = now.subtract(const Duration(hours: 12)).millisecondsSinceEpoch;
      const week = Duration.millisecondsPerDay * 7;
      final dates = [
        for (var i = 0; i < 36; i++) latest - i,
        for (var i = 0; i < 24; i++) latest + 2 * week + i,
        latest - week,
        latest - 2 * week,
      ];
      final id = await db.syncPluginManga(
        'js_17',
        const MangaRemoteMangaItem(id: 'book', title: '样本'),
        [for (var i = 0; i < dates.length; i++) MangaRemoteChapterItem(id: 'c$i', name: '第$i话')],
        status: MangaStatus.ongoing,
        uploadDates: dates,
      );
      final name = 'covers/${'a' * 64}.png';
      final cover = File(p.join(db.baseDirectory, name));
      await cover.create(recursive: true);
      await db.raw.update('manga', {'cover_path': name}, where: 'id=?', whereArgs: [id]);
      final summaries = await db.upcomingDaySummaries(now);
      expect(summaries.where((s) => s.count > 0).single.day, summaries[6].day);
      final page = await db.upcomingBooksForDay(summaries[6].day);
      for (final entry in [page.items.single, (await db.upcomingBooks(now)).single]) {
        expect(entry.mangaId, id);
        expect(entry.day, summaries[6].day);
        expect(entry.nextUpdate.millisecondsSinceEpoch, latest + week);
        expect(entry.intervalDays, 7);
        expect(entry.coverPath, cover.path);
        expect(entry.sourceName, '样本图源');
      }
      await db.raw.update('source', {'name': ''}, where: 'id=?', whereArgs: ['17']);
      expect((await db.upcomingBooks(now)).single.sourceName, '17');
    });
  });
}
