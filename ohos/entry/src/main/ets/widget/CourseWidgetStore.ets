import { nativeErrorCode } from '../plugins/NativeError';
import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { resourceManager } from '@kit.LocalizationKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const TAG = 'CourseWidgetStore';
const PREFS_NAME = 'superxd_course_widget';
const KEY_SNAPSHOT = 'snapshot_json';
const KEY_THEME = 'theme_json';
const KEY_TOOLBOX_IDS = 'toolbox_form_ids';
const KEY_FORM_IDS = 'form_ids';
const KEY_MANGA_FORM_IDS = 'manga_form_ids';
const KEY_MANGA_SNAPSHOT = 'manga_snapshot';
const KEY_ANIME_FORM_IDS = 'anime_form_ids';
const KEY_ANIME_SNAPSHOT = 'anime_snapshot';
const KEY_ANIME_CLEAR_PENDING = 'anime_clear_pending';
const FORM_KEYS: Array<string> = [KEY_FORM_IDS, KEY_TOOLBOX_IDS, KEY_MANGA_FORM_IDS, KEY_ANIME_FORM_IDS];

function formKey(name: string): string {
  if (name === 'anime_card') return KEY_ANIME_FORM_IDS;
  if (name === 'manga_card') return KEY_MANGA_FORM_IDS;
  return name === 'toolbox_card' ? KEY_TOOLBOX_IDS : KEY_FORM_IDS;
}

function readIds(store: preferences.Preferences, key: string): Array<string> {
  const raw = store.getSync(key, '') as string;
  return raw.split(',').filter((id: string) => id.length > 0);
}

export interface WidgetCourseItem {
  start: number;
  end: number;
  date: string;
  startText: string;
  endText: string;
  name: string;
  place: string;
}

interface WidgetSnapshotJson {
  status?: string;
  until?: number | null;
  items?: Array<WidgetCourseItem>;
}

interface WidgetPaletteJson {
  background?: number;
  text?: number;
  secondary?: number;
  accent?: number;
}

interface WidgetThemeJson {
  mode?: string;
  light?: WidgetPaletteJson;
  dark?: WidgetPaletteJson;
}

export interface CourseCardRow {
  time: string;
  name: string;
  place: string;
  ongoing: boolean;
}

interface WidgetColors {
  bgHex: string;
  textHex: string;
  subHex: string;
  accentHex: string;
}

export interface WidgetBindData extends WidgetColors {
  dimension: number;
}

export interface MangaCardBindData extends WidgetBindData {
  hasReading: boolean;
  title: string;
  chapterName: string;
  pageLabel: string;
  emptyHint: string;
}

interface AnimeCardItem {
  weekday: number;
  title: string;
  time: string;
}

interface AnimeSnapshot {
  title?: string;
  episodeLabel?: string;
  progressLabel?: string;
  timeZone?: string;
  targetUntilMs?: number;
  items: Array<AnimeCardItem>;
}

export interface AnimeCardBindData extends WidgetBindData {
  hasRecent: boolean;
  title: string;
  episodeLabel: string;
  progressLabel: string;
  rowsJson: string;
  emptyHint: string;
}

function animeText(value: string | undefined, limit: number): string {
  if (typeof value !== 'string' || value.length > limit ||
    /[\x00-\x1f\x7f-\x9f\u2028-\u202e\u2066-\u2069\\]|\/\/|https?:|%2f|cookie|token|authorization|bearer|password|secret|(?:key|sign|auth|session)\s*=/i.test(value)) {
    return '';
  }
  return value.trim();
}

// 除点名截止时刻外只保留显示字段，不把目录或片源对象原样写入桌面卡片偏好。
function parseAnimeSnapshot(raw: string): AnimeSnapshot {
  if (raw.length > 8192) throw new Error('oversized anime snapshot');
  const input = JSON.parse(raw) as AnimeSnapshot;
  if (!Array.isArray(input?.items)) throw new Error('invalid anime snapshot');
  const result: AnimeSnapshot = { items: [] };
  if (input.targetUntilMs !== undefined) {
    if (!Number.isSafeInteger(input.targetUntilMs)) throw new Error('invalid anime target expiry');
    if (Date.now() >= input.targetUntilMs) return result;
    result.targetUntilMs = input.targetUntilMs;
  }
  const title = animeText(input.title, 80);
  const episodeLabel = animeText(input.episodeLabel, 40);
  const progressLabel = animeText(input.progressLabel, 24);
  if (title && episodeLabel && progressLabel) {
    result.title = title;
    result.episodeLabel = episodeLabel;
    result.progressLabel = progressLabel;
  }
  if (input.items.length === 0) return result;
  const zone = input.timeZone;
  if (typeof zone !== 'string' || zone.length > 64 || !zone) throw new Error('missing campus zone');
  result.timeZone = new Intl.DateTimeFormat('en-US', { timeZone: zone }).resolvedOptions().timeZone;
  const counts: Array<number> = [0, 0, 0, 0, 0, 0, 0, 0];
  for (const item of input.items) {
    const name = animeText(item?.title, 80);
    if (!name || !Number.isInteger(item.weekday) || item.weekday < 1 || item.weekday > 7 ||
      typeof item.time !== 'string' || !/^(?:待定|(?:[01]\d|2[0-3]):[0-5]\d)$/.test(item.time) ||
      counts[item.weekday] >= 3) continue;
    counts[item.weekday]++;
    result.items.push({ weekday: item.weekday, title: name, time: item.time });
  }
  result.items.sort((left: AnimeCardItem, right: AnimeCardItem) => {
    if (left.weekday !== right.weekday) return left.weekday - right.weekday;
    if (left.time === right.time) return 0;
    return left.time < right.time ? -1 : 1;
  });
  return result;
}

export interface CourseCardBindData extends WidgetBindData {
  dayOffset: number;
  header: string;
  emptyHint: string;
  hasCourse: boolean;
  primaryBadge: string;
  primaryName: string;
  primaryTime: string;
  primaryPlace: string;
  secondaryName: string;
  secondaryTime: string;
  secondaryPlace: string;
  hasSecondary: boolean;
  rowsJson: string;
  updatedAt: string;
}

function argbToHex(argb: number | undefined, fallback: string): string {
  if (typeof argb !== 'number') {
    return fallback;
  }
  const rgb = (argb & 0x00FFFFFF) >>> 0;
  return `#${rgb.toString(16).padStart(6, '0').toUpperCase()}`;
}

function campusTodayDate(nowMs: number): string {
  const cst = new Date(nowMs + 8 * 3600 * 1000);
  const y = cst.getUTCFullYear().toString().padStart(4, '0');
  const m = (cst.getUTCMonth() + 1).toString().padStart(2, '0');
  const d = cst.getUTCDate().toString().padStart(2, '0');
  return `${y}-${m}-${d}`;
}

function campusClockText(nowMs: number): string {
  const cst = new Date(nowMs + 8 * 3600 * 1000);
  const hh = cst.getUTCHours().toString().padStart(2, '0');
  const mm = cst.getUTCMinutes().toString().padStart(2, '0');
  return `${hh}:${mm}`;
}

function openPrefs(context: common.Context): preferences.Preferences | null {
  try {
    // Use ApplicationContext so EntryAbility, FormExtensionAbility, and
    // WorkSchedulerExtensionAbility all share the exact same preferences file.
    return preferences.getPreferencesSync(context.getApplicationContext(), { name: PREFS_NAME });
  } catch (err) {
    hilog.warn(0x0000, TAG, 'openPrefs failed code=%{public}d', nativeErrorCode(err));
    return null;
  }
}

function campusDateOffset(nowMs: number, days: number): string {
  return campusTodayDate(nowMs + days * 86400000);
}

function widgetColors(context: common.Context, themeRaw: string): WidgetColors {
  let theme: WidgetThemeJson = {};
  if (themeRaw.length > 0) {
    try {
      theme = JSON.parse(themeRaw) as WidgetThemeJson;
    } catch (_) {
    }
  }
  let dark = theme?.mode === 'dark';
  if (!dark && theme?.mode !== 'light') {
    try {
      dark = context.resourceManager.getConfigurationSync().colorMode === resourceManager.ColorMode.DARK;
    } catch (_) {
      // A form host can request a preview before an application window exists.
    }
  }
  const palette = dark ? theme?.dark : theme?.light;
  const bgHex = argbToHex(palette?.background, dark ? '#141B24' : '#EFF3F5');
  const textHex = argbToHex(palette?.text, dark ? '#F1F5F9' : '#1F2937');
  const subHex = argbToHex(palette?.secondary, dark ? '#94A3B8' : '#475569');
  const accentHex = argbToHex(palette?.accent, dark ? '#99C8FF' : '#24598E');
  return { bgHex: bgHex, textHex: textHex, subHex: subHex, accentHex: accentHex };
}

export class CourseWidgetStore {
  // 账号切换时即使持久化失败，也不能在下次刷新时重新读出旧账号的课。
  private static invalidSnapshots: Set<string> = new Set<string>();

  static saveSnapshot(context: common.Context, json: string, name: string = 'course_card'): string {
    const key = name === 'anime_card' ? KEY_ANIME_SNAPSHOT : name === 'manga_card' ? KEY_MANGA_SNAPSHOT : KEY_SNAPSHOT;
    CourseWidgetStore.invalidSnapshots.add(key);
    const store = openPrefs(context);
    if (!store) throw new Error('widget preferences unavailable');
    try {
      let snapshot = json;
      if (key === KEY_ANIME_SNAPSHOT) {
        const anime = parseAnimeSnapshot(json);
        snapshot = anime.title || anime.items.length > 0 ? JSON.stringify(anime) : '';
      } else if (key === KEY_MANGA_SNAPSHOT && (JSON.parse(json) as MangaCardBindData)?.hasReading !== true) {
        snapshot = '';
      }
      if (snapshot) store.putSync(key, snapshot);
      else store.deleteSync(key);
      if (key === KEY_ANIME_SNAPSHOT) {
        // 空快照与待撤标记一起落盘。FormKit 更新未确认时，重启仍可重发空状态。
        if (snapshot) store.deleteSync(KEY_ANIME_CLEAR_PENDING);
        else store.putSync(KEY_ANIME_CLEAR_PENDING, true);
      }
      store.flushSync();
      CourseWidgetStore.invalidSnapshots.delete(key);
      return snapshot;
    } catch (error) {
      // 写入失败时优先移除旧快照。删除失败仍由调用方发布空状态并报告失败。
      store.deleteSync(key);
      store.flushSync();
      throw error as Error;
    }
  }

  static animeClearPending(context: common.Context): boolean {
    const store = openPrefs(context);
    if (!store) throw new Error('widget preferences unavailable');
    return store.getSync(KEY_ANIME_CLEAR_PENDING, false) === true;
  }

  static confirmAnimeClear(context: common.Context): void {
    const store = openPrefs(context);
    if (!store) throw new Error('widget preferences unavailable');
    try {
      store.deleteSync(KEY_ANIME_CLEAR_PENDING);
      store.flushSync();
    } catch (error) {
      // deleteSync 已先改内存，落盘未确认时仍要让同一进程的下次前台复核看到待撤。
      store.putSync(KEY_ANIME_CLEAR_PENDING, true);
      throw error as Error;
    }
  }

  static saveTheme(context: common.Context, json: string): void {
    const store = openPrefs(context);
    if (!store) throw new Error('widget preferences unavailable');
    store.putSync(KEY_THEME, json);
    store.flushSync();
  }

  static addFormId(context: common.Context, formId: string, name: string = 'course_card'): void {
    try {
      const store = openPrefs(context);
      if (!store) throw new Error('widget preferences unavailable');
      const target = formKey(name);
      // 系统复用已删除实例的编号时，先撤掉可能残存的旧类型登记。
      for (const key of FORM_KEYS) {
        if (key === target) continue;
        const others = readIds(store, key);
        if (others.includes(formId)) {
          store.putSync(key, others.filter((id: string) => id !== formId).join(','));
          store.deleteSync(`form_day_${formId}`);
        }
      }
      const ids = readIds(store, target);
      if (!ids.includes(formId)) {
        ids.push(formId);
        store.putSync(target, ids.join(','));
      }
      store.flushSync();
    } catch (err) {
      hilog.warn(0x0000, TAG, 'add form failed code=%{public}d', nativeErrorCode(err));
    }
  }

  static removeFormId(context: common.Context, formId: string): boolean {
    try {
      const store = openPrefs(context);
      if (!store) throw new Error('widget preferences unavailable');
      // 先清尺寸，失败时保留登记，下一轮仍能重试。
      store.deleteSync(`form_dim_${formId}`);
      store.deleteSync(`form_day_${formId}`);
      for (const key of FORM_KEYS) {
        const ids = readIds(store, key);
        if (ids.includes(formId)) {
          store.putSync(key, ids.filter((id: string) => id !== formId).join(','));
        }
      }
      store.flushSync();
      return true;
    } catch (err) {
      hilog.warn(0x0000, TAG, 'remove form failed code=%{public}d', nativeErrorCode(err));
      return false;
    }
  }

  static getFormIds(context: common.Context, name: string = 'course_card'): Array<string> {
    const store = openPrefs(context);
    // 读取失败时不能用空列表覆盖其他卡片，也不能向调用方报告已全部更新。
    if (!store) throw new Error('widget preferences unavailable');
    return readIds(store, formKey(name));
  }

  static saveFormDimension(context: common.Context, formId: string, dimension: number): void {
    const store = openPrefs(context);
    if (store === null || formId.length === 0) {
      return;
    }
    try {
      store.putSync(`form_dim_${formId}`, dimension);
      store.flushSync();
    } catch (_) {
    }
  }

  static getFormDimension(context: common.Context, formId: string): number {
    const store = openPrefs(context);
    if (store === null || formId.length === 0) {
      return 3;
    }
    try {
      const val = store.getSync(`form_dim_${formId}`, 3) as number;
      return typeof val === 'number' && val >= 2 && val <= 4 ? val : 3;
    } catch (_) {
      return 3;
    }
  }

  // 只记选择明日时的校园日期。跨日后自然回到默认视图。
  static getDayOffset(context: common.Context, formId: string): number {
    try {
      return openPrefs(context)?.getSync(`form_day_${formId}`, '') === campusTodayDate(Date.now()) ? 1 : 0;
    } catch (error) {
      hilog.warn(0x0000, TAG, 'read day failed code=%{public}d', nativeErrorCode(error));
      return 0;
    }
  }

  static toggleDay(context: common.Context, formId: string): void {
    const store = openPrefs(context);
    if (!store) return;
    const key = `form_day_${formId}`;
    const today = campusTodayDate(Date.now());
    if (store.getSync(key, '') === today) {
      store.deleteSync(key);
    } else {
      store.putSync(key, today);
    }
    store.flushSync();
  }

  static buildWidgetData(context: common.Context, dimension: number, paletteJson?: string): WidgetBindData {
    let theme = paletteJson ?? '';
    if (paletteJson === undefined) {
      try {
        theme = (openPrefs(context)?.getSync(KEY_THEME, '') as string) ?? '';
      } catch (error) {
        hilog.warn(0x0000, TAG, 'read theme failed code=%{public}d', nativeErrorCode(error));
      }
    }
    const colors = widgetColors(context, theme);
    return {
      dimension: dimension,
      bgHex: colors.bgHex,
      textHex: colors.textHex,
      subHex: colors.subHex,
      accentHex: colors.accentHex,
    };
  }

  static buildFormData(context: common.Context, name: string, formId: string, dimension: number,
    snapshot?: string, theme?: string): WidgetBindData {
    if (name === 'toolbox_card') return CourseWidgetStore.buildWidgetData(context, dimension, theme);
    if (name === 'manga_card') return CourseWidgetStore.buildMangaBindData(context, dimension, snapshot, theme);
    if (name === 'anime_card') return CourseWidgetStore.buildAnimeBindData(context, dimension, snapshot, theme);
    return CourseWidgetStore.buildBindData(context, dimension, snapshot, theme,
      formId ? CourseWidgetStore.getDayOffset(context, formId) : 0);
  }

  static buildAnimeBindData(context: common.Context, dimension: number, snapshot?: string,
    theme?: string): AnimeCardBindData {
    const colors = CourseWidgetStore.buildWidgetData(context, dimension, theme);
    const data: AnimeCardBindData = {
      dimension: dimension,
      bgHex: colors.bgHex,
      textHex: colors.textHex,
      subHex: colors.subHex,
      accentHex: colors.accentHex,
      emptyHint: dimension === 2 ? '暂无续播记录' : dimension === 3 ? '今天没有更新' : '暂无追番排期',
      hasRecent: false,
      title: '',
      episodeLabel: '',
      progressLabel: '',
      rowsJson: '[]',
    };
    try {
      const raw = snapshot ?? (CourseWidgetStore.invalidSnapshots.has(KEY_ANIME_SNAPSHOT) ? ''
        : openPrefs(context)?.getSync(KEY_ANIME_SNAPSHOT, '') as string);
      if (!raw) return data;
      const anime = snapshot === undefined ? parseAnimeSnapshot(raw) : JSON.parse(raw) as AnimeSnapshot;
      // 直接交付的快照可能在上一张卡片等待 FormKit 的过程中到期。
      if (anime.targetUntilMs !== undefined && Date.now() >= anime.targetUntilMs) return data;
      if (dimension === 2) {
        if (anime.title && anime.episodeLabel && anime.progressLabel) {
          data.hasRecent = true;
          data.title = anime.title;
          data.episodeLabel = anime.episodeLabel;
          data.progressLabel = anime.progressLabel;
        }
      } else if (dimension === 3 && anime.items.length > 0) {
        // 系统跨日刷新时仍使用 Dart 发布的校园时区，不依赖设备的本地时间。
        const formatter = new Intl.DateTimeFormat('en-US', { timeZone: anime.timeZone, weekday: 'short' });
        const day = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'].indexOf(formatter.format(Date.now())) + 1;
        data.rowsJson = JSON.stringify(anime.items.filter((item: AnimeCardItem) => item.weekday === day));
      } else if (dimension === 4) {
        data.rowsJson = JSON.stringify(anime.items);
      }
    } catch (error) {
      if (theme !== undefined) throw error as Error;
      hilog.warn(0x0000, TAG, 'read anime failed code=%{public}d', nativeErrorCode(error));
    }
    return data;
  }

  static buildMangaBindData(context: common.Context, dimension: number, snapshot?: string,
    theme?: string): MangaCardBindData {
    const colors = CourseWidgetStore.buildWidgetData(context, dimension, theme);
    const data: MangaCardBindData = {
      dimension: dimension,
      bgHex: colors.bgHex,
      textHex: colors.textHex,
      subHex: colors.subHex,
      accentHex: colors.accentHex,
      emptyHint: '打开 SuperXD 继续阅读',
      hasReading: false,
      title: '',
      chapterName: '',
      pageLabel: '',
    };
    try {
      const raw = snapshot ?? (CourseWidgetStore.invalidSnapshots.has(KEY_MANGA_SNAPSHOT) ? ''
        : openPrefs(context)?.getSync(KEY_MANGA_SNAPSHOT, '') as string);
      if (!raw) return data;
      const reading = JSON.parse(raw) as MangaCardBindData;
      if (reading?.hasReading === true && typeof reading.title === 'string' &&
        typeof reading.chapterName === 'string' && typeof reading.pageLabel === 'string') {
        data.hasReading = true;
        data.title = reading.title;
        data.chapterName = reading.chapterName;
        data.pageLabel = reading.pageLabel;
      }
    } catch (error) {
      hilog.warn(0x0000, TAG, 'read manga failed code=%{public}d', nativeErrorCode(error));
    }
    return data;
  }

  static buildBindData(context: common.Context, dimension: number = 3, snapshot?: string, paletteJson?: string, dayOffset: number = 0): CourseCardBindData {
    const nowMs = Date.now();
    const today = campusTodayDate(nowMs);
    const updatedAt = campusClockText(nowMs);
    const store = openPrefs(context);
    let snapshotRaw = snapshot ?? '';
    let themeRaw = paletteJson ?? '';
    if (store !== null) {
      try {
        if (snapshot === undefined && !CourseWidgetStore.invalidSnapshots.has(KEY_SNAPSHOT)) {
          snapshotRaw = store.getSync(KEY_SNAPSHOT, '') as string;
        }
        if (paletteJson === undefined) themeRaw = store.getSync(KEY_THEME, '') as string;
      } catch (error) {
        // 仅改配色时不能因快照读取失败而清空已有卡片。扩展预览仍有空状态兜底。
        if (paletteJson !== undefined) throw error as Error;
      }
    } else if (paletteJson !== undefined) {
      throw new Error('widget preferences unavailable');
    }

    const colors = widgetColors(context, themeRaw);
    const tomorrow = dayOffset === 1;
    const nextDate = campusDateOffset(nowMs, 1);
    const fallback: CourseCardBindData = {
      dimension: dimension,
      dayOffset: tomorrow ? 1 : 0,
      header: tomorrow ? '明日课表' : '今日课表',
      emptyHint: '打开 SuperXD 同步课表',
      hasCourse: false,
      primaryBadge: '',
      primaryName: '',
      primaryTime: '',
      primaryPlace: '',
      secondaryName: '',
      secondaryTime: '',
      secondaryPlace: '',
      hasSecondary: false,
      rowsJson: '[]',
      bgHex: colors.bgHex,
      textHex: colors.textHex,
      subHex: colors.subHex,
      accentHex: colors.accentHex,
      updatedAt: updatedAt,
    };

    if (snapshotRaw.length === 0) {
      return fallback;
    }

    try {
      const snap = JSON.parse(snapshotRaw) as WidgetSnapshotJson;
      const status = snap.status ?? 'ready';
      if (status === 'signedOut') {
        fallback.emptyHint = '打开 SuperXD 登录教务';
        return fallback;
      }
      if (status === 'noTerm') {
        fallback.emptyHint = '请先选择学期';
        return fallback;
      }
      if (status === 'noTermStart') {
        fallback.emptyHint = '请先设置开学日';
        return fallback;
      }
      if (status === 'noBells') {
        fallback.emptyHint = '缺少作息时间';
        return fallback;
      }
      if (typeof snap.until === 'number' && nowMs >= snap.until) {
        fallback.emptyHint = '课表已过期，点此刷新';
        return fallback;
      }
      const allItems = Array.isArray(snap.items) ? snap.items : [];
      const todayItems: Array<WidgetCourseItem> = [];
      const upcoming: Array<WidgetCourseItem> = [];
      for (let i = 0; i < allItems.length; i++) {
        const it = allItems[i];
        if (it.date === today) {
          todayItems.push(it);
        }
        if (tomorrow ? it.date === nextDate : it.end > nowMs) {
          upcoming.push(it);
        }
      }

      if (upcoming.length === 0) {
        fallback.emptyHint = tomorrow ? '明天没有课' : todayItems.length > 0 ? '今天课程已全部结束' : '今天没有课';
        return fallback;
      }

      const first = upcoming[0];
      const targetDate = first.date;
      const ongoing = first.start <= nowMs && first.end > nowMs;
      const targetDayItems: Array<WidgetCourseItem> = [];
      for (let i = 0; i < upcoming.length; i++) {
        if (upcoming[i].date === targetDate) {
          targetDayItems.push(upcoming[i]);
        }
      }

      const rows: Array<CourseCardRow> = [];
      const maxRows = tomorrow ? targetDayItems.length : Math.min(targetDayItems.length, 6);
      for (let i = 0; i < maxRows; i++) {
        const r = targetDayItems[i];
        rows.push({
          time: `${r.startText}-${r.endText}`,
          name: r.name,
          place: r.place,
          ongoing: r.start <= nowMs && r.end > nowMs,
        });
      }

      const hasSec = targetDayItems.length > 1;
      const sec = hasSec ? targetDayItems[1] : null;
      const header = tomorrow ? `明日课表 · 共${targetDayItems.length}节` : targetDate === today
        ? `今日课表 · 剩余${targetDayItems.length}节`
        : `${targetDate.substring(5)} 课表 · 共${targetDayItems.length}节`;
      return {
        dimension: dimension,
        dayOffset: tomorrow ? 1 : 0,
        header: header,
        emptyHint: '',
        hasCourse: true,
        primaryBadge: ongoing ? '上课中' : (targetDate === today ? '下一节' : targetDate.substring(5)),
        primaryName: first.name,
        primaryTime: `${first.startText} - ${first.endText}`,
        primaryPlace: first.place.length > 0 ? first.place : '未标注地点',
        secondaryName: sec !== null ? sec.name : '',
        secondaryTime: sec !== null ? `${sec.startText} - ${sec.endText}` : '',
        secondaryPlace: sec !== null ? (sec.place.length > 0 ? sec.place : '未标注地点') : '',
        hasSecondary: hasSec,
        rowsJson: JSON.stringify(rows),
        bgHex: colors.bgHex,
        textHex: colors.textHex,
        subHex: colors.subHex,
        accentHex: colors.accentHex,
        updatedAt: updatedAt,
      };
    } catch (err) {
      hilog.warn(0x0000, TAG, 'buildBindData parse failed code=%{public}d', nativeErrorCode(err));
      return fallback;
    }
  }
}
