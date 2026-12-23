import 'dart:io';

import 'package:superxd/domain/campus_platform.dart';

/// 只检查有地址的活动无线接口，无法保证系统随后不切换默认路由。不识别则跳过联网。
Future<bool> maintenanceWifiConnected() async {
  final interfaces = await NetworkInterface.list();
  return interfaces.any(
    (i) => i.addresses.isNotEmpty && (campusIsIos ? i.name == 'en0' : RegExp(r'^(wlan|wifi)\d+$').hasMatch(i.name)),
  );
}
