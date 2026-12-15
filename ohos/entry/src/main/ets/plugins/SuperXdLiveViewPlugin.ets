import { nativeErrorCode } from './NativeError';
import { common, wantAgent, WantAgent } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { workScheduler } from '@kit.BackgroundTasksKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { liveViewManager } from '@kit.LiveViewKit';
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

const TAG = 'SuperXdLiveView';
const CHANNEL_NAME = 'superxd/course_live';
const PREFS_NAME = 'superxd_course_live';
const KEY_PLAN = 'plan_json';
const KEY_ACTIVE_KEY = 'active_key';
const KEY_ACTIVE_PHASE = 'active_phase';
const KEY_SEQUENCE = 'sequence';
const COURSE_LIVE_VIEW_ID = 610001;
export const LIVE_VIEW_WORK_ID = 610101;
const MAX_TIMER_DELAY_MS = 24 * 60 * 60 * 1000;
const TRANSITION_CUSHION_MS = 250;
const MIN_WORK_EARLIEST_MS = 5000;
// [人工决策-2026-12-13 16:09:22] 目前不申请实况窗权益。设备有能力不代表签名获准，
// SDK 的 isLiveViewEnabled 只返回应用开关，不可据此推断已获场景权益。
const COURSE_LIVE_ENTITLED: boolean = false;
const ERR_LIVE_VIEW_DISABLED = 1003500004;
const ERR_LIVE_VIEW_NO_RIGHT = 1003500005;
const ERR_LIVE_VIEW_ALREADY_EXISTS = 1003500006;
const ERR_LIVE_VIEW_NOT_FOUND = 1003500009;
const ERR_LIVE_VIEW_ENDED = 1003500010;

interface LiveCourseItem {
  key: string;
  fireAt: number;
  start: number;
  end: number;
  title: string;
  before: string;
  during: string;
}

interface ReconcileOutcome {
  nextBoundaryMs: number | null;
}

/**
 * HarmonyOS LiveViewKit bridge (`superxd/course_live`):
 * - Uses OS-managed LiveViewKit lifecycle primitives within HarmonyOS's local
 *   (non-Push-Kit) platform boundaries:
 *   1. `LiveViewTimer.countdownPreset` + `PickupLayout` (`${placeholder.timer}`)
 *      and `LiveViewTimer.capsuleCountdownPreset` (`CAPSULE_TYPE_TIMER`) so the
 *      system LiveView service flips pre-class -> static in-class status copy
 *      when the pre-class countdown reaches 0 without leaving stale "距上课 00:00"
 *      text in `primary.content` (LiveViewKit's timer preset is text-only and
 *      cannot chain a second countdown duration while the app is frozen).
 *   2. Exact `PrimaryData.aliveTime` (`ceil((end - now) / 1000)`, clamped to
 *      `[15, 28800]`) so the system LiveView service automatically terminates
 *      the window at class end even when the app is frozen or killed.
 *   3. Dedicated lightweight `WorkScheduler` job (`LIVE_VIEW_WORK_ID`,
 *      independent of edu auto-sync) for best-effort background boundary
 *      reconciliation (`updateLiveView` to switch to in-class countdown /
 *      stop expired views), plus immediate foreground resume reconciliation.
 *      Because HarmonyOS restricts background local `startLiveView` without
 *      cloud Push Kit and `WorkScheduler` is deferred (not exact-second),
 *      `SuperXdReminderPlugin` (`reminderAgentManager`) always remains active
 *      to guarantee OS-daemon delivery of exact pre-class calendar reminders
 *      when the app is closed (matching SuperXD's iOS Live Activity model).
 * - All reconciliations run through a strict FIFO promise queue so concurrent
 *   cold-start, `replace`, foreground resume, and background wakeups can never
 *   interleave or wipe active window state on transient errors.
 */
export class SuperXdLiveViewPlugin implements FlutterPlugin, MethodCallHandler {
  private static activeInstance: SuperXdLiveViewPlugin | null = null;
  private static reconcileTail: Promise<void> = Promise.resolve();

  private channel: MethodChannel | null = null;
  private appContext: common.Context | null = null;
  private nextTickTimer: number | null = null;
  private reconcileInFlight: boolean = false;
  private reconcileQueued: boolean = false;
  private readonly onForegroundCallback = (): void => {
    this.triggerReconcile();
  };
  private readonly onBackgroundCallback = (): void => {
    this.clearScheduledTick();
  };

  /**
   * Reconciles the LiveView directly from persisted `superxd_course_live`
   * using ApplicationContext (safe from `WorkSchedulerExtensionAbility` or
   * cold-start background wakeups when no foreground plugin instance exists).
   */
  static async reconcileWithContext(appCtx: common.Context): Promise<void> {
    if (SuperXdLiveViewPlugin.activeInstance !== null) {
      await SuperXdLiveViewPlugin.activeInstance.reconcileNow();
      return;
    }
    await SuperXdLiveViewPlugin.runSerializedReconcile(appCtx);
  }

  getUniqueClassName(): string {
    return TAG;
  }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.appContext = binding.getApplicationContext();
    this.channel = new MethodChannel(binding.getBinaryMessenger(), CHANNEL_NAME);
    this.channel.setMethodCallHandler(this);
    SuperXdLiveViewPlugin.activeInstance = this;
    SuperXdHostState.getInstance().addForegroundListener(this.onForegroundCallback);
    SuperXdHostState.getInstance().addBackgroundListener(this.onBackgroundCallback);
    if (SuperXdLiveViewPlugin.loadPersistedItems(this.appContext).length > 0) {
      this.triggerReconcile();
    }
  }

  onDetachedFromEngine(_binding: FlutterPluginBinding): void {
    SuperXdHostState.getInstance().removeForegroundListener(this.onForegroundCallback);
    SuperXdHostState.getInstance().removeBackgroundListener(this.onBackgroundCallback);
    this.clearScheduledTick();
    if (SuperXdLiveViewPlugin.activeInstance === this) {
      SuperXdLiveViewPlugin.activeInstance = null;
    }
    this.channel?.setMethodCallHandler(null);
    this.channel = null;
    this.appContext = null;
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    switch (call.method) {
      case 'capability':
        this.checkCapability(result);
        break;
      case 'openSettings':
        this.openSettings(result);
        break;
      case 'replace':
        this.replaceLiveView(call, result);
        break;
      default:
        result.notImplemented();
        break;
    }
  }

  private async checkCapability(result: MethodResult): Promise<void> {
    const cap = new Map<string, Object>();
    const supported = canIUse('SystemCapability.LiveView.LiveViewService');
    cap.set('supported', supported);
    cap.set('entitled', COURSE_LIVE_ENTITLED);
    cap.set('live', supported && COURSE_LIVE_ENTITLED);
    if (!supported || !COURSE_LIVE_ENTITLED) {
      cap.set('allowed', false);
      result.success(cap);
      return;
    }
    try {
      const enabled = await liveViewManager.isLiveViewEnabled();
      cap.set('allowed', enabled);
      result.success(cap);
    } catch (err) {
      const e = err as BusinessError;
      hilog.info(0x0000, TAG, 'isLiveViewEnabled unavailable code=%{public}d', e.code ?? -1);
      cap.set('live', false);
      cap.set('unavailable', true);
      cap.set('allowed', false);
      result.success(cap);
    }
  }

  private openSettings(result: MethodResult): void {
    const context = SuperXdHostState.getInstance().getAbilityContext();
    if (context === null) {
      result.success(null);
      return;
    }
    context.startAbility({
      bundleName: 'com.huawei.hmos.settings',
      abilityName: 'com.huawei.hmos.settings.MainAbility',
      uri: 'application_info_entry',
      parameters: {
        pushParams: context.applicationInfo?.name || 'com.superxd.superxd',
      },
    }).then(() => {
      result.success(null);
    }).catch((err: BusinessError) => {
      hilog.warn(0x0000, TAG, 'openSettings failed code=%{public}d', err.code);
      result.success(null);
    });
  }

  private async replaceLiveView(call: MethodCall, result: MethodResult): Promise<void> {
    const raw = (call.argument('items') as string | null) ?? '[]';
    const ctx = this.appContext;
    if (ctx !== null) {
      SuperXdLiveViewPlugin.persistPlan(ctx, raw);
      await this.reconcileNow();
    }
    result.success(null);
  }

  private triggerReconcile(): void {
    if (this.reconcileInFlight) {
      this.reconcileQueued = true;
      return;
    }
    this.reconcileNow().catch((err: Error) => {
      hilog.debug(0x0000, TAG, 'reconcileNow skipped code=%{public}d', nativeErrorCode(err));
    });
  }

  private async reconcileNow(): Promise<void> {
    const ctx = this.appContext;
    if (ctx === null) {
      return;
    }
    this.reconcileInFlight = true;
    try {
      this.clearScheduledTick();
      const outcome = await SuperXdLiveViewPlugin.runSerializedReconcile(ctx);
      if (outcome.nextBoundaryMs !== null && SuperXdHostState.getInstance().isForeground()) {
        this.scheduleNextBoundary(outcome.nextBoundaryMs);
      }
    } finally {
      this.reconcileInFlight = false;
      if (this.reconcileQueued) {
        this.reconcileQueued = false;
        this.triggerReconcile();
      }
    }
  }

  /**
   * Strict FIFO promise-chain mutex: guarantees at most ONE `performReconcile`
   * runs at a time even when N callers await concurrently.
   */
  private static runSerializedReconcile(ctx: common.Context): Promise<ReconcileOutcome> {
    const prev = SuperXdLiveViewPlugin.reconcileTail;
    let release!: () => void;
    const gate = new Promise<void>((resolve: () => void) => {
      release = resolve;
    });
    SuperXdLiveViewPlugin.reconcileTail = prev.then(() => gate, () => gate);
    return prev.catch(() => {}).then(async (): Promise<ReconcileOutcome> => {
      try {
        return await SuperXdLiveViewPlugin.performReconcile(ctx);
      } finally {
        release();
      }
    });
  }

  private static syncBackgroundWakeup(ctx: common.Context, nextBoundaryMs: number | null): void {
    const baseInfo: workScheduler.WorkInfo = {
      workId: LIVE_VIEW_WORK_ID,
      bundleName: ctx.applicationInfo?.name || 'com.superxd.superxd',
      abilityName: 'SuperXdSyncWorkAbility',
      networkType: workScheduler.NetworkType.NETWORK_TYPE_ANY,
      isRepeat: false,
      isPersisted: true,
    };
    try {
      workScheduler.stopWork(baseInfo, true);
    } catch (_) {
    }
    if (nextBoundaryMs === null) {
      return;
    }
    const delayMs = Math.max(MIN_WORK_EARLIEST_MS, nextBoundaryMs - Date.now() + TRANSITION_CUSHION_MS);
    const workInfo: workScheduler.WorkInfo = {
      workId: LIVE_VIEW_WORK_ID,
      bundleName: baseInfo.bundleName,
      abilityName: 'SuperXdSyncWorkAbility',
      networkType: workScheduler.NetworkType.NETWORK_TYPE_ANY,
      earliestStartTime: delayMs,
      isRepeat: false,
      isPersisted: true,
    };
    try {
      workScheduler.startWork(workInfo);
    } catch (err) {
      const e = err as BusinessError;
      hilog.debug(0x0000, TAG, 'liveView wakeup schedule skipped code=%{public}d', e.code ?? -1);
    }
  }

  private static stripDuringPrefix(during: string): string {
    const trimmed = during.trim();
    if (trimmed.startsWith('上课中 · ')) {
      return trimmed.substring('上课中 · '.length).trim();
    }
    if (trimmed.startsWith('上课中·')) {
      return trimmed.substring('上课中·'.length).trim();
    }
    return trimmed;
  }

  private static buildLiveViewPayload(
    current: LiveCourseItem,
    inClass: boolean,
    now: number,
    remainingMs: number,
    sequence: number,
    clickAction: WantAgent | null,
  ): liveViewManager.LiveView {
    const duringCopy = current.during.length > 0 ? current.during : '正在上课';
    const duringDetail = SuperXdLiveViewPlugin.stripDuringPrefix(duringCopy);
    const presetInClassDetail = duringDetail.length > 0 ? duringDetail : '正在上课';
    const preClassSummary = current.before.length > 0 ? current.before : '即将上课';
    // Keep `primary.content` free of `${placeholder.timer}` and "距上课" text because
    // `countdownPreset` only updates `PickupLayout` and `TimerCapsule`, not `primary.content`.
    const primaryLine = inClass ? duringCopy : preClassSummary;
    const capsuleLabel = inClass ? '上课中' : '即将上课';
    // Exact class-end lifetime (no artificial +60s tail) so the OS LiveView daemon
    // terminates the LiveView right at class end even if the app is background-frozen.
    const aliveSeconds = Math.max(15, Math.min(28800, Math.ceil((current.end - now) / 1000)));

    const timerSpec: liveViewManager.LiveViewTimer = {
      time: remainingMs,
      isCountdown: true,
      isPaused: false,
      // OS-managed countdown presets atomically flip `PickupLayout` and `TimerCapsule`
      // when the countdown hits 0 in background/frozen states.
      countdownPreset: {
        presetTitle: inClass ? '课程已结束' : '上课中',
        presetContent: inClass ? '下课啦' : presetInClassDetail,
      },
      capsuleCountdownPreset: {
        presetTitle: inClass ? '已下课' : '上课中',
        presetContent: inClass ? '下课啦' : presetInClassDetail,
      },
    };
    const pickupLayout: liveViewManager.PickupLayout = {
      layoutType: liveViewManager.LayoutType.LAYOUT_TYPE_PICKUP,
      title: inClass ? '距下课' : '距上课',
      content: '${placeholder.timer}',
    };
    const timerCapsule: liveViewManager.TimerCapsule = {
      type: liveViewManager.CapsuleType.CAPSULE_TYPE_TIMER,
      status: 1,
      content: capsuleLabel,
      time: remainingMs,
      isCountdown: true,
      isPaused: false,
      backgroundColor: '#FF2D6A4F',
    };

    return {
      id: COURSE_LIVE_VIEW_ID,
      event: 'TIMER',
      sequence: sequence,
      isMute: true,
      timer: timerSpec,
      liveViewData: {
        primary: {
          title: current.title,
          content: [{ text: primaryLine }],
          keepTime: 0,
          aliveTime: aliveSeconds,
          clickAction: clickAction ?? undefined,
          layoutData: pickupLayout,
        },
        capsule: timerCapsule,
      },
    };
  }

  private static async performReconcile(ctx: common.Context): Promise<ReconcileOutcome> {
    if (!COURSE_LIVE_ENTITLED || !canIUse('SystemCapability.LiveView.LiveViewService')) {
      SuperXdLiveViewPlugin.syncBackgroundWakeup(ctx, null);
      return { nextBoundaryMs: null };
    }
    let enabled = false;
    try {
      enabled = await liveViewManager.isLiveViewEnabled();
    } catch (_) {
      enabled = false;
    }
    const store = SuperXdLiveViewPlugin.openStore(ctx);
    if (!enabled) {
      SuperXdLiveViewPlugin.saveActiveState(store, null, '');
      SuperXdLiveViewPlugin.syncBackgroundWakeup(ctx, null);
      return { nextBoundaryMs: null };
    }

    const now = Date.now();
    const allItems = SuperXdLiveViewPlugin.loadPersistedItems(ctx);
    const remaining: Array<LiveCourseItem> = [];
    for (let i = 0; i < allItems.length; i++) {
      if (allItems[i].end > now) {
        remaining.push(allItems[i]);
      }
    }

    let current: LiveCourseItem | null = null;
    let nextUpcoming: LiveCourseItem | null = null;
    for (let i = 0; i < remaining.length; i++) {
      const item = remaining[i];
      if (item.fireAt <= now && now < item.end) {
        current = item;
        break;
      }
      if (item.fireAt > now && (nextUpcoming === null || item.fireAt < nextUpcoming.fireAt)) {
        nextUpcoming = item;
      }
    }

    const activeKey = SuperXdLiveViewPlugin.loadActiveKey(store);
    if (current === null) {
      if (activeKey !== null) {
        await SuperXdLiveViewPlugin.stopActive(store);
      }
      const nextBoundary = nextUpcoming !== null ? nextUpcoming.fireAt : null;
      SuperXdLiveViewPlugin.syncBackgroundWakeup(ctx, nextBoundary);
      return { nextBoundaryMs: nextBoundary };
    }

    const inClass = now >= current.start;
    const phase = inClass ? 'during' : 'before';
    const boundaryMs = inClass ? current.end : current.start;
    const remainingMs = Math.max(1000, boundaryMs - now);
    const clickAction = await SuperXdLiveViewPlugin.buildClickAction(ctx);
    const liveView = SuperXdLiveViewPlugin.buildLiveViewPayload(
      current,
      inClass,
      now,
      remainingMs,
      SuperXdLiveViewPlugin.nextSequence(store),
      clickAction,
    );

    try {
      if (activeKey === current.key) {
        try {
          await liveViewManager.updateLiveView(liveView);
        } catch (updateErr) {
          const ue = updateErr as BusinessError;
          if (ue.code === ERR_LIVE_VIEW_NOT_FOUND || ue.code === ERR_LIVE_VIEW_ENDED) {
            const retryStart = SuperXdLiveViewPlugin.buildLiveViewPayload(
              current,
              inClass,
              now,
              remainingMs,
              SuperXdLiveViewPlugin.nextSequence(store),
              clickAction,
            );
            await liveViewManager.startLiveView(retryStart);
          } else {
            throw updateErr as Error;
          }
        }
      } else {
        if (activeKey !== null) {
          await SuperXdLiveViewPlugin.stopActive(store);
        }
        try {
          await liveViewManager.startLiveView(liveView);
        } catch (startErr) {
          const se = startErr as BusinessError;
          if (se.code === ERR_LIVE_VIEW_ALREADY_EXISTS) {
            const retryUpdate = SuperXdLiveViewPlugin.buildLiveViewPayload(
              current,
              inClass,
              now,
              remainingMs,
              SuperXdLiveViewPlugin.nextSequence(store),
              clickAction,
            );
            await liveViewManager.updateLiveView(retryUpdate);
          } else {
            throw startErr as Error;
          }
        }
      }
      SuperXdLiveViewPlugin.saveActiveState(store, current.key, phase);
      SuperXdLiveViewPlugin.syncBackgroundWakeup(ctx, boundaryMs);
      return { nextBoundaryMs: boundaryMs };
    } catch (err) {
      const e = err as BusinessError;
      const code = e.code ?? -1;
      // 1003500005 = LiveView right not enabled in AGC profile; degrade silently.
      hilog.info(0x0000, TAG, 'liveView sync skipped code=%{public}d', code);
      if (
        code === ERR_LIVE_VIEW_DISABLED ||
        code === ERR_LIVE_VIEW_NO_RIGHT ||
        code === ERR_LIVE_VIEW_NOT_FOUND ||
        code === ERR_LIVE_VIEW_ENDED
      ) {
        SuperXdLiveViewPlugin.saveActiveState(store, null, '');
        if (code === ERR_LIVE_VIEW_DISABLED || code === ERR_LIVE_VIEW_NO_RIGHT) {
          SuperXdLiveViewPlugin.syncBackgroundWakeup(ctx, null);
          return { nextBoundaryMs: null };
        }
      }
      // Preserve existing activeKey on transient failures (e.g. rate limit / IPC)
      // and keep next boundary armed for retry.
      SuperXdLiveViewPlugin.syncBackgroundWakeup(ctx, boundaryMs);
      return { nextBoundaryMs: boundaryMs };
    }
  }

  private scheduleNextBoundary(targetMs: number): void {
    this.clearScheduledTick();
    const rawDelay = targetMs - Date.now() + TRANSITION_CUSHION_MS;
    const delay = Math.max(500, Math.min(rawDelay, MAX_TIMER_DELAY_MS));
    this.nextTickTimer = setTimeout(() => {
      this.nextTickTimer = null;
      this.triggerReconcile();
    }, delay);
  }

  private clearScheduledTick(): void {
    if (this.nextTickTimer !== null) {
      clearTimeout(this.nextTickTimer);
      this.nextTickTimer = null;
    }
  }

  private static async stopActive(store: preferences.Preferences | null): Promise<void> {
    const sequence = SuperXdLiveViewPlugin.nextSequence(store);
    const stopView: liveViewManager.LiveView = {
      id: COURSE_LIVE_VIEW_ID,
      event: 'TIMER',
      sequence: sequence,
      liveViewData: {
        primary: {
          title: '课程已结束',
          content: [{ text: '下课啦' }],
          keepTime: 0,
        },
        capsule: {
          type: liveViewManager.CapsuleType.CAPSULE_TYPE_TEXT,
          status: -1,
          title: '课程已结束',
        },
      },
    };
    try {
      await liveViewManager.stopLiveView(stopView);
    } catch (_) {
    } finally {
      SuperXdLiveViewPlugin.saveActiveState(store, null, '');
    }
  }

  private static async buildClickAction(ctx: common.Context): Promise<WantAgent | null> {
    try {
      return await wantAgent.getWantAgent({
        wants: [
          {
            bundleName: ctx.applicationInfo?.name || 'com.superxd.superxd',
            abilityName: 'EntryAbility',
            parameters: {
              route: '/today',
            },
          },
        ],
        actionType: wantAgent.OperationType.START_ABILITY,
        requestCode: COURSE_LIVE_VIEW_ID,
        actionFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG],
      });
    } catch (_) {
      return null;
    }
  }

  private static openStore(ctx: common.Context): preferences.Preferences | null {
    try {
      return preferences.getPreferencesSync(ctx, { name: PREFS_NAME });
    } catch (err) {
      hilog.warn(0x0000, TAG, 'preferences init failed code=%{public}d', nativeErrorCode(err));
      return null;
    }
  }

  private static loadPersistedItems(ctx: common.Context): Array<LiveCourseItem> {
    const store = SuperXdLiveViewPlugin.openStore(ctx);
    if (store === null) {
      return [];
    }
    const saved = store.getSync(KEY_PLAN, '[]') as string;
    return SuperXdLiveViewPlugin.parseItems(saved);
  }

  private static loadActiveKey(store: preferences.Preferences | null): string | null {
    if (store === null) {
      return null;
    }
    const val = store.getSync(KEY_ACTIVE_KEY, '');
    return typeof val === 'string' && val.length > 0 ? val : null;
  }

  private static saveActiveState(store: preferences.Preferences | null, key: string | null, phase: string): void {
    if (store === null) {
      return;
    }
    try {
      store.putSync(KEY_ACTIVE_KEY, key ?? '');
      store.putSync(KEY_ACTIVE_PHASE, phase);
      store.flush();
    } catch (_) {
    }
  }

  private static nextSequence(store: preferences.Preferences | null): number {
    if (store === null) {
      return Math.floor(Date.now() / 1000);
    }
    try {
      const current = store.getSync(KEY_SEQUENCE, 1);
      const next = (typeof current === 'number' && current >= 1 ? current : 1) + 1;
      store.putSync(KEY_SEQUENCE, next);
      store.flush();
      return next;
    } catch (_) {
      return Math.floor(Date.now() / 1000);
    }
  }

  private static persistPlan(ctx: common.Context, raw: string): void {
    const store = SuperXdLiveViewPlugin.openStore(ctx);
    if (store === null) {
      return;
    }
    try {
      store.putSync(KEY_PLAN, raw);
      store.flush();
    } catch (_) {
    }
  }

  private static parseItems(raw: string): Array<LiveCourseItem> {
    const out: Array<LiveCourseItem> = [];
    try {
      const parsed = JSON.parse(raw) as Array<Record<string, Object>>;
      if (!Array.isArray(parsed)) {
        return out;
      }
      for (let i = 0; i < parsed.length; i++) {
        const entry = parsed[i];
        const key = typeof entry['key'] === 'string' ? entry['key'] as string : '';
        const title = typeof entry['title'] === 'string' ? entry['title'] as string : '';
        const fireAt = typeof entry['fireAt'] === 'number' ? entry['fireAt'] as number : 0;
        const start = typeof entry['start'] === 'number' ? entry['start'] as number : 0;
        const end = typeof entry['end'] === 'number' ? entry['end'] as number : 0;
        const before = typeof entry['before'] === 'string' ? entry['before'] as string : '';
        const during = typeof entry['during'] === 'string' ? entry['during'] as string : '';
        if (key.length > 0 && title.length > 0 && end > start) {
          out.push({ key, fireAt, start, end, title, before, during });
        }
      }
      out.sort((a: LiveCourseItem, b: LiveCourseItem) => a.fireAt - b.fireAt);
    } catch (_) {
    }
    return out;
  }
}
