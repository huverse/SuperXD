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
const PREFS_NAME = 'superxd_backup_exclusions';
const KEY_PATHS = 'excluded_paths';

/**
 * Records device-only directories/files requested via `superxd/backup` to
 * complement the declarative `backup_config.json` exclusion rules.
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
        const store = preferences.getPreferencesSync(this.context, { name: PREFS_NAME });
        store.putSync(KEY_PATHS, JSON.stringify(paths));
        store.flushSync();
      }
      result.success(null);
    } catch (err) {
      hilog.warn(0x0000, TAG, 'exclude failed: %{public}s', JSON.stringify(err));
      result.error('EXCLUDE_FAILED', '保存排除列表失败', null);
    }
  }
}
