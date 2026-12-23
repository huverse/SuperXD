import { SuperXdDropPlugin } from '../plugins/SuperXdDropPlugin';
import { SuperXdCaptchaPlugin } from '../plugins/SuperXdCaptchaPlugin';
import { SuperXdDownloadPlugin } from '../plugins/SuperXdDownloadPlugin';
import { SuperXdRequestsPlugin } from '../plugins/SuperXdRequestsPlugin';
import { AbilityConstant, Want } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { WindowOrientation } from '../plugins/WindowOrientation';
import { FlutterAbility, FlutterEngine, FlutterShellArgs } from '@ohos/flutter_ohos';
import { GeneratedPluginRegistrant } from '../plugins/GeneratedPluginRegistrant';
import { SuperXdAnimeMediaPlugin } from '../plugins/SuperXdAnimeMediaPlugin';
import { SuperXdAnimeCastPlugin } from '../plugins/SuperXdAnimeCastPlugin';
import { GuardedMangaChallengePlugin as SuperXdMangaChallengePlugin, SuperXdAnimeResolvePlugin } from '../plugins/SuperXdAnimeResolvePlugin';
import { SuperXdAntiPeepPlugin } from '../plugins/SuperXdAntiPeepPlugin';
import { SuperXdBackgroundSyncPlugin } from '../plugins/SuperXdBackgroundSyncPlugin';
import { SuperXdBackupPlugin } from '../plugins/SuperXdBackupPlugin';
import { SuperXdCalendarExportPlugin } from '../plugins/SuperXdCalendarExportPlugin';
import { SuperXdChaoxingDevicePlugin } from '../plugins/SuperXdChaoxingDevicePlugin';
import { SuperXdDiagnosticsPlugin } from '../plugins/SuperXdDiagnosticsPlugin';
import { SuperXdGlassGuardPlugin } from '../plugins/SuperXdGlassGuardPlugin';
import { SuperXdHostState } from '../plugins/SuperXdHostState';
import { SuperXdLiveViewPlugin } from '../plugins/SuperXdLiveViewPlugin';
import { SuperXdLocationPlugin } from '../plugins/SuperXdLocationPlugin';
import { SuperXdMangaFilesPlugin } from '../plugins/SuperXdMangaFilesPlugin';
import { SuperXdMangaOAuthPlugin } from '../plugins/SuperXdMangaOAuthPlugin';
import { SuperXdMangaStoragePlugin } from '../plugins/SuperXdMangaStoragePlugin';
import { SuperXdNativeUiPlugin } from '../plugins/SuperXdNativeUiPlugin';
import { SuperXdReminderPlugin } from '../plugins/SuperXdReminderPlugin';
import { SuperXdScanKitPlugin } from '../plugins/SuperXdScanKitPlugin';
import { SuperXdSecureStoragePlugin } from '../plugins/SuperXdSecureStoragePlugin';
import { SuperXdSensitiveClipboardPlugin } from '../plugins/SuperXdSensitiveClipboardPlugin';
import { SuperXdSharePlugin } from '../plugins/SuperXdSharePlugin';
import { SuperXdShortcutsPlugin } from '../plugins/SuperXdShortcutsPlugin';
import { SuperXdSmartReachPlugin } from '../plugins/SuperXdSmartReachPlugin';
import { SuperXdTabBarPlugin } from '../plugins/SuperXdTabBarPlugin';
import { SuperXdPasteButtonPlugin } from '../plugins/SuperXdPasteButtonPlugin';
import { SuperXdToolboxFilesPlugin } from '../plugins/SuperXdToolboxFilesPlugin';
import { SuperXdWidgetPlugin } from '../plugins/SuperXdWidgetPlugin';
import { SuperXdZhuliBlePlugin } from '../plugins/SuperXdZhuliBlePlugin';
import { SuperXdNearbyPlugin } from '../plugins/SuperXdNearbyPlugin';

export default class EntryAbility extends FlutterAbility {
  private readonly orientation: WindowOrientation = new WindowOrientation();
  private readonly mangaOAuth: SuperXdMangaOAuthPlugin = new SuperXdMangaOAuthPlugin();
  private nativeUiPlugin: SuperXdNativeUiPlugin | null = null;

  // 长文首次入场会一次上传大量中文字形。由鸿蒙 Impeller 按批量决定是否并行光栅化。
  getFlutterShellArgs(): FlutterShellArgs {
    const args = super.getFlutterShellArgs();
    args.add('--enable-glyph-raster-parallelization');
    return args;
  }

  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    SuperXdHostState.getInstance().setAbilityContext(this.context);
    SuperXdDiagnosticsPlugin.installWatcher(this.context);
    if (!this.mangaOAuth.consume(want)) {
      SuperXdRequestsPlugin.incoming(want);
      SuperXdShortcutsPlugin.handleIncomingWant(want, false);
    }
    super.onCreate(want, launchParam);
  }

  onNewWant(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    if (this.mangaOAuth.consume(want)) return;
    super.onNewWant(want, launchParam);
    SuperXdRequestsPlugin.incoming(want);
    SuperXdShortcutsPlugin.handleIncomingWant(want, true);
  }

  configureFlutterEngine(flutterEngine: FlutterEngine): void {
    super.configureFlutterEngine(flutterEngine);
    GeneratedPluginRegistrant.registerWith(flutterEngine);
    const plugins = flutterEngine.getPlugins();
    if (plugins !== null) {
      // Override upstream flutter_secure_storage_ohos with per-namespace HUKS vault isolation.
      plugins.add(new SuperXdSecureStoragePlugin());
      this.nativeUiPlugin = new SuperXdNativeUiPlugin(this.orientation);
      plugins.add(this.nativeUiPlugin);
      plugins.add(new SuperXdDiagnosticsPlugin());
      plugins.add(new SuperXdGlassGuardPlugin());
      plugins.add(new SuperXdSensitiveClipboardPlugin());
      plugins.add(new SuperXdToolboxFilesPlugin());
      plugins.add(new SuperXdBackupPlugin());
      plugins.add(new SuperXdSmartReachPlugin());
      plugins.add(new SuperXdTabBarPlugin(flutterEngine));
      plugins.add(new SuperXdPasteButtonPlugin());
      plugins.add(new SuperXdScanKitPlugin());
      plugins.add(new SuperXdSharePlugin());
      plugins.add(new SuperXdRequestsPlugin());
      plugins.add(new SuperXdDropPlugin());
      plugins.add(new SuperXdDownloadPlugin());
      plugins.add(new SuperXdCaptchaPlugin());
      plugins.add(this.mangaOAuth);
      plugins.add(new SuperXdMangaChallengePlugin());
      plugins.add(new SuperXdAnimeResolvePlugin());
      plugins.add(new SuperXdAnimeMediaPlugin());
      plugins.add(new SuperXdAnimeCastPlugin());
      plugins.add(new SuperXdMangaFilesPlugin());
      plugins.add(new SuperXdMangaStoragePlugin());
      plugins.add(new SuperXdCalendarExportPlugin());
      plugins.add(new SuperXdLocationPlugin());
      plugins.add(new SuperXdChaoxingDevicePlugin());
      plugins.add(new SuperXdAntiPeepPlugin());
      plugins.add(new SuperXdReminderPlugin());
      plugins.add(new SuperXdWidgetPlugin());
      plugins.add(new SuperXdShortcutsPlugin());
      plugins.add(new SuperXdLiveViewPlugin());
      plugins.add(new SuperXdBackgroundSyncPlugin());
      plugins.add(new SuperXdZhuliBlePlugin());
      plugins.add(new SuperXdNearbyPlugin());
    }
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    super.onWindowStageCreate(windowStage);
    try {
      const main = windowStage.getMainWindowSync();
      SuperXdHostState.getInstance().setMainWindow(main);
      this.orientation.attach(main);
    } catch (_) {
    }
  }

  onWindowStageDestroy(): void {
    this.orientation.attach(null);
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
    this.orientation.attach(null);
    SuperXdHostState.getInstance().setMainWindow(null);
    SuperXdHostState.getInstance().setAbilityContext(null);
    super.onDestroy();
  }
}
