import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:superxd/domain/campus_crypto.dart';
import 'package:superxd/domain/manga_challenge.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_settings_models.dart';
import 'package:superxd/domain/manga_sidecar_models.dart';
import 'package:superxd/gateway/manga/manga_gateway_workspace.dart';
import 'package:superxd/local/manga_database.dart';
import 'package:superxd/local/manga_offline_store.dart';
import 'package:superxd/local/manga_remote_vault.dart';
import 'package:superxd/local/manga_source_vault.dart';
import 'package:superxd/local/manga_sync_vault.dart';
import 'package:superxd/local/manga_workspace.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';

import 'toolbox_test_support.dart';

const _settings = MangaModuleSettings(
  portraitColumns: 6,
  landscapeColumns: 7,
  showUnreadBadge: false,
  showDownloadedBadge: false,
  showLocalBadge: false,
  showLanguageBadge: true,
  showContinueButton: true,
  showCategoryTabs: false,
  showLibraryCount: false,
  defaultCategoryId: 8,
  downloadConcurrency: 4,
  downloadRetries: 0,
  downloadWifiOnly: true,
  pageCacheLimitMb: 512,
  deleteReadDelayHours: 24,
  autoDownloadExcludedCategories: {8, 0},
  defaultSourceLanguages: {'zh', 'ja'},
  globalSearchConcurrency: 1,
  autoSwitchFastestRoute: true,
  coverRelayEnabled: true,
  coverRelayConsentGiven: true,
  secureScreenMode: MangaSecureScreenMode.always,
  lockTimeoutMinutes: 30,
);

void main() {
  test('全局设置往返保留各项，分类的每次询问与默认分类可互换', () {
    final restored = MangaModuleSettings.fromJson(jsonDecode(jsonEncode(_settings.toJson())));
    expect(restored.copyWith().toJson(), _settings.toJson());
    expect((restored.portraitColumns, restored.landscapeColumns), (6, 7));
    expect((restored.showUnreadBadge, restored.showDownloadedBadge, restored.showLocalBadge), (false, false, false));
    expect((restored.showLanguageBadge, restored.showContinueButton), (true, true));
    expect((restored.showCategoryTabs, restored.showLibraryCount, restored.defaultCategoryId), (false, false, 8));
    expect((restored.downloadConcurrency, restored.downloadRetries, restored.downloadWifiOnly), (4, 0, true));
    expect(restored.pageCacheLimitBytes, 512 << 20);
    expect((restored.deleteReadDelayHours, restored.globalSearchConcurrency, restored.lockTimeoutMinutes), (24, 1, 30));
    expect(restored.autoDownloadExcludedCategories, {0, 8});
    expect(restored.defaultSourceLanguages, {'ja', 'zh'});
    expect(restored.autoSwitchFastestRoute, isTrue);
    expect(restored.copyWith(autoSwitchFastestRoute: false).autoSwitchFastestRoute, isFalse);
    expect(restored.secureScreenMode, MangaSecureScreenMode.always);
    final standard = restored.copyWith(defaultCategoryId: 0);
    expect(MangaModuleSettings.fromJson(standard.toJson()).defaultCategoryId, 0);
    final ask = standard.copyWith(defaultCategoryId: null);
    expect(MangaModuleSettings.fromJson(ask.toJson()).defaultCategoryId, isNull);
  });

  test('漫画中继默认关闭，仅本机明确同意后读取开关，关闭保留同意', () {
    const defaults = MangaModuleSettings();
    expect((defaults.coverRelayEnabled, defaults.coverRelayConsentGiven), (false, false));
    for (final badConsent in [null, 'true', 1, false]) {
      expect(MangaModuleSettings.fromJson({
        'coverRelayEnabled': true, 'coverRelayConsentGiven': badConsent,
      }), defaults);
    }
    final restored = MangaModuleSettings.fromJson(jsonDecode(jsonEncode(_settings.toJson())));
    expect(restored, _settings);
    expect(restored.hashCode, _settings.hashCode);
    final off = restored.copyWith(coverRelayEnabled: false);
    expect(off, isNot(restored));
    expect(off.coverRelayConsentGiven, isTrue);
    expect(MangaModuleSettings.fromJson(off.toJson()), off);
    expect(off.copyWith(coverRelayConsentGiven: false), isNot(off));
  });

  test('章节下载和全局搜源并发数均可保存一到八路', () {
    for (var n = 1; n <= 8; n++) {
      final saved = _settings.copyWith(downloadConcurrency: n, globalSearchConcurrency: n);
      final restored = MangaModuleSettings.fromJson(saved.toJson());
      expect((restored.downloadConcurrency, restored.globalSearchConcurrency), (n, n));
    }
  });

  test('旧版、未知和越界设置按字段回退，不覆盖其余有效设置', () {
    const defaults = MangaModuleSettings();
    expect(defaults.autoSwitchFastestRoute, isFalse);
    expect(MangaModuleSettings.fromJson({}).toJson(), defaults.toJson());
    final parsed = MangaModuleSettings.fromJson({
      'unknown': 'future',
      'portraitColumns': 1,
      'landscapeColumns': 8,
      'showDownloadedBadge': 0,
      'showLanguageBadge': true,
      'defaultCategoryId': -1,
      'downloadConcurrency': 9,
      'downloadRetries': -1,
      'downloadWifiOnly': 'false',
      'pageCacheLimitMb': 100,
      'deleteReadDelayHours': 2,
      'autoDownloadExcludedCategories': [0, -1, 3, 3, '5'],
      'defaultSourceLanguages': ['', 'zh', null, 'zh'],
      'globalSearchConcurrency': 0,
      'autoSwitchFastestRoute': 'true',
      'secureScreenMode': 'unknown',
      'lockTimeoutMinutes': 15,
    });
    expect(parsed.toJson(), defaults.copyWith(
      showLanguageBadge: true,
      autoDownloadExcludedCategories: {0, 3},
      defaultSourceLanguages: {'zh'},
    ).toJson());
    expect((parsed.downloadConcurrency, parsed.downloadRetries, parsed.globalSearchConcurrency), (2, 1, 4));
    expect(parsed.pageCacheLimitMb, 128);
    expect(parsed.secureScreenMode, MangaSecureScreenMode.incognito);
  });

  test('阅读器默认侧车沿用旧版字节，非默认字段可完整往返', () {
    const legacy = '{"readerPref":{"mode":"rtl","orientation":"free","scaleMode":"fitScreen","zoomStart":"automatic",'
        '"doublePageMode":"never","widePageMode":"none","tapLayout":"rightAndLeft","background":"black",'
        '"filterBlend":"srcOver","progressPosition":"horizontal","invertTap":false,"cropBorders":false,'
        '"volumeKeys":false,"invertVolume":false,"keepScreenOn":true,"fullscreen":true,"incognito":false,'
        '"lowMemory":false,"autoScrollSeconds":5,"grayscale":false,"invertColors":false,"eInk":false,'
        '"customBrightness":false,"brightness":0.5,"filterColor":0},'
        '"bookReaderSettings":{},"chapterAnchors":{},"readingDaily":[]}';
    const defaults = MangaSidecarPayload(readerPref: MangaReaderPreferences());
    expect(utf8.encode(jsonEncode(defaults.toJson())), utf8.encode(legacy));
    final old = MangaSidecarPayload.fromJson(jsonDecode(legacy) as Map<String, Object?>);
    expect(jsonEncode(old.toJson()), legacy);
    final reader = old.readerPref!.copyWith(
      showInfoBar: true,
      pageTransitions: false,
      doublePageCoverAlone: false,
      webtoonSidePadding: 25,
      webtoonAllowZoomOut: true,
      webtoonTapLayout: MangaTapLayout.edge,
      skipReadChapters: true,
      skipDuplicateChapters: true,
      skipFilteredChapters: false,
      longTapMenu: false,
      doubleTapScale: 2.5,
      cutoutShortEdges: false,
    );
    final data = MangaSidecarPayload(readerPref: reader).toJson();
    final result = MangaSidecarPayload.fromJson(jsonDecode(jsonEncode(data)) as Map<String, Object?>).readerPref!;
    expect(result.toJson(), reader.toJson());
    expect((result.showInfoBar, result.pageTransitions, result.doublePageCoverAlone), (true, false, false));
    expect((result.webtoonSidePadding, result.webtoonAllowZoomOut, result.webtoonTapLayout), (25, true, MangaTapLayout.edge));
    expect((result.skipReadChapters, result.skipDuplicateChapters, result.skipFilteredChapters), (true, true, false));
    expect((result.longTapMenu, result.doubleTapScale, result.cutoutShortEdges), (false, 2.5, false));
    expect(result.copyWith(webtoonTapLayout: null).toJson(), isNot(contains('webtoonTapLayout')));
    expect(MangaReaderPreferences.fromJson({
      'webtoonSidePadding': 26, 'webtoonTapLayout': 'future', 'doubleTapScale': 9,
    }).toJson(), old.readerPref!.toJson());
  });

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });
  late Directory root;
  late Directory base;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('manga-settings-');
    addTearDown(() => root.delete(recursive: true));
    base = await Directory(path.join(root.path, 'manga')).create();
  });

  test('v8 升级和重入保留更新偏好、检查与导出日期，新增字段默认关闭', () async {
    final db = MangaDatabase(path.join(base.path, 'manga.db'));
    await db.open();
    addTearDown(db.close);
    await db.raw.execute('DROP TABLE manga_app_pref');
    await db.raw.execute('DROP TABLE manga_pending_delete');
    await db.raw.execute('DROP TABLE manga_update_pref');
    await db.raw.execute('''CREATE TABLE manga_update_pref(
      id INTEGER PRIMARY KEY CHECK(id=1), max_content_rating INTEGER NOT NULL DEFAULT 1,
      smart_update INTEGER NOT NULL DEFAULT 1, skip_completed INTEGER NOT NULL DEFAULT 1,
      skip_unread INTEGER NOT NULL DEFAULT 0, excluded_categories TEXT NOT NULL DEFAULT '[]',
      last_checked_at INTEGER NOT NULL DEFAULT 0, last_export_at INTEGER NOT NULL DEFAULT 0)''');
    await db.raw.insert('manga_update_pref', {
      'id': 1, 'smart_update': 0, 'skip_unread': 1, 'excluded_categories': '[2,4]',
      'last_checked_at': 120, 'last_export_at': 140,
    });
    for (final repeated in [false, true]) {
      await db.raw.setVersion(8);
      await db.close();
      await db.open(mustExist: true);
      expect(await db.raw.getVersion(), MangaDatabase.schemaVersion);
      expect(await db.raw.query('manga_pending_delete'), isEmpty);
      final fields = await db.raw.rawQuery("SELECT name,dflt_value FROM pragma_table_info('manga_update_pref')");
      for (final name in ['skip_unstarted', 'refresh_metadata']) {
        expect(fields.singleWhere((field) => field['name'] == name)['dflt_value'], '0');
      }
      final update = await db.updatePreferences();
      expect((update.smartUpdate, update.skipUnread), (false, true));
      expect(update.excludedCategoryIds, {2, 4});
      expect((update.skipUnstarted, update.refreshMetadata), (repeated, repeated));
      final row = (await db.raw.query('manga_update_pref')).single;
      expect((row['last_checked_at'], row['last_export_at']), (120, 140));
      expect((await db.moduleSettings()).toJson(), (repeated ? _settings : const MangaModuleSettings()).toJson());
      await db.saveUpdatePreferences(update.copyWith(skipUnstarted: true, refreshMetadata: true));
      await db.saveModuleSettings(_settings);
    }
    await expectLater(
      db.raw.insert('manga_app_pref', {'id': 2, 'settings': '{}'}),
      throwsA(isA<DatabaseException>()),
    );
    await db.raw.update('manga_app_pref', {'settings': '{'}, where: 'id=1');
    await expectLater(db.moduleSettings(), throwsFormatException);
    expect((await db.raw.query('manga_app_pref')).single['settings'], '{');
  });

  test('中继同意只能显式提交，排队的旧设置不能关闭、重开或撤销同意', () async {
    final workspace = await openMangaGatewayWorkspace(base, network: null, vault: MemoryMangaRemoteVault());
    final service = MangaService(workspace: workspace, publisher: FakePublisher());
    addTearDown(service.close);
    final off = await workspace.moduleSettings();
    final on = off.copyWith(coverRelayEnabled: true, coverRelayConsentGiven: true);
    await expectLater(service.setCoverRelayEnabled(true), throwsStateError);
    expect(await workspace.moduleSettings(), off);
    await service.saveModuleSettings(on);
    expect(await workspace.moduleSettings(), off);
    await Future.wait([service.setCoverRelayEnabled(true, consented: true), service.saveModuleSettings(off)]);
    expect(await workspace.moduleSettings(), on);
    await Future.wait([service.setCoverRelayEnabled(false), service.saveModuleSettings(on)]);
    expect(await workspace.moduleSettings(), off.copyWith(coverRelayConsentGiven: true));
    await service.setCoverRelayEnabled(true);
    expect(await workspace.moduleSettings(), on);
    expect(service.coverRelayRevision, 3);
  });

  test('设置跨工作区重开保留，删除分类同步移除该分类的三个规则', () async {
    final first = await openMangaGatewayWorkspace(base, network: null, vault: MemoryMangaRemoteVault());
    addTearDown(first.close);
    final id = await first.createCategory('分类甲');
    await first.saveModuleSettings(_settings.copyWith(defaultCategoryId: id, autoDownloadExcludedCategories: {0, id}));
    await first.saveUpdatePreferences(MangaUpdatePreferences(excludedCategoryIds: {0, id}));
    await first.close();
    final workspace = await openMangaGatewayWorkspace(base, network: null, vault: MemoryMangaRemoteVault());
    addTearDown(workspace.close);
    final settings = await workspace.moduleSettings();
    expect(settings.defaultCategoryId, id);
    expect(settings.autoSwitchFastestRoute, isTrue);
    await workspace.deleteCategory(id);
    expect((await workspace.moduleSettings()).toJson(), _settings.copyWith(
      defaultCategoryId: null, autoDownloadExcludedCategories: {0},
    ).toJson());
    expect((await workspace.updatePreferences()).excludedCategoryIds, {0});
  });

  test('漫画密码只接受 4 至 6 位 ASCII 数字，每次设置重新加盐，错误输入保留原值', () async {
    final values = <String, String>{};
    final vault = MemoryMangaSyncKeyVault(values: values);
    expect(await vault.hasMangaPin(), isFalse);
    await vault.setMangaPin('0123');
    expect(values.keys, ['manga_pin']);
    final first = values['manga_pin']!;
    final record = jsonDecode(first) as Map<String, Object?>;
    expect(record.keys, unorderedEquals(['version', 'salt', 'hash']));
    expect(tryDecodeBase64UrlNoPad(record['salt'] as String), hasLength(16));
    expect(tryDecodeBase64UrlNoPad(record['hash'] as String), hasLength(32));
    expect(await vault.verifyMangaPin('0123'), isTrue);
    expect(await vault.verifyMangaPin('0124'), isFalse);
    for (final invalid in ['123', '1234567', '１２３４', '123a', '1234\n']) {
      await expectLater(vault.setMangaPin(invalid), throwsFormatException);
    }
    expect(values['manga_pin'], first);
    await vault.setMangaPin('0123');
    expect(values['manga_pin'], isNot(first));
    values['manga_pin'] = '{';
    expect(await vault.hasMangaPin(), isTrue);
    await expectLater(vault.verifyMangaPin('0123'), throwsA(isA<MangaException>()));
    expect(values['manga_pin'], '{');
    await vault.clearMangaPin();
    expect(await vault.hasMangaPin(), isFalse);
    expect(values, isEmpty);
  });

  test('WebDAV 密钥轮换与重置不撤销独立密码，清除漫画数据同时清空两项', () async {
    final db = MangaDatabase(path.join(base.path, 'manga.db'));
    await db.open();
    addTearDown(db.close);
    await db.raw.insert('manga', {'id': 1, 'source_id': '0', 'remote_url': 'book', 'title': '图册'});
    await db.raw.insert('chapter', {'id': 1, 'manga_id': 1, 'remote_url': 'chapter', 'name': '第1话'});
    await db.raw.insert('history', {'chapter_id': 1, 'read_at': 1234});
    await MangaDatabase.recompute(db.raw, 1);
    await db.close();

    final values = <String, String>{};
    final vault = MemoryMangaSyncKeyVault(values: values);
    final published = <String>[];
    final workspace = await openMangaGatewayWorkspace(
      base, network: null, vault: MemoryMangaRemoteVault(), syncKeyVault: vault,
      onWidgetChanged: (snapshot) async => published.add(snapshot.title),
    );
    addTearDown(workspace.close);
    expect((await workspace.readingWidgetSnapshot()).title, '图册');
    await workspace.setMangaPin('001234');
    expect(published.last, isEmpty);
    expect((await workspace.readingWidgetSnapshot()).hasReading, isFalse);
    final first = await workspace.generateSyncKey();
    final second = await workspace.generateSyncKey();
    expect(second.fingerprint, isNot(first.fingerprint));
    expect(await workspace.hasMangaPin(), isTrue);
    await vault.deleteKey();
    expect(await vault.read(), isNull);
    expect(values.keys, ['manga_pin']);
    await workspace.importSyncKey(first.recoveryCode);
    await workspace.removeWebDavConfig();
    expect(await workspace.verifyMangaPin('001234'), isTrue);
    final count = published.length;
    await workspace.clearMangaPin(current: () => published.length == count);
    expect(published.skip(count), ['图册', '']);
    expect(published.last, isEmpty);
    expect(await workspace.verifyMangaPin('001234'), isTrue);
    await workspace.clearMangaPin();
    expect(published.last, '图册');
    expect((await vault.read())!.fingerprint, first.fingerprint);
    expect(await workspace.hasMangaPin(), isFalse);
    await workspace.setMangaPin('54321');
    await workspace.clearData();
    expect(values, isEmpty);
  });

  test('清除所有验证会话保留图源偏好，重复清理只报告实际删除数', () async {
    final sources = MemoryMangaSourceVault();
    final workspace = await openMangaGatewayWorkspace(
      base, network: null, vault: MemoryMangaRemoteVault(), sourceVault: sources,
    );
    addTearDown(workspace.close);
    await sources.save('first', {'lang': 'zh'});
    for (final source in ['first', 'second']) {
      await sources.saveSession(source, MangaChallengeSession.sanitize(
        rawCookies: {'books.example.org': 'session=sample'},
        allowedHosts: {'books.example.org'},
      )!);
      expect(await sources.hasSession(source), isTrue);
    }
    expect(await workspace.clearAllSourceSessions(), 2);
    expect(await sources.hasSession('first'), isFalse);
    expect(await sources.hasSession('second'), isFalse);
    expect(await sources.read('first'), {'lang': 'zh'});
    expect(await workspace.clearAllSourceSessions(), 0);
  });

  test('重建索引与章节摘要处理跨批书目，恢复拼音、简繁检索和可见章统计', () async {
    final db = MangaDatabase(path.join(base.path, 'manga.db'));
    await db.open();
    addTearDown(db.close);
    final batch = db.raw.batch();
    for (var id = 1; id <= 201; id++) {
      batch.insert('manga', {
        'id': id, 'source_id': '0', 'remote_url': 'book/$id',
        'title': id == 201 ? '進撃的巨人' : '图册$id',
      });
    }
    for (var n = 1; n <= 3; n++) {
      batch.insert('chapter', {
        'id': n, 'manga_id': 201, 'remote_url': 'chapter/$n', 'name': '第$n话',
        'is_read': n == 1 ? 1 : 0, 'bookmark': n == 2 ? 1 : 0,
      });
      batch.insert('chapter_scanlator', {'chapter_id': n, 'scanlator': n == 3 ? '乙' : '甲'});
    }
    batch.insert('excluded_scanlator', {'manga_id': 201, 'scanlator': '乙'});
    await batch.commit(noResult: true);
    await db.close();

    final workspace = await openLocalMangaWorkspace(base);
    addTearDown(workspace.close);
    expect(await workspace.library(), isEmpty);
    expect(await workspace.rebuildLibrarySummaries(), 201);
    expect(await workspace.library(query: 'title:jjdjr'), isEmpty);
    expect(await workspace.rebuildSearchIndex(), 201);
    final entry = (await workspace.library(query: 'title:jjdjr')).single;
    expect((await workspace.library(query: 'title:进击的巨人')).single.id, entry.id);
    expect((entry.id, entry.totalCount, entry.readCount, entry.unreadCount, entry.bookmarkCount), (201, 2, 1, 1, 1));
  });

  test('读图上限先于缓存恢复生效，降低后立即回收，重开保留新设置', () async {
    final first = await openLocalMangaWorkspace(base);
    addTearDown(first.close);
    expect((await first.moduleSettings()).pageCacheLimitMb, 128);
    await first.saveModuleSettings(_settings.copyWith(pageCacheLimitMb: 256));
    await first.close();
    final pages = await Directory(path.join(base.path, 'cache', 'pages')).create(recursive: true);
    // 用稀疏文件测试真实档位，不在内存中分配整页。
    final now = DateTime.now().toUtc();
    for (var i = 1; i <= 5; i++) {
      final file = File(path.join(pages.path, '$i' * 64));
      final handle = await file.open(mode: FileMode.write);
      try {
        await handle.truncate(27 << 20);
      } finally {
        await handle.close();
      }
      await file.setLastModified(now.subtract(Duration(hours: i)));
    }
    final workspace = await openMangaGatewayWorkspace(base, network: null, vault: MemoryMangaRemoteVault());
    addTearDown(workspace.close);
    expect((await workspace.storageBreakdown()).pageCacheBytes, 135 << 20);
    await workspace.saveModuleSettings((await workspace.moduleSettings()).copyWith(pageCacheLimitMb: 64));
    expect((await workspace.storageBreakdown()).pageCacheBytes, 54 << 20);
    expect(await pages.list().map((file) => path.basename(file.path)).toList(), unorderedEquals(['1' * 64, '2' * 64]));
    await workspace.close();
    final reopened = await openLocalMangaWorkspace(base);
    addTearDown(reopened.close);
    expect((await reopened.moduleSettings()).pageCacheLimitMb, 64);
    expect((await reopened.storageBreakdown()).pageCacheBytes, 54 << 20);
  });

  test('占用包含主库与 WAL、SHM，在写锁内回收空页后设置和数据完整', () async {
    final db = MangaDatabase(path.join(base.path, 'manga.db'));
    await db.open();
    addTearDown(db.close);
    await db.raw.execute('CREATE TABLE reclaim_test(payload BLOB)');
    await db.raw.execute('INSERT INTO reclaim_test VALUES(zeroblob(2097152))');
    await db.raw.execute('DROP TABLE reclaim_test');
    await db.close();
    final workspace = await openLocalMangaWorkspace(base);
    addTearDown(workspace.close);
    await workspace.saveModuleSettings(_settings);
    int size() => ['', '-wal', '-shm'].fold<int>(0, (total, suffix) {
      final file = File('${db.dbPath}$suffix');
      return total + (file.existsSync() ? file.lengthSync() : 0);
    });
    final before = await workspace.storageBreakdown();
    expect(before.databaseBytes, size());
    expect(before.totalBytes, before.databaseBytes);
    final reclaimed = await workspace.compactDatabase();
    final after = await workspace.storageBreakdown();
    expect(after.databaseBytes, size());
    expect(reclaimed, greaterThan(1 << 20));
    expect(reclaimed, before.databaseBytes - after.databaseBytes);
    expect(await workspace.compactDatabase(), greaterThanOrEqualTo(0));
    expect((await workspace.moduleSettings()).toJson(), _settings.toJson());
    await workspace.close();
    await db.open();
    expect(await db.raw.getVersion(), MangaDatabase.schemaVersion);
    expect((await db.raw.rawQuery('PRAGMA integrity_check')).single.values.single, 'ok');
  });

  test('按实际文件统计与回收，保护现用封面、迁源快照和链接目标', () async {
    final db = MangaDatabase(path.join(base.path, 'manga.db'));
    await db.open();
    addTearDown(db.close);
    String cover(String id) => 'covers/${id * 64}.jpg';
    await db.raw.insert('manga', {
      'id': 1, 'source_id': '0', 'remote_url': 'book', 'title': '图册',
      'cover_path': cover('a'), 'custom_cover_path': cover('b'),
    });
    await db.raw.insert('manga_migration_log', {
      'original_id': 1, 'target_id': 2, 'snapshot': '{}', 'previous_cover': cover('c'),
    });
    await db.close();
    final workspace = await openMangaGatewayWorkspace(base, network: null, vault: MemoryMangaRemoteVault());
    addTearDown(workspace.close);
    Future<File> seed(String name, int bytes) async {
      final file = File(path.join(base.path, name));
      await file.parent.create(recursive: true);
      return file.writeAsBytes(List<int>.filled(bytes, 1));
    }
    await seed('local/图册/第一话/1.png', 13);
    await seed('offline/10.cbz', 11);
    await seed('staging/11/file', 3);
    await seed('autobackup/auto_100_01234567.tachibk', 17);
    for (final name in ['a', 'b', 'c']) {
      await seed(cover(name), 5);
    }
    final orphan = await seed(cover('d'), 7);
    final cached = await seed('cache/pages/${'f' * 64}', 19);
    final bridge = await seed('cache/ext_bridge/preview', 4);
    final preview = await seed('cache/manga_cover_cache/${'f' * 64}.${'a' * 64}.jpg', 8);
    final external = await File(path.join(root.path, 'external')).writeAsString('outside');
    await Link(path.join(base.path, cover('e'))).create(external.path);
    await Link(path.join(base.path, 'cache', 'pages', 'e' * 64)).create(external.path);
    await Link(path.join(base.path, 'local', 'extra')).create(root.path);
    final usage = await workspace.storageBreakdown();
    expect((usage.localBytes, usage.offlineBytes, usage.backupBytes), (13, 14, 17));
    expect((usage.coverCacheBytes, usage.pageCacheBytes, usage.totalBytes), (30, 23, 97 + usage.databaseBytes));
    expect(await workspace.clearPageCache(), 23);
    expect(await cached.exists(), isFalse);
    expect(await bridge.exists(), isFalse);
    expect(await preview.length(), 8);
    await seed('cache/pages/${'f' * 64}', 19);
    expect(await workspace.clearCoverCache(), 15);
    expect(await preview.exists(), isFalse);
    expect(await cached.length(), 19);
    expect(await orphan.exists(), isFalse);
    expect(await workspace.clearOrphanCovers(), 0);
    expect(await workspace.clearPageCache(), 19);
    expect(await workspace.pruneCaches(), 0);
    final after = await workspace.storageBreakdown();
    expect((after.coverCacheBytes, after.pageCacheBytes, after.totalBytes), (15, 0, 59 + after.databaseBytes));
    expect((after.localBytes, after.offlineBytes, after.backupBytes), (13, 14, 17));
    expect(await external.readAsString(), 'outside');
  });

  test('上级缓存目录被替换为链接时，统计与清理都不进入外部目录', () async {
    final workspace = await openLocalMangaWorkspace(base);
    addTearDown(workspace.close);
    final pages = await Directory(path.join(root.path, 'other', 'pages')).create(recursive: true);
    final external = await File(path.join(pages.path, 'page')).writeAsString('outside');
    await Link(path.join(base.path, 'cache')).create(pages.parent.path);
    expect((await workspace.storageBreakdown()).pageCacheBytes, 0);
    expect(await workspace.clearPageCache(), 0);
    expect(await external.readAsString(), 'outside');
  });

  test('清理读图缓存避让在读租约，归还后同步清掉文件和内存索引', () async {
    final store = MangaOfflineStore(base);
    await store.initialize(keepStaging: {}, published: []);
    final image = await File('test/fixtures/manga_native/page.png').readAsBytes();
    final held = await store.acquirePage('held', () async => image, incognito: false);
    final released = await store.acquirePage('released', () async => image, incognito: false);
    await released.release();
    expect(await store.clearPageCache(), image.length);
    expect(await released.file.exists(), isFalse);
    expect(await held.file.readAsBytes(), image);
    expect(store.cacheBytes, image.length);
    await held.release();
    expect(await store.clearPageCache(), image.length);
    expect(await held.file.exists(), isFalse);
    expect(store.cacheBytes, 0);
  });
}
