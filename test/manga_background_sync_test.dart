import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as path;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:superxd/app_background_sync.dart';
import 'package:superxd/app_lifecycle.dart';
import 'package:superxd/app_session.dart';
import 'package:superxd/application/auto_sync.dart';
import 'package:superxd/application/network_preference.dart';
import 'package:superxd/domain/auto_sync.dart';
import 'package:superxd/domain/background_task.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_maintenance_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/gateway/manga/manga_background_runner.dart';
import 'package:superxd/gateway/manga/manga_gateway_workspace.dart';
import 'package:superxd/local/manga_auto_backup.dart';
import 'package:superxd/local/manga_remote_vault.dart';
import 'package:superxd/local/manga_workspace.dart';
import 'package:superxd/local/network_mode_memory.dart';

import 'fixture_campus_gateway.dart';
import 'page_fixture_support.dart';

class _Policy extends NetworkPreference {
  _Policy({required super.memory});
  NetworkService? denied;

  @override
  bool allows(NetworkService service) => service != denied && super.allows(service);
}

class _Scheduler implements BackgroundSyncScheduler, BackgroundPlanScheduler {
  BackgroundSchedulePlan? plan;
  int cancels = 0;
  @override
  Future<void> schedulePlan(BackgroundSchedulePlan next) async => plan = next;
  @override
  Future<void> schedule(Duration interval, {required Duration delay}) async => fail('必须转交完整网络要求');
  @override
  Future<void> cancel() async {
    cancels++;
    plan = null;
  }
}

// 持有真实 SQLite 工作区，在维护检查点等待系统通知，用同一个关闭入口交还。
class _PausedWorkspace implements MangaWorkspacePort {
  _PausedWorkspace(this.workspace);
  final MangaWorkspacePort workspace;
  final started = Completer<DateTime>();
  final cancelled = Completer<void>();
  int releases = 0;
  bool? stillCurrent;

  @override
  Future<void> saveMangaChapterFilter(int mangaId, MangaChapterFilter? filter, {Set<String>? excludedScanlators}) =>
      workspace.saveMangaChapterFilter(mangaId, filter, excludedScanlators: excludedScanlators);

  @override
  Future<void> reorderCategories(List<({int id, String name})> expectedOrder, List<int> orderedIds) =>
      workspace.reorderCategories(expectedOrder, orderedIds);

  @override
  Future<int?> findExactFavoriteByTitle(String title, {required int excludeMangaId}) =>
      workspace.findExactFavoriteByTitle(title, excludeMangaId: excludeMangaId);

  @override
  Future<Set<String>> existingLocalBookKeys(Iterable<String> titles, {Directory? autoDirectory}) =>
      workspace.existingLocalBookKeys(titles, autoDirectory: autoDirectory);

  @override
  Future<MangaMaintenancePreferences> runMaintenanceNow({DateTime? deadline, bool Function()? keepGoing}) async {
    final settings = await workspace.maintenancePreferences();
    started.complete(deadline!);
    await cancelled.future;
    stillCurrent = keepGoing!();
    return settings;
  }

  @override
  void cancelMaintenance() {
    if (!cancelled.isCompleted) cancelled.complete();
  }

  @override
  Future<void> close() async {
    await workspace.close();
    releases++;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });
  late Directory support;
  late Directory base;
  late MangaAutoBackupStore store;
  late _Policy policy;
  late int opened;
  late int requests;

  setUp(() async {
    support = await Directory.systemTemp.createTemp('manga-maintenance-');
    addTearDown(() => support.delete(recursive: true));
    base = Directory(path.join(support.path, 'toolbox', 'manga'));
    store = MangaAutoBackupStore(base);
    await File(path.join(support.path, 'legal_notice.json')).writeAsString('{"seenRevision":1,"agreedRevision":1}');
    final memory = await FileNetworkModeMemory.open(File(path.join(support.path, 'network_mode.json')));
    policy = _Policy(memory: memory);
    addTearDown(policy.dispose);
    opened = requests = 0;
  });

  Future<MangaWorkspacePort> open() async {
    opened++;
    return openMangaGatewayWorkspace(
      base,
      network: policy,
      vault: MemoryMangaRemoteVault(),
      background: true,
      wifiConnected: () async => true,
      client: MockClient((r) async {
        requests++;
        return http.Response('', 503);
      }),
    );
  }

  Future<void> run({int seconds = 25, bool education = false}) => headlessAutoSync(
    DateTime.now().add(Duration(seconds: seconds)),
    support: support,
    runEducation: education,
    openGateway: () async => throw StateError('合成教务恢复失败'),
    runners: [MangaBackgroundRunner(baseDirectory: base, network: policy, openWorkspace: open)],
  );

  test('无快照、全部关闭、未到期、快照损坏或不足 6 秒均不打开漫画库', () async {
    await run();
    expect(await base.exists(), isFalse);
    await store.writeSchedule(const MangaMaintenancePreferences());
    await run();
    await store.writeSchedule(MangaMaintenancePreferences(autoBackup: true, lastBackupAt: DateTime.now()));
    await run();
    await store.writeSchedule(const MangaMaintenancePreferences(autoBackup: true));
    await run(seconds: 8);
    await File(path.join(base.path, 'maintenance_schedule.json')).writeAsString('{damaged');
    await run();
    expect(opened, 0);
    expect(await File(path.join(base.path, 'manga.db')).exists(), isFalse);
  });

  test('仅本机可调度 WebDAV，未到期或禁用同步不开库，过期快照不能授权上传', () async {
    const sync = MangaMaintenancePreferences(autoSyncEnabled: true);
    final now = DateTime.now().toUtc();
    final demand = sync.toBackgroundDemand(now: now)!;
    expect(demand.requiresNetwork, isTrue);
    expect(demand.interval, MangaMaintenancePreferences.trackInterval);
    await store.writeSchedule(MangaMaintenancePreferences(autoSyncEnabled: true, lastSyncedAt: now));
    await run();
    expect(opened, 0);
    await store.writeSchedule(sync);
    await policy.setMode(NetworkMode.local);
    policy.denied = NetworkService.mangaSync;
    await run();
    expect(opened, 0);
    policy.denied = null;
    await run();
    expect(opened, 1);
    expect(requests, 0);
  });

  test('禁用漫画自动联网时跳过更新和追踪，教务恢复失败仍执行到期的私有备份，下一次不重复', () async {
    await policy.setMode(NetworkMode.local);
    policy.denied = NetworkService.mangaAuto;
    const onlyNetwork = MangaMaintenancePreferences(autoUpdate: true, autoTrack: true, wifiOnly: false);
    await store.writeSchedule(onlyNetwork);
    await run();
    expect(opened, 0);
    final local = await openLocalMangaWorkspace(base);
    await local.saveMaintenancePreferences(onlyNetwork.copyWith(autoBackup: true));
    await local.close();
    await run(education: true);
    expect(opened, 1);
    expect(requests, 0);
    final entry = (await store.list()).single;
    expect(await File(path.join(base.path, 'autobackup', entry.fileName)).length(), entry.bytes);
    final schedule = await store.readSchedule();
    expect(schedule.lastUpdateAt, isNull);
    expect(schedule.lastTrackAt, isNull);
    expect(schedule.lastBackupAt, isNotNull);
    await run();
    expect(opened, 1);
    final reopened = await openLocalMangaWorkspace(base);
    addTearDown(reopened.close);
    expect((await reopened.maintenancePreferences()).lastBackupAt, schedule.lastBackupAt);
    expect(await reopened.lastBackupExport(), isNull);
    expect(await reopened.lastSidecarExport(), isNull);
  });

  test('创建备份期间排队修改 Wi-Fi 和保留份数，各次写入在工作区锁内合并最新状态', () async {
    final workspace = await openLocalMangaWorkspace(base);
    addTearDown(workspace.close);
    await workspace.saveMaintenancePreferences(const MangaMaintenancePreferences(autoBackup: true));
    await workspace.recordBackupExport();
    await workspace.recordSidecarExport();
    final original = (await workspace.lastBackupExport(), await workspace.lastSidecarExport());
    final (entry, _, _) = await (
      workspace.createAutoBackupNow(),
      workspace.updateMaintenancePreferences((latest) => latest.copyWith(wifiOnly: false)),
      workspace.updateMaintenancePreferences((latest) => latest.copyWith(backupKeepCount: 1)),
    ).wait;
    final prefs = await workspace.maintenancePreferences();
    expect(prefs.lastSummary, '已创建私有备份');
    expect(prefs.lastBackupAt, entry.createdAt);
    expect(prefs.wifiOnly, isFalse);
    expect(prefs.backupKeepCount, 1);
    expect((await workspace.lastBackupExport(), await workspace.lastSidecarExport()), original);
    final schedule = await store.readSchedule();
    expect(schedule.toJson(includeSummary: false), prefs.toJson(includeSummary: false));
    expect(schedule.backupDue(entry.createdAt), isFalse);
  });

  test('生产维护工厂在仅本机下仍执行已启用的更新、追踪与备份并归还工作区', () async {
    await policy.setMode(NetworkMode.local);
    final local = await openLocalMangaWorkspace(base);
    await local.saveMaintenancePreferences(
      const MangaMaintenancePreferences(autoBackup: true, autoUpdate: true, autoTrack: true, wifiOnly: false),
    );
    await local.close();
    await headlessAutoSync(
      DateTime.now().add(const Duration(seconds: 25)),
      support: support,
      runEducation: false,
      includeMaintenance: true,
      openGateway: () async => fail('禁止打开教务'),
    );
    final check = await openLocalMangaWorkspace(base);
    addTearDown(check.close);
    expect(await check.autoBackups(), hasLength(1));
    final prefs = await check.maintenancePreferences();
    expect(prefs.lastUpdateAt, isNotNull);
    expect(prefs.lastTrackAt, isNotNull);
    expect(prefs.lastBackupAt, isNotNull);
  });

  test('前台启动未登录，先恢复排程再补跑，共用百宝箱工作区，关闭漫画只撤自身需求', () async {
    await policy.setMode(NetworkMode.local);
    final foreground = await claimAccountStore();
    addTearDown(foreground.disposeForTest);
    final system = _Scheduler();
    final scheduler = BackgroundTaskScheduler(system);
    final binding = bindMangaMaintenance(support, policy, scheduler, foreground);
    final session = AppSession(
      FixtureAccounts(FixtureCampusGateway(readText: (_) async => throw StateError('无教务会话')), signedIn: false),
    );
    addTearDown(session.dispose);
    final sync = AutoSync(gateway: session.gateway, scheduler: scheduler);
    addTearDown(sync.dispose);
    final agreed = Completer<void>();
    final hooks = AppHooks(agreed: agreed.future, policy: policy);
    addTearDown(hooks.dispose);
    final done = Completer<void>();
    const prefs = MangaMaintenancePreferences(autoBackup: true);
    final db = await openLocalMangaWorkspace(base);
    await db.saveMaintenancePreferences(prefs);
    await db.close();
    final workspace = await openMangaGatewayWorkspace(
      base,
      network: policy,
      vault: MemoryMangaRemoteVault(),
      onMaintenanceChanged: (prefs) async {
        await binding.changed(prefs);
        if (prefs.lastBackupAt != null && !done.isCompleted) done.complete();
      },
    );
    addTearDown(workspace.close);
    binding.register(() async {
      opened++;
      return workspace;
    });
    watchAutoSync(session, sync, hooks, foreground, mangaSupport: support);
    await pumpEventQueue();
    expect(opened, 0);
    expect(system.plan, isNull);
    agreed.complete();
    await done.future.timeout(const Duration(seconds: 5));
    expect(opened, 1);
    expect(system.cancels, 0);
    expect(system.plan!.requiresNetwork, isFalse);
    expect(system.plan!.delay, greaterThan(const Duration(hours: 23)));
    expect(await workspace.autoBackups(), hasLength(1));
    await scheduler.schedule(const Duration(hours: 2), delay: Duration.zero);
    await workspace.saveMaintenancePreferences(const MangaMaintenancePreferences());
    expect(system.plan!.requiresNetwork, isTrue);
    expect(system.plan!.interval, const Duration(hours: 2));
    await scheduler.cancel();
    expect(system.plan, isNull);
  });

  test('100 轮真实 SQLite 交接，iOS、鸿蒙和安卓均预留三秒，取消后只关闭一次', () async {
    const budgets = [Duration(seconds: 25), Duration(minutes: 2), Duration(minutes: 8)];
    await store.writeSchedule(const MangaMaintenancePreferences(autoBackup: true));
    for (var i = 0; i < 100; i++) {
      final claim = HeadlessClaim();
      final until = DateTime.now().add(budgets[i % budgets.length]);
      final ready = Completer<_PausedWorkspace>();
      final runner = MangaBackgroundRunner(
        baseDirectory: base,
        openWorkspace: () async {
          final owner = _PausedWorkspace(await openLocalMangaWorkspace(base));
          ready.complete(owner);
          return owner;
        },
      );
      final work = headlessAutoSync(
        until,
        support: support,
        openGateway: () async => fail('禁止打开教务'),
        claim: claim,
        runners: [runner],
        runEducation: false,
      );
      try {
        final owner = await ready.future.timeout(const Duration(seconds: 3));
        expect(
          await owner.started.future.timeout(const Duration(seconds: 3)),
          until.subtract(const Duration(seconds: 3)),
        );
        final acquiring = claimAccountStore();
        if (i.isEven) await claim.release();
        final foreground = await acquiring.timeout(const Duration(seconds: 3));
        try {
          expect(foreground.resourcesConfirmed, isTrue);
          expect(owner.stillCurrent, isFalse);
          expect(owner.releases, 1);
          final check = await openLocalMangaWorkspace(base);
          try {
            expect((await check.maintenancePreferences()).enabled, isFalse);
          } finally {
            await check.close();
          }
        } finally {
          foreground.disposeForTest();
        }
        await work.timeout(const Duration(seconds: 3));
      } finally {
        await claim.release();
        claim.close();
      }
    }
  }, timeout: const Timeout(Duration(minutes: 2)));
}
