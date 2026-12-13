import { SuperXdRequestsPlugin } from '../plugins/SuperXdRequestsPlugin';
import { insightIntent, InsightIntentExecutor } from '@kit.AbilityKit';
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
        const answer = await SuperXdRequestsPlugin.queryCourse();
        if (!answer) return { code: 1 };
        const data: Record<string, Object> = { 'answer': answer };
        return { code: 0, result: data };
      }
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
