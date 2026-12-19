import 'package:flutter/services.dart';
import 'package:workmanager/workmanager.dart';

import 'package:superxd/domain/auto_sync.dart';
import 'package:superxd/domain/background_task.dart';
import 'package:superxd/domain/campus_platform.dart';

// 自动同步的系统后台任务（人工决策见 domain/auto_sync.dart）：安卓是 WorkManager 周期任务，有本机备份时不要求联网；
// iOS 是后台刷新（BGAppRefreshTask），这个标识同时登记在 ios/Runner/Info.plist 与 AppDelegate.swift，时机由系统定。
// HarmonyOS 经 superxd/background_sync 接 BackgroundTasksKit WorkSchedulerExtensionAbility（SuperXdSyncWorkAbility）。
// 任务到点后跑的是组合根 app_background_sync.dart 的入口（dispatcher），由组合根传进来。
const autoSyncTaskId = 'com.superxd.superxd.autoSync';

class WorkmanagerSyncScheduler implements BackgroundSyncScheduler, BackgroundPlanScheduler {
  WorkmanagerSyncScheduler(this.dispatcher);
  static const _ohosChannel = MethodChannel('superxd/background_sync');
  final void Function() dispatcher;
  Future<void>? _initialized;

  Future<void> _ready() => _initialized ??= Workmanager().initialize(dispatcher);

  // 同一个任务改间隔时只更新，不重排已经排好的时间（WorkManager 的 UPDATE）。
  @override
  Future<void> schedule(Duration interval, {required Duration delay}) =>
      _schedule(interval, delay, requiresNetwork: true);

  @override
  Future<void> schedulePlan(BackgroundSchedulePlan plan) =>
      _schedule(plan.interval, plan.delay, requiresNetwork: plan.requiresNetwork);

  Future<void> _schedule(Duration interval, Duration delay, {required bool requiresNetwork}) async {
    if (campusIsOhos) {
      await _ohosChannel.invokeMethod<void>('schedule', {
        'intervalMinutes': interval.inMinutes,
        'delayMinutes': delay.inMinutes,
        if (!requiresNetwork) 'requiresNetwork': false,
      });
      return;
    }
    await _ready();
    await Workmanager().registerPeriodicTask(
      autoSyncTaskId,
      autoSyncTaskId,
      frequency: interval,
      initialDelay: delay,
      constraints: Constraints(networkType: requiresNetwork ? NetworkType.connected : NetworkType.notRequired),
      existingWorkPolicy: ExistingPeriodicWorkPolicy.update,
    );
  }

  @override
  Future<void> cancel() async {
    if (campusIsOhos) {
      await _ohosChannel.invokeMethod<void>('cancel');
      return;
    }
    await _ready();
    await Workmanager().cancelByUniqueName(autoSyncTaskId);
  }
}
