import { common, wantAgent, WantAgent } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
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
const MAX_TIMER_DELAY_MS = 24 * 60 * 60 * 1000;
const TRANSITION_CUSHION_MS = 250;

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
 * - Uses OS-managed LiveViewKit lifecycle primitives so transitions survive
 *   background freeze or process exit once a course enters its LiveView window:
 *   1. `LiveViewTimer.countdownPreset` + `PickupLayout` (`${placeholder.timer}`)
 *      and `LiveViewTimer.capsuleCountdownPreset` (`CAPSULE_TYPE_TIMER`) so the
 *      system LiveView service automatically flips pre-class -> in-class copy
 *      when the countdown reaches 0 without needing the app awake.
 *   2. Exact `PrimaryData.aliveTime` (`ceil((end - now) / 1000)`, clamped to
 *      `[15, 28800]`) so the system LiveView service automatically terminates
 *      the window at class end even when the app is frozen or killed.
 * - Reconciles from persisted `superxd_course_live` on foreground resume AND on
 *   background `SuperXdSyncWorkAbility` wakeups (`reconcileWithContext`), while
 *   `SuperXdReminderPlugin` (`reminderAgentManager`) guarantees OS-daemon
 *   delivery of future pre-class reminders when the app is closed.
 * - In-process `setTimeout` is strictly an active-foreground precision helper:
 *   it is paused/cleared on `onBackground` and immediately reconciled on
 *   `onForeground`.
 */
export class SuperXdLiveViewPlugin implements FlutterPlugin, MethodCallHandler {
  private static activeInstance: SuperXdLiveViewPlugin | null = null;
  private static reconcileLock: Promise<void> | null = null;

  private channel: MethodChannel | null = null;
  private appContext: common.Context | null = null;
  private nextTickTimer: number | null = null;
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
    if (!canIUse('SystemCapability.LiveView.LiveViewService')) {
      cap.set('live', false);
      cap.set('allowed', false);
      result.success(cap);
      return;
    }
    try {
      const enabled = await liveViewManager.isLiveViewEnabled();
      cap.set('live', enabled);
      cap.set('allowed', enabled);
      result.success(cap);
    } catch (err) {
      const e = err as BusinessError;
      hilog.info(0x0000, TAG, 'isLiveViewEnabled unavailable code=%{public}d', e.code ?? -1);
      cap.set('live', false);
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
        pushParams: 'com.superxd.superxd',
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
    if (SuperXdLiveViewPlugin.reconcileLock !== null) {
      this.reconcileQueued = true;
      return;
    }
    this.reconcileNow().catch((err: Error) => {
      hilog.debug(0x0000, TAG, 'reconcileNow skipped: %{public}s', err?.message ?? String(err));
    });
  }

  private async reconcileNow(): Promise<void> {
    const ctx = this.appContext;
    if (ctx === null) {
      return;
    }
    this.clearScheduledTick();
    const outcome = await SuperXdLiveViewPlugin.runSerializedReconcile(ctx);
    if (outcome.nextBoundaryMs !== null && SuperXdHostState.getInstance().isForeground()) {
      this.scheduleNextBoundary(outcome.nextBoundaryMs);
    }
    if (this.reconcileQueued) {
      this.reconcileQueued = false;
      this.triggerReconcile();
    }
  }

  private static async runSerializedReconcile(ctx: common.Context): Promise<ReconcileOutcome> {
    if (SuperXdLiveViewPlugin.reconcileLock !== null) {
      await SuperXdLiveViewPlugin.reconcileLock;
    }
    let outcome: ReconcileOutcome = { nextBoundaryMs: null };
    const task = (async (): Promise<void> => {
      outcome = await SuperXdLiveViewPlugin.performReconcile(ctx);
    })();
    SuperXdLiveViewPlugin.reconcileLock = task;
    try {
      await task;
    } finally {
      if (SuperXdLiveViewPlugin.reconcileLock === task) {
        SuperXdLiveViewPlugin.reconcileLock = null;
      }
    }
    return outcome;
  }

  private static async performReconcile(ctx: common.Context): Promise<ReconcileOutcome> {
    if (!canIUse('SystemCapability.LiveView.LiveViewService')) {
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
      return { nextBoundaryMs: nextUpcoming !== null ? nextUpcoming.fireAt : null };
    }

    const inClass = now >= current.start;
    const phase = inClass ? 'during' : 'before';
    const boundaryMs = inClass ? current.end : current.start;
    const remainingMs = Math.max(1000, boundaryMs - now);
    const subtitle = inClass ? current.during : current.before;
    const duringCopy = current.during.length > 0 ? current.during : '正在上课';
    const timerPrefix = inClass ? `${subtitle} · 距下课 ` : `${subtitle} · 距上课 `;
    const capsuleLabel = inClass ? '上课中' : '即将上课';
    const clickAction = await SuperXdLiveViewPlugin.buildClickAction();
    // Exact class-end lifetime (no artificial +60s tail) so the OS LiveView daemon
    // terminates the LiveView right at class end even if the app is background-frozen.
    const aliveSeconds = Math.max(15, Math.min(28800, Math.ceil((current.end - now) / 1000)));
    const sequence = SuperXdLiveViewPlugin.nextSequence(store);

    const timerSpec: liveViewManager.LiveViewTimer = {
      time: remainingMs,
      isCountdown: true,
      isPaused: false,
      // OS-managed countdown presets flip both the PickupLayout extension area and
      // the TimerCapsule automatically when countdown reaches 0 in background/killed states.
      countdownPreset: {
        presetTitle: inClass ? '课程已结束' : '上课中',
        presetContent: inClass ? '下课啦' : duringCopy,
      },
      capsuleCountdownPreset: {
        presetTitle: inClass ? '已下课' : '上课中',
        presetContent: inClass ? '下课啦' : duringCopy,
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

    const liveView: liveViewManager.LiveView = {
      id: COURSE_LIVE_VIEW_ID,
      event: 'TIMER',
      sequence: sequence,
      isMute: true,
      timer: timerSpec,
      liveViewData: {
        primary: {
          title: current.title,
          content: [
            { text: timerPrefix },
            { text: '${placeholder.timer}' },
          ],
          keepTime: 0,
          aliveTime: aliveSeconds,
          clickAction: clickAction ?? undefined,
          layoutData: pickupLayout,
        },
        capsule: timerCapsule,
      },
    };

    try {
      if (activeKey === current.key) {
        await liveViewManager.updateLiveView(liveView);
      } else {
        if (activeKey !== null) {
          await SuperXdLiveViewPlugin.stopActive(store);
        }
        await liveViewManager.startLiveView(liveView);
      }
      SuperXdLiveViewPlugin.saveActiveState(store, current.key, phase);
      return { nextBoundaryMs: boundaryMs };
    } catch (err) {
      const e = err as BusinessError;
      // 1003500005 = LiveView right not enabled in AGC profile; degrade silently.
      hilog.info(0x0000, TAG, 'liveView sync skipped code=%{public}d msg=%{public}s', e.code ?? -1, e.message ?? '');
      SuperXdLiveViewPlugin.saveActiveState(store, null, '');
      return { nextBoundaryMs: null };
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

  private static async buildClickAction(): Promise<WantAgent | null> {
    try {
      return await wantAgent.getWantAgent({
        wants: [
          {
            bundleName: 'com.superxd.superxd',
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
      hilog.warn(0x0000, TAG, 'preferences init failed: %{public}s', JSON.stringify(err));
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
