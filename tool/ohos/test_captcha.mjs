// 用实际 ArkTS 插件与内存 SDK 模拟事件顺序，不连接真实验证服务，不使用真实账号。
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { test } from 'node:test';
import { runInNewContext } from 'node:vm';

const file = new URL('../../ohos/entry/src/main/ets/plugins/SuperXdCaptchaPlugin.ets', import.meta.url);
const source = stripTypeScriptTypes(readFileSync(file, 'utf8').replace(/^import [^;]+;/gm, '').replace('export class', 'class'));
const CloseType = { USER_CLOSE: 0, VERIFY_SUCCESS_CLOSE: 1, TIP_CLOSE: 2, VALIDATE_QUICK_CLOSE: 3 };
const Theme = { LIGHT: 0, DARK: 1 };

function setup() {
  const timers = new Map(), configs = [], hostListeners = new Set(), ui = {};
  let sequence = 0;
  const host = {
    foreground: true, isForeground: () => host.foreground,
    getMainWindow: () => ({ getUIContext: () => ui }),
    addBackgroundListener: fn => hostListeners.add(fn),
    removeBackgroundListener: fn => hostListeners.delete(fn),
    hide() { host.foreground = false; for (const fn of hostListeners) fn(); },
  };
  class CaptchaConfiguration {
    setCaptchaId(id) { this.id = id; return this; }
    setMobileTimeout(ms) { this.timeout = ms; return this; }
    setCanUpload(enabled) { this.canUpload = enabled; return this; }
    setIsDebug(enabled) { this.debug = enabled; return this; }
    setTheme(theme) { this.theme = theme; return this; }
    setProtocol(value) { this.protocol = value; return this; }
    setListener(listener) { this.listener = listener; return this; }
  }
  const sdk = {
    shown: 0, closed: 0,
    init(context, config) { assert.equal(context, ui); configs.push(config); },
    showCaptcha() { this.shown++; },
    closeCaptcha() {
      this.closed++;
      // 收起窗口也可能同步触发 SDK 的关闭回调。
      configs.at(-1)?.listener.onClose(CloseType.USER_CLOSE);
    },
  };
  const Plugin = runInNewContext(source + '\nSuperXdCaptchaPlugin', {
    Captcha: { getInstance: () => sdk }, CaptchaConfiguration, CloseType, Theme,
    SuperXdHostState: { getInstance: () => host },
    MethodChannel: class {
      constructor(_, name) { assert.equal(name, 'superxd/pangguai_captcha'); }
      setMethodCallHandler(handler) { this.handler = handler; }
    },
    setTimeout(fn, ms) { timers.set(++sequence, { fn, ms }); return sequence; },
    clearTimeout(id) { timers.delete(id); },
  });
  const plugin = new Plugin();
  plugin.onAttachedToEngine({ getBinaryMessenger() {} });
  function call(id = 'fixture', dark = false, method = 'verify') {
    const results = [];
    plugin.onMethodCall({ method, argument: key => ({ captchaId: id, dark })[key] }, {
      success: token => results.push(token), error: (code, msg, extra) => results.push({code, msg, extra}),
      notImplemented: () => results.push('unimplemented'),
    });
    return results;
  }
  return { call, sdk, configs, host, plugin, timers, hostListeners };
}

test('易盾仅验证时初始化，主题、超时与上报开关正确，失败验证不当成成功', () => {
  const f = setup();
  assert.deepEqual(f.call('fixture', false, 'other'), ['unimplemented']);
  assert.equal(f.call('')[0].code, 'ARGUMENT');
  assert.equal(f.sdk.shown, 0);
  const result = f.call('fixture', true);
  const c = f.configs[0];
  assert.equal(c.id, 'fixture');
  assert.equal(c.theme, Theme.DARK);
  assert.equal(c.canUpload, false);
  assert.equal(c.debug, false);
  assert.equal(c.protocol, 'https');
  assert.equal(c.timeout, 15000);
  const loadTimeout = [...f.timers.values()][0];
  c.listener.onCaptchaShow();
  loadTimeout.fn();
  c.listener.onValidate('false', 'ignore', '', '', '');
  c.listener.onValidate('true', '', '', '', '');
  assert.deepEqual(result, []);
  c.listener.onValidate('true', 'fixture-value', '', '', '');
  c.listener.onClose(CloseType.VERIFY_SUCCESS_CLOSE);
  c.listener.onError(501, 'private');
  assert.deepEqual(result, ['fixture-value']);
  assert.equal(f.timers.size, 0);
});

test('重复点按取消上次，旧验证、展示、关闭和计时回调不能影响新的请求', () => {
  const f = setup();
  const old = f.call(), stale = f.configs[0].listener, oldTimer = [...f.timers.values()][0];
  const next = f.call();
  assert.deepEqual(old, [null]);
  assert.equal(f.sdk.closed, 1);
  stale.onValidate('true', 'old');
  stale.onError(501, 'private');
  stale.onClose(CloseType.USER_CLOSE);
  stale.onCaptchaShow();
  oldTimer.fn();
  assert.deepEqual(next, []);
  assert.equal(f.configs[1].theme, Theme.LIGHT);
  f.configs[1].listener.onClose(CloseType.USER_CLOSE);
  assert.deepEqual(next, [null]);
  assert.equal(f.timers.size, 0);
});

test('SDK 只回数值错误码，初始化与展示阶段超时均释放窗口', () => {
  const f = setup();
  const failed = f.call();
  f.configs[0].listener.onError(432, 'private');
  assert.equal(failed[0].code, 'CAPTCHA_432');
  assert.doesNotMatch(JSON.stringify(failed), /private/);
  for (const shown of [false, true]) {
    const result = f.call();
    const listener = f.configs.at(-1).listener;
    if (shown) listener.onCaptchaShow();
    assert.equal(f.timers.size, 1);
    const timer = [...f.timers.values()][0];
    assert.equal(timer.ms, shown ? 120000 : 15000);
    timer.fn();
    listener.onValidate('true', 'late');
    assert.equal(result[0].code, 'CAPTCHA_TIMEOUT');
    assert.equal(result.length, 1);
    assert.equal(f.timers.size, 0);
  }
  f.sdk.showCaptcha = () => { throw new Error('private'); };
  const exception = f.call();
  assert.equal(exception[0].code, 'CAPTCHA_INIT');
  assert.doesNotMatch(JSON.stringify(exception), /private/);
  assert.equal(f.timers.size, 0);
});

test('退后台和解绑都收起验证窗口，回到前台需重新请求', () => {
  const f = setup();
  const first = f.call();
  f.host.hide();
  assert.deepEqual(first, [null]);
  assert.equal(f.sdk.closed, 1);
  assert.equal(f.call()[0].code, 'NO_CONTEXT');
  assert.equal(f.sdk.shown, 1);
  f.host.foreground = true;
  const second = f.call();
  f.plugin.onDetachedFromEngine({});
  assert.equal(f.hostListeners.size, 0);
  assert.equal(f.timers.size, 0);
  assert.deepEqual(second, [null]);
  f.configs[1].listener.onValidate('true', 'late');
  assert.deepEqual(second, [null]);
  assert.equal(f.sdk.closed, 2);
});

test('成功自动关闭等待验证值，其他关闭只报取消，缺失窗口不拉起 SDK', () => {
  const f = setup();
  const first = f.call();
  const listener = f.configs[0].listener;
  listener.onClose(CloseType.VERIFY_SUCCESS_CLOSE);
  assert.deepEqual(first, []);
  listener.onValidate('true', 'fixture-value');
  assert.deepEqual(first, ['fixture-value']);
  for (const reason of [CloseType.TIP_CLOSE, CloseType.VALIDATE_QUICK_CLOSE]) {
    const result = f.call();
    f.configs.at(-1).listener.onClose(reason);
    assert.deepEqual(result, [null]);
  }
  f.host.getMainWindow = () => null;
  assert.equal(f.call()[0].code, 'NO_CONTEXT');
  assert.equal(f.sdk.shown, 3);
});
