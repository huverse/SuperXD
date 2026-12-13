import { SHARE_TYPE } from './SuperXdRequestsPlugin';
import { nativeErrorCode } from './NativeError';
import { uniformTypeDescriptor as utd } from '@kit.ArkData';
import { BusinessError } from '@kit.BasicServicesKit';
import { fileUri } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { harmonyShare, systemShare } from '@kit.ShareKit';
import {
  FlutterPlugin,
  FlutterPluginBinding,
  MethodCall,
  MethodCallHandler,
  MethodChannel,
  MethodResult,
} from '@ohos/flutter_ohos';
import { SuperXdHostState } from './SuperXdHostState';

const TAG = 'SuperXdShare';
const CHANNEL_NAME = 'superxd/share_kit';

interface SharePayload {
  expiresAt: number;
  kind: string;
  title: string;
  description: string;
  content: string;
  path: string;
  mimeType: string;
  thumbnailPath: string;
}

function resolveUtd(payload: SharePayload): string {
  if (payload.kind === 'link') {
    return utd.UniformDataType.HYPERLINK;
  }
  if (payload.kind === 'text' && /^SXD1[CFN]:/.test(payload.content)) return SHARE_TYPE;
  if (payload.kind === 'text') {
    return utd.UniformDataType.PLAIN_TEXT;
  }
  if (payload.mimeType.length > 0) {
    try {
      const byMime = utd.getUniformDataTypeByMIMEType(payload.mimeType);
      if (byMime && byMime.length > 0) {
        return byMime;
      }
    } catch (_) {
    }
  }
  const dot = payload.path.lastIndexOf('.');
  if (dot >= 0 && dot < payload.path.length - 1) {
    const ext = payload.path.substring(dot);
    try {
      const byExt = utd.getUniformDataTypeByFilenameExtension(ext);
      if (byExt && byExt.length > 0) {
        return byExt;
      }
    } catch (_) {
    }
  }
  return utd.UniformDataType.FILE;
}

function buildSharedData(payload: SharePayload): systemShare.SharedData | null {
  const dataType = resolveUtd(payload);
  const record: systemShare.SharedRecord = {
    utd: dataType,
    title: payload.title.length > 0 ? payload.title : undefined,
    description: payload.description.length > 0 ? payload.description : undefined,
  };
  if (payload.kind === 'file') {
    if (payload.path.length === 0) {
      return null;
    }
    record.uri = payload.path.startsWith('file://') ? payload.path : fileUri.getUriFromPath(payload.path);
  } else {
    if (payload.content.length === 0) {
      return null;
    }
    record.content = payload.content;
  }
  if (payload.thumbnailPath.length > 0) {
    record.thumbnailUri = payload.thumbnailPath.startsWith('file://')
      ? payload.thumbnailPath
      : fileUri.getUriFromPath(payload.thumbnailPath);
  }
  return new systemShare.SharedData(record);
}

/**
 * HarmonyOS native ShareKit bridge (`superxd/share_kit`):
 * - `setKnockPayload` / `clearKnockPayload`: registers/unregisters Huawei Share
 *   Knock-to-Share (`knockShare`) and Air-Gesture Share (`gesturesShare`) strictly
 *   while an eligible page is in foreground; auto-unregisters on background.
 * - `share`: opens the native HarmonyOS `systemShare.ShareController` sheet.
 */
export class SuperXdSharePlugin implements FlutterPlugin, MethodCallHandler {
  private channel: MethodChannel | null = null;
  private activePayload: SharePayload | null = null;
  private knock: boolean = false;
  private gesture: boolean = false;
  private trigger: ((target: harmonyShare.SharableTarget) => void) | null = null;

  private currentPayload(): SharePayload | null {
    const payload = this.activePayload;
    if (payload && payload.expiresAt > 0 && Date.now() >= payload.expiresAt) {
      this.activePayload = null;
      this.unregisterHarmonyShare();
      return null;
    }
    return payload;
  }

  private readonly onShareTriggered = (target: harmonyShare.SharableTarget): void => {
    const payload = this.currentPayload();
    if (!SuperXdHostState.getInstance().isForeground() || payload === null) {
      return;
    }
    const data = buildSharedData(payload);
    if (data === null) {
      return;
    }
    try {
      target.share(data).catch((err: BusinessError) => {
        hilog.warn(0x0000, TAG, 'harmonyShare target.share failed code=%{public}d', err.code);
      });
    } catch (err) {
      hilog.warn(0x0000, TAG, 'harmonyShare target.share threw code=%{public}d', nativeErrorCode(err));
    }
  };

  private readonly onForeground = (): void => {
    if (this.currentPayload() !== null) {
      this.registerHarmonyShare();
    }
  };

  private readonly onBackground = (): void => {
    this.unregisterHarmonyShare();
  };

  getUniqueClassName(): string {
    return TAG;
  }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.channel = new MethodChannel(binding.getBinaryMessenger(), CHANNEL_NAME);
    this.channel.setMethodCallHandler(this);
    SuperXdHostState.getInstance().addForegroundListener(this.onForeground);
    SuperXdHostState.getInstance().addBackgroundListener(this.onBackground);
  }

  onDetachedFromEngine(_binding: FlutterPluginBinding): void {
    SuperXdHostState.getInstance().removeForegroundListener(this.onForeground);
    SuperXdHostState.getInstance().removeBackgroundListener(this.onBackground);
    this.activePayload = null;
    this.unregisterHarmonyShare();
    this.channel?.setMethodCallHandler(null);
    this.channel = null;
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    switch (call.method) {
      case 'isSupported':
        result.success(this.isHarmonyShareSupported());
        break;
      case 'setKnockPayload':
        this.unregisterHarmonyShare();
        this.activePayload = this.extractPayload(call);
        if (SuperXdHostState.getInstance().isForeground()) {
          this.registerHarmonyShare();
        }
        result.success(this.knock || this.gesture);
        break;
      case 'clearKnockPayload':
        this.activePayload = null;
        this.unregisterHarmonyShare();
        result.success(null);
        break;
      case 'share':
        this.openSystemShare(this.extractPayload(call), result);
        break;
      default:
        result.notImplemented();
        break;
    }
  }

  private isHarmonyShareSupported(): boolean {
    try {
      return canIUse('SystemCapability.Collaboration.HarmonyShare');
    } catch (_) {
      return false;
    }
  }

  private extractPayload(call: MethodCall): SharePayload {
    return {
      expiresAt: (call.argument('expiresAt') as number | null) ?? 0,
      kind: (call.argument('kind') as string | null) ?? 'text',
      title: (call.argument('title') as string | null) ?? '',
      description: (call.argument('description') as string | null) ?? '',
      content: (call.argument('content') as string | null) ?? '',
      path: (call.argument('path') as string | null) ?? '',
      mimeType: (call.argument('mimeType') as string | null) ?? '',
      thumbnailPath: (call.argument('thumbnailPath') as string | null) ?? '',
    };
  }

  private registerHarmonyShare(): void {
    if (this.knock || this.gesture || !this.currentPayload() || !this.isHarmonyShareSupported()) {
      return;
    }
    // 旧注册的回调不能发送刷新后的邀请。
    const trigger = (target: harmonyShare.SharableTarget): void => {
      if (this.trigger === trigger) this.onShareTriggered(target);
    };
    this.trigger = trigger;
    try {
      harmonyShare.on('knockShare', trigger);
      this.knock = true;
    } catch (err) {
      hilog.warn(0x0000, TAG, 'knockShare register failed code=%{public}d', nativeErrorCode(err));
    }
    try {
      harmonyShare.on('gesturesShare', trigger);
      this.gesture = true;
    } catch (err) {
      hilog.debug(0x0000, TAG, 'gesturesShare register skipped code=%{public}d', nativeErrorCode(err));
    }
  }

  private unregisterHarmonyShare(): void {
    const trigger = this.trigger;
    this.trigger = null;
    if (trigger === null) return;
    try {
      if (this.knock) harmonyShare.off('knockShare', trigger);
    } catch (_) {
    }
    try {
      if (this.gesture) harmonyShare.off('gesturesShare', trigger);
    } catch (_) {
    }
    this.knock = false;
    this.gesture = false;
  }

  private openSystemShare(payload: SharePayload, result: MethodResult): void {
    const context = SuperXdHostState.getInstance().getAbilityContext();
    if (context === null) {
      result.error('NO_CONTEXT', '无法打开系统分享面板', null);
      return;
    }
    const data = buildSharedData(payload);
    if (data === null) {
      result.error('BAD_ARGUMENTS', '分享内容为空', null);
      return;
    }
    try {
      const controller = new systemShare.ShareController(data);
      const options: systemShare.ShareControllerOptions = {
        previewMode: systemShare.SharePreviewMode.DEFAULT,
        selectionMode: systemShare.SelectionMode.SINGLE,
      };
      controller.show(context, options).then(() => {
        result.success(true);
      }).catch((err: BusinessError) => {
        hilog.warn(0x0000, TAG, 'ShareController.show failed code=%{public}d', err.code);
        result.success(false);
      });
    } catch (err) {
      hilog.error(0x0000, TAG, 'openSystemShare threw code=%{public}d', nativeErrorCode(err));
      result.success(false);
    }
  }
}
