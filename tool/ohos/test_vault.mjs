// 用内存偏好和模拟系统服务运行实际 ArkTS 迁移流程。密钥与加密接口由设备测试另验。
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { test } from 'node:test';
import { runInNewContext } from 'node:vm';

const file = new URL('../../ohos/entry/src/main/ets/plugins/SuperXdSecureStoragePlugin.ets', import.meta.url);
const script = stripTypeScriptTypes(readFileSync(file, 'utf8').replace(/^import [^;]+;/gm, '').replace(/^export /gm, ''));
const legacyName = 'FlutterSecureStorage';
const credentials = 'superxd_credentials';
const zhuli = 'superxd_zhuli';
const pangguai = 'superxd_pangguai';

function fixture() {
  const stores = new Map();
  function open(name) {
    if (!stores.has(name)) {
      const entries = new Map();
      stores.set(name, {
        entries,
        getAllSync: () => Object.fromEntries(entries),
        hasSync: key => entries.has(key),
        getSync: (key, fallback) => entries.get(key) ?? fallback,
        putSync: (key, value) => entries.set(key, value),
        deleteSync: key => entries.delete(key),
        put: async (key, value) => entries.set(key, value),
        delete: async key => entries.delete(key),
        flush: async () => {},
      });
    }
    return stores.get(name);
  }
  const huks = {
    // SDK 的 isKeyItemExist 在别名缺失时抛 12000011，hasKeyItem 才返回 false。
    isKeyItemExist: async () => { throw {code: 12000011}; },
    hasKeyItem: async () => false,
    generateKeyItem: async () => {},
    HuksTag: {HUKS_TAG_KEY_OVERRIDE: 520}, HuksKeyAlg: {}, HuksKeySize: {}, HuksKeyPurpose: {}, HuksCipherMode: {}, HuksKeyPadding: {},
  };
  const { Storage, prefix } = runInNewContext(script + '\n({Storage:SuperXdSecureStoragePlugin, prefix:LEGACY_PREFIX_WITH_SEP})', {
    Map, huks, deviceInfo: {sdkApiVersion: 26}, util: { Base64Helper: class {}, TextEncoder, TextDecoder: { create: () => new TextDecoder() } },
    hilog: { info() {}, warn() {} }, preferences: { getPreferencesSync: (_, options) => open(options.name) },
  });
  function engine() {
    const plugin = new Storage();
    plugin.appContext = {};
    plugin.resolveLegacyCipher = () => ({ pair: {} });
    plugin.decryptLegacyEntry = (_, value) => value;
    plugin.encrypt = async (name, key, plaintext) => JSON.stringify([name, key, plaintext]);
    plugin.decrypt = async (name, key, stored) => {
      const [ns, storedKey, value] = JSON.parse(stored);
      assert.equal(ns, name);
      assert.equal(storedKey, key);
      return value;
    };
    return plugin;
  }
  const instance = engine();
  function call(namespace, method, key, value, reset = false) {
    const options = new Map([['sharedPreferencesName', namespace], ['resetOnError', reset]]);
    const args = new Map([['key', key], ['value', value], ['options', options]]);
    return new Promise((resolve, reject) => instance.onMethodCall({ method, args }, {
      success: resolve, error: code => reject(new Error(code)), notImplemented: () => reject(new Error('unexpected call')),
    }));
  }
  return { instance, engine, call, open, prefix, Storage, huks };
}

test('两个引擎首次使用同一命名空间只初始化一次', async () => {
  const { instance, engine, huks } = fixture();
  let count = 0;
  huks.generateKeyItem = async (_, options) => {
    assert.equal(options.properties.find(prop => prop.tag === 520)?.value, false);
    count++;
  };
  await Promise.all([instance.ensureKey('example'), engine().ensureKey('example')]);
  assert.equal(count, 1);
});

test('系统查询失败不创建或覆盖密钥，恢复后可重试', async () => {
  const { instance, huks } = fixture();
  let count = 0;
  huks.hasKeyItem = async () => { throw new Error('unavailable'); };
  huks.generateKeyItem = async () => count++;
  await assert.rejects(instance.ensureKey('example'), /unavailable/);
  assert.equal(count, 0);
  huks.hasKeyItem = async () => true;
  await instance.ensureKey('example');
  assert.equal(count, 0);
});

test('八个命名空间并发写相同键，各自只清除自己的数据', async () => {
  const { call } = fixture();
  const names = [credentials, 'superxd_social', 'superxd_account', 'superxd_chaoxing',
    'superxd_pdd', zhuli, pangguai, 'superxd_panache'];
  await Promise.all(names.map(ns => call(ns, 'write', 'same', ns)));
  await call(zhuli, 'deleteAll');
  for (const ns of names) {
    const all = await call(ns, 'readAll');
    assert.equal(all.size, ns === zhuli ? 0 : 1);
    assert.equal(await call(ns, 'read', 'same'), ns === zhuli ? null : ns);
  }
});

test('动漫与漫画并发写同名键，逐个清空动漫授权、凭据和密钥不影响其余库', async () => {
  const { call, open, instance } = fixture();
  const anime = ['superxd_anime_tracker', 'superxd_anime_sync', 'superxd_anime_keys'];
  const names = [...anime, 'superxd_manga_tracker', 'superxd_manga_sync', 'superxd_manga_keys'];
  await Promise.all(names.map(name => call(name, 'write', 'same', name)));
  assert.equal(new Set(names.map(name => instance.keyAliasFor(name))).size, names.length);
  for (const name of names) assert.equal(open(name).entries.size, 1);
  const cleared = new Set();
  for (const namespace of anime) {
    await call(namespace, 'deleteAll');
    cleared.add(namespace);
    for (const name of names) {
      assert.equal(await call(name, 'read', 'same'), cleared.has(name) ? null : name);
    }
  }
});

test('迁移中断后保留已写入的新值，重入时仅补未写入的条目', async () => {
  const { instance, call, open, prefix, Storage } = fixture();
  const old = open(legacyName);
  old.putSync(prefix + 'remembered_a', 'first');
  old.putSync(prefix + 'remembered_b', 'second');
  const encrypt = instance.encrypt;
  instance.encrypt = async (...args) => {
    if (args[2] === 'second') throw new Error('unavailable');
    return encrypt(...args);
  };
  assert.equal(await call(credentials, 'read', 'remembered_a'), 'first');
  assert.equal(old.hasSync(prefix + 'remembered_b'), true);
  await call(credentials, 'write', 'remembered_a', 'new');
  old.putSync(prefix + 'remembered_a', 'first');
  instance.encrypt = encrypt;
  Storage.migrationChecked = false;
  assert.equal(await call(credentials, 'read', 'remembered_b'), 'second');
  assert.equal(await call(credentials, 'read', 'remembered_a'), 'new');
  assert.equal(old.entries.size, 0);
});

for (const [owner, text] of [[zhuli, '{"device":"synthetic","accounts":[]}'], [pangguai, '{"accounts":[]}']]) {
  test(owner + ' 不可读时已删除的 state 在迁移重入后不复活', async () => {
    const { instance, call, open, prefix, Storage } = fixture();
    const old = open(legacyName);
    old.putSync(prefix + 'state', text);
    const cipher = instance.resolveLegacyCipher;
    instance.resolveLegacyCipher = () => ({ pair: null, errorReason: 'missingKeyMaterial' });
    await call(owner, 'delete', 'state');
    assert.ok(old.hasSync(prefix + 'state'));
    instance.resolveLegacyCipher = cipher;
    Storage.migrationChecked = false;
    assert.equal(await call(owner, 'read', 'state'), null);
    assert.equal(await call(owner === zhuli ? pangguai : zhuli, 'read', 'state'), null);
    assert.equal(old.hasSync(prefix + 'state'), false);
  });
}

test('系统密钥状态暂不可查时不能误报丢失或建议丢弃', async () => {
  const { call, huks } = fixture();
  await call(credentials, 'write', 'example', 'synthetic');
  huks.hasKeyItem = async () => { throw new Error('temporary'); };
  const status = await call(credentials, 'checkUpgradeStatus', 'example', null, true);
  assert.equal(status.get('state'), 'unknown');
  assert.equal(status.get('willDiscardOnNextAccess'), false);
});

test('旧存储暂时不可读，不标记迁移完成，不移除防复活记录', async () => {
  const { call, open, Storage } = fixture();
  const old = open(legacyName);
  const meta = open('superxd_secure_storage_meta');
  meta.putSync('legacy_deleted_state_namespaces', JSON.stringify([zhuli]));
  old.getAllSync = () => { throw new Error('unavailable'); };
  await assert.rejects(call(credentials, 'read', 'key'), /READ_ERROR/);
  assert.equal(Storage.migrationChecked, false);
  assert.equal(meta.getSync('legacy_deleted_state_namespaces'), JSON.stringify([zhuli]));
});

test('丢失密钥时默认保留密文，显式重置只清除对应空间', async () => {
  const { call, instance } = fixture();
  await call(zhuli, 'write', 'state', 'a');
  await call(pangguai, 'write', 'state', 'b');
  const before = await call(zhuli, 'checkUpgradeStatus');
  assert.equal(before.get('reason'), 'missingKeyMaterial');
  assert.equal(before.get('willDiscardOnNextAccess'), false);
  const decrypt = instance.decrypt;
  instance.decrypt = async () => { throw new Error('unavailable'); };
  await assert.rejects(call(zhuli, 'read', 'state'), /READ_ERROR/);
  assert.equal(await call(zhuli, 'containsKey', 'state'), true);
  await call(zhuli, 'read', 'state', null, true);
  assert.equal(await call(zhuli, 'containsKey', 'state'), false);
  instance.decrypt = decrypt;
  assert.equal(await call(pangguai, 'read', 'state'), 'b');
});

test('短暂写入失败时不把旧凭据当成不存在，下次读取可恢复', async () => {
  const { instance, call, open, prefix } = fixture();
  const old = open(legacyName);
  old.putSync(prefix + 'remembered_a', 'fixture');
  const encrypt = instance.encrypt;
  instance.encrypt = async () => { throw new Error('unavailable'); };
  await assert.rejects(call(credentials, 'read', 'remembered_a'), /READ_ERROR/);
  assert.equal(old.hasSync(prefix + 'remembered_a'), true);
  instance.encrypt = encrypt;
  assert.equal(await call(credentials, 'read', 'remembered_a'), 'fixture');
  assert.equal(old.hasSync(prefix + 'remembered_a'), false);
});

test('旧密文写入新空间未落盘时，下一次查询保留原副本直到落盘成功', async () => {
  const { call, open, prefix } = fixture();
  const old = open(legacyName);
  const store = open(credentials);
  old.putSync(prefix + 'remembered_a', 'fixture');
  const saved = store.flush;
  store.flush = async () => { throw new Error('disk'); };
  await assert.rejects(call(credentials, 'containsKey', 'remembered_a'), /CONTAINS_KEY_ERROR/);
  await assert.rejects(call(credentials, 'readAll'), /READ_ALL_ERROR/);
  assert.equal(old.hasSync(prefix + 'remembered_a'), true);
  store.flush = saved;
  assert.equal(await call(credentials, 'read', 'remembered_a'), 'fixture');
  assert.equal(old.hasSync(prefix + 'remembered_a'), false);
});

test('显式重置也不得因迁移暂时写失败删掉仍可恢复的凭据', async () => {
  const { instance, call, open, prefix } = fixture();
  const old = open(legacyName);
  old.putSync(prefix + 'remembered_a', 'fixture');
  const encrypt = instance.encrypt;
  instance.encrypt = async () => { throw new Error('temporary'); };
  await assert.rejects(call(credentials, 'read', 'remembered_a', null, true), /READ_ERROR/);
  assert.equal(old.hasSync(prefix + 'remembered_a'), true);
  await call(credentials, 'delete', 'remembered_a');
  instance.encrypt = encrypt;
  assert.equal(await call(credentials, 'read', 'remembered_a'), null);
  assert.equal(old.hasSync(prefix + 'remembered_a'), false);
});
