import 'dart:async';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:superxd_qjs/superxd_qjs.dart';

void main() {
  test('执行互斥状态跨 Dart isolate 共享', () async {
    expect(FlutterQjs.acquireHostExecution(), true);
    try {
      expect(await Isolate.run(FlutterQjs.acquireHostExecution), false);
      FlutterQjs.abandonHostExecution();
      expect(await Isolate.run(() => FlutterQjs.abandonedHostExecutions), 1);
    } finally {
      FlutterQjs.releaseHostExecution();
    }
    expect(
      await Isolate.run(() {
        final acquired = FlutterQjs.acquireHostExecution();
        if (acquired) FlutterQjs.releaseHostExecution();
        return acquired;
      }),
      true,
    );
  });

  test('丢弃未返回的 Promise job 不能用重置预算继续运行', () {
    final engine = FlutterQjs();
    try {
      engine.evaluate<dynamic>('Promise.resolve().then(()=>42); 0');
      expect(engine.beginCallBudget, throwsStateError);
    } finally {
      engine.close();
    }
  });
  test('未返回给 Dart 的宿主异步任务也阻止预算重置', () async {
    final engine = FlutterQjs();
    final response = Completer<int>();
    engine.setGlobal('host', () => response.future);
    try {
      engine.evaluate<dynamic>('host(); 0');
      expect(engine.beginCallBudget, throwsStateError);
    } finally {
      engine.close();
    }
    response.complete(42);
    await Future<void>.delayed(Duration.zero);
  });
  test('关闭销毁排队 job 且迟到宿主结果不执行脚本', () async {
    final engine = FlutterQjs();
    final response = Completer<int>();
    var calls = 0;
    engine.setGlobal('host', () => response.future);
    engine.setGlobal('touch', () {
      calls++;
    });
    engine.evaluate<dynamic>(
      'Promise.resolve().then(touch);host().then(touch);0',
    );
    engine.close();
    response.complete(42);
    await Future<void>.delayed(Duration.zero);
    expect(calls, 0);
    final next = FlutterQjs();
    try {
      expect(next.evaluate<String>('typeof touch'), 'undefined');
    } finally {
      next.close();
    }
  });
}
