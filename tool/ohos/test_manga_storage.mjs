import assert from 'node:assert/strict';
import { createHash, randomUUID } from 'node:crypto';
import { constants } from 'node:fs';
import * as filesystem from 'node:fs/promises';
import { stripTypeScriptTypes } from 'node:module';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { test } from 'node:test';
import { runInNewContext } from 'node:vm';

const read = path => filesystem.readFile(new URL('../../ohos/entry/src/main/ets/' + path, import.meta.url), 'utf8');
const source = await read('plugins/SuperXdMangaStoragePlugin.ets');
const script = stripTypeScriptTypes([await read('plugins/NativeError.ets'), source]
  .join('\n').replace(/^import [^;]+;/gm, '').replace(/^export /gm, ''));
const chapter = ['downloads', '合成图源', '测试漫画', '第01话.cbz'];
const backup = ['autobackup', 'auto_1_1234abcd.tachibk'];
const localPage = ['local', '测试漫画', '第02话', '001.jpg'];

const setup = async testContext => {
  const sandbox = await filesystem.mkdtemp(join(tmpdir(), 'superxd-manga-'));
  testContext.after(() => filesystem.rm(sandbox, { recursive: true, force: true }));
  const filesDir = join(sandbox, 'files');
  const cacheDir = join(sandbox, 'cache');
  const base = join(filesDir, 'toolbox/manga');
  const config = join(base, 'external_storage.json');
  const download = join(sandbox, 'Download/com.superxd.sample');
  const root = join(download, 'Manga');
  const cachePath = join(cacheDir, 'manga_ext_cache', 'a'.repeat(64) + '.cbz');
  const sourcePath = join(base, 'staging', 'offline.cbz');
  for (const path of [download, cacheDir, filesDir]) await filesystem.mkdir(path, { recursive: true });
  const ability = {
    filesDir, cacheDir, applicationInfo: { name: 'com.superxd.sample' }, getApplicationContext() { return this; },
  };
  const options = [];
  const handles = new Map();
  const chunks = [];
  const state = { selection: ['file://docs' + download], foreground: true, shortWrite: false, writable: true, digest: true };
  const stat = result => ({
    isDirectory: () => result.isDirectory(),
    isSymbolicLink: () => result.isSymbolicLink(),
    isFile: () => result.isFile(),
    ino: BigInt(result.ino),
    size: result.size,
    mtime: Math.floor(result.mtimeMs / 1000),
    mtimeNs: BigInt(Math.floor(result.mtimeMs * 1e6)),
  });
  const fileIo = {
    OpenMode: {
      READ_ONLY: constants.O_RDONLY, WRITE_ONLY: constants.O_WRONLY, READ_WRITE: constants.O_RDWR,
      CREATE: constants.O_CREAT, TRUNC: constants.O_TRUNC, NOFOLLOW: constants.O_NOFOLLOW,
    },
    AccessModeType: { EXIST: 0, READ: 4, WRITE: 2, READ_WRITE: 6 },
    async access(path, mode) {
      if (path === root && (mode & constants.W_OK) && !state.writable) {
        throw Object.assign(new Error('denied'), { code: 13900012 });
      }
      return filesystem.access(path, mode).then(() => true, () => false);
    },
    async lstat(path) {
      try {
        return stat(await filesystem.lstat(path));
      } catch (error) {
        if (error.code === 'ENOENT') error.code = 13900002;
        throw error;
      }
    },
    async stat(descriptor) { return stat(await handles.get(descriptor).stat()); },
    async mkdir(path, recursive = false) { await filesystem.mkdir(path, { recursive }); },
    async rmdir(path) { await filesystem.rm(path, { recursive: true }); },
    rename: filesystem.rename,
    unlink: filesystem.unlink,
    async listFile(path, { listNum }) { return (await filesystem.readdir(path)).slice(0, listNum); },
    async readText(path) { return filesystem.readFile(path, 'utf8'); },
    async open(path, mode) {
      const handle = await filesystem.open(path, mode);
      handles.set(handle.fd, handle);
      return handle;
    },
    async close(handle) {
      handles.delete(handle.fd);
      await handle.close();
    },
    async read(descriptor, buffer) {
      const { bytesRead } = await handles.get(descriptor).read(Buffer.from(buffer));
      if (bytesRead) chunks.push(bytesRead);
      return bytesRead;
    },
    async write(descriptor, buffer, { length } = {}) {
      const bytes = Buffer.from(buffer).subarray(0, length);
      return (await handles.get(descriptor).write(state.shortWrite ? bytes.subarray(0, -1) : bytes)).bytesWritten;
    },
  };
  const Plugin = runInNewContext(script + '\nSuperXdMangaStoragePlugin', {
    SuperXdHostState: { getInstance: () => ({ getAbilityContext: () => state.foreground ? ability : null }) },
    MethodChannel: class {
      constructor(_messenger, name) { assert.equal(name, 'superxd/manga_storage'); }
      setMethodCallHandler() {}
    },
    fileIo,
    canIUse(capability) {
      assert.equal(capability, 'SystemCapability.Security.CryptoFramework.MessageDigest');
      return state.digest;
    },
    fileUri: { FileUri: class { constructor(uri) { this.path = decodeURIComponent(new URL(uri).pathname); } } },
    util: {
      generateRandomUUID: () => randomUUID(),
      TextEncoder: class { encodeInto(text) { return new TextEncoder().encode(text); } },
    },
    cryptoFramework: {
      createMd(algorithm) {
        const hash = createHash(algorithm);
        return {
          updateSync: ({ data }) => hash.update(data),
          digestSync: () => ({ data: hash.digest() }),
        };
      },
    },
    picker: {
      DocumentSaveOptions: class {},
      DocumentPickerMode: { DOWNLOAD: 1 },
      DocumentViewPicker: class {
        constructor(context) { assert.equal(context, ability); }
        async save(settings) {
          options.push({ ...settings });
          return state.selection;
        }
      },
    },
    hilog: { warn(...fields) { assert.equal(typeof fields.at(-1), 'number'); } },
  });
  const attach = () => {
    const plugin = new Plugin();
    plugin.onAttachedToEngine({ getBinaryMessenger() {}, getApplicationContext: () => ability });
    return (method, args = {}) => new Promise((resolve, reject) => {
      plugin.onMethodCall({ method, argument: key => args[key] ?? null }, {
        success: value => resolve(structuredClone(value)),
        error(code, message, details) {
          assert.equal(code, 'MANGA_STORAGE');
          assert.equal(details, null);
          assert.doesNotMatch(message, /\/|测试漫画|\.cbz|\.tachibk/);
          reject(new Error(code));
        },
        notImplemented: () => assert.fail('未实现通道方法 ' + method),
      });
    });
  };
  testContext.after(() => assert.equal(handles.size, 0));
  return { call: attach(), attach, state, options, root, base, config, sourcePath, cachePath, chunks };
};

test('前后台注册漫画存储通道', async () => {
  for (const entry of ['entryability/EntryAbility.ets', 'work/SuperXdSyncWorkAbility.ets']) {
    assert.match(await read(entry), /plugins\.add\(new SuperXdMangaStoragePlugin\(\)\)/);
  }
});

test('仅按 DOWNLOAD 模式绑定，取消不留配置，重开后台引擎仍可用，解绑保留三类原件', async context => {
  const { call, attach, state, options, root, config } = await setup(context);
  const current = await call('currentLocation');
  assert.equal(current.mode, 'private');
  assert.equal(current.available, true);
  assert.equal(current.supportsCustomPicker, false);
  assert.equal(current.supportsAppDocumentsShortcut, false);
  const selected = state.selection;
  state.selection = [];
  assert.equal(await call('pickExternalDirectory'), null);
  await assert.rejects(filesystem.access(config), { code: 'ENOENT' });
  state.selection = selected;
  const bound = await call('bindAppPublicDirectory');
  assert.equal(bound.mode, 'external');
  assert.equal(bound.displayPath, '下载 › SuperXD › Manga');
  assert.equal(bound.available, true);
  assert.ok(bound.bindingId);
  assert.deepEqual((await filesystem.readdir(root)).sort(), ['autobackup', 'downloads', 'local']);
  assert.match(await filesystem.readFile(config, 'utf8'), /file:\/\/docs/);
  for (const path of [localPage, chapter, backup]) {
    await filesystem.mkdir(join(root, ...path.slice(0, -1)), { recursive: true });
    await filesystem.writeFile(join(root, ...path), '保留');
  }
  assert.deepEqual(await call('pickExternalDirectory'), bound);
  assert.deepEqual(options, Array(3).fill({ pickerMode: 1 }));
  state.writable = false;
  const revoked = await call('currentLocation');
  assert.equal(revoked.mode, 'external');
  assert.equal(revoked.available, false);
  state.writable = true;
  state.foreground = false;
  const background = attach();
  assert.deepEqual(await background('currentLocation'), bound);
  assert.equal(await background('exists', { relativePath: backup }), true);
  await call('clearExternalDirectory');
  assert.equal((await call('currentLocation')).mode, 'private');
  await assert.rejects(filesystem.access(config), { code: 'ENOENT' });
  for (const path of [localPage, chapter, backup]) {
    assert.equal(await filesystem.readFile(join(root, ...path), 'utf8'), '保留');
  }
});

test('写入目录和归档，分层枚举、计量、分块缓存与下载和备份删除', async context => {
  const { call, root, base, sourcePath, cachePath, chunks } = await setup(context);
  await call('bindAppPublicDirectory');
  const book = join(base, 'local_import', '测试漫画');
  await filesystem.mkdir(join(book, '第02话'), { recursive: true });
  await filesystem.writeFile(join(book, '第02话/001.jpg'), 'image');
  await call('writeDirectory', { sourcePath: book, relativePath: localPage.slice(0, 2) });
  assert.equal(await filesystem.readFile(join(root, ...localPage), 'utf8'), 'image');
  assert.equal((await call('listEntries', { relativePath: ['local'], maxDepth: 1 })).length, 1);
  const entries = await call('listEntries', { relativePath: ['local'], maxDepth: 3 });
  assert.equal(entries.length, 3);
  const page = entries.find(entry => !entry.isDirectory);
  assert.deepEqual(page.relativePath, localPage);
  assert.equal(page.size, 5);
  assert.equal(page.name, '001.jpg');
  assert.ok(page.modifiedMs > 1e12);
  assert.equal(await call('measureBytes', { relativePath: ['local'] }), 5);
  const contents = Buffer.alloc(65536 * 2 + 7, 42);
  await filesystem.mkdir(join(base, 'staging'));
  await filesystem.writeFile(sourcePath, contents);
  await call('writeFile', { sourcePath, relativePath: chapter });
  assert.deepEqual(await filesystem.readFile(join(root, ...chapter)), contents);
  const [download] = await call('listEntries', { relativePath: chapter.slice(0, -1), maxDepth: 1 });
  assert.deepEqual(await call('statEntry', { relativePath: chapter }), download);
  const cache = { relativePath: chapter, cachePath, expectedSize: contents.length, expectedModifiedMs: download.modifiedMs };
  await assert.rejects(call('copyToCache', { ...cache, expectedSize: contents.length - 1 }));
  await assert.rejects(call('copyToCache', { ...cache, expectedModifiedMs: download.modifiedMs - 1000 }));
  chunks.length = 0;
  const materialized = await call('copyToCache', cache);
  assert.equal(dirname(materialized), dirname(cachePath));
  assert.deepEqual(await filesystem.readFile(materialized), contents);
  assert.deepEqual(chunks, [65536, 65536, 7]);
  chunks.length = 0;
  assert.equal(await call('copyToCache', cache), materialized);
  assert.deepEqual(chunks, []);
  await filesystem.writeFile(join(root, ...chapter), 'replacement');
  const changed = await call('copyToCache', { relativePath: chapter, cachePath });
  assert.notEqual(changed, materialized);
  assert.equal(await filesystem.readFile(changed, 'utf8'), 'replacement');
  await filesystem.mkdir(join(base, 'autobackup'));
  const privateBackup = join(base, 'autobackup', backup[1]);
  await filesystem.writeFile(privateBackup, 'backup');
  await call('writeFile', { sourcePath: privateBackup, relativePath: backup });
  const backupCache = { relativePath: backup, cachePath: cachePath.replace('.cbz', '.tachibk') };
  await call('copyToCache', backupCache);
  await filesystem.writeFile(join(root, ...backup), 'change');
  chunks.length = 0;
  const verified = await call('copyToCache', backupCache);
  assert.deepEqual(chunks, [6]);
  assert.equal(await filesystem.readFile(verified, 'utf8'), 'change');
  const offline = join(base, 'offline', '1');
  await filesystem.mkdir(offline, { recursive: true });
  await filesystem.writeFile(join(offline, '0001.png'), 'offline');
  await call('writeDirectory', { sourcePath: offline, relativePath: [...chapter.slice(0, -1), '图册'] });
  for (const relativePath of [chapter, [...chapter.slice(0, -1), '图册'], backup]) {
    assert.equal(await call('exists', { relativePath }), true);
    await call('deleteEntry', { relativePath });
    assert.equal(await call('exists', { relativePath }), false);
    assert.equal(await call('statEntry', { relativePath }), null);
  }
  assert.equal(await call('exists', { relativePath: localPage }), true);
});

test('拒绝根、本地源、越界操作和非法片段，保护用户原件', async context => {
  const { call, root, base, sourcePath, cachePath } = await setup(context);
  await call('bindAppPublicDirectory');
  await filesystem.mkdir(join(base, 'staging'));
  await filesystem.writeFile(sourcePath, 'download');
  await filesystem.mkdir(join(root, ...localPage.slice(0, -1)), { recursive: true });
  await filesystem.writeFile(join(root, ...localPage), 'original');
  await filesystem.mkdir(join(root, ...backup));
  await filesystem.writeFile(join(root, ...backup, '用户文件'), 'original');
  for (const relativePath of [[], ['local'], localPage, ['autobackup'], backup, ['downloads'], ['other', 'name']]) {
    await assert.rejects(call('deleteEntry', { relativePath }));
  }
  assert.equal(await filesystem.readFile(join(root, ...backup, '用户文件'), 'utf8'), 'original');
  for (const maxDepth of [0, -1, 1.5, 17]) {
    await assert.rejects(call('listEntries', { relativePath: ['downloads'], maxDepth }));
  }
  await assert.rejects(call('exists', { relativePath: ['downloads', ...Array(16).fill('x')] }));
  for (const name of ['..', '.', '', '../local', 'a/b', 'a\\b', 'line\nfeed', 'nul\0char']) {
    const relativePath = ['downloads', name, 'chapter.cbz'];
    await assert.rejects(call('deleteEntry', { relativePath }));
    await assert.rejects(call('writeFile', { relativePath, sourcePath }));
    await assert.rejects(call('exists', { relativePath }));
  }
  await assert.rejects(call('writeFile', { relativePath: ['other', 'out'], sourcePath }));
  await assert.rejects(call('writeFile', { relativePath: chapter, sourcePath: join(root, ...localPage) }));
  const privateDatabase = join(base, 'manga.db');
  await filesystem.writeFile(privateDatabase, 'private');
  await assert.rejects(call('writeFile', { relativePath: chapter, sourcePath: privateDatabase }));
  await assert.rejects(call('copyToCache', { relativePath: localPage, cachePath: sourcePath }));
  await assert.rejects(call('copyToCache', { relativePath: localPage, cachePath: cachePath + '/../outside' }));
  assert.equal(await filesystem.readFile(sourcePath, 'utf8'), 'download');
  assert.equal(await filesystem.readFile(join(root, ...localPage), 'utf8'), 'original');
});

test('符号链接不能跳出目录，根被移走后状态保留为外部但不可用', async context => {
  const { call, root, base, sourcePath, cachePath } = await setup(context);
  await call('bindAppPublicDirectory');
  await filesystem.mkdir(join(base, 'staging'));
  await filesystem.writeFile(sourcePath, 'private');
  await filesystem.symlink(join(base, 'staging'), join(root, 'downloads', 'link'));
  const relativePath = ['downloads', 'link', 'offline.cbz'];
  assert.deepEqual(await call('listEntries', { relativePath: ['downloads'] }), []);
  assert.equal(await call('measureBytes', { relativePath: ['downloads'] }), 0);
  await assert.rejects(call('deleteEntry', { relativePath }));
  await assert.rejects(call('statEntry', { relativePath }));
  await assert.rejects(call('writeFile', { relativePath, sourcePath }));
  await assert.rejects(call('copyToCache', { relativePath, cachePath }));
  assert.equal(await filesystem.readFile(sourcePath, 'utf8'), 'private');
  await filesystem.writeFile(join(root, ...backup), 'backup');
  await filesystem.symlink(join(base, 'staging'), dirname(cachePath));
  await assert.rejects(call('copyToCache', { relativePath: backup, cachePath }));
  assert.deepEqual(await filesystem.readdir(join(base, 'staging')), ['offline.cbz']);
  await filesystem.rename(root, root + '-moved');
  const unavailable = await call('currentLocation');
  assert.equal(unavailable.mode, 'external');
  assert.equal(unavailable.available, false);
  assert.ok(unavailable.error.length > 0);
  await assert.rejects(call('exists', { relativePath: backup }));
  await filesystem.symlink(root + '-moved', root);
  assert.equal((await call('currentLocation')).available, false);
  await call('clearExternalDirectory');
  assert.equal((await filesystem.lstat(root)).isSymbolicLink(), true);
});

test('短写拒绝发布，清理临时文件', async context => {
  const { call, root, base, state, sourcePath } = await setup(context);
  await call('bindAppPublicDirectory');
  await filesystem.mkdir(join(base, 'staging'));
  await filesystem.writeFile(sourcePath, 'content');
  state.shortWrite = true;
  await assert.rejects(call('writeFile', { sourcePath, relativePath: chapter }));
  assert.deepEqual(await filesystem.readdir(join(root, ...chapter.slice(0, -1))), []);
});

test('同名文件拒绝覆盖，导入源拒绝跨区和符号链接，手动备份只接收指定缓存中的备份包', async context => {
  const { call, root, base, sourcePath, cachePath } = await setup(context);
  await call('bindAppPublicDirectory');
  await filesystem.mkdir(join(base, 'staging'));
  await filesystem.writeFile(sourcePath, 'new');
  await filesystem.mkdir(join(root, ...chapter.slice(0, -1)), { recursive: true });
  await filesystem.writeFile(join(root, ...chapter), 'original');
  await assert.rejects(call('writeFile', { sourcePath, relativePath: chapter }));
  assert.equal(await filesystem.readFile(join(root, ...chapter), 'utf8'), 'original');
  const book = join(base, 'local_import', '测试漫画');
  await filesystem.mkdir(book, { recursive: true });
  await filesystem.writeFile(join(book, 'cover.jpg'), 'cover');
  await assert.rejects(call('writeDirectory', { sourcePath: book, relativePath: ['downloads', '图册'] }));
  await filesystem.symlink(sourcePath, join(book, 'chapter.cbz'));
  await assert.rejects(call('writeDirectory', { sourcePath: book, relativePath: localPage.slice(0, 2) }));
  assert.deepEqual(await filesystem.readdir(join(root, 'local')), []);
  const temp = join(dirname(dirname(cachePath)), 'manga_temp_1234');
  await filesystem.mkdir(temp);
  const manual = join(temp, 'manual.tachibk');
  await filesystem.writeFile(manual, 'export');
  await assert.rejects(call('writeFile', { sourcePath: manual, relativePath: ['autobackup', 'other.txt'] }));
  await call('writeFile', { sourcePath: manual, relativePath: backup });
  assert.equal(await filesystem.readFile(join(root, ...backup), 'utf8'), 'export');
});

test('配置损坏或指向其他应用时禁止恢复授权，重新绑定前不碰用户文件', async context => {
  const { call, state, root, config } = await setup(context);
  const selected = state.selection;
  const other = join(dirname(dirname(root)), 'com.superxd.other');
  await filesystem.mkdir(other);
  state.selection = ['file://docs' + other];
  await assert.rejects(call('bindAppPublicDirectory'));
  assert.deepEqual(await filesystem.readdir(other), []);
  state.selection = selected;
  await call('bindAppPublicDirectory');
  await filesystem.writeFile(join(root, ...backup), 'unchanged');
  for (const invalid of ['{', '{}', JSON.stringify({ uri: 'file://docs' + other })]) {
    await filesystem.writeFile(config, invalid);
    const unavailable = await call('currentLocation');
    assert.equal(unavailable.mode, 'external');
    assert.equal(unavailable.available, false);
    await assert.rejects(call('deleteEntry', { relativePath: backup }));
  }
  await call('clearExternalDirectory');
  assert.equal(await filesystem.readFile(join(root, ...backup), 'utf8'), 'unchanged');
});

test('超过单个文件上限时不开始复制，解绑等已提交的写入完成', async context => {
  const { call, base, root, sourcePath, cachePath, chunks } = await setup(context);
  await call('bindAppPublicDirectory');
  await filesystem.mkdir(join(base, 'staging'));
  await filesystem.writeFile(sourcePath, 'data');
  const oversized = join(root, ...backup);
  await filesystem.writeFile(oversized, '');
  await filesystem.truncate(oversized, 2 ** 31 + 1);
  await assert.rejects(call('copyToCache', { relativePath: backup, cachePath }));
  assert.deepEqual(chunks, []);
  await Promise.all([call('writeFile', { sourcePath, relativePath: chapter }), call('clearExternalDirectory')]);
  assert.equal(await filesystem.readFile(join(root, ...chapter), 'utf8'), 'data');
  await assert.rejects(call('exists', { relativePath: chapter }));
});

test('未提供摘要能力时逐次生成隔离缓存，仍可读取原件', async context => {
  const { call, root, cachePath, state } = await setup(context);
  await call('bindAppPublicDirectory');
  state.digest = false;
  const args = { relativePath: ['local', '测试.cbz'], cachePath };
  await filesystem.writeFile(join(root, ...args.relativePath), 'chapter');
  const first = await call('copyToCache', args);
  const second = await call('copyToCache', args);
  assert.notEqual(first, second);
  assert.equal(dirname(first), dirname(cachePath));
  assert.match(first, /\/[a-f0-9]{64}\.cbz$/);
  assert.equal(await filesystem.readFile(second, 'utf8'), 'chapter');
});
