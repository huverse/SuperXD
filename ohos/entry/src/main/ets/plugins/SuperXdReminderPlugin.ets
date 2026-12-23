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
const DEFAULT_BUNDLE_NAME = 'com.superxd.superxd';
const PREFS_NAME = 'superxd_course_reminders';
const KEY_IDS = 'published_ids';
const KEY_SIGNATURE = 'published_signature';
const MAX_OHOS_REMINDERS = 28;
// 代理任务编号与展示通知编号互相独立。相同 notificationId 会覆盖通知栏里的上一条。
const COURSE_NOTIFICATION_BASE = 610000;
const SYNC_NOTICE_ID = 620000;
const ANIME_NOTICE_ID = 620001;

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
  private pending: Promise<void> = Promise.resolve();
  private channel: MethodChannel | null = null;
  private bundleName: string = DEFAULT_BUNDLE_NAME;
  private store: preferences.Preferences | null = null;

  getUniqueClassName(): string {
    return TAG;
  }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    const context = binding.getApplicationContext();
    this.bundleName = context.applicationInfo?.name || DEFAULT_BUNDLE_NAME;
    this.channel = new MethodChannel(binding.getBinaryMessenger(), CHANNEL_NAME);
    this.channel.setMethodCallHandler(this);
    try {
      this.store = preferences.getPreferencesSync(context, { name: PREFS_NAME });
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
        this.pending = this.pending.then(() => this.replaceReminders(call, result)).catch((error: Error) => {
          hilog.warn(0x0000, TAG, 'replace failed code=%{public}d', nativeErrorCode(error));
          result.error('REMINDER_RECONCILE_FAILED', '系统未能更新课前提醒', null);
        });
        break;
      case 'showSyncNotice':
      case 'showAnimeNotice':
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
    const anime = call.method === 'showAnimeNotice';
    const count = anime ? ((call.argument('count') as number | null) ?? 0) : 0;
    if (anime && (typeof count !== 'number' || !Number.isSafeInteger(count) || count <= 0)) {
      result.success(false);
      return;
    }
    const title = anime ? '追番更新' : (call.argument('title') as string | null) ?? '';
    const body = anime ? `有 ${count} 部在追番剧更新了` : (call.argument('body') as string | null) ?? '';
    if (title.length === 0 || body.length === 0) {
      result.success(false);
      return;
    }
    // 追番由 Dart 先用 capability 查权限，检查完成后仍需复核追番列表和后台任务代次。
    if (!anime) {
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
    }
    let publishing = false;
    try {
      const id = anime ? ANIME_NOTICE_ID : SYNC_NOTICE_ID;
      const agent = await this.buildNoticeWantAgent(id);
      const request: notificationManager.NotificationRequest = {
        id: id,
        notificationSlotType: anime ? notificationManager.SlotType.CONTENT_INFORMATION : notificationManager.SlotType.SOCIAL_COMMUNICATION,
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
      publishing = true;
      await notificationManager.publish(request);
      result.success(true);
    } catch (err) {
      const be = err as BusinessError;
      hilog.warn(0x0000, TAG, 'showSyncNotice failed code=%{public}d', be.code ?? -1);
      if (anime && publishing) {
        result.error('ANIME_NOTICE_UNCONFIRMED', '未能确认追番通知投递结果', null);
      } else {
        result.success(false);
      }
    }
  }

  private async buildNoticeWantAgent(id: number): Promise<WantAgent | null> {
    try {
      const parameters: Record<string, Object> = id === ANIME_NOTICE_ID ?
        { 'shortcutId': 'cinema.anime' } : { 'route': '/academic/records' };
      return await wantAgent.getWantAgent({
        wants: [
          {
            bundleName: this.bundleName,
            abilityName: 'EntryAbility',
            parameters: parameters,
          },
        ],
        actionType: wantAgent.OperationType.START_ABILITY,
        requestCode: id,
        actionFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG],
      });
    } catch (_) {
      return null;
    }
  }

  private async replaceReminders(call: MethodCall, result: MethodResult): Promise<void> {
    const rawItems = call.argument('items') as Array<Map<string, Object>> | null;
    const rawSignature = (call.argument('signature') as string | null) ?? '';
    // 升级时重排一次旧版本未显式分配通知编号的计划。
    const signature = rawSignature ? 'distinct-id:' + rawSignature : '';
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

    if (!this.store) throw new Error('reminder preferences unavailable');
    const previousIds = new Set<number>(this.readIds());
    const enabled = items.length === 0 || await notificationManager.isNotificationEnabled();
    const active = new Set<number>();
    let verified = false;
    let recovered = false;
    try {
      // 发布成功与写入偏好之间进程可能退出。仅找回本应用课前提醒专用区间的日历任务。
      const valid = await reminderAgentManager.getAllValidReminders();
      for (const info of valid) {
        active.add(info.reminderId);
        const req = info.reminderReq;
        const id = req?.notificationId ?? -1;
        if (req?.reminderType === reminderAgentManager.ReminderType.REMINDER_TYPE_CALENDAR &&
          id >= COURSE_NOTIFICATION_BASE && id < COURSE_NOTIFICATION_BASE + MAX_OHOS_REMINDERS &&
          !previousIds.has(info.reminderId)) {
          previousIds.add(info.reminderId);
          recovered = true;
        }
      }
      verified = true;
    } catch (error) {
      hilog.warn(0x0000, TAG, 'query reminders failed code=%{public}d', nativeErrorCode(error));
    }
    const matches = enabled && signature.length > 0 && signature === this.readString(KEY_SIGNATURE) &&
      previousIds.size === items.length;
    if (verified && !recovered && matches && Array.from(previousIds).every((id: number) => active.has(id))) {
      result.success(null);
      return;
    }
    // 查询失败时保留仍需显示的计划。退出、关闭或换计划仍尝试清理本机登记的旧编号。
    if (!verified && matches && items.length > 0) throw new Error('reminder query failed');
    const retained: number[] = [];
    for (const id of previousIds) {
      try {
        await reminderAgentManager.cancelReminder(id);
      } catch (error) {
        if (nativeErrorCode(error) !== 1700003) retained.push(id);
      }
    }
    this.saveState(retained, '');
    if (retained.length > 0 || !verified) throw new Error('cancel incomplete');
    if (items.length === 0) {
      this.saveState([], signature);
      result.success(null);
      return;
    }
    if (!enabled) {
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
        notificationId: COURSE_NOTIFICATION_BASE + i,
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
          pkgName: this.bundleName,
          abilityName: 'EntryAbility',
          parameters: {
            route: '/today',
          },
        },
      };
      try {
        const reminderId = await reminderAgentManager.publishReminder(req);
        newIds.push(reminderId);
        this.store?.putSync(KEY_IDS, newIds.join(','));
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
      // 系统未给应用分配代理提醒额度时，首条也会返回 1700002。通知开关独立于此限制。
      if (lastErrorCode === 1700002) {
        result.error('REMINDER_LIMIT', '系统提醒额度不足', newIds.length);
        return;
      }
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
    if (!this.store) throw new Error('reminder preferences unavailable');
    return this.store.getSync(key, '') as string;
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
    if (!this.store) throw new Error('reminder preferences unavailable');
    this.store.putSync(KEY_IDS, ids.join(','));
    this.store.putSync(KEY_SIGNATURE, signature);
    this.store.flushSync();
  }
}
