import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { test } from 'node:test';
import { runInNewContext } from 'node:vm';

const read = file => readFileSync(new URL('../../ohos/entry/src/main/ets/plugins/' + file, import.meta.url), 'utf8');
const script = stripTypeScriptTypes((read('NativeError.ets') + '\n' + read('SuperXdAntiPeepPlugin.ets'))
  .replace(/^import [^;]+;/gm, '').replace(/^export /gm, ''));
const ready = () => new Promise(resolve => setImmediate(resolve));

const setup = () => {
  const main = { setWindowPrivacyMode: async () => {} };
  const host = { getMainWindow: () => main };
  const Plugin = runInNewContext(script + '\nSuperXdAntiPeepPlugin', {
    SuperXdHostState: { getInstance: () => host },
    hilog: { warn() {} },
  });
  const plugin = new Plugin();
  const replies = [];
  const call = (method, args = null) => new Promise(resolve => {
    const reply = (...values) => {
      replies.push(values);
      resolve(values);
    };
    plugin.onMethodCall({ method, args }, { success: reply, error: reply });
  });
  return { call, main, host, plugin, replies };
};

test('隐私窗口串行处理，开启与最后一次关闭均等待系统确认', async () => {
  const { call, main, replies } = setup();
  const changes = [];
  const opening = Promise.withResolvers();
  const closing = Promise.withResolvers();
  main.setWindowPrivacyMode = enabled => {
    changes.push(enabled);
    return enabled ? opening.promise : closing.promise;
  };
  const push = call('pushPrivacy');
  const pop = call('popPrivacy');
  await ready();
  assert.deepEqual(changes, [true]);
  assert.deepEqual(replies, []);
  opening.resolve();
  assert.deepEqual(await push, [true]);
  await ready();
  assert.deepEqual(changes, [true, false]);
  assert.deepEqual(replies, [[true]]);
  closing.resolve();
  assert.deepEqual(await pop, [false]);
  assert.deepEqual(replies, [[true], [false]]);
});

test('缺少主窗口、窗口已替换或权限被拒均不计入引用，后续可重新申请', async () => {
  const { call, main, host, plugin } = setup();
  const noWindow = ['NO_WINDOW', 'Main window unavailable', null];
  host.getMainWindow = () => null;
  assert.deepEqual(await call('pushPrivacy'), noWindow);
  host.getMainWindow = () => main;
  main.setWindowPrivacyMode = async () => { host.getMainWindow = () => null; };
  assert.deepEqual(await call('pushPrivacy'), noWindow);
  host.getMainWindow = () => main;
  main.setWindowPrivacyMode = async () => { throw { code: 201 }; };
  assert.deepEqual(await call('pushPrivacy'), ['PRIVACY_FAILED', '201', null]);
  main.setWindowPrivacyMode = () => { throw new Error('unavailable'); };
  assert.deepEqual(await call('pushPrivacy'), ['PRIVACY_FAILED', '-1', null]);
  assert.equal(plugin.privacyRefCount, 0);
  main.setWindowPrivacyMode = async () => {};
  assert.deepEqual(await call('pushPrivacy'), [true]);
  assert.deepEqual(await call('popPrivacy'), [false]);
});

test('防窥组件的失败回收不扣页面租约，任一引用存续都不解除保护', async () => {
  const { call, main } = setup();
  const changes = [];
  main.setWindowPrivacyMode = async enabled => {
    changes.push(enabled);
    if (changes.length === 2) throw { code: 201 };
  };
  assert.deepEqual(await call('pushPrivacy', 'display'), [true]);
  assert.deepEqual(await call('pushPrivacy'), ['PRIVACY_FAILED', '201', null]);
  assert.deepEqual(await call('popPrivacy'), [true]);
  assert.deepEqual(await call('pushPrivacy'), [true]);
  assert.deepEqual(await call('popPrivacy', 'display'), [true]);
  assert.deepEqual(await call('popPrivacy'), [false]);
  assert.deepEqual(changes, [true, true, true, true, true, false]);
});

test('关闭失败仍归还引用，卸载引擎排在在途窗口调用之后', async () => {
  const { call, main, plugin } = setup();
  assert.deepEqual(await call('pushPrivacy', 'display'), [true]);
  main.setWindowPrivacyMode = async () => { throw { code: 201 }; };
  assert.deepEqual(await call('popPrivacy', 'display'), ['PRIVACY_FAILED', '201', null]);
  assert.equal(plugin.privacyRefCount, 0);
  const changes = [];
  const opening = Promise.withResolvers();
  main.setWindowPrivacyMode = async enabled => {
    changes.push(enabled);
    if (enabled) await opening.promise;
  };
  const push = call('pushPrivacy');
  await ready();
  plugin.onDetachedFromEngine();
  assert.deepEqual(changes, [true]);
  opening.resolve();
  await push;
  await plugin.privacyQueue;
  assert.deepEqual(changes, [true, false]);
  assert.equal(plugin.privacyRefCount, 0);
});
