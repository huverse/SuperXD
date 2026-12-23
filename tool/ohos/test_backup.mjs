// 执行恢复扩展本身。桌面假文件系统只记路径，不处理真实备份。
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { test } from 'node:test';
import { runInNewContext } from 'node:vm';

const root = new URL('../../ohos/entry/src/main/', import.meta.url);
const source = readFileSync(new URL('ets/backup/SuperXdBackupExtension.ets', root), 'utf8');
const script = stripTypeScriptTypes(source.replace(/^import [^;]+;/gm, '').replace('export default class', 'class'));
const rules = JSON.parse(readFileSync(new URL('resources/base/profile/backup_config.json', root), 'utf8')).excludes;
const base = '/data/storage/el2/base/';
const animeVaults = ['superxd_anime_tracker', 'superxd_anime_sync', 'superxd_anime_keys'];

function fixture(dynamic = [], failed = null) {
  const removed = [];
  const remove = path => {
    if (path === failed) throw { code: 13900012 };
    removed.push(path);
  };
  const Extension = runInNewContext(script + '\nSuperXdBackupExtension', {
    BackupExtensionAbility: class { context = {getApplicationContext: () => ({})}; },
    BACKUP_EXCLUSION_PREFS: 'fixture', BACKUP_EXCLUSION_KEY: 'paths',
    preferences: {getPreferencesSync: () => ({getSync: () => JSON.stringify(dynamic)})},
    hilog: {warn() {}, debug() {}, info() {}}, nativeErrorCode: e => e.code,
    fs: {
      accessSync: () => true,
      lstatSync: () => ({isDirectory: () => false}),
      statSync: () => ({isDirectory: () => false}),
      listFileSync: () => ['ordinary.xml', 'superxd_account.xml', 'FlutterSecureStorage.xml', ...animeVaults],
      unlinkSync: remove, rmdirSync: remove,
    },
  });
  return {extension: new Extension(), removed};
}

test('恢复清理只用声明的设备级路径，旧的动态登记不能扩大删除范围', async () => {
  const protectedFiles = [base+'files',base+'files/edu_schools.json',base+'preferences/ordinary.xml',
    base+'files/.',base+'files/toolbox/../edu_schools.json','/data/storage/el2/database/rdb'];
  const {extension, removed} = fixture(protectedFiles);
  const audit = JSON.parse(await extension.onBackupEx(''));
  assert.equal(audit.type, 'ErrorInfo');
  assert.equal(audit.errorCode, 1);
  const restored = JSON.parse(await extension.onRestoreEx({code: 1, name: 'test'}, ''));
  assert.equal(restored.errorCode, 0);
  for (const path of protectedFiles) assert.equal(removed.includes(path),false,path);
  for (const prefix of [base, base+'haps/entry/']) {
    assert.ok(removed.includes(prefix+'files/edu_plugins'));
    assert.ok(removed.includes(prefix+'preferences/superxd_account.xml'));
    assert.ok(removed.includes(prefix+'preferences/FlutterSecureStorage.xml'));
  }
});

test('备份声明和恢复清理覆盖相同的本机数据，目录边界不误匹配', async () => {
  const {extension, removed} = fixture();
  for (const path of rules) assert.ok(extension.isCoveredByStaticExcludes(path),path);
  for (const suffix of ['cache-old','preferencesCopy','files/toolbox-copy','files/edu_schools.json']) {
    assert.equal(extension.isCoveredByStaticExcludes(base+suffix),false);
  }
  await extension.onRestoreEx({code: 1, name:'test'}, '');
  // 恢复时按最外层目录清理，已随父目录删除的子目录不重复删。
  const roots = rules
    .filter(path => !path.endsWith('/preferences/') && !path.endsWith('/cache/'))
    .filter(path => !rules.some(parent => parent !== path && parent.endsWith('/') && path.startsWith(parent)))
    .map(path => path.replace(/\/$/, ''));
  assert.deepEqual(removed.filter(path => !path.includes('/preferences/')).sort(), roots.sort());
});

test('动漫工作区的文件、RDB 和日志均由静态规则及恢复清理覆盖', async () => {
  const database = '/data/storage/el2/database/rdb/toolbox/anime/';
  const paths = [base + 'files/toolbox/anime/', base + 'haps/entry/files/toolbox/anime/', database];
  for (const path of paths) assert.ok(rules.includes(path), path);
  const {extension, removed} = fixture([...paths, database + 'anime.db', database + 'anime.db-wal']);
  const audit = JSON.parse(await extension.onBackupEx(''));
  assert.equal(audit.errorCode, 0);
  await extension.onRestoreEx({code: 1, name: 'test'}, '');
  for (const path of paths) assert.ok(removed.some(parent => path.startsWith(parent + '/')), path);
});

test('动漫凭据和密钥在应用与模块两级均排除备份，恢复时清除旧副本', async () => {
  const paths = [base, base + 'haps/entry/'].flatMap(prefix =>
    animeVaults.map(namespace => prefix + 'preferences/' + namespace));
  const {extension, removed} = fixture(paths);
  for (const path of paths) assert.ok(rules.includes(path), path);
  assert.equal(JSON.parse(await extension.onBackupEx('')).errorCode, 0);
  assert.equal(JSON.parse(await extension.onRestoreEx({code: 1, name: 'test'}, '')).errorCode, 0);
  for (const path of paths) assert.ok(removed.includes(path), path);
});

test('单项删除失败继续清理其他目录，并返回失败',async () => {
  const {extension, removed} = fixture([], base+'files/device_only');
  const result = JSON.parse(await extension.onRestoreEx({code:1,name:'test'},''));
  assert.notEqual(result.errorCode, 0);
  assert.ok(removed.includes(base+'files/edu_plugins'));
  assert.ok(!JSON.stringify(result).includes('/data/'));
});
