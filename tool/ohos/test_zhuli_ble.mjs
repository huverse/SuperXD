import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { test } from 'node:test';
import { setImmediate } from 'node:timers/promises';
import { runInNewContext } from 'node:vm';

const file = new URL('../../ohos/entry/src/main/ets/plugins/SuperXdZhuliBlePlugin.ets', import.meta.url);
const source = stripTypeScriptTypes(readFileSync(file, 'utf8').replace(/^import [^;]+;/gm, '').replace('export class', 'class'));
const uuid = short => `0000${short}-0000-1000-8000-00805f9b34fb`;
const serviceUuid = uuid('ff12');
const missing = { ok: false, code: 'not_found', seen: 0 };

function fixture() {
  const scanners = [], clients = [], writes = [], timers = new Map();
  let nextId = 0;
  const listener = {
    on(key, cb) { this[key] = cb; },
    off(key, cb) { if (this[key] === cb) delete this[key]; },
  };
  const ble = {
    ScanDuty: { SCAN_MODE_LOW_LATENCY: 1 }, MatchMode: { MATCH_MODE_AGGRESSIVE: 2 },
    GattWriteType: { WRITE: 1 },
    createBleScanner() {
      const scanner = {
        ...listener, stops: 0,
        async startScan(filters, options) {
          this.filters = Array.from(filters, f => ({ ...f }));
          this.options = { ...options };
        },
        async stopScan() { this.stops++; },
      };
      scanners.push(scanner);
      return scanner;
    },
    createGattClientDevice(id) {
      const client = {
        ...listener, id,
        connect() { if (id !== 'TIMEOUT') this.BLEConnectionStateChange({ state: id === 'FAIL' ? 0 : 2 }); },
        disconnect() { this.disconnected = true; },
        close() { this.closed = true; },
        getServices: async () => [{ serviceUuid, characteristics: [
          { serviceUuid, characteristicUuid: uuid('ff01'), descriptors: [{}] },
          { serviceUuid, characteristicUuid: uuid('ff02') },
        ] }],
        async setCharacteristicChangeNotification() {},
        async writeCharacteristicValue(payload) { writes.push(payload); },
      };
      clients.push(client);
      return client;
    },
  };
  const Plugin = runInNewContext(source + '\nSuperXdZhuliBlePlugin', {
    ble, constant: { ProfileConnectionState: { STATE_CONNECTED: 2, STATE_DISCONNECTED: 0 } },
    nativeErrorCode: () => -1, hilog: { warn() {} },
    setTimeout(fn, ms) { timers.set(++nextId, { fn, ms }); return nextId; },
    clearTimeout(id) { timers.delete(id); },
  });
  const plugin = new Plugin();
  const call = (method, args = {}) => new Promise((resolve, reject) => {
    plugin.onMethodCall({ method, argument: key => args[key] },
      { success: resolve, error: reject, notImplemented: reject });
  });
  const connect = (bleName, bleMac) => call('scanAndConnect', { bleName, bleMac }).then(Object.fromEntries);
  async function expire(ms) {
    await setImmediate();
    assert.deepEqual(Array.from(timers.values(), t => t.ms), [ms]);
    const [[id, timer]] = timers;
    timers.delete(id);
    timer.fn();
    await setImmediate();
  }
  return { call, connect, expire, plugin, scanners, clients, writes, timers };
}

function checkStopped(scanner) {
  assert.equal(scanner.BLEDeviceFind, undefined);
  assert.equal(scanner.stops, 1);
}

test('已知地址直连成功，不建扫描器也不等停扫', async () => {
  const f = fixture();
  assert.deepEqual(await f.connect('Demo', ' known '), { ok: true, writeWithResponse: true, seen: 0 });
  assert.deepEqual(f.clients.map(c => c.id), ['KNOWN']);
  assert.equal(f.scanners.length, 0);
  assert.equal(f.timers.size, 0);
});

for (const type of [0x08, 0x09]) {
  test(`直连失败后独立扫描，按广播名 AD ${type} 匹配新地址，写入不带描述符`, async () => {
    const f = fixture();
    const pending = f.connect('Demo', 'fail');
    await setImmediate();
    assert.ok(f.clients[0].closed && f.clients[0].disconnected);
    const [scanner] = f.scanners;
    assert.ok(scanner.filters.length > 0);
    assert.deepEqual(scanner.filters, [{ name: 'Demo' }, { deviceId: 'FAIL' }, { serviceUuid }]);
    assert.deepEqual(scanner.options, { interval: 0, dutyMode: 1, matchMode: 2 });
    const other = { deviceId: 'other', deviceName: 'Other', data: new ArrayBuffer(0) };
    const data = Uint8Array.of(2, 1, 6, 5, type, ...Buffer.from('Demo')).buffer;
    scanner.BLEDeviceFind({ scanResult: [other, other, { deviceId: 'rotated', deviceName: 'stale', data }] });
    await f.expire(200);
    checkStopped(scanner);
    assert.deepEqual(await pending, { ok: true, writeWithResponse: true, seen: 2 });
    assert.deepEqual(f.clients.map(c => c.id), ['FAIL', 'rotated']);
    await f.call('write', { hex: 'AB' });
    assert.deepEqual([...f.writes[0].descriptors], []);
    assert.deepEqual([...new Uint8Array(f.writes[0].characteristicValue)], [0xab]);
    assert.equal(f.timers.size, 0);
  });
}

test('只有名称时直接扫描，按 deviceName 匹配', async () => {
  const f = fixture();
  const pending = f.connect('Demo');
  await setImmediate();
  assert.equal(f.clients.length, 0);
  const [scanner] = f.scanners;
  assert.deepEqual(scanner.filters, [{ name: 'Demo' }, { serviceUuid }]);
  scanner.BLEDeviceFind({ scanResult: [{ deviceId: 'found', deviceName: 'Demo' }] });
  await f.expire(200);
  assert.equal((await pending).ok, true);
  checkStopped(scanner);
});

test('两个目标字段都为空时不扫也不连', async () => {
  const f = fixture();
  assert.deepEqual(await f.connect(' ', ''), missing);
  assert.equal(f.scanners.length + f.clients.length + f.timers.size, 0);
});

test('直连超时后只扫一次，未匹配时不再按地址重连', async () => {
  const f = fixture();
  const pending = f.connect('', 'timeout');
  await f.expire(2000);
  const [scanner] = f.scanners;
  assert.deepEqual(scanner.filters, [{ deviceId: 'TIMEOUT' }, { serviceUuid }]);
  scanner.BLEDeviceFind({ scanResult: [{ deviceId: 'other' }] });
  await f.expire(5000);
  assert.deepEqual(await pending, { ...missing, seen: 1 });
  assert.equal(f.clients.length, 1);
  checkStopped(scanner);
});

for (const end of ['disconnect', 'detach', 'replace']) {
  test(`扫描中 ${end} 清除监听和定时器，迟到的结果不会重连`, async () => {
    const f = fixture();
    const pending = f.connect('Demo');
    await setImmediate();
    const [scanner] = f.scanners;
    const late = scanner.BLEDeviceFind;
    if (end === 'disconnect') await f.call('disconnect');
    if (end === 'detach') f.plugin.onDetachedFromEngine({});
    if (end === 'replace') assert.equal((await f.connect('', 'known')).ok, true);
    assert.deepEqual(await pending, missing);
    checkStopped(scanner);
    late({ scanResult: [{ deviceId: 'late', deviceName: 'Demo' }] });
    assert.equal(f.timers.size, 0);
    assert.deepEqual(f.clients.map(c => c.id), end === 'replace' ? ['KNOWN'] : []);
    assert.ok(f.clients.every(c => !c.closed));
  });
}
