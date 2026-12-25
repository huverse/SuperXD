import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:superxd/app_anime_binding.dart';
import 'package:superxd/app_anime_widgets.dart';
import 'package:superxd/application/app_accounts.dart';
import 'package:superxd/application/rollouts.dart';
import 'package:superxd/device/anime_widget_publisher.dart';
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/app_account.dart';
import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/feature_flags.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/domain/rollout.dart';
import 'package:superxd/gateway/anime/anime_gateway_workspace.dart';
import 'package:superxd/local/rollout_memory.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';

class _Accounts extends Fake implements AppAccountClient {
  @override
  Future<List<AppAccountRef>> dropLegacy() async => const [];

  @override
  Future<AppAccountSession?> accountOf() async => const AppAccountSession(
    account: AppAccountRef(accountId: 'a', slot: 'sample'),
    username: 'tester',
  );

  @override
  Future<void> signOut() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const publisher = AnimeWidgetPublisher();
  const channel = MethodChannel('superxd/course_widget');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <MethodCall>[];
  Map<String, Object?> snapshot() => jsonDecode(
    (calls.last.arguments as Map<Object?, Object?>)['snapshot'] as String,
  ) as Map<String, Object?>;
  final empty = {'items': <Object>[], 'timeZone': campusTimeZone};
  final date = DateTime.utc(2026);
  final subject = AnimeSubject(
    subjectId: 'bgm:2',
    bangumiId: 2,
    title: '星空',
    updatedAt: date,
    airWeekday: 3,
  );
  final progress = AnimeWatchProgress(
    subjectId: subject.subjectId,
    subject: subject,
    episodeId: 'ep:1',
    episodeNumber: 1,
    sourceId: 'cookie',
    episodeTitle: 'https://example.test/private',
    roadKey: 'token',
    positionMs: 3000,
    durationMs: 6000,
    updatedAt: date,
  );

  setUp(() {
    debugCampusOsOverride = CampusOs.ohos;
    calls.clear();
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return call.method == 'openAnimeFormManager' ? true : null;
    });
  });
  tearDown(() {
    debugCampusOsOverride = null;
    messenger.setMockMethodCallHandler(channel, null);
  });

  test('桌面只发送脱敏显示文案，每天最多三条且不猜测未知放送时刻', () async {
    await publisher.publish(
      recent: progress,
      schedule: [
        for (final title in [
          'Cookie: x',
          'TOKEN=x',
          'https://example.test',
          '甲',
          '乙',
          '丙',
          '丁',
        ])
          (title: title, weekday: 3, time: '25:00'),
      ],
    );
    expect(snapshot(), {
      'timeZone': campusTimeZone,
      'title': '星空',
      'episodeLabel': '第 1 集',
      'progressLabel': '已看 50%',
      'items': [
        for (final title in ['甲', '乙', '丙'])
          {'title': title, 'weekday': 3, 'time': '待定'},
      ],
    });
    await publisher.clear();
    expect(snapshot(), empty);
    expect(await publisher.openFormManager(), isTrue);
    expect(calls.map((call) => call.method), [
      'publishAnime',
      'publishAnime',
      'openAnimeFormManager',
    ]);
  });

  test('非鸿蒙与缺失 FormKit 不影响观看', () async {
    for (final platform in [CampusOs.android, CampusOs.ios, CampusOs.other]) {
      debugCampusOsOverride = platform;
      await publisher.publish(recent: progress);
      expect(await publisher.openFormManager(), isFalse);
    }
    expect(calls, isEmpty);
    debugCampusOsOverride = CampusOs.ohos;
    messenger.setMockMethodCallHandler(channel, null);
    await publisher.clear();
    expect(await publisher.openFormManager(), isFalse);
  });

  Future<AnimeWidgetLifecycle> watch({
    AppAccounts? accounts,
    DateTime? until,
    DateTime Function()? now,
    RolloutRule? rule,
    bool targeted = true,
  }) async {
    final memory = FileRolloutMemory.memory(
      config: RolloutConfig({animeFlag.id: ?rule}),
    );
    await memory.saveTargets(
      'a',
      RolloutTargets(
        flags: [if (targeted) RolloutTarget(animeFlag.id, until: until)],
        accountCreatedAt: date,
      ),
    );
    final gate = Rollouts(
      memory: memory,
      channel: 'alpha',
      platform: 'ohos',
      versionCode: 1,
      accountId: () => accounts == null ? 'a' : accounts.accountId,
      now: now,
    );
    addTearDown(gate.dispose);
    final lifecycle = AnimeWidgetLifecycle(features: gate, accounts: accounts);
    addTearDown(lifecycle.dispose);
    lifecycle.start();
    return lifecycle;
  }

  test('未接入灰度服务时默认关闭，启动和恢复前台都不改写快照', () async {
    final lifecycle = AnimeWidgetLifecycle();
    addTearDown(lifecycle.dispose);
    lifecycle.start();
    lifecycle.resume();
    expect(lifecycle.enabled, isFalse);
    expect(calls, isEmpty);
  });

  final targetedOnly = RolloutRule(id: animeFlag.id, percent: 0);

  test('灰度先等应用账号加载，退出点名账号立即撤卡且旧发布不可复活', () async {
    final accounts = AppAccounts(client: _Accounts());
    addTearDown(accounts.dispose);
    final lifecycle = await watch(accounts: accounts, rule: targetedOnly);
    lifecycle.resume();
    expect(calls, isEmpty);
    await accounts.load();
    expect(calls.single.method, 'retryAnimeClear');
    expect(lifecycle.enabled, isTrue);
    await lifecycle.publish(progress, const []);
    expect(snapshot()['title'], '星空');
    expect(snapshot().containsKey('targetUntilMs'), isFalse);
    final current = lifecycle.beginPublication();
    await accounts.signOut();
    expect(snapshot(), empty);
    expect(lifecycle.enabled, isFalse);
    expect(current(), isFalse);
    await accounts.load();
    expect(lifecycle.enabled, isTrue);
    expect(current(), isFalse);
  });

  test('账号满天数后赶在定时核对前发布，退号仍撤卡并作废在途查询', () async {
    final accounts = AppAccounts(client: _Accounts());
    addTearDown(accounts.dispose);
    await accounts.load();
    final eligible = date.add(const Duration(days: 7));
    var now = eligible.subtract(const Duration(minutes: 1));
    final lifecycle = await watch(
      accounts: accounts,
      now: () => now,
      targeted: false,
      rule: RolloutRule(id: animeFlag.id, percent: 100, minAccountDays: 7),
    );
    expect(lifecycle.enabled, isFalse);
    expect(snapshot(), empty);
    final gate = lifecycle.features! as Rollouts;
    expect(gate.nextReview(animeFlag), const Duration(minutes: 1));
    now = eligible;
    expect(lifecycle.enabled, isTrue);
    await lifecycle.publish(progress, const []);
    expect(snapshot()['title'], '星空');
    expect(snapshot().containsKey('targetUntilMs'), isFalse);
    final current = lifecycle.beginPublication();
    await accounts.signOut();
    expect(lifecycle.enabled, isFalse);
    expect(snapshot(), empty);
    expect(current(), isFalse);
  });

  test('退出应用账号后即使设备仍在灰度内也撤下原账号快照', () async {
    final accounts = AppAccounts(client: _Accounts());
    addTearDown(accounts.dispose);
    await accounts.load();
    final lifecycle = await watch(
      accounts: accounts,
      rule: RolloutRule(id: animeFlag.id, percent: 100),
    );
    await lifecycle.publish(progress, const []);
    expect(snapshot()['title'], '星空');
    await accounts.signOut();
    expect(lifecycle.enabled, isTrue);
    expect(snapshot(), empty);
  });

  testWidgets('点名到期时无配置变更也自动撤卡', (tester) async {
    final until = date.add(const Duration(seconds: 3));
    var now = date;
    final lifecycle = await watch(until: until, now: () => now, rule: targetedOnly);
    await lifecycle.publish(progress, const []);
    expect(snapshot()['targetUntilMs'], until.millisecondsSinceEpoch);
    await tester.pump(const Duration(seconds: 2));
    expect(snapshot()['title'], '星空');
    now = until;
    await tester.pump(const Duration(seconds: 1));
    expect(snapshot(), empty);
    expect(lifecycle.enabled, isFalse);
  });

  test('发布前点名恰好到期时不能发成无期限快照', () async {
    var now = date;
    final until = date.add(const Duration(days: 1));
    final lifecycle = await watch(until: until, now: () => now, rule: targetedOnly);
    expect(lifecycle.enabled, isTrue);
    now = until;
    await lifecycle.publish(progress, const []);
    expect(snapshot(), empty);
  });

  test('点名在后台到期，恢复前台立即复核撤卡', () async {
    var now = date;
    final lifecycle = await watch(
      until: date.add(const Duration(days: 1)),
      now: () => now,
      rule: targetedOnly,
    );
    await lifecycle.publish(progress, const []);
    now = date.add(const Duration(days: 2));
    lifecycle.resume();
    expect(snapshot(), empty);
    expect(lifecycle.enabled, isFalse);
  });

  test('退出无痕发布新快照期间恢复前台，不在新快照后面强制撤卡', () async {
    final lifecycle = await watch();
    final published = Completer<void>();
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'publishAnime') {
        if (snapshot()['title'] == null) {
          throw PlatformException(code: 'WIDGET_UPDATE_FAILED');
        }
        await published.future;
      }
      return null;
    });
    await expectLater(lifecycle.clear(), throwsA(isA<PlatformException>()));
    final publish = lifecycle.publish(progress, const []);
    expect(snapshot()['title'], '星空');
    lifecycle.resume();
    published.complete();
    await publish;
    expect(calls.last.method, 'retryAnimeClear');
  });

  Future<AnimeGatewayWorkspace> openWorkspace() async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final root = await Directory.systemTemp.createTemp('anime-card-');
    addTearDown(() => root.delete(recursive: true));
    final previous = await databaseFactory.getDatabasesPath();
    await databaseFactory.setDatabasesPath('${root.path}/rdb');
    addTearDown(() => databaseFactory.setDatabasesPath(previous));
    return openAnimeGatewayWorkspace(
      root,
      network: const OnlineNetworkPolicy(),
      createClient: () => MockClient((request) async {
        expect(request.url.path, '/p1/calendar');
        return http.Response(
          '{"1":[{"subject":{"id":2},"airtime":{"time":"8:30"}}]}',
          200,
        );
      }),
    );
  }

  test('真实工作区开启无痕撤卡失败后仍保存偏好，离开页面后恢复前台补撤', () async {
    final lifecycle = await watch();
    final workspace = await openWorkspace();
    final service = AnimeService(
      workspace: workspace,
      bindUi: (port) => bindAnimeGatewayUi(port, animeWidgets: lifecycle),
    );
    addTearDown(service.close);
    await workspace.saveProgress(progress);
    expect(await service.load(), isTrue);
    expect(snapshot()['title'], '星空');
    var fail = true;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (fail) throw PlatformException(code: 'WIDGET_UPDATE_FAILED');
      return null;
    });
    var notified = false;
    final saved = await service.setIncognito(
      true,
      onWidgetClearFailed: () => notified = true,
    );
    expect(saved, isTrue);
    expect(notified, isTrue);
    expect((await workspace.loadSettings()).incognito, isTrue);
    await service.close();
    fail = false;
    final before = calls.length;
    lifecycle.resume();
    await Future<void>.delayed(Duration.zero);
    expect(calls.length, before + 1);
    expect(calls.last.method, 'publishAnime');
    expect(snapshot(), empty);
    lifecycle.resume();
    expect(calls.last.method, 'retryAnimeClear');
  });

  test('真实工作区追番、排期和历史触发发布，无痕和撤权不泄露快照', () async {
    final workspace = await openWorkspace();
    var enabled = true;
    final service = AnimeService(
      workspace: workspace,
      bindUi: (port) => bindAnimeGatewayUi(port, animeEnabled: () => enabled),
    );
    addTearDown(service.close);
    await workspace.saveProgress(progress);
    expect(await service.load(), isTrue);
    expect(snapshot()['title'], '星空');
    await service.saveFollow(
      AnimeFollowRecord(
        subjectId: subject.subjectId,
        subject: subject,
        status: AnimeFollowStatus.watching,
        updatedAt: date,
      ),
    );
    expect(snapshot()['items'], [
      {'weekday': 3, 'title': '星空', 'time': '待定'},
    ]);
    final updated = Completer<void>();
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (!updated.isCompleted) updated.complete();
      return null;
    });
    await service.ports.browse!.calendar();
    await updated.future.timeout(const Duration(seconds: 2));
    expect(snapshot()['items'], [
      {'weekday': 1, 'title': '星空', 'time': '08:30'},
    ]);
    await service.deleteHistory(progress);
    expect(snapshot().containsKey('title'), isFalse);
    await service.setIncognito(true);
    expect(snapshot(), empty);
    enabled = false;
    final count = calls.length;
    await service.setIncognito(false);
    expect(await service.ports.openAnimeFormManager!(), isFalse);
    expect(calls.length, count);
  });
}
