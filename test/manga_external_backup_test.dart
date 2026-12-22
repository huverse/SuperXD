import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:superxd/device/manga_external_storage.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_maintenance_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_storage_location.dart';
import 'package:superxd/gateway/manga/manga_gateway_workspace.dart';
import 'package:superxd/local/manga_auto_backup.dart';
import 'package:superxd/local/manga_backup_service.dart';
import 'package:superxd/local/manga_database.dart';
import 'package:superxd/local/manga_remote_vault.dart';
import 'package:superxd/local/manga_workspace.dart';

import 'manga_backup_support.dart';

// 只让桌面发布时的读取少一个字节，源文件和此前算出的摘要保持真实。
final class _ShortReadFile extends Fake implements File {
  _ShortReadFile(this.source);
  final File source;
  bool read = false;

  @override
  String get path => source.path;
  @override
  File get absolute => source.absolute;
  @override
  Future<String> resolveSymbolicLinks() => source.resolveSymbolicLinks();
  @override
  Future<int> length() => source.length();
  @override
  Stream<List<int>> openRead([int? start, int? end]) {
    read = true;
    return source.openRead(start, end! - 1);
  }
}

final class _ShortReadStorage extends _WriteFault {
  _ShortReadStorage(super.storage);
  late final _ShortReadFile file;

  @override
  Future<void> writeFile(List<String> relativePath, File sourceFile) {
    file = _ShortReadFile(sourceFile);
    return storage.writeFile(relativePath, file);
  }
}

final class _RenameStorage<T extends MangaPublishOverrides> extends _WriteFault {
  _RenameStorage(super.storage, this.script);
  final T script;
  Object? failure;

  @override
  Future<void> writeFile(List<String> relativePath, File sourceFile) async {
    try {
      await IOOverrides.runWithIOOverrides(() => storage.writeFile(relativePath, sourceFile), script);
    } catch (error) {
      failure = error;
      rethrow;
    }
  }
}

final class _WriteFault extends Fake implements MangaExternalStoragePort, MangaExternalStatPort {
  _WriteFault(this.storage, {this.blockIndex, this.unreadable, this.conflict = false});
  final DeviceMangaExternalStorage storage;
  final Directory? blockIndex;
  final String? unreadable;
  final bool conflict;
  final reads = <String>[];
  final deletions = <String>[];

  @override
  Future<MangaStorageLocation> currentLocation() => storage.currentLocation();

  @override
  Future<bool> exists(List<String> relativePath) async {
    if (relativePath.last == unreadable) throw const FileSystemException('外部目录暂不可查');
    return storage.exists(relativePath);
  }

  @override
  Future<MangaExternalEntry?> statEntry(List<String> relativePath) => storage.statEntry(relativePath);

  @override
  Future<File> materializeFile(
    List<String> relativePath,
    Directory cacheDir, {
    int? expectedSize,
    int? expectedModifiedMs,
  }) {
    reads.add(relativePath.last);
    if (relativePath.last == unreadable) throw const FileSystemException('外部副本暂不可读');
    return storage.materializeFile(
      relativePath,
      cacheDir,
      expectedSize: expectedSize,
      expectedModifiedMs: expectedModifiedMs,
    );
  }

  @override
  Future<void> deleteEntry(List<String> relativePath) {
    deletions.add(relativePath.last);
    return storage.deleteEntry(relativePath);
  }

  @override
  Future<void> writeFile(List<String> relativePath, File sourceFile) async {
    // 模拟用户在判空之后放入内容相同的原件，第二次写入应被真实目录拒绝。
    if (conflict) {
      await storage.writeFile(relativePath, sourceFile);
      await blockIndex?.create();
    }
    await storage.writeFile(relativePath, sourceFile);
    if (unreadable != null) return;
    final blocker = blockIndex;
    if (blocker == null) throw StateError('写入后回执丢失');
    await blocker.create();
  }
}

// 记录原生落盘到 Dart 提升意图之间的磁盘快照，重建无法被 catch 捕获的进程中断。
final class _InterruptedWrite extends _WriteFault {
  _InterruptedWrite(super.storage, this.index);
  final File index;
  late String before;
  late String staged;

  @override
  Future<void> writeFile(List<String> relativePath, File sourceFile) async {
    await storage.writeFile(relativePath, sourceFile);
    before = await index.readAsString();
    staged = await File('${index.path}.intent').readAsString();
  }

  Future<void> restoreSnapshot() async {
    await index.writeAsString(before);
    await File('${index.path}.intent').writeAsString(staged);
  }
}

void main() {
  final messenger = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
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

  Future<List<String>> names([Directory? folder]) =>
      (folder ?? external).list().map((file) => p.basename(file.path)).toList();

  File mirrorIndex() => File(p.join(base.path, 'autobackup', 'mirrors.json'));

  Future<Map<String, Object?>> singleMirrorTarget() async {
    final index = jsonDecode(await mirrorIndex().readAsString()) as Map<String, Object?>;
    return (index['targets'] as List<Object?>).single as Map<String, Object?>;
  }

  Future<File> export() => MangaBackupService(
    db,
    base,
    Directory(p.join(base.path, 'manga_temp_${sha256.convert(utf8.encode(base.path))}')),
  ).exportBackup(const MangaExportOptions());

  test('手动镜像区分未绑定、同名跳过和写入前无法登记，均不碰已有文件', () async {
    final first = await export();
    expect(await store.mirrorExport(first, keepCount: 1), MangaBackupMirrorResult.unbound);
    await storage.pickExternalDirectory();
    // 同名同摘要的用户原件也不能认领。
    await first.copy(p.join(external.path, p.basename(first.path)));
    expect(await store.mirrorExport(first, keepCount: 1), MangaBackupMirrorResult.notWritten);
    final blocker = await Directory('${mirrorIndex().path}.tmp').create(recursive: true);
    final second = await export();
    expect(await store.mirrorExport(second, keepCount: 1), MangaBackupMirrorResult.notWritten);
    expect(await names(), [p.basename(first.path)]);
    await blocker.delete();
    expect(await store.mirrorExport(second, keepCount: 1), MangaBackupMirrorResult.written);
    expect(await names(), unorderedEquals([p.basename(first.path), p.basename(second.path)]));
  });

  test('判空后同名文件抢先落地，写入明确冲突不认领也不轮换用户原件', () async {
    await storage.pickExternalDirectory();
    final manual = await export();
    final race = MangaAutoBackupStore(base, externalStorage: _WriteFault(storage, conflict: true));
    expect(await race.mirrorExport(manual, keepCount: 1), MangaBackupMirrorResult.notWritten);
    await store.resumeMirrors(keepCount: 1);
    final next = await store.createVerifiedBackup(db, keepCount: 1);
    expect(await names(), unorderedEquals([p.basename(manual.path), next.fileName]));
  });

  test('Linux 自动补写末次判空后放入用户原件，系统独占发布拒绝覆盖，重启和轮换都不认领', () async {
    final location = (await storage.pickExternalDirectory())!;
    final refused = _RenameStorage(storage, MangaRenameOverrides(MangaRenameFault.refused));
    final initial = MangaAutoBackupStore(base, externalStorage: refused);
    final entry = await initial.createVerifiedBackup(db, keepCount: 1);
    expect(refused.failure, isA<MangaExternalWriteNotPublished>());
    expect((await singleMirrorTarget())['pending'], [entry.fileName]);
    final race = MangaLateOriginal();
    final port = _RenameStorage(storage, race);
    await MangaAutoBackupStore(base, externalStorage: port).resumeMirrors(keepCount: 1);
    expect(port.failure, isA<MangaException>().having((error) => error.code, 'code', MangaErrorCode.conflict));
    expect(race.original.path, p.join(external.path, entry.fileName));
    expect(sha256.convert(race.bytes).toString(), isNot(entry.sha256));
    expect(await race.original.readAsBytes(), race.bytes);
    expect(await names(), [entry.fileName]);
    expect(await mirrorIndex().readAsString(), isNot(contains(entry.fileName)));
    expect(await File('${mirrorIndex().path}.intent').exists(), isFalse);
    final reopened = MangaAutoBackupStore(base, externalStorage: storage);
    await reopened.resumeMirrors(keepCount: 1);
    expect(await reopened.backupWarningRevision(location), isNull);
    expect(await mirrorIndex().readAsString(), isNot(contains(entry.fileName)));
    final next = await reopened.createVerifiedBackup(db, keepCount: 1);
    expect(await names(), unorderedEquals([entry.fileName, next.fileName]));
    expect(await race.original.readAsBytes(), race.bytes);
    expect(await mirrorIndex().readAsString(), isNot(contains(entry.fileName)));
  }, skip: !Platform.isLinux);

  test('桌面独占发布重名且暂存目录清理失败，保留额外副本提醒，重启和轮换都不认领同摘要原件', () async {
    final location = (await storage.pickExternalDirectory())!;
    final source = await export();
    final name = p.basename(source.path);
    final race = MangaLateOriginal(blockCleanup: true);
    final port = _RenameStorage(storage, race);
    final writer = MangaAutoBackupStore(base, externalStorage: port);
    expect(
      await writer.mirrorExport(source, keepCount: 1, holdForDelivery: true),
      MangaBackupMirrorResult.unconfirmed,
    );
    expect(port.failure, isA<MangaExternalWriteUnconfirmed>());
    expect(race.original.path, p.join(external.path, name));
    expect(race.bytes, await source.readAsBytes());
    expect(await names(race.extra.parent), ['extra.tachibk'], reason: '原位 entry 已回收，暂存目录因非空而无法删除');
    expect(await race.extra.readAsBytes(), race.bytes);
    expect(await File('${mirrorIndex().path}.intent').exists(), isFalse);
    final warning = await writer.backupWarningRevision(location);
    expect(warning, isNotEmpty);
    final reopened = MangaAutoBackupStore(base, externalStorage: storage);
    await reopened.resumeMirrors(keepCount: 1);
    final next = await reopened.createVerifiedBackup(db, keepCount: 1);
    expect(await reopened.backupWarningRevision(location), warning);
    final target = await singleMirrorTarget();
    expect(target['unconfirmed'], [name]);
    expect(target['pending'], isEmpty);
    expect(target['unknown'], isEmpty);
    expect((target['written'] as List<Object?>).single, [next.fileName, next.sha256, next.bytes]);
    expect(await race.original.readAsBytes(), race.bytes);
    expect(await race.extra.readAsBytes(), race.bytes);
  });

  test('设备层在暂存前拒绝不允许的私有源，重启后不能认领同摘要原件', () async {
    await storage.pickExternalDirectory();
    final manual = await export();
    final name = p.basename(manual.path);
    final misplaced = await manual.copy(p.join(base.path, name));
    expect(await store.mirrorExport(misplaced, keepCount: 1), MangaBackupMirrorResult.notWritten);
    expect(await File('${mirrorIndex().path}.intent').exists(), isFalse);
    expect(await mirrorIndex().readAsString(), isNot(contains(name)));
    final original = await manual.copy(p.join(external.path, name));
    final reopened = MangaAutoBackupStore(base, externalStorage: storage);
    await reopened.resumeMirrors(keepCount: 1);
    await reopened.createVerifiedBackup(db, keepCount: 1);
    expect(await original.readAsBytes(), await manual.readAsBytes());
    expect(await mirrorIndex().readAsString(), isNot(contains(name)));
  });

  for (final os in [CampusOs.android, CampusOs.ios, CampusOs.ohos]) {
    test('${os.wireName} 通道拒写同名文件后清单更新失败，交付、重启与轮换均不认领原件', () async {
      const channel = MethodChannel('superxd/manga_storage');
      final location = await storage.pickExternalDirectory();
      final manual = await export();
      final name = p.basename(manual.path);
      final original = File(p.join(external.path, name));
      final blocker = Directory('${mirrorIndex().path}.tmp');
      final calls = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        switch (call.method) {
          case 'currentLocation':
            return {
              'mode': 'external', 'displayPath': '合成目录', 'bindingId': location!.bindingId, 'available': true,
            };
          case 'exists':
            return false;
          case 'writeFile':
            await manual.copy(original.path);
            await blocker.create();
            throw PlatformException(code: 'STORAGE_CONFLICT');
          default:
            fail('未预期的目录操作 ${call.method}');
        }
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final native = DeviceMangaExternalStorage(baseDirectory: base, os: os);
      final race = MangaAutoBackupStore(base, externalStorage: native);
      expect(
        await race.mirrorExport(manual, keepCount: 1, holdForDelivery: true),
        MangaBackupMirrorResult.notWritten,
      );
      expect(await race.finishDelivery(manual, keepCount: 1), MangaBackupMirrorResult.unknown);
      expect(calls, ['currentLocation', 'exists', 'writeFile']);
      expect(await mirrorIndex().readAsString(), isNot(contains(name)));
      await blocker.delete();
      await store.resumeMirrors(keepCount: 1);
      final next = await store.createVerifiedBackup(db, keepCount: 1);
      expect(await names(), unorderedEquals([name, next.fileName]));
      expect(await original.readAsBytes(), await manual.readAsBytes());
      expect(await mirrorIndex().readAsString(), isNot(contains(name)));
    });
  }

  for (final (os, stage, manual, fault) in [
    for (final manual in [true, false]) ...[
      (CampusOs.android, 'Android 末次判空 EXTRA_LOADING', manual, null),
      (CampusOs.ios, 'iOS 暂存复制失败', manual, null),
      (CampusOs.ohos, '鸿蒙暂存复制失败', manual, null),
      (CampusOs.other, '桌面暂存复制短读', manual, null),
      for (final (os, label) in [
        (CampusOs.android, 'Android'),
        (CampusOs.ios, 'iOS'),
        (CampusOs.ohos, '鸿蒙'),
        (CampusOs.other, '桌面'),
      ]) ...[
        (os, '$label 改名异常后确认原位暂存已删除且目标不存在', manual, MangaRenameFault.refused),
        (os, '$label 改名异常后原位暂存回收失败', manual, MangaRenameFault.cleanup),
      ],
    ],
  ]) {
    test('$stage，${manual ? "手动" : "自动"}副本重启轮换不认领随后同步的同摘要原件', () async {
      const channel = MethodChannel('superxd/manga_storage');
      final location = (await storage.pickExternalDirectory())!;
      final old = await store.createVerifiedBackup(db, keepCount: 1);
      final intent = File('${mirrorIndex().path}.intent');
      final isolated = fault == MangaRenameFault.cleanup;
      final calls = <String>[];
      late final File source;
      String? nativeSource;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        switch (call.method) {
          case 'currentLocation':
            return {'mode': 'external', 'displayPath': '合成目录', 'bindingId': location.bindingId, 'available': true};
          case 'exists':
            return false;
          case 'writeFile':
            final path = call.arguments['sourcePath'] as String;
            nativeSource = path;
            final name = p.basename(path);
            expect(call.arguments['relativePath'], ['autobackup', name]);
            expect(await intent.readAsString(), contains(name));
            throw PlatformException(code: isolated ? 'STORAGE_UNCONFIRMED' : 'STORAGE_NOT_PUBLISHED');
          default:
            fail('未预期的目录操作 ${call.method}');
        }
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final MangaExternalStoragePort port = switch (os) {
        CampusOs.other => fault == null
            ? _ShortReadStorage(storage)
            : _RenameStorage(storage, MangaRenameOverrides(fault)),
        _ => DeviceMangaExternalStorage(baseDirectory: base, os: os),
      };
      final writer = MangaAutoBackupStore(base, externalStorage: port);
      if (manual) {
        source = await export();
        expect(
          await writer.mirrorExport(source, keepCount: 1, holdForDelivery: true),
          isolated ? MangaBackupMirrorResult.unconfirmed : MangaBackupMirrorResult.notWritten,
        );
      } else {
        final entry = await writer.createVerifiedBackup(db, keepCount: 1);
        source = File(p.join(base.path, 'autobackup', entry.fileName));
      }
      final name = p.basename(source.path);
      final bytes = await source.readAsBytes();
      final remaining = <String>[];
      if (port is _RenameStorage<MangaRenameOverrides>) {
        expect(port.script.attempts, 1);
        expect(port.script.cleanups, 1);
        expect(calls, isEmpty);
        if (isolated) {
          final folder = (await names()).singleWhere((item) => item.startsWith('.superxd-'));
          expect(await File(p.join(external.path, folder, 'entry')).readAsBytes(), bytes);
          remaining.add(folder);
        }
      } else if (port is _ShortReadStorage) {
        expect(port.file.path, source.path);
        expect(port.file.read, isTrue);
        expect(calls, isEmpty);
      } else {
        expect(calls, ['currentLocation', 'exists', 'writeFile']);
        expect(nativeSource, source.path);
      }
      expect(await intent.exists(), isFalse);
      final target = await singleMirrorTarget();
      expect(target['pending'], [if (!manual && !isolated) name]);
      expect(target['unconfirmed'], isolated ? [name] : isNull);
      expect(target['unknown'], isEmpty);
      expect((target['written'] as List<Object?>).single, [old.fileName, old.sha256, old.bytes]);
      expect(await names(), unorderedEquals([old.fileName, ...remaining]));
      final original = await File(p.join(external.path, name)).writeAsBytes(bytes);
      if (manual) {
        expect(await writer.finishDelivery(source, keepCount: 1), MangaBackupMirrorResult.unknown);
        if (!isolated) expect(await mirrorIndex().readAsString(), isNot(contains(name)));
      }
      Future<void> expectUnclaimed() async {
        final index = await singleMirrorTarget();
        expect(index['unconfirmed'], isolated ? [name] : isNull);
        for (final key in ['pending', 'unknown', 'written']) {
          expect(jsonEncode(index[key]), isNot(contains(name)));
        }
      }

      final reopened = MangaAutoBackupStore(base, externalStorage: storage);
      await reopened.resumeMirrors(keepCount: 1);
      expect(await reopened.backupWarningRevision(location), isolated ? isNotEmpty : isNull);
      await expectUnclaimed();
      expect(await names(), unorderedEquals([old.fileName, name, ...remaining]));
      final next = await reopened.createVerifiedBackup(db, keepCount: 1);
      expect(await names(), unorderedEquals([name, next.fileName, ...remaining]));
      expect(await original.readAsBytes(), bytes);
      await expectUnclaimed();
    });
  }

  for (final recovered in [true, false]) {
    test('Android 另名副本${recovered ? "已回收" : "回收未确认"}后重启不按请求名认领同摘要原件', () async {
      const channel = MethodChannel('superxd/manga_storage');
      final location = (await storage.pickExternalDirectory())!;
      final source = await export();
      final name = p.basename(source.path);
      final original = File(p.join(external.path, name));
      final extra = File(p.join(external.path, '${p.basenameWithoutExtension(name)} (1).tachibk'));
      messenger.setMockMethodCallHandler(channel, (call) async {
        switch (call.method) {
          case 'currentLocation':
            return {'mode': 'external', 'displayPath': '合成目录', 'bindingId': location.bindingId, 'available': true};
          case 'exists':
            return false;
          case 'writeFile':
            await source.copy(original.path);
            await source.copy(extra.path);
            if (recovered) await extra.delete();
            throw PlatformException(code: recovered ? 'STORAGE_CONFLICT' : 'STORAGE_UNCONFIRMED');
          default:
            fail('未预期的目录操作 ${call.method}');
        }
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final native = DeviceMangaExternalStorage(baseDirectory: base, os: CampusOs.android);
      final writer = MangaAutoBackupStore(base, externalStorage: native);
      expect(
        await writer.mirrorExport(source, keepCount: 1, holdForDelivery: true),
        recovered ? MangaBackupMirrorResult.notWritten : MangaBackupMirrorResult.unconfirmed,
      );
      await store.resumeMirrors(keepCount: 1);
      final warning = await store.backupWarningRevision(location);
      expect(warning, recovered ? isNull : isNotEmpty);
      final next = await store.createVerifiedBackup(db, keepCount: 1);
      expect(await names(), unorderedEquals([name, if (!recovered) p.basename(extra.path), next.fileName]));
      expect(await original.readAsBytes(), await source.readAsBytes());
      if (!recovered) expect(await extra.readAsBytes(), await source.readAsBytes());
    });
  }

  test('自动镜像同名拒写后磁盘不可更新，残留待补记录也不能认领用户文件', () async {
    await storage.pickExternalDirectory();
    final blocker = Directory('${mirrorIndex().path}.tmp');
    final race = MangaAutoBackupStore(base, externalStorage: _WriteFault(storage, conflict: true, blockIndex: blocker));
    final entry = await race.createVerifiedBackup(db, keepCount: 1);
    await blocker.delete();
    final original = File(p.join(external.path, entry.fileName));
    expect((await sha256.bind(original.openRead()).first).toString(), entry.sha256);
    await store.resumeMirrors(keepCount: 1);
    expect(await mirrorIndex().readAsString(), isNot(contains(entry.fileName)));
    final next = await store.createVerifiedBackup(db, keepCount: 1);
    expect(await names(), unorderedEquals([entry.fileName, next.fileName]));
  });

  test('旧版未区分拒写的 unknown 经换绑和重启后仍不能认领同名同摘要原件', () async {
    final first = selected;
    final location = await storage.pickExternalDirectory();
    final source = await export();
    final name = p.basename(source.path);
    final original = await source.copy(p.join(external.path, name));
    final bytes = await source.readAsBytes();
    await mirrorIndex().parent.create(recursive: true);
    await mirrorIndex().writeAsString(jsonEncode({
      'version': 2,
      'targets': [
        {
          'target': sha256.convert(utf8.encode(location!.bindingId!)).toString(),
          'keep': 1,
          'pending': <String>[],
          'unknown': [
            [name, sha256.convert(bytes).toString(), bytes.length],
          ],
          'written': <Object>[],
        },
      ],
    }));
    selected = await Directory(p.join(root.path, 'other')).create();
    await storage.pickExternalDirectory();
    await store.createVerifiedBackup(db, keepCount: 1);
    selected = first;
    await storage.pickExternalDirectory();
    final reopened = MangaAutoBackupStore(base, externalStorage: storage);
    await reopened.resumeMirrors(keepCount: 1);
    expect(await mirrorIndex().readAsString(), isNot(contains(name)));
    final next = await reopened.createVerifiedBackup(db, keepCount: 1);
    expect(await names(), unorderedEquals([name, next.fileName]));
    expect(await original.readAsBytes(), bytes);
  });

  for (final lostReceipt in [true, false]) {
    test('手动镜像${lostReceipt ? '回执丢失' : '写入后更新清单失败'}，源文件清理后仍可认领和轮换', () async {
      await storage.pickExternalDirectory();
      final blocker = lostReceipt ? null : Directory('${mirrorIndex().path}.tmp');
      final faulty = MangaAutoBackupStore(base, externalStorage: _WriteFault(storage, blockIndex: blocker));
      final source = await export();
      final name = p.basename(source.path);
      expect(
        await faulty.mirrorExport(source, keepCount: 1),
        lostReceipt ? MangaBackupMirrorResult.unknown : MangaBackupMirrorResult.indexFailed,
      );
      final expected = await source.readAsBytes();
      await source.delete();
      expect(await mirrorIndex().readAsString(), contains(sha256.convert(expected).toString()));
      await blocker?.delete();
      final reopened = MangaAutoBackupStore(base, externalStorage: storage);
      await reopened.resumeMirrors(keepCount: 1);
      expect(await File(p.join(external.path, name)).readAsBytes(), expected);
      final next = await reopened.createVerifiedBackup(db, keepCount: 1);
      expect(await names(), [next.fileName]);
    });
  }

  test('交付复核通过后正式清单登记失败，尚未轮换且重启可重新核对', () async {
    await storage.pickExternalDirectory();
    final old = await store.createVerifiedBackup(db, keepCount: 1);
    final port = _WriteFault(storage, blockIndex: Directory('${mirrorIndex().path}.tmp'));
    final writer = MangaAutoBackupStore(base, externalStorage: port);
    final source = await export();
    final name = p.basename(source.path);
    expect(await writer.mirrorExport(source, keepCount: 1, holdForDelivery: true), MangaBackupMirrorResult.unknown);
    expect(await writer.finishDelivery(source, keepCount: 1), MangaBackupMirrorResult.indexFailed);
    expect(port.reads, [name]);
    expect(port.deletions, isEmpty);
    final target = await singleMirrorTarget();
    final bytes = await source.readAsBytes();
    expect((target['unknown'] as List<Object?>).single, [name, sha256.convert(bytes).toString(), bytes.length]);
    expect((target['written'] as List<Object?>).single, [old.fileName, old.sha256, old.bytes]);
    expect(await names(), unorderedEquals([name, old.fileName]));
    await port.blockIndex!.delete();
    await store.resumeMirrors(keepCount: 1);
    expect(await names(), [name]);
    expect((await singleMirrorTarget())['unknown'], isEmpty);
  });

  for (final rotation in [false, true]) {
    test('${rotation ? "轮换复验" : "交付首次复核"}截空且清单保存受阻，放回同摘要原件后重启轮换不恢复认领', () async {
      final location = (await storage.pickExternalDirectory())!;
      final old = await store.createVerifiedBackup(db, keepCount: 1);
      final blocker = Directory('${mirrorIndex().path}.tmp');
      final revoked = File(p.join(mirrorIndex().parent.path, 'mirrors.revoked'));
      final port = MangaRotationStorage(storage, external, MangaRotationFault.truncated, blockIndex: blocker);
      final writer = MangaAutoBackupStore(base, externalStorage: port);
      final source = await export();
      final name = p.basename(source.path);
      final bytes = await source.readAsBytes();
      final file = File(p.join(external.path, name));
      expect(await writer.mirrorExport(source, keepCount: 1, holdForDelivery: true), MangaBackupMirrorResult.unknown);
      if (!rotation) {
        await file.writeAsBytes(const <int>[], flush: true);
        await blocker.create();
      }
      expect(await writer.finishDelivery(source, keepCount: 1), MangaBackupMirrorResult.unverified);
      expect(await file.length(), 0);
      expect(port.manualReads, rotation ? 1 : 0);
      expect(port.deletions, isEmpty);
      expect(await blocker.exists(), isTrue);
      final stale = await singleMirrorTarget();
      final copies = stale[rotation ? 'written' : 'unknown'] as List<Object?>;
      expect(copies.first, [name, sha256.convert(bytes).toString(), bytes.length]);
      expect((stale['written'] as List<Object?>).last, [old.fileName, old.sha256, old.bytes]);
      final marker = await revoked.readAsString();
      expect(marker, contains(sha256.convert(utf8.encode(location.bindingId!)).toString()));
      expect(marker, contains(name));
      // 写入仍受阻时反复恢复也不能丢掉撤销记录。
      await MangaAutoBackupStore(base, externalStorage: storage).resumeMirrors(keepCount: 1);
      expect(await revoked.readAsString(), marker);
      expect(await singleMirrorTarget(), stale);
      await blocker.delete();
      await source.copy(file.path);
      final observer = _WriteFault(storage);
      await MangaAutoBackupStore(base, externalStorage: observer).resumeMirrors(keepCount: 1);
      expect(observer.reads, isEmpty);
      expect(observer.deletions, isEmpty);
      expect(await revoked.exists(), isFalse);
      expect(await mirrorIndex().readAsString(), isNot(contains(name)));
      expect(await names(), unorderedEquals([name, old.fileName]));
      final reopened = MangaAutoBackupStore(base, externalStorage: storage);
      final next = await reopened.createVerifiedBackup(db, keepCount: 1);
      expect(await names(), unorderedEquals([name, next.fileName]));
      expect(await file.readAsBytes(), bytes);
      expect(await mirrorIndex().readAsString(), isNot(contains(name)));
    });
  }

  test('待淘汰副本截空且轮换清单保存受阻，恢复时只撤对应绑定的旧认领', () async {
    final first = selected;
    await storage.pickExternalDirectory();
    final source = await export();
    final name = p.basename(source.path);
    final original = File(p.join(external.path, name));
    expect(await store.mirrorExport(source, keepCount: 2), MangaBackupMirrorResult.written);
    final recent = await export();
    expect(await store.mirrorExport(recent, keepCount: 2), MangaBackupMirrorResult.written);
    selected = await Directory(p.join(root.path, 'other')).create();
    await storage.pickExternalDirectory();
    final other = Directory(p.join(selected.path, 'autobackup'));
    expect(await store.mirrorExport(source, keepCount: 2), MangaBackupMirrorResult.written);
    final second = selected;
    selected = first;
    await storage.pickExternalDirectory();
    final blocker = Directory('${mirrorIndex().path}.tmp');
    final port = MangaRotationStorage(storage, external, MangaRotationFault.truncated, blockIndex: blocker);
    // 较新的手动副本先查两次，第三次查询才截空待淘汰项。
    await MangaAutoBackupStore(base, externalStorage: port).resumeMirrors(keepCount: 1);
    expect(await original.length(), 0);
    expect(port.deletions, isEmpty);
    await blocker.delete();
    await source.copy(original.path);
    selected = second;
    await storage.pickExternalDirectory();
    final reopened = MangaAutoBackupStore(base, externalStorage: storage);
    final next = await reopened.createVerifiedBackup(db, keepCount: 1);
    expect(await names(other), [next.fileName]);
    selected = first;
    await storage.pickExternalDirectory();
    final last = await reopened.createVerifiedBackup(db, keepCount: 1);
    expect(await names(), unorderedEquals([name, last.fileName]));
    expect(await original.readAsBytes(), await source.readAsBytes());
    expect(await mirrorIndex().readAsString(), isNot(contains(name)));
  });

  test('批量核对中缺失、等长损坏后仍有有效项，清单写入失败不丢先前的撤销记录', () async {
    await storage.pickExternalDirectory();
    final sources = [await export(), await export(), await export()];
    for (final source in sources) {
      expect(await store.mirrorExport(source, keepCount: 3, holdForDelivery: true), MangaBackupMirrorResult.unknown);
    }
    final copies = [for (final source in sources) File(p.join(external.path, p.basename(source.path)))];
    await copies.first.delete();
    final altered = await copies[1].readAsBytes();
    altered[0] ^= 1;
    await copies[1].writeAsBytes(altered, flush: true);
    final blocker = await Directory('${mirrorIndex().path}.tmp').create();
    await MangaAutoBackupStore(base, externalStorage: storage).resumeMirrors(keepCount: 3);
    expect((await singleMirrorTarget())['unknown'], hasLength(3));
    await blocker.delete();
    for (var i = 0; i < 2; i++) {
      await sources[i].copy(copies[i].path);
    }
    final reopened = MangaAutoBackupStore(base, externalStorage: storage);
    await reopened.resumeMirrors(keepCount: 1);
    final target = await singleMirrorTarget();
    expect(target['unknown'], isEmpty);
    final written = (target['written'] as List<Object?>).cast<List<Object?>>();
    expect(written.single.first, p.basename(copies.last.path));
    final next = await reopened.createVerifiedBackup(db, keepCount: 1);
    expect(await names(), unorderedEquals([p.basename(copies[0].path), p.basename(copies[1].path), next.fileName]));
    for (var i = 0; i < 2; i++) {
      expect(await copies[i].readAsBytes(), await sources[i].readAsBytes());
    }
  });

  test('撤销保护无法落盘时不启动外部复核与删除，恢复后再按原清单核对', () async {
    await storage.pickExternalDirectory();
    final old = await store.createVerifiedBackup(db, keepCount: 1);
    final source = await export();
    final name = p.basename(source.path);
    expect(await store.mirrorExport(source, keepCount: 1, holdForDelivery: true), MangaBackupMirrorResult.unknown);
    final blocker = await Directory(p.join(mirrorIndex().parent.path, 'mirrors.revoked.tmp')).create();
    final observer = _WriteFault(storage);
    final reopened = MangaAutoBackupStore(base, externalStorage: observer);
    await reopened.resumeMirrors(keepCount: 1);
    expect(observer.reads, isEmpty);
    expect(observer.deletions, isEmpty);
    expect((await singleMirrorTarget())['unknown'], hasLength(1));
    expect(await names(), unorderedEquals([old.fileName, name]));
    await blocker.delete();
    await reopened.resumeMirrors(keepCount: 1);
    expect(observer.deletions, [old.fileName]);
    expect(await names(), [name]);
  });

  test('手动镜像丢回执后同名等长文件被替换，核对和轮换不能删除用户原件', () async {
    await storage.pickExternalDirectory();
    final faulty = MangaAutoBackupStore(base, externalStorage: _WriteFault(storage));
    final source = await export();
    expect(await faulty.mirrorExport(source, keepCount: 1), MangaBackupMirrorResult.unknown);
    final copy = File(p.join(external.path, p.basename(source.path)));
    final altered = await copy.readAsBytes();
    altered[0] ^= 1;
    await copy.writeAsBytes(altered);
    await source.delete();
    await store.resumeMirrors(keepCount: 1);
    expect(await mirrorIndex().readAsString(), isNot(contains(p.basename(copy.path))));
    final next = await store.createVerifiedBackup(db, keepCount: 1);
    expect(await names(), unorderedEquals([p.basename(copy.path), next.fileName]));
    expect(await copy.readAsBytes(), altered);
  });

  test('自动镜像丢回执后重启认领，下一轮能淘汰已核对的副本', () async {
    await storage.pickExternalDirectory();
    final faulty = MangaAutoBackupStore(base, externalStorage: _WriteFault(storage));
    final previous = await faulty.createVerifiedBackup(db, keepCount: 1);
    expect(await names(), [previous.fileName]);
    await store.resumeMirrors(keepCount: 1);
    expect(await names(), [previous.fileName]);
    final next = await store.createVerifiedBackup(db, keepCount: 1);
    expect(await names(), [next.fileName]);
  });

  test('在途手动镜像换绑后不能借另一目录同名文件报成功，回到原目录可认领', () async {
    final first = selected;
    await storage.pickExternalDirectory();
    final manual = await export();
    final name = p.basename(manual.path);
    expect(await store.mirrorExport(manual, keepCount: 1, holdForDelivery: true), MangaBackupMirrorResult.unknown);
    selected = await Directory(p.join(root.path, 'other')).create();
    await storage.pickExternalDirectory();
    final other = Directory(p.join(selected.path, 'autobackup'));
    await manual.copy(p.join(other.path, name));
    expect(await store.finishDelivery(manual, keepCount: 1), MangaBackupMirrorResult.unknown);
    await manual.delete();
    final inOther = await store.createVerifiedBackup(db, keepCount: 1);
    selected = first;
    await storage.pickExternalDirectory();
    await store.resumeMirrors(keepCount: 1);
    expect(await names(), [name]);
    final next = await store.createVerifiedBackup(db, keepCount: 1);
    expect(await names(), [next.fileName]);
    expect(await names(other), unorderedEquals([name, inOther.fileName]));
  });

  test('系统交付中断后重开，原绑定按清单认领且在下次轮换时释放', () async {
    await storage.pickExternalDirectory();
    final source = await export();
    await store.mirrorExport(source, keepCount: 1, holdForDelivery: true);
    await store.resumeMirrors(keepCount: 1);
    final auto = await store.createVerifiedBackup(db, keepCount: 1);
    expect(await names(), unorderedEquals([p.basename(source.path), auto.fileName]));
    await source.delete();
    final reopened = MangaAutoBackupStore(base, externalStorage: storage);
    await reopened.resumeMirrors(keepCount: 1);
    expect(await names(), [p.basename(source.path)]);
    final next = await reopened.createVerifiedBackup(db, keepCount: 1);
    expect(await names(), [next.fileName]);
  });

  for (final manual in [true, false]) {
    test('${manual ? "手动" : "自动"}副本原生落盘后只留下 .intent，跨绑定重启保留提醒且永不轮换该文件', () async {
      final first = selected;
      final location = (await storage.pickExternalDirectory())!;
      final fault = _InterruptedWrite(storage, mirrorIndex());
      final writer = MangaAutoBackupStore(base, externalStorage: fault);
      late final String name;
      if (manual) {
        final source = await export();
        name = p.basename(source.path);
        await writer.mirrorExport(source, keepCount: 1, holdForDelivery: true);
        await source.delete();
      } else {
        name = (await writer.createVerifiedBackup(db, keepCount: 1)).fileName;
      }
      final file = File(p.join(external.path, name));
      final expected = await file.readAsBytes();
      await fault.restoreSnapshot();
      selected = await Directory(p.join(root.path, 'other')).create();
      final other = (await storage.pickExternalDirectory())!;
      expect(await store.mirrorExport(await export(), keepCount: 1), MangaBackupMirrorResult.written);
      expect(await store.backupWarningRevision(other), isNull);
      expect(await File('${mirrorIndex().path}.intent').exists(), isFalse);
      selected = first;
      await storage.pickExternalDirectory();
      await db.close();
      final reopened = await openLocalMangaWorkspace(base, externalStorage: storage);
      addTearDown(reopened.close);
      await reopened.moduleSettings();
      final revision = (await reopened.storageLocation()).backupWarningRevision;
      expect(revision, isNotEmpty);
      expect(revision, await store.backupWarningRevision(location));
      final data = jsonDecode(await mirrorIndex().readAsString()) as Map<String, Object?>;
      final targets = (data['targets'] as List<Object?>).cast<Map<String, Object?>>();
      final isolated = targets.singleWhere((row) => row['unconfirmed'] != null);
      expect(isolated['unconfirmed'], [name]);
      for (final key in ['pending', 'unknown', 'written']) {
        expect(isolated[key], isEmpty);
      }
      await expectLater(reopened.acknowledgeBackupWarning('stale'), throwsStateError);
      expect((await reopened.storageLocation()).backupWarningRevision, revision);
      await reopened.acknowledgeBackupWarning(revision!);
      expect((await reopened.storageLocation()).backupWarningRevision, isNull);
      await reopened.updateMaintenancePreferences((prefs) => prefs.copyWith(backupKeepCount: 1));
      await reopened.createAutoBackupNow();
      final next = await reopened.createAutoBackupNow();
      expect(await names(), unorderedEquals([name, next.fileName]));
      expect(await file.readAsBytes(), expected);
    });
  }

  test('意图隔离写盘失败时保留原意图，恢复只隔离新增项，不影响已在正式清单中的待核对项', () async {
    final location = (await storage.pickExternalDirectory())!;
    final fault = _InterruptedWrite(storage, mirrorIndex());
    final writer = MangaAutoBackupStore(base, externalStorage: fault);
    final first = await export();
    final second = await export();
    await writer.mirrorExport(first, keepCount: 1, holdForDelivery: true);
    await writer.mirrorExport(second, keepCount: 1, holdForDelivery: true);
    await fault.restoreSnapshot();
    final blocker = await Directory('${mirrorIndex().path}.tmp').create();
    final intent = File('${mirrorIndex().path}.intent');
    await store.resumeMirrors(keepCount: 1);
    expect(await intent.readAsString(), fault.staged);
    expect(await store.backupWarningRevision(location), isEmpty);
    await blocker.delete();
    await store.resumeMirrors(keepCount: 1);
    expect(await intent.exists(), isFalse);
    expect(await store.backupWarningRevision(location), isNotEmpty);
    final next = await store.createVerifiedBackup(db, keepCount: 1);
    expect(await names(), unorderedEquals([p.basename(second.path), next.fileName]));
  });

  test('绑定满额时未确认提醒不能被新目录挤掉，解除后才可补写', () async {
    final original = selected;
    final location = (await storage.pickExternalDirectory())!;
    final source = await export();
    final fault = _InterruptedWrite(storage, mirrorIndex());
    final writer = MangaAutoBackupStore(base, externalStorage: fault);
    await writer.mirrorExport(source, keepCount: 1, holdForDelivery: true);
    await fault.restoreSnapshot();
    await store.resumeMirrors(keepCount: 1);
    final warning = (await store.backupWarningRevision(location))!;
    expect(warning, isNotEmpty);
    for (var i = 1; i < 16; i++) {
      selected = await Directory(p.join(root.path, 'busy_$i')).create();
      await storage.pickExternalDirectory();
      final unknown = MangaAutoBackupStore(base, externalStorage: _WriteFault(storage));
      expect(await unknown.mirrorExport(source, keepCount: 1), MangaBackupMirrorResult.unknown);
    }
    final last = await Directory(p.join(root.path, 'waiting')).create();
    selected = last;
    final other = (await storage.pickExternalDirectory())!;
    final entry = await store.createVerifiedBackup(db, keepCount: 1);
    expect(entry.mirrorRegistrationFailed, isTrue);
    await expectLater(store.acknowledgeWarning(other, warning), throwsStateError);
    selected = original;
    await storage.pickExternalDirectory();
    expect(await store.backupWarningRevision(location), warning);
    await store.acknowledgeWarning(location, warning);
    selected = last;
    await storage.pickExternalDirectory();
    await store.resumeMirrors(keepCount: 1);
    expect(await names(Directory(p.join(last.path, 'autobackup'))), [entry.fileName]);
    expect(await names(), [p.basename(source.path)]);
  });

  test('只保留一份时手动镜像占满名额，重启后仍补写待处理的自动备份', () async {
    await storage.pickExternalDirectory();
    final missing = await selected.rename(p.join(root.path, 'offline'));
    final pending = await store.createVerifiedBackup(db, keepCount: 1);
    await missing.rename(selected.path);
    final manual = await export();
    expect(await store.mirrorExport(manual, keepCount: 1), MangaBackupMirrorResult.written);
    expect(await names(), [p.basename(manual.path)]);
    await manual.delete();
    await MangaAutoBackupStore(base, externalStorage: storage).resumeMirrors(keepCount: 1);
    expect(await names(), [pending.fileName]);
    final externalFile = File(p.join(external.path, pending.fileName));
    expect((await sha256.bind(externalFile.openRead()).first).toString(), pending.sha256);
  });

  for (final rebind in [false, true]) {
    test('保留份数从 1 改为 2，${rebind ? "换绑重启再选回" : "原目录重启"}补写时仍保留手动副本', () async {
      await db.close();
      final workspace = await openLocalMangaWorkspace(base, externalStorage: storage);
      addTearDown(workspace.close);
      await workspace.pickExternalStorage();
      await workspace.saveMaintenancePreferences(const MangaMaintenancePreferences(backupKeepCount: 1));
      final original = selected;
      final offline = await selected.rename(p.join(root.path, 'offline'));
      final pending = await workspace.createAutoBackupNow();
      await offline.rename(original.path);
      await workspace.createCategory('仅手动包包含的分类');
      final manual = await workspace.exportBackup(const MangaExportOptions(includeNonFavorites: true));
      final name = p.basename(manual.path);
      final bytes = await manual.readAsBytes();
      expect(await names(), [name]);
      expect(sha256.convert(bytes).toString(), isNot(pending.sha256));
      await manual.delete();
      if (rebind) {
        selected = await Directory(p.join(root.path, 'other')).create();
        await workspace.pickExternalStorage();
      }
      await workspace.updateMaintenancePreferences((prefs) => prefs.copyWith(backupKeepCount: 2));
      await workspace.close();
      final reopened = await openLocalMangaWorkspace(base, externalStorage: storage);
      addTearDown(reopened.close);
      await reopened.moduleSettings();
      if (rebind) {
        expect(await names(Directory(p.join(selected.path, 'autobackup'))), isEmpty);
        expect(await names(), [name]);
        selected = original;
        await reopened.pickExternalStorage();
      }
      expect(await names(), unorderedEquals([name, pending.fileName]));
      expect(await File(p.join(external.path, name)).readAsBytes(), bytes);
      expect((await sha256.bind(File(p.join(external.path, pending.fileName)).openRead()).first).toString(),
          pending.sha256);
    });
  }

  for (final fault in ['缺失', '损坏', '读取失败']) {
    test('保留份数从 2 改为 1，最新副本$fault，重启不淘汰旧手动副本', () async {
      await db.close();
      final workspace = await openLocalMangaWorkspace(base, externalStorage: storage);
      addTearDown(workspace.close);
      await workspace.pickExternalStorage();
      await workspace.saveMaintenancePreferences(const MangaMaintenancePreferences(backupKeepCount: 2));
      final source = await workspace.exportBackup(const MangaExportOptions(includeNonFavorites: true));
      final manual = File(p.join(external.path, p.basename(source.path)));
      final bytes = await source.readAsBytes();
      await source.delete();
      await workspace.createCategory('新分类');
      final entry = await workspace.createAutoBackupNow();
      final latest = File(p.join(external.path, entry.fileName));
      final original = await latest.readAsBytes();
      expect(sha256.convert(bytes).toString(), isNot(entry.sha256));
      if (fault == '缺失') {
        await latest.delete();
      } else if (fault == '损坏') {
        final modified = await latest.lastModified();
        final damaged = [...original];
        damaged[0] ^= 1;
        await latest.writeAsBytes(damaged);
        await latest.setLastModified(modified);
      }
      await workspace.updateMaintenancePreferences((prefs) => prefs.copyWith(backupKeepCount: 1));
      await workspace.close();
      final port = _WriteFault(storage, unreadable: fault == '读取失败' ? entry.fileName : null);
      final reopened = await openLocalMangaWorkspace(base, externalStorage: port);
      addTearDown(reopened.close);
      await reopened.moduleSettings();
      expect(port.reads, [if (fault != '缺失') entry.fileName]);
      expect(port.deletions, isEmpty);
      expect(await manual.readAsBytes(), bytes);
      expect(await mirrorIndex().readAsString(), contains(p.basename(manual.path)));
      expect(await latest.exists(), fault != '缺失');
      if (fault == '损坏') expect(await latest.readAsBytes(), isNot(equals(original)));
      await reopened.close();
      if (fault == '读取失败') {
        await store.resumeMirrors(keepCount: 1);
        expect(await names(), [entry.fileName], reason: '恢复可读后才允许轮换');
      }
    });
  }

  for (final fault in MangaRotationFault.values) {
    test('手动交付首次核验通过，轮换时${fault.label}，只按本次副本最终状态报告', () async {
      await storage.pickExternalDirectory();
      final old = await store.createVerifiedBackup(db, keepCount: 1);
      final previous = File(p.join(external.path, old.fileName));
      final before = await previous.readAsBytes();
      final port = MangaRotationStorage(storage, external, fault);
      final writer = MangaAutoBackupStore(base, externalStorage: port);
      final source = await export();
      final name = p.basename(source.path);
      final manual = File(p.join(external.path, name));
      expect(await writer.mirrorExport(source, keepCount: 1, holdForDelivery: true), MangaBackupMirrorResult.unknown);
      expect(await manual.readAsBytes(), await source.readAsBytes());
      expect(port.manualReads, 0);
      final expected = switch (fault) {
        MangaRotationFault.missing || MangaRotationFault.damaged ||
        MangaRotationFault.truncated => MangaBackupMirrorResult.unverified,
        MangaRotationFault.unreadable || MangaRotationFault.unknownSize => MangaBackupMirrorResult.unknown,
        MangaRotationFault.prune => MangaBackupMirrorResult.rotationFailed,
      };
      expect(await writer.finishDelivery(source, keepCount: 1), expected);
      expect(port.manualReads, fault.reads);
      expect(port.deletions, [if (fault == MangaRotationFault.prune) old.fileName]);
      expect(await previous.readAsBytes(), before);
      final target = await singleMirrorTarget();
      expect(target['unknown'], isEmpty);
      final written = (target['written'] as List<Object?>).cast<List<Object?>>();
      expect(written.map((item) => item.first), [
        if (expected != MangaBackupMirrorResult.unverified) name,
        if (fault != MangaRotationFault.prune) old.fileName,
      ]);
      if (fault == MangaRotationFault.missing) {
        expect(await manual.exists(), isFalse);
      } else if (fault == MangaRotationFault.truncated) {
        expect(await manual.length(), 0);
        // 用户放回同名同内容文件也不能恢复已撤销的认领。
        await source.copy(manual.path);
        await store.resumeMirrors(keepCount: 1);
        expect(await previous.readAsBytes(), before);
        await store.createVerifiedBackup(db, keepCount: 1);
        expect(await manual.readAsBytes(), await source.readAsBytes());
        expect(await mirrorIndex().readAsString(), isNot(contains(name)));
      } else if (fault == MangaRotationFault.damaged) {
        expect(await manual.length(), await source.length());
        expect(await manual.readAsBytes(), isNot(equals(await source.readAsBytes())));
      } else {
        expect(await manual.readAsBytes(), await source.readAsBytes());
        await store.resumeMirrors(keepCount: 1);
        if (fault == MangaRotationFault.prune) {
          expect(await previous.readAsBytes(), before, reason: '删除已发出，异常后不得恢复旧认领');
          expect(await mirrorIndex().readAsString(), isNot(contains(old.fileName)));
        } else {
          expect(await names(), [name], reason: '副本恢复可读且大小可核实后才允许淘汰旧副本');
        }
      }
    });
  }

  for (final block in [false, true]) {
    test('轮换实际删除后丢回执，清单${block ? "写入受阻" : "正常保存"}，重启不再认领同名同摘要原件', () async {
      await storage.pickExternalDirectory();
      final old = await store.createVerifiedBackup(db, keepCount: 1);
      final previous = File(p.join(external.path, old.fileName));
      final bytes = await previous.readAsBytes();
      final modified = await previous.lastModified();
      final blocker = Directory('${mirrorIndex().path}.tmp');
      final revoked = File(p.join(mirrorIndex().parent.path, 'mirrors.revoked'));
      final port = MangaRotationStorage(
        storage,
        external,
        MangaRotationFault.prune,
        loseDeleteReceipt: true,
        blockIndex: block ? blocker : null,
      );
      final writer = MangaAutoBackupStore(base, externalStorage: port);
      final manual = await export();
      expect(await writer.mirrorExport(manual, keepCount: 1), MangaBackupMirrorResult.rotationFailed);
      expect(port.deletions, [old.fileName]);
      expect(await previous.exists(), isFalse);
      expect(await revoked.exists(), block);
      if (block) {
        expect(await mirrorIndex().readAsString(), contains(old.fileName));
        expect(await revoked.readAsString(), contains(old.fileName));
      } else {
        expect(await mirrorIndex().readAsString(), isNot(contains(old.fileName)));
      }

      await previous.writeAsBytes(bytes, flush: true);
      await previous.setLastModified(modified);
      final observer = _WriteFault(storage);
      if (block) {
        await MangaAutoBackupStore(base, externalStorage: observer).resumeMirrors(keepCount: 1);
        expect(await revoked.readAsString(), contains(old.fileName));
        await blocker.delete();
      }
      final reopened = MangaAutoBackupStore(base, externalStorage: observer);
      await reopened.resumeMirrors(keepCount: 1);
      expect(observer.reads, isEmpty);
      expect(observer.deletions, isEmpty);
      expect(await revoked.exists(), isFalse);
      expect(await mirrorIndex().readAsString(), isNot(contains(old.fileName)));
      final next = await MangaAutoBackupStore(base, externalStorage: storage).createVerifiedBackup(db, keepCount: 1);
      expect(await names(), unorderedEquals([old.fileName, next.fileName]));
      expect(await previous.readAsBytes(), bytes);
      expect(await mirrorIndex().readAsString(), isNot(contains(old.fileName)));
    });
  }

  for (final fault in [MangaRotationFault.unreadable, MangaRotationFault.unknownSize]) {
    test('待淘汰副本删除前${fault == MangaRotationFault.unreadable ? "读取失败" : "大小未知"}，恢复后仍可复验和轮换', () async {
      await storage.pickExternalDirectory();
      final old = await export();
      final recent = await export();
      for (final source in [old, recent]) {
        expect(await store.mirrorExport(source, keepCount: 2), MangaBackupMirrorResult.written);
      }
      // 保留项完成两次 stat 和一次读取后，故障才命中 prune 分支的旧副本。
      final port = MangaRotationStorage(storage, external, fault);
      await MangaAutoBackupStore(base, externalStorage: port).resumeMirrors(keepCount: 1);
      expect(port.manualReads, fault.reads);
      expect(port.deletions, isEmpty);
      expect((await singleMirrorTarget())['written'], hasLength(2));
      expect(await File(p.join(mirrorIndex().parent.path, 'mirrors.revoked')).exists(), isFalse);
      final observer = _WriteFault(storage);
      await MangaAutoBackupStore(base, externalStorage: observer).resumeMirrors(keepCount: 1);
      expect(observer.deletions, [p.basename(old.path)]);
      expect(await names(), [p.basename(recent.path)]);
    });
  }

  for (final damaged in [false, true]) {
    test('系统交付期间${damaged ? "维护偏好损坏时暂停轮换" : "保留份数从 1 改为 2 时按最新设置轮换"}', () async {
      await db.close();
      final workspace = await openLocalMangaWorkspace(base, externalStorage: storage);
      addTearDown(workspace.close);
      await workspace.pickExternalStorage();
      await workspace.saveMaintenancePreferences(const MangaMaintenancePreferences(backupKeepCount: 1));
      final first = await workspace.createAutoBackupNow();
      final results = <MangaBackupMirrorResult>[];
      final staged = await workspace.stageBackupDelivery(MangaExportOptions(onMirrorResult: results.add));
      final name = p.basename(staged.file.path);
      if (damaged) {
        final writer = await openDatabase(db.dbPath, singleInstance: false);
        try {
          await writer.update('manga_maintenance_pref', {'settings': '{damaged'}, where: 'id=1');
        } finally {
          await writer.close();
        }
      } else {
        await workspace.updateMaintenancePreferences((prefs) => prefs.copyWith(backupKeepCount: 2));
      }
      await staged.finish();
      expect(results, [damaged ? MangaBackupMirrorResult.unknown : MangaBackupMirrorResult.written]);
      expect(await names(), unorderedEquals([first.fileName, name]));
      await workspace.close();
      final reopened = await openLocalMangaWorkspace(base, externalStorage: storage);
      addTearDown(reopened.close);
      await reopened.moduleSettings();
      expect(await names(), unorderedEquals([first.fileName, name]));
    });
  }

  test('单项待补文件暂不可查不阻塞手动镜像，恢复后仍可补写', () async {
    await storage.pickExternalDirectory();
    final missing = await selected.rename(p.join(root.path, 'offline'));
    final pending = await store.createVerifiedBackup(db, keepCount: 2);
    await missing.rename(selected.path);
    final manual = await export();
    final fault = MangaAutoBackupStore(base, externalStorage: _WriteFault(storage, unreadable: pending.fileName));
    expect(await fault.mirrorExport(manual, keepCount: 2), MangaBackupMirrorResult.written);
    expect(await names(), [p.basename(manual.path)]);
    await store.resumeMirrors(keepCount: 2);
    expect(await names(), unorderedEquals([p.basename(manual.path), pending.fileName]));
  });

  test('A 待补写时切到 B 创建备份，切回 A 只恢复 A 的待补项', () async {
    await store.createVerifiedBackup(db, keepCount: 4);
    await storage.pickExternalDirectory();
    await store.resumeMirrors(keepCount: 4);
    expect(await names(), isEmpty);
    final missing = await selected.rename(p.join(root.path, 'offline'));
    final pending = await store.createVerifiedBackup(db, keepCount: 4);
    expect((await store.list()).first.fileName, pending.fileName);
    final first = selected;
    selected = await Directory(p.join(root.path, 'other')).create();
    await storage.pickExternalDirectory();
    await store.resumeMirrors(keepCount: 4);
    final other = Directory(p.join(selected.path, 'autobackup'));
    expect(await other.list().isEmpty, isTrue);
    final inOther = await store.createVerifiedBackup(db, keepCount: 4);
    expect(await names(other), [inOther.fileName]);
    selected = await missing.rename(first.path);
    await storage.pickExternalDirectory();
    final reopened = MangaAutoBackupStore(base, externalStorage: storage);
    await reopened.resumeMirrors(keepCount: 4);
    expect(await names(), [pending.fileName]);
    expect(await names(other), [inOther.fileName]);
    await File(p.join(external.path, pending.fileName)).delete();
    await reopened.resumeMirrors(keepCount: 4);
    expect(await names(), isEmpty, reason: '已成功镜像过的文件由用户管理');
  });

  test('16 个绑定都有待核对项时明确提示登记失败，释放容量后重启只向原绑定补写', () async {
    final first = selected;
    final manual = await export();
    for (var i = 0; i < 16; i++) {
      if (i != 0) selected = await Directory(p.join(root.path, 'busy_$i')).create();
      await storage.pickExternalDirectory();
      // 每个目录各自丢失回执，重启前均不能淘汰。
      final fault = MangaAutoBackupStore(base, externalStorage: _WriteFault(storage));
      expect(await fault.mirrorExport(manual, keepCount: 2), MangaBackupMirrorResult.unknown);
    }
    final full = await mirrorIndex().readAsString();
    expect((jsonDecode(full) as Map<String, Object?>)['targets'], hasLength(16));
    final last = await Directory(p.join(root.path, 'waiting')).create();
    selected = last;
    final destination = Directory(p.join(last.path, 'autobackup'));
    await storage.pickExternalDirectory();
    await db.close();
    final workspace = await openMangaGatewayWorkspace(
      base, externalStorage: storage, network: null, vault: MemoryMangaRemoteVault(),
    );
    addTearDown(workspace.close);
    await workspace.saveMaintenancePreferences(const MangaMaintenancePreferences(autoBackup: true, backupKeepCount: 2));
    final saved = await workspace.createAutoBackupNow();
    expect(saved.mirrorRegistrationFailed, isTrue);
    expect((await workspace.maintenancePreferences()).lastSummary, contains('外部副本登记失败'));
    final run = await workspace.runMaintenanceNow();
    expect(run.lastSummary, contains('已验证私有备份'));
    expect(run.lastSummary, contains('外部副本登记失败'));
    final entries = await workspace.autoBackups();
    expect(entries, hasLength(2));
    expect(entries.every((entry) => entry.mirrorRegistrationFailed), isTrue);
    expect(await mirrorIndex().readAsString(), full);
    expect(await names(destination), isEmpty);
    await workspace.close();

    final reopened = await openLocalMangaWorkspace(base, externalStorage: storage);
    addTearDown(reopened.close);
    await reopened.moduleSettings();
    expect(await mirrorIndex().readAsString(), full);
    expect((await reopened.autoBackups()).every((entry) => entry.mirrorRegistrationFailed), isTrue);
    selected = first;
    await reopened.pickExternalStorage();
    expect(await names(), [p.basename(manual.path)]);
    selected = last;
    await reopened.pickExternalStorage();
    expect(await names(destination), unorderedEquals(entries.map((entry) => entry.fileName)));
    expect((await reopened.autoBackups()).any((entry) => entry.mirrorRegistrationFailed), isFalse);
    expect((jsonDecode(await mirrorIndex().readAsString()) as Map<String, Object?>)['targets'], hasLength(16));
    for (final entry in entries) {
      final copy = File(p.join(destination.path, entry.fileName));
      expect((await sha256.bind(copy.openRead()).first).toString(), entry.sha256);
    }
    await File(p.join(destination.path, saved.fileName)).delete();
    await reopened.pickExternalStorage();
    expect(await names(destination), [entries.first.fileName], reason: '已补写的条目不能重复发布');
  });

  test('旧版单目录清单仍可补写和轮换已登记的外部副本', () async {
    final written = await store.createVerifiedBackup(db, keepCount: 2);
    final pending = await store.createVerifiedBackup(db, keepCount: 2);
    final location = await storage.pickExternalDirectory();
    final directory = p.join(base.path, 'autobackup');
    await storage.writeFile(['autobackup', written.fileName], File(p.join(directory, written.fileName)));
    await mirrorIndex().writeAsString(jsonEncode({
      'target': sha256.convert(utf8.encode(location!.bindingId!)).toString(),
      'keep': 1,
      'pending': [pending.fileName],
      'written': [
        [written.fileName, written.sha256, written.bytes],
      ],
    }));
    await store.resumeMirrors(keepCount: 1);
    expect(await names(), [pending.fileName]);
    final next = await MangaAutoBackupStore(base, externalStorage: storage).createVerifiedBackup(db, keepCount: 1);
    expect(await names(), [next.fileName]);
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
    final manual = await export();
    expect(await store.mirrorExport(manual, keepCount: 1), MangaBackupMirrorResult.written);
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
    await store.resumeMirrors(keepCount: 2);
    expect(await names(), [first.fileName]);
    expect(await conflict.readAsString(), '用户原件');
    await store.createVerifiedBackup(db, keepCount: 1);
    expect(await conflict.readAsString(), '用户原件');
  });
}
