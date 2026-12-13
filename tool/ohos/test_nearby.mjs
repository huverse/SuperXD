import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { test } from 'node:test';
import { runInNewContext } from 'node:vm';

const file = new URL('../../ohos/entry/src/main/ets/plugins/SuperXdNearbyPlugin.ets', import.meta.url);
const source = stripTypeScriptTypes(readFileSync(file, 'utf8').replace(/^import [^;]+;/gm, '').replace('export class', 'class'));

function fixture({permission = true, advertising, scanFailure = false} = {}) {
  const events = [], responses = [], sent = [], stopped = [], servers = [], clients = [];
  const host = {
    getAbilityContext: () => ({ applicationInfo: { accessTokenId: 1 } }),
    isForeground: () => true,
    addBackgroundListener: cb => host.hide = cb,
    removeBackgroundListener: () => host.hide = null,
  };
  const access = { getState: () => 1, BluetoothState: { STATE_ON: 1 }, on() {}, off() {} };
  function listener() {
    return {
      on(key, cb) { this[key] = cb; },
      off(key) { delete this[key]; },
      close() { this.closed = true; },
    };
  }
  const ble = {
    createGattServer() {
      const server = {...listener(), addService: item => server.service = item, sendResponse: data => responses.push(data)};
      servers.push(server);
      return server;
    },
    createGattClientDevice() {
      const client = {
        ...listener(), connect() { this.BLEConnectionStateChange({ state: 2 }); }, disconnect() {},
        getServices: async () => [servers.at(-1).service], setBLEMtuSize() { this.BLEMtuChange(517); },
        writeCharacteristicValue: async (c, type) => sent.push([c.characteristicValue.byteLength, type]),
      };
      clients.push(client);
      return client;
    },
    startAdvertising: args => {
      assert.equal(args.advertisingData.includeDeviceName, false);
      assert.deepEqual([...args.advertisingData.serviceUuids], ['svc']);
      return advertising ? advertising() : Promise.resolve(42);
    },
    stopAdvertising: async id => stopped.push(id),
    createBleScanner: () => ({
      ...listener(), async startScan(filters) {
        assert.equal(filters[0].serviceUuid, 'svc');
        if (scanFailure) throw new Error();
        this.BLEDeviceFind({scanResult:[{deviceId:'other'}]});
      },
      async stopScan() { stopped.push('scanner'); },
    }),
    ScanDuty: { SCAN_MODE_BALANCED: 1 }, GattWriteType: { WRITE: 1 },
  };
  const env = {
    ble, access, SuperXdHostState: { getInstance: () => host },
    abilityAccessCtrl: {
      createAtManager: () => ({checkAccessTokenSync: () => permission ? 0 : -1, requestPermissionsFromUser: async () => ({authResults:[-1]})}),
      GrantStatus: { PERMISSION_GRANTED: 0 },
    },
    constant: {ProfileConnectionState:{STATE_CONNECTED:2, STATE_DISCONNECTED:0}},
    nativeErrorCode: () => -1, canIUse: () => true, hilog: {warn() {}}, deviceInfo: {sdkApiVersion: 23},
    MethodChannel: class {
      setMethodCallHandler() {}
      invokeMethod(method, args, reply) { events.push({method, args, reply}); }
    },
    setTimeout, clearTimeout, Uint8Array,
  };
  const Radio = runInNewContext(source + '\nSuperXdNearbyPlugin', env);
  const plugin = new Radio();
  plugin.onAttachedToEngine({getBinaryMessenger: () => null});
  function call(method, session = 1, args = {}) {
    const values = {session, service: 'svc', presence: 'marker', inbox: 'inbox', peer: 'other', ...args};
    return plugin.handle({method, argument: key => values[key]});
  }
  return {call, events, sent, servers, clients, stopped, responses, host};
}

test('权限拒绝不碰 GATT，扫描失败立即关掉广播与该次扫描', async () => {
  const denied = fixture({permission:false});
  assert.equal(await denied.call('start'), 'denied');
  assert.equal(denied.servers.length, 0);
  const failed = fixture({scanFailure:true});
  assert.equal(await failed.call('start'), 'failed');
  assert.deepEqual(failed.stopped, ['scanner', 42]);
  assert.equal(failed.servers[0].closed, true);
});

test('只读出现标记按偏移回应，收件等 Dart 处理结果，只响应一次', async () => {
  const f = fixture();
  assert.equal(await f.call('start'), 'ready');
  const server = f.servers[0];
  assert.equal(f.events[0].method, 'seen');
  const read = {deviceId:'other', serviceUuid:'SVC', characteristicUuid:'marker', offset:1, transId:7};
  server.characteristicRead(read);
  f.events.at(-1).reply.success(Uint8Array.from([10, 12, 14]));
  assert.deepEqual([...new Uint8Array(f.responses.pop().value)], [12, 14]);
  const write = {...read, characteristicUuid:'inbox', offset:0, value:new ArrayBuffer(20), needRsp:true};
  server.characteristicWrite(write);
  assert.equal(f.responses.length, 0);
  f.events.at(-1).reply.success(false);
  f.events.at(-1).reply.success(true);
  assert.equal(f.responses.length, 1);
  assert.equal(f.responses.pop().status, 14);
  server.characteristicWrite({...write, isPrepared:true});
  assert.equal(f.responses.pop().status, 7);
  server.characteristicWrite(write);
  const late = f.events.at(-1).reply;
  f.host.hide();
  late.success(true);
  assert.equal(f.responses.length, 0);
  assert.equal(server.closed, true);
  assert.deepEqual(f.stopped, ['scanner', 42]);
});

test('协商的可写长度封顶 512，发送均要求回复，退后台后不能再写', async () => {
  const f = fixture();
  await f.call('start');
  assert.equal(await f.call('connect', 1, {writing:true}), 512);
  await f.call('write', 1, {bytes: new Uint8Array(512)});
  await assert.rejects(f.call('write', 1, {bytes: new Uint8Array(513)}));
  f.host.hide();
  await assert.rejects(f.call('write', 1, {bytes: new Uint8Array(1)}));
  assert.equal(f.clients[0].closed, true);
  assert.deepEqual(f.sent, [[512, 1]]);
});

test('离开后旧广播才启动，只停止旧广播，不关闭新会话', async () => {
  let resolveOld, count = 0;
  const f = fixture({advertising: () => ++count === 1 ? new Promise(resolve => resolveOld = resolve) : Promise.resolve(12)});
  const initial = f.call('start');
  await f.call('stop');
  assert.equal(await f.call('start', 2), 'ready');
  resolveOld(11);
  assert.equal(await initial, 'failed');
  await f.call('stop', 1);
  assert.deepEqual(f.stopped, [11]);
  assert.equal(f.servers[1].closed, undefined);
  await f.call('stop', 2);
  assert.deepEqual(f.stopped, [11, 'scanner', 12]);
});
