import 'package:flutter_test/flutter_test.dart';
import 'package:superxd_qjs/superxd_qjs.dart';

void main() {
  for (final entry in {
    'getter': '({ get value() { const until=Date.now()+400; while(Date.now()<until){}; return 42; } })',
    'Proxy ownKeys': 'new Proxy({}, { ownKeys() { const until=Date.now()+400; while(Date.now()<until){}; return []; } })',
  }.entries) {
    test('${entry.key} 对象转换同样受连续执行预算限制', () {
      final engine = FlutterQjs(
        timeout: 50,
        callBudget: const Duration(seconds: 1),
      );
      Object? failure;
      final watch = Stopwatch()..start();
      try {
        engine.evaluate<dynamic>(entry.value);
      } catch (error) {
        failure = error;
      } finally {
        engine.close();
      }
      expect(failure, isA<JSError>());
      expect(watch.elapsedMilliseconds, lessThan(250));
    });
  }
  test('getter 抛错不转换成 null 成功结果，关闭后可以再建引擎', () {
    final engine = FlutterQjs(timeout: 50);
    try {
      expect(
        () => engine.evaluate<dynamic>(
          '({get value(){throw new Error("synthetic");}})',
        ),
        throwsA(anything),
      );
    } finally {
      engine.close();
    }
    final next = FlutterQjs();
    try {
      expect(next.evaluate<int>('6*7'), 42);
    } finally {
      next.close();
    }
  });
}
