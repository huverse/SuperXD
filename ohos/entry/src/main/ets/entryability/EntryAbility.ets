import { AbilityConstant, Want } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { FlutterAbility, FlutterEngine } from '@ohos/flutter_ohos';
import { GeneratedPluginRegistrant } from '../plugins/GeneratedPluginRegistrant';
import { SuperXdBackupPlugin } from '../plugins/SuperXdBackupPlugin';
import { SuperXdDiagnosticsPlugin } from '../plugins/SuperXdDiagnosticsPlugin';
import { SuperXdGlassGuardPlugin } from '../plugins/SuperXdGlassGuardPlugin';
import { SuperXdHostState } from '../plugins/SuperXdHostState';
import { SuperXdNativeUiPlugin } from '../plugins/SuperXdNativeUiPlugin';
import { SuperXdSensitiveClipboardPlugin } from '../plugins/SuperXdSensitiveClipboardPlugin';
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
