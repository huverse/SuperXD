import { nativeErrorCode } from './NativeError';
import { identifier } from '@kit.AdsKit';
import { preferences } from '@kit.ArkData';
import { display } from '@kit.ArkUI';
import { BusinessError, deviceInfo } from '@kit.BasicServicesKit';
import { util } from '@kit.ArkTS';
import { i18n } from '@kit.LocalizationKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  FlutterPlugin,
  FlutterPluginBinding,
  MethodCall,
  MethodCallHandler,
  MethodChannel,
  MethodResult,
} from '@ohos/flutter_ohos';

const TAG = 'SuperXdChaoxingDevice';
const CHANNEL_NAME = 'superxd/chaoxing_device';
const PREFS_NAME = 'superxd_chaoxing_device';
const KEY_STABLE_ID = 'stable_device_id';

/**
 * HarmonyOS device facts & OAID probe (`superxd/chaoxing_device`):
 * Supplies device telemetry and `@kit.AdsKit` OAID for Chaoxing check-in protocol.
 * If OAID permission is denied or unavailable, returns empty string so Dart falls
 * back to its deterministic per-device random code cleanly.
 */
export class SuperXdChaoxingDevicePlugin implements FlutterPlugin, MethodCallHandler {
  private channel: MethodChannel | null = null;
  private store: preferences.Preferences | null = null;

  getUniqueClassName(): string {
    return TAG;
  }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.channel = new MethodChannel(binding.getBinaryMessenger(), CHANNEL_NAME);
    this.channel.setMethodCallHandler(this);
    try {
      this.store = preferences.getPreferencesSync(binding.getApplicationContext(), { name: PREFS_NAME });
    } catch (err) {
      hilog.warn(0x0000, TAG, 'preferences init failed code=%{public}d', nativeErrorCode(err));
    }
  }

  onDetachedFromEngine(_binding: FlutterPluginBinding): void {
    this.channel?.setMethodCallHandler(null);
    this.channel = null;
    this.store = null;
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    switch (call.method) {
      case 'deviceInfo':
        this.readDeviceInfo(result);
        break;
      case 'oaid':
        this.readOaid(result);
        break;
      default:
        result.notImplemented();
        break;
    }
  }

  private stableDeviceId(): string {
    try {
      if (this.store !== null) {
        const existing = this.store.getSync(KEY_STABLE_ID, '') as string;
        if (existing.length > 0) {
          return existing;
        }
        const generated = util.generateRandomUUID(true).replace(/-/g, '').substring(0, 16);
        this.store.putSync(KEY_STABLE_ID, generated);
        this.store.flush();
        return generated;
      }
    } catch (_) {
    }
    return '0000000000000000';
  }

  private readDeviceInfo(result: MethodResult): void {
    let width = 1080;
    let height = 2400;
    let density = '3.0';
    try {
      const def = display.getDefaultDisplaySync();
      width = def.width;
      height = def.height;
      density = def.densityPixels.toFixed(2);
    } catch (_) {
    }
    let locale = 'zh-CN';
    try {
      locale = i18n.System.getSystemLocale();
    } catch (_) {
    }
    const facts = new Map<string, Object>();
    facts.set('androidId', this.stableDeviceId());
    facts.set('fingerprint', deviceInfo.displayVersion || deviceInfo.osFullName || 'HarmonyOS');
    facts.set('mediaDrmId', '');
    facts.set('osVersion', deviceInfo.osFullName || 'HarmonyOS');
    facts.set('language', locale);
    facts.set('brand', deviceInfo.brand || 'HUAWEI');
    facts.set('board', deviceInfo.hardwareModel || deviceInfo.productModel || '');
    facts.set('hardware', deviceInfo.hardwareModel || '');
    facts.set('model', deviceInfo.marketName || deviceInfo.productModel || 'HarmonyOS');
    facts.set('abis', deviceInfo.abiList || 'arm64-v8a');
    facts.set('width', width);
    facts.set('height', height);
    facts.set('density', density);
    result.success(facts);
  }

  private readOaid(result: MethodResult): void {
    try {
      identifier.getOAID().then((oaid: string) => {
        result.success(oaid ?? '');
      }).catch((err: BusinessError) => {
        hilog.debug(0x0000, TAG, 'getOAID unavailable code=%{public}d', err.code);
        result.success('');
      });
    } catch (_) {
      result.success('');
    }
  }
}
