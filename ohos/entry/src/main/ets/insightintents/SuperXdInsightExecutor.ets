import { SuperXdRequestsPlugin } from '../plugins/SuperXdRequestsPlugin';
import { deviceInfo } from '@kit.BasicServicesKit';
import { insightIntent, InsightIntentExecutor, insightIntentProvider } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { SuperXdShortcutsPlugin } from '../plugins/SuperXdShortcutsPlugin';

const TAG = 'SuperXdInsight';

/**
 * HarmonyOS IntentsKit executor (`insight_intent.json`) for Xiaoyi voice &
 * system suggestions: routes campus intents directly into the mounted Flutter
 * shell (cold-start or warm-start) without reloading `FlutterPage`.
 */
export default class SuperXdInsightExecutor extends InsightIntentExecutor {
  async onExecuteInUIAbilityForegroundMode(
    intentName: string,
    _params: Record<string, Object>,
    _windowStage: window.WindowStage,
  ): Promise<insightIntent.ExecuteResult> {
    hilog.info(0x0000, TAG, 'execute intent');
    switch (intentName) {
      case 'QueryNextCourse': {
        // onForeground 可能排在意图返回之后。允许系统先进入前台，确认后只回送给原始实例。
        if (deviceInfo.sdkApiVersion >= 23) {
          try {
            const id = this.context.instanceId;
            this.context.setReturnModeForUIAbilityForeground(insightIntent.ReturnMode.FUNCTION);
            SuperXdRequestsPlugin.queryCourse().then(async (answer: string) => {
              const result: insightIntent.ExecuteResult = { code: answer ? 0 : 1 };
              if (answer) {
                const data: Record<string, Object> = { 'answer': answer };
                result.result = data;
              }
              await insightIntentProvider.sendExecuteResult(id, result);
            }).catch(() => {
              hilog.warn(0x0000, TAG, 'deferred result unavailable');
            });
            return { code: 0 };
          } catch (_) {
            return { code: 1 };
          }
        }
        const answer = await SuperXdRequestsPlugin.queryCourse();
        if (!answer) return { code: 1 };
        const data: Record<string, Object> = { 'answer': answer };
        return { code: 0, result: data };
      }
      case 'OpenSchedule':
        SuperXdShortcutsPlugin.dispatchShortcut('nav.schedule', true);
        break;
      case 'OpenGrades':
        SuperXdShortcutsPlugin.dispatchShortcut('nav.grades', true);
        break;
      case 'OpenShortVideoParser':
        SuperXdShortcutsPlugin.dispatchShortcut('nav.video_parse', true);
        break;
      case 'OpenChaoxingCheckIn':
        SuperXdShortcutsPlugin.dispatchShortcut('nav.chaoxing', true);
        break;
      case 'OpenParcelIdentity':
        SuperXdShortcutsPlugin.dispatchShortcut('express.identity', true);
        break;
      case 'ScanShowerCode':
        SuperXdShortcutsPlugin.dispatchShortcut('life.zhuli.scan', true);
        break;
      case 'ViewTodaySchedule':
        SuperXdShortcutsPlugin.dispatchShortcut(SuperXdShortcutsPlugin.NAV_TODAY_ID, true);
        break;
      default:
        break;
    }
    const result: insightIntent.ExecuteResult = {
      code: 0,
    };
    return result;
  }
}
