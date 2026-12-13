import { nativeErrorCode } from './NativeError';
import { Want, wantConstant } from '@kit.AbilityKit';
import { uniformTypeDescriptor as utd } from '@kit.ArkData';
import { BusinessError } from '@kit.BasicServicesKit';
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

/**
 * HarmonyOS calendar `.ics` export bridge (`superxd/calendar_export`):
 * Opens the exported `.ics` file directly in the system Calendar app via `viewData`,
 * falling back cleanly to HarmonyOS native `systemShare.ShareController`.
 */
export class SuperXdCalendarExportPlugin implements FlutterPlugin, MethodCallHandler {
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
