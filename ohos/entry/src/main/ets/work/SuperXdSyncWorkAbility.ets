import { nativeErrorCode } from '../plugins/NativeError';
import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { workScheduler, WorkSchedulerExtensionAbility } from '@kit.BackgroundTasksKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { formBindingData, formProvider } from '@kit.FormKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  DartCallback,
  FlutterCallbackInformation,
  FlutterEngine,
  MethodCall,
  MethodChannel,
  MethodResult,
} from '@ohos/flutter_ohos';
import { GeneratedPluginRegistrant } from '../plugins/GeneratedPluginRegistrant';
import { SuperXdBackgroundSyncPlugin } from '../plugins/SuperXdBackgroundSyncPlugin';
import { SuperXdDiagnosticsPlugin } from '../plugins/SuperXdDiagnosticsPlugin';
import { LIVE_VIEW_WORK_ID, SuperXdLiveViewPlugin } from '../plugins/SuperXdLiveViewPlugin';
import { SuperXdReminderPlugin } from '../plugins/SuperXdReminderPlugin';
import { SuperXdSecureStoragePlugin } from '../plugins/SuperXdSecureStoragePlugin';
import { SuperXdWidgetPlugin } from '../plugins/SuperXdWidgetPlugin';
import { CourseWidgetStore } from '../widget/CourseWidgetStore';

const TAG = 'SuperXdSyncWork';
const SYNC_PREFS = 'superxd_bg_sync';
const CHANNEL_NAME = 'superxd/background_sync';
const ENTRYPOINT_FUNCTION = 'ohosAutoSyncEntrypoint';
const ENTRYPOINT_LIBRARY = 'package:superxd/app_background_sync.dart';
const FOREGROUND_BUDGET_MS = 2 * 60 * 1000;
const HEADLESS_SAFETY_TIMEOUT_MS = 135 * 1000;
const STOP_GRACE_MS = 3500;

/**
 * HarmonyOS BackgroundTasksKit deferred task extension (`workScheduler`):
 * - When the foreground `FlutterEngine` is already running in this process,
 *   delegates directly to the foreground `AutoSync` owner (`runSync`) so SQLite
 *   and edu sessions stay single-owner, and propagates `onWorkStop` cancellation
 *   (`stopSync`) to interrupt any in-flight forwarded foreground sync.
 * - When the app is closed, boots a headless `FlutterEngine`, registers plugins
 *   including `SuperXdSecureStoragePlugin` and `SuperXdLiveViewPlugin`, executes
 *   `ohosAutoSyncEntrypoint`, handles `onWorkStop` cancellation gracefully,
 *   refreshes pinned FormKit course widgets, reconciles persisted course LiveView
 *   state, and destroys the engine cleanly.
 */
export default class SuperXdSyncWorkAbility extends WorkSchedulerExtensionAbility {
  private headlessEngine: FlutterEngine | null = null;
  private headlessChannel: MethodChannel | null = null;
  private finishHeadless: ((reason: string) => void) | null = null;
  private forwardedToForeground: boolean = false;
  private running: boolean = false;

  onWorkStart(work: workScheduler.WorkInfo): void {
    hilog.info(0x0000, TAG, 'onWorkStart workId=%{public}d', work.workId);
    const appCtx = this.context.getApplicationContext();
    if (work.workId === LIVE_VIEW_WORK_ID) {
      this.refreshWidgets(appCtx);
      this.reconcileLiveView(appCtx);
      return;
    }
    this.recordMetric(appCtx, 'last_work_start_ms', Date.now());
    if (this.running) {
      hilog.info(0x0000, TAG, 'sync already in flight, skipping duplicate workStart');
      return;
    }
    this.running = true;
    this.executeWork(appCtx).finally(() => {
      this.running = false;
      this.recordMetric(appCtx, 'last_work_finish_ms', Date.now());
    });
  }

  onWorkStop(work: workScheduler.WorkInfo): void {
    hilog.info(0x0000, TAG, 'onWorkStop workId=%{public}d', work.workId);
    if (work.workId === LIVE_VIEW_WORK_ID) {
      return;
    }
    if (this.forwardedToForeground) {
      SuperXdBackgroundSyncPlugin.cancelForegroundSync('work_stopped');
    }
    const ch = this.headlessChannel;
    // Capture this run's idempotent cleanup. A delayed reply or grace timer must
    // never dereference a newer run's finishHeadless after this engine exits.
    const finish = this.finishHeadless;
    if (ch === null || finish === null) {
      return;
    }
    try {
      ch.invokeMethod('stop', null, {
        success: (): void => {
          finish('stopped');
        },
        error: (): void => {
          finish('stop_error');
        },
        notImplemented: (): void => {
          finish('stop_not_implemented');
        },
      });
    } catch (_) {
      finish('stop_exception');
    }
    setTimeout(() => {
      finish('stop_grace_timeout');
    }, STOP_GRACE_MS);
  }

  private async executeWork(appCtx: common.Context): Promise<void> {
    try {
      if (SuperXdBackgroundSyncPlugin.hasActiveForegroundEngine()) {
        hilog.info(0x0000, TAG, 'forwarding work to active foreground engine');
        this.forwardedToForeground = true;
        try {
          await SuperXdBackgroundSyncPlugin.runForegroundSync(Date.now() + FOREGROUND_BUDGET_MS);
        } finally {
          this.forwardedToForeground = false;
        }
      } else {
        hilog.info(0x0000, TAG, 'starting headless FlutterEngine for edu auto-sync');
        await this.runHeadlessSync(appCtx);
      }
    } catch (err) {
      hilog.warn(0x0000, TAG, 'executeWork failed code=%{public}d', nativeErrorCode(err));
    } finally {
      this.refreshWidgets(appCtx);
      await this.reconcileLiveView(appCtx);
    }
  }

  private async reconcileLiveView(appCtx: common.Context): Promise<void> {
    try {
      await SuperXdLiveViewPlugin.reconcileWithContext(appCtx);
    } catch (err) {
      hilog.debug(0x0000, TAG, 'liveView background reconcile skipped code=%{public}d', nativeErrorCode(err));
    }
  }

  private runHeadlessSync(appCtx: common.Context): Promise<void> {
    return new Promise<void>((resolve: () => void) => {
      let settled = false;
      let safetyTimer: number | null = null;
      const cleanup = (reason: string): void => {
        if (settled) {
          return;
        }
        settled = true;
        if (safetyTimer !== null) {
          clearTimeout(safetyTimer);
          safetyTimer = null;
        }
        this.finishHeadless = null;
        this.headlessChannel?.setMethodCallHandler(null);
        this.headlessChannel = null;
        const engine = this.headlessEngine;
        this.headlessEngine = null;
        if (engine !== null) {
          try {
            engine.destroy();
          } catch (err) {
            hilog.warn(0x0000, TAG, 'headless engine destroy failed code=%{public}d', nativeErrorCode(err));
          }
        }
        hilog.info(0x0000, TAG, 'headless sync finished reason=%{public}s', reason);
        resolve();
      };

      this.finishHeadless = cleanup;
      safetyTimer = setTimeout(() => cleanup('timeout'), HEADLESS_SAFETY_TIMEOUT_MS);

      try {
        const engine = new FlutterEngine(appCtx, null, null, null);
        this.headlessEngine = engine;
        engine.init(appCtx, null, false);
        GeneratedPluginRegistrant.registerWith(engine);
        const plugins = engine.getPlugins();
        if (plugins !== null) {
          plugins.add(new SuperXdSecureStoragePlugin());
          plugins.add(new SuperXdDiagnosticsPlugin());
          plugins.add(new SuperXdReminderPlugin());
          plugins.add(new SuperXdLiveViewPlugin());
          plugins.add(new SuperXdWidgetPlugin());
        }

        const channel = new MethodChannel(engine.getDartExecutor().getBinaryMessenger(), CHANNEL_NAME);
        this.headlessChannel = channel;
        channel.setMethodCallHandler({
          onMethodCall: (call: MethodCall, result: MethodResult): void => {
            if (call.method === 'complete') {
              result.success(null);
              cleanup('dart_complete');
              return;
            }
            result.notImplemented();
          },
        });

        const bundlePath = engine.getFlutterLoader().findAppBundlePath();
        const callbackInfo = new FlutterCallbackInformation(
          ENTRYPOINT_FUNCTION,
          '',
          ENTRYPOINT_LIBRARY,
        );
        const dartCallback = new DartCallback(appCtx.resourceManager, bundlePath, callbackInfo);
        engine.getDartExecutor().executeDartCallback(dartCallback);
      } catch (err) {
        hilog.warn(0x0000, TAG, 'headless engine launch failed code=%{public}d', nativeErrorCode(err));
        cleanup('launch_failed');
      }
    });
  }

  private refreshWidgets(appCtx: common.Context): void {
    try {
      const formIds = CourseWidgetStore.getFormIds(appCtx);
      if (formIds.length === 0) {
        return;
      }
      for (let i = 0; i < formIds.length; i++) {
        const id = formIds[i];
        const dim = CourseWidgetStore.getFormDimension(appCtx, id);
        const bind = formBindingData.createFormBindingData(CourseWidgetStore.buildBindData(appCtx, dim));
        formProvider.updateForm(id, bind).catch((err: BusinessError) => {
          hilog.debug(0x0000, TAG, 'work widget update code=%{public}d', err.code);
          if (err.code === 16501001) {
            CourseWidgetStore.removeFormId(appCtx, id);
          }
        });
      }
    } catch (err) {
      hilog.warn(0x0000, TAG, 'widget refresh failed code=%{public}d', nativeErrorCode(err));
    }
  }

  private recordMetric(appCtx: common.Context, key: string, value: number): void {
    try {
      const store = preferences.getPreferencesSync(appCtx, { name: SYNC_PREFS });
      store.putSync(key, value);
      store.flushSync();
    } catch (_) {
    }
  }
}
