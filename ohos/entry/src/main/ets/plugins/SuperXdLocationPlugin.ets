import { nativeErrorCode } from './NativeError';
import { Want } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { geoLocationManager } from '@kit.LocationKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  FlutterPlugin,
  FlutterPluginBinding,
  MethodCall,
  MethodCallHandler,
  MethodChannel,
  MethodResult,
} from '@ohos/flutter_ohos';
import { SuperXdHostState } from './SuperXdHostState';

const TAG = 'SuperXdLocation';
const LOCATION_CHANNEL = 'superxd/location';
const SETTINGS_CHANNEL = 'superxd/location_settings';

/**
 * HarmonyOS LocationKit bridge (`superxd/location` + `superxd/location_settings`):
 * Single-shot foreground WGS-84 fix (with optional accuracy priority & meter accuracy)
 * for Pangguai store/order verification and Chaoxing check-in map, plus deep-link
 * into HarmonyOS system location settings.
 */
export class SuperXdLocationPlugin implements FlutterPlugin {
  private locationChannel: MethodChannel | null = null;
  private settingsChannel: MethodChannel | null = null;

  getUniqueClassName(): string {
    return TAG;
  }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.locationChannel = new MethodChannel(binding.getBinaryMessenger(), LOCATION_CHANNEL);
    const locationHandler: MethodCallHandler = {
      onMethodCall: (call: MethodCall, result: MethodResult): void => {
        if (call.method !== 'current') {
          result.notImplemented();
          return;
        }
        this.getCurrentLocation(call, result);
      },
    };
    this.locationChannel.setMethodCallHandler(locationHandler);

    this.settingsChannel = new MethodChannel(binding.getBinaryMessenger(), SETTINGS_CHANNEL);
    const settingsHandler: MethodCallHandler = {
      onMethodCall: (call: MethodCall, result: MethodResult): void => {
        if (call.method !== 'open') {
          result.notImplemented();
          return;
        }
        this.openLocationSettings(result);
      },
    };
    this.settingsChannel.setMethodCallHandler(settingsHandler);
  }

  onDetachedFromEngine(_binding: FlutterPluginBinding): void {
    this.locationChannel?.setMethodCallHandler(null);
    this.locationChannel = null;
    this.settingsChannel?.setMethodCallHandler(null);
    this.settingsChannel = null;
  }

  private getCurrentLocation(call: MethodCall, result: MethodResult): void {
    try {
      if (!geoLocationManager.isLocationEnabled()) {
        result.error('disabled', '系统定位开关未开启', null);
        return;
      }
    } catch (err) {
      hilog.warn(0x0000, TAG, 'isLocationEnabled failed code=%{public}d', nativeErrorCode(err));
    }

    const rawTimeout = (call.argument('timeoutMs') as number | null) ?? 10000;
    const timeoutMs = Math.min(Math.max(Math.round(rawTimeout), 1000), 15000);
    const rawPriority = call.argument('priority') as string | null;
    const locatingPriority = rawPriority === 'accuracy'
      ? geoLocationManager.LocatingPriority.PRIORITY_ACCURACY
      : geoLocationManager.LocatingPriority.PRIORITY_LOCATING_SPEED;
    const request: geoLocationManager.SingleLocationRequest = {
      locatingPriority,
      locatingTimeoutMs: timeoutMs,
    };

    try {
      geoLocationManager.getCurrentLocation(request).then((loc: geoLocationManager.Location) => {
        const out = new Map<string, Object>();
        out.set('latitude', loc.latitude);
        out.set('longitude', loc.longitude);
        const accuracy = Number.isFinite(loc.accuracy) && loc.accuracy >= 0 ? loc.accuracy : 0;
        out.set('accuracy', accuracy);
        result.success(out);
      }).catch((err: BusinessError) => {
        hilog.warn(0x0000, TAG, 'getCurrentLocation failed code=%{public}d', err.code);
        if (err.code === 201) {
          result.error('denied', '未授予位置权限', null);
        } else if (err.code === 3301100) {
          result.error('disabled', '系统定位开关未开启', null);
        } else {
          result.error('unavailable', err.message ?? '未能取得当前位置', null);
        }
      });
    } catch (err) {
      const be = err as BusinessError;
      if (be.code === 201) {
        result.error('denied', '未授予位置权限', null);
      } else if (be.code === 3301100) {
        result.error('disabled', '系统定位开关未开启', null);
      } else {
        result.error('unavailable', '定位服务暂不可用', null);
      }
    }
  }

  private openLocationSettings(result: MethodResult): void {
    const context = SuperXdHostState.getInstance().getAbilityContext();
    if (context === null) {
      result.success(null);
      return;
    }
    const want: Want = {
      bundleName: 'com.huawei.hmos.settings',
      abilityName: 'com.huawei.hmos.settings.MainAbility',
      uri: 'location_manager_settings',
    };
    context.startAbility(want).then(() => {
      result.success(null);
    }).catch((err: BusinessError) => {
      hilog.warn(0x0000, TAG, 'openLocationSettings failed code=%{public}d', err.code);
      result.success(null);
    });
  }
}
