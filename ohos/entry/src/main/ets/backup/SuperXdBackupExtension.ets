import { nativeErrorCode } from '../plugins/NativeError';
import { preferences } from '@kit.ArkData';
import { BackupExtensionAbility, BundleVersion, fileIo as fs } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BACKUP_EXCLUSION_KEY, BACKUP_EXCLUSION_PREFS } from '../plugins/SuperXdBackupPlugin';

const TAG = 'SuperXdBackupExtension';
const SANDBOX_ROOT = '/data/storage/el2/';

const DEVICE_ONLY_STATIC_PATHS: Array<string> = [
  '/data/storage/el2/base/files/device_only',
  '/data/storage/el2/base/files/logs',
  '/data/storage/el2/base/files/developer.json',
  '/data/storage/el2/base/files/edu_plugins',
  '/data/storage/el2/base/files/font_packs',
  '/data/storage/el2/base/files/toolbox',
  '/data/storage/el2/base/files/backgroundDownloaderTaskRecords',
  '/data/storage/el2/base/files/backgroundDownloaderResumeData',
  '/data/storage/el2/base/files/backgroundDownloaderDatabase',
  '/data/storage/el2/base/files/hiappevent',
  '/data/storage/el2/database/rdb/social',
  '/data/storage/el2/database/rdb/social.db',
  '/data/storage/el2/database/rdb/social.db-wal',
  '/data/storage/el2/database/rdb/social.db-shm',
  '/data/storage/el2/database/rdb/social.db-dwr',
  '/data/storage/el2/database/rdb/social.db-compare',
  '/data/storage/el2/database/rdb/toolbox',
];

const DEVICE_ONLY_PREFS_PREFIXES: Array<string> = [
  'FlutterSecure',
  'superxd_',
];

interface BackupErrorEntry {
  type: string;
  errorCode: string;
  errorInfo: string;
}

interface BackupResultPayload {
  resultInfo: Array<BackupErrorEntry>;
}

/**
 * HarmonyOS BackupExtensionAbility paired with application-level
 * `resources/base/profile/backup_config.json` and `SuperXdBackupPlugin`:
 * - Pack-time exclusion is enforced declaratively by `backup_config.json`
 *   (HarmonyOS `onBackupEx` cannot dynamically append archive exclude filters).
 * - `onBackupEx` audits dynamically recorded `superxd/backup` exclusion paths
 *   against the static `backup_config.json` coverage list and logs a warning if
 *   any new Dart path ever falls outside static pack-time rules.
 * - `onRestoreEx` performs defense-in-depth cleanup, purging both static and
 *   dynamically recorded device-only paths and sensitive preferences so
 *   credentials, logs, private keys, downloaded fonts, and edu plugins never
 *   survive cross-device restores even from older archives.
 */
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
    return this.okResult();
  }

  private isCoveredByStaticExcludes(candidate: string): boolean {
    const normalized = candidate.endsWith('/') ? candidate.substring(0, candidate.length - 1) : candidate;
    for (let i = 0; i < DEVICE_ONLY_STATIC_PATHS.length; i++) {
      const rule = DEVICE_ONLY_STATIC_PATHS[i];
      if (normalized === rule || normalized.startsWith(`${rule}/`)) {
        return true;
      }
    }
    return normalized.startsWith('/data/storage/el2/base/cache')
      || normalized.startsWith('/data/storage/el2/base/preferences')
      || normalized.startsWith('/data/storage/el2/base/haps/entry/cache')
      || normalized.startsWith('/data/storage/el2/base/haps/entry/preferences');
  }

  async onRestoreEx(bundleVersion: BundleVersion, _restoreInfo: string): Promise<string> {
    const removed = this.purgeDeviceOnlyArtifacts();
    hilog.info(
      0x0000,
      TAG,
      'onRestoreEx complete from %{public}s purged=%{public}d',
      bundleVersion.name,
      removed,
    );
    return this.okResult();
  }

  async onBackup(): Promise<void> {
    await this.onBackupEx('');
  }

  async onRestore(bundleVersion: BundleVersion): Promise<void> {
    await this.onRestoreEx(bundleVersion, '');
  }

  private okResult(): string {
    const payload: BackupResultPayload = {
      resultInfo: [
        {
          type: 'ErrorInfo',
          errorCode: '0',
          errorInfo: '',
        },
      ],
    };
    return JSON.stringify(payload);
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
    let removed = 0;
    const targets = new Set<string>();
    for (let i = 0; i < DEVICE_ONLY_STATIC_PATHS.length; i++) {
      targets.add(DEVICE_ONLY_STATIC_PATHS[i]);
    }
    const dynamicPaths = this.loadDynamicExclusions();
    for (let i = 0; i < dynamicPaths.length; i++) {
      targets.add(dynamicPaths[i]);
    }

    targets.forEach((targetPath: string) => {
      if (this.removePathIfPresent(targetPath)) {
        removed += 1;
      }
    });

    // Also purge any device-bound preferences files (all secure storage vaults
    // and local plugin stores) if an older backup archive restored them.
    const prefsDirs: Array<string> = [
      '/data/storage/el2/base/preferences',
      '/data/storage/el2/base/haps/entry/preferences',
    ];
    for (let d = 0; d < prefsDirs.length; d++) {
      removed += this.purgeSensitivePreferences(prefsDirs[d]);
    }
    return removed;
  }

  private purgeSensitivePreferences(dirPath: string): number {
    let count = 0;
    try {
      if (!fs.accessSync(dirPath)) {
        return 0;
      }
      const names = fs.listFileSync(dirPath);
      for (let i = 0; i < names.length; i++) {
        const name = names[i];
        let sensitive = false;
        for (let p = 0; p < DEVICE_ONLY_PREFS_PREFIXES.length; p++) {
          if (name.startsWith(DEVICE_ONLY_PREFS_PREFIXES[p])) {
            sensitive = true;
            break;
          }
        }
        if (sensitive && this.removePathIfPresent(`${dirPath}/${name}`)) {
          count += 1;
        }
      }
    } catch (_) {
    }
    return count;
  }

  private removePathIfPresent(targetPath: string): boolean {
    if (!this.isSafeSandboxPath(targetPath)) {
      return false;
    }
    try {
      if (!fs.accessSync(targetPath)) {
        return false;
      }
      const stat = fs.statSync(targetPath);
      if (stat.isDirectory()) {
        fs.rmdirSync(targetPath);
      } else {
        fs.unlinkSync(targetPath);
      }
      return true;
    } catch (err) {
      hilog.warn(0x0000, TAG, 'removePath failed code=%{public}d', nativeErrorCode(err));
      return false;
    }
  }
}
