import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { test } from 'node:test';
import { runInNewContext } from 'node:vm';

const plugins = new URL('../../ohos/entry/src/main/ets/plugins/', import.meta.url);
const script = stripTypeScriptTypes(
  ['NativeError', 'SuperXdPasteButtonPlugin']
    .map(name => readFileSync(new URL(name + '.ets', plugins), 'utf8'))
    .join('\n')
    .replace(/^import [^;]+;/gm, '')
    .replace(/^export /gm, '')
);

function setup(pasteDataOrFactory) {
  const snapshots = [];
  const invoked = [];
  const warnings = [];
  let getBoardCalls = 0;
  let getDataSyncCalled = false;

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

  const exportsObj = runInNewContext(
    script + '\n({ SuperXdPasteButtonCoordinator, SuperXdPasteButtonPlugin })',
    {
      MethodChannel: MockMethodChannel,
      pasteboard,
      hilog: { warn: (...args) => warnings.push(args), error() {} },
    }
  );

  const coordinator = exportsObj.SuperXdPasteButtonCoordinator.getInstance();
  coordinator.setObserver(snapshot => snapshots.push(snapshot));

  const plugin = new exportsObj.SuperXdPasteButtonPlugin();
  plugin.onAttachedToEngine({ getBinaryMessenger: () => ({}) });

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
    coordinator,
    plugin,
    call,
    snapshots,
    invoked,
    warnings,
    getBoardCalls: () => getBoardCalls,
    getDataSyncCalled: () => getDataSyncCalled,
  };
}

test('sync 裁剪字号与图标尺寸并转为不透明色值，尺寸过小或隐藏时卸载控件', () => {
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
  assert.equal(active.fontSize, 20);
  assert.equal(active.iconSize, 14);
  assert.equal(active.fontColorHex, '#FF112233');
  assert.equal(active.bgColorHex, '#FFABCDEF');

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
  await primary.coordinator.handlePasteClick('paste_2', true);
  assert.equal(primary.invoked[0].args.get('text'), 'https://example.com/video');

  const empty = setup({
    getRecordCount: () => 0,
    getPrimaryText: () => '',
  });
  await empty.coordinator.handlePasteClick('paste_3', true);
  assert.equal(empty.invoked[0].args.get('text'), '');
  assert.equal(empty.invoked[0].args.has('error'), false);
});

test('系统拒权不触碰剪贴板并回传 AUTH_FAILED，读取异常回传 READ_FAILED 且不记录敏感信息', async () => {
  const denied = setup();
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
