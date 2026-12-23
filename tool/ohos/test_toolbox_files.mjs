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

test('漫画备份只放行缓存内、扩展名与 MIME 匹配的 .tachibk 和 .sxdsidecar 导出', async () => {
  const Plugin = runInNewContext(script + '\nSuperXdToolboxFilesPlugin');
  const plugin = new Plugin();
  plugin.appContext = { cacheDir: '/cache' };
  const exports = [];
  plugin.exportToDownloadDir = (source, filename, result) => {
    exports.push({ source, filename });
    result.success(null);
  };
  const source = '/cache/manga/backup.tachibk';
  const filename = 'SuperXD_漫画.tachibk';
  const publish = overrides => new Promise((resolve, reject) => {
    const options = { source, filename, mimeType: 'application/x-tachibk', ...overrides };
    plugin.onMethodCall({ method: 'publishExternal', argument: key => options[key] },
      { success: resolve, error: reject, notImplemented: reject });
  });
  await publish({});
  for (const invalid of [
    { filename: 'SuperXD_漫画.zip' },
    { mimeType: 'application/zip' },
    { source: '/cache/../files/backup.tachibk' },
    { filename: '../backup.tachibk' },
  ]) {
    await assert.rejects(publish(invalid), error => error === 'FILE_OPERATION');
  }
  const sidecar = {source: '/cache/manga/backup.sxdsidecar', filename: 'SuperXD_漫画.sxdsidecar'};
  const mimeType = 'application/x-sxdsidecar';
  await publish({...sidecar, mimeType});
  await assert.rejects(publish(sidecar), error => error === 'FILE_OPERATION');
  await assert.rejects(publish({mimeType}), error => error === 'FILE_OPERATION');
  await assert.rejects(publish({...sidecar, mimeType, source: '/files/backup.sxdsidecar'}), error => error === 'FILE_OPERATION');
  assert.deepEqual(exports, [{ source, filename }, sidecar]);
});

const animeDirectory = '/files/toolbox/anime';
const episode = animeDirectory + '/downloads/' + 'a'.repeat(64);
const staging = animeDirectory + '/cache/export_aB1234';
const name = 'Anime_' + 'c'.repeat(32);
const temporaryName = '.anime-12345678-1234-4321-9876-123456789012';
const temporaryPath = '/Download/' + temporaryName;

const animeExport = (failure, { records = new Map(), files = new Map(), onCopy } = {}) => {
  const closed = [], copied = [], moved = [], removed = [], errors = [];
  const cached = new Map(records);
  const store = {
    getSync: (key, fallback) => cached.get(key) ?? fallback,
    getAllSync: () => Object.fromEntries(cached),
    hasSync: key => cached.has(key),
    putSync: (key, value) => cached.set(key, value),
    deleteSync: key => cached.delete(key),
    async flush() {
      if (failure === 'register' && cached.size > 0) throw new Error(temporaryPath);
      records.clear();
      for (const [key, value] of cached) records.set(key, value);
    },
  };
  const openMode = { NOFOLLOW: 8, CREATE: 4, WRITE_ONLY: 2, READ_ONLY: 0 };
  const stat = { size: 5 * 1024 ** 3, ino: 11n, uid: 77, isFile: () => true, isSymbolicLink: () => false };
  const fileIo = {
    OpenMode: openMode,
    async lstat(path) {
      if (path.startsWith('/Download/')) {
        if (failure === 'permission') throw { code: 13900012, message: path };
        if (!files.has(path)) throw { code: 13900002, message: path };
        return files.get(path);
      }
      if (path === failure) return { ...stat, isSymbolicLink: () => true };
      return path.startsWith(episode + '/') || path.startsWith(staging + '/') ? stat : { ...stat, isDirectory: () => true };
    },
    async open(path, mode) {
      assert.ok(mode & openMode.NOFOLLOW);
      if (mode & openMode.CREATE) {
        if (failure === 'output') throw new Error(path);
        assert.equal(path, temporaryPath);
        files.set(path, { ...stat, size: 0, ino: 23n });
        return { fd: 2 };
      }
      return { fd: 1 };
    },
    async stat(descriptor) {
      if (failure === 'changed' && descriptor === 1) return { ...stat, ino: 12n };
      if (descriptor === 2) return files.get(temporaryPath);
      return stat;
    },
    async copyFile(source, target) {
      copied.push([source, target]);
      files.get(temporaryPath).size = 100;
      if (onCopy) await onCopy();
      if (failure === 'copy' || failure === 'unlink') throw new Error(episode);
      if (failure !== 'short') files.get(temporaryPath).size = stat.size;
    },
    async close(handle) {
      closed.push(handle.fd);
      if (failure === 'close' && handle.fd === 2) throw new Error(episode);
    },
    async moveFile(source, target, mode) {
      assert.deepEqual(closed, [2, 1]);
      assert.equal(mode, 1);
      if (failure === 'move') throw new Error(target);
      files.delete(source);
      moved.push([source, target]);
    },
    async unlink(path) {
      if (failure === 'unlink') throw new Error(path);
      removed.push(path);
      files.delete(path);
    },
  };
  const Plugin = runInNewContext(script + '\nSuperXdToolboxFilesPlugin', {
    SuperXdHostState: { getInstance: () => ({ getAbilityContext: () => ({}) }) },
    fileIo,
    preferences: { getPreferencesSync: () => store },
    picker: {
      DocumentPickerMode: { DOWNLOAD: 1 },
      DocumentSaveOptions: class {},
      DocumentViewPicker: class {
        async save() { return ['file://docs/Download']; }
      },
    },
    fileUri: { FileUri: class { constructor(uri) { this.path = uri.slice('file://docs'.length); } } },
    hilog: { error: (...args) => errors.push(args), warn: (...args) => errors.push(args) },
    util: { generateRandomUUID: () => temporaryName.slice('.anime-'.length) },
  });
  const plugin = new Plugin();
  plugin.appContext = { filesDir: '/files' };
  plugin.downloadDirUri = 'file://docs/Download';
  const publish = overrides => new Promise((resolve, reject) => {
    const options = { source: episode + '/video.mp4', filename: name + '.mp4', mimeType: 'video/mp4', ...overrides };
    plugin.onMethodCall({ method: 'publishAnime', argument: key => options[key] },
      { success: resolve, error: reject, notImplemented: reject });
  });
  const recover = directory => {
    const reopened = new Plugin();
    reopened.appContext = { filesDir: '/files' };
    if (directory) reopened.downloadDirUri = 'file://docs/' + directory;
    return reopened.ensureDownloadDirUri({});
  };
  return { publish, recover, closed, copied, moved, removed, errors, records, files };
};

test('动漫仅导出离线视频、字幕和本次已整理的缓存文件，先异步复制再拒绝覆盖发布', async () => {
  for (const [source, mimeType] of [
    [episode + '/video.mp4', 'video/mp4'],
    [episode + '/subtitle.srt', 'application/x-subrip'],
    [episode + '/subtitle.vtt', 'text/vtt'],
    [episode + '/subtitle.ass', 'text/x-ssa'],
    [staging + '/backup.zip', 'application/zip'],
    [staging + '/hls.zip', 'application/zip'],
    [staging + '/danmaku.json', 'application/json'],
    [staging + '/danmaku.xml', 'application/xml'],
  ]) {
    const filename = name + source.slice(source.lastIndexOf('.'));
    const fixture = animeExport();
    assert.equal(await fixture.publish({ source, filename, mimeType }), 'file://docs/Download/' + filename);
    assert.deepEqual(fixture.copied, [[1, 2]]);
    assert.deepEqual(fixture.moved, [[temporaryPath, '/Download/' + filename]]);
    assert.deepEqual(fixture.removed, []);
    assert.equal(fixture.records.size, 0);
  }
});

test('动漫导出拒绝路径穿越、未整理弹幕、HLS 密钥、任意文件名、伪造 MIME 与后缀', async () => {
  const fixture = animeExport();
  for (const invalid of [
    { source: null },
    { source: 'file://' + episode + '/video.mp4' },
    { source: episode + '/../video.mp4' },
    { source: episode + '/video.mp4\n' },
    { source: episode + '/key_1.key' },
    { source: episode + '/danmaku.json', filename: name + '.json', mimeType: 'application/json' },
    { source: episode + '/backup.zip', filename: name + '.zip', mimeType: 'application/zip' },
    { source: staging + '/video.mp4' },
    { source: animeDirectory + '/downloads/.staging/video.mp4' },
    { filename: '../' + name + '.mp4' },
    { filename: name + '.mp4\n' },
    { filename: name + '.zip', mimeType: 'application/zip' },
    { mimeType: 'application/zip' },
    { mimeType: null },
  ]) await assert.rejects(fixture.publish(invalid), error => error === 'FILE_OPERATION');
  assert.deepEqual(fixture.copied, []);
  assert.deepEqual(fixture.moved, []);
});

test('动漫导出拒绝父目录、下载源的符号链接，打开后换文件也不复制', async () => {
  for (const failure of ['/files/toolbox', animeDirectory, episode, episode + '/video.mp4', 'changed']) {
    const fixture = animeExport(failure);
    await assert.rejects(fixture.publish({}), error => error === 'SAVE_FAILED');
    assert.deepEqual(fixture.closed, failure === 'changed' ? [1] : []);
    assert.deepEqual(fixture.copied, []);
    assert.deepEqual(fixture.removed, []);
  }
});

test('动漫导出失败关闭两端文件，仅清理本轮创建的暂存，不记录私有路径', async () => {
  for (const failure of ['output', 'register', 'copy', 'short', 'close', 'move']) {
    const fixture = animeExport(failure);
    await assert.rejects(fixture.publish({}), error => error === 'SAVE_FAILED');
    assert.deepEqual(fixture.closed, failure === 'output' ? [1] : [2, 1]);
    assert.deepEqual(fixture.removed, failure === 'output' ? [] : [temporaryPath]);
    if (failure === 'register') assert.deepEqual(fixture.copied, []);
    assert.equal(fixture.records.size, 0);
    assert.deepEqual(fixture.moved, []);
    assert.doesNotMatch(JSON.stringify(fixture.errors), /toolbox|Download|\/files/);
  }
});

test('动漫复制前持久登记，重开引擎跳过在途文件，进程中断后重新获权回收半成品', async () => {
  const copying = Promise.withResolvers();
  const resume = Promise.withResolvers();
  const fixture = animeExport(null, { onCopy: () => {
    copying.resolve();
    return resume.promise;
  } });
  const publishing = fixture.publish({});
  await copying.promise;
  assert.equal(fixture.records.size, 1);
  assert.ok(fixture.records.has(temporaryName));
  await fixture.recover();
  assert.deepEqual(fixture.removed, []);
  const restarted = animeExport(null, { files: new Map(fixture.files), records: new Map(fixture.records) });
  await restarted.recover();
  assert.deepEqual(restarted.removed, [temporaryPath]);
  assert.equal(restarted.records.size, 0);
  resume.resolve();
  await publishing;
  assert.equal(fixture.records.size, 0);
});

test('动漫暂存删除失败和目录失权保留登记，再获权重试且不记录路径', async () => {
  const failed = animeExport('unlink');
  await assert.rejects(failed.publish({}), error => error === 'SAVE_FAILED');
  assert.equal(failed.records.size, 1);
  const denied = animeExport('permission', failed);
  await denied.recover();
  assert.equal(failed.records.size, 1);
  assert.doesNotMatch(JSON.stringify([...failed.errors, ...denied.errors]), /toolbox|Download|\.anime-|\/files/);
  const restored = animeExport(null, failed);
  await restored.recover('Other');
  assert.equal(restored.records.size, 1);
  await restored.recover();
  await restored.recover();
  assert.deepEqual(restored.removed, [temporaryPath]);
  assert.equal(restored.records.size, 0);
});

test('动漫暂存登记已满时保留未获权目录的旧记录，拒绝创建新文件', async () => {
  const records = new Map();
  for (let index = 0; index < 32; index++) {
    records.set(temporaryName.slice(0, -2) + String(index).padStart(2, '0'), '/Other/77:23');
  }
  const fixture = animeExport(null, { records });
  await assert.rejects(fixture.publish({}), error => error === 'SAVE_FAILED');
  assert.equal(records.size, 32);
  assert.deepEqual(fixture.copied, []);
  assert.deepEqual(fixture.closed, []);
  assert.deepEqual(fixture.removed, []);
});

test('动漫回收只认同目录同属主同文件编号，跳过同名替换、链接、未登记及越界项', async () => {
  for (const replacement of [{ ino: 24n }, { uid: 99 }, { isSymbolicLink: () => true }, { isFile: () => false }]) {
    const failed = animeExport('unlink');
    await assert.rejects(failed.publish({}), error => error === 'SAVE_FAILED');
    const original = failed.files.get(temporaryPath);
    const foreignPath = temporaryPath.replace('12345678-', '87654321-');
    failed.files.set(foreignPath, original);
    failed.files.set(temporaryPath, { ...original, ...replacement });
    failed.records.set('../' + temporaryName, failed.records.get(temporaryName));
    const restored = animeExport(null, failed);
    await restored.recover();
    assert.deepEqual(restored.removed, []);
    assert.equal(restored.records.has(temporaryName), false);
    assert.equal(restored.files.size, 2);
    await assert.rejects(restored.publish({}), error => error === 'SAVE_FAILED');
    assert.deepEqual(restored.copied, []);
    assert.deepEqual(restored.removed, []);
  }
});
