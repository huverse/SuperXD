import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/device/app_shortcuts.dart';
import 'package:superxd/device/background_sync.dart';
import 'package:superxd/device/ble_nearby_radio.dart';
import 'package:superxd/device/diagnostic_device.dart';
import 'package:superxd/device/home_widget_publisher.dart';
import 'package:superxd/device/notification_reminders.dart';
import 'package:superxd/domain/app_shortcut.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/compact_storage.dart';
import 'package:superxd/domain/course_widget.dart';
import 'package:superxd/domain/nearby_radio.dart';
import 'package:superxd/domain/ohos_selector_copy.dart';
import 'package:superxd/domain/rollout.dart';
import 'package:superxd/local/display_settings.dart';
import 'package:superxd/page/developer_page.dart';
import 'package:superxd/theme/campus_glass_tier.dart';
import 'package:superxd/theme/campus_motion.dart';
import 'package:superxd/theme/campus_smart_reach.dart';
import 'package:superxd/theme/native_glass.dart';
import 'package:superxd/toolbox/cinema/cinema_engine.dart';
import 'package:superxd/toolbox/life/zhuli/zhuli_ble.dart';

void main() {
  tearDown(() {
    debugCampusOsOverride = null;
    debugCampusOhosOverride = null;
    debugCampusOhosApiVersion = null;
    debugDefaultTargetPlatformOverride = null;
  });

  test('campusOsFromName 准确识别三端与桌面系统', () {
    expect(campusOsFromName('android'), CampusOs.android);
    expect(campusOsFromName('ios'), CampusOs.ios);
    expect(campusOsFromName('ohos'), CampusOs.ohos);
    expect(campusOsFromName('linux'), CampusOs.other);
    expect(campusOsFromName('macos'), CampusOs.other);
  });

  test('原生鸿蒙平台能力口径与中转标识符合既定决策', () {
    debugCampusOsOverride = CampusOs.ohos;
    expect(campusIsOhos, isTrue);
    expect(campusIsAndroid, isFalse);
    expect(campusIsIos, isFalse);
    expect(campusRelayPlatform, 'ohos');
    expect(campusSupportsInAppPackageInstall, isFalse);
    expect(campusUsesInProcessDownload, isFalse);

    debugCampusOsOverride = CampusOs.ios;
    expect(campusRelayPlatform, 'ios');
    expect(campusSupportsInAppPackageInstall, isFalse);
    expect(campusUsesInProcessDownload, isTrue);

    debugCampusOsOverride = CampusOs.android;
    expect(campusRelayPlatform, 'android');
    expect(campusSupportsInAppPackageInstall, isTrue);
    expect(campusUsesInProcessDownload, isFalse);
  });

  test('鸿蒙只查独立渠道，普通 APK 与 iOS 构建渠道不变', () {
    for (final os in [CampusOs.android, CampusOs.ios, CampusOs.ohos]) {
      debugCampusOsOverride = os;
      expect(campusReleaseChannel(null), isNull);
      for (final channel in ['production', 'alpha']) {
        expect(campusReleaseChannel(channel), os == CampusOs.ohos ? 'ohos' : channel);
      }
    }
  });

  test('鸿蒙只移除文件选择器的临时副本和空目录，不跟随链接或触碰原件', () async {
    debugCampusOsOverride = CampusOs.ohos;
    final root = await Directory.systemTemp.createTemp('ohos-picker-');
    addTearDown(() => root.delete(recursive: true));
    final cache = await Directory('${root.path}/cache').create();
    final original = await File('${root.path}/file_selector-123456/data').create(recursive: true);
    final link = await Link('${cache.path}/file_selector-abcdef').create(original.parent.path);
    for (final path in [original.path, '${link.path}/data', '', '${cache.path}/file_selector-123456/../../file_selector-123456/data']) {
      await discardOhosSelectorCopy(path, cache);
      expect(await original.exists(), isTrue);
    }
    final copy = await File('${cache.path}/file_selector-A1b2C3/data').create(recursive: true);
    final extra = await File('${copy.parent.path}/another').create();
    await discardOhosSelectorCopy(copy.path, cache);
    expect(await extra.exists(), isTrue);
    expect(await copy.exists(), isFalse);
    await discardOhosSelectorCopy(extra.path, cache);
    expect(await extra.parent.exists(), isFalse);
  });

  test('灰度配置放行 ohos 平台并支持按平台精准筛选', () {
    expect(rolloutPlatforms, contains('ohos'));
    final config = decodeRolloutConfig({
      'version': 2,
      'flags': [
        {
          'id': 'toolbox.ohos.demo',
          'percent': 100,
          'platforms': ['ohos'],
        },
      ],
    });
    final rule = config.rules['toolbox.ohos.demo']!;
    expect(rule.platforms, {'ohos'});
    expect(rule.applies(platform: 'ohos', channel: 'alpha', versionCode: 52, level: 0, now: DateTime.utc(2026, 12, 10)), isTrue);
    expect(rule.applies(platform: 'android', channel: 'alpha', versionCode: 52, level: 0, now: DateTime.utc(2026, 12, 10)), isFalse);
    expect(rule.applies(platform: 'ios', channel: 'alpha', versionCode: 52, level: 0, now: DateTime.utc(2026, 12, 10)), isFalse);
  });

  test('原生鸿蒙支持系统字体并默认选择系统播放器', () {
    debugCampusOsOverride = CampusOs.ohos;
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    expect(DisplaySettings.supportsSystemFont, isTrue);
    expect(CinemaEngineKind.system.label, '系统播放器');
    expect(cinemaDefaultEngine, CinemaEngineKind.system);
  });

  test('鸿蒙诊断运行环境与机型格式化兼容缺失与重复品牌前缀', () {
    expect(
      formatOhosEnvironment({
        'osFullName': 'OpenHarmony-7.0.0.130',
        'sdkApiVersion': 20,
        'brand': 'HUAWEI',
        'marketName': 'Mate 70 Pro',
      }),
      {'os': 'OpenHarmony-7.0.0.130', 'sdk': '20', 'device': 'HUAWEI Mate 70 Pro'},
    );
    expect(
      formatOhosDeviceModel({'brand': 'HUAWEI', 'marketName': 'HUAWEI Mate 70 Pro'}),
      'HUAWEI Mate 70 Pro',
    );
    expect(
      formatOhosEnvironment(const {}),
      {'os': 'HarmonyOS', 'device': 'HarmonyOS'},
    );
    expect(formatOhosDeviceModel(const {}), 'HarmonyOS');
  });

  test('原生鸿蒙跳过 RdbStore 不支持的 SQLite 调优 PRAGMA', () async {
    debugCampusOsOverride = CampusOs.ohos;
    final statements = <String>[];
    await configureCompactSqlite(
      path: '/data/storage/el2/base/haps/entry/database/rdb/accounts.db',
      query: (sql) async {
        statements.add(sql);
        return const [];
      },
      execute: (sql) async => statements.add(sql),
    );
    await reclaimCompactSqlite(
      path: '/data/storage/el2/base/haps/entry/database/rdb/accounts.db',
      query: (sql) async {
        statements.add(sql);
        return const [];
      },
      execute: (sql) async => statements.add(sql),
    );
    expect(statements, isEmpty);
  });

  test('实况窗分别处理设备不支持、应用未获权益、系统开关关闭及开启，普通通知独立', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    debugCampusOsOverride = CampusOs.ohos;
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const reminder = MethodChannel('superxd/course_reminder');
    const live = MethodChannel('superxd/course_live');
    messenger.setMockMethodCallHandler(reminder, (_) async => {'notifications': true, 'limit': 28});
    addTearDown(() {
      messenger.setMockMethodCallHandler(live, null);
      messenger.setMockMethodCallHandler(reminder, null);
    });
    for (final (supported, entitled, enabled) in [(false, false, false), (true, false, false), (true, true, false), (true, true, true)]) {
      messenger.setMockMethodCallHandler(live, (_) async => {
        'supported': supported, 'entitled': entitled, 'live': supported && entitled, 'allowed': enabled,
      });
      final result = await NotificationReminders().capability();
      expect(result.liveUnentitled, supported && !entitled);
      expect(result.live, supported && entitled);
      expect(result.liveAllowed, enabled);
      expect(result.notifications, isTrue);
      expect(result.limit, 28);
    }
  });

  test('原生鸿蒙日志拉取命令输出 hdc file recv，且全部 Phase 2/3 原生通道正常调度', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    debugCampusOsOverride = CampusOs.ohos;
    debugCampusOhosOverride = true;
    expect(
      developerPullLogsCommand('/data/storage/el2/base/files/device_only/logs'),
      'hdc file recv /data/app/el2/100/base/com.superxd.superxd/files/device_only/logs .',
    );
    expect(
      developerPullLogsCommand('/storage/emulated/0/Android/data/com.superxd/logs', isOhos: false),
      'adb pull /storage/emulated/0/Android/data/com.superxd/logs',
    );
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final reminderCalls = <String>[];
    final liveCalls = <String>[];
    final widgetCalls = <String>[];
    final shortcutCalls = <String>[];
    final bgSyncCalls = <String>[];
    final bleCalls = <String>[];
    messenger.setMockMethodCallHandler(const MethodChannel('superxd/course_reminder'), (call) async {
      reminderCalls.add(call.method);
      if (call.method == 'capability') return {'notifications': true, 'exact': true, 'live': false, 'liveAllowed': false, 'limit': 28};
      if (call.method == 'requestNotifications') return true;
      return null;
    });
    messenger.setMockMethodCallHandler(const MethodChannel('superxd/course_live'), (call) async {
      liveCalls.add(call.method);
      if (call.method == 'capability') return {'live': true, 'allowed': true};
      return null;
    });
    messenger.setMockMethodCallHandler(const MethodChannel('superxd/course_widget'), (call) async {
      widgetCalls.add(call.method);
      if (call.method == 'openFormManager') return true;
      return null;
    });
    messenger.setMockMethodCallHandler(const MethodChannel('superxd/app_shortcuts'), (call) async {
      shortcutCalls.add(call.method);
      if (call.method == 'takeLaunch') return 'express.identity';
      if (call.method == 'pin') return false;
      return null;
    });
    messenger.setMockMethodCallHandler(const MethodChannel('superxd/background_sync'), (call) async {
      bgSyncCalls.add(call.method);
      return null;
    });
    messenger.setMockMethodCallHandler(const MethodChannel('superxd/ohos_zhuli_ble'), (call) async {
      bleCalls.add(call.method);
      if (call.method == 'checkPermission') return true;
      if (call.method == 'state') return 'off';
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(const MethodChannel('superxd/course_reminder'), null);
      messenger.setMockMethodCallHandler(const MethodChannel('superxd/course_live'), null);
      messenger.setMockMethodCallHandler(const MethodChannel('superxd/course_widget'), null);
      messenger.setMockMethodCallHandler(const MethodChannel('superxd/app_shortcuts'), null);
      messenger.setMockMethodCallHandler(const MethodChannel('superxd/background_sync'), null);
      messenger.setMockMethodCallHandler(const MethodChannel('superxd/ohos_zhuli_ble'), null);
    });

    final reminders = NotificationReminders();
    final cap = await reminders.capability();
    expect(cap.notifications, isTrue);
    expect(cap.exact, isTrue);
    expect(cap.live, isTrue);
    expect(cap.liveAllowed, isTrue);
    expect(cap.limit, 28);
    expect(await reminders.requestNotifications(), isTrue);
    await reminders.requestExact();
    await reminders.requestLive();
    await reminders.replace(const [], exact: true, live: true);
    expect(reminderCalls, ['capability', 'requestNotifications', 'replace']);
    expect(liveCalls, ['capability', 'openSettings', 'replace']);

    expect(parseSmartReachHand('left'), SmartReachHand.left);
    expect(parseSmartReachHand('right'), SmartReachHand.right);
    expect(parseSmartReachHand('both'), SmartReachHand.both);
    expect(parseSmartReachHand(null), SmartReachHand.unknown);

    final widgets = HomeWidgetPublisher();
    await widgets.publish(const WidgetSnapshot(status: WidgetStatus.ready, items: []));
    await widgets.applyTheme(const WidgetTheme(
      mode: 'dark',
      light: WidgetPalette(background: 0xFFFFFFFF, text: 0xFF000000, secondary: 0xFF666666),
      dark: WidgetPalette(background: 0xFF000000, text: 0xFFFFFFFF, secondary: 0xFF999999),
    ));
    expect(await CampusOhosWidget.openFormManager(), isTrue);
    expect(widgetCalls, ['publish', 'theme', 'openFormManager']);

    final shortcuts = ChannelAppShortcuts();
    expect(await shortcuts.takeLaunch(), 'express.identity');
    await shortcuts.publish(const []);
    expect(await shortcuts.pin(AppShortcut(id: 'demo', label: '示例', icon: Uint8List(0))), isFalse);
    expect(shortcutCalls, ['takeLaunch', 'publish', 'pin']);

    final scheduler = WorkmanagerSyncScheduler(() {});
    await scheduler.schedule(const Duration(hours: 2), delay: const Duration(minutes: 15));
    await scheduler.cancel();
    expect(bgSyncCalls, ['schedule', 'cancel']);

    final bleLink = createZhuliBleLink();
    expect(bleLink, isA<OhosZhuliBleLink>());
    await expectLater(bleLink.connect(bleName: 'XN001', bleMac: 'AA:BB:CC:DD:EE:FF'), throwsA(isA<Object>()));
    expect(bleCalls, ['checkPermission', 'state']);

    final nearby = BleNearbyRadio();
    await nearby.start(presence: () => Uint8List(0), onPayload: (_) async => false);
    expect(nearby.state, NearbyRadioState.unsupported);
  });

  test('原生鸿蒙 API 23+ 启用系统 HdsTabs 底栏，API 17–22 自动回退自绘果冻栏', () {
    debugCampusOhosOverride = true;
    debugCampusOhosApiVersion = 26;
    expect(campusNativeOverlay, isTrue);
    expect(campusSystemTabBar, isTrue);

    debugCampusOhosApiVersion = 23;
    expect(campusSystemTabBar, isTrue);

    debugCampusOhosApiVersion = 22;
    expect(campusSystemTabBar, isFalse);

    debugCampusOhosApiVersion = 17;
    expect(campusSystemTabBar, isFalse);
  });

  test('CampusGlassGuard.probe 兼容鸿蒙 StandardMessageCodec 返回的 int 0/1 与 double', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel('superxd/glass');
    Object? nextReply;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'probe') return nextReply;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    const area = Rect.fromLTWH(0, 0, 100, 100);
    nextReply = 0;
    expect(await CampusGlassGuard.probe(area), 0.0);
    nextReply = 1;
    expect(await CampusGlassGuard.probe(area), 1.0);
    nextReply = 0.25;
    expect(await CampusGlassGuard.probe(area), 0.25);
    nextReply = null;
    expect(await CampusGlassGuard.probe(area), isNull);
  });

  test('HarmonyOS 组件级平移 LTPO 速度投票按需上报且非鸿蒙零调用', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    resetOhosTranslateVelocityStateForTest();
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel('flutter/nativevsync');
    final calls = <MethodCall>[];
    var ltpoStatus = 1;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'checkLTPOSwitchStatus') return ltpoStatus;
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      resetOhosTranslateVelocityStateForTest();
    });

    // 非鸿蒙平台零通道调用。
    debugCampusOhosOverride = false;
    reportOhosTranslateVelocity(1200);
    await Future<void>.delayed(Duration.zero);
    expect(calls, isEmpty);

    // 鸿蒙开启 LTPO 时：只查一次开关，并上报 translate 速度。
    debugCampusOhosOverride = true;
    reportOhosTranslateVelocity(1200);
    await Future<void>.delayed(Duration.zero);
    expect(calls.map((c) => c.method), ['checkLTPOSwitchStatus', 'sendVelocity']);
    expect(calls.last.arguments, {'type': 'translate', 'velocity': 1200.0});

    // 后续上报复用已缓存开关状态，不再重复查 checkLTPOSwitchStatus。
    reportOhosTranslateVelocity(1800);
    await Future<void>.delayed(Duration.zero);
    expect(calls.where((c) => c.method == 'checkLTPOSwitchStatus').length, 1);
    expect(calls.last.arguments, {'type': 'translate', 'velocity': 1800.0});

    // LTPO 关闭时不发 sendVelocity。
    calls.clear();
    resetOhosTranslateVelocityStateForTest();
    ltpoStatus = 0;
    reportOhosTranslateVelocity(1500);
    await Future<void>.delayed(Duration.zero);
    expect(calls.map((c) => c.method), ['checkLTPOSwitchStatus']);
  });

  test('HarmonyOS 备份排除规则覆盖 main.dart 全部本机专用目录，且关键原生插件契约完备', () {
    final backupJson = jsonDecode(
      File('ohos/entry/src/main/resources/base/profile/backup_config.json').readAsStringSync(),
    ) as Map<String, Object?>;
    final excludes = (backupJson['excludes'] as List<Object?>).cast<String>();

    // 与 lib/main.dart 中 excludeFromBackup 保持 1:1 覆盖（ApplicationContext 路径）。
    for (final folder in const [
      'toolbox',
      'backgroundDownloaderTaskRecords',
      'backgroundDownloaderResumeData',
      'backgroundDownloaderDatabase',
      'font_packs',
      'edu_plugins',
      'device_only',
    ]) {
      expect(excludes, contains('/data/storage/el2/base/files/$folder/'));
    }
    expect(excludes, contains('/data/storage/el2/base/preferences/'));
    expect(excludes, contains('/data/storage/el2/database/rdb/social/'));
    expect(excludes, contains('/data/storage/el2/database/rdb/social.db'));
    expect(excludes, contains('/data/storage/el2/database/rdb/social.db-wal'));
    expect(excludes, contains('/data/storage/el2/database/rdb/social.db-shm'));

    // 安全存储迁移、防删除复活、脱敏日志与诚实 checkUpgradeStatus 契约检查。
    final storageSource = File('ohos/entry/src/main/ets/plugins/SuperXdSecureStoragePlugin.ets').readAsStringSync();
    expect(storageSource, isNot(contains("'noMigrationNeeded'")));
    expect(storageSource, isNot(contains("'freshInstall'")));
    expect(
      storageSource,
      allOf([
        contains('classifyLegacyEntry'),
        contains('classifyLegacyKeyByName'),
        contains('keyCategoryOf'),
        contains('purgeLegacyKeyForScope'),
        contains('purgeLegacyEntriesForScope'),
        contains('FlutterSecureKeyStorage'),
        contains('FlutterSecureRSAKeyStorage'),
        contains('superxd_zhuli'),
        contains('superxd_pangguai'),
        contains('superxd_credentials'),
        contains('superxd_chaoxing'),
        contains('superxd_pdd'),
        contains('superxd_panache'),
        contains('superxd_account'),
        contains('superxd_social'),
        contains('pendingNamespaceRecovery'),
        contains('legacyDataUnreadable'),
      ]),
    );
    // 禁止任何迁移日志将原始键（如 password_<手机号>）写入 hilog。
    for (final line in storageSource.split('\n')) {
      if (line.contains('hilog.')) {
        expect(line, isNot(contains('entry.rawKey')));
      }
    }
    expect(storageSource, isNot(contains('key=%{public}s')));

    // 实况窗 FIFO 串行锁、错误恢复、文案洁净与独立延迟对账检查。
    final liveViewSource = File('ohos/entry/src/main/ets/plugins/SuperXdLiveViewPlugin.ets').readAsStringSync();
    expect(
      liveViewSource,
      allOf([
        contains('countdownPreset'),
        contains('capsuleCountdownPreset'),
        contains('LAYOUT_TYPE_PICKUP'),
        contains('reconcileWithContext'),
        contains('addBackgroundListener'),
        contains('reconcileTail'),
        contains('LIVE_VIEW_WORK_ID'),
        contains('ERR_LIVE_VIEW_ALREADY_EXISTS'),
        contains('syncBackgroundWakeup'),
      ]),
    );
    // primary.content 不再携带“距上课”占位计时，避免冻结期归零后残留“距上课 00:00”。
    expect(liveViewSource, isNot(contains('· 距上课 ')));

    // 原生 HdsTabs 恒定 100% 宽度 + GPU clipShape 裁剪 + 稳定 ForEach 键 + LTPO 高刷唤醒检查。
    final indexSource = File('ohos/entry/src/main/ets/pages/Index.ets').readAsStringSync();
    expect(indexSource, contains('RectShape'));
    expect(indexSource, contains('.clipShape('));
    expect(indexSource, contains('Visibility.Hidden'));
    expect(indexSource, isNot(contains('Visibility.None')));
    expect(indexSource, contains('this.tabOpacity'));
    expect(indexSource, isNot(contains('.width(this.tabCover')));
    expect(indexSource, isNot(contains('.animation({ duration: 180')));
    expect(indexSource, isNot(contains('this.tabSelected === index}`')));
    final tabPluginSource = File('ohos/entry/src/main/ets/plugins/SuperXdTabBarPlugin.ets').readAsStringSync();
    expect(tabPluginSource, contains('LTPODispatchHighFrameRate'));
    expect(tabPluginSource, contains("call.argument('opacity')"));

    // 原生鸿蒙免受限 ACL 粘贴安全控件契约检查：Index 挂载 PasteButton、EntryAbility 注册插件、module.json5 绝不声明 READ_PASTEBOARD。
    expect(indexSource, contains('PasteButton('));
    expect(indexSource, contains('SuperXdPasteButtonCoordinator'));
    final entryAbilitySource = File('ohos/entry/src/main/ets/entryability/EntryAbility.ets').readAsStringSync();
    expect(entryAbilitySource, contains('new SuperXdPasteButtonPlugin()'));
    final moduleJson = File('ohos/entry/src/main/module.json5').readAsStringSync();
    expect(moduleJson, isNot(contains('ohos.permission.READ_PASTEBOARD')));
  });
}
