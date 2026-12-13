import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { test } from 'node:test';
import { runInNewContext } from 'node:vm';

const path = new URL('../../ohos/entry/src/main/ets/plugins/SuperXdDiagnosticsPlugin.ets', import.meta.url);
const source = stripTypeScriptTypes(readFileSync(path, 'utf8').replace(/^import [^;]+;/gm, '').replace('export class', 'class'));

function setup() {
  const data = new Map();
  const prefs = {
    getSync: (key, fallback) => data.get(key) ?? fallback,
    putSync: (key, value) => data.set(key, value),
    flushSync() {},
  };
  const event = { APP_CRASH: 'crash', APP_FREEZE: 'freeze', APP_KILLED: 'kill', MAIN_THREAD_JANK: 'main', SCROLL_JANK: 'scroll' };
  let watcher;
  const signals = [];
  const plugin = runInNewContext(source + '\nSuperXdDiagnosticsPlugin', {
    hiAppEvent: { event, domain: {OS:'os'}, addWatcher(value) { watcher = value; } },
    preferences: {getPreferencesSync: () => prefs}, hilog: {warn() {}}, nativeErrorCode: () => -1,
    MethodChannel: class {
      setMethodCallHandler() {}
      invokeMethod(name, args) {signals.push([name, ...args.values()]);}
    },
  });
  const instance = new plugin();
  instance.onAttachedToEngine({getApplicationContext: () => ({getApplicationContext: () => prefs}), getBinaryMessenger() {}});
  const call = (method, value) => {
    let output;
    instance.onMethodCall({method, argument: () => value}, {success(result) {output = result;}, notImplemented() {}});
    return output;
  };
  function send(...names) {
    const params = { time: 88, reason: 'fixture-private', exception: {msg:'fixture-private'}, threads:'fixture-private' };
    watcher.onReceive('os', names.filter(name => watcher.appEventFilters[0].names.includes(name))
      .map(name => ({name, appEventInfos:[{params}]})));
  }
  return {call, instance, plugin, signals, data, send};
}

test('冻结映射为 ANR，原始故障字段不进入偏好、通道与旧记录重放', () => {
  const f = setup();
  f.send('freeze');
  assert.ok(f.plugin.hasAbnormalExitSince(87));
  assert.equal(f.call('exitReasons', 0)[0].get('reason'), 'ANR');
  assert.ok(!f.data.get('exit_records_v1').includes('fixture-private'));
  f.data.set('exit_records_v1', JSON.stringify([{timestamp:44, reason:'ANR', description:'fixture-private', trace:'fixture-private'}]));
  const item = f.call('exitReasons', 0)[0];
  assert.equal(item.get('trace'), '');
  assert.equal(item.get('description'), '');
});

test('主线程和滚动卡顿只在开发者开启时交付计数，不算退出，不向健康回报标记致命错误', () => {
  const f = setup();
  f.send('main', 'scroll');
  assert.equal(f.signals.length, 0);
  f.call('watchJank', true);
  f.send('main', 'scroll', 'scroll');
  assert.deepEqual(f.signals, [['jank',1,2]]);
  f.call('watchJank', false);
  f.send('main');
  f.instance.onDetachedFromEngine({});
  f.send('main');
  assert.equal(f.signals.length, 1);
  assert.equal(f.call('exitReasons', 0).length, 0);
  assert.ok(!f.plugin.hasAbnormalExitSince(0));
  assert.equal(f.data.size, 0);
});
