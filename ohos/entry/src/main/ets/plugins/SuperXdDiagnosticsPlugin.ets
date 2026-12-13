import { nativeErrorCode } from './NativeError';
import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { hiAppEvent, hilog } from '@kit.PerformanceAnalysisKit';
import {
  FlutterPlugin,
  FlutterPluginBinding,
  MethodCall,
  MethodCallHandler,
  MethodChannel,
  MethodResult,
} from '@ohos/flutter_ohos';

const TAG = 'SuperXdDiagnostics';
const CHANNEL_NAME = 'superxd/diagnostics';
const PREFS_NAME = 'superxd_diagnostics_store';
const KEY_RECORDS = 'exit_records_v1';
const KEY_LAST_ABNORMAL_TS = 'last_abnormal_ts';
const MAX_RECORDS = 10;

interface ExitRecord {
  timestamp: number;
  reason: string;
  status: number;
  importance: number;
  pssKb: number;
  rssKb: number;
  description: string;
  trace: string;
}

/**
 * Captures HarmonyOS HiAppEvent OS crash/freeze/kill records and serves them
 * through the cross-platform `superxd/diagnostics` channel.
 */
export class SuperXdDiagnosticsPlugin implements FlutterPlugin, MethodCallHandler {
  private static watcherInstalled: boolean = false;
  private static appContext: common.Context | null = null;
  private channel: MethodChannel | null = null;
  private static jankChannel: MethodChannel | null = null;

  static installWatcher(context: common.Context): void {
    SuperXdDiagnosticsPlugin.appContext = context.getApplicationContext();
    if (SuperXdDiagnosticsPlugin.watcherInstalled) {
      return;
    }
    try {
      hiAppEvent.addWatcher({
        name: 'superxd_exit_watcher',
        appEventFilters: [
          {
            domain: hiAppEvent.domain.OS,
            names: [
              hiAppEvent.event.APP_CRASH,
              hiAppEvent.event.APP_FREEZE,
              hiAppEvent.event.APP_KILLED,
              hiAppEvent.event.MAIN_THREAD_JANK,
              hiAppEvent.event.SCROLL_JANK,
            ],
          },
        ],
        onReceive: (_domain: string, appEventGroups: Array<hiAppEvent.AppEventGroup>) => {
          SuperXdDiagnosticsPlugin.handleEventGroups(appEventGroups);
        },
      });
      SuperXdDiagnosticsPlugin.watcherInstalled = true;
    } catch (err) {
      hilog.warn(0x0000, TAG, 'installWatcher failed code=%{public}d', nativeErrorCode(err));
    }
  }

  static hasAbnormalExitSince(sinceMs: number): boolean {
    const ctx = SuperXdDiagnosticsPlugin.appContext;
    if (ctx === null) {
      return false;
    }
    try {
      const store = preferences.getPreferencesSync(ctx, { name: PREFS_NAME });
      const lastAbnormal = store.getSync(KEY_LAST_ABNORMAL_TS, 0) as number;
      return lastAbnormal > sinceMs;
    } catch (_) {
      return false;
    }
  }

  private static handleEventGroups(groups: Array<hiAppEvent.AppEventGroup>): void {
    const ctx = SuperXdDiagnosticsPlugin.appContext;
    if (ctx === null) {
      return;
    }
    let main = 0;
    let scroll = 0;
    const incoming: Array<ExitRecord> = [];
    let latestAbnormal = 0;
    for (let i = 0; i < groups.length; i++) {
      const group = groups[i];
      if (group.name === hiAppEvent.event.MAIN_THREAD_JANK) {
        main += group.appEventInfos.length;
        continue;
      }
      if (group.name === hiAppEvent.event.SCROLL_JANK) {
        scroll += group.appEventInfos.length;
        continue;
      }
      for (let j = 0; j < group.appEventInfos.length; j++) {
        const info = group.appEventInfos[j];
        const record = SuperXdDiagnosticsPlugin.toExitRecord(group.name, info);
        incoming.push(record);
        if (record.reason === 'CRASH' || record.reason === 'CRASH_NATIVE' || record.reason === 'ANR') {
          if (record.timestamp > latestAbnormal) {
            latestAbnormal = record.timestamp;
          }
        }
      }
    }
    // 卡顿只按批次发送计数。原始线程、堆栈、请求、设备与页面参数均不转发。
    if ((main > 0 || scroll > 0) && SuperXdDiagnosticsPlugin.jankChannel !== null) {
      const counts = new Map<string, Object>();
      counts.set('main', main);
      counts.set('scroll', scroll);
      try {
        SuperXdDiagnosticsPlugin.jankChannel.invokeMethod('jank', counts);
      } catch (error) {
        hilog.warn(0x0000, TAG, 'jank signal failed code=%{public}d', nativeErrorCode(error));
      }
    }
    if (incoming.length === 0) {
      return;
    }
    try {
      const store = preferences.getPreferencesSync(ctx, { name: PREFS_NAME });
      const existing = SuperXdDiagnosticsPlugin.readStored(store);
      const merged = SuperXdDiagnosticsPlugin.mergeRecords(existing, incoming);
      store.putSync(KEY_RECORDS, JSON.stringify(merged));
      if (latestAbnormal > 0) {
        const prev = store.getSync(KEY_LAST_ABNORMAL_TS, 0) as number;
        if (latestAbnormal > prev) {
          store.putSync(KEY_LAST_ABNORMAL_TS, latestAbnormal);
        }
      }
      store.flushSync();
    } catch (err) {
      hilog.warn(0x0000, TAG, 'persist hiAppEvent failed code=%{public}d', nativeErrorCode(err));
    }
  }

  private static toExitRecord(eventName: string, info: hiAppEvent.AppEventInfo): ExitRecord {
    const params: Record<string, Object> = info.params as Record<string, Object>;
    const rawTime = SuperXdDiagnosticsPlugin.readNumber(params, 'time', Date.now());
    const foreground = SuperXdDiagnosticsPlugin.readBool(params, 'foreground', true);
    const rawReason = SuperXdDiagnosticsPlugin.readString(params, 'reason', '');
    let mappedReason = 'OTHER';
    if (eventName === hiAppEvent.event.APP_CRASH) {
      const crashType = SuperXdDiagnosticsPlugin.readString(params, 'crash_type', '');
      mappedReason = crashType.toLowerCase().includes('native') ? 'CRASH_NATIVE' : 'CRASH';
    } else if (eventName === hiAppEvent.event.APP_FREEZE) {
      mappedReason = 'ANR';
    } else if (eventName === hiAppEvent.event.APP_KILLED) {
      const lower = rawReason.toLowerCase();
      if (lower.includes('rss') || lower.includes('memory') || lower.includes('oom') || lower.includes('lmk')) {
        mappedReason = 'LOW_MEMORY';
      } else if (lower.includes('user')) {
        mappedReason = 'USER_REQUESTED';
      } else {
        mappedReason = 'SIGNALED';
      }
    }

    let pssKb = 0;
    let rssKb = 0;
    const memObj: Object | undefined = params['memory'];
    if (memObj !== undefined && memObj !== null && typeof memObj === 'object') {
      const memRec: Record<string, Object> = memObj as Record<string, Object>;
      pssKb = SuperXdDiagnosticsPlugin.readNumber(memRec, 'pss', 0);
      rssKb = SuperXdDiagnosticsPlugin.readNumber(memRec, 'rss', 0);
    }

    return {
      timestamp: rawTime,
      reason: mappedReason,
      status: 0,
      importance: foreground ? 100 : 300,
      pssKb: pssKb,
      rssKb: rssKb,
      description: '',
      trace: '',
    };
  }

  private static readNumber(record: Record<string, Object>, key: string, fallback: number): number {
    const val = record[key];
    if (typeof val === 'number' && !Number.isNaN(val)) {
      return Math.trunc(val);
    }
    if (typeof val === 'string') {
      const parsed = Number(val);
      if (!Number.isNaN(parsed)) {
        return Math.trunc(parsed);
      }
    }
    return fallback;
  }

  private static readBool(record: Record<string, Object>, key: string, fallback: boolean): boolean {
    const val = record[key];
    return typeof val === 'boolean' ? val : fallback;
  }

  private static readString(record: Record<string, Object>, key: string, fallback: string): string {
    const val = record[key];
    if (val === undefined || val === null) {
      return fallback;
    }
    if (typeof val === 'string') {
      return val;
    }
    try {
      return JSON.stringify(val);
    } catch (_) {
      return fallback;
    }
  }

  private static readStored(store: preferences.Preferences): Array<ExitRecord> {
    const raw = store.getSync(KEY_RECORDS, '[]') as string;
    try {
      const parsed = JSON.parse(raw) as Array<ExitRecord>;
      if (!Array.isArray(parsed)) return [];
      // 兼容旧记录，原始描述与线程信息不进入本机日志，也不随下次合并再次保存。
      for (const item of parsed) {
        item.description = '';
        item.trace = '';
      }
      return parsed;
    } catch (_) {
      return [];
    }
  }

  private static mergeRecords(existing: Array<ExitRecord>, incoming: Array<ExitRecord>): Array<ExitRecord> {
    const seen = new Set<string>();
    const combined: Array<ExitRecord> = [];
    const all = existing.concat(incoming);
    for (let i = 0; i < all.length; i++) {
      const item = all[i];
      const key = `${item.timestamp}:${item.reason}`;
      if (!seen.has(key)) {
        seen.add(key);
        combined.push(item);
      }
    }
    combined.sort((a, b) => b.timestamp - a.timestamp);
    return combined.slice(0, MAX_RECORDS);
  }

  getUniqueClassName(): string {
    return TAG;
  }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    const ctx = binding.getApplicationContext();
    SuperXdDiagnosticsPlugin.installWatcher(ctx);
    this.channel = new MethodChannel(binding.getBinaryMessenger(), CHANNEL_NAME);
    this.channel.setMethodCallHandler(this);
  }

  onDetachedFromEngine(_binding: FlutterPluginBinding): void {
    if (SuperXdDiagnosticsPlugin.jankChannel === this.channel) SuperXdDiagnosticsPlugin.jankChannel = null;
    this.channel?.setMethodCallHandler(null);
    this.channel = null;
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    if (call.method === 'watchJank') {
      if (call.argument('enabled') === true) {
        SuperXdDiagnosticsPlugin.jankChannel = this.channel;
      } else if (SuperXdDiagnosticsPlugin.jankChannel === this.channel) {
        SuperXdDiagnosticsPlugin.jankChannel = null;
      }
      result.success(null);
      return;
    }
    if (call.method !== 'exitReasons') {
      result.notImplemented();
      return;
    }
    try {
      const sinceRaw = call.argument('since') as number | null;
      const since = typeof sinceRaw === 'number' ? sinceRaw : 0;
      const ctx = SuperXdDiagnosticsPlugin.appContext;
      if (ctx === null) {
        result.success([]);
        return;
      }
      const store = preferences.getPreferencesSync(ctx, { name: PREFS_NAME });
      const stored = SuperXdDiagnosticsPlugin.readStored(store);
      const out: Array<Map<string, Object>> = [];
      for (let i = 0; i < stored.length; i++) {
        const item = stored[i];
        if (item.timestamp <= since) {
          continue;
        }
        const entry = new Map<string, Object>();
        entry.set('timestamp', item.timestamp);
        entry.set('reason', item.reason);
        entry.set('status', item.status);
        entry.set('importance', item.importance);
        entry.set('pssKb', item.pssKb);
        entry.set('rssKb', item.rssKb);
        entry.set('description', item.description);
        entry.set('trace', item.trace);
        out.push(entry);
      }
      result.success(out);
    } catch (err) {
      hilog.error(0x0000, TAG, 'exitReasons failed code=%{public}d', nativeErrorCode(err));
      result.error('EXIT_REASONS', '读不到上次的退出原因', null);
    }
  }
}
