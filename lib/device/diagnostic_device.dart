import 'dart:io';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/services.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/campus_platform.dart';

// 诊断日志用到的系统能力，由组合根交给 local/diagnostic_log.dart 与 app_diagnostics.dart：
// 读系统版本与机型，写进日志包的运行环境（readDeviceModel 另给扫码登录用）；打好的日志包经原生一次性导出（ToolboxFileExporter.kt，与百宝箱共用，只认缓存目录里的文件）存进 Download/SuperXD；
// 读系统记下的上次进程退出原因（ProcessExitReasons.kt）。
const _files = MethodChannel('superxd/toolbox_files');
const _diagnostics = MethodChannel('superxd/diagnostics');

// 只在鸿蒙开发者诊断开启时接收计数。系统卡顿不走进程退出与健康回报链路。
Future<void> watchOhosJank(bool enabled) async {
  if (!campusIsOhos) return;
  try {
    _diagnostics.setMethodCallHandler(enabled ? _recordOhosJank : null);
    await _diagnostics.invokeMethod<void>('watchJank', {'enabled': enabled}).timeout(const Duration(seconds: 3));
  } catch (error, stack) {
    campusLog('[Diagnostics] action=jank_watch errorType=${error.runtimeType}\n$stack');
  }
}

Future<void> _recordOhosJank(MethodCall call) async {
  if (!campusDiagnostics || call.method != 'jank') return;
  if (call.arguments case {'main': final int main, 'scroll': final int scroll} when main >= 0 && scroll >= 0 && main + scroll > 0) {
    campusLog('[Frame] action=ohos_jank main=$main scroll=$scroll');
  }
}

// 上次进程为什么结束：时刻（毫秒）、原因名（CRASH、ANR、LOW_MEMORY 等）、状态码、内存与系统说明，ANR 附线程堆栈摘要。只要 since 之后的。
typedef ProcessExit = ({int timestamp, String reason, int status, int importance, int pssKb, int rssKb, String description, String trace});

Future<List<ProcessExit>> readExitReasons(int since) async {
  final exits = await _diagnostics.invokeListMethod<Map<Object?, Object?>>('exitReasons', {'since': since}) ?? const [];
  return [
    for (final exit in exits)
      (
        timestamp: exit['timestamp']! as int,
        reason: exit['reason']! as String,
        status: exit['status']! as int,
        importance: exit['importance']! as int,
        pssKb: exit['pssKb']! as int,
        rssKb: exit['rssKb']! as int,
        description: exit['description']! as String,
        trace: exit['trace']! as String,
      ),
  ];
}

String? _ohosField(Map<String, dynamic> data, List<String> keys) {
  for (final key in keys) {
    final value = data[key];
    if (value == null) continue;
    final text = '$value'.trim();
    if (text.isNotEmpty) return text;
  }
  return null;
}

Map<String, String> formatOhosEnvironment(Map<String, dynamic> data) {
  final os = _ohosField(data, const ['osFullName', 'distributionOSName', 'displayVersion']) ?? 'HarmonyOS';
  final sdk = _ohosField(data, const ['sdkApiVersion']);
  final brand = _ohosField(data, const ['brand', 'manufacture']) ?? '';
  final model = _ohosField(data, const ['marketName', 'productModel']) ?? 'HarmonyOS';
  final device = brand.isNotEmpty && !model.toLowerCase().startsWith(brand.toLowerCase()) ? '$brand $model' : model;
  return {'os': os, 'sdk': ?sdk, 'device': device};
}

String formatOhosDeviceModel(Map<String, dynamic> data) {
  final model = _ohosField(data, const ['marketName', 'productModel']);
  final brand = _ohosField(data, const ['brand', 'manufacture']);
  if (model != null && brand != null && !model.toLowerCase().startsWith(brand.toLowerCase())) return '$brand $model';
  return model ?? brand ?? 'HarmonyOS';
}

Future<Map<String, String>> readDeviceEnvironment() async {
  if (campusIsIos) {
    final info = await DeviceInfoPlugin().iosInfo;
    return {'os': '${info.systemName} ${info.systemVersion}', 'device': 'Apple ${info.utsname.machine}'};
  }
  if (campusIsOhos) {
    final info = await DeviceInfoPlugin().deviceInfo;
    return formatOhosEnvironment(info.data);
  }
  final info = await DeviceInfoPlugin().androidInfo;
  return {'os': 'Android ${info.version.release}', 'sdk': '${info.version.sdkInt}', 'device': '${info.manufacturer} ${info.model}'};
}

// 给人看的机型（扫码登录出示二维码时带上，批准方核对是哪台手机，人工决策见 domain/app_account.dart 的 19:18:31 那条）：安卓厂商加型号，iOS 机型名（如 iPhone 14 Pro Max），鸿蒙品牌加机型。
Future<String> readDeviceModel() async {
  if (campusIsIos) return (await DeviceInfoPlugin().iosInfo).modelName;
  if (campusIsOhos) return formatOhosDeviceModel((await DeviceInfoPlugin().deviceInfo).data);
  final info = await DeviceInfoPlugin().androidInfo;
  return '${info.manufacturer} ${info.model}';
}

Future<bool> publishDiagnosticArchive(File archive, String filename) async =>
    await _files.invokeMethod<String>('publishExternal', {'source': archive.path, 'filename': filename, 'mimeType': 'application/zip'}) != null;
