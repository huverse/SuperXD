import { BackupExtensionAbility, BundleVersion } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const TAG = 'SuperXdBackupExtension';

/**
 * HarmonyOS BackupExtensionAbility paired with resources/base/profile/backup_config.json
 * to exclude device-bound credentials, logs, downloaded fonts, edu plugins, and
 * encrypted social databases from Cloud Backup and Phone Clone.
 */
export default class SuperXdBackupExtension extends BackupExtensionAbility {
  async onBackup(): Promise<void> {
    hilog.info(0x0000, TAG, 'onBackup complete (exclusions enforced by backup_config.json)');
  }

  async onRestore(bundleVersion: BundleVersion): Promise<void> {
    hilog.info(0x0000, TAG, 'onRestore complete from %{public}s', bundleVersion.name);
  }
}
