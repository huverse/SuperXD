// CI 的 iOS 模拟器启动入口：先实际加载原生引擎求值，再进入同一正式 main。
// 复用现有那次 debug 构建，不另加构建作业或测试 SDK。
import 'dart:io';

import 'package:superxd_qjs/superxd_qjs.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/main.dart' as app;

void main() {
  try {
    final engine = FlutterQjs();
    try {
      if (engine.evaluate<int>('1 + 1') != 2) throw StateError('engine result');
    } finally {
      engine.close();
    }
  } catch (error, stack) {
    campusLog(
      '[EduEngineSmoke] action=evaluate errorType=${error.runtimeType}\n$stack',
    );
    exit(1);
  }
  app.main();
}
