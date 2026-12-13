import { nativeErrorCode } from './NativeError';
import { common, Want } from '@kit.AbilityKit';
import { BusinessError, deviceInfo } from '@kit.BasicServicesKit';
import { formBindingData, formProvider } from '@kit.FormKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  FlutterPlugin,
  FlutterPluginBinding,
  MethodCall,
  MethodCallHandler,
  MethodChannel,
  MethodResult,
} from '@ohos/flutter_ohos';
import { CourseWidgetStore } from '../widget/CourseWidgetStore';

const TAG = 'SuperXdWidget';
const CHANNEL_NAME = 'superxd/course_widget';

/**
 * HarmonyOS FormKit widget bridge (`superxd/course_widget`):
 * Persists timetable snapshot & theme from Dart and refreshes all pinned
 * desktop / standby cards immediately; supports API 18+ `openFormManager`.
 */
export class SuperXdWidgetPlugin implements FlutterPlugin, MethodCallHandler {
  private channel: MethodChannel | null = null;
  private appContext: common.Context | null = null;

  getUniqueClassName(): string {
    return TAG;
  }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.appContext = binding.getApplicationContext();
    this.channel = new MethodChannel(binding.getBinaryMessenger(), CHANNEL_NAME);
    this.channel.setMethodCallHandler(this);
  }

  onDetachedFromEngine(_binding: FlutterPluginBinding): void {
    this.channel?.setMethodCallHandler(null);
    this.channel = null;
    this.appContext = null;
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    const ctx = this.appContext;
    if (ctx === null) {
      result.success(null);
      return;
    }
    switch (call.method) {
      case 'publish': {
        const snapshot = call.argument('snapshot') as string | null;
        if (snapshot !== null) {
          CourseWidgetStore.saveSnapshot(ctx, snapshot);
          this.refreshAllForms(ctx);
        }
        result.success(null);
        break;
      }
      case 'theme': {
        const theme = call.argument('theme') as string | null;
        if (theme !== null) {
          CourseWidgetStore.saveTheme(ctx, theme);
          this.refreshAllForms(ctx);
        }
        result.success(null);
        break;
      }
      case 'openFormManager': {
        this.openFormManager(result);
        break;
      }
      default:
        result.notImplemented();
        break;
    }
  }

  private refreshAllForms(ctx: common.Context): void {
    const formIds = CourseWidgetStore.getFormIds(ctx);
    if (formIds.length === 0) {
      return;
    }
    for (let i = 0; i < formIds.length; i++) {
      const id = formIds[i];
      const dim = CourseWidgetStore.getFormDimension(ctx, id);
      const data = CourseWidgetStore.buildBindData(ctx, dim);
      const binding = formBindingData.createFormBindingData(data);
      formProvider.updateForm(id, binding).catch((err: BusinessError) => {
        hilog.debug(0x0000, TAG, 'updateForm failed code=%{public}d', err.code);
        if (err.code === 16501001) {
          CourseWidgetStore.removeFormId(ctx, id);
        }
      });
    }
  }

  private openFormManager(result: MethodResult): void {
    if (deviceInfo.sdkApiVersion < 18) {
      result.success(false);
      return;
    }
    try {
      const want: Want = {
        bundleName: 'com.superxd.superxd',
        abilityName: 'SuperXdFormAbility',
        parameters: {
          'ohos.extra.param.key.form_dimension': 2,
          'ohos.extra.param.key.form_name': 'course_card',
          'ohos.extra.param.key.module_name': 'entry',
        },
      };
      formProvider.openFormManager(want);
      result.success(true);
    } catch (err) {
      hilog.warn(0x0000, TAG, 'openFormManager failed code=%{public}d', nativeErrorCode(err));
      result.success(false);
    }
  }
}
