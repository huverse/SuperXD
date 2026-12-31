// 依 Mihon e4329370 的合并语义构造合成数据，通过真实 SQLite 文件验证恢复与回读。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:superxd/device/signed_content.dart';
import 'package:superxd/domain/campus_crypto.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_backup.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_maintenance_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_settings_models.dart';
import 'package:superxd/domain/manga_sidecar_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/gateway/manga/manga_gateway_workspace.dart';
import 'package:superxd/local/manga_auto_backup.dart';
import 'package:superxd/local/manga_backup_service.dart';
import 'package:superxd/local/manga_database.dart';
import 'package:superxd/local/manga_plugin_store.dart';
import 'package:superxd/local/manga_remote_vault.dart';
import 'package:superxd/local/manga_tachibk_codec.dart';
import 'package:superxd/local/manga_workspace.dart';

import 'manga_test_plugin_support.dart';

const _codec = MangaTachibkCodec();
const _source = MihonSourceId(-3100117499901280806);
const _book = '/a';
const _chapter = '/a/1';

Backup _original() => Backup(
  backupSources: const [BackupSource(sourceId: _source, name: '原图源', language: 'zh')],
  backupCategories: const [
    BackupCategory(name: '伪默认', id: 0, order: 1),
    BackupCategory(name: '收藏集', id: 50, order: 41),
    BackupCategory(name: '连载', order: 78),
  ],
  backupManga: [
    BackupManga(
      source: _source,
      url: _book,
      title: '甲',
      initialized: true,
      author: '作者甲',
      genre: ['校园'],
      altTitles: ['甲集'],
      notes: '原笔记',
      chapterFlags: -2147483648,
      viewer: 3,
      viewerFlags: 1028,
      dateAdded: 1700000000001,
      categories: [1, 41, 78, 99],
      memo: utf8.encode('{"key":"local","onlyLocal":1}'),
      excludedScanlators: ['甲组'],
      chapters: [
        BackupChapter(
          url: _chapter,
          name: '序',
          lastPageRead: 17,
          dateFetch: 1600000000001,
          dateUpload: 1500000000001,
          sourceOrder: -9,
          chapterNumber: 1.25,
          volume: '2',
          number: '1.25a',
          note: '原章节附注',
          memo: utf8.encode('{"key":"ch-local"}'),
          scanlators: ['甲组', '乙组'],
        ),
      ],
      history: const [BackupHistory(url: _chapter, lastRead: 5000, readDuration: 80)],
      tracking: [
        for (var id = 1; id <= 12; id++)
          BackupTracking(syncId: id, libraryId: 9007199254740993 + id, mediaId: id * 10, lastChapterRead: 2.5, score: 8.75, private: true),
      ],
    ),
  ],
);

Backup _incoming() => Backup(
  backupManga: [
    BackupManga(
      source: _source,
      url: _book,
      title: '甲新版',
      initialized: true,
      author: '作者乙',
      notes: '外部笔记',
      viewerFlags: 3,
      chapterFlags: 2,
      favoriteModifiedAt: 1600000000,
      categories: [98],
      memo: utf8.encode('{"key":"remote","onlyRemote":2}'),
      excludedScanlators: ['甲组', '丙组'],
      chapters: [
        BackupChapter(
          url: _chapter,
          name: '外部',
          read: true,
          lastPageRead: 4,
          dateFetch: 1700000000002,
          sourceOrder: 9,
          memo: utf8.encode('{"key":"ch-remote","page":4}'),
        ),
        BackupChapter(url: _chapter, name: '重复', bookmark: true, lastPageRead: 32),
        BackupChapter(url: '/a/2', name: '次章', scanlators: ['丙组']),
      ],
      history: const [
        BackupHistory(url: _chapter, lastRead: 6000, readDuration: 50),
        BackupHistory(url: _chapter, lastRead: 4000, readDuration: 70),
        BackupHistory(url: '/missing', lastRead: 9000, readDuration: 10),
      ],
      tracking: const [
        BackupTracking(syncId: 2, libraryId: 9, mediaId: 88, lastChapterRead: 6.5),
        BackupTracking(syncId: 3, libraryId: 10, mediaIdInt: 30, lastChapterRead: 1),
      ],
    ),
  ],
);

Backup _untrusted() => Backup(
  backupExtensionStores: const [
    BackupExtensionStore(
      indexUrl: 'https://example.invalid/index',
      name: '未授权仓库',
      contactWebsite: 'https://example.invalid',
      signingKey: 'synthetic-untrusted-key',
    ),
  ],
  backupPreferences: const [
    BackupPreference(key: 'view', value: StringPreferenceValue('coverOnly')),
    BackupPreference(key: '__PRIVATE_demo', value: StringPreferenceValue('synthetic-private-value')),
  ],
  backupSourcePreferences: [
    BackupSourcePreferences(
      sourceKey: 'source_${_source.decimal}',
      prefs: const [BackupPreference(key: '__APP_STATE_trust', value: BooleanPreferenceValue(true))],
    ),
  ],
);

void main() {
  late Directory root;
  late Directory base;
  late Directory cache;
  late File mainFile;
  late File rollback;
  late File input;
  late List<String> log;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });
  setUp(() async {
    final previousLog = campusLog;
    log = [];
    campusLog = log.add;
    addTearDown(() {
      campusLog = previousLog;
    });
    root = await Directory.systemTemp.createTemp('manga-restore-');
    addTearDown(() => root.delete(recursive: true));
    base = await Directory(p.join(root.path, 'manga')).create();
    cache = await Directory(p.join(root.path, 'cache')).create();
    mainFile = File(p.join(base.path, 'manga.db'));
    rollback = File('${mainFile.path}.bak');
    input = File(p.join(root.path, 'input.tachibk'));
  });

  Future<File> write(Backup backup, {bool compressed = true}) async {
    await _codec.encode(backup, compressed: compressed).pipe(input.openWrite());
    return input;
  }

  Future<void> expectClean() async {
    expect(await rollback.exists(), isFalse);
    expect(await base.list(recursive: true).where((e) => p.basename(e.path).startsWith('manga_shadow_')).toList(), isEmpty);
    expect(await cache.list(recursive: true).where((e) => e is File).toList(), isEmpty);
  }

  group('工作区', () {
    late MangaWorkspacePort workspace;
    setUp(() async {
      workspace = await openLocalMangaWorkspace(base, cacheDirectory: cache);
      addTearDown(workspace.close);
    });

    Future<MangaRestoreSummary> restore(Backup backup, {int conflicts = 0}) async {
      final plan = await workspace.inspectBackup(await write(backup));
      try {
        expect(plan.conflicts, conflicts);
        final summary = await workspace.restoreBackup(plan);
        expect(summary.conflicts, conflicts);
        return summary;
      } finally {
        await workspace.discardBackup(plan);
      }
    }

    Future<({List<BackupManga> books, Backup metadata})> export([MangaExportOptions options = const MangaExportOptions()]) async {
      final output = await workspace.exportBackup(options);
      try {
        expect(p.isWithin(cache.path, output.path), isTrue);
        expect(p.extension(output.path), '.tachibk');
        final books = <BackupManga>[];
        final report = await _codec.decode(output.openRead(), onManga: books.add);
        expect(report.isGzip, isTrue);
        return (books: books, metadata: report.metadata);
      } finally {
        await output.delete();
      }
    }

    test('裸包预检无写入，确认只读暂存快照，分类按顺位经名称重映射', () async {
      final localId = await workspace.createCategory('收藏集');
      final plan = await workspace.inspectBackup(await write(_original(), compressed: false));
      expect(plan.report.isGzip, isFalse);
      expect(plan.report.mangaCount, 1);
      expect(plan.report.chapterCount, 1);
      expect(plan.report.trackerIds, hasLength(12));
      expect(await workspace.library(), isEmpty);
      expect(await workspace.categories(), hasLength(2));
      await input.writeAsString('外部文件已被替换');
      final summary = await workspace.restoreBackup(plan);
      await workspace.discardBackup(plan);
      expect(summary.trackingCount, 12);
      final categories = await workspace.categories();
      expect(categories.where((c) => !c.isDefault).map((c) => c.name), unorderedEquals(['收藏集', '连载']));
      final newId = categories.singleWhere((c) => c.name == '连载').id;
      final entry = (await workspace.library()).single;
      expect(entry.categoryIds, {localId, newId});
      expect(entry.source, _source);
      expect(entry.sourceName, '原图源');
      expect(entry.favoriteAt, 1700000000001);
      await expectClean();
    });

    test('分类重排冻结入队快照并作废预检，导出按新顺位，恢复按名称关联', () async {
      await restore(_original());
      final other = await workspace.createCategory('短篇');
      final before = [
        for (final category in await workspace.categories())
          if (!category.isDefault) (id: category.id, name: category.name),
      ];
      final target = [before[1].id, other, before[0].id];
      final stale = await workspace.inspectBackup(await write(_incoming()));
      final pending = workspace.reorderCategories(before, target);
      before.clear();
      target.clear();
      await pending;
      await expectLater(workspace.restoreBackup(stale), throwsStateError);
      await workspace.discardBackup(stale);

      final output = await export();
      expect(output.metadata.backupCategories.map((c) => (c.order, c.name)), [(1, '连载'), (2, '短篇'), (3, '收藏集')]);
      expect(output.books.single.categories, unorderedEquals([1, 3]));
      final next = await openLocalMangaWorkspace(Directory(p.join(root.path, 'reordered')));
      addTearDown(next.close);
      await next.createCategory('短篇');
      final file = await workspace.exportBackup(const MangaExportOptions());
      final plan = await next.inspectBackup(file);
      await file.delete();
      await next.restoreBackup(plan);
      await next.discardBackup(plan);
      final categories = (await next.categories()).where((c) => !c.isDefault);
      expect(categories.map((c) => c.name), ['短篇', '连载', '收藏集']);
      final ids = (await next.library()).single.categoryIds;
      expect(ids, categories.where((c) => c.name != '短篇').map((c) => c.id).toSet());
      await expectClean();
    });

    test('新书仅从标准包有效章节位初始化，字母排序不映射为获取时间，原值可再导出', () async {
      const preserved = -0x80000000 | 0x300008;
      const flags = <String, int?>{
        '/missing': null,
        '/zero': 0,
        '/unknown': preserved,
        '/invalid': 0x066,
        '/letters': 0x300,
        '/letters-bookmarked': 0x320,
        '/number-reserved': 0x166,
        '/source': 0x001,
        '/number': 0x100,
        '/upload': preserved | 0x243,
      };
      await restore(
        Backup(backupManga: [
          for (final item in flags.entries)
            BackupManga(source: _source, url: item.key, title: item.key, chapterFlags: item.value),
        ]),
      );
      final filters = {
        for (final entry in await workspace.library()) entry.url: (await workspace.manga(entry.id))!.savedChapterFilter,
      };
      expect(filters.keys, unorderedEquals(flags.keys));
      for (final key in ['/missing', '/zero', '/unknown', '/invalid', '/letters']) {
        expect(filters[key], isNull, reason: key);
      }
      final fallback = filters['/letters-bookmarked']!;
      expect((fallback.sort, fallback.descending, fallback.bookmarked), (MangaChapterSort.number, false, MangaFilter.include));
      final source = filters['/source']!;
      expect((source.sort, source.descending), (MangaChapterSort.sourceOrder, true));
      final number = filters['/number']!;
      expect((number.sort, number.descending), (MangaChapterSort.number, true));
      final upload = filters['/upload']!;
      expect((upload.sort, upload.descending), (MangaChapterSort.uploadDate, false));
      expect((upload.unread, upload.bookmarked), (MangaFilter.include, MangaFilter.exclude));
      // 同一本书回放配对侧车，不能把降级后的本机排序反写到标准包。
      final standard = await workspace.exportBackup(const MangaExportOptions());
      const passphrase = 'sample-backup-passphrase';
      final sidecar = await workspace.exportSidecar(standard, passphrase: passphrase);
      try {
        await workspace.restoreSidecar(sidecar, passphrase: passphrase);
      } finally {
        await standard.delete();
        await sidecar.delete();
      }
      expect(
        {for (final book in (await export()).books) book.url: book.chapterFlags},
        {for (final item in flags.entries) item.key: item.value ?? 0},
      );
    });

    test('按来源与地址合并，已初始化资料、笔记、标志和同名 memo 取本地', () async {
      await restore(_original());
      final before = (await workspace.library()).single;
      await workspace.setNotes(before.id, '修改过的笔记');
      await restore(_incoming(), conflicts: 1);
      final entry = (await workspace.library()).single;
      expect(entry.id, before.id);
      expect(entry.title, '甲');
      expect(entry.author, '作者甲');
      expect(entry.categoryIds, before.categoryIds);
      expect(entry.favoriteAt, 1600000000000);
      final detail = (await workspace.manga(entry.id))!;
      expect(detail.savedChapterFilter, isNull);
      final book = detail.data;
      expect(book.notes, '修改过的笔记');
      expect(book.effectiveViewerFlags, 1028);
      expect(book.chapterFlags, -2147483648);
      expect(jsonDecode(utf8.decode(book.memo)), {'key': 'local', 'onlyLocal': 1, 'onlyRemote': 2});

      await restore(
        Backup(
          backupCategories: const [BackupCategory(name: '新集', id: 55, order: 66)],
          backupManga: [
            BackupManga(source: _source, url: _book, favorite: false, categories: [66]),
            BackupManga(source: const MihonSourceId(2), url: _book, title: '异源'),
          ],
        ),
      );
      final id = (await workspace.categories()).singleWhere((c) => c.name == '新集').id;
      final entries = await workspace.library();
      expect(entries, hasLength(2));
      final merged = entries.singleWhere((e) => e.id == before.id);
      expect(merged.categoryIds, {id});
      expect(merged.favoriteAt, 1600000000000);
    });

    test('未初始化的本地记录可补入新资料，保留原笔记与旧阅读设置', () async {
      await restore(
        Backup(
          backupManga: [BackupManga(source: _source, url: _book, title: '占位', viewer: 2, notes: '早期笔记')],
        ),
      );
      final id = (await workspace.library()).single.id;
      const filter = MangaChapterFilter(sort: MangaChapterSort.fetchDate, descending: true, unread: MangaFilter.include);
      await workspace.saveMangaChapterFilter(id, filter);
      await restore(_original());
      final entry = (await workspace.library()).single;
      expect(entry.title, '甲');
      expect(entry.favoriteAt, 1700000000001);
      final detail = (await workspace.manga(entry.id))!;
      expect(detail.data.initialized, isTrue);
      expect(detail.data.effectiveViewerFlags, 2);
      expect(detail.chapterFilterOverride, MangaChapterFilterCodec.encode(filter));
      expect(detail.data.chapterFlags, 0x002);
      expect((await export()).books.single.chapterFlags, 0x002);
      expect(detail.notes, '早期笔记');
      expect((await workspace.library(query: 'author:作者甲')).single.id, entry.id);
    });

    test('先折叠重复章再并本地，历史包内求和、跨包取大，重放不增加时长', () async {
      await restore(_original());
      for (var pass = 0; pass < 2; pass++) {
        final summary = await restore(_incoming(), conflicts: 1);
        expect(summary.skippedHistory, 1);
        final entry = (await workspace.library()).single;
        expect(entry.totalCount, 1);
        expect(entry.readCount, 1);
        expect(entry.unreadCount, 0);
        expect(entry.bookmarkCount, 1);
        expect(entry.lastRead, 6000);
        final detail = (await workspace.manga(entry.id))!;
        expect(detail.excludedScanlators, unorderedEquals(['甲组', '丙组']));
        final chapter = (await workspace.chapters(entry.id)).single.data;
        expect(chapter.read, isTrue);
        expect(chapter.bookmark, isTrue);
        expect(chapter.lastPageRead, 32);
        expect(chapter.dateFetch, 1600000000001);
        expect(chapter.sourceOrder, -9);
        expect(jsonDecode(utf8.decode(chapter.memo)), {'key': 'ch-local', 'page': 4});
        final history = (await workspace.history()).single;
        expect(history.readAt, 6000);
        expect(history.readDuration, 120);
      }
      await restore(_original());
      final history = (await workspace.history()).single;
      expect(history.readAt, 6000);
      expect(history.readDuration, 120);
    });

    test('追踪远端冲突保留旧身份和较高进度，十二家均可再导出并回读', () async {
      await restore(_original());
      await restore(_incoming(), conflicts: 1);
      final output = await export();
      final book = output.books.single;
      expect(book.source, _source);
      expect(book.url, _book);
      expect(book.history.single.readDuration, 120);
      expect(book.altTitles, ['甲集']);
      expect(book.chapters, hasLength(2));
      final chapter = book.chapters.singleWhere((c) => c.url == _chapter);
      expect(chapter.chapterNumber, 1.25);
      expect(chapter.volume, '2');
      expect(chapter.number, '1.25a');
      expect(chapter.note, '原章节附注');
      expect(chapter.scanlators, unorderedEquals(['甲组', '乙组']));
      expect(book.tracking.map((e) => e.syncId), unorderedEquals([for (var i = 1; i <= 12; i++) i]));
      for (final track in book.tracking) {
        expect(track.libraryId, 9007199254740993 + track.syncId);
        expect(track.effectiveMediaId, track.syncId * 10);
        expect(track.lastChapterRead, track.syncId == 2 ? 6.5 : 2.5);
        expect(track.private, isTrue);
        expect(track.score, 8.75);
      }
      final byOrder = {for (final c in output.metadata.backupCategories) c.order: c.name};
      expect(book.categories.map((i) => byOrder[i]), unorderedEquals(['连载', '收藏集']));
      final next = await openLocalMangaWorkspace(
        Directory(p.join(root.path, 'other')),
        cacheDirectory: Directory(p.join(root.path, 'other-cache')),
      );
      addTearDown(next.close);
      final file = await workspace.exportBackup(const MangaExportOptions());
      final plan = await next.inspectBackup(file);
      await file.delete();
      await next.restoreBackup(plan);
      await next.discardBackup(plan);
      final entry = (await next.library()).single;
      expect(entry.categoryIds, hasLength(2));
      expect((await next.manga(entry.id))!.tracks, hasLength(12));
      expect((await next.history()).single.readDuration, 120);
      await expectClean();
    });

    test('私有备份复用恢复预检，十二家追踪均可迁移，授权与自动维护保持隔离', () async {
      await restore(_original());
      await restore(_untrusted());
      const prefs = MangaMaintenancePreferences(
        autoUpdate: true,
        autoDownloadNewChapters: true,
        autoTrack: true,
        autoBackup: true,
        lastSummary: 'synthetic-private-summary',
      );
      await workspace.saveMaintenancePreferences(prefs);
      final schedule = File(p.join(base.path, 'maintenance_schedule.json'));
      expect(await schedule.readAsString(), isNot(contains('synthetic-private-summary')));
      final entry = await workspace.createAutoBackupNow();
      expect((entry.mangaCount, entry.chapterCount), (1, 1));
      expect((await workspace.autoBackups()).single.sha256, entry.sha256);
      final store = MangaAutoBackupStore(base);
      expect((await store.readSchedule()).lastBackupAt, entry.createdAt);
      final plan = await workspace.inspectAutoBackup(entry.fileName);
      expect(plan.plan.input.sha256, entry.sha256);
      expect(plan.report.trackerIds, {for (var i = 1; i <= 12; i++) i});
      expect(plan.report.metadata.backupPreferences, isEmpty);
      expect(plan.report.pendingPreferenceCount, 0);
      await workspace.discardBackup(plan);
      final file = File(p.join(base.path, 'autobackup', entry.fileName));
      final decoded = utf8.decode(gzip.decode(await file.readAsBytes()), allowMalformed: true);
      for (final key in ['synthetic-private', 'autoTrack', 'accessToken', 'refreshToken', 'autoUpdate']) {
        expect(decoded, isNot(contains(key)));
      }

      final fresh = await openLocalMangaWorkspace(Directory(p.join(root.path, 'fresh')));
      addTearDown(fresh.close);
      final preview = await fresh.inspectBackup(file);
      expect(await fresh.library(), isEmpty);
      expect((await fresh.restoreBackup(preview)).trackingCount, 12);
      await fresh.discardBackup(preview);
      final migrated = await fresh.trackerEntries((await fresh.library()).single.id);
      expect(migrated.map((entry) => entry.provider.syncId), orderedEquals([for (var i = 1; i <= 12; i++) i]));
      expect(migrated.where((entry) => entry.preservedOnly).map((entry) => entry.provider.syncId), [3, 10, 12]);
      for (final track in migrated) {
        expect(track.libraryId, 9007199254740993 + track.provider.syncId);
        expect(track.mediaId, track.provider.syncId * 10);
        expect(track.private, isTrue);
        expect(track.lastChapterRead, 2.5);
      }
      expect((await fresh.maintenancePreferences()).toJson(), const MangaMaintenancePreferences().toJson());
      expect(await fresh.autoBackups(), isEmpty);
      await workspace.deleteAutoBackup(entry.fileName);
      expect(await file.exists(), isFalse);
      expect(await workspace.autoBackups(), isEmpty);
      await expectClean();
    });

    test('清单已提交但维护记录写入失败，返回本次备份和记录警告', () async {
      await restore(_original());
      final external = await openDatabase(mainFile.path, singleInstance: false);
      try {
        await external.execute('''CREATE TRIGGER reject_run BEFORE INSERT ON manga_maintenance_pref
          BEGIN SELECT RAISE(ABORT, 'record'); END''');
      } finally {
        await external.close();
      }
      final saved = await workspace.createAutoBackupNow();
      expect(saved.warning, MangaBackupWarning.record);
      expect((await workspace.autoBackups()).single.sha256, saved.sha256);
      expect((await workspace.maintenancePreferences()).lastBackupAt, isNull);
    });

    test('私有备份提交后排程快照写入失败，回读清单仍能预检这份备份', () async {
      await restore(_original());
      await Directory(p.join(base.path, 'maintenance_schedule.json.tmp')).create();
      final saved = await workspace.createAutoBackupNow();
      expect(saved.warning, MangaBackupWarning.schedule);
      final persisted = (await workspace.autoBackups()).single;
      expect(persisted.fileName, saved.fileName);
      expect(persisted.warning, isNull);
      expect((await workspace.maintenancePreferences()).lastBackupAt, saved.createdAt);
      final preview = await workspace.inspectAutoBackup(saved.fileName);
      expect(preview.plan.input.sha256, saved.sha256);
      await workspace.discardBackup(preview);
      await expectLater(
        workspace.saveMaintenancePreferences(const MangaMaintenancePreferences(autoBackup: true)),
        throwsA(isA<MangaScheduleException>().having((e) => e.cause, 'cause', isA<FileSystemException>())),
      );
      expect((await workspace.maintenancePreferences()).autoBackup, isTrue);
    });

    test('只操作清单条目，备份被等长替换、清单损坏和越界文件名均拒绝', () async {
      await restore(_original());
      final entry = await workspace.createAutoBackupNow();
      final file = File(p.join(base.path, 'autobackup', entry.fileName));
      final bytes = await file.readAsBytes();
      bytes[10] ^= 1;
      await file.writeAsBytes(bytes);
      await expectLater(workspace.inspectAutoBackup(entry.fileName), throwsFormatException);
      await expectLater(workspace.deleteAutoBackup('../manga.db'), throwsStateError);
      final index = File(p.join(base.path, 'autobackup', 'index.json'));
      await index.writeAsString((await index.readAsString()).replaceAll(entry.fileName, '../manga.db'));
      await expectLater(workspace.createAutoBackupNow(), throwsFormatException);
      await expectLater(workspace.autoBackups(), throwsFormatException);
      expect(await file.exists(), isTrue);
      expect(await workspace.library(), hasLength(1));
    });

    test('同包分两次出现的同一本书，预检也能标出跨记录追踪冲突', () async {
      final backup = Backup(
        backupManga: [
          for (final id in [12, 23])
            BackupManga(
              source: _source,
              url: _book,
              title: '同书',
              tracking: [BackupTracking(syncId: 1, libraryId: 2, mediaId: id, lastChapterRead: id.toDouble())],
            ),
        ],
      );
      await restore(backup, conflicts: 1);
      final book = (await export()).books.single;
      expect(book.tracking.single.effectiveMediaId, 12);
      expect(book.tracking.single.lastChapterRead, 23);
      await expectClean();
    });

    test('范围裁剪不夹带关系或笔记，非收藏已读按明确选项导出', () async {
      await restore(_original());
      final output = await export(
        const MangaExportOptions(categories: false, chapters: false, history: false, tracking: false, notes: false),
      );
      final book = output.books.single;
      expect(book.categories, isEmpty);
      expect(output.metadata.backupCategories, isEmpty);
      expect(book.chapters, isEmpty);
      expect(book.history, isEmpty);
      expect(book.tracking, isEmpty);
      expect(book.notes, isEmpty);
      final withoutNotes = await export(const MangaExportOptions(notes: false));
      expect(withoutNotes.books.single.chapters.single.note, isNull);
      await workspace.setFavorite({(await workspace.library()).single.id}, false);
      expect((await export()).books, isEmpty);
      final all = await export(const MangaExportOptions(includeNonFavorites: true));
      expect(all.books.single.favorite, isFalse);
      expect(all.books.single.notes, '原笔记');
      await expectClean();
    });

    test('跨批导出精确关联同名章节的历史，单独导出历史时仍保留对应地址', () async {
      const count = 105;
      await restore(
        Backup(
          backupManga: [
            for (var index = 1; index <= count; index++)
              BackupManga(
                source: _source,
                url: '/book/$index',
                title: '第$index册',
                chapters: [
                  if (index == count)
                    for (var i = 1; i <= 221; i++) BackupChapter(url: '/chapter/$i', name: '第$i话'),
                  BackupChapter(url: '/shared', name: '第一章'),
                ],
                history: [BackupHistory(url: '/shared', lastRead: 1000 + index, readDuration: index)],
              ),
          ],
        ),
      );
      final output = await export(const MangaExportOptions(chapters: false));
      expect(output.books, hasLength(count));
      expect(output.books.map((b) => b.url).toSet(), hasLength(count));
      for (final book in output.books) {
        expect(book.chapters, isEmpty);
        final history = book.history.single;
        expect(history.url, '/shared');
        expect(book.url, '/book/${history.readDuration}');
        expect(history.lastRead, 1000 + history.readDuration);
      }
      final books = (await export()).books;
      final large = books.singleWhere((b) => b.url == '/book/$count');
      expect(large.chapters.map((c) => c.url).toSet(), hasLength(222));
      expect(large.history.single.url, '/shared');
      await expectClean();
    });

    test('仓库与两类偏好仅隔离展示，重复不累加，逐条或全量清理且不随包导出', () async {
      await workspace.savePreferences(const MangaLibraryPreferences(view: MangaViewMode.list));
      final plan = await workspace.inspectBackup(await write(_untrusted()));
      expect(plan.report.pendingStoreCount, 1);
      expect(plan.report.pendingPreferenceCount, 3);
      expect(plan.report.sensitivePreferenceCount, 2);
      expect(await workspace.reviewItems(), isEmpty);
      final summary = await workspace.restoreBackup(plan);
      await workspace.discardBackup(plan);
      expect(summary.reviewCount, 4);
      await restore(_untrusted());
      final items = await workspace.reviewItems();
      expect(
        items.map((e) => e.kind),
        unorderedEquals([MangaReviewKind.store, MangaReviewKind.preference, MangaReviewKind.preference, MangaReviewKind.sourcePreference]),
      );
      expect(items.where((e) => e.sensitive), hasLength(2));
      expect(items.map((e) => e.label).join(), isNot(contains('synthetic-')));
      expect(log.join(), isNot(contains('synthetic-')));
      expect(log.join(), isNot(contains('example.invalid')));
      expect((await workspace.preferences()).view, MangaViewMode.list);
      final metadata = (await export()).metadata;
      expect(metadata.backupExtensionStores, isEmpty);
      expect(metadata.backupPreferences, isEmpty);
      expect(metadata.backupSourcePreferences, isEmpty);
      await workspace.clearReviewItems(id: items.first.id);
      expect(await workspace.reviewItems(), hasLength(3));
      await workspace.clearReviewItems();
      expect(await workspace.reviewItems(), isEmpty);
      await expectClean();
    });

    test('预检拒绝非法 memo、空字节与超大 SQLite 行，清除暂存', () async {
      for (final invalid in [
        BackupManga(source: _source, url: _book, memo: utf8.encode('[1,2,3]')),
        BackupManga(source: _source, url: _book, memo: [0xff]),
        BackupManga(source: _source, url: _book, memo: utf8.encode('{"bad":1e999}')),
        BackupManga(source: _source, url: _book, memo: utf8.encode('{"bad":[[[[[[[[[1]]]]]]]]]}')),
        BackupManga(
          source: _source,
          url: _book,
          history: const [BackupHistory(url: _chapter, lastRead: 0x7fffffffffffffff)],
        ),
        BackupManga(source: _source, url: _book, title: 'a' * (3 << 20)),
        BackupManga(source: _source, url: _book, title: 'a\x00b'),
        BackupManga(
          source: _source,
          url: _book,
          chapters: [
            BackupChapter(url: _chapter, name: '序', memo: [0xff]),
          ],
        ),
      ]) {
        final file = await write(Backup(backupManga: [invalid]));
        await expectLater(workspace.inspectBackup(file), throwsFormatException);
        await expectClean();
      }
    });

    test('两份合规 memo 合并超出单行预算时回滚，原 memo 不变', () async {
      Backup bundle(String key) => Backup(
        backupCategories: [BackupCategory(name: key, id: 42, order: 17)],
        backupManga: [
          BackupManga(source: _source, url: _book, title: '备忘录', memo: utf8.encode(jsonEncode({key: 'a' * (300 << 10)})), categories: [17]),
        ],
      );
      await restore(bundle('first'));
      final plan = await workspace.inspectBackup(await write(bundle('second')));
      await expectLater(workspace.restoreBackup(plan), throwsFormatException);
      expect((await workspace.categories()).where((c) => !c.isDefault).single.name, 'first');
      final book = (await export()).books.single;
      final memo = jsonDecode(utf8.decode(book.memo)) as Map<String, Object?>;
      expect(memo.keys, ['first']);
      expect(memo['first'], hasLength(300 << 10));
      await expectClean();
    });

    test('拒绝截断包、已取消及本地变化前的计划，临时副本不残留', () async {
      await input.writeAsBytes([31, 139]);
      await expectLater(workspace.inspectBackup(input), throwsFormatException);
      await expectClean();
      final cancelled = await workspace.inspectBackup(await write(_original()));
      await workspace.discardBackup(cancelled);
      await expectLater(workspace.restoreBackup(cancelled), throwsStateError);
      final stale = await workspace.inspectBackup(input);
      await workspace.createCategory('本地变动');
      await expectLater(workspace.restoreBackup(stale), throwsStateError);
      await workspace.discardBackup(stale);
      expect((await workspace.categories()).map((c) => c.name), contains('本地变动'));
      expect(await workspace.library(), isEmpty);
      await expectClean();
    });

    test('预检拒绝经过父目录链接的备份，原件与主库不变', () async {
      await write(_original());
      final link = await Link(p.join(base.path, 'linked')).create(input.parent.path);
      final linked = File(p.join(link.path, p.basename(input.path)));
      await expectLater(workspace.inspectBackup(linked), throwsA(isA<FileSystemException>()));
      expect(await workspace.library(), isEmpty);
      expect((await _codec.inspect(input.openRead())).mangaCount, 1);
      await expectClean();
    });

    test('即使暂存文件被换成另一份完整备份，也拒绝按原预检计划应用', () async {
      final plan = await workspace.inspectBackup(await write(_original()));
      final copy = await cache.list(recursive: true).where((e) => e is File && e.path.endsWith('.tachibk')).single;
      await _codec.encode(_untrusted()).pipe(File(copy.path).openWrite());
      await expectLater(workspace.restoreBackup(plan), throwsStateError);
      expect(await workspace.reviewItems(), isEmpty);
      expect(await workspace.library(), isEmpty);
      await expectClean();
    });
  });

  group('影子库', () {
    late MangaDatabase db;
    setUp(() async {
      db = MangaDatabase(mainFile.path);
      await db.open();
      addTearDown(db.close);
      await db.createCategory('原分类');
    });

    Future<MangaRestoreSummary> apply(MangaBackupService service, Backup backup) async {
      final plan = await service.inspectBackup(await write(backup));
      try {
        return await service.restoreBackup(plan);
      } finally {
        await service.discardBackup(plan);
      }
    }

    Future<void> expectOriginal() async {
      expect((await db.categories()).where((c) => !c.isDefault).map((c) => c.name), ['原分类']);
      expect(await db.library(), isEmpty);
      expect((await db.raw.rawQuery('PRAGMA integrity_check')).single.values.single, 'ok');
      await expectClean();
    }

    test('使用远端时旧侧车缺章节偏好，同书标准位不能覆盖本机筛选', () async {
      final service = MangaBackupService(db, base, cache);
      await apply(service, _original());
      final id = (await db.library()).single.id;
      const filter = MangaChapterFilter(sort: MangaChapterSort.fetchDate, bookmarked: MangaFilter.exclude);
      await db.saveMangaChapterFilter(id, filter);
      final plan = await service.inspectBackup(await write(_incoming()));
      await service.restoreBackup(plan, preferRemote: true, sidecar: const MangaSidecarPayload());
      final merged = (await db.manga(id))!;
      expect(merged.notes, '外部笔记');
      expect(merged.data.chapterFlags, -0x80000000 | 0x040);
      expect(merged.chapterFilterOverride, MangaChapterFilterCodec.encode(filter));
      await expectClean();
    });

    test('侧车写入失败时标准包也在影子事务内回滚', () async {
      await db.raw.execute('''
        CREATE TRIGGER reject_sidecar BEFORE INSERT ON manga_reading_daily
        BEGIN SELECT RAISE(ABORT,'sidecar'); END''');
      final service = MangaBackupService(db, base, cache);
      final plan = await service.inspectBackup(await write(_original()));
      const payload = MangaSidecarPayload(readingDaily: [MangaReadingDay(day: '2026-12-01', pagesRead: 5)]);
      await expectLater(service.restoreBackup(plan, sidecar: payload), throwsA(isA<DatabaseException>()));
      await expectOriginal();
      await db.raw.execute('DROP TRIGGER reject_sidecar');
      final retryPlan = await service.inspectBackup(await write(_original()));
      await service.restoreBackup(retryPlan, sidecar: payload);
      expect(await db.library(), isNotEmpty);
      expect((await db.raw.query('manga_reading_daily')).single['pages_read'], 5);
    });

    test('私有备份损坏、取消或清单写失败均保留全部旧包，成功后仅轮换清单内旧项', () async {
      await apply(MangaBackupService(db, base, cache), _original());
      final store = MangaAutoBackupStore(base);
      final dir = Directory(p.join(base.path, 'autobackup'));
      final first = await store.createVerifiedBackup(db, keepCount: 4);
      final second = await store.createVerifiedBackup(db, keepCount: 4);
      final unrelated = await File(p.join(dir.path, 'auto_1_deadbeef.tachibk')).writeAsString('非清单文件');
      final index = File(p.join(dir.path, 'index.json'));
      final before = await index.readAsString();
      Future<void> unchanged() async {
        expect(await index.readAsString(), before);
        final service = MangaBackupService(db, base, cache);
        for (final entry in [first, second]) {
          final plan = await store.inspect(entry.fileName, service);
          expect(plan.plan.input.sha256, entry.sha256);
          await service.discardBackup(plan);
        }
        expect(await dir.list().map((file) => p.basename(file.path)).toList(),
            unorderedEquals(['index.json', first.fileName, second.fileName, p.basename(unrelated.path)]));
      }

      final damaged = MangaAutoBackupStore(base, beforeVerify: (temp) async {
        expect(temp.path, endsWith('.tachibk.tmp'));
        final bytes = await temp.readAsBytes();
        await temp.writeAsBytes(bytes.sublist(0, bytes.length - 1));
      });
      await expectLater(damaged.createVerifiedBackup(db, keepCount: 1), throwsFormatException);
      await unchanged();
      var active = true;
      final cancelled = MangaAutoBackupStore(base, beforeVerify: (_) async {
        active = false;
      });
      await expectLater(cancelled.createVerifiedBackup(db, keepCount: 1, keepGoing: () => active), throwsStateError);
      await unchanged();

      final blocked = await Directory('${index.path}.tmp').create();
      await expectLater(store.createVerifiedBackup(db, keepCount: 1), throwsA(isA<FileSystemException>()));
      await blocked.delete();
      await unchanged();
      final third = await store.createVerifiedBackup(db, keepCount: 2);
      expect((await store.list()).map((e) => e.fileName), [third.fileName, second.fileName]);
      expect(await File(p.join(dir.path, first.fileName)).exists(), isFalse);
      final latest = await store.createVerifiedBackup(db, keepCount: 0);
      expect((await store.list()).single.fileName, latest.fileName);
      expect(await unrelated.readAsString(), '非清单文件');
      expect(await dir.list().toList(), hasLength(3));
      for (var i = 0; i < 11; i++) {
        await store.createVerifiedBackup(db, keepCount: 99);
      }
      expect(await store.list(), hasLength(10));
      expect(await dir.list().toList(), hasLength(12));
    });

    test('旧库升级保留已有书章授权，不为旧绑定追认迁移回执', () async {
      final path = p.join(root.path, 'legacy-binding.db');
      final legacy = await openDatabase(path, version: 13, onCreate: (db, _) async {
        await db.execute('CREATE TABLE manga(id INTEGER PRIMARY KEY)');
        await db.execute('''CREATE TABLE manga_track_intent(
          manga_id INTEGER NOT NULL, tracker_id INTEGER NOT NULL, target_chapter REAL NOT NULL,
          state TEXT NOT NULL, updated_at INTEGER NOT NULL, PRIMARY KEY(manga_id,tracker_id))''');
        await db.execute('''CREATE TABLE remote_binding(
          manga_id INTEGER NOT NULL, chapter_id INTEGER NOT NULL, PRIMARY KEY(manga_id,chapter_id))''');
        await db.execute('INSERT INTO remote_binding VALUES(1,0),(1,2)');
      });
      await legacy.close();
      final upgraded = MangaDatabase(path);
      await upgraded.open(mustExist: true);
      addTearDown(upgraded.close);
      final rows = await upgraded.raw.query('remote_binding');
      expect(rows, hasLength(2));
      expect(rows.every((row) => row.containsKey('migration_receipt') && row['migration_receipt'] == null), isTrue);
      expect(await upgraded.pendingMigrationLinks(), isEmpty);
    });

    test('漫画扩展的仓库、内部图源配置和启用状态不进入备份，恢复不创建联网授权', () async {
      final service = MangaBackupService(db, base, cache);
      final manifest = MangaPluginManifest.decode({
        'id': 'example.test.feed',
        'name': '合成扩展',
        'version': '1.0.0',
        'apiVersion': 1,
        'license': 'MIT',
        'network': <Object?>[],
        'sources': [
          {
            'stableId': 'feed',
            'name': '私有源',
            'language': 'zh',
            'rating': 'teen',
            'capabilities': ['search'],
          },
        ],
      });
      final source = manifest.sources.single;
      final key = MangaRepoSigningKey(keyId: 'synthetic-key', publicKey: base64UrlNoPad(List.filled(32, 7)));
      await db.savePluginRepo(MangaExtensionRepoSummary(
        id: 'catalog',
        url: Uri.https('repo.example.com', '/catalog'),
        name: '合成第三方仓库',
        version: 3,
        signingKey: key,
      ));
      await db.savePluginSources(manifest, repoId: 'catalog', enabled: true, revoked: false);
      await db.savePluginPreferences(source.instanceId, {'option': 'internal-test-value'});
      await db.syncPluginManga(source.instanceId, const MangaRemoteMangaItem(id: 'one', title: '合成漫画'), const [
        MangaRemoteChapterItem(id: 'first', name: '第一话'),
      ]);
      final output = await service.exportBackup(const MangaExportOptions());
      final report = await _codec.inspect(output.openRead());
      expect(report.metadata.backupSources.single.name, isEmpty);
      expect(report.metadata.backupSourcePreferences, isEmpty);
      final bytes = utf8.decode(gzip.decode(await output.readAsBytes()), allowMalformed: true);
      final sidecar = (await db.extractSidecarPayload()).toJson();
      for (final private in [
        '私有源', 'repo.example.com', 'internal-test-value', 'example.test.feed', '合成第三方仓库', key.keyId, key.publicKey,
      ]) {
        expect(bytes, isNot(contains(private)));
        expect(jsonEncode(sidecar), isNot(contains(private)));
      }
      final isolated = await Directory(p.join(root.path, 'isolated')).create();
      final restored = MangaDatabase(p.join(isolated.path, 'manga.db'));
      await restored.open();
      addTearDown(restored.close);
      final other = MangaBackupService(restored, isolated, cache);
      final plan = await other.inspectBackup(output);
      try {
        await other.restoreBackup(plan, sidecar: MangaSidecarPayload.fromJson({
          ...sidecar,
          'manga_plugin_repo': await db.raw.query('manga_plugin_repo'),
        }));
      } finally {
        await other.discardBackup(plan);
        await output.delete();
      }
      expect((await restored.library()).single.title, '合成漫画');
      for (final table in ['manga_plugin_repo', 'manga_plugin_source', 'manga_plugin_pref', 'remote_binding']) {
        expect(await restored.raw.query(table), isEmpty, reason: table);
      }
      await restored.savePluginSources(manifest, repoId: 'catalog', enabled: true, revoked: false);
      final target = (await restored.library()).single.id;
      await expectLater(restored.remoteManga(target), throwsStateError);
      final original = await restored.raw.insert('manga', {'source_id': '0', 'remote_url': 'original', 'title': '原书'});
      const book = MangaRemoteMangaItem(id: 'one', title: '合成漫画');
      const chapters = [
        MangaRemoteChapterItem(id: 'first', name: '第一话'),
        MangaRemoteChapterItem(id: 'read', name: '第二话'),
        MangaRemoteChapterItem(id: 'download', name: '第三话'),
        MangaRemoteChapterItem(id: 'untouched', name: '第四话'),
      ];
      final MangaMigrationTarget remote = (
        instanceId: source.instanceId, sourceId: source.sourceId, book: book,
        chapters: chapters, dates: const [], strategy: source.updateStrategy,
      );
      for (final sync in [false, true]) {
        final pair = await restored.migrationPair(original, target, remote);
        final result = await restored.executeMigrationTransaction(
          MangaMigrationDiff(
            originalId: original, targetId: target, titleSimilarity: 1, score: 1, chapterCountDelta: chapters.length,
            matches: const [], reasons: const [], verifiedTitle: book.title, previewSnapshotRevision: pair.revision,
          ),
          const MangaMigrationOptions(), remote: remote, receipt: 'restore-$sync', authorized: () {},
        );
        expect((await restored.remoteManga(target)).instanceId, source.instanceId);
        expect(await restored.raw.query('remote_binding'), hasLength(5));
        final ids = {for (final c in await restored.chapters(target)) c.data.url: c.id};
        if (sync) {
          await restored.syncPluginManga(source.instanceId, book, [chapters.first]);
          await restored.commitReadingProgress(MangaReaderProgressCommit(
            chapterId: ids['read']!, readAt: 10000, readDuration: 500,
            anchor: const MangaChapterAnchor(pageIndex: 1, revision: 'reader', sequence: 1),
          ));
          await restored.saveDownloadTasks([MangaDownloadTask(
            chapterId: ids['download']!, mangaId: target, instanceId: source.instanceId,
            title: book.title, chapterName: chapters[2].name, updatedAt: DateTime.now().toUtc(),
          )]);
        }
        await restored.rollbackMigrationTransaction(result.migrationId);
        await restored.close();
        await restored.open(mustExist: true);
        expect((await restored.updateCandidates()).any((candidate) => candidate.id == target), sync);
        final bindings = await restored.raw.query('remote_binding');
        expect(bindings.map((row) => row['chapter_id']), unorderedEquals(
          sync ? [0, ids['first'], ids['read'], ids['download']] : const [],
        ));
        if (sync) {
          expect((await restored.remoteManga(target)).instanceId, source.instanceId);
        } else {
          await expectLater(restored.remoteManga(target), throwsStateError);
        }
      }
    });

    test('影子恢复保留本机水位、选线、待办和中继同意，重开网关按签名目录重放撤回', () async {
      final feed = await MangaTestFeedPlugin.create();
      Future<MangaWorkspacePort> open() => openMangaGatewayWorkspace(
        base, cacheDirectory: cache, network: null, vault: MemoryMangaRemoteVault(),
        envelopeVerifier: feed.verifier, client: MockClient((request) async => feed.handle(request)!),
      );
      await db.close();
      final workspace = await open();
      try {
        await feed.installInto(workspace);
      } finally {
        await workspace.close();
      }

      await db.open(mustExist: true);
      const settings = MangaModuleSettings(coverRelayEnabled: true, coverRelayConsentGiven: true);
      await db.saveModuleSettings(settings);
      await db.recordSidecarExport();
      final stamp = await db.lastSidecarExport();
      expect(stamp, isNotNull);
      await db.savePluginPreferences(feed.sourceId, {'basePath': 'local/only/route'}, routeSelection: true);
      // 模拟目录水位已提交，尚未撤回安装和替换普通缓存时中断。
      final old = (await db.pluginRepos()).single;
      final repo = MangaExtensionRepoSummary(id: old.id, url: old.url, version: 2);
      const content = SignedContent.mangaPlugin;
      final signed = await feed.keys.seal({
        'format': 1, 'version': repo.version, 'publishedAt': '2025-02-01T00:00:00Z',
        'plugins': [{
          'id': feed.manifest.id, 'version': feed.manifest.version.toString(), 'withdrawn': true,
          'url': MangaTestFeedPlugin.packageUri.toString(), 'size': feed.packageBytes.length, 'sha256': feed.package.sha256,
        }],
      }, content, [feed.keys.offline]);
      final envelope = utf8.encode(jsonEncode(signed));
      final verified = await feed.verifier.inspect(signed);
      expect(await db.acceptPluginCatalog(
        repo, content.domain, verified.signer, MangaExtensionCatalog.decode(verified.payload), envelope, commit: true,
      ), isTrue);
      final journal = (await db.raw.query('manga_plugin_journal')).single;
      final identity = journal['repo_identity_key'] as String;
      expect(journal['op_kind'], 'catalog');
      expect(await db.pendingPluginCatalog(), (id: repo.id, envelope: base64Encode(envelope)));
      expect((await db.pluginSources()).single.enabled, isTrue);
      final service = MangaBackupService(db, base, cache);
      final before = {
        for (final table in ['manga_repo_watermark', 'manga_plugin_watermark', 'manga_plugin_journal', 'manga_plugin_pref'])
          table: await db.raw.query(table),
      };
      final plan = await service.inspectBackup(await write(_original()));
      await service.restoreBackup(plan, preferRemote: true, sidecar: MangaSidecarPayload.fromJson({
        ...const MangaSidecarPayload().toJson(),
        'coverRelayEnabled': false, 'coverRelayConsentGiven': false,
        'lastSidecarExportAt': DateTime.utc(1990).toIso8601String(),
        for (final table in before.keys) table: <Object?>[],
      }));
      expect(await db.moduleSettings(), settings);
      expect(await db.lastSidecarExport(), stamp);
      for (final entry in before.entries) {
        expect(await db.raw.query(entry.key), entry.value);
      }
      final output = await service.exportBackup(const MangaExportOptions());
      final encoded = utf8.decode(gzip.decode(await output.readAsBytes()), allowMalformed: true);
      final sidecar = jsonEncode((await db.extractSidecarPayload()).toJson());
      for (final deviceOnly in [identity, 'local/only/route', 'coverRelayEnabled', 'coverRelayConsentGiven', 'lastSidecarExportAt']) {
        expect(encoded, isNot(contains(deviceOnly)));
        expect(sidecar, isNot(contains(deviceOnly)));
      }

      await db.close();
      final reopened = await open();
      try {
        expect(await MangaPluginStore(base).readCatalog(repo.id), envelope);
        final plugin = (await reopened.installedPlugins()).single;
        expect((plugin.id, plugin.enabled, plugin.revoked, plugin.corrupted), (feed.manifest.id, false, true, false));
      } finally {
        await reopened.close();
      }
      await db.open(mustExist: true);
      expect(await db.raw.query('manga_plugin_journal'), isEmpty);
      expect((await db.pluginSources()).single.revoked, isTrue);
      for (final table in ['manga_repo_watermark', 'manga_plugin_watermark']) {
        expect(await db.raw.query(table), before[table]);
      }
    });

    test('影子恢复保留本机下载偏好和授权，外来同源书章不继承授权', () async {
      final service = MangaBackupService(db, base, cache);
      const server = MangaRemoteServerSummary(instanceId: 'library', displayName: '自定义库名', kind: MangaRemoteKind.opds);
      await db.saveRemoteServer(server);
      await db.saveDownloadPreferences(const MangaDownloadPreferences(quotaBytes: 1 << 30));
      final id = await db.syncRemoteManga(server.instanceId, const MangaRemoteMangaItem(id: 's1', title: '星海'), const [
        MangaRemoteChapterItem(id: 'c1', name: '甲'),
      ]);
      final first = (await db.chapters(id)).single.id;
      final file = await service.exportBackup(const MangaExportOptions());
      try {
        final report = await _codec.inspect(file.openRead());
        expect(report.metadata.backupSources.single.name, isEmpty);
        expect(report.metadata.backupPreferences, isEmpty);
        expect(report.mangaCount, 1);
        expect(report.chapterCount, 1);
      } finally {
        await file.delete();
      }

      await apply(
        service,
        Backup(
          backupManga: [
            for (final key in ['s1', 's2'])
              BackupManga(
                source: server.sourceId,
                url: key,
                title: '待导入',
                chapters: [BackupChapter(url: 'c2', name: '乙')],
              ),
          ],
        ),
      );
      expect((await db.downloadPreferences()).quotaBytes, 1 << 30);
      expect((await db.remoteServers()).single.displayName, server.displayName);
      expect((await db.remoteChapter(first)).instanceId, server.instanceId);
      final second = (await db.chapters(id)).singleWhere((c) => c.id != first);
      await expectLater(db.readerLocation(second.id), throwsStateError);
      await expectLater(db.remoteChapter(second.id), throwsStateError);
      final restored = (await db.library()).singleWhere((entry) => entry.id != id);
      expect((await db.manga(restored.id))!.remoteInstanceId, isNull);
      await expectLater(db.remoteManga(restored.id), throwsStateError);
    });

    test('两次合并在不同文件名的影子库写入，重开保留原 WAL 及恢复内容', () async {
      // 在真实写事务内记录所连接的库，避免仅比较计划中的文件名。
      await db.raw.execute('CREATE TABLE probe(file TEXT NOT NULL)');
      await db.raw.execute('''
        CREATE TRIGGER record_file AFTER INSERT ON manga BEGIN
          INSERT INTO probe SELECT file FROM pragma_database_list WHERE name='main';
        END
      ''');
      final service = MangaBackupService(db, base, cache);
      await apply(service, _original());
      await apply(
        service,
        Backup(
          backupManga: [BackupManga(source: _source, url: '/b', title: '乙')],
        ),
      );
      await db.close();
      await db.open();
      expect((await db.categories()).map((c) => c.name), contains('原分类'));
      expect((await db.library()).map((e) => e.title), unorderedEquals(['甲', '乙']));
      final files = (await db.raw.query('probe')).map((e) => p.basename(e['file']! as String)).toSet();
      expect(files, hasLength(2));
      expect(files, everyElement(matches(r'^manga_shadow_.+\.db$')));
      await expectClean();
    });

    test('影子事务写到第二本时失败，分类和第一本一起回滚', () async {
      await db.raw.execute('''
        CREATE TRIGGER reject_second BEFORE INSERT ON manga
        WHEN NEW.remote_url='/stop' BEGIN SELECT RAISE(ABORT, 'reject'); END
      ''');
      final service = MangaBackupService(db, base, cache);
      final original = _original();
      final bundle = Backup(
        backupCategories: original.backupCategories,
        backupManga: [
          ...original.backupManga,
          BackupManga(source: _source, url: '/stop', title: '乙'),
        ],
      );
      await expectLater(apply(service, bundle), throwsA(isA<DatabaseException>()));
      await expectOriginal();
    });

    test('影子库完整性检查发现损坏时，在替换主库之前终止', () async {
      // 构造 SQLite integrity_check 可检测的持久异常，确保核验没有被省略或推迟。
      await db.raw.execute('CREATE TABLE damaged(v INTEGER NOT NULL CHECK(v>0))');
      await db.raw.execute('PRAGMA ignore_check_constraints = ON');
      await db.raw.execute('INSERT INTO damaged VALUES(-1)');
      await db.raw.execute('PRAGMA ignore_check_constraints = OFF');
      var replaced = false;
      final service = MangaBackupService(
        db,
        base,
        cache,
        afterReplace: () async {
          replaced = true;
        },
      );
      await expectLater(apply(service, _original()), throwsStateError);
      expect(replaced, isFalse);
      expect((await db.raw.query('damaged')).single['v'], -1);
      await db.raw.execute('DROP TABLE damaged');
      await expectOriginal();
    });

    test('外部连接在预检后提交变更，确认时拒绝覆盖新内容', () async {
      final service = MangaBackupService(db, base, cache);
      final plan = await service.inspectBackup(await write(_original()));
      final external = await openDatabase(mainFile.path, singleInstance: false);
      try {
        await external.update('category', {'name': '新分类'}, where: 'name=?', whereArgs: ['原分类']);
      } finally {
        await external.close();
      }
      await expectLater(service.restoreBackup(plan), throwsStateError);
      expect((await db.categories()).map((c) => c.name), contains('新分类'));
      expect(await db.library(), isEmpty);
      await expectClean();
    });

    test('审查区持久化仅留标识，仓库签名和偏好原值不落主库', () async {
      await apply(MangaBackupService(db, base, cache), _untrusted());
      expect(await db.raw.query('backup_review_item'), hasLength(4));
      expect(await db.pluginRepos(), isEmpty);
      await db.checkpoint();
      final bytes = latin1.decode(await mainFile.readAsBytes());
      expect(bytes, isNot(contains('synthetic-private-value')));
      expect(bytes, isNot(contains('synthetic-untrusted-key')));
      await expectClean();
    });

    test('主库替换后重开前失败，由 .bak 回滚且可继续正常恢复', () async {
      final error = StateError('模拟替换后故障');
      final service = MangaBackupService(
        db,
        base,
        cache,
        afterReplace: () async {
          expect(await rollback.exists(), isTrue);
          expect(await mainFile.exists(), isTrue);
          expect(await mainFile.readAsBytes(), isNot(await rollback.readAsBytes()));
          throw error;
        },
      );
      await expectLater(apply(service, _original()), throwsA(same(error)));
      await expectOriginal();
      await apply(MangaBackupService(db, base, cache), _original());
      expect((await db.library()).single.title, '甲');
      await expectClean();
    });

    for (final missing in [false, true]) {
      test('替换后主库${missing ? "丢失" : "被截断"}，拒绝用自动新建的空库提交', () async {
        var interrupted = false;
        final service = MangaBackupService(
          db,
          base,
          cache,
          afterReplace: () async {
            if (missing) {
              await mainFile.delete();
            } else {
              await mainFile.writeAsBytes([]);
            }
            interrupted = true;
          },
        );
        await expectLater(apply(service, _original()), throwsA(anyOf(isA<StateError>(), isA<FileSystemException>())));
        expect(interrupted, isTrue);
        await expectOriginal();
      });
    }

    test('导出中途遇到损坏的字段，不留下未复检的临时包', () async {
      final service = MangaBackupService(db, base, cache);
      await apply(service, _original());
      await db.raw.update('chapter', {'scanlators': 'not-json'});
      await expectLater(service.exportBackup(const MangaExportOptions()), throwsFormatException);
      await expectClean();
    });

    test('替换期间进程退出，下次启动先恢复 .bak 和其 WAL 再开主库', () async {
      await db.checkpoint();
      await mainFile.copy(rollback.path);
      await db.createCategory('仅在日志中');
      final wal = File('${mainFile.path}-wal');
      final oldWal = await wal.copy('${rollback.path}-wal');
      expect(await oldWal.length(), greaterThan(0));
      await db.close();
      await mainFile.writeAsString('中断的替换');
      await wal.writeAsString('无效日志');
      await MangaBackupService(db, base, cache).recover();
      await db.open();
      expect((await db.categories()).where((c) => !c.isDefault).map((c) => c.name), ['原分类', '仅在日志中']);
      expect(await oldWal.exists(), isFalse);
      await expectClean();
    });
  });
}
