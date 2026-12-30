import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/local/manga_database.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late MangaDatabase db;
  setUp(() async {
    db = MangaDatabase(inMemoryDatabasePath);
    await db.open();
    addTearDown(db.close);
  });

  final day = DateTime.utc(2026, 12, 31);
  final lo = campusMoment('2026-12-31', 0).millisecondsSinceEpoch;
  final hi = campusMoment('2027-01-01', 0).millisecondsSinceEpoch;

  Future<void> book(int id, {String source = '0', int? added}) async {
    await db.raw.insert('manga', {
      'id': id, 'title': '样本$id', 'source_id': source, 'remote_url': 'book$id', 'favorite_at': added ?? lo - 2,
    });
  }

  Future<void> chapter(int id, int manga, int time, {
    double number = -1, int page = 0, bool read = false, bool bookmark = false, int? pages, int access = 0,
  }) async {
    await db.raw.insert('chapter', {
      'id': id, 'manga_id': manga, 'date_fetch': time, 'name': '第$id话', 'remote_url': 'c$id',
      'chapter_number': number, 'is_read': read ? 1 : 0, 'bookmark': bookmark ? 1 : 0,
      'last_page_read': page, 'page_count': pages, 'content_access': access,
    });
  }

  Future<void> offline(int id, int manga) async {
    await db.raw.execute('''
      INSERT INTO offline_chapter(chapter_id,manga_id,page_count,bytes,as_cbz,pinned,published_at)
      VALUES(?,?,1,100,1,0,'2026-01-01T00:00:00Z')''', [id, manga]);
  }

  Iterable<int> ids(Iterable<MangaUpdateEntry> entries) => entries.map((e) => e.chapterId);

  test('混合升降序的四段游标逐条翻页，插入新记录不重复，整组复用冻结窗口', () async {
    await book(1);
    await book(2);
    await chapter(1, 1, lo, number: 6);
    await chapter(2, 1, lo + 1, number: 3.5);
    await chapter(3, 1, lo + 1, number: 3.5);
    await chapter(4, 1, lo + 1, number: 2);
    await chapter(5, 2, lo + 1, number: 99);
    await chapter(6, 1, lo - 1);
    await MangaDatabase.recomputeAll(db.raw, [1, 2]);

    final first = await db.recentUpdatesPage(days: 1, limit: 1, beforeMs: lo + 1);
    expect(first.items.single.chapterId, 3);
    expect(first.beforeMs, lo + 1);
    expect(first.nextCursor, MangaUpdateCursor(fetchedAt: lo + 1, mangaId: 1, chapterNumber: 3.5, chapterId: 3));
    await chapter(7, 1, lo + 2);
    await chapter(8, 1, lo + 1, number: 10);
    await MangaDatabase.recompute(db.raw, 1);
    var page = first;
    for (final expected in [2, 4, 5, 1]) {
      expect(page.hasMore, isTrue);
      page = await db.recentUpdatesPage(days: 1, limit: 1, beforeMs: first.beforeMs, after: page.nextCursor);
      expect(page.items.single.chapterId, expected);
    }
    expect((page.nextCursor, page.hasMore), (null, false));
    expect(ids(await db.updatesForBookDay(day, 1, days: 1, beforeMs: first.beforeMs)), [8, 3, 2, 4, 1]);
    expect(ids((await db.recentUpdatesPage(days: 1, beforeMs: lo + 2)).items), [7, 8, 3, 2, 4, 5, 1]);
    await expectLater(db.recentUpdatesPage(limit: 0), throwsRangeError);
    await expectLater(db.recentUpdatesPage(days: 366), throwsRangeError);
  });

  test('同日整组超出一页，排除入架旧目录、隐藏章和跨午夜章，按快照日计算滚动范围', () async {
    await book(1, added: lo - 1);
    final batch = db.raw.batch();
    for (var i = 1; i <= 64; i++) {
      batch.insert('chapter', {
        'id': i, 'manga_id': 1, 'name': '第$i话', 'remote_url': 'c$i', 'date_fetch': i == 64 ? hi - 1 : lo,
      });
      batch.insert('chapter_scanlator', {'chapter_id': i, 'scanlator': i == 63 ? '甲' : '乙'});
    }
    await batch.commit(noResult: true);
    await chapter(65, 1, hi);
    await chapter(66, 1, lo - 1);
    await MangaDatabase.recompute(db.raw, 1);
    expect(ids(await db.updatesForBookDay(DateTime.utc(2026, 12, 30), 1, beforeMs: hi)), isEmpty);
    await db.setExcludedScanlators(1, {'甲'});
    final first = await db.recentUpdatesPage(beforeMs: hi - 1);
    expect(first.items, hasLength(60));
    expect(first.hasMore, isTrue);
    expect(ids(await db.updatesForBookDay(day, 1, beforeMs: hi)), [64, for (var i = 62; i >= 1; i--) i]);
    expect(await db.updatesForBookDay(day, 1, beforeMs: hi, days: 1), isEmpty);
    expect(await db.updatesForBookDay(day, 1, beforeMs: lo - 1), isEmpty);
  });

  test('分页前叠加已开始、书签、离线、分类和来源，整组沿用相同筛选', () async {
    await book(1);
    await book(2, source: '17');
    await db.raw.insert('source', {'id': '17', 'name': ''});
    await db.raw.insert('manga_category', {'manga_id': 2, 'category_id': 3});
    await chapter(1, 1, lo, pages: 0);
    await chapter(2, 1, lo, page: 3, pages: -1);
    await chapter(3, 1, lo, page: 2, read: true, bookmark: true);
    await chapter(4, 2, lo, page: 4, bookmark: true, number: 4.5);
    await chapter(5, 2, lo, page: 2, number: 5);
    await offline(4, 2);
    await MangaDatabase.recomputeAll(db.raw, [1, 2]);

    Future<Iterable<int>> filtered(MangaUpdateFilter filter) async =>
        ids((await db.recentUpdatesPage(filter: filter, beforeMs: lo)).items);
    expect(await filtered(const MangaUpdateFilter(unread: true)), [2, 1, 5, 4]);
    expect(await filtered(const MangaUpdateFilter(started: true)), [2, 5, 4]);
    expect(await filtered(const MangaUpdateFilter(bookmarked: true)), [3, 4]);
    expect(await filtered(const MangaUpdateFilter(downloaded: true)), [1, 4]);
    expect(await filtered(const MangaUpdateFilter(categoryId: 0)), [3, 2, 1]);
    expect(await filtered(const MangaUpdateFilter(categoryId: 3)), [5, 4]);
    expect(await filtered(const MangaUpdateFilter(sourceId: '17')), [5, 4]);
    const all = MangaUpdateFilter(
      unread: true, started: true, downloaded: true, bookmarked: true, categoryId: 3, sourceId: '17',
    );
    final page = await db.recentUpdatesPage(filter: all, limit: 1, beforeMs: lo);
    expect(page.hasMore, isFalse);
    final item = page.items.single;
    expect((item.chapterId, item.chapterNumber, item.lastPageRead), (4, 4.5, 4));
    expect((item.read, item.bookmarked, item.offline, item.local), (false, true, true, false));
    expect((item.sourceId, item.sourceName), ('17', '17'));
    expect(ids(await db.updatesForBookDay(day, 2, filter: all, beforeMs: lo)), [4]);
    expect(await db.updatesForBookDay(day, 1, filter: all, beforeMs: lo), isEmpty);
  });

  test('新旧更新查询与入队的逐章授权一致，排除离线、本地、受限、未绑定和被撤销的源', () async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await book(1, source: '17', added: now - 1);
    await book(2, source: '18', added: now - 1);
    await book(3, added: now - 1);
    await db.raw.insert('source', {'id': '17', 'name': '远端'});
    await db.raw.insert('source', {'id': '18', 'name': '扩展'});
    await db.raw.insert('remote_source', {
      'instance_id': 'demo', 'source_id': '17', 'kind': 'komga', 'display_name': '远端', 'consent_version': 1,
    });
    await db.raw.insert('manga_plugin_source', {
      'instance_id': 'js_18', 'source_id': '18', 'plugin_id': 'demo', 'repo_id': 'demo',
      'enabled': 1, 'revoked': 0, 'sha256': '',
    });
    for (var i = 1; i <= 7; i++) {
      final manga = i <= 5 ? 1 : i - 4;
      await chapter(i, manga, now, access: i <= 3 ? i - 1 : 0, page: i, bookmark: true);
      if (i != 4) await db.raw.insert('remote_binding', {'manga_id': manga, 'chapter_id': i});
    }
    await offline(5, 1);
    await MangaDatabase.recomputeAll(db.raw, [1, 2, 3]);

    Future<void> check(Set<int> expected, {String sourceName = '远端'}) async {
      final entries = (await db.recentUpdatesPage()).items;
      final eligible = await db.remoteChapters(ids(entries));
      expect(entries, hasLength(7));
      expect(ids(entries.where((e) => e.downloadable)), unorderedEquals(expected));
      for (final e in entries) {
        expect(e.downloadable, eligible.containsKey(e.chapterId) && !e.offline && !e.local);
      }
      final legacy = await db.recentUpdates();
      expect(ids(legacy.where((e) => e.downloadable)), unorderedEquals(expected));
      expect((legacy.first.sourceName, legacy.first.lastPageRead, legacy.first.bookmarked), (sourceName, 5, true));
    }

    await check({1, 2, 6});
    await db.raw.update('manga_plugin_source', {'enabled': 0});
    await check({1, 2});
    await db.raw.update('manga_plugin_source', {'enabled': 1, 'revoked': 1});
    await check({1, 2});
    await db.raw.delete('source', where: "id='17'");
    await check({}, sourceName: '17');
  });
}
