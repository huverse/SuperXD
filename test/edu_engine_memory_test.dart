import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd_qjs/superxd_qjs.dart';

void main() {
  test('释放属性临时单元后，同一 Dart 对象的重复引用仍然有效', () {
    final engine = FlutterQjs();
    final child = <String, Object?>{'value': 42};
    try {
      engine.setGlobal('shared', {'left': child, 'right': child});
      expect(engine.evaluate<bool>('shared.left === shared.right'), true);
      expect(engine.evaluate<int>('shared.right.value'), 42);
    } finally {
      engine.close();
    }
  });
  test('重复宿主调用与对象转换释放全部 C 桥临时单元', () {
    final initial = FlutterQjs.liveNativeValueCells;
    final engine = FlutterQjs(timeout: 2000);
    engine.setGlobal('host', (int value) => {'value': value});
    final cells = <int>[];
    final resident = <int>[];
    try {
      for (var round = 0; round < 6; round++) {
        engine.beginCallBudget();
        expect(
          engine.evaluate<int>('for(var i=0;i<10000;i++){host(i)};42'),
          42,
        );
        // Cover arrays and throwing accessors as well as ordinary host returns.
        expect(engine.evaluate<dynamic>('[1,2,3]'), [1, 2, 3]);
        expect(
          () => engine.evaluate<dynamic>('({get value(){throw "synthetic"}})'),
          throwsA(anything),
        );
        cells.add(FlutterQjs.liveNativeValueCells);
        resident.add(ProcessInfo.currentRss);
      }
      campusLog(
        '[EduEngineTest] action=bridge_memory calls=60000 cells=$cells rss=$resident',
      );
      expect(cells.toSet(), hasLength(1), reason: '热身后每批一万次调用不能积累 native cell');
    } finally {
      engine.close();
    }
    expect(FlutterQjs.liveNativeValueCells, initial, reason: '关闭后归还所有 C 桥单元');
  });
}
