import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';
import 'package:synchronized/synchronized.dart';
import 'package:workmanager/workmanager.dart';

import 'package:superxd/app_lifecycle.dart';
import 'package:superxd/app_services.dart' show AnimeMaintenanceBinding, MangaMaintenanceBinding, openEduSchools, eduAdaptersOf, relayBase;
import 'package:superxd/app_session.dart';
import 'package:superxd/application/app_accounts.dart';
import 'package:superxd/application/auto_sync.dart';
import 'package:superxd/application/campus_timetable.dart';
import 'package:superxd/application/campus_widgets.dart';
import 'package:superxd/application/network_preference.dart';
import 'package:superxd/application/rollouts.dart';
import 'package:superxd/device/diagnostic_device.dart';
import 'package:superxd/device/home_widget_publisher.dart';
import 'package:superxd/device/manga_external_storage.dart';
import 'package:superxd/device/manga_signed_verifier.dart';
import 'package:superxd/device/sync_notifications.dart';
import 'package:superxd/domain/anime_maintenance_models.dart';
import 'package:superxd/domain/auto_sync.dart';
import 'package:superxd/domain/background_task.dart';
import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/course_occurrence.dart';
import 'package:superxd/domain/feature_flags.dart';
import 'package:superxd/domain/manga_maintenance_models.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/gateway/account_gateway.dart';
import 'package:superxd/gateway/anime/anime_background_runner.dart';
import 'package:superxd/gateway/maintenance_network.dart';
import 'package:superxd/gateway/manga/manga_background_runner.dart';
import 'package:superxd/gateway/manga/manga_gateway_workspace.dart';
import 'package:superxd/local/account_store.dart';
import 'package:superxd/local/anime_maintenance_store.dart';
import 'package:superxd/local/credential_store.dart';
import 'package:superxd/local/developer_settings.dart';
import 'package:superxd/local/diagnostic_log.dart';
import 'package:superxd/local/legal_notice_memory.dart';
import 'package:superxd/local/manga_auto_backup.dart';
import 'package:superxd/local/network_mode_memory.dart';
import 'package:superxd/local/rollout_memory.dart';
import 'package:superxd/relay/app_account_vault.dart';

// 自动同步的组合根接线（人工决策见 domain/auto_sync.dart）。系统后台任务每次都另起一份 Flutter 引擎跑 autoSyncDispatcher
// （HarmonyOS 由 SuperXdSyncWorkAbility 优先转交前台引擎，应用未运行时启动无界面引擎跑 ohosAutoSyncEntrypoint）：
// 应用开着时（同一进程里有前台登记的端口或存活的前台通道）交给前台那份同步——用它已经开着的账号门面与教务会话，不让两份引擎同时动一个账号库、
// 抢同一个教务会话；应用不在时自己开账号库跑一轮，只用本机会话恢复，恢复不了就算了（不自动登录、不清活动账号、不打扰）。
// 任务的结果一律报成功：没同步成的由自动同步按间隔与网络规则下次再来，不交给系统的失败重试（除会话恢复的一次重放外不自动重试）。
//
// [人工决策-2026-11-19 12:48:20] 同一进程里同一时刻只让一份引擎用账号库（用户选「保留后台，修并发」）：11-19 早上用户打开应用课表、成绩一直在读取，
// 模拟器上复现为永久卡死——后台任务那份与前台各开一条连接连同一个库，sqflite 整个进程只有一条原生工作线程，一边拿着写锁等下一句、另一边在同一条线程上等锁，
// 谁也走不了。做法：前台启动一开始、开账号库之前就登记（claimAccountStore），后台任务来了一律交给前台（前台还没准备好就这次不跑），前台在时后台那份不开库；
// 后台那份自己跑着时用户打开了应用，前台先让它停下、关好账号库（在途的教务请求当场中断，HeadlessClaim）再开库。

// [人工决策-2026-12-18 17:20:23] 7C 一个系统任务按各消费者最早到期时间和最小周期调度。
// 原有 schedule 和 cancel 只更新教务需求。跨次更新以单调时钟扣掉经过的时间，不把另一方的到期时刻向后推。
class BackgroundTaskScheduler implements BackgroundSyncScheduler {
  BackgroundTaskScheduler(this._system);
  final BackgroundSyncScheduler _system;
  final _lock = Lock();
  final _elapsed = Stopwatch()..start();
  final _demands = <BackgroundConsumerId, ({BackgroundDemand demand, Duration due})>{};

  @override
  Future<void> schedule(Duration interval, {required Duration delay}) => update(BackgroundDemand(
    consumer: BackgroundConsumerId.eduAutoSync, enabled: true, interval: interval, delay: delay, requiresNetwork: true,
  ));

  @override
  Future<void> cancel() => remove(BackgroundConsumerId.eduAutoSync);

  Future<void> remove(BackgroundConsumerId consumer) => _lock.synchronized(() async {
    _demands.remove(consumer);
    await _apply();
  });

  Future<void> update(BackgroundDemand demand) {
    if (!demand.enabled) return remove(demand.consumer);
    if (demand.interval <= Duration.zero) throw ArgumentError.value(demand.interval, 'interval');
    final due = _elapsed.elapsed + demand.delay;
    return _lock.synchronized(() async {
      _demands[demand.consumer] = (demand: demand, due: due);
      await _apply();
    });
  }

  Future<void> updateManga(MangaMaintenancePreferences preferences) {
    final demand = preferences.toBackgroundDemand(now: DateTime.now());
    return demand == null ? remove(BackgroundConsumerId.mangaMaintenance) : update(demand);
  }

  Future<void> updateAnime(AnimeMaintenancePreferences preferences) {
    final demand = preferences.toBackgroundDemand(now: DateTime.now());
    return demand == null ? remove(BackgroundConsumerId.animeMaintenance) : update(demand);
  }

  Future<void> _apply() {
    final now = _elapsed.elapsed;
    final plan = BackgroundSchedulePlan.merge(_demands.values.map((item) => BackgroundDemand(
      consumer: item.demand.consumer, enabled: true, interval: item.demand.interval,
      delay: item.due - now, requiresNetwork: item.demand.requiresNetwork,
    )));
    if (plan == null) return _system.cancel();
    if (_system case final BackgroundPlanScheduler adapter) return adapter.schedulePlan(plan);
    return _system.schedule(plan.interval, delay: plan.delay);
  }
}

const _portName = 'superxd_auto_sync';
// 后台那份自己跑一轮期间登记的端口：前台起来时经它要回账号库。
const _headlessName = 'superxd_auto_sync_headless';
// HarmonyOS 延迟任务通道：前台用于接收 SuperXdSyncWorkAbility 的转交，无界面后台引擎用于接收取消与回报完成。
const _ohosBgSyncChannel = MethodChannel('superxd/background_sync');
// 前台收到后先回一声；这么久没回声说明登记的前台已经不在了。
const _ackWait = Duration(seconds: 5);
// 前台等后台那份停下、关好账号库的时间：中断在途请求、回滚没提交的事务都是毫秒级；等不到（那份引擎已经没了、登记还在）就照常开库。
const _releaseWait = Duration(seconds: 5);

// 系统给一次后台任务的时间：iOS 后台刷新约 30 秒、鸿蒙延迟任务约 2 分钟、安卓 WorkManager 10 分钟；均留出收尾余量。
// 到点了这一轮在下一检查点停下（同步按检查点逐项来，停下的部分下次再同步），交给前台跑时同样按它等、也按它停。
Duration get _budget => campusIsIos ? const Duration(seconds: 25) : campusIsOhos ? const Duration(minutes: 2) : const Duration(minutes: 8);

// 系统把正在跑的任务叫停（取消、超时、被抢占）：这一轮在下一检查点停下。
var _stopped = false;
Future<void>? _headless;
// 这份引擎自己开的账号库连接：叫停后等不到检查点就直接收回（人工决策见 local/account_store.dart 的 release）。
Future<void> Function()? _release;
void Function()? _cancelRequests;
HeadlessClaim? _activeClaim;
// 叫停后等这一轮自己停在检查点、关好账号库的时间；等不到（教务请求还在路上，最长 25 秒）就收回连接再交还引擎。
const _stopGrace = Duration(seconds: 3);

Future<void> _executeBackgroundSync({DateTime? deadline, Future<void> Function(DateTime)? ohosRun}) async {
  campusLog = debugPrint;
  if (ohosRun == null) _stopped = false;
  final until = deadline ?? DateTime.now().add(_budget);
  Future<void>? stopping;
  final timer = ohosRun == null ? Timer(until.difference(DateTime.now()), () {
    stopping = _stopRunningBackgroundTask('timeout');
  }) : null;
  try {
    var confirmed = true;
    if (ohosRun == null && await forwardAutoSync(until, onUnconfirmed: () => confirmed = false)) return;
    if (!_stopped) {
      await (_headless = ohosRun != null ? ohosRun(until) : _runHeadless(until, confirmed: confirmed));
    }
  } catch (error, stack) {
    // 叫停后收回了连接，这一轮再碰库报的「已关闭」是正常停下，不进错误记录。
    if (_stopped) {
      campusLog('[AutoSync] action=background result=stopped after=${error.runtimeType}');
    } else {
      campusLog('[AutoSync] action=background errorType=${error.runtimeType}\n$stack');
    }
  } finally {
    timer?.cancel();
    _headless = null;
    await stopping;
  }
}

Future<void> _stopRunningBackgroundTask(String reason) async {
  _stopped = true;
  _cancelRequests?.call();
  campusLog('[AutoSync] action=background stopped=$reason');
  final headless = _headless;
  if (headless == null) return;
  final claim = _activeClaim;
  if (_ohosRunning || claim != null) {
    // 开库途中收到 stop 时还没有 release。等到宽限期末再取句柄，不能把空操作当作关库成功。
    await stopHeadless(headless, () async {
      if (_headless != headless) return;
      final release = _release;
      if (release == null && claim == null) return;
      if (claim != null) {
        await claim.release();
      } else {
        await release!();
      }
      _ohosReleased = true;
    });
  } else {
    await stopHeadless(headless, _release ?? () async {});
  }
}

@pragma('vm:entry-point')
void autoSyncDispatcher() {
  Workmanager().executeTask(
    (task, input) async {
      await _executeBackgroundSync();
      return true;
    },
    // 回调一完成插件就销毁这份引擎（插件等这个回调做完）：先等这一轮停在检查点、关好账号库；等不到就收回连接（进行中的事务回滚）再返回，
    // 引擎销毁时这份引擎开的连接一条不留。
    onTaskStopped: (task, reason) => _stopRunningBackgroundTask(reason.name),
  );
}

// HarmonyOS WorkSchedulerExtensionAbility（SuperXdSyncWorkAbility）在应用关闭时拉起的无界面 Dart 入口：
// 先由原生确认所有权，再复用教务同步流程，完成后通知原生侧刷新桌面卡片并销毁引擎。
var _ohosRunning = false;
var _ohosReleased = false;

@pragma('vm:entry-point')
Future<void> ohosAutoSyncEntrypoint() async {
  WidgetsFlutterBinding.ensureInitialized();
  await runOhosHeadless(_runHeadless);
}

// 只允许本轮接收 stop。处理器装好之前的停止由原生暂存，ready 回包前的停止也不能被重置。
@visibleForTesting
Future<void> runOhosHeadless(Future<void> Function(DateTime) run) async {
  if (_ohosRunning) return;
  _ohosRunning = true;
  _ohosReleased = false;
  _stopped = false;
  Future<void>? stopping;
  final deadline = DateTime.now().add(_budget);
  Future<void> stop(String reason) => stopping ??= _stopRunningBackgroundTask(reason);
  final timer = Timer(_budget, () => unawaited(stop('timeout')));
  _ohosBgSyncChannel.setMethodCallHandler((call) async {
    if (call.method != 'stop') return null;
    await stop('work_stopped');
    return _headless == null || _ohosReleased;
  });
  try {
    final allowed = await _ohosBgSyncChannel.invokeMethod<bool>('ready');
    if (allowed != true || _stopped) {
      _stopped = true;
      return;
    }
    // 鸿蒙已由原生决定转交还是自己跑。前台中途出现时让出库，不再经端口启动另一轮。
    await _executeBackgroundSync(deadline: deadline, ohosRun: run);
  } finally {
    timer.cancel();
    _ohosBgSyncChannel.setMethodCallHandler(null);
    try {
      await stopping;
      await _ohosBgSyncChannel.invokeMethod<void>('complete', {'stopped': _stopped});
    } catch (_) {
    } finally {
      _ohosRunning = false;
      _stopped = false;
    }
  }
}

// 叫停后的收尾（拆出来给测试）：这一轮 grace 内停下就算了，否则收回连接。返回是不是收回的。
@visibleForTesting
Future<bool> stopHeadless(Future<void> headless, Future<void> Function() release, {Duration grace = _stopGrace}) async {
  final settled = await headless.then((_) => true, onError: (Object _) => true).timeout(grace, onTimeout: () => false);
  if (settled) return false;
  try {
    await release();
    campusLog('[AutoSync] action=background released=true');
  } catch (error, stack) {
    campusLog('[AutoSync] action=release errorType=${error.runtimeType}\n$stack');
  }
  return true;
}

// 交给前台那份跑，等它跑完；返回交没交出去。ackWait 只有测试改短。
@visibleForTesting
Future<bool> forwardAutoSync(DateTime deadline, {Duration ackWait = _ackWait, VoidCallback? onUnconfirmed}) async {
  final app = IsolateNameServer.lookupPortByName(_portName);
  if (app == null) return false;
  final reply = ReceivePort();
  final replies = StreamIterator<Object?>(reply);
  try {
    app.send([reply.sendPort, deadline.millisecondsSinceEpoch]);
    if (!await replies.moveNext().timeout(ackWait, onTimeout: () => false)) {
      // 撤过期登记仅允许教务沿用现有流程，本轮无所有权证明，不运行漫画消费者。
      onUnconfirmed?.call();
      if (IsolateNameServer.lookupPortByName(_portName) == app) IsolateNameServer.removePortNameMapping(_portName);
      return false;
    }
    // 前台在、还没准备好（没同意协议与政策、自动同步还没接上）：这一轮不跑，也不自己开账号库，前台准备好后按到期补跑。
    final ack = replies.current;
    if (ack != true && ack is! SendPort) {
      campusLog('[AutoSync] action=background skipped=foreground_not_ready');
      return true;
    }
    // 原生停止也要传给代跑的前台。回复端口只属于本轮，不会误停下一轮。
    if (ack is SendPort) {
      _cancelRequests = () => ack.send(true);
      if (_stopped) _cancelRequests!();
    }
    try {
      await replies.moveNext().timeout(deadline.difference(DateTime.now()), onTimeout: () => false);
    } finally {
      _cancelRequests = null;
    }
    campusLog('[AutoSync] action=background forwarded=true');
    return true;
  } finally {
    await replies.cancel();
    reply.close();
  }
}

// 本机专用目录（日志与开发者设置）：iOS 与 HarmonyOS 均放进应用支持目录下的 device_only（与 main.dart 保持一致）。
@visibleForTesting
Directory backgroundDeviceOnlyDirectory(Directory support) =>
    (campusIsIos || campusIsOhos) ? Directory(path.join(support.path, 'device_only')) : support;

Directory _mangaBase(Directory support) => Directory(path.join(support.path, 'toolbox', 'manga'));

// 只在前台借用百宝箱持有的工作区，避免首屏补跑与手动打开各自开库。
MangaMaintenanceBinding bindMangaMaintenance(
  Directory support,
  NetworkPolicy policy,
  BackgroundTaskScheduler scheduler,
  ForegroundSync foreground,
) => (
  register: (open) => foreground.registerRunner(MangaBackgroundRunner(
    baseDirectory: _mangaBase(support), openWorkspace: open, ownsWorkspace: false, network: policy,
  )),
  changed: scheduler.updateManga,
);

// 每个无界面引擎独立实例化消费者，开库前先由 runner 核对轻量排程、策略和剩余预算。
BackgroundTaskRunner _headlessManga(Directory support, NetworkPolicy policy) {
  final base = _mangaBase(support);
  return MangaBackgroundRunner(
    baseDirectory: base,
    network: policy,
    openWorkspace: () async {
      // 无界面引擎不依赖临时目录插件。拿不到构建号时按零限制扩展，仍可执行本机备份。
      var build = 0;
      if (policy.allows(NetworkService.mangaAuto)) {
        try {
          final info = await PackageInfo.fromPlatform().timeout(const Duration(seconds: 2));
          build = int.tryParse(info.buildNumber) ?? 0;
        } catch (error, stack) {
          campusLog('[Manga] action=background_build errorType=${error.runtimeType}\n$stack');
        }
      }
      return openMangaGatewayWorkspace(
        base,
        externalStorage: DeviceMangaExternalStorage(baseDirectory: base),
        network: policy,
        background: true,
        appBuild: build,
        envelopeVerifier: const DeviceMangaSignedVerifier(),
      );
    },
  );
}

// 调度和用户保存共享锁。系统排程失败时偏好已生效，调用方回读当前设置。
AnimeMaintenanceBinding bindAnimeMaintenance(
  Directory support,
  NetworkPolicy policy,
  BackgroundTaskScheduler scheduler,
  ForegroundSync foreground, {
  required FeatureGate features,
  required Future<CampusTimetable> Function() timetable,
  AppAccounts? accounts,
  SyncNotifications? notifications,
}) {
  final notices = notifications ?? SyncNotifications();
  final store = AnimeMaintenanceStore(support);
  final changes = Lock();
  final saves = Lock();
  var generation = 0;
  bool enabled() => (accounts?.loaded ?? true) && features.isOn(animeFlag);
  Future<void> refresh() => changes.synchronized(() async {
    final preferences = await store.read();
    if (preferences.enabled) await scheduler.updateAnime(preferences);
  });
  final runner = AnimeBackgroundRunner(
    support: support,
    network: policy,
    enabled: enabled,
    timetable: timetable,
    onWifi: maintenanceWifiConnected,
    notify: notices.showAnime,
    onChecked: refresh,
  );
  foreground.registerRunner(runner);
  foreground._restoreAnime = refresh;
  void checkAccess() {
    // 灰度和联网策略只控制执行，不改用户的周期偏好，协议同意前也不触碰系统排程。
    if (!enabled() || !policy.allows(NetworkService.animeAuto) || !policy.allows(NetworkService.animeBrowse)) runner.cancel();
  }
  final subscription = features.changes.listen((_) => checkAccess());
  if (policy case final Listenable listenable) listenable.addListener(checkAccess);
  accounts?.addListener(checkAccess);
  foreground._detachAnime = () {
    generation++;
    if (policy case final Listenable listenable) listenable.removeListener(checkAccess);
    accounts?.removeListener(checkAccess);
    runner.cancel();
    return subscription.cancel();
  };
  return (
    load: store.read,
    save: (preferences) {
      final expected = generation;
      void ensureCurrent() {
        if (generation != expected) throw StateError('动漫偏好已清除');
      }
      // 权限对话框不能阻塞清除。保存按发起顺序执行，清除后旧对话框返回也不能重建偏好。
      return saves.synchronized(() async {
        ensureCurrent();
        if (preferences.enabled && !(await store.read()).enabled) {
          ensureCurrent();
          if (!await notices.request()) throw const AnimeNotificationDenied();
        }
        await changes.synchronized(() async {
          ensureCurrent();
          runner.cancel();
          final committed = await store.save(preferences);
          ensureCurrent();
          try {
            await scheduler.updateAnime(committed);
          } catch (error, stack) {
            Error.throwWithStackTrace(AnimeScheduleException(error), stack);
          }
        });
      });
    },
    cleared: () {
      generation++;
      runner.cancel();
      return changes.synchronized(() async {
        await Future.wait([store.clear(), scheduler.remove(BackgroundConsumerId.animeMaintenance)]);
      });
    },
  );
}

// 仅在偏好启用且已到期时读取本机灰度、账号和构建号，不拉配置，不把灰度写回磁盘。
Future<AnimeMaintenanceGate> _backgroundAnimeGate(Directory support) async {
  const limit = Duration(seconds: 2);
  final memory = await FileRolloutMemory.open(File(path.join(support.path, 'rollout.json')), readOnly: true);
  final account = relayBase() == null ? null : (await SecureAppAccountVault().read(appAccountSlot).timeout(limit))?.accountId;
  final info = await PackageInfo.fromPlatform().timeout(limit);
  final rollouts = Rollouts(
    memory: memory,
    channel: appFlavor ?? 'development',
    platform: campusRelayPlatform,
    versionCode: int.parse(info.buildNumber),
    accountId: () => account,
  );
  return (enabled: () => rollouts.isOn(animeFlag), dispose: rollouts.dispose);
}

BackgroundTaskRunner _headlessAnime(Directory support, NetworkPolicy policy, AccountGateway? gateway) =>
    AnimeBackgroundRunner(
      support: support,
      network: policy,
      enabled: () => animeFlag.fallback,
      openGate: () => _backgroundAnimeGate(support),
      timetable: () async => gateway == null
          ? const CampusTimetable([], gap: TimetableGap.signedOut)
          : campusTimetableToday(gateway, signedIn: gateway.activeSession != null),
      onWifi: maintenanceWifiConnected,
      notify: SyncNotifications().showAnime,
    );

// 教务已先单独执行。漫画本机备份须使用同样受限的策略。动漫检查自行另核对浏览权限和灰度。
Iterable<BackgroundTaskRunner> _allowedRunners(Iterable<BackgroundTaskRunner> runners, NetworkPolicy policy) =>
    runners.where((runner) => switch (runner.consumer) {
      BackgroundConsumerId.eduAutoSync => false,
      BackgroundConsumerId.mangaMaintenance => policy.allows(NetworkService.mangaAuto) ||
          runner is MangaBackgroundRunner && !runner.network.allows(NetworkService.mangaAuto),
      BackgroundConsumerId.animeMaintenance => policy.allows(NetworkService.animeAuto),
    });

// 应用不在时自己跑一轮：路径与前台一致（iOS 的库在应用支持目录，iOS/鸿蒙日志与开发者设置在 device_only），没同意协议与政策时不联网；错误照样进本机错误记录。
// 跑着跑着用户打开了应用（前台登记了端口）就在下一检查点让给前台，不让两份引擎同时动一个账号库、抢同一个教务会话。
Future<void> _runHeadless(DateTime deadline, {bool confirmed = true}) async {
  final support = await getApplicationSupportDirectory();
  if (campusIsIos) await databaseFactory.setDatabasesPath(path.join(support.path, 'databases'));
  final external = campusIsAndroid ? await getExternalStorageDirectory() : null;
  final deviceOnly = backgroundDeviceOnlyDirectory(support);
  final logs = await DiagnosticLog.open(
    directory: Directory(path.join((external ?? deviceOnly).path, 'logs')),
    exports: Directory(path.join((await getTemporaryDirectory()).path, 'diagnostics_export')),
    publish: publishDiagnosticArchive,
  );
  campusLog = logs.tee(debugPrint, scrubConsole: kReleaseMode);
  final claim = HeadlessClaim();
  try {
    // 记住了账号的，会话过期时照常用存着的密码重新登录一次再重放（用户 11-09 允许后台自动重登，隐私政策第二节写明）。
    await headlessAutoSync(deadline, support: support, claim: claim, includeMaintenance: confirmed, openGateway: () async {
      final store = await AccountStore.open();
      _release = store.release;
      try {
        final developer = await DeveloperSettings.open(File(path.join(deviceOnly.path, 'developer.json')));
        campusDiagnostics = developer.enabled;
        final schools = await openEduSchools(support, store, developer: developer, headless: true);
        return AccountGateway(store: store, credentials: SecureCredentialStore(), adaptersFactory: () => eduAdaptersOf(schools, deadline: deadline), schoolBindingGuard: schools.withSchoolBinding);
      } catch (_) {
        await store.release();
        rethrow;
      }
    });
  } finally {
    claim.close();
    _release = null;
    await logs.flush(settle: true);
  }
}

// 仅在确认前台不在、用户已同意后才接入本轮消费者。没有漫画任务时不额外读取设备偏好。
@visibleForTesting
Future<void> headlessAutoSync(
  DateTime deadline, {
  required Directory support,
  required Future<AccountGateway> Function() openGateway,
  HeadlessClaim? claim,
  Iterable<BackgroundTaskRunner> runners = const [],
  bool runEducation = true,
  bool includeMaintenance = false,
}) async {
  final legal = await LegalNoticeMemory.open(File(path.join(support.path, 'legal_notice.json')));
  if (legal.agreedRevision == null || _stopped || !deadline.isAfter(DateTime.now())) return;
  ensureCampusClock();
  if (IsolateNameServer.lookupPortByName(_portName) != null) {
    campusLog('[AutoSync] action=background skipped=foreground');
    return;
  }
  final ownership = claim ?? HeadlessClaim();
  if (ownership.released) {
    if (claim == null) ownership.close();
    campusLog('[AutoSync] action=background skipped=handed_over');
    return;
  }
  _activeClaim = ownership;
  _cancelRequests = ownership.stop;
  final timer = Timer(deadline.difference(DateTime.now()), ownership.stop);
  bool keepGoing() => !_stopped && !ownership.released && DateTime.now().isBefore(deadline) && IsolateNameServer.lookupPortByName(_portName) == null;
  try {
    AccountGateway? campus;
    if (runEducation && keepGoing()) {
      try {
        final gateway = campus = await ownership.open(openGateway);
        if (gateway != null && keepGoing()) {
          await ownership.track(() => _runEducation(gateway, keepGoing));
        }
      } catch (error, stack) {
        campusLog('[AutoSync] action=education errorType=${error.runtimeType}\n$stack');
      }
    }
    if (keepGoing() && (includeMaintenance || runners.isNotEmpty)) {
      final policy = NetworkPreference(memory: await FileNetworkModeMemory.open(File(path.join(support.path, 'network_mode.json'))));
      try {
        final consumers = [
          ...runners,
          if (includeMaintenance) ...[
            _headlessManga(support, policy),
            _headlessAnime(support, policy, campus),
          ],
        ];
        await ownership.runAdditional(_allowedRunners(consumers, policy), deadline, keepGoing);
      } finally {
        policy.dispose();
      }
    }
  } finally {
    timer.cancel();
    try {
      await ownership._finish();
    } finally {
      _activeClaim = null;
      _cancelRequests = null;
      if (claim == null) ownership.close();
    }
  }
}

Future<void> _runEducation(AccountGateway gateway, bool Function() keepGoing) async {
  if (!(await gateway.restoreLocalSession()).ok) {
    campusLog('[AutoSync] action=background skipped=no_session');
    return;
  }
  if (!keepGoing()) return;
  // 后台这份引擎里也发同步结果通知（插件在后台引擎里同样注册），点开进同步记录。
  await AutoSync(gateway: gateway, generation: () => gateway.generation, notices: SyncNotifications()).runIfDue(keepGoing: keepGoing);
  if (campusIsOhos && keepGoing()) {
    try {
      await CampusWidgets(gateway: gateway, port: HomeWidgetPublisher()).refresh(signedIn: true);
    } catch (error, stack) {
      campusLog('[Widget] action=background_refresh errorType=${error.runtimeType}\n$stack');
    }
  }
}

class _GatewayOwner implements BackgroundResourceOwner {
  _GatewayOwner(this.gateway);
  final AccountGateway gateway;

  @override
  void cancel() => gateway.cancelActiveRequests();

  @override
  Future<void> release() => gateway.close();
}

// 资源归本轮所有，不跨轮复用。开始打开前就登记，停止时先使代次失效，再按打开的逆序关闭。
// 即使某个连接关闭失败，也要等其余的收回。始终用同一个 Future 回应并发的停止、前台索回和正常退出。
class _ResourceScope implements BackgroundOwnershipCoordinator {
  final _opening = <Completer<BackgroundResourceOwner?>>[];
  final _opened = <BackgroundResourceOwner>[];
  bool _stopped = false;
  Future<void>? _releasing;
  BackgroundTaskRunner? _running;
  Completer<void>? _settled;
  final _cancelled = Completer<void>();

  @override
  bool get released => _stopped;

  @override
  Future<T?> openResource<T extends BackgroundResourceOwner>(Future<T> Function() open) async {
    if (released) return null;
    final pending = Completer<BackgroundResourceOwner?>();
    _opening.add(pending);
    T? owner;
    try {
      owner = await open();
      _opened.add(owner);
      if (released) {
        _cancel(owner.cancel);
        return null;
      }
      return owner;
    } finally {
      pending.complete(owner);
    }
  }

  // 在宽限期内优先让消费者自行收尾。旧代次再晚返回，也不能清空下一轮的请求句柄。
  Future<void> track(Future<void> Function() run) async {
    if (released) return;
    final done = _settled = Completer<void>();
    final work = Future.sync(run).whenComplete(() {
      _running = null;
      _settled = null;
      done.complete();
    });
    await Future.any([work, _cancelled.future]);
  }

  Future<void> runAdditional(Iterable<BackgroundTaskRunner> runners, DateTime deadline, bool Function() keepGoing) async {
    final until = deadline.subtract(_stopGrace);
    for (final runner in runners) {
      if (released || !keepGoing()) break;
      final remaining = until.difference(DateTime.now());
      if (remaining <= Duration.zero || remaining < runner.minimumBudget) {
        campusLog('[AutoSync] action=background consumer=${runner.consumer.name} skipped=budget');
        continue;
      }
      _running = runner;
      final timeout = Timer(remaining, stop);
      try {
        await track(() => runner.runIfDue(
          deadline: until,
          keepGoing: () => identical(_running, runner) && !released && keepGoing() && DateTime.now().isBefore(until),
          ownership: this,
        ));
      } catch (error, stack) {
        // 单个消费者失败只取消自己的在途请求。系统停止、索回与预算耗尽仍终止整轮。
        _cancel(runner.cancel);
        campusLog('[AutoSync] action=maintenance consumer=${runner.consumer.name} errorType=${error.runtimeType}\n$stack');
      } finally {
        timeout.cancel();
      }
    }
  }

  void _cancel(void Function() cancel) {
    try {
      cancel();
    } catch (error, stack) {
      campusLog('[AutoSync] action=cancel errorType=${error.runtimeType}\n$stack');
    }
  }

  void stop() {
    if (_stopped) return;
    _stopped = true;
    if (_running case final runner?) _cancel(runner.cancel);
    for (final owner in _opened) {
      _cancel(owner.cancel);
    }
    _cancelled.complete();
  }

  @override
  Future<void> release() {
    stop();
    return _finish();
  }

  // 正常完成时只封住后续认领并关库，不向已完成的任务发送取消。
  Future<void> _finish() {
    _stopped = true;
    return _releasing ??= _drain();
  }

  Future<void> _drain() async {
    var expired = false;
    if (_settled case final settled?) {
      await settled.future.timeout(_stopGrace, onTimeout: () => expired = true);
    }
    Object? failure;
    StackTrace? trace;
    for (final pending in _opening.reversed) {
      try {
        final owner = await pending.future;
        if (expired && _running == null && owner is _GatewayOwner) {
          await owner.gateway.store.release();
        } else {
          await owner?.release();
        }
      } catch (error, stack) {
        failure ??= error;
        trace ??= stack;
        campusLog('[AutoSync] action=release errorType=${error.runtimeType}\n$stack');
      }
    }
    _opened.clear();
    _opening.clear();
    if (failure != null) Error.throwWithStackTrace(failure, trace!);
  }
}

// [人工决策-2026-12-18 17:20:23] 7C 同一个端口交还后台打开的账号库、漫画库和任务句柄。
// 先通知前台已收到索回，完整释放后再确认。并发唤醒不能替换还在使用的登记。
class HeadlessClaim extends _ResourceScope {
  HeadlessClaim() {
    if (!IsolateNameServer.registerPortWithName(_port.sendPort, _headlessName)) {
      stop();
      _port.close();
      return;
    }
    _port.listen((message) {
      if (message is SendPort) unawaited(_handOver(message));
    });
  }

  final _port = ReceivePort();

  Future<AccountGateway?> open(Future<AccountGateway> Function() opener) async {
    final owner = await openResource(() async => _GatewayOwner(await opener()));
    return owner?.gateway;
  }

  Future<void> _handOver(SendPort reply) async {
    reply.send('closing');
    try {
      await release();
      campusLog('[AutoSync] action=background handed_over=true');
      reply.send(true);
    } catch (error, stack) {
      campusLog('[AutoSync] action=hand_over errorType=${error.runtimeType}\n$stack');
      reply.send(false);
    }
  }

  void close() {
    if (IsolateNameServer.lookupPortByName(_headlessName) == _port.sendPort) IsolateNameServer.removePortNameMapping(_headlessName);
    _port.close();
  }
}

// 前台启动一开始、开账号库之前调（人工决策见文件头 11-19 那条）：登记前台的端口，再让正在后台自己跑的那一轮停下、关好账号库，
// 回话了（或等不到：那份引擎已经没了、登记还在，撤掉这条登记）才返回。
Future<ForegroundSync> claimAccountStore({Duration releaseWait = _releaseWait}) async {
  final foreground = ForegroundSync._();
  try {
    await Future.wait([
      _claimByPort(releaseWait).then((confirmed) { foreground._resourcesConfirmed = confirmed; }),
      if (campusIsOhos) _claimByChannel(releaseWait),
    ]);
    return foreground;
  } catch (_) {
    foreground._dispose();
    rethrow;
  }
}

Future<void> _claimByChannel(Duration releaseWait) async {
  try {
    final acquired = await _ohosBgSyncChannel.invokeMethod<bool>('claimHeadless').timeout(releaseWait);
    if (acquired != true) throw StateError('后台账号库尚未交还');
  } on MissingPluginException {
    // 无原生插件的单元测试仍走端口交接。真实锁冲突或超时交给启动页重试。
    if (debugCampusOsOverride != CampusOs.ohos) rethrow;
  }
}

Future<bool> _claimByPort(Duration releaseWait) async {
  final headless = IsolateNameServer.lookupPortByName(_headlessName);
  if (headless == null) return true;
  final reply = ReceivePort();
  final replies = StreamIterator<Object?>(reply);
  final elapsed = Stopwatch()..start();
  try {
    headless.send(reply.sendPort);
    if (!await replies.moveNext().timeout(releaseWait, onTimeout: () => false)) {
      // 沿用教务旧版对无回应端口的处理。无法证明旧引擎已经退出，不能据此打开漫画资源。
      if (IsolateNameServer.lookupPortByName(_headlessName) == headless) IsolateNameServer.removePortNameMapping(_headlessName);
      campusLog('[AutoSync] action=claim handed_over=false');
      return false;
    }
    if (replies.current == 'closing') {
      if (!await replies.moveNext().timeout(releaseWait - elapsed.elapsed)) throw StateError('后台资源尚未交还');
    }
    final handed = replies.current == true;
    campusLog('[AutoSync] action=claim handed_over=$handed');
    if (!handed) throw StateError('后台资源交还失败');
    return true;
  } finally {
    await replies.cancel();
    reply.close();
  }
}

// 前台的登记：后台任务来了交给前台跑（到后台任务的时限为止），先回一声收到、跑完再回一声；同意协议与政策、自动同步接上之前回「这次不跑」。
class ForegroundSync {
  ForegroundSync._() {
    register();
    _port.listen(_receive);
    if (campusIsOhos) {
      try {
        _ohosBgSyncChannel.setMethodCallHandler(_onOhosWorkCall);
      } catch (_) {
      }
    }
  }

  final _port = ReceivePort();
  AutoSync? _autoSync;
  int? _activeOhosRunId;
  bool _activeOhosCancelled = false;
  VoidCallback? _activeCancelRequests;

  bool _resourcesConfirmed = false;
  Future<void> Function()? _restoreAnime;
  Future<void> Function()? _detachAnime;
  final _runners = <BackgroundConsumerId, BackgroundTaskRunner>{};
  NetworkPolicy _policy = const OnlineNetworkPolicy();

  bool get resourcesConfirmed => _resourcesConfirmed;

  void attach(AutoSync autoSync, {NetworkPolicy policy = const OnlineNetworkPolicy()}) {
    _autoSync = autoSync;
    _policy = policy;
  }

  void registerRunner(BackgroundTaskRunner runner) {
    if (runner.consumer == BackgroundConsumerId.eduAutoSync) throw ArgumentError.value(runner.consumer, 'consumer');
    _runners[runner.consumer] = runner;
  }

  // 前台卡过一阵、被后台任务当成不在而撤掉了登记时，回到前台再登一次。热重启后旧登记可能还在，先撤再登。
  void register() {
    if (IsolateNameServer.lookupPortByName(_portName) == _port.sendPort) return;
    IsolateNameServer.removePortNameMapping(_portName);
    IsolateNameServer.registerPortWithName(_port.sendPort, _portName);
  }

  Future<bool> _runForwarded(DateTime until, {int? ohosRunId, ReceivePort? cancellation, bool educationDone = false}) async {
    if (_activeCancelRequests != null || !DateTime.now().isBefore(until)) return false;
    final autoSync = _autoSync;
    if (autoSync == null) {
      campusLog('[AutoSync] action=background skipped=foreground_not_ready');
      return false;
    }
    final gateway = autoSync.gateway;
    final generation = gateway is AccountGateway ? gateway.generation : null;
    final resources = _ResourceScope();
    var inEducation = !educationDone;
    var cancelled = false;
    void cancelInFlight() {
      if (cancelled) return;
      cancelled = true;
      resources.stop();
      // 仅中断属于教务同步的在途请求，避免系统叫停后台同步时误伤同账号独立运行的前台评教操作（R1-12）。
      if (inEducation && gateway is AccountGateway && gateway.generation == generation) gateway.cancelSyncRequests();
    }
    _activeOhosRunId = ohosRunId;
    _activeOhosCancelled = false;
    _activeCancelRequests = cancelInFlight;
    cancellation?.listen((_) => cancelInFlight());
    final remaining = until.difference(DateTime.now());
    // 转交前台也遵守后台墙钟与系统 onWorkStop 取消信号：内置青果 HTTP 与脚本在途请求均立即中断。
    final stop = Timer(remaining.isNegative ? Duration.zero : remaining, cancelInFlight);
    bool keepGoing() {
      if (cancelled) return false;
      if (ohosRunId != null && (_activeOhosCancelled || _activeOhosRunId != ohosRunId)) return false;
      return DateTime.now().isBefore(until);
    }
    try {
      try {
        if (inEducation) await resources.track(() => autoSync.runIfDue(keepGoing: keepGoing));
      } catch (error, stack) {
        campusLog('[AutoSync] action=forwarded errorType=${error.runtimeType}\n$stack');
      }
      inEducation = false;
      if (_resourcesConfirmed) {
        await resources.runAdditional(_allowedRunners(_runners.values.toList(), _policy), until, keepGoing);
      }
    } catch (error, stack) {
      if (ohosRunId != null && _activeOhosCancelled) {
        campusLog('[AutoSync] action=forwarded result=stopped after=${error.runtimeType}');
      } else {
        campusLog('[AutoSync] action=forwarded errorType=${error.runtimeType}\n$stack');
      }
    } finally {
      stop.cancel();
      try {
        await resources._finish();
      } catch (error, stack) {
        _resourcesConfirmed = false;
        campusLog('[AutoSync] action=forwarded_release errorType=${error.runtimeType}\n$stack');
      }
      if (_activeOhosRunId == ohosRunId) {
        _activeOhosRunId = null;
        _activeOhosCancelled = false;
        _activeCancelRequests = null;
      }
    }
    return true;
  }

  @visibleForTesting
  Future<Object?> handleOhosWorkCall(MethodCall call) => _onOhosWorkCall(call);

  Future<Object?> _onOhosWorkCall(MethodCall call) async {
    if (call.method == 'stopSync') {
      final args = call.arguments as Map<Object?, Object?>?;
      final rawRunId = args?['runId'];
      final runId = rawRunId is int ? rawRunId : null;
      final reason = args?['reason'] as String? ?? 'work_stopped';
      if (!_activeOhosCancelled && _activeOhosRunId != null && runId == _activeOhosRunId) {
        _activeOhosCancelled = true;
        _activeCancelRequests?.call();
        campusLog('[AutoSync] action=forwarded stopped=$reason runId=$_activeOhosRunId');
      }
      return true;
    }
    if (call.method != 'runSync') return null;
    final args = call.arguments as Map<Object?, Object?>?;
    final rawDeadline = args?['deadlineMs'];
    final rawRunId = args?['runId'];
    final runId = rawRunId is int ? rawRunId : DateTime.now().microsecondsSinceEpoch;
    final until = rawDeadline is int
        ? DateTime.fromMillisecondsSinceEpoch(rawDeadline)
        : DateTime.now().add(_budget);
    // 一轮在途时，重复的原生回调不能覆盖这轮的取消句柄。到期的任务也不再碰教务。
    if (_activeOhosRunId != null || !until.isAfter(DateTime.now())) return false;
    return _runForwarded(until, ohosRunId: runId);
  }

  @visibleForTesting
  void disposeForTest() => _dispose();

  Future<void> detachAnime() async {
    final cleanup = _detachAnime;
    _detachAnime = null;
    _restoreAnime = null;
    _runners.remove(BackgroundConsumerId.animeMaintenance);
    await cleanup?.call();
  }

  void _dispose() {
    unawaited(detachAnime().catchError((Object error, StackTrace stack) {
      campusLog('[Anime] action=detach errorType=${error.runtimeType}\n$stack');
    }));
    if (campusIsOhos && IsolateNameServer.lookupPortByName(_portName) == _port.sendPort) {
      _ohosBgSyncChannel.setMethodCallHandler(null);
    }
    _activeCancelRequests?.call();
    _activeOhosRunId = null;
    _activeOhosCancelled = false;
    _activeCancelRequests = null;
    if (IsolateNameServer.lookupPortByName(_portName) == _port.sendPort) {
      IsolateNameServer.removePortNameMapping(_portName);
    }
    _port.close();
  }

  void _receive(Object? message) {
    if (message case [final SendPort reply, final int deadline]) {
      final autoSync = _autoSync;
      if (autoSync == null) {
        reply.send(false);
        return;
      }
      final cancellation = ReceivePort();
      reply.send(cancellation.sendPort);
      final until = DateTime.fromMillisecondsSinceEpoch(deadline);
      unawaited(_runForwarded(until, cancellation: cancellation).whenComplete(() {
        cancellation.close();
        reply.send(true);
      }));
    }
  }
}

// 自动同步的时机：同意协议与政策之后才开始（同意之前不联网）。启动、切换账号或退出时重读设置、排好或撤掉后台任务，
// 登录着的到期就补跑一轮；回到前台时也看一眼到没到期（iOS 的后台刷新由系统定时机，常常靠这里补上）。这些都是用户打开着应用（foreground）；
// 启动时只是读回本机会话，之后代次变了才是真的重新登录（relogin，清掉登录过期的暂停）。
void watchAutoSync(AppSession session, AutoSync autoSync, AppHooks hooks, ForegroundSync foreground, {Directory? mangaSupport}) {
  Future<void> catchUp() async {
    if (foreground._runners.isEmpty || !foreground.resourcesConfirmed) return;
    await foreground._runForwarded(DateTime.now().add(_budget), educationDone: true);
  }

  Future<void> changed({required bool relogin}) async {
    await autoSync.accountChanged(signedIn: session.loggedIn, relogin: relogin);
    if (session.loggedIn) await autoSync.runIfDue(foreground: true);
  }

  // [人工决策-2026-12-13 17:45:59] 「仅本机」时教务自动同步仍由自己的开关控制。
  // 前台端口已登记，同意前只回「未就绪」。同意后立即允许转交，启动补跑仍等首屏稳定。
  hooks.afterAgreed('AutoSyncAttach', () => foreground.attach(autoSync, policy: hooks.policy), service: NetworkService.eduAuto);
  hooks.afterAgreed('AutoSync', () async {
    var generation = session.generation, loggedIn = session.loggedIn;
    session.addListener(() {
      if (session.generation == generation && session.loggedIn == loggedIn) return;
      generation = session.generation;
      loggedIn = session.loggedIn;
      unawaited(changed(relogin: true).catchError((Object error, StackTrace stack) => campusLog('[AutoSync] action=watch errorType=${error.runtimeType}\n$stack')));
    });
    hooks.onResume('AutoSyncPort', foreground.register, agreedOnly: false);
    hooks.onResume('AutoSync', () async {
      try {
        if (session.loggedIn) await autoSync.runIfDue(foreground: true);
      } finally {
        await catchUp();
      }
    }, service: NetworkService.eduAuto, background: true);
    // 先恢复动漫、漫画需求，避免未登录时教务撤销系统已有的排程。
    if (foreground.resourcesConfirmed) {
      try {
        await foreground._restoreAnime?.call();
      } catch (error, stack) {
        campusLog('[Anime] action=restore_schedule errorType=${error.runtimeType}\n$stack');
      }
    }
    if (autoSync.scheduler case final BackgroundTaskScheduler scheduler when mangaSupport != null && foreground.resourcesConfirmed) {
      try {
        final preferences = await MangaAutoBackupStore(_mangaBase(mangaSupport)).readSchedule();
        if (preferences.enabled) await scheduler.updateManga(preferences);
      } catch (error, stack) {
        campusLog('[Manga] action=restore_schedule errorType=${error.runtimeType}\n$stack');
      }
    }
    try {
      await changed(relogin: false);
    } finally {
      await catchUp();
    }
  }, service: NetworkService.eduAuto, background: true);
}
