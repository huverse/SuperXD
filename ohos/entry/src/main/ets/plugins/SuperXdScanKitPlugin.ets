import { nativeErrorCode } from './NativeError';
import { BusinessError } from '@kit.BasicServicesKit';
import { fileUri } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { detectBarcode, scanBarcode, scanCore } from '@kit.ScanKit';
import {
  FlutterPlugin,
  FlutterPluginBinding,
  MethodCall,
  MethodCallHandler,
  MethodChannel,
  MethodResult,
} from '@ohos/flutter_ohos';
import { SuperXdHostState } from './SuperXdHostState';

const TAG = 'SuperXdScanKit';
const CHANNEL_NAME = 'superxd/scan_kit';
const SCAN_ERROR_CANCELED = 1000500002;

/**
 * HarmonyOS native ScanKit bridge (`superxd/scan_kit`):
 * - `scan`: launches system-level ScanKit default UI (pre-granted camera, auto-zoom,
 *   dim-light flashlight prompt, album button, multi-code support).
 * - `decodeFile`: decodes QR/barcode from a local image file via `detectBarcode.decode`.
 */
export class SuperXdScanKitPlugin implements FlutterPlugin, MethodCallHandler {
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
    switch (call.method) {
      case 'scan':
        this.startScan(call, result);
        break;
      case 'decodeFile':
        this.decodeFile(call, result);
        break;
      default:
        result.notImplemented();
        break;
    }
  }

  private startScan(call: MethodCall, result: MethodResult): void {
    const context = SuperXdHostState.getInstance().getAbilityContext();
    if (context === null) {
      result.error('NO_CONTEXT', '无法启动系统扫码界面', null);
      return;
    }
    const qrOnly = call.argument('qrOnly') === true;
    const enableAlbum = call.argument('enableAlbum') !== false;
    const options: scanBarcode.ScanOptions = {
      scanTypes: qrOnly ? [scanCore.ScanType.QR_CODE] : [scanCore.ScanType.ALL],
      enableMultiMode: true,
      enableAlbum: enableAlbum,
    };
    try {
      scanBarcode.startScanForResult(context, options).then((scanResult: scanBarcode.ScanResult) => {
        const value = scanResult?.originalValue ?? '';
        result.success(value.length > 0 ? value : null);
      }).catch((err: BusinessError) => {
        if (err.code === SCAN_ERROR_CANCELED) {
          result.success(null);
          return;
        }
        hilog.warn(0x0000, TAG, 'startScanForResult failed code=%{public}d', err.code);
        result.error('SCAN_FAILED', err.message ?? '扫码未完成', null);
      });
    } catch (err) {
      const be = err as BusinessError;
      if (be.code === SCAN_ERROR_CANCELED) {
        result.success(null);
        return;
      }
      hilog.error(0x0000, TAG, 'startScanForResult threw code=%{public}d', nativeErrorCode(err));
      result.error('SCAN_FAILED', '无法启动系统扫码', null);
    }
  }

  private decodeFile(call: MethodCall, result: MethodResult): void {
    const rawPath = call.argument('path') as string | null;
    if (rawPath === null || rawPath.trim().length === 0) {
      result.success(null);
      return;
    }
    try {
      const uri = rawPath.startsWith('file://') ? rawPath : fileUri.getUriFromPath(rawPath);
      const inputImage: detectBarcode.InputImage = { uri: uri };
      const options: scanBarcode.ScanOptions = {
        scanTypes: [scanCore.ScanType.ALL],
        enableMultiMode: false,
      };
      detectBarcode.decode(inputImage, options).then((results: Array<scanBarcode.ScanResult>) => {
        if (!Array.isArray(results) || results.length === 0) {
          result.success(null);
          return;
        }
        for (let i = 0; i < results.length; i++) {
          const text = results[i]?.originalValue ?? '';
          if (text.length > 0) {
            result.success(text);
            return;
          }
        }
        result.success(null);
      }).catch((err: BusinessError) => {
        hilog.warn(0x0000, TAG, 'detectBarcode.decode failed code=%{public}d', err.code);
        result.success(null);
      });
    } catch (err) {
      hilog.warn(0x0000, TAG, 'decodeFile threw code=%{public}d', nativeErrorCode(err));
      result.success(null);
    }
  }
}
