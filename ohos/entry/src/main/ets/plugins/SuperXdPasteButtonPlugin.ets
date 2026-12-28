import { text } from '@kit.ArkGraphics2D';
import { BusinessError, deviceInfo, pasteboard } from '@kit.BasicServicesKit';
import { fileIo } from '@kit.CoreFileKit';
import { resourceManager } from '@kit.LocalizationKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  FlutterPlugin,
  FlutterPluginBinding,
  MethodCall,
  MethodCallHandler,
  MethodChannel,
  MethodResult,
} from '@ohos/flutter_ohos';
import { nativeErrorCode } from './NativeError';
import { SuperXdHostState } from './SuperXdHostState';

const TAG = 'SuperXdPasteButton';
const CHANNEL_NAME = 'superxd/paste_button';
const DEFAULT_FONT_COLOR = '#FF2563EB';
const DEFAULT_BG_COLOR = '#FFE3E8EE';
const DEFAULT_FONT_FAMILY = 'HarmonyOS Sans';
const DEFAULT_PASTE_LABEL = '粘贴';
// HarmonyOS system resource for ArkUI PasteButton({ text: PasteDescription.PASTE }).
const PASTE_LABEL_RES_ID = 125830156;
const PASTE_LABEL_RES_NAME = 'ohos_id_text_paste_button_description_paste';
const MAPLE_FONT_ALIAS = 'SuperXdPasteMaple';
const SERIF_FONT_ALIAS = 'SuperXdPasteSerif';
const MAPLE_MEDIUM_RAWFILE = 'flutter_assets/assets/fonts/maple_mono_nf_cn_medium.ttf';
// Authoritative Noto Serif SC weight-500 filename (guarded against lib/domain/font_pack.dart
// by test/code_conventions_test.dart so native resolution never drifts or scans arbitrary files).
const SERIF_MEDIUM_FILE = 'noto_serif_sc_medium-02c86556249e.ttf';
const RESOURCE_TYPE_RAWFILE = 30000;

export interface SuperXdPasteButtonSnapshot {
  id: string;
  mounted: boolean;
  visible: boolean;
  x: number;
  y: number;
  width: number;
  height: number;
  fontSize: number;
  iconSize: number;
  fontColorHex: string;
  bgColorHex: string;
  fontFamily: string;
}

export interface PasteButtonFontRegistry {
  resolve(fontKey: string, revalidate?: boolean): string;
}

export interface PasteButtonLabelProvider {
  getPasteLabel(): string;
}

class SystemPasteButtonLabelProvider implements PasteButtonLabelProvider {
  private readonly appResourceManager: resourceManager.ResourceManager | null;
  private warnedFailure: boolean = false;

  constructor(appResourceManager: resourceManager.ResourceManager | null) {
    this.appResourceManager = appResourceManager;
  }

  private tryRead(mgr: resourceManager.ResourceManager | null | undefined): string | null {
    if (mgr === null || mgr === undefined) {
      return null;
    }
    try {
      const byId = mgr.getStringSync(PASTE_LABEL_RES_ID);
      if (typeof byId === 'string' && byId.trim().length > 0) {
        return byId.trim();
      }
    } catch (_) {
    }
    try {
      const byName = mgr.getStringByNameSync(PASTE_LABEL_RES_NAME);
      if (typeof byName === 'string' && byName.trim().length > 0) {
        return byName.trim();
      }
    } catch (_) {
    }
    return null;
  }

  getPasteLabel(): string {
    const abilityCtx = SuperXdHostState.getInstance().getAbilityContext();
    const fromAbility = this.tryRead(abilityCtx?.resourceManager);
    if (fromAbility !== null) {
      this.warnedFailure = false;
      return fromAbility;
    }
    const fromApp = this.tryRead(this.appResourceManager);
    if (fromApp !== null) {
      this.warnedFailure = false;
      return fromApp;
    }
    if (deviceInfo.sdkApiVersion >= 20) {
      try {
        const fromSys = this.tryRead(resourceManager.getSysResourceManager());
        if (fromSys !== null) {
          this.warnedFailure = false;
          return fromSys;
        }
      } catch (_) {
      }
    }
    if (!this.warnedFailure) {
      this.warnedFailure = true;
      hilog.warn(0x0000, TAG, 'read system paste label failed, fallback to default');
    }
    return DEFAULT_PASTE_LABEL;
  }
}

class SystemPasteButtonFontRegistry implements PasteButtonFontRegistry {
  private readonly bundleName: string;
  private readonly moduleName: string;
  private readonly filesDirs: Array<string>;
  private mapleLoaded: boolean = false;
  private loadedSerifPath: string = '';
  private lastFailedLoadKey: string = '';

  constructor(bundleName: string, moduleName: string, filesDirs: Array<string>) {
    this.bundleName = bundleName;
    this.moduleName = moduleName;
    this.filesDirs = filesDirs;
  }

  resolve(fontKey: string, revalidate: boolean = true): string {
    if (fontKey === 'maple') {
      return this.ensureMapleLoaded() ? MAPLE_FONT_ALIAS : DEFAULT_FONT_FAMILY;
    }
    if (fontKey === 'serif') {
      return this.ensureSerifLoaded(revalidate) ? SERIF_FONT_ALIAS : DEFAULT_FONT_FAMILY;
    }
    return DEFAULT_FONT_FAMILY;
  }

  private loadIntoCollection(alias: string, source: string | Resource): boolean {
    const sourceKey = typeof source === 'string'
      ? `${alias}:${source}`
      : `${alias}:${source.bundleName}:${source.moduleName}`;
    try {
      const collection = text.FontCollection.getGlobalInstance();
      if (deviceInfo.sdkApiVersion >= 23) {
        collection.loadFontSyncWithCheck(alias, source);
      } else {
        collection.loadFontSync(alias, source);
      }
      if (this.lastFailedLoadKey === sourceKey) {
        this.lastFailedLoadKey = '';
      }
      return true;
    } catch (err) {
      if (this.lastFailedLoadKey !== sourceKey) {
        this.lastFailedLoadKey = sourceKey;
        hilog.warn(0x0000, TAG, 'loadFontSync failed alias=%{public}s code=%{public}d', alias, nativeErrorCode(err));
      }
      return false;
    }
  }

  private ensureMapleLoaded(): boolean {
    if (this.mapleLoaded) {
      return true;
    }
    if (this.bundleName.length === 0) {
      return false;
    }
    const resource: Resource = {
      id: 0,
      type: RESOURCE_TYPE_RAWFILE,
      params: [MAPLE_MEDIUM_RAWFILE],
      bundleName: this.bundleName,
      moduleName: this.moduleName,
    };
    if (this.loadIntoCollection(MAPLE_FONT_ALIAS, resource)) {
      this.mapleLoaded = true;
      return true;
    }
    return false;
  }

  private findSerifMediumPath(): string | null {
    for (let i = 0; i < this.filesDirs.length; i++) {
      const fullPath = `${this.filesDirs[i]}/font_packs/${SERIF_MEDIUM_FILE}`;
      try {
        if (fileIo.accessSync(fullPath)) {
          return fullPath;
        }
      } catch (_) {
      }
    }
    return null;
  }

  private ensureSerifLoaded(revalidate: boolean): boolean {
    if (!revalidate && this.loadedSerifPath.length > 0) {
      return true;
    }
    const filePath = this.findSerifMediumPath();
    if (filePath === null) {
      this.loadedSerifPath = '';
      return false;
    }
    if (this.loadedSerifPath === filePath) {
      return true;
    }
    if (this.loadIntoCollection(SERIF_FONT_ALIAS, `file://${filePath}`)) {
      this.loadedSerifPath = filePath;
      return true;
    }
    return false;
  }
}

export type SuperXdPasteButtonObserver = (snapshot: SuperXdPasteButtonSnapshot) => void;
export type SuperXdPasteResultCallback = (id: string, text: string | null, errorCode: string | null) => void;

function argbToOpaqueHex(argb: number): string {
  const rgb = (argb & 0x00FFFFFF) >>> 0;
  return `#FF${rgb.toString(16).padStart(6, '0').toUpperCase()}`;
}

function clamp(value: number, min: number, max: number): number {
  return Math.max(min, Math.min(max, value));
}

async function extractPasteText(pasteData: pasteboard.PasteData): Promise<string> {
  const parts: Array<string> = [];
  const count = pasteData.getRecordCount();
  for (let i = 0; i < count; i++) {
    const record = pasteData.getRecord(i);
    let text = '';
    if (typeof record.getValidTypes === 'function') {
      const valid = record.getValidTypes([pasteboard.MIMETYPE_TEXT_PLAIN]);
      if (valid.length > 0) {
        try {
          const data = await record.getData(valid[0]);
          if (typeof data === 'string') {
            text = data;
          }
        } catch (err) {
          hilog.warn(0x0000, TAG, 'record.getData failed code=%{public}d', nativeErrorCode(err));
        }
      }
    }
    if (text.length === 0 && record.mimeType === pasteboard.MIMETYPE_TEXT_PLAIN && typeof record.plainText === 'string') {
      text = record.plainText;
    }
    if (text.length > 0) {
      parts.push(text);
    }
  }
  if (parts.length > 0) {
    return parts.join('');
  }
  const primary = pasteData.getPrimaryText();
  return typeof primary === 'string' ? primary : '';
}

/**
 * Coordinates the ArkUI security component `PasteButton` hosted in `Index.ets`
 * with Flutter `CampusPasteButton` over `superxd/paste_button`, allowing 1-tap
 * clipboard paste on HarmonyOS without restricted `READ_PASTEBOARD` ACL permission.
 */
export class SuperXdPasteButtonCoordinator {
  private static instance: SuperXdPasteButtonCoordinator | null = null;
  private observer: SuperXdPasteButtonObserver | null = null;
  private resultCallback: SuperXdPasteResultCallback | null = null;
  private foreground: boolean = true;
  private generation: number = 0;
  private activeFontKey: string = 'system';

  private state: SuperXdPasteButtonSnapshot = {
    id: '',
    mounted: false,
    visible: false,
    x: 0,
    y: 0,
    width: 80,
    height: 38,
    fontSize: 15,
    iconSize: 16,
    fontColorHex: DEFAULT_FONT_COLOR,
    bgColorHex: DEFAULT_BG_COLOR,
    fontFamily: DEFAULT_FONT_FAMILY,
  };

  static getInstance(): SuperXdPasteButtonCoordinator {
    if (SuperXdPasteButtonCoordinator.instance === null) {
      SuperXdPasteButtonCoordinator.instance = new SuperXdPasteButtonCoordinator();
    }
    return SuperXdPasteButtonCoordinator.instance;
  }

  getSnapshot(): SuperXdPasteButtonSnapshot {
    return {
      id: this.state.id,
      mounted: this.state.mounted,
      visible: this.state.visible,
      x: this.state.x,
      y: this.state.y,
      width: this.state.width,
      height: this.state.height,
      fontSize: this.state.fontSize,
      iconSize: this.state.iconSize,
      fontColorHex: this.state.fontColorHex,
      bgColorHex: this.state.bgColorHex,
      fontFamily: this.state.fontFamily,
    };
  }

  setObserver(observer: SuperXdPasteButtonObserver | null): void {
    this.observer = observer;
    if (observer !== null) {
      observer(this.getSnapshot());
    }
  }

  setResultCallback(callback: SuperXdPasteResultCallback | null): void {
    this.resultCallback = callback;
  }

  setForeground(active: boolean): void {
    if (this.foreground === active) {
      return;
    }
    this.foreground = active;
    if (!active) {
      this.applyHide(null);
    }
  }

  isForeground(): boolean {
    return this.foreground;
  }

  isMountedWithFont(id: string, fontKey: string): boolean {
    return this.foreground &&
      this.state.mounted &&
      this.state.visible &&
      this.state.id === id &&
      this.activeFontKey === fontKey;
  }

  applySync(
    id: string,
    visible: boolean,
    x: number,
    y: number,
    width: number,
    height: number,
    fontSize: number,
    iconSize: number,
    fontColorHex: string,
    bgColorHex: string,
    fontFamily: string = DEFAULT_FONT_FAMILY,
    fontKey: string = 'system'
  ): void {
    if (!this.foreground) {
      this.applyHide(null);
      return;
    }
    const nextMounted = id.length > 0 && visible && width >= 48 && height >= 32;
    if (this.state.id !== id || this.state.mounted !== nextMounted) {
      this.generation++;
    }
    this.activeFontKey = nextMounted ? fontKey : 'system';
    this.state = {
      id: nextMounted ? id : '',
      mounted: nextMounted,
      visible: nextMounted,
      x,
      y,
      width,
      height,
      fontSize: clamp(fontSize, 12, 24),
      iconSize: clamp(iconSize, 14, 22),
      fontColorHex,
      bgColorHex,
      fontFamily: fontFamily.length > 0 ? fontFamily : DEFAULT_FONT_FAMILY,
    };
    this.emit();
  }

  applyHide(id: string | null): void {
    if (id !== null && id.length > 0 && this.state.id !== id) {
      return;
    }
    if (this.state.id.length > 0 || this.state.mounted || this.state.visible) {
      this.generation++;
    }
    this.activeFontKey = 'system';
    this.state.id = '';
    this.state.mounted = false;
    this.state.visible = false;
    this.emit();
  }

  private isClickStillValid(id: string, clickGeneration: number): boolean {
    return this.foreground &&
      this.generation === clickGeneration &&
      this.state.mounted &&
      this.state.visible &&
      this.state.id === id;
  }

  async handlePasteClick(id: string, authorized: boolean, authErrorCode?: number): Promise<void> {
    const clickGeneration = this.generation;
    if (!this.isClickStillValid(id, clickGeneration)) {
      return;
    }
    if (!authorized) {
      hilog.warn(0x0000, TAG, 'paste auth rejected code=%{public}d', authErrorCode ?? -1);
      this.resultCallback?.(id, null, 'AUTH_FAILED');
      return;
    }
    try {
      const board = pasteboard.getSystemPasteboard();
      const pasteData = await board.getData();
      const text = await extractPasteText(pasteData);
      if (!this.isClickStillValid(id, clickGeneration)) {
        return;
      }
      this.resultCallback?.(id, text, null);
    } catch (err) {
      if (!this.isClickStillValid(id, clickGeneration)) {
        return;
      }
      const error = err as BusinessError;
      hilog.warn(0x0000, TAG, 'pasteboard.getData failed code=%{public}d', nativeErrorCode(error));
      this.resultCallback?.(id, null, 'READ_FAILED');
    }
  }

  private emit(): void {
    this.observer?.(this.getSnapshot());
  }
}

export class SuperXdPasteButtonPlugin implements FlutterPlugin, MethodCallHandler {
  private channel: MethodChannel | null = null;
  private fontRegistry: PasteButtonFontRegistry | null = null;
  private labelProvider: PasteButtonLabelProvider | null = null;
  private readonly injectedFontRegistry: PasteButtonFontRegistry | null;
  private readonly injectedLabelProvider: PasteButtonLabelProvider | null;
  private readonly onForegroundCallback = (): void => {
    SuperXdPasteButtonCoordinator.getInstance().setForeground(true);
  };
  private readonly onBackgroundCallback = (): void => {
    SuperXdPasteButtonCoordinator.getInstance().setForeground(false);
  };

  constructor(fontRegistry?: PasteButtonFontRegistry, labelProvider?: PasteButtonLabelProvider) {
    this.injectedFontRegistry = fontRegistry ?? null;
    this.injectedLabelProvider = labelProvider ?? null;
  }

  getUniqueClassName(): string {
    return TAG;
  }

  private buildDefaultLabelProvider(binding: FlutterPluginBinding): PasteButtonLabelProvider {
    let appMgr: resourceManager.ResourceManager | null = null;
    try {
      const appCtx = binding.getApplicationContext();
      if (appCtx !== null && appCtx !== undefined && appCtx.resourceManager !== undefined && appCtx.resourceManager !== null) {
        appMgr = appCtx.resourceManager;
      }
    } catch (_) {
    }
    return new SystemPasteButtonLabelProvider(appMgr);
  }

  private buildDefaultFontRegistry(binding: FlutterPluginBinding): PasteButtonFontRegistry {
    const filesDirs: Array<string> = [];
    let bundleName = '';
    let moduleName = 'entry';
    try {
      const appCtx = binding.getApplicationContext();
      if (appCtx !== null && appCtx !== undefined) {
        if (typeof appCtx.applicationInfo?.name === 'string') {
          bundleName = appCtx.applicationInfo.name;
        }
        if (typeof appCtx.filesDir === 'string' && appCtx.filesDir.length > 0) {
          filesDirs.push(appCtx.filesDir);
        }
        const rootCtx = typeof appCtx.getApplicationContext === 'function' ? appCtx.getApplicationContext() : null;
        if (rootCtx !== null && rootCtx !== undefined) {
          if (bundleName.length === 0 && typeof rootCtx.applicationInfo?.name === 'string') {
            bundleName = rootCtx.applicationInfo.name;
          }
          if (typeof rootCtx.filesDir === 'string' && rootCtx.filesDir.length > 0 && !filesDirs.includes(rootCtx.filesDir)) {
            filesDirs.push(rootCtx.filesDir);
          }
        }
      }
    } catch (_) {
    }
    const abilityCtx = SuperXdHostState.getInstance().getAbilityContext();
    if (abilityCtx !== null) {
      if (bundleName.length === 0 && typeof abilityCtx.applicationInfo?.name === 'string') {
        bundleName = abilityCtx.applicationInfo.name;
      }
      if (typeof abilityCtx.abilityInfo?.moduleName === 'string' && abilityCtx.abilityInfo.moduleName.length > 0) {
        moduleName = abilityCtx.abilityInfo.moduleName;
      }
      if (typeof abilityCtx.filesDir === 'string' && abilityCtx.filesDir.length > 0 && !filesDirs.includes(abilityCtx.filesDir)) {
        filesDirs.push(abilityCtx.filesDir);
      }
    }
    return new SystemPasteButtonFontRegistry(bundleName, moduleName, filesDirs);
  }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.channel = new MethodChannel(binding.getBinaryMessenger(), CHANNEL_NAME);
    this.channel.setMethodCallHandler(this);
    this.fontRegistry = this.injectedFontRegistry ?? this.buildDefaultFontRegistry(binding);
    this.labelProvider = this.injectedLabelProvider ?? this.buildDefaultLabelProvider(binding);
    const hostState = SuperXdHostState.getInstance();
    const coordinator = SuperXdPasteButtonCoordinator.getInstance();
    coordinator.setForeground(hostState.isForeground());
    hostState.addForegroundListener(this.onForegroundCallback);
    hostState.addBackgroundListener(this.onBackgroundCallback);
    coordinator.setResultCallback(
      (id: string, text: string | null, errorCode: string | null) => {
        const payload = new Map<string, Object>();
        payload.set('id', id);
        if (text !== null) {
          payload.set('text', text);
        }
        if (errorCode !== null) {
          payload.set('error', errorCode);
        }
        this.channel?.invokeMethod('pasted', payload);
      }
    );
  }

  onDetachedFromEngine(_binding: FlutterPluginBinding): void {
    const hostState = SuperXdHostState.getInstance();
    hostState.removeForegroundListener(this.onForegroundCallback);
    hostState.removeBackgroundListener(this.onBackgroundCallback);
    SuperXdPasteButtonCoordinator.getInstance().setResultCallback(null);
    SuperXdPasteButtonCoordinator.getInstance().applyHide(null);
    this.channel?.setMethodCallHandler(null);
    this.channel = null;
    this.fontRegistry = null;
    this.labelProvider = null;
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    const coordinator = SuperXdPasteButtonCoordinator.getInstance();
    switch (call.method) {
      case 'sync': {
        const id = (call.argument('id') as string | null) ?? '';
        const visible = call.argument('visible') === true;
        const x = (call.argument('x') as number | null) ?? 0;
        const y = (call.argument('y') as number | null) ?? 0;
        const width = (call.argument('width') as number | null) ?? 0;
        const height = (call.argument('height') as number | null) ?? 0;
        const fontSize = (call.argument('fontSize') as number | null) ?? 15;
        const iconSize = (call.argument('iconSize') as number | null) ?? 16;
        const fontColor = call.argument('fontColor') as number | null;
        const bgColor = call.argument('bgColor') as number | null;
        const fontKey = (call.argument('fontFamily') as string | null) ?? 'system';
        const rawClientLabel = call.argument('label') as string | null;
        const clientLabel = typeof rawClientLabel === 'string' && rawClientLabel.trim().length > 0
          ? rawClientLabel.trim()
          : null;
        const nativeLabel = clientLabel !== null
          ? (this.labelProvider?.getPasteLabel() ?? DEFAULT_PASTE_LABEL)
          : null;

        if (!coordinator.isForeground()) {
          coordinator.applyHide(null);
          result.success(nativeLabel);
          break;
        }
        if (nativeLabel !== null && clientLabel !== nativeLabel) {
          // Flutter measured with a stale/different locale label: keep PasteButton
          // unmounted until Flutter re-layouts at the true localized width.
          coordinator.applyHide(null);
          result.success(nativeLabel);
          break;
        }
        const canMount = visible && id.length > 0 && width >= 48 && height >= 32;
        const revalidateFont = !coordinator.isMountedWithFont(id, fontKey);
        const resolvedFontFamily = canMount
          ? (this.fontRegistry?.resolve(fontKey, revalidateFont) ?? DEFAULT_FONT_FAMILY)
          : DEFAULT_FONT_FAMILY;
        coordinator.applySync(
          id,
          visible,
          x,
          y,
          width,
          height,
          fontSize,
          iconSize,
          typeof fontColor === 'number' ? argbToOpaqueHex(fontColor) : DEFAULT_FONT_COLOR,
          typeof bgColor === 'number' ? argbToOpaqueHex(bgColor) : DEFAULT_BG_COLOR,
          resolvedFontFamily,
          fontKey
        );
        result.success(nativeLabel);
        break;
      }
      case 'hide': {
        const id = call.argument('id') as string | null;
        coordinator.applyHide(id);
        result.success(null);
        break;
      }
      default:
        result.notImplemented();
        break;
    }
  }
}
