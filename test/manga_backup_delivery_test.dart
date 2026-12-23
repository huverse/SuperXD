import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:superxd/device/manga_external_storage.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/manga_maintenance_models.dart';
import 'package:superxd/domain/manga_storage_location.dart';
import 'package:superxd/local/manga_workspace.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/manga/manga_backup_page.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';

import 'manga_backup_support.dart';
import 'manga_ui_support.dart';
import 'toolbox_test_support.dart';

class _UnconfirmedBackup extends Fake implements MangaExternalStoragePort {
  _UnconfirmedBackup(this.storage, this.race);

  final DeviceMangaExternalStorage storage;
  final MangaLateOriginal? race;

  @override
  Future<MangaStorageLocation> currentLocation() => storage.currentLocation();

  @override
  Future<bool> exists(List<String> relativePath) => storage.exists(relativePath);

  @override
  Future<void> writeFile(List<String> relativePath, File sourceFile) async {
    if (!relativePath.last.startsWith('manga_')) return storage.writeFile(relativePath, sourceFile);
    if (race case final script?) {
      return IOOverrides.runWithIOOverrides(() => storage.writeFile(relativePath, sourceFile), script);
    }
    await storage.writeFile(relativePath, sourceFile);
    final alias = '${p.basenameWithoutExtension(relativePath.last)} (1).tachibk';
    await storage.writeFile(['autobackup', alias], sourceFile);
    throw const MangaExternalWriteUnconfirmed();
  }
}

enum _DuringDelivery {
  intact('副本完整'),
  indexFailure('正式清单保存失败'),
  unconfirmed('另名副本回收未确认'),
  conflictCleanup('同名冲突且暂存目录回收失败'),
  rotate('自动备份轮换'),
  delete('副本已删除'),
  replace('同名等长替换');

  const _DuringDelivery(this.label);
  final String label;
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  for (final (fail, during, fault) in [
    (false, _DuringDelivery.intact, null),
    (true, _DuringDelivery.intact, null),
    (true, _DuringDelivery.indexFailure, null),
    (true, _DuringDelivery.rotate, null),
    (false, _DuringDelivery.unconfirmed, null),
    (false, _DuringDelivery.conflictCleanup, null),
    (false, _DuringDelivery.delete, null),
    (true, _DuringDelivery.replace, null),
    for (final fault in MangaRotationFault.values) (true, _DuringDelivery.intact, fault),
  ]) {
    final check = fault == null ? '复核外部副本' : '轮换时${fault.label}';
    testWidgets('系统交付期间${during.label}，${fail ? "抛错" : "未返回地址"}后$check', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 640);
      addTearDown(tester.view.reset);
      final root = Directory.systemTemp.createTempSync('manga-delivery-');
      addTearDown(() => root.delete(recursive: true));
      final base = Directory(p.join(root.path, 'manga'))..createSync();
      final external = Directory(p.join(root.path, 'selected'))..createSync();
      final storage = DeviceMangaExternalStorage(
        baseDirectory: base,
        os: CampusOs.other,
        directoryPicker: () async => external.path,
      );
      await tester.resolve(storage.pickExternalDirectory());
      final folder = Directory(p.join(external.path, 'autobackup'));
      final MangaExternalStoragePort port;
      if (fault != null) {
        port = MangaRotationStorage(storage, folder, fault);
      } else if (during == _DuringDelivery.conflictCleanup) {
        port = _UnconfirmedBackup(storage, MangaLateOriginal(blockCleanup: true));
      } else {
        port = during == _DuringDelivery.unconfirmed ? _UnconfirmedBackup(storage, null) : storage;
      }
      final workspace = await tester.resolve(openLocalMangaWorkspace(base, externalStorage: port));
      final gate = Completer<void>();
      final publisher = FakePublisher()
        ..gate = gate
        ..fail = fail
        ..cancel = !fail;
      final service = MangaService(workspace: workspace, publisher: publisher);
      try {
        await tester.resolve(workspace.createCategory('合成分类'));
        await tester.resolve(workspace.saveMaintenancePreferences(const MangaMaintenancePreferences(backupKeepCount: 1)));
        var latest = await tester.resolve(workspace.createAutoBackupNow());
        expect(folder.listSync().single.path, p.join(folder.path, latest.fileName));
        await tester.pumpWidget(
          MaterialApp(
            theme: campusTheme(),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(2)),
              child: child!,
            ),
            home: MangaBackupPage(service: service, runtime: MangaTestRuntime(service)),
          ),
        );
        await tester.tapWhenReady(find.text('导出备份'));
        await tester.see(find.textContaining('与自动备份一起轮换'));
        await tester.tapWhenReady(find.text('导出'));
        await tester.until(() => publisher.externalSource != null, '等待系统开始读取手动备份');
        final source = File(publisher.externalSource!);
        final manual = File(p.join(folder.path, p.basename(source.path)));
        final bytes = source.readAsBytesSync();
        expect(manual.readAsBytesSync(), bytes);
        switch (during) {
          case _DuringDelivery.intact:
          case _DuringDelivery.unconfirmed:
          case _DuringDelivery.conflictCleanup:
            break;
          case _DuringDelivery.indexFailure:
            // .intent 已提升为待核对项，只阻断交付复核后的正式登记。
            Directory(p.join(base.path, 'autobackup', 'mirrors.json.tmp')).createSync();
          case _DuringDelivery.rotate:
            latest = await tester.resolve(workspace.createAutoBackupNow());
            expect(manual.readAsBytesSync(), bytes, reason: '系统仍在读取时，保留一份也不能淘汰在途副本');
          case _DuringDelivery.delete:
            manual.deleteSync();
          case _DuringDelivery.replace:
            final modified = manual.lastModifiedSync();
            bytes[0] ^= 1;
            manual.writeAsBytesSync(bytes, flush: true);
            manual.setLastModifiedSync(modified);
        }
        await tester.pump();
        expect(find.textContaining('外部副本已保存'), findsNothing);
        gate.complete();
        final message = fail ? '系统导出异常' : '系统未返回保存位置';
        final result = find.descendant(of: find.byType(ListView), matching: find.textContaining(message));
        await tester.see(result);
        final text = tester.widget<Text>(result).data;
        expect(publisher.calls, 1);
        expect(source.existsSync(), isFalse);
        expect((await tester.resolve(workspace.autoBackups())).single.fileName, latest.fileName);
        if (port is MangaRotationStorage) {
          final summary = switch (port.fault) {
            MangaRotationFault.missing || MangaRotationFault.damaged ||
            MangaRotationFault.truncated => '外部副本未通过复核',
            MangaRotationFault.unreadable || MangaRotationFault.unknownSize => '外部副本写入结果未知',
            MangaRotationFault.prune => '外部副本已保存，旧副本轮换异常',
          };
          expect(text, contains(summary));
          expect(port.manualReads, port.fault.reads);
          expect(File(p.join(folder.path, latest.fileName)).existsSync(), isTrue);
          expect(port.deletions, [if (port.fault == MangaRotationFault.prune) latest.fileName]);
          expect(text, isNot(contains('备份清单登记异常')));
          if (port.fault == MangaRotationFault.truncated) expect(manual.lengthSync(), 0);
          if (port.fault != MangaRotationFault.prune) {
            expect(find.textContaining('外部副本已保存'), findsNothing);
          }
        } else if (during == _DuringDelivery.indexFailure) {
          expect(text, contains('外部副本已保存，备份清单登记异常'));
          expect(text, isNot(contains('旧副本轮换异常')));
          expect(manual.readAsBytesSync(), bytes);
          expect(File(p.join(folder.path, latest.fileName)).existsSync(), isTrue);
        } else if (port is _UnconfirmedBackup) {
          expect(text, contains('可能留下额外的未加密副本'));
          expect(text, isNot(contains('未写入外部副本')));
          expect(text, isNot(contains('外部副本已保存')));
          final extra = port.race?.extra ??
              File(p.join(folder.path, '${p.basenameWithoutExtension(manual.path)} (1).tachibk'));
          expect(extra.readAsBytesSync(), bytes);
          expect(manual.readAsBytesSync(), bytes);
          expect((await tester.resolve(workspace.storageLocation())).backupWarningRevision, isNotEmpty);
        } else if (during == _DuringDelivery.delete || during == _DuringDelivery.replace) {
          expect(find.textContaining('外部副本已保存'), findsNothing);
          expect(text, anyOf(contains('外部副本未通过复核'), contains('外部副本写入结果未知')));
          await tester.resolve(workspace.createAutoBackupNow());
          if (during == _DuringDelivery.replace) {
            expect(manual.readAsBytesSync(), bytes, reason: '轮换不能删除同名替换文件');
          } else {
            expect(manual.existsSync(), isFalse, reason: '用户删除后不能自动重建手动副本');
          }
        } else {
          expect(text, contains('外部副本已保存'));
          expect(folder.listSync().single.path, manual.path);
          expect(manual.readAsBytesSync(), bytes);
          if (during == _DuringDelivery.rotate) {
            final next = await tester.resolve(workspace.createAutoBackupNow());
            expect(folder.listSync().single.path, p.join(folder.path, next.fileName), reason: '复核完毕后解除在途保护');
          }
        }
        expect(tester.takeException(), isNull);
      } finally {
        if (!gate.isCompleted) gate.complete();
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.resolve(service.close());
      }
    });
  }
}
