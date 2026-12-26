import { deviceInfo } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  FlutterEngine,
  FlutterPlugin,
  FlutterPluginBinding,
  MethodCall,
  MethodCallHandler,
  MethodChannel,
  MethodResult,
} from '@ohos/flutter_ohos';

const TAG = 'SuperXdTabBar';
const CHANNEL_NAME = 'superxd/tab_bar';
const DEFAULT_TINT_HEX = '#4C8DF6';
const DEFAULT_DOT_COLOR_HEX = '#E53935';

export interface SuperXdTabItemSpec {
  title: string;
  symbol: string;
  selectedSymbol: string;
  badge: number;
  dot: boolean;
  dotColorHex: string;
}

export interface SuperXdTabBarSnapshot {
  mounted: boolean;
  selected: number;
  tintHex: string;
  items: Array<SuperXdTabItemSpec>;
  shift: number;
  cover: number;
  visible: boolean;
  interactive: boolean;
  opacity: number;
  explicitOpacity: boolean;
  supportsFloatingHds: boolean;
}

export type SuperXdTabBarObserver = (snapshot: SuperXdTabBarSnapshot) => void;

function argbToHex(argb: number): string {
  const rgb = (argb & 0x00FFFFFF) >>> 0;
  return `#${rgb.toString(16).padStart(6, '0').toUpperCase()}`;
}

export function resolveSelectedSymbolName(symbol: string, selectedSymbol: string): string {
  if (selectedSymbol !== symbol) {
    return selectedSymbol;
  }
  switch (symbol) {
    case 'calendar':
      return 'calendar.fill';
    case 'square.grid.2x2':
      return 'square.grid.2x2.fill';
    case 'message':
      return 'message.fill';
    case 'person':
      return 'person.fill';
    case 'books.vertical':
      return 'books.vertical.fill';
    case 'bell':
      return 'bell.fill';
    case 'clock.arrow.circlepath':
      return 'clock.arrow.circlepath.fill';
    case 'safari':
      return 'safari.fill';
    case 'heart':
      return 'heart.fill';
    case 'ellipsis':
      return 'ellipsis.fill';
    default:
      return selectedSymbol;
  }
}

export function resolveTabSymbol(symbolName: string): Resource {
  switch (symbolName) {
    case 'calendar':
      return $r('sys.symbol.calendar');
    case 'calendar.fill':
      return $r('sys.symbol.calendar_fill');
    case 'square.grid.2x2':
      return $r('sys.symbol.square_grid_2x2');
    case 'square.grid.2x2.fill':
      return $r('sys.symbol.square_fill_grid_2x2');
    case 'message':
      return $r('sys.symbol.message');
    case 'message.fill':
      return $r('sys.symbol.message_fill');
    case 'person':
      return $r('sys.symbol.person');
    case 'person.fill':
      return $r('sys.symbol.person_fill');
    case 'books.vertical':
      return $r('sys.symbol.bookshelf');
    case 'books.vertical.fill':
      return $r('sys.symbol.books_vertical_fill');
    case 'bell':
      return $r('sys.symbol.bell');
    case 'bell.fill':
      return $r('sys.symbol.bell_fill');
    case 'clock.arrow.circlepath':
      return $r('sys.symbol.arrow_counterclockwise_clock');
    case 'clock.arrow.circlepath.fill':
      return $r('sys.symbol.arrow_counterclockwise_clock_fill');
    case 'safari':
      return $r('sys.symbol.discover');
    case 'safari.fill':
      return $r('sys.symbol.discover_fill');
    case 'heart':
      return $r('sys.symbol.heart');
    case 'heart.fill':
      return $r('sys.symbol.heart_fill');
    case 'ellipsis':
      return $r('sys.symbol.more');
    case 'ellipsis.fill':
      return $r('sys.symbol.more_fill');
    default:
      return $r('sys.symbol.calendar');
  }
}

/**
 * Shared state hub between Flutter `superxd/tab_bar` MethodChannel and
 * ArkUI `Index.ets` (`HdsTabs` floating immersive glass overlay).
 */
export class SuperXdTabBarCoordinator {
  private static instance: SuperXdTabBarCoordinator | null = null;
  private observer: SuperXdTabBarObserver | null = null;
  private selectCallback: ((index: number) => void) | null = null;
  private heightCallback: ((heightVp: number) => void) | null = null;
  private lastReportedHeight: number = 0;

  private state: SuperXdTabBarSnapshot = {
    mounted: false,
    selected: 0,
    tintHex: DEFAULT_TINT_HEX,
    items: [],
    shift: 0,
    cover: 100000,
    visible: false,
    interactive: false,
    opacity: 0,
    explicitOpacity: false,
    supportsFloatingHds: deviceInfo.sdkApiVersion >= 23,
  };

  static getInstance(): SuperXdTabBarCoordinator {
    if (SuperXdTabBarCoordinator.instance === null) {
      SuperXdTabBarCoordinator.instance = new SuperXdTabBarCoordinator();
    }
    return SuperXdTabBarCoordinator.instance;
  }

  getSnapshot(): SuperXdTabBarSnapshot {
    return {
      mounted: this.state.mounted,
      selected: this.state.selected,
      tintHex: this.state.tintHex,
      items: this.state.items.slice(),
      shift: this.state.shift,
      cover: this.state.cover,
      visible: this.state.visible,
      interactive: this.state.interactive,
      opacity: this.state.opacity,
      explicitOpacity: this.state.explicitOpacity,
      supportsFloatingHds: this.state.supportsFloatingHds,
    };
  }

  setObserver(observer: SuperXdTabBarObserver | null): void {
    this.observer = observer;
    if (observer !== null) {
      observer(this.getSnapshot());
    }
  }

  setCallbacks(
    onSelect: ((index: number) => void) | null,
    onHeight: ((heightVp: number) => void) | null
  ): void {
    this.selectCallback = onSelect;
    this.heightCallback = onHeight;
  }

  private itemsSignature(items: Array<SuperXdTabItemSpec>): string {
    return items.map((item: SuperXdTabItemSpec) => `${item.title ?? ''}:${item.symbol ?? ''}`).join('|');
  }

  applyShow(items: Array<SuperXdTabItemSpec>, selected: number, tintHex: string | null): void {
    if (this.itemsSignature(this.state.items) !== this.itemsSignature(items)) {
      this.lastReportedHeight = 0;
    }
    this.state.mounted = items.length > 0;
    this.state.items = items;
    this.state.selected = selected;
    if (tintHex !== null) {
      this.state.tintHex = tintHex;
    }
    this.emit();
  }

  applyGeometry(
    shift: number,
    cover: number,
    visible: boolean,
    interactive: boolean,
    opacity: number = visible ? 1 : 0,
    explicitOpacity: boolean = false
  ): void {
    this.state.shift = shift;
    this.state.cover = cover;
    this.state.visible = visible;
    this.state.interactive = interactive;
    this.state.opacity = Math.max(0, Math.min(1, opacity));
    this.state.explicitOpacity = explicitOpacity;
    this.emit();
  }

  applyHide(): void {
    this.state.mounted = false;
    this.state.visible = false;
    this.state.interactive = false;
    this.state.opacity = 0;
    this.state.explicitOpacity = false;
    this.state.items = [];
    this.lastReportedHeight = 0;
    this.emit();
  }

  dispatchSelect(index: number): void {
    this.selectCallback?.(index);
  }

  dispatchHeight(heightVp: number): void {
    if (heightVp <= 0 || Math.abs(heightVp - this.lastReportedHeight) <= 0.5) {
      return;
    }
    this.lastReportedHeight = heightVp;
    this.heightCallback?.(heightVp);
  }

  private emit(): void {
    this.observer?.(this.getSnapshot());
  }
}

/**
 * HarmonyOS 26 Native Floating Tab Bar bridge (`superxd/tab_bar`), protocol-compatible
 * with iOS `NativeGlassViews.swift` and Dart `NativeTabBar`.
 */
export class SuperXdTabBarPlugin implements FlutterPlugin, MethodCallHandler {
  private channel: MethodChannel | null = null;
  private flutterEngine: FlutterEngine | null = null;

  constructor(flutterEngine: FlutterEngine | null = null) {
    this.flutterEngine = flutterEngine;
  }

  getUniqueClassName(): string {
    return TAG;
  }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.channel = new MethodChannel(binding.getBinaryMessenger(), CHANNEL_NAME);
    this.channel.setMethodCallHandler(this);
    SuperXdTabBarCoordinator.getInstance().setCallbacks(
      (index: number) => {
        // Native HdsTabs intercepts touches above FlutterPage, so OhosTouchProcessor
        // never sees the tap and OhosVsyncVotingMgr would short-circuit to 60Hz.
        // Dispatch the standard LTPO touch-up high-frame-rate signal (auto-expires
        // in 3s, identical to FlutterView.onBackPressCallback) so the 300ms branch
        // slide runs at 120Hz while idle still drops back to power-saving rates.
        try {
          this.flutterEngine?.getFlutterNapi()?.LTPODispatchHighFrameRate();
        } catch (_) {
        }
        this.channel?.invokeMethod('select', index);
      },
      (heightVp: number) => {
        this.channel?.invokeMethod('height', heightVp);
      }
    );
  }

  onDetachedFromEngine(_binding: FlutterPluginBinding): void {
    SuperXdTabBarCoordinator.getInstance().setCallbacks(null, null);
    SuperXdTabBarCoordinator.getInstance().applyHide();
    this.channel?.setMethodCallHandler(null);
    this.channel = null;
    this.flutterEngine = null;
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    const coordinator = SuperXdTabBarCoordinator.getInstance();
    switch (call.method) {
      case 'show': {
        const rawItems = call.argument('items') as Array<Map<string, Object>> | null;
        const selected = (call.argument('selected') as number | null) ?? 0;
        const tint = call.argument('tint') as number | null;
        const items: Array<SuperXdTabItemSpec> = [];
        if (rawItems !== null && Array.isArray(rawItems)) {
          for (let i = 0; i < rawItems.length; i++) {
            const entry = rawItems[i];
            const sym = (entry.get('symbol') as string | undefined) ?? 'calendar';
            const selSym = (entry.get('selectedSymbol') as string | undefined) ?? sym;
            const dotColor = entry.get('dotColor') as number | undefined;
            items.push({
              title: (entry.get('title') as string | undefined) ?? '',
              symbol: sym,
              selectedSymbol: resolveSelectedSymbolName(sym, selSym),
              badge: (entry.get('badge') as number | undefined) ?? 0,
              dot: entry.get('dot') === true,
              dotColorHex: typeof dotColor === 'number' ? argbToHex(dotColor) : DEFAULT_DOT_COLOR_HEX,
            });
          }
        }
        coordinator.applyShow(items, selected, typeof tint === 'number' ? argbToHex(tint) : null);
        result.success(null);
        break;
      }
      case 'geometry': {
        const shift = (call.argument('shift') as number | null) ?? 0;
        const cover = (call.argument('cover') as number | null) ?? 100000;
        const visible = call.argument('visible') !== false;
        const interactive = call.argument('interactive') === true;
        const rawOpacity = call.argument('opacity') as number | null;
        const hasExplicitOpacity = typeof rawOpacity === 'number' && !Number.isNaN(rawOpacity);
        const opacity = hasExplicitOpacity ? Math.max(0, Math.min(1, rawOpacity)) : (visible ? 1 : 0);
        coordinator.applyGeometry(shift, cover, visible, interactive, opacity, hasExplicitOpacity);
        result.success(null);
        break;
      }
      case 'hide':
        coordinator.applyHide();
        result.success(null);
        break;
      default:
        hilog.debug(0x0000, TAG, 'unhandled method');
        result.notImplemented();
        break;
    }
  }
}
