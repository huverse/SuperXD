// CI 的 iOS 模拟器启动入口。加载两个原生引擎，求值和探图通过后进入正式 main。
// 复用现有那次 debug 构建，不另加构建作业或测试 SDK。
import 'dart:convert';
import 'dart:io';

import 'package:superxd_manga_native/superxd_manga_native.dart';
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
  try {
    const bridge = MangaNativeBridge();
    const requiredFormats = 0x7ff;
    if (bridge.abiVersion != 1 ||
        bridge.supportedFormats & requiredFormats != requiredFormats) {
      throw StateError('manga ABI or formats');
    }
    final info = bridge.probeMemory(
      base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAAAAAA6fptV'
        'AAAACklEQVR4nGNgAAAAAgABSK+kcQAAAABJRU5ErkJggg==',
      ),
    );
    if (info.format != MangaNativeFormat.png ||
        info.width != 1 ||
        info.height != 1) {
      throw StateError('manga PNG probe');
    }
  } catch (error, stack) {
    campusLog(
      '[MangaEngineSmoke] action=probe errorType=${error.runtimeType}\n$stack',
    );
    exit(1);
  }
  app.main();
}
