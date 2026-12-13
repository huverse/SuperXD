import 'dart:io';

// [人工决策-2026-12-10 20:20:00] 原生鸿蒙（HarmonyOS NEXT / 6）跨三端平台判别统一入口（用户选定主仓对官方 Flutter 3.47.2 零侵扰）：
// 官方 Flutter 3.47.2 的 TargetPlatform 枚举不含 ohos，共享 Dart 代码禁止直接引用 TargetPlatform.ohos，
// 一律经本文件基于 Platform.operatingSystem == 'ohos' 判别，消除把非 iOS 隐式当作 Android 的二元假设。
enum CampusOs {
  android('android'),
  ios('ios'),
  ohos('ohos'),
  other('other');

  const CampusOs(this.wireName);

  final String wireName;
}

// 供测试覆写运行系统（类似 theme/native_glass.dart 的 debugCampusIosVersion）；置空即恢复真实平台检测。
CampusOs? debugCampusOsOverride;

CampusOs campusOsFromName(String operatingSystem) => switch (operatingSystem) {
  'android' => CampusOs.android,
  'ios' => CampusOs.ios,
  'ohos' => CampusOs.ohos,
  _ => CampusOs.other,
};

CampusOs get campusOs => debugCampusOsOverride ?? campusOsFromName(Platform.operatingSystem);
bool get campusIsAndroid => campusOs == CampusOs.android;
bool get campusIsIos => campusOs == CampusOs.ios;
bool get campusIsOhos => campusOs == CampusOs.ohos;

// 传给自建中转（健康回报、新版本反馈与灰度配置）的平台名；测试桌面环境沿用 android（与既有行为一致）。
String get campusRelayPlatform => switch (campusOs) {
  CampusOs.ios => 'ios',
  CampusOs.ohos => 'ohos',
  CampusOs.android || CampusOs.other => 'android',
};

// [人工决策-2026-12-10 20:20:00] 应用内更新是否下载安装包并调起系统安装器：
// 原生鸿蒙同 iOS，不支持应用内静默安装任意安装包，统一按 arm64-v8a 拉取签名清单提示新版并跳转发布页/邀测页。
bool get campusSupportsInAppPackageInstall => !campusIsIos && !campusIsOhos;

// [人工决策-2026-12-13 16:08:06] 沿用原包名，鸿蒙独立检查更新。没有该渠道的发布清单时按尚未发布处理，绝不回退到 APK 渠道。
String? campusReleaseChannel(String? flavor) => flavor == null || !campusIsOhos ? flavor : 'ohos';

// 百宝箱大文件下载是否改用进程内纯 Dart HttpTransfer：iOS 自签受限，原生鸿蒙同样复用纯 Dart 传输免移植后台下载插件。
bool get campusUsesInProcessDownload => campusIsIos || campusIsOhos;
