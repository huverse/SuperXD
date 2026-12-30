import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { test } from 'node:test';
import { runInNewContext } from 'node:vm';

const read = path => readFileSync(new URL('../../ohos/entry/src/main/ets/' + path, import.meta.url), 'utf8');
const script = stripTypeScriptTypes(['NativeError', 'SuperXdAnimeMediaPlugin']
  .map(name => read('plugins/' + name + '.ets')).join('\n').replace(/^import [^;]+;/gm, '').replace(/^export /gm, ''));
const filesDir = '/private/files';
const download = filesDir + '/toolbox/anime/downloads/' + 'a'.repeat(64);
const offline = download + '/video.mp4';
const lease = 'http://127.0.0.1:35555/' + 'a'.repeat(22) + '/' + 'b'.repeat(22) + '/0.mp4';
const failure = code => Object.assign(new Error('private ' + lease), { code });
const ready = () => new Promise(resolve => setImmediate(resolve));

const setup = ({ api = 18, configure = () => {}, link, changed = false, creating } = {}) => {
  const players = [], textures = [], opened = [], closed = [], events = [], errors = [], logs = [];
  const timers = new Map();
  const unavailable = [];
  let sequence = 0, handler, stream;
  const textureRegistry = {
    getTextureId: () => textures.length + 1,
    registerTexture(textureId) {
      const texture = {
        getTextureId: () => textureId,
        getSurfaceId: () => textureId + 100,
        releases: 0,
        release() { this.releases++; },
      };
      textures.push(texture);
      return texture;
    },
  };
  const fileIo = {
    OpenMode: { READ_ONLY: 0, NOFOLLOW: 0o400000 },
    lstatSync: path => ({
      isSymbolicLink: () => link === path,
      isDirectory: () => link !== path && path !== offline,
      isFile: () => link !== path && path === offline,
      ino: 20, size: 5000,
    }),
    statSync: () => ({ ...fileIo.lstatSync(offline), ino: changed ? 21 : 20 }),
    openSync(path, mode) {
      opened.push({ path, mode });
      return { fd: 10 + opened.length };
    },
    closeSync(file) { closed.push(file.fd); },
  };
  const media = {
    MediaType: { MEDIA_TYPE_AUD: 0 },
    MediaDescriptionKey: { MD_KEY_TRACK_TYPE: 'track_type', MD_KEY_TRACK_INDEX: 'track_index', MD_KEY_LANGUAGE: 'language' },
    PlaybackSpeed: {
      SPEED_FORWARD_0_75_X: 0, SPEED_FORWARD_1_00_X: 1, SPEED_FORWARD_1_25_X: 2,
      SPEED_FORWARD_1_75_X: 3, SPEED_FORWARD_2_00_X: 4, SPEED_FORWARD_0_50_X: 5,
      SPEED_FORWARD_1_50_X: 6, SPEED_FORWARD_3_00_X: 7, SPEED_FORWARD_0_25_X: 8,
      SPEED_FORWARD_0_125_X: 9,
    },
    BufferingInfoType: { BUFFERING_START: 1, BUFFERING_END: 2 },
    SeekMode: { SEEK_CLOSEST: 3 },
    createMediaSourceWithUrl: url => ({ url }),
    createMediaSourceWithFd(descriptor) {
      if (api < 26) unavailable.push('createMediaSourceWithFd');
      return { fd: descriptor.fd };
    },
    async createAVPlayer() {
      const listeners = new Map();
      const player = {
        listeners, state: 'idle', duration: 120000, currentTime: 0, width: 640, height: 360,
        switches: [], sizes: [], releases: 0,
        on(name, callback) {
          if (api < 18 && name === 'superResolutionChanged') unavailable.push(name);
          listeners.set(name, callback);
        },
        off(name) { listeners.delete(name); },
        emit(name, ...values) { listeners.get(name)?.(...values); },
        change(state) { this.state = state; this.emit('stateChange', state, 0); },
        set url(value) { this.source = { url: value }; this.change('initialized'); },
        async setMediaSource(source, strategy) {
          this.source = source;
          this.strategy = structuredClone(strategy);
          this.change('initialized');
        },
        async setPlaybackStrategy(strategy) {
          this.strategyState = this.state;
          this.strategy = structuredClone(strategy);
        },
        async prepare() { this.surfaceAtPrepare = this.surfaceId; this.change('prepared'); },
        async getTrackDescription() {
          return [{ track_type: 1, track_index: 0 }, { track_type: 0, track_index: 1, language: 'zh' }];
        },
        async getSelectedTracks() { return [1]; },
        async play() { this.change('playing'); },
        async pause() { this.change('paused'); },
        seek(position) { this.currentTime = position; this.emit('timeUpdate', position); },
        setVolume(volume) { this.volume = volume; },
        setSpeed(speed) { this.speed = speed; },
        setPlaybackRate(rate) {
          if (api < 20) unavailable.push('setPlaybackRate');
          this.rate = rate;
        },
        async selectTrack(index) { this.track = index; },
        async setSuperResolution(enabled) {
          if (api < 18) unavailable.push('setSuperResolution');
          this.switches.push(enabled);
          this.emit('superResolutionChanged', enabled);
        },
        async setVideoWindowSize(width, height) {
          if (api < 18) unavailable.push('setVideoWindowSize');
          this.sizes.push([width, height]);
        },
        async release() { this.releases++; this.change('released'); },
      };
      players.push(player);
      configure(player, players.length);
      if (creating) await creating;
      return player;
    },
  };
  const Plugin = runInNewContext(script + '\nSuperXdAnimeMediaPlugin', {
    media, deviceInfo: { sdkApiVersion: api }, fileIo, hilog: { warn: (...args) => logs.push(args) },
    MethodChannel: class {
      constructor(_messenger, name) { assert.equal(name, 'superxd/anime_ohos_media'); }
      setMethodCallHandler(value) { handler = value; }
    },
    EventChannel: class {
      constructor(_messenger, name) { assert.equal(name, 'superxd/anime_ohos_media/events'); }
      setStreamHandler(value) {
        assert.ok(value);
        stream = value;
      }
    },
    setTimeout(callback, delay) { timers.set(++sequence, { callback, delay }); return sequence; },
    clearTimeout(id) { timers.delete(id); },
  });
  const plugin = new Plugin();
  const binding = {
    getBinaryMessenger() {
      return {
        setMessageHandler(name, value) {
          assert.equal(name, 'superxd/anime_ohos_media/events');
          stream = value;
        },
      };
    },
    getTextureRegistry: () => textureRegistry,
    getApplicationContext: () => ({ filesDir }),
  };
  plugin.onAttachedToEngine(binding);
  stream.onListen(null, { success: event => events.push(structuredClone(event)) });
  const call = (method, args = {}) => new Promise((resolve, reject) => {
    const parameters = { id: 1, ...args };
    handler.onMethodCall({ method, args: parameters, argument: key => parameters[key] }, {
      success: value => resolve(structuredClone(value)),
      error(code, message, details) {
        errors.push({ code, message, details });
        reject(new Error(code));
      },
      notImplemented: () => reject(new Error('notImplemented')),
    });
  });
  const create = (url = lease, id = 1) => call('create', { url, id });
  const detach = async () => {
    plugin.onDetachedFromEngine(binding);
    await ready();
    assert.equal(handler, null);
    assert.equal(stream, null);
  };
  const check = () => {
    assert.deepEqual(unavailable, []);
    for (const player of players) assert.equal(player.releases, 1);
    for (const texture of textures) assert.equal(texture.releases, 1);
    assert.deepEqual([...closed].sort(), opened.map((_, index) => 11 + index).sort());
    assert.equal(timers.size, 0);
    for (const error of errors) assert.equal(error.details, null);
    assert.doesNotMatch(JSON.stringify({ events, errors, logs }), /127\.0\.0\.1|private|aaaaaaaaaaaaaaaaaaaaaa/);
  };
  return { call, create, detach, check, players, textures, opened, events, timers, stream };
};

test('前台宿主注册动漫 AVPlayer 桥', () => {
  const entry = read('entryability/EntryAbility.ets');
  assert.match(entry, /plugins\.add\(new SuperXdAnimeMediaPlugin\(\)\)/);
});

test('API 18 和 19 回传离散档位的倍速，API 20 起回传连续倍速', async () => {
  for (const api of [18, 19, 20, 26]) {
    const bridge = setup({ api });
    await bridge.create();
    const [player] = bridge.players;
    for (const [rate, speed, appliedRate] of [
      [0.125, 9, 0.125], [0.1875, 8, 0.25], [0.5, 5, 0.5], [0.75, 0, 0.75],
      [0.95, 1, 1], [1.05, 1, 1], [1.25, 2, 1.25], [1.5, 6, 1.5], [1.75, 3, 1.75],
      [2.49, 4, 2], [2.5, 7, 3], [4, 7, 3],
    ]) {
      const reply = await bridge.call('setRate', { rate });
      assert.deepEqual(reply, { appliedRate: api < 20 ? appliedRate : rate });
      assert.equal(player.speed, api < 20 ? speed : undefined);
      assert.equal(player.rate, api < 20 ? undefined : rate);
    }
    for (const rate of [0, Number.NaN, 4.01]) {
      await assert.rejects(bridge.call('setRate', { rate }));
    }
    player[api < 20 ? 'setSpeed' : 'setPlaybackRate'] = () => { throw failure(5400102); };
    await assert.rejects(bridge.call('setRate', { rate: 1.25 }));
    await bridge.detach();
    bridge.check();
  }
});

test('API 18 在准备前绑定独立纹理并开启超分，开关、窗口尺寸与系统自动关闭事件回传', async () => {
  const bridge = setup();
  const result = await bridge.create();
  const [player] = bridge.players;
  assert.equal(result.textureId, 1);
  assert.equal(result.duration, 120000);
  assert.equal(result.superResolutionSupported, true);
  assert.equal(player.surfaceAtPrepare, '101');
  assert.equal(player.source.url, lease);
  assert.equal(player.strategy.showFirstFrameOnPrepare, true);
  assert.equal(player.strategy.enableSuperResolution, true);
  await bridge.call('setVideoWindowSize', { width: 1280, height: 720 });
  await bridge.call('setVideoWindowSize', { width: 4096, height: 200 });
  assert.deepEqual(player.sizes, [[1280, 720], [1920, 320]]);
  for (const enabled of [false, true]) {
    await bridge.call('setSuperResolution', { enabled });
    assert.equal(bridge.events.at(-1).superResolutionEnabled, enabled);
  }
  assert.deepEqual(player.switches, [false, true]);
  player.emit('superResolutionChanged', false);
  assert.equal(bridge.events.at(-1).superResolutionEnabled, false);
  assert.ok(bridge.events.every(event => event.id === 1));
  await bridge.call('dispose');
  bridge.check();
});

test('API 17 完全不访问超分接口，普通播放、时间轴、音轨和旧版倍速可用', async () => {
  const bridge = setup({ api: 17 });
  const result = await bridge.create();
  const [player] = bridge.players;
  assert.equal(result.superResolutionSupported, false);
  assert.equal(player.strategy.showFirstFrameOnPrepare, true);
  assert.ok(!('enableSuperResolution' in player.strategy));
  assert.deepEqual(result.audioTracks.map(track => track.index), [1]);
  assert.equal(result.audioTracks[0].selected, true);
  await bridge.call('setSuperResolution', { enabled: true });
  await bridge.call('setVideoWindowSize', { width: 1280, height: 720 });
  await bridge.call('play');
  assert.equal(bridge.events.at(-1).playing, true);
  await bridge.call('seek', { position: 45000 });
  assert.equal(bridge.events.at(-1).position, 45000);
  await bridge.call('setRate', { rate: 1.5 });
  await bridge.call('setVolume', { volume: 0.4 });
  await bridge.call('selectAudioTrack', { index: 1 });
  assert.equal(player.speed, 6);
  assert.equal(player.volume, 0.4);
  assert.equal(player.track, 1);
  player.emit('trackChange', 1, true);
  assert.equal(bridge.events.at(-1).audioTracks[0].selected, true);
  await bridge.call('pause');
  assert.equal(bridge.events.at(-1).playing, false);
  await bridge.call('dispose');
  bridge.check();
});

test('初始化超分遇 801 或 5400102 时释放旧播放器，仅重建一次普通播放器', async () => {
  for (const code of [801, 5400102]) {
    const bridge = setup({ configure(player, order) {
      if (order === 1) player.setMediaSource = async () => { throw failure(code); };
    } });
    const result = await bridge.create();
    assert.equal(result.superResolutionSupported, false);
    assert.equal(bridge.players.length, 2);
    assert.equal(bridge.players[0].releases, 1);
    assert.ok(!bridge.players[1].strategy.enableSuperResolution);
    await bridge.call('play');
    await bridge.detach();
    bridge.check();
  }
});

test('运行中切换超分或调整窗口不受支持时降级且继续播放', async () => {
  for (const [method, code] of [['setSuperResolution', 801], ['setVideoWindowSize', 5400102],
    ['setSuperResolution', 5410003], ['setVideoWindowSize', 5410004]]) {
    const bridge = setup();
    await bridge.create();
    const [player] = bridge.players;
    player[method] = async () => { throw failure(code); };
    await bridge.call(method, { enabled: true, width: 1280, height: 720 });
    const status = bridge.events.at(-1);
    assert.equal(status.superResolutionSupported, false);
    assert.equal(status.superResolutionEnabled, false);
    await bridge.call('play');
    assert.equal(player.state, 'playing');
    await bridge.detach();
    bridge.check();
  }
});

test('播放中的非致命错误不改变播放状态或超分能力，仍可正常暂停', async () => {
  const bridge = setup();
  await bridge.create();
  const [player] = bridge.players;
  await bridge.call('play');
  for (const code of [5411003, 5400103, 5400102, 801]) {
    player.emit('error', failure(code));
    assert.equal(bridge.events.at(-1).playing, true);
    assert.equal(player.releases, 0);
  }
  assert.ok(!bridge.events.some(event => event.error || event.superResolutionSupported === false));
  await bridge.call('pause');
  assert.equal(player.state, 'paused');
  await bridge.detach();
  bridge.check();
});

test('未拒绝超分的普通终止错误只回收一次，迟到的播放和错误事件失效', async () => {
  for (const code of [801, 5400102, 5411003]) {
    const bridge = setup();
    await bridge.create(offline);
    const [player] = bridge.players;
    await bridge.call('play');
    await bridge.call('setSuperResolution', { enabled: true });
    player.change('error');
    player.emit('error', failure(code));
    await ready();
    assert.equal(player.releases, 1);
    assert.equal(bridge.players.length, 1);
    player.change('playing');
    player.emit('error', failure(code));
    assert.equal(bridge.events.filter(event => event.error).length, 1);
    assert.equal(bridge.events.at(-1).playing, false);
    await assert.rejects(bridge.call('play'));
    await bridge.detach();
    bridge.check();
  }
});

test('超分命令拒绝后不匹配或过期的错误不触发重播', async () => {
  for (const reason of ['different', 'expired', 'missing', 'warningOnly', 'interrupted']) {
    const bridge = setup();
    await bridge.create();
    const [player] = bridge.players;
    await bridge.call('play');
    player.setSuperResolution = async () => { throw failure(801); };
    await bridge.call('setSuperResolution', { enabled: true });
    if (reason === 'expired') {
      const [timer] = bridge.timers.values();
      assert.ok(timer.delay > 0 && timer.delay < 1000);
      timer.callback();
    }
    if (reason === 'interrupted') player.emit('error', failure(5411003));
    if (reason === 'warningOnly') player.emit('error', failure(801));
    player.change('error');
    if (reason === 'missing' || reason === 'warningOnly') {
      const [timer] = bridge.timers.values();
      timer.callback();
    } else {
      player.emit('error', failure(reason === 'different' ? 5400102 : 801));
    }
    await ready();
    assert.equal(bridge.players.length, 1);
    assert.equal(player.releases, 1);
    assert.equal(bridge.events.filter(event => event.error).length, 1);
    await bridge.detach();
    bridge.check();
  }
});

test('超分拒绝后的同码播放告警不能匹配随后到达的 IO、网络或格式终止错误', async () => {
  for (const [rejected, fatal] of [[801, 5400103], [5400102, 5411003], [5410003, 5400106], [5410004, 5400104]]) {
    for (const stateFirst of [true, false]) {
      const bridge = setup();
      await bridge.create();
      await bridge.call('play');
      const [player] = bridge.players;
      player.setSuperResolution = async () => { throw failure(rejected); };
      await bridge.call('setSuperResolution', { enabled: true });
      player.emit('error', failure(rejected));
      assert.equal(player.state, 'playing');
      assert.equal(bridge.events.at(-1).superResolutionSupported, false);
      if (stateFirst) player.change('error');
      else player.emit('error', failure(fatal));
      await ready();
      if (stateFirst) player.emit('error', failure(fatal));
      else player.change('error');
      await ready();
      assert.equal(bridge.players.length, 1);
      assert.equal(player.releases, 1);
      assert.equal(bridge.events.filter(event => event.error).length, 1);
      assert.equal(bridge.events.at(-1).playing, false);
      await bridge.detach();
      bridge.check();
    }
  }
});

test('超分命令与硬件终止错误匹配时重建普通播放，沿用纹理并恢复进度、倍速和音量', async () => {
  for (const code of [801, 5400102]) {
    const bridge = setup();
    await bridge.create(lease.replace('.mp4', '.m3u8'));
    const [first] = bridge.players;
    await bridge.call('play');
    await bridge.call('setRate', { rate: 1.5 });
    await bridge.call('setVolume', { volume: 0.6 });
    first.emit('timeUpdate', 67300);
    first.setVideoWindowSize = async () => {
      first.change('error');
      first.emit('error', failure(code));
      throw failure(code);
    };
    await bridge.call('setVideoWindowSize', { width: 1280, height: 720 });
    await ready();
    const second = bridge.players[1];
    assert.equal(first.releases, 1);
    assert.equal(second.surfaceAtPrepare, first.surfaceAtPrepare);
    assert.ok(!second.strategy.enableSuperResolution);
    assert.equal(second.currentTime, 67300);
    assert.equal(second.speed, 6);
    assert.equal(second.volume, 0.6);
    assert.equal(second.state, 'playing');
    assert.ok(bridge.events.some(event => event.superResolutionSupported === false));
    assert.ok(!bridge.events.some(event => event.error));
    second.change('error');
    second.emit('error', failure(5400103));
    assert.equal(second.releases, 1);
    assert.equal(bridge.events.at(-1).error, true);
    await bridge.detach();
    bridge.check();
  }
});

test('重建中普通播放器准备失败立即回收并只报告一次终止错误', async () => {
  const bridge = setup({ configure(player, order) {
    if (order === 2) player.prepare = async () => { throw failure(5400103); };
  } });
  await bridge.create(offline);
  await bridge.call('play');
  const [first] = bridge.players;
  first.setSuperResolution = async () => { throw failure(5410003); };
  await bridge.call('setSuperResolution', { enabled: true });
  first.change('error');
  first.emit('error', failure(5410003));
  await ready();
  assert.equal(bridge.players.length, 2);
  assert.equal(bridge.players[1].releases, 1);
  assert.equal(bridge.events.filter(event => event.error).length, 1);
  await bridge.detach();
  bridge.check();
});

test('超分开关拒绝后，终止错误码与状态回调异步到达的两种顺序均只重建一次普通播放器', async () => {
  for (const code of [801, 5400102, 5410003, 5410004]) {
    for (const stateFirst of [true, false]) {
      const bridge = setup();
      await bridge.create();
      await bridge.call('play');
      const [first] = bridge.players;
      first.setSuperResolution = async () => { throw failure(code); };
      await bridge.call('setSuperResolution', { enabled: true });
      assert.equal(bridge.events.at(-1).superResolutionSupported, false);
      assert.equal(bridge.players.length, 1);
      first.emit('timeUpdate', 32000);
      // 即便 stateChange 回调迟到，终止错误发生时 AVPlayer.state 也应为 error。
      first.state = 'error';
      if (stateFirst) first.emit('stateChange', 'error', 0);
      else first.emit('error', failure(code));
      await ready();
      if (stateFirst) first.emit('error', failure(code));
      else first.emit('stateChange', 'error', 0);
      await ready();
      assert.equal(bridge.players.length, 2);
      const second = bridge.players[1];
      assert.equal(first.releases, 1);
      assert.equal(second.currentTime, 32000);
      assert.equal(second.state, 'playing');
      assert.ok(!second.strategy.enableSuperResolution);
      assert.ok(!bridge.events.some(event => event.error));
      second.change('error');
      second.emit('error', failure(code));
      await ready();
      assert.equal(bridge.players.length, 2);
      assert.equal(bridge.events.at(-1).error, true);
      await bridge.detach();
      bridge.check();
    }
  }
});

test('超分重建期间播放又退后台，旧播放不能在重建后执行', async () => {
  const rebuild = Promise.withResolvers();
  let plays = 0;
  const bridge = setup({ configure(player, order) {
    if (order !== 2) return;
    player.prepare = async () => {
      await rebuild.promise;
      player.change('prepared');
    };
    player.play = async () => {
      plays++;
      player.change('playing');
    };
  } });
  await bridge.create();
  await bridge.call('play');
  const [first] = bridge.players;
  first.setSuperResolution = async () => { throw failure(5410003); };
  await bridge.call('setSuperResolution', { enabled: true });
  first.change('error');
  first.emit('error', failure(5410003));
  await ready();
  assert.equal(bridge.players.length, 2);
  const play = bridge.call('play');
  const pause = bridge.call('pause');
  rebuild.resolve();
  await Promise.all([play, pause]);
  assert.equal(plays, 0);
  assert.equal(bridge.players[1].state, 'prepared');
  assert.equal(bridge.events.at(-1).playing, false);
  await bridge.detach();
  bridge.check();
});

test('播放回执超时后退后台，迟到的原生起播立即暂停', async () => {
  const bridge = setup();
  await bridge.create();
  const [player] = bridge.players;
  const receipt = Promise.withResolvers();
  player.play = async () => {
    await receipt.promise;
    player.state = 'playing';
  };
  const play = bridge.call('play');
  assert.equal(await Promise.race([play, ready().then(() => 'timeout')]), 'timeout');
  await bridge.call('pause');
  receipt.resolve();
  await play;
  assert.equal(player.state, 'paused');
  assert.equal(bridge.events.at(-1).playing, false);
  await bridge.detach();
  bridge.check();
});

test('先收到播放回执再暂停，异步 playing 不得恢复播放或广播起播', async () => {
  const bridge = setup();
  const metadata = await bridge.create();
  assert.equal(metadata.renderedFrame, false);
  const [player] = bridge.players;
  player.emit('startRenderFrame');
  assert.equal(bridge.events.at(-1).renderedFrame, true);
  player.play = async () => {};
  await bridge.call('play');
  await bridge.call('pause');
  player.change('playing');
  await ready();
  assert.equal(player.state, 'paused');
  assert.equal(bridge.events.at(-1).playing, false);
  assert.ok(!bridge.events.some(event => event.playing));
  await bridge.detach();
  bridge.check();
});

test('准备阶段送显片头后非零跳转，带位置戳区分迟到旧帧与目标首帧', async () => {
  const bridge = setup({ configure(player) {
    const prepare = player.prepare.bind(player);
    player.prepare = async () => {
      await prepare();
      player.emit('startRenderFrame');
    };
    player.seek = () => {};
  } });
  const metadata = await bridge.create();
  assert.equal(metadata.renderedFrame, true);
  assert.equal(metadata.renderedPosition, 0);
  const [player] = bridge.players;
  await bridge.call('seek', { position: 45000 });
  assert.equal(bridge.events.at(-1).renderedFrame, false);
  assert.equal(bridge.events.at(-1).renderedPosition, null);
  // 极端乱序 1：seekDone 落在 100ms 后收到迟到片头帧，位置戳记录为 100ms 而非后续 45000ms。
  player.currentTime = 100;
  player.emit('seekDone', 45000);
  player.emit('startRenderFrame');
  assert.equal(bridge.events.at(-1).renderedFrame, true);
  assert.equal(bridge.events.at(-1).renderedPosition, 100);
  // 极端乱序 2：timeUpdate(45000) 早于 seekDone 到达并触发新首帧，立即记录 45000ms 不吞帧。
  player.emit('timeUpdate', 45000);
  player.emit('startRenderFrame');
  assert.equal(bridge.events.at(-1).renderedFrame, true);
  assert.equal(bridge.events.at(-1).renderedPosition, 45000);
  await bridge.detach();
  bridge.check();
});

test('超分失效等待错误码时暂停，普通播放器重建后保持暂停', async () => {
  const bridge = setup();
  await bridge.create();
  await bridge.call('play');
  const [first] = bridge.players;
  first.setSuperResolution = async () => { throw failure(5410003); };
  await bridge.call('setSuperResolution', { enabled: true });
  first.change('error');
  await bridge.call('pause');
  first.emit('error', failure(5410003));
  await ready();
  assert.equal(bridge.players.length, 2);
  assert.equal(bridge.players[1].state, 'prepared');
  assert.equal(bridge.events.at(-1).playing, false);
  await bridge.detach();
  bridge.check();
});

test('非法参数和非音轨索引不下发，失败后当前播放器仍可继续操作', async () => {
  const bridge = setup();
  await bridge.create();
  for (const [method, data] of [
    ['play', { id: 2 }], ['seek', { position: -1 }], ['setRate', { rate: Infinity }],
    ['setVolume', { volume: 1.1 }], ['setSuperResolution', { enabled: 1 }],
    ['setVideoWindowSize', { width: 0, height: 480 }], ['selectAudioTrack', { index: 0 }],
  ]) await assert.rejects(bridge.call(method, data));
  const [player] = bridge.players;
  assert.deepEqual(player.switches, []);
  assert.deepEqual(player.sizes, []);
  assert.equal(player.track, undefined);
  assert.equal(player.volume, undefined);
  await bridge.call('play');
  assert.equal(player.state, 'playing');
  await bridge.detach();
  bridge.check();
});

test('新版倍速、缓冲、画面尺寸和自然完播事件按播放会话派发', async () => {
  const bridge = setup({ api: 20 });
  await bridge.create();
  const [player] = bridge.players;
  await bridge.call('play');
  await bridge.call('setRate', { rate: 1.2 });
  assert.equal(player.rate, 1.2);
  player.emit('bufferingUpdate', 1, 0);
  assert.equal(bridge.events.at(-1).buffering, true);
  player.emit('bufferingUpdate', 2, 100);
  assert.equal(bridge.events.at(-1).buffering, false);
  player.emit('videoSizeChange', 800, 600);
  assert.equal(bridge.events.at(-1).width, 800);
  assert.equal(bridge.events.at(-1).height, 600);
  player.change('completed');
  assert.equal(bridge.events.at(-1).completed, true);
  assert.equal(bridge.events.at(-1).playing, false);
  await bridge.detach();
  bridge.check();
});

test('拒绝非回环租约、注入、直接传入的文件描述符、越界和符号链接', async () => {
  const bridge = setup();
  for (const url of [
    'fd://11', 'https://example.org/movie.mp4', 'http://127.0.0.1:35555/0.mp4',
    lease.replace('35555', '65536'), lease.replace('35555', '0'), lease.replace('127.0.0.1', 'localhost'),
    lease.replace('35555', '35555@evil.example'), lease + '?token=private', lease + '\n',
    'file:///private/other.mp4', 'file://' + download + '/../video.mp4', download + '/%2e%2e/video.mp4',
    lease.replace('0.mp4', '1.ts'), lease.replace('0.mp4', '0.key'),
    download + '/subtitle.srt', download + '/playlist.m3u8', '/other' + offline,
  ]) await assert.rejects(bridge.create(url));
  assert.deepEqual(bridge.opened, []);
  bridge.check();
  for (const link of [filesDir + '/toolbox', download, offline]) {
    const unsafe = setup({ link });
    await assert.rejects(unsafe.create(offline));
    assert.deepEqual(unsafe.opened, []);
    unsafe.check();
  }
  const changed = setup({ changed: true });
  await assert.rejects(changed.create(offline));
  changed.check();
});

test('离线视频只读且不跟随链接，API 26 使用 FD 媒体源，旧版使用内部 fd 地址', async () => {
  for (const api of [17, 18, 26]) {
    const bridge = setup({ api });
    const result = await bridge.create(api === 17 ? offline : 'file://' + offline);
    assert.deepEqual(bridge.opened, [{ path: offline, mode: 0o400000 }]);
    const [player] = bridge.players;
    if (api === 26) assert.equal(player.source.fd, 11);
    else assert.equal(player.source.url, 'fd://11');
    if (api === 18) assert.equal(player.strategyState, 'initialized');
    assert.equal(result.superResolutionSupported, api >= 18);
    if (api >= 18) {
      assert.equal(player.strategy.enableSuperResolution, true);
      assert.equal(player.strategy.showFirstFrameOnPrepare, true);
      await bridge.call('setSuperResolution', { enabled: true });
      assert.equal(bridge.events.at(-1).superResolutionEnabled, true);
    }
    await bridge.call('dispose');
    bridge.check();
  }
});

test('离线超分配置被硬件拒绝后关闭旧文件并用新的只读描述符恢复普通播放', async () => {
  const bridge = setup({ configure(player, order) {
    if (order === 1) player.setPlaybackStrategy = async () => { throw failure(801); };
  } });
  const result = await bridge.create(offline);
  assert.equal(result.superResolutionSupported, false);
  assert.equal(bridge.players[0].releases, 1);
  assert.equal(bridge.players[1].source.url, 'fd://12');
  await bridge.call('play');
  assert.equal(bridge.players[1].state, 'playing');
  await bridge.detach();
  bridge.check();
});

test('准备失败不重试无关错误，回收播放器、私有文件和纹理，回执不泄漏地址', async () => {
  for (const code of [5400103, 5400102, 801]) {
    const bridge = setup({ configure(player) {
      player.prepare = async () => { throw failure(code); };
    } });
    await assert.rejects(bridge.create(offline));
    assert.equal(bridge.players.length, 1);
    bridge.check();
  }
});

test('准备期间的非致命错误不取消打开或降级超分', async () => {
  const bridge = setup({ configure(player) {
    player.prepare = async () => {
      player.emit('error', failure(5400103));
      player.change('prepared');
    };
  } });
  const state = await bridge.create();
  assert.equal(state.superResolutionSupported, true);
  assert.equal(bridge.players.length, 1);
  await bridge.call('play');
  assert.equal(bridge.events.at(-1).playing, true);
  await bridge.detach();
  bridge.check();
});

test('初始化回调迟到时超时回收，窗口和文件不由迟到回调重新启用', async () => {
  const bridge = setup({ configure(player) {
    player.setMediaSource = async () => {};
  } });
  const pending = assert.rejects(bridge.create());
  await ready();
  const [timer] = bridge.timers.values();
  assert.ok(timer.delay > 0);
  const [player] = bridge.players;
  timer.callback();
  await pending;
  player.change('initialized');
  assert.equal(player.surfaceAtPrepare, undefined);
  bridge.check();
});

test('创建中取消后迟到的播放器也被回收', async () => {
  const gate = Promise.withResolvers();
  const bridge = setup({ creating: gate.promise });
  const opening = assert.rejects(bridge.create());
  await ready();
  assert.equal(bridge.players.length, 1);
  const closing = bridge.call('dispose');
  gate.resolve();
  await Promise.all([opening, closing]);
  await ready();
  bridge.check();
});

test('AVPlayer 拒绝释放也要关闭文件和纹理，重复销毁不再释放', async () => {
  const bridge = setup({ configure(player) {
    player.release = async () => { player.releases++; throw failure(5400102); };
  } });
  await bridge.create(offline);
  await bridge.call('dispose');
  await bridge.call('dispose');
  await bridge.detach();
  bridge.check();
});

test('换源并行准备的纹理、事件和释放彼此独立，解绑销毁所有余下资源', async () => {
  const bridge = setup();
  const first = await bridge.create();
  const second = await bridge.create(offline, 2);
  assert.notEqual(first.textureId, second.textureId);
  const [left, right] = bridge.players;
  const stale = left.listeners.get('timeUpdate');
  await bridge.call('dispose');
  const count = bridge.events.length;
  stale(51000);
  assert.equal(bridge.events.length, count);
  right.emit('timeUpdate', 1000);
  assert.equal(bridge.events.at(-1).id, 2);
  bridge.stream.onCancel(null);
  const cancelled = bridge.events.length;
  right.emit('timeUpdate', 2000);
  assert.equal(bridge.events.length, cancelled);
  await bridge.detach();
  bridge.check();
});
