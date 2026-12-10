import { Want } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  FlutterPlugin,
  FlutterPluginBinding,
  MethodCall,
  MethodCallHandler,
  MethodChannel,
  MethodResult,
} from '@ohos/flutter_ohos';

const TAG = 'SuperXdShortcuts';
const CHANNEL_NAME = 'superxd/app_shortcuts';

/**
 * HarmonyOS desktop long-press shortcuts bridge (`superxd/app_shortcuts`):
 * Delivers static `shortcuts_config.json` & InsightIntent launch targets
 * (cold-start `takeLaunch` and warm-start `launch` push) to Dart `AppShortcuts`.
 */
export class SuperXdShortcutsPlugin implements FlutterPlugin, MethodCallHandler {
  private static pendingShortcutId: string | null = null;
  private static activeChannel: MethodChannel | null = null;
  private channel: MethodChannel | null = null;

  static handleIncomingWant(want: Want | null | undefined, warm: boolean): void {
    const raw = want?.parameters?.['shortcutId'];
    if (typeof raw !== 'string' || raw.length === 0) {
      return;
    }
    SuperXdShortcutsPlugin.dispatchShortcut(raw, warm);
  }

  static dispatchShortcut(shortcutId: string, warm: boolean): void {
    if (shortcutId.length === 0) {
      return;
    }
    hilog.info(0x0000, TAG, 'dispatch shortcutId=%{public}s warm=%{public}s', shortcutId, String(warm));
    if (warm && SuperXdShortcutsPlugin.activeChannel !== null) {
      SuperXdShortcutsPlugin.activeChannel.invokeMethod('launch', shortcutId);
    } else {
      SuperXdShortcutsPlugin.pendingShortcutId = shortcutId;
    }
  }

  getUniqueClassName(): string {
    return TAG;
  }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.channel = new MethodChannel(binding.getBinaryMessenger(), CHANNEL_NAME);
    this.channel.setMethodCallHandler(this);
    SuperXdShortcutsPlugin.activeChannel = this.channel;
  }

  onDetachedFromEngine(_binding: FlutterPluginBinding): void {
    if (SuperXdShortcutsPlugin.activeChannel === this.channel) {
      SuperXdShortcutsPlugin.activeChannel = null;
    }
    this.channel?.setMethodCallHandler(null);
    this.channel = null;
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    switch (call.method) {
      case 'publish':
        // Static shortcuts are declared in resources/base/profile/shortcuts_config.json.
        result.success(null);
        break;
      case 'pin':
        // Desktop shortcut pinning on HarmonyOS requires AppGallery Kit productView review;
        // return false cleanly so Dart shows the non-error fallback.
        result.success(false);
        break;
      case 'takeLaunch': {
        const id = SuperXdShortcutsPlugin.pendingShortcutId;
        SuperXdShortcutsPlugin.pendingShortcutId = null;
        result.success(id);
        break;
      }
      default:
        result.notImplemented();
        break;
    }
  }
}
