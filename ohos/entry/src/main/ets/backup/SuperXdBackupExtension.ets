import { nativeErrorCode } from '../plugins/NativeError';
import { preferences } from '@kit.ArkData';
import { BackupExtensionAbility, BundleVersion, fileIo as fs } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BACKUP_EXCLUSION_KEY, BACKUP_EXCLUSION_PREFS } from '../plugins/SuperXdBackupPlugin';

const TAG = 'SuperXdBackupExtension';
const SANDBOX_ROOT = '/data/storage/el2/';

const FILES: string[] = [
  'device_only', 'logs', 'developer.json', 'edu_plugins', 'font_packs', 'toolbox',
  'backgroundDownloaderTaskRecords', 'backgroundDownloaderResumeData', 'backgroundDownloaderDatabase', 'hiappevent',
];
const BASES: string[] = ['/data/storage/el2/base/', '/data/storage/el2/base/haps/entry/'];
const DATABASES: string[] = [
  'social', 'social.db', 'social.db-wal', 'social.db-shm', 'social.db-dwr', 'social.db-compare', 'toolbox',
];

function excludedPaths(): string[] {
  const paths = DATABASES.map((name: string) => SANDBOX_ROOT + 'database/rdb/' + name);
  for (const base of BASES) {
    for (const file of FILES) paths.push(base + 'files/' + file);
  }
  return paths;
}

const DEVICE_ONLY_STATIC_PATHS = excludedPaths();
const NOT_FOUND = 13900002;

const DEVICE_ONLY_PREFS_PREFIXES: Array<string> = [
  'FlutterSecure',
  'superxd_',
];

interface BackupErrorEntry {
  type: string;
  errorCode: number;
  errorInfo: string;
}

// 声明式排除由 backup_config.json 生效。动态登记仅供核对，恢复时不信任旧档案指定的删除范围。
export default class SuperXdBackupExtension extends BackupExtensionAbility {
  async onBackupEx(_backupInfo: string): Promise<string> {
    const dynamicPaths = this.loadDynamicExclusions();
    let uncovered = 0;
    for (let i = 0; i < dynamicPaths.length; i++) {
      if (!this.isCoveredByStaticExcludes(dynamicPaths[i])) {
        uncovered += 1;
        hilog.warn(0x0000, TAG, 'dynamic exclusion not covered by backup_config.json');
      }
    }
    hilog.info(
      0x0000,
      TAG,
      'onBackupEx ready static=%{public}d dynamic=%{public}d uncovered=%{public}d',
      DEVICE_ONLY_STATIC_PATHS.length,
      dynamicPaths.length,
      uncovered,
    );
    return this.result(uncovered);
  }

  private isCoveredByStaticExcludes(candidate: string): boolean {
    const normalized = candidate.endsWith('/') ? candidate.substring(0, candidate.length - 1) : candidate;
    for (let i = 0; i < DEVICE_ONLY_STATIC_PATHS.length; i++) {
      const rule = DEVICE_ONLY_STATIC_PATHS[i];
      if (normalized === rule || normalized.startsWith(`${rule}/`)) {
        return true;
      }
    }
    return BASES.some((base: string) => ['cache', 'preferences'].some((folder: string) =>
      normalized === base + folder || normalized.startsWith(base + folder + '/')));
  }

  async onRestoreEx(_bundleVersion: BundleVersion, _restoreInfo: string): Promise<string> {
    const failures = this.purgeDeviceOnlyArtifacts();
    hilog.info(0x0000, TAG, 'onRestoreEx failures=%{public}d', failures);
    return this.result(failures);
  }

  async onBackup(): Promise<void> {
    await this.onBackupEx('');
  }

  async onRestore(bundleVersion: BundleVersion): Promise<void> {
    await this.onRestoreEx(bundleVersion, '');
  }

  private result(failures: number): string {
    const result: BackupErrorEntry = {
      type: 'ErrorInfo',
      errorCode: failures ? 1 : 0,
      errorInfo: failures ? 'Device-only data checks incomplete' : '',
    };
    return JSON.stringify(result);
  }

  private loadDynamicExclusions(): Array<string> {
    const out: Array<string> = [];
    try {
      const appCtx = this.context.getApplicationContext();
      const store = preferences.getPreferencesSync(appCtx, { name: BACKUP_EXCLUSION_PREFS });
      const raw = store.getSync(BACKUP_EXCLUSION_KEY, '[]') as string;
      const parsed = JSON.parse(raw) as Array<Object>;
      if (Array.isArray(parsed)) {
        for (let i = 0; i < parsed.length; i++) {
          const item = parsed[i];
          if (typeof item === 'string' && this.isSafeSandboxPath(item)) {
            out.push(item);
          }
        }
      }
    } catch (err) {
      hilog.debug(0x0000, TAG, 'loadDynamicExclusions skipped code=%{public}d', nativeErrorCode(err));
    }
    return out;
  }

  private isSafeSandboxPath(target: string): boolean {
    if (!target.startsWith(SANDBOX_ROOT) || target.includes('..')) {
      return false;
    }
    return target.length > SANDBOX_ROOT.length;
  }

  private purgeDeviceOnlyArtifacts(): number {
    let failures = 0;
    for (const path of DEVICE_ONLY_STATIC_PATHS) {
      if (!this.removePathIfPresent(path)) failures++;
    }
    for (const base of BASES) {
      const dir = base + 'preferences';
      try {
        for (const name of fs.listFileSync(dir)) {
          if (DEVICE_ONLY_PREFS_PREFIXES.some((prefix: string) => name.startsWith(prefix)) &&
            !this.removePathIfPresent(dir + '/' + name)) failures++;
        }
      } catch (error) {
        if (nativeErrorCode(error) !== NOT_FOUND) failures++;
      }
    }
    return failures;
  }

  private removePathIfPresent(targetPath: string): boolean {
    if (!this.isSafeSandboxPath(targetPath)) return false;
    try {
      if (fs.lstatSync(targetPath).isDirectory()) {
        fs.rmdirSync(targetPath);
      } else {
        fs.unlinkSync(targetPath);
      }
      return true;
    } catch (err) {
      const code = nativeErrorCode(err);
      if (code === NOT_FOUND) return true;
      hilog.warn(0x0000, TAG, 'removePath failed code=%{public}d', code);
      return false;
    }
  }
}
