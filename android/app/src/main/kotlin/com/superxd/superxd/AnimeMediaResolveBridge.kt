package com.superxd.superxd

import android.annotation.SuppressLint
import android.app.Activity
import android.app.Application
import android.app.Service
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.os.Bundle
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.Message
import android.os.Messenger
import android.os.Process
import android.os.SharedMemory
import android.os.SystemClock
import android.system.OsConstants
import android.webkit.ConsoleMessage
import android.webkit.CookieManager
import android.webkit.JsPromptResult
import android.webkit.JsResult
import android.webkit.RenderProcessGoneDetail
import android.webkit.SafeBrowsingResponse
import android.webkit.ServiceWorkerController
import android.webkit.WebChromeClient
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.WebStorage
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.webkit.ProcessGlobalConfig
import androidx.webkit.ProfileStore
import androidx.webkit.ScriptHandler
import androidx.webkit.WebMessageCompat
import androidx.webkit.WebStorageCompat
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.io.File
import java.net.URI
import java.security.MessageDigest
import java.util.concurrent.atomic.AtomicBoolean

private const val START = 1
private const val CANCEL = 2
private const val PARTITION = "superxd_anime_resolve"
private const val LISTENER = "SuperXdAnime"
private const val MAX_MANIFEST = 2 * 1024 * 1024
private const val OBSERVER_SHA256 = "f759153f9abbdb597d37679c8d3744de95d15a55af31f088f2e7ba5cc62ffb75"

private val sessionPattern = Regex("[0-9a-f]{32}")
private val labelPattern = Regex("[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?")
private val privateSuffixes = setOf("localhost", "local", "internal", "lan", "localdomain", "home", "arpa", "onion")
private val encodedControl = Regex("%(?:0[0-9a-f]|1[0-9a-f]|7f|5c)", RegexOption.IGNORE_CASE)

internal fun validAnimeHost(host: String): Boolean =
    host.length <= 253 && '.' in host && host.split('.').all { labelPattern.matches(it) } &&
        host.substringAfterLast('.').first() in 'a'..'z' && host.substringAfterLast('.') !in privateSuffixes

private fun animeSite(url: String, hosts: Set<String>, allowHttpMedia: Boolean = false): URI? {
    if (url.length !in 1..8192 || '\\' in url || encodedControl.containsMatchIn(url)) return null
    val uri = runCatching { URI(url) }.getOrNull() ?: return null
    val host = uri.host?.lowercase() ?: return null
    val port = when (uri.scheme) {
        "https" -> 443
        "http" -> if (allowHttpMedia && uri.rawPath.substringAfterLast('.').lowercase() in setOf("m3u8", "mp4")) 80 else return null
        else -> return null
    }
    if (host !in hosts || uri.rawUserInfo != null || (uri.port != -1 && uri.port != port) ||
        uri.rawAuthority.lowercase() != host + if (uri.port == port) ":$port" else "") return null
    return uri
}

// [人工决策-2026-12-23 19:05:06] 仅注入宿主共享的固定观察模板，替换项仅限会话编号与布尔开关。
private fun requestData(args: Map<*, *>, id: String): Bundle? {
    val start = SystemClock.elapsedRealtime()
    val target = args["episodePageUrl"] as? String ?: return null
    val raw = args["allowedHosts"] as? List<*> ?: return null
    if (raw.size !in 1..16 || raw.any { it !is String || !validAnimeHost(it) }) return null
    val hosts = raw.filterIsInstance<String>().toSet()
    val agent = args["userAgent"] as? String
    val referer = args["referer"] as? String
    val timeout = args["timeoutMs"] as? Int ?: return null
    val legacy = args["useLegacyIframeParser"] as? Boolean ?: return null
    val template = args["observerScript"] as? String ?: return null
    if (timeout !in 1..60000 || template.length !in 1..65536 || animeSite(target, hosts) == null ||
        (args["referer"] != null && (referer == null || animeSite(referer, hosts) == null)) ||
        (args["userAgent"] != null && (agent.isNullOrBlank() || agent.length > 512 || agent.any { it !in ' '..'~' }))) return null
    return Bundle().apply {
        putString("sessionId", id)
        putLong("deadline", start + timeout)
        putString("target", target)
        putStringArrayList("hosts", ArrayList(hosts))
        putString("userAgent", agent)
        putString("referer", referer)
        putBoolean("legacy", legacy)
        putBoolean("allowHttpMedia", args["allowHttpMedia"] == true)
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

class AnimeMediaResolveBridge(private val activity: Activity) : MethodChannel.MethodCallHandler {
    private val timer = Handler(Looper.getMainLooper())
    private var pending: Connection? = null
    private var resumed = false

    fun onResume() {
        resumed = true
    }

    fun onPause() {
        resumed = false
        cancel()
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (call.method != "resolve" && call.method != "cancel") return result.notImplemented()
        val args = call.arguments as? Map<*, *>
        val id = args?.get("sessionId") as? String
        if (args == null || id == null || !sessionPattern.matches(id)) return result.error("ARGUMENT", "会话不可用", null)
        if (call.method == "cancel") {
            if (pending?.id == id) cancel()
            return result.success(null)
        }
        cancel()
        val data = requestData(args, id) ?: return result.success(outcome(id, "blocked"))
        if (!resumed || activity.isFinishing || activity.isDestroyed || !activity.hasWindowFocus()) {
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
            if (!activity.hasWindowFocus()) return finish("cancelled")
            val service = Messenger(binder)
            remote = service
            try {
                val command = Message.obtain().apply {
                    what = START
                    data = request
                    replyTo = Messenger(Handler(Looper.getMainLooper()) { message ->
                        receive(message)
                        true
                    })
                }
                service.send(command)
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
            runCatching {
                remote?.send(Message.obtain().apply {
                    what = CANCEL
                    data = Bundle().apply { putString("sessionId", id) }
                })
            }
            remote = null
            runCatching { activity.unbindService(this) }
            result.success(outcome(id, status, candidate))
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

// 服务重绑时进程与内核可能仍存活。整个进程共用清理屏障，上一轮销毁并清库后才允许新页面加载。
private object AnimePartition {
    private var active: AnimeObservation? = null
    private var clearing = false
    private var unavailable = false
    private lateinit var storage: WebStorage
    private lateinit var cookies: CookieManager
    private var useProfile = false

    fun start(session: AnimeObservation) {
        active?.finish("cancelled")
        active = session
        session.arm()
        if (unavailable) return session.finish("unsupported")
        if (clearing) return
        if (::storage.isInitialized) return session.load()
        val service = session.owner
        try {
            check(Application.getProcessName() == "${service.packageName}:anime_resolve")
            check(WebViewFeature.isStartupFeatureSupported(service, WebViewFeature.STARTUP_FEATURE_SET_DIRECTORY_BASE_PATHS))
            ProcessGlobalConfig.apply(ProcessGlobalConfig().setDirectoryBasePaths(
                service, File(service.noBackupFilesDir, PARTITION), File(service.cacheDir, PARTITION)
            ))
            check(WebViewFeature.isFeatureSupported(WebViewFeature.WEB_MESSAGE_LISTENER))
            useProfile = WebViewFeature.isFeatureSupported(WebViewFeature.MULTI_PROFILE)
            val profile = if (useProfile) ProfileStore.getInstance().getOrCreateProfile(PARTITION) else null
            val workers = profile?.serviceWorkerController ?: ServiceWorkerController.getInstance()
            workers.serviceWorkerWebSettings.apply {
                allowFileAccess = false
                allowContentAccess = false
                blockNetworkLoads = true
            }
            storage = profile?.webStorage ?: WebStorage.getInstance()
            cookies = profile?.cookieManager ?: CookieManager.getInstance()
            // 进程异常中断也不能复用上次的数据。
            clear {}
        } catch (_: Exception) {
            unavailable = true
            session.finish("unsupported")
        }
    }

    fun prepare(web: WebView) {
        if (useProfile) WebViewCompat.setProfile(web, PARTITION)
        cookies.setAcceptThirdPartyCookies(web, false)
    }

    fun cancel(owner: Service, id: String? = null) {
        val session = active ?: return
        if (session.owner === owner && (id == null || session.id == id)) session.finish("cancelled")
    }

    fun release(session: AnimeObservation, web: WebView?, reply: (Boolean) -> Unit) {
        if (active === session) active = null
        if (web == null) return reply(true)
        runCatching { web.stopLoading() }
        runCatching { web.clearCache(true) }
        if (runCatching { web.destroy() }.isFailure) unavailable = true
        clear(reply)
    }

    private fun clear(done: (Boolean) -> Unit) {
        clearing = true
        val handler = Handler(Looper.getMainLooper())
        var complete: ((Boolean) -> Unit)? = done
        fun finish(success: Boolean) {
            val reply = complete ?: return
            complete = null
            handler.removeCallbacksAndMessages(null)
            clearing = false
            if (!success) unavailable = true
            reply(!unavailable)
            if (unavailable) active?.finish("unsupported") else active?.load()
        }
        handler.postDelayed({ finish(false) }, 3000)
        try {
            if (WebViewFeature.isFeatureSupported(WebViewFeature.DELETE_BROWSING_DATA)) {
                WebStorageCompat.deleteBrowsingData(storage) { finish(true) }
            } else {
                storage.deleteAllData()
                cookies.removeAllCookies { finish(runCatching { cookies.flush() }.isSuccess) }
            }
        } catch (_: Exception) {
            finish(false)
        }
    }
}

private class AnimeObservation(
    val owner: Service,
    private val request: Bundle,
    val id: String,
    private val reply: Messenger
) {
    private val hosts = request.getStringArrayList("hosts").orEmpty().toSet()
    private val timer = Handler(Looper.getMainLooper())
    private val deadline = request.getLong("deadline")
    private val intercepted = AtomicBoolean()
    private var browser: WebView? = null
    private var scriptHandler: ScriptHandler? = null
    @Volatile private var closed = false

    fun arm() {
        timer.postDelayed({ finish("timedOut") }, deadline - SystemClock.elapsedRealtime())
    }

    fun load() {
        if (closed) return
        if (SystemClock.elapsedRealtime() >= deadline) return finish("timedOut")
        try {
            val template = checkNotNull(request.getString("template"))
            val digest = MessageDigest.getInstance("SHA-256").digest(template.toByteArray()).joinToString("") { "%02x".format(it) }
            if (digest != OBSERVER_SHA256) return finish("blocked")
            val script = template.replace("__ANIME_SESSION__", id)
                .replace("__ANIME_LEGACY__", request.getBoolean("legacy").toString())
                .replace("__ANIME_HTTP__", request.getBoolean("allowHttpMedia").toString())
            val web = WebView(owner)
            browser = web
            AnimePartition.prepare(web)
            observe(web, script)
            if (SystemClock.elapsedRealtime() >= deadline) return finish("timedOut")
            val headers = mutableMapOf<String, String>()
            request.getString("referer")?.let { headers["Referer"] = it }
            web.loadUrl(checkNotNull(request.getString("target")), headers)
        } catch (_: Exception) {
            finish("unsupported")
        }
    }

    @SuppressLint("SetJavaScriptEnabled")
    private fun observe(web: WebView, script: String) {
        web.isSaveEnabled = false
        web.setDownloadListener { _, _, _, _, _ -> }
        web.settings.apply {
            allowFileAccess = false
            allowContentAccess = false
            safeBrowsingEnabled = true
            mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
            cacheMode = WebSettings.LOAD_NO_CACHE
            setGeolocationEnabled(false)
            setSupportMultipleWindows(true)
            javaScriptCanOpenWindowsAutomatically = false
            mediaPlaybackRequiresUserGesture = true
            javaScriptEnabled = true
            // 旧内核的 WebStorage.deleteAllData 没有完成回执，不能让下一集读到上次的数据。
            domStorageEnabled = WebViewFeature.isFeatureSupported(WebViewFeature.DELETE_BROWSING_DATA)
            request.getString("userAgent")?.let { userAgentString = it }
        }
        web.webChromeClient = object : WebChromeClient() {
            override fun onConsoleMessage(message: ConsoleMessage): Boolean = true

            // 无界面进程不能承接网页对话框。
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
        val origins = hosts.map { "https://$it" }.toSet()
        WebViewCompat.addWebMessageListener(web, LISTENER, origins) { view, message, source, _, _ ->
            if (browser === view && message.type == WebMessageCompat.TYPE_STRING &&
                animeSite(source.toString(), hosts) != null) {
                message.data?.let { observed(it) }
            }
        }
        if (WebViewFeature.isFeatureSupported(WebViewFeature.DOCUMENT_START_SCRIPT)) {
            scriptHandler = WebViewCompat.addDocumentStartJavaScript(web, script, origins)
        }
        web.webViewClient = object : WebViewClient() {
            override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean =
                closed || animeSite(request.url.toString(), hosts) == null

            override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse? {
                val url = request.url.toString()
                val site = if (closed) null else animeSite(url, hosts)
                if (site == null) return WebResourceResponse("text/plain", "utf-8", 403, "Forbidden", emptyMap(), null)
                if (request.method == "GET") {
                    val path = site.rawPath.lowercase()
                    val format = when {
                        path.endsWith(".m3u8") -> "hls"
                        path.endsWith(".mp4") -> "mp4"
                        else -> return null
                    }
                    if (intercepted.compareAndSet(false, true)) {
                        timer.post { found(url, format, "GET", "intercept", null) }
                    }
                }
                return null
            }

            private fun inject(view: WebView, url: String) {
                if (closed || browser !== view) return
                if (animeSite(url, hosts) == null) return finish("blocked")
                if (scriptHandler == null) {
                    runCatching { view.evaluateJavascript(script, null) }.onFailure { finish("error") }
                }
            }

            override fun onPageStarted(view: WebView, url: String, favicon: android.graphics.Bitmap?) = inject(view, url)
            override fun onPageFinished(view: WebView, url: String) = inject(view, url)

            override fun onReceivedError(view: WebView, request: WebResourceRequest, error: WebResourceError) {
                if (browser === view && request.isForMainFrame) finish("error")
            }

            override fun onSafeBrowsingHit(view: WebView, request: WebResourceRequest, threatType: Int, callback: SafeBrowsingResponse) {
                callback.backToSafety(false)
                if (browser === view) finish("blocked")
            }

            override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean {
                if (browser === view) finish("error")
                return true
            }
        }
    }

    private fun observed(text: String) {
        if (closed || text.length > 2 * MAX_MANIFEST + 32768) return
        val item = runCatching { JSONObject(text) }.getOrNull() ?: return
        if (item.opt("sessionId") != id) return
        val url = item.opt("url") as? String ?: return
        val format = item.opt("format") as? String ?: return
        val method = item.opt("httpMethod") as? String ?: return
        val source = item.opt("discoveredBy") as? String ?: return
        val direct = method == "GET" && request.getBoolean("allowHttpMedia")
        if (animeSite(url, hosts, direct) == null || format !in setOf("hls", "mp4", "other", "unknown")) return
        if (source !in setOf("fetch", "xhr", "dom") && !(source == "iframe" && request.getBoolean("legacy"))) return
        if (method == "GET") return found(url, format, method, source, null)
        if (method != "POST" || format != "hls" || (source != "fetch" && source != "xhr")) return
        val body = item.opt("manifestBody") as? String ?: return
        if (body.length > MAX_MANIFEST || !Regex("^\uFEFF?#EXTM3U(?:\\r?\\n|$)").containsMatchIn(body)) return
        val bytes = body.toByteArray()
        if (bytes.size <= MAX_MANIFEST) found(url, format, method, source, bytes)
    }

    private fun found(url: String, format: String, method: String, source: String, body: ByteArray?) {
        if (closed) return
        if (SystemClock.elapsedRealtime() >= deadline) return finish("timedOut")
        val candidate = Bundle().apply {
            putString("url", url)
            putString("format", format)
            putString("httpMethod", method)
            putString("discoveredBy", source)
        }
        finish("found", candidate, body)
    }

    fun finish(status: String, candidate: Bundle? = null, body: ByteArray? = null) {
        if (closed) return
        closed = true
        timer.removeCallbacksAndMessages(null)
        val web = browser
        browser = null
        runCatching { scriptHandler?.remove() }
        scriptHandler = null
        if (web != null) runCatching { WebViewCompat.removeWebMessageListener(web, LISTENER) }
        AnimePartition.release(this, web) { clean ->
            try {
                if (clean) sendOutcome(reply, id, status, candidate, body)
                else sendOutcome(reply, id, "error", null, null)
            } catch (_: Exception) {
                // 宿主可能已解绑，失败时不携带任何页面信息。
                runCatching { sendOutcome(reply, id, "error", null, null) }
            }
        }
    }
}
