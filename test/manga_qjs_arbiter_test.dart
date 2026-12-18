import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:superxd_qjs/superxd_qjs.dart';

import 'edu_script_runtime_test.dart' as edu show run, source;

HostExecutionLease? _tryManga() => FlutterQjs.acquireHostLease(priority: HostPriority.manga);

Future<HostExecutionLease> _acquireManga() async {
  while (true) {
    final lease = _tryManga();
    if (lease != null) return lease;
    await Future<void>.delayed(const Duration(milliseconds: 2));
  }
}

// 与教务共用真实原生注册表。每步新建引擎，交回续跑状态后释放槽，等待不占槽。
Future<int> _source(SendPort running) async {
  final worker = FlutterQjs.createHostWorker();
  try {
    for (var step = 0; step < 2; step++) {
      final lease = await _acquireManga();
      lease.armWorker(worker.id);
      final engine = FlutterQjs(timeout: 2000, hostSlotId: lease.id);
      try {
        if (step == 0) {
          engine.evaluate<int>('1 + 1');
        } else {
          engine.setGlobal('started', () => running.send(lease.id));
          // 远长于教务等待窗口，必须由抢占打断。
          engine.evaluate<dynamic>('started(); while (true) {}');
        }
      } on JSError catch (error) {
        if (step != 1 || !RegExp('interrupted|budget').hasMatch('$error')) rethrow;
        return lease.id;
      } finally {
        engine.close();
        FlutterQjs.finishHostSlotJob(lease.id);
        lease.release();
      }
      await Future<void>.delayed(Duration.zero);
    }
    throw StateError('漫画计算未被中断');
  } finally {
    worker.dispose();
  }
}

void main() {
  test('八路分步脚本并发，每次教务均在 120ms 内抢占运行中的漫画脚本', () async {
    final running = ReceivePort();
    addTearDown(running.close);
    final port = running.sendPort;
    final tasks = Future.wait(List.generate(8, (_) => Isolate.run(() => _source(port))));
    final seen = <int>{};
    await for (final id in running.take(8).timeout(const Duration(seconds: 5))) {
      final watch = Stopwatch()..start();
      final wait = FlutterQjs.beginPriorityWait(HostPriority.edu);
      HostExecutionLease? lease;
      const window = Duration(milliseconds: 120);
      try {
        while (watch.elapsed < window) {
          lease = FlutterQjs.acquireHostLease(priority: HostPriority.edu);
          if (lease != null) break;
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        watch.stop();
        expect(lease, isNotNull);
        expect(watch.elapsed, lessThan(window));
        expect(seen.add(id as int), isTrue);
      } finally {
        lease?.release();
        wait.end();
      }
    }
    expect((await tasks).toSet(), seen);
    expect(FlutterQjs.abandonedHostExecutions, 0);
  });

  test('真实教务运行时先登记等待，抢占后交还漫画', () async {
    final running = ReceivePort();
    addTearDown(running.close);
    final port = running.sendPort;
    final task = Isolate.run(() => _source(port));
    final id = await running.first;
    expect((await edu.run(edu.source('return 42;'))).output['value'], 42);
    expect(await task, id);
  });

  test('多个教务等待者逐一离开才放行漫画，已取槽但尚未求值也能抢占', () {
    final manga = _tryManga()!;
    final first = FlutterQjs.beginPriorityWait(HostPriority.edu);
    final last = FlutterQjs.beginPriorityWait(HostPriority.edu);
    final engine = FlutterQjs(timeout: 1000, hostSlotId: manga.id);
    try {
      engine.beginCallBudget();
      expect(() => engine.evaluate<dynamic>('for(let i=0;i<100000;i++){}; 42'), throwsA(isA<JSError>()));
      manga.release();
      first.end();
      first.end();
      expect(_tryManga(), isNull);
    } finally {
      engine.close();
      manga.release();
      first.end();
      last.end();
    }
    _tryManga()!.release();
  });

  test('漫画旧槽位的超时和取消，以及教务排队，均不能中断正在求值的教务', () {
    final stale = _tryManga()!..release();
    final lease = FlutterQjs.acquireHostLease(priority: HostPriority.edu)!;
    final engine = FlutterQjs(timeout: 1000, hostSlotId: lease.id);
    try {
      engine.setGlobal('lateCancel', () {
        stale.interrupt();
        FlutterQjs.beginPriorityWait(HostPriority.edu).end();
      });
      expect(engine.evaluate<int>('lateCancel(); for(let i=0;i<100000;i++){}; 42'), 42);
      engine.setGlobal('cancel', lease.interrupt);
      expect(() => engine.evaluate<dynamic>('cancel(); for(;;){}'), throwsA(isA<JSError>()));
    } finally {
      engine.close();
      lease.release();
    }
  });
}
