import { nativeErrorCode } from './NativeError';
import { bundleManager, common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { image } from '@kit.ImageKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  FlutterPlugin,
  FlutterPluginBinding,
  MethodCall,
  MethodCallHandler,
  MethodChannel,
  MethodResult,
} from '@ohos/flutter_ohos';
import { SuperXdDiagnosticsPlugin } from './SuperXdDiagnosticsPlugin';
import { SuperXdHostState } from './SuperXdHostState';

const TAG = 'SuperXdGlassGuard';
const CHANNEL_NAME = 'superxd/glass';
const PREFS_NAME = 'superxd_glass_guard';
const KEY_USED_FULL = 'used_full';
const KEY_USED_FULL_TS = 'used_full_ts';
const KEY_CAPPED_VERSION = 'capped_version';

/**
 * Runtime guard & display self-check for SuperXD glass rendering on HarmonyOS
 * (channel `superxd/glass`, mirroring Android GlassGuard.kt).
 */
export class SuperXdGlassGuardPlugin implements FlutterPlugin, MethodCallHandler {
  private channel: MethodChannel | null = null;
  private context: common.Context | null = null;

  getUniqueClassName(): string {
    return TAG;
  }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.context = binding.getApplicationContext();
    this.channel = new MethodChannel(binding.getBinaryMessenger(), CHANNEL_NAME);
    this.channel.setMethodCallHandler(this);
  }

  onDetachedFromEngine(_binding: FlutterPluginBinding): void {
    this.channel?.setMethodCallHandler(null);
    this.channel = null;
    this.context = null;
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    switch (call.method) {
      case 'guard':
        result.success(this.isCapped());
        break;
      case 'markFull':
        this.markFull();
        result.success(null);
        break;
      case 'retry':
        this.clearCap();
        result.success(null);
        break;
      case 'probe':
        this.probe(call, result);
        break;
      default:
        result.notImplemented();
        break;
    }
  }

  private getVersionCode(): number {
    try {
      const info = bundleManager.getBundleInfoForSelfSync(bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT);
      return info.versionCode;
    } catch (_) {
      return 0;
    }
  }

  private isCapped(): boolean {
    if (this.context === null) {
      return false;
    }
    try {
      const store = preferences.getPreferencesSync(this.context, { name: PREFS_NAME });
      const version = this.getVersionCode();
      const usedFull = store.getSync(KEY_USED_FULL, false) as boolean;
      const usedFullTs = store.getSync(KEY_USED_FULL_TS, 0) as number;
      const failed = usedFull && SuperXdDiagnosticsPlugin.hasAbnormalExitSince(usedFullTs);
      store.deleteSync(KEY_USED_FULL);
      store.deleteSync(KEY_USED_FULL_TS);
      if (failed) {
        store.putSync(KEY_CAPPED_VERSION, version);
        hilog.warn(0x0000, TAG, 'action=cap version=%{public}d', version);
      }
      store.flushSync();
      const cappedVersion = store.getSync(KEY_CAPPED_VERSION, -1) as number;
      return cappedVersion === version;
    } catch (err) {
      hilog.warn(0x0000, TAG, 'guard check failed code=%{public}d', nativeErrorCode(err));
      return false;
    }
  }

  private markFull(): void {
    if (this.context === null) {
      return;
    }
    try {
      const store = preferences.getPreferencesSync(this.context, { name: PREFS_NAME });
      store.putSync(KEY_USED_FULL, true);
      store.putSync(KEY_USED_FULL_TS, Date.now());
      store.flushSync();
    } catch (_) {
    }
  }

  private clearCap(): void {
    if (this.context === null) {
      return;
    }
    try {
      const store = preferences.getPreferencesSync(this.context, { name: PREFS_NAME });
      store.deleteSync(KEY_CAPPED_VERSION);
      store.flushSync();
      hilog.info(0x0000, TAG, 'action=retry');
    } catch (_) {
    }
  }

  private probe(call: MethodCall, result: MethodResult): void {
    const win = SuperXdHostState.getInstance().getMainWindow();
    const left = call.argument('left') as number | null;
    const top = call.argument('top') as number | null;
    const width = call.argument('width') as number | null;
    const height = call.argument('height') as number | null;
    if (win === null || left === null || top === null || width === null || height === null || width <= 0 || height <= 0) {
      result.success(null);
      return;
    }
    win.snapshot().then((pixelMap: image.PixelMap) => {
      try {
        const info = pixelMap.getImageInfoSync();
        const imgW = info.size.width;
        const imgH = info.size.height;
        const x0 = Math.max(0, Math.min(imgW, Math.trunc(left)));
        const y0 = Math.max(0, Math.min(imgH, Math.trunc(top)));
        const x1 = Math.max(x0, Math.min(imgW, Math.trunc(left + width)));
        const y1 = Math.max(y0, Math.min(imgH, Math.trunc(top + height)));
        const w = x1 - x0;
        const h = y1 - y0;
        if (w <= 0 || h <= 0) {
          pixelMap.release();
          result.success(null);
          return;
        }
        const byteCount = w * h * 4;
        const buffer = new ArrayBuffer(byteCount);
        const area: image.PositionArea = {
          pixels: buffer,
          offset: 0,
          stride: w * 4,
          region: { x: x0, y: y0, size: { width: w, height: h } },
        };
        pixelMap.readPixelsSync(area);
        pixelMap.release();
        const bytes = new Uint8Array(buffer);
        let dark = 0;
        let total = 0;
        const step = 4;
        for (let y = 0; y < h; y += step) {
          for (let x = 0; x < w; x += step) {
            const off = (y * w + x) * 4;
            if (bytes[off] <= 12 && bytes[off + 1] <= 12 && bytes[off + 2] <= 12) {
              dark++;
            }
            total++;
          }
        }
        result.success(total === 0 ? 0.0 : dark / total);
      } catch (err) {
        hilog.warn(0x0000, TAG, 'probe read failed code=%{public}d', nativeErrorCode(err));
        try {
          pixelMap.release();
        } catch (_) {
        }
        result.success(null);
      }
    }).catch((err: Object) => {
      hilog.warn(0x0000, TAG, 'probe snapshot failed code=%{public}d', nativeErrorCode(err));
      result.success(null);
    });
  }
}
