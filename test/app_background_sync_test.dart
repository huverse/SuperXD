import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:ui';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as path;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:superxd/app_background_sync.dart';
import 'package:superxd/app_lifecycle.dart';
import 'package:superxd/app_session.dart';
import 'package:superxd/application/network_preference.dart';
import 'package:superxd/domain/evaluation.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/domain/school_profile.dart';
import 'package:superxd/local/network_mode_memory.dart';
import 'package:superxd/application/auto_sync.dart';
import 'package:superxd/device/sync_notifications.dart';
import 'package:superxd/domain/auto_sync.dart';
import 'package:superxd/domain/background_task.dart';
import 'package:superxd/domain/campus_gateway.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/schedule_store.dart';
import 'package:superxd/domain/sync_record.dart';
import 'package:superxd/edu/kingo_client.dart';
import 'package:superxd/edu/parse_schedule.dart';
import 'package:superxd/edu/parse_terms.dart';
import 'package:superxd/gateway/account_gateway.dart';
import 'package:superxd/local/account_store.dart';

import 'fixture_campus_gateway.dart';
import 'page_fixture_support.dart';

// 前台登记的端口名（已发布的后台任务按它找前台，钉住线上取值）。
const _portName = 'superxd_auto_sync';
const _headlessName = 'superxd_auto_sync_headless';
const _term = TermRef(xn: '2026', xq: '0', label: '合成学期');

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });
  late List<String> logs;
  setUp(() {
    IsolateNameServer.removePortNameMapping(_portName);
    IsolateNameServer.removePortNameMapping(_headlessName);
    logs = [];
    final previous = campusLog;
    campusLog = logs.add;
    addTearDown(() {
      campusLog = previous;
      IsolateNameServer.removePortNameMapping(_portName);
      IsolateNameServer.removePortNameMapping(_headlessName);
    });
  });

  group('多消费者共用一个周期任务', () {
    const edu = BackgroundDemand(
      consumer: BackgroundConsumerId.eduAutoSync, enabled: true,
      interval: Duration(hours: 1), delay: Duration(minutes: 30), requiresNetwork: true,
    );
    const manga = BackgroundDemand(
      consumer: BackgroundConsumerId.mangaMaintenance, enabled: true,
      interval: Duration(hours: 2), delay: Duration(minutes: 10), requiresNetwork: false,
    );

    test('首次按最早到期，后续按最短周期，两者来自不同消费者', () {
      for (final demands in [[edu, manga], [manga, edu]]) {
        final plan = BackgroundSchedulePlan.merge(demands)!;
        expect(plan.interval, edu.interval);
        expect(plan.delay, manga.delay);
        expect(plan.requiresNetwork, isFalse);
      }
      expect(BackgroundSchedulePlan.merge([edu])!.requiresNetwork, isTrue);
      expect(BackgroundSchedulePlan.merge([]), isNull);
    });

    test('登出教务仍保留漫画唤醒，同时关闭才撤系统任务', () async {
      final system = _SystemScheduler();
      final scheduler = BackgroundTaskScheduler(system);
      final autoSync = AutoSync(gateway: _UnusedGateway(), scheduler: scheduler);
      addTearDown(autoSync.dispose);
      await Future.wait([
        scheduler.schedule(edu.interval, delay: edu.delay),
        scheduler.update(manga),
      ]);
      expect(system.pending, edu.interval);
      expect(system.delay, lessThanOrEqualTo(manga.delay));
      expect(system.delay, greaterThan(const Duration(minutes: 9)));
      await autoSync.accountChanged(signedIn: false);
      expect(system.pending, manga.interval);
      expect(system.cancels, 0);
      await scheduler.remove(BackgroundConsumerId.mangaMaintenance);
      expect(system.pending, isNull);
      expect(system.cancels, 1);
      await scheduler.update(edu);
      await scheduler.update(manga);
      await scheduler.remove(BackgroundConsumerId.mangaMaintenance);
      expect(system.pending, edu.interval);
      expect(system.cancels, 1);
    });

    test('前台接管后教务先跑，教务失败或仅本机仍可执行设备级任务', () async {
      final app = await claimAccountStore();
      addTearDown(app.disposeForTest);
      final autoSync = _RecordingAutoSync()..failure = StateError('合成失败');
      final runner = _MaintenanceRunner((ownership, keepGoing) async {
        expect(autoSync.started.isCompleted, isTrue);
        expect(keepGoing(), isTrue);
      });
      app.registerRunner(runner);
      app.attach(autoSync);
      expect(await forwardAutoSync(DateTime.now().add(const Duration(seconds: 20))), isTrue);
      expect(runner.runs, 1);
      final local = NetworkPreference(memory: FileNetworkModeMemory.memory(mode: NetworkMode.local));
      addTearDown(local.dispose);
      app.attach(autoSync, policy: local);
      expect(await forwardAutoSync(DateTime.now().add(const Duration(seconds: 20))), isTrue);
      expect(runner.runs, 2);
    });

    test('教务结束后才执行维护，各自核对策略，前一个消费者失败不阻断后一个', () async {
      final app = await claimAccountStore();
      addTearDown(app.disposeForTest);
      final sync = _RecordingAutoSync();
      addTearDown(sync.dispose);
      late bool Function() previous;
      var previousStillActive = true;
      final manga = _MaintenanceRunner((_, keepGoing) async {
        previous = keepGoing;
        throw StateError('合成失败');
      });
      final anime = _MaintenanceRunner((_, _) async {
        previousStillActive = previous();
      }, consumer: BackgroundConsumerId.animeMaintenance);
      app.registerRunner(manga);
      app.registerRunner(anime);
      app.attach(sync);
      Future<bool> run() => forwardAutoSync(DateTime.now().add(const Duration(seconds: 20)));
      final pending = run();
      await sync.started.future.timeout(const Duration(seconds: 5));
      expect((manga.runs, anime.runs), (0, 0));
      sync.gate.complete();
      expect(await pending, isTrue);
      expect((manga.runs, manga.cancels, anime.runs), (1, 1, 1));
      expect(previousStillActive, isFalse);
      expect(logs.any((entry) => entry.contains('consumer=mangaMaintenance errorType=StateError')), isTrue);
      app.attach(sync, policy: _AnimeOnlyPolicy());
      expect(await run(), isTrue);
      expect((manga.runs, anime.runs), (1, 2));
      final local = NetworkPreference(memory: FileNetworkModeMemory.memory(mode: NetworkMode.local));
      addTearDown(local.dispose);
      app.attach(sync, policy: local);
      expect(await run(), isTrue);
      expect((manga.runs, anime.runs), (2, 3), reason: '仅本机允许漫画与动漫各自执行维护');
    });
  });

  group('交给前台那份', () {
    test('前台没登记：交不出去，自己跑', () async {
      expect(await forwardAutoSync(DateTime.now().add(const Duration(minutes: 1))), isFalse);
    });

    test('前台登记了：先回一声收到，按后台任务的时限跑完再回一声，交出去了', () async {
      final autoSync = _RecordingAutoSync();
      final foreground = await claimAccountStore();
      addTearDown(foreground.disposeForTest);
      foreground.attach(autoSync);
      final deadline = DateTime.now().add(const Duration(minutes: 1));
      var returned = false;
      final forwarded = forwardAutoSync(deadline).then((value) {
        returned = true;
        return value;
      });
      await autoSync.started.future.timeout(const Duration(seconds: 5));
      expect(autoSync.keepGoing!(), isTrue, reason: '没到时限接着跑');
      await pumpEventQueue();
      expect(returned, isFalse, reason: '前台那份没跑完前后台任务不返回');
      autoSync.gate.complete();
      expect(await forwarded.timeout(const Duration(seconds: 5)), isTrue);
      expect(logs, contains('[AutoSync] action=background forwarded=true'));
    });

    test('交过去的那轮按后台任务的时限停：到点 keepGoing 就是假', () async {
      final autoSync = _RecordingAutoSync()..gate.complete();
      final foreground = await claimAccountStore();
      addTearDown(foreground.disposeForTest);
      foreground.attach(autoSync);
      final deadline = DateTime.now().add(const Duration(milliseconds: 200));
      expect(await forwardAutoSync(deadline).timeout(const Duration(seconds: 5)), isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 250));
      expect(autoSync.keepGoing!(), isFalse);
    });

    test('转交后的停止端口只取消本轮漫画，关库后才回复，晚到的停止不影响下一轮', () async {
      final app = await claimAccountStore();
      addTearDown(app.disposeForTest);
      final sync = _RecordingAutoSync()..gate.complete();
      app.attach(sync);
      final releaseGate = Completer<void>();
      final owner = _Handle(onRelease: () => releaseGate.future);
      final started = Completer<void>();
      final cancelled = Completer<void>();
      final runner = _MaintenanceRunner((ownership, keepGoing) async {
        await ownership.openResource(() async => owner);
        started.complete();
        await cancelled.future;
      }, onCancel: cancelled.complete);
      app.registerRunner(runner);
      final reply = ReceivePort();
      addTearDown(reply.close);
      final events = StreamIterator<Object?>(reply);
      addTearDown(events.cancel);
      final until = DateTime.now().add(const Duration(minutes: 1));
      IsolateNameServer.lookupPortByName(_portName)!.send([reply.sendPort, until.millisecondsSinceEpoch]);
      expect(await events.moveNext(), isTrue);
      final stop = events.current as SendPort;
      await started.future;
      var replied = false;
      final done = events.moveNext().then((value) => replied = value);
      stop.send(true);
      await cancelled.future;
      await pumpEventQueue();
      expect(replied, isFalse);
      expect(owner.releases, 1);
      expect(runner.cancels, 1);
      releaseGate.complete();
      expect(await done, isTrue);
      expect(events.current, isTrue);
      final next = _MaintenanceRunner((ownership, keepGoing) async {
        stop.send(true);
        await pumpEventQueue();
        expect(keepGoing(), isTrue);
      });
      app.registerRunner(next);
      expect(await forwardAutoSync(until), isTrue);
      expect(next.runs, 1);
      expect(next.cancels, 0);
    });

    test('前台那份出错也照常回声，后台任务不挂住', () async {
      final autoSync = _RecordingAutoSync()..failure = StateError('前台坏了');
      final foreground = await claimAccountStore();
      addTearDown(foreground.disposeForTest);
      foreground.attach(autoSync);
      expect(await forwardAutoSync(DateTime.now().add(const Duration(minutes: 1))).timeout(const Duration(seconds: 5)), isTrue);
      expect(logs.any((log) => log.startsWith('[AutoSync] action=forwarded errorType=StateError')), isTrue);
    });

    test('登记还在、前台已经不回了：撤掉这条过期的登记自己跑；前台回来再登一次', () async {
      final stale = ReceivePort();
      addTearDown(stale.close);
      IsolateNameServer.registerPortWithName(stale.sendPort, _portName);
      expect(await forwardAutoSync(DateTime.now().add(const Duration(minutes: 1)), ackWait: const Duration(milliseconds: 50)), isFalse);
      expect(IsolateNameServer.lookupPortByName(_portName), isNull);

      final foreground = await claimAccountStore();
      addTearDown(foreground.disposeForTest);
      final mine = IsolateNameServer.lookupPortByName(_portName);
      expect(mine, isNotNull);
      IsolateNameServer.removePortNameMapping(_portName);
      foreground.register();
      expect(IsolateNameServer.lookupPortByName(_portName), mine);
    });

    // 人工决策见 app_background_sync.dart 文件头 11-19 那条：前台一启动就登记，还没同意协议与政策、自动同步没接上时回「这次不跑」，后台那份也不自己开库。
    test('前台在、还没准备好：这一轮不跑，也不算交不出去（后台不开库）', () async {
      addTearDown((await claimAccountStore()).disposeForTest);
      expect(await forwardAutoSync(DateTime.now().add(const Duration(minutes: 1))).timeout(const Duration(seconds: 5)), isTrue);
      expect(logs, contains('[AutoSync] action=background skipped=foreground_not_ready'));
    });
  });

  // 人工决策见 app_background_sync.dart 文件头 11-19 那条：后台那份自己跑着时前台起来，先让它停下、关好账号库再开库。
  group('前台要回账号库', () {
    late Directory directory;
    setUp(() async => directory = await Directory.systemTemp.createTemp('claim-'));
    tearDown(() => directory.delete(recursive: true));
    Future<_CountingGateway> open() async => _CountingGateway(await AccountStore.open(directory: path.join(directory.path, 'databases')));

    test('后台那份开着库：前台来要，它关掉账号门面、撤掉登记，回话后前台才返回', () async {
      final claim = HeadlessClaim();
      final gateway = (await claim.open(open))! as _CountingGateway;
      expect(claim.released, isFalse);
      addTearDown((await claimAccountStore().timeout(const Duration(seconds: 5))).disposeForTest);
      expect(gateway.closes, 1, reason: '前台返回之前后台那份已经关好库');
      expect(claim.released, isTrue, reason: '这一轮在下一检查点停下');
      expect(logs, containsAll(['[AutoSync] action=background handed_over=true', '[AutoSync] action=claim handed_over=true']));
      claim.close();
      expect(IsolateNameServer.lookupPortByName(_headlessName), isNull);
    });

    test('有回应但关闭失败不能误报已交还，其它句柄继续收回', () async {
      final claim = HeadlessClaim();
      addTearDown(claim.close);
      final first = _Handle();
      final second = _Handle(onRelease: () async => throw StateError('合成失败'));
      await claim.openResource(() async => first);
      await claim.openResource(() async => second);
      await expectLater(claimAccountStore(), throwsStateError);
      expect([first.cancels, second.cancels, first.releases, second.releases], [1, 1, 1, 1]);
      expect(IsolateNameServer.lookupPortByName(_portName), isNull);
      expect(IsolateNameServer.lookupPortByName(_headlessName), isNotNull);
    });

    test('已收到索回但释放超时，不移除活跃登记、不再打开句柄', () async {
      final claim = HeadlessClaim();
      addTearDown(claim.close);
      final gate = Completer<void>();
      final owner = _Handle(onRelease: () => gate.future);
      await claim.openResource(() async => owner);
      final duplicate = HeadlessClaim();
      addTearDown(duplicate.close);
      expect(duplicate.released, isTrue);
      await expectLater(claimAccountStore(releaseWait: const Duration(milliseconds: 80)), throwsA(isA<TimeoutException>()));
      expect(IsolateNameServer.lookupPortByName(_headlessName), isNotNull);
      expect(await claim.openResource(() => throw StateError('不应再打开')), isNull);
      gate.complete();
      await claim.release();
      expect(owner.releases, 1);
    });

    test('还没开库就被要回去：之后不再开库；开到一半的开完马上关', () async {
      final early = HeadlessClaim();
      addTearDown((await claimAccountStore()).disposeForTest);
      var opened = 0;
      expect(await early.open(() async { opened++; return open(); }), isNull);
      expect(opened, 0);
      early.close();

      final midway = HeadlessClaim();
      final opening = Completer<_CountingGateway>();
      final result = midway.open(() => opening.future);
      final claimed = claimAccountStore();
      await pumpEventQueue();
      final gateway = await open();
      opening.complete(gateway);
      expect(await result, isNull);
      addTearDown((await claimed.timeout(const Duration(seconds: 5))).disposeForTest);
      expect(gateway.closes, greaterThan(0));
      midway.close();
    });

    test('登记还在、后台那份已经没了：等不到回话就撤掉登记照常开库', () async {
      final stale = ReceivePort();
      addTearDown(stale.close);
      IsolateNameServer.registerPortWithName(stale.sendPort, _headlessName);
      final foreground = await claimAccountStore(releaseWait: const Duration(milliseconds: 50));
      addTearDown(foreground.disposeForTest);
      expect(foreground.resourcesConfirmed, isFalse);
      expect(IsolateNameServer.lookupPortByName(_headlessName), isNull);
      expect(logs, contains('[AutoSync] action=claim handed_over=false'));
    });
  });

  // 人工决策见 AccountStore.release：叫停后等这一轮停在检查点，等不到就收回这份引擎开的连接再交还引擎。
  group('系统叫停', () {
    test('这一轮在宽限内停下就不收回', () async {
      var released = 0;
      expect(await stopHeadless(Future<void>.delayed(const Duration(milliseconds: 10)), () async => released++, grace: const Duration(seconds: 1)), isFalse);
      expect(await stopHeadless(Future<void>.error(StateError('stopped')), () async => released++, grace: const Duration(seconds: 1)), isFalse);
      expect(released, 0);
    });

    test('等不到检查点（请求还在路上）就收回连接，收回出错只记日志', () async {
      var released = 0;
      final hanging = Completer<void>();
      expect(await stopHeadless(hanging.future, () async => released++, grace: const Duration(milliseconds: 20)), isTrue);
      expect(released, 1);
      expect(logs, contains('[AutoSync] action=background released=true'));
      expect(await stopHeadless(hanging.future, () async => throw StateError('closed'), grace: const Duration(milliseconds: 20)), isTrue);
      expect(logs.last, startsWith('[AutoSync] action=release errorType=StateError'));
    });

    test('后台那份开账号库时登记收回，用完撤掉', () {
      final source = File('lib/app_background_sync.dart').readAsStringSync();
      expect(source, contains('_release = store.release;'));
      expect(source, contains('await stopHeadless(headless, _release ?? () async {});'));
    });
  });

  group('应用不在时自己跑', () {
    late Directory directory;
    late Directory support;
    late _Client client;
    setUp(() async {
      directory = await Directory.systemTemp.createTemp('background-sync-');
      support = await Directory(path.join(directory.path, 'support')).create();
      client = _Client();
    });
    tearDown(() => directory.delete(recursive: true));

    Future<AccountGateway> open() async => AccountGateway(store: await AccountStore.open(directory: path.join(directory.path, 'databases')), clientFactory: () => client);
    void agree() => File(path.join(support.path, 'legal_notice.json')).writeAsStringSync('{"seenRevision":1,"agreedRevision":1}');
    Future<void> signInWithAutoSync() async {
      final gateway = await open();
      expect((await gateway.login('A', 'secret')).ok, isTrue);
      client.cancels = 0;
      expect((await gateway.saveAutoSyncSetting(const AutoSyncSetting(enabled: true, years: {'2026'}, contents: {SyncContent.schedule}))).ok, isTrue);
      await gateway.close();
    }

    Future<AutoSyncStatus> status() async {
      final gateway = await open();
      try {
        expect((await gateway.restoreLocalSession()).ok, isTrue);
        return (await gateway.readAutoSync()).data!.status;
      } finally {
        await gateway.close();
      }
    }

    group('鸿蒙交接', () {
      const channel = MethodChannel('superxd/background_sync');
      late TestDefaultBinaryMessenger messenger;
      setUp(() {
        TestWidgetsFlutterBinding.ensureInitialized();
        debugCampusOsOverride = CampusOs.ohos;
        messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        const widget = MethodChannel('superxd/course_widget');
        messenger.setMockMethodCallHandler(widget, (_) async => null);
        addTearDown(() => messenger.setMockMethodCallHandler(widget, null));
        addTearDown(() {
          messenger.setMockMethodCallHandler(channel, null);
          debugCampusOsOverride = null;
        });
      });

      test('没有后台端口时也等原生确认交还', () async {
        final released = Completer<bool>();
        final calls = <String>[];
        messenger.setMockMethodCallHandler(channel, (call) async {
          calls.add(call.method);
          return released.future;
        });
        var done = false;
        final pending = claimAccountStore().whenComplete(() => done = true);
        await pumpEventQueue();
        expect(done, isFalse);
        released.complete(true);
        (await pending).disposeForTest();
        expect(calls, ['claimHeadless']);
      });

      test('通道超时仍执行端口交接，不能把未获原生锁当作已交还', () async {
        final claim = HeadlessClaim();
        addTearDown(claim.close);
        final never = Completer<bool>();
        messenger.setMockMethodCallHandler(channel, (call) => never.future);
        await expectLater(claimAccountStore(releaseWait: const Duration(milliseconds: 60)), throwsA(isA<TimeoutException>()));
        expect(claim.released, isTrue);
        expect(IsolateNameServer.lookupPortByName(_portName), isNull);
      });

      test('后台注册处理器后先问 ready，早停只发一次 complete，下一轮独立', () async {
        final calls = <String>[];
        messenger.setMockMethodCallHandler(channel, (call) async {
          calls.add(call.method == 'complete' ? 'complete ${(call.arguments as Map)['stopped']}' : call.method);
          return false;
        });
        await ohosAutoSyncEntrypoint();
        await ohosAutoSyncEntrypoint();
        expect(calls, ['ready', 'complete true', 'ready', 'complete true']);
      });

      test('ready 回包前的 stop 不被启动重置，重入不能覆盖处理器', () async {
        final ready = Completer<bool>();
        final calls = <String>[];
        messenger.setMockMethodCallHandler(channel, (call) async {
          calls.add(call.method);
          if (call.method == 'ready') return ready.future;
          if (call.method == 'complete') calls.add('${(call.arguments as Map)['stopped']}');
          return null;
        });
        final entry = ohosAutoSyncEntrypoint();
        await pumpEventQueue();
        final duplicate = ohosAutoSyncEntrypoint();
        const codec = StandardMethodCodec();
        await messenger.handlePlatformMessage(channel.name, codec.encodeMethodCall(const MethodCall('stop')), (_) {});
        ready.complete(true);
        await Future.wait([entry, duplicate]);
        expect(calls, ['ready', 'complete', 'true']);
      });

      test('原生 stop 在请求中途到达，关闭库后才发 complete，下一轮能重新进库', () async {
        await signInWithAutoSync();
        agree();
        client.request = Completer<void>();
        final calls = <String>[];
        messenger.setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'ready') return true;
          calls.add('complete ${(call.arguments as Map)['stopped']}');
          return null;
        });
        Future<void> run() => runOhosHeadless((until) async {
          await headlessAutoSync(until, support: support, openGateway: open);
          calls.add('closed');
        });
        final entry = run();
        await client.started.future.timeout(const Duration(seconds: 3));
        final before = client.cancels;
        const codec = StandardMethodCodec();
        final reply = Completer<void>();
        await messenger.handlePlatformMessage(channel.name, codec.encodeMethodCall(const MethodCall('stop')), (data) {
          expect(codec.decodeEnvelope(data!), true);
          reply.complete();
        });
        await Future.wait([entry, reply.future]).timeout(const Duration(seconds: 3));
        expect(client.cancels, greaterThan(before));
        await run();
        expect(calls, ['closed', 'complete true', 'closed', 'complete false']);
        expect(client.reads, 1);
      });

      test('交接中断在途请求，保留自定义版本且重复唤醒不重复写入', () async {
        await signInWithAutoSync();
        agree();
        final gateway = await open();
        expect((await gateway.restoreLocalSession()).ok, isTrue);
        final base = (await gateway.commitScheduleSync(_term, [], confirm: false)).data!;
        final mine = (await gateway.saveScheduleRevision(_term, [
          CourseRecord(courseCode: 'C', courseName: '合成课程', sectionId: 'S', credit: 1, teacherName: '', meetings: [
            CourseMeeting(weekday: 1, periodStart: 1, periodEnd: 2, place: '合成教室', weeks: [1]),
          ]),
        ], '自定义', expectedRevisionId: base.id)).data!;
        await gateway.close();
        client.request = Completer<void>();
        final claim = HeadlessClaim();
        addTearDown(claim.close);
        Future<void> run() => headlessAutoSync(DateTime.now().add(const Duration(minutes: 1)), support: support, openGateway: open, claim: claim);
        final pending = run();
        await client.started.future.timeout(const Duration(seconds: 3));
        final before = client.cancels;
        final foreground = await claimAccountStore(releaseWait: const Duration(milliseconds: 200));
        final interrupted = client.cancels > before;
        if (!client.request!.isCompleted) client.request!.complete();
        await pending;
        foreground.disposeForTest();
        expect(interrupted, isTrue);
        await headlessAutoSync(DateTime.now().add(const Duration(minutes: 1)), support: support, openGateway: open);
        expect(client.reads, 1);
        final check = await open();
        addTearDown(check.close);
        expect((await check.restoreLocalSession()).ok, isTrue);
        expect((await check.listScheduleRevisions(_term)).data!.map((r) => r.id), [mine.id, base.id]);
      });
    });

    test('生产漫画维护工厂在全关和缺少快照时都不创建漫画库', () async {
      agree();
      final base = Directory(path.join(support.path, 'toolbox', 'manga'));
      for (final manifest in [false, true]) {
        if (manifest) {
          await base.create(recursive: true);
          await File(path.join(base.path, 'maintenance_schedule.json')).writeAsString('{"autoBackup":false}');
        }
        await headlessAutoSync(DateTime.now().add(const Duration(seconds: 25)), support: support,
          openGateway: open, includeMaintenance: true);
        expect(await File(path.join(base.path, 'manga.db')).exists(), isFalse);
        expect(await base.exists(), manifest);
        expect(await Directory(path.join(support.path, 'toolbox', 'anime')).exists(), isFalse);
      }
    });

    test('没同意协议与政策：不开账号库、不联网', () async {
      var opened = false;
      await headlessAutoSync(DateTime.now().add(const Duration(minutes: 1)), support: support, openGateway: () async {
        opened = true;
        return open();
      });
      expect(opened, isFalse);
    });

    test('本机会话恢复不了：记一行跳过，不登录、不清活动账号', () async {
      agree();
      await headlessAutoSync(DateTime.now().add(const Duration(minutes: 1)), support: support, openGateway: open);
      expect(logs, contains('[AutoSync] action=background skipped=no_session'));
      expect((client.logins, client.reads), (0, 0));
    });

    test('无教务登录时独立跑漫画，跳过教务时完全不开账号库，开库失败也不阻断漫画', () async {
      final owner = _Handle();
      final runner = _MaintenanceRunner((ownership, keepGoing) async {
        expect(keepGoing(), isTrue);
        await ownership.openResource(() async => owner);
      });
      var educationOpens = 0;
      Future<void> run({bool education = true, bool fail = false}) => headlessAutoSync(
        DateTime.now().add(const Duration(minutes: 1)), support: support, runners: [runner], runEducation: education,
        openGateway: () async {
          educationOpens++;
          if (fail) throw StateError('合成失败');
          return open();
        },
      );
      await run();
      expect(runner.runs, 0);
      agree();
      await run();
      expect(logs, contains('[AutoSync] action=background skipped=no_session'));
      expect(owner.releases, 1);
      expect(educationOpens, 1);
      await run(education: false);
      expect(educationOpens, 1);
      await run(fail: true);
      expect(educationOpens, 2);
      expect(runner.runs, 3);
      expect(owner.releases, 3);
      expect(owner.cancels, 0);
      expect(client.logins, 0);
    });

    test('预留 3 秒收尾，预算不足不执行维护，预算足够时仅本机也可执行', () async {
      agree();
      final runner = _MaintenanceRunner((_, _) async {}, minimumBudget: const Duration(seconds: 2));
      Future<void> run(int seconds) => headlessAutoSync(
        DateTime.now().add(Duration(seconds: seconds)), support: support, openGateway: open, runners: [runner],
      );
      await run(4);
      expect(runner.runs, 0);
      expect(logs.any((log) => log.contains('skipped=budget')), isTrue);
      await File(path.join(support.path, 'network_mode.json')).writeAsString('{"mode":"local"}');
      await run(60);
      expect(runner.runs, 1);
    });

    test('100 轮后台、前台索回与停止并发，只交还已关闭资源，旧轮无写入', () async {
      agree();
      var active = 0, peak = 0, staleWrites = 0;
      for (var generation = 0; generation < 100; generation++) {
        final claim = HeadlessClaim();
        final started = Completer<void>();
        final resume = Completer<void>();
        final owner = _Handle(onRelease: () async {
          await Future<void>.delayed(Duration.zero);
          active--;
        });
        final runner = _MaintenanceRunner((ownership, keepGoing) async {
          await ownership.openResource(() async {
            active++;
            if (active > peak) peak = active;
            return owner;
          });
          started.complete();
          await resume.future;
          if (keepGoing()) staleWrites++;
        }, onCancel: resume.complete);
        final pending = headlessAutoSync(
          DateTime.now().add(const Duration(minutes: 1)), support: support, openGateway: open,
          claim: claim, runners: [runner], runEducation: false,
        );
        await started.future.timeout(const Duration(seconds: 2));
        final requested = claimAccountStore();
        if (generation.isOdd) await Future<void>.delayed(Duration.zero);
        final stopping = claim.release();
        final foreground = await requested;
        active++;
        if (active > peak) peak = active;
        expect(foreground.resourcesConfirmed, isTrue);
        expect(owner.releases, 1);
        expect(owner.cancels, 1);
        expect(runner.cancels, 1);
        await Future.wait([pending, stopping]);
        active--;
        foreground.disposeForTest();
        claim.close();
        expect(active, 0);
      }
      expect(peak, 1);
      expect(staleWrites, 0);
    });

    test('不响应取消的任务到期后强制收回连接，晚到的回调失去写入资格', () async {
      agree();
      final owner = _Handle();
      final late = Completer<void>();
      final finished = Completer<bool>();
      final runner = _MaintenanceRunner((ownership, keepGoing) async {
        await ownership.openResource(() async => owner);
        await late.future;
        finished.complete(keepGoing());
      });
      await headlessAutoSync(
        DateTime.now().add(const Duration(milliseconds: 3500)), support: support,
        openGateway: open, runEducation: false, runners: [runner],
      ).timeout(const Duration(seconds: 6));
      expect(owner.releases, 1);
      expect(runner.cancels, 1);
      late.complete();
      expect(await finished.future, isFalse);
    });

    test('到期就用本机会话同步一轮并记下结果', () async {
      await signInWithAutoSync();
      agree();
      client.logins = 0;
      await headlessAutoSync(DateTime.now().add(const Duration(minutes: 1)), support: support, openGateway: open);
      expect(client.reads, 1);
      expect(client.logins, 0, reason: '会话还有效就不重新登录');
      final last = await status();
      expect(last.state, AutoSyncState.ok);
    });

    test('前台已经登记了端口、或者过了时限：这一轮让出去，一个请求都不发', () async {
      await signInWithAutoSync();
      agree();
      final foreground = ReceivePort();
      addTearDown(foreground.close);
      IsolateNameServer.registerPortWithName(foreground.sendPort, _portName);
      await headlessAutoSync(DateTime.now().add(const Duration(minutes: 1)), support: support, openGateway: open);
      IsolateNameServer.removePortNameMapping(_portName);
      await headlessAutoSync(DateTime.now().subtract(const Duration(seconds: 1)), support: support, openGateway: open);
      expect(client.reads, 0);
      expect(logs, contains('[AutoSync] action=background skipped=foreground'));
      expect((await status()).lastAttemptAt, isNull);
    });
  });

  group('HarmonyOS 后台自动同步', () {
    test('用户同意之前不能转交，之后仅本机模式仍服从教务自己的自动同步开关', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      debugCampusOsOverride = CampusOs.ohos;
      addTearDown(() => debugCampusOsOverride = null);
      final foreground = await claimAccountStore();
      addTearDown(foreground.disposeForTest);
      final agreed = Completer<void>();
      final policy = NetworkPreference(memory: FileNetworkModeMemory.memory(mode: NetworkMode.local));
      final hooks = AppHooks(agreed: agreed.future, policy: policy);
      addTearDown(hooks.dispose);
      final session = AppSession(FixtureAccounts(FixtureCampusGateway(readText: (_) async => throw StateError('unexpected')), signedIn: false));
      addTearDown(session.dispose);
      final sync = _RecordingAutoSync()..gate.complete();
      watchAutoSync(session, sync, hooks, foreground);
      const run = MethodCall('runSync', {'runId': 1});
      expect(await foreground.handleOhosWorkCall(run), isFalse);
      expect(sync.started.isCompleted, isFalse);
      agreed.complete();
      await pumpEventQueue();
      expect(await foreground.handleOhosWorkCall(run), isTrue);
      expect(sync.started.isCompleted, isTrue);
    });

    test('忽略过期的后台任务，重叠的转交不能抢走第一轮的取消标记', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      debugCampusOsOverride = CampusOs.ohos;
      addTearDown(() => debugCampusOsOverride = null);
      final foreground = await claimAccountStore();
      addTearDown(foreground.disposeForTest);
      final sync = _RecordingAutoSync()..gate.complete();
      foreground.attach(sync);
      expect(await foreground.handleOhosWorkCall(const MethodCall('runSync', {'runId': 1, 'deadlineMs': 1})), isFalse);
      expect(sync.started.isCompleted, isFalse);
      final pending = _RecordingAutoSync();
      foreground.attach(pending);
      final run = foreground.handleOhosWorkCall(const MethodCall('runSync', {'runId': 2}));
      await pending.started.future;
      final other = foreground.handleOhosWorkCall(const MethodCall('runSync', {'runId': 3}));
      await foreground.handleOhosWorkCall(const MethodCall('stopSync', {'runId': 2}));
      final stopped = !pending.keepGoing!();
      pending.gate.complete();
      expect(await run, isTrue);
      expect(await other, isFalse);
      expect(stopped, isTrue);
    });


    test('无界面同步日志/开发者目录与前台一致落在 device_only，且 WorkAbility 支持转交前台与无界面拉起', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      debugCampusOsOverride = CampusOs.ohos;
      addTearDown(() => debugCampusOsOverride = null);

      final support = Directory('/data/storage/el2/base/files');
      expect(backgroundDeviceOnlyDirectory(support).path, path.join(support.path, 'device_only'));

      final foreground = await claimAccountStore();
      const channel = MethodChannel('superxd/background_sync');
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

      // 尚未 attach AutoSync 时返回 false（前台未就绪），不挂起。
      final codec = const StandardMethodCodec();
      Future<Object?> invokeFromNative(String method, Object? args) async {
        final completer = Completer<Object?>();
        await messenger.handlePlatformMessage(
          channel.name,
          codec.encodeMethodCall(MethodCall(method, args)),
          (ByteData? reply) => completer.complete(reply == null ? null : codec.decodeEnvelope(reply)),
        );
        return completer.future;
      }

      expect(await invokeFromNative('runSync', {'deadlineMs': DateTime.now().add(const Duration(minutes: 1)).millisecondsSinceEpoch}), isFalse);

      final autoSync = _RecordingAutoSync()..gate.complete();
      foreground.attach(autoSync);
      expect(await invokeFromNative('runSync', {'deadlineMs': DateTime.now().add(const Duration(minutes: 1)).millisecondsSinceEpoch}), isTrue);
      expect(autoSync.started.isCompleted, isTrue);

      // SyncNotifications 在鸿蒙上经 superxd/course_reminder 原生通知发送，不触碰 flutter_local_notifications。
      final reminderCalls = <MethodCall>[];
      const reminderChannel = MethodChannel('superxd/course_reminder');
      messenger.setMockMethodCallHandler(reminderChannel, (call) async {
        reminderCalls.add(call);
        return true;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(reminderChannel, null));

      expect(await SyncNotifications().request(), isTrue);
      await SyncNotifications().show(SyncRecord(
        at: DateTime.utc(2026, 9, 14, 8),
        trigger: SyncTrigger.auto,
        changes: const [GradeSyncChange(termKey: '2026-0', termLabel: '合成学期', added: ['高等数学 95'], counts: (1, 0))],
      ));
      expect(reminderCalls.map((call) => call.method), ['requestNotifications', 'showSyncNotice']);

      final workSource = File('ohos/entry/src/main/ets/work/SuperXdSyncWorkAbility.ets').readAsStringSync();
      expect(
        workSource,
        allOf(
          contains('runForegroundSync'),
          contains('cancelForegroundSync'),
          contains('ohosAutoSyncEntrypoint'),
          contains('executeDartCallback'),
          contains('onWorkStop'),
          contains('SuperXdLiveViewPlugin.reconcileWithContext'),
        ),
      );
      foreground.disposeForTest();
    });

    test('转交前台执行的同步在收到 onWorkStop stopSync 信号后立即在检查点停下', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      debugCampusOsOverride = CampusOs.ohos;
      addTearDown(() => debugCampusOsOverride = null);

      final foreground = await claimAccountStore();
      addTearDown(foreground.disposeForTest);
      final autoSync = _RecordingAutoSync();
      foreground.attach(autoSync);

      final runFuture = foreground.handleOhosWorkCall(MethodCall('runSync', {
        'deadlineMs': DateTime.now().add(const Duration(minutes: 2)).millisecondsSinceEpoch,
        'runId': 42,
      }));
      await autoSync.started.future;
      expect(autoSync.keepGoing!(), isTrue);

      // 不匹配的 runId 不应误伤当前同步。
      await foreground.handleOhosWorkCall(const MethodCall('stopSync', {
        'runId': 99,
        'reason': 'stale_work',
      }));
      expect(autoSync.keepGoing!(), isTrue);

      // 匹配的 runId 立即令 keepGoing() 返回 false。
      await foreground.handleOhosWorkCall(const MethodCall('stopSync', {
        'runId': 42,
        'reason': 'work_stopped',
      }));
      expect(autoSync.keepGoing!(), isFalse);

      autoSync.gate.complete();
      expect(await runFuture, isTrue);
    });

    test('转交前台的内置青果同步在收到匹配 runId 的 stopSync 时立即中断在途 HTTP', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      debugCampusOsOverride = CampusOs.ohos;
      addTearDown(() => debugCampusOsOverride = null);

      final dir = await Directory.systemTemp.createTemp('ohos-kingo-cancel-');
      addTearDown(() => dir.delete(recursive: true));
      final client = _Client();
      final gateway = AccountGateway(
        store: await AccountStore.open(directory: path.join(dir.path, 'databases')),
        clientFactory: () => client,
      );
      addTearDown(gateway.close);
      expect((await gateway.login('A', 'secret')).ok, isTrue);
      client.cancels = 0;
      client.allCancels = 0;
      client.syncCancels = 0;
      client.cancels = 0;

      final foreground = await claimAccountStore();
      addTearDown(foreground.disposeForTest);
      final autoSync = _RecordingAutoSync(gateway: gateway);
      foreground.attach(autoSync);

      final runFuture = foreground.handleOhosWorkCall(MethodCall('runSync', {
        'deadlineMs': DateTime.now().add(const Duration(minutes: 2)).millisecondsSinceEpoch,
        'runId': 77,
      }));
      await autoSync.started.future;
      expect(client.cancels, 0);

      // 不匹配的 runId 不中断青果在途请求。
      await foreground.handleOhosWorkCall(const MethodCall('stopSync', {
        'runId': 88,
        'reason': 'stale',
      }));
      expect(autoSync.keepGoing!(), isTrue);
      expect(client.cancels, 0);

      await foreground.handleOhosWorkCall(const MethodCall('stopSync'));
      expect(client.cancels, 0);

      // 匹配的 runId 立即中断内置青果在途请求并令检查点停止。
      await foreground.handleOhosWorkCall(const MethodCall('stopSync', {
        'runId': 77,
        'reason': 'work_stopped',
      }));
      expect(autoSync.keepGoing!(), isFalse);
      expect(client.cancels, 1);
      await foreground.handleOhosWorkCall(const MethodCall('stopSync', {'runId': 77}));
      expect(client.cancels, 1);

      autoSync.gate.complete();
      expect(await runFuture, isTrue);
    });

    test('R1-12：转交前台的后台同步被系统叫停或超预算时，只中断同步请求，不中断同账号独立在途评教请求', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      debugCampusOsOverride = CampusOs.ohos;
      addTearDown(() => debugCampusOsOverride = null);

      final dir = await Directory.systemTemp.createTemp('ohos-eval-iso-');
      addTearDown(() => dir.delete(recursive: true));
      final evalGate = Completer<http.Response>();
      final evalStarted = Completer<void>();
      final client = _Client(
        httpClient: MockClient((req) async {
          if (req.url.path.contains('wspj_tjzbpj_wjdcb.jsp')) {
            if (!evalStarted.isCompleted) evalStarted.complete();
            return evalGate.future;
          }
          if (req.url.path.contains('SetRootPath.jsp')) {
            return http.Response("G_SCHOOL_CODE='13322';G_Appraise_Method='false';", 200);
          }
          if (req.url.path.contains('getPjlcInfo.action')) {
            return http.Response.bytes(utf8.encode('未定义评价轮次'), 200, headers: {'content-type': 'text/plain; charset=utf-8'});
          }
          return http.Response('', 200);
        }),
      );
      final gateway = AccountGateway(
        store: await AccountStore.open(directory: path.join(dir.path, 'databases')),
        clientFactory: () => client,
      );
      addTearDown(gateway.close);
      expect((await gateway.login('A', 'secret')).ok, isTrue);
      client.cancels = 0;
      client.allCancels = 0;
      client.syncCancels = 0;

      final foreground = await claimAccountStore();
      addTearDown(foreground.disposeForTest);
      final autoSync = _RecordingAutoSync(gateway: gateway);
      foreground.attach(autoSync);

      // 启动真实 KingoClientEvaluation 在途 HTTP 请求（挂起在 evalGate）。
      final evalCancel = EduCancelToken();
      final evalFuture = gateway.listEvaluationRounds(cancel: evalCancel);
      await evalStarted.future;

      // 模拟系统转交后台同步后立即收到 stopSync（与超预算走同一 cancelInFlight 路径）。
      final runFuture = foreground.handleOhosWorkCall(MethodCall('runSync', {
        'deadlineMs': DateTime.now().add(const Duration(minutes: 2)).millisecondsSinceEpoch,
        'runId': 91,
      }));
      await autoSync.started.future;
      await foreground.handleOhosWorkCall(const MethodCall('stopSync', {
        'runId': 91,
        'reason': 'work_stopped',
      }));
      expect(autoSync.keepGoing!(), isFalse);
      expect(client.syncCancels, 1);
      expect(client.allCancels, 0);
      expect(evalCancel.isCancelled, isFalse);

      // 真实在途评教 HTTP 未被误伤，响应返回后整条评教调用链正常成功。
      evalGate.complete(http.Response('<script>getPjlcInfo.action; tableId=50058</script>', 200));
      final evalRes = await evalFuture;
      expect(evalRes.ok, isTrue);
      expect(evalRes.data, isEmpty);

      autoSync.gate.complete();
      expect(await runFuture, isTrue);
    });
  });
}

// 只记下前台那一轮被怎么调用，等测试放行才结束。
class _RecordingAutoSync extends AutoSync {
  _RecordingAutoSync({CampusGateway? gateway}) : super(gateway: gateway ?? _UnusedGateway());
  final started = Completer<void>();
  final gate = Completer<void>();
  Object? failure;
  bool Function()? keepGoing;

  @override
  Future<void> runIfDue({bool foreground = false, bool Function()? keepGoing}) {
    this.keepGoing = keepGoing;
    if (!started.isCompleted) started.complete();
    return failure == null ? gate.future : Future.error(failure!);
  }
}

class _UnusedGateway implements CampusGateway {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError('${invocation.memberName}');
}

class _Client extends KingoClient {
  _Client({http.Client? httpClient})
      : super(
          school: const SchoolProfile(
            id: 'synthetic.bg',
            name: '合成学院',
            adapterId: 'builtin.kingo',
            origin: 'https://school.example/edu',
            options: {'supportsEvaluation': true},
          ),
          client: httpClient,
        );
  int logins = 0;
  int reads = 0;
  int cancels = 0;
  int allCancels = 0;
  int syncCancels = 0;
  final started = Completer<void>();
  Completer<void>? request;

  @override
  void cancelRequests() {
    cancels++;
    allCancels++;
    if (started.isCompleted && request?.isCompleted == false) request!.complete();
    super.cancelRequests();
  }

  @override
  void cancelSyncRequests() {
    cancels++;
    syncCancels++;
    if (started.isCompleted && request?.isCompleted == false) request!.complete();
    super.cancelSyncRequests();
  }

  @override
  Future<KingoProfile> fetchProfile() async => KingoProfile(userCode: 'internal-A', xn: _term.xn, xq: _term.xq, loginId: 'A');
  @override
  Future<({List<ParsedTerm> terms, ({String xn, String xq})? published})> listTerms() async => (terms: [ParsedTerm(xn: _term.xn, xq: _term.xq, label: '合成学期', code: '')], published: null);
  @override
  Future<KingoLoginResult> login(String username, String password, {String captcha = ''}) async {
    logins++;
    jar['JSESSIONID'] = 'test-cookie-$username';
    return KingoLoginResult(ok: true, needsCaptcha: false, failure: null, captcha: null, loginId: username, userCode: 'internal-$username', currentXn: _term.xn, currentXq: _term.xq, terms: [(xn: _term.xn, xq: _term.xq, label: '')]);
  }

  @override
  Future<ParsedSchedule> fetchSchedule({required String xn, required String xq, required String userCode}) async {
    reads++;
    if (!started.isCompleted) started.complete();
    if (request != null) await request!.future;
    return ParsedSchedule(termLabel: '', loginId: 'A', name: '', className: '', courses: const []);
  }
}

class _CountingGateway extends AccountGateway {
  _CountingGateway(AccountStore store) : super(store: store);
  int closes = 0;

  @override
  Future<void> close() {
    closes++;
    return super.close();
  }
}

class _SystemScheduler implements BackgroundSyncScheduler {
  Duration? pending;
  Duration? delay;
  int cancels = 0;

  @override
  Future<void> cancel() async {
    cancels++;
    pending = null;
  }

  @override
  Future<void> schedule(Duration interval, {required Duration delay}) async {
    pending = interval;
    this.delay = delay;
  }
}

class _Handle implements BackgroundResourceOwner {
  _Handle({this.onRelease});
  final Future<void> Function()? onRelease;
  int cancels = 0;
  int releases = 0;

  @override
  void cancel() => cancels++;

  @override
  Future<void> release() async {
    releases++;
    await onRelease?.call();
  }
}

class _AnimeOnlyPolicy implements NetworkPolicy {
  @override
  bool allows(NetworkService service) => service == NetworkService.animeAuto;
}

class _MaintenanceRunner implements BackgroundTaskRunner {
  _MaintenanceRunner(this.run, {this.consumer = BackgroundConsumerId.mangaMaintenance, this.minimumBudget = Duration.zero, this.onCancel});
  final Future<void> Function(BackgroundOwnershipCoordinator, bool Function()) run;
  final void Function()? onCancel;
  int runs = 0;
  int cancels = 0;

  @override
  final BackgroundConsumerId consumer;
  @override
  final Duration minimumBudget;

  @override
  void cancel() {
    cancels++;
    onCancel?.call();
  }

  @override
  Future<void> runIfDue({
    required DateTime deadline,
    required bool Function() keepGoing,
    required BackgroundOwnershipCoordinator ownership,
  }) {
    runs++;
    return run(ownership, keepGoing);
  }
}
