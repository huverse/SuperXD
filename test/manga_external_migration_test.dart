import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:superxd/domain/manga_backup.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/local/manga_database.dart';
import 'package:superxd/local/manga_local_store.dart';

void main() {
  late MangaDatabase db;
  const remote = MangaRemoteServerSummary(instanceId: 'sample', kind: MangaRemoteKind.komga, displayName: '样本图源');
  const external = 'downloads/样本图源/测试漫画/第02话.cbz';
  final now = DateTime.utc(2026);

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });
  setUp(() async {
    final root = await Directory.systemTemp.createTemp('manga-migration-');
    addTearDown(() => root.delete(recursive: true));
    db = MangaDatabase(p.join(root.path, 'manga.db'));
    await db.open();
    addTearDown(db.close);
  });

  Future<void> publish(int book, int chapter, String path) => db.publishOfflineChapter(
    MangaOfflineChapter(
      chapterId: chapter,
      mangaId: book,
      pageCount: 2,
      bytes: 1024,
      asCbz: true,
      publishedAt: now,
      externalPath: path,
    ),
    MangaDownloadTask(
      chapterId: chapter,
      mangaId: book,
      instanceId: remote.instanceId,
      title: '测试漫画',
      chapterName: '第02话',
      updatedAt: now,
      status: MangaDownloadStatus.published,
    ),
  );

  test('v10 升级并重复迁移，保留私有章和新发布的外部章', () async {
    // 还原旧表结构，不依赖新版 SQLite 的删列语法。
    await db.raw.execute('DROP TABLE offline_chapter');
    await db.raw.execute('''CREATE TABLE offline_chapter(
      chapter_id INTEGER PRIMARY KEY, manga_id INTEGER NOT NULL,
      page_count INTEGER NOT NULL CHECK(page_count>0), bytes INTEGER NOT NULL CHECK(bytes>0),
      as_cbz INTEGER NOT NULL, pinned INTEGER NOT NULL, published_at TEXT NOT NULL, revision TEXT NOT NULL DEFAULT ''
    )''');
    await db.raw.execute('CREATE INDEX offline_book ON offline_chapter(manga_id,chapter_id)');
    await db.raw.insert('offline_chapter', {
      'chapter_id': 1,
      'manga_id': 10,
      'page_count': 3,
      'bytes': 2048,
      'as_cbz': 0,
      'pinned': 1,
      'published_at': now.toIso8601String(),
      'revision': 'old',
    });
    for (final repeat in [false, true]) {
      await db.raw.setVersion(10);
      await db.close();
      await db.open(mustExist: true);
      expect(await db.raw.getVersion(), MangaDatabase.schemaVersion);
      final columns = await db.raw.rawQuery('PRAGMA table_info(offline_chapter)');
      final column = columns.singleWhere((row) => row['name'] == 'external_path');
      expect((column['type'], column['notnull']), ('TEXT', 0));
      final original = (await db.offlineChapter(1))!;
      expect((original.externalPath, original.asCbz, original.pinned, original.revision), (null, false, true, 'old'));
      if (!repeat) await publish(10, 2, external);
      expect((await db.offlineChapters(mangaId: 10)).map((item) => item.externalPath), [null, external]);
    }
  });

  test('离线索引拒绝越界路径，损坏的路径不能用于读后删除', () async {
    for (final path in ['local/图源/书/章', 'downloads/图源/书', 'downloads/图源/../章']) {
      await expectLater(publish(10, 2, path), throwsFormatException);
    }
    expect(await db.offlineChapter(2), isNull);
    await publish(10, 2, external);
    await db.raw.update('offline_chapter', {'external_path': 'downloads/图源/书/..'});
    await expectLater(db.offlineChapter(2), throwsFormatException);
  });

  test('外部归档按需枚举前可离线续读，首次普通开章补全有限预览且重扫保留', () async {
    Future<String?> scan(int modified) => saveLocalManga(
      db,
      manga: BackupManga(source: MihonSourceId.local, url: '样本', title: '样本', favorite: true),
      coverPath: null,
      chapters: [
        (
          data: BackupChapter(url: '样本/甲.cbz', name: '甲', dateUpload: modified),
          pageCount: 0,
          pageNames: const <String>[],
        ),
      ],
      imported: false,
    );
    await scan(100);
    await db.savePreferences(const MangaLibraryPreferences(downloadedOnly: true));
    final book = (await db.library()).single.id;
    Future<MangaChapterRecord> chapter() async => (await db.chapters(book)).single;
    final id = (await chapter()).id;
    expect((await chapter()).pageCount, isNull);
    expect((await db.manga(book))!.resume?.chapterId, id);
    final pages = List.generate(12, (i) => MangaReaderPageDescriptor(pageIndex: i, name: '$i.png'));
    await db.openChapter(id, pages: pages, revision: 'first');
    expect((await chapter()).pageCount, isNull);
    final opened = await db.openChapter(id, pages: pages, revision: 'first', cacheLocalPreview: true);
    expect(opened.chapter.pageCount, 12);
    expect(opened.chapter.pageNames, hasLength(10));
    await scan(100);
    expect((await chapter()).pageCount, 12);
    expect((await db.readerLocation(id)).firstPageName, '0.png');
    await scan(200);
    expect((await chapter()).pageCount, isNull);
    expect((await db.readerLocation(id)).firstPageName, isNull);
  });

  test('读后删除先核对在读租约，未能删除外部文件时只撤计划并保留索引', () async {
    await db.saveRemoteServer(remote);
    final book = await db.syncRemoteManga(
      remote.instanceId,
      const MangaRemoteMangaItem(id: 'book', title: '测试漫画'),
      const [MangaRemoteChapterItem(id: 'second', name: '第02话')],
    );
    final chapter = (await db.chapters(book)).single.id;
    expect((await db.remoteChapter(chapter)).sourceName, remote.displayName);
    await publish(book, chapter, external);
    await db.setChapter(chapter, read: true);
    await db.scheduleReadDeletion(chapter, now);
    var attempts = 0;
    for (var minute = 0; minute <= 2; minute++) {
      final removed = await db.takeReadDeletions(
        now.add(Duration(minutes: minute)),
        (_) => minute == 0,
        deleteExternal: (item) async {
          attempts++;
          expect(item.externalPath, external);
          return minute == 2;
        },
      );
      if (minute == 1) {
        expect(await db.nextReadDeletion(), isNull);
        await db.scheduleReadDeletion(chapter, now);
      }
      expect(attempts, minute);
      expect(removed, hasLength(minute == 2 ? 1 : 0));
      expect(await db.offlineChapter(chapter), minute == 2 ? isNull : isNotNull);
    }
    expect(await db.nextReadDeletion(), isNull);
  });
}
