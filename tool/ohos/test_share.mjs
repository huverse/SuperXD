import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { test } from 'node:test';
import { runInNewContext } from 'node:vm';

const file = new URL('../../ohos/entry/src/main/ets/plugins/SuperXdSharePlugin.ets', import.meta.url);
const source = stripTypeScriptTypes(readFileSync(file, 'utf8').replace(/^import [^;]+;/gm, '').replace('export class', 'class'));

function setup(knock = true) {
  const events = new Map();
  const host = { active: true, isForeground: () => host.active };
  let now = 1000;
  const plugin = runInNewContext(source + '\nSuperXdSharePlugin', {
    SuperXdHostState: { getInstance: () => host },
    Date: { now: () => now },
    canIUse: () => true, nativeErrorCode: () => -1, hilog: {warn(){},debug(){}},
    utd: {UniformDataType:{PLAIN_TEXT:'text'}}, systemShare: {SharedData:class {}},
    harmonyShare: {
      on(name, callback) {
        if (!knock && name === 'knockShare') throw new Error();
        events.set(name, callback);
      },
      off(name, callback) {
        assert.equal(events.get(name), callback);
        events.delete(name);
      },
    },
  });
  const share = new plugin();
  function invoke(method) {
    const args = {kind:'text', content:'fixture', expiresAt:2000};
    let value;
    share.onMethodCall({method,argument:key => args[key]}, {success: v => value = v});
    return value;
  }
  return {events, invoke, hide() {host.active=false; share.onBackground();},
    show() {host.active=true; share.onForeground();}, expire() {now = 2001;}};
}

test('仅隔空传送注册成功时也必须在后台和取消后注销', () => {
  const f = setup(false);
  assert.equal(f.invoke('setKnockPayload'),true);
  f.hide();
  assert.equal(f.events.size,0);
  f.show();
  assert.equal(f.events.size,1);
  f.invoke('clearKnockPayload');
  assert.equal(f.events.size,0);
});

test('系统迟到的回调、后台及过期的邀请不应发出', () => {
  const f = setup();
  f.invoke('setKnockPayload');
  let sent = 0;
  const target = {async share() {sent++;}};
  const callback = f.events.get('knockShare');
  callback(target);
  assert.equal(sent,1);
  f.hide();
  callback(target);
  f.expire();
  f.show();
  callback(target);
  assert.equal(sent,1);
  assert.equal(f.events.size,0);
});

test('刷新邀请后不能由上一轮回调送出新码', () => {
  const f = setup();
  f.invoke('setKnockPayload');
  const old = f.events.get('knockShare');
  f.invoke('setKnockPayload');
  let sent = 0;
  const target = {async share() {sent++;}};
  old(target);
  assert.equal(sent,0);
  f.events.get('gesturesShare')(target);
  assert.equal(sent,1);
});
