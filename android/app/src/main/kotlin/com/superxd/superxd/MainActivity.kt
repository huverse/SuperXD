package com.superxd.superxd

import android.content.Context
import android.content.Intent
import android.content.res.Configuration
import android.os.Build
import android.os.Bundle
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec

class MainActivity : FlutterActivity() {
    private var toolboxFiles: ToolboxFileExporter? = null
    private var glassGuard: GlassGuard? = null
    private var chaoxingDevice: ChaoxingDeviceChannel? = null
    private var shortcuts: AppShortcuts? = null
    private var shortcutChannel: MethodChannel? = null
    private var powerSave: PowerSaveChannel? = null
    private var sensitiveClipboard: SensitiveClipboard? = null
    private var pangguaiCaptcha: PangguaiCaptcha? = null
    private var ambientLight: AmbientLight? = null
    private var resumeSurfaceGuard: ResumeSurfaceGuard? = null
    private val mangaOAuth = MangaOAuthBridge(this)
    private var forwardedOAuth = false
    private var mangaChallenge: MangaChallengeBridge? = null
    private var animeResolve: AnimeMediaResolveBridge? = null
    private val animeCast = AnimeCastBridge(this)
    private var mangaFiles: MangaFilePicker? = null
    private var mangaStorage: MangaExternalStorage? = null

    // 系统启动图（Android 12 起由系统画，图标设成透明、只有底色，见 res/values-v31/styles.xml）在 Flutter 画出第一帧时短淡出，迅速露出下面的开屏画作（lib/page/painting_splash.dart）。
    override fun onCreate(savedInstanceState: Bundle?) {
        forwardedOAuth = mangaOAuth.receiveLaunch(intent)
        super.onCreate(savedInstanceState)
        if (forwardedOAuth) {
            finish()
            return
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            splashScreen.setOnExitAnimationListener { view ->
                view.animate().alpha(0f).setDuration(100L).withEndAction { view.remove() }.start()
            }
        }
    }

    // 默认 FlutterActivity 在 onCreate 期间就会运行 Dart。转交回调的临时宿主只用未启动、
    // 无插件的引擎，在 onStart 前结束，避免第二个入口开库或回收使用中的阅读缓存。
    override fun provideFlutterEngine(context: Context): FlutterEngine? =
        if (forwardedOAuth) FlutterEngine(context, null, false) else super.provideFlutterEngine(context)

    override fun shouldDestroyEngineWithHost(): Boolean = forwardedOAuth || super.shouldDestroyEngineWithHost()

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        if (forwardedOAuth) return
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        mangaOAuth.attach(messenger)
        mangaChallenge = MangaChallengeBridge(this)
        MethodChannel(messenger, "superxd/manga_challenge")
            .setMethodCallHandler(mangaChallenge)
        val animeResolveChannel = MethodChannel(messenger, "superxd/anime_resolve")
        animeResolve = AnimeMediaResolveBridge(this, animeResolveChannel)
        animeResolveChannel.setMethodCallHandler(animeResolve)
        MethodChannel(messenger, "superxd/anime_cast")
            .setMethodCallHandler(animeCast)
        mangaFiles = MangaFilePicker(this)
        MethodChannel(messenger, "superxd/manga_files")
            .setMethodCallHandler(mangaFiles)
        mangaStorage = MangaExternalStorage(this)
        MethodChannel(messenger, "superxd/manga_storage")
            .setMethodCallHandler(mangaStorage)
        toolboxFiles = ToolboxFileExporter(this)
        MethodChannel(messenger, "superxd/toolbox_files")
            .setMethodCallHandler(toolboxFiles)
        glassGuard = GlassGuard(this)
        MethodChannel(messenger, "superxd/glass", StandardMethodCodec.INSTANCE, messenger.makeBackgroundTaskQueue())
            .setMethodCallHandler(glassGuard)
        MethodChannel(messenger, "superxd/calendar_export")
            .setMethodCallHandler(CalendarExporter(this))
        MethodChannel(messenger, "superxd/course_widget", StandardMethodCodec.INSTANCE, messenger.makeBackgroundTaskQueue())
            .setMethodCallHandler(CourseWidgetChannel(applicationContext))
        MethodChannel(messenger, "superxd/course_live", StandardMethodCodec.INSTANCE, messenger.makeBackgroundTaskQueue())
            .setMethodCallHandler(CourseLiveChannel(this))
        MethodChannel(messenger, "superxd/app_update")
            .setMethodCallHandler(AppUpdateInstaller(this))
        chaoxingDevice = ChaoxingDeviceChannel(applicationContext)
        MethodChannel(messenger, "superxd/chaoxing_device")
            .setMethodCallHandler(chaoxingDevice)
        MethodChannel(messenger, "superxd/location_settings")
            .setMethodCallHandler(LocationSettingsChannel(this))
        // 胖乖生活取一次当前位置（见 DeviceLocation.kt）与登录前的人机验证（见 PangguaiCaptcha.kt）。
        MethodChannel(messenger, "superxd/location")
            .setMethodCallHandler(DeviceLocation(applicationContext))
        pangguaiCaptcha = PangguaiCaptcha(this)
        MethodChannel(messenger, "superxd/pangguai_captcha")
            .setMethodCallHandler(pangguaiCaptcha)
        // 住理生活蓝牙连上设备后调高连接优先级（见 ZhuliBleBoost.kt）。
        MethodChannel(messenger, "superxd/zhuli_ble")
            .setMethodCallHandler(ZhuliBleBoost(flutterEngine))
        // 扫码页判断环境暗不暗（见 AmbientLight.kt）。
        ambientLight = AmbientLight(applicationContext)
        EventChannel(messenger, "superxd/ambient_light").setStreamHandler(ambientLight)
        sensitiveClipboard = SensitiveClipboard(this)
        MethodChannel(messenger, "superxd/sensitive_clipboard")
            .setMethodCallHandler(sensitiveClipboard)
        // 快捷入口：冷启动带来的入口 id 先记下，Dart 启动时来取；发布图标（解码 PNG、跨进程交给 ShortcutManager）走后台队列，不占主线程。
        shortcuts = AppShortcuts(this).also { it.pending = it.launched(intent) }
        shortcutChannel = MethodChannel(messenger, "superxd/app_shortcuts", StandardMethodCodec.INSTANCE, messenger.makeBackgroundTaskQueue())
            .apply { setMethodCallHandler(shortcuts) }
        // 启动时人人都调一次：查系统记录（跨进程）、读 ANR 堆栈文件，放后台线程，不占主线程（主线程卡住会推迟出帧）。
        MethodChannel(messenger, "superxd/diagnostics", StandardMethodCodec.INSTANCE, messenger.makeBackgroundTaskQueue())
            .setMethodCallHandler(ProcessExitReasons(applicationContext))
        // 同 iOS 的系统界面通道 superxd/native_ui：安卓上承载省电模式同步与熄屏/后台恢复时的 Surface 唤醒信号。
        val nativeUi = MethodChannel(messenger, "superxd/native_ui")
        val power = PowerSaveChannel(this, nativeUi)
        powerSave = power
        val guard = ResumeSurfaceGuard(this).also { it.attach(flutterEngine, nativeUi) }
        resumeSurfaceGuard = guard
        nativeUi.setMethodCallHandler { call, result ->
            if (call.method == "setPrivacyMode") {
                val enabled = (call.arguments as? Map<*, *>)?.get("enabled") as? Boolean
                if (enabled == null) {
                    result.error("INVALID_ARGUMENT", "enabled", null)
                } else {
                    guard.setPrivacyMode(enabled)
                    result.success(null)
                }
            } else {
                power.onMethodCall(call, result)
            }
        }
    }

    override fun onStart() {
        super.onStart()
        resumeSurfaceGuard?.onStart()
    }

    override fun onResume() {
        super.onResume()
        animeResolve?.onResume()
        animeCast.onResume()
        mangaOAuth.markActive()
        resumeSurfaceGuard?.onResume()
    }

    override fun onPause() {
        animeResolve?.onPause()
        animeCast.onPause()
        // 须在 super.onPause() 前发起异步尾帧抓取，确保 Surface 仍存活。
        resumeSurfaceGuard?.onPause()
        super.onPause()
    }

    override fun onStop() {
        super.onStop()
        resumeSurfaceGuard?.onStop()
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        resumeSurfaceGuard?.onConfigurationChanged()
    }

    // 应用在后台时点了快捷入口：界面不重建，把入口 id 交给 Dart 跳过去。
    override fun onNewIntent(intent: Intent) {
        if (mangaOAuth.consume(intent)) return
        super.onNewIntent(intent)
        shortcuts?.launched(intent)?.let { shortcutChannel?.invokeMethod("launch", it) }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (mangaChallenge?.onResult(requestCode, resultCode, data) == true) return
        if (animeResolve?.onActivityResult(requestCode, resultCode, data) == true) return
        if (mangaFiles?.onResult(requestCode, resultCode, data) == true) return
        if (mangaStorage?.onResult(requestCode, resultCode, data) == true) return
        super.onActivityResult(requestCode, resultCode, data)
    }

    // 复制的恢复码到点时应用在后台、读不到剪贴板：拿回焦点时再看一次要不要清（见 SensitiveClipboard.kt）。
    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) sensitiveClipboard?.clearIfDue()
        resumeSurfaceGuard?.onWindowFocusChanged(hasFocus)
    }

    override fun onDestroy() {
        mangaOAuth.close()
        mangaChallenge?.close()
        animeResolve?.close()
        animeCast.onPause()
        mangaFiles?.close()
        mangaStorage?.close()
        resumeSurfaceGuard?.close()
        ambientLight?.close()
        sensitiveClipboard?.close()
        toolboxFiles?.close()
        glassGuard?.close()
        chaoxingDevice?.close()
        powerSave?.close()
        pangguaiCaptcha?.close()
        super.onDestroy()
    }
}
