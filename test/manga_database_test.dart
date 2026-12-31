import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/manga_backup.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/domain/manga_query.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_settings_models.dart';
import 'package:superxd/domain/manga_sync_models.dart';
import 'package:superxd/domain/manga_tracker_models.dart';
import 'package:superxd/domain/manga_widget.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/local/manga_database.dart';
import 'package:superxd/local/manga_rows.dart';
import 'package:superxd/local/manga_sync_vault.dart' show MemoryMangaSyncKeyVault;
import 'package:superxd/local/manga_workspace.dart';

/// 不同书可复用章节 URL，章节号和源顺序相反。
Future<int> _seed(
  MangaDatabase database,
  String title, {
  bool completed = false,
  int readAt = 0,
  int dateAdded = 10,
  bool favorite = true,
}) => database.raw.transaction((tx) async {
  final id = await tx.insert(
    'manga',
    mangaRow(
      BackupManga(
        source: MihonSourceId.local,
        url: title,
        title: title,
        author: 'Sample',
        genre: ['科幻'],
        favorite: favorite,
        status: completed
            ? MangaStatus.completed.index
            : MangaStatus.ongoing.index,
        dateAdded: dateAdded,
      ),
    ),
  );
  const teams = [
    <String>[],
    ['甲', '乙'],
    ['甲'],
  ];
  for (var i = 0; i < teams.length; i++) {
    final n = i + 1;
    final chapter = BackupChapter(
      name: '第$n话',
      url: 'chapter/$n',
      chapterNumber: n.toDouble(),
      sourceOrder: 2 - i,
      scanlators: teams[i],
      dateFetch: n * 10,
      dateUpload: n * 100,
    );
    final chapterId = await tx.insert('chapter', {
      'manga_id': id,
      ...chapterRow(chapter),
    });
    for (final team in teams[i].isEmpty ? [''] : teams[i]) {
      await tx.insert('chapter_scanlator', {
        'chapter_id': chapterId,
        'scanlator': team,
      });
    }
    if (readAt > 0) {
      await tx.insert('history', {
        'chapter_id': chapterId,
        'read_at': readAt + i,
        'read_duration': n * 1000,
      });
    }
  }
  await MangaDatabase.recompute(tx, id);
  return id;
});

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late Directory root;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('manga-db-');
    addTearDown(() => root.delete(recursive: true));
  });

  test('v14 无覆盖列的旧书维持话号正序，回退后重入保留显式获取时间排序', () async {
    final db = MangaDatabase(path.join(root.path, 'v14.db'));
    await db.open();
    addTearDown(db.close);
    const column = 'chapter_filter_override';
    Future<List<Map<String, Object?>>> columns() async =>
        (await db.raw.rawQuery('PRAGMA table_info(manga)')).where((row) => row['name'] == column).toList();
    Future<List<Map<String, Object?>>> schema() => db.raw.rawQuery('''
      SELECT name,sql FROM sqlite_master
      WHERE name IN ('manga_filtered_books','manga_chapter_filter_reset') ORDER BY name''');
    final fresh = (await columns()).single;
    final objects = await schema();
    expect(objects, hasLength(2));
    expect((fresh['type'], fresh['notnull'], fresh['dflt_value']), ('INTEGER', 0, null));

    // 仅在 FFI 测试库移除新列，构造真实旧表。另测降级仅改变版本号的情况。
    await db.raw.execute('DROP INDEX manga_filtered_books');
    await db.raw.execute('DROP TABLE manga_chapter_filter_reset');
    await db.raw.execute('ALTER TABLE manga DROP COLUMN $column');
    expect(await columns(), isEmpty);
    const retained = -0x80000000 | 0x300010;
    final old = <int, int>{};
    for (final flags in [0, retained, 0x200]) {
      final id = await _seed(db, '旧书$flags');
      await db.raw.update('manga', {'chapter_flags': flags}, where: 'id=?', whereArgs: [id]);
      old[id] = flags;
    }
    await db.raw.setVersion(14);
    await db.close();
    await db.open(mustExist: true);
    expect(await db.raw.getVersion(), MangaDatabase.schemaVersion);
    expect(await schema(), objects);
    final upgraded = (await columns()).single;
    expect({...upgraded}..remove('cid'), {...fresh}..remove('cid'));
    for (final entry in old.entries) {
      final book = (await db.manga(entry.key))!;
      expect(book.data.chapterFlags, entry.value);
      expect(book.chapterFilterOverride, isNull);
      expect(book.savedChapterFilter, isNull);
      final filter = book.savedChapterFilter ?? const MangaChapterFilter(sort: MangaChapterSort.number);
      expect((await db.chapters(book.id, filter: filter)).map((c) => c.chapterNumber), [1, 2, 3]);
    }

    final id = old.keys.last;
    const selected = MangaChapterFilter(sort: MangaChapterSort.fetchDate, descending: true);
    await db.saveMangaChapterFilter(id, selected);
    await db.close();
    final downgraded = await openDatabase(db.dbPath, version: 14);
    try {
      expect(await downgraded.getVersion(), 14);
      final row = (await downgraded.query('manga', where: 'id=?', whereArgs: [id])).single;
      expect(row[column], MangaChapterFilterCodec.encode(selected));
    } finally {
      await downgraded.close();
    }
    await db.open(mustExist: true);
    expect(await db.raw.getVersion(), MangaDatabase.schemaVersion);
    expect((await columns()).single, upgraded);
    expect(await schema(), objects);
    final saved = (await db.manga(id))!;
    expect(saved.data.chapterFlags, 0x200);
    expect(saved.savedChapterFilter!.sort, MangaChapterSort.fetchDate);
    expect(saved.savedChapterFilter!.descending, isTrue);
  });

  test('单书筛选编码稳定且不携带阅读器临时策略', () {
    const sorts = {
      MangaChapterSort.sourceOrder: 0,
      MangaChapterSort.number: 1,
      MangaChapterSort.uploadDate: 2,
      MangaChapterSort.fetchDate: 3,
    };
    const states = {MangaFilter.any: 0, MangaFilter.include: 1, MangaFilter.exclude: 2};
    for (final sort in sorts.keys) {
      for (final descending in [false, true]) {
        for (final unread in states.keys) {
          for (final bookmarked in states.keys) {
            final filter = MangaChapterFilter(
              sort: sort,
              descending: descending,
              unread: unread,
              bookmarked: bookmarked,
              includeExcluded: true,
              skipRead: true,
              skipDuplicates: true,
            );
            final value = MangaChapterFilterCodec.encode(filter);
            expect(value, sorts[sort]! | (descending ? 4 : 0) | (states[unread]! << 3) | (states[bookmarked]! << 5));
            final saved = MangaChapterFilterCodec.decode(value);
            expect((saved.sort, saved.descending, saved.unread, saved.bookmarked), (sort, descending, unread, bookmarked));
            expect((saved.includeExcluded, saved.skipRead, saved.skipDuplicates), (false, false, false));
          }
        }
      }
    }
    for (final invalid in [-1, 0x18, 0x60, 0x80]) {
      expect(() => MangaChapterFilterCodec.decode(invalid), throwsFormatException);
    }
  });

  test('v12 升级与新库同构，旧线路偏好保留，重入不重置选择修订', () async {
    final db = MangaDatabase(path.join(root.path, 'v12.db'));
    await db.open();
    addTearDown(db.close);
    const added = ['manga_repo_watermark', 'manga_plugin_watermark', 'manga_plugin_journal'];
    const tables = [...added, 'manga_plugin_pref', 'manga_plugin_repo', 'manga_plugin_source'];
    Future<List<Map<String, Object?>>> schema() async {
      final rows = await db.raw.rawQuery('''
        SELECT type,tbl_name,name,sql FROM sqlite_master
        WHERE tbl_name IN (?,?,?,?,?,?) AND type IN ('table','index') ORDER BY type,name''', tables);
      expect(rows.where((row) => row['type'] == 'table'), hasLength(6));
      expect(rows.where((row) => row['type'] == 'index'), hasLength(9));
      // 自动索引的 sql 为 NULL，另核对实际索引列、顺序及排序规则。
      return [
        for (final row in rows)
          {
            ...row,
            if (row['sql'] case final String sql) 'sql': sql.replaceAll(RegExp(r'\s+'), ''),
            if (row['type'] == 'index') 'columns': await db.raw.rawQuery('PRAGMA index_xinfo("${row['name']}")'),
          },
      ];
    }
    final fresh = await schema();
    expect(await db.raw.getVersion(), MangaDatabase.schemaVersion);
    for (final name in added) {
      expect(await db.raw.query(name), isEmpty);
      await db.raw.execute('DROP TABLE $name');
    }
    await db.raw.execute('DROP TABLE manga_plugin_pref');
    await db.raw.execute('CREATE TABLE manga_plugin_pref(instance_id TEXT PRIMARY KEY NOT NULL, prefs TEXT NOT NULL)');
    await db.raw.insert('manga_plugin_pref', {'instance_id': 'site', 'prefs': '{"route":"A"}'});
    await db.raw.execute('DROP TABLE manga_plugin_repo');
    await db.raw.execute('''CREATE TABLE manga_plugin_repo(
      id TEXT PRIMARY KEY NOT NULL, url TEXT NOT NULL UNIQUE, version INTEGER NOT NULL,
      expires_at TEXT, name TEXT, signing_key_id TEXT, signing_public_key TEXT)''');
    await db.raw.insert('manga_plugin_repo', {'id': 'repo', 'url': 'https://repo.example/catalog.json', 'version': 9});
    await db.raw.execute('DROP TABLE manga_plugin_source');
    await db.raw.execute('''CREATE TABLE manga_plugin_source(
      instance_id TEXT PRIMARY KEY NOT NULL, source_id TEXT UNIQUE NOT NULL CHECK(source_id<>'0'),
      plugin_id TEXT NOT NULL, repo_id TEXT NOT NULL, enabled INTEGER NOT NULL, revoked INTEGER NOT NULL,
      sha256 TEXT NOT NULL, previous_sha256 TEXT, pending_sha256 TEXT)''');
    await db.raw.execute('CREATE INDEX plugin_lookup ON manga_plugin_source(plugin_id)');
    await db.raw.insert('manga_plugin_source', {
      'instance_id': 'site', 'source_id': '1', 'plugin_id': 'plugin', 'repo_id': 'repo',
      'enabled': 1, 'revoked': 0, 'sha256': 'ab' * 32,
    });
    Future<int> revisionOfSite() async => (await db.pluginPreferenceSnapshot('site')).revision;
    for (final revision in [0, 7]) {
      await db.raw.setVersion(12);
      await db.close();
      await db.open(mustExist: true);
      expect(await db.raw.getVersion(), MangaDatabase.schemaVersion);
      expect(await schema(), fresh);
      expect((await db.pluginRepos()).single.version, 9);
      expect((await db.pluginSources()).single.sha256, 'ab' * 32);
      for (final table in ['manga_plugin_source', 'manga_plugin_repo']) {
        expect((await db.raw.query(table, columns: ['repo_identity_key'])).single['repo_identity_key'], isNull);
      }
      expect(await db.pluginPreferences('site'), {'route': 'A'});
      expect(await revisionOfSite(), revision);
      await db.raw.update('manga_plugin_pref', {'selection_revision': 7}, where: "instance_id='site'");
    }
    await db.savePluginPreferences('site', {'route': 'B'}, routeSelection: true);
    await db.savePluginPreferences('site', {'route': 'B', 'other': 'value'});
    expect(await revisionOfSite(), 8);
    await db.savePluginPreferences('site', {'route': 'A'}, routeSelection: true);
    await db.close();
    await db.open(mustExist: true);
    expect(await revisionOfSite(), 9);
  });

  test('v11 书库升级后按追踪服务与新旧媒体编号通过索引反查收藏', () async {
    final db = MangaDatabase(path.join(root.path, 'v11.db'));
    await db.open();
    addTearDown(db.close);
    await db.raw.execute('DROP INDEX IF EXISTS manga_track_media');
    final onShelf = await _seed(db, '旧档案');
    final otherTracker = await _seed(db, '其他追踪源');
    final offShelf = await _seed(db, '已移出', favorite: false);
    final byTitle = await _seed(db, '合成漫画 A');
    final bangumi = MangaTrackerProvider.bangumi;
    await db.raw.insert('manga_track', {
      'manga_id': onShelf, 'tracker_id': bangumi.syncId, 'library_id': '0', 'media_id_int': 19, 'media_id': '21',
    });
    for (final (mangaId, provider) in [(otherTracker, MangaTrackerProvider.aniList), (offShelf, bangumi)]) {
      await db.upsertTrackerEntry(MangaTrackerEntryView(mangaId: mangaId, provider: provider, mediaId: 21, title: '样本'));
    }
    await db.raw.setVersion(11);
    await db.close();
    await db.open(mustExist: true);
    final plan = await db.raw.rawQuery('''
      EXPLAIN QUERY PLAN SELECT manga_id FROM manga_track
      WHERE tracker_id=? AND COALESCE(NULLIF(CAST(media_id_int AS TEXT),'0'),media_id)=?
      ORDER BY manga_id LIMIT 1''', [bangumi.syncId, '19']);
    expect(plan.map((row) => row['detail']).join(), contains('manga_track_media'));
    expect(await db.findLibraryManga('合成漫画 A', bangumiBookId: 19), onShelf);
    expect(await db.findLibraryManga('旧档案', bangumiBookId: 21), isNull);
    expect(await db.findLibraryManga(' 合成漫画 a ', bangumiBookId: 21), byTitle);
    expect(await db.findLibraryManga('已移出'), isNull);
    expect(await db.findLibraryManga('合成漫画'), isNull);
    expect(await db.findLibraryManga('旧档案'), onShelf);
    await db.upsertTrackerEntry(MangaTrackerEntryView(mangaId: onShelf, provider: bangumi, mediaId: 21, title: '样本'));
    expect(await db.findLibraryManga('合成漫画 A', bangumiBookId: 21), onShelf);
    expect(await db.findLibraryManga('合成漫画 A', bangumiBookId: 19), byTitle);
  });

  test('书架与本地源按可见章名、章号和本地原文件名搜索，分页前匹配', () async {
    final db = MangaDatabase(path.join(root.path, 'chapter-search.db'));
    await db.open();
    addTearDown(db.close);
    final remote = await _seed(db, 'A');
    final local = await _seed(db, 'B');
    await db.raw.update('manga', {'source_id': '42'}, where: 'id=?', whereArgs: [remote]);
    await db.raw.update('chapter', {
      'name': '海风 番外',
      'remote_url': 'book/海風 Extra_100%.cbz',
      'chapter_number': 66,
    }, where: 'chapter_number=3');
    for (final query in ['66', '第６６話', '海风', '海风 番外']) {
      expect((await db.library(query: query, limit: 1, offset: 1)).single.id, local, reason: query);
      expect((await db.library(query: query, sourceId: MihonSourceId.local)).single.id, local, reason: query);
    }
    expect((await db.library(query: 'extra_100%.cbz')).single.id, local);
    expect((await db.library(query: '海風 Extra')).single.id, local);
    expect(await db.library(query: 'title:海风'), isEmpty);
    await db.setExcludedScanlators(local, {'甲'});
    expect((await db.library(query: '第66话')).single.id, remote);
    expect(await db.library(query: 'extra_100%.cbz'), isEmpty);
  });

  test('列表续读提示只显示符合当前限制的未读章节和原始页码', () async {
    final db = MangaDatabase(path.join(root.path, 'shelf-progress.db'));
    await db.open();
    addTearDown(db.close);
    final id = await _seed(db, '进度', readAt: 100);
    const list = MangaLibraryPreferences(view: MangaViewMode.list);
    Future<MangaLibraryEntry> entry({bool offline = false}) async =>
        (await db.library(preferences: list, downloadedOnly: offline)).single;
    await db.raw.update('chapter', {'last_page_read': 1}, where: 'chapter_number=3');
    final item = await entry();
    expect((item.recentChapterName, item.lastPageRead), ('第3话', 1));
    expect((await entry(offline: true)).recentChapterName, isNull);
    await db.raw.update('chapter', {'page_count': 12}, where: 'chapter_number=3');
    expect((await entry(offline: true)).recentChapterName, '第3话');
    await db.setExcludedScanlators(id, {'甲'});
    expect((await entry()).recentChapterName, isNull);
    await db.setExcludedScanlators(id, {});
    await db.setChapter((await db.history()).single.chapterId, read: true);
    expect((await entry()).recentChapterName, isNull);
  });

  test('v9 仓库升级和重入保留官方仓库及后来固定的第三方签名公钥', () async {
    final db = MangaDatabase(path.join(root.path, 'v9.db'));
    await db.open();
    addTearDown(db.close);
    await db.raw.execute('DROP TABLE manga_plugin_repo');
    await db.raw.execute('''CREATE TABLE manga_plugin_repo(
      id TEXT PRIMARY KEY NOT NULL, url TEXT NOT NULL UNIQUE, version INTEGER NOT NULL, expires_at TEXT)''');
    final expiry = DateTime.utc(2030);
    final official = Uri.https('example.com', '/catalog.json');
    await db.raw.insert('manga_plugin_repo', {
      'id': 'official', 'url': official.toString(), 'version': 6, 'expires_at': expiry.toIso8601String(),
    });
    final url = Uri.https('repo.example.com', '/catalog.json');
    final key = MangaRepoSigningKey(keyId: 'community', publicKey: 'A' * 43);
    for (final repeated in [false, true]) {
      await db.raw.setVersion(9);
      await db.close();
      await db.open(mustExist: true);
      expect(await db.raw.getVersion(), MangaDatabase.schemaVersion);
      final repos = await db.pluginRepos();
      final old = repos.first;
      expect((old.id, old.url, old.version, old.expiresAt), ('official', official, 6, expiry));
      expect((old.official, old.name, old.signingKey), (true, null, null));
      if (!repeated) {
        expect(repos, hasLength(1));
        await db.savePluginRepo(
          MangaExtensionRepoSummary(id: 'community', url: url, version: 1, signingKey: key),
        );
        await db.savePluginRepo(
          MangaExtensionRepoSummary(id: 'community', url: url, version: 2, name: '示例仓库', signingKey: key),
        );
      } else {
        expect(repos, hasLength(2));
        final saved = repos.last;
        expect((saved.official, saved.url, saved.name, saved.version, saved.signingKey), (false, url, '示例仓库', 2, key));
      }
    }
    await expectLater(
      db.savePluginRepo(MangaExtensionRepoSummary(id: 'community', url: url, version: 3)),
      throwsStateError,
    );
    await db.removePluginRepo('community');
    expect((await db.pluginRepos()).single.id, 'official');
  });

  test('扩展仓库公钥残缺或损坏时拒绝回退到官方验签', () async {
    final db = MangaDatabase(path.join(root.path, 'repo-key.db'));
    await db.open();
    addTearDown(db.close);
    await db.savePluginRepo(MangaExtensionRepoSummary(id: 'repo', url: Uri.https('repo.example.com', '/catalog.json')));
    for (final (id, key) in [('demo', null), (null, 'A' * 43), ('!', 'A' * 43), ('demo', 'invalid')]) {
      await db.raw.update('manga_plugin_repo', {'signing_key_id': id, 'signing_public_key': key});
      await expectLater(db.pluginRepos(), throwsFormatException);
    }
  });

  test('v7 升级和重入保留筛选、WebDAV 校验和旧迁移记录，新开关默认关闭', () async {
    final db = MangaDatabase(path.join(root.path, 'v7.db'));
    await db.open();
    addTearDown(db.close);
    final from = await _seed(db, '书甲');
    final to = await _seed(db, '书乙');
    await db.raw.execute('DROP TABLE manga_source_state');
    await db.raw.execute('DROP TABLE manga_pref');
    await db.raw.execute('''CREATE TABLE manga_pref(
      id INTEGER PRIMARY KEY, view_mode TEXT NOT NULL, sorting TEXT NOT NULL, descending INTEGER NOT NULL,
      unread TEXT NOT NULL, started TEXT NOT NULL, bookmarked TEXT NOT NULL, completed TEXT NOT NULL,
      random_seed INTEGER NOT NULL)''');
    await db.raw.execute("INSERT INTO manga_pref VALUES(1,'list','lastRead',1,'include','any','any','any',42)");
    await db.raw.execute('DROP TABLE manga_update_pref');
    await db.raw.execute('''CREATE TABLE manga_update_pref(
      id INTEGER PRIMARY KEY, max_content_rating INTEGER DEFAULT 1, smart_update INTEGER DEFAULT 1,
      skip_completed INTEGER DEFAULT 1, skip_unread INTEGER DEFAULT 0, excluded_categories TEXT DEFAULT '[]')''');
    await db.raw.execute('INSERT INTO manga_update_pref(id,skip_unread) VALUES(1,1)');
    await db.raw.execute('DROP TABLE manga_migration_log');
    await db.raw.execute('''CREATE TABLE manga_migration_log(
      id INTEGER PRIMARY KEY AUTOINCREMENT, original_id INTEGER NOT NULL, target_id INTEGER NOT NULL,
      snapshot TEXT NOT NULL, previous_cover TEXT)''');
    await db.raw.execute("INSERT INTO manga_migration_log VALUES(1,?,?,'{}',NULL)", [from, to]);
    await db.raw.insert('manga_sync_state', {
      'id': 1, 'allow_weak_etag_compat': 1, 'remote_snapshot_sha256': 'a' * 64,
      'last_status': 'conflict', 'last_synced_at': 9527,
    });
    for (final first in [true, false]) {
      await db.raw.setVersion(7);
      await db.close();
      await db.open(mustExist: true);
      expect(await db.raw.getVersion(), MangaDatabase.schemaVersion);
      final prefs = await db.preferences();
      expect(prefs.downloadedOnly, !first);
      expect(prefs.downloaded, first ? MangaFilter.any : MangaFilter.exclude);
      expect((prefs.view, prefs.sort, prefs.unread), (MangaViewMode.list, MangaSort.lastRead, MangaFilter.include));
      expect((await db.updatePreferences()).skipUnread, isTrue);
      final migration = (await db.migrationHistory()).single;
      expect((migration.originalId, migration.targetId, migration.migratedAt), (from, to, 0));
      final sync = (await db.raw.query('manga_sync_state')).single;
      expect(sync['allow_weak_etag_compat'], 1);
      expect(sync['remote_snapshot_sha256'], 'a' * 64);
      final overview = await db.overview();
      expect((overview.syncConflict, overview.lastSyncedAt), (true, 9527));
      expect(overview.pinnedSourceIds.contains('local'), !first);
      await db.setSourcePinned('local', true);
      await db.savePreferences(prefs.copyWith(downloadedOnly: true, downloaded: MangaFilter.exclude));
    }
  });

  test('v6 升级不丢强 ETag，不把旧明文摘要当作远端密文凭证', () async {
    final db = MangaDatabase(path.join(root.path, 'v6.db'));
    await db.open();
    addTearDown(db.close);
    await db.raw.execute('DROP TABLE manga_sync_state');
    await db.raw.execute('''CREATE TABLE manga_sync_state(
      id INTEGER PRIMARY KEY CHECK(id=1),server_url TEXT NOT NULL,remote_path TEXT NOT NULL,
      username TEXT NOT NULL DEFAULT '',allow_private_network INTEGER NOT NULL DEFAULT 0,
      auto_sync_enabled INTEGER NOT NULL DEFAULT 0,last_etag TEXT,last_synced_at INTEGER NOT NULL DEFAULT 0,
      last_snapshot_sha256 TEXT,last_status TEXT NOT NULL DEFAULT 'idle',last_error TEXT NOT NULL DEFAULT ''
    )''');
    const config = MangaWebDavConfig(serverUrl: 'https://dav.example.org');
    await db.raw.insert('manga_sync_state', {
      'id': 1, 'server_url': config.serverUrl, 'remote_path': config.remotePath,
      'last_etag': '"old"', 'last_snapshot_sha256': 'a' * 64,
    });
    for (var attempt = 0; attempt < 2; attempt++) {
      await db.raw.setVersion(6);
      await db.close();
      await db.open(mustExist: true);
      expect(await db.raw.getVersion(), MangaDatabase.schemaVersion);
      final state = await db.syncState(config);
      expect(state.summary.allowWeakEtagCompat, isFalse);
      expect(state.summary.remote!.kind, MangaRemoteValidatorKind.strongEtag);
      expect(state.summary.lastEtag, '"old"');
      expect(state.digest, 'a' * 64);
      expect(state.summary.remote!.snapshotSha256, isNull);
    }
  });

  test('v5 升级和再次执行迁移都保留书架和唯一的同步状态', () async {
    final db = MangaDatabase(path.join(root.path, 'v5.db'));
    await db.open();
    addTearDown(db.close);
    await _seed(db, '原书', readAt: 12000);
    await db.raw.execute('DROP TABLE manga_sync_state');
    for (var attempt = 0; attempt < 2; attempt++) {
      await db.raw.setVersion(5);
      await db.close();
      await db.open(mustExist: true);
      expect(await db.raw.getVersion(), MangaDatabase.schemaVersion);
      expect((await db.library()).single.title, '原书');
      if (attempt == 0) {
        await db.raw.insert('manga_sync_state', {
          'id': 1,
          'last_etag': '"sample"',
        });
      }
      final state = (await db.raw.query('manga_sync_state')).single;
      expect(state['auto_sync_enabled'], 0);
      expect(state['last_etag'], '"sample"');
      expect(state['remote_path'], '/superxd-manga/');
      expect(state.containsKey('password'), isFalse);
      await expectLater(
        db.raw.insert('manga_sync_state', {'id': 2}),
        throwsA(isA<DatabaseException>()),
      );
    }
    final snapshot = await db.loadReadingWidgetSnapshot();
    expect(snapshot.hasReading, isTrue);
    expect(snapshot.title, '原书');
    expect(snapshot.chapterName, '第3话');
    expect(snapshot.pageLabel, '第 1 页');
    await db.clearHistory();
    expect((await db.loadReadingWidgetSnapshot()).hasReading, isFalse);
  });

  test('v3 升级按批次回填书名、别名、作者、画师、标签与笔记，检索和内存结果相同', () async {
    final db = MangaDatabase(path.join(root.path, 'upgrade.db'));
    await db.open();
    addTearDown(db.close);
    for (var i = 0; i < 17; i++) {
      await _seed(db, '样本$i');
    }
    final id = await _seed(db, '進撃的巨人');
    await db.raw.update(
      'manga',
      {
        'alt_titles': '["ＧＩＡＮＴ","カタカナ"]',
        'author': '龍珠',
        'artist': '銀魂',
        'genre': '["異世界"]',
        'notes': '學園',
        'search_title': '進撃的巨人',
        'search_author': '龍珠',
        'search_artist': '銀魂',
        'search_genre': '異世界',
        'search_notes': '學園',
      },
      where: 'id=?',
      whereArgs: [id],
    );
    // v3 原文和小写索引合计未超限，新版紧凑串与首字母展开后超过单行容量。
    final longNotes = '${'漫畫' * 40000}獵人';
    await db.raw.update('manga', {
      'notes': longNotes,
      'search_notes': longNotes,
    }, where: 'id=1');
    for (final table in [
      'manga_search_overflow',
      'manga_plugin_repo',
      'manga_plugin_source',
      'manga_plugin_pref',
      'manga_update_pref',
      'manga_migration_log',
      'manga_migration_chapter',
    ]) {
      await db.raw.execute('DROP TABLE $table');
    }
    await db.raw.setVersion(3);
    await db.close();
    await db.open(mustExist: true);
    expect(await db.raw.getVersion(), MangaDatabase.schemaVersion);
    final books = await db.library();
    expect(books, hasLength(18));
    for (final query in [
      'title:进击的巨人',
      'title:ＪＪＤＪＲ',
      'title:giant',
      'title:かたかな',
      'author:龙珠',
      'artist:银魂',
      'genre:异世界',
      'notes:学园',
    ]) {
      final matched = await db.library(query: query);
      expect(matched.single.id, id, reason: query);
      expect(
        books.where(MangaQuery.parse(query).matches).single.id,
        id,
        reason: query,
      );
    }
    expect((await db.library(query: 'notes:猎人')).single.id, 1);
    expect((await db.library(query: 'notes:mhmhlr')).single.id, 1);
    await db.setNotes(1, '新笔记');
    expect(await db.library(query: 'notes:猎人'), isEmpty);
    await db.setNotes(id, '戀愛');
    expect((await db.library(query: 'notes:恋爱')).single.id, id);
    expect((await db.updatePreferences()).maxContentRating, ContentRating.teen);
    await db.saveUpdatePreferences(
      const MangaUpdatePreferences(
        skipUnread: true,
        excludedCategoryIds: {1, 3},
      ),
    );
    expect((await db.updatePreferences()).excludedCategoryIds, {1, 3});
    expect((await db.updatePreferences()).skipUnread, isTrue);
  });

  test('迁源到已有书，章节、笔记、收藏、分类与原图锚点同事务回滚', () async {
    final db = MangaDatabase(path.join(root.path, 'migration.db'));
    await db.open();
    addTearDown(db.close);
    final from = await _seed(db, '原版');
    final to = await _seed(db, '新版', favorite: false);
    final cat = await db.createCategory('分类甲');
    await db.assignCategories({from}, add: {cat});
    await db.setNotes(from, '原版笔记');
    await db.setNotes(to, '已有笔记');
    for (final (book, tracker, library) in [
      (from, 1, '1'),
      (from, 2, '2'),
      (to, 1, '3'),
    ]) {
      await db.raw.insert('manga_track', {
        'manga_id': book,
        'tracker_id': tracker,
        'library_id': library,
      });
    }
    Future<List<int>> trackerBooks() async => [
      for (final track in (await db.manga(to))!.tracks) track.data.libraryId,
    ];
    final covers = await Directory(path.join(root.path, 'covers')).create();
    final previous = await File(path.join(covers.path, '${'a' * 64}.jpg'))
        .writeAsBytes([1]);
    final shared = await File(path.join(covers.path, '${'b' * 64}.jpg'))
        .writeAsBytes([2]);
    for (final entry in {from: shared, to: previous}.entries) {
      await db.raw.update(
        'manga',
        {'custom_cover_path': path.relative(entry.value.path, from: root.path)},
        where: 'id=?',
        whereArgs: [entry.key],
      );
    }
    await db.setExcludedScanlators(from, {'甲'});
    final visible = await db.migrationChapters(from, 0);
    expect(visible.map((chapter) => chapter.chapterNumber), [1, 2]);
    expect((await db.migrationChapters(from, visible.first.id)).single.id,
        visible.last.id);
    await db.setExcludedScanlators(from, {});
    final source = (await db.chapters(from)).first.id;
    final target = (await db.chapters(to)).first.id;
    await db.setChapter(source, read: true, bookmark: true);
    await db.raw.update(
      'chapter',
      {'last_page_read': 8},
      where: 'id=?',
      whereArgs: [source],
    );
    await db.raw.insert('chapter_anchor', {
      'chapter_id': target,
      'page_index': 0,
      'x': 0.5,
      'y': 0.5,
      'revision': 'old',
      'sequence': 1,
    });
    MangaMigrationDiff diff(int id) => MangaMigrationDiff(
      originalId: from,
      targetId: to,
      titleSimilarity: 1,
      score: 1,
      chapterCountDelta: 0,
      reasons: const [],
      matches: [
        MangaMigrationChapterMatch(
          originalChapterId: source,
          targetChapterId: id,
          number: 3,
        ),
      ],
    );
    const options = MangaMigrationOptions(keepOriginal: false);
    await expectLater(
      db.executeMigrationTransaction(diff(source), options),
      throwsStateError,
    );
    expect((await db.library()).single.id, from);
    expect((await db.manga(to))!.data.notes, '已有笔记');
    expect(await db.raw.query('manga_migration_log'), isEmpty);
    final result = await db.executeMigrationTransaction(diff(target), options);
    final migration = (await db.migrationHistory()).single;
    expect(migration.migrationId, result.migrationId);
    expect(migration.migratedAt, isPositive);
    expect(migration.title, '原版');
    expect((await db.library()).single.id, to);
    expect((await db.manga(to))!.categoryIds, {cat});
    expect(await trackerBooks(), [3, 2]);
    expect((await db.manga(to))!.data.notes, '原版笔记');
    expect((await db.chapters(to)).first.data.read, isTrue);
    expect((await db.chapters(to)).first.data.bookmark, isTrue);
    expect((await db.chapters(to)).first.data.lastPageRead, 8);
    expect(await db.raw.query('chapter_anchor'), isEmpty);
    expect((await db.manga(to))!.coverPath, shared.path);
    await db.discardUnreferencedCover(
      path.relative(previous.path, from: root.path),
    );
    expect(await previous.exists(), isTrue);
    await db.setNotes(to, '新笔记');
    await expectLater(
      db.rollbackMigrationTransaction(result.migrationId),
      throwsStateError,
    );
    expect((await db.manga(to))!.notes, '新笔记');
    expect((await db.library()).single.id, to);
    await db.setNotes(to, '原版笔记');
    expect(await db.rollbackMigrationTransaction(result.migrationId), 0);
    expect(await trackerBooks(), [3]);
    expect((await db.manga(to))!.coverPath, previous.path);
    expect(await shared.exists(), isTrue);
    expect((await db.library()).single.id, from);
    expect((await db.manga(to))!.data.notes, '已有笔记');
    expect((await db.manga(to))!.categoryIds, isEmpty);
    expect((await db.chapters(to)).first.data.read, isFalse);
    expect((await db.chapters(to)).first.data.lastPageRead, 0);
    expect((await db.raw.query('chapter_anchor')).single['revision'], 'old');
    expect(await db.raw.query('manga_migration_chapter'), isEmpty);
    await expectLater(
      db.rollbackMigrationTransaction(result.migrationId),
      throwsStateError,
    );
  });

  test('撤销迁源只删除未动过的追踪，保留改分、换绑、同值重绑、待同步和旧快照关联', () async {
    final db = MangaDatabase(path.join(root.path, 'tracker-undo.db'));
    await db.open();
    addTearDown(db.close);
    final from = await _seed(db, '原版');
    final to = await _seed(db, '新版');
    MangaTrackerEntryView entry(int id, int tracker, {int media = 1}) => MangaTrackerEntryView(
      mangaId: id,
      provider: MangaTrackerProvider.fromSyncId(tracker)!,
      mediaId: media,
      title: '作品',
    );
    for (final tracker in [1, 2, 4, 5, 7, 11]) {
      await db.upsertTrackerEntry(entry(from, tracker));
    }
    final result = await db.executeMigrationTransaction(
      MangaMigrationDiff(
        originalId: from,
        targetId: to,
        titleSimilarity: 1,
        score: 1,
        chapterCountDelta: 0,
        reasons: const [],
        matches: const [],
      ),
      const MangaMigrationOptions(),
    );
    // 绕开常规写入路径，验证仅靠快照也能识别后续修改。
    await db.raw.update('manga_track', {'score': 8}, where: 'manga_id=? AND tracker_id=1', whereArgs: [to]);
    await db.upsertTrackerEntry(entry(to, 2, media: 22));
    await db.deleteTrackerEntry(to, 4);
    await db.upsertTrackerEntry(entry(to, 4));
    await db.deleteTrackerEntry(to, 5);
    await db.upsertTrackerIntent(to, 7, 12);
    await db.close();
    await db.open();
    expect(await db.rollbackMigrationTransaction(result.migrationId), 4);
    final kept = await db.trackerEntries(to);
    expect(kept.map((e) => e.provider.syncId), [1, 2, 4, 7]);
    expect(kept.first.score, 8);
    expect(kept[1].mediaId, 22);
    expect((await db.trackerIntent(to, 7))?.targetChapter, 12);
    expect(await db.trackerEntries(from), hasLength(6));

    final legacy = await db.raw.insert('manga_migration_log', {
      'original_id': from,
      'target_id': to,
      'snapshot': '{"manga_track":[1,2,4,5]}',
    });
    expect(await db.rollbackMigrationTransaction(legacy), 3);
    expect((await db.trackerEntries(to)).map((e) => e.provider.syncId), [1, 2, 4, 7]);
  });

  test('工作区冻结分类快照和目标，排队的旧拖动被拒，重排后备份需重新预检', () async {
    final workspace = await openLocalMangaWorkspace(root);
    addTearDown(workspace.close);
    final a = await workspace.createCategory('短篇');
    final b = await workspace.createCategory('长篇');
    final c = await workspace.createCategory('合集');
    final backup = await workspace.exportBackup(const MangaExportOptions());
    addTearDown(() async {
      if (await backup.exists()) await backup.delete();
    });
    final plan = await workspace.inspectBackup(backup);
    final snapshot = [(id: a, name: '短篇'), (id: b, name: '长篇'), (id: c, name: '合集')];
    final ids = [c, a, b];
    final first = workspace.reorderCategories(snapshot, ids);
    final stale = expectLater(workspace.reorderCategories(snapshot, [b, c, a]), throwsStateError);
    snapshot.clear();
    ids.clear();
    await first;
    await stale;
    expect((await workspace.categories()).map((c) => c.id), [0, c, a, b]);
    await expectLater(workspace.restoreBackup(plan), throwsStateError);
  });

  test('工作区只在合并汉化组时重发续读卡，排队后修改输入不影响本次提交', () async {
    final db = MangaDatabase(path.join(root.path, 'manga.db'));
    await db.open();
    final id = await _seed(db, '星图', readAt: 1000);
    await db.close();
    final published = <String>[];
    final workspace = await openLocalMangaWorkspace(root, onWidgetChanged: (card) async => published.add(card.chapterName));
    addTearDown(workspace.close);
    expect(await workspace.findExactFavoriteByTitle('星图', excludeMangaId: id + 1), id);
    expect(await workspace.findExactFavoriteByTitle('星图', excludeMangaId: id), isNull);
    const selected = MangaChapterFilter(sort: MangaChapterSort.fetchDate);
    await workspace.saveMangaChapterFilter(id, selected);
    expect(published, isEmpty);
    final groups = {'甲'};
    final edit = workspace.saveMangaChapterFilter(id, null, excludedScanlators: groups);
    groups.add('乙');
    await edit;
    expect(published, ['第2话']);
    final book = (await workspace.manga(id))!;
    expect(book.excludedScanlators, ['甲']);
    expect(book.savedChapterFilter, isNull);
  });

  test('仅限已下载忽略未扫描到文件的本地备份记录，切换时同步更新桌面卡', () async {
    final db = MangaDatabase(path.join(root.path, 'manga.db'));
    await db.open();
    final id = await _seed(db, '星图', readAt: 1000);
    await db.raw.update('chapter', {'page_count': 2}, where: 'chapter_number=1');
    await db.close();
    final published = <String>[];
    final workspace = await openLocalMangaWorkspace(root, onWidgetChanged: (card) async => published.add(card.chapterName));
    addTearDown(workspace.close);
    expect((await workspace.manga(id))!.resume!.chapterName, '第3话');
    const offline = MangaLibraryPreferences(downloadedOnly: true);
    await workspace.savePreferences(offline);
    expect((await workspace.manga(id))!.resume!.chapterName, '第1话');
    await workspace.savePreferences(offline.copyWith(view: MangaViewMode.list));
    expect(published, ['第1话']);
    await workspace.savePreferences(const MangaLibraryPreferences());
    expect(published, ['第1话', '第3话']);
  });

  test('本地工作区转发更新筛选、跨页游标与校园日整组查询', () async {
    final db = MangaDatabase(path.join(root.path, 'manga.db'));
    await db.open();
    final id = await _seed(db, '更新', dateAdded: 1);
    await db.raw.update('chapter', {'bookmark': 1}, where: 'chapter_number<>2');
    await db.close();
    final workspace = await openLocalMangaWorkspace(root);
    addTearDown(workspace.close);
    final activity = workspace as MangaActivityWorkspacePort;
    const filter = MangaUpdateFilter(bookmarked: true);
    final first = await activity.recentUpdatesPage(days: 1, limit: 1, filter: filter, beforeMs: 30);
    expect(first.items.single.chapterNumber, 3);
    expect(first.hasMore, isTrue);
    final last = await activity.recentUpdatesPage(
      days: 1, limit: 1, filter: filter, beforeMs: first.beforeMs, after: first.nextCursor,
    );
    expect((last.items.single.chapterNumber, last.hasMore), (1, false));
    final group = await activity.updatesForBookDay(
      DateTime.utc(1970), id, days: 1, filter: filter, beforeMs: first.beforeMs,
    );
    expect(group.map((e) => e.chapterId), [first.items.single.chapterId, last.items.single.chapterId]);
  });

  test('清空历史已提交时明确报告卡片失败，单独重试读取新进度并遵守密码锁', () async {
    final error = StateError('卡片不可用');
    final cards = <MangaWidgetSnapshot>[];
    var fail = false;
    final workspace = await openLocalMangaWorkspace(
      root,
      syncKeyVault: MemoryMangaSyncKeyVault(),
      onWidgetChanged: (card) async {
        if (fail) throw error;
        cards.add(card);
      },
    );
    addTearDown(workspace.close);
    final activity = workspace as MangaActivityWorkspacePort;
    final dir = await Directory(path.join(root.path, 'local', '星图', '第一话')).create(recursive: true);
    await File('test/fixtures/manga_native/page.png').copy(path.join(dir.path, '1.png'));
    await workspace.scanLocal();
    final id = (await workspace.library()).single.id;
    final session = await workspace.openChapter((await workspace.chapters(id)).single.id);
    addTearDown(() async => session.onClose?.call());
    Future<void> read(int sequence) async {
      final outcome = await workspace.commitReadingProgress(MangaReaderProgressCommit(
        chapterId: session.chapter.id,
        anchor: MangaChapterAnchor(pageIndex: 0, revision: session.revision, sequence: sequence),
        readAt: 1000 * sequence,
        readDuration: 100,
      ));
      expect(outcome, MangaWriteOutcome.applied);
    }
    await read(1);
    expect(cards.last.mangaId, id);
    fail = true;
    await expectLater(workspace.clearHistory(), throwsA(
      isA<MangaHistoryWidgetSyncException>().having((e) => e.cause, 'cause', same(error)),
    ));
    expect(await workspace.history(), isEmpty);
    await expectLater(activity.syncReadingWidget(), throwsA(same(error)));
    fail = false;
    await activity.syncReadingWidget();
    expect(cards.last.hasReading, isFalse);
    await read(2);
    await workspace.setMangaPin('1234');
    await activity.syncReadingWidget();
    expect((cards.last.title, cards.last.mangaId, cards.last.hasReading), ('', null, false));
    await workspace.clearMangaPin();
    cards.clear();
    await activity.syncReadingWidget();
    expect((cards.single.mangaId, cards.single.updatedAtMs), (id, 2000));
    expect((await workspace.history()).single.readAt, 2000);
    final ids = {id};
    final reset = activity.resetHistoryBooks(ids);
    ids.clear();
    await reset;
    expect(await workspace.history(), isEmpty);
    expect(cards.last.hasReading, isFalse);
  });

  test('工作区同目录拒绝重复打开，关闭等待已入队任务，单次失败不截断队列', () async {
    final first = await openLocalMangaWorkspace(root);
    addTearDown(first.close);
    await expectLater(openLocalMangaWorkspace(root), throwsStateError);
    final other = await openLocalMangaWorkspace(
      Directory(path.join(root.path, 'other')),
    );
    addTearDown(other.close);
    await File(path.join(root.path, 'local', 'sample')).writeAsBytes([1, 2, 3]);
    final bytes = first.localMangaBytes();
    final create = first.createCategory('短篇');
    final duplicate = expectLater(
      first.createCategory('短篇'),
      throwsA(isA<DatabaseException>()),
    );
    final queued = first.categories();
    final closing = first.close();
    await expectLater(() => first.categories(), throwsStateError);
    final id = await create;
    await duplicate;
    expect((await queued).map((c) => c.id), [0, id]);
    await closing;
    expect(await bytes, 3);
    await expectLater(first.localMangaBytes(), throwsStateError);
    expect((await other.categories()).single.isDefault, isTrue);
    final reopened = await openLocalMangaWorkspace(root);
    addTearDown(reopened.close);
    expect((await reopened.categories()).last.name, '短篇');
  });

  test('重开清理中断的导入，关闭清理导出，旧工作区无权清除新书库', () async {
    final base = Directory(path.join(root.path, 'manga'));
    final abandoned = await File(
      path.join(base.path, 'local_import', 'chapter-old', 'archive'),
    ).create(recursive: true);
    final first = await openLocalMangaWorkspace(base, cacheDirectory: root);
    addTearDown(first.close);
    expect(await abandoned.exists(), isFalse);
    final output = await first.exportBackup(const MangaExportOptions());
    expect(await output.exists(), isTrue);
    await first.close();
    expect(await output.exists(), isFalse);

    final second = await openLocalMangaWorkspace(base, cacheDirectory: root);
    addTearDown(second.close);
    await expectLater(first.clearData(), throwsStateError);
    await second.createCategory('分类');
    await Future.wait([second.clearData(), second.close(), second.clearData()]);
    expect(await base.exists(), isFalse);
  });

  test('拒绝工作区内的目录和数据库链接，失败释放独占且保留链接目标', () async {
    final external = await File(path.join(root.path, 'sample'))
        .writeAsString('keep');
    for (final name in [
      'local',
      'local_import',
      'covers',
      'manga.db',
      'manga.db-wal',
      'manga.db.bak',
      'manga.db.bak-dwr',
    ]) {
      final base = await root.createTemp('manga-');
      final link = await Link(path.join(base.path, name)).create(external.path);
      await expectLater(
        openLocalMangaWorkspace(base),
        throwsA(isA<FileSystemException>()),
      );
      await link.delete();
      final workspace = await openLocalMangaWorkspace(base);
      await workspace.clearData();
      expect(await external.readAsString(), 'keep');
    }
  });

  test('书库损坏时保留原件并传递失败，仍可明确清除后重新打开', () async {
    final base = await root.createTemp('corrupt-');
    final invalid = await File(path.join(base.path, 'manga.db'))
        .writeAsString('invalid');
    final workspace = await openLocalMangaWorkspace(base);
    addTearDown(workspace.close);
    await expectLater(workspace.library(), throwsA(isA<DatabaseException>()));
    await expectLater(
      workspace.createCategory('分类'),
      throwsA(isA<DatabaseException>()),
    );
    expect(await invalid.readAsString(), 'invalid');
    await workspace.clearData();
    expect(await base.exists(), isFalse);
    final fresh = await openLocalMangaWorkspace(base);
    addTearDown(fresh.close);
    expect((await fresh.categories()).single.isDefault, isTrue);
  });

  test('鸿蒙路径分支独占 RDB，清除限定到本工具的数据和缓存', () async {
    final previous = await databaseFactory.getDatabasesPath();
    final previousOs = debugCampusOsOverride;
    addTearDown(() async {
      debugCampusOsOverride = previousOs;
      await databaseFactory.setDatabasesPath(previous);
    });
    debugCampusOsOverride = CampusOs.ohos;
    final rdb = path.join(root.path, 'rdb');
    await databaseFactory.setDatabasesPath(rdb);
    final support = Directory(
      path.join(root.path, 'support', 'toolbox', 'manga'),
    );
    final storage = Directory(path.join(rdb, 'toolbox', 'manga'));
    final cache = await Directory(path.join(root.path, 'cache')).create();
    final sibling = await File(path.join(cache.path, 'other'))
        .writeAsString('keep');
    final workspace = await openLocalMangaWorkspace(
      support,
      cacheDirectory: cache,
    );
    addTearDown(workspace.close);
    final category = await workspace.createCategory('样本');
    expect(await File(path.join(storage.path, 'manga.db')).exists(), isTrue);
    expect(await File(path.join(support.path, 'manga.db')).exists(), isFalse);
    expect(await Directory(path.join(support.path, 'local')).exists(), isTrue);
    await expectLater(openLocalMangaWorkspace(root), throwsStateError);
    final backup = await workspace.exportBackup(const MangaExportOptions());
    try {
      await workspace.deleteCategory(category);
      final plan = await workspace.inspectBackup(backup);
      expect(plan.report.metadata.backupCategories.single.name, '样本');
      // 重发续读卡不改变书库，已预检的备份仍可确认。
      await (workspace as MangaActivityWorkspacePort).syncReadingWidget();
      await workspace.restoreBackup(plan);
      expect((await workspace.categories()).last.name, '样本');
      expect(
        await Directory(path.join(storage.path, 'shadow')).exists(),
        isFalse,
      );
    } finally {
      if (await backup.exists()) await backup.delete();
    }
    await workspace.clearData();
    expect(await storage.exists(), isFalse);
    expect(await support.exists(), isFalse);
    expect(await cache.list().map((item) => item.path).toList(), [
      sibling.path,
    ]);
    expect(await sibling.readAsString(), 'keep');
  });

  group('manga.db', () {
    late MangaDatabase db;
    setUp(() async {
      db = MangaDatabase(path.join(root.path, 'manga.db'));
      await db.open();
      addTearDown(db.close);
    });

    Future<MangaLibraryEntry> summary(int id) async =>
        (await db.library()).singleWhere((book) => book.id == id);

    const remote = MangaRemoteServerSummary(
      instanceId: 'library',
      kind: MangaRemoteKind.komga,
      displayName: '样本库',
    );

    test('藏书统计保留零章和缺摘要的在架书，排除未收藏，完读按可见章计算', () async {
      Future<(int, int, int, int)> totals() async {
        final row = await db.statsSummary();
        return (row.books, row.finished, row.chapters, row.readChapters);
      }

      expect(await totals(), (0, 0, 0, 0));
      await _seed(db, '未收藏', favorite: false);
      final empty = await db.raw.insert('manga', {'source_id': '0', 'remote_url': 'empty'});
      await MangaDatabase.recompute(db.raw, empty);
      await db.raw.insert('manga', {'source_id': '0', 'remote_url': 'missing'});
      final done = await _seed(db, '已读完');
      final partial = await _seed(db, '未读完', completed: true);
      await db.markAllRead({done}, true);
      final first = (await db.chapters(partial)).singleWhere((c) => c.chapterNumber == 1);
      await db.setChapter(first.id, read: true);
      expect(await totals(), (4, 1, 6, 4));
      await db.setExcludedScanlators(partial, {'甲'});
      expect(await totals(), (4, 1, 5, 4));
      await db.setExcludedScanlators(partial, {'甲', '乙'});
      expect(await totals(), (4, 2, 4, 4));
      await db.setExcludedScanlators(partial, {'甲', '乙', ''});
      expect(await totals(), (4, 1, 3, 3));
    });

    test('章节排位与四种双向排序一致，过滤、跨书及不存在的目标保留实际总数', () async {
      final id = await _seed(db, '目录');
      final other = (await db.chapters(await _seed(db, '别册'))).first.id;
      final rows = await db.chapters(id, filter: const MangaChapterFilter(sort: MangaChapterSort.number));
      final middle = rows[1].id;
      // 各排序键均有同值项，且四种次序各异，倒序必须连同 ID 一起反转。
      await db.raw.update('chapter', {'source_order': 0, 'chapter_number': 1}, where: 'id=?', whereArgs: [middle]);
      await db.raw.update('chapter', {'date_upload': 300}, where: 'id=?', whereArgs: [rows.first.id]);
      await db.raw.update('chapter', {'date_fetch': 10}, where: 'id=?', whereArgs: [rows.last.id]);
      await db.setChapter(middle, read: true, bookmark: true);
      await db.setExcludedScanlators(id, {'甲'});
      Future<void> compare(MangaChapterFilter filter) async {
        final ids = (await db.chapters(id, filter: filter)).map((c) => c.id).toList();
        for (final target in [...rows.map((c) => c.id), other, -1]) {
          final index = ids.indexOf(target);
          expect(
            await db.chapterRank(id, target, filter: filter),
            (rank: index < 0 ? null : index, total: ids.length),
            reason: '${filter.sort} descending=${filter.descending} id=$target',
          );
        }
      }

      for (final sort in MangaChapterSort.values) {
        for (final descending in [false, true]) {
          await compare(MangaChapterFilter(sort: sort, descending: descending, includeExcluded: true, skipDuplicates: true));
          await compare(MangaChapterFilter(sort: sort, descending: descending));
        }
      }
      await compare(const MangaChapterFilter(skipRead: true));
      await compare(const MangaChapterFilter(unread: MangaFilter.exclude, bookmarked: MangaFilter.include));
      await compare(const MangaChapterFilter(bookmarked: MangaFilter.exclude));
      await compare(const MangaChapterFilter(unread: MangaFilter.include, bookmarked: MangaFilter.include));
      await db.setExcludedScanlators(id, {'', '甲', '乙'});
      expect(await db.chapterRank(id, middle), (rank: null, total: 0));
    });

    test('多书未读下载按选择与章号排序，跳过本地、队列、离线、锁定和未授权的章节', () async {
      await db.saveRemoteServer(remote);
      final local = await _seed(db, '本地书');
      Future<int> sync(String name) => db.syncRemoteManga(
        remote.instanceId,
        MangaRemoteMangaItem(id: name, title: name),
        [for (var i = 6; i > 0; i--) MangaRemoteChapterItem(id: '$name$i', name: '第$i话', number: i.toDouble())],
      );
      final a = await sync('a');
      final b = await sync('b');
      const filter = MangaChapterFilter(sort: MangaChapterSort.number);
      final first = await db.chapters(a, filter: filter);
      final second = await db.chapters(b, filter: filter);
      await db.setChapter(first.first.id, read: true);
      await db.raw.update('chapter', {'content_access': 2}, where: 'id=?', whereArgs: [first[1].id]);
      await db.raw.delete('remote_binding', where: 'chapter_id=?', whereArgs: [first[2].id]);
      await db.saveDownloadTasks([
        for (final i in [3, 4])
          MangaDownloadTask(
            chapterId: first[i].id, mangaId: a, instanceId: remote.instanceId,
            title: 'a', chapterName: first[i].name, updatedAt: DateTime.utc(2026),
            status: i == 3 ? MangaDownloadStatus.paused : MangaDownloadStatus.cancelled,
          ),
      ]);
      await db.raw.execute("""
        INSERT INTO offline_chapter(chapter_id,manga_id,page_count,bytes,as_cbz,pinned,published_at)
        VALUES(?,?,1,100,1,0,'2026-01-01T00:00:00Z')""", [second.first.id, b]);
      final plan = await db.unreadDownloads({b, local, a});
      expect(plan.limited, isFalse);
      expect(plan.ids, [for (final c in second.skip(1)) c.id, first[4].id, first.last.id]);
    });

    test('未入库的图源被移除后不留来源占位', () async {
      await db.saveRemoteServer(remote);
      final saved = await db.remoteServer(remote.instanceId);
      expect(saved!.sourceId, remote.sourceId);
      await db.removeRemoteServer(remote.instanceId);
      expect(await db.remoteServer(remote.instanceId), isNull);
      expect((await db.raw.query('source')).single['id'], '0');
    });

    test('概览的检查与手动备份时刻独立于更新范围，图源状态随实例回收，无痕跳过最近使用', () async {
      await db.recordBackupExport();
      await db.recordLibraryCheck();
      await db.saveUpdatePreferences(const MangaUpdatePreferences(skipUnread: true));
      await db.saveRemoteServer(remote);
      await db.touchSource('local');
      await db.setSourcePinned(remote.instanceId, true);
      await db.touchSource(remote.instanceId);
      await db.saveReaderPreferences(const MangaReaderPreferences(incognito: true));
      await db.touchSource('local');
      final summary = await db.overview();
      expect(summary.lastCheckedAt, isPositive);
      expect(summary.lastExportAt, isPositive);
      expect(summary.pinnedSourceIds, {remote.instanceId});
      expect(summary.recentSourceIds, [remote.instanceId, 'local']);
      await db.removeRemoteServer(remote.instanceId);
      await expectLater(db.setSourcePinned(remote.instanceId, true), throwsStateError);
      expect((await db.overview()).recentSourceIds, ['local']);
      expect(await db.pinnedSources(), isEmpty);
    });

    test('近 30 个校园日只含入架后可见的新章，角标只统计未读，分页按抓取时间和章号稳定排序', () async {
      final now = campusInstant();
      final first = DateTime.utc(now.year, now.month, now.day - 29);
      final start = campusMoment(formatCampusDate(first), 0).millisecondsSinceEpoch;
      final id = await _seed(db, '样本', dateAdded: start - 2);
      final other = await _seed(db, '旧目录', dateAdded: start);
      final removed = await _seed(db, '未收藏', favorite: false);
      await db.raw.update('chapter', {'date_fetch': start});
      await db.raw.update('chapter', {'date_fetch': start - 1}, where: 'chapter_number=1');
      await MangaDatabase.recomputeAll(db.raw, [id, other, removed]);
      expect((await db.overview()).unreadUpdates, 2);
      expect(await db.recentUpdates(days: 29), isEmpty);
      final latest = (await db.recentUpdates(limit: 1)).single;
      expect((latest.title, latest.chapterName, latest.local), ('样本', '第3话', true));
      expect((await db.recentUpdates(offset: 1)).single.chapterName, '第2话');
      await db.setChapter(latest.chapterId, read: true);
      expect((await db.overview()).unreadUpdates, 1);
      expect((await db.recentUpdates()).first.read, isTrue);
      await db.setExcludedScanlators(id, {'甲'});
      expect((await db.recentUpdates()).single.chapterName, '第2话');
      await db.setFavorite({id}, false);
      expect((await db.overview()).unreadUpdates, 0);
      expect(await db.recentUpdates(), isEmpty);
      await expectLater(db.recentUpdates(limit: 501), throwsRangeError);
      await expectLater(db.recentUpdates(days: 0), throwsRangeError);
    });

    test('续读按章号前进，保留原图锚点，读到末章补前面的未读，全读完从首章重读', () async {
      final id = await _seed(db, '星图');
      final chapters = await db.chapters(id, filter: const MangaChapterFilter(sort: MangaChapterSort.number));
      Future<MangaResume> resume() async => (await db.manga(id))!.resume!;
      final first = await resume();
      expect((first.chapterId, first.restart, first.started), (chapters.first.id, false, false));
      final middle = chapters[1].id;
      const anchor = MangaChapterAnchor(pageIndex: 1, revision: 'r', sequence: 1, x: .32, y: .86);
      await db.commitReadingProgress(MangaReaderProgressCommit(
        chapterId: middle, anchor: anchor, readAt: 1000, readDuration: 50,
      ));
      final partial = await resume();
      expect((partial.chapterId, partial.lastPageRead, partial.restart, partial.started), (middle, 1, false, true));
      expect((await db.history()).single.lastPageRead, 1);
      final session = await db.openChapter(partial.chapterId, revision: 'r', pages: const [
        MangaReaderPageDescriptor(pageIndex: 0), MangaReaderPageDescriptor(pageIndex: 1),
      ]);
      expect((session.anchor!.x, session.anchor!.y), (anchor.x, anchor.y));
      await db.setChapter(middle, read: true);
      expect((await resume()).chapterId, chapters.last.id);
      expect((await db.loadReadingWidgetSnapshot()).chapterName, '第3话');
      await db.setChapter(chapters.last.id, read: true);
      expect((await resume()).chapterId, chapters.first.id);
      await db.setChapter(chapters.first.id, read: true);
      final again = await resume();
      expect((again.chapterId, again.restart, again.lastPageRead), (chapters.first.id, true, 0));
      expect((await db.loadReadingWidgetSnapshot()).pageLabel, '重读');
    });

    test('仅限下载按章限制续读、桌面卡和邻章，历史保留原记录，无离线章时没有续读目标', () async {
      await db.saveRemoteServer(remote);
      final id = await db.syncRemoteManga(
        remote.instanceId, const MangaRemoteMangaItem(id: 's', title: '星图'),
        [for (var i = 1; i <= 5; i++) MangaRemoteChapterItem(id: 'b$i', name: '第$i话', number: i.toDouble())],
        favorite: true,
      );
      final chapters = await db.chapters(id, filter: const MangaChapterFilter(sort: MangaChapterSort.number));
      final first = chapters.first.id, second = chapters[1].id, last = chapters.last.id;
      for (final (index, chapterId) in [second, last].indexed) {
        await db.commitReadingProgress(MangaReaderProgressCommit(
          chapterId: chapterId, readAt: 1000 + index, readDuration: 10,
          anchor: const MangaChapterAnchor(pageIndex: 1, revision: 'r', sequence: 1),
        ));
      }
      expect((await db.manga(id))!.resume!.chapterId, last);
      await db.savePreferences(const MangaLibraryPreferences(downloadedOnly: true));
      expect((await db.manga(id))!.resume, isNull);
      expect((await db.history()).single.chapterId, last);
      expect((await db.loadReadingWidgetSnapshot()).emptyHint, '暂无可读的离线章节');
      await db.raw.execute('''
        INSERT INTO offline_chapter(chapter_id,manga_id,page_count,bytes,as_cbz,pinned,published_at)
        SELECT id,manga_id,2,100,1,0,'2026-01-01T00:00:00Z' FROM chapter WHERE chapter_number IN (1,2,4)''');
      final available = (await db.manga(id))!;
      expect((available.downloadedOnly, available.resume!.chapterId), (true, second));
      expect((await db.loadReadingWidgetSnapshot()).chapterName, '第2话');
      final session = await db.openChapter(second, revision: 'r', pages: const [
        MangaReaderPageDescriptor(pageIndex: 0), MangaReaderPageDescriptor(pageIndex: 1),
      ]);
      expect((session.previous!.id, session.next!.id), (first, chapters[3].id));
      expect(session.offlineChapterIds, {first, second, chapters[3].id});
      await db.setChapter(second, read: true);
      expect((await db.manga(id))!.resume!.chapterId, chapters[3].id);
      await db.setChapter(chapters[3].id, read: true);
      await db.setChapter(first, read: true);
      expect((await db.manga(id))!.resume!.restart, isTrue);
      await db.savePreferences(const MangaLibraryPreferences());
      expect((await db.manga(id))!.resume!.chapterId, last);
    });

    test('未收藏书显式分配分类与入架同事务，默认入架分类不会覆盖选择', () async {
      final id = await _seed(db, '星图', favorite: false);
      final other = await db.createCategory('默认入架');
      final chosen = await db.createCategory('短篇');
      await db.saveModuleSettings(MangaModuleSettings(defaultCategoryId: other));
      await expectLater(db.setFavorite({id}, true, categoryIds: {chosen, chosen + 1}), throwsStateError);
      expect((await db.manga(id))!.favorite, isFalse);
      expect((await db.manga(id))!.categoryIds, isEmpty);
      await db.setFavorite({id}, true, categoryIds: {chosen});
      expect((await db.library(categoryId: chosen)).single.id, id);
      expect((await db.manga(id))!.categoryIds, {chosen});
    });

    test('远端换组与清空分组同步更新章节、详情筛选和书架摘要，原样刷新不重复写组', () async {
      await db.saveRemoteServer(remote);
      Future<int> sync(List<String?> groups) => db.syncRemoteManga(
        remote.instanceId,
        const MangaRemoteMangaItem(id: 'groups', title: '分组样本'),
        [
          for (final (index, group) in groups.indexed)
            MangaRemoteChapterItem(id: 'c$index', name: '章$index', scanlator: group),
        ],
      );
      final id = await sync(['默认', '单行本', '番外', null]);
      Future<void> verify(List<String?> expected) async {
        final rows = await db.raw.rawQuery('''
          SELECT c.scanlator AS label, g.scanlator AS team FROM chapter c
          JOIN chapter_scanlator g ON g.chapter_id=c.id WHERE c.manga_id=? ORDER BY c.source_order''', [id]);
        expect(rows.map((row) => row['label']), expected);
        expect(rows.map((row) => row['team']), expected.map((name) => name ?? ''));
        expect((await db.manga(id))!.scanlators, {for (final name in expected) name ?? ''});
      }

      await verify(['默认', '单行本', '番外', null]);
      final first = (await db.chapters(id)).first;
      await db.setChapter(first.id, bookmark: true);
      await db.setExcludedScanlators(id, {'单行本', ''});
      expect((await db.chapters(id)).map((chapter) => chapter.name), ['章0', '章2']);
      // 恢复的多组显示字段不能在远端换组后盖住新组名。
      await db.raw.update('chapter', {'scanlators': '["默认"]'}, where: 'id=?', whereArgs: [first.id]);
      const changed = ['官方汉化', '单行本', null, '单行本'];
      expect(await sync(changed), id);
      await verify(changed);
      final visible = (await db.chapters(id)).single;
      expect((visible.id, visible.bookmark, visible.scanlatorLabel), (first.id, true, '官方汉化'));
      expect((await summary(id)).totalCount, 1);
      await db.raw.execute('''CREATE TEMP TRIGGER no_group_rewrite BEFORE INSERT ON chapter_scanlator
        BEGIN SELECT RAISE(ABORT,'unexpected scanlator write'); END''');
      await sync(changed);
      await verify(changed);
    });

    test('远端汉化组限长并拒绝非法文本，后续批次失败时同时回滚章节和筛选', () async {
      await db.saveRemoteServer(remote);
      final width = mangaChunks(List.generate(500, (i) => i)).first.length;
      Future<int> sync(String first, String last) => db.syncRemoteManga(
        remote.instanceId,
        const MangaRemoteMangaItem(id: 'groups', title: '分组样本'),
        [
          MangaRemoteChapterItem(id: 'first', name: '序章', scanlator: first),
          for (var i = 1; i < width; i++) MangaRemoteChapterItem(id: 'c$i', name: '章$i'),
          MangaRemoteChapterItem(id: 'last', name: '尾声', scanlator: last),
        ],
      );
      final longest = '组' * 120;
      final id = await sync('默认', longest);
      for (final invalid in ['组' * 121, ' ', '组\n名', 'https://example.org/?token=sample']) {
        await expectLater(sync('番外', invalid), throwsFormatException);
      }
      expect((await db.chapters(id)).first.data.scanlator, '默认');
      expect((await db.manga(id))!.scanlators, {'默认', '', longest});
      await sync('Basic 组', 'token=sample');
      expect((await db.manga(id))!.scanlators, {'Basic 组', '', 'token=sample'});
    });

    test('在线读不收藏，入架和跨批刷新保留已读、书签、笔记和分类', () async {
      await db.saveRemoteServer(remote);
      const item = MangaRemoteMangaItem(id: 'series', title: '远端漫画');
      final chapters = [
        for (var i = 0; i < 210; i++)
          MangaRemoteChapterItem(
            id: 'book$i',
            name: '章$i',
            number: i.toDouble(),
          ),
      ];
      Future<int> sync(bool favorite) => db.syncRemoteManga(
        remote.instanceId,
        item,
        chapters,
        favorite: favorite,
      );
      final id = await sync(false);
      expect(await db.library(), isEmpty);
      expect(await sync(true), id);
      expect(await db.recentUpdates(), isEmpty);
      expect(await db.library(downloadedOnly: true), isEmpty);
      expect((await db.librarySources()).single.sourceId, remote.sourceId);
      expect(await db.library(sourceId: MihonSourceId.local), isEmpty);
      expect((await db.library(sourceId: remote.sourceId)).single.id, id);
      final first = (await db.chapters(id)).first;
      await db.setChapter(first.id, read: true, bookmark: true);
      await db.setNotes(id, '自填笔记');
      final category = await db.createCategory('星空');
      await db.assignCategories({id}, add: {category});
      chapters[0] = const MangaRemoteChapterItem(
        id: 'book0',
        name: '序章',
        number: 0,
      );
      expect(await sync(false), id);
      final updated = (await summary(id)).lastUpdated;
      expect(await sync(false), id);
      final entry = await summary(id);
      expect(entry.lastUpdated, updated);
      expect(entry.totalCount, 210);
      expect(entry.unreadCount, 209);
      expect(entry.bookmarkCount, 1);
      expect(entry.categoryIds, {category});
      expect(entry.notes, '自填笔记');
      final row = await db.remoteChapter(first.id);
      expect(row.instanceId, remote.instanceId);
      expect(row.chapterName, '序章');
      expect(row.read && row.bookmark, isTrue);
      expect((await db.readerLocation(first.id)).chapterUrl, 'book0');
      expect((await db.remoteManga(id)).manga.id, item.id);
      await db.raw.execute('''
        INSERT INTO offline_chapter(chapter_id,manga_id,page_count,bytes,as_cbz,pinned,published_at)
        SELECT id,manga_id,1,100,1,0,'2026-01-01T00:00:00Z' FROM chapter''');
      final ids = await db.offlineChapterIds(id);
      expect(ids, hasLength(chapters.length));
      expect((await db.library(downloadedOnly: true)).single.offlineCount, chapters.length);
      const exclude = MangaLibraryPreferences(downloaded: MangaFilter.exclude);
      expect(await db.library(preferences: exclude), isEmpty);
      await db.deleteOfflineChapters(ids.skip(1));
      expect(await db.offlineChapterIds(id), {ids.first});
      expect((await db.library(preferences: exclude.copyWith(downloadedOnly: true))).single.offlineCount, 1);
      // 最后一批坏数据不能影响已入库的书章。
      chapters[0] = const MangaRemoteChapterItem(id: 'book0', name: '错误更新');
      chapters.add(
        const MangaRemoteChapterItem(id: 'https://invalid.example', name: '无效'),
      );
      await expectLater(sync(true), throwsFormatException);
      expect((await db.remoteChapter(first.id)).chapterName, '序章');
    });

    test('删除图源保留离线书，未下章节不可联网，也不能复用已移除的实例编号', () async {
      await db.saveRemoteServer(remote);
      final id = await db.syncRemoteManga(
        remote.instanceId,
        const MangaRemoteMangaItem(id: 's', title: '星海'),
        const [
          MangaRemoteChapterItem(id: 'a', name: '甲'),
          MangaRemoteChapterItem(id: 'b', name: '乙'),
        ],
      );
      final chapters = await db.chapters(id);
      final first = chapters.first.id;
      final now = DateTime.utc(2026);
      final task = MangaDownloadTask(
        chapterId: first,
        mangaId: id,
        instanceId: remote.instanceId,
        title: '星海',
        chapterName: '甲',
        updatedAt: now,
        status: MangaDownloadStatus.published,
      );
      final offline = MangaOfflineChapter(
        chapterId: first,
        mangaId: id,
        pageCount: 2,
        bytes: 1024,
        asCbz: true,
        publishedAt: now,
        pinned: true,
      );
      // 拒收可能泄密的原始错误文本。任务写入失败时离线索引也必须回滚。
      await expectLater(
        db.publishOfflineChapter(
          offline,
          task.copyWith(error: 'https://invalid.example'),
        ),
        throwsFormatException,
      );
      expect(await db.offlineChapterIds(id), isEmpty);
      await db.publishOfflineChapter(offline, task);
      await db.removeRemoteServer(remote.instanceId);
      expect(await db.remoteServers(), isEmpty);
      expect((await db.manga(id))!.remoteInstanceId, '');
      expect((await db.readerLocation(first)).instanceId, '');
      await expectLater(db.readerLocation(chapters.last.id), throwsStateError);
      await expectLater(db.saveRemoteServer(remote), throwsStateError);
      expect((await db.offlineChapter(first))!.pinned, isTrue);
      await db.deleteOfflineChapter(first);
      expect((await db.manga(id))!.remoteInstanceId, isNull);
      expect(await db.downloads(), isEmpty);
    });

    test('磁盘连接配置及系统分类在写端和 SQLite 层均受保护', () async {
      Future<Object?> pragma(String key) async =>
          (await db.raw.rawQuery('PRAGMA $key')).single.values.single;
      expect(await pragma('foreign_keys'), 1);
      expect(await pragma('journal_mode'), 'wal');
      expect(await pragma('synchronous'), 1);
      expect((await db.categories()).single.isDefault, isTrue);
      await expectLater(() => db.deleteCategory(0), throwsArgumentError);
      await expectLater(() => db.renameCategory(0, '临时'), throwsArgumentError);
      await expectLater(() => db.moveCategory(0, 1), throwsArgumentError);
      final id = await db.createCategory('科幻');
      for (final sql in [
        'DELETE FROM category WHERE id=0',
        "UPDATE category SET name='新默认' WHERE id=0",
        "INSERT OR REPLACE INTO category(id, name, sort_order) VALUES (0, '替换', 0)",
        "UPDATE OR REPLACE category SET name=(SELECT name FROM category WHERE id=0) WHERE id=$id",
      ]) {
        await expectLater(
          db.raw.execute(sql),
          throwsA(isA<DatabaseException>()),
        );
      }
      expect((await db.categories()).map((c) => c.id), [0, id]);
      final normal = await db.createCategory('默认');
      expect(normal, isPositive);
      await db.deleteCategory(normal);
      expect((await db.categories()).first.isDefault, isTrue);
    });

    test('整组分类按旧顺序和名称核对，拒绝并发重排、最大编号复用和无效目标', () async {
      final a = await db.createCategory('短篇');
      final b = await db.createCategory('长篇');
      final c = await db.createCategory('合集');
      Future<List<({int id, String name})>> snapshot() async => [
        for (final item in await db.categories()) if (!item.isDefault) (id: item.id, name: item.name),
      ];
      final initial = await snapshot();
      await db.reorderCategories(initial, [b, a, c]);
      final reordered = await snapshot();
      expect((await db.categories()).map((item) => (item.id, item.order)), [(0, 0), (b, 1), (a, 2), (c, 3)]);
      Future<void> reject(List<({int id, String name})> expected, List<int> target) async {
        final before = await db.raw.query('category', orderBy: 'id');
        await expectLater(db.reorderCategories(expected, target), throwsStateError);
        expect(await db.raw.query('category', orderBy: 'id'), before);
      }
      await reject(initial, [c, a, b]);
      await db.deleteCategory(c);
      expect(await db.createCategory('新合集'), c);
      await reject(reordered, [c, a, b]);
      final current = await snapshot();
      await reject(current.sublist(1), [a, c]);
      for (final ids in [
        [c, a, 0],
        [c, a, -1],
        [c, a, a],
        [c, a],
        [c, a, b, b],
        [c, a, b, 0],
        [c, a, c + 1],
      ]) {
        await reject(current, ids);
      }

      // 命中目标但未实际写入时也要检查更新行数，并撤销此前所有行。
      await db.raw.execute('''CREATE TEMP TRIGGER skip_category BEFORE UPDATE OF sort_order ON category
        WHEN OLD.id=$a BEGIN SELECT RAISE(IGNORE); END''');
      await reject(current, [c, b, a]);
    });

    test('收藏查重原样比较书名，排除自身与未收藏项后再取一本', () async {
      final self = await _seed(db, '星图 A');
      final lower = await _seed(db, '星图 a');
      final spaced = await _seed(db, ' 星图 A ');
      final other = await _seed(db, '同名的另一来源', favorite: false);
      await db.raw.update('manga', {'source_id': '42', 'title': '星图 A'}, where: 'id=?', whereArgs: [other]);
      Future<int?> exact(String title) => db.findExactFavoriteByTitle(title, excludeMangaId: self);
      expect(await exact('星图 A'), isNull);
      expect(await exact('星图 a'), lower);
      expect(await exact(' 星图 A '), spaced);
      expect(await exact('星图 A '), isNull);
      expect(await exact(' 星图 A'), isNull);
      expect(await exact('星圖 Ａ'), isNull);
      await db.setFavorite({other}, true);
      expect(await exact('星图 A'), other);
      expect(await db.findExactFavoriteByTitle('星图 A', excludeMangaId: other), self);
      expect(await db.findLibraryManga('  星图 a '), self);
    });

    test('分类调序、混选增减、删除回默认，未指定关联不变', () async {
      final a = await _seed(db, '甲');
      final b = await _seed(db, '乙');
      final x = await db.createCategory('短篇');
      final y = await db.createCategory('长篇');
      await db.renameCategory(x, '选集');
      await db.moveCategory(y, -1);
      expect((await db.categories()).skip(1).map((c) => c.name), ['长篇', '选集']);
      await db.moveCategory(y, 1);
      expect((await db.categories()).map((c) => c.id), [0, x, y]);
      await db.assignCategories({a}, add: {x});
      await db.assignCategories({a, b}, add: {y});
      final overview = await db.overview();
      expect(overview.totalCount, 2);
      expect(overview.categoryCounts, {0: 0, x: 1, y: 2});
      expect(await db.library(categoryId: 0), isEmpty);
      expect((await summary(a)).categoryIds, {x, y});
      expect((await db.manga(b))!.categoryIds, {y});
      await db.assignCategories({a, b}, remove: {x});
      expect((await summary(a)).categoryIds, {y});
      expect(await db.library(categoryId: y), hasLength(2));
      await db.deleteCategory(y);
      expect((await db.overview()).categoryCounts, {0: 2, x: 0});
      expect(await db.library(categoryId: 0), hasLength(2));
      expect(await db.raw.query('manga_category'), isEmpty);
    });

    test('无组哨兵、联合组与全排除同步影响章节、聚合及最后阅读', () async {
      final id = await _seed(db, '三话', readAt: 200);
      final last = (await db.chapters(id))
          .singleWhere((c) => c.chapterNumber == 3);
      await db.setChapter(last.id, read: true, bookmark: true);
      Future<void> verify(int visible, int marked) async {
        final entry = await summary(id);
        expect(
          (
            entry.totalCount,
            entry.readCount,
            entry.unreadCount,
            entry.bookmarkCount,
          ),
          (visible, marked, visible - marked, marked),
        );
        expect(
          (entry.latestUpload, entry.chapterFetchedAt, entry.lastRead),
          (visible * 100, visible * 10, 199 + visible),
        );
        expect(await db.chapters(id), hasLength(visible));
      }

      await verify(3, 1);
      await db.setExcludedScanlators(id, {'甲'});
      await verify(2, 0);
      await db.setExcludedScanlators(id, {'甲', '乙'});
      await verify(1, 0);
      expect((await db.chapters(id)).single.chapterNumber, 1);
      final book = (await db.manga(id))!;
      expect((book.recentChapterName, book.recentChapterNumber), ('第1话', 1.0));
      expect((book.totalCount, book.unreadCount), (1, 1));
      expect(book.scanlators, {'', '甲', '乙'});
      expect(book.excludedScanlators, unorderedEquals(['甲', '乙']));
      expect((await db.history()).single.chapterId, last.id);
      await db.setExcludedScanlators(id, {'甲', '乙', ''});
      final hidden = await summary(id);
      expect((hidden.totalCount, hidden.lastRead), (0, 0));
      await db.markAllRead({id}, false);
      await db.setExcludedScanlators(id, {});
      await verify(3, 1);
    });

    test('章节多选每批按书重算一次，失败只回滚本批，重试仅处理剩余章节及锚点', () async {
      final a = await _seed(db, '甲');
      final b = await _seed(db, '乙');
      await _seed(db, '丙');
      final width = mangaChunks(List.generate(500, (i) => i)).first.length;
      final batch = db.raw.batch();
      for (var i = 0; i < width; i++) {
        batch.insert('chapter', {'manga_id': a, 'name': '新章$i', 'remote_url': 'new/$i'});
      }
      await batch.commit(noResult: true);
      final chapters = await db.raw.rawQuery('SELECT id FROM chapter WHERE manga_id IN (?,?) ORDER BY manga_id,id', [a, b]);
      final ids = {for (final row in chapters) row['id'] as int};
      await db.raw.execute('UPDATE chapter SET is_read=1,last_page_read=2 WHERE manga_id IN (?,?)', [a, b]);
      await db.raw.execute('''INSERT INTO chapter_anchor(chapter_id,page_index,x,y,revision,sequence)
        SELECT id,2,0,0,'r',1 FROM chapter WHERE manga_id IN (?,?)''', [a, b]);
      await MangaDatabase.recomputeAll(db.raw, [a, b]);
      await db.raw.execute('CREATE TEMP TABLE writes(id INTEGER)');
      await db.raw.execute('''CREATE TEMP TRIGGER count_summary AFTER INSERT ON manga_library_summary
        BEGIN INSERT INTO writes VALUES(NEW.manga_id); END''');
      await db.raw.execute('''CREATE TEMP TRIGGER fail_summary BEFORE INSERT ON manga_library_summary
        WHEN NEW.manga_id=$b BEGIN SELECT RAISE(ABORT,'summary guard'); END''');
      final applied = <int>[];
      Future<void> mark() => db.setChapters(ids.difference(applied.toSet()), read: false, bookmark: true, onApplied: applied.addAll);
      await expectLater(mark(), throwsA(isA<DatabaseException>()));
      expect(applied, ids.take(width));
      expect((await db.raw.query('writes')).map((r) => r['id']), [a]);
      expect((await summary(a)).bookmarkCount, width);
      expect((await summary(b)).readCount, 3);
      expect((await db.raw.query('chapter_anchor')).length, ids.length - width);
      await db.raw.execute('DROP TRIGGER fail_summary');
      await mark();
      expect(applied, ids.toList());
      expect((await db.raw.query('writes')).map((r) => r['id']), unorderedEquals([a, a, b]));
      expect(await db.raw.query('chapter_anchor'), isEmpty);
      expect((await summary(a)).readCount, 0);
      expect((await summary(b)).bookmarkCount, 3);
      expect((await db.chapters(b)).every((c) => c.data.lastPageRead == 0), isTrue);
    });

    test('单章和整书标记仅更新目标摘要，摘要写失败同步回滚章节', () async {
      final a = await _seed(db, '甲');
      final b = await _seed(db, '乙');
      // 同时拦截 update 和 replace，避免误把全库重算当成按书更新。
      Future<void> block(int id) async {
        for (final op in ['UPDATE', 'INSERT']) {
          await db.raw.execute('''CREATE TEMP TRIGGER guard_${id}_$op BEFORE $op
            ON manga_library_summary WHEN NEW.manga_id=$id
            BEGIN SELECT RAISE(ABORT,'summary guard'); END''');
        }
      }

      await block(b);
      final chapter = (await db.chapters(a))
          .singleWhere((c) => c.chapterNumber == 2);
      await db.setChapter(chapter.id, bookmark: true);
      await db.markPreviousRead(chapter.id);
      expect(
        (await db.chapters(a)).where((c) => c.read).single.chapterNumber,
        1,
      );
      expect((await summary(a)).readCount, 1);
      await db.markAllRead({a}, true);
      expect((await summary(a)).unreadCount, 0);
      await db.markAllRead({a}, false);
      expect((await summary(a)).readCount, 0);
      expect((await summary(a)).bookmarkCount, 1);
      await block(a);
      await expectLater(
        db.setChapter(chapter.id, read: true),
        throwsA(isA<DatabaseException>()),
      );
      expect((await db.chapters(a)).where((c) => c.read), isEmpty);
      expect((await summary(a)).readCount, 0);
    });

    test('Mihon 仅图源方向反转，详情排序和阅读器前后章一致', () async {
      final id = await _seed(db, '目录');
      for (final (flags, sort, descending, numbers) in [
        (0x000, MangaChapterSort.sourceOrder, false, [3, 2, 1]),
        (0x001, MangaChapterSort.sourceOrder, true, [1, 2, 3]),
        (0x100, MangaChapterSort.number, true, [3, 2, 1]),
        (0x101, MangaChapterSort.number, false, [1, 2, 3]),
        (0x200, MangaChapterSort.uploadDate, true, [3, 2, 1]),
        (0x201, MangaChapterSort.uploadDate, false, [1, 2, 3]),
      ]) {
        await db.saveMangaChapterFilter(id, MangaChapterFilter(sort: sort, descending: descending));
        final book = (await db.manga(id))!;
        expect(book.data.chapterFlags, flags);
        final filter = book.savedChapterFilter!;
        expect((filter.sort, filter.descending), (sort, descending));
        // 标准包中的零值无法区分未设置，给它加上未读位再核对图源默认方向。
        final imported = MangaChapterFilterCodec.fromMihon(flags | 0x002)!;
        expect((imported.sort, imported.descending, imported.unread), (sort, descending, MangaFilter.include));
        final rows = await db.chapters(id, filter: filter);
        expect(rows.map((chapter) => chapter.chapterNumber), numbers);
        final session = await db.openChapter(
          rows[1].id,
          pages: const [MangaReaderPageDescriptor(pageIndex: 0)],
          revision: 'r',
          filter: filter,
        );
        expect((session.previous!.id, session.next!.id), (rows.first.id, rows.last.id));
      }
    });

    test('获取时间不占字母排序位，保存及复位均保留下载、显示、缩略图和未知位', () async {
      const retained = -0x80000000 | 0x300000 | 0x800 | 0x008;
      for (final flags in [null, 0, retained, 0x010, 0x300]) {
        expect(MangaChapterFilterCodec.fromMihon(flags), isNull);
      }
      final alphabetic = MangaChapterFilterCodec.fromMihon(retained | 0x344)!;
      expect((alphabetic.sort, alphabetic.descending), (MangaChapterSort.number, false));
      expect((alphabetic.unread, alphabetic.bookmarked), (MangaFilter.exclude, MangaFilter.exclude));
      final id = await _seed(db, '乙');
      await db.raw.update('manga', {'chapter_flags': retained | 0x345}, where: 'id=?', whereArgs: [id]);
      const byFetch = MangaChapterFilter(
        sort: MangaChapterSort.fetchDate, unread: MangaFilter.include, bookmarked: MangaFilter.include,
      );
      await db.saveMangaChapterFilter(id, byFetch);
      final saved = (await db.manga(id))!;
      expect(saved.data.chapterFlags, retained | 0x323);
      expect(saved.savedChapterFilter!.sort, MangaChapterSort.fetchDate);
      expect(saved.savedChapterFilter!.descending, isFalse);
      await db.saveMangaChapterFilter(id, const MangaChapterFilter(
        sort: MangaChapterSort.number, unread: MangaFilter.exclude, bookmarked: MangaFilter.exclude,
      ));
      expect((await db.manga(id))!.data.chapterFlags, retained | 0x145);
      await db.saveMangaChapterFilter(id, null);
      final reset = (await db.manga(id))!;
      expect(reset.data.chapterFlags, retained);
      expect(reset.chapterFilterOverride, isNull);
      await db.saveMangaChapterFilter(id, null);
      await expectLater(db.saveMangaChapterFilter(id + 1, null), throwsStateError);
      expect((await db.raw.query('manga_chapter_filter_reset')).single['manga_id'], id);
      await db.saveMangaChapterFilter(id, const MangaChapterFilter());
      final explicit = (await db.manga(id))!;
      expect(explicit.data.chapterFlags, retained);
      expect(explicit.chapterFilterOverride, 0);
      expect(explicit.savedChapterFilter!.sort, MangaChapterSort.sourceOrder);
      expect(await db.raw.query('manga_chapter_filter_reset'), isEmpty);
    });

    test('单书排序写入不重算摘要，联合排除汉化组时摘要、续读和偏好一起提交或回滚', () async {
      final id = await _seed(db, '筛选', readAt: 100);
      const selected = MangaChapterFilter(sort: MangaChapterSort.number, bookmarked: MangaFilter.include);
      await db.saveMangaChapterFilter(id, selected, excludedScanlators: {'甲'});
      final saved = (await db.manga(id))!;
      expect((saved.totalCount, saved.unreadCount, saved.resume!.chapterNumber), (2, 2, 2));
      expect(saved.excludedScanlators, ['甲']);
      expect(saved.savedChapterFilter!.bookmarked, MangaFilter.include);
      expect((await summary(id)).lastRead, 101);
      for (final op in ['INSERT', 'UPDATE']) {
        await db.raw.execute('''CREATE TEMP TRIGGER guard_$op BEFORE $op ON manga_library_summary
          BEGIN SELECT RAISE(ABORT,'summary guard'); END''');
      }
      await db.saveMangaChapterFilter(id, const MangaChapterFilter(sort: MangaChapterSort.uploadDate));
      final before = (await db.manga(id))!;
      expect(before.excludedScanlators, ['甲']);
      expect(before.data.chapterFlags, 0x201);
      await expectLater(db.saveMangaChapterFilter(id, null, excludedScanlators: {}), throwsA(isA<DatabaseException>()));
      final after = (await db.manga(id))!;
      expect(after.chapterFilterOverride, before.chapterFilterOverride);
      expect(after.data.chapterFlags, before.data.chapterFlags);
      expect(await db.raw.query('manga_chapter_filter_reset'), isEmpty);
      expect(after.excludedScanlators, ['甲']);
      expect(after.resume!.chapterNumber, 2);
      expect((await summary(id)).totalCount, 2);
    });

    test('迁源预览读取本机覆盖，交换位不变时改排序仍会使旧修订失效', () async {
      final from = await _seed(db, '原版');
      final to = await _seed(db, '本地');
      await db.raw.update('manga', {'source_id': '42'}, where: 'id=?', whereArgs: [from]);
      final initial = await db.migrationPair(from, to, null);
      await db.saveMangaChapterFilter(from, const MangaChapterFilter(sort: MangaChapterSort.fetchDate));
      final pair = await db.migrationPair(from, to, null);
      expect(pair.original.book.savedChapterFilter!.sort, MangaChapterSort.fetchDate);
      expect(pair.target!.book.savedChapterFilter, isNull);
      expect(pair.original.book.data.chapterFlags, initial.original.book.data.chapterFlags);
      expect(pair.revision, isNot(initial.revision));
    });

    test('章节按源顺序和话号独立分页，未读和书签可交叉筛选', () async {
      final id = await _seed(db, '短篇');
      final middle = (await db.chapters(id, limit: 1, offset: 1)).single;
      expect(middle.chapterNumber, 2);
      await db.setChapter(middle.id, read: true, bookmark: true);
      Future<List<double>> numbers(MangaChapterFilter filter) async =>
          (await db.chapters(
            id,
            filter: filter,
          )).map((c) => c.chapterNumber).toList();
      expect(await numbers(const MangaChapterFilter()), [3, 2, 1]);
      expect(
        await numbers(const MangaChapterFilter(sort: MangaChapterSort.number)),
        [1, 2, 3],
      );
      expect(
        await numbers(
          const MangaChapterFilter(
            sort: MangaChapterSort.uploadDate,
            descending: true,
            bookmarked: MangaFilter.exclude,
          ),
        ),
        [3, 1],
      );
      expect(
        await numbers(
          const MangaChapterFilter(
            sort: MangaChapterSort.fetchDate,
            unread: MangaFilter.include,
            bookmarked: MangaFilter.include,
          ),
        ),
        isEmpty,
      );
      expect(
        await numbers(const MangaChapterFilter(unread: MangaFilter.exclude)),
        [2],
      );
    });

    test('历史在分页前按折叠书名、原字形和折叠后的章名搜索，投影最新章和收藏状态', () async {
      final first = await _seed(db, '雲上', readAt: 100, favorite: false);
      final second = await _seed(db, '云下', readAt: 200);
      await db.raw.update('chapter', {'name': '第６８話 Extra', 'is_read': 1},
          where: 'manga_id=? AND chapter_number=3', whereArgs: [first]);
      await db.raw.update('chapter', {'name': '第68话 EXTRA'},
          where: 'manga_id=? AND chapter_number=3', whereArgs: [second]);
      final records = await db.history(query: ' 第６８話 ');
      expect(records.map((r) => (r.mangaId, r.read, r.favorite)), [(second, false, true), (first, true, false)]);
      expect((await db.history(query: 'EXTRA', offset: 1, limit: 1)).single.mangaId, first);
      await db.raw.update('chapter', {'name': 'ＥＸＴＲＡ'},
          where: 'manga_id=? AND chapter_number=3', whereArgs: [first]);
      expect((await db.history(query: ' ＥＸＴＲＡ ')).map((r) => r.mangaId), [second, first]);
      expect((await db.history(query: '云上')).single.mangaId, first);
      expect(await db.history(query: '第2话'), isEmpty);
    });

    for (final local in [true, false]) {
      test('历史离线可读性与续读一致，${local ? '本地' : '远端'}整书仅剩较早的已读章，排除隐藏章和受限章', () async {
        final id = await _seed(db, '星图', readAt: 100);
        await db.savePreferences(const MangaLibraryPreferences(downloadedOnly: true));
        if (!local) await db.raw.update('manga', {'source_id': '42'});
        Future<void> check(bool available) async {
          final recent = (await db.history()).single;
          expect(recent.chapterName, '第3话');
          expect(recent.offlineReadable, available);
          final book = (await db.manga(id))!;
          expect(book.resume != null, recent.offlineReadable);
          if (available) expect((book.resume!.chapterName, book.resume!.restart), ('第2话', true));
        }
        await check(false);
        await db.raw.update('chapter', {'page_count': 0, 'is_read': 1, 'content_access': 1}, where: 'chapter_number=2');
        if (!local) {
          await check(false);
          await db.raw.execute('''
            INSERT INTO offline_chapter(chapter_id,manga_id,page_count,bytes,as_cbz,pinned,published_at)
            SELECT id,manga_id,2,100,1,0,'2026-01-01T00:00:00Z' FROM chapter WHERE chapter_number=2''');
        }
        await db.setExcludedScanlators(id, {'甲'});
        await check(true);
        await db.setExcludedScanlators(id, {'甲', '乙'});
        await check(false);
        await db.setExcludedScanlators(id, {});
        await db.raw.update('chapter', {'content_access': 2}, where: 'chapter_number=2');
        await check(false);
      });
    }

    test('整书批量移除跨片失败全部回滚，成功只重置所选书的历史时刻与摘要', () async {
      final first = await _seed(db, '星图', readAt: 200);
      final other = await _seed(db, '保留', readAt: 100);
      final last = await _seed(db, '星海', readAt: 300);
      final batch = db.raw.batch();
      final padding = {for (var i = 1; i <= 199; i++) i + 100};
      for (final id in padding) {
        batch.insert('manga', {'id': id, 'source_id': '0', 'remote_url': 'book$id', 'favorite': 0});
      }
      batch.insert('manga_reading_daily', {
        'day': '2026-12-29', 'duration_ms': 18000, 'pages_read': 9, 'chapters_completed': 0, 'sessions': 3,
      });
      await batch.commit(noResult: true);
      final daily = await db.raw.query('manga_reading_daily');
      await expectLater(db.resetHistoryBooks({first, ...padding, -1}), throwsStateError);
      expect((await db.history()).map((r) => r.mangaId), [last, first, other]);
      expect((await summary(first)).lastRead, 202);
      await db.resetHistoryBooks({first, ...padding, last});
      expect((await db.history()).single.mangaId, other);
      expect((await summary(first)).lastRead, 0);
      expect((await summary(last)).lastRead, 0);
      expect((await summary(other)).lastRead, 102);
      final rows = await db.raw.rawQuery('SELECT COUNT(*) AS n,SUM(read_duration) AS total FROM history WHERE read_at=0');
      expect(rows.single, {'n': 6, 'total': 12000});
      expect(await db.raw.query('manga_reading_daily'), daily);
    });

    test('历史按书取最近章，单章与整书重置保留时长，清空时删除', () async {
      final a = await _seed(db, 'Alpha', readAt: 300);
      final b = await _seed(db, 'Beta', readAt: 100);
      final mostRecent = (await db.history(limit: 1)).single;
      expect(mostRecent.readAt, 302);
      expect(mostRecent.readDuration, 3000);
      expect((await db.history(offset: 1, limit: 1)).single.readAt, 102);
      expect((await db.history(query: 'beta')).single.mangaId, b);
      await db.resetHistory(chapterId: mostRecent.chapterId);
      expect((await summary(a)).lastRead, 301);
      expect((await db.history(query: 'Alpha')).single.readAt, 301);
      await db.resetHistory(mangaId: a);
      expect((await summary(a)).lastRead, 0);
      expect((await db.history()).single.mangaId, b);
      expect(
        (await db.raw.rawQuery('SELECT SUM(read_duration) FROM history'))
            .single
            .values
            .single,
        12000,
      );
      await db.clearHistory();
      expect(await db.raw.query('history'), isEmpty);
      expect((await summary(b)).lastRead, 0);
    });

    test('超长笔记和分类名拒绝写入，不丢失已有数据', () async {
      final id = await _seed(db, '边界');
      await db.setNotes(id, '已有笔记');
      await expectLater(db.setNotes(id, '测' * 100000), throwsFormatException);
      expect((await db.manga(id))!.notes, '已有笔记');
      final category = await db.createCategory('测' * 341);
      await expectLater(
        db.renameCategory(category, '测' * 342),
        throwsFormatException,
      );
      expect((await db.categories()).last.name, '测' * 341);
    });

    test('书架筛选和搜索在分页前执行，收藏状态与笔记独立', () async {
      final a = await _seed(db, 'Alpha');
      final b = await _seed(db, 'Beta', completed: true);
      final c = await _seed(db, 'Gamma', completed: true, favorite: false);
      expect((await db.library()).map((e) => e.id), [a, b]);
      await db.setNotes(b, '本周必读');
      await db.setFavorite({c}, true);
      await db.markAllRead({b, c}, true);
      await db.setChapter((await db.chapters(b)).first.id, bookmark: true);
      const options = MangaLibraryPreferences(
        started: MangaFilter.include,
        completed: MangaFilter.include,
        unread: MangaFilter.exclude,
      );
      expect(
        (await db.library(preferences: options, limit: 1, offset: 1)).single.id,
        c,
      );
      expect(
        (await db.library(
          preferences: options.copyWith(bookmarked: MangaFilter.include),
        )).single.id,
        b,
      );
      expect(
        (await db.library(query: 'author:sample AND notes:必读 AND read:>=2'))
            .single
            .id,
        b,
      );
      expect(await db.library(query: "x' OR 1=1 --"), isEmpty);
      await db.setFavorite({a, b}, false);
      expect((await db.library()).single.id, c);
      expect((await db.library(favorite: false)).map((m) => m.id), [a, b]);
      expect(
        (await db.library(favorite: false, query: 'notes:必读')).single.id,
        b,
      );
      final removed = (await db.manga(b))!;
      expect(removed.favorite, isFalse);
      expect(removed.notes, '本周必读');
      await db.setFavorite({b}, true);
      expect((await summary(b)).readCount, 3);
    });

    test('书架仅查摘要，条件与领域求值一致，64 位编号保真', () async {
      final local = await _seed(db, '本地故事');
      const source = MihonSourceId(9007199254740993);
      await db.raw.insert('source', {'id': source.decimal, 'name': '样本源'});
      final remote = await db.raw.insert(
        'manga',
        mangaRow(
          BackupManga(
            source: source,
            url: '本地故事',
            title: 'Mystery',
            altTitles: ['夜的故事'],
            genre: ['推理'],
            artist: 'A B',
            notes: '100%_New',
          ),
        ),
      );
      for (final (service, score) in [
        (1, 8.0),
        (2, 90.0),
        (3, 16.0),
        (5, 0.0),
        (11, 90.0),
      ]) {
        await db.raw.insert('manga_track', {
          'manga_id': remote,
          ...trackRow(
            BackupTracking(
              syncId: service,
              score: score,
              mediaId: source.value + service,
              libraryId: source.value,
            ),
          ),
        });
      }
      await MangaDatabase.recompute(db.raw, remote);
      final book = (await db.manga(remote))!;
      expect(book.data.source, source);
      expect(book.tracks.last.data.libraryId, source.value);
      expect(book.tracks.last.data.mediaId, source.value + 11);
      // 临时同名视图拒绝任何误读明细的查询，避免把执行耗时作为断言。
      for (final table in ['chapter', 'history', 'manga_track']) {
        await db.raw.execute(
          'CREATE TEMP VIEW $table AS SELECT * FROM unavailable',
        );
      }
      final all = await db.library();
      expect(all.map((book) => book.id), unorderedEquals([local, remote]));
      expect(all.singleWhere((book) => book.id == remote).trackerMean, 8.5);
      for (final expression in [
        'source:local AND tag:科幻',
        'title:夜的故事 OR author:Sample',
        'artist:"A B" -genre:科幻',
        'notes:%_new',
        'status:连载 AND unread:>0',
        'score:>=8.5 AND chapters:=0',
        '样本源 -source:0',
      ]) {
        final expected = all.where(MangaQuery.parse(expression).matches);
        expect(expected, isNotEmpty, reason: expression);
        final actual = await db.library(query: expression);
        expect(
          actual.map((m) => m.id),
          expected.map((m) => m.id),
          reason: expression,
        );
      }
    });

    test('库中的封面路径不得越界，书架、详情与历史都拒绝链接', () async {
      final id = await _seed(db, '封面样本', readAt: 5);
      final sibling = await File(path.join(root.path, 'other'))
          .writeAsString('sample');
      final covers = await Directory(path.join(root.path, 'covers')).create();
      final name = '${'a' * 64}.png';
      await Link(path.join(covers.path, name)).create(sibling.path);
      for (final value in [sibling.path, 'covers/../other', 'covers/$name']) {
        await db.raw.update('manga', {'custom_cover_path': value});
        expect((await summary(id)).coverPath, isNull);
        expect((await db.manga(id))!.coverPath, isNull);
        expect((await db.history()).single.coverPath, isNull);
      }
    });

    test('多选超出旧版参数上限分批写，后批缺书整次回滚', () async {
      const count = 1001;
      await db.raw.execute(
        '''
        WITH RECURSIVE books(id) AS (VALUES(1) UNION ALL
          SELECT id+1 FROM books WHERE id<$count)
        INSERT INTO manga(id, source_id, remote_url) SELECT id,'0',id FROM books''',
      );
      final ids = {for (var i = 1; i <= count; i++) i};
      final category = await db.createCategory('批量');
      await expectLater(
        db.assignCategories({...ids, count + 1}, add: {category}),
        throwsStateError,
      );
      expect(await db.raw.query('manga_category'), isEmpty);
      await db.assignCategories(ids, add: {category});
      final result = await db.raw.rawQuery(
        'SELECT COUNT(*) FROM manga_category',
      );
      expect(result.single.values.single, count);
    });

    test('各排序按稳定次序分页，固定随机种子跨页不重复', () async {
      final a = await _seed(db, 'Alpha', dateAdded: 30, readAt: 100);
      final b = await _seed(db, 'Beta', dateAdded: 10, readAt: 300);
      final c = await _seed(db, 'Gamma', dateAdded: 20, readAt: 200);
      for (final sort in MangaSort.values) {
        final prefs = MangaLibraryPreferences(
          sort: sort,
          descending: true,
          randomSeed: 37,
        );
        final all = (await db.library(preferences: prefs)).map((e) => e.id);
        expect(all, unorderedEquals([a, b, c]), reason: sort.name);
        expect(
          (await db.library(preferences: prefs, limit: 2)).map((e) => e.id),
          all.take(2),
        );
        expect(
          (await db.library(preferences: prefs, limit: 2, offset: 2)).single.id,
          all.last,
        );
        if (sort == MangaSort.lastRead) expect(all, [b, c, a]);
        if (sort == MangaSort.dateAdded) expect(all, [a, c, b]);
      }
    });

    test('偏好关闭重开保留，反复保存只保留一份', () async {
      const prefs = MangaLibraryPreferences(
        view: MangaViewMode.coverOnly,
        sort: MangaSort.random,
        randomSeed: 194,
        descending: true,
        unread: MangaFilter.include,
        started: MangaFilter.exclude,
        completed: MangaFilter.exclude,
        bookmarked: MangaFilter.include,
      );
      await db.savePreferences(const MangaLibraryPreferences());
      await db.savePreferences(prefs);
      await db.checkpoint();
      await db.close();
      await db.open();
      final actual = await db.preferences();
      expect(
        (actual.view, actual.sort, actual.descending, actual.randomSeed),
        (prefs.view, prefs.sort, true, 194),
      );
      expect(
        (actual.unread, actual.started, actual.completed, actual.bookmarked),
        (prefs.unread, prefs.started, prefs.completed, prefs.bookmarked),
      );
      expect(await db.raw.query('manga_pref'), hasLength(1));
      await db.raw.update('manga_pref', {
        'view_mode': 'future_view',
        'sorting': 'future_sort',
        'unread': 'future_state',
      });
      final restored = await db.preferences();
      const defaults = MangaLibraryPreferences();
      expect(restored.view, defaults.view);
      expect(restored.sort, defaults.sort);
      expect(restored.unread, defaults.unread);
      expect(restored.started, prefs.started);
      expect(restored.randomSeed, prefs.randomSeed);
    });
  });
}
