import 'package:flutter_test/flutter_test.dart';
import 'package:superxd_qjs/superxd_qjs.dart';

void main() {
  test('自维护 QuickJS 引擎可创建、求值并关闭', () {
    final engine = FlutterQjs();
    try {
      expect(engine.evaluate<int>('1 + 1'), 2);
    } finally {
      engine.close();
    }
  });
}
