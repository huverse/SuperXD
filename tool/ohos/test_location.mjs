// 用真实 SuperXdLocationPlugin.ets 核对鸿蒙原生定位桥接：
// 速度/精度档位、超时钳制、精度字段回传、错误码映射与跳转系统定位设置。
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { test } from 'node:test';
import { runInNewContext } from 'node:vm';

const file = new URL('../../ohos/entry/src/main/ets/plugins/SuperXdLocationPlugin.ets', import.meta.url);
const source = stripTypeScriptTypes(
  readFileSync(file, 'utf8')
    .replace(/^import[\s\S]*?;\n/gm, '')
    .replace('export class', 'class'),
);

function setup({ enabled = true, location = null, error = null, syncError = null, hasContext = true } = {}) {
  const requests = [];
  const started = [];
  const handlers = new Map();
  class MethodChannel {
    constructor(_messenger, name) { this.name = name; }
    setMethodCallHandler(handler) { handlers.set(this.name, handler); }
  }
  const geoLocationManager = {
    LocatingPriority: { PRIORITY_ACCURACY: 0x501, PRIORITY_LOCATING_SPEED: 0x502 },
    isLocationEnabled: () => enabled,
    getCurrentLocation: (request) => {
      requests.push(request);
      if (syncError) throw syncError;
      if (error) return Promise.reject(error);
      return Promise.resolve(location ?? { latitude: 34.231, longitude: 108.918, accuracy: 12.5 });
    },
  };
  const context = {
    startAbility: (want) => {
      started.push(want);
      return Promise.resolve();
    },
  };
  const sandbox = {
    MethodChannel,
    geoLocationManager,
    SuperXdHostState: { getInstance: () => ({ getAbilityContext: () => (hasContext ? context : null) }) },
    hilog: { warn: () => {} },
    nativeErrorCode: (e) => (e && typeof e.code === 'number' ? e.code : -1),
    Map,
    Math,
    Number,
    Promise,
  };
  const Plugin = runInNewContext(`${source}\nSuperXdLocationPlugin`, sandbox);
  const plugin = new Plugin();
  plugin.onAttachedToEngine({ getBinaryMessenger: () => ({}) });

  function invoke(channel, method, args = {}) {
    return new Promise((resolve) => {
      handlers.get(channel).onMethodCall(
        { method, argument: (key) => (key in args ? args[key] : null) },
        {
          success: (value) => resolve({ ok: true, value }),
          error: (code, message, details) => resolve({ ok: false, code, message, details }),
          notImplemented: () => resolve({ ok: false, notImplemented: true }),
        },
      );
    });
  }

  return { plugin, invoke, requests, started };
}

test('默认速度档与高精度档传参、超时钳制及经纬度精度回传', async () => {
  const env = setup({ location: { latitude: 34.231, longitude: 108.918, accuracy: 18.5 } });
  const fast = await env.invoke('superxd/location', 'current', { timeoutMs: 25000 });
  assert.equal(fast.ok, true);
  assert.equal(env.requests[0].locatingPriority, 0x502);
  assert.equal(env.requests[0].locatingTimeoutMs, 15000);
  assert.equal(fast.value.get('latitude'), 34.231);
  assert.equal(fast.value.get('longitude'), 108.918);
  assert.equal(fast.value.get('accuracy'), 18.5);

  const accurate = await env.invoke('superxd/location', 'current', { priority: 'accuracy', timeoutMs: 500 });
  assert.equal(accurate.ok, true);
  assert.equal(env.requests[1].locatingPriority, 0x501);
  assert.equal(env.requests[1].locatingTimeoutMs, 1000);
});

test('非法或负精度归一化为 0', async () => {
  for (const accuracy of [-5, Number.NaN, Number.POSITIVE_INFINITY]) {
    const env = setup({ location: { latitude: 34.231, longitude: 108.918, accuracy } });
    const res = await env.invoke('superxd/location', 'current');
    assert.equal(res.ok, true);
    assert.equal(res.value.get('accuracy'), 0);
  }
});

test('定位开关关闭、权限拒绝与服务错误映射', async () => {
  const off = setup({ enabled: false });
  const offRes = await off.invoke('superxd/location', 'current');
  assert.equal(offRes.ok, false);
  assert.equal(offRes.code, 'disabled');
  assert.equal(off.requests.length, 0);

  const denied = setup({ error: { code: 201, message: 'denied' } });
  const deniedRes = await denied.invoke('superxd/location', 'current');
  assert.equal(deniedRes.code, 'denied');

  const switchedOff = setup({ error: { code: 3301100, message: 'off' } });
  const switchedOffRes = await switchedOff.invoke('superxd/location', 'current');
  assert.equal(switchedOffRes.code, 'disabled');

  const other = setup({ error: { code: 3301200, message: 'timeout' } });
  const otherRes = await other.invoke('superxd/location', 'current');
  assert.equal(otherRes.code, 'unavailable');

  const syncOff = setup({ syncError: { code: 3301100, message: 'off' } });
  const syncOffRes = await syncOff.invoke('superxd/location', 'current');
  assert.equal(syncOffRes.code, 'disabled');

  const syncDenied = setup({ syncError: { code: 201, message: 'denied' } });
  const syncDeniedRes = await syncDenied.invoke('superxd/location', 'current');
  assert.equal(syncDeniedRes.code, 'denied');
});

test('跳转鸿蒙系统定位设置', async () => {
  const env = setup();
  const res = await env.invoke('superxd/location_settings', 'open');
  assert.equal(res.ok, true);
  assert.equal(env.started.length, 1);
  assert.equal(env.started[0].uri, 'location_manager_settings');
});
