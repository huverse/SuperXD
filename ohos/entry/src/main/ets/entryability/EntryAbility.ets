import { AbilityConstant, Want } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { FlutterAbility, FlutterEngine } from '@ohos/flutter_ohos';
import { GeneratedPluginRegistrant } from '../plugins/GeneratedPluginRegistrant';
import { SuperXdAntiPeepPlugin } from '../plugins/SuperXdAntiPeepPlugin';
import { SuperXdBackupPlugin } from '../plugins/SuperXdBackupPlugin';
import { SuperXdCalendarExportPlugin } from '../plugins/SuperXdCalendarExportPlugin';
import { SuperXdChaoxingDevicePlugin } from '../plugins/SuperXdChaoxingDevicePlugin';
import { SuperXdDiagnosticsPlugin } from '../plugins/SuperXdDiagnosticsPlugin';
import { SuperXdGlassGuardPlugin } from '../plugins/SuperXdGlassGuardPlugin';
import { SuperXdHostState } from '../plugins/SuperXdHostState';
import { SuperXdLocationPlugin } from '../plugins/SuperXdLocationPlugin';
import { SuperXdNativeUiPlugin } from '../plugins/SuperXdNativeUiPlugin';
import { SuperXdReminderPlugin } from '../plugins/SuperXdReminderPlugin';
import { SuperXdScanKitPlugin } from '../plugins/SuperXdScanKitPlugin';
import { SuperXdSensitiveClipboardPlugin } from '../plugins/SuperXdSensitiveClipboardPlugin';
import { SuperXdSharePlugin } from '../plugins/SuperXdSharePlugin';
import { SuperXdSmartReachPlugin } from '../plugins/SuperXdSmartReachPlugin';
import { SuperXdTabBarPlugin } from '../plugins/SuperXdTabBarPlugin';
import { SuperXdToolboxFilesPlugin } from '../plugins/SuperXdToolboxFilesPlugin';

export default class EntryAbility extends FlutterAbility {
  private nativeUiPlugin: SuperXdNativeUiPlugin | null = null;

  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    SuperXdHostState.getInstance().setAbilityContext(this.context);
    SuperXdDiagnosticsPlugin.installWatcher(this.context);
    super.onCreate(want, launchParam);
  }

  configureFlutterEngine(flutterEngine: FlutterEngine): void {
    super.configureFlutterEngine(flutterEngine);
    GeneratedPluginRegistrant.registerWith(flutterEngine);
    const plugins = flutterEngine.getPlugins();
    if (plugins !== null) {
      this.nativeUiPlugin = new SuperXdNativeUiPlugin();
      plugins.add(this.nativeUiPlugin);
      plugins.add(new SuperXdDiagnosticsPlugin());
      plugins.add(new SuperXdGlassGuardPlugin());
      plugins.add(new SuperXdSensitiveClipboardPlugin());
      plugins.add(new SuperXdToolboxFilesPlugin());
      plugins.add(new SuperXdBackupPlugin());
      plugins.add(new SuperXdSmartReachPlugin());
      plugins.add(new SuperXdTabBarPlugin());
      plugins.add(new SuperXdScanKitPlugin());
      plugins.add(new SuperXdSharePlugin());
      plugins.add(new SuperXdCalendarExportPlugin());
      plugins.add(new SuperXdLocationPlugin());
      plugins.add(new SuperXdChaoxingDevicePlugin());
      plugins.add(new SuperXdAntiPeepPlugin());
      plugins.add(new SuperXdReminderPlugin());
    }
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    super.onWindowStageCreate(windowStage);
    try {
      SuperXdHostState.getInstance().setMainWindow(windowStage.getMainWindowSync());
    } catch (_) {
    }
  }

  onWindowStageDestroy(): void {
    SuperXdHostState.getInstance().setMainWindow(null);
    super.onWindowStageDestroy();
  }

  onForeground(): void {
    super.onForeground();
    SuperXdHostState.getInstance().setForeground(true);
    this.nativeUiPlugin?.notifySurfaceWake();
  }

  onBackground(): void {
    SuperXdHostState.getInstance().setForeground(false);
    super.onBackground();
  }

  onDestroy(): void {
    SuperXdHostState.getInstance().setMainWindow(null);
    SuperXdHostState.getInstance().setAbilityContext(null);
    super.onDestroy();
  }
}
