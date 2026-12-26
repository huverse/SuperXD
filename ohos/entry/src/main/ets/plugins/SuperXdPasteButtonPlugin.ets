import { BusinessError, pasteboard } from '@kit.BasicServicesKit';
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
    bgColorHex: string
  ): void {
    if (!this.foreground) {
      this.applyHide(null);
      return;
    }
    const nextMounted = id.length > 0 && visible && width >= 48 && height >= 32;
    if (this.state.id !== id || this.state.mounted !== nextMounted) {
      this.generation++;
    }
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
  private readonly onForegroundCallback = (): void => {
    SuperXdPasteButtonCoordinator.getInstance().setForeground(true);
  };
  private readonly onBackgroundCallback = (): void => {
    SuperXdPasteButtonCoordinator.getInstance().setForeground(false);
  };

  getUniqueClassName(): string {
    return TAG;
  }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.channel = new MethodChannel(binding.getBinaryMessenger(), CHANNEL_NAME);
    this.channel.setMethodCallHandler(this);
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
          typeof bgColor === 'number' ? argbToOpaqueHex(bgColor) : DEFAULT_BG_COLOR
        );
        result.success(null);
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
