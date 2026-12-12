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
 * HarmonyOS desktop long-press shortcuts, FormKit card router & Xiaoyi intent
 * bridge (`superxd/app_shortcuts`):
 * Delivers cold-start (`takeLaunch`) and warm-start (`launch` push) navigation
 * targets from `shortcuts_config.json`, FormKit `postCardAction` (`params.route`),
 * Want `route`, notifications, and `SuperXdInsightExecutor` to Dart `AppShortcuts`.
 */
export class SuperXdShortcutsPlugin implements FlutterPlugin, MethodCallHandler {
  static readonly NAV_TODAY_ID = 'nav.today';
  static readonly NAV_SYNC_RECORDS_ID = 'nav.sync_records';

  private static pendingShortcutId: string | null = null;
  private static activeChannel: MethodChannel | null = null;
  private channel: MethodChannel | null = null;

  static handleIncomingWant(want: Want | null | undefined, warm: boolean): void {
    const target = SuperXdShortcutsPlugin.extractTargetFromWant(want);
    if (target.length === 0) {
      return;
    }
    SuperXdShortcutsPlugin.dispatchShortcut(target, warm);
  }

  private static extractTargetFromWant(want: Want | null | undefined): string {
    const params = want?.parameters;
    if (params === undefined || params === null) {
      return '';
    }
    const rawShortcut = params['shortcutId'];
    if (typeof rawShortcut === 'string' && rawShortcut.length > 0) {
      return rawShortcut;
    }
    const directRoute = params['route'];
    if (typeof directRoute === 'string' && directRoute.length > 0) {
      return SuperXdShortcutsPlugin.routeToShortcutId(directRoute);
    }
    // FormKit `postCardAction({ action: 'router', params: { route: '/today' } })`
    // delivers the nested payload under `want.parameters['params']` as a JSON string
    // (or Record in some OS versions).
    const cardParams = params['params'];
    if (typeof cardParams === 'string' && cardParams.length > 0) {
      try {
        const decoded = JSON.parse(cardParams) as Record<string, Object>;
        const nestedShortcut = decoded['shortcutId'];
        if (typeof nestedShortcut === 'string' && nestedShortcut.length > 0) {
          return nestedShortcut;
        }
        const nestedRoute = decoded['route'];
        if (typeof nestedRoute === 'string' && nestedRoute.length > 0) {
          return SuperXdShortcutsPlugin.routeToShortcutId(nestedRoute);
        }
      } catch (_) {
      }
    } else if (typeof cardParams === 'object' && cardParams !== null) {
      const record = cardParams as Record<string, Object>;
      const nestedShortcut = record['shortcutId'];
      if (typeof nestedShortcut === 'string' && nestedShortcut.length > 0) {
        return nestedShortcut;
      }
      const nestedRoute = record['route'];
      if (typeof nestedRoute === 'string' && nestedRoute.length > 0) {
        return SuperXdShortcutsPlugin.routeToShortcutId(nestedRoute);
      }
    }
    return '';
  }

  private static routeToShortcutId(route: string): string {
    switch (route) {
      case '/today':
        return SuperXdShortcutsPlugin.NAV_TODAY_ID;
      case '/academic/records':
        return SuperXdShortcutsPlugin.NAV_SYNC_RECORDS_ID;
      default:
        return route;
    }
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
