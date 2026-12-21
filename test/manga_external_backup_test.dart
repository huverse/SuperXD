import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:superxd/device/manga_external_storage.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/local/manga_auto_backup.dart';
import 'package:superxd/local/manga_backup_service.dart';
import 'package:superxd/local/manga_database.dart';

void main() {
  late Directory root;
  late Directory base;
  late Directory selected;
  late Directory external;
  late MangaDatabase db;
  late DeviceMangaExternalStorage storage;
  late MangaAutoBackupStore store;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    root = await Directory.systemTemp.createTemp('manga-mirror-');
    addTearDown(() => root.delete(recursive: true));
    base = await Directory(p.join(root.path, 'manga')).create();
    selected = await Directory(p.join(root.path, 'selected')).create();
    external = Directory(p.join(selected.path, 'autobackup'));
    storage = DeviceMangaExternalStorage(
      baseDirectory: base,
      os: CampusOs.other,
      directoryPicker: () async => selected.path,
    );
    db = MangaDatabase(p.join(base.path, 'manga.db'));
    await db.open();
    addTearDown(db.close);
    await db.createCategory('合成分类');
    store = MangaAutoBackupStore(base, externalStorage: storage);
  });

  Future<List<String>> names() => external.list().map((file) => p.basename(file.path)).toList();

  test('仅补写同一绑定的自动备份，不带出私有阶段和其他目录的内容', () async {
    await store.createVerifiedBackup(db, keepCount: 4);
    await storage.pickExternalDirectory();
    await store.resumeMirrors();
    expect(await names(), isEmpty);
    final missing = await selected.rename(p.join(root.path, 'offline'));
    final pending = await store.createVerifiedBackup(db, keepCount: 4);
    expect((await store.list()).first.fileName, pending.fileName);
    final first = selected;
    selected = await Directory(p.join(root.path, 'other')).create();
    await storage.pickExternalDirectory();
    await store.resumeMirrors();
    expect(await Directory(p.join(selected.path, 'autobackup')).list().isEmpty, isTrue);
    selected = await missing.rename(first.path);
    await storage.pickExternalDirectory();
    final reopened = MangaAutoBackupStore(base, externalStorage: storage);
    await reopened.resumeMirrors();
    expect(await names(), [pending.fileName]);
    await File(p.join(external.path, pending.fileName)).delete();
    await reopened.resumeMirrors();
    expect(await names(), isEmpty, reason: '已成功镜像过的文件由用户管理');
  });

  test('手动与自动备份共同轮转，原件同名等长替换和无关文件不删', () async {
    await storage.pickExternalDirectory();
    final first = await store.createVerifiedBackup(db, keepCount: 2);
    final file = File(p.join(external.path, first.fileName));
    final originalTime = await file.lastModified();
    final altered = await file.readAsBytes();
    altered[0] ^= 1;
    await file.writeAsBytes(altered);
    await file.setLastModified(originalTime);
    final unrelated = await File(p.join(external.path, 'auto_1_deadbeef.tachibk')).writeAsString('个人备份');
    final second = await store.createVerifiedBackup(db, keepCount: 2);
    final manual = await MangaBackupService(
      db,
      base,
      Directory(p.join(base.path, 'manga_temp_${sha256.convert(utf8.encode(base.path))}')),
    ).exportBackup(const MangaExportOptions());
    await store.mirrorExport(manual, keepCount: 1);
    expect(await names(), unorderedEquals([first.fileName, p.basename(unrelated.path), p.basename(manual.path)]));
    expect(await file.readAsBytes(), altered);
    expect(await unrelated.readAsString(), '个人备份');
    expect(await File(p.join(external.path, p.basename(manual.path))).readAsBytes(), await manual.readAsBytes());
    expect((await store.list()).first.fileName, second.fileName);
    final third = await store.createVerifiedBackup(db, keepCount: 1);
    expect(await names(), unorderedEquals([first.fileName, p.basename(unrelated.path), third.fileName]));
  });

  test('镜像写入失败不影响私有备份，补写前核对私有摘要，外部同名文件不覆盖', () async {
    await storage.pickExternalDirectory();
    final moved = await external.rename(p.join(selected.path, '保留'));
    final blocked = await File(external.path).writeAsString('不应覆盖');
    final first = await store.createVerifiedBackup(db, keepCount: 2);
    final second = await store.createVerifiedBackup(db, keepCount: 2);
    expect(await blocked.readAsString(), '不应覆盖');
    expect(await store.list(), hasLength(2));
    await blocked.delete();
    await moved.rename(external.path);
    final conflict = await File(p.join(external.path, first.fileName)).writeAsString('用户原件');
    final changed = File(p.join(base.path, 'autobackup', second.fileName));
    await changed.writeAsBytes(List.filled(second.bytes, 0));
    await store.resumeMirrors();
    expect(await names(), [first.fileName]);
    expect(await conflict.readAsString(), '用户原件');
    await store.createVerifiedBackup(db, keepCount: 1);
    expect(await conflict.readAsString(), '用户原件');
  });
}
