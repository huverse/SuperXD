import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/device/app_shortcuts.dart';
import 'package:superxd/device/diagnostic_device.dart';
import 'package:superxd/device/home_widget_publisher.dart';
import 'package:superxd/device/notification_reminders.dart';
import 'package:superxd/domain/app_shortcut.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/compact_storage.dart';
import 'package:superxd/domain/course_widget.dart';
import 'package:superxd/domain/rollout.dart';
import 'package:superxd/local/display_settings.dart';
import 'package:superxd/page/developer_page.dart';
import 'package:superxd/theme/campus_smart_reach.dart';
import 'package:superxd/theme/native_glass.dart';
import 'package:superxd/toolbox/cinema/cinema_engine.dart';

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
    expect(campusUsesInProcessDownload, isTrue);

    debugCampusOsOverride = CampusOs.ios;
    expect(campusRelayPlatform, 'ios');
    expect(campusSupportsInAppPackageInstall, isFalse);
    expect(campusUsesInProcessDownload, isTrue);

    debugCampusOsOverride = CampusOs.android;
    expect(campusRelayPlatform, 'android');
    expect(campusSupportsInAppPackageInstall, isTrue);
    expect(campusUsesInProcessDownload, isFalse);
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

  test('原生鸿蒙日志拉取命令输出 hdc file recv，且未接入的 Phase 2/3 系统通道静默跳过', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    debugCampusOsOverride = CampusOs.ohos;
    expect(
      developerPullLogsCommand('/data/storage/el2/base/files/device_only/logs'),
      'hdc file recv /data/app/el2/100/base/com.superxd.superxd/files/device_only/logs .',
    );
    expect(
      developerPullLogsCommand('/storage/emulated/0/Android/data/com.superxd/logs', isOhos: false),
      'adb pull /storage/emulated/0/Android/data/com.superxd/logs',
    );
    final reminderCalls = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('superxd/course_reminder'),
      (call) async {
        reminderCalls.add(call.method);
        if (call.method == 'capability') return {'notifications': true, 'exact': true, 'live': false, 'liveAllowed': false, 'limit': 28};
        if (call.method == 'requestNotifications') return true;
        return null;
      },
    );
    addTearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('superxd/course_reminder'), null));

    final reminders = NotificationReminders();
    final cap = await reminders.capability();
    expect(cap.notifications, isTrue);
    expect(cap.exact, isTrue);
    expect(cap.limit, 28);
    expect(await reminders.requestNotifications(), isTrue);
    await reminders.requestExact();
    await reminders.requestLive();
    await reminders.replace(const [], exact: true, live: false);
    expect(reminderCalls, ['capability', 'requestNotifications', 'replace']);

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

    final shortcuts = ChannelAppShortcuts();
    expect(await shortcuts.takeLaunch(), isNull);
    await shortcuts.publish(const []);
    expect(await shortcuts.pin(AppShortcut(id: 'demo', label: '示例', icon: Uint8List(0))), isFalse);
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
}
