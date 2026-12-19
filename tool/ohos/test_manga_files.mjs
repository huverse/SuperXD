import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { test } from 'node:test';
import { runInNewContext } from 'node:vm';

const read = path => readFileSync(new URL('../../ohos/entry/src/main/ets/' + path, import.meta.url), 'utf8');
const source = read('plugins/SuperXdMangaFilesPlugin.ets');
const script = stripTypeScriptTypes(source.replace(/^import [^;]+;/gm, '').replace(/^export /gm, ''));
const parent = '/cache/manga_pick';
const root = parent + '/11111111-1111-4111-8111-111111111111';
const ready = () => new Promise(resolve => setImmediate(resolve));
const file = (size, reported = size) => ({ size, reported });

const setup = ({
  selection = [],
  inputs = {},
  folderSupported = true,
  version = 26,
  shortWrite = false,
  waitRead,
} = {}) => {
  const opened = new Map();
  const output = new Map();
  const options = [];
  const listed = [];
  const removed = [];
  const warnings = [];
  const chunks = new Set();
  const buffers = new Set();
  let next = 0;
  const lookup = path => {
    const entry = inputs[path];
    if (!entry) throw new Error('private path ' + path);
    return {
      isFile: () => entry.size !== undefined,
      isSymbolicLink: () => entry.link === true,
      isDirectory: () => !!entry.entries,
      size: entry.reported,
      mtime: entry.mtime,
    };
  };
  const fileIo = {
    OpenMode: { READ_ONLY: 0, CREATE: 1, WRITE_ONLY: 2, NOFOLLOW: 4 },
    async access(path) { return path in inputs; },
    async mkdir(path) {
      assert.ok(path.startsWith(parent));
      assert.ok(!output.has(path) && !(path in inputs));
      output.set(path, null);
    },
    async rmdir(path) {
      assert.equal(opened.size, 0);
      removed.push(path);
      for (const item of output.keys()) if (item === path || item.startsWith(path + '/')) output.delete(item);
    },
    async listFile(path, { listNum }) {
      assert.ok(listNum > 0 && listNum <= 20001);
      listed.push(path);
      return inputs[path].entries.slice(0, listNum);
    },
    async lstat(path) { return lookup(path); },
    async stat(descriptor) { return lookup(opened.get(descriptor).path); },
    async open(value, mode) {
      const path = value.startsWith('file://') ? decodeURIComponent(new URL(value).pathname) : value;
      const fd = ++next;
      if (mode === 3) {
        assert.ok(path.startsWith(root + '/') && !output.has(path));
        output.set(path, 0);
      } else {
        assert.equal(mode, 4);
        assert.ok(lookup(path).isFile());
      }
      opened.set(fd, { path, position: 0 });
      return { fd };
    },
    async close(handle) { assert.equal(opened.delete(handle.fd), true); },
    async read(descriptor, buffer) {
      if (waitRead) await waitRead;
      const current = opened.get(descriptor);
      const length = Math.min(buffer.byteLength, inputs[current.path].size - current.position);
      current.position += length;
      buffers.add(buffer);
      return length;
    },
    async write(descriptor, buffer, { length }) {
      assert.ok(buffers.has(buffer));
      const path = opened.get(descriptor).path;
      chunks.add(length);
      output.set(path, output.get(path) + length);
      return shortWrite ? length - 1 : length;
    },
  };
  const ability = {};
  const Plugin = runInNewContext(script + '\nSuperXdMangaFilesPlugin', {
    SuperXdHostState: { getInstance: () => ({ getAbilityContext: () => ability }) },
    MethodChannel: class {
      constructor(_messenger, name) { assert.equal(name, 'superxd/manga_files'); }
      setMethodCallHandler() {}
    },
    fileIo,
    fileUri: {
      FileUri: class {
        constructor(uri) {
          this.path = decodeURIComponent(new URL(uri).pathname);
          this.name = this.path.split('/').at(-1);
        }
      },
    },
    util: { generateRandomUUID: () => root.split('/').at(-1) },
    canIUse(capability) {
      assert.equal(capability, 'SystemCapability.FileManagement.UserFileService.FolderSelection');
      return folderSupported;
    },
    deviceInfo: { sdkApiVersion: version },
    picker: {
      DocumentSelectOptions: class {},
      DocumentSelectMode: { FOLDER: 1 },
      DocumentViewPicker: class {
        constructor(context) { assert.equal(context, ability); }
        async select(settings) {
          options.push({ ...settings });
          return selection;
        }
      },
    },
    nativeErrorCode: error => error.code ?? -1,
    hilog: {
      warn(...fields) {
        assert.equal(fields.length, 4);
        assert.equal(typeof fields.at(-1), 'number');
        warnings.push(fields.at(-1));
      },
    },
  });
  const plugin = new Plugin();
  plugin.onAttachedToEngine({
    getBinaryMessenger() {},
    getApplicationContext: () => ({ cacheDir: '/cache' }),
  });
  const pick = (method = 'pickFiles', multiple = false) => new Promise((resolve, reject) => {
    plugin.onMethodCall({ method, argument: key => key === 'multiple' && multiple }, {
      success: value => resolve(structuredClone(value)),
      error(code, message, details) {
        assert.equal(details, null);
        assert.doesNotMatch(message, /private|\/|\.zip/);
        reject(new Error(code));
      },
    });
  });
  return { plugin, pick, options, opened, output, listed, removed, chunks, buffers, warnings };
};

test('多选共用 64 KiB 缓冲区，保留尾块、清理名称并区分同名文件', async () => {
  const bridge = setup({
    selection: ['file://docs/a/%E4%B9%A6%3F.zip', 'file://docs/b/书.zip'],
    inputs: { '/a/书?.zip': file(116 * 1024 * 1024 + 7), '/b/书.zip': file(13) },
  });
  assert.deepEqual(await bridge.pick('pickFiles', true), [
    { name: '书.zip', path: root + '/书.zip', root },
    { name: '书 (2).zip', path: root + '/书 (2).zip', root },
  ]);
  assert.deepEqual(bridge.options, [{ maxSelectNumber: 5000 }]);
  assert.deepEqual([...bridge.chunks], [65536, 7, 13]);
  assert.equal(bridge.buffers.size, 1);
  assert.equal(bridge.opened.size, 0);
  assert.equal(bridge.output.get(root + '/书.zip'), 116 * 1024 * 1024 + 7);
  assert.equal(bridge.output.get(root + '/书 (2).zip'), 13);
  assert.deepEqual(bridge.removed, []);
});

test('单选、旧版多选和选目录取消不生成会话，不支持目录时提示改选归档', async () => {
  const bridge = setup({ version: 20 });
  assert.deepEqual(await bridge.pick(), []);
  assert.deepEqual(await bridge.pick('pickFiles', true), []);
  assert.equal(await bridge.pick('pickDirectory'), null);
  assert.deepEqual(bridge.options, [
    { maxSelectNumber: 1 }, { maxSelectNumber: 500 }, { selectMode: 1, maxSelectNumber: 1 },
  ]);
  assert.equal(bridge.output.size, 0);
  const disabled = setup({ folderSupported: false });
  await assert.rejects(disabled.pick('pickDirectory'), /FOLDER_UNSUPPORTED/);
  assert.deepEqual(disabled.options, []);
  const unsupported = setup({ selection: Promise.reject({ code: 801 }) });
  await assert.rejects(unsupported.pick('pickDirectory'), /FOLDER_UNSUPPORTED/);
  assert.deepEqual(unsupported.warnings, [801]);
});

test('目录最多下探三层，只复制漫画、图片与元数据，略过隐藏项和符号链接', async () => {
  const files = ['ComicInfo.xml', 'details.json', 'cover.extra', '1.CBZ', '2.rar', '3.7z', '4.tar', '5.epub', '6.jp2'];
  const inputs = {
    '/库': { entries: ['书', '.hidden', 'link.jpg', 'x.txt', '../outside'] },
    '/库/link.jpg': { link: true },
    '/库/x.txt': file(5),
    '/库/书': { entries: [...files, '章节'] },
    '/库/书/章节': { entries: ['分卷'] },
    '/库/书/章节/分卷': { entries: ['01.JPG', '更深'] },
    '/库/书/章节/分卷/01.JPG': file(4),
    '/库/书/章节/分卷/更深': { entries: ['02.png'] },
  };
  for (const name of files) inputs['/库/书/' + name] = file(1);
  const bridge = setup({ selection: ['file://docs/库'], inputs });
  assert.deepEqual(await bridge.pick('pickDirectory'), {
    path: root + '/库', name: '库', root, fileCount: files.length + 1,
  });
  assert.deepEqual(bridge.listed, ['/库', '/库/书', '/库/书/章节', '/库/书/章节/分卷']);
  assert.equal(bridge.output.get(root + '/库/书/章节/分卷/01.JPG'), 4);
  for (const name of files) assert.equal(bridge.output.get(root + '/库/书/' + name), 1);
});

test('逐块累计 2 GiB，大小预检与实际读取均受限，失败清理整个会话', async () => {
  const cap = 2 * 1024 * 1024 * 1024;
  const bridge = setup({
    selection: ['file://docs/a.zip', 'file://docs/b.zip'],
    inputs: { '/a.zip': file(cap - 1), '/b.zip': file(2, 0) },
  });
  await assert.rejects(bridge.pick('pickFiles', true), /PICK_FAILED/);
  assert.deepEqual(bridge.removed, [root]);
  assert.deepEqual([...bridge.chunks], [65536, 65535]);
  assert.equal(bridge.opened.size, 0);
  for (const input of [file(0, cap + 1), file(1, 2)]) {
    const single = setup({ selection: ['file://docs/c.zip'], inputs: { '/c.zip': input } });
    await assert.rejects(single.pick(), /PICK_FAILED/);
    assert.deepEqual(single.removed, [root]);
    assert.equal(single.opened.size, 0);
  }
});

test('目录第 5001 个文件中止并清理，短写和非法文件名同样回收', async () => {
  const entries = Array.from({ length: 5001 }, (_, index) => index + '.jpg');
  const inputs = { '/书': { entries } };
  for (const entry of entries) inputs['/书/' + entry] = file(1);
  const bridge = setup({ selection: ['file://docs/书'], inputs });
  await assert.rejects(bridge.pick('pickDirectory'), /PICK_FAILED/);
  assert.deepEqual(bridge.removed, [root]);
  assert.equal(bridge.opened.size, 0);
  for (const name of ['private.zip', '.private.zip']) {
    const single = setup({ selection: ['file://docs/' + name], inputs: { ['/' + name]: file(1) }, shortWrite: true });
    await assert.rejects(single.pick(), /PICK_FAILED/);
    assert.deepEqual(single.removed, [root]);
    assert.equal(single.opened.size, 0);
  }
});

test('选择过程中拒绝并发，解绑中断复制并清理，过期回收只作用于会话目录', async () => {
  const gate = Promise.withResolvers();
  const stale = '22222222-2222-4222-8222-222222222222';
  const fresh = '33333333-3333-4333-8333-333333333333';
  const bridge = setup({
    selection: ['file://docs/1.zip'],
    inputs: {
      [parent]: { entries: [stale, fresh, 'other'] },
      [parent + '/' + stale]: { entries: [], mtime: 1 },
      [parent + '/' + fresh]: { entries: [], mtime: Date.now() / 1000 },
      '/1.zip': file(65537),
    },
    waitRead: gate.promise,
  });
  const results = [];
  bridge.pick().then(value => results.push(value), error => results.push(error));
  await ready();
  await assert.rejects(bridge.pick('pickDirectory'), /BUSY/);
  assert.equal(bridge.opened.size, 2);
  bridge.plugin.onDetachedFromEngine();
  gate.resolve();
  await ready();
  assert.deepEqual(bridge.removed, [parent + '/' + stale, root]);
  assert.equal(bridge.opened.size, 0);
  assert.deepEqual(results, []);
});

test('缓存根是符号链接时拒绝遍历或删除', async () => {
  const bridge = setup({
    selection: ['file://docs/1.zip'],
    inputs: { [parent]: { entries: ['child'], link: true }, '/1.zip': file(2) },
  });
  await assert.rejects(bridge.pick(), /PICK_FAILED/);
  assert.deepEqual(bridge.listed, []);
  assert.deepEqual(bridge.removed, []);
  assert.equal(bridge.output.size, 0);
});

test('前台注册漫画选择器，日志只带数字错误码', () => {
  assert.match(read('entryability/EntryAbility.ets'), /plugins\.add\(new SuperXdMangaFilesPlugin\(\)\)/);
  assert.doesNotMatch(source, /console\.|JSON\.stringify|\.(?:message|stack)\b/);
  for (const [call] of source.matchAll(/hilog\.\w+\(.*?\);/gs)) {
    assert.match(call, /^hilog\.warn\(0, TAG, '[a-z]+ code=%\{public\}d', (?:code|nativeErrorCode\(\w+\))\);$/);
  }
});
