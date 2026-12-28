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
  let accessCalls = 0;
  const sdkApiVersion = options.sdkApiVersion ?? 26;
  const bundleName = options.bundleName ?? 'com.superxd.superxd';
  const moduleName = options.moduleName ?? 'entry';
  const filesDir = options.filesDir ?? '/data/storage/el2/base/files';
  const virtualDirs = options.virtualDirs ?? new Map();
  const virtualFiles = options.virtualFiles ?? new Set();
  const loadError = options.loadError ?? null;
  let currentAbilityLabel = options.abilityLabel !== undefined ? options.abilityLabel : '粘贴';
  let currentAppLabel = options.appLabel !== undefined ? options.appLabel : null;
  let currentSysLabel = options.sysLabel !== undefined ? options.sysLabel : null;
  const labelByNameOnly = options.labelByNameOnly === true;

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
      accessCalls++;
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

  function makeResourceManager(getter) {
    return {
      getStringSync(resId) {
        if (labelByNameOnly) throw new Error('use name');
        const val = getter();
        if (val === null || val === undefined || resId !== 125830156) {
          throw new Error('res not found');
        }
        return val;
      },
      getStringByNameSync(resName) {
        const val = getter();
        if (val === null || val === undefined || resName !== 'ohos_id_text_paste_button_description_paste') {
          throw new Error('res name not found');
        }
        return val;
      },
    };
  }

  const exportsObj = runInNewContext(
    script + '\n({ SuperXdHostState, SuperXdPasteButtonCoordinator, SuperXdPasteButtonPlugin })',
    {
      MethodChannel: MockMethodChannel,
      pasteboard,
      deviceInfo: { sdkApiVersion },
      text: { FontCollection: { getGlobalInstance: () => fontCollection } },
      fileIo,
      resourceManager: {
        getSysResourceManager: () => makeResourceManager(() => currentSysLabel),
      },
      hilog: { warn: (...args) => warnings.push(args), error() {} },
    }
  );

  const hostState = exportsObj.SuperXdHostState.getInstance();
  hostState.setAbilityContext({
    applicationInfo: { name: bundleName },
    abilityInfo: { moduleName },
    filesDir,
    resourceManager: makeResourceManager(() => currentAbilityLabel),
  });
  const coordinator = exportsObj.SuperXdPasteButtonCoordinator.getInstance();
  coordinator.setObserver(snapshot => snapshots.push(snapshot));

  const plugin = new exportsObj.SuperXdPasteButtonPlugin(options.fontRegistry, options.labelProvider);
  plugin.onAttachedToEngine({
    getBinaryMessenger: () => ({}),
    getApplicationContext: () => ({
      applicationInfo: { name: bundleName },
      filesDir,
      resourceManager: makeResourceManager(() => currentAppLabel),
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
    getAccessCalls: () => accessCalls,
    resetAccessCalls: () => {
      accessCalls = 0;
    },
    setAbilityLabel: value => {
      currentAbilityLabel = value;
    },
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

  // 2) serif 尚未下载时平滑回退 HarmonyOS Sans，且不锁死失败缓存；非权威散落文件名不误加载
  f.virtualFiles.add(`${fontPacksDir}/noto_serif_sc_medium-deadbeef0000.ttf`);
  f.call('sync', { id: 'p1', visible: true, x: 16, y: 204, width: 80, height: 38, fontFamily: 'serif' });
  assert.equal(f.coordinator.getSnapshot().fontFamily, 'HarmonyOS Sans');
  assert.equal(f.loadedFonts.length, 1);

  // 下载完成后再次 sync serif 立即注册权威文件名并切换至 SuperXdPasteSerif
  f.virtualDirs.set(fontPacksDir, ['noto_serif_sc_regular-6749e5e6e30a.ttf', serifFile]);
  f.virtualFiles.add(`${fontPacksDir}/${serifFile}`);
  f.call('sync', { id: 'p1', visible: true, x: 16, y: 204, width: 80, height: 38, fontFamily: 'serif' });
  assert.equal(f.coordinator.getSnapshot().fontFamily, 'SuperXdPasteSerif');
  assert.equal(f.loadedFonts.length, 2);
  assert.equal(f.loadedFonts[1].source, `file://${fontPacksDir}/${serifFile}`);

  // 挂载态重复位置 sync 命中热缓存：不重复加载字体、也不重复同步 stat 文件系统
  f.resetAccessCalls();
  f.call('sync', { id: 'p1', visible: true, x: 16, y: 208, width: 80, height: 38, fontFamily: 'serif' });
  assert.equal(f.coordinator.getSnapshot().fontFamily, 'SuperXdPasteSerif');
  assert.equal(f.loadedFonts.length, 2);
  assert.equal(f.getAccessCalls(), 0);

  // 退场后字体包被删除，再次挂载时重验并平滑回退 HarmonyOS Sans
  f.call('hide', { id: 'p1' });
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

  // 5) 后台迟到的 sync 不得触发字体加载或文件检查
  const bg = setup(null, { sdkApiVersion: 26 });
  bg.hostState.setForeground(false);
  bg.resetAccessCalls();
  bg.call('sync', { id: 'p_bg', visible: true, x: 16, y: 200, width: 80, height: 38, fontFamily: 'maple' });
  bg.call('sync', { id: 'p_bg', visible: true, x: 16, y: 200, width: 80, height: 38, fontFamily: 'serif' });
  assert.equal(bg.coordinator.getSnapshot().mounted, false);
  assert.equal(bg.loadedFonts.length, 0);
  assert.equal(bg.getAccessCalls(), 0);

  // 6) 字体加载持续失败时合并重复告警并回退 HarmonyOS Sans，不阻断 PasteButton 挂载
  const broken = setup(null, {
    loadError: () => {
      const err = new Error('corrupt font');
      err.code = 25900008;
      return err;
    },
  });
  for (let i = 0; i < 10; i++) {
    broken.call('sync', { id: 'p3', visible: true, x: 16, y: 200 + i, width: 80, height: 38, fontFamily: 'maple' });
  }
  assert.equal(broken.coordinator.getSnapshot().mounted, true);
  assert.equal(broken.coordinator.getSnapshot().fontFamily, 'HarmonyOS Sans');
  assert.equal(broken.warnings.length, 1);
});

test('非中文系统语言下 sync 校验系统真实粘贴文案：文案未对齐时暂缓挂载并回传真实文案，重排对齐后挂载并可正常授权粘贴', async () => {
  const f = setup(
    { getRecordCount: () => 0, getPrimaryText: () => 'https://example.com/fr' },
    { sdkApiVersion: 26, abilityLabel: 'Coller' }
  );

  // 1) 法语系统首帧 Flutter 尚按中文「粘贴」量宽（95.9vp）：原生拒绝以过窄宽度挂载、不提前加载字体，直接回传 'Coller'
  const firstReply = f.call('sync', {
    id: 'p_fr',
    visible: true,
    x: 20,
    y: 200,
    width: 95.9,
    height: 40,
    fontSize: 20.8,
    fontFamily: 'maple',
    label: '粘贴',
  });
  assert.deepEqual(firstReply, [{ ok: true, value: 'Coller' }]);
  assert.equal(f.coordinator.getSnapshot().mounted, false);
  assert.equal(f.loadedFonts.length, 0);

  // 2) Flutter 按 'Coller' + Maple 130% 重排到 120.9vp 后再次 sync：原生挂载、加载 Maple 并回传 'Coller'
  const secondReply = f.call('sync', {
    id: 'p_fr',
    visible: true,
    x: 20,
    y: 200,
    width: 120.9,
    height: 40,
    fontSize: 20.8,
    fontFamily: 'maple',
    label: 'Coller',
  });
  assert.deepEqual(secondReply, [{ ok: true, value: 'Coller' }]);
  assert.equal(f.coordinator.getSnapshot().mounted, true);
  assert.equal(f.coordinator.getSnapshot().width, 120.9);
  assert.equal(f.coordinator.getSnapshot().fontFamily, 'SuperXdPasteMaple');
  assert.equal(f.loadedFonts.length, 1);

  await f.coordinator.handlePasteClick('p_fr', true);
  assert.equal(f.invoked.length, 1);
  assert.equal(f.invoked[0].args.get('text'), 'https://example.com/fr');

  // 3) 运行中系统切换为英语（'Paste'）：旧文案 sync 立即撤下并回传 'Paste'，新宽度对齐后重新挂载
  f.setAbilityLabel('Paste');
  const switchedReply = f.call('sync', {
    id: 'p_fr',
    visible: true,
    x: 20,
    y: 200,
    width: 120.9,
    height: 40,
    fontSize: 20.8,
    fontFamily: 'maple',
    label: 'Coller',
  });
  assert.deepEqual(switchedReply, [{ ok: true, value: 'Paste' }]);
  assert.equal(f.coordinator.getSnapshot().mounted, false);

  const enReply = f.call('sync', {
    id: 'p_fr',
    visible: true,
    x: 20,
    y: 200,
    width: 108.4,
    height: 40,
    fontSize: 20.8,
    fontFamily: 'maple',
    label: 'Paste',
  });
  assert.deepEqual(enReply, [{ ok: true, value: 'Paste' }]);
  assert.equal(f.coordinator.getSnapshot().mounted, true);
  assert.equal(f.coordinator.getSnapshot().width, 108.4);

  // 4) ResourceManager 降级链：getStringByNameSync / appCtx / getSysResourceManager / 默认回退「粘贴」（重复失败合并告警）
  const byName = setup(null, { abilityLabel: 'Einfügen', labelByNameOnly: true });
  assert.deepEqual(
    byName.call('sync', { id: 'p_de', visible: true, x: 10, y: 100, width: 140, height: 40, label: 'Einfügen' }),
    [{ ok: true, value: 'Einfügen' }]
  );
  assert.equal(byName.coordinator.getSnapshot().mounted, true);

  const fromSys = setup(null, { sdkApiVersion: 20, abilityLabel: null, appLabel: null, sysLabel: 'Paste' });
  assert.deepEqual(
    fromSys.call('sync', { id: 'p_sys', visible: true, x: 10, y: 100, width: 108, height: 40, label: 'Paste' }),
    [{ ok: true, value: 'Paste' }]
  );
  assert.equal(fromSys.coordinator.getSnapshot().mounted, true);

  const allFail = setup(null, { sdkApiVersion: 18, abilityLabel: null, appLabel: null, sysLabel: null });
  for (let i = 0; i < 4; i++) {
    assert.deepEqual(
      allFail.call('sync', { id: 'p_fb', visible: true, x: 10, y: 100 + i, width: 88, height: 40, label: '粘贴' }),
      [{ ok: true, value: '粘贴' }]
    );
  }
  assert.equal(allFail.coordinator.getSnapshot().mounted, true);
  assert.equal(allFail.warnings.length, 1);
});
