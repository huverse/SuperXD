package com.superxd.superxd

import android.annotation.SuppressLint
import android.app.Activity
import android.app.Application
import android.app.Service
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.content.res.ColorStateList
import android.content.res.Configuration
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.ColorFilter
import android.graphics.Paint
import android.graphics.Path
import android.graphics.PixelFormat
import android.graphics.RectF
import android.graphics.Typeface
import android.graphics.drawable.Drawable
import android.graphics.drawable.GradientDrawable
import android.net.ConnectivityManager
import android.net.DnsResolver
import android.net.Network
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.CancellationSignal
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.Message
import android.os.Messenger
import android.os.Process
import android.os.ResultReceiver
import android.os.SharedMemory
import android.os.SystemClock
import android.system.OsConstants
import android.text.SpannableStringBuilder
import android.text.Spanned
import android.text.TextUtils
import android.text.style.ReplacementSpan
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.WindowInsets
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
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.ProgressBar
import android.widget.TextView
import android.window.OnBackInvokedCallback
import android.window.OnBackInvokedDispatcher
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsControllerCompat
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
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executor
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

private const val REQUEST_VERIFY_BASE = 0x5900
private const val REQUEST_VERIFY_COUNT = 256
private const val START = 1
private const val CANCEL = 2
private const val PARTITION = "superxd_anime_resolve"
private const val LISTENER = "SuperXdAnime"
private const val MAX_MANIFEST = 2 * 1024 * 1024
private const val MAX_COOKIE = 8192
private const val CLEAR_TIMEOUT = 3_000L
private const val DNS_CACHE_LIMIT = 128

private const val EXTRA_SESSION_ID = "sessionId"
private const val EXTRA_TARGET = "target"
private const val EXTRA_DEADLINE = "deadline"
private const val EXTRA_ALLOW_HTTP = "allowHttpMedia"
private const val EXTRA_VISIBILITY_RECEIVER = "visibilityReceiver"
private const val EXTRA_STATUS = "status"
private const val EXTRA_COOKIE = "cookie"
private const val EXTRA_USER_AGENT = "userAgent"
private const val VERIFY_EVENT_BACKGROUNDED = 1

private val sessionPattern = Regex("[0-9a-f]{32}")
private val labelPattern = Regex("[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?")
private val authorityPattern = Regex("^(https?)://(\\[[0-9a-fA-F:.]{2,45}]|[a-zA-Z0-9.-]{1,253})(?::([1-9][0-9]{0,4}))?(?:[/?#]|$)")
private val privateSuffixes = setOf("localhost", "local", "internal", "lan", "localdomain", "home", "arpa", "onion")
private val encodedControl = Regex("%(?:0[0-9a-f]|1[0-9a-f]|7f|5c)", RegexOption.IGNORE_CASE)
private val controlChars = Regex("[\\x00-\\x1f\\x7f]")

private enum class DnsOutcome { PUBLIC, PRIVATE, UNRESOLVED }
private data class VerifyTarget(val scheme: String, val host: String, val origin: String)

// 独立的守护线程池承接阻塞 DNS 回退与旧内核 Cookie flush，避免拖慢系统 ForkJoinPool 或主线程。
private val backgroundDnsExecutor = Executors.newFixedThreadPool(4) { runnable ->
    Thread(runnable, "SuperXdAnimeDns").apply { isDaemon = true }
}
private val backgroundIoExecutor = Executors.newSingleThreadExecutor { runnable ->
    Thread(runnable, "SuperXdAnimeIo").apply { isDaemon = true }
}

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

private fun hostMatchesExclusion(host: String, pattern: String): Boolean {
    val clean = pattern.trim().lowercase()
    if (clean.isEmpty()) return false
    if (clean == "*") return true
    val target = host.lowercase()
    if ('*' !in clean) {
        val suffix = clean.removePrefix(".")
        return target == suffix || target.endsWith(".$suffix")
    }
    val regex = Regex("^" + clean.split('*').joinToString(".*") { Regex.escape(it) } + "$")
    return regex.matches(target)
}

// 仅在确认当前主机实际走显式静态 HTTP(S) 代理（非 PAC 且未命中排除列表）时，
// 沿用 CampusHttp.publicOnly 的约定将远端域名解析交由代理；命中排除、PAC 或协议不匹配仍须本机 DNS 确认公网。
private fun usesExplicitProxyFor(context: Context, host: String, scheme: String): Boolean {
    val info = runCatching { context.getSystemService(ConnectivityManager::class.java)?.defaultProxy }.getOrNull()
    if (info != null) {
        val pac = info.pacFileUrl
        if (pac != null && pac != Uri.EMPTY) return false
        if (!info.host.isNullOrBlank() && info.port > 0) {
            return info.exclusionList.none { hostMatchesExclusion(host, it) }
        }
        return false
    }
    val key = if (scheme == "https") "https" else "http"
    val propHost = System.getProperty("$key.proxyHost")?.takeIf { it.isNotBlank() } ?: return false
    val defaultPort = if (scheme == "https") 443 else 80
    val propPort = System.getProperty("$key.proxyPort")?.toIntOrNull() ?: defaultPort
    if (propHost.isBlank() || propPort !in 1..65535) return false
    val nonProxy = System.getProperty("http.nonProxyHosts").orEmpty()
    if (nonProxy.isBlank()) return true
    return nonProxy.split('|').none { hostMatchesExclusion(host, it) }
}

private fun networkSnapshot(context: Context): Pair<Network?, String> {
    val cm = runCatching { context.getSystemService(ConnectivityManager::class.java) }.getOrNull()
    val network = runCatching { cm?.activeNetwork }.getOrNull()
    val info = runCatching { cm?.defaultProxy }.getOrNull()
    val proxy = if (info != null) {
        "${info.host.orEmpty()}:${info.port}:${info.pacFileUrl?.toString().orEmpty()}:${info.exclusionList.joinToString(",")}"
    } else {
        "${System.getProperty("http.proxyHost").orEmpty()}:${System.getProperty("http.proxyPort").orEmpty()}:" +
            "${System.getProperty("https.proxyHost").orEmpty()}:${System.getProperty("https.proxyPort").orEmpty()}:" +
            System.getProperty("http.nonProxyHosts").orEmpty()
    }
    return network to "${network?.toString().orEmpty()}|$proxy"
}

// 仅在 shouldInterceptRequest 的后台线程检查目标地址。解析绑定当前 Network 对象并在返回后复核网络与代理快照，
// 切网在途或未知/超时一律返回 UNRESOLVED，不缓存也不放行未确认目标。
private fun resolveDestination(
    context: Context,
    host: String,
    scheme: String,
    deadline: Long,
    cache: ConcurrentHashMap<String, Boolean>
): DnsOutcome {
    if (':' in host || host.substringAfterLast('.').all { it.isDigit() }) return DnsOutcome.PUBLIC
    if (usesExplicitProxyFor(context, host, scheme)) return DnsOutcome.PUBLIC
    val (network, beforeEpoch) = networkSnapshot(context)
    val key = "$beforeEpoch|$host"
    cache[key]?.let { allowed -> return if (allowed) DnsOutcome.PUBLIC else DnsOutcome.PRIVATE }
    val remaining = minOf(4000L, deadline - SystemClock.elapsedRealtime())
    if (remaining <= 0) return DnsOutcome.UNRESOLVED
    val addresses = queryDns(network, host, remaining)
        ?: fallbackDns(network, host, minOf(1500L, deadline - SystemClock.elapsedRealtime()))
    if (addresses.isNullOrEmpty()) return DnsOutcome.UNRESOLVED
    val (_, afterEpoch) = networkSnapshot(context)
    if (afterEpoch != beforeEpoch) return DnsOutcome.UNRESOLVED
    val allowed = addresses.all { publicAddress(it, resolved = true) }
    if (cache.size >= DNS_CACHE_LIMIT) cache.clear()
    cache[key] = allowed
    return if (allowed) DnsOutcome.PUBLIC else DnsOutcome.PRIVATE
}

private fun queryDns(network: Network?, host: String, timeoutMs: Long): List<InetAddress>? {
    if (timeoutMs <= 0) return null
    val signal = CancellationSignal()
    val answer = CompletableFuture<List<InetAddress>?>()
    return try {
        // DnsResolver 回调极轻（仅完成 CompletableFuture），直接执行避免被阻塞回退解析耗尽线程池。
        DnsResolver.getInstance().query(network, host, DnsResolver.FLAG_EMPTY, Executor(Runnable::run), signal,
            object : DnsResolver.Callback<List<InetAddress>> {
                override fun onAnswer(addresses: List<InetAddress>, rcode: Int) {
                    answer.complete(if (rcode == 0 && addresses.isNotEmpty()) addresses else null)
                }
                override fun onError(error: DnsResolver.DnsException) {
                    answer.complete(null)
                }
            })
        answer.get(timeoutMs, TimeUnit.MILLISECONDS)
    } catch (_: Exception) {
        signal.cancel()
        null
    }
}

private fun fallbackDns(network: Network?, host: String, timeoutMs: Long): List<InetAddress>? {
    if (timeoutMs <= 0) return null
    val future = CompletableFuture.supplyAsync(
        { runCatching { (network?.getAllByName(host) ?: InetAddress.getAllByName(host)).toList() }.getOrNull() },
        backgroundDnsExecutor
    )
    return try {
        future.get(timeoutMs, TimeUnit.MILLISECONDS)
    } catch (_: Exception) {
        future.cancel(true)
        null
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

// 验证页兼容第三方网页查询串中的常见未编码符号（如 {} [] |），协议、主机和端口仍按公网严格校验。
private fun verifySite(url: String, allowHttp: Boolean = true): VerifyTarget? {
    if (url.length !in 1..8192 || '\\' in url || controlChars.containsMatchIn(url) ||
        encodedControl.containsMatchIn(url)) return null
    val match = authorityPattern.find(url) ?: return null
    val scheme = match.groupValues[1].lowercase()
    if (scheme != "https" && !(allowHttp && scheme == "http")) return null
    val rawHost = match.groupValues[2].lowercase()
    val portText = match.groupValues[3]
    val port = if (portText.isEmpty()) null else portText.toIntOrNull()?.takeIf { it in 1..65535 } ?: return null
    if (!validAnimeHost(rawHost)) return null
    val host = rawHost.removeSurrounding("[", "]")
    val defaultPort = if (scheme == "https") 443 else 80
    val suffix = if (port == null || port == defaultPort) "" else ":$port"
    return VerifyTarget(scheme, host, "$scheme://$rawHost$suffix")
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
    val allowHttp = args["allowHttpMedia"] != false
    val uri = animeSite(target, allowHttp = allowHttp) ?: return null
    val timeout = args["timeoutMs"] as? Int ?: return null
    if (timeout !in 1..(if (verify) 300000 else 60000)) return null
    val request = Bundle().apply {
        putString(EXTRA_SESSION_ID, id)
        putLong(EXTRA_DEADLINE, SystemClock.elapsedRealtime() + timeout)
        putString(EXTRA_TARGET, target)
        putBoolean(EXTRA_ALLOW_HTTP, allowHttp)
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
        putString("template", template)
    }
}

private fun outcome(id: String, status: String, candidate: Map<String, String>? = null) =
    mapOf("sessionId" to id, "status" to status, "candidates" to listOfNotNull(candidate))

// 清单可达 2 MiB，不能放进 Binder 消息。匿名共享内存仅跨这两个进程，双方都及时解除映射并关闭句柄。
private fun sendOutcome(reply: Messenger, id: String, status: String, candidate: Bundle?, body: ByteArray?) {
    val data = Bundle().apply {
        putString(EXTRA_SESSION_ID, id)
        putString(EXTRA_STATUS, status)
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

class AnimeMediaResolveBridge(
    private val activity: Activity,
    private val channel: MethodChannel? = null
) : MethodChannel.MethodCallHandler {
    private val timer = Handler(Looper.getMainLooper())
    private var pending: Connection? = null
    private var pendingVerify: VerifyCall? = null
    private var verifySequence = 0
    private val unclaimedVerifyCodes = LinkedHashSet<Int>()
    private var resumed = false

    private class VerifyCall(
        val id: String,
        val requestCode: Int,
        val deadline: Long,
        val result: MethodChannel.Result,
        val expire: Runnable
    )

    init {
        val links = AnimeLinks()
        activity.intent?.let(links::onNewIntent)
        // 分屏时失去前台焦点仍可见，真正退到后台才结束后台观察。
        // 独立验证页 AnimeVerifyActivity 启动时会覆盖主宿主并触发 onStop，故不在此取消验证会话。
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
            override fun onActivityDestroyed(activity: Activity) = close()
            override fun onActivityCreated(activity: Activity, state: Bundle?) {}
            override fun onActivityStarted(activity: Activity) {}
            override fun onActivityResumed(activity: Activity) {}
            override fun onActivityPaused(activity: Activity) {}
            override fun onActivitySaveInstanceState(activity: Activity, state: Bundle) {}
        })
    }

    fun onResume() {
        resumed = true
        val verify = pendingVerify ?: return
        val remaining = verify.deadline - SystemClock.elapsedRealtime()
        if (remaining <= 0) {
            finishVerify(verify.id, "timedOut")
        } else {
            // 系统深睡后 Handler 的 uptime 计时可能落后于 elapsedRealtime，回到前台重对齐截止时间。
            timer.removeCallbacks(verify.expire)
            timer.postDelayed(verify.expire, remaining)
        }
    }

    fun onPause() {
        resumed = activity.isInMultiWindowMode && !activity.isFinishing && !activity.isDestroyed
    }

    fun close() {
        cancel()
        cancelVerify()
        unclaimedVerifyCodes.clear()
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (call.method !in setOf("resolve", "verifySource", "cancel")) return result.notImplemented()
        val args = call.arguments as? Map<*, *>
        val id = args?.get(EXTRA_SESSION_ID) as? String
        if (args == null || id == null || !sessionPattern.matches(id)) return result.error("ARGUMENT", "会话不可用", null)
        if (call.method == "cancel") {
            if (pending?.id == id) cancel()
            if (pendingVerify?.id == id) cancelVerify()
            return result.success(null)
        }
        cancel()
        cancelVerify()
        val verify = call.method == "verifySource"
        val data = requestData(args, id, verify) ?: return result.success(outcome(id, "blocked"))
        if (!resumed || activity.isFinishing || activity.isDestroyed) {
            return result.success(outcome(id, "blocked"))
        }
        if (verify) {
            startVerify(id, data, result)
            return
        }
        val connection = Connection(id, data, result)
        pending = connection
        connection.start()
    }

    // [人工决策-2026-12-24 17:20:00] 仅用户手动验证时上屏。WebView 和 Cookie 始终留在不导出的隔离进程。

    // 采用隔离进程 :anime_resolve 内不导出 Activity 承载验证页（与 MangaChallengeActivity 同架构），
    // 允许正常截屏与录屏，避免容器环境下跨进程嵌入视图黑屏闪烁；请求码按在途集合避让，防止回绕串话。
    private fun allocateVerifyRequestCode(): Int {
        repeat(REQUEST_VERIFY_COUNT) {
            val candidate = REQUEST_VERIFY_BASE + (verifySequence++ % REQUEST_VERIFY_COUNT)
            if (candidate !in unclaimedVerifyCodes) {
                unclaimedVerifyCodes.add(candidate)
                return candidate
            }
        }
        val evicted = unclaimedVerifyCodes.first()
        unclaimedVerifyCodes.remove(evicted)
        unclaimedVerifyCodes.add(evicted)
        return evicted
    }

    @Suppress("DEPRECATION")
    private fun startVerify(id: String, data: Bundle, result: MethodChannel.Result) {
        val deadline = data.getLong(EXTRA_DEADLINE)
        val remaining = deadline - SystemClock.elapsedRealtime()
        if (remaining <= 0) {
            result.success(mapOf(EXTRA_SESSION_ID to id, EXTRA_STATUS to "timedOut"))
            return
        }
        val requestCode = allocateVerifyRequestCode()
        val expire = Runnable { finishVerify(id, "timedOut") }
        val call = VerifyCall(id, requestCode, deadline, result, expire)
        pendingVerify = call
        timer.postDelayed(expire, remaining)
        val visibilityReceiver = object : ResultReceiver(timer) {
            override fun onReceiveResult(resultCode: Int, resultData: Bundle?) {
                if (resultCode != VERIFY_EVENT_BACKGROUNDED) return
                val eventId = resultData?.getString(EXTRA_SESSION_ID)
                val current = pendingVerify ?: return
                if (current.id == eventId && !resumed) {
                    releaseSafely {
                        channel?.invokeMethod("verifyBackgrounded", mapOf(EXTRA_SESSION_ID to current.id))
                    }
                }
            }
        }
        try {
            val launch = Intent(activity, AnimeVerifyActivity::class.java)
                .putExtra(EXTRA_SESSION_ID, id)
                .putExtra(EXTRA_TARGET, data.getString(EXTRA_TARGET))
                .putExtra(EXTRA_DEADLINE, deadline)
                .putExtra(EXTRA_ALLOW_HTTP, data.getBoolean(EXTRA_ALLOW_HTTP, true))
                .putExtra(EXTRA_VISIBILITY_RECEIVER, visibilityReceiver)
            activity.startActivityForResult(launch, requestCode)
        } catch (_: Exception) {
            unclaimedVerifyCodes.remove(requestCode)
            finishVerify(id, "unsupported")
        }
    }

    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode !in REQUEST_VERIFY_BASE until (REQUEST_VERIFY_BASE + REQUEST_VERIFY_COUNT)) return false
        unclaimedVerifyCodes.remove(requestCode)
        val call = pendingVerify
        val returnedId = data?.getStringExtra(EXTRA_SESSION_ID)
        if (call == null || call.requestCode != requestCode) {
            data?.replaceExtras(Bundle.EMPTY)
            return true
        }
        if (returnedId != null && returnedId != call.id) {
            data.replaceExtras(Bundle.EMPTY)
            return true
        }
        pendingVerify = null
        timer.removeCallbacks(call.expire)
        val expired = SystemClock.elapsedRealtime() >= call.deadline
        val payload = if (expired) {
            data?.replaceExtras(Bundle.EMPTY)
            mapOf(EXTRA_SESSION_ID to call.id, EXTRA_STATUS to "timedOut")
        } else if (resultCode == Activity.RESULT_OK && data != null && returnedId == call.id) {
            val status = data.getStringExtra(EXTRA_STATUS) ?: "cancelled"
            val cookie = data.getStringExtra(EXTRA_COOKIE)
            val agent = data.getStringExtra(EXTRA_USER_AGENT)
            data.replaceExtras(Bundle.EMPTY)
            buildMap {
                put(EXTRA_SESSION_ID, call.id)
                put(EXTRA_STATUS, status)
                if (status == "found") {
                    put(EXTRA_COOKIE, cookie.orEmpty())
                    put(EXTRA_USER_AGENT, agent.orEmpty())
                }
            }
        } else {
            data?.replaceExtras(Bundle.EMPTY)
            mapOf(EXTRA_SESSION_ID to call.id, EXTRA_STATUS to "cancelled")
        }
        call.result.success(payload)
        return true
    }

    private fun finishVerify(id: String, status: String) {
        val call = pendingVerify ?: return
        if (call.id != id) return
        pendingVerify = null
        timer.removeCallbacks(call.expire)
        releaseSafely { activity.finishActivity(call.requestCode) }
        call.result.success(mapOf(EXTRA_SESSION_ID to id, EXTRA_STATUS to status))
    }

    private fun cancelVerify() {
        val call = pendingVerify ?: return
        finishVerify(call.id, "cancelled")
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
        private val deadline = request.getLong(EXTRA_DEADLINE)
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
                dispatch(START)
            } catch (_: Exception) {
                finish("error")
            }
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
                data.getParcelable<SharedMemory>("body").use { memory ->
                    if (pending !== this || data.getString(EXTRA_SESSION_ID) != id) return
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
                    finish(data.getString(EXTRA_STATUS) ?: "error", row)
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
                    data = Bundle().apply { putString(EXTRA_SESSION_ID, id) }
                })
            }
            remote = null
            releaseSafely { activity.unbindService(this) }
            result.success(outcome(id, status, candidate))
        }
    }
}

// [人工决策-2026-12-23 19:05:06] 独立进程且不导出。绑定服务不抢宿主焦点，退后台由宿主主动解绑。
class AnimeMediaResolveService : Service() {
    private var bound = false
    private val messenger = Messenger(Handler(Looper.getMainLooper()) { command ->
        if (bound && command.sendingUid == Process.myUid()) {
            val id = command.data.getString(EXTRA_SESSION_ID)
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

// [人工决策-2026-12-24 17:20:00] 连播复用一台空白 WebView。首次进入、切源和手动验证隔离清理，失败后可重试。
private object AnimePartition {
    private var active: AnimeObservation? = null
    private var verifyOwner: AnimeVerifyActivity? = null
    private var idle: WebView? = null
    private var scope: Triple<String?, String, String?>? = null
    private var configured = false
    private var clean = false
    private var clearing = false
    private val clearWaiters = mutableListOf<(Boolean) -> Unit>()
    private lateinit var storage: WebStorage
    private lateinit var cookies: CookieManager
    private var useProfile = false
    private val timer = Handler(Looper.getMainLooper())
    private val expire = Runnable { if (active == null && verifyOwner == null) clearPartition() }

    fun ensureConfigured(context: Context) {
        val app = context.applicationContext
        check(Application.getProcessName() == "${app.packageName}:anime_resolve")
        if (!configured) {
            check(WebViewFeature.isStartupFeatureSupported(app, WebViewFeature.STARTUP_FEATURE_SET_DIRECTORY_BASE_PATHS))
            ProcessGlobalConfig.apply(ProcessGlobalConfig().setDirectoryBasePaths(
                app, File(app.noBackupFilesDir, PARTITION), File(app.cacheDir, PARTITION)
            ))
            configured = true
        }
        if (::storage.isInitialized) return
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

    fun start(session: AnimeObservation) {
        if (verifyOwner != null) {
            session.finish("blocked")
            return
        }
        active?.finish("cancelled")
        timer.removeCallbacks(expire)
        active = session
        session.arm()
        try {
            ensureConfigured(session.owner)
            if (clearing) return
            val reusable = scope != null && session.scope == scope && idle?.url == "about:blank"
            if (clean || reusable) load(session) else clearPartition()
        } catch (_: Exception) {
            session.finish("unsupported")
        }
    }

    fun beginVerify(
        activity: AnimeVerifyActivity,
        done: (cleared: Boolean, cookies: CookieManager?, useProfile: Boolean) -> Unit
    ) {
        val previous = verifyOwner
        if (previous != null && previous !== activity) previous.abortForReplacement()
        active?.finish("cancelled")
        active = null
        timer.removeCallbacks(expire)
        idle?.let(::destroy)
        idle = null
        scope = null
        clean = false
        verifyOwner = activity
        try {
            ensureConfigured(activity)
        } catch (_: Exception) {
            if (verifyOwner === activity) verifyOwner = null
            done(false, null, false)
            return
        }
        clearPartition { cleared ->
            if (verifyOwner !== activity) {
                done(false, null, false)
            } else {
                done(cleared, cookies, useProfile)
            }
        }
    }

    fun endVerify(activity: AnimeVerifyActivity, done: (Boolean) -> Unit) {
        clean = false
        scope = null
        if (!::storage.isInitialized) {
            if (verifyOwner === activity) verifyOwner = null
            done(true)
            return
        }
        clearPartition { cleared ->
            if (verifyOwner === activity) verifyOwner = null
            done(cleared)
        }
    }

    private fun load(session: AnimeObservation) {
        if (verifyOwner != null) {
            session.finish("blocked")
            return
        }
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

    private fun destroy(web: WebView) {
        releaseSafely { web.clearCache(true) }
        releaseSafely { web.destroy() }
    }

    fun release(session: AnimeObservation, web: WebView?, reusable: Boolean) {
        if (active === session) active = null
        if (web == null) return
        if (verifyOwner == null && reusable && runCatching {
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
                    if (idle === view) clearPartition()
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
        clearPartition()
    }

    fun clearPartition(done: ((Boolean) -> Unit)? = null) {
        if (done != null) clearWaiters.add(done)
        if (!::storage.isInitialized) {
            flushWaiters(true)
            return
        }
        if (clearing) return
        clearing = true
        scope = null
        idle?.let(::destroy)
        idle = null
        var answered = false
        lateinit var timeout: Runnable
        fun finishClear(cleared: Boolean) {
            if (answered) return
            answered = true
            timer.removeCallbacks(timeout)
            clearing = false
            clean = cleared && verifyOwner == null
            flushWaiters(cleared)
            if (verifyOwner == null) {
                if (cleared) active?.let(::load) else active?.finish("error")
            }
        }
        timeout = Runnable { finishClear(false) }
        timer.postDelayed(timeout, CLEAR_TIMEOUT)
        try {
            if (WebViewFeature.isFeatureSupported(WebViewFeature.DELETE_BROWSING_DATA)) {
                WebStorageCompat.deleteBrowsingData(storage) { finishClear(true) }
            } else {
                storage.deleteAllData()
                cookies.removeAllCookies {
                    if (answered) return@removeAllCookies
                    backgroundIoExecutor.execute {
                        val flushed = runCatching { cookies.flush() }.isSuccess
                        timer.post { if (!answered) finishClear(flushed) }
                    }
                }
            }
        } catch (_: Exception) {
            finishClear(false)
        }
    }

    private fun flushWaiters(cleared: Boolean) {
        if (clearWaiters.isEmpty()) return
        val callbacks = clearWaiters.toList()
        clearWaiters.clear()
        callbacks.forEach { it(cleared) }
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

private enum class VerifyGlyph { REFRESH, CLOSE, CHECK }

// 轻量 18dp 线性矢量图标，替代系统旧版位图图标，保证高分屏与深浅色对比度清晰。
private class VerifyGlyphDrawable(
    private val glyph: VerifyGlyph,
    private val sizePx: Int,
    private val strokePx: Float,
    color: Int
) : Drawable() {
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        this.color = color
        style = Paint.Style.STROKE
        strokeWidth = strokePx
        strokeCap = Paint.Cap.ROUND
        strokeJoin = Paint.Join.ROUND
    }

    init {
        setBounds(0, 0, sizePx, sizePx)
    }

    override fun getIntrinsicWidth(): Int = sizePx
    override fun getIntrinsicHeight(): Int = sizePx

    override fun draw(canvas: Canvas) {
        val w = bounds.width().toFloat()
        val h = bounds.height().toFloat()
        val left = bounds.left.toFloat()
        val top = bounds.top.toFloat()
        when (glyph) {
            VerifyGlyph.CLOSE -> {
                val p = w * 0.26f
                canvas.drawLine(left + p, top + p, left + w - p, top + h - p, paint)
                canvas.drawLine(left + w - p, top + p, left + p, top + h - p, paint)
            }
            VerifyGlyph.CHECK -> {
                val path = Path().apply {
                    moveTo(left + w * 0.20f, top + h * 0.52f)
                    lineTo(left + w * 0.42f, top + h * 0.74f)
                    lineTo(left + w * 0.80f, top + h * 0.28f)
                }
                canvas.drawPath(path, paint)
            }
            VerifyGlyph.REFRESH -> {
                val pad = w * 0.20f
                val oval = RectF(left + pad, top + pad, left + w - pad, top + h - pad)
                canvas.drawArc(oval, 40f, 291f, false, paint)
                val tipX = left + w * 0.762f
                val tipY = top + h * 0.355f
                val arrow = w * 0.16f
                canvas.drawLine(tipX, tipY, tipX, tipY - arrow, paint)
                canvas.drawLine(tipX, tipY, tipX - arrow, tipY, paint)
            }
        }
    }

    override fun setAlpha(alpha: Int) {
        paint.alpha = alpha
    }

    override fun setColorFilter(colorFilter: ColorFilter?) {
        paint.colorFilter = colorFilter
    }

    @Deprecated("Deprecated in Java")
    override fun getOpacity(): Int = PixelFormat.TRANSLUCENT
}

// 将矢量图标与中文文案作为一个居中整体排版，避免宽胶囊按钮内图标贴边、文案居中的视觉分离。
private class CenteredGlyphSpan(
    private val drawable: Drawable,
    private val gapPx: Int
) : ReplacementSpan() {
    override fun getSize(
        paint: Paint,
        text: CharSequence,
        start: Int,
        end: Int,
        fm: Paint.FontMetricsInt?
    ): Int = drawable.intrinsicWidth + gapPx

    override fun draw(
        canvas: Canvas,
        text: CharSequence,
        start: Int,
        end: Int,
        x: Float,
        top: Int,
        y: Int,
        bottom: Int,
        paint: Paint
    ) {
        val metrics = paint.fontMetricsInt
        val centerY = y + (metrics.ascent + metrics.descent) / 2f
        val dy = centerY - drawable.intrinsicHeight / 2f
        canvas.save()
        canvas.translate(x, dy)
        drawable.draw(canvas)
        canvas.restore()
    }
}

// 独立进程 :anime_resolve 内承载番源手动验证页。保留隔离分区、无痕清理、绝对截止时间复核与切应用不断开，
// 不设防截屏标记；网络/DNS 未确认的请求拦截但不主动杀页，支持原位刷新与手势验证子窗。
class AnimeVerifyActivity : Activity() {
    private val timer = Handler(Looper.getMainLooper())
    private val expiry = Runnable { finishWithStatus("timedOut") }
    private val dnsCache = ConcurrentHashMap<String, Boolean>()
    private var sessionId = ""
    private var target = ""
    private var deadline = 0L
    private var allowHttp = true
    private var ownsPartition = false
    @Volatile private var closing = false
    private var finalStatus = "cancelled"
    private var finalCookie: String? = null
    private var finalAgent: String? = null
    private var browser: WebView? = null
    private var popup: WebView? = null
    private var cookies: CookieManager? = null
    private var useProfile = false
    private var backCallback: OnBackInvokedCallback? = null
    private var visibilityReceiver: ResultReceiver? = null
    private var currentPageBg: Int = Color.WHITE

    private lateinit var root: LinearLayout
    private lateinit var topBar: LinearLayout
    private lateinit var bottomBar: LinearLayout
    private lateinit var topDivider: View
    private lateinit var bottomDivider: View
    private lateinit var content: FrameLayout
    private lateinit var location: TextView
    private lateinit var progress: ProgressBar
    private lateinit var reloadButton: Button
    private lateinit var cancelButton: Button
    private lateinit var completeButton: Button

    private fun expired(): Boolean = SystemClock.elapsedRealtime() >= deadline

    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        // 保留非敏感 sessionId 在 Intent 上，确保同进程异常重建时仍能回传归属而不令宿主悬挂。
        sessionId = intent.getStringExtra(EXTRA_SESSION_ID).orEmpty()
        target = intent.getStringExtra(EXTRA_TARGET).orEmpty()
        deadline = intent.getLongExtra(EXTRA_DEADLINE, 0L)
        allowHttp = intent.getBooleanExtra(EXTRA_ALLOW_HTTP, true)
        visibilityReceiver = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            intent.getParcelableExtra(EXTRA_VISIBILITY_RECEIVER, ResultReceiver::class.java)
        } else {
            @Suppress("DEPRECATION")
            intent.getParcelableExtra(EXTRA_VISIBILITY_RECEIVER)
        }
        intent.removeExtra(EXTRA_TARGET)
        intent.removeExtra(EXTRA_DEADLINE)
        intent.removeExtra(EXTRA_ALLOW_HTTP)
        intent.removeExtra(EXTRA_VISIBILITY_RECEIVER)

        if (state != null) {
            finishWithStatus("cancelled")
            return
        }
        val origin = animeSite(target, allowHttp = allowHttp)?.origin()
        if (!sessionPattern.matches(sessionId) || origin == null ||
            Application.getProcessName() != "$packageName:anime_resolve") {
            finishWithStatus("unsupported")
            return
        }
        val remaining = deadline - SystemClock.elapsedRealtime()
        if (remaining <= 0) {
            finishWithStatus("timedOut")
            return
        }
        timer.postDelayed(expiry, remaining)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            val callback = OnBackInvokedCallback { handleBack() }
            backCallback = callback
            onBackInvokedDispatcher.registerOnBackInvokedCallback(OnBackInvokedDispatcher.PRIORITY_DEFAULT, callback)
        }
        buildLayout(origin)
        ownsPartition = true
        AnimePartition.beginVerify(this) { cleared, manager, profile ->
            if (closing || isDestroyed) return@beginVerify
            if (expired()) {
                finishWithStatus("timedOut")
                return@beginVerify
            }
            if (!cleared || manager == null) {
                finishWithStatus("unsupported")
                return@beginVerify
            }
            cookies = manager
            useProfile = profile
            try {
                mountWebView()
            } catch (_: Exception) {
                finishWithStatus("unsupported")
            }
        }
    }

    override fun onResume() {
        super.onResume()
        if (closing || !ownsPartition) return
        val remaining = deadline - SystemClock.elapsedRealtime()
        if (remaining <= 0) {
            finishWithStatus("timedOut")
        } else {
            timer.removeCallbacks(expiry)
            timer.postDelayed(expiry, remaining)
        }
    }

    override fun onStop() {
        super.onStop()
        // 验证页真正退到后台（如按 Home 或切其他应用）时通知宿主停止其他番源并行搜索，但不取消当前验证。
        if (!closing && !isFinishing && !isChangingConfigurations) {
            releaseSafely {
                visibilityReceiver?.send(VERIFY_EVENT_BACKGROUNDED, Bundle().apply {
                    putString(EXTRA_SESSION_ID, sessionId)
                })
            }
        }
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        if (::root.isInitialized) applyThemeColors(newConfig)
    }

    private fun dp(value: Int): Int = (value * resources.displayMetrics.density).toInt()

    private fun pillBackground(color: Int, radiusDp: Int = 22): GradientDrawable =
        GradientDrawable().apply {
            shape = GradientDrawable.RECTANGLE
            cornerRadius = dp(radiusDp).toFloat()
            setColor(color)
        }

    private fun glyph(kind: VerifyGlyph, color: Int): Drawable =
        VerifyGlyphDrawable(kind, dp(18), (1.75f * resources.displayMetrics.density).coerceAtLeast(2f), color)

    private fun setButtonLabel(button: Button, kind: VerifyGlyph, color: Int, label: String, gapDp: Int = 6) {
        val contentText = SpannableStringBuilder(" $label").apply {
            setSpan(CenteredGlyphSpan(glyph(kind, color), dp(gapDp)), 0, 1, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
        }
        button.text = contentText
        button.contentDescription = label
    }

    private fun applyThemeColors(config: Configuration) {
        val dark = (config.uiMode and Configuration.UI_MODE_NIGHT_MASK) == Configuration.UI_MODE_NIGHT_YES
        val barBg = if (dark) Color.parseColor("#171C26") else Color.parseColor("#FFFFFF")
        val pageBg = if (dark) Color.parseColor("#10131A") else Color.parseColor("#F6F8FB")
        val dividerColor = if (dark) Color.parseColor("#24FFFFFF") else Color.parseColor("#18000000")
        val primaryText = if (dark) Color.parseColor("#F1F5F9") else Color.parseColor("#161B26")
        // 深色与浅色主按钮白字对比度均 ≥ 5.1:1（WCAG AA）。
        val accentBg = if (dark) Color.parseColor("#2563EB") else Color.parseColor("#1D4ED8")
        val secondaryBg = if (dark) Color.parseColor("#262E3D") else Color.parseColor("#EEF2F7")
        val secondaryText = if (dark) Color.parseColor("#E2E8F0") else Color.parseColor("#161B26")
        currentPageBg = pageBg

        WindowInsetsControllerCompat(window, window.decorView).apply {
            isAppearanceLightStatusBars = !dark
            isAppearanceLightNavigationBars = !dark
        }
        root.setBackgroundColor(barBg)
        topBar.setBackgroundColor(barBg)
        bottomBar.setBackgroundColor(barBg)
        topDivider.setBackgroundColor(dividerColor)
        bottomDivider.setBackgroundColor(dividerColor)
        content.setBackgroundColor(pageBg)
        location.setTextColor(primaryText)
        progress.setBackgroundColor(barBg)
        progress.progressTintList = ColorStateList.valueOf(accentBg)
        progress.indeterminateTintList = ColorStateList.valueOf(accentBg)

        reloadButton.setTextColor(secondaryText)
        reloadButton.background = pillBackground(secondaryBg, 22)
        setButtonLabel(reloadButton, VerifyGlyph.REFRESH, secondaryText, "刷新", gapDp = 5)

        cancelButton.setTextColor(secondaryText)
        cancelButton.background = pillBackground(secondaryBg, 22)
        setButtonLabel(cancelButton, VerifyGlyph.CLOSE, secondaryText, "取消", gapDp = 6)

        completeButton.setTextColor(Color.WHITE)
        completeButton.background = pillBackground(accentBg, 22)
        setButtonLabel(
            completeButton,
            if (popup != null) VerifyGlyph.CLOSE else VerifyGlyph.CHECK,
            Color.WHITE,
            if (popup != null) "关闭弹窗" else "完成验证",
            gapDp = 6
        )
    }

    private fun buildLayout(initialOrigin: String) {
        WindowCompat.setDecorFitsSystemWindows(window, false)

        location = TextView(this).apply {
            text = initialOrigin
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.MIDDLE
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 15f)
            typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
        }

        reloadButton = Button(this).apply {
            isAllCaps = false
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
            stateListAnimator = null
            gravity = Gravity.CENTER
            minWidth = 0
            minimumWidth = dp(76)
            minHeight = dp(48)
            minimumHeight = dp(48)
            setPadding(dp(14), 0, dp(14), 0)
            setOnClickListener {
                if (closing) return@setOnClickListener
                if (expired()) return@setOnClickListener finishWithStatus("timedOut")
                dnsCache.clear()
                val active = popup ?: browser
                if (active != null) {
                    progress.isIndeterminate = false
                    progress.progress = 10
                    progress.visibility = View.VISIBLE
                    if (active.url.isNullOrEmpty()) active.loadUrl(target) else active.reload()
                }
            }
        }

        topBar = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            minimumHeight = dp(56)
            setPadding(dp(16), dp(6), dp(12), dp(6))
            addView(location, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply {
                marginEnd = dp(10)
            })
            addView(reloadButton, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(48)))
        }

        progress = ProgressBar(this, null, android.R.attr.progressBarStyleHorizontal).apply {
            max = 100
            isIndeterminate = true
        }

        topDivider = View(this)
        bottomDivider = View(this)
        content = FrameLayout(this)

        cancelButton = Button(this).apply {
            isAllCaps = false
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 15f)
            typeface = Typeface.DEFAULT_BOLD
            stateListAnimator = null
            gravity = Gravity.CENTER
            setPadding(dp(16), 0, dp(16), 0)
            setOnClickListener { finishWithStatus("cancelled") }
        }

        completeButton = Button(this).apply {
            isAllCaps = false
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 15f)
            typeface = Typeface.DEFAULT_BOLD
            stateListAnimator = null
            gravity = Gravity.CENTER
            setPadding(dp(16), 0, dp(16), 0)
            setOnClickListener { onPrimaryAction() }
        }

        bottomBar = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(16), dp(10), dp(16), dp(10))
            addView(cancelButton, LinearLayout.LayoutParams(0, dp(48), 1f).apply { marginEnd = dp(12) })
            addView(completeButton, LinearLayout.LayoutParams(0, dp(48), 1f))
        }

        root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            addView(topBar, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
            addView(progress, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(3)))
            addView(topDivider, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 1))
            addView(content, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f))
            addView(bottomDivider, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 1))
            addView(bottomBar, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
            setOnApplyWindowInsetsListener { view, insets ->
                val safe = insets.getInsets(
                    WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout() or WindowInsets.Type.ime()
                )
                view.setPadding(safe.left, safe.top, safe.right, safe.bottom)
                insets
            }
        }
        applyThemeColors(resources.configuration)
        setContentView(root)
    }

    @SuppressLint("SetJavaScriptEnabled")
    private fun configureWebView(web: WebView, client: WebViewClient, chrome: WebChromeClient) {
        if (useProfile) WebViewCompat.setProfile(web, PARTITION)
        cookies?.setAcceptThirdPartyCookies(web, true)
        // 首帧绘制前使用当前深浅色页底，避免深色模式进入验证页时整屏闪白；首帧提交后恢复标准网页底色。
        web.setBackgroundColor(currentPageBg)
        web.isSaveEnabled = false
        web.importantForAutofill = View.IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS
        web.setDownloadListener { _, _, _, _, _ -> }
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
            loadsImagesAutomatically = true
            blockNetworkLoads = false
        }
        web.webChromeClient = chrome
        web.webViewClient = client
    }

    private fun mountWebView() {
        val web = WebView(this)
        browser = web
        content.addView(web, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))

        val client = object : WebViewClient() {
            private fun internalResource(request: WebResourceRequest) = !request.isForMainFrame &&
                (request.url.toString() == "about:blank" || request.url.toString() == "about:srcdoc" ||
                    request.url.scheme in setOf("blob", "data"))

            override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
                if (closing || expired()) {
                    if (expired() && !closing) timer.post { finishWithStatus("timedOut") }
                    return true
                }
                if (internalResource(request)) return false
                return verifySite(request.url.toString(), allowHttp = allowHttp) == null
            }

            override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse? {
                if (closing) return WebResourceResponse("text/plain", "utf-8", 403, "Forbidden", emptyMap(), null)
                if (expired()) {
                    timer.post { finishWithStatus("timedOut") }
                    return WebResourceResponse("text/plain", "utf-8", 503, "Service Unavailable", emptyMap(), null)
                }
                if (internalResource(request)) return null
                val site = verifySite(request.url.toString(), allowHttp = allowHttp)
                    ?: return WebResourceResponse("text/plain", "utf-8", 403, "Forbidden", emptyMap(), null)
                val verdict = resolveDestination(this@AnimeVerifyActivity, site.host, site.scheme, deadline, dnsCache)
                if (closing) return WebResourceResponse("text/plain", "utf-8", 403, "Forbidden", emptyMap(), null)
                if (expired()) {
                    timer.post { finishWithStatus("timedOut") }
                    return WebResourceResponse("text/plain", "utf-8", 503, "Service Unavailable", emptyMap(), null)
                }
                // 未确认公网（含 PRIVATE 与 UNRESOLVED）一律拒绝加载，同时保留验证页以便用户点刷新重试。
                return when (verdict) {
                    DnsOutcome.PUBLIC -> null
                    DnsOutcome.PRIVATE -> WebResourceResponse("text/plain", "utf-8", 403, "Forbidden", emptyMap(), null)
                    DnsOutcome.UNRESOLVED -> WebResourceResponse("text/plain", "utf-8", 503, "Service Unavailable", emptyMap(), null)
                }
            }

            override fun onPageStarted(view: WebView, url: String, favicon: android.graphics.Bitmap?) {
                if (closing || url == "about:blank") return
                if (expired()) return finishWithStatus("timedOut")
                val site = verifySite(url, allowHttp = allowHttp)
                if (site == null) {
                    if (view === popup) closePopup()
                    return
                }
                if (view === (popup ?: browser)) {
                    location.text = site.origin
                    progress.isIndeterminate = false
                    progress.visibility = View.VISIBLE
                }
            }

            override fun onPageCommitVisible(view: WebView, url: String) {
                if (!closing && url != "about:blank") {
                    view.setBackgroundColor(Color.WHITE)
                }
            }

            override fun onPageFinished(view: WebView, url: String) {
                if (closing || url == "about:blank") return
                val site = verifySite(url, allowHttp = allowHttp) ?: return
                if (view === (popup ?: browser)) {
                    location.text = site.origin
                    progress.visibility = View.INVISIBLE
                }
            }

            override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean {
                if (view === popup) closePopup() else if (view === browser) finishWithStatus("error")
                return true
            }
        }

        val chrome = object : WebChromeClient() {
            override fun onConsoleMessage(message: ConsoleMessage): Boolean = true

            override fun onProgressChanged(view: WebView, newProgress: Int) {
                if (closing || view !== (popup ?: browser)) return
                progress.isIndeterminate = false
                progress.progress = newProgress
                progress.visibility = if (newProgress >= 100) View.INVISIBLE else View.VISIBLE
            }

            private fun reject(result: JsResult): Boolean {
                result.cancel()
                return true
            }

            override fun onJsAlert(view: WebView, url: String, message: String, result: JsResult) = reject(result)
            override fun onJsConfirm(view: WebView, url: String, message: String, result: JsResult) = reject(result)
            override fun onJsBeforeUnload(view: WebView, url: String, message: String, result: JsResult) = reject(result)
            override fun onJsPrompt(view: WebView, url: String, message: String, defaultValue: String?, result: JsPromptResult) =
                reject(result)

            // 仅允许用户手势从主验证页打开一个同分区子窗（如第三方验证码弹窗），不跳出应用。
            override fun onCreateWindow(view: WebView, isDialog: Boolean, isUserGesture: Boolean, resultMsg: Message): Boolean {
                if (view !== browser || popup != null || closing || expired() || !isUserGesture || isFinishing || isDestroyed) {
                    return false
                }
                val transport = resultMsg.obj as? WebView.WebViewTransport ?: return false
                return try {
                    val child = WebView(this@AnimeVerifyActivity)
                    popup = child
                    configureWebView(child, client, this)
                    content.addView(child, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
                    setButtonLabel(completeButton, VerifyGlyph.CLOSE, Color.WHITE, "关闭弹窗", gapDp = 6)
                    transport.webView = child
                    resultMsg.sendToTarget()
                    true
                } catch (_: Exception) {
                    closePopup()
                    false
                }
            }

            override fun onCloseWindow(window: WebView) {
                if (window === popup) closePopup()
            }
        }

        configureWebView(web, client, chrome)
        web.loadUrl(target)
    }

    private fun closePopup() {
        val child = popup ?: return
        popup = null
        disposeWeb(child)
        setButtonLabel(completeButton, VerifyGlyph.CHECK, Color.WHITE, "完成验证", gapDp = 6)
        progress.visibility = View.INVISIBLE
        val current = browser?.url.orEmpty()
        verifySite(current, allowHttp = allowHttp)?.let { location.text = it.origin }
    }

    private fun onPrimaryAction() {
        if (closing) return
        if (expired()) {
            finishWithStatus("timedOut")
            return
        }
        if (popup != null) {
            closePopup()
            return
        }
        val web = browser ?: return
        val currentUrl = web.url.orEmpty()
        if (currentUrl.isEmpty() || verifySite(currentUrl, allowHttp = allowHttp) == null) return
        val cookie = runCatching { cookies?.getCookie(target).header(MAX_COOKIE) }.getOrNull().orEmpty()
        val agent = runCatching { web.settings.userAgentString.header(512) }.getOrNull().orEmpty()
        if (expired()) {
            finishWithStatus("timedOut")
            return
        }
        finishWithStatus("found", cookie, agent)
    }

    private fun handleBack() {
        if (popup != null) closePopup() else finishWithStatus("cancelled")
    }

    @Suppress("DEPRECATION")
    override fun onBackPressed() {
        handleBack()
    }

    fun abortForReplacement() {
        finishWithStatus("cancelled")
    }

    private fun finishWithStatus(status: String, cookie: String? = null, agent: String? = null) {
        if (closing) return
        finalStatus = status
        finalCookie = cookie
        finalAgent = agent
        finish()
    }

    private fun disposeWeb(web: WebView) {
        releaseSafely { (web.parent as? ViewGroup)?.removeView(web) }
        releaseSafely { web.stopLoading() }
        releaseSafely { web.clearCache(true) }
        releaseSafely { web.destroy() }
    }

    private fun publishResult(cleaned: Boolean) {
        val status = when {
            finalStatus == "found" && expired() -> "timedOut"
            finalStatus == "found" && !cleaned -> "error"
            else -> finalStatus
        }
        val payload = Intent()
            .putExtra(EXTRA_SESSION_ID, sessionId)
            .putExtra(EXTRA_STATUS, status)
            .apply {
                if (status == "found") {
                    putExtra(EXTRA_COOKIE, finalCookie.orEmpty())
                    putExtra(EXTRA_USER_AGENT, finalAgent.orEmpty())
                }
            }
        setResult(if (status == "cancelled") RESULT_CANCELED else RESULT_OK, payload)
    }

    override fun finish() {
        if (closing) return
        closing = true
        timer.removeCallbacks(expiry)
        dnsCache.clear()
        if (!ownsPartition) {
            publishResult(true)
            super.finish()
            return
        }
        release { cleaned ->
            publishResult(cleaned)
            if (!isDestroyed) super.finish()
        }
    }

    private fun release(done: (Boolean) -> Unit) {
        ownsPartition = false
        val child = popup
        popup = null
        child?.let(::disposeWeb)
        val main = browser
        browser = null
        main?.let(::disposeWeb)
        AnimePartition.endVerify(this, done)
    }

    override fun onDestroy() {
        closing = true
        timer.removeCallbacks(expiry)
        dnsCache.clear()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            backCallback?.let { releaseSafely { onBackInvokedDispatcher.unregisterOnBackInvokedCallback(it) } }
            backCallback = null
        }
        if (ownsPartition) release {}
        super.onDestroy()
    }
}

private class AnimeObservation(
    val owner: Service,
    private val request: Bundle,
    val id: String,
    private val reply: Messenger
) {
    private val target = checkNotNull(request.getString(EXTRA_TARGET))
    // 切换授权或验证过期后不能沿用旧页面的 Cookie。
    val scope = Triple(request.getString("sourceId"), URI(target).origin(), request.getString("cookie"))
    private val timer = Handler(Looper.getMainLooper())
    private val deadline = request.getLong(EXTRA_DEADLINE)
    private val dnsCache = ConcurrentHashMap<String, Boolean>()
    private val intercepted = AtomicBoolean()
    private var browser: WebView? = null
    private var scriptHandler: ScriptHandler? = null
    private lateinit var cookies: CookieManager
    @Volatile private var closed = false

    fun arm() {
        timer.postDelayed({ finish("timedOut") }, deadline - SystemClock.elapsedRealtime())
    }

    fun load(previous: WebView?, manager: CookieManager, useProfile: Boolean) {
        browser = previous
        if (closed) return
        if (SystemClock.elapsedRealtime() >= deadline) return finish("timedOut")
        try {
            cookies = manager
            val script = request.getString("template")?.replace("__ANIME_SESSION__", id)
                ?.replace("__ANIME_LEGACY__", request.getBoolean("legacy").toString())
                ?.replace("__ANIME_HTTP__", request.getBoolean(EXTRA_ALLOW_HTTP).toString())
            val web = previous ?: WebView(owner.applicationContext)
            browser = web
            if (previous == null && useProfile) WebViewCompat.setProfile(web, PARTITION)
            cookies.setAcceptThirdPartyCookies(web, true)
            observe(web, script)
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
            found(site, format, "GET", "intercept", agent = agent)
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
            loadsImagesAutomatically = false
            blockNetworkLoads = false
            userAgentString = request.getString("userAgent") ?: WebSettings.getDefaultUserAgent(web.context)
        }
        if (WebViewFeature.isFeatureSupported(WebViewFeature.MUTE_AUDIO)) {
            WebViewCompat.setAudioMuted(web, true)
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
                if (site == null || site.path.substringAfterLast('/').equals("devtools-detector.js", true) ||
                    resolveDestination(owner, site.host, site.scheme, deadline, dnsCache) != DnsOutcome.PUBLIC || closed) {
                    if (request.isForMainFrame && !closed) timer.post { finish("blocked") }
                    return WebResourceResponse("text/plain", "utf-8", 403, "Forbidden", emptyMap(), null)
                }
                if (request.method != "GET" ||
                    site.scheme == "http" && !this@AnimeObservation.request.getBoolean(EXTRA_ALLOW_HTTP)) return null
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
                if (animeSite(url) == null) return finish("blocked")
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
        if (closed || site.scheme == "http" && !request.getBoolean(EXTRA_ALLOW_HTTP)) return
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
        dnsCache.clear()
        val web = browser
        browser = null
        val detached = runCatching {
            scriptHandler?.remove()
            if (web != null && WebViewFeature.isFeatureSupported(WebViewFeature.WEB_MESSAGE_LISTENER)) {
                WebViewCompat.removeWebMessageListener(web, LISTENER)
            }
        }.isSuccess
        scriptHandler = null
        AnimePartition.release(this, web, detached && status == "found")
        try {
            sendOutcome(reply, id, status, candidate, body)
        } catch (_: Exception) {
            // 宿主可能已解绑，失败时不携带任何页面信息。
            releaseSafely { sendOutcome(reply, id, "error", null, null) }
        }
    }
}
