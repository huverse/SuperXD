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
import { SuperXdMangaStoragePlugin } from '../plugins/SuperXdMangaStoragePlugin';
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
// sqflite_ohos 的 disposeWorker 异步清库，WORKER_DISPOSE_TIMEOUT_MS 到期才强制终止。
// 未得到 Dart 关库确认时，等该定时器之后再放开文件锁。升级插件时复核。
const WORKER_DRAIN_MS = 6500;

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
  private stopHeadless: ((reason: string) => void) | null = null;
  private cancelForegroundSync: (() => void) | null = null;
  private activeWork: workScheduler.WorkInfo | null = null;
  // 周期调度只给 workId，无逐轮序号。额外忽略系统重新投递的同一个旧对象。
  private retired = new WeakSet<workScheduler.WorkInfo>();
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
      if (work !== this.activeWork) this.retired.add(work);
      hilog.info(0x0000, TAG, 'sync already in flight, skipping duplicate workStart');
      return;
    }
    this.running = true;
    this.activeWork = work;
    this.retired.delete(work);
    this.executeWork(appCtx).finally(() => {
      this.retired.add(work);
      this.activeWork = null;
      this.running = false;
      this.recordMetric(appCtx, 'last_work_finish_ms', Date.now());
    });
  }

  onWorkStop(work: workScheduler.WorkInfo): void {
    hilog.info(0x0000, TAG, 'onWorkStop workId=%{public}d', work.workId);
    if (work.workId === LIVE_VIEW_WORK_ID) {
      return;
    }
    if (this.activeWork?.workId !== work.workId || this.retired.has(work)) return;
    this.retired.add(work);
    this.cancelForegroundSync?.();
    this.stopHeadless?.('work_stopped');
  }

  private async executeWork(appCtx: common.Context): Promise<void> {
    try {
      if (SuperXdBackgroundSyncPlugin.hasActiveForegroundEngine()) {
        hilog.info(0x0000, TAG, 'forwarding work to active foreground engine');
        try {
          await SuperXdBackgroundSyncPlugin.runForegroundSync(Date.now() + FOREGROUND_BUDGET_MS,
            (cancel: () => void) => { this.cancelForegroundSync = cancel; });
        } finally {
          this.cancelForegroundSync = null;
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
      let ready = false;
      let pendingStopReason: string | null = null;
      let engine: FlutterEngine | null = null;
      let channel: MethodChannel | null = null;
      let stopTimer: number | null = null;
      let safetyTimer: number | null = null;
      let pollTimer: number | null = null;
      let released: () => void = () => {};
      const finished = new Promise<void>((done: () => void) => { released = done; });
      const claim = (): Promise<void> => {
        stop('foreground');
        return finished;
      };
      const cleanup = (reason: string): void => {
        if (settled) return;
        settled = true;
        if (stopTimer !== null) clearTimeout(stopTimer);
        if (safetyTimer !== null) clearTimeout(safetyTimer);
        if (pollTimer !== null) clearTimeout(pollTimer);
        this.stopHeadless = null;
        try {
          channel?.setMethodCallHandler(null);
        } catch (_) {
        }
        try {
          engine?.destroy();
          if (ready && reason === 'stop_grace_timeout') {
            setTimeout(() => SuperXdBackgroundSyncPlugin.endHeadless(claim), WORKER_DRAIN_MS);
          } else {
            SuperXdBackgroundSyncPlugin.endHeadless(claim);
          }
        } catch (err) {
          // 销毁失败时保留锁，不能让前台带着另一份存活的引擎开库。
          hilog.warn(0x0000, TAG, 'headless engine destroy failed code=%{public}d', nativeErrorCode(err));
        }
        hilog.info(0x0000, TAG, 'headless sync finished reason=%{public}s', reason);
        released();
        resolve();
      };
      const stop = (reason: string): void => {
        if (settled || pendingStopReason !== null) return;
        pendingStopReason = reason;
        stopTimer = setTimeout(() => cleanup('stop_grace_timeout'), STOP_GRACE_MS);
        // ready 前不能投递，Dart 注册好处理器之后由 ready 回包直接否决本轮。
        if (!ready || !channel) return;
        try {
          channel.invokeMethod('stop', reason, {
            success: (ok: Object): void => {
              if (ok === true) cleanup('stopped');
            },
            error: (): void => {},
            notImplemented: (): void => {},
          });
        } catch (_) {
          // 投递失败仍等 complete 或宽限期结束。
        }
      };
      const poll = (): void => {
        if (settled || pendingStopReason !== null) return;
        try {
          if (SuperXdBackgroundSyncPlugin.foregroundRequested(appCtx.filesDir)) {
            stop('foreground');
            return;
          }
          pollTimer = setTimeout(poll, 200);
        } catch (_) {
          stop('lock_error');
        }
      };
      if (!SuperXdBackgroundSyncPlugin.beginHeadless(appCtx.filesDir, claim)) {
        hilog.info(0x0000, TAG, 'headless sync skipped: account store lock busy');
        resolve();
        return;
      }
      this.stopHeadless = stop;
      safetyTimer = setTimeout(() => stop('timeout'), HEADLESS_SAFETY_TIMEOUT_MS);
      pollTimer = setTimeout(poll, 200);

      try {
        engine = new FlutterEngine(appCtx, null, null, null);
        engine.init(appCtx, null, false);
        GeneratedPluginRegistrant.registerWith(engine);
        const plugins = engine.getPlugins();
        if (plugins !== null) {
          plugins.add(new SuperXdSecureStoragePlugin());
          plugins.add(new SuperXdDiagnosticsPlugin());
          plugins.add(new SuperXdReminderPlugin());
          plugins.add(new SuperXdLiveViewPlugin());
          plugins.add(new SuperXdMangaStoragePlugin());
          plugins.add(new SuperXdWidgetPlugin());
        }

        channel = new MethodChannel(engine.getDartExecutor().getBinaryMessenger(), CHANNEL_NAME);
        channel.setMethodCallHandler({
          onMethodCall: (call: MethodCall, result: MethodResult): void => {
            if (call.method === 'ready') {
              const allowed = !settled && pendingStopReason === null;
              if (allowed) ready = true;
              result.success(allowed);
              return;
            }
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
