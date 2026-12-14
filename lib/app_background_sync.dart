import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';
import 'package:workmanager/workmanager.dart';

import 'package:superxd/app_lifecycle.dart';
import 'package:superxd/app_session.dart';
import 'package:superxd/local/developer_settings.dart';
import 'package:superxd/app_services.dart' show openEduSchools, eduAdaptersOf;
import 'package:superxd/application/auto_sync.dart';
import 'package:superxd/application/campus_widgets.dart';
import 'package:superxd/device/diagnostic_device.dart';
import 'package:superxd/device/home_widget_publisher.dart';
import 'package:superxd/device/sync_notifications.dart';
import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/gateway/account_gateway.dart';
import 'package:superxd/local/account_store.dart';
import 'package:superxd/local/credential_store.dart';
import 'package:superxd/local/diagnostic_log.dart';
import 'package:superxd/local/legal_notice_memory.dart';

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
// 叫停后等这一轮自己停在检查点、关好账号库的时间；等不到（教务请求还在路上，最长 25 秒）就收回连接再交还引擎。
const _stopGrace = Duration(seconds: 3);

Future<void> _executeBackgroundSync({DateTime? deadline, Future<void> Function(DateTime)? ohosRun}) async {
  campusLog = debugPrint;
  if (ohosRun == null) _stopped = false;
  final until = deadline ?? DateTime.now().add(_budget);
  try {
    if (ohosRun != null || !await forwardAutoSync(until)) {
      await (_headless = (ohosRun ?? _runHeadless)(until));
    }
  } catch (error, stack) {
    // 叫停后收回了连接，这一轮再碰库报的「已关闭」是正常停下，不进错误记录。
    if (_stopped) {
      campusLog('[AutoSync] action=background result=stopped after=${error.runtimeType}');
    } else {
      campusLog('[AutoSync] action=background errorType=${error.runtimeType}\n$stack');
    }
  } finally {
    _headless = null;
  }
}

Future<void> _stopRunningBackgroundTask(String reason) async {
  _stopped = true;
  _cancelRequests?.call();
  campusLog('[AutoSync] action=background stopped=$reason');
  final headless = _headless;
  if (headless == null) return;
  if (_ohosRunning) {
    // 开库途中收到 stop 时还没有 release。等到宽限期末再取句柄，不能把空操作当作关库成功。
    await stopHeadless(headless, () async {
      final release = _release;
      if (release == null) return;
      await release();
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
Future<bool> forwardAutoSync(DateTime deadline, {Duration ackWait = _ackWait}) async {
  final app = IsolateNameServer.lookupPortByName(_portName);
  if (app == null) return false;
  final reply = ReceivePort();
  final replies = StreamIterator<Object?>(reply);
  try {
    app.send([reply.sendPort, deadline.millisecondsSinceEpoch]);
    if (!await replies.moveNext().timeout(ackWait, onTimeout: () => false)) {
      // 登记还在、前台已经没了：撤掉过期的登记（只撤这一个，期间前台重新登记的不动），自己跑。
      if (IsolateNameServer.lookupPortByName(_portName) == app) IsolateNameServer.removePortNameMapping(_portName);
      return false;
    }
    // 前台在、还没准备好（没同意协议与政策、自动同步还没接上）：这一轮不跑，也不自己开账号库，前台准备好后按到期补跑。
    if (replies.current != true) {
      campusLog('[AutoSync] action=background skipped=foreground_not_ready');
      return true;
    }
    await replies.moveNext().timeout(deadline.difference(DateTime.now()), onTimeout: () => false);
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

// 应用不在时自己跑一轮：路径与前台一致（iOS 的库在应用支持目录，iOS/鸿蒙日志与开发者设置在 device_only），没同意协议与政策时不联网；错误照样进本机错误记录。
// 跑着跑着用户打开了应用（前台登记了端口）就在下一检查点让给前台，不让两份引擎同时动一个账号库、抢同一个教务会话。
Future<void> _runHeadless(DateTime deadline) async {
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
    await headlessAutoSync(deadline, support: support, claim: claim, openGateway: () async {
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

// 应用不在时那一轮里不碰平台的部分（拆出来让测试注入应用支持目录与账号门面）：没同意协议与政策不联网，只用本机会话恢复，
// 恢复不了就算了；前台此刻已经在了就不开库（交给前台时它还没登记）；到时限、系统叫停、前台登记了端口或要回了账号库就在下一检查点停下；账号门面用完关掉。
@visibleForTesting
Future<void> headlessAutoSync(DateTime deadline, {required Directory support, required Future<AccountGateway> Function() openGateway, HeadlessClaim? claim}) async {
  final legal = await LegalNoticeMemory.open(File(path.join(support.path, 'legal_notice.json')));
  if (legal.agreedRevision == null || _stopped || !deadline.isAfter(DateTime.now())) return;
  ensureCampusClock();
  if (IsolateNameServer.lookupPortByName(_portName) != null) {
    campusLog('[AutoSync] action=background skipped=foreground');
    return;
  }
  final gateway = claim == null ? await openGateway() : await claim.open(openGateway);
  if (gateway == null) {
    campusLog('[AutoSync] action=background skipped=handed_over');
    return;
  }
  _cancelRequests = gateway.cancelActiveRequests;
  try {
    if (_stopped || (claim?.released ?? false) || !deadline.isAfter(DateTime.now())) return;
    if (!(await gateway.restoreLocalSession()).ok) {
      campusLog('[AutoSync] action=background skipped=no_session');
      return;
    }
    // 后台这份引擎里也发同步结果通知（插件在后台引擎里同样注册），点开进同步记录。
    await AutoSync(gateway: gateway, generation: () => gateway.generation, notices: SyncNotifications()).runIfDue(
      keepGoing: () => !_stopped && !(claim?.released ?? false) && DateTime.now().isBefore(deadline) && IsolateNameServer.lookupPortByName(_portName) == null,
    );
    if (campusIsOhos && !_stopped && !(claim?.released ?? false)) {
      try {
        await CampusWidgets(gateway: gateway, port: HomeWidgetPublisher()).refresh(signedIn: true);
      } catch (error, stack) {
        campusLog('[Widget] action=background_refresh errorType=${error.runtimeType}\n$stack');
      }
    }
  } finally {
    _cancelRequests = null;
    await gateway.close();
  }
}

// 后台那份自己跑一轮期间登记的端口（人工决策见文件头 11-19 那条）：前台起来时发来回话端口，这里马上关掉账号门面
// （在途的教务请求当场中断、没提交的事务回滚）再回话；要回去以后不再开库，开到一半的开完马上关。同一时刻只有一份后台任务（WorkManager 的唯一任务）。
@visibleForTesting
class HeadlessClaim {
  HeadlessClaim() {
    IsolateNameServer.removePortNameMapping(_headlessName);
    IsolateNameServer.registerPortWithName(_port.sendPort, _headlessName);
    _port.listen((message) {
      if (message is SendPort) unawaited(_handOver(message));
    });
  }

  final _port = ReceivePort();
  bool _released = false;
  Future<AccountGateway?>? _opening;

  // 前台要回了账号库：这一轮在下一检查点停下。
  bool get released => _released;

  Future<AccountGateway?> open(Future<AccountGateway> Function() opener) {
    if (_released) return Future.value(null);
    return _opening = opener().then((gateway) async {
      if (!_released) return gateway;
      await gateway.close();
      return null;
    });
  }

  Future<void> _handOver(SendPort reply) async {
    _released = true;
    try {
      await (await _opening)?.close();
    } catch (error, stack) {
      campusLog('[AutoSync] action=hand_over errorType=${error.runtimeType}\n$stack');
    } finally {
      campusLog('[AutoSync] action=background handed_over=true');
      reply.send(true);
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
      _claimByPort(releaseWait),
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

Future<void> _claimByPort(Duration releaseWait) async {
  final headless = IsolateNameServer.lookupPortByName(_headlessName);
  if (headless == null) return;
  final reply = ReceivePort();
  try {
    headless.send(reply.sendPort);
    final handed = await reply.first.timeout(releaseWait, onTimeout: () => false);
    campusLog('[AutoSync] action=claim handed_over=$handed');
    if (handed != true && IsolateNameServer.lookupPortByName(_headlessName) == headless) IsolateNameServer.removePortNameMapping(_headlessName);
  } finally {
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

  void attach(AutoSync autoSync) => _autoSync = autoSync;

  // 前台卡过一阵、被后台任务当成不在而撤掉了登记时，回到前台再登一次。热重启后旧登记可能还在，先撤再登。
  void register() {
    if (IsolateNameServer.lookupPortByName(_portName) == _port.sendPort) return;
    IsolateNameServer.removePortNameMapping(_portName);
    IsolateNameServer.registerPortWithName(_port.sendPort, _portName);
  }

  Future<bool> _runForwarded(DateTime until, {int? ohosRunId}) async {
    final autoSync = _autoSync;
    if (autoSync == null) {
      campusLog('[AutoSync] action=background skipped=foreground_not_ready');
      return false;
    }
    final gateway = autoSync.gateway;
    final generation = gateway is AccountGateway ? gateway.generation : null;
    var cancelled = false;
    void cancelInFlight() {
      if (cancelled) return;
      cancelled = true;
      if (gateway is AccountGateway && gateway.generation == generation) gateway.cancelActiveRequests();
    }
    if (ohosRunId != null) {
      _activeOhosRunId = ohosRunId;
      _activeOhosCancelled = false;
      _activeCancelRequests = cancelInFlight;
    }
    final remaining = until.difference(DateTime.now());
    // 转交前台也遵守后台墙钟与系统 onWorkStop 取消信号：内置青果 HTTP 与脚本在途请求均立即中断。
    final stop = Timer(remaining.isNegative ? Duration.zero : remaining, cancelInFlight);
    bool keepGoing() {
      if (cancelled) return false;
      if (ohosRunId != null && (_activeOhosCancelled || _activeOhosRunId != ohosRunId)) return false;
      return DateTime.now().isBefore(until);
    }
    try {
      await autoSync.runIfDue(keepGoing: keepGoing);
    } catch (error, stack) {
      if (ohosRunId != null && _activeOhosCancelled) {
        campusLog('[AutoSync] action=forwarded result=stopped after=${error.runtimeType}');
      } else {
        campusLog('[AutoSync] action=forwarded errorType=${error.runtimeType}\n$stack');
      }
    } finally {
      stop.cancel();
      if (ohosRunId != null && _activeOhosRunId == ohosRunId) {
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

  void _dispose() {
    if (campusIsOhos && IsolateNameServer.lookupPortByName(_portName) == _port.sendPort) {
      _ohosBgSyncChannel.setMethodCallHandler(null);
    }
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
      reply.send(true);
      final until = DateTime.fromMillisecondsSinceEpoch(deadline);
      unawaited(_runForwarded(until).whenComplete(() => reply.send(true)));
    }
  }
}

// 自动同步的时机：同意协议与政策之后才开始（同意之前不联网）。启动、切换账号或退出时重读设置、排好或撤掉后台任务，
// 登录着的到期就补跑一轮；回到前台时也看一眼到没到期（iOS 的后台刷新由系统定时机，常常靠这里补上）。这些都是用户打开着应用（foreground）；
// 启动时只是读回本机会话，之后代次变了才是真的重新登录（relogin，清掉登录过期的暂停）。
void watchAutoSync(AppSession session, AutoSync autoSync, AppHooks hooks, ForegroundSync foreground) {
  Future<void> changed({required bool relogin}) async {
    await autoSync.accountChanged(signedIn: session.loggedIn, relogin: relogin);
    if (session.loggedIn) await autoSync.runIfDue(foreground: true);
  }

  // [人工决策-2026-12-13 17:45:59] 「仅本机」时教务自动同步仍由自己的开关控制。
  // 前台端口已登记，同意前只回「未就绪」。同意后立即允许转交，启动补跑仍等首屏稳定。
  hooks.afterAgreed('AutoSyncAttach', () => foreground.attach(autoSync), service: NetworkService.eduAuto);
  hooks.afterAgreed('AutoSync', () {
    var generation = session.generation, loggedIn = session.loggedIn;
    session.addListener(() {
      if (session.generation == generation && session.loggedIn == loggedIn) return;
      generation = session.generation;
      loggedIn = session.loggedIn;
      unawaited(changed(relogin: true).catchError((Object error, StackTrace stack) => campusLog('[AutoSync] action=watch errorType=${error.runtimeType}\n$stack')));
    });
    hooks.onResume('AutoSyncPort', foreground.register, agreedOnly: false);
    hooks.onResume('AutoSync', () {
      if (session.loggedIn) return autoSync.runIfDue(foreground: true);
    }, service: NetworkService.eduAuto, background: true);
    return changed(relogin: false);
  }, service: NetworkService.eduAuto, background: true);
}
