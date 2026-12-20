import { BusinessError, deviceInfo } from '@kit.BasicServicesKit';
import { dlpAntiPeep } from '@kit.DeviceSecurityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  EventChannel,
  EventSink,
  FlutterPlugin,
  FlutterPluginBinding,
  MethodCall,
  MethodCallHandler,
  MethodChannel,
  MethodResult,
  StreamHandler,
} from '@ohos/flutter_ohos';

import { nativeErrorCode } from './NativeError';
import { SuperXdHostState } from './SuperXdHostState';

const TAG = 'SuperXdAntiPeep';
const METHOD_CHANNEL = 'superxd/anti_peep';
const EVENT_CHANNEL = 'superxd/anti_peep_events';

/**
 * HarmonyOS privacy & anti-peep bridge (`superxd/anti_peep` + `superxd/anti_peep_events`):
 * - Window anti-screenshot/recording mode (`setWindowPrivacyMode`) with
 *   `ohos.permission.PRIVACY_WINDOW`. Acknowledge only after the window confirms.
 * - `@kit.DeviceSecurityKit` `dlpAntiPeep` gaze anti-peep detection (API 20+/23+),
 *   gracefully guarded by `canIUse` + error `201` fallback when ACL `DLP_GET_HIDE_STATUS`
 *   is not granted on personal debug profiles.
 */
export class SuperXdAntiPeepPlugin implements FlutterPlugin, MethodCallHandler, StreamHandler {
  private methodChannel: MethodChannel | null = null;
  private eventChannel: EventChannel | null = null;
  private eventSink: EventSink | null = null;
  private watching: boolean = false;
  private privacyRefCount: number = 0;
  private displayRefCount: number = 0;
  private privacyQueue: Promise<void> = Promise.resolve();

  private readonly onAntiPeepChanged = (status: dlpAntiPeep.DlpAntiPeepStatus): void => {
    const label = status === dlpAntiPeep.DlpAntiPeepStatus.HIDE ? 'hide' : 'pass';
    this.eventSink?.success(label);
  };

  getUniqueClassName(): string {
    return TAG;
  }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.methodChannel = new MethodChannel(binding.getBinaryMessenger(), METHOD_CHANNEL);
    this.methodChannel.setMethodCallHandler(this);
    this.eventChannel = new EventChannel(binding.getBinaryMessenger(), EVENT_CHANNEL);
    this.eventChannel.setStreamHandler(this);
  }

  onDetachedFromEngine(_binding: FlutterPluginBinding): void {
    this.stopWatch();
    this.queuePrivacy(false, false, null);
    this.eventChannel?.setStreamHandler(null);
    this.eventChannel = null;
    this.methodChannel?.setMethodCallHandler(null);
    this.methodChannel = null;
    this.eventSink = null;
  }

  onListen(_args: Object, events: EventSink): void {
    this.eventSink = events;
    this.startWatch();
  }

  onCancel(_args: Object): void {
    this.stopWatch();
    this.eventSink = null;
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    switch (call.method) {
      case 'isAvailable':
        result.success(this.isDlpAntiPeepAvailable());
        break;
      case 'isSwitchOn':
        this.checkSwitchOn(result);
        break;
      case 'requestOptions':
        this.requestOptions(result);
        break;
      case 'setMaskLayer':
        this.setMaskLayer(result);
        break;
      case 'passAntiPeep':
        this.passAntiPeep(result);
        break;
      case 'pushPrivacy':
      case 'popPrivacy':
        this.queuePrivacy(call.method === 'pushPrivacy', call.args === 'display', result);
        break;
      default:
        result.notImplemented();
        break;
    }
  }

  private isDlpAntiPeepAvailable(): boolean {
    if (deviceInfo.sdkApiVersion < 20) {
      return false;
    }
    try {
      return canIUse('SystemCapability.Security.DlpAntiPeep');
    } catch (_) {
      return false;
    }
  }

  private queuePrivacy(push: boolean, display: boolean, result: MethodResult | null): void {
    this.privacyQueue = this.privacyQueue.then(async () => {
      // 防窥组件即使开启失败也会发出 pop，不能扣掉等待过确认的页面租约。
      const owned = display ? this.displayRefCount : this.privacyRefCount - this.displayRefCount;
      if (result === null) {
        this.privacyRefCount = 0;
        this.displayRefCount = 0;
      } else if (!push && owned > 0) {
        this.privacyRefCount--;
        if (display) this.displayRefCount--;
      }
      const host = SuperXdHostState.getInstance();
      const win = host.getMainWindow();
      if (win === null) {
        result?.error('NO_WINDOW', 'Main window unavailable', null);
        return;
      }
      const enabled = push || this.privacyRefCount > 0;
      await win.setWindowPrivacyMode(enabled);
      if (win !== host.getMainWindow()) {
        result?.error('NO_WINDOW', 'Main window unavailable', null);
        return;
      }
      // 只有主窗口确认生效才能登记，失败时不留下虚假的引用。
      if (push) {
        this.privacyRefCount++;
        if (display) this.displayRefCount++;
      }
      result?.success(enabled);
    }).catch((error: Object) => {
      const code = nativeErrorCode(error);
      hilog.warn(0x0000, TAG, 'setWindowPrivacyMode failed code=%{public}d', code);
      result?.error('PRIVACY_FAILED', String(code), null);
    });
  }

  private checkSwitchOn(result: MethodResult): void {
    if (!this.isDlpAntiPeepAvailable()) {
      result.success(false);
      return;
    }
    try {
      dlpAntiPeep.isDlpAntiPeepSwitchOn().then((enabled: boolean) => {
        result.success(enabled);
      }).catch((err: BusinessError) => {
        hilog.debug(0x0000, TAG, 'isDlpAntiPeepSwitchOn unavailable code=%{public}d', err.code);
        result.success(false);
      });
    } catch (_) {
      result.success(false);
    }
  }

  private requestOptions(result: MethodResult): void {
    const context = SuperXdHostState.getInstance().getAbilityContext();
    if (!this.isDlpAntiPeepAvailable() || deviceInfo.sdkApiVersion < 23 || context === null) {
      result.success('unavailable');
      return;
    }
    try {
      dlpAntiPeep.requestAntiPeepOptions(context).then((res: dlpAntiPeep.AntiPeepOptionsResult) => {
        if (res === dlpAntiPeep.AntiPeepOptionsResult.SUCCESS) {
          result.success('enabled');
        } else if (res === dlpAntiPeep.AntiPeepOptionsResult.ALREADY_ON) {
          result.success('already_on');
        } else {
          result.success('failed');
        }
      }).catch((err: BusinessError) => {
        hilog.debug(0x0000, TAG, 'requestAntiPeepOptions unavailable code=%{public}d', err.code);
        result.success('unavailable');
      });
    } catch (_) {
      result.success('unavailable');
    }
  }

  private setMaskLayer(result: MethodResult): void {
    const win = SuperXdHostState.getInstance().getMainWindow();
    if (!this.isDlpAntiPeepAvailable() || win === null) {
      result.success(false);
      return;
    }
    try {
      const windowId = win.getWindowProperties().id;
      dlpAntiPeep.setAntiPeepMaskLayer(windowId).then(() => {
        result.success(true);
      }).catch((err: BusinessError) => {
        hilog.debug(0x0000, TAG, 'setAntiPeepMaskLayer unavailable code=%{public}d', err.code);
        result.success(false);
      });
    } catch (_) {
      result.success(false);
    }
  }

  private passAntiPeep(result: MethodResult): void {
    if (!this.isDlpAntiPeepAvailable()) {
      result.success(false);
      return;
    }
    try {
      dlpAntiPeep.passDlpAntiPeepInfo();
      result.success(true);
    } catch (_) {
      result.success(false);
    }
  }

  private startWatch(): void {
    if (this.watching || !this.isDlpAntiPeepAvailable()) {
      return;
    }
    try {
      dlpAntiPeep.on('dlpAntiPeep', this.onAntiPeepChanged);
      this.watching = true;
      const current = dlpAntiPeep.getDlpAntiPeepInfo();
      this.onAntiPeepChanged(current);
    } catch (err) {
      const be = err as BusinessError;
      hilog.debug(0x0000, TAG, 'dlpAntiPeep watch unavailable code=%{public}d', be.code ?? -1);
      this.watching = false;
    }
  }

  private stopWatch(): void {
    if (!this.watching) {
      return;
    }
    this.watching = false;
    try {
      dlpAntiPeep.off('dlpAntiPeep', this.onAntiPeepChanged);
    } catch (_) {
    }
  }
}
