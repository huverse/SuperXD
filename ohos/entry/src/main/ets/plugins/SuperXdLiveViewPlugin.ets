import { wantAgent, WantAgent } from '@kit.AbilityKit';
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
const COURSE_LIVE_VIEW_ID = 610001;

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
 * Dynamically probes `liveViewManager.isLiveViewEnabled()` so personal debug
 * builds without AGC commercial LiveView entitlement gracefully degrade to
 * standard `reminderAgentManager` notifications without errors, while entitled
 * builds automatically render status-bar / lock-screen Live View capsules.
 */
export class SuperXdLiveViewPlugin implements FlutterPlugin, MethodCallHandler {
  private channel: MethodChannel | null = null;
  private activeKey: string | null = null;
  private sequence: number = 1;

  getUniqueClassName(): string {
    return TAG;
  }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.channel = new MethodChannel(binding.getBinaryMessenger(), CHANNEL_NAME);
    this.channel.setMethodCallHandler(this);
  }

  onDetachedFromEngine(_binding: FlutterPluginBinding): void {
    this.channel?.setMethodCallHandler(null);
    this.channel = null;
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
    if (!canIUse('SystemCapability.LiveView.LiveViewService')) {
      result.success(null);
      return;
    }
    let enabled = false;
    try {
      enabled = await liveViewManager.isLiveViewEnabled();
    } catch (_) {
      enabled = false;
    }
    if (!enabled) {
      result.success(null);
      return;
    }

    const raw = (call.argument('items') as string | null) ?? '[]';
    const items = this.parseItems(raw);
    const now = Date.now();
    let current: LiveCourseItem | null = null;
    for (let i = 0; i < items.length; i++) {
      const item = items[i];
      if (item.fireAt <= now && now < item.end) {
        current = item;
        break;
      }
    }

    if (current === null) {
      if (this.activeKey !== null) {
        await this.stopActive();
      }
      result.success(null);
      return;
    }

    const inClass = now >= current.start;
    const subtitle = inClass ? current.during : current.before;
    const capsuleTitle = current.title.length > 12 ? current.title.substring(0, 12) : current.title;
    const capsuleText = inClass ? '上课中' : '即将上课';
    const clickAction = await this.buildClickAction();
    this.sequence += 1;

    const liveView: liveViewManager.LiveView = {
      id: COURSE_LIVE_VIEW_ID,
      event: 'TIMER',
      sequence: this.sequence,
      isMute: true,
      liveViewData: {
        primary: {
          title: current.title,
          content: [{ text: subtitle }],
          keepTime: 0,
          clickAction: clickAction ?? undefined,
        },
        capsule: {
          type: liveViewManager.CapsuleType.CAPSULE_TYPE_TEXT,
          status: 1,
          title: capsuleTitle,
          content: capsuleText,
          backgroundColor: '#FF2D6A4F',
        },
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
    } catch (err) {
      const e = err as BusinessError;
      // 1003500005 = LiveView right not enabled in AGC profile; degrade silently.
      hilog.info(0x0000, TAG, 'liveView sync skipped code=%{public}d msg=%{public}s', e.code ?? -1, e.message ?? '');
      this.activeKey = null;
    }
    result.success(null);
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
    }
  }

  private async buildClickAction(): Promise<WantAgent | null> {
    try {
      return await wantAgent.getWantAgent({
        wants: [
          {
            bundleName: 'com.superxd.superxd',
            abilityName: 'EntryAbility',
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
    } catch (_) {
    }
    return out;
  }
}
