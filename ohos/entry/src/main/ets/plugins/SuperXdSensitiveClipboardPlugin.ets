import { nativeErrorCode } from './NativeError';
import { pasteboard } from '@kit.BasicServicesKit';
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

const TAG = 'SuperXdSensitiveClipboard';
const CHANNEL_NAME = 'superxd/sensitive_clipboard';

/**
 * Local-device-only clipboard copy with timed auto-clear for sensitive tokens
 * (recovery codes, etc.): sets ShareOption.LOCALDEVICE to prevent cross-device
 * SuperHub sync and clears after clearAfterMs only if unchanged.
 */
export class SuperXdSensitiveClipboardPlugin implements FlutterPlugin, MethodCallHandler {
  private channel: MethodChannel | null = null;
  private pendingText: string | null = null;
  private deadlineMs: number = 0;
  private timerId: number = -1;
  private readonly onForegroundCallback = (): void => {
    this.clearIfDue();
  };

  getUniqueClassName(): string {
    return TAG;
  }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.channel = new MethodChannel(binding.getBinaryMessenger(), CHANNEL_NAME);
    this.channel.setMethodCallHandler(this);
    SuperXdHostState.getInstance().addForegroundListener(this.onForegroundCallback);
  }

  onDetachedFromEngine(_binding: FlutterPluginBinding): void {
    SuperXdHostState.getInstance().removeForegroundListener(this.onForegroundCallback);
    this.cancelTimer();
    this.pendingText = null;
    this.channel?.setMethodCallHandler(null);
    this.channel = null;
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    if (call.method !== 'copy') {
      result.notImplemented();
      return;
    }
    const text = call.argument('text') as string | null;
    const clearAfterMs = call.argument('clearAfterMs') as number | null;
    if (text === null || clearAfterMs === null || clearAfterMs <= 0) {
      result.error('BAD_ARGUMENTS', '参数不完整', null);
      return;
    }
    try {
      const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text);
      const prop = data.getProperty();
      prop.shareOption = pasteboard.ShareOption.LOCALDEVICE;
      data.setProperty(prop);
      const board = pasteboard.getSystemPasteboard();
      board.setDataSync(data);

      this.pendingText = text;
      this.deadlineMs = Date.now() + clearAfterMs;
      this.cancelTimer();
      this.timerId = setTimeout(() => {
        this.timerId = -1;
        this.clearIfDue();
      }, clearAfterMs);
      result.success(null);
    } catch (err) {
      hilog.error(0x0000, TAG, 'copy failed code=%{public}d', nativeErrorCode(err));
      result.error('SENSITIVE_CLIPBOARD', '复制没有完成', null);
    }
  }

  clearIfDue(): void {
    const expected = this.pendingText;
    if (expected === null || Date.now() < this.deadlineMs) {
      return;
    }
    if (!SuperXdHostState.getInstance().isForeground()) {
      return;
    }
    this.pendingText = null;
    try {
      const board = pasteboard.getSystemPasteboard();
      if (!board.hasDataSync()) {
        return;
      }
      const current = board.getDataSync().getPrimaryText();
      if (current === expected) {
        board.clearDataSync();
      }
    } catch (err) {
      hilog.warn(0x0000, TAG, 'clearIfDue skipped code=%{public}d', nativeErrorCode(err));
    }
  }

  private cancelTimer(): void {
    if (this.timerId !== -1) {
      clearTimeout(this.timerId);
      this.timerId = -1;
    }
  }
}
