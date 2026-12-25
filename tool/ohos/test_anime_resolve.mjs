import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { test } from 'node:test';
import { runInNewContext } from 'node:vm';

const read = path => readFileSync(new URL('../../ohos/entry/src/main/ets/' + path, import.meta.url), 'utf8');
const source = read('plugins/SuperXdAnimeResolvePlugin.ets');
const script = stripTypeScriptTypes(source.replace(/^import [^;]+;/gm, '').replace(/^export /gm, ''));
const domain = readFileSync(new URL('../../lib/domain/anime_media_resolve.dart', import.meta.url), 'utf8');
const observerScript = /const animeMediaObserverScript = r'''\n?([\s\S]*?)'''\s*;/.exec(domain)[1];
const sessionId = 'a'.repeat(32);
const nextSessionId = 'b'.repeat(32);
const episodePageUrl = 'https://series.example/play?id=sample';
const candidate = {
  url: 'https://media.example/episode.m3u8?key=sample', format: 'hls', httpMethod: 'GET', discoveredBy: 'fetch',
};
const request = {
  sessionId, episodePageUrl, observerScript, timeoutMs: 15000, useLegacyIframeParser: false,
  allowedHosts: ['series.example', 'media.example'],
};
const ready = () => new Promise(resolve => setImmediate(resolve));
const post = (session, overrides = {}) => session.proxy.postMessage(JSON.stringify({ sessionId, ...candidate, ...overrides }));
const empty = (status, id = sessionId) => ({ sessionId: id, status, candidates: [] });
const releaseEvents = ['stop', 'unregister', 'remove', 'dispose', 'cookies', 'storage'];

const setup = ({
  incognito = true, foreground = true, attach = true, onLoad = () => {}, close = async () => {},
  onBlank = session => session.blank(), lookup = async () => [{ address: '8.8.8.8' }],
  cookie = () => '', launch = '', now = () => 1000,
} = {}) => {
  const events = [];
  const timers = new Map();
  const listeners = new Set();
  const replies = [];
  const links = [];
  const lookupCookies = [];
  const headersSet = [];
  let sequence = 0;
  let session;
  let callbacks;
  let handler;
  let inbox;
  let listener;
  let mangaResult;
  let origin = episodePageUrl;
  let thirdParty = false;
  const want = uri => ({ action: 'ohos.want.action.viewData', uri });
  const dialogs = {
    async openCustomDialog(content, options) {
      events.push('open');
      session = content.session;
      callbacks = options;
      if (attach) session.ready();
    },
    async closeCustomDialog() {
      events.push('close');
      await close();
      callbacks.onDidDisappear();
    },
  };
  const overlay = {
    addComponentContent(content) {
      events.push('add');
      session = content.session;
      if (attach) session.ready();
    },
    removeComponentContent(content) {
      assert.equal(session, content.session);
      events.push('remove');
    },
  };
  const main = {
    getUIContext: () => ({ getPromptAction: () => dialogs, getOverlayManager: () => overlay }),
  };
  const host = {
    isForeground: () => foreground,
    getMainWindow: () => main,
    addBackgroundListener: listener => listeners.add(listener),
    removeBackgroundListener: listener => listeners.delete(listener),
    background() {
      foreground = false;
      for (const listener of listeners) listener();
    },
  };
  const plugins = '\n({ Plugin: SuperXdAnimeResolvePlugin, Guard: GuardedMangaChallengePlugin })';
  const { Plugin, Guard } = runInNewContext(script + plugins, {
    SuperXdHostState: { getInstance: () => host },
    SuperXdMangaChallengePlugin: class {
      onMethodCall(_call, result) { mangaResult = result; }
    },
    Date: { now },
    systemDateTime: { getUptime: now, TimeType: { STARTUP: 0 } },
    connection: { getAddressesByName: lookup },
    MethodChannel: class {
      constructor(_messenger, name) { this.name = name; }
      setMethodCallHandler(value) {
        if (this.name === 'superxd/anime_links') inbox = value;
        else {
          assert.equal(this.name, 'superxd/anime_resolve');
          handler = value;
        }
      }
      invokeMethod(method, value) {
        assert.equal(this.name, 'superxd/anime_links');
        assert.equal(method, 'callback');
        links.push(value);
      }
    },
    util: {
      TextEncoder: class { encodeInto(text) { return new TextEncoder().encode(text); } },
    },
    webview: {
      WebCookieManager: {
        clearAllCookiesSync(privateOnly) { assert.equal(privateOnly, true); events.push('cookies'); },
        isThirdPartyCookieAllowed() { return thirdParty; },
        putAcceptThirdPartyCookieEnabled(value) { thirdParty = value; },
        configCookieSync(...parameters) { headersSet.push(parameters); },
        fetchCookieSync(url, privateOnly) {
          assert.equal(privateOnly, true);
          lookupCookies.push(url);
          return cookie(url);
        },
      },
      WebStorage: {
        deleteAllData(privateOnly) { assert.equal(privateOnly, true); events.push('storage'); },
      },
      WebviewController: class {
        isIncognitoMode() { events.push('incognito'); return incognito; }
        getLastJavascriptProxyCallingFrameUrl() { return origin; }
        setCustomUserAgent(value) { events.push(['agent', value]); }
        getUserAgent() { return 'ArkWeb'; }
        enableSafeBrowsing(enabled) { assert.equal(enabled, false); }
        setAudioMuted(muted) { assert.equal(muted, true); }
        loadUrl(url, headers) {
          if (url === 'about:blank') {
            events.push('blank');
            onBlank(session);
            return;
          }
          events.push('load');
          assert.equal(thirdParty, true);
          onLoad(session, headers, url);
        }
        clearHistory() { events.push('clearHistory'); }
        deleteJavaScriptRegister(name) {
          assert.equal(name, 'SuperXdAnime');
          events.push('unregister');
        }
        stop() { events.push('stop'); }
      },
    },
    animeResolveDialog: {},
    wrapBuilder: builder => builder,
    ComponentContent: class {
      constructor(_ui, _builder, window) { this.session = window; }
      dispose() { events.push('dispose'); }
    },
    setTimeout(callback, delay) { timers.set(++sequence, { callback, delay }); return sequence; },
    clearTimeout(id) { timers.delete(id); },
  });
  const plugin = new Plugin();
  const guard = new Guard();
  plugin.onAttachedToEngine({ getBinaryMessenger() {} });
  plugin.onAttachedToAbility({
    getAbility: () => ({ launchWant: want(launch) }),
    addOnNewWantListener(value) { listener = value; },
    removeOnNewWantListener(value) { assert.equal(value, listener); listener = null; },
  });
  const call = (method, parameters, receiver = handler) => new Promise((resolve, reject) => {
    receiver.onMethodCall({ method, argument: key => parameters[key] }, {
      success(value) {
        replies.push(method);
        resolve(structuredClone(value));
      },
      error(code, message, details) {
        assert.doesNotMatch(message, /example|sample/);
        assert.equal(details, null);
        reject(new Error(code));
      },
      notImplemented: () => reject(new Error('notImplemented')),
    });
  });
  return {
    events, timers, listeners, replies, plugin, host, call, lookupCookies, headersSet, links,
    thirdParty: () => thirdParty,
    deliver(uri) { listener?.onNewWant(want(uri), {}); },
    takePending: () => call('takePending', {}, inbox),
    resolve: overrides => call('resolve', { ...request, ...overrides }),
    verify: overrides => call('verifySource', { sessionId, url: episodePageUrl, timeoutMs: 300000, ...overrides }),
    cancel: (id = sessionId) => call('cancel', { sessionId: id }),
    manga: () => call('open', {}, guard),
    finishManga: () => mangaResult.success({ completed: false }),
    failManga: () => mangaResult.error('UNAVAILABLE', '无法确认验证窗口已关闭', null),
    setOrigin(url) { origin = url; },
    window: () => session,
    dismiss: () => callbacks.onWillDismiss(),
    disappear: () => callbacks.onDidDisappear(),
  };
};

const invalidUrls = [
  'file:///video.mp4', 'javascript:void(0)', 'blob:https://media.example/id', 'intent://media.example/play',
  'content://video', 'http://127.1/', 'https://media.example:0/', 'https://media.example:65536/',
  'https://series.example@media.example/', 'https://series.example\\@media.example/', 'https://%73eries.example/',
  'https://series.example./', 'https://series.example\n.other.example/', 'http://[::ffff:7f00:1]',
  'https://[64:ff9b::a00:1]', 'https://[::ffff:10.0.0.1]', 'https://[1.1.1.1]/',
  'https://198.18.0.1', 'https://[fc00:1234::1]', 'https://[fd00::1]',
  'http://127.0.0.1', 'https://0x7f.0x0.0x0.0x1/', 'https://192.168.0.1/x', 'https://[fd00::1]/',
  'http://[::1]', 'http://10.0.0.1', 'http://localhost', 'http://169.254.169.254', 'http://172.16.0.7:8080',
];

test('前台入口核对番源，拦截私网字面量、DNS 非公网答案和危险协议', async () => {
  const bridge = setup();
  for (const url of invalidUrls) {
    assert.deepEqual(await bridge.resolve({ episodePageUrl: url }), empty('blocked'));
    assert.deepEqual(await bridge.resolve({ referer: url }), empty('blocked'));
    assert.deepEqual(await bridge.verify({ url }), empty('blocked'));
  }
  for (const host of ['127.0.0.1', '10.0.0.1', '0x7f.1', 'nas.local', 'intranet', 'local.internal']) {
    assert.deepEqual(await bridge.resolve({ allowedHosts: [host], episodePageUrl: 'https://' + host }), empty('blocked'));
  }
  assert.deepEqual(await bridge.resolve({ episodePageUrl: 'https://unlisted.example/' }), empty('blocked'));
  assert.deepEqual(bridge.events, []);
  const background = setup({ foreground: false });
  assert.deepEqual(await background.resolve(), empty('blocked'));
  assert.deepEqual(background.events, []);
  const dns = setup({ lookup: async () => [{ address: '1.1.1.1' }, { address: '192.168.1.2' }] });
  assert.deepEqual(await dns.verify(), empty('blocked'));
  assert.deepEqual(await dns.resolve(), empty('blocked'));
  assert.deepEqual(dns.events, []);
});

test('DNS 结果兼容代理 fake-ip 和公网 NAT64，合成内网仍然拦截', async () => {
  const bridge = setup({
    lookup: async () => [
      { address: '198.19.0.10' }, { address: 'fc00:1234::1' }, { address: '64:ff9b::808:808' },
      { address: '::ffff:8.8.8.8' },
    ],
  });
  const result = bridge.resolve();
  await ready();
  assert.ok(bridge.window().allows('https://[64:ff9b::808:808]/'));
  assert.ok(bridge.window().allows('https://[::ffff:8.8.8.8]/'));
  post(bridge.window());
  assert.equal((await result).status, 'found');
  for (const address of ['64:ff9b::c0a8:1', '::ffff:172.18.1.1', 'fd00::1', 'fe80::1']) {
    const blocked = setup({ lookup: async () => [{ address }] });
    assert.deepEqual(await blocked.resolve(), empty('blocked'));
  }
});

test('拒绝缺失模板、异常参数与请求头注入，通道没有任意脚本入口', async () => {
  const bridge = setup();
  await assert.rejects(bridge.call('evaluateJavaScript', {}), /notImplemented/);
  for (const overrides of [
    { observerScript: 'void(0)' }, { observerScript: '' }, { allowedHosts: [] }, { cookie: 'test\nOrigin: injected' },
    { timeoutMs: 0 }, { timeoutMs: 60001 }, { userAgent: 'test\r\nCookie: sample' }, { userAgent: 'a'.repeat(513) },
  ]) assert.deepEqual(await bridge.resolve(overrides), empty('blocked'));
  assert.equal((await bridge.resolve({ sessionId: sessionId + '"' })).status, 'blocked');
  assert.deepEqual(bridge.events, []);
});

test('后台观察无弹窗，加载同步回报只完成一次并复位空白页', async () => {
  for (const legacy of [true, false]) {
    const bridge = setup({ onLoad: session => {
      assert.equal(session.proxy.sessionId(), sessionId);
      post(session);
      post(session, { url: 'https://media.example/second.m3u8' });
    } });
    const result = await bridge.resolve({ useLegacyIframeParser: legacy });
    assert.equal(bridge.window().script, observerScript.replace("'__ANIME_SESSION__'", 'window.SuperXdAnime.sessionId()')
      .replace('__ANIME_LEGACY__', String(legacy)).replace('__ANIME_HTTP__', 'true'));
    assert.equal(result.status, 'found');
    assert.equal(result.sessionId, sessionId);
    assert.deepEqual(result.candidates.map(item => item.url), [candidate.url]);
    assert.deepEqual(bridge.replies, ['resolve']);
    assert.equal(bridge.timers.size, 0);
    assert.equal(bridge.thirdParty(), false);
    assert.deepEqual(bridge.events, ['add', 'incognito', 'cookies', 'storage', 'load', 'stop', 'blank', 'clearHistory']);
  }
});

test('无痕核验不通过时不开页，不清默认分区并销毁组件', async () => {
  const bridge = setup({ incognito: false });
  assert.deepEqual(await bridge.resolve(), empty('unsupported'));
  assert.deepEqual(bridge.events, ['add', 'incognito', 'remove', 'dispose']);
  assert.equal(bridge.timers.size, 0);
});

test('按目标注入与读取 Cookie，回放只用真实框架和宿主请求头', async () => {
  let headers;
  const bridge = setup({
    onLoad: (_session, values) => { headers = structuredClone(values); },
    cookie: url => url === candidate.url ? 'cdn=synthetic' : 'source=synthetic',
  });
  const referer = 'https://series.example/index';
  const result = bridge.resolve({ userAgent: 'SampleAgent', referer, cookie: 'sample=1; other=2' });
  await ready();
  assert.ok(bridge.events.some(event => event[0] === 'agent' && event[1] === 'SampleAgent'));
  assert.deepEqual(headers, [{ headerKey: 'Referer', headerValue: referer }]);
  assert.deepEqual(bridge.headersSet, ['sample=1', 'other=2'].map(value =>
    [episodePageUrl, value + '; Path=/; Secure; HttpOnly', true, true]));
  bridge.setOrigin('https://player.example:8443/page?code=sample');
  post(bridge.window(), { cookie: 'secret', userAgent: 'secret', referer: 'secret', diagnosticCode: 'secret' });
  const outcome = await result;
  assert.equal(outcome.status, 'found');
  assert.doesNotMatch(JSON.stringify(outcome), /secret/);
  assert.deepEqual(outcome.candidates, [{
    ...candidate, userAgent: 'SampleAgent', origin: 'https://player.example:8443',
    referer: 'https://player.example:8443/page?code=sample', cookie: 'cdn=synthetic',
  }]);
  assert.deepEqual(bridge.lookupCookies, [candidate.url]);
});

test('任意公网框架可回报，损坏消息、私网地址或过期会话不提前结束解析', async () => {
  const bridge = setup();
  const result = bridge.resolve();
  await ready();
  const session = bridge.window();
  for (const url of [episodePageUrl, candidate.url, 'http://js.example:8080/app.js', 'https://other.example/a.css',
    'https://[2606:4700:4700::1111]/', 'https://1.1.1.1:8443/']) assert.equal(session.allows(url), true, url);
  for (const url of ['about:srcdoc', 'blob:https://media.example/id', 'data:text/plain,example']) {
    assert.equal(session.allows(url, true), false);
    assert.equal(session.intercept(url, 'GET', [], false), false);
  }
  session.proxy.postMessage('{');
  session.proxy.postMessage('null');
  post(session, { sessionId: nextSessionId });
  post(session, { discoveredBy: 'intercept' });
  bridge.setOrigin('https://localhost/frame');
  post(session);
  bridge.setOrigin('https://player.example/frame');
  for (const url of invalidUrls) {
    assert.equal(session.allows(url), false);
    post(session, { url });
  }
  post(session, { url: 'https://unlisted.example/file.mp4', format: 'mp4', discoveredBy: 'iframe' });
  const outcome = await result;
  assert.equal(outcome.status, 'found');
  assert.deepEqual(outcome.candidates.map(item => item.discoveredBy), ['iframe']);
  assert.equal(session.allows(episodePageUrl), false);
});

test('原生拦截公开媒体路径、Range 和 Content-Type，POST 留给正文观察', async () => {
  for (const [path, format, hint, value] of [
    ['file.m3u8', 'hls'], ['file.mp4', 'mp4'], ['stream', 'other', 'Range', 'bytes=0-'],
    ['master', 'hls', 'Content-Type', 'application/vnd.apple.mpegurl;charset=utf-8'],
    ['master', 'hls', 'Content-type', 'application/x-mpegurl'], ['video', 'other', 'content-type', 'video/webm'],
  ]) {
    const bridge = setup();
    const result = bridge.resolve();
    await ready();
    const session = bridge.window();
    assert.equal(session.intercept(candidate.url, 'POST', []), false);
    assert.equal(session.intercept('https://media.example/image?param=.mp4', 'GET', []), false);
    assert.equal(session.intercept('https://js.example/devtools-detector.js', 'GET', []), true);
    assert.equal(session.intercept('https://js.example/live.js', 'GET', []), false);
    const url = 'http://cdn.example:8080/' + path + '?key=sample';
    const headers = [
      { headerKey: 'referer', headerValue: 'https://frame.example/watch' },
      { headerKey: 'Origin', headerValue: 'https://frame.example' },
      { headerKey: 'User-Agent', headerValue: 'NativeAgent' },
    ];
    if (hint) headers.push({ headerKey: hint, headerValue: value });
    assert.equal(session.intercept(url, 'GET', headers), true);
    const outcome = await result;
    assert.equal(outcome.status, 'found');
    assert.deepEqual(outcome.candidates, [{
      url, format, httpMethod: 'GET', discoveredBy: 'intercept', referer: 'https://frame.example/watch',
      origin: 'https://frame.example', userAgent: 'NativeAgent',
    }]);
  }
});

test('显式关闭明文媒体仍可发现 HTTPS 无后缀视频', async () => {
  const bridge = setup();
  const result = bridge.resolve({ allowHttpMedia: false });
  await ready();
  const session = bridge.window();
  assert.equal(session.intercept('http://media.example/file.mp4', 'GET', []), true);
  post(session, { url: 'http://media.example/playlist' });
  const url = 'https://media.example:8443/video';
  post(session, { url, format: 'other' });
  assert.equal((await result).candidates[0].url, url);
});

test('非 GET 清单必须有 HLS 正文，按 UTF-8 字节限制 2 MiB', async () => {
  const bridge = setup();
  const result = bridge.resolve();
  await ready();
  const session = bridge.window();
  const message = { httpMethod: 'POST', discoveredBy: 'xhr', url: 'https://media.example/playlist' };
  post(session, message);
  post(session, { ...message, manifestBody: 'empty' });
  post(session, { ...message, manifestBody: '#EXTM3U\n' + '雪'.repeat(700000) });
  const manifestBody = '#EXTM3U\n#EXTINF:4,\nsegment.ts';
  post(session, { ...message, manifestBody });
  const outcome = await result;
  assert.equal(outcome.status, 'found');
  assert.equal(outcome.candidates[0].httpMethod, 'POST');
  assert.equal(outcome.candidates[0].manifestBody, manifestBody);
});

test('单飞拒绝重入，只允许匹配的取消，旧代理和定时器不能污染新集', async () => {
  const bridge = setup();
  const first = bridge.resolve();
  await ready();
  const stale = bridge.window();
  const timer = [...bridge.timers.values()][0];
  assert.deepEqual(await bridge.resolve({ sessionId: nextSessionId }), empty('blocked', nextSessionId));
  await bridge.cancel(nextSessionId);
  assert.equal(bridge.events.includes('stop'), false);
  await bridge.cancel();
  assert.deepEqual(await first, empty('cancelled'));
  const second = bridge.resolve({ sessionId: nextSessionId });
  await ready();
  timer.callback();
  stale.cancel();
  post(stale);
  post(bridge.window());
  post(bridge.window(), { sessionId: nextSessionId, url: 'https://media.example/new.m3u8' });
  const outcome = await second;
  assert.equal(outcome.sessionId, nextSessionId);
  assert.equal(outcome.status, 'found');
  assert.equal(outcome.candidates[0].url, 'https://media.example/new.m3u8');
  assert.equal(bridge.timers.size, 0);
});

test('创建和观察阶段共用一次总预算，超时后迟到挂载不能再加载', async () => {
  for (const attach of [true, false]) {
    const bridge = setup({ attach });
    const result = bridge.resolve({ timeoutMs: 137 });
    await ready();
    const [timer] = bridge.timers.values();
    assert.equal(timer.delay, 137);
    timer.callback();
    assert.deepEqual(await result, empty('timedOut'));
    bridge.window().ready();
    assert.equal(bridge.events.includes('load'), attach);
    assert.equal(bridge.events.includes('unregister'), attach);
    assert.equal(bridge.events.includes('dispose'), true);
    assert.equal(bridge.timers.size, 0);
  }
});

test('连续换集复用空白页，原文档消息不影响新集，切换番源清理数据', async () => {
  const bridge = setup();
  const source = { sourceId: 'A', cookie: 'sample=initial' };
  const first = bridge.resolve(source);
  await ready();
  const browser = bridge.window();
  post(browser);
  assert.equal((await first).status, 'found');
  const second = bridge.resolve({ ...source, sessionId: nextSessionId, episodePageUrl: 'https://series.example/2' });
  await ready();
  assert.equal(browser, bridge.window());
  assert.equal(browser.proxy.sessionId(), nextSessionId);
  post(browser);
  post(browser, { sessionId: nextSessionId, url: 'https://cdn.example/new.m3u8' });
  assert.equal((await second).candidates[0].url, 'https://cdn.example/new.m3u8');
  assert.equal(bridge.events.filter(event => event === 'add').length, 1);
  assert.equal(bridge.events.filter(event => event === 'cookies').length, 1);
  assert.equal(bridge.headersSet.length, 1);
  const third = bridge.resolve({ sourceId: 'B' });
  await ready();
  assert.notEqual(browser, bridge.window());
  assert.ok(bridge.events.indexOf('dispose') < bridge.events.lastIndexOf('add'));
  post(bridge.window());
  assert.equal((await third).status, 'found');
  bridge.host.background();
  assert.equal(bridge.events.filter(event => event === 'dispose').length, 2);
  assert.equal(bridge.timers.size, 0);
});

test('等待空白页期间解绑不会遗留闲置 Web 与新的回放凭据', async () => {
  const bridge = setup({ onBlank: () => {} });
  const first = bridge.resolve();
  await ready();
  post(bridge.window());
  await ready();
  bridge.plugin.onDetachedFromEngine({});
  bridge.window().blank();
  assert.deepEqual(await first, empty('cancelled'));
  assert.deepEqual(bridge.events.slice(-3), ['dispose', 'cookies', 'storage']);
  assert.equal(bridge.timers.size, 0);
});

test('空白页复位无回执则限时回收，换集和重新建窗仍可工作', async () => {
  const bridge = setup({ onBlank: () => {} });
  const first = bridge.resolve();
  await ready();
  post(bridge.window());
  const second = bridge.resolve({ sessionId: nextSessionId });
  await ready();
  assert.equal(bridge.events.at(-1), 'blank');
  [...bridge.timers.values()].find(timer => timer.delay === 400).callback();
  assert.equal((await first).status, 'found');
  await ready();
  assert.ok(bridge.events.indexOf('dispose') < bridge.events.lastIndexOf('load'));
  await bridge.cancel(nextSessionId);
  assert.deepEqual(await second, empty('cancelled', nextSessionId));
  assert.equal(bridge.timers.size, 0);
});

test('入后台、解绑和取消释放观察组件，后续事件不重复结算', async () => {
  for (const action of ['background', 'detach', 'cancel']) {
    const bridge = setup();
    const result = bridge.resolve();
    await ready();
    if (action === 'background') bridge.host.background();
    if (action === 'detach') {
      bridge.plugin.onDetachedFromEngine({});
      assert.equal(bridge.listeners.size, 0);
    }
    if (action === 'cancel') bridge.window().cancel();
    bridge.window().cancel();
    post(bridge.window());
    assert.deepEqual(await result, empty('cancelled'));
    assert.deepEqual(bridge.replies, ['resolve']);
    assert.deepEqual(bridge.events.slice(-releaseEvents.length), releaseEvents);
    assert.equal(bridge.timers.size, 0);
  }
});

test('只有用户点击完成验证才读取原网址 Cookie，保留查询串，不注入观察脚本', async () => {
  const target = 'https://verify.example:8443/search?query=synthetic';
  const bridge = setup({
    onLoad: (session, _headers, url) => {
      assert.equal(url, target);
      assert.equal(session.script, '');
      assert.equal(session.interactive, true);
    },
    cookie: () => 'site=synthetic',
  });
  const result = bridge.verify({ url: target });
  await ready();
  const session = bridge.window();
  assert.ok(bridge.events.includes('open'));
  assert.ok(!bridge.events.includes('add'));
  post(session);
  assert.equal(session.intercept(candidate.url, 'GET', []), false);
  assert.equal(session.intercept('https://third.example/res.js', 'GET', []), false);
  assert.equal(session.intercept('file:///video', 'GET', []), true);
  assert.deepEqual(bridge.lookupCookies, []);
  assert.deepEqual(bridge.replies, []);
  session.confirm();
  assert.deepEqual(await result, { ...empty('found'), userAgent: 'ArkWeb', cookie: 'site=synthetic' });
  assert.deepEqual(bridge.lookupCookies, [target]);
  assert.equal(bridge.thirdParty(), false);
  assert.deepEqual(bridge.events.slice(-5), ['stop', 'close', 'dispose', 'cookies', 'storage']);
});

test('用户取消、系统关窗、验证超时、内核异常均不读凭据，下一次能重开', async () => {
  for (const action of ['cancel', 'dismiss', 'disappear', 'timeout', 'exit']) {
    const bridge = setup();
    const result = bridge.verify();
    await ready();
    if (action === 'cancel') await bridge.cancel();
    if (action === 'dismiss') bridge.dismiss();
    if (action === 'disappear') bridge.disappear();
    if (action === 'timeout') [...bridge.timers.values()][0].callback();
    if (action === 'exit') bridge.window().exited();
    const status = action === 'exit' ? 'error' : action === 'timeout' ? 'timedOut' : 'cancelled';
    assert.deepEqual(await result, empty(status));
    bridge.window().confirm();
    assert.deepEqual(bridge.lookupCookies, []);
    if (action === 'disappear') assert.ok(!bridge.events.includes('close'));
    assert.deepEqual(bridge.events.slice(-3), ['dispose', 'cookies', 'storage']);
    const next = bridge.resolve({ sessionId: nextSessionId });
    await ready();
    post(bridge.window(), { sessionId: nextSessionId });
    assert.equal((await next).status, 'found');
  }
});

test('系统收窗失败仍清理无痕数据并丢弃回执，异常不透传敏感地址', async () => {
  const bridge = setup({ close: async () => { throw new Error(episodePageUrl); } });
  const result = bridge.verify();
  await ready();
  bridge.window().confirm();
  assert.deepEqual(await result, empty('error'));
  assert.deepEqual(bridge.events.slice(-5), ['stop', 'close', 'dispose', 'cookies', 'storage']);
  const next = bridge.resolve();
  await ready();
  post(bridge.window());
  assert.equal((await next).status, 'found');
});

test('收窗无回调时限时销毁，等待换集计入总预算，不永久封锁漫画或动漫', async () => {
  const bridge = setup({ close: () => new Promise(() => {}) });
  const first = bridge.verify();
  await ready();
  const cancel = bridge.cancel();
  const second = bridge.resolve({ sessionId: nextSessionId, timeoutMs: 105 });
  await ready();
  const timers = [...bridge.timers.values()];
  timers.find(timer => timer.delay === 105).callback();
  assert.deepEqual(await second, empty('timedOut', nextSessionId));
  timers.find(timer => timer.delay === 1500).callback();
  assert.deepEqual(await first, empty('error'));
  await cancel;
  assert.equal(bridge.timers.size, 0);
  const manga = bridge.manga();
  bridge.finishManga();
  assert.deepEqual(await manga, { completed: false });
});

test('漫画与动漫窗口互斥，关窗清理尚未完成时不允许另一方触碰无痕数据', { timeout: 3000 }, async () => {
  const gate = Promise.withResolvers();
  const bridge = setup({ close: () => gate.promise });
  const manga = bridge.manga();
  assert.deepEqual(await bridge.resolve(), empty('blocked'));
  assert.deepEqual(bridge.events, []);
  bridge.finishManga();
  await manga;
  const result = bridge.verify();
  await ready();
  assert.equal(bridge.events.at(-1), 'load');
  await assert.rejects(bridge.manga(), /BUSY/);
  const cancel = bridge.cancel();
  await ready();
  assert.equal(bridge.events.at(-1), 'close');
  await assert.rejects(bridge.manga(), /BUSY/);
  gate.resolve();
  await cancel;
  assert.deepEqual(await result, empty('cancelled'));
  const next = bridge.manga();
  bridge.finishManga();
  assert.deepEqual(await next, { completed: false });
});

test('漫画窗口异常后仍可重新初始化无痕分区，漫画再接管前销毁闲置 Web', async () => {
  const bridge = setup();
  const previous = bridge.manga();
  bridge.failManga();
  await assert.rejects(previous, /UNAVAILABLE/);
  const result = bridge.resolve();
  await ready();
  post(bridge.window());
  assert.equal((await result).status, 'found');
  const next = bridge.manga();
  assert.deepEqual(bridge.events.slice(-3), ['dispose', 'cookies', 'storage']);
  bridge.finishManga();
  assert.deepEqual(await next, { completed: false });
});

test('kazumi 系统链接原文保留大小写，冷启动限四条和十分钟，热启动按原文交付', async () => {
  const launch = 'kazumi://AxYz+/=';
  let now = 0;
  const bridge = setup({ launch, now: () => now });
  bridge.deliver(launch);
  bridge.deliver('https://example/test');
  bridge.deliver('kazumi://' + 'x'.repeat(131072));
  assert.deepEqual(await bridge.takePending(), [launch]);
  assert.deepEqual(await bridge.takePending(), []);
  bridge.deliver('kazumi://next');
  assert.deepEqual(bridge.links, ['kazumi://next']);
  bridge.plugin.onDetachedFromEngine({});
  bridge.deliver('kazumi://ignored');
  assert.deepEqual(bridge.links, ['kazumi://next']);
  const pending = setup({ launch, now: () => now });
  for (const item of ['A', 'B', 'C', 'D']) pending.deliver('kazumi://' + item);
  assert.deepEqual(await pending.takePending(), ['A', 'B', 'C', 'D'].map(item => 'kazumi://' + item));
  const expired = setup({ launch, now: () => now });
  now += 600001;
  assert.deepEqual(await expired.takePending(), []);
  assert.equal(expired.timers.size, 0);
});

test('鸿蒙前台使用透明浮层观察和手动验证框，文件、权限、窗口及日志仍受限', () => {
  const entry = read('entryability/EntryAbility.ets');
  assert.match(entry, /plugins\.add\(new SuperXdAnimeResolvePlugin\(\)\)/);
  assert.match(entry, /GuardedMangaChallengePlugin as SuperXdMangaChallengePlugin/);
  const page = read('pages/AnimeResolveDialog.ets');
  for (const guard of [
    'incognitoMode: true', '.fileAccess(false)', '.allowWindowOpenMethod(false)', '.mixedMode(MixedMode.Compatible)',
    '.onLoadIntercept(', '.onOverrideUrlLoading(', '.onShowFileSelector(', '.onConsole(() => true)',
    '.onPermissionRequest(', '.runJavaScriptOnDocumentStart(', '.javaScriptProxy(', '.onInterceptRequest(',
    '.domStorageAccess(true)', '.mediaPlayGestureAccess(false)', '.imageAccess(session.interactive)',
    "scriptRules: ['*']", "Button('取消')", "Button('完成验证')", '.getRequestHeader()', 'HitTestMode.None',
  ]) assert.ok(page.includes(guard), guard);
  assert.doesNotMatch(source + page, /正在解析视频|mangaCleanupUncertain|[Cc]onsole\.log|hilog\.|openLink|startAbility/);
});

test('三端使用宿主观察模板和受限占位符，支持验证及独立规则原文通道', () => {
  const android = readFileSync(new URL(
    '../../android/app/src/main/kotlin/com/superxd/superxd/AnimeMediaResolveBridge.kt', import.meta.url,
  ), 'utf8');
  const ios = readFileSync(new URL('../../ios/Runner/AnimeMediaResolveBridge.swift', import.meta.url), 'utf8');
  const activity = readFileSync(new URL(
    '../../android/app/src/main/kotlin/com/superxd/superxd/MainActivity.kt', import.meta.url,
  ), 'utf8');
  for (const host of [android + activity, ios, source]) {
    assert.doesNotMatch(host, /(?:SCRIPT|OBSERVER)_SHA256/i);
    for (const field of ['__ANIME_SESSION__', '__ANIME_LEGACY__', '__ANIME_HTTP__', 'superxd/anime_resolve',
      'verifySource', 'superxd/anime_links', 'takePending', 'callback']) {
      assert.ok(host.includes(field), field);
    }
  }
  assert.doesNotMatch(observerScript, /eval\(|new Function|document\.cookie|localStorage|sessionStorage/);
});

const observe = ({ legacy = false, allowHttpMedia = false, ios = false, responses = [], elements = [], location, userAgent, Response } = {}) => {
  const messages = [];
  const pendingFrames = new Set();
  const flushFrames = () => {
    for (const callback of pendingFrames) callback();
    pendingFrames.clear();
  };
  let mutate;
  let metadata;
  class Request {
    open() {}
    setRequestHeader() {}
    addEventListener(name, listener) {
      assert.equal(name, 'load');
      this.loaded = listener;
    }
    getResponseHeader() { return ''; }
  }
  const bridge = { postMessage: value => messages.push(JSON.parse(value)) };
  const window = {
    ...(ios ? { webkit: { messageHandlers: { SuperXdAnime: bridge } } } : { SuperXdAnime: bridge }),
    fetch: () => responses.shift(),
    XMLHttpRequest: Request, location, navigator: { userAgent }, Response,
  };
  const document = {
    baseURI: episodePageUrl,
    querySelectorAll: () => elements,
    addEventListener(name, listener) {
      assert.equal(name, 'loadedmetadata');
      metadata = listener;
    },
  };
  const context = {
    window, document, URL, TextDecoder, TextEncoder,
    setTimeout(callback, delay) {
      assert.ok(delay >= 500 && delay <= 3000);
      pendingFrames.add(callback);
      return callback;
    },
    clearTimeout: callback => pendingFrames.delete(callback),
    MutationObserver: class {
      constructor(listener) { mutate = listener; }
      observe(target, options) {
        assert.equal(target, document);
        assert.equal(options.subtree, true);
        assert.deepEqual([...options.attributeFilter], ['src']);
      }
    },
  };
  const template = observerScript.replace('__ANIME_SESSION__', sessionId).replace('__ANIME_LEGACY__', String(legacy))
    .replace('__ANIME_HTTP__', String(allowHttpMedia));
  runInNewContext(template, context);
  const installed = window.fetch;
  runInNewContext(template, context);
  assert.equal(window.fetch, installed);
  assert.ok(!Object.values(window).includes(sessionId));
  return { messages, window, mutate, metadata, bridge, flushFrames };
};

const mediaElement = (tagName, src, currentSrc = '') => ({
  tagName, currentSrc, getAttribute: name => name === 'src' ? src : null,
  matches: selector => selector.includes(tagName.toLowerCase()),
});

test('挂载、批量插入和切源均读实际媒体节点，空 src 与旧 currentSrc 不抢先回报', () => {
  const video = mediaElement('VIDEO', '', episodePageUrl);
  const next = mediaElement('VIDEO', '/next.mp4', 'blob:old');
  const child = mediaElement('SOURCE', candidate.url);
  const frame = mediaElement('IFRAME', '/legacy.m3u8');
  const observer = observe({ elements: [video, frame] });
  assert.deepEqual(observer.messages.map(message => message.url), ['https://series.example/legacy.m3u8']);
  observer.mutate([{ type: 'attributes', target: next }, { type: 'childList', addedNodes: [child, child] }]);
  observer.metadata({ target: mediaElement('VIDEO', null, 'blob:sample') });
  assert.deepEqual(observer.messages.map(value => [value.url, value.format, value.discoveredBy]), [
    ['https://series.example/legacy.m3u8', 'hls', 'iframe'],
    ['https://series.example/next.mp4', 'mp4', 'dom'], [candidate.url, 'hls', 'dom'],
  ]);
  const legacy = observe({ elements: [frame, mediaElement('IFRAME', '/player')], legacy: true, ios: true });
  assert.equal(legacy.messages.length, 1);
  assert.equal(legacy.messages[0].discoveredBy, 'iframe');
  assert.equal(legacy.messages[0].sessionId, sessionId);
});

test('默认扫描每个框架的入口参数，HTTP 由宿主决定', () => {
  const nested = mediaElement('IFRAME', '/player?url=' + encodeURIComponent(candidate.url));
  const clear = mediaElement('VIDEO', 'http://media.example/video.mp4');
  const first = observe({ elements: [nested, clear] });
  assert.equal(first.messages.length, 0);
  first.flushFrames();
  assert.equal(first.messages.length, 1);
  const { messages, flushFrames } = observe({ legacy: true, allowHttpMedia: true, elements: [nested, clear] });
  flushFrames();
  assert.deepEqual(messages.map(value => [value.discoveredBy, value.url]), [
    ['dom', 'http://media.example/video.mp4'], ['iframe', candidate.url],
  ]);
});

test('Fetch 原样交还 Promise，观察克隆流识别无后缀清单，POST 才带回正文', async () => {
  const body = '#EXTM3U\r\n#EXTINF:10,\nfile.ts\n';
  const response = new Response(body);
  Object.defineProperty(response, 'url', { value: 'https://media.example/play' });
  const promise = Promise.resolve(response);
  const { window, messages, bridge } = observe({ responses: [promise] });
  bridge.postMessage = () => assert.fail('页面无法替换已绑定的消息出口');
  assert.equal(window.fetch('/play', { method: 'post' }), promise);
  assert.equal(await (await promise).text(), body);
  await ready();
  assert.deepEqual(messages, [{
    sessionId, url: response.url, format: 'hls', httpMethod: 'POST', manifestBody: body, discoveredBy: 'fetch',
  }]);
});

test('GET 清单首块截断多字节字符仍能发现，不继续拉取清单或上交正文', async () => {
  let reads = 0;
  let cancelled = false;
  const stream = {
    read: async () => {
      reads++;
      return { done: false, value: new TextEncoder().encode('#EXTM3U\n片').slice(0, -1) };
    },
    cancel: async () => { cancelled = true; },
  };
  const response = {
    ok: true, url: 'https://media.example/play', headers: new Headers(), body: {},
    clone: () => ({ body: { getReader: () => stream } }),
  };
  const observer = observe({ responses: [Promise.resolve(response)] });
  await observer.window.fetch('/play');
  await ready();
  assert.equal(reads, 1);
  assert.equal(cancelled, true);
  assert.deepEqual(observer.messages, [{ ...candidate, sessionId, url: response.url }]);
});

test('XHR 对象重用、二进制清单、超额正文与非法方法均按本次请求处理', () => {
  const { window, messages } = observe({ ios: true });
  const xhr = new window.XMLHttpRequest();
  Object.assign(xhr, { status: 200, responseURL: 'https://media.example/play', responseType: 'text' });
  xhr.open('POST');
  xhr.responseText = '#EXTM3U\n' + '片'.repeat(700000);
  xhr.loaded();
  xhr.responseText = '<html>#EXTM3U</html>';
  xhr.loaded();
  xhr.open('DELETE');
  xhr.responseText = '#EXTM3U\nfile.ts';
  xhr.loaded();
  assert.deepEqual(messages, []);
  xhr.open('POST');
  xhr.responseType = 'arraybuffer';
  xhr.response = new TextEncoder().encode(xhr.responseText).buffer;
  xhr.loaded();
  assert.deepEqual(messages, [{
    sessionId, url: xhr.responseURL, format: 'hls', httpMethod: 'POST',
    discoveredBy: 'xhr', manifestBody: xhr.responseText,
  }]);
});

test('脚本不报告本地协议、明文地址与重复媒体，每个文档最多回报八条', () => {
  const urls = ['blob:one', 'javascript:void(0)', 'file:///one.mp4', 'http://media.example/one.mp4',
    '/one.mp4', '/one.mp4', ...Array.from({ length: 10 }, (_, index) => '/' + index + '.mp4')];
  const { messages } = observe({ elements: urls.map(url => mediaElement('VIDEO', url)) });
  assert.equal(messages.length, 8);
  assert.equal(new Set(messages.map(message => message.url)).size, 8);
  assert.ok(messages.every(message => message.url.startsWith('https://series.example/')));
});


test('任意参数名、嵌套编码、跨域 iframe 与端口保留真实页面来源，去掉片段', () => {
  const url = 'https://cdn.example:8443/video.m3u8?sig=abc%3D';
  const location = new URL('https://player.example/?custom=' + encodeURIComponent(encodeURIComponent(url)) + '#state');
  const frame = mediaElement('IFRAME', 'https://site.example/embed?x=1&playback=%2Fclip.mp4');
  frame.loading = 'lazy';
  const { messages, flushFrames } = observe({ location, elements: [frame], userAgent: 'Test/1' });
  assert.equal(frame.loading, 'eager');
  assert.deepEqual(messages.map(message => message.url), [url]);
  flushFrames();
  assert.deepEqual(messages.map(message => message.url), [url, 'https://site.example/clip.mp4']);
  for (const message of messages) {
    assert.equal(message.origin, location.origin);
    assert.equal(message.referer, location.href.split('#')[0]);
    assert.equal(message.userAgent, 'Test/1');
    assert.equal(message.discoveredBy, 'iframe');
  }
});

test('动态 iframe 父页暂缓上报参数，真实请求先到时优先，已移除的框架不回报', async () => {
  const frame = mediaElement('IFRAME', 'https://player.example/?source=' + encodeURIComponent(candidate.url));
  const removed = mediaElement('IFRAME', 'https://player.example/?source=/old.mp4');
  const response = { ok: true, url: candidate.url, headers: new Headers() };
  const parent = observe({ location: new URL(episodePageUrl), responses: [Promise.resolve(response)] });
  parent.mutate([{ type: 'childList', addedNodes: [frame, removed] }]);
  assert.deepEqual(parent.messages, []);
  removed.isConnected = false;
  const child = observe({ location: new URL(frame.getAttribute('src')) });
  assert.equal(child.messages[0].url, candidate.url);
  assert.equal(child.messages[0].origin, 'https://player.example');
  await parent.window.fetch(candidate.url);
  parent.flushFrames();
  assert.equal(parent.messages.length, 1);
  assert.equal(parent.messages[0].discoveredBy, 'fetch');
});

test('无后缀媒体由响应类型或 Range 判定，非视频普通请求不回报', async () => {
  const make = (name, type) => Promise.resolve({
    ok: true, url: 'https://media.example/' + name, headers: new Headers({ 'content-type': type }),
  });
  const { messages, window } = observe({ responses: [
    make('playlist', 'application/vnd.apple.mpegurl; charset=utf-8'),
    make('video', 'video/webm'), make('part', 'application/octet-stream'), make('json', 'application/json'),
  ] });
  await window.fetch('/playlist');
  await window.fetch('/video');
  await window.fetch('/part', { headers: { Range: 'bytes=0-' } });
  await window.fetch('/json');
  const xhr = new window.XMLHttpRequest();
  Object.assign(xhr, { status: 200, responseURL: 'https://media.example/stream', responseType: 'blob' });
  xhr.open('GET');
  xhr.setRequestHeader('range', 'bytes=1024-');
  xhr.loaded();
  xhr.open('GET');
  xhr.responseURL = 'https://media.example/data';
  xhr.loaded();
  assert.deepEqual(messages.map(message => [message.url.split('/').at(-1), message.format]), [
    ['playlist', 'hls'], ['video', 'other'], ['part', 'other'], ['stream', 'other'],
  ]);
});

test('没有克隆流的 WebView 通过原始 Response.text 旁观 POST 清单', async () => {
  const body = '#EXTM3U\n#EXTINF:8,\npart.ts\n';
  class TextResponse {
    ok = true;
    headers = new Headers();
    url = 'https://media.example/post';
    text() { return Promise.resolve(body); }
  }
  const response = new TextResponse();
  const { messages, window } = observe({ Response: TextResponse, responses: [Promise.resolve(response)] });
  const result = await window.fetch('/play', { method: 'POST' });
  assert.equal(await result.text(), body);
  assert.deepEqual(messages, [{
    sessionId, url: response.url, format: 'hls', httpMethod: 'POST', manifestBody: body, discoveredBy: 'fetch',
  }]);
});

test('Android 独立进程只对应用内绑定开放，订阅先于加载，验证页独立且不设防截屏，退出清除 WebView 与共享内存', () => {
  const android = path => readFileSync(new URL('../../android/app/src/main/' + path, import.meta.url), 'utf8');
  const manifest = android('AndroidManifest.xml');
  const files = 'kotlin/com/superxd/superxd/';
  const host = android(files + 'MainActivity.kt');
  const bridge = android(files + 'AnimeMediaResolveBridge.kt');
  assert.match(manifest, /<service\s+android:name="\.AnimeMediaResolveService"\s+android:exported="false"\s+android:process=":anime_resolve"/);
  assert.match(manifest, /<activity[\s\S]*?android:name="\.AnimeVerifyActivity"[\s\S]*?android:exported="false"[\s\S]*?android:process=":anime_resolve"[\s\S]*?android:excludeFromRecents="true"/);
  assert.match(host, /override fun onPause\(\)\s*\{\s*animeResolve\?\.onPause\(\)/);
  assert.match(host, /animeResolve\?\.onActivityResult\(/);
  assert.match(host, /animeResolve\?\.close\(\)/);
  assert.match(bridge, /observe\(web, script\)[\s\S]*?web\.loadUrl\(/);
  for (const guard of [
    'setDirectoryBasePaths(', 'noBackupFilesDir', 'deleteBrowsingData(', 'WebViewCompat.addWebMessageListener(',
    'safeBrowsingEnabled = false', 'getCookie(', 'AnimeVerifyActivity', 'verifySource', 'about:blank',
    'mediaPlaybackRequiresUserGesture = false', 'domStorageEnabled = true', 'setOf("*")', 'allowFileAccess = false', 'allowContentAccess = false',
    'WebViewCompat.addDocumentStartJavaScript(', 'shouldInterceptRequest(', 'onPageStarted(', 'onPageFinished(',
    'removeWebMessageListener(', 'web.destroy()', 'SharedMemory.unmap(', 'activity.unbindService(',
    'onCreateWindow(', 'beginVerify(', 'endVerify(', 'usesExplicitProxyFor(', 'exclusionList', 'pacFileUrl',
    'networkSnapshot(', 'afterEpoch != beforeEpoch', 'Runnable::run', 'unclaimedVerifyCodes',
    'EXTRA_VISIBILITY_RECEIVER', 'verifyBackgrounded',
    'REQUEST_VERIFY_BASE', 'expired()', 'onPageCommitVisible(', 'DnsOutcome.UNRESOLVED', '@Volatile private var closing',
  ]) assert.ok(bridge.includes(guard), guard);
  assert.doesNotMatch(bridge, /addJavascriptInterface|hasWindowFocus\(|safeBrowsingEnabled = true|Log\.[diwe]\(|FLAG_SECURE|setSecure\s*\(\s*true\s*\)|SurfaceControlViewHost/);
});

test('iOS 动漫桥在 Runner 组登记并由 Runner 的 Sources 编译', () => {
  const project = readFileSync(new URL('../../ios/Runner.xcodeproj/project.pbxproj', import.meta.url), 'utf8')
    .replace(/\/\*.*?\*\//g, '');
  const objects = [...project.matchAll(/([A-F0-9]{24})\s*=\s*\{\s*isa = (\w+);([^{}]*)\};/g)]
    .map(([, identifier, type, body]) => ({ identifier, type, body }));
  const unique = (type, matches) => {
    const entries = objects.filter(entry => entry.type === type && matches(entry));
    assert.equal(entries.length, 1, type);
    return entries[0];
  };
  const group = unique('PBXGroup', entry => entry.body.includes('path = Runner;'));
  const runner = unique('PBXNativeTarget', entry => entry.body.includes('name = Runner;'));
  const sources = unique('PBXSourcesBuildPhase', entry => runner.body.includes(entry.identifier));
  const delegate = readFileSync(new URL('../../ios/Runner/AppDelegate.swift', import.meta.url), 'utf8');
  for (const name of ['AnimeMediaResolveBridge', 'AnimeCastBridge']) {
    const bridge = unique('PBXFileReference', entry => entry.body.includes('path = ' + name + '.swift;'));
    assert.ok(group.body.includes(bridge.identifier), 'Runner 组缺少 ' + name);
    const buildFile = unique('PBXBuildFile', entry => entry.body.includes('fileRef = ' + bridge.identifier));
    assert.ok(sources.body.includes(buildFile.identifier), 'Runner 编译列表缺少 ' + name);
    assert.ok(delegate.includes('= ' + name + '()'), 'AppDelegate 必须直接创建 ' + name);
  }
});

test('iOS 独立无痕数据区覆盖所有框架，绑定消息先于加载，释放时拆除脚本与处理器', () => {
  const ios = name => readFileSync(new URL('../../ios/Runner/' + name + '.swift', import.meta.url), 'utf8');
  const bridge = ios('AnimeMediaResolveBridge');
  assert.match(ios('AppDelegate'), /AnimeMediaResolveBridge/);
  assert.match(bridge, /controller\.add\(self, name: Self\.handler\)[\s\S]*?web\.load\(page\)/);
  for (const guard of [
    'WKWebsiteDataStore.nonPersistent()', 'atDocumentStart', 'atDocumentEnd', 'forMainFrameOnly: false',
    'about:blank', 'httpCookieStore', 'getAllCookies', 'WKContentRuleList', 'devtools-detector',
    'mediaTypesRequiringUserActionForPlayback = []', 'application/vnd.apple.mpegurl', 'Range',
    'message.frameInfo.securityOrigin', 'message.webView === browser', 'UIScene.didEnterBackgroundNotification',
    'removeScriptMessageHandler(', 'removeAllUserScripts()', 'stopLoading()', 'removeFromSuperview()', 'browser = nil',
  ]) assert.ok(bridge.includes(guard), guard);
  assert.doesNotMatch(bridge, /willDeactivateNotification|NSLog\(|print\(/);
});
