package com.superxd.superxd

import android.annotation.SuppressLint
import android.app.Activity
import android.app.Application
import android.content.Intent
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.View
import android.view.ViewGroup
import android.view.WindowInsets
import android.view.WindowManager
import android.webkit.ConsoleMessage
import android.webkit.CookieManager
import android.webkit.RenderProcessGoneDetail
import android.webkit.ServiceWorkerController
import android.webkit.WebChromeClient
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.WebStorage
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.Button
import android.widget.LinearLayout
import androidx.core.view.WindowCompat
import androidx.webkit.ProcessGlobalConfig
import androidx.webkit.ProfileStore
import androidx.webkit.WebStorageCompat
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.net.URI

private const val REQUEST = 0x584D
private const val PARTITION = "superxd_manga_challenge"
private const val TIMEOUT = 180_000L
private const val MAX_HOSTS = 16
private const val MAX_COOKIE_PER_HOST = 4096
private const val MAX_TOTAL_COOKIES = 16384
private const val MAX_UA_LENGTH = 512

private val HOST_PATTERN = Regex("^[a-z0-9.-]{1,253}$")
private val CONTROL_CHARS = Regex("[\\x00-\\x1f\\x7f]")

private fun validHost(host: String): Boolean =
    HOST_PATTERN.matches(host) && !host.startsWith('.') && !host.endsWith('.') && !host.contains("..")

// 入口与重定向都检查原始 authority。退出前只读取白名单域名会话并立即清除隔离数据区。
private fun site(url: String, initial: Boolean = false): Pair<String, Int>? {
    if (url.length !in 1..8192 || '\\' in url) return null
    val value = runCatching { URI(url) }.getOrNull() ?: return null
    val host = value.host?.lowercase() ?: return null
    val port = value.port
    if (value.scheme != "https" || value.rawUserInfo != null || !validHost(host) ||
        (port != -1 && port !in 1..65535) || value.rawAuthority.lowercase() != host + if (port == -1) "" else ":$port") return null
    if (initial && (value.rawQuery != null || value.rawFragment != null)) return null
    return host to if (port == -1) 443 else port
}

class MangaChallengeBridge(private val activity: Activity) : MethodChannel.MethodCallHandler {
    private var pending: MethodChannel.Result? = null

    @Suppress("DEPRECATION")
    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (call.method != "open") return result.notImplemented()
        val args = call.arguments as? Map<*, *>
        val target = args?.get("targetUrl") as? String
        val rawHosts = args?.get("allowedHosts") as? List<*>
        val hosts = rawHosts?.mapNotNull { (it as? String)?.trim()?.lowercase() }?.distinct()
        val origin = target?.let { site(it, initial = true) }
        if (target == null || origin == null || hosts == null || hosts.size !in 1..MAX_HOSTS ||
            origin.first !in hosts || hosts.any { !validHost(it) }) {
            return result.error("ARGUMENT", "图源地址不可用", null)
        }
        if (pending != null || activity.isFinishing || activity.isDestroyed || !activity.hasWindowFocus()) {
            return result.error("BUSY", "请从前台打开验证窗口", null)
        }
        pending = result
        try {
            // 只把已授权的白名单站点交给不导出的隔离进程 Activity，地址不进 Intent.data。
            val launch = Intent(activity, MangaChallengeActivity::class.java)
                .putExtra("target", target)
                .putStringArrayListExtra("allowedHosts", ArrayList(hosts))
            activity.startActivityForResult(launch, REQUEST)
        } catch (_: Exception) {
            pending = null
            result.error("UNAVAILABLE", "无法打开验证窗口", null)
        }
    }

    fun onResult(requestCode: Int, resultCode: Int, data: Intent? = null): Boolean {
        if (requestCode != REQUEST) return false
        val result = pending ?: return false
        pending = null
        if (resultCode == Activity.RESULT_FIRST_USER) {
            result.error("UNAVAILABLE", "当前环境不支持隔离验证", null)
        } else if (resultCode == Activity.RESULT_OK) {
            val bundle = data?.getBundleExtra("cookies")
            val cookies = mutableMapOf<String, String>()
            bundle?.keySet()?.forEach { key ->
                val value = bundle.getString(key)
                if (!value.isNullOrEmpty()) cookies[key] = value
            }
            val ua = data?.getStringExtra("userAgent")
            data?.replaceExtras(Bundle.EMPTY)
            result.success(mapOf("completed" to true, "cookies" to cookies, "userAgent" to ua))
        } else {
            data?.replaceExtras(Bundle.EMPTY)
            result.success(mapOf("completed" to false))
        }
        return true
    }

    fun close() {
        onResult(REQUEST, Activity.RESULT_CANCELED, null)
    }
}

class MangaChallengeActivity : Activity() {
    private companion object {
        var configured = false
        var busy = false
    }

    private val timer = Handler(Looper.getMainLooper())
    private var ownsPartition = false
    private var closing = false
    private var browser: WebView? = null
    private var cookies: CookieManager? = null
    private var storage: WebStorage? = null

    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        val target = intent.getStringExtra("target")
        val rawHosts = intent.getStringArrayListExtra("allowedHosts")
        intent.removeExtra("target")
        intent.removeExtra("allowedHosts")
        val origin = target?.let { site(it, initial = true) }
        val allowedHosts = rawHosts?.map { it.trim().lowercase() }?.filter(::validHost)?.distinct().orEmpty()
        if (state != null || target == null || origin == null || busy ||
            allowedHosts.size !in 1..MAX_HOSTS || origin.first !in allowedHosts ||
            Application.getProcessName() != "$packageName:manga_challenge") {
            finish()
            return
        }
        ownsPartition = true
        busy = true
        timer.postDelayed({ finish() }, TIMEOUT)
        try {
            // 此进程只供这个窗口使用。旧内核也须提供独立且排除备份的数据目录，否则拒绝打开。
            if (!configured) {
                if (!WebViewFeature.isStartupFeatureSupported(this, WebViewFeature.STARTUP_FEATURE_SET_DIRECTORY_BASE_PATHS)) {
                    return unavailable()
                }
                val config = ProcessGlobalConfig().setDirectoryBasePaths(this, File(noBackupFilesDir, PARTITION), File(cacheDir, PARTITION))
                ProcessGlobalConfig.apply(config)
                configured = true
            }
            val web = WebView(this)
            browser = web
            val profile = if (WebViewFeature.isFeatureSupported(WebViewFeature.MULTI_PROFILE)) {
                WebViewCompat.setProfile(web, PARTITION)
                ProfileStore.getInstance().getOrCreateProfile(PARTITION)
            } else null
            val workers = profile?.serviceWorkerController ?: ServiceWorkerController.getInstance()
            workers.serviceWorkerWebSettings.apply {
                allowFileAccess = false
                allowContentAccess = false
                blockNetworkLoads = true
            }
            storage = profile?.webStorage ?: WebStorage.getInstance()
            cookies = profile?.cookieManager ?: CookieManager.getInstance()
            cookies?.setAcceptThirdPartyCookies(web, false)
            // 进程异常中断可能留下旧数据。先清理，完成回调返回前一律不发请求。
            clearPartition {
                if (closing || isDestroyed) return@clearPartition
                try {
                    open(web, target, origin, allowedHosts)
                } catch (_: Exception) {
                    unavailable()
                }
            }
        } catch (_: Exception) {
            unavailable()
        }
    }

    @SuppressLint("SetJavaScriptEnabled")
    private fun open(web: WebView, target: String, origin: Pair<String, Int>, allowedHosts: List<String>) {
        val allowedSet = allowedHosts.toSet()
        fun allowedMain(destination: Pair<String, Int>): Boolean =
            destination == origin || (destination.first in allowedSet && destination.second == 443)
        web.isSaveEnabled = false
        web.importantForAutofill = View.IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS
        web.setOnLongClickListener { true }
        web.setDownloadListener { _, _, _, _, _ -> }
        web.settings.apply {
            allowFileAccess = false
            allowContentAccess = false
            mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
            cacheMode = WebSettings.LOAD_NO_CACHE
            setGeolocationEnabled(false)
            setSupportMultipleWindows(true)
            javaScriptCanOpenWindowsAutomatically = false
            javaScriptEnabled = true
            domStorageEnabled = true
        }
        web.webChromeClient = object : WebChromeClient() {
            override fun onConsoleMessage(message: ConsoleMessage): Boolean = true
        }
        web.webViewClient = object : WebViewClient() {
            private fun allows(request: WebResourceRequest): Boolean {
                val destination = site(request.url.toString()) ?: return false
                return !request.isForMainFrame || allowedMain(destination)
            }

            override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean = !allows(request)

            override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse? {
                if (allows(request)) return null
                return WebResourceResponse("text/plain", "utf-8", 403, "Forbidden", emptyMap(), null)
            }

            override fun onPageStarted(view: WebView, url: String, favicon: android.graphics.Bitmap?) {
                val destination = site(url)
                if (destination == null || !allowedMain(destination)) finish()
            }

            override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean {
                if (browser === view) unavailable()
                return true
            }
        }
        val actions = LinearLayout(this)
        actions.addView(Button(this).apply {
            text = "取消"
            setOnClickListener { finish() }
        })
        actions.addView(Button(this).apply {
            text = "完成验证"
            setOnClickListener {
                val destination = site(web.url.orEmpty())
                if (!closing && destination != null && allowedMain(destination)) {
                    val cookieBundle = Bundle()
                    var total = 0
                    val manager = cookies
                    if (manager != null) {
                        for (host in allowedHosts) {
                            val probe = if (host == origin.first && origin.second != 443) {
                                "https://$host:${origin.second}/"
                            } else {
                                "https://$host/"
                            }
                            val raw = runCatching { manager.getCookie(probe)?.trim() }.getOrNull().orEmpty()
                            if (raw.isEmpty() || raw.length > MAX_COOKIE_PER_HOST || CONTROL_CHARS.containsMatchIn(raw)) continue
                            if (total + raw.length > MAX_TOTAL_COOKIES) break
                            cookieBundle.putString(host, raw)
                            total += raw.length
                        }
                    }
                    val ua = runCatching { web.settings.userAgentString?.trim() }.getOrNull()
                        ?.takeIf { it.isNotEmpty() && it.length <= MAX_UA_LENGTH && !CONTROL_CHARS.containsMatchIn(it) }
                    val payload = Intent().putExtra("cookies", cookieBundle).apply {
                        if (ua != null) putExtra("userAgent", ua)
                    }
                    setResult(RESULT_OK, payload)
                    finish()
                }
            }
        })
        val layout = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            addView(web, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f))
            addView(actions)
            setOnApplyWindowInsetsListener { view, insets ->
                val safe = insets.getInsets(WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout() or WindowInsets.Type.ime())
                view.setPadding(safe.left, safe.top, safe.right, safe.bottom)
                insets
            }
        }
        WindowCompat.setDecorFitsSystemWindows(window, false)
        setContentView(layout)
        web.loadUrl(target)
    }

    private fun unavailable() {
        if (!closing) setResult(RESULT_FIRST_USER)
        finish()
    }

    private fun clearPartition(done: () -> Unit) {
        val store = storage ?: return done()
        if (WebViewFeature.isFeatureSupported(WebViewFeature.DELETE_BROWSING_DATA)) {
            WebStorageCompat.deleteBrowsingData(store) { done() }
        } else {
            store.deleteAllData()
            val manager = checkNotNull(cookies)
            manager.removeAllCookies {
                manager.flush()
                done()
            }
        }
    }

    override fun onStop() {
        if (!closing) finish()
        super.onStop()
    }

    override fun finish() {
        if (closing) return
        closing = true
        timer.removeCallbacksAndMessages(null)
        if (!ownsPartition) return super.finish()
        release {
            timer.removeCallbacksAndMessages(null)
            super.finish()
        }
    }

    private fun release(done: () -> Unit) {
        ownsPartition = false
        val web = browser
        browser = null
        if (web != null) {
            (web.parent as? ViewGroup)?.removeView(web)
            runCatching { web.stopLoading() }
            // 绑定分区前失败时绝不清理默认数据。
            if (storage != null) runCatching { web.clearCache(true) }
            runCatching { web.destroy() }
        }
        // 清理失败时拒绝下次复用。窗口销毁不能被 WebView 内核卡住。
        var answered = false
        fun answer() {
            if (answered) return
            answered = true
            done()
        }
        timer.postDelayed({
            setResult(RESULT_FIRST_USER)
            answer()
        }, 3000)
        try {
            clearPartition {
                busy = false
                answer()
            }
        } catch (_: Exception) {
            setResult(RESULT_FIRST_USER)
            answer()
        }
    }

    override fun onDestroy() {
        closing = true
        timer.removeCallbacksAndMessages(null)
        if (ownsPartition) release {}
        super.onDestroy()
    }
}
