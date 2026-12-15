import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { test } from 'node:test';
import { runInNewContext } from 'node:vm';

const plugins = new URL('../../ohos/entry/src/main/ets/plugins/', import.meta.url);
const script = stripTypeScriptTypes(['NativeError', 'SuperXdToolboxFilesPlugin']
  .map(name => readFileSync(new URL(name + '.ets', plugins), 'utf8'))
  .join('\n').replace(/^import [^;]+;/gm, '').replace(/^export /gm, ''));
const uri = 'file://docs/Download/sample%20video.mp4';
const mimeType = 'video/mp4';
const Flags = { FLAG_AUTH_READ_URI_PERMISSION: 1 };

function setup(failure) {
  const previews = [], wants = [], warnings = [];
  const error = { code: 42, message: uri };
  const context = {
    async startAbility(want) {
      wants.push({ ...want });
      if (failure === 'startAbility') throw error;
    },
  };
  const Plugin = runInNewContext(script + '\nSuperXdToolboxFilesPlugin', {
    SuperXdHostState: { getInstance: () => ({ getAbilityContext: () => context }) },
    wantConstant: { Flags },
    hilog: { warn: (...args) => warnings.push(args), error() {} },
    filePreview: {
      async canPreview() {
        if (failure === 'canPreview') throw error;
        return failure !== 'unsupported' && failure !== 'startAbility';
      },
      async openPreview(context, info) {
        previews.push({ ...info });
        if (failure === 'openPreview') throw error;
      },
    },
  });
  const open = () => new Promise((resolve, reject) => {
    new Plugin().onMethodCall({ method: 'open', argument: key => ({ uri, mimeType })[key] },
      { success: resolve, error: reject, notImplemented: reject });
  });
  return { open, previews, wants, warnings };
}

test('PreviewKit 预览成功时不再启动外部应用', async () => {
  const f = setup();
  assert.equal(await f.open(), null);
  assert.deepEqual(f.previews, [{ title: 'sample video.mp4', uri, mimeType }]);
  assert.deepEqual(f.wants, []);
  assert.deepEqual(f.warnings, []);
});

for (const failure of ['unsupported', 'canPreview', 'openPreview']) {
  test(`PreviewKit ${failure} 时回退到只读授权的 viewData`, async () => {
    const f = setup(failure);
    assert.equal(await f.open(), null);
    assert.equal(f.previews.length, failure === 'openPreview' ? 1 : 0);
    assert.deepEqual(f.wants, [{
      action: 'ohos.want.action.viewData', uri, type: mimeType, flags: Flags.FLAG_AUTH_READ_URI_PERMISSION,
    }]);
    assert.equal(f.warnings.length, 1);
    assert.doesNotMatch(JSON.stringify(f.warnings), /Download|sample/);
  });
}

test('viewData 失败时只启动一次并返回文件错误', async () => {
  const f = setup('startAbility');
  await assert.rejects(f.open(), error => error === 'FILE_OPERATION');
  assert.equal(f.wants.length, 1);
});
