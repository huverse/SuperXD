import { workScheduler, WorkSchedulerExtensionContext } from '@kit.BackgroundTasksKit';
import { BackupExtensionContext, fileIo as fs } from '@kit.CoreFileKit';
import { preferences } from '@kit.ArkData';
import SuperXdBackupExtension from '../../../main/ets/backup/SuperXdBackupExtension';
import SuperXdSyncWorkAbility from '../../../main/ets/work/SuperXdSyncWorkAbility';
import { BACKUP_EXCLUSION_PREFS, BACKUP_EXCLUSION_KEY } from '../../../main/ets/plugins/SuperXdBackupPlugin';
import { abilityDelegatorRegistry } from '@kit.TestKit';
import { huks } from '@kit.UniversalKeystoreKit';
import { beforeAll, afterAll, describe, expect, it } from '@ohos/hypium';
import { FlutterEngine, MethodCall, MethodCallHandler, MethodResult } from '@ohos/flutter_ohos';
import LegacyStorage from 'flutter_secure_storage_ohos';
import { SuperXdBackgroundSyncPlugin } from '../../../main/ets/plugins/SuperXdBackgroundSyncPlugin';
import { SuperXdSecureStoragePlugin } from '../../../main/ets/plugins/SuperXdSecureStoragePlugin';

const phase: string = 'suite';
const SANDBOX = 'com.superxd.superxd.sandbox';
const vaults: string[] = [
  'superxd_credentials', 'superxd_social', 'superxd_account', 'superxd_chaoxing', 'superxd_leave',
  'superxd_pdd', 'superxd_zhuli', 'superxd_pangguai', 'superxd_panache',
  'superxd_manga_remote', 'superxd_manga_source', 'superxd_manga_tracker', 'superxd_manga_sync', 'superxd_manga_keys',
  'superxd_anime_tracker', 'superxd_anime_sync', 'superxd_anime_keys'
];

function checkSandbox(): void {
  const context = abilityDelegatorRegistry.getAbilityDelegator().getAppContext();
  if (context.applicationInfo.name !== SANDBOX || abilityDelegatorRegistry.getArguments().bundleName !== SANDBOX) {
    throw new Error('Run storage tests only with the independent sandbox profile');
  }
}

function invoke(plugin: MethodCallHandler, name: string, method: string, key: string = 'same',
  value: string = '', reset: boolean = false): Promise<Object | null> {
  checkSandbox();
  const options = new Map<string, string>();
  if (name !== '') {
    options.set('sharedPreferencesName', name);
  }
  options.set('resetOnError', String(reset));
  const args = new Map<string, Object>();
  args.set('options', options);
  args.set('key', key);
  args.set('value', value);
  return new Promise<Object | null>((resolve, reject) => {
    const reply: MethodResult = {
      success: (data: Object | null): void => resolve(data),
      error: (code: string): void => reject(new Error(code)),
      notImplemented: (): void => reject(new Error('Unimplemented storage method'))
    };
    plugin.onMethodCall(new MethodCall(method, args), reply);
  });
}

export default function abilityTest(): void {
  describe('SuperXdVault', () => {
    const current = new SuperXdSecureStoragePlugin();
    let engine: FlutterEngine | null = null;
    beforeAll(() => {
      checkSandbox();
      const context = abilityDelegatorRegistry.getAbilityDelegator().getAppContext();
      engine = new FlutterEngine(context, null, null, null);
      engine.init(context, null, false);
      if (phase !== 'legacy') engine.getPlugins()?.add(current);
    });
    afterAll(() => {
      engine?.destroy();
    });

    if (phase === 'legacy') {
      it('seedUpstream', 0, async () => {
        const old = new LegacyStorage();
        engine?.getPlugins()?.add(old);
        await invoke(old, '', 'write', 'remembered_fixture', 'fixture');
        await invoke(old, '', 'write', 'state', '{"accounts":[]}');
        expect(await invoke(old, '', 'read', 'remembered_fixture')).assertEqual('fixture');
      });
      return;
    }

    if (phase === 'upgrade') {
      it('migrateAfterInstall', 0, async () => {
        const before = await invoke(current, vaults[0], 'checkUpgradeStatus') as Map<string, Object>;
        expect(before.get('reason')).assertEqual('pendingNamespaceRecovery');
        expect(await invoke(current, vaults[0], 'read', 'remembered_fixture')).assertEqual('fixture');
        expect(await invoke(current, vaults[5], 'containsKey', 'state')).assertFalse();
        expect(await invoke(current, vaults[6], 'read', 'state')).assertEqual('{"accounts":[]}');
        const after = await invoke(current, vaults[0], 'checkUpgradeStatus') as Map<string, Object>;
        expect(after.get('reason')).assertEqual('none');
        await invoke(current, vaults[0], 'delete', 'remembered_fixture');
        expect(await invoke(current, vaults[0], 'containsKey', 'remembered_fixture')).assertFalse();
      });
      return;
    }

    it('backgroundHandoff', 0, async () => {
      checkSandbox();
      const ctx = abilityDelegatorRegistry.getAbilityDelegator().getAppContext();
      const app = ctx.getApplicationContext();
      const dir = app.filesDir;
      const plugin = new SuperXdBackgroundSyncPlugin();
      let stopped = false;
      let release: () => void = () => {};
      const finished = new Promise<void>((resolve: () => void) => { release = resolve; });
      const stop = (): Promise<void> => {
        stopped = true;
        return finished;
      };
      // 真实双文件描述符竞争：验证 HarmonyOS 实机 tryLock 冲突错误码(13900010/13900034)被识别为已占用而非抛异常。
      const signal = fs.openSync(dir + '/auto_sync_foreground.lock', fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE);
      try {
        signal.tryLock(true);
        expect(SuperXdBackgroundSyncPlugin.foregroundRequested(dir)).assertTrue();
        expect(SuperXdBackgroundSyncPlugin.beginHeadless(dir, stop)).assertFalse();
      } finally {
        fs.closeSync(signal);
      }
      expect(SuperXdBackgroundSyncPlugin.foregroundRequested(dir)).assertFalse();
      const externalOwner = fs.openSync(dir + '/auto_sync_owner.lock', fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE);
      try {
        externalOwner.tryLock(true);
        expect(SuperXdBackgroundSyncPlugin.beginHeadless(dir, stop)).assertFalse();
      } finally {
        fs.closeSync(externalOwner);
      }
      expect(SuperXdBackgroundSyncPlugin.beginHeadless(dir, stop)).assertTrue();
      try {
        expect(SuperXdBackgroundSyncPlugin.beginHeadless(dir, stop)).assertFalse();
        engine?.getPlugins()?.add(plugin);
        const pending = invoke(plugin, '', 'claimHeadless');
        expect(stopped).assertTrue();
        SuperXdBackgroundSyncPlugin.endHeadless(stop);
        release();
        expect(await pending).assertEqual(true);
        expect(SuperXdBackgroundSyncPlugin.beginHeadless(dir, stop)).assertFalse();
      } finally {
        SuperXdBackgroundSyncPlugin.endHeadless(stop);
        release();
        engine?.getPlugins()?.remove(plugin.getUniqueClassName());
      }
      expect(SuperXdBackgroundSyncPlugin.hasActiveForegroundEngine()).assertFalse();

      // 真实无界面 SuperXdSyncWorkAbility：验证完整启动→Dart 回调→销毁放锁、onWorkStop 取消与前台 claimHeadless 抢占交接。
      const prefs = preferences.getPreferencesSync(app, { name: 'superxd_bg_sync' });
      const work = new SuperXdSyncWorkAbility();
      work.context = ctx as WorkSchedulerExtensionContext;
      const waitFinish = async (prev: number): Promise<number> => {
        let current = prev;
        for (let i = 0; i < 200; i++) {
          await new Promise<void>((resolve: () => void) => setTimeout(resolve, 50));
          current = Number(prefs.getSync('last_work_finish_ms', 0));
          if (current > prev) return current;
        }
        return current;
      };
      const makeJob = (): workScheduler.WorkInfo => ({
        workId: 610100,
        bundleName: SANDBOX,
        abilityName: 'SuperXdSyncWorkAbility',
        networkType: workScheduler.NetworkType.NETWORK_TYPE_ANY,
      });

      // 1) 无界面正常完成 ohosAutoSyncEntrypoint 并释放锁
      const finish0 = Number(prefs.getSync('last_work_finish_ms', 0));
      work.onWorkStart(makeJob());
      const finish1 = await waitFinish(finish0);
      expect(finish1 > finish0).assertTrue();
      const probe1 = fs.openSync(dir + '/auto_sync_owner.lock', fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE);
      try {
        probe1.tryLock(true);
      } finally {
        fs.closeSync(probe1);
      }

      // 2) 无界面启动途中收到系统 onWorkStop 取消并释放锁
      await new Promise<void>((resolve: () => void) => setTimeout(resolve, 10));
      const stopJob = makeJob();
      work.onWorkStart(stopJob);
      work.onWorkStop(stopJob);
      const finish2 = await waitFinish(finish1);
      expect(finish2 > finish1).assertTrue();

      // 3) 无界面运行中前台挂载并调用 claimHeadless 接管锁，解绑后再释放
      await new Promise<void>((resolve: () => void) => setTimeout(resolve, 10));
      const claimJob = makeJob();
      work.onWorkStart(claimJob);
      engine?.getPlugins()?.add(plugin);
      try {
        expect(await invoke(plugin, '', 'claimHeadless')).assertEqual(true);
        const finish3 = await waitFinish(finish2);
        expect(finish3 > finish2).assertTrue();
        expect(SuperXdBackgroundSyncPlugin.beginHeadless(dir, stop)).assertFalse();
      } finally {
        engine?.getPlugins()?.remove(plugin.getUniqueClassName());
      }
      const probe3 = fs.openSync(dir + '/auto_sync_owner.lock', fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE);
      try {
        probe3.tryLock(true);
      } finally {
        fs.closeSync(probe3);
      }
    });

    it('stateOwner', 0, () => {
      expect(SuperXdSecureStoragePlugin.classifyLegacyEntry('state', '{"device":"a","accounts":[]}').targetNamespace)
        .assertEqual('superxd_zhuli');
      expect(SuperXdSecureStoragePlugin.classifyLegacyEntry('state', '{"accounts":[]}').targetNamespace)
        .assertEqual('superxd_pangguai');
      expect(SuperXdSecureStoragePlugin.classifyLegacyEntry('state', '{}').ambiguous).assertTrue();
    });

    it('legacyImport', 0, async () => {
      // 在本测试进程第一次触发新插件前，以旧上游实现写入合成条目。
      const old = new LegacyStorage();
      engine?.getPlugins()?.add(old);
      await invoke(old, '', 'write', 'remembered_fixture', 'fixture');
      const status = await invoke(current, vaults[0], 'checkUpgradeStatus') as Map<string, Object>;
      expect(status.get('reason')).assertEqual('pendingNamespaceRecovery');
      expect(await invoke(current, vaults[0], 'read', 'remembered_fixture')).assertEqual('fixture');
      await invoke(current, vaults[0], 'delete', 'remembered_fixture');
      expect(await invoke(current, vaults[0], 'containsKey', 'remembered_fixture')).assertFalse();
    });

    it('isolatedConcurrentWrites', 0, async () => {
      await Promise.all(vaults.map((name: string) => invoke(current, name, 'write', 'same', name)));
      await invoke(current, vaults[5], 'deleteAll');
      for (const name of vaults) {
        const all = await invoke(current, name, 'readAll') as Map<string, string>;
        if (name === vaults[5]) {
          expect(all.has('same')).assertFalse();
        } else {
          expect(all.get('same')).assertEqual(name);
        }
      }
    });

    it('lostKeyAndScopedReset', 0, async () => {
      const name = vaults[7];
      await invoke(current, name, 'write', 'same', 'fixture');
      await invoke(current, vaults[0], 'write', 'same', 'kept');
      checkSandbox();
      await huks.deleteKeyItem(`com.superxd.superxd.vault.${name}`, { properties: [] });
      const status = await invoke(current, name, 'checkUpgradeStatus') as Map<string, Object>;
      expect(status.get('reason')).assertEqual('missingKeyMaterial');
      expect(status.get('willDiscardOnNextAccess')).assertFalse();
      let failed = false;
      try {
        await invoke(current, name, 'read');
      } catch (_) {
        failed = true;
      }
      expect(failed).assertTrue();
      expect(await invoke(current, name, 'containsKey')).assertTrue();
      await invoke(current, name, 'read', 'same', '', true);
      expect(await invoke(current, name, 'containsKey')).assertFalse();
      expect(await invoke(current, vaults[0], 'read')).assertEqual('kept');
    });

    it('backupAndRestoreBoundaries', 0, async () => {
      checkSandbox();
      const ctx = abilityDelegatorRegistry.getAbilityDelegator().getAppContext();
      const app = ctx.getApplicationContext();
      const extension = new SuperXdBackupExtension();
      extension.context = ctx as BackupExtensionContext;
      const keep = app.filesDir + '/schools_fixture.json';
      const folder = app.filesDir + '/device_only/logs';
      const social = app.databaseDir + '/rdb/social';
      const animeFiles = app.filesDir + '/toolbox/anime';
      const animeDatabase = app.databaseDir + '/rdb/toolbox/anime';
      const registry = preferences.getPreferencesSync(app, { name: BACKUP_EXCLUSION_PREFS });
      const vault = preferences.getPreferencesSync(app, { name: 'superxd_test_fixture' });
      const testFile = app.preferencesDir + '/superxd_test_fixture';
      const directories = [folder, social, animeFiles, animeDatabase];
      for (const directory of directories) {
        if (!fs.accessSync(directory)) fs.mkdirSync(directory, true);
      }
      for (const path of [keep, folder + '/sample', social + '/nearby.db', animeFiles + '/sample',
        animeDatabase + '/anime.db', animeDatabase + '/anime.db-wal']) {
        const file = fs.openSync(path, fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE);
        fs.closeSync(file);
      }
      registry.putSync(BACKUP_EXCLUSION_KEY, JSON.stringify(directories));
      await registry.flush();
      vault.putSync('test', 'fixture');
      await vault.flush();
      expect(fs.accessSync(testFile)).assertTrue();
      try {
        const before = JSON.parse(await extension.onBackupEx('')) as Record<string, Object>;
        expect(before['errorCode']).assertEqual(0);
        // 仅在独立测试包模拟旧归档中错误登记了学校配置文件。
        registry.putSync(BACKUP_EXCLUSION_KEY, JSON.stringify([keep]));
        await registry.flush();
        const invalid = JSON.parse(await extension.onBackupEx('')) as Record<string, Object>;
        expect(invalid['errorCode']).assertEqual(1);
        checkSandbox();
        const after = JSON.parse(await extension.onRestoreEx({ code: 1, name: 'fixture' }, '')) as Record<string, Object>;
        expect(after['errorCode']).assertEqual(0);
        for (const directory of directories) expect(fs.accessSync(directory)).assertFalse();
        expect(fs.accessSync(testFile)).assertFalse();
        expect(fs.accessSync(keep)).assertTrue();
      } finally {
        if (fs.accessSync(keep)) fs.unlinkSync(keep);
      }
    });

  });
}
