package com.superxd.superxd

import android.annotation.SuppressLint
import android.app.Activity
import android.app.Application
import android.app.Dialog
import android.app.Service
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.hardware.display.DisplayManager
import android.net.DnsResolver
import android.os.Bundle
import android.os.CancellationSignal
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.Message
import android.os.Messenger
import android.os.Process
import android.os.SharedMemory
import android.os.SystemClock
import android.system.OsConstants
import android.view.SurfaceControlViewHost
import android.view.SurfaceView
import android.view.View
import android.view.ViewGroup
import android.view.Window
import android.view.WindowManager
import android.webkit.ConsoleMessage
import android.webkit.CookieManager
import android.webkit.JsPromptResult
import android.webkit.JsResult
import android.webkit.RenderProcessGoneDetail
import android.webkit.ServiceWorkerController
import android.webkit.WebChromeClient
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.WebStorage
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.Button
import android.widget.LinearLayout
import android.widget.TextView
import androidx.webkit.ProcessGlobalConfig
import androidx.webkit.ProfileStore
import androidx.webkit.ScriptHandler
import androidx.webkit.WebMessageCompat
import androidx.webkit.WebStorageCompat
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.android.FlutterView
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.PluginRegistry
import org.json.JSONObject
import java.io.File
import java.net.InetAddress
import java.net.URI
import java.util.concurrent.CompletableFuture
import java.util.concurrent.ForkJoinPool
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

private const val START = 1
private const val CANCEL = 2
private const val RESIZE = 3
private const val PARTITION = "superxd_anime_resolve"
private const val LISTENER = "SuperXdAnime"
private const val MAX_MANIFEST = 2 * 1024 * 1024
private const val MAX_COOKIE = 8192

private val sessionPattern = Regex("[0-9a-f]{32}")
private val labelPattern = Regex("[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?")
private val privateSuffixes = setOf("localhost", "local", "internal", "lan", "localdomain", "home", "arpa", "onion")
private val encodedControl = Regex("%(?:0[0-9a-f]|1[0-9a-f]|7f|5c)", RegexOption.IGNORE_CASE)

// 与 CampusHttp 的 campusPublicAddress 对齐。仅 DNS 解析到代理软件的 fake-ip 时沿用 campusPublicPeer 约定。
private fun publicAddress(address: InetAddress, resolved: Boolean = false): Boolean {
    if (address.isAnyLocalAddress || address.isLoopbackAddress || address.isSiteLocalAddress ||
        address.isLinkLocalAddress || address.isMulticastAddress) return false
    val bytes = address.address
    val first = bytes[0].toInt() and 255
    val second = bytes[1].toInt() and 255
    if (bytes.size == 16) {
        if (resolved && first == 0xfc) return true
        // NAT64 与 IPv4 映射按嵌入地址判定，兼容仅有 IPv6 的移动网络。
        if (first == 0 && ((second == 100 && bytes[2] == 0xff.toByte() && bytes[3] == 0x9b.toByte() &&
            (4..11).all { bytes[it].toInt() == 0 }) ||
            ((1..9).all { bytes[it].toInt() == 0 } && bytes[10] == 0xff.toByte() && bytes[11] == 0xff.toByte()))) {
            return publicAddress(InetAddress.getByAddress(bytes.copyOfRange(12, 16)))
        }
        return first in 32..63
    }
    return first in 1..223 && !(first == 100 && second in 64..127) &&
        (resolved || !(first == 198 && second in 18..19))
}

internal fun validAnimeHost(host: String): Boolean {
    if (host.length !in 1..253) return false
    if (':' in host) {
        val literal = host.removeSurrounding("[", "]")
        if (literal.any { it !in "0123456789abcdef:." }) return false
        return runCatching { publicAddress(InetAddress.getByName(literal)) }.getOrDefault(false)
    }
    val labels = host.split('.')
    if (labels.size < 2 || !labels.all { labelPattern.matches(it) }) return false
    if (labels.last().first() in 'a'..'z') return labels.last() !in privateSuffixes
    // Chromium 也识别十六进制、八进制、单整数和缺段 IP。只放行规范 IPv4。
    if (labels.size != 4 || labels.any { it.length > 1 && it.startsWith('0') || (it.toIntOrNull() ?: -1) !in 0..255 }) {
        return false
    }
    return publicAddress(InetAddress.getByAddress(ByteArray(4) { labels[it].toInt().toByte() }))
}

// 仅在 shouldInterceptRequest 的后台线程等待系统 DNS。混有私网记录时整次阻止。
private fun publicDestination(host: String, deadline: Long): Boolean {
    if (':' in host || host.substringAfterLast('.').all { it.isDigit() }) return true
    val remaining = minOf(5000L, deadline - SystemClock.elapsedRealtime())
    if (remaining <= 0) return false
    val signal = CancellationSignal()
    val answer = CompletableFuture<Boolean>()
    return try {
        DnsResolver.getInstance().query(null, host, DnsResolver.FLAG_EMPTY, ForkJoinPool.commonPool(), signal,
            object : DnsResolver.Callback<List<InetAddress>> {
                override fun onAnswer(addresses: List<InetAddress>, rcode: Int) {
                    answer.complete(rcode == 0 && addresses.isNotEmpty() && addresses.all { publicAddress(it, resolved = true) })
                }
                override fun onError(error: DnsResolver.DnsException) {
                    answer.complete(false)
                }
            })
        answer.get(remaining, TimeUnit.MILLISECONDS)
    } catch (_: Exception) {
        signal.cancel()
        false
    }
}

// [人工决策-2026-12-24 17:20:00] 静态授权只管分集入口，播放器、跳转和媒体可用任意公网 HTTP(S) 端口。
internal fun animeSite(url: String, allowHttp: Boolean = true): URI? {
    if (url.length !in 1..8192 || '\\' in url || encodedControl.containsMatchIn(url)) return null
    val uri = runCatching { URI(url) }.getOrNull() ?: return null
    val host = uri.host?.lowercase() ?: return null
    if (uri.scheme != "https" && !(allowHttp && uri.scheme == "http")) return null
    if (!validAnimeHost(host) || uri.rawUserInfo != null || (uri.port != -1 && uri.port !in 1..65535) ||
        uri.rawAuthority.lowercase() != host + if (uri.port == -1) "" else ":${uri.port}") return null
    return uri
}

private fun URI.origin() = "$scheme://$rawAuthority"

// 销毁阶段进程、Binder 或渲染器可能已退出，各项独立收尾，不输出含页面内容的系统异常。
private inline fun releaseSafely(action: () -> Unit) {
    try {
        action()
    } catch (_: Exception) {
        // 后续资源仍需释放。
    }
}

private fun String?.header(limit: Int): String? =
    this?.takeIf { it.length in 1..limit && it.isNotBlank() && it.all { c -> c in ' '..'~' } }

// [人工决策-2026-12-24 17:20:00] 观察模板由宿主 Dart 常量提供，规则没有脚本入口，三端不再重复固定摘要。
private fun requestData(args: Map<*, *>, id: String, verify: Boolean): Bundle? {
    val target = args[if (verify) "url" else "episodePageUrl"] as? String ?: return null
    val uri = animeSite(target, allowHttp = args["allowHttpMedia"] != false) ?: return null
    val timeout = args["timeoutMs"] as? Int ?: return null
    if (timeout !in 1..(if (verify) 300000 else 60000)) return null
    val request = Bundle().apply {
        putString("sessionId", id)
        putLong("deadline", SystemClock.elapsedRealtime() + timeout)
        putString("target", target)
        putBoolean("verify", verify)
    }
    if (verify) return request
    val raw = args["allowedHosts"] as? List<*> ?: return null
    if (raw.size !in 1..16 || raw.any { it !is String || !validAnimeHost(it) } ||
        uri.host.lowercase().removeSurrounding("[", "]") !in raw) return null
    val agent = (args["userAgent"] as? String).header(512)
    val referer = args["referer"] as? String
    val cookie = (args["cookie"] as? String).header(MAX_COOKIE)
    val template = args["observerScript"] as? String ?: return null
    val sourceId = args["sourceId"] as? String
    if (template.length !in 1..65536 || (sourceId != null && sourceId.length > 1024) ||
        (args["referer"] != null && (referer == null || animeSite(referer) == null)) ||
        (args["userAgent"] != null && agent == null) || (args["cookie"] != null && cookie == null)) return null
    return request.apply {
        putString("sourceId", sourceId)
        putString("cookie", cookie)
        putString("userAgent", agent)
        putString("referer", referer)
        putBoolean("legacy", args["useLegacyIframeParser"] == true)
        putBoolean("allowHttpMedia", args["allowHttpMedia"] != false)
        putString("template", template)
    }
}

private fun outcome(id: String, status: String, candidate: Map<String, String>? = null) =
    mapOf("sessionId" to id, "status" to status, "candidates" to listOfNotNull(candidate))

// 清单可达 2 MiB，不能放进 Binder 消息。匿名共享内存仅跨这两个进程，双方都及时解除映射并关闭句柄。
private fun sendOutcome(reply: Messenger, id: String, status: String, candidate: Bundle?, body: ByteArray?) {
    val data = Bundle().apply {
        putString("sessionId", id)
        putString("status", status)
        putBundle("candidate", candidate)
    }
    fun send() = reply.send(Message.obtain().also { it.data = data })
    if (body == null) return send()
    SharedMemory.create(null, body.size).use { memory ->
        val buffer = memory.mapReadWrite()
        try {
            buffer.put(body)
        } finally {
            SharedMemory.unmap(buffer)
        }
        check(memory.setProtect(OsConstants.PROT_READ))
        data.putParcelable("body", memory)
        send()
    }
}

// [人工决策-2026-12-24 17:20:00] 规则原文保留大小写和 Base64 的 / 与 +，解析只在 Dart 层进行。
private class AnimeLinks : FlutterPlugin, ActivityAware, PluginRegistry.NewIntentListener {
    private val timer = Handler(Looper.getMainLooper())
    private val pending = linkedMapOf<String, Long>()
    private var binding: ActivityPluginBinding? = null
    private var channel: MethodChannel? = null
    private var ready = false
    private val expire = Runnable { prune() }

    private fun prune(raw: String? = null) {
        timer.removeCallbacks(expire)
        val now = SystemClock.elapsedRealtime()
        pending.entries.removeAll { it.value <= now }
        if (raw != null && raw !in pending) {
            if (pending.size >= 4) pending.remove(pending.keys.first())
            pending[raw] = now + 600_000L
        }
        pending.values.firstOrNull()?.let { timer.postDelayed(expire, it - now) }
    }

    override fun onNewIntent(intent: Intent): Boolean {
        if (intent.data?.scheme?.lowercase() != "kazumi") return false
        val raw = intent.dataString
        intent.data = null
        intent.clipData = null
        intent.replaceExtras(Bundle.EMPTY)
        if (intent.action != Intent.ACTION_VIEW || intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0 ||
            raw == null || raw.length !in 10..131072 || !raw.startsWith("kazumi://")) return true
        if (ready) channel?.invokeMethod("callback", raw) else prune(raw)
        return true
    }

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel = MethodChannel(binding.binaryMessenger, "superxd/anime_links").apply {
            setMethodCallHandler { call, result ->
                if (call.method != "takePending") return@setMethodCallHandler result.notImplemented()
                prune()
                ready = true
                val batch = pending.keys.toList()
                pending.clear()
                timer.removeCallbacks(expire)
                result.success(batch)
            }
        }
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        this.binding = binding
        binding.addOnNewIntentListener(this)
    }

    override fun onDetachedFromActivity() {
        binding?.removeOnNewIntentListener(this)
        binding = null
    }

    override fun onDetachedFromActivityForConfigChanges() = onDetachedFromActivity()
    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) = onAttachedToActivity(binding)

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel?.setMethodCallHandler(null)
        channel = null
        ready = false
        timer.removeCallbacks(expire)
        pending.clear()
    }
}

class AnimeMediaResolveBridge(private val activity: Activity) : MethodChannel.MethodCallHandler {
    private val timer = Handler(Looper.getMainLooper())
    private var pending: Connection? = null
    private var resumed = false

    init {
        val links = AnimeLinks()
        activity.intent?.let(links::onNewIntent)
        // 分屏时失去前台焦点仍可见，真正退到后台才结束该次观察。
        activity.registerActivityLifecycleCallbacks(object : Application.ActivityLifecycleCallbacks {
            // configureFlutterEngine 时还没有 FlutterView，在 onCreate 返回、主线程处理通道消息前注册。
            // FlutterActivity 的 getFlutterEngine 为 protected，宿主不改注册表时使用视图提供的公开访问器。
            @SuppressLint("VisibleForTests")
            override fun onActivityPostCreated(activity: Activity, state: Bundle?) {
                val flutter = activity.findViewById<FlutterView>(FlutterActivity.FLUTTER_VIEW_ID)
                flutter?.attachedFlutterEngine?.plugins?.add(links)
            }
            override fun onActivityStopped(activity: Activity) {
                resumed = false
                cancel()
            }
            override fun onActivityDestroyed(activity: Activity) = cancel()
            override fun onActivityCreated(activity: Activity, state: Bundle?) {}
            override fun onActivityStarted(activity: Activity) {}
            override fun onActivityResumed(activity: Activity) {}
            override fun onActivityPaused(activity: Activity) {}
            override fun onActivitySaveInstanceState(activity: Activity, state: Bundle) {}
        })
    }

    fun onResume() {
        resumed = true
    }

    fun onPause() {
        resumed = activity.isInMultiWindowMode && !activity.isFinishing && !activity.isDestroyed
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (call.method !in setOf("resolve", "verifySource", "cancel")) return result.notImplemented()
        val args = call.arguments as? Map<*, *>
        val id = args?.get("sessionId") as? String
        if (args == null || id == null || !sessionPattern.matches(id)) return result.error("ARGUMENT", "会话不可用", null)
        if (call.method == "cancel") {
            if (pending?.id == id) cancel()
            return result.success(null)
        }
        cancel()
        val data = requestData(args, id, call.method == "verifySource") ?: return result.success(outcome(id, "blocked"))
        if (!resumed || activity.isFinishing || activity.isDestroyed) {
            return result.success(outcome(id, "blocked"))
        }
        val connection = Connection(id, data, result)
        pending = connection
        connection.start()
    }

    private fun cancel() {
        pending?.finish("cancelled")
    }

    private inner class Connection(
        val id: String,
        private val request: Bundle,
        private val result: MethodChannel.Result
    ) : ServiceConnection {
        private var remote: Messenger? = null
        private val verify = request.getBoolean("verify")
        private var dialog: Dialog? = null
        private var surface: SurfaceView? = null
        private val deadline = request.getLong("deadline")
        private val expire = Runnable { finish("timedOut") }

        fun start() {
            timer.postDelayed(expire, deadline - SystemClock.elapsedRealtime())
            val intent = Intent(activity, AnimeMediaResolveService::class.java)
            try {
                if (!activity.bindService(intent, this, Context.BIND_AUTO_CREATE)) finish("unsupported")
            } catch (_: Exception) {
                finish("unsupported")
            }
        }

        override fun onServiceConnected(name: ComponentName, binder: IBinder) {
            if (pending !== this) return
            if (SystemClock.elapsedRealtime() >= deadline) return finish("timedOut")
            remote = Messenger(binder)
            try {
                if (verify) verifySource() else dispatch(START)
            } catch (_: Exception) {
                finish("error")
            }
        }

        // [人工决策-2026-12-24 17:20:00] 仅用户手动验证时上屏。WebView 和 Cookie 始终留在不导出的隔离进程。
        @Suppress("DEPRECATION")
        private fun verifySource() {
            val view = SurfaceView(activity).apply {
                setSecure(true)
                setZOrderOnTop(true)
                isFocusable = true
                isFocusableInTouchMode = true
                addOnLayoutChangeListener { _, _, _, _, _, _, _, _, _ ->
                    if (pending !== this@Connection || width < 1 || height < 1) return@addOnLayoutChangeListener
                    val token = hostToken ?: return@addOnLayoutChangeListener finish("unsupported")
                    val start = !request.containsKey("hostToken")
                    request.putBinder("hostToken", token)
                    request.putInt("display", display.displayId)
                    request.putInt("width", width)
                    request.putInt("height", height)
                    dispatch(if (start) START else RESIZE)
                }
            }
            surface = view
            val window = Dialog(activity)
            dialog = window
            window.requestWindowFeature(Window.FEATURE_NO_TITLE)
            window.window?.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
            window.setContentView(view)
            window.setCanceledOnTouchOutside(false)
            window.setOnCancelListener { finish("cancelled") }
            window.show()
            window.window?.setLayout(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT)
        }

        private fun dispatch(action: Int) {
            try {
                val command = Message.obtain().apply {
                    what = action
                    data = request
                    replyTo = Messenger(Handler(Looper.getMainLooper()) { message ->
                        receive(message)
                        true
                    })
                }
                checkNotNull(remote).send(command)
            } catch (_: Exception) {
                finish("error")
            }
        }

        override fun onServiceDisconnected(name: ComponentName) = finish("error")
        override fun onBindingDied(name: ComponentName) = finish("error")
        override fun onNullBinding(name: ComponentName) = finish("unsupported")

        @Suppress("DEPRECATION")
        private fun receive(message: Message) {
            if (message.sendingUid != Process.myUid()) return
            val data = message.data
            try {
                val panel = data.getParcelable<SurfaceControlViewHost.SurfacePackage>("surface")
                if (panel != null) {
                    val view = surface
                    if (view == null || pending !== this || data.getString("sessionId") != id) return panel.release()
                    try {
                        view.setChildSurfacePackage(panel)
                    } catch (error: Exception) {
                        panel.release()
                        throw error
                    }
                    view.requestFocus()
                    return
                }
                data.getParcelable<SharedMemory>("body").use { memory ->
                    if (pending !== this || data.getString("sessionId") != id) return
                    if (SystemClock.elapsedRealtime() >= deadline) return finish("timedOut")
                    val item = data.getBundle("candidate")
                    val row = item?.keySet()?.associateWith { checkNotNull(item.getString(it)) }?.toMutableMap()
                    if (memory != null) {
                        check(memory.size in 1..MAX_MANIFEST && row != null)
                        val buffer = memory.mapReadOnly()
                        try {
                            row["manifestBody"] = Charsets.UTF_8.decode(buffer).toString()
                        } finally {
                            SharedMemory.unmap(buffer)
                        }
                    }
                    remote = null
                    finish(data.getString("status") ?: "error", row)
                }
            } catch (_: Exception) {
                finish("error")
            }
        }

        fun finish(status: String, candidate: Map<String, String>? = null) {
            if (pending !== this) return
            pending = null
            timer.removeCallbacks(expire)
            releaseSafely {
                remote?.send(Message.obtain().apply {
                    what = CANCEL
                    data = Bundle().apply { putString("sessionId", id) }
                })
            }
            remote = null
            releaseSafely { activity.unbindService(this) }
            surface = null
            releaseSafely { dialog?.dismiss() }
            dialog = null
            if (verify) {
                result.success(mapOf("sessionId" to id, "status" to status) + candidate.orEmpty())
            } else {
                result.success(outcome(id, status, candidate))
            }
        }
    }
}

// [人工决策-2026-12-23 19:05:06] 独立进程且不导出。绑定服务不抢宿主焦点，退后台由宿主主动解绑。
class AnimeMediaResolveService : Service() {
    private var bound = false
    private val messenger = Messenger(Handler(Looper.getMainLooper()) { command ->
        if (bound && command.sendingUid == Process.myUid()) {
            val id = command.data.getString("sessionId")
            if (id != null && sessionPattern.matches(id)) {
                when (command.what) {
                    START -> command.replyTo?.let { reply ->
                        AnimePartition.start(AnimeObservation(this, command.data, id, reply))
                    }
                    CANCEL -> AnimePartition.cancel(this, id)
                    RESIZE -> AnimePartition.resize(this, id, command.data)
                }
            }
        }
        true
    })

    override fun onBind(intent: Intent): IBinder {
        bound = true
        return messenger.binder
    }

    override fun onUnbind(intent: Intent): Boolean {
        bound = false
        AnimePartition.cancel(this)
        return true
    }

    override fun onRebind(intent: Intent) {
        bound = true
    }

    override fun onDestroy() {
        bound = false
        AnimePartition.cancel(this)
        super.onDestroy()
    }
}

// [人工决策-2026-12-24 17:20:00] 连播复用一台空白 WebView。首次进入、切源和手动验证隔离清理，失败后可重试。
private object AnimePartition {
    private var active: AnimeObservation? = null
    private var idle: WebView? = null
    private var scope: Triple<String?, String, String?>? = null
    private var configured = false
    private var clean = false
    private var clearing = false
    private lateinit var storage: WebStorage
    private lateinit var cookies: CookieManager
    private var useProfile = false
    private val timer = Handler(Looper.getMainLooper())
    private val expire = Runnable { if (active == null) clear() }

    fun start(session: AnimeObservation) {
        active?.finish("cancelled")
        timer.removeCallbacks(expire)
        active = session
        session.arm()
        try {
            if (!::storage.isInitialized) configure(session.owner)
            if (clearing) return
            val reusable = scope != null && session.scope == scope && idle?.url == "about:blank"
            if (clean || reusable) load(session) else clear()
        } catch (_: Exception) {
            session.finish("unsupported")
        }
    }

    private fun configure(service: Service) {
        check(Application.getProcessName() == "${service.packageName}:anime_resolve")
        if (!configured) {
            check(WebViewFeature.isStartupFeatureSupported(service, WebViewFeature.STARTUP_FEATURE_SET_DIRECTORY_BASE_PATHS))
            ProcessGlobalConfig.apply(ProcessGlobalConfig().setDirectoryBasePaths(
                service, File(service.noBackupFilesDir, PARTITION), File(service.cacheDir, PARTITION)
            ))
            configured = true
        }
        useProfile = WebViewFeature.isFeatureSupported(WebViewFeature.MULTI_PROFILE)
        val profile = if (useProfile) ProfileStore.getInstance().getOrCreateProfile(PARTITION) else null
        val workers = profile?.serviceWorkerController ?: ServiceWorkerController.getInstance()
        workers.serviceWorkerWebSettings.apply {
            allowFileAccess = false
            allowContentAccess = false
            blockNetworkLoads = true
        }
        cookies = profile?.cookieManager ?: CookieManager.getInstance()
        storage = profile?.webStorage ?: WebStorage.getInstance()
    }

    private fun load(session: AnimeObservation) {
        scope = session.scope
        clean = false
        val web = idle
        idle = null
        session.load(web, cookies, useProfile)
    }

    fun cancel(owner: Service, id: String? = null) {
        val session = active ?: return
        if (session.owner === owner && (id == null || session.id == id)) session.finish("cancelled")
    }

    fun resize(owner: Service, id: String, data: Bundle) {
        val session = active ?: return
        if (session.owner === owner && session.id == id) session.resize(data.getInt("width"), data.getInt("height"))
    }

    private fun destroy(web: WebView) {
        releaseSafely { web.clearCache(true) }
        releaseSafely { web.destroy() }
    }

    fun release(session: AnimeObservation, web: WebView?, reusable: Boolean) {
        if (active === session) active = null
        if (web == null) return
        if (reusable && runCatching {
            web.stopLoading()
            web.setDownloadListener(null)
            web.webChromeClient = null
            web.setOnLongClickListener(null)
            web.settings.blockNetworkLoads = true
            web.webViewClient = object : WebViewClient() {
                override fun onPageFinished(view: WebView, url: String) {
                    if (idle === view && url == "about:blank") view.clearHistory()
                }

                override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean {
                    if (idle === view) clear()
                    return true
                }
            }
            web.loadUrl("about:blank")
        }.isSuccess) {
            idle = web
            timer.postDelayed(expire, 45 * 60_000L)
            return
        }
        destroy(web)
        clear()
    }

    private fun clear() {
        if (clearing || !::storage.isInitialized) return
        clearing = true
        scope = null
        idle?.let(::destroy)
        idle = null
        var answered = false
        val timeout = Runnable {
            if (!answered) {
                answered = true
                clearing = false
                clean = false
                active?.finish("error")
            }
        }
        fun complete() {
            if (answered) return
            answered = true
            timer.removeCallbacks(timeout)
            clearing = false
            clean = true
            active?.let(::load)
        }
        timer.postDelayed(timeout, 3000)
        try {
            if (WebViewFeature.isFeatureSupported(WebViewFeature.DELETE_BROWSING_DATA)) {
                WebStorageCompat.deleteBrowsingData(storage) { complete() }
            } else {
                storage.deleteAllData()
                cookies.removeAllCookies { complete() }
            }
        } catch (_: Exception) {
            timer.removeCallbacks(timeout)
            timeout.run()
        }
    }
}

private fun mediaFormat(site: URI, contentType: String?, range: String?): String? {
    val path = site.path.lowercase()
    val type = contentType?.substringBefore(';')?.trim()?.lowercase()
    return when {
        path.endsWith(".m3u8") || type == "application/vnd.apple.mpegurl" || type == "application/x-mpegurl" -> "hls"
        path.endsWith(".mp4") || type == "video/mp4" -> "mp4"
        type?.startsWith("video/") == true || range?.trim()?.startsWith("bytes=", true) == true -> "other"
        else -> null
    }
}

private class AnimeObservation(
    val owner: Service,
    private val request: Bundle,
    val id: String,
    private val reply: Messenger
) {
    private val target = checkNotNull(request.getString("target"))
    private val verify = request.getBoolean("verify")
    // 切换授权或验证过期后不能沿用旧页面的 Cookie。
    val scope = if (verify) null else Triple(request.getString("sourceId"), URI(target).origin(), request.getString("cookie"))
    private val timer = Handler(Looper.getMainLooper())
    private val deadline = request.getLong("deadline")
    private val intercepted = AtomicBoolean()
    private var browser: WebView? = null
    private var scriptHandler: ScriptHandler? = null
    private var panel: SurfaceControlViewHost? = null
    private var location: TextView? = null
    private lateinit var cookies: CookieManager
    @Volatile private var closed = false

    fun arm() {
        timer.postDelayed({ finish("timedOut") }, deadline - SystemClock.elapsedRealtime())
    }

    fun resize(width: Int, height: Int) {
        request.putInt("width", width)
        request.putInt("height", height)
        runCatching { panel?.relayout(width, height) }.onFailure { finish("error") }
    }

    fun load(previous: WebView?, manager: CookieManager, useProfile: Boolean) {
        browser = previous
        if (closed) return
        if (SystemClock.elapsedRealtime() >= deadline) return finish("timedOut")
        try {
            cookies = manager
            val script = request.getString("template")?.replace("__ANIME_SESSION__", id)
                ?.replace("__ANIME_LEGACY__", request.getBoolean("legacy").toString())
                ?.replace("__ANIME_HTTP__", request.getBoolean("allowHttpMedia").toString())
            val context = if (verify) {
                val display = checkNotNull(owner.getSystemService(DisplayManager::class.java)?.getDisplay(request.getInt("display")))
                owner.createDisplayContext(display).createWindowContext(WindowManager.LayoutParams.TYPE_APPLICATION, null)
            } else owner.applicationContext
            val web = previous ?: WebView(context)
            browser = web
            if (previous == null && useProfile) WebViewCompat.setProfile(web, PARTITION)
            cookies.setAcceptThirdPartyCookies(web, true)
            observe(web, script)
            if (verify) showVerification(web)
            if (SystemClock.elapsedRealtime() >= deadline) return finish("timedOut")
            val headers = mutableMapOf<String, String>()
            request.getString("referer")?.let { headers["Referer"] = it }
            // 仅新分区预填目标站 Cookie。连播保留站点刚刷新的值，不把 Cookie 作为重定向附加头。
            if (previous == null) {
                val secure = if (target.startsWith("https:")) "; Secure" else ""
                request.getString("cookie")?.split(';')?.forEach { pair ->
                    if (pair.indexOf('=') > 0) cookies.setCookie(target, "${pair.trim()}; Path=/; HttpOnly$secure")
                }
            }
            web.loadUrl(target, headers)
        } catch (_: Exception) {
            finish("unsupported")
        }
    }

    // 验证页不注入观察脚本，只有用户点击完成才读取本次入口 URL 对应的 Cookie。
    private fun showVerification(web: WebView) {
        val context = web.context
        val title = TextView(context).apply {
            maxLines = 2
            ellipsize = android.text.TextUtils.TruncateAt.MIDDLE
            text = URI(target).origin()
            textSize = 16f
            val gap = (12 * resources.displayMetrics.density).toInt()
            setPadding(gap, gap, gap, gap)
        }
        location = title
        val actions = LinearLayout(context).apply {
            addView(Button(context).apply {
                text = "取消"
                setCompoundDrawablesRelativeWithIntrinsicBounds(android.R.drawable.ic_menu_close_clear_cancel, 0, 0, 0)
                setOnClickListener { finish("cancelled") }
            })
            addView(Button(context).apply {
                text = "完成验证"
                setCompoundDrawablesRelativeWithIntrinsicBounds(android.R.drawable.checkbox_on_background, 0, 0, 0)
                setOnClickListener {
                    if (!closed && animeSite(web.url.orEmpty()) != null) {
                        val result = Bundle().apply {
                            putString("cookie", cookieFor(target).orEmpty())
                            putString("userAgent", web.settings.userAgentString.header(512).orEmpty())
                        }
                        finish("found", result)
                    }
                }
            })
        }
        val layout = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            val color = android.util.TypedValue()
            if (context.theme.resolveAttribute(android.R.attr.colorBackground, color, true)) setBackgroundColor(color.data)
            addView(title)
            addView(web, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f))
            addView(actions)
        }
        val host = SurfaceControlViewHost(context, checkNotNull(context.display), request.getBinder("hostToken"))
        panel = host
        host.setView(layout, request.getInt("width"), request.getInt("height"))
        val surface = checkNotNull(host.surfacePackage)
        try {
            reply.send(Message.obtain().apply {
                data = Bundle().apply {
                    putString("sessionId", id)
                    putParcelable("surface", surface)
                }
            })
        } finally {
            surface.release()
        }
    }

    private fun cookieFor(url: String): String? =
        runCatching { cookies.getCookie(url).header(MAX_COOKIE) }.getOrNull()

    @SuppressLint("SetJavaScriptEnabled")
    private fun observe(web: WebView, script: String?) {
        web.isSaveEnabled = false
        web.importantForAutofill = View.IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS
        web.setOnLongClickListener { true }
        web.setDownloadListener { url, agent, _, mime, _ ->
            // WebResourceRequest 不含响应头。非内嵌下载可从 DownloadListener 补取响应 MIME。
            val site = animeSite(url.orEmpty()) ?: return@setDownloadListener
            val format = mediaFormat(site, mime, null) ?: return@setDownloadListener
            if (!verify) found(site, format, "GET", "intercept", agent = agent)
        }
        // [人工决策-2026-12-24 17:20:00] 独立分区内允许自动播放、第三方播放器与 DOM 存储。验证时保留图片。
        web.settings.apply {
            allowFileAccess = false
            allowContentAccess = false
            safeBrowsingEnabled = false
            mixedContentMode = WebSettings.MIXED_CONTENT_COMPATIBILITY_MODE
            cacheMode = WebSettings.LOAD_NO_CACHE
            setGeolocationEnabled(false)
            setSupportMultipleWindows(true)
            javaScriptCanOpenWindowsAutomatically = false
            mediaPlaybackRequiresUserGesture = false
            javaScriptEnabled = true
            domStorageEnabled = true
            loadsImagesAutomatically = verify
            blockNetworkLoads = false
            userAgentString = request.getString("userAgent") ?: WebSettings.getDefaultUserAgent(web.context)
        }
        if (WebViewFeature.isFeatureSupported(WebViewFeature.MUTE_AUDIO)) {
            WebViewCompat.setAudioMuted(web, !verify)
        }
        web.webChromeClient = object : WebChromeClient() {
            override fun onConsoleMessage(message: ConsoleMessage): Boolean = true

            private fun reject(result: JsResult): Boolean {
                result.cancel()
                return true
            }

            override fun onJsAlert(view: WebView, url: String, message: String, result: JsResult) = reject(result)
            override fun onJsConfirm(view: WebView, url: String, message: String, result: JsResult) = reject(result)
            override fun onJsBeforeUnload(view: WebView, url: String, message: String, result: JsResult) = reject(result)
            override fun onJsPrompt(view: WebView, url: String, message: String, defaultValue: String?, result: JsPromptResult) =
                reject(result)
        }
        if (script != null && WebViewFeature.isFeatureSupported(WebViewFeature.WEB_MESSAGE_LISTENER)) {
            // 所有 frame 只获得单向候选通道，原生从不向页面回复会话或凭据。
            val origins = setOf("*")
            WebViewCompat.addWebMessageListener(web, LISTENER, origins) { view, message, source, _, _ ->
                if (browser === view && message.type == WebMessageCompat.TYPE_STRING) {
                    message.data?.let { observed(it, source.toString()) }
                }
            }
            if (WebViewFeature.isFeatureSupported(WebViewFeature.DOCUMENT_START_SCRIPT)) {
                scriptHandler = WebViewCompat.addDocumentStartJavaScript(web, script, origins)
            }
        }
        web.webViewClient = object : WebViewClient() {
            override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean =
                closed || !internalResource(request) && animeSite(request.url.toString()) == null

            // 不拦截内联播放器的空 iframe、blob 和 data 子资源，仅限非主框架。
            private fun internalResource(request: WebResourceRequest) = !request.isForMainFrame &&
                (request.url.toString() == "about:blank" || request.url.scheme in setOf("blob", "data"))

            override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse? {
                if (!closed && internalResource(request)) return null
                val site = if (closed) null else animeSite(request.url.toString())
                if (site == null || !verify && site.path.substringAfterLast('/').equals("devtools-detector.js", true) ||
                    !publicDestination(site.host, deadline) || closed) {
                    if (request.isForMainFrame && !closed) timer.post { finish("blocked") }
                    return WebResourceResponse("text/plain", "utf-8", 403, "Forbidden", emptyMap(), null)
                }
                if (verify || request.method != "GET" ||
                    site.scheme == "http" && !this@AnimeObservation.request.getBoolean("allowHttpMedia")) return null
                val headers = request.requestHeaders
                fun header(name: String) = headers.entries.firstOrNull { it.key.equals(name, true) }?.value
                val format = mediaFormat(site, header("Content-Type"), header("Range")) ?: return null
                if (intercepted.compareAndSet(false, true)) {
                    val referer = header("Referer")
                    val origin = header("Origin")
                    val agent = header("User-Agent")
                    timer.post { found(site, format, "GET", "intercept", referer, origin, agent) }
                }
                return null
            }

            private fun inject(view: WebView, url: String) {
                if (closed || browser !== view || url == "about:blank") return
                val site = animeSite(url) ?: return finish("blocked")
                location?.text = site.origin()
                if (script != null && scriptHandler == null) {
                    runCatching { view.evaluateJavascript(script, null) }.onFailure { finish("error") }
                }
            }

            override fun onPageStarted(view: WebView, url: String, favicon: android.graphics.Bitmap?) = inject(view, url)
            override fun onPageFinished(view: WebView, url: String) = inject(view, url)

            override fun onReceivedError(view: WebView, request: WebResourceRequest, error: WebResourceError) {
                if (browser === view && request.isForMainFrame && request.url.toString() != "about:blank") finish("error")
            }

            override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean {
                if (browser === view) finish("error")
                return true
            }
        }
    }

    private fun observed(text: String, frame: String) {
        if (closed || text.length > 2 * MAX_MANIFEST + 32768) return
        val item = runCatching { JSONObject(text) }.getOrNull() ?: return
        if (item.opt("sessionId") != id) return
        val site = animeSite(item.opt("url") as? String ?: return) ?: return
        val format = item.opt("format") as? String ?: return
        val method = item.opt("httpMethod") as? String ?: return
        val source = item.opt("discoveredBy") as? String ?: return
        if (format !in setOf("hls", "mp4", "other", "unknown") ||
            source !in setOf("fetch", "xhr", "dom", "iframe")) return
        val origin = animeSite(frame)?.origin()
        val referer = (item.opt("referer") as? String)?.takeIf { origin != null && animeSite(it)?.origin() == origin }
        if (method == "GET") return found(site, format, method, source, referer, origin)
        if (method != "POST" || format != "hls" || (source != "fetch" && source != "xhr")) return
        val body = item.opt("manifestBody") as? String ?: return
        if (body.length > MAX_MANIFEST || !Regex("^\uFEFF?#EXTM3U(?:\\r?\\n|$)").containsMatchIn(body)) return
        val bytes = body.toByteArray()
        if (bytes.size <= MAX_MANIFEST) found(site, format, method, source, referer, origin, body = bytes)
    }

    private fun found(
        site: URI,
        format: String,
        method: String,
        source: String,
        referer: String? = null,
        origin: String? = null,
        agent: String? = null,
        body: ByteArray? = null
    ) {
        if (closed || verify || site.scheme == "http" && !request.getBoolean("allowHttpMedia")) return
        if (SystemClock.elapsedRealtime() >= deadline) return finish("timedOut")
        val url = site.toString()
        val from = referer?.let { animeSite(it) }
        val page = origin?.let { animeSite(it) } ?: from ?: browser?.url?.let { animeSite(it) } ?: URI(target)
        val candidate = Bundle().apply {
            putString("url", url)
            putString("format", format)
            putString("httpMethod", method)
            putString("discoveredBy", source)
            putString("referer", from?.toString()?.substringBefore('#') ?: "${page.origin()}/")
            putString("origin", page.origin())
            (agent.header(512) ?: browser?.settings?.userAgentString.header(512))?.let { putString("userAgent", it) }
            cookieFor(url)?.let { putString("cookie", it) }
        }
        finish("found", candidate, body)
    }

    fun finish(status: String, candidate: Bundle? = null, body: ByteArray? = null) {
        if (closed) return
        closed = true
        timer.removeCallbacksAndMessages(null)
        val web = browser
        browser = null
        releaseSafely { panel?.release() }
        panel = null
        location = null
        if (verify && web != null) releaseSafely { (web.parent as? ViewGroup)?.removeView(web) }
        val detached = runCatching {
            scriptHandler?.remove()
            if (!verify && web != null && WebViewFeature.isFeatureSupported(WebViewFeature.WEB_MESSAGE_LISTENER)) {
                WebViewCompat.removeWebMessageListener(web, LISTENER)
            }
        }.isSuccess
        scriptHandler = null
        AnimePartition.release(this, web, detached && !verify && status == "found")
        try {
            sendOutcome(reply, id, status, candidate, body)
        } catch (_: Exception) {
            // 宿主可能已解绑，失败时不携带任何页面信息。
            releaseSafely { sendOutcome(reply, id, "error", null, null) }
        }
    }
}
