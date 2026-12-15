import { nativeErrorCode } from './NativeError';
import { abilityAccessCtrl, common, Permissions, Want, wantConstant } from '@kit.AbilityKit';
import { calendarManager } from '@kit.CalendarKit';
import { uniformTypeDescriptor as utd } from '@kit.ArkData';
import { BusinessError, deviceInfo } from '@kit.BasicServicesKit';
import { fileUri } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { systemShare } from '@kit.ShareKit';
import {
  FlutterPlugin,
  FlutterPluginBinding,
  MethodCall,
  MethodCallHandler,
  MethodChannel,
  MethodResult,
} from '@ohos/flutter_ohos';
import { SuperXdHostState } from './SuperXdHostState';

const TAG = 'SuperXdCalendarExport';
const CHANNEL_NAME = 'superxd/calendar_export';

const ACCOUNT: calendarManager.CalendarAccount = {
  name: 'superxd_schedule',
  type: calendarManager.CalendarType.LOCAL,
  displayName: 'SuperXD 课表',
};
const PERMISSIONS: Permissions[] = ['ohos.permission.READ_CALENDAR', 'ohos.permission.WRITE_CALENDAR'];
const BATCH_SIZE = 100;

/** @throws { BusinessError } 权限服务异常由通道统一转成错误码。 */
async function calendarAccess(context: common.UIAbilityContext, request: boolean): Promise<boolean> {
  const manager = abilityAccessCtrl.createAtManager();
  const granted = abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED;
  const missing = PERMISSIONS.filter((permission: Permissions) =>
    manager.checkAccessTokenSync(context.applicationInfo.accessTokenId, permission) !== granted);
  if (missing.length === 0) return true;
  if (!request) return false;
  const response = await manager.requestPermissionsFromUser(context, missing);
  return response.authResults.length === missing.length &&
    response.authResults.every((status: number) => status === granted);
}

function isScheduleCalendar(calendar: calendarManager.Calendar): boolean {
  const account = calendar.getAccount();
  return account.name === ACCOUNT.name && account.type === ACCOUNT.type;
}

/** @throws { BusinessError } 枚举成功且没有专属账户时才允许创建，不依赖 API 23 的账户缺失错误码。 */
async function scheduleCalendar(context: common.UIAbilityContext, create: boolean): Promise<calendarManager.Calendar | null> {
  const manager = calendarManager.getCalendarManager(context);
  const calendars = await manager.getAllCalendars();
  let calendar = calendars.find(isScheduleCalendar);
  if (!calendar) {
    if (!create) return null;
    calendar = await manager.createCalendar(ACCOUNT);
    if (!isScheduleCalendar(calendar)) throw new Error('Unexpected calendar account');
  }
  if (!Number.isSafeInteger(calendar.id) || calendar.id <= 0) throw new Error('Invalid calendar ID');
  try {
    if (calendar.getConfig()?.enableReminder !== true) {
      await calendar.setConfig({ enableReminder: true });
    }
  } catch (error) {
    hilog.warn(0x0000, TAG, 'Calendar reminder config failed code=%{public}d', nativeErrorCode(error));
  }
  return calendar;
}

// 先校验整批，再动旧日程。Flutter 的 StandardMessageCodec 把嵌套字典解为 Map。
function courseEvents(call: MethodCall, prefix: string): calendarManager.Event[] {
  const minutes = (call.argument('reminderMinutes') as number | null) ?? 15;
  const items = call.argument('events') as Array<Map<string, Object>> | null;
  if (!Number.isSafeInteger(minutes) || !Array.isArray(items) || items.length === 0 || items.length > 5000 ||
    typeof call.argument('termLabel') !== 'string') {
    throw new Error('Invalid calendar request');
  }
  return items.map((item: Map<string, Object>, index: number): calendarManager.Event => {
    const title = item.get('title') as string;
    const place = item.get('location') as string;
    const description = item.get('description') as string;
    const start = item.get('startTime') as number;
    const end = item.get('endTime') as number;
    if (typeof title !== 'string' || !title.trim() || title.length > 5000 ||
      typeof place !== 'string' || place.length > 5000 || typeof description !== 'string' || description.length > 5000 ||
      !Number.isSafeInteger(start) || !Number.isSafeInteger(end) || start >= end) {
      throw new Error('Invalid calendar event');
    }
    const event: calendarManager.Event = {
      type: calendarManager.EventType.NORMAL,
      title: title,
      description: description,
      startTime: start,
      endTime: end,
      identifier: prefix + start + ':' + index,
    };
    if (minutes > 0) event.reminderTime = [minutes];
    if (place.trim().length > 0) event.location = { location: place };
    return event;
  });
}

/** @throws { BusinessError } 查询或分批写入失败时中止本次同步。 */
async function replaceTerm(call: MethodCall): Promise<Map<string, Object>> {
  const context = SuperXdHostState.getInstance().getAbilityContext();
  const key = call.argument('termKey') as string;
  if (!context || typeof key !== 'string' || !key.trim()) throw new Error('Invalid calendar context or term');
  const sync = call.method === 'syncTerm';
  const prefix = 'SuperXD:' + encodeURIComponent(key) + ':';
  const events: calendarManager.Event[] = sync ? courseEvents(call, prefix) : [];
  const reply = new Map<string, Object>();
  if (!await calendarAccess(context, sync)) {
    reply.set('ok', false);
    reply.set('reason', 'permission_denied');
    return reply;
  }
  const calendar = await scheduleCalendar(context, sync);
  const ids: number[] = [];
  if (calendar) {
    // 传参时 NAPI 要求首参是 EventFilter。API 20 起无参查询已返回 identifier。
    const previous = deviceInfo.sdkApiVersion >= 20
      ? await calendar.getEvents()
      : await calendar.getEvents(calendarManager.EventFilter.filterByTime(1000000000000, 4102444800000),
        ['id', 'identifier']);
    for (const event of previous) {
      if (!event.identifier?.startsWith(prefix)) continue;
      if (event.id === undefined || !Number.isSafeInteger(event.id) || event.id <= 0) {
        throw new Error('Invalid calendar event ID');
      }
      ids.push(event.id);
    }
    for (let i = 0; i < ids.length; i += BATCH_SIZE) {
      await calendar.deleteEvents(ids.slice(i, i + BATCH_SIZE));
    }
    for (let i = 0; i < events.length; i += BATCH_SIZE) {
      await calendar.addEvents(events.slice(i, i + BATCH_SIZE));
    }
  }
  reply.set('ok', true);
  reply.set('removed', ids.length);
  if (sync) reply.set('written', events.length);
  return reply;
}

/**
 * Synchronizes a term in the dedicated local calendar or exports an independent file.
 * Opens the exported `.ics` file directly in the system Calendar app via `viewData`,
 * falling back cleanly to HarmonyOS native `systemShare.ShareController`.
 */
export class SuperXdCalendarExportPlugin implements FlutterPlugin, MethodCallHandler {
  // 同一账户的查、删、写不能交错，特别是连续点两次首次写入。
  private pending: Promise<void> = Promise.resolve();
  private channel: MethodChannel | null = null;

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
    if (call.method === 'syncTerm' || call.method === 'clearTerm') {
      this.pending = this.pending.then(async () => {
        try {
          result.success(await replaceTerm(call));
        } catch (error) {
          const code = nativeErrorCode(error);
          hilog.warn(0x0000, TAG, 'replaceTerm failed code=%{public}d', code);
          const reply = new Map<string, Object>();
          reply.set('ok', false);
          reply.set('reason', 'calendar_error');
          reply.set('code', code);
          result.success(reply);
        }
      });
      return;
    }
    if (call.method !== 'open') {
      result.notImplemented();
      return;
    }
    const rawPath = call.argument('path') as string | null;
    const context = SuperXdHostState.getInstance().getAbilityContext();
    if (context === null || rawPath === null || rawPath.trim().length === 0) {
      result.error('BAD_ARGUMENTS', '缺少日历文件路径', null);
      return;
    }
    const uri = rawPath.startsWith('file://') ? rawPath : fileUri.getUriFromPath(rawPath);
    const want: Want = {
      action: 'ohos.want.action.viewData',
      uri: uri,
      type: 'text/calendar',
      flags: wantConstant.Flags.FLAG_AUTH_READ_URI_PERMISSION,
    };
    context.startAbility(want).then(() => {
      result.success('calendar');
    }).catch((err: BusinessError) => {
      hilog.warn(0x0000, TAG, 'viewData calendar failed code=%{public}d, falling back to ShareKit', err.code);
      this.fallbackToShare(uri, result);
    });
  }

  private fallbackToShare(uri: string, result: MethodResult): void {
    const context = SuperXdHostState.getInstance().getAbilityContext();
    if (context === null) {
      result.error('NO_CONTEXT', '无法打开日历或系统分享', null);
      return;
    }
    try {
      const dataType = utd.getUniformDataTypeByFilenameExtension('.ics') || utd.UniformDataType.CALENDAR;
      const data = new systemShare.SharedData({
        utd: dataType,
        uri: uri,
        title: 'SuperXD 课表',
      });
      const controller = new systemShare.ShareController(data);
      controller.show(context, {
        previewMode: systemShare.SharePreviewMode.DEFAULT,
        selectionMode: systemShare.SelectionMode.SINGLE,
      }).then(() => {
        result.success('share');
      }).catch((shareErr: BusinessError) => {
        hilog.error(0x0000, TAG, 'ShareKit calendar fallback failed code=%{public}d', shareErr.code);
        result.error('OPEN_FAILED', '无法打开日历', null);
      });
    } catch (err) {
      hilog.error(0x0000, TAG, 'fallbackToShare threw code=%{public}d', nativeErrorCode(err));
      result.error('OPEN_FAILED', '无法打开日历', null);
    }
  }
}
