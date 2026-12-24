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
  thirdPartyCookies = false,
  incognito = true,
  attach = true,
  onOpen,
  onClose,
  failClose = false,
  cookies = {},
  userAgent = 'SuperXD-Ohos/1.0',
} = {}) => {
  const events = [];
  const loads = [];
  const timers = new Map();
  let session;
  let foreground = true;
  let onResume;
  let current = target;
  const dialogs = {
    async openCustomDialog(content) {
      events.push('open');
      session = content.session;
      if (attach) session.ready();
      if (onOpen) await onOpen();
    },
    async closeCustomDialog() {
      events.push('close');
      if (onClose) await onClose();
      if (failClose) throw new Error('closed by system');
    },
  };
  const main = {
    getUIContext: () => ({ getPromptAction: () => dialogs }),
  };
  const host = {
    isForeground: () => foreground,
    getMainWindow: () => main,
    addForegroundListener(listener) { assert.equal(onResume, undefined); onResume = listener; },
    removeForegroundListener(listener) { assert.equal(listener, onResume); onResume = undefined; },
  };
  const Plugin = runInNewContext(script + '\nSuperXdMangaChallengePlugin', {
    SuperXdHostState: { getInstance: () => host },
    MethodChannel: class {
      constructor(_messenger, name) { assert.equal(name, 'superxd/manga_challenge'); }
      setMethodCallHandler() {}
    },
    webview: {
      WebCookieManager: {
        isThirdPartyCookieAllowed() { return thirdPartyCookies; },
        putAcceptThirdPartyCookieEnabled(enabled) {
          thirdPartyCookies = enabled;
          events.push(enabled ? 'accept' : 'restore');
        },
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
        loadUrl(url) {
          assert.equal(thirdPartyCookies, true);
          loads.push(url);
          current = url;
          events.push('load');
        }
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
    setTimeout(callback, delay) { timers.set(delay, callback); return delay; },
    clearTimeout(delay) { timers.delete(delay); },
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
    events, loads, open, plugin, timers, window: () => session,
    background() { foreground = false; },
    resume() { foreground = true; onResume?.(); },
    navigate(url) { current = url; },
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
    'content://catalog.example/', target + '?q=' + 'a'.repeat(8192),
  ]) await assert.rejects(bridge.open(value), /ARGUMENT/);
  await assert.rejects(bridge.open(target, []), /ARGUMENT/);
  assert.deepEqual(bridge.events, []);
  const fullUrl = target + '?path=%2Ftest%3Fq%3D1&next=https://other.example/#fragment';
  const result = bridge.open(fullUrl);
  await ready();
  const window = bridge.window();
  assert.deepEqual(bridge.loads, [fullUrl]);
  assert.equal(window.allows(target + '?page=2', true), true);
  assert.equal(window.allows('https://catalog.example/', true), true);
  assert.equal(window.allows('https://other.example/', true), false);
  for (const url of ['https://challenges.cloudflare.com/iframe', 'https://www.google.com/recaptcha/',
    'https://hcaptcha.com/', 'http://cdn.example/asset.png', 'about:blank', 'data:image/png,ok', 'blob:https://a/1']) {
    assert.equal(window.allows(url, false), true);
    assert.equal(window.allows(url, true), false);
  }
  for (const url of ['intent://catalog.example:8443', 'file:///local', 'content://local', 'javascript:void(0)']) {
    assert.equal(window.allows(url, false), false);
    assert.equal(window.allows(url, true), false);
  }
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
    'open', 'cookies', 'storage', 'accept', 'load', 'fetchCookie', 'stop', 'close', 'dispose', 'cookies', 'storage', 'restore',
  ]);
  assert.equal(bridge.timers.size, 0);
});

test('无痕模式不可用时不访问目标地址，保留原有 Cookie 策略，销毁失败不交付会话', async () => {
  const unsupported = setup({ incognito: false });
  await assert.rejects(unsupported.open(), /UNAVAILABLE/);
  assert.deepEqual(unsupported.events, ['open', 'close', 'dispose']);
  const blocked = setup({ attach: false, onOpen: async () => { throw new Error('open'); } });
  await assert.rejects(blocked.open(), /UNAVAILABLE/);
  assert.deepEqual(blocked.loads, []);
  const bridge = setup({ thirdPartyCookies: true });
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

test('验证中可切到密码管理器，手势弹窗限定授权主机，用户点完成才取会话', async () => {
  const bridge = setup({ attach: false });
  bridge.background();
  await assert.rejects(bridge.open(), /BUSY/);
  bridge.resume();
  const result = bridge.open();
  const session = bridge.window();
  bridge.background();
  session.ready();
  assert.deepEqual(bridge.loads, []);
  bridge.resume();
  bridge.background();
  session.openPopup(target, true);
  bridge.resume();
  session.openPopup('javascript:void(0)', true);
  session.openPopup('https://other.example/', true);
  session.openPopup(target + '#automatic', false);
  session.openPopup(target + '#manual', true);
  assert.deepEqual(bridge.loads, [target, target + '#manual']);
  assert.equal(bridge.events.includes('fetchCookie'), false);
  session.finish(true);
  assert.equal((await result).completed, true);
  session.openPopup(target, true);
  assert.equal(bridge.loads.length, 2);
});

test('超时与引擎解绑均撤销验证，开窗回执丢失也销毁无痕组件且不返回会话', async () => {
  for (const action of ['expire', 'detach']) {
    const bridge = setup({
      onOpen: () => new Promise(() => {}),
      cookies: { 'https://catalog.example:8443/': 'sid=never' },
    });
    const result = bridge.open();
    await ready();
    if (action === 'detach') bridge.plugin.onDetachedFromEngine();
    else bridge.timers.get(180000)();
    bridge.window().finish(true);
    assert.deepEqual(structuredClone(await result), { completed: false });
    assert.equal(bridge.events.includes('fetchCookie'), false);
    assert.deepEqual(bridge.events.slice(-6), ['stop', 'close', 'dispose', 'cookies', 'storage', 'restore']);
  }
});

test('清理超时拒交旧会话，恢复进程开关，迟到回执不影响下一次验证', async () => {
  let stalled = true;
  const gate = Promise.withResolvers();
  const bridge = setup({ onClose: () => stalled ? gate.promise : Promise.resolve() });
  const result = bridge.open();
  bridge.window().finish(true);
  await ready();
  await assert.rejects(bridge.open(), /BUSY/);
  bridge.timers.get(1500)();
  await assert.rejects(result, /UNAVAILABLE/);
  assert.deepEqual(bridge.events.slice(-4), ['dispose', 'cookies', 'storage', 'restore']);
  stalled = false;
  const retry = bridge.open();
  gate.resolve();
  await ready();
  await assert.rejects(bridge.open(), /BUSY/);
  bridge.window().finish(true);
  assert.equal((await retry).completed, true);
  assert.equal(bridge.timers.size, 0);
});

test('原生组件接线启用无痕、阻止外部跳转及文件，且不打印敏感日志', () => {
  const page = read('pages/MangaChallengeDialog.ets');
  assert.match(read('entryability/EntryAbility.ets'), /plugins\.add\(new SuperXdMangaChallengePlugin\(\)\)/);
  for (const guard of [
    'incognitoMode: true', '.fileAccess(false)', '.allowWindowOpenMethod(false)', '.mixedMode(MixedMode.Compatible)',
    '.multiWindowAccess(true)', '.onWindowNew(', 'setWebController(null!)', 'session.openPopup(event.targetUrl, event.isUserTrigger)',
    '.onLoadIntercept(', '.onOverrideUrlLoading(', '.onShowFileSelector(', '.onConsole(() => true)',
  ]) assert.ok(page.includes(guard), guard);
  assert.match(source, /fetchCookieSync\([^,]+,\s*true\)/);
  assert.doesNotMatch(page + source, /[Cc]onsole\.log|hilog\.|openLink|startAbility/);
});

test('安卓与 iOS 保留隔离、授权顶层和手动完成，切后台不销毁会话', () => {
  const native = path => readFileSync(new URL('../../' + path, import.meta.url), 'utf8');
  const android = native('android/app/src/main/kotlin/com/superxd/superxd/MangaChallengeBridge.kt');
  const ios = native('ios/Runner/MangaChallengeBridge.swift');
  for (const guard of [
    'allowFileAccess = false', 'allowContentAccess = false', 'MIXED_CONTENT_COMPATIBILITY_MODE',
    'setAcceptThirdPartyCookies(web, true)', 'setSupportMultipleWindows(true)', 'onCreateWindow(',
    'request.isForMainFrame', 'allowedMain(destination)', 'setOnClickListener', 'CLEAR_TIMEOUT',
  ]) assert.ok(android.includes(guard), guard);
  assert.doesNotMatch(android, /FLAG_SECURE|override fun onStop\(|rawQuery|rawFragment/);
  for (const guard of [
    'WKWebsiteDataStore.nonPersistent()', 'createWebViewWith', 'targetFrame?.isMainFrame ?? true',
    'allowsNavigation(action.request.url, main: true)', 'javaScriptCanOpenWindowsAutomatically = false',
    'decisionHandler(.deny)', 'completionHandler(nil)', '#selector(done)',
  ]) assert.ok(ios.includes(guard), guard);
  assert.doesNotMatch(ios, /isCaptured|willDeactivateNotification|target\.(query|fragment)/);
});
