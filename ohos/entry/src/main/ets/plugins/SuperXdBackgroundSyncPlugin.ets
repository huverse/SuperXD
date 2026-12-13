import { nativeErrorCode } from './NativeError';
import { workScheduler } from '@kit.BackgroundTasksKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  FlutterPlugin,
  FlutterPluginBinding,
  MethodCall,
  MethodCallHandler,
  MethodChannel,
  MethodResult,
} from '@ohos/flutter_ohos';

const TAG = 'SuperXdBgSync';
const CHANNEL_NAME = 'superxd/background_sync';
const AUTO_SYNC_WORK_ID = 610100;
const MIN_REPEAT_CYCLE_MINUTES = 20;

/**
 * HarmonyOS BackgroundTasksKit WorkScheduler bridge (`superxd/background_sync`):
 * - Schedules and cancels persistent deferred tasks backed by `SuperXdSyncWorkAbility`.
 * - Tracks the active foreground `FlutterEngine` channel so when `WorkScheduler`
 *   fires while the app process is already alive, sync runs on the single
 *   foreground `AutoSync` owner without opening a competing SQLite connection.
 * - Propagates `WorkSchedulerExtensionAbility.onWorkStop` cancellation (`stopSync`)
 *   to any in-flight forwarded foreground sync so the foreground isolate stops at
 *   the next checkpoint and interrupts in-flight edu HTTP/QuickJS requests.
 */
export class SuperXdBackgroundSyncPlugin implements FlutterPlugin, MethodCallHandler {
  private static activeForegroundChannel: MethodChannel | null = null;
  private static nextRunSeq: number = 1;
  private static activeRunId: number = 0;
  private static finishActiveRun: ((ok: boolean) => void) | null = null;
  private channel: MethodChannel | null = null;

  static hasActiveForegroundEngine(): boolean {
    return SuperXdBackgroundSyncPlugin.activeForegroundChannel !== null;
  }

  static runForegroundSync(deadlineMs: number): Promise<boolean> {
    const ch = SuperXdBackgroundSyncPlugin.activeForegroundChannel;
    if (ch === null) {
      return Promise.resolve(false);
    }
    const runId = SuperXdBackgroundSyncPlugin.nextRunSeq++;
    const timeoutMs = Math.max(5000, deadlineMs - Date.now() + 5000);
    return new Promise<boolean>((resolve: (value: boolean) => void) => {
      let settled = false;
      const done = (ok: boolean): void => {
        if (settled) {
          return;
        }
        settled = true;
        clearTimeout(timer);
        if (SuperXdBackgroundSyncPlugin.activeRunId === runId) {
          SuperXdBackgroundSyncPlugin.activeRunId = 0;
          SuperXdBackgroundSyncPlugin.finishActiveRun = null;
        }
        resolve(ok);
      };
      SuperXdBackgroundSyncPlugin.activeRunId = runId;
      SuperXdBackgroundSyncPlugin.finishActiveRun = done;

      const timer = setTimeout(() => {
        hilog.warn(0x0000, TAG, 'foreground sync handoff timed out runId=%{public}d', runId);
        SuperXdBackgroundSyncPlugin.cancelForegroundSync('timeout');
        done(false);
      }, timeoutMs);

      const args = new Map<string, Object>();
      args.set('deadlineMs', deadlineMs);
      args.set('runId', runId);
      const callback: MethodResult = {
        success: (res: Object): void => {
          hilog.info(0x0000, TAG, 'foreground sync handoff completed runId=%{public}d ok=%{public}s', runId, String(res === true));
          done(res === true);
        },
        error: (code: string, message: string, _details: Object): void => {
          hilog.warn(0x0000, TAG, 'foreground sync handoff error runId=%{public}d', runId);
          done(false);
        },
        notImplemented: (): void => {
          hilog.warn(0x0000, TAG, 'foreground sync handoff not implemented runId=%{public}d', runId);
          done(false);
        },
      };
      try {
        ch.invokeMethod('runSync', args, callback);
      } catch (err) {
        hilog.warn(0x0000, TAG, 'foreground sync invoke threw code=%{public}d', nativeErrorCode(err));
        done(false);
      }
    });
  }

  static cancelForegroundSync(reason: string): void {
    const ch = SuperXdBackgroundSyncPlugin.activeForegroundChannel;
    const runId = SuperXdBackgroundSyncPlugin.activeRunId;
    if (ch === null || runId === 0) {
      return;
    }
    hilog.info(0x0000, TAG, 'cancelling forwarded foreground sync runId=%{public}d reason=%{public}s', runId, reason);
    const args = new Map<string, Object>();
    args.set('runId', runId);
    args.set('reason', reason);
    try {
      ch.invokeMethod('stopSync', args, {
        success: (): void => {
          hilog.info(0x0000, TAG, 'forwarded foreground sync acknowledged stop runId=%{public}d', runId);
        },
        error: (code: string, message: string, _details: Object): void => {
          hilog.warn(0x0000, TAG, 'stopSync error runId=%{public}d', runId);
        },
        notImplemented: (): void => {
          hilog.debug(0x0000, TAG, 'stopSync not implemented runId=%{public}d', runId);
        },
      });
    } catch (err) {
      hilog.warn(0x0000, TAG, 'stopSync invoke threw code=%{public}d', nativeErrorCode(err));
    }
  }

  getUniqueClassName(): string {
    return TAG;
  }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.channel = new MethodChannel(binding.getBinaryMessenger(), CHANNEL_NAME);
    this.channel.setMethodCallHandler(this);
    SuperXdBackgroundSyncPlugin.activeForegroundChannel = this.channel;
  }

  onDetachedFromEngine(_binding: FlutterPluginBinding): void {
    if (SuperXdBackgroundSyncPlugin.activeForegroundChannel === this.channel) {
      SuperXdBackgroundSyncPlugin.finishActiveRun?.(false);
      SuperXdBackgroundSyncPlugin.activeForegroundChannel = null;
    }
    this.channel?.setMethodCallHandler(null);
    this.channel = null;
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    switch (call.method) {
      case 'schedule': {
        const rawInterval = call.argument('intervalMinutes') as number | null;
        const intervalMin = Math.max(MIN_REPEAT_CYCLE_MINUTES, rawInterval ?? 120);
        this.changeWork(this.buildWorkInfo(intervalMin), result);
        break;
      }
      case 'cancel':
        this.changeWork(null, result);
        break;
      case 'status':
        this.queryStatus(result);
        break;
      default:
        result.notImplemented();
        break;
    }
  }

  private buildWorkInfo(repeatMinutes: number): workScheduler.WorkInfo {
    return {
      workId: AUTO_SYNC_WORK_ID,
      bundleName: 'com.superxd.superxd',
      abilityName: 'SuperXdSyncWorkAbility',
      networkType: workScheduler.NetworkType.NETWORK_TYPE_ANY,
      isRepeat: true,
      repeatCycleTime: repeatMinutes * 60 * 1000,
      isPersisted: true,
    };
  }

  // 前后台切换与账号变更可能连续到达，按提交顺序处理，不能每次都重置系统周期。
  private pending: Promise<void> = Promise.resolve();

  private changeWork(next: workScheduler.WorkInfo | null, result: MethodResult): void {
    this.pending = this.pending.then(async () => {
      const works = await workScheduler.obtainAllWorks();
      const existing = works.find((work: workScheduler.WorkInfo) => work.workId === AUTO_SYNC_WORK_ID);
      if (existing && next && existing.repeatCycleTime === next.repeatCycleTime &&
        existing.abilityName === next.abilityName && existing.isRepeat && existing.isPersisted &&
        existing.networkType === next.networkType) {
        result.success(null);
        return;
      }
      if (existing) workScheduler.stopWork(existing, true);
      if (next) workScheduler.startWork(next);
      result.success(null);
    }).catch((error: BusinessError) => {
      hilog.warn(0x0000, TAG, 'schedule change failed code=%{public}d', nativeErrorCode(error));
      result.error('SCHEDULE_FAILED', '系统未能更新后台任务', null);
    });
  }

  private queryStatus(result: MethodResult): void {
    workScheduler.getWorkStatus(AUTO_SYNC_WORK_ID).then((info: workScheduler.WorkInfo) => {
      const out = new Map<string, Object>();
      out.set('scheduled', true);
      out.set('workId', info.workId);
      out.set('repeatCycleTime', info.repeatCycleTime ?? 0);
      result.success(out);
    }).catch(() => {
      const out = new Map<string, Object>();
      out.set('scheduled', false);
      result.success(out);
    });
  }
}
