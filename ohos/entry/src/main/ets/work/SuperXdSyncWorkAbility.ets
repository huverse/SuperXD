import { preferences } from '@kit.ArkData';
import { workScheduler, WorkSchedulerExtensionAbility } from '@kit.BackgroundTasksKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { formBindingData, formProvider } from '@kit.FormKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { CourseWidgetStore } from '../widget/CourseWidgetStore';

const TAG = 'SuperXdSyncWork';
const SYNC_PREFS = 'superxd_bg_sync';

/**
 * HarmonyOS BackgroundTasksKit deferred task extension (`workScheduler`).
 * Periodically woken by the OS when network conditions allow: refreshes all
 * pinned FormKit course widgets to keep the desktop timeline up to date and
 * records the wake timestamp for diagnostics.
 */
export default class SuperXdSyncWorkAbility extends WorkSchedulerExtensionAbility {
  onWorkStart(work: workScheduler.WorkInfo): void {
    hilog.info(0x0000, TAG, 'onWorkStart workId=%{public}d', work.workId);
    try {
      const store = preferences.getPreferencesSync(this.context, { name: SYNC_PREFS });
      store.putSync('last_work_start_ms', Date.now());
      store.flushSync();
    } catch (_) {
    }

    try {
      const formIds = CourseWidgetStore.getFormIds(this.context);
      if (formIds.length > 0) {
        for (let i = 0; i < formIds.length; i++) {
          const id = formIds[i];
          const dim = CourseWidgetStore.getFormDimension(this.context, id);
          const bind = formBindingData.createFormBindingData(CourseWidgetStore.buildBindData(this.context, dim));
          formProvider.updateForm(id, bind).catch((err: BusinessError) => {
            hilog.debug(0x0000, TAG, 'work widget update id=%{public}s code=%{public}d', id, err.code);
            if (err.code === 16501001) {
              CourseWidgetStore.removeFormId(this.context, id);
            }
          });
        }
      }
    } catch (err) {
      hilog.warn(0x0000, TAG, 'widget refresh failed: %{public}s', JSON.stringify(err));
    }
  }

  onWorkStop(work: workScheduler.WorkInfo): void {
    hilog.info(0x0000, TAG, 'onWorkStop workId=%{public}d', work.workId);
  }
}
