import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:superxd/domain/manga_backup.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_maintenance_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_sidecar_models.dart';
import 'package:superxd/domain/manga_sync_models.dart';
import 'package:superxd/domain/manga_widget.dart';
import 'package:superxd/local/manga_database.dart';
import 'package:superxd/local/manga_sidecar_codec.dart';
import 'package:superxd/local/manga_sync_vault.dart';
import 'package:superxd/local/manga_tachibk_codec.dart';
import 'package:superxd/local/manga_workspace.dart';

const _codec = MangaSidecarCodec(pbkdf2Iterations: 8);
const _passphrase = 'sample-test-passphrase';
const _payload = MangaSidecarPayload(
  libraryPref: MangaLibraryPreferences(view: MangaViewMode.list),
  readerPref: MangaReaderPreferences(cropBorders: true),
  bookReaderSettings: {'1::sample': MangaBookReaderSettings(doublePageShift: true)},
  chapterAnchors: {
    '1::sample::ch': MangaChapterAnchor(pageIndex: 3, sequence: 11, revision: 'sample', half: PageHalf.left),
  },
  readingDaily: [MangaReadingDay(day: '2026-01-01', pagesRead: 8, sessions: 2, durationMs: 4000, chaptersCompleted: 1)],
  safeMaintenancePref: MangaSafeMaintenancePreferences(
    wifiOnly: true,
    backupRetention: 8,
    backupIntervalHours: 72,
    updateIntervalHours: 24,
    autoTrackIntervalHours: 2,
  ),
);
final _hash = 'a' * 64;
Matcher _error(MangaErrorCode code) => throwsA(isA<MangaException>().having((e) => e.code, 'code', code));

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  test('侧车与标准包分开记时，旧设置保存、删除分类及重开不覆盖导出时间', () async {
    final dir = await Directory.systemTemp.createTemp('manga-export-time-');
    addTearDown(() => dir.delete(recursive: true));
    final db = MangaDatabase(p.join(dir.path, 'manga.db'));
    await db.open();
    addTearDown(db.close);
    final category = await db.createCategory('短篇');
    final settings = (await db.moduleSettings()).copyWith(defaultCategoryId: category);
    expect(await db.lastBackupExport(), isNull);
    expect(await db.lastSidecarExport(), isNull);
    await db.recordSidecarExport();
    final exported = (await db.lastSidecarExport())!;
    expect(exported.isUtc, isTrue);
    expect(await db.lastBackupExport(), isNull);
    final previous = await db.saveModuleSettings(settings);
    expect(previous.defaultCategoryId, isNull);
    await db.recordBackupExport();
    final standard = (await db.lastBackupExport())!;
    expect(standard.isUtc, isTrue);
    expect((await db.overview()).lastExportAt, standard.millisecondsSinceEpoch);
    expect(await db.moduleSettings(), settings);
    await db.deleteCategory(category);
    await db.close();
    await db.open(mustExist: true);
    expect(await db.lastSidecarExport(), exported);
    expect(await db.lastBackupExport(), standard);
    expect((await db.moduleSettings()).defaultCategoryId, isNull);
    expect(jsonEncode((await db.extractSidecarPayload()).toJson()), isNot(contains('lastSidecarExportAt')));
    final updated = (await db.moduleSettings()).copyWith(downloadWifiOnly: true);
    final (_, beforeUpdate) = await (db.recordSidecarExport(), db.saveModuleSettings(updated)).wait;
    expect(beforeUpdate.downloadWifiOnly, isFalse);
    expect(await db.lastSidecarExport(), isNotNull);
    expect(await db.lastBackupExport(), standard);
    expect((await db.moduleSettings()).downloadWifiOnly, isTrue);
  });

  test('口令往返，头和原包摘要受认证，每次盐与随机数不同', () async {
    expect(const MangaSidecarCodec().pbkdf2Iterations, 310000);
    final encoded = await _codec.encode(_payload, backupSha256: _hash, passphrase: _passphrase);
    expect(ascii.decode(encoded.take(5).toList()), 'SXDS1');
    final decoded = await _codec.decode(encoded, passphrase: _passphrase, expectedBackupSha256: _hash);
    expect(decoded.report.meta.backupSha256, _hash);
    expect(decoded.report.backupSha256Matches, isTrue);
    expect(decoded.report.keyMode, MangaSidecarKeyMode.passphrase);
    expect(decoded.payload.toJson(), _payload.toJson());
    expect(decoded.report.anchorCount, 1);
    expect(decoded.report.readingDayCount, 1);
    final second = await _codec.encode(_payload, backupSha256: _hash, passphrase: _passphrase);
    final other = await _codec.decode(second, passphrase: _passphrase, expectedBackupSha256: 'b' * 64);
    expect(other.report.backupSha256Matches, isFalse);
    expect(decoded.report.meta.salt, isNot(other.report.meta.salt));
    expect(decoded.report.meta.nonce, isNot(other.report.meta.nonce));
    await expectLater(_codec.decode(encoded, passphrase: 'wrong'), _error(MangaErrorCode.unauthorized));
    await expectLater(
      _codec.decode(encoded, syncKey: MangaSyncKey.generate().key),
      _error(MangaErrorCode.unauthorized),
    );
    await expectLater(
      const MangaSidecarCodec().decode(encoded, passphrase: _passphrase),
      _error(MangaErrorCode.corrupt),
    );
  });

  test('密钥往返，恢复码校验拒绝笔误，篡改头、密文或标签全部失败', () async {
    final key = MangaSyncKey.generate();
    final code = key.recoveryCode;
    expect(code, startsWith('SXDM-'));
    final imported = MangaSyncKey.parse(code);
    expect(imported.key, key.key);
    expect(imported.fingerprint, key.fingerprint);
    expect(imported.fingerprint, matches(RegExp(r'^[0-9a-f]{16}$')));
    expect(
      () => MangaSyncKey.parse(code.replaceRange(5, 6, code[5] == 'A' ? 'B' : 'A')),
      _error(MangaErrorCode.unauthorized),
    );
    final encoded = await _codec.encode(_payload, backupSha256: _hash, syncKey: key.key);
    final decoded = await _codec.decode(encoded, syncKey: imported.key);
    expect(decoded.report.keyMode, MangaSidecarKeyMode.recoveryKey);
    expect(decoded.payload.toJson(), _payload.toJson());
    await expectLater(
      _codec.decode(encoded, syncKey: MangaSyncKey.generate().key),
      _error(MangaErrorCode.unauthorized),
    );
    final offset = 9 + ByteData.sublistView(encoded).getUint32(5);
    final header = utf8.decode(encoded.sublist(9, offset));
    final digest = 9 + header.indexOf(_hash);
    for (final i in [digest, offset, encoded.length - 1]) {
      final tampered = Uint8List.fromList(encoded);
      tampered[i] ^= i == digest ? 3 : 1;
      await expectLater(_codec.decode(tampered, syncKey: key.key), _error(MangaErrorCode.unauthorized));
    }
    for (final input in [
      Uint8List.fromList(encoded)..[0] = 0,
      Uint8List.fromList(encoded)..[5] = 255,
      encoded.sublist(0, 20),
      encoded.sublist(0, encoded.length - 1),
      Uint8List(MangaSidecarCodec.maxFileBytes + 1),
    ]) {
      await expectLater(_codec.decode(input, syncKey: key.key), _error(MangaErrorCode.corrupt));
    }
  });

  test('gzip 解压在 16 MiB 截止，不接受裸 JSON', () async {
    final compressed = Uint8List.fromList(gzip.encode(Uint8List((16 << 20) + 1)));
    await expectLater(decompressMangaPayload(compressed), _error(MangaErrorCode.corrupt));
    await expectLater(decompressMangaPayload(utf8.encode('{}')), _error(MangaErrorCode.corrupt));
  });

  test('同步目录保留服务前缀，拒绝穿越、查询、控制字符和公网明文', () {
    const url = 'https://reader.example.org/dav/';
    expect(const MangaWebDavConfig(serverUrl: url).collectionUri.toString(), '${url}superxd-manga/');
    for (final path in ['//', '/x//y/', '/../', '/%2e%2e/', '/%252e/', '/%2f/', '/%00/', '/?token=hidden/', '/#a/']) {
      expect(() => MangaWebDavConfig(serverUrl: url, remotePath: path).validate(), _error(MangaErrorCode.restricted));
    }
    for (final host in ['127.0.0.1', '192.168.1.50', '10.0.0.5', 'nas.local']) {
      final lan = MangaWebDavConfig(serverUrl: 'http://$host:8080/dav/', allowPrivateNetwork: true);
      expect(lan.collectionUri.toString(), 'http://$host:8080/dav/superxd-manga/');
    }
    for (final address in ['http://reader.example.org/', 'https://user:pass@host.local', 'https://reader.example.org/dav/../']) {
      expect(
        () => MangaWebDavConfig(serverUrl: address, allowPrivateNetwork: true).validate(),
        _error(MangaErrorCode.restricted),
      );
    }
  });

  test('两份安全存储分离，格式损坏时保留原件并拒绝读取', () async {
    final passwords = <String, String>{}, keys = <String, String>{};
    final credentials = MemoryMangaSyncCredentialVault(values: passwords);
    final vault = MemoryMangaSyncKeyVault(values: keys);
    final key = MangaSyncKey.generate();
    const config = MangaWebDavConfig(
      serverUrl: 'https://dav.example.org/files',
      username: 'test',
      password: 'test-pass',
    );
    await credentials.write(config);
    await vault.write(key);
    expect((await credentials.read())!.password, config.password);
    expect((await vault.read())!.fingerprint, key.fingerprint);
    expect(passwords.values.single, isNot(contains(key.fingerprint)));
    expect(keys.values.single, isNot(contains(config.password)));
    passwords[passwords.keys.single] = '{';
    keys[keys.keys.single] = keys.values.single.replaceAll(key.fingerprint, 'wrong');
    await expectLater(credentials.read(), _error(MangaErrorCode.corrupt));
    await expectLater(vault.read(), _error(MangaErrorCode.corrupt));
    expect(passwords.values.single, '{');
    expect(keys.values.single, contains('wrong'));
  });

  test('下载总开关不参与侧车，默认筛选保持旧版同步内容，非默认三态可交换', () {
    const current = MangaLibraryPreferences(downloadedOnly: true);
    final payload = const MangaSidecarPayload(libraryPref: current).toJson();
    final exported = payload['libraryPref']! as Map<String, Object>;
    expect(exported.keys, [
      'view_mode', 'sorting', 'descending', 'unread', 'started', 'bookmarked', 'completed', 'random_seed',
    ]);
    exported['downloaded'] = 'include';
    exported['downloaded_only'] = 1;
    final incoming = MangaSidecarPayload.fromJson(payload).libraryPref!;
    expect(incoming.downloaded, MangaFilter.include);
    expect(incoming.downloadedOnly, isFalse);
    expect(incoming.toJson()['downloaded'], 'include');
  });

  test('章节筛选缺省保留旧摘要，异常标识和无效编码拒绝整份侧车', () {
    final legacy = _payload.toJson();
    expect(legacy.containsKey('chapterFilterOverride'), isFalse);
    expect(MangaSidecarPayload.fromJson(legacy).toJson(), legacy);
    for (final invalid in [
      null,
      {'1::sample': false},
      {'1::sample': 0x18},
      {'1::sample': -1},
      {'1::sample': 0x80},
      {'no-key': null},
      {'unknown::sample': null},
      {'1::sample::chapter': null},
      {'1::sample\u0000': null},
    ]) {
      expect(
        () => MangaSidecarPayload.fromJson({...legacy, 'chapterFilterOverride': invalid}),
        throwsFormatException,
      );
    }
  });

  test('仅改筛选也能随加密侧车往返，未设置、复位、显式零、获取时间互不混淆', () async {
    final db = MangaDatabase(inMemoryDatabasePath);
    addTearDown(db.close);
    const retained = -0x80000000 | 0x300008;
    Future<void> seed(int offset) async {
      await db.open();
      for (final id in [1, 2, 3, 4, 5]) {
        await db.raw.insert('manga', {
          'id': id + offset,
          'source_id': '$id',
          'remote_url': id == 2 ? 'sample::%' : 'sample',
          'chapter_flags': retained,
        });
      }
    }

    await seed(0);
    const fetch = MangaChapterFilter(
      sort: MangaChapterSort.fetchDate,
      descending: true,
      unread: MangaFilter.exclude,
      bookmarked: MangaFilter.include,
    );
    await db.saveMangaChapterFilter(1, fetch);
    await db.saveMangaChapterFilter(2, const MangaChapterFilter());
    await db.saveMangaChapterFilter(3, null);
    await db.saveBookReaderSettings(3, const MangaBookReaderSettings(doublePageShift: true));
    await db.saveBookReaderSettings(4, const MangaBookReaderSettings(autoScrollSeconds: 45));
    final exported = await db.extractSidecarPayload();
    expect(exported.bookReaderSettings.keys, ['3::sample', '4::sample']);
    final bytes = await _codec.encode(exported, backupSha256: _hash, passphrase: _passphrase);
    final decoded = await _codec.decode(bytes, passphrase: _passphrase);
    expect(decoded.report.bookSettingCount, 4);
    expect(decoded.payload.chapterFilterOverrides, {
      '1::sample': MangaChapterFilterCodec.encode(fetch),
      '2::sample%3A:%25': 0,
      '3::sample': null,
    });

    // 收件端主键可以不同，已有阅读设置、未知高位以及未被选中的书各自保留。
    await db.close();
    await seed(10);
    const number = MangaChapterFilter(sort: MangaChapterSort.number);
    for (final id in [11, 12, 13, 14, 15]) {
      await db.saveMangaChapterFilter(id, number);
    }
    await db.saveBookReaderSettings(11, const MangaBookReaderSettings(autoScrollSeconds: 17));
    await db.applySidecarPayload(decoded.payload);
    final fetched = (await db.manga(11))!;
    expect(fetched.chapterFilterOverride, MangaChapterFilterCodec.encode(fetch));
    expect(fetched.data.chapterFlags, retained | 0x101 | 0x024);
    expect((await db.bookReaderSettings(11)).autoScrollSeconds, 17);
    expect((await db.manga(12))!.chapterFilterOverride, 0);
    expect((await db.manga(12))!.data.chapterFlags, retained);
    expect((await db.manga(13))!.chapterFilterOverride, isNull);
    expect((await db.manga(13))!.data.chapterFlags, retained);
    expect((await db.bookReaderSettings(13)).doublePageShift, isTrue);
    for (final id in [14, 15]) {
      expect((await db.manga(id))!.savedChapterFilter!.sort, MangaChapterSort.number);
    }
    expect((await db.bookReaderSettings(14)).autoScrollSeconds, 45);
    await db.applySidecarPayload(MangaSidecarPayload.fromJson(_payload.toJson()));
    expect((await db.manga(11))!.chapterFilterOverride, fetched.chapterFilterOverride);
    final again = await db.extractSidecarPayload();
    expect(again.chapterFilterOverrides, containsPair('3::sample', null));
    await db.saveMangaChapterFilter(13, number);
    await db.applySidecarPayload(const MangaSidecarPayload(chapterFilterOverrides: {'6::missing': null}));
    expect(await db.raw.query('manga_chapter_filter_reset'), isEmpty);
  });

  test('按书章稳定标识合并，阅读日逐项取最大值，不恢复自动授权，不关闭本机隐身', () async {
    final db = MangaDatabase(inMemoryDatabasePath);
    await db.open();
    addTearDown(db.close);
    for (final id in [1, 2]) {
      await db.raw.insert('manga', {'id': id, 'source_id': '$id', 'remote_url': 'sample', 'title': '样本$id'});
      await db.raw.insert('chapter', {'id': id, 'manga_id': id, 'remote_url': 'ch', 'name': '样本章'});
    }
    await db.saveReaderPreferences(const MangaReaderPreferences(incognito: true));
    await db.savePreferences(const MangaLibraryPreferences(downloadedOnly: true));
    await db.raw.insert('manga_reading_daily', {
      'day': '2026-01-01',
      'pages_read': 10,
      'duration_ms': 500,
      'chapters_completed': 4,
      'sessions': 1,
    });
    final json = _payload.toJson();
    (json['safeMaintenancePref'] as Map<String, Object>).addAll({
      'autoUpdate': true,
      'autoTrack': true,
      'autoBackup': true,
      'autoSyncEnabled': true,
      'password': 'private',
    });
    final incoming = MangaSidecarPayload.fromJson(json);
    await db.applySidecarPayload(incoming);
    await db.applySidecarPayload(incoming);
    final result = await db.extractSidecarPayload();
    expect(result.libraryPref!.view, MangaViewMode.list);
    expect((await db.preferences()).downloadedOnly, isTrue);
    expect(result.libraryPref!.downloadedOnly, isFalse);
    expect(result.libraryPref!.toJson(), isNot(contains('downloaded_only')));
    expect(result.readerPref!.cropBorders, isTrue);
    expect(result.readerPref!.incognito, isTrue);
    expect(result.chapterAnchors['1::sample::ch']!.half, PageHalf.left);
    expect(result.chapterAnchors.containsKey('2::sample::ch'), isFalse);
    expect((await db.bookReaderSettings(1)).doublePageShift, isTrue);
    expect((await db.bookReaderSettings(2)).doublePageShift, isFalse);
    final day = result.readingDaily.single;
    expect([day.durationMs, day.pagesRead, day.chaptersCompleted, day.sessions], [4000, 10, 4, 2]);
    expect(result.safeMaintenancePref!.backupRetention, 8);
    expect((await db.maintenancePreferences()).enabled, isFalse);
    expect(jsonEncode(result.toJson()), isNot(contains('private')));
    await db.saveMaintenancePreferences(const MangaMaintenancePreferences(autoBackup: true));
    await db.applySidecarPayload(incoming);
    expect((await db.maintenancePreferences()).autoBackup, isTrue);
    await expectLater(
      db.applySidecarPayload(
        const MangaSidecarPayload(
          libraryPref: MangaLibraryPreferences(),
          chapterFilterOverrides: {'1::sample': 0, '2::sample': null},
          chapterAnchors: {'invalid': MangaChapterAnchor(pageIndex: 1, sequence: 1, revision: 'v1')},
        ),
      ),
      throwsFormatException,
    );
    expect((await db.preferences()).view, MangaViewMode.list);
    expect((await db.extractSidecarPayload()).chapterFilterOverrides, isEmpty);
  });

  test('侧车恢复后系统排程失败，设置仍已合并并返回独立警告', () async {
    final dir = await Directory.systemTemp.createTemp('manga-sidecar-schedule-');
    addTearDown(() => dir.delete(recursive: true));
    final vault = MemoryMangaSyncKeyVault();
    final key = MangaSyncKey.generate();
    await vault.write(key);
    final workspace = await openLocalMangaWorkspace(
      Directory(p.join(dir.path, 'manga')),
      syncKeyVault: vault,
      onMaintenanceChanged: (_) async => throw StateError('schedule'),
    );
    addTearDown(workspace.close);
    final file = File(p.join(dir.path, 'sample.sxdsidecar'));
    await file.writeAsBytes(await const MangaSidecarCodec().encode(
      _payload, backupSha256: _hash, syncKey: key.key,
    ));
    final preview = await workspace.inspectSidecar(file, useSyncKey: true, expectedBackupSha256: _hash);
    expect(preview.scheduleFailed, isFalse);
    final result = await workspace.restoreSidecar(file, useSyncKey: true, expectedBackupSha256: _hash);
    expect(result.scheduleFailed, isTrue);
    expect(result.meta.backupSha256, _hash);
    expect((await workspace.maintenancePreferences()).backupKeepCount, 8);
    expect((await workspace.readerPreferences()).cropBorders, isTrue);
  });

  test('工作区校验原包，拒绝摘要错配，书单去私有地址，清除同步擦除桌面卡', () async {
    final dir = await Directory.systemTemp.createTemp('manga-sidecar-');
    addTearDown(() => dir.delete(recursive: true));
    final vault = MemoryMangaSyncKeyVault();
    await vault.write(MangaSyncKey.generate());
    final snapshots = <MangaWidgetSnapshot>[];
    final workspace = await openLocalMangaWorkspace(
      Directory(p.join(dir.path, 'manga')),
      syncKeyVault: vault,
      onWidgetChanged: (value) async => snapshots.add(value),
    );
    addTearDown(workspace.close);
    final backup = File(p.join(dir.path, 'sample.tachibk'));
    final urls = [
      'https://127.0.0.1/private',
      'https://public.example.org/a?token=private',
      'https://public.example.org/b',
    ];
    await const MangaTachibkCodec()
        .encode(
          Backup(
            backupManga: [
              for (final (i, url) in urls.indexed)
                BackupManga(
                  source: const MihonSourceId(1),
                  url: url,
                  title: '书$i',
                  favorite: true,
                  notes: 'private',
                  chapters: [BackupChapter(url: 'ch', name: '章节')],
                  history: [BackupHistory(url: 'ch', lastRead: 10000 + i)],
                ),
            ],
          ),
        )
        .pipe(backup.openWrite());
    final plan = await workspace.inspectBackup(backup);
    await workspace.restoreBackup(plan);
    await workspace.discardBackup(plan);
    expect(snapshots.single.hasReading, isTrue);
    final list = await workspace.buildPublicReadingList((await workspace.library()).map((entry) => entry.id));
    expect(list.items.map((item) => item.referenceUrl), [null, null, urls.last]);
    expect(list.toPublicShareText(), isNot(contains('private')));
    final sidecar = await workspace.exportSidecar(backup, useSyncKey: true);
    expect(await workspace.lastSidecarExport(), isNull, reason: '仅生成临时侧车，尚未由系统交付');
    final report = await workspace.inspectSidecar(
      sidecar,
      useSyncKey: true,
      expectedBackupSha256: plan.plan.input.sha256,
    );
    expect(report.backupSha256Matches, isTrue);
    await expectLater(
      workspace.restoreSidecar(sidecar, useSyncKey: true, expectedBackupSha256: _hash),
      _error(MangaErrorCode.conflict),
    );
    await workspace.restoreSidecar(sidecar, useSyncKey: true, expectedBackupSha256: _hash, allowHashMismatch: true);
    await workspace.clearHistory();
    expect(snapshots.last.hasReading, isFalse);
    await workspace.clearData();
    expect(snapshots.last.hasReading, isFalse);
    expect(await vault.read(), isNull);
  });
}
