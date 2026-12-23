import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { test } from 'node:test';
import { runInNewContext } from 'node:vm';

const read = name => readFileSync(new URL('../../ohos/entry/src/main/ets/' + name + '.ets', import.meta.url), 'utf8');
const source = read('plugins/SuperXdAnimeCastPlugin');
const shared = read('plugins/SuperXdAnimeMediaPlugin').split('const TAG =')[0];
const script = stripTypeScriptTypes((shared + source).replace(/^import [^;]+;/gm, '').replace(/^export /gm, ''));
const lease = 'http://127.0.0.1:50001/' + 'x'.repeat(22) + '/' + 'y'.repeat(22) + '/0.m3u8';
const mediaUri = lease.replace('0.m3u8', '0.mp4');
const filesDir = '/data/storage/el2/base/files';
const offline = filesDir + '/toolbox/anime/downloads/' + 'a'.repeat(64) + '/video.mp4';
const sample = {
  sessionId: 1, assetId: 'anime:1', title: '测试番', subtitle: '第 1 集',
  duration: 120000, position: 3000, playing: true, rate: 1, url: lease,
};

const setup = (options = {}) => {
  const context = { filesDir: '/module/files' };
  const events = [];
  const calls = [];
  const record = method => async value => {
    calls.push([method, structuredClone(value)]);
    if (method === options.fail) throw new Error('synthetic');
  };
  let output;
  let failure;
  let handler;
  let picker;
  let background;
  const controller = {
    prepare: record('prepare'), start: record('start'), sendControlCommand: record('command'),
    on(name, callback) { assert.equal(name, 'error'); failure = callback; },
    off(name) { assert.equal(name, 'error'); failure = undefined; },
  };
  const session = {
    activate: record('activate'), setExtras: record('extras'),
    setAVMetadata: record('metadata'), setAVPlaybackState: record('state'),
    deactivate: record('deactivate'), destroy: record('destroy'), stopCasting: record('stop'),
    on(name, callback) { assert.equal(name, 'outputDeviceChange'); output = callback; },
    off(name) { assert.equal(name, 'outputDeviceChange'); output = undefined; },
    async getAVCastController() {
      await options.onController?.();
      return options.missing ? null : controller;
    },
  };
  const stat = {
    isDirectory: () => true, isSymbolicLink: () => !!options.link, isFile: () => true, ino: 77, dev: 23,
  };
  const Plugin = runInNewContext(script + '\nSuperXdAnimeCastPlugin', {
    deviceInfo: { sdkApiVersion: options.api ?? 14 },
    SuperXdHostState: { getInstance: () => ({
      getAbilityContext: () => options.noContext ? null : context, isForeground: () => !options.background,
      addBackgroundListener(listener) { background = listener; },
      removeBackgroundListener(listener) { assert.equal(background, listener); background = undefined; },
    }) },
    AVCastPickerState: { STATE_DISAPPEARING: 1 },
    avSession: {
      async createAVSession(ability, tag, type) {
        assert.equal(ability, context);
        assert.equal(type, 'video');
        await record('create')(tag);
        return session;
      },
      AVCastPickerHelper: class {
        constructor(ability) { assert.equal(ability, context); }
        select = record('select');
        on(name, listener) { assert.equal(name, 'pickerStateChange'); picker = listener; }
        off(name) { assert.equal(name, 'pickerStateChange'); picker = undefined; }
      },
      PlaybackState: { PLAYBACK_STATE_PLAY: 2, PLAYBACK_STATE_PAUSE: 3 },
      ConnectionState: { STATE_CONNECTED: 1, STATE_CONNECTING: 0 },
      AVCastCategory: { CATEGORY_REMOTE: 1 },
    },
    media: { PlaybackSpeed: { SPEED_FORWARD_1_50_X: 6 } },
    fileIo: {
      OpenMode: { READ_ONLY: 1, NOFOLLOW: 8 },
      lstatSync: () => stat, statSync: () => stat,
      openSync(path, mode) {
        assert.equal(path, offline);
        assert.equal(mode, 9);
        return { fd: 98 };
      },
      closeSync(file) { calls.push(['close', file.fd]); },
    },
    MethodChannel: class {
      constructor(_messenger, name) { assert.equal(name, 'superxd/anime_cast'); }
      setMethodCallHandler(listener) { handler = listener; }
      invokeMethod(name, value) { events.push([name, value]); }
    },
    canIUse: () => !options.noCast, hilog: { warn() {} }, nativeErrorCode: () => -1,
    setTimeout: (callback, delay) => setTimeout(callback, delay).unref(), clearTimeout,
  });
  const plugin = new Plugin();
  plugin.onAttachedToEngine({ getBinaryMessenger() {}, getApplicationContext: () => ({ filesDir }) });
  const invoke = (method, args = {}) => new Promise(resolve => {
    const input = { ...sample, ...args };
    handler.onMethodCall({ method, argument: key => input[key] }, {
      success: resolve, notImplemented: () => resolve('unknown'),
    });
  });
  return {
    invoke, events, plugin, calls,
    all: name => calls.filter(([method]) => method === name).map(([, value]) => value),
    output: (state = 1, castCategory = 1) => {
      output(state, { devices: [{ castCategory }] });
      return plugin.pending;
    },
    error: () => { failure(); return plugin.pending; },
    dismiss: () => picker(1),
    background: () => { options.background = true; background(); },
    detached: () => !handler && !output && !failure && !picker && !background,
  };
};

test('前台插件注册、API 14 守卫、后台与能力缺失拒绝弹窗', async () => {
  assert.match(read('entryability/EntryAbility'), /plugins\.add\(new SuperXdAnimeCastPlugin\(\)\)/);
  assert.match(source, /avSession \} from '@kit.AVSessionKit'/);
  for (const options of [{ api: 13 }, { noCast: true }, { background: true }, { noContext: true }]) {
    const mock = setup(options);
    assert.equal(await mock.invoke('openCastPicker'), options.background || options.noContext ? 'failed' : 'unsupported');
    assert.equal(mock.calls.length, 0);
    assert.equal(await mock.invoke('unknown'), 'unknown');
  }
});

test('同步元数据与状态，只在远端连接后发送媒体和播放控制', async () => {
  const mock = setup();
  assert.equal(await mock.invoke('updatePlayback'), 'ok');
  assert.deepEqual(mock.all('metadata'), [{ assetId: 'anime:1', title: '测试番', subtitle: '第 1 集', duration: 120000 }]);
  assert.deepEqual(mock.all('extras'), [{ requireAbilityList: ['url-cast'] }]);
  const state = mock.all('state')[0];
  assert.equal(state.state, 2);
  assert.equal(state.position.elapsedTime, 3000);
  assert.ok(state.position.updateTime > 0);
  assert.equal(JSON.stringify(mock.calls).includes(lease), false);
  await mock.output();
  assert.equal(await mock.invoke('openCastPicker'), 'ok');
  assert.deepEqual(mock.all('select'), [{ sessionType: 'video' }]);
  assert.equal(mock.all('activate').length, 1);
  await mock.output(0);
  mock.dismiss();
  assert.equal(mock.all('start').length, 0);
  await mock.output();
  assert.equal(mock.all('start')[0].description.mediaUri, lease);
  assert.equal(mock.all('start')[0].description.mediaType, 'VIDEO');
  assert.deepEqual(mock.all('prepare'), mock.all('start'));
  assert.equal(mock.all('start')[0].description.startPosition, 3000);
  await mock.invoke('updatePlayback', { position: 3400 });
  assert.equal(mock.all('command').length, 0);
  await mock.invoke('updatePlayback', { playing: false, position: 10000, rate: 1.5 });
  assert.equal(mock.all('state').at(-1).state, 3);
  assert.equal(mock.all('state').at(-1).speed, 1.5);
  await mock.invoke('updatePlayback', { position: 10000, rate: 1.5 });
  assert.deepEqual(mock.all('command'), [
    { command: 'seek', parameter: 10000 }, { command: 'pause' },
    { command: 'setSpeed', parameter: 6 }, { command: 'play' },
  ]);
  const url = 'https://cdn.example.org/video.mp4';
  await mock.invoke('updatePlayback', { url, assetId: 'anime:2' });
  assert.equal(mock.all('start').length, 1);
  assert.equal(mock.all('stop').length, 1);
  assert.deepEqual(mock.events, [['casting', 1], ['castEnded', 1]]);
  assert.equal(mock.all('metadata').length, 2);
  await mock.invoke('openCastPicker', { url, assetId: 'anime:2' });
  await mock.output();
  assert.equal(mock.all('start').at(-1).description.mediaUri, url);
  await mock.output(1, 0);
  assert.deepEqual(mock.events.at(-1), ['castEnded', 1]);
});

test('切集、同集换源或换页时终止旧投屏，晚到连接不传新地址', async () => {
  for (const change of [{ assetId: 'anime:2' }, { url: offline }, { sessionId: 2 }]) {
    for (const active of [false, true]) {
      const mock = setup();
      await mock.invoke('openCastPicker');
      if (active) await mock.output();
      assert.equal(await mock.invoke('updatePlayback', change), 'ok');
      await mock.output();
      assert.equal(mock.all('start').length, active ? 1 : 0);
      assert.equal(mock.all('stop').length, active ? 1 : 0);
      await mock.invoke('dispose', change);
    }
  }
});

test('取消选择、进入后台或控制器返回前切集会撤销投屏授权', async () => {
  for (const method of ['dismiss', 'background']) {
    const mock = setup();
    await mock.invoke('openCastPicker');
    mock[method]();
    await mock.output();
    assert.equal(mock.all('prepare').length, 0);
  }
  let update;
  const mock = setup({ onController() { update = mock.invoke('updatePlayback', { assetId: 'anime:2' }); } });
  await mock.invoke('openCastPicker');
  await mock.output();
  await update;
  assert.equal(mock.all('prepare').length, 0);
});

test('拒绝越界来源、私密元数据与非法播放参数', async () => {
  const mock = setup();
  const invalid = [
    'custom://speaker', 'http://example.org/media', 'https://127.0.0.1/a', 'https://router.local/a',
    'https://user@cdn.example.org/a', 'https://cdn.example.org/../a', 'https://cdn.example.org/a?token=x',
    'https://cdn.example.org/a#secret', 'https://cdn.example.org:99999/a', 'https://localhost/a',
    lease.replace('50001', '65536'), lease + '?key=value', lease.replace('0.m3u8', '1.key'),
    'file:///etc/passwd', 'file://' + offline, 'file://' + offline.replace('video.mp4', '../video.mp4'), offline + '\n',
  ];
  for (const args of [
    ...invalid.map(url => ({ url })), { title: 'cookie: x' }, { title: 'https://private.example/path' },
    { assetId: 'Token' }, { subtitle: 'Authorization' }, { duration: -1 }, { position: 0.5 },
    { sessionId: 0 }, { rate: NaN }, { playing: 'true' },
  ]) assert.equal(await mock.invoke('openCastPicker', args), 'failed');
  assert.equal(mock.calls.length, 0);
  assert.equal(await setup({ link: true }).invoke('openCastPicker', { url: offline, mediaUri }), 'failed');
});

test('离线播放同步无需租约，只有有效 MP4 根租约能启用投屏，取消后通知释放', async () => {
  const mock = setup();
  assert.equal(await mock.invoke('updatePlayback', { url: offline }), 'ok');
  for (const value of [
    undefined, offline, 'file://' + offline, 'https://media.example.org/a.mp4', lease,
    mediaUri + '?token=fixture', mediaUri.replace('0.mp4', '1.mp4'), mediaUri.replace(':50001', ':65536'),
  ]) {
    assert.equal(await mock.invoke('openCastPicker', { url: offline, mediaUri: value }), 'failed');
  }
  assert.equal(mock.all('select').length, 0);
  assert.equal(await mock.invoke('openCastPicker', { url: offline, mediaUri }), 'ok');
  mock.dismiss();
  await mock.output();
  assert.deepEqual(mock.events, [['castEnded', 1]]);
  assert.equal(mock.all('prepare').length, 0);
  await mock.invoke('dispose');
});

test('离线投屏发送只读描述符及受控回环，切换与引擎卸载均清理，迟到的旧页请求无效', async () => {
  const mock = setup();
  assert.equal(await mock.invoke('openCastPicker', { url: offline, mediaUri }), 'ok');
  assert.equal(await mock.invoke('updatePlayback', { url: offline }), 'ok');
  await mock.output();
  const description = mock.all('start')[0].description;
  assert.deepEqual(mock.calls.slice(-2).map(([method]) => method), ['prepare', 'start']);
  assert.deepEqual(mock.all('prepare')[0].description, description);
  assert.deepEqual(description.fdSrc, { fd: 98 });
  assert.equal(description.mediaUri, mediaUri);
  assert.ok(!JSON.stringify(mock.calls).includes(filesDir));
  assert.equal(await mock.invoke('openCastPicker', { sessionId: 2, url: offline, mediaUri }), 'ok');
  await mock.output();
  assert.equal(await mock.invoke('dispose'), 'ok');
  assert.equal(await mock.invoke('updatePlayback'), 'failed');
  assert.equal(mock.all('destroy').length, 1);
  mock.plugin.onDetachedFromEngine();
  await mock.plugin.pending;
  assert.ok(mock.detached());
  assert.equal(mock.all('stop').length, 2);
  assert.equal(mock.all('destroy').length, 2);
  assert.deepEqual(mock.all('close'), [98, 98]);
});

test('离线投屏 prepare 拒绝后不启动、不泄漏路径，关闭时归还描述符', async () => {
  const mock = setup({ fail: 'prepare' });
  assert.equal(await mock.invoke('openCastPicker', { url: offline, mediaUri }), 'ok');
  await mock.output();
  assert.deepEqual(mock.all('prepare')[0].description.fdSrc, { fd: 98 });
  assert.equal(mock.all('start').length, 0);
  assert.deepEqual(mock.events, [['castFailed', 1]]);
  assert.equal(await mock.invoke('dispose'), 'ok');
  assert.deepEqual(mock.all('close'), [98]);
  assert.ok(!JSON.stringify(mock.calls).includes(filesDir));
});

test('创建与选择失败释放会话，远端控制器空值、投播异常和异步失败回报', async () => {
  for (const fail of ['activate', 'select', 'extras', 'metadata', 'state']) {
    const mock = setup({ fail });
    assert.equal(await mock.invoke('openCastPicker', { url: offline, mediaUri }), 'failed');
    assert.equal(mock.all('destroy').length, 1);
    assert.deepEqual(mock.all('close'), [98]);
  }
  for (const options of [{ missing: true }, { fail: 'start' }, { fail: 'deactivate' }]) {
    const mock = setup(options);
    assert.equal(await mock.invoke('openCastPicker'), 'ok');
    await mock.output();
    if (options.fail === 'deactivate') await mock.error();
    assert.deepEqual(mock.events.at(-1), ['castFailed', 1]);
    assert.equal(await mock.invoke('dispose'), 'ok');
    assert.equal(await mock.invoke('updatePlayback'), 'failed');
    assert.equal(mock.all('destroy').length, 1);
  }
});
