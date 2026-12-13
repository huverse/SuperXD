import { nativeErrorCode } from './NativeError';
import { wantAgent, WantAgent } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { reminderAgentManager } from '@kit.BackgroundTasksKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { notificationManager } from '@kit.NotificationKit';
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

const TAG = 'SuperXdReminder';
const CHANNEL_NAME = 'superxd/course_reminder';
const PREFS_NAME = 'superxd_course_reminders';
const KEY_IDS = 'published_ids';
const KEY_SIGNATURE = 'published_signature';
const MAX_OHOS_REMINDERS = 28;
const SYNC_NOTICE_ID = 620000;

interface ReminderItemInput {
  title: string;
  body: string;
  fireAtMs: number;
  year: number;
  month: number;
  day: number;
  hour: number;
  minute: number;
}

/**
 * HarmonyOS BackgroundTasksKit local course reminder & sync notice bridge (`superxd/course_reminder`):
 * - Converts absolute UTC trigger timestamps (`fireAtMs`) into device-local calendar wall-clock
 *   fields for `reminderAgentManager.ReminderRequestCalendar`.
 * - Persists the cached plan signature ONLY when every valid future reminder publishes cleanly;
 *   on permission denial or partial/total publish failure, retains published IDs for cleanup,
 *   clears the signature, and returns an error so subsequent reconciles retry automatically.
 * - Also delivers background edu auto-sync change notices via `@kit.NotificationKit`.
 */
export class SuperXdReminderPlugin implements FlutterPlugin, MethodCallHandler {
  private channel: MethodChannel | null = null;
  private store: preferences.Preferences | null = null;

  getUniqueClassName(): string {
    return TAG;
  }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.channel = new MethodChannel(binding.getBinaryMessenger(), CHANNEL_NAME);
    this.channel.setMethodCallHandler(this);
    try {
      this.store = preferences.getPreferencesSync(binding.getApplicationContext(), { name: PREFS_NAME });
    } catch (err) {
      hilog.warn(0x0000, TAG, 'preferences init failed code=%{public}d', nativeErrorCode(err));
    }
  }

  onDetachedFromEngine(_binding: FlutterPluginBinding): void {
    this.channel?.setMethodCallHandler(null);
    this.channel = null;
    this.store = null;
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    switch (call.method) {
      case 'capability':
        this.getCapability(result);
        break;
      case 'requestNotifications':
        this.requestNotifications(result);
        break;
      case 'replace':
        this.replaceReminders(call, result);
        break;
      case 'showSyncNotice':
        this.showSyncNotice(call, result);
        break;
      default:
        result.notImplemented();
        break;
    }
  }

  private getCapability(result: MethodResult): void {
    notificationManager.isNotificationEnabled().then((enabled: boolean) => {
      const cap = new Map<string, Object>();
      cap.set('notifications', enabled);
      cap.set('exact', true);
      cap.set('live', false);
      cap.set('liveAllowed', false);
      cap.set('limit', MAX_OHOS_REMINDERS);
      result.success(cap);
    }).catch((err: BusinessError) => {
      hilog.warn(0x0000, TAG, 'isNotificationEnabled failed code=%{public}d', err.code);
      const cap = new Map<string, Object>();
      cap.set('notifications', false);
      cap.set('exact', true);
      cap.set('live', false);
      cap.set('liveAllowed', false);
      cap.set('limit', MAX_OHOS_REMINDERS);
      result.success(cap);
    });
  }

  private requestNotifications(result: MethodResult): void {
    const context = SuperXdHostState.getInstance().getAbilityContext();
    if (context === null) {
      result.success(false);
      return;
    }
    notificationManager.requestEnableNotification(context).then(() => {
      result.success(true);
    }).catch((err: BusinessError) => {
      hilog.warn(0x0000, TAG, 'requestEnableNotification denied/failed code=%{public}d', err.code);
      result.success(false);
    });
  }

  private async showSyncNotice(call: MethodCall, result: MethodResult): Promise<void> {
    const title = (call.argument('title') as string | null) ?? '';
    const body = (call.argument('body') as string | null) ?? '';
    if (title.length === 0 || body.length === 0) {
      result.success(false);
      return;
    }
    let enabled = false;
    try {
      enabled = await notificationManager.isNotificationEnabled();
    } catch (_) {
      enabled = false;
    }
    if (!enabled) {
      result.success(false);
      return;
    }
    try {
      const agent = await this.buildSyncRecordsWantAgent();
      const request: notificationManager.NotificationRequest = {
        id: SYNC_NOTICE_ID,
        notificationSlotType: notificationManager.SlotType.SOCIAL_COMMUNICATION,
        tapDismissed: true,
        wantAgent: agent ?? undefined,
        content: {
          notificationContentType: notificationManager.ContentType.NOTIFICATION_CONTENT_BASIC_TEXT,
          normal: {
            title: title,
            text: body,
          },
        },
      };
      await notificationManager.publish(request);
      result.success(true);
    } catch (err) {
      const be = err as BusinessError;
      hilog.warn(0x0000, TAG, 'showSyncNotice failed code=%{public}d', be.code ?? -1);
      result.success(false);
    }
  }

  private async buildSyncRecordsWantAgent(): Promise<WantAgent | null> {
    try {
      return await wantAgent.getWantAgent({
        wants: [
          {
            bundleName: 'com.superxd.superxd',
            abilityName: 'EntryAbility',
            parameters: {
              route: '/academic/records',
            },
          },
        ],
        actionType: wantAgent.OperationType.START_ABILITY,
        requestCode: SYNC_NOTICE_ID,
        actionFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG],
      });
    } catch (_) {
      return null;
    }
  }

  private async replaceReminders(call: MethodCall, result: MethodResult): Promise<void> {
    const rawItems = call.argument('items') as Array<Map<string, Object>> | null;
    const signature = (call.argument('signature') as string | null) ?? '';
    const items: Array<ReminderItemInput> = [];
    if (rawItems !== null && Array.isArray(rawItems)) {
      const limit = Math.min(rawItems.length, MAX_OHOS_REMINDERS);
      for (let i = 0; i < limit; i++) {
        const entry = rawItems[i];
        items.push({
          title: (entry.get('title') as string | undefined) ?? '',
          body: (entry.get('body') as string | undefined) ?? '',
          fireAtMs: (entry.get('fireAtMs') as number | undefined) ?? 0,
          year: (entry.get('year') as number | undefined) ?? 0,
          month: (entry.get('month') as number | undefined) ?? 0,
          day: (entry.get('day') as number | undefined) ?? 0,
          hour: (entry.get('hour') as number | undefined) ?? 0,
          minute: (entry.get('minute') as number | undefined) ?? 0,
        });
      }
    }

    const previousSignature = this.readString(KEY_SIGNATURE);
    if (signature.length > 0 && signature === previousSignature) {
      result.success(null);
      return;
    }

    // Cancel previously published SuperXD course reminders without touching unrelated agent reminders.
    const previousIds = this.readIds();
    for (let i = 0; i < previousIds.length; i++) {
      try {
        await reminderAgentManager.cancelReminder(previousIds[i]);
      } catch (_) {
      }
    }

    if (items.length === 0) {
      this.saveState([], signature);
      result.success(null);
      return;
    }

    let enabled = false;
    try {
      enabled = await notificationManager.isNotificationEnabled();
    } catch (_) {
      enabled = false;
    }
    if (!enabled) {
      // Do NOT cache signature when notifications are disabled; allow retry once granted.
      this.saveState([], '');
      result.error('NOTIFICATIONS_DISABLED', '通知权限未开启，无法发布课前提醒', null);
      return;
    }

    const now = Date.now();
    const newIds: Array<number> = [];
    let expectedCount = 0;
    let failedCount = 0;
    let lastErrorCode = 0;

    for (let i = 0; i < items.length; i++) {
      const item = items[i];
      let year = item.year;
      let month = item.month;
      let day = item.day;
      let hour = item.hour;
      let minute = item.minute;
      if (item.fireAtMs > 0) {
        if (item.fireAtMs <= now) {
          continue;
        }
        // Convert absolute UTC instant to device-local wall clock required by ReminderRequestCalendar.
        const dt = new Date(item.fireAtMs);
        year = dt.getFullYear();
        month = dt.getMonth() + 1;
        day = dt.getDate();
        hour = dt.getHours();
        minute = dt.getMinutes();
      }
      if (year <= 0 || month <= 0 || day <= 0) {
        continue;
      }

      expectedCount += 1;
      const req: reminderAgentManager.ReminderRequestCalendar = {
        reminderType: reminderAgentManager.ReminderType.REMINDER_TYPE_CALENDAR,
        dateTime: {
          year: year,
          month: month,
          day: day,
          hour: hour,
          minute: minute,
        },
        title: item.title,
        content: item.body,
        slotType: notificationManager.SlotType.SOCIAL_COMMUNICATION,
        wantAgent: {
          pkgName: 'com.superxd.superxd',
          abilityName: 'EntryAbility',
          parameters: {
            route: '/today',
          },
        },
      };
      try {
        const reminderId = await reminderAgentManager.publishReminder(req);
        newIds.push(reminderId);
      } catch (err) {
        const be = err as BusinessError;
        failedCount += 1;
        lastErrorCode = be.code ?? -1;
        hilog.warn(0x0000, TAG, 'publishReminder failed code=%{public}d', lastErrorCode);
        if (be.code === 1700001 || be.code === 1700002) {
          break;
        }
      }
    }

    if (failedCount > 0 || newIds.length < expectedCount) {
      // Keep any partially published IDs so the next reconcile cancels them cleanly,
      // but clear the signature so the next call does not skip retrying.
      this.saveState(newIds, '');
      result.error(
        'REMINDER_PUBLISH_INCOMPLETE',
        `课前提醒未完整排定（已排 ${newIds.length}/${expectedCount}，错误码 ${lastErrorCode}）`,
        null,
      );
      return;
    }

    this.saveState(newIds, signature);
    result.success(null);
  }

  private readString(key: string): string {
    try {
      if (this.store !== null) {
        return this.store.getSync(key, '') as string;
      }
    } catch (_) {
    }
    return '';
  }

  private readIds(): Array<number> {
    const raw = this.readString(KEY_IDS);
    if (raw.length === 0) {
      return [];
    }
    const ids: Array<number> = [];
    const parts = raw.split(',');
    for (let i = 0; i < parts.length; i++) {
      const n = Number(parts[i]);
      if (!Number.isNaN(n) && n >= 0) {
        ids.push(n);
      }
    }
    return ids;
  }

  private saveState(ids: Array<number>, signature: string): void {
    try {
      if (this.store !== null) {
        this.store.putSync(KEY_IDS, ids.join(','));
        this.store.putSync(KEY_SIGNATURE, signature);
        this.store.flush();
      }
    } catch (_) {
    }
  }
}
