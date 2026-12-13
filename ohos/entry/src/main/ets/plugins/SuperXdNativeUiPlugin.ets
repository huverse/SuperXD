import { WindowOrientation } from './WindowOrientation';
import { nativeErrorCode } from './NativeError';
import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { promptAction } from '@kit.ArkUI';
import { commonEventManager, deviceInfo, power } from '@kit.BasicServicesKit';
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

const TAG = 'SuperXdNativeUi';
const CHANNEL_NAME = 'superxd/native_ui';
const DESTRUCTIVE_HEX = '#D93025';
const CANCEL_HEX_LIGHT = '#5F6B7A';
const CANCEL_HEX_DARK = '#9AA5B4';
const DEFAULT_ACCENT_HEX = '#1E7E6C';

function isPowerSaveMode(): boolean {
  try {
    const mode = power.getPowerMode();
    return mode === power.DevicePowerMode.MODE_POWER_SAVE ||
      mode === power.DevicePowerMode.MODE_EXTREME_POWER_SAVE ||
      mode === 650; // MODE_CUSTOM_POWER_SAVE (API 20+)
  } catch (_) {
    return false;
  }
}

function argbToHex(argb: number): string {
  const rgb = (argb & 0x00FFFFFF) >>> 0;
  return `#${rgb.toString(16).padStart(6, '0').toUpperCase()}`;
}

function parseIsoDay(iso: string): Date | null {
  const parts = iso.split('-');
  if (parts.length !== 3) {
    return null;
  }
  const y = Number(parts[0]);
  const m = Number(parts[1]);
  const d = Number(parts[2]);
  if (Number.isNaN(y) || Number.isNaN(m) || Number.isNaN(d)) {
    return null;
  }
  return new Date(y, m - 1, d);
}

function formatIsoDay(date: Date): string {
  const y = date.getFullYear().toString().padStart(4, '0');
  const m = (date.getMonth() + 1).toString().padStart(2, '0');
  const d = date.getDate().toString().padStart(2, '0');
  return `${y}-${m}-${d}`;
}

/**
 * HarmonyOS 26 Native UI bridge (`superxd/native_ui`):
 * - Power-save state pull & real-time broadcast push (`lowPower`)
 * - In-app dark/light + accent appearance synchronization (`appearance`)
 * - Native Immersive Light Sense dialogs, action sheets, and date pickers
 *   (`alert`, `menu`, `date`) when targetSdkVersion >= 26.0.0
 * - Window anti-screenshot privacy toggle (`privacyMode`) and material probe
 *   (`materialInfo`)
 */
export class SuperXdNativeUiPlugin implements FlutterPlugin, MethodCallHandler {
  private readonly orientation: WindowOrientation;

  constructor(orientation: WindowOrientation) {
    this.orientation = orientation;
  }

  private channel: MethodChannel | null = null;
  private appContext: common.Context | null = null;
  private subscriber: commonEventManager.CommonEventSubscriber | null = null;
  private isDark: boolean = false;
  private appliedMode: ConfigurationConstant.ColorMode | null = null;
  private accentHex: string = DEFAULT_ACCENT_HEX;
  private readonly onForegroundCallback = (): void => {
    this.channel?.invokeMethod('lowPower', isPowerSaveMode());
  };

  getUniqueClassName(): string {
    return TAG;
  }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.appContext = binding.getApplicationContext();
    this.channel = new MethodChannel(binding.getBinaryMessenger(), CHANNEL_NAME);
    this.channel.setMethodCallHandler(this);
    SuperXdHostState.getInstance().addForegroundListener(this.onForegroundCallback);
    this.subscribePowerMode();
  }

  onDetachedFromEngine(_binding: FlutterPluginBinding): void {
    SuperXdHostState.getInstance().removeForegroundListener(this.onForegroundCallback);
    this.unsubscribePowerMode();
    this.channel?.setMethodCallHandler(null);
    this.channel = null;
    this.appContext = null;
  }

  notifySurfaceWake(): void {
    this.channel?.invokeMethod('surfaceWake', null);
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    switch (call.method) {
      case 'cinemaLandscape':
        this.orientation.setCinemaLandscape(call.argument('landscape') === true).then(() => result.success(null));
        break;
      case 'lowPower':
        result.success(isPowerSaveMode());
        break;
      case 'appearance':
        this.applyAppearance(call);
        result.success(null);
        break;
      case 'alert':
        this.showAlert(call, result);
        break;
      case 'menu':
        this.showMenu(call, result);
        break;
      case 'date':
        this.showDatePicker(call, result);
        break;
      case 'privacyMode':
        this.setPrivacyMode(call, result);
        break;
      case 'materialInfo':
        this.getMaterialInfo(result);
        break;
      default:
        result.notImplemented();
        break;
    }
  }

  private subscribePowerMode(): void {
    const subscribeInfo: commonEventManager.CommonEventSubscribeInfo = {
      events: [commonEventManager.Support.COMMON_EVENT_POWER_SAVE_MODE_CHANGED],
    };
    commonEventManager.createSubscriber(subscribeInfo).then((sub: commonEventManager.CommonEventSubscriber) => {
      this.subscriber = sub;
      commonEventManager.subscribe(sub, (err, _data) => {
        if (err) {
          hilog.warn(0x0000, TAG, 'power mode event error code=%{public}d', nativeErrorCode(err));
          return;
        }
        this.channel?.invokeMethod('lowPower', isPowerSaveMode());
      });
    }).catch((err: Object) => {
      hilog.warn(0x0000, TAG, 'createSubscriber failed code=%{public}d', nativeErrorCode(err));
    });
  }

  private unsubscribePowerMode(): void {
    const sub = this.subscriber;
    this.subscriber = null;
    if (sub !== null) {
      try {
        commonEventManager.unsubscribe(sub);
      } catch (_) {
      }
    }
  }

  private applyAppearance(call: MethodCall): void {
    const mode = call.argument('mode') as string | null;
    const colorMode = mode === 'dark' ? ConfigurationConstant.ColorMode.COLOR_MODE_DARK :
      mode === 'light' ? ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT :
        ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET;
    const dark = call.argument('dark') === true;
    const tint = call.argument('tint') as number | null;
    this.isDark = dark;
    if (typeof tint === 'number') {
      this.accentHex = argbToHex(tint);
    }
    try {
      const ctx = this.appContext;
      if (ctx !== null && colorMode !== this.appliedMode) {
        ctx.getApplicationContext().setColorMode(colorMode);
        this.appliedMode = colorMode;
      }
    } catch (err) {
      hilog.warn(0x0000, TAG, 'setColorMode failed code=%{public}d', nativeErrorCode(err));
    }
    const win = SuperXdHostState.getInstance().getMainWindow();
    if (win !== null) {
      try {
        const barContent = dark ? '#FFFFFFFF' : '#FF111827';
        win.setWindowSystemBarProperties({
          statusBarColor: '#00000000',
          navigationBarColor: '#00000000',
          statusBarContentColor: barContent,
          navigationBarContentColor: barContent,
        });
      } catch (err) {
        hilog.warn(0x0000, TAG, 'setWindowSystemBarProperties failed code=%{public}d', nativeErrorCode(err));
      }
    }
  }

  private showAlert(call: MethodCall, result: MethodResult): void {
    const win = SuperXdHostState.getInstance().getMainWindow();
    const rawActions = call.argument('actions') as Array<Map<string, Object>> | null;
    if (win === null || rawActions === null || !Array.isArray(rawActions) || rawActions.length === 0) {
      result.error('NO_WINDOW', '无法弹出系统对话框', null);
      return;
    }
    const title = (call.argument('title') as string | null) ?? '';
    const message = (call.argument('message') as string | null) ?? '';
    const buttons: Array<promptAction.Button> = [];
    for (let i = 0; i < rawActions.length; i++) {
      const actionMap = rawActions[i];
      const text = (actionMap.get('title') as string | undefined) ?? '';
      const style = (actionMap.get('style') as string | undefined) ?? 'default';
      const preferred = actionMap.get('preferred') === true;
      let color = this.isDark ? '#E5E7EB' : '#1F2937';
      if (style === 'destructive') {
        color = DESTRUCTIVE_HEX;
      } else if (style === 'cancel') {
        color = this.isDark ? CANCEL_HEX_DARK : CANCEL_HEX_LIGHT;
      } else if (preferred) {
        color = this.accentHex;
      }
      buttons.push({ text: text, color: color });
    }
    try {
      const uiContext = win.getUIContext();
      uiContext.getPromptAction().showDialog({
        title: title.length > 0 ? title : undefined,
        message: message.length > 0 ? message : undefined,
        buttons: buttons,
      }).then((resp: promptAction.ShowDialogSuccessResponse) => {
        result.success(resp.index);
      }).catch((_err: Object) => {
        result.success(null);
      });
    } catch (err) {
      hilog.error(0x0000, TAG, 'showAlert failed code=%{public}d', nativeErrorCode(err));
      result.error('ALERT_FAILED', '对话框弹出失败', null);
    }
  }

  private showMenu(call: MethodCall, result: MethodResult): void {
    const win = SuperXdHostState.getInstance().getMainWindow();
    const rawItems = call.argument('items') as Array<Map<string, Object>> | null;
    if (win === null || rawItems === null || !Array.isArray(rawItems) || rawItems.length === 0) {
      result.error('NO_WINDOW', '无法弹出系统菜单', null);
      return;
    }
    let answered = false;
    const finish = (index: number | null): void => {
      if (answered) {
        return;
      }
      answered = true;
      result.success(index);
    };
    const uiContext = win.getUIContext();
    // 6 项及以内优先使用 HarmonyOS 原生 showActionMenu（支持沉浸光感、破坏性红字、选中主色与紧凑行距）；
    // 超过 6 项（如多学期/学校长列表）走带标题与取消按钮的 ActionSheet，避免空标题导致首行贴边。
    if (rawItems.length <= 6) {
      const buttons: Array<promptAction.Button> = [];
      for (let i = 0; i < rawItems.length; i++) {
        const itemMap = rawItems[i];
        const rawTitle = (itemMap.get('title') as string | undefined) ?? '';
        const checked = itemMap.get('checked') === true;
        const destructive = itemMap.get('destructive') === true;
        const label = checked ? `✓ ${rawTitle}` : rawTitle;
        let color = this.isDark ? '#E5E7EB' : '#1F2937';
        if (destructive) {
          color = DESTRUCTIVE_HEX;
        } else if (checked) {
          color = this.accentHex;
        }
        buttons.push({ text: label, color: color });
      }
      const menuButtons = buttons as [
        promptAction.Button,
        promptAction.Button?,
        promptAction.Button?,
        promptAction.Button?,
        promptAction.Button?,
        promptAction.Button?,
      ];
      try {
        uiContext.getPromptAction().showActionMenu({
          buttons: menuButtons,
        }).then((resp: promptAction.ActionMenuSuccessResponse) => {
          finish(resp.index);
        }).catch((_err: Object) => {
          finish(null);
        });
      } catch (err) {
        hilog.error(0x0000, TAG, 'showActionMenu failed code=%{public}d', nativeErrorCode(err));
        finish(null);
      }
      return;
    }
    const sheets: Array<SheetInfo> = [];
    for (let i = 0; i < rawItems.length; i++) {
      const idx = i;
      const itemMap = rawItems[i];
      const rawTitle = (itemMap.get('title') as string | undefined) ?? '';
      const checked = itemMap.get('checked') === true;
      const label = checked ? `✓ ${rawTitle}` : rawTitle;
      sheets.push({
        title: label,
        action: () => {
          finish(idx);
        },
      });
    }
    try {
      uiContext.showActionSheet({
        title: '请选择',
        message: '',
        autoCancel: true,
        confirm: {
          value: '取消',
          action: () => {
            finish(null);
          },
        },
        sheets: sheets,
        cancel: () => {
          finish(null);
        },
      });
    } catch (err) {
      hilog.error(0x0000, TAG, 'showMenu failed code=%{public}d', nativeErrorCode(err));
      finish(null);
    }
  }

  private showDatePicker(call: MethodCall, result: MethodResult): void {
    const win = SuperXdHostState.getInstance().getMainWindow();
    const initialStr = call.argument('initial') as string | null;
    const firstStr = call.argument('first') as string | null;
    const lastStr = call.argument('last') as string | null;
    if (win === null || initialStr === null || firstStr === null || lastStr === null) {
      result.error('NO_WINDOW', '无法打开系统日期选择', null);
      return;
    }
    const initial = parseIsoDay(initialStr);
    const first = parseIsoDay(firstStr);
    const last = parseIsoDay(lastStr);
    if (initial === null || first === null || last === null) {
      result.error('BAD_ARGUMENTS', '日期格式无效', null);
      return;
    }
    let answered = false;
    const finish = (iso: string | null): void => {
      if (answered) {
        return;
      }
      answered = true;
      result.success(iso);
    };
    try {
      const uiContext = win.getUIContext();
      uiContext.showDatePickerDialog({
        start: first,
        end: last,
        selected: initial,
        lunar: false,
        lunarSwitch: false,
        onDateAccept: (picked: Date) => {
          finish(formatIsoDay(picked));
        },
        onCancel: () => {
          finish(null);
        },
      });
    } catch (err) {
      hilog.error(0x0000, TAG, 'showDatePicker failed code=%{public}d', nativeErrorCode(err));
      finish(null);
    }
  }

  private setPrivacyMode(call: MethodCall, result: MethodResult): void {
    const win = SuperXdHostState.getInstance().getMainWindow();
    const enabled = call.argument('enabled') === true;
    if (win === null) {
      result.success(false);
      return;
    }
    win.setWindowPrivacyMode(enabled).then(() => {
      result.success(true);
    }).catch((err: Object) => {
      hilog.warn(0x0000, TAG, 'setWindowPrivacyMode failed code=%{public}d', nativeErrorCode(err));
      result.success(false);
    });
  }

  private getMaterialInfo(result: MethodResult): void {
    const info = new Map<string, Object>();
    info.set('sdkApiVersion', deviceInfo.sdkApiVersion);
    info.set('immersiveSupported', deviceInfo.sdkApiVersion >= 26);
    result.success(info);
  }
}
