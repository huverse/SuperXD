// 让真实窗口策略接收合成的折叠和窗口事件，不依赖模拟器对折叠硬件的支持。
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { test } from 'node:test';
import { runInNewContext } from 'node:vm';

const file = new URL('../../ohos/entry/src/main/ets/plugins/WindowOrientation.ets', import.meta.url);
const source = stripTypeScriptTypes(readFileSync(file, 'utf8').replace(/^import [^;]+;/gm, '').replace('export class', 'class'));

function setup(deviceType, foldable = false) {
  const listeners = new Map();
  const events = {
    on(name, listener) {
      assert.equal(listeners.has(name), false);
      listeners.set(name, listener);
    },
    off(name, listener) {
      assert.equal(listeners.get(name), listener);
      listeners.delete(name);
    },
  };
  const display = {
    ...events,
    fold: 2,
    isFoldable: () => foldable,
    getFoldStatus: () => display.fold,
    FoldStatus: { FOLD_STATUS_FOLDED: 2, FOLD_STATUS_UNKNOWN: 0 },
  };
  const config = {
    window: {
      WindowStatusType: { FLOATING: 4, SPLIT_SCREEN: 5 },
      Orientation: { AUTO_ROTATION_RESTRICTED: 'system', AUTO_ROTATION_LANDSCAPE: 'landscape', PORTRAIT: 'portrait' },
    },
    display,
    deviceInfo: { deviceType },
    hilog: { warn: () => assert.fail('unexpected error') },
    nativeErrorCode: () => -1,
  };
  const Orientation = runInNewContext(source + '\nWindowOrientation', config);
  const policy = new Orientation();
  const main = {
    ...events,
    status: 1,
    orientation: 'initial',
    getWindowStatus() { return this.status; },
    getPreferredOrientation() { return this.orientation; },
    async setPreferredOrientation(direction) { this.orientation = direction; },
  };
  policy.attach(main);
  return { main, display, listeners, policy };
}

test('手机全屏、横片和退出', async () => {
  const { main, policy } = setup('phone');
  await policy.pending;
  assert.equal(main.orientation, 'portrait');
  await policy.setCinemaLandscape(true);
  assert.equal(main.orientation, 'landscape');
  await policy.setCinemaLandscape(false);
  assert.equal(main.orientation, 'portrait');
});

for (const device of ['tablet', '2in1']) {
  test(device + ' 播放器不影响系统方向', async () => {
    const { main, policy } = setup(device);
    await policy.setCinemaLandscape(true);
    assert.equal(main.orientation, 'system');
    await policy.setCinemaLandscape(false);
    assert.equal(main.orientation, 'system');
  });
}

test('折叠与分屏变化保留影院状态，解绑后不再响应', async () => {
  const { main, policy, listeners, display } = setup('phone', true);
  await policy.setCinemaLandscape(true);
  for (const [fold, expected] of [[1, 'system'], [3, 'system'], [2, 'landscape']]) {
    display.fold = fold;
    listeners.get('foldStatusChange')();
    await policy.pending;
    assert.equal(main.orientation, expected);
  }
  for (const status of [4, 5, 1]) {
    main.status = status;
    listeners.get('windowStatusChange')();
    await policy.pending;
    assert.equal(main.orientation, status === 1 ? 'landscape' : 'system');
  }
  policy.attach(null);
  assert.equal(listeners.size, 0);
  const second = { ...main, orientation: 'initial' };
  policy.attach(second);
  await policy.pending;
  assert.equal(second.orientation, 'landscape');
  await policy.setCinemaLandscape(false);
  assert.equal(second.orientation, 'portrait');
  assert.equal(main.orientation, 'landscape');
});

test('退出请求早于横屏回包时仍恢复竖屏', async () => {
  const { main, policy } = setup('phone');
  await policy.pending;
  const started = Promise.withResolvers();
  const finish = Promise.withResolvers();
  main.setPreferredOrientation = async direction => {
    started.resolve();
    await finish.promise;
    main.orientation = direction;
  };
  const opening = policy.setCinemaLandscape(true);
  await started.promise;
  const closing = policy.setCinemaLandscape(false);
  finish.resolve();
  await Promise.all([opening, closing]);
  assert.equal(main.orientation, 'portrait');
});
