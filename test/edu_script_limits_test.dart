
import 'package:flutter_test/flutter_test.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/edu_adapter.dart';
import 'package:superxd/edu/script_runtime.dart';

import 'edu_script_runtime_test.dart' show run, source;

Matcher resource() => isA<EduAdapterException>()
    .having((error) => error.failure, 'code', EduFailure.failed)
    .having((error) => error.cause, 'reason', 'RESOURCE_LIMIT');
Future<void> drained() async {
  final clock = Stopwatch()..start();
  while (ScriptRuntime.abandonedWorkers != 0 &&
      clock.elapsed < const Duration(seconds: 15)) {
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  expect(ScriptRuntime.abandonedWorkers, 0);
}

void main() {
  test('BigInt 由监督方到点返回，弃置最多一个，退出后新任务可用', () async {
    final watch = Stopwatch()..start();
    await expectLater(
      run(
        source('return BigInt("0x"+"F".repeat(240000)).toString().length;'),
        limit: const Duration(milliseconds: 100),
      ),
      throwsA(resource()),
    );
    final caller = watch.elapsedMilliseconds;
    expect(caller, lessThan(800));
    expect(ScriptRuntime.abandonedWorkers, 1);
    await expectLater(run(source('return 42;')), throwsA(resource()));
    await drained();
    final exit = watch.elapsedMilliseconds;
    expect((await run(source('return 42;'))).output['value'], 42);
    campusLog('[EduEngineTest] action=abandoned callerMs=$caller exitMs=$exit');
  });
  test('超堆、无限微任务与超大返回都报资源错误，后续引擎可用', () async {
    for (final code in [
      'const a=[];while(true){a.push(new Array(100000).fill(42));}',
      'await new Promise(()=>{const loop=()=>Promise.resolve().then(loop);loop();});',
      'return "x".repeat(4*1024*1024+1);',
    ]) {
      await expectLater(
        run(source(code), limit: const Duration(seconds: 7)),
        throwsA(resource()),
      );
      await drained();
    }
    expect((await run(source('return 42;'))).output['value'], 42);
  });
  test('宿主错误不能通过脚本 catch 变成成功，超出次数不继续发', () async {
    for (final stmt in [
      'sxd.cookies.get("not-permitted");',
      'sxd.crypto.cipher({algorithm:"des",mode:"ecb",padding:"none",key:"bad",data:""});',
    ]) {
      await expectLater(
        run(source('try{$stmt}catch(_){}return 42;')),
        throwsA(
          isA<EduAdapterException>().having(
            (e) => e.cause,
            'reason',
            'SCRIPT_ERROR',
          ),
        ),
      );
      await drained();
    }
  });
}
