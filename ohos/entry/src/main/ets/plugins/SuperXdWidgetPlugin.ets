import { nativeErrorCode } from './NativeError';
import { common, Want } from '@kit.AbilityKit';
import { deviceInfo } from '@kit.BasicServicesKit';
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
  private pending: Promise<void> = Promise.resolve();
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
      result.error('WIDGET_UNAVAILABLE', '卡片服务未连接', null);
      return;
    }
    switch (call.method) {
      case 'publish':
      case 'publishManga':
      case 'publishAnime':
      case 'retryAnimeClear':
      case 'theme': {
        const publish = call.method !== 'theme';
        const retry = call.method === 'retryAnimeClear';
        const name = retry || call.method === 'publishAnime' ? 'anime_card'
          : call.method === 'publishManga' ? 'manga_card' : 'course_card';
        const value = retry ? '{"items":[]}' : call.argument(publish ? 'snapshot' : 'theme') as string | null;
        if (typeof value !== 'string' || !value) {
          result.error('WIDGET_ARGUMENT', '卡片数据不完整', null);
          return;
        }
        // 主题与快照共享队列，旧的系统更新不能晚于新账号的更新提交。
        this.pending = this.pending.then(async () => {
          if (retry && !CourseWidgetStore.animeClearPending(ctx)) {
            result.success(null);
            return;
          }
          if (publish) {
            let snapshot = '';
            try {
              snapshot = CourseWidgetStore.saveSnapshot(ctx, value, name);
            } finally {
              // 使用本次数据，避免回读失败把有效内容变成空卡片。写失败则撤下旧内容。
              await this.refreshAllForms(ctx, [name], snapshot);
            }
            if (name === 'anime_card' && !snapshot) CourseWidgetStore.confirmAnimeClear(ctx);
          } else {
            CourseWidgetStore.saveTheme(ctx, value);
            await this.refreshAllForms(ctx, ['course_card', 'toolbox_card', 'manga_card', 'anime_card'], undefined, value);
          }
          result.success(null);
        }).catch((error: Error) => {
          hilog.warn(0x0000, TAG, 'widget update failed code=%{public}d', nativeErrorCode(error));
          result.error('WIDGET_UPDATE_FAILED', '未能更新全部桌面卡片', null);
        });
        break;
      }
      case 'openFormManager':
      case 'openAnimeFormManager':
      case 'openMangaFormManager': {
        this.openFormManager(result, call.method === 'openAnimeFormManager' ? 'anime_card'
          : call.method === 'openMangaFormManager' ? 'manga_card' : 'course_card');
        break;
      }
      default:
        result.notImplemented();
        break;
    }
  }

  private async refreshAllForms(ctx: common.Context, names: Array<string>, snapshot?: string, theme?: string): Promise<void> {
    let incomplete = false;
    for (const name of names) {
      const formIds = CourseWidgetStore.getFormIds(ctx, name);
      for (const id of formIds) {
        try {
          const dim = CourseWidgetStore.getFormDimension(ctx, id);
          const data = CourseWidgetStore.buildFormData(ctx, name, id, dim, snapshot, theme);
          await formProvider.updateForm(id, formBindingData.createFormBindingData(data));
        } catch (error) {
          const code = nativeErrorCode(error);
          if (code === 16501001) {
            if (!CourseWidgetStore.removeFormId(ctx, id)) incomplete = true;
          } else {
            incomplete = true;
            hilog.warn(0x0000, TAG, 'updateForm failed code=%{public}d', code);
          }
        }
      }
    }
    if (incomplete) throw new Error('incomplete widget refresh');
  }

  private openFormManager(result: MethodResult, name: string): void {
    if (deviceInfo.sdkApiVersion < 18) {
      result.success(false);
      return;
    }
    try {
      const want: Want = {
        bundleName: this.appContext?.applicationInfo?.name || 'com.superxd.superxd',
        abilityName: 'SuperXdFormAbility',
        parameters: {
          'ohos.extra.param.key.form_dimension': 2,
          'ohos.extra.param.key.form_name': name,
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
