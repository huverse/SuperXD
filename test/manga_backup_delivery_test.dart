import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:superxd/device/manga_external_storage.dart';
import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/manga_backup.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_maintenance_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/domain/manga_settings_models.dart';
import 'package:superxd/domain/manga_storage_location.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/local/manga_sync_vault.dart';
import 'package:superxd/local/manga_tachibk_codec.dart';
import 'package:superxd/local/manga_workspace.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/manga/manga_backup_page.dart';
import 'package:superxd/toolbox/manga/manga_page.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/toolbox_models.dart';

import 'manga_backup_support.dart';
import 'manga_ui_support.dart';
import 'toolbox_test_support.dart';

class _BackupPicker extends Fake implements MangaFilePickerPort {
  _BackupPicker({this.multiple = false});

  final bool multiple;
  final result = Completer<List<MangaPickedFile>>();
  MangaPickedFile? sidecar;
  int calls = 0;

  @override
  Future<List<MangaPickedFile>> pickFiles({bool multiple = false}) {
    expect(multiple, this.multiple);
    calls++;
    if (calls == 1) return result.future;
    expect(calls, 2);
    return Future.value([sidecar!]);
  }
}

class _ReviewWorkspace extends Fake implements MangaWorkspacePort {
  _ReviewWorkspace(this.name);
  final String name;
  int cleared = 0;

  @override
  Future<DateTime?> lastBackupExport() async => null;

  @override
  Future<DateTime?> lastSidecarExport() async => null;

  @override
  Future<List<MangaBackupReviewItem>> reviewItems({int offset = 0, int limit = 100}) async => [
    MangaBackupReviewItem(id: 1, kind: MangaReviewKind.store, label: name),
  ];

  @override
  Future<void> clearReviewItems({int? id}) async => cleared++;
}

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

  test('侧车仅在系统交付成功后记时，与标准包和自动备份独立', () async {
    final root = await Directory.systemTemp.createTemp('manga-delivery-time-');
    addTearDown(() => root.delete(recursive: true));
    final vault = MemoryMangaSyncKeyVault();
    await vault.write(MangaSyncKey.generate());
    final workspace = await openLocalMangaWorkspace(root, syncKeyVault: vault);
    final publisher = FakePublisher();
    final service = MangaService(workspace: workspace, publisher: publisher);
    addTearDown(service.close);
    await workspace.createCategory('合成分类');
    await workspace.createAutoBackupNow();
    const options = MangaExportOptions();
    final file = await workspace.exportBackup(options);
    expect(await workspace.lastBackupExport(), isNull);
    expect(await workspace.lastSidecarExport(), isNull);

    expect(await service.exportBackup(options), isNotNull);
    final standard = await workspace.lastBackupExport();
    expect(standard?.isUtc, isTrue);
    expect(await workspace.lastSidecarExport(), isNull);
    Future<Uri?> publish() => service.exportSidecar(file, useSyncKey: true);
    publisher.cancel = true;
    expect(await publish(), isNull);
    expect(await workspace.lastSidecarExport(), isNull);
    publisher.cancel = false;
    publisher.fail = true;
    await expectLater(publish(), throwsA(isA<ToolboxException>()));
    expect(await workspace.lastSidecarExport(), isNull);
    publisher.fail = false;
    expect(await publish(), isNotNull);
    expect(publisher.externalFilename, endsWith('.sxdsidecar'));
    expect(File(publisher.externalSource!).existsSync(), isFalse);
    expect((await workspace.lastSidecarExport())?.isUtc, isTrue);
    expect(await workspace.lastBackupExport(), standard);
    expect(await file.exists(), isTrue);
  });

  testWidgets('导出进度原位显示，系统交付后只刷新对应卡片的时间', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final root = Directory.systemTemp.createTempSync('manga-export-cards-');
    addTearDown(() => root.delete(recursive: true));
    final vault = MemoryMangaSyncKeyVault();
    await vault.write(MangaSyncKey.generate());
    final workspace = await tester.resolve(openLocalMangaWorkspace(root, syncKeyVault: vault));
    final publisher = FakePublisher();
    final picker = _BackupPicker();
    final service = MangaService(workspace: workspace, publisher: publisher, filePicker: picker);
    try {
      await tester.resolve(workspace.createCategory('合成分类'));
      final file = await tester.resolve(workspace.exportBackup(const MangaExportOptions()));
      picker.result.complete([MangaPickedFile(file: file, name: p.basename(file.path))]);
      await tester.pumpWidget(MaterialApp(
        theme: campusTheme(),
        home: MangaBackupPage(service: service, runtime: MangaTestRuntime(service)),
      ));
      final pending = find.text('上次导出  未导出');
      await tester.until(() => pending.evaluate().length == 2, '等待导出时间');
      for (final sidecar in [true, false]) {
        final label = sidecar ? '导出侧车' : '导出备份';
        final left = tester.getRect(mangaActionButton(label));
        final right = tester.getRect(mangaActionButton(sidecar ? '恢复侧车' : '恢复备份'));
        expect(left.right, lessThanOrEqualTo(right.left));
        expect(left.center.dy, closeTo(right.center.dy, .5));
        for (final rect in [left, right]) {
          expect(rect.shortestSide, greaterThanOrEqualTo(kMinInteractiveDimension));
        }
        final gate = publisher.gate = Completer<void>();
        await tester.tapWhenReady(find.text(label));
        await tester.tapWhenReady(find.text(sidecar ? '使用同步密钥' : '导出'));
        await tester.until(() => publisher.calls == (sidecar ? 1 : 2), '等待系统开始读取导出文件');
        expect(find.text('导出中'), findsOneWidget);
        expect(pending, findsNWidgets(sidecar ? 2 : 1));
        final change = tester.binding.handleAppLifecycleStateChanged;
        change(AppLifecycleState.resumed);
        change(AppLifecycleState.inactive);
        try {
          gate.complete();
          await tester.see(find.text(label));
        } finally {
          change(AppLifecycleState.resumed);
        }
        final time = await tester.resolve(sidecar ? workspace.lastSidecarExport() : workspace.lastBackupExport());
        expect(time, isNotNull);
        final stamp = '上次导出  ${formatCampusRelative(time!.toIso8601String())}';
        final card = find.ancestor(of: find.text(label), matching: find.byType(CampusSurface));
        await tester.see(find.descendant(of: card, matching: find.text(stamp)));
        expect(pending, findsNWidgets(sidecar ? 1 : 0));
        expect(find.textContaining('读取失败'), findsNothing);
      }
    } finally {
      if (publisher.gate case final gate? when !gate.isCompleted) gate.complete();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.resolve(service.close());
    }
  });

  for (final action in ['归档文件', '恢复备份', '导出侧车']) {
    testWidgets('$action 系统选择器跨 hidden，五分钟内自动解锁后重新确认，再处理所选文件', (tester) async {
      final change = tester.binding.handleAppLifecycleStateChanged;
      change(AppLifecycleState.resumed);
      await tester.binding.setSurfaceSize(const Size(400, 960));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final root = Directory.systemTemp.createTempSync('manga-picker-return-');
      addTearDown(() => root.delete(recursive: true));
      final session = root.createTempSync('pick-');
      final archive = action == '归档文件';
      final sidecar = action == '导出侧车';
      final file = File(p.join(session.path, archive ? '《星图》第2话.zip' : 'sample.tachibk'));
      if (archive) {
        File('test/fixtures/manga_native/page.zip').copySync(file.path);
      } else {
        await tester.resolve(const MangaTachibkCodec().encode(Backup(backupManga: [
          BackupManga(source: const MihonSourceId(1), url: '/sample', title: '示例漫画', favorite: true),
        ])).pipe(file.openWrite()));
      }
      final vault = MemoryMangaSyncKeyVault();
      await vault.write(MangaSyncKey.generate());
      final workspace = await tester.resolve(openLocalMangaWorkspace(
        Directory(p.join(root.path, 'manga')), syncKeyVault: vault,
      ));
      final picker = _BackupPicker(multiple: archive);
      final publisher = FakePublisher();
      final service = MangaService(workspace: workspace, publisher: publisher, filePicker: picker);
      final runtime = MangaTestRuntime(service);
      try {
        await tester.resolve(workspace.saveModuleSettings(const MangaModuleSettings(lockTimeoutMinutes: 5)));
        await tester.resolve(workspace.setMangaPin('2468'));
        await tester.pumpWidget(MaterialApp(
          theme: campusTheme(),
          home: MangaAccessGuard(
            service: service, runtime: runtime, onLeave: () {},
            builder: (_) => MangaBackupPage(service: service, runtime: runtime),
          ),
        ));
        for (final digit in '2468'.split('')) {
          await tester.tapWhenReady(find.text(digit));
        }
        await tester.tapWhenReady(find.text('解锁'));
        await tester.tapWhenReady(find.text(action));
        if (sidecar) await tester.tapWhenReady(find.text('使用同步密钥'));
        await tester.until(() => picker.calls == 1, '等待系统选择器');
        final previous = service.lockRevision;
        change(AppLifecycleState.inactive);
        change(AppLifecycleState.hidden);
        try {
          expect(service.mangaUnlocked, isFalse);
          picker.result.complete([MangaPickedFile(file: file, name: p.basename(file.path), sessionDirectory: session)]);
          await tester.pump();
          expect(find.text('继续处理'), findsNothing);
        } finally {
          change(AppLifecycleState.inactive);
          change(AppLifecycleState.resumed);
        }
        await tester.see(find.text('继续处理'));
        expect(service.mangaUnlocked, isTrue);
        expect(service.lockRevision, greaterThan(previous));
        expect(find.text('备份预检'), findsNothing);
        expect(find.text('导入'), findsNothing);
        expect(publisher.calls, 0);
        expect(file.existsSync(), isTrue);
        await tester.tapWhenReady(find.text('继续处理'));
        if (sidecar) {
          await tester.see(find.text('使用同步密钥'));
          expect(publisher.calls, 0);
          await tester.tapWhenReady(find.text('使用同步密钥'));
          await tester.see(find.descendant(of: find.byType(ListView), matching: find.text('已导出加密侧车')));
          expect(publisher.calls, 1);
          expect(await tester.resolve(workspace.lastSidecarExport()), isNotNull);
        } else if (archive) {
          await tester.tapWhenReady(find.text('导入'));
          await tester.until(() => !session.existsSync(), '归还归档副本');
          expect(await tester.resolve(workspace.localMangaTitles()), isNotEmpty);
        } else {
          await tester.tapWhenReady(find.text('确认恢复'));
          await tester.see(find.text('恢复完成'));
          expect(service.restoreRevision, 1);
          expect((await tester.resolve(workspace.library())).single.title, '示例漫画');
        }
        expect(session.existsSync(), isFalse);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.resolve(service.close());
      }
    });
  }

  testWidgets('归档预检完成后重锁再解锁，旧导入确认不能入库并归还选择副本', (tester) async {
    final root = Directory.systemTemp.createTempSync('manga-import-access-');
    addTearDown(() => root.delete(recursive: true));
    final session = root.createTempSync('pick-');
    const name = '《星图》第2话.zip';
    final file = File('test/fixtures/manga_native/page.zip').copySync(p.join(session.path, name));
    final picker = _BackupPicker(multiple: true);
    picker.result.complete([MangaPickedFile(file: file, name: name, sessionDirectory: session)]);
    final workspace = await tester.resolve(openLocalMangaWorkspace(Directory(p.join(root.path, 'manga'))));
    final owner = Object();
    final service = MangaService(workspace: workspace, publisher: FakePublisher(), filePicker: picker)
      ..mangaPinEnabled = true
      ..reportAccess(owner, unlocked: true);
    try {
      await tester.pumpWidget(MaterialApp(
        theme: campusTheme(),
        home: MangaBackupPage(service: service, runtime: MangaTestRuntime(service)),
      ));
      await tester.tapWhenReady(find.text('归档文件'));
      await tester.see(find.text('导入'));
      expect(file.existsSync(), isTrue);
      service.reportAccess(owner, unlocked: false);
      service.reportAccess(owner, unlocked: true);
      await tester.tapWhenReady(find.text('导入'));
      await tester.until(() => !session.existsSync(), '归还归档副本');
      expect(await tester.resolve(workspace.localMangaTitles()), isEmpty);
      expect(await tester.resolve(workspace.library()), isEmpty);
      expect(find.textContaining('导入完成'), findsNothing);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.resolve(service.close());
    }
  });

  for (final replace in [true, false]) {
    testWidgets('待审项确认期间${replace ? "切换同修订的书库" : "重锁后解锁"}，不删除同号记录', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 1000);
      addTearDown(tester.view.reset);
      final first = _ReviewWorkspace('示例仓库甲'), second = _ReviewWorkspace('示例仓库乙');
      final owner = Object();
      final origin = MangaService(workspace: first, publisher: FakePublisher())
        ..mangaPinEnabled = true
        ..reportAccess(owner, unlocked: true);
      final next = MangaService(workspace: second, publisher: FakePublisher());
      final source = ValueNotifier(origin);
      addTearDown(source.dispose);
      addTearDown(origin.dispose);
      addTearDown(next.dispose);
      await tester.pumpWidget(MaterialApp(
        theme: campusTheme(),
        home: ValueListenableBuilder<MangaService>(
          valueListenable: source,
          builder: (_, service, _) => MangaBackupPage(service: service, runtime: MangaTestRuntime(service)),
        ),
      ));
      await tester.tapWhenReady(find.byTooltip('待审项目操作'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('忽略此项'));
      await tester.pumpAndSettle();
      await tester.see(find.text('忽略'));
      if (replace) {
        source.value = next;
      } else {
        origin.reportAccess(owner, unlocked: false);
        origin.reportAccess(owner, unlocked: true);
      }
      await tester.pumpAndSettle();
      await tester.tapWhenReady(find.text('忽略'));
      await tester.pumpAndSettle();
      expect(find.text(replace ? second.name : first.name), findsOneWidget);
      expect(find.text(replace ? first.name : second.name), findsNothing);
      expect(first.cleared, 0);
      expect(second.cleared, 0);
    });
  }

  for (final sidecar in [false, true]) {
    for (final (phase, beforePreview, relock) in [
      ('选择文件中重锁后解锁', true, true),
      ('选择文件中恢复书库', true, false),
      ('确认预检前重锁后解锁', false, true),
      ('确认预检前恢复书库', false, false),
    ]) {
      final action = sidecar ? '恢复侧车' : '恢复备份';
      testWidgets('$action，$phase，旧授权失效且临时副本回收', (tester) async {
        await tester.binding.setSurfaceSize(const Size(360, 800));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final root = Directory.systemTemp.createTempSync('manga-restore-access-');
        addTearDown(() => root.delete(recursive: true));
        final cache = Directory(p.join(root.path, 'cache'))..createSync();
        final session = root.createTempSync('pick-');
        final file = File(p.join(session.path, 'sample.tachibk'));
        final sample = Backup(backupManga: [
          BackupManga(source: const MihonSourceId(1), url: '/sample', title: '示例漫画', favorite: true),
        ]);
        await tester.resolve(const MangaTachibkCodec().encode(sample).pipe(file.openWrite()));
        final vault = MemoryMangaSyncKeyVault();
        if (sidecar) await vault.write(MangaSyncKey.generate());
        final workspace = await tester.resolve(openLocalMangaWorkspace(
          Directory(p.join(root.path, 'manga')),
          cacheDirectory: cache,
          syncKeyVault: vault,
        ));
        final picker = _BackupPicker();
        final owner = Object();
        final service = MangaService(workspace: workspace, publisher: FakePublisher(), filePicker: picker)
          ..mangaPinEnabled = true
          ..reportAccess(owner, unlocked: true);
        void invalidate() {
          if (relock) {
            service.reportAccess(owner, unlocked: false);
            service.reportAccess(owner, unlocked: true);
          } else {
            service.refresh(restored: true);
          }
        }

        Iterable<File> staged() => cache.listSync(recursive: true).whereType<File>();
        try {
          if (sidecar && !beforePreview) {
            final temp = await tester.resolve(workspace.exportSidecar(file, useSyncKey: true));
            final second = root.createTempSync('sidecar-');
            final copy = temp.renameSync(p.join(second.path, 'sample.sxdsidecar'));
            picker.sidecar = MangaPickedFile(file: copy, name: p.basename(copy.path), sessionDirectory: second);
          }
          await tester.pumpWidget(MaterialApp(
            theme: campusTheme(),
            home: MangaBackupPage(service: service, runtime: MangaTestRuntime(service)),
          ));
          await tester.tapWhenReady(find.text(action));
          if (sidecar) await tester.tapWhenReady(find.text('使用同步密钥'));
          await tester.until(() => picker.calls == 1, '等待标准包选择');
          if (beforePreview) invalidate();
          picker.result.complete([MangaPickedFile(file: file, name: p.basename(file.path), sessionDirectory: session)]);
          if (!beforePreview) {
            if (sidecar) {
              await tester.see(find.text('侧车预检'));
              expect(staged(), isEmpty, reason: '核对摘要后先归还标准包预检副本');
              expect(picker.sidecar!.file.existsSync(), isTrue);
            } else {
              await tester.see(find.text('备份预检'));
              expect(staged(), hasLength(1));
              expect(find.text('将恢复'), findsOneWidget);
              expect(find.text('需要留意'), findsOneWidget);
              expect(find.text('不会生效'), findsOneWidget);
              expect(find.textContaining('涉及 1 个图源，恢复后需重新接入'), findsOneWidget);
              expect(find.textContaining('临时空间'), findsOneWidget);
              expect(find.textContaining('影子库'), findsNothing);
            }
            invalidate();
            await tester.tapWhenReady(find.text('确认恢复'));
          }
          await tester.see(find.text(action));
          expect(picker.calls, sidecar && !beforePreview ? 2 : 1);
          expect(find.text('备份预检'), findsNothing);
          expect(find.text('侧车预检'), findsNothing);
          expect(find.text('恢复完成'), findsNothing);
          expect(session.existsSync(), isFalse);
          if (picker.sidecar case final picked?) expect(picked.sessionDirectory!.existsSync(), isFalse);
          expect(staged(), isEmpty);
          expect(await tester.resolve(workspace.library()), isEmpty);
          expect(service.restoreRevision, relock ? 0 : 1);
        } finally {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.resolve(service.close());
        }
      });
    }
  }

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
        // 两倍字号下三行导入说明可能占满首屏，先挂载下方的标准备份卡。
        await tester.scrollUntilVisible(find.text('导出备份'), 240, scrollable: find.byType(Scrollable));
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
        final change = tester.binding.handleAppLifecycleStateChanged;
        change(AppLifecycleState.resumed);
        change(AppLifecycleState.inactive);
        try {
          gate.complete();
          await tester.see(find.text('导出备份'));
        } finally {
          change(AppLifecycleState.resumed);
        }
        final message = fail ? '系统导出异常' : '系统未返回保存位置';
        final result = find.descendant(of: find.byType(ListView), matching: find.textContaining(message));
        await tester.see(result);
        final text = tester.widget<Text>(result).data;
        expect(publisher.calls, 1);
        expect(await tester.resolve(workspace.lastBackupExport()), isNull);
        expect(await tester.resolve(workspace.lastSidecarExport()), isNull);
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
