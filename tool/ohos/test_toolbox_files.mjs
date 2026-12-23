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

const animeExport = (failure) => {
  const closed = [], copied = [], moved = [], removed = [], errors = [];
  const openMode = { NOFOLLOW: 8, CREATE: 4, WRITE_ONLY: 2, READ_ONLY: 0 };
  const stat = { size: 5 * 1024 ** 3, ino: 11n, isFile: () => true, isSymbolicLink: () => false };
  const fileIo = {
    OpenMode: openMode,
    async lstat(path) {
      if (path === failure) return { ...stat, isSymbolicLink: () => true };
      return path.startsWith(episode + '/') || path.startsWith(staging + '/') ? stat : { ...stat, isDirectory: () => true };
    },
    async open(path, mode) {
      assert.ok(mode & openMode.NOFOLLOW);
      if (mode & openMode.CREATE) {
        if (failure === 'output') throw new Error(path);
        assert.equal(path, '/Download/.anime-unique');
        return { fd: 2 };
      }
      return { fd: 1 };
    },
    async stat(descriptor) {
      if (failure === 'changed' && descriptor === 1) return { ...stat, ino: 12n };
      if (failure === 'short' && descriptor === 2) return { ...stat, size: 100 };
      return stat;
    },
    async copyFile(source, target) {
      copied.push([source, target]);
      if (failure === 'copy') throw new Error(episode);
    },
    async close(handle) {
      closed.push(handle.fd);
      if (failure === 'close' && handle.fd === 2) throw new Error(episode);
    },
    async moveFile(source, target, mode) {
      assert.deepEqual(closed, [2, 1]);
      assert.equal(mode, 1);
      if (failure === 'move') throw new Error(target);
      moved.push([source, target]);
    },
    async unlink(path) {
      removed.push(path);
    },
  };
  const Plugin = runInNewContext(script + '\nSuperXdToolboxFilesPlugin', {
    SuperXdHostState: { getInstance: () => ({ getAbilityContext: () => ({}) }) },
    fileIo,
    fileUri: { FileUri: class { constructor(uri) { this.path = uri.slice('file://docs'.length); } } },
    hilog: { error: (...args) => errors.push(args) },
    util: { generateRandomUUID: () => 'unique' },
  });
  const plugin = new Plugin();
  plugin.appContext = { filesDir: '/files' };
  plugin.downloadDirUri = 'file://docs/Download';
  const publish = overrides => new Promise((resolve, reject) => {
    const options = { source: episode + '/video.mp4', filename: name + '.mp4', mimeType: 'video/mp4', ...overrides };
    plugin.onMethodCall({ method: 'publishAnime', argument: key => options[key] },
      { success: resolve, error: reject, notImplemented: reject });
  });
  return { publish, closed, copied, moved, removed, errors };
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
    assert.deepEqual(fixture.moved, [['/Download/.anime-unique', '/Download/' + filename]]);
    assert.deepEqual(fixture.removed, []);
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
  for (const failure of ['output', 'copy', 'short', 'close', 'move']) {
    const fixture = animeExport(failure);
    await assert.rejects(fixture.publish({}), error => error === 'SAVE_FAILED');
    assert.deepEqual(fixture.closed, failure === 'output' ? [1] : [2, 1]);
    assert.deepEqual(fixture.removed, failure === 'output' ? [] : ['/Download/.anime-unique']);
    assert.deepEqual(fixture.moved, []);
    assert.doesNotMatch(JSON.stringify(fixture.errors), /toolbox|Download|\/files/);
  }
});
