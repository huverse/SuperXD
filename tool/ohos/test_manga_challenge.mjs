import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { test } from 'node:test';
import { runInNewContext } from 'node:vm';

const read = path => readFileSync(new URL('../../ohos/entry/src/main/ets/' + path, import.meta.url), 'utf8');
const source = read('plugins/SuperXdMangaChallengePlugin.ets');
const script = stripTypeScriptTypes(source.replace(/^import [^;]+;/gm, '').replace(/^export /gm, ''));
const target = 'https://catalog.example:8443/start';
const ready = () => new Promise(resolve => setImmediate(resolve));

const setup = ({
  privateWindow = false,
  incognito = true,
  protect = async () => {},
  failClose = false,
  cookies = {},
  userAgent = 'SuperXD-Ohos/1.0',
} = {}) => {
  const events = [];
  let session;
  let expire;
  let background;
  let current = target;
  const dialogs = {
    async openCustomDialog(content) {
      events.push('open');
      session = content.session;
      session.ready();
    },
    async closeCustomDialog() {
      events.push('close');
      if (failClose) throw new Error('closed by system');
    },
  };
  const main = {
    getWindowProperties: () => ({ isPrivacyMode: privateWindow }),
    getUIContext: () => ({ getPromptAction: () => dialogs }),
    async setWindowPrivacyMode(enabled) {
      events.push(enabled ? 'protect' : 'restore');
      if (enabled) await protect();
    },
  };
  const host = {
    isForeground: () => true,
    getMainWindow: () => main,
    addBackgroundListener(listener) { background = listener; },
    removeBackgroundListener(listener) { assert.equal(listener, background); },
  };
  const Plugin = runInNewContext(script + '\nSuperXdMangaChallengePlugin', {
    SuperXdHostState: { getInstance: () => host },
    MethodChannel: class {
      constructor(_messenger, name) { assert.equal(name, 'superxd/manga_challenge'); }
      setMethodCallHandler() {}
    },
    webview: {
      WebCookieManager: {
        fetchCookieSync(url, privateOnly) {
          assert.equal(privateOnly, true);
          events.push('fetchCookie');
          return cookies[url] ?? '';
        },
        clearAllCookiesSync(privateOnly) { assert.equal(privateOnly, true); events.push('cookies'); },
      },
      WebStorage: {
        deleteAllData(privateOnly) { assert.equal(privateOnly, true); events.push('storage'); },
      },
      WebviewController: class {
        isIncognitoMode() { return incognito; }
        loadUrl(url) { assert.equal(url, target); events.push('load'); }
        getUrl() { return current; }
        getUserAgent() { return userAgent; }
        stop() { events.push('stop'); }
      },
    },
    mangaChallengeDialog: {},
    wrapBuilder: builder => builder,
    ComponentContent: class {
      constructor(_ui, _builder, window) { this.session = window; }
      dispose() { events.push('dispose'); }
    },
    setTimeout(callback, delay) { assert.equal(delay, 180000); expire = callback; return 1; },
    clearTimeout() { expire = undefined; },
  });
  const plugin = new Plugin();
  plugin.onAttachedToEngine({ getBinaryMessenger() {} });
  const open = (targetUrl = target, allowedHosts = ['catalog.example']) => new Promise((resolve, reject) => {
    const argumentsMap = { targetUrl, allowedHosts };
    const result = {
      success: resolve,
      error(code, message, details) {
        assert.equal(details, null);
        assert.doesNotMatch(message, /example|targetUrl/);
        reject(new Error(code));
      },
    };
    plugin.onMethodCall({ method: 'open', argument: key => argumentsMap[key] }, result);
  });
  return {
    events, open, plugin, window: () => session,
    expire: () => expire(), background: () => background(), navigate(url) { current = url; },
  };
};

test('仅允许前台 HTTPS 已授权主机与端口，完成时只读无痕白名单会话并立即清理', async () => {
  const bridge = setup({
    cookies: {
      'https://catalog.example:8443/': 'sid=ok; clearance=abc',
      'https://evil.example/': 'leak=no',
    },
    userAgent: 'SuperXD-ArkWeb/1.0',
  });
  for (const value of [
    'http://catalog.example/', 'file:///tmp', 'intent://catalog.example', 'javascript:void(0)',
    'https://catalog.example@other.example/', 'https://catalog.example.attacker.example/',
    'https://catalog.example:65536/', 'https://catalog.example:443@other.example/',
    'https://catalog.example./', 'https://catalog.example\\@other.example/',
    'https://%63atalog.example/', 'https://catalog.example\n.other.example/',
    target + '?token=sample', target + '#fragment',
  ]) await assert.rejects(bridge.open(value), /ARGUMENT/);
  await assert.rejects(bridge.open(target, []), /ARGUMENT/);
  assert.deepEqual(bridge.events, []);
  const result = bridge.open();
  await ready();
  const window = bridge.window();
  assert.equal(window.allows(target + '?page=2', true), true);
  assert.equal(window.allows('https://catalog.example/', true), true);
  assert.equal(window.allows('https://other.example/', true), false);
  assert.equal(window.allows('intent://catalog.example:8443', false), false);
  assert.equal(window.allows('file:///local', false), false);
  await assert.rejects(bridge.open(), /BUSY/);
  window.finish(true);
  window.finish(false);
  assert.deepEqual(structuredClone(await result), {
    completed: true,
    cookies: { 'catalog.example': 'sid=ok; clearance=abc' },
    userAgent: 'SuperXD-ArkWeb/1.0',
  });
  assert.equal(window.allows(target, true), false);
  assert.deepEqual(bridge.events, [
    'protect', 'open', 'cookies', 'storage', 'load', 'fetchCookie', 'stop', 'close', 'dispose', 'cookies', 'storage', 'restore',
  ]);
});

test('无痕模式或隐私保护不可用时不访问目标地址，已有隐私窗保留', async () => {
  const unsupported = setup({ incognito: false });
  await assert.rejects(unsupported.open(), /UNAVAILABLE/);
  assert.deepEqual(unsupported.events, ['protect', 'open', 'close', 'dispose', 'restore']);
  const blocked = setup({ protect: async () => { throw new Error('privacy'); } });
  await assert.rejects(blocked.open(), /UNAVAILABLE/);
  assert.equal(blocked.events.includes('open'), false);
  const bridge = setup({ privateWindow: true });
  const result = bridge.open();
  await ready();
  bridge.navigate('https://other.example/');
  bridge.window().finish(true);
  assert.deepEqual(structuredClone(await result), { completed: false });
  assert.equal(bridge.events.includes('restore'), false);
  const closedBySystem = setup({ failClose: true });
  const failure = closedBySystem.open();
  await ready();
  closedBySystem.window().finish(true);
  await assert.rejects(failure, /UNAVAILABLE/);
  assert.deepEqual(closedBySystem.events.slice(-4), ['dispose', 'cookies', 'storage', 'restore']);
});

test('超时、切后台与引擎解绑均撤销验证并销毁无痕组件且不返回会话', async () => {
  for (const action of ['expire', 'background', 'detach']) {
    const bridge = setup({ cookies: { 'https://catalog.example:8443/': 'sid=never' } });
    const result = bridge.open();
    await ready();
    if (action === 'detach') bridge.plugin.onDetachedFromEngine();
    else bridge[action]();
    bridge.window().finish(true);
    assert.deepEqual(structuredClone(await result), { completed: false });
    assert.equal(bridge.events.includes('fetchCookie'), false);
    assert.deepEqual(bridge.events.slice(-6), ['stop', 'close', 'dispose', 'cookies', 'storage', 'restore']);
  }
  const gate = Promise.withResolvers();
  const bridge = setup({ protect: () => gate.promise });
  const result = bridge.open();
  bridge.background();
  gate.resolve();
  assert.deepEqual(structuredClone(await result), { completed: false });
  assert.deepEqual(bridge.events, ['protect', 'restore']);
});

test('原生组件接线启用无痕、阻止外部跳转及文件，且不打印敏感日志', () => {
  const page = read('pages/MangaChallengeDialog.ets');
  assert.match(read('entryability/EntryAbility.ets'), /plugins\.add\(new SuperXdMangaChallengePlugin\(\)\)/);
  for (const guard of [
    'incognitoMode: true', '.fileAccess(false)', '.allowWindowOpenMethod(false)', '.mixedMode(MixedMode.None)',
    '.onLoadIntercept(', '.onOverrideUrlLoading(', '.onShowFileSelector(', '.onConsole(() => true)',
  ]) assert.ok(page.includes(guard), guard);
  assert.match(source, /fetchCookieSync\([^,]+,\s*true\)/);
  assert.doesNotMatch(page + source, /[Cc]onsole\.log|hilog\.|openLink|startAbility/);
});
