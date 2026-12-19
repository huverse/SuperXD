import { fileIo } from '@kit.CoreFileKit';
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
  private binding: FlutterPluginBinding | null = null;

  // 同一进程直接通知后台。扩展独立运行时，两个固定的空文件分别保护开库和传递前台意图。
  // 文件不删除，锁随句柄关闭或进程退出释放。只在后台有任务期间探测前台意图。
  private static owner: fileIo.File | null = null;
  private static stopHeadless: (() => Promise<void>) | null = null;
  private filesDir: string = '';

  private static tryLock(path: string): fileIo.File | null {
    const file = fileIo.openSync(path, fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE);
    try {
      file.tryLock(true);
      return file;
    } catch (err) {
      fileIo.closeSync(file);
      // HarmonyOS CoreFileKit 对非阻塞 flock 冲突实机返回 13900010(EAGAIN)，文档另列 13900034(EWOULDBLOCK)。
      const code = nativeErrorCode(err);
      if (code !== 13900010 && code !== 13900034) throw err as Error;
      return null;
    }
  }

  private static releaseOwner(): void {
    const file = SuperXdBackgroundSyncPlugin.owner;
    if (file !== null) {
      fileIo.closeSync(file);
      SuperXdBackgroundSyncPlugin.owner = null;
    }
  }

  static foregroundRequested(dir: string): boolean {
    const probe = SuperXdBackgroundSyncPlugin.tryLock(dir + '/auto_sync_foreground.lock');
    if (!probe) return true;
    fileIo.closeSync(probe);
    return false;
  }

  static beginHeadless(dir: string, stop: () => Promise<void>): boolean {
    if (SuperXdBackgroundSyncPlugin.owner || SuperXdBackgroundSyncPlugin.hasActiveForegroundEngine() ||
      SuperXdBackgroundSyncPlugin.foregroundRequested(dir)) return false;
    const file = SuperXdBackgroundSyncPlugin.tryLock(dir + '/auto_sync_owner.lock');
    if (!file) return false;
    SuperXdBackgroundSyncPlugin.owner = file;
    SuperXdBackgroundSyncPlugin.stopHeadless = stop;
    return true;
  }

  static endHeadless(stop: () => Promise<void>): void {
    if (SuperXdBackgroundSyncPlugin.stopHeadless !== stop) return;
    SuperXdBackgroundSyncPlugin.releaseOwner();
    SuperXdBackgroundSyncPlugin.stopHeadless = null;
  }

  private async claimHeadless(): Promise<boolean> {
    const ch = this.channel;
    if (!ch || ch !== SuperXdBackgroundSyncPlugin.activeForegroundChannel) return false;
    const stop = SuperXdBackgroundSyncPlugin.stopHeadless;
    if (stop) await stop();
    if (ch !== SuperXdBackgroundSyncPlugin.activeForegroundChannel || SuperXdBackgroundSyncPlugin.stopHeadless) return false;
    if (SuperXdBackgroundSyncPlugin.owner) return true;
    const signal = SuperXdBackgroundSyncPlugin.tryLock(this.filesDir + '/auto_sync_foreground.lock');
    if (!signal) return false;
    try {
      // 预留跨进程探测和释放时间，短于 Dart 端的交接时限。
      for (let attempt = 0; attempt <= 84; attempt++) {
        if (ch !== SuperXdBackgroundSyncPlugin.activeForegroundChannel) return false;
        const file = SuperXdBackgroundSyncPlugin.tryLock(this.filesDir + '/auto_sync_owner.lock');
        if (file) {
          SuperXdBackgroundSyncPlugin.owner = file;
          return true;
        }
        await new Promise<void>((resolve: () => void) => setTimeout(resolve, 50));
      }
      return false;
    } finally {
      fileIo.closeSync(signal);
    }
  }

  static hasActiveForegroundEngine(): boolean {
    return SuperXdBackgroundSyncPlugin.activeForegroundChannel !== null;
  }

  static runForegroundSync(deadlineMs: number, bindCancel?: (cancel: () => void) => void): Promise<boolean> {
    const ch = SuperXdBackgroundSyncPlugin.activeForegroundChannel;
    if (ch === null || SuperXdBackgroundSyncPlugin.activeRunId !== 0) {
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
        SuperXdBackgroundSyncPlugin.cancelForegroundSync('timeout', runId, ch);
        done(false);
      }, timeoutMs);

      bindCancel?.(() => SuperXdBackgroundSyncPlugin.cancelForegroundSync('work_stopped', runId, ch));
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

  private static cancelForegroundSync(reason: string, runId: number, ch: MethodChannel): void {
    if (ch !== SuperXdBackgroundSyncPlugin.activeForegroundChannel || runId !== SuperXdBackgroundSyncPlugin.activeRunId) {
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
    const previous = SuperXdBackgroundSyncPlugin.activeForegroundChannel;
    if (previous && SuperXdBackgroundSyncPlugin.activeRunId !== 0) {
      SuperXdBackgroundSyncPlugin.cancelForegroundSync('replaced', SuperXdBackgroundSyncPlugin.activeRunId, previous);
      SuperXdBackgroundSyncPlugin.finishActiveRun?.(false);
    }
    this.channel?.setMethodCallHandler(null);
    this.binding = binding;
    this.filesDir = binding.getApplicationContext().getApplicationContext().filesDir;
    this.channel = new MethodChannel(binding.getBinaryMessenger(), CHANNEL_NAME);
    this.channel.setMethodCallHandler(this);
    SuperXdBackgroundSyncPlugin.activeForegroundChannel = this.channel;
  }

  onDetachedFromEngine(binding: FlutterPluginBinding): void {
    if (binding !== this.binding) return;
    this.binding = null;
    if (this.channel && SuperXdBackgroundSyncPlugin.activeForegroundChannel === this.channel) {
      SuperXdBackgroundSyncPlugin.finishActiveRun?.(false);
      SuperXdBackgroundSyncPlugin.activeForegroundChannel = null;
      if (!SuperXdBackgroundSyncPlugin.stopHeadless) SuperXdBackgroundSyncPlugin.releaseOwner();
    }
    this.channel?.setMethodCallHandler(null);
    this.channel = null;
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    switch (call.method) {
      case 'claimHeadless':
        this.claimHeadless().then((ok: boolean) => result.success(ok)).catch((err: BusinessError) => {
          hilog.warn(0x0000, TAG, 'claim failed code=%{public}d', nativeErrorCode(err));
          result.success(false);
        });
        break;
      case 'schedule': {
        const rawInterval = call.argument('intervalMinutes') as number | null;
        const intervalMin = Math.max(MIN_REPEAT_CYCLE_MINUTES, rawInterval ?? 120);
        const requiresNetwork = call.argument('requiresNetwork') as boolean | null;
        this.changeWork(this.buildWorkInfo(intervalMin, requiresNetwork !== false), result);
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

  private buildWorkInfo(repeatMinutes: number, requiresNetwork: boolean): workScheduler.WorkInfo {
    const work: workScheduler.WorkInfo = {
      workId: AUTO_SYNC_WORK_ID,
      bundleName: this.binding?.getApplicationContext().applicationInfo?.name || 'com.superxd.superxd',
      abilityName: 'SuperXdSyncWorkAbility',
      isRepeat: true,
      repeatCycleTime: repeatMinutes * 60 * 1000,
      isPersisted: true,
    };
    // 系统至少需要一项触发条件。允许离线备份时要求存储空间正常。
    if (requiresNetwork) {
      work.networkType = workScheduler.NetworkType.NETWORK_TYPE_ANY;
    } else {
      work.storageRequest = workScheduler.StorageRequest.STORAGE_LEVEL_OKAY;
    }
    return work;
  }

  // 前后台切换与账号变更可能连续到达，按提交顺序处理，不能每次都重置系统周期。
  private pending: Promise<void> = Promise.resolve();

  private changeWork(next: workScheduler.WorkInfo | null, result: MethodResult): void {
    this.pending = this.pending.then(async () => {
      const works = await workScheduler.obtainAllWorks();
      const existing = works.find((work: workScheduler.WorkInfo) => work.workId === AUTO_SYNC_WORK_ID);
      if (existing && next && existing.repeatCycleTime === next.repeatCycleTime &&
        existing.abilityName === next.abilityName && existing.isRepeat && existing.isPersisted &&
        existing.networkType === next.networkType && existing.storageRequest === next.storageRequest) {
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
