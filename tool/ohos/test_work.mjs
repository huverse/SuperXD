// 用实际的 ArkTS 任务生命周期模拟 Dart 回包和系统叫停的不同顺序。Node 22.13+。
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { test } from 'node:test';
import { runInNewContext } from 'node:vm';

const source = readFileSync(new URL('../../ohos/entry/src/main/ets/work/SuperXdSyncWorkAbility.ets', import.meta.url), 'utf8');
const script = stripTypeScriptTypes(source.replace(/^import [^;]+;/gm, '').replace('export default class', 'class'));

for (const outcome of ['success', 'error', 'notImplemented', 'timeout']) {
  test(`上一轮的 ${outcome} 不能关闭新引擎`, () => {
    const timers = [];
    const Work = runInNewContext(script + '\nSuperXdSyncWorkAbility', {
      WorkSchedulerExtensionAbility: class {},
      LIVE_VIEW_WORK_ID: 2,
      hilog: { info() {} },
      setTimeout: callback => timers.push(callback),
    });
    const work = new Work();
    let reply;
    work.headlessChannel = {
      invokeMethod(method, args, callback) {
        assert.equal(method, 'stop');
        reply = callback;
      },
    };
    let previousFinished = false;
    work.finishHeadless = () => { previousFinished = true; };
    work.onWorkStop({ workId: 1 });
    // Dart 先发 complete，下一次 onWorkStart 已启动新引擎，上一轮的 stop 应答或定时器才到。
    work.finishHeadless('dart_complete');
    assert.ok(previousFinished);
    let interrupted = false;
    work.finishHeadless = () => { interrupted = true; };
    if (outcome === 'timeout') {
      assert.equal(timers.length, 1);
      timers[0]();
    } else {
      reply[outcome]();
    }
    assert.equal(interrupted, false);
  });
}
test('已结束的旧任务没有 finishHeadless 不会访问下一轮', () => {
  const Work = runInNewContext(script + '\nSuperXdSyncWorkAbility', {WorkSchedulerExtensionAbility: class {}, LIVE_VIEW_WORK_ID: 2, hilog: {info() {}}, setTimeout: callback => callback});
  const work = new Work();
  work.headlessChannel = {invokeMethod(method,args,callback){callback.success();}};
  work.finishHeadless = null;
  work.onWorkStop({workId: 1});
});
