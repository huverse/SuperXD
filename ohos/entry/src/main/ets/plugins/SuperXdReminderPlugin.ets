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

interface ReminderItemInput {
  title: string;
  body: string;
  year: number;
  month: number;
  day: number;
  hour: number;
  minute: number;
}

/**
 * HarmonyOS BackgroundTasksKit local course reminder bridge (`superxd/course_reminder`):
 * Publishes and reconciles system-managed calendar reminders (`reminderAgentManager`)
 * using `ohos.permission.PUBLISH_AGENT_REMINDER` and `notificationManager`.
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
      hilog.warn(0x0000, TAG, 'preferences init failed: %{public}s', JSON.stringify(err));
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

    const newIds: Array<number> = [];
    if (items.length > 0) {
      let enabled = false;
      try {
        enabled = await notificationManager.isNotificationEnabled();
      } catch (_) {
        enabled = false;
      }
      if (enabled) {
        for (let i = 0; i < items.length; i++) {
          const item = items[i];
          if (item.year <= 0 || item.month <= 0 || item.day <= 0) {
            continue;
          }
          const req: reminderAgentManager.ReminderRequestCalendar = {
            reminderType: reminderAgentManager.ReminderType.REMINDER_TYPE_CALENDAR,
            dateTime: {
              year: item.year,
              month: item.month,
              day: item.day,
              hour: item.hour,
              minute: item.minute,
            },
            title: item.title,
            content: item.body,
            slotType: notificationManager.SlotType.SOCIAL_COMMUNICATION,
            wantAgent: {
              pkgName: 'com.superxd.superxd',
              abilityName: 'EntryAbility',
            },
          };
          try {
            const reminderId = await reminderAgentManager.publishReminder(req);
            newIds.push(reminderId);
          } catch (err) {
            const be = err as BusinessError;
            hilog.warn(0x0000, TAG, 'publishReminder failed code=%{public}d', be.code ?? -1);
            if (be.code === 1700001 || be.code === 1700002) {
              break;
            }
          }
        }
      }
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
