import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/device/diagnostic_device.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/rollout.dart';
import 'package:superxd/local/display_settings.dart';
import 'package:superxd/toolbox/cinema/cinema_engine.dart';

void main() {
  tearDown(() {
    debugCampusOsOverride = null;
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
}
