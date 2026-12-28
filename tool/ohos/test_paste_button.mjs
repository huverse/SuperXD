import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { test } from 'node:test';
import { runInNewContext } from 'node:vm';

const etsRoot = new URL('../../ohos/entry/src/main/ets/', import.meta.url);
const plugins = new URL('plugins/', etsRoot);
const indexPage = readFileSync(new URL('pages/Index.ets', etsRoot), 'utf8');
const script = stripTypeScriptTypes(
  ['NativeError', 'SuperXdHostState', 'SuperXdPasteButtonPlugin']
    .map(name => readFileSync(new URL(name + '.ets', plugins), 'utf8'))
    .join('\n')
    .replace(/^import [^;]+;/gm, '')
    .replace(/^export /gm, '')
);

function setup(pasteDataOrFactory, options = {}) {
  const snapshots = [];
  const invoked = [];
  const warnings = [];
  const loadedFonts = [];
  let getBoardCalls = 0;
  let getDataSyncCalled = false;
  const sdkApiVersion = options.sdkApiVersion ?? 26;
  const bundleName = options.bundleName ?? 'com.superxd.superxd';
  const moduleName = options.moduleName ?? 'entry';
  const filesDir = options.filesDir ?? '/data/storage/el2/base/files';
  const virtualDirs = options.virtualDirs ?? new Map();
  const virtualFiles = options.virtualFiles ?? new Set();
  const loadError = options.loadError ?? null;

  class MockMethodChannel {
    constructor(_messenger, name) {
      this.name = name;
      this.handler = null;
    }
    setMethodCallHandler(handler) {
      this.handler = handler;
    }
    invokeMethod(method, args) {
      invoked.push({ method, args });
    }
  }

  const pasteboard = {
    MIMETYPE_TEXT_PLAIN: 'text/plain',
    getSystemPasteboard() {
      getBoardCalls++;
      return {
        getDataSync() {
          getDataSyncCalled = true;
          throw new Error('must not call getDataSync inside PasteButton');
        },
        async getData() {
          return typeof pasteDataOrFactory === 'function' ? pasteDataOrFactory() : pasteDataOrFactory;
        },
      };
    },
  };

  const fontCollection = {
    loadFontSync(alias, source) {
      if (loadError) {
        const err = typeof loadError === 'function' ? loadError(alias, source) : loadError;
        if (err) throw err;
      }
      loadedFonts.push({ api: 'loadFontSync', alias, source });
    },
    loadFontSyncWithCheck(alias, source) {
      if (loadError) {
        const err = typeof loadError === 'function' ? loadError(alias, source) : loadError;
        if (err) throw err;
      }
      loadedFonts.push({ api: 'loadFontSyncWithCheck', alias, source });
    },
  };

  const fileIo = {
    accessSync(target) {
      return virtualDirs.has(target) || virtualFiles.has(target);
    },
    listFileSync(dir) {
      if (!virtualDirs.has(dir)) {
        const err = new Error('ENOENT');
        err.code = 13900002;
        throw err;
      }
      return [...virtualDirs.get(dir)];
    },
  };

  const exportsObj = runInNewContext(
    script + '\n({ SuperXdHostState, SuperXdPasteButtonCoordinator, SuperXdPasteButtonPlugin })',
    {
      MethodChannel: MockMethodChannel,
      pasteboard,
      deviceInfo: { sdkApiVersion },
      text: { FontCollection: { getGlobalInstance: () => fontCollection } },
      fileIo,
      hilog: { warn: (...args) => warnings.push(args), error() {} },
    }
  );

  const hostState = exportsObj.SuperXdHostState.getInstance();
  hostState.setAbilityContext({
    applicationInfo: { name: bundleName },
    abilityInfo: { moduleName },
    filesDir,
  });
  const coordinator = exportsObj.SuperXdPasteButtonCoordinator.getInstance();
  coordinator.setObserver(snapshot => snapshots.push(snapshot));

  const plugin = new exportsObj.SuperXdPasteButtonPlugin(options.fontRegistry);
  plugin.onAttachedToEngine({
    getBinaryMessenger: () => ({}),
    getApplicationContext: () => ({
      applicationInfo: { name: bundleName },
      filesDir,
      getApplicationContext: () => ({ applicationInfo: { name: bundleName }, filesDir }),
    }),
  });

  function call(method, args = {}) {
    const replies = [];
    plugin.onMethodCall(
      { method, argument: key => (Object.prototype.hasOwnProperty.call(args, key) ? args[key] : null) },
      {
        success: value => replies.push({ ok: true, value }),
        error: (code, msg) => replies.push({ ok: false, code, msg }),
        notImplemented: () => replies.push({ notImplemented: true }),
      }
    );
    return replies;
  }

  return {
    hostState,
    coordinator,
    plugin,
    call,
    snapshots,
    invoked,
    warnings,
    loadedFonts,
    virtualDirs,
    virtualFiles,
    getBoardCalls: () => getBoardCalls,
    getDataSyncCalled: () => getDataSyncCalled,
  };
}

test('Index.ets PasteButton 使用 vp 单位与动态 fontFamily 对齐 Flutter 缩放字号、图标尺寸与字体', () => {
  assert.match(indexPage, /\.fontSize\(`\$\{this\.pasteBtnFontSize\}vp`\)/);
  assert.match(indexPage, /\.fontFamily\(this\.pasteBtnFontFamily\)/);
  assert.match(indexPage, /this\.pasteBtnFontFamily\s*=\s*snapshot\.fontFamily/);
  assert.match(indexPage, /\.iconSize\(`\$\{this\.pasteBtnIconSize\}vp`\)/);
  assert.match(indexPage, /\.padding\(\{\s*left:\s*8,\s*right:\s*8,\s*top:\s*4,\s*bottom:\s*4\s*\}\)/);
});

test('sync 裁剪字号与图标尺寸并转为不透明色值，支持 1.3x 缩放，尺寸过小或隐藏时卸载控件', () => {
  const f = setup();
  assert.deepEqual(
    f.call('sync', {
      id: 'paste_1',
      visible: true,
      x: 16.5,
      y: 240,
      width: 84,
      height: 38,
      fontSize: 30,
      iconSize: 8,
      fontColor: 0x33112233,
      bgColor: 0x10abcdef,
    }),
    [{ ok: true, value: null }]
  );
  const active = f.coordinator.getSnapshot();
  assert.equal(active.id, 'paste_1');
  assert.equal(active.mounted, true);
  assert.equal(active.visible, true);
  assert.equal(active.x, 16.5);
  assert.equal(active.y, 240);
  assert.equal(active.fontSize, 24);
  assert.equal(active.iconSize, 14);
  assert.equal(active.fontColorHex, '#FF112233');
  assert.equal(active.bgColorHex, '#FFABCDEF');

  // 1.3x 缩放（15 * 1.3 = 19.5vp）原样透传不被压低到 20 以下截断
  f.call('sync', {
    id: 'paste_1',
    visible: true,
    x: 16.5,
    y: 240,
    width: 96,
    height: 44,
    fontSize: 19.5,
    iconSize: 16,
  });
  assert.equal(f.coordinator.getSnapshot().fontSize, 19.5);

  // 不匹配的 id 不得误隐藏当前激活的按钮
  f.call('hide', { id: 'paste_old' });
  assert.equal(f.coordinator.getSnapshot().mounted, true);

  // 匹配的 id 立即隐藏并清空 id
  f.call('hide', { id: 'paste_1' });
  assert.equal(f.coordinator.getSnapshot().mounted, false);
  assert.equal(f.coordinator.getSnapshot().visible, false);
  assert.equal(f.coordinator.getSnapshot().id, '');

  // 宽度过小时不挂载
  f.call('sync', { id: 'paste_2', visible: true, x: 0, y: 0, width: 30, height: 38 });
  assert.equal(f.coordinator.getSnapshot().mounted, false);
  assert.deepEqual(f.call('unknown'), [{ notImplemented: true }]);
});

test('应用切后台时经 SuperXdHostState 立即撤下 PasteButton、拒绝后台迟到 sync、阻断在途读取，引擎分离后注销监听', async () => {
  let resolveBoard;
  const boardReady = new Promise(resolve => {
    resolveBoard = resolve;
  });
  const f = setup(async () => {
    await boardReady;
    return { getRecordCount: () => 0, getPrimaryText: () => 'delayed-bg-secret' };
  });
  f.call('sync', { id: 'paste_bg', visible: true, x: 20, y: 180, width: 88, height: 38, fontSize: 15, iconSize: 16 });
  assert.equal(f.coordinator.getSnapshot().mounted, true);

  // 点击后读取挂起，期间应用切后台：在途结果不得回传给 Flutter，且后台迟到 sync 不得重新挂载。
  const inFlight = f.coordinator.handlePasteClick('paste_bg', true);
  f.hostState.setForeground(false);
  assert.equal(f.coordinator.getSnapshot().mounted, false);
  assert.equal(f.coordinator.getSnapshot().visible, false);
  assert.equal(f.coordinator.getSnapshot().id, '');

  f.call('sync', { id: 'paste_stale_bg', visible: true, x: 20, y: 180, width: 88, height: 38, fontSize: 15, iconSize: 16 });
  assert.equal(f.coordinator.getSnapshot().mounted, false);

  resolveBoard();
  await inFlight;
  assert.equal(f.invoked.length, 0);

  // 回到前台后恢复正常 sync 与粘贴。
  f.hostState.setForeground(true);
  f.call('sync', { id: 'paste_fg', visible: true, x: 20, y: 180, width: 88, height: 38, fontSize: 15, iconSize: 16 });
  assert.equal(f.coordinator.getSnapshot().mounted, true);
  await f.coordinator.handlePasteClick('paste_fg', true);
  assert.equal(f.invoked.length, 1);
  assert.equal(f.invoked[0].args.get('id'), 'paste_fg');

  // 分离引擎后不再响应后台回调，且当前状态已清空。
  f.plugin.onDetachedFromEngine({});
  f.coordinator.applySync('paste_after', true, 20, 180, 88, 38, 15, 16, '#FF112233', '#FFE3E8EE');
  f.hostState.setForeground(false);
  assert.equal(f.coordinator.getSnapshot().mounted, true);
});

test('A→隐藏→A 与 A→B 切换期间的在途剪贴板读取一律丢弃', async () => {
  // 1) A → hide → A（同 id 重现时 generation 已递增）
  let releaseA1;
  const f1 = setup(() => new Promise(resolve => {
    releaseA1 = () => resolve({ getRecordCount: () => 0, getPrimaryText: () => 'stale-a1' });
  }));
  f1.call('sync', { id: 'paste_A', visible: true, x: 20, y: 180, width: 88, height: 38 });
  const clickA1 = f1.coordinator.handlePasteClick('paste_A', true);
  f1.call('hide', { id: 'paste_A' });
  f1.call('sync', { id: 'paste_A', visible: true, x: 20, y: 180, width: 88, height: 38 });
  releaseA1();
  await clickA1;
  assert.equal(f1.invoked.length, 0);

  // 2) A → B（切主后旧按钮 A 的在途读取不得回传）
  let releaseA2;
  const f2 = setup(() => new Promise(resolve => {
    releaseA2 = () => resolve({ getRecordCount: () => 0, getPrimaryText: () => 'stale-a2' });
  }));
  f2.call('sync', { id: 'paste_A', visible: true, x: 20, y: 180, width: 88, height: 38 });
  const clickA2 = f2.coordinator.handlePasteClick('paste_A', true);
  f2.call('sync', { id: 'paste_B', visible: true, x: 20, y: 240, width: 88, height: 38 });
  releaseA2();
  await clickA2;
  assert.equal(f2.invoked.length, 0);
});

test('授权成功时走异步 getData 读取 API 14+ 记录且日志绝不泄露剪贴板原文', async () => {
  const secret = 'https://v.douyin.com/secret_clip_token_999/';
  const f = setup({
    getRecordCount: () => 2,
    getRecord: index =>
      index === 0
        ? {
            mimeType: 'text/plain',
            getValidTypes: types => types,
            async getData() {
              return secret;
            },
          }
        : {
            mimeType: 'text/plain',
            plainText: ' 附言',
          },
    getPrimaryText: () => 'fallback',
  });

  f.call('sync', { id: 'paste_1', visible: true, x: 16, y: 160, width: 84, height: 38 });
  await f.coordinator.handlePasteClick('paste_1', true);
  assert.equal(f.getBoardCalls(), 1);
  assert.equal(f.getDataSyncCalled(), false);
  assert.equal(f.invoked.length, 1);
  assert.equal(f.invoked[0].method, 'pasted');
  assert.equal(f.invoked[0].args.get('id'), 'paste_1');
  assert.equal(f.invoked[0].args.get('text'), secret + ' 附言');
  assert.equal(f.invoked[0].args.has('error'), false);
  assert.doesNotMatch(JSON.stringify(f.warnings), /secret_clip_token_999/);
});

test('记录为空时回退 getPrimaryText，空剪贴板返回空字符串', async () => {
  const primary = setup({
    getRecordCount: () => 0,
    getPrimaryText: () => 'https://example.com/video',
  });
  primary.call('sync', { id: 'paste_2', visible: true, x: 16, y: 160, width: 84, height: 38 });
  await primary.coordinator.handlePasteClick('paste_2', true);
  assert.equal(primary.invoked[0].args.get('text'), 'https://example.com/video');

  const empty = setup({
    getRecordCount: () => 0,
    getPrimaryText: () => '',
  });
  empty.call('sync', { id: 'paste_3', visible: true, x: 16, y: 160, width: 84, height: 38 });
  await empty.coordinator.handlePasteClick('paste_3', true);
  assert.equal(empty.invoked[0].args.get('text'), '');
  assert.equal(empty.invoked[0].args.has('error'), false);
});

test('系统拒权不触碰剪贴板并回传 AUTH_FAILED，读取异常回传 READ_FAILED 且不记录敏感信息', async () => {
  const denied = setup();
  denied.call('sync', { id: 'paste_4', visible: true, x: 16, y: 160, width: 84, height: 38 });
  await denied.coordinator.handlePasteClick('paste_4', false, 2);
  assert.equal(denied.getBoardCalls(), 0);
  assert.equal(denied.invoked[0].args.get('id'), 'paste_4');
  assert.equal(denied.invoked[0].args.get('error'), 'AUTH_FAILED');
  assert.equal(denied.invoked[0].args.has('text'), false);

  const failed = setup(() => {
    const err = new Error('private clip payload');
    err.code = 12900001;
    throw err;
  });
  failed.call('sync', { id: 'paste_5', visible: true, x: 16, y: 160, width: 84, height: 38 });
  await failed.coordinator.handlePasteClick('paste_5', true);
  assert.equal(failed.invoked[0].args.get('id'), 'paste_5');
  assert.equal(failed.invoked[0].args.get('error'), 'READ_FAILED');
  assert.doesNotMatch(JSON.stringify(failed.warnings), /private clip payload/);
});

test('引擎分离时自动撤下叠加并清理回调', async () => {
  const f = setup({ getRecordCount: () => 0, getPrimaryText: () => 'ok' });
  f.call('sync', { id: 'paste_6', visible: true, x: 10, y: 120, width: 80, height: 38 });
  assert.equal(f.coordinator.getSnapshot().mounted, true);

  f.plugin.onDetachedFromEngine({});
  assert.equal(f.coordinator.getSnapshot().mounted, false);
  await f.coordinator.handlePasteClick('paste_6', true);
  assert.equal(f.invoked.length, 0);
});

test('sync 按应用字体键同步注册 500 字重字体（maple/serif/system），缓存复用、支持下载后重试与异常降级', () => {
  const filesDir = '/data/storage/el2/base/files';
  const fontPacksDir = `${filesDir}/font_packs`;
  const serifFile = 'noto_serif_sc_medium-02c86556249e.ttf';
  const f = setup(null, {
    sdkApiVersion: 26,
    bundleName: 'com.superxd.superxd.sandbox',
    filesDir,
    virtualDirs: new Map(),
    virtualFiles: new Set(),
  });

  // 1) maple：经 rawfile Resource 同步注册一次并缓存，动态绑定当前 bundleName
  f.call('sync', { id: 'p1', visible: true, x: 16, y: 200, width: 80, height: 38, fontFamily: 'maple' });
  assert.equal(f.coordinator.getSnapshot().fontFamily, 'SuperXdPasteMaple');
  assert.equal(f.loadedFonts.length, 1);
  assert.equal(f.loadedFonts[0].api, 'loadFontSyncWithCheck');
  assert.equal(f.loadedFonts[0].alias, 'SuperXdPasteMaple');
  assert.deepEqual(JSON.parse(JSON.stringify(f.loadedFonts[0].source)), {
    id: 0,
    type: 30000,
    params: ['flutter_assets/assets/fonts/maple_mono_nf_cn_medium.ttf'],
    bundleName: 'com.superxd.superxd.sandbox',
    moduleName: 'entry',
  });

  // 再次 sync maple 不重复加载字体文件
  f.call('sync', { id: 'p1', visible: true, x: 16, y: 204, width: 80, height: 38, fontFamily: 'maple' });
  assert.equal(f.loadedFonts.length, 1);

  // 2) serif 尚未下载时平滑回退 HarmonyOS Sans，且不锁死失败缓存
  f.call('sync', { id: 'p1', visible: true, x: 16, y: 204, width: 80, height: 38, fontFamily: 'serif' });
  assert.equal(f.coordinator.getSnapshot().fontFamily, 'HarmonyOS Sans');
  assert.equal(f.loadedFonts.length, 1);

  // 下载完成后再次 sync serif 立即注册并切换至 SuperXdPasteSerif
  f.virtualDirs.set(fontPacksDir, ['noto_serif_sc_regular-6749e5e6e30a.ttf', serifFile]);
  f.virtualFiles.add(`${fontPacksDir}/${serifFile}`);
  f.call('sync', { id: 'p1', visible: true, x: 16, y: 204, width: 80, height: 38, fontFamily: 'serif' });
  assert.equal(f.coordinator.getSnapshot().fontFamily, 'SuperXdPasteSerif');
  assert.equal(f.loadedFonts.length, 2);
  assert.equal(f.loadedFonts[1].source, `file://${fontPacksDir}/${serifFile}`);

  // 再次 sync serif 命中缓存不重复加载；若本机字体包被删除则平滑回退 HarmonyOS Sans
  f.call('sync', { id: 'p1', visible: true, x: 16, y: 208, width: 80, height: 38, fontFamily: 'serif' });
  assert.equal(f.coordinator.getSnapshot().fontFamily, 'SuperXdPasteSerif');
  assert.equal(f.loadedFonts.length, 2);
  f.virtualFiles.delete(`${fontPacksDir}/${serifFile}`);
  f.virtualDirs.set(fontPacksDir, []);
  f.call('sync', { id: 'p1', visible: true, x: 16, y: 212, width: 80, height: 38, fontFamily: 'serif' });
  assert.equal(f.coordinator.getSnapshot().fontFamily, 'HarmonyOS Sans');

  // 3) system 回退 HarmonyOS Sans
  f.call('sync', { id: 'p1', visible: true, x: 16, y: 204, width: 80, height: 38, fontFamily: 'system' });
  assert.equal(f.coordinator.getSnapshot().fontFamily, 'HarmonyOS Sans');

  // 4) API < 23 走 loadFontSync（不调 @since 23 的 loadFontSyncWithCheck）
  const legacy = setup(null, { sdkApiVersion: 20 });
  legacy.call('sync', { id: 'p2', visible: true, x: 16, y: 200, width: 80, height: 38, fontFamily: 'maple' });
  assert.equal(legacy.coordinator.getSnapshot().fontFamily, 'SuperXdPasteMaple');
  assert.equal(legacy.loadedFonts[0].api, 'loadFontSync');

  // 5) 字体加载抛错时记告警并回退 HarmonyOS Sans，不阻断 PasteButton 挂载
  const broken = setup(null, {
    loadError: () => {
      const err = new Error('corrupt font');
      err.code = 25900008;
      return err;
    },
  });
  broken.call('sync', { id: 'p3', visible: true, x: 16, y: 200, width: 80, height: 38, fontFamily: 'maple' });
  assert.equal(broken.coordinator.getSnapshot().mounted, true);
  assert.equal(broken.coordinator.getSnapshot().fontFamily, 'HarmonyOS Sans');
  assert.ok(broken.warnings.length >= 1);
});
