import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/app_background_sync.dart';
import 'package:superxd/app_lifecycle.dart';
import 'package:superxd/app_session.dart';
import 'package:superxd/application/auto_sync.dart';
import 'package:superxd/device/sync_notifications.dart';
import 'package:superxd/domain/anime_maintenance_models.dart';
import 'package:superxd/domain/auto_sync.dart';
import 'package:superxd/domain/background_task.dart';
import 'package:superxd/domain/feature_flags.dart';
import 'package:superxd/domain/manga_maintenance_models.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/local/anime_maintenance_store.dart';
import 'package:superxd/local/rollout_memory.dart';

import 'fixture_campus_gateway.dart';
import 'page_fixture_support.dart';

class _System implements BackgroundSyncScheduler, BackgroundPlanScheduler {
  BackgroundSchedulePlan? plan;
  bool fail = false;
  int cancellations = 0;
  final scheduled = Completer<void>();

  @override
  Future<void> schedule(Duration interval, {required Duration delay}) async => throw StateError('应使用合并计划');

  @override
  Future<void> schedulePlan(BackgroundSchedulePlan value) async {
    if (fail) throw StateError('系统未确认');
    plan = value;
    if (!scheduled.isCompleted) scheduled.complete();
  }

  @override
  Future<void> cancel() async {
    cancellations++;
    plan = null;
  }
}

class _Notices extends SyncNotifications {
  int requests = 0;
  bool allow = false;
  final prompted = Completer<void>();
  Completer<bool>? decision;

  @override
  Future<bool> request() async {
    requests++;
    if (!prompted.isCompleted) prompted.complete();
    return decision == null ? allow : await decision!.future;
  }
}

class _Gate implements FeatureGate {
  final checked = Completer<void>();

  @override
  Stream<void> get changes => const Stream.empty();

  @override
  bool isOn(FeatureFlag flag) {
    expect(flag, animeFlag);
    if (!checked.isCompleted) checked.complete();
    return false;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const off = AnimeMaintenancePreferences();
  const on = AnimeMaintenancePreferences(enabled: true, wifiOnly: false, intervalHours: 6);

  test('提醒默认关闭，UTC 到期时间不受时区和系统时钟回拨影响', () {
    final now = DateTime.utc(2026, 1, 1);
    expect((off.enabled, off.intervalHours, off.wifiOnly, off.respectQuietHours), (false, 12, true, true));
    expect(off.toBackgroundDemand(now: now), isNull);
    expect(off.due(now), isFalse);
    final saved = on.copyWith(lastCheckedAt: now.toLocal());
    final read = AnimeMaintenancePreferences.fromJson(saved.toJson());
    expect(read.lastCheckedAt, now);
    expect(read.lastCheckedAt!.isUtc, isTrue);
    final demand = read.toBackgroundDemand(now: now.add(const Duration(hours: 5)))!;
    expect(demand.consumer, BackgroundConsumerId.animeMaintenance);
    expect(demand.requiresNetwork, isTrue);
    expect(demand.delay, const Duration(hours: 1));
    expect(demand.interval, const Duration(hours: 6));
    expect(read.due(now), isFalse);
    expect(read.due(now.add(demand.interval - const Duration(seconds: 61))), isFalse);
    expect(read.due(now.add(demand.interval - const Duration(seconds: 30))), isTrue);
    expect(read.due(now.add(demand.interval)), isTrue);
    expect(read.due(now.subtract(const Duration(seconds: 1))), isTrue);
    for (final invalid in [
      {'enabled': 1},
      {'wifiOnly': 'false'},
      {'intervalHours': 1},
      {'lastCheckedAt': '2026-01-01T00:00:00'},
    ]) {
      expect(() => AnimeMaintenancePreferences.fromJson(invalid), throwsFormatException);
    }
  });

  test('追番、教务、漫画共享最短周期，分别撤销不影响其他消费者', () async {
    final system = _System();
    final scheduler = BackgroundTaskScheduler(system);
    await scheduler.updateAnime(on);
    await scheduler.updateManga(const MangaMaintenancePreferences(autoBackup: true));
    await scheduler.schedule(const Duration(hours: 2), delay: const Duration(hours: 2));
    expect(system.plan!.interval, const Duration(hours: 2));
    await scheduler.cancel();
    expect(system.plan!.interval, const Duration(hours: 6));
    expect(system.plan!.requiresNetwork, isFalse);
    await scheduler.updateManga(const MangaMaintenancePreferences());
    expect(system.plan!.requiresNetwork, isTrue);
    expect(system.cancellations, 0);
    await scheduler.updateAnime(off);
    expect(system.plan, isNull);
    expect(system.cancellations, 1);
  });

  late Directory support;
  setUp(() async {
    support = await Directory.systemTemp.createTemp('anime-maintenance-');
  });
  tearDown(() => support.delete(recursive: true));

  test('未经授权不保存，系统调度失败保留新值，更新频率不重复弹权限', () async {
    final foreground = await claimAccountStore();
    addTearDown(foreground.disposeForTest);
    final notices = _Notices();
    final system = _System();
    final binding = bindAnimeMaintenance(
      support, const OnlineNetworkPolicy(), BackgroundTaskScheduler(system), foreground,
      features: _Gate(), notifications: notices, timetable: () async => throw StateError('不应读课表'),
    );
    await expectLater(binding.save(on), throwsA(isA<AnimeNotificationDenied>()));
    expect((await binding.load()).enabled, isFalse);
    expect(system.plan, isNull);
    notices.allow = true;
    system.fail = true;
    await expectLater(binding.save(on), throwsA(isA<AnimeScheduleException>()));
    expect((await binding.load()).enabled, isTrue);
    system.fail = false;
    await binding.save(on.copyWith(intervalHours: 24));
    expect(notices.requests, 2);
    expect(system.plan!.interval, const Duration(hours: 24));
    await binding.cleared();
    expect(system.plan, isNull);
  });

  test('通知权限未决时立即清除，旧许可回包不能重新启用追番', () async {
    final foreground = await claimAccountStore();
    addTearDown(foreground.disposeForTest);
    final notices = _Notices()..decision = Completer<bool>();
    final system = _System();
    final binding = bindAnimeMaintenance(
      support, const OnlineNetworkPolicy(), BackgroundTaskScheduler(system), foreground,
      features: _Gate(), notifications: notices, timetable: () async => throw StateError('不应读课表'),
    );
    final saving = binding.save(on);
    await notices.prompted.future.timeout(const Duration(seconds: 2));
    await binding.cleared().timeout(const Duration(seconds: 2));
    notices.decision!.complete(true);
    await expectLater(saving, throwsStateError);
    expect((await binding.load()).enabled, isFalse);
    expect(system.plan, isNull);
    expect(await Directory('${support.path}/toolbox/anime').exists(), isFalse);
  });

  test('同意后重启先恢复排程，未登录教务仍保留追番唤醒，灰度关闭不开库', () async {
    await AnimeMaintenanceStore(support).save(on);
    final foreground = await claimAccountStore();
    addTearDown(foreground.disposeForTest);
    final system = _System();
    final scheduler = BackgroundTaskScheduler(system);
    final gate = _Gate();
    bindAnimeMaintenance(
      support, const OnlineNetworkPolicy(), scheduler, foreground,
      features: gate, timetable: () async => throw StateError('不应读课表'),
    );
    final session = AppSession(
      FixtureAccounts(FixtureCampusGateway(readText: (_) async => throw StateError('无教务会话')), signedIn: false),
    );
    addTearDown(session.dispose);
    final agreed = Completer<void>();
    final hooks = AppHooks(agreed: agreed.future);
    addTearDown(hooks.dispose);
    final sync = AutoSync(gateway: session.gateway, scheduler: scheduler);
    addTearDown(sync.dispose);
    watchAutoSync(session, sync, hooks, foreground);
    await pumpEventQueue();
    expect(system.plan, isNull);
    agreed.complete();
    await Future.wait([system.scheduled.future, gate.checked.future]).timeout(const Duration(seconds: 5));
    expect(system.plan!.interval, const Duration(hours: 6));
    expect(system.cancellations, 0);
    expect(await File('${support.path}/toolbox/anime/anime.db').exists(), isFalse);
  });

  test('后台检查不创建或改写本机灰度快照', () async {
    final file = File('${support.path}/rollout.json');
    final memory = await FileRolloutMemory.open(file, readOnly: true);
    await memory.join(memory.installId, animeFlag.id);
    expect(await file.exists(), isFalse);
    await FileRolloutMemory.open(file);
    final before = await file.readAsString();
    final saved = await FileRolloutMemory.open(file, readOnly: true);
    await saved.join(saved.installId, animeFlag.id);
    expect(await file.readAsString(), before);
  });
}
