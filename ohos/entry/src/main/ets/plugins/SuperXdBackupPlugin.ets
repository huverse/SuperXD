import { nativeErrorCode } from './NativeError';
import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  FlutterPlugin,
  FlutterPluginBinding,
  MethodCall,
  MethodCallHandler,
  MethodChannel,
  MethodResult,
} from '@ohos/flutter_ohos';

const TAG = 'SuperXdBackup';
const CHANNEL_NAME = 'superxd/backup';
export const BACKUP_EXCLUSION_PREFS = 'superxd_backup_exclusions';
export const BACKUP_EXCLUSION_KEY = 'excluded_paths';

/**
 * Records device-only directories/files requested via `superxd/backup` under
 * ApplicationContext so `SuperXdBackupExtension` consumes the same exclusion
 * registry alongside `backup_config.json`.
 */
export class SuperXdBackupPlugin implements FlutterPlugin, MethodCallHandler {
  private channel: MethodChannel | null = null;
  private context: common.Context | null = null;

  getUniqueClassName(): string {
    return TAG;
  }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.context = binding.getApplicationContext();
    this.channel = new MethodChannel(binding.getBinaryMessenger(), CHANNEL_NAME);
    this.channel.setMethodCallHandler(this);
  }

  onDetachedFromEngine(_binding: FlutterPluginBinding): void {
    this.channel?.setMethodCallHandler(null);
    this.channel = null;
    this.context = null;
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    if (call.method !== 'exclude') {
      result.notImplemented();
      return;
    }
    try {
      const paths = call.args as Array<string> | null;
      if (this.context !== null && Array.isArray(paths)) {
        const cleaned: Array<string> = [];
        for (let i = 0; i < paths.length; i++) {
          const item = paths[i];
          if (typeof item === 'string' && item.length > 0 && !cleaned.includes(item)) {
            cleaned.push(item);
          }
        }
        const store = preferences.getPreferencesSync(this.context, { name: BACKUP_EXCLUSION_PREFS });
        store.putSync(BACKUP_EXCLUSION_KEY, JSON.stringify(cleaned));
        store.flushSync();
      }
      result.success(null);
    } catch (err) {
      hilog.warn(0x0000, TAG, 'exclude failed code=%{public}d', nativeErrorCode(err));
      result.error('EXCLUDE_FAILED', '保存排除列表失败', null);
    }
  }
}
