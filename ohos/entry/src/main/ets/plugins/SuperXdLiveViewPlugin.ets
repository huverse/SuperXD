import { wantAgent, WantAgent } from '@kit.AbilityKit';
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

/**
 * HarmonyOS LiveViewKit bridge (`superxd/course_live`):
 * - Persists the full sorted upcoming course plan and schedules wall-clock
 *   boundary transitions (`fireAt` -> start, `start` -> in-class update,
 *   `end` -> stop and advance to next active course), plus foreground resume
 *   reconciliation.
 * - Populates both `LiveView.timer` (`${placeholder.timer}`) and `TimerCapsule`
 *   (`CapsuleType.CAPSULE_TYPE_TIMER`) with live countdown durations.
 * - Dynamically probes `liveViewManager.isLiveViewEnabled()` so personal debug
 *   builds without AGC commercial LiveView entitlement degrade cleanly.
 */
export class SuperXdLiveViewPlugin implements FlutterPlugin, MethodCallHandler {
  private channel: MethodChannel | null = null;
  private store: preferences.Preferences | null = null;
  private plannedItems: Array<LiveCourseItem> = [];
  private activeKey: string | null = null;
  private activePhase: string = '';
  private sequence: number = 1;
  private nextTickTimer: number | null = null;
  private reconciling: boolean = false;
  private reconcileQueued: boolean = false;
  private readonly onForegroundCallback = (): void => {
    this.triggerReconcile();
  };

  getUniqueClassName(): string {
    return TAG;
  }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.channel = new MethodChannel(binding.getBinaryMessenger(), CHANNEL_NAME);
    this.channel.setMethodCallHandler(this);
    try {
      this.store = preferences.getPreferencesSync(binding.getApplicationContext(), { name: PREFS_NAME });
      const saved = this.store.getSync(KEY_PLAN, '[]') as string;
      this.plannedItems = this.parseItems(saved);
    } catch (err) {
      hilog.warn(0x0000, TAG, 'preferences init failed: %{public}s', JSON.stringify(err));
    }
    SuperXdHostState.getInstance().addForegroundListener(this.onForegroundCallback);
    if (this.plannedItems.length > 0) {
      this.triggerReconcile();
    }
  }

  onDetachedFromEngine(_binding: FlutterPluginBinding): void {
    SuperXdHostState.getInstance().removeForegroundListener(this.onForegroundCallback);
    this.clearScheduledTick();
    this.channel?.setMethodCallHandler(null);
    this.channel = null;
    this.store = null;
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
    this.plannedItems = this.parseItems(raw);
    this.persistPlan(raw);
    await this.reconcileNow();
    result.success(null);
  }

  private triggerReconcile(): void {
    if (this.reconciling) {
      this.reconcileQueued = true;
      return;
    }
    this.reconcileNow().catch((err: Error) => {
      hilog.debug(0x0000, TAG, 'reconcileNow skipped: %{public}s', err?.message ?? String(err));
    });
  }

  private async reconcileNow(): Promise<void> {
    if (this.reconciling) {
      this.reconcileQueued = true;
      return;
    }
    this.reconciling = true;
    try {
      this.clearScheduledTick();
      if (!canIUse('SystemCapability.LiveView.LiveViewService')) {
        return;
      }
      let enabled = false;
      try {
        enabled = await liveViewManager.isLiveViewEnabled();
      } catch (_) {
        enabled = false;
      }
      if (!enabled) {
        this.activeKey = null;
        this.activePhase = '';
        return;
      }

      const now = Date.now();
      const remaining: Array<LiveCourseItem> = [];
      for (let i = 0; i < this.plannedItems.length; i++) {
        if (this.plannedItems[i].end > now) {
          remaining.push(this.plannedItems[i]);
        }
      }
      this.plannedItems = remaining;

      let current: LiveCourseItem | null = null;
      let nextUpcoming: LiveCourseItem | null = null;
      for (let i = 0; i < this.plannedItems.length; i++) {
        const item = this.plannedItems[i];
        if (item.fireAt <= now && now < item.end) {
          current = item;
          break;
        }
        if (item.fireAt > now && (nextUpcoming === null || item.fireAt < nextUpcoming.fireAt)) {
          nextUpcoming = item;
        }
      }

      if (current === null) {
        if (this.activeKey !== null) {
          await this.stopActive();
        }
        if (nextUpcoming !== null) {
          this.scheduleNextBoundary(nextUpcoming.fireAt);
        }
        return;
      }

      const inClass = now >= current.start;
      const phase = inClass ? 'during' : 'before';
      const boundaryMs = inClass ? current.end : current.start;
      const remainingMs = Math.max(1000, boundaryMs - now);
      const subtitle = inClass ? current.during : current.before;
      const timerPrefix = inClass ? `${subtitle} · 距下课 ` : `${subtitle} · 距上课 `;
      const capsuleLabel = inClass ? '上课中' : '即将上课';
      const clickAction = await this.buildClickAction();
      const aliveSeconds = Math.max(15, Math.min(28800, Math.ceil((current.end - now) / 1000) + 60));
      this.sequence += 1;

      const timerSpec: liveViewManager.LiveViewTimer = {
        time: remainingMs,
        isCountdown: true,
        isPaused: false,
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
        sequence: this.sequence,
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
          },
          capsule: timerCapsule,
        },
      };

      try {
        if (this.activeKey === current.key) {
          await liveViewManager.updateLiveView(liveView);
        } else {
          if (this.activeKey !== null) {
            await this.stopActive();
          }
          await liveViewManager.startLiveView(liveView);
          this.activeKey = current.key;
        }
        this.activePhase = phase;
        this.scheduleNextBoundary(boundaryMs);
      } catch (err) {
        const e = err as BusinessError;
        // 1003500005 = LiveView right not enabled in AGC profile; degrade silently.
        hilog.info(0x0000, TAG, 'liveView sync skipped code=%{public}d msg=%{public}s', e.code ?? -1, e.message ?? '');
        this.activeKey = null;
        this.activePhase = '';
      }
    } finally {
      this.reconciling = false;
      if (this.reconcileQueued) {
        this.reconcileQueued = false;
        this.triggerReconcile();
      }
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

  private async stopActive(): Promise<void> {
    this.sequence += 1;
    const stopView: liveViewManager.LiveView = {
      id: COURSE_LIVE_VIEW_ID,
      event: 'TIMER',
      sequence: this.sequence,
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
      this.activeKey = null;
      this.activePhase = '';
    }
  }

  private async buildClickAction(): Promise<WantAgent | null> {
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

  private persistPlan(raw: string): void {
    try {
      if (this.store !== null) {
        this.store.putSync(KEY_PLAN, raw);
        this.store.flush();
      }
    } catch (_) {
    }
  }

  private parseItems(raw: string): Array<LiveCourseItem> {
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
