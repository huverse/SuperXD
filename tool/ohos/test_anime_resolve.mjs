import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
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
const releaseEvents = ['unregister', 'stop', 'close', 'dispose', 'cookies', 'storage'];

const setup = ({
  incognito = true, foreground = true, attach = true, onLoad = () => {}, close = async () => {},
} = {}) => {
  const events = [];
  const timers = new Map();
  const listeners = new Set();
  const replies = [];
  let sequence = 0;
  let session;
  let callbacks;
  let handler;
  let mangaResult;
  let origin = episodePageUrl;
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
  const main = {
    getUIContext: () => ({ getPromptAction: () => dialogs }),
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
    Date: { now: () => 1000 },
    MethodChannel: class {
      constructor(_messenger, name) { assert.equal(name, 'superxd/anime_resolve'); }
      setMethodCallHandler(value) { handler = value; }
    },
    util: {
      TextEncoder: class { encodeInto(text) { return new TextEncoder().encode(text); } },
    },
    cryptoFramework: {
      createMd(algorithm) {
        const hash = createHash(algorithm);
        return {
          updateSync: ({ data }) => hash.update(data),
          digestSync: () => ({ data: hash.digest() }),
        };
      },
    },
    webview: {
      WebCookieManager: {
        clearAllCookiesSync(privateOnly) { assert.equal(privateOnly, true); events.push('cookies'); },
      },
      WebStorage: {
        deleteAllData(privateOnly) { assert.equal(privateOnly, true); events.push('storage'); },
      },
      WebviewController: class {
        isIncognitoMode() { events.push('incognito'); return incognito; }
        getLastJavascriptProxyCallingFrameUrl() { return origin; }
        setCustomUserAgent(value) { events.push(['agent', value]); }
        loadUrl(url, headers) {
          assert.equal(url, episodePageUrl);
          events.push('load');
          onLoad(session, headers);
        }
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
    events, timers, listeners, replies, plugin, host, call,
    resolve: overrides => call('resolve', { ...request, ...overrides }),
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
  'http://media.example/file.mp4', 'https://media.example:8443/', 'https://series.example.evil.example/',
  'https://series.example@media.example/', 'https://series.example\\@media.example/', 'https://%73eries.example/',
  'https://series.example./', 'https://series.example\n.other.example/', 'https://unlisted.example/',
];

test('仅前台接受白名单 HTTPS 入口，非法主机、端口与来源头均在创建前拒绝', async () => {
  const bridge = setup();
  for (const url of invalidUrls) {
    assert.deepEqual(await bridge.resolve({ episodePageUrl: url }), empty('blocked'));
    assert.deepEqual(await bridge.resolve({ referer: url }), empty('blocked'));
  }
  for (const host of ['127.0.0.1', '10.0.0.1', '0x7f.1', 'nas.local', 'intranet', 'local.internal']) {
    assert.deepEqual(await bridge.resolve({ allowedHosts: [host], episodePageUrl: 'https://' + host }), empty('blocked'));
  }
  assert.deepEqual(bridge.events, []);
  const background = setup({ foreground: false });
  assert.deepEqual(await background.resolve(), empty('blocked'));
  assert.deepEqual(background.events, []);
});

test('拒绝篡改过的观察脚本、异常参数与请求头注入，通道没有任意脚本入口', async () => {
  const bridge = setup();
  await assert.rejects(bridge.call('evaluateJavaScript', {}), /notImplemented/);
  for (const overrides of [
    { observerScript: observerScript + 'void(0)' }, { observerScript: '' }, { allowedHosts: [] },
    { timeoutMs: 0 }, { timeoutMs: 60001 }, { userAgent: 'test\r\nCookie: sample' }, { userAgent: 'a'.repeat(513) },
  ]) assert.deepEqual(await bridge.resolve(overrides), empty('blocked'));
  assert.equal((await bridge.resolve({ sessionId: sessionId + '"' })).status, 'blocked');
  assert.deepEqual(bridge.events, []);
});

test('固定脚本只代入会话和旧式 iframe 开关，加载同步回报也能收到且只完成一次', async () => {
  for (const legacy of [true, false]) {
    const bridge = setup({ onLoad: session => {
      post(session);
      post(session, { url: 'https://media.example/second.m3u8' });
    } });
    const result = await bridge.resolve({ useLegacyIframeParser: legacy });
    assert.equal(bridge.window().script, observerScript.replace('__ANIME_SESSION__', sessionId)
      .replace('__ANIME_LEGACY__', String(legacy)).replace('__ANIME_HTTP__', 'false'));
    assert.deepEqual([...bridge.window().origins], ['https://series.example', 'https://media.example']);
    assert.equal(result.status, 'found');
    assert.equal(result.sessionId, sessionId);
    assert.deepEqual(result.candidates.map(item => item.url), [candidate.url]);
    assert.deepEqual(bridge.replies, ['resolve']);
    assert.equal(bridge.timers.size, 0);
    assert.deepEqual(bridge.events, [
      'open', 'incognito', 'cookies', 'storage', 'load', ...releaseEvents,
    ]);
  }
});

test('无痕核验不通过时不开页，不清默认分区并销毁组件', async () => {
  const bridge = setup({ incognito: false });
  assert.deepEqual(await bridge.resolve(), empty('unsupported'));
  assert.deepEqual(bridge.events, ['open', 'incognito', 'unregister', 'close', 'dispose']);
  assert.equal(bridge.timers.size, 0);
});

test('页面只能收到宿主核准的 UA 和 Referer，回传的 Cookie 和任意附加字段不进入结果', async () => {
  let headers;
  const bridge = setup({ onLoad: (_session, values) => { headers = structuredClone(values); } });
  const referer = 'https://series.example/index';
  const result = bridge.resolve({ userAgent: 'SampleAgent', referer, cookies: 'secret' });
  await ready();
  assert.ok(bridge.events.some(event => event[0] === 'agent' && event[1] === 'SampleAgent'));
  assert.deepEqual(headers, [{ headerKey: 'Referer', headerValue: referer }]);
  post(bridge.window(), { cookie: 'secret', userAgent: 'secret', referer: 'secret', diagnosticCode: 'secret' });
  const outcome = await result;
  assert.equal(outcome.status, 'found');
  assert.doesNotMatch(JSON.stringify(outcome), /secret/);
});

test('只开放授权域内的导航和媒体候选，损坏消息或过期会话不提前结束解析', async () => {
  const bridge = setup();
  const result = bridge.resolve();
  await ready();
  const session = bridge.window();
  assert.equal(session.allows(episodePageUrl), true);
  assert.equal(session.allows(candidate.url), true);
  session.proxy.postMessage('{');
  session.proxy.postMessage('null');
  post(session, { sessionId: nextSessionId });
  post(session, { discoveredBy: 'iframe' });
  post(session, { discoveredBy: 'intercept' });
  bridge.setOrigin('https://unlisted.example/frame');
  post(session);
  bridge.setOrigin('https://media.example/frame');
  for (const url of invalidUrls) {
    assert.equal(session.allows(url), false);
    post(session, { url });
  }
  post(session, { url: 'https://media.example/file.mp4', format: 'mp4', discoveredBy: 'dom' });
  const outcome = await result;
  assert.equal(outcome.status, 'found');
  assert.deepEqual(outcome.candidates.map(item => item.discoveredBy), ['dom']);
  assert.equal(session.allows(episodePageUrl), false);
});

test('仅截取授权媒体路径的 GET 请求，POST 和查询参数中的后缀不会抢先完成', async () => {
  for (const [extension, format] of [['m3u8', 'hls'], ['mp4', 'mp4']]) {
    const bridge = setup();
    const result = bridge.resolve();
    await ready();
    const session = bridge.window();
    assert.equal(session.intercept(candidate.url, 'POST'), false);
    assert.equal(session.intercept('https://media.example/image?param=.mp4', 'GET'), false);
    assert.equal(session.intercept('https://unlisted.example/private.mp4', 'GET'), true);
    const url = 'https://media.example/file.' + extension + '?key=sample';
    assert.equal(session.intercept(url, 'GET'), true);
    const outcome = await result;
    assert.equal(outcome.status, 'found');
    const [entry] = outcome.candidates;
    assert.equal(entry.url, url);
    assert.equal(entry.format, format);
    assert.equal(entry.httpMethod, 'GET');
    assert.equal(entry.discoveredBy, 'intercept');
  }
});

test('允许 HTTP 直链只放行回传的 GET 媒体，不允许明文导航或来源头', async () => {
  const bridge = setup();
  const url = 'http://media.example/clip.mp4';
  const policy = { allowHttpMedia: true };
  assert.deepEqual(await bridge.resolve({ ...policy, episodePageUrl: url }), empty('blocked'));
  assert.deepEqual(await bridge.resolve({ ...policy, referer: url }), empty('blocked'));
  const result = bridge.resolve(policy);
  await ready();
  const session = bridge.window();
  assert.equal(session.allows(url), false);
  assert.equal(session.intercept(url, 'GET'), true);
  post(session, { url: 'http://media.example/playlist' });
  post(session, { url, httpMethod: 'POST', manifestBody: '#EXTM3U\nfile.ts' });
  post(session, { url, format: 'mp4', discoveredBy: 'dom' });
  const outcome = await result;
  assert.equal(outcome.candidates[0].url, url);
  assert.equal(outcome.candidates[0].discoveredBy, 'dom');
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

test('连续换集在上一轮清理完毕后才加载下一集，等待期间不会混用无痕存储', async () => {
  const gate = Promise.withResolvers();
  const bridge = setup({ close: () => gate.promise });
  const first = bridge.resolve();
  await ready();
  const cancel = bridge.cancel();
  const second = bridge.resolve({ sessionId: nextSessionId });
  await ready();
  assert.equal(bridge.events.at(-1), 'close');
  assert.deepEqual(bridge.replies, []);
  gate.resolve();
  await cancel;
  assert.deepEqual(await first, empty('cancelled'));
  await ready();
  assert.equal(bridge.events.at(-1), 'load');
  assert.equal(bridge.events.filter(event => event === 'open').length, 2);
  post(bridge.window(), { sessionId: nextSessionId });
  const outcome = await second;
  assert.equal(outcome.sessionId, nextSessionId);
  assert.equal(outcome.status, 'found');
  assert.equal(bridge.timers.size, 0);
});

test('入后台、解绑、按钮与系统关窗均释放组件，后续事件不重复结算', async () => {
  for (const action of ['background', 'detach', 'cancel', 'dismiss']) {
    const bridge = setup();
    const result = bridge.resolve();
    await ready();
    if (action === 'background') bridge.host.background();
    if (action === 'detach') {
      bridge.plugin.onDetachedFromEngine({});
      assert.equal(bridge.listeners.size, 0);
    }
    if (action === 'cancel') bridge.window().cancel();
    if (action === 'dismiss') bridge.dismiss();
    bridge.window().cancel();
    post(bridge.window());
    assert.deepEqual(await result, empty('cancelled'));
    assert.deepEqual(bridge.replies, ['resolve']);
    assert.deepEqual(bridge.events.slice(-releaseEvents.length), releaseEvents);
    assert.equal(bridge.timers.size, 0);
  }
});

test('系统已先行收窗时不重复关闭，仍卸载组件、清库并允许下次解析', async () => {
  const bridge = setup();
  const result = bridge.resolve();
  await ready();
  bridge.disappear();
  assert.deepEqual(await result, empty('cancelled'));
  assert.ok(!bridge.events.includes('close'));
  assert.deepEqual(bridge.events.slice(-3), ['dispose', 'cookies', 'storage']);
  const next = bridge.resolve({ sessionId: nextSessionId });
  await ready();
  post(bridge.window(), { sessionId: nextSessionId });
  assert.equal((await next).status, 'found');
});

test('系统收窗失败仍清理无痕数据并丢弃候选，异常不透传敏感地址', async () => {
  const bridge = setup({ close: async () => { throw new Error(episodePageUrl); } });
  const result = bridge.resolve();
  await ready();
  post(bridge.window());
  assert.deepEqual(await result, empty('error'));
  assert.deepEqual(bridge.events.slice(-releaseEvents.length), releaseEvents);
});

test('收窗无回调时限时销毁并拒绝下一轮复用，无痕区未释放前等待换集也计入总预算', async () => {
  const bridge = setup({ close: () => new Promise(() => {}) });
  const first = bridge.resolve();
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
  assert.deepEqual(bridge.events.slice(-releaseEvents.length), releaseEvents);
  assert.deepEqual(await bridge.resolve(), empty('blocked'));
  await assert.rejects(bridge.manga(), /BUSY/);
});

test('漫画与动漫窗口互斥，关窗清理尚未完成时不允许另一方触碰无痕数据', { timeout: 3000 }, async () => {
  const gate = Promise.withResolvers();
  const bridge = setup({ close: () => gate.promise });
  const manga = bridge.manga();
  assert.deepEqual(await bridge.resolve(), empty('blocked'));
  assert.deepEqual(bridge.events, []);
  bridge.finishManga();
  await manga;
  const result = bridge.resolve();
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

test('漫画窗口未确认清理时停用动漫嗅探，漫画仍能自行处理验证请求', async () => {
  const bridge = setup();
  const previous = bridge.manga();
  bridge.failManga();
  await assert.rejects(previous, /UNAVAILABLE/);
  assert.deepEqual(await bridge.resolve(), empty('blocked'));
  const next = bridge.manga();
  bridge.finishManga();
  assert.deepEqual(await next, { completed: false });
  assert.deepEqual(bridge.events, []);
});

test('前台注册轻桥和互斥验证桥，页面限制文件、权限、窗口与脚本接口，不读取 Cookie 或记日志', () => {
  const entry = read('entryability/EntryAbility.ets');
  assert.match(entry, /plugins\.add\(new SuperXdAnimeResolvePlugin\(\)\)/);
  assert.match(entry, /GuardedMangaChallengePlugin as SuperXdMangaChallengePlugin/);
  const page = read('pages/AnimeResolveDialog.ets');
  for (const guard of [
    'incognitoMode: true', '.fileAccess(false)', '.allowWindowOpenMethod(false)', '.mixedMode(MixedMode.None)',
    '.onLoadIntercept(', '.onOverrideUrlLoading(', '.onShowFileSelector(', '.onConsole(() => true)',
    '.onPermissionRequest(', '.runJavaScriptOnDocumentStart(', '.javaScriptProxy(', '.onInterceptRequest(',
    "Button('取消')",
  ]) assert.ok(page.includes(guard), guard);
  assert.doesNotMatch(source + page, /fetchCookie|[Cc]onsole\.log|hilog\.|openLink|startAbility/);
});

test('三端只认同一份宿主脚本摘要与受限占位符', () => {
  const digest = createHash('sha256').update(observerScript).digest('hex');
  const android = readFileSync(new URL(
    '../../android/app/src/main/kotlin/com/superxd/superxd/AnimeMediaResolveBridge.kt', import.meta.url,
  ), 'utf8');
  const ios = readFileSync(new URL('../../ios/Runner/AnimeMediaResolveBridge.swift', import.meta.url), 'utf8');
  const activity = readFileSync(new URL(
    '../../android/app/src/main/kotlin/com/superxd/superxd/MainActivity.kt', import.meta.url,
  ), 'utf8');
  for (const host of [android + activity, ios, source]) {
    assert.ok(host.includes(digest));
    assert.ok(host.includes('__ANIME_SESSION__'));
    assert.ok(host.includes('__ANIME_LEGACY__'));
    assert.ok(host.includes('__ANIME_HTTP__'));
    assert.ok(host.includes('superxd/anime_resolve'));
  }
  assert.doesNotMatch(observerScript, /eval\(|new Function|document\.cookie|localStorage|sessionStorage/);
});

const observe = ({ legacy = false, allowHttpMedia = false, ios = false, responses = [], elements = [] } = {}) => {
  const messages = [];
  let mutate;
  let metadata;
  class Request {
    open() {}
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
    XMLHttpRequest: Request,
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
  return { messages, window, mutate, metadata, bridge };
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
  assert.deepEqual(observer.messages, []);
  observer.mutate([{ type: 'attributes', target: next }, { type: 'childList', addedNodes: [child, child] }]);
  observer.metadata({ target: mediaElement('VIDEO', null, 'blob:sample') });
  assert.deepEqual(observer.messages.map(value => [value.url, value.format, value.discoveredBy]), [
    ['https://series.example/next.mp4', 'mp4', 'dom'], [candidate.url, 'hls', 'dom'],
  ]);
  const legacy = observe({ elements: [frame, mediaElement('IFRAME', '/player')], legacy: true, ios: true });
  assert.equal(legacy.messages.length, 1);
  assert.equal(legacy.messages[0].discoveredBy, 'iframe');
  assert.equal(legacy.messages[0].sessionId, sessionId);
});

test('旧版播放器参数只读提取媒体直链，显式允许后才上报 HTTP', () => {
  const nested = mediaElement('IFRAME', '/player?url=' + encodeURIComponent(candidate.url));
  const clear = mediaElement('VIDEO', 'http://media.example/video.mp4');
  assert.equal(observe({ elements: [nested, clear] }).messages.length, 0);
  const { messages } = observe({ legacy: true, allowHttpMedia: true, elements: [nested, clear] });
  assert.deepEqual(messages.map(value => [value.discoveredBy, value.url]), [
    ['iframe', candidate.url], ['dom', 'http://media.example/video.mp4'],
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

test('Android 独立进程只对应用内绑定开放，订阅先于加载，退出清除 WebView 与共享内存', () => {
  const android = path => readFileSync(new URL('../../android/app/src/main/' + path, import.meta.url), 'utf8');
  const manifest = android('AndroidManifest.xml');
  const files = 'kotlin/com/superxd/superxd/';
  const host = android(files + 'MainActivity.kt');
  const bridge = android(files + 'AnimeMediaResolveBridge.kt');
  assert.match(manifest, /<service\s+android:name="\.AnimeMediaResolveService"\s+android:exported="false"\s+android:process=":anime_resolve"/);
  assert.match(host, /override fun onPause\(\)\s*\{\s*animeResolve\?\.onPause\(\)/);
  assert.match(bridge, /observe\(web, script\)[\s\S]*?web\.loadUrl\(/);
  for (const guard of [
    'setDirectoryBasePaths(', 'noBackupFilesDir', 'deleteBrowsingData(', 'WebViewCompat.addWebMessageListener(',
    'safeBrowsingEnabled = true', 'allowFileAccess = false', 'allowContentAccess = false',
    'WebViewCompat.addDocumentStartJavaScript(', 'shouldInterceptRequest(', 'onPageStarted(', 'onPageFinished(',
    'removeWebMessageListener(', 'web.destroy()', 'SharedMemory.unmap(', 'activity.unbindService(',
  ]) assert.ok(bridge.includes(guard), guard);
  assert.doesNotMatch(bridge, /addJavascriptInterface|getCookie\(|safeBrowsingEnabled = false|Log\.[diwe]\(/);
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
    'message.frameInfo.securityOrigin', 'message.webView === browser', 'UIScene.willDeactivateNotification',
    'removeScriptMessageHandler(', 'removeAllUserScripts()', 'stopLoading()', 'removeFromSuperview()', 'browser = nil',
  ]) assert.ok(bridge.includes(guard), guard);
  assert.doesNotMatch(bridge, /httpCookieStore|evaluateJavaScript|NSLog\(|print\(/);
});
