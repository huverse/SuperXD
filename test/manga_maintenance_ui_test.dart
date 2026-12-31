import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_backup.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_maintenance_models.dart';
import 'package:superxd/domain/manga_storage_location.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/theme/campus_setting_row.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/manga/manga_maintenance_page.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/toolbox_models.dart';

class _Publisher extends Fake implements ToolboxFilePublisher {}

class _Workspace extends Fake implements MangaWorkspacePort {
  var prefs = const MangaMaintenancePreferences();
  final backups = <MangaAutoBackupEntry>[];
  late final inspect = Completer<void>();
  late Completer<MangaAutoBackupEntry> create;
  int inspected = 0;
  int discarded = 0;
  int restored = 0;
  int deleted = 0;

  @override
  Future<MangaMaintenancePreferences> maintenancePreferences() async => prefs;

  @override
  Future<void> updateMaintenancePreferences(MangaMaintenanceEdit edit) async => prefs = edit(prefs);

  @override
  Future<MangaStorageLocation> storageLocation() async => const MangaStorageLocation(mode: MangaStorageMode.private);

  @override
  Future<List<MangaAutoBackupEntry>> autoBackups() async => backups;

  @override
  Future<MangaAutoBackupEntry> createAutoBackupNow() => create.future;

  @override
  Future<MangaBackupPlan> inspectAutoBackup(String fileName) async {
    inspected++;
    await inspect.future;
    return MangaBackupPlan(
      report: BackupInspectReport(
        metadata: Backup(), mangaCount: 1, chapterCount: 2, isGzip: true, expandedBytes: 1024,
        sourceIds: [], trackerIds: [],
      ),
      plan: (
        input: (opaqueHandle: fileName, sha256: 'a' * 64),
        revision: 'library', generation: 1, estimatedBytes: 2048,
        records: 2, missingSources: 1, conflicts: 0, conversions: 1,
      ),
    );
  }

  @override
  Future<void> discardBackup(MangaBackupPlan plan) async => discarded++;

  @override
  Future<MangaRestoreSummary> restoreBackup(MangaBackupPlan plan) async {
    restored++;
    throw StateError('模拟恢复时写入失败');
  }

  @override
  Future<void> deleteAutoBackup(String fileName) async => deleted++;
}

void main() {
  late _Workspace workspace;
  late MangaService service;
  final owner = Object();

  setUp(() {
    workspace = _Workspace();
    service = MangaService(workspace: workspace, publisher: _Publisher())
      ..mangaPinEnabled = true
      ..reportAccess(owner, unlocked: true);
    addTearDown(service.dispose);
  });

  Future<void> open(WidgetTester tester, {bool backup = false}) async {
    if (backup) {
      workspace.backups.add(MangaAutoBackupEntry(
        fileName: 'sample.tachibk', sha256: 'a' * 64, createdAt: DateTime.utc(2026),
        mangaCount: 1, chapterCount: 2, bytes: 1024 * 1024,
      ));
    }
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      home: MangaMaintenancePage(service: service),
    ));
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, Finder target, {bool settle = true}) async {
    await tester.ensureVisible(target);
    await tester.pumpAndSettle();
    await tester.tap(target);
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump();
    }
  }

  testWidgets('四项最近时间分别读取，自动同步为只读状态，空备份不套卡片', (tester) async {
    final times = List.generate(4, (i) => DateTime.utc(2026, 6, 1, 16 + i, 43));
    workspace.prefs = MangaMaintenancePreferences(
      autoSyncEnabled: true,
      lastUpdateAt: times[0],
      lastTrackAt: times[1],
      lastBackupAt: times[2],
      lastSyncedAt: times[3],
    );
    await open(tester);
    const labels = ['最近更新', '最近追踪', '最近备份', '最近同步'];
    for (final (index, label) in labels.indexed) {
      final row = find.ancestor(of: find.text(label), matching: find.byType(MergeSemantics));
      final value = formatCampusRelative(times[index].toIso8601String());
      expect(find.descendant(of: row, matching: find.text(value)), findsOneWidget);
    }
    expect(find.ancestor(of: find.text('暂无私有备份'), matching: find.byType(CampusSurface)), findsNothing);
    final row = find.ancestor(of: find.text('WebDAV 自动同步'), matching: find.byType(CampusSettingRow));
    expect(tester.widget<CampusSettingRow>(row).status, '已开启');
    expect(find.descendant(of: row, matching: find.byType(Switch)), findsNothing);
    expect(find.text('先开启任一自动任务'), findsNothing);
    expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed, isNotNull);
  });

  testWidgets('维护的保留份数选单跨锁屏后失效，解锁后重新选择可保存', (tester) async {
    await open(tester);
    for (final relock in [true, false]) {
      await tap(tester, find.text('保留份数'));
      if (relock) {
        service.reportAccess(owner, unlocked: false);
        service.reportAccess(owner, unlocked: true);
      }
      await tap(tester, find.text('5 份'));
      expect(workspace.prefs.backupKeepCount, relock ? 4 : 5);
    }
  });

  testWidgets('开启新章下载联动更新，旧页面不能重开已经撤销的更新授权', (tester) async {
    await open(tester);
    expect(find.text('更新间隔'), findsNothing);
    await tap(tester, find.text('新章自动下载'));
    expect(workspace.prefs.autoUpdate, isTrue);
    expect(workspace.prefs.autoDownloadNewChapters, isTrue);
    expect(find.text('更新间隔'), findsOneWidget);
    await tap(tester, find.text('新章自动下载'));
    expect(workspace.prefs.autoUpdate, isTrue);
    workspace.prefs = const MangaMaintenancePreferences(autoUpdate: false);
    await tap(tester, find.text('新章自动下载'));
    expect(workspace.prefs.autoUpdate, isFalse);
    expect(workspace.prefs.autoDownloadNewChapters, isFalse);
    expect(find.text('更新间隔'), findsNothing);
  });

  testWidgets('私有备份读取中重锁，即使再次解锁也不打开旧预检并释放副本', (tester) async {
    await open(tester, backup: true);
    await tap(tester, find.text('1 本，2 章，1 MiB'), settle: false);
    expect(workspace.inspected, 1);
    service.reportAccess(owner, unlocked: false);
    service.reportAccess(owner, unlocked: true);
    workspace.inspect.complete();
    await tester.pump();
    await tester.pumpAndSettle();
    expect(find.text('备份预检'), findsNothing);
    expect(workspace.discarded, 1);
    expect(workspace.restored, 0);
  });

  testWidgets('私有预检弹层打开后恢复另一本地书库，旧确认不再生效', (tester) async {
    await open(tester, backup: true);
    workspace.inspect.complete();
    await tap(tester, find.text('1 本，2 章，1 MiB'));
    expect(find.text('涉及 1 个图源，恢复后需重新接入'), findsOneWidget);
    service.refresh(restored: true);
    await tap(tester, find.text('确认恢复'));
    expect(workspace.discarded, 1);
    expect(workspace.restored, 0);
  });

  testWidgets('本次恢复失败推进代次，仍提示重新核对并释放预检副本', (tester) async {
    await open(tester, backup: true);
    workspace.inspect.complete();
    await tap(tester, find.text('1 本，2 章，1 MiB'));
    await tap(tester, find.text('确认恢复'));
    expect(workspace.restored, 1);
    expect(service.restoreRevision, 1);
    expect(workspace.discarded, 1);
    expect(find.text('预检或恢复失败，请重新核对'), findsOneWidget);
  });

  testWidgets('锁屏或离开维护页后的失败只保留脱敏日志', (tester) async {
    final previous = campusLog;
    final logs = <String>[];
    campusLog = logs.add;
    addTearDown(() => campusLog = previous);
    for (final leave in [false, true]) {
      await open(tester);
      final pending = Completer<MangaAutoBackupEntry>();
      workspace.create = pending;
      await tap(tester, find.text('立即创建私有备份'), settle: false);
      if (leave) {
        await tester.pumpWidget(const SizedBox.shrink());
      } else {
        service.reportAccess(owner, unlocked: false);
      }
      pending.completeError(StateError('合成敏感内容'));
      await tester.pumpAndSettle();
      expect(find.text('创建备份失败，请检查可用空间'), findsNothing);
      service.reportAccess(owner, unlocked: true);
    }
    final failures = logs.where((line) => line.contains('action=maintenance_backup'));
    expect(failures, hasLength(2));
    for (final failure in failures) {
      expect(failure, contains('errorType=StateError'));
      expect(failure, isNot(contains('合成敏感内容')));
    }
  });

  testWidgets('删除私有备份须复核发起时锁屏代次', (tester) async {
    await open(tester, backup: true);
    await tap(tester, find.byTooltip('备份操作'));
    await tap(tester, find.text('删除备份'));
    expect(find.text('删除私有备份？'), findsOneWidget);
    service.reportAccess(owner, unlocked: false);
    service.reportAccess(owner, unlocked: true);
    await tap(tester, find.text('删除'));
    expect(workspace.deleted, 0);
  });
}
