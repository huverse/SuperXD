import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:superxd/domain/manga_backup.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/domain/manga_widget.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/local/manga_database.dart';
import 'package:superxd/local/manga_rows.dart';
import 'package:superxd/local/manga_tachibk_codec.dart';
import 'package:superxd/local/manga_workspace.dart';
import 'package:superxd_manga_native/superxd_manga_native.dart';

const _codec = MangaTachibkCodec();
const _unknownFlags = -0x7ffff800; // 同时置位 int32 符号位和第 11 位。
const _readerTables = ['manga_reader_pref', 'manga_book_reader_pref', 'chapter_anchor'];

File _fixture(String name) => File('test/fixtures/manga_native/$name').absolute;

void main() {
  late Directory root;
  late Directory base;
  late Directory cache;
  late MangaWorkspacePort workspace;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  Future<void> open() async {
    workspace = await openLocalMangaWorkspace(base, cacheDirectory: cache);
    addTearDown(workspace.close);
  }

  setUp(() async {
    root = await Directory.systemTemp.createTemp('manga-reader-db-');
    addTearDown(() => root.delete(recursive: true));
    base = Directory(p.join(root.path, 'manga'));
    cache = await Directory(p.join(root.path, 'cache')).create();
    await open();
  });

  Future<MangaChapterRecord> seed() async {
    final dir = await Directory(p.join(base.path, 'local', '星海', '第1话')).create(recursive: true);
    for (final (i, suffix) in ['png', 'jpg', 'webp'].indexed) {
      await _fixture('page.$suffix').copy(p.join(dir.path, '$i.$suffix'));
    }
    await workspace.scanLocal();
    final entry = (await workspace.library()).single;
    return (await workspace.chapters(entry.id)).single;
  }

  Future<void> restore(BackupManga book) async {
    final input = File(p.join(root.path, 'input.tachibk'));
    await _codec.encode(Backup(backupManga: [book])).pipe(input.openWrite());
    final plan = await workspace.inspectBackup(input);
    try {
      await workspace.restoreBackup(plan);
    } finally {
      await workspace.discardBackup(plan);
    }
  }

  test('v1 磁盘库原位升级，保留书架偏好、阅读记录和 viewer_flags', () async {
    final chapter = await seed();
    await workspace.savePreferences(const MangaLibraryPreferences(view: MangaViewMode.list));
    await workspace.close();

    // 仅移去阅读器的表，保留其余表验证重复升级，按旧版字段填充历史和页码。
    final db = MangaDatabase(p.join(base.path, 'manga.db'));
    await db.open();
    addTearDown(db.close);
    for (final table in _readerTables) {
      await db.raw.execute('DROP TABLE $table');
    }
    await db.raw.setVersion(1);
    await db.raw.update('manga', {'viewer_flags': _unknownFlags | 2});
    await db.raw.update('chapter', {'last_page_read': 1});
    await db.raw.insert('history', {'chapter_id': chapter.id, 'read_at': 12000, 'read_duration': 2345});
    await MangaDatabase.recompute(db.raw, chapter.mangaId);
    await db.close();

    await db.open(mustExist: true);
    expect(await db.raw.getVersion(), MangaDatabase.schemaVersion);
    for (final table in _readerTables) {
      expect(await db.raw.query(table), isEmpty);
    }
    expect((await db.preferences()).view, MangaViewMode.list);
    expect((await db.library()).single.lastRead, 12000);
    expect((await db.history()).single.readDuration, 2345);
    expect((await db.bookReaderSettings(chapter.mangaId)).viewerFlags, _unknownFlags | 2);
    await db.close();

    await open();
    final session = await workspace.openChapter(chapter.id);
    expect(session.chapter.data.lastPageRead, 1);
    expect(session.anchor, isNull);
  });

  test('影子恢复保留本机偏好，修改方向与模式再导出保留有符号高位和其他字段', () async {
    BackupManga book(int flags) => BackupManga(
      source: MihonSourceId.local,
      url: '星海',
      title: '星海',
      initialized: true,
      notes: '旧笔记',
      viewer: 3,
      chapterFlags: 45,
      viewerFlags: flags,
    );
    await restore(book(_unknownFlags | 1));
    final id = (await workspace.library()).single.id;
    final settings = await workspace.bookReaderSettings(id);
    expect(settings.mode, MangaReadingMode.ltr);
    expect(settings.viewerFlags, _unknownFlags | 1);

    const preferences = MangaReaderPreferences(
      mode: MangaReadingMode.continuousVertical,
      orientation: MangaReaderOrientation.reversePortrait,
      scaleMode: MangaScaleMode.fitHeight,
      progressPosition: MangaProgressPosition.verticalRight,
      widePageMode: MangaWidePageMode.splitReverse,
      autoScrollSeconds: 8,
      cropBorders: true,
      grayscale: true,
      customBrightness: true,
      brightness: -0.25,
      filterColor: 0x883311ff,
    );
    await workspace.saveReaderPreferences(preferences);
    // 即使调用方只提供受支持的低位，存储层仍应保留原始高位。
    await workspace.saveBookReaderSettings(
      id,
      const MangaBookReaderSettings(
        doublePageShift: true,
        autoScrollSeconds: 9,
      ).copyWith(mode: MangaReadingMode.webtoon, orientation: MangaReaderOrientation.landscape),
    );
    await restore(book(0));
    await workspace.close();
    await open();
    final saved = await workspace.bookReaderSettings(id);
    expect(saved.viewerFlags, _unknownFlags | 0x1c);
    expect(saved.mode, MangaReadingMode.webtoon);
    expect(saved.orientation, MangaReaderOrientation.landscape);
    expect(saved.doublePageShift, isTrue);
    expect(saved.autoScrollSeconds, 9);
    final global = await workspace.readerPreferences();
    expect(global.toJson(), preferences.toJson());
    expect(global.brightness, -0.25);
    expect(global.mode, MangaReadingMode.continuousVertical);

    final output = await workspace.exportBackup(const MangaExportOptions());
    try {
      final books = <BackupManga>[];
      final report = await _codec.decode(output.openRead(), onManga: books.add);
      expect(report.metadata.backupPreferences, isEmpty);
      final exported = books.single;
      expect(exported.viewerFlags, _unknownFlags | 0x1c);
      expect((exported.viewer, exported.chapterFlags, exported.notes), (3, 45, '旧笔记'));
    } finally {
      await output.delete();
    }
    await workspace.saveBookReaderSettings(id, saved.copyWith(resetAutoScroll: true));
    expect((await workspace.bookReaderSettings(id)).autoScrollSeconds, isNull);
  });

  test('上下章按章节号定位，筛选跳过的章不提示缺章', () async {
    final first = await seed();
    for (final number in [2, 5, 7]) {
      final chapter = await Directory(p.join(base.path, 'local', '星海', '第$number话')).create();
      await _fixture('page.png').copy(p.join(chapter.path, '0.png'));
    }
    await workspace.scanLocal();
    // 离线索引只作展示快照，邻章筛选后重新批查，不改变跳章的复验条件。
    final id = first.mangaId;
    await workspace.close();
    final db = MangaDatabase(p.join(base.path, 'manga.db'));
    await db.open();
    try {
      await db.raw.execute('''
        INSERT INTO offline_chapter(chapter_id,manga_id,page_count,bytes,as_cbz,pinned,published_at)
        SELECT id,manga_id,1,100,1,0,'2026-01-01T00:00:00Z' FROM chapter WHERE chapter_number IN (1,5,7)''');
    } finally {
      await db.close();
    }
    await open();
    final chapters = await workspace.chapters(id);
    final current = chapters.singleWhere((c) => c.chapterNumber == 5);
    final next = chapters.singleWhere((c) => c.chapterNumber == 7);
    const byNumber = MangaChapterFilter(sort: MangaChapterSort.number);
    expect(await workspace.chapterRank(id, current.id, filter: byNumber), (rank: 2, total: 4));
    final session = await workspace.openChapter(current.id, prefetch: true);
    expect(session.offlineChapterIds, {current.id, next.id});
    expect(session.next!.offline, isFalse);
    expect(await workspace.canReuseReaderPrefetch(session), isTrue);
    expect((session.previous!.chapterNumber, session.next!.chapterNumber), (2, 7));
    expect((session.missingBefore, session.missingAfter), (2, 1));
    expect((await workspace.openChapter(first.id)).previous, isNull);
    expect((await workspace.openChapter(next.id)).next, isNull);
    await workspace.setChapter(first.id, bookmark: true);
    await workspace.setChapter(next.id, bookmark: true);
    final filtered = await workspace.refreshReaderNeighbors(
      session,
      const MangaChapterFilter(sort: MangaChapterSort.number, bookmarked: MangaFilter.include),
    );
    expect(filtered.offlineChapterIds, {first.id, current.id, next.id});
    expect(session.offlineChapterIds, {current.id, next.id});
    expect(await workspace.canReuseReaderPrefetch(session), isFalse);
    expect(await workspace.canReuseReaderPrefetch(filtered), isTrue);
    expect((filtered.previous!.id, filtered.next!.id), (first.id, next.id));
    expect((filtered.missingBefore, filtered.missingAfter), (0, 0));
  });

  test('从目录设封面按魔数落盘，拒绝串书和伪图，旧封面仍可用', () async {
    final chapter = await seed();
    final id = chapter.mangaId;
    final dir = Directory(p.join(base.path, 'local', '星海', '第1话'));
    // 模拟扩展名与格式不一致，不能把 JPEG 直接当作 PNG 保存。
    final original = await _fixture('page.jpg').copy(p.join(dir.path, '0.png'));
    await workspace.setCoverFromPage(id, chapter.id, 0);
    final book = (await workspace.manga(id))!;
    expect(book.customCover, isTrue);
    final cover = File(book.coverPath!);
    expect(p.dirname(cover.path), p.join(base.path, 'covers'));
    expect(p.extension(cover.path), '.jpg');
    expect(await cover.readAsBytes(), await original.readAsBytes());

    await workspace.importArchive(_fixture('page.zip'), title: '月海', fileName: '1.cbz');
    final other = (await workspace.library()).singleWhere((item) => item.id != id);
    await expectLater(workspace.setCoverFromPage(other.id, chapter.id, 0), throwsStateError);
    expect((await workspace.manga(other.id))!.customCover, isFalse);
    await expectLater(workspace.setCoverFromPage(id, chapter.id, 3), throwsRangeError);
    await File(p.join(dir.path, '1.jpg')).writeAsString('invalid');
    await expectLater(
      workspace.setCoverFromPage(id, chapter.id, 1),
      throwsA(anyOf(isA<FormatException>(), isA<MangaNativeException>())),
    );
    expect((await workspace.manga(id))!.coverPath, cover.path);
    expect(await cover.readAsBytes(), await original.readAsBytes());

    await workspace.setCoverFromPage(id, chapter.id, 2);
    expect(await cover.exists(), isFalse);
    final replacement = File((await workspace.manga(id))!.coverPath!);
    expect(await replacement.readAsBytes(), await _fixture('page.webp').readAsBytes());
    expect(cache.listSync(recursive: true).whereType<File>(), isEmpty);
  });

  test('归档页可设封面，导出缓存按实际图片格式命名，关闭工作区清理遗留副本', () async {
    await workspace.importArchive(_fixture('multi.zip'), title: '星海', fileName: '卷一.cbz');
    final id = (await workspace.library()).single.id;
    final chapter = (await workspace.chapters(id)).single;
    await workspace.setCoverFromPage(id, chapter.id, 1);
    final book = (await workspace.manga(id))!;
    expect(book.customCover, isTrue);
    final cover = File(book.coverPath!);
    expect(p.extension(cover.path), '.jpg');
    final copy = await workspace.stageReaderPageForExport(chapter.id, 1);
    expect(p.isWithin(cache.path, copy.path), isTrue);
    expect(p.extension(copy.path), '.jpg');
    expect(await copy.readAsBytes(), await cover.readAsBytes());
    expect(cache.listSync(recursive: true).whereType<File>().map((f) => f.path), [copy.path]);
    await workspace.close();
    expect(await copy.exists(), isFalse);
    expect(await cover.exists(), isTrue);
  });

  MangaReaderProgressCommit progress(
    MangaReaderChapterSession session, {
    int sequence = 2,
    int page = 1,
    int readAt = 30000,
    int duration = 3456,
    String? revision,
    bool completed = false,
    bool incognito = false,
  }) => MangaReaderProgressCommit(
    chapterId: session.chapter.id,
    anchor: MangaChapterAnchor(
      pageIndex: page,
      x: 0.75,
      y: 0.125,
      half: PageHalf.right,
      revision: revision ?? session.revision,
      sequence: sequence,
    ),
    readAt: readAt,
    readDuration: duration,
    completed: completed,
    incognito: incognito,
  );

  test('只有普通阅读生效后发布桌面卡，重置历史清空，隐身与旧序号不发布', () async {
    final chapter = await seed();
    await workspace.close();
    final published = <MangaWidgetSnapshot>[];
    workspace = await openLocalMangaWorkspace(
      base,
      cacheDirectory: cache,
      onWidgetChanged: (snapshot) async => published.add(snapshot),
    );
    addTearDown(workspace.close);
    final session = await workspace.openChapter(chapter.id);
    expect((await workspace.readingWidgetSnapshot()).hasReading, isFalse);
    await workspace.commitReadingProgress(progress(session, incognito: true));
    expect(published, isEmpty);
    final commit = progress(session);
    await workspace.commitReadingProgress(commit);
    await workspace.commitReadingProgress(commit);
    await workspace.commitReadingProgress(progress(session, sequence: 3, page: 2, incognito: true));
    final latest = published.single;
    expect(latest.hasReading, isTrue);
    expect(latest.title, '星海');
    expect(latest.pageLabel, '第 2 页');
    expect(latest.mangaId, chapter.mangaId);
    await workspace.resetHistory(mangaId: chapter.mangaId);
    expect(published.last.hasReading, isFalse);
    expect(published.last.title, isEmpty);
  });

  test('手动改已读和排除组刷新桌面卡，批量成功或部分成功只发布一次', () async {
    final first = await seed();
    final id = first.mangaId;
    await workspace.commitReadingProgress(progress(await workspace.openChapter(first.id)));
    await workspace.close();
    final db = MangaDatabase(p.join(base.path, 'manga.db'));
    await db.open();
    final width = mangaChunks(List.generate(500, (i) => i)).first.length;
    final batch = db.raw.batch();
    for (var n = 2; n <= width + 1; n++) {
      batch.insert('chapter', {
        'manga_id': id, 'remote_url': '星海/第$n话', 'name': '第$n话', 'chapter_number': n,
      });
    }
    await batch.commit(noResult: true);
    await db.raw.execute("INSERT INTO chapter_scanlator SELECT id,'乙组' FROM chapter WHERE id<>?", [first.id]);
    await MangaDatabase.recompute(db.raw, id);
    await db.close();

    final published = <MangaWidgetSnapshot>[];
    workspace = await openLocalMangaWorkspace(
      base, cacheDirectory: cache, onWidgetChanged: (card) async => published.add(card),
    );
    addTearDown(workspace.close);
    final chapters = await workspace.chapters(id, filter: const MangaChapterFilter(sort: MangaChapterSort.number), limit: 500);
    await workspace.setChapter(first.id, bookmark: true);
    await expectLater(workspace.setChapter(-1, read: true), throwsStateError);
    expect(published, isEmpty);
    await workspace.setChapter(first.id, read: true);
    expect(published.single.chapterName, '第2话');
    await workspace.setExcludedScanlators(id, {'乙组'});
    expect(published.last.pageLabel, '重读');
    await workspace.setExcludedScanlators(id, {});
    expect(published.last.chapterName, '第2话');
    await workspace.markPreviousRead(chapters[2].id);
    expect(published.last.chapterName, '第3话');
    await workspace.markAllRead({id}, false);
    expect(published.last.chapterName, '第1话');
    final ids = chapters.map((c) => c.id).toSet();
    published.clear();
    await workspace.setChapters(ids, read: true, onApplied: (_) {});
    expect(published.single.pageLabel, '重读');
    published.clear();
    await expectLater(
      workspace.setChapters({...ids.take(width), -1}, read: false, onApplied: (_) {}),
      throwsStateError,
    );
    expect((published.single.chapterName, published.single.pageLabel), ('第1话', '第 1 页'));
  });

  test('无效的页码、修订、时长均不计入阅读进度', () async {
    final chapter = await seed();
    final session = await workspace.openChapter(chapter.id);
    for (final invalid in [
      progress(session, page: -1),
      progress(session, page: session.pages.length),
      progress(session, revision: 'stale'),
      progress(session, duration: -1),
    ]) {
      expect(await workspace.commitReadingProgress(invalid), MangaWriteOutcome.rejected);
    }
    expect(await workspace.history(), isEmpty);
    expect((await workspace.openChapter(chapter.id)).anchor, isNull);
    expect(await workspace.commitReadingProgress(progress(session)), MangaWriteOutcome.applied);
  });

  test('重开恢复原图锚点，拒绝重复和倒序提交，历史取较晚时间并累计实际时长', () async {
    final chapter = await seed();
    final session = await workspace.openChapter(chapter.id);
    final first = progress(session);
    expect(await workspace.commitReadingProgress(first), MangaWriteOutcome.applied);
    await workspace.close();
    await open();
    final reopened = await workspace.openChapter(chapter.id);
    final anchor = reopened.anchor!;
    expect((anchor.pageIndex, anchor.sequence, anchor.revision), (1, 2, session.revision));
    expect((anchor.x, anchor.y, anchor.half), (0.75, 0.125, PageHalf.right));
    expect(reopened.chapter.data.lastPageRead, 1);
    expect(reopened.chapter.read, isFalse);

    final stale = progress(session, sequence: 1, page: 2, readAt: 50000, completed: true);
    expect(await workspace.commitReadingProgress(first), MangaWriteOutcome.rejected);
    expect(await workspace.commitReadingProgress(stale), MangaWriteOutcome.rejected);
    expect((await workspace.history()).single.readDuration, 3456);
    expect((await workspace.library()).single.readCount, 0);
    expect((await workspace.openChapter(chapter.id)).anchor!.pageIndex, 1);

    final last = progress(reopened, sequence: 3, page: 2, readAt: 20000, duration: 789, completed: true);
    expect(await workspace.commitReadingProgress(last), MangaWriteOutcome.applied);
    final history = (await workspace.history()).single;
    expect((history.readAt, history.readDuration), (30000, 4245));
    final entry = (await workspace.library()).single;
    expect((entry.readCount, entry.unreadCount, entry.lastRead), (1, 0, 30000));
    final finished = (await workspace.chapters(chapter.mangaId)).single;
    expect((finished.read, finished.data.lastPageRead), (true, 2));

    // 有意回翻不撤销已读，手动标未读才清页码和锚点。
    final back = progress(reopened, sequence: 4, page: 0, duration: 0);
    expect(await workspace.commitReadingProgress(back), MangaWriteOutcome.applied);
    final returned = await workspace.openChapter(chapter.id);
    expect((returned.chapter.read, returned.anchor!.pageIndex), (true, 0));
    await workspace.setChapter(chapter.id, read: false);
    final reset = await workspace.openChapter(chapter.id);
    expect((reset.chapter.read, reset.chapter.data.lastPageRead, reset.anchor), (false, 0, null));
    expect((await workspace.history()).single.readDuration, 4245);
  });

  test('先扫描再恢复补齐阅读设置，仅在页码前进时舍弃精确锚点', () async {
    final chapter = await seed();
    final session = await workspace.openChapter(chapter.id);
    await workspace.commitReadingProgress(progress(session));
    for (final page in [0, 1, 2]) {
      await restore(
        BackupManga(
          source: MihonSourceId.local,
          url: '星海',
          viewerFlags: page == 0 ? _unknownFlags | 2 : 4,
          chapters: [BackupChapter(url: chapter.data.url, name: chapter.name, lastPageRead: page)],
        ),
      );
      final fresh = await workspace.openChapter(chapter.id);
      expect((await workspace.bookReaderSettings(chapter.mangaId)).viewerFlags, _unknownFlags | 2);
      if (page < 2) {
        expect(fresh.chapter.data.lastPageRead, 1);
        expect((fresh.anchor!.pageIndex, fresh.anchor!.y), (1, 0.125));
      } else {
        expect(fresh.chapter.data.lastPageRead, 2);
        expect(fresh.anchor, isNull);
      }
    }
  });

  test('隐身提交返回成功，既不写入阅读数据也不使已预检备份失效', () async {
    final chapter = await seed();
    final session = await workspace.openChapter(chapter.id);
    final backup = await workspace.exportBackup(const MangaExportOptions());
    final plan = await workspace.inspectBackup(backup);
    await backup.delete();
    try {
      final hidden = progress(session, page: 2, completed: true, incognito: true);
      expect(await workspace.commitReadingProgress(hidden), MangaWriteOutcome.applied);
      expect(await workspace.history(), isEmpty);
      final entry = (await workspace.library()).single;
      expect((entry.readCount, entry.lastRead), (0, 0));
      final fresh = await workspace.openChapter(chapter.id);
      expect((fresh.chapter.read, fresh.chapter.data.lastPageRead, fresh.anchor), (false, 0, null));
      await workspace.restoreBackup(plan);
    } finally {
      await workspace.discardBackup(plan);
    }
    await workspace.close();
    final db = MangaDatabase(p.join(base.path, 'manga.db'));
    await db.open();
    addTearDown(db.close);
    Future<int> changes() async => (await db.raw.rawQuery('SELECT total_changes()')).single.values.single as int;
    expect(await db.commitReadingProgress(progress(session)), MangaWriteOutcome.applied);
    final before = await changes();
    final hidden = progress(session, sequence: 3, page: 2, completed: true, incognito: true);
    expect(await db.commitReadingProgress(hidden), MangaWriteOutcome.applied);
    expect(await changes(), before);
    expect((await db.history()).single.readDuration, 3456);
  });

  test('摘要更新失败回滚章节、历史和锚点，原提交可在故障解除后完整生效', () async {
    final chapter = await seed();
    final session = await workspace.openChapter(chapter.id);
    final commit = progress(session, page: 2, completed: true);
    await workspace.close();
    final db = MangaDatabase(p.join(base.path, 'manga.db'));
    await db.open();
    addTearDown(db.close);
    await db.raw.execute('''CREATE TRIGGER fail_summary BEFORE UPDATE ON manga_library_summary
        BEGIN SELECT RAISE(ABORT,'summary'); END''');
    await expectLater(db.commitReadingProgress(commit), throwsA(isA<DatabaseException>()));
    expect(await db.raw.query('chapter_anchor'), isEmpty);
    expect(await db.raw.query('history'), isEmpty);
    final unchanged = (await db.chapters(chapter.mangaId)).single;
    expect((unchanged.read, unchanged.data.lastPageRead), (false, 0));
    expect((await db.library()).single.lastRead, 0);

    await db.raw.execute('DROP TRIGGER fail_summary');
    expect(await db.commitReadingProgress(commit), MangaWriteOutcome.applied);
    expect((await db.history()).single.readDuration, 3456);
    expect((await db.library()).single.readCount, 1);
    expect((await db.raw.query('chapter_anchor')).single['sequence'], 2);
  });

  test('同刻阅读取较大章节主键，排除汉化组后详情与历史分别定位，增量摘要与重算一致', () async {
    final chapter = await seed();
    final id = chapter.mangaId;
    final dir = await Directory(p.join(base.path, 'local', '星海', '第2话')).create();
    await _fixture('page.jpg').copy(p.join(dir.path, '0.jpg'));
    await File(p.join(dir.path, 'ComicInfo.xml'))
        .writeAsString('<ComicInfo><Translator>乙组</Translator></ComicInfo>');
    await workspace.scanLocal();
    final first = await workspace.openChapter(chapter.id);
    final second = await workspace.openChapter(first.next!.id);
    expect(second.chapter.id, greaterThan(chapter.id));
    await workspace.markAllRead({id}, true);
    await workspace.close();
    final db = MangaDatabase(p.join(base.path, 'manga.db'));
    await db.open();
    addTearDown(db.close);

    Future<void> compare(MangaReaderProgressCommit commit) async {
      expect(await db.commitReadingProgress(commit), MangaWriteOutcome.applied);
      final incremental = await db.raw.query('manga_library_summary');
      await MangaDatabase.recompute(db.raw, id);
      expect(await db.raw.query('manga_library_summary'), incremental);
    }

    await compare(progress(first, incognito: true));
    expect((await db.manga(id))!.recentChapterId, isNull);
    await compare(progress(first, completed: true));
    await compare(progress(second, page: 0, completed: true));
    await compare(progress(first, sequence: 3));
    expect((await db.library()).single.readCount, 2);
    expect((await db.manga(id))!.recentChapterId, second.chapter.id);
    await db.markAllRead({id}, false);
    expect(await db.raw.query('chapter_anchor'), isEmpty);
    await db.setExcludedScanlators(id, {'乙组'});
    await compare(progress(second, sequence: 4, page: 0, completed: true, readAt: 45000));
    expect((await db.manga(id))!.recentChapterId, chapter.id);
    expect((await db.history()).single.chapterId, second.chapter.id);
    final visible = (await db.library()).single;
    expect((visible.lastRead, visible.readCount, visible.unreadCount), (30000, 0, 1));
  });
}
