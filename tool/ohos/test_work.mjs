// 运行两份实际 ArkTS，模拟引擎、文件锁和可乱序触发的系统回调。Node 22.13+。
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { test } from 'node:test';
import { runInNewContext } from 'node:vm';

function load(path, name, api) {
  const source = readFileSync(new URL('../../ohos/entry/src/main/ets/' + path + '.ets', import.meta.url), 'utf8');
  const script = stripTypeScriptTypes(source.replace(/^import [^;]+;/gm, '').replace(/^export (default )?/gm, ''));
  return runInNewContext(script + '\n' + name, api);
}
const tick = () => new Promise(resolve => setImmediate(resolve));
const info = () => ({workId: 610100});
function fixture(locks = new Set(), busyCode = 13900010) {
  const timers = new Map(), channels = [], engines = [];
  const app = {filesDir: '/sandbox', getApplicationContext: () => app};
  const binding = {getBinaryMessenger: () => ({}), getApplicationContext: () => app};
  const api = {
    hilog: {info(){}, debug(){}, warn(){}}, nativeErrorCode: e => e.code ?? -1,
    setTimeout(fn, ms) { timers.set(fn, ms); return fn; },
    clearTimeout(fn) { timers.delete(fn); },
    fileIo: {
      OpenMode: {CREATE: 1, READ_WRITE: 2},
      openSync(path) {
        return {tryLock(exclusive) {
          assert.equal(exclusive, true);
          if (locks.has(path)) throw {code: busyCode};
          locks.add(path);
          this.held = path;
        }, unlock(){locks.delete(this.held);}};
      },
      closeSync(file) {file.unlock();},
    },
    MethodChannel: class {
      constructor() { channels.push(this); }
      calls = [];
      setMethodCallHandler(handler) { this.handler = handler; }
      invokeMethod(method, args, reply) { this.calls.push({method, args, reply}); }
    },
  };
  const Plugin = load('plugins/SuperXdBackgroundSyncPlugin', 'SuperXdBackgroundSyncPlugin', {...api});
  const Work = load('work/SuperXdSyncWorkAbility', 'SuperXdSyncWorkAbility', {...api,
    SuperXdBackgroundSyncPlugin: Plugin, LIVE_VIEW_WORK_ID: 2,
    WorkSchedulerExtensionAbility: class {context = {getApplicationContext: () => app};},
    CourseWidgetStore: {getFormIds: () => []}, SuperXdLiveViewPlugin: {async reconcileWithContext(){}},
    GeneratedPluginRegistrant: {registerWith(){}}, DartCallback: class {}, FlutterCallbackInformation: class {},
    FlutterEngine: class {
      constructor(){engines.push(this);}
      init(){api.boot?.();}
      getPlugins(){return null;}
      getDartExecutor(){return {...binding, executeDartCallback(){}};}
      getFlutterLoader(){return {findAppBundlePath: () => ''};}
      destroy(){this.destroyed = true;}
    },
  });
  function attach() {
    const plugin = new Plugin();
    plugin.onAttachedToEngine(binding);
    return {plugin, binding, channel: channels.at(-1)};
  }
  return {Plugin, Work, attach, api, timers, engines, channels, run: () => Plugin.runForegroundSync(Date.now()+60000)};
}
function call(handler, method) {
  return new Promise((resolve,reject) => handler.onMethodCall({method}, {
    success: resolve, error: reject, notImplemented: () => resolve('missing'),
  }));
}

test('重叠转交返回 false，原任务仍可完成', async () => {
  const f = fixture(), {channel} = f.attach();
  const first = f.run(), other = f.run();
  assert.equal(channel.calls.length, 1);
  assert.equal(await other, false);
  channel.calls[0].reply.success(true);
  assert.equal(await first, true);
});

for (const replace of [true, false]) {
  test('旧计时器不取消新任务，换引擎=' + replace, async () => {
    const f = fixture(), old = f.attach();
    const first = f.run(), timeout = [...f.timers.keys()][0];
    if (!replace) old.channel.calls[0].reply.success(true);
    const current = replace ? f.attach() : old;
    const next = f.run();
    if (replace) old.plugin.onDetachedFromEngine(old.binding);
    timeout();
    old.channel.calls[0].reply.success(true);
    assert.equal(current.channel.calls.some(c => c.method === 'stopSync'), false);
    current.channel.calls.at(-1).reply.success(true);
    assert.equal(await first, !replace);
    assert.equal(await next, true);
    assert.equal(f.timers.size, 0);
  });
}
test('替换时立即结束旧转交，旧任务的系统停止不能发给新通道', async () => {
  const f = fixture(), old = f.attach(), work = new f.Work(), job = info();
  work.onWorkStart(job);
  const current = f.attach();
  assert.equal(f.timers.size, 0);
  const run = f.run();
  work.onWorkStop(job);
  old.plugin.onDetachedFromEngine(old.binding);
  assert.deepEqual(current.channel.calls.map(c => c.method), ['runSync']);
  current.channel.calls[0].reply.success(true);
  assert.equal(await run, true);
  await tick();
  assert.equal(work.running, false);
});

for (const boot of [true, false]) {
  test('Dart ready 之前叫停，通道已创建=' + !boot, async () => {
    const f = fixture(), work = new f.Work(), job = info();
    if (boot) f.api.boot = () => work.onWorkStop(job);
    work.onWorkStart(job);
    const ch = f.channels[0];
    if (!boot) work.onWorkStop(job);
    assert.equal(ch.calls.length, 0);
    assert.equal(await call(ch.handler, 'ready'), false);
    await call(ch.handler, 'complete');
    assert.equal(f.engines[0].destroyed, true);
    assert.equal(f.timers.size, 0);
  });
}
for (const outcome of ['success','error','notImplemented','timeout']) {
  test('清理停止计时器，迟到的 ' + outcome + '、complete 和旧任务不影响下一轮', async () => {
    const f = fixture(), work = new f.Work(), job = info();
    work.onWorkStart(job);
    const ch = f.channels[0], old = ch.handler;
    await call(old, 'ready');
    work.onWorkStop(job);
    const grace = [...f.timers.keys()].find(fn => f.timers.get(fn) === 3500);
    assert.ok(grace);
    const reply = ch.calls[0].reply;
    if (outcome === 'notImplemented' || outcome === 'error') {
      reply[outcome]();
      assert.ok(!f.engines[0].destroyed);
    }
    await call(old, 'complete');
    await tick();
    assert.equal(f.timers.size, 0);
    work.onWorkStart(info());
    await call(f.channels[1].handler, 'ready');
    if (outcome === 'timeout') grace();
    else reply[outcome](true);
    await call(old, 'complete');
    work.onWorkStop(job);
    assert.ok(!f.engines[1].destroyed);
    assert.equal(f.channels[1].calls.length, 0);
  });
}
test('前台 claimHeadless 只发一次 stop，等后台关库销毁才放行', async () => {
  const f = fixture(), work = new f.Work(), job = info();
  work.onWorkStart(job);
  const ch = f.channels[0];
  await call(ch.handler, 'ready');
  const {plugin} = f.attach();
  let returned = false;
  const claim = call(plugin,'claimHeadless').then(value => {returned = true; return value;});
  await tick();
  assert.equal(returned, false);
  work.onWorkStop(job);
  assert.deepEqual(ch.calls.map(c => c.method), ['stop']);
  await call(ch.handler,'complete');
  assert.equal(await claim, true);
  assert.equal(f.engines[0].destroyed, true);
  assert.equal(f.timers.size, 0);
});
test('未就绪的后台引擎到宽限期也收尾，清除所有计时器', async () => {
  const f = fixture(), work = new f.Work();
  work.onWorkStart(info());
  const claim = call(f.attach().plugin, 'claimHeadless');
  const grace = [...f.timers.keys()].find(fn => f.timers.get(fn) === 3500);
  assert.ok(grace);
  grace();
  assert.equal(await claim, true);
  assert.equal(f.engines[0].destroyed, true);
  assert.equal(f.timers.size, 0);
});
test('独立扩展进程与前台争用同一把锁，持锁期间不能启动另一引擎', async () => {
  const locks = new Set(), fg = fixture(locks), bg = fixture(locks);
  const {plugin, binding} = fg.attach();
  await call(plugin,'claimHeadless');
  new bg.Work().onWorkStart(info());
  assert.equal(bg.engines.length, 0);
  plugin.onDetachedFromEngine(binding);
  new bg.Work().onWorkStart(info());
  assert.equal(bg.engines.length, 1);
  new bg.Work().onWorkStart(info());
  assert.equal(bg.engines.length, 1);
});

test('跨进程前台持有意图锁，后台收到停止并放锁后才能开库', async () => {
  const locks = new Set(), fg = fixture(locks), bg = fixture(locks);
  new bg.Work().onWorkStart(info());
  const ch = bg.channels[0];
  assert.equal(await call(ch.handler, 'ready'), true);
  const {plugin, binding} = fg.attach();
  const claim = call(plugin, 'claimHeadless');
  function fire(f, delay) {
    const timer = [...f.timers.keys()].find(fn => f.timers.get(fn) === delay);
    assert.ok(timer);
    f.timers.delete(timer);
    timer();
  }
  fire(bg, 200);
  assert.deepEqual(ch.calls.map(c => c.method), ['stop']);
  assert.equal(locks.size, 2);
  await call(ch.handler, 'complete');
  fire(fg, 50);
  assert.equal(await claim, true);
  assert.equal(locks.size, 1);
  plugin.onDetachedFromEngine(binding);
  assert.equal(locks.size, 0);
});

test('前台替换时，原通道的 claim 不能取得新通道的锁', async () => {
  const f = fixture();
  new f.Work().onWorkStart(info());
  const ch = f.channels[0];
  await call(ch.handler, 'ready');
  const old = f.attach(), first = call(old.plugin, 'claimHeadless');
  const current = f.attach(), next = call(current.plugin, 'claimHeadless');
  await call(ch.handler, 'complete');
  assert.equal(await first, false);
  assert.equal(await next, true);
});

test('已允许开库却没有收到关库确认，宽限到期不能立即把锁交给前台', async () => {
  const locks = new Set(), f = fixture(locks);
  new f.Work().onWorkStart(info());
  const ch = f.channels[0];
  assert.equal(await call(ch.handler, 'ready'), true);
  const {plugin} = f.attach();
  const claim = call(plugin, 'claimHeadless');
  const grace = [...f.timers.keys()].find(fn => f.timers.get(fn) === 3500);
  grace();
  assert.equal(await claim, false);
  assert.ok(f.engines[0].destroyed);
  assert.equal(locks.size, 1);
  const [drain] = f.timers.keys();
  assert.ok(f.timers.get(drain) > 6000);
  drain();
  assert.equal(locks.size, 0);
  assert.equal(await call(plugin, 'claimHeadless'), true);
});

test('同一个插件实例重挂后旧 binding 的解绑不能拆掉新通道', async () => {
  const f = fixture(), old = f.attach();
  const first = f.run();
  const binding = {...old.binding};
  old.plugin.onAttachedToEngine(binding);
  const next = f.run();
  old.plugin.onDetachedFromEngine(old.binding);
  assert.equal(await first, false);
  assert.equal(old.channel.handler, null);
  assert.equal(f.channels[1].handler, old.plugin);
  f.channels[1].calls[0].reply.success(true);
  assert.equal(await next, true);
});

for (const busyCode of [13900010, 13900034]) {
  test(`跨进程 tryLock 返回 ${busyCode} 时视为锁冲突并完成交接与跳过`, async () => {
    const locks = new Set();
    const bg = fixture(locks, busyCode), fg = fixture(locks, busyCode);
    new bg.Work().onWorkStart(info());
    const ch = bg.channels[0];
    assert.equal(await call(ch.handler, 'ready'), true);
    const {plugin} = fg.attach();
    const claiming = call(plugin, 'claimHeadless');
    await tick();
    // 后台 200ms 轮询看到 auto_sync_foreground.lock 返回 busyCode，停止并释放 owner 锁。
    const poll = [...bg.timers.keys()].find(fn => bg.timers.get(fn) === 200);
    poll();
    assert.equal(ch.calls[0].method, 'stop');
    ch.calls[0].reply.success(true);
    const retry = [...fg.timers.keys()].find(fn => fg.timers.get(fn) === 50);
    retry();
    assert.equal(await claiming, true);
    // 前台持锁期间，另一进程新来的延迟任务遇到 busyCode 直接跳过且不启动引擎。
    const bg2 = fixture(locks, busyCode);
    new bg2.Work().onWorkStart(info());
    await tick();
    assert.equal(bg2.engines.length, 0);
  });
}
