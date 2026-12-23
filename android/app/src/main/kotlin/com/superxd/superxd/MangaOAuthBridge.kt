package com.superxd.superxd

import android.app.Activity
import android.app.ActivityManager
import android.content.Intent
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.lang.ref.WeakReference
import java.net.URLDecoder

// Dart 先订阅再一次取走冷启动队列。四类入口各自限额，按收到的顺序交接。
internal class MangaOAuthBridge(private val activity: Activity) {
    private val handler = Handler(Looper.getMainLooper())
    private enum class Kind { MANGA_AUTH, MANGA_REPO, ANIME_AUTH, ANIME_REPO }
    private class Pending(val kind: Kind, val value: String, val deadline: Long)
    private val pending = mutableListOf<Pending>()
    private val expire = Runnable { updatePending() }
    private var channel: MethodChannel? = null
    private var ready = false

    // singleTop 只复用栈顶。浏览器从其他任务创建新宿主时，仍只交给原有引擎。
    fun receiveLaunch(intent: Intent): Boolean {
        if (intent.data?.scheme?.lowercase() !in schemes) return false
        val owner = active?.get()?.takeUnless {
            it.activity.isDestroyed || it.activity.isFinishing || it.activity.isChangingConfigurations
        }
        if (owner == null) {
            consume(intent)
            return false
        }
        owner.consume(intent) {
            // 只移动原有任务，不清掉覆盖在它上面的原生页面，也不再用 Intent 转发授权参数。
            val taskId = owner.activity.taskId
            if (taskId >= 0 && taskId != activity.taskId) {
                try {
                    activity.getSystemService(ActivityManager::class.java)?.appTasks
                        ?.firstOrNull { it.taskInfo.taskId == taskId }?.moveToFront()
                } catch (_: RuntimeException) {
                    // 系统拒绝移动时，Dart 仍会在原宿主下次恢复前台时处理回调。
                }
            }
        }
        return true
    }

    fun markActive() {
        if (channel != null) active = WeakReference(this)
    }

    fun attach(messenger: BinaryMessenger) {
        ready = false
        channel = MethodChannel(messenger, "superxd/manga_oauth").also { channel ->
            channel.setMethodCallHandler { call, result ->
                if (call.method == "takePending") {
                    val now = SystemClock.elapsedRealtime()
                    val values = pending.filter { it.deadline > now }.map { it.value }
                    pending.clear()
                    handler.removeCallbacks(expire)
                    ready = true
                    result.success(values)
                } else {
                    result.notImplemented()
                }
            }
        }
        markActive()
    }

    fun consume(intent: Intent, onAccepted: () -> Unit = {}): Boolean {
        val uri = intent.data ?: return false
        if (uri.scheme?.lowercase() !in schemes) return false
        // 也截住同协议的非法回调，不交给其它插件或快捷入口。
        intent.data = null
        intent.clipData = null
        intent.replaceExtras(Bundle.EMPTY)
        if (intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0) return true
        if (intent.action != Intent.ACTION_VIEW) return true
        val value = uri.toString()
        val kind = callbackKind(value) ?: return true
        if (ready) {
            channel?.invokeMethod("callback", value)
        } else {
            updatePending(Pending(kind, value, SystemClock.elapsedRealtime() + 600_000L))
        }
        onAccepted()
        return true
    }

    private fun updatePending(item: Pending? = null) {
        handler.removeCallbacks(expire)
        val now = SystemClock.elapsedRealtime()
        pending.removeAll { it.deadline <= now }
        if (item != null && pending.none { it.value == item.value }) {
            if (pending.count { it.kind == item.kind } >= 4) {
                pending.removeAt(pending.indexOfFirst { it.kind == item.kind })
            }
            pending.add(item)
        }
        pending.firstOrNull()?.let { handler.postDelayed(expire, it.deadline - now) }
    }

    fun close() {
        if (active?.get() === this) active = null
        handler.removeCallbacks(expire)
        pending.clear()
        ready = false
        channel?.setMethodCallHandler(null)
        channel = null
    }

    private companion object {
        var active: WeakReference<MangaOAuthBridge>? = null
        val schemes = setOf("superxd-manga", "superxd-plugins", "superxd-anime")
        val callback = Regex("""superxd-manga://(?:oauth/(?:bangumi|mangabaka|anilist|myanimelist|shikimori)[?#]|add-repo\?)[^\x00-\x20\x7f]+""")
        const val repoPrefix = "superxd-plugins://add-repo?"
        const val animePrefix = "superxd-anime://oauth/bangumi?"

        fun validRepo(value: String): Boolean {
            if (value.length > 2048 || Regex("""(?i)[\\?#\s]|%(?![a-f0-9]{2})|%(?:0.|1.|7f|25|2e|2f|5c)|/\.{1,2}(?:/|$)""").containsMatchIn(value)) return false
            val match = Regex("""^https://([a-zA-Z0-9.-]{1,253})(?::([1-9][0-9]{0,4}))?(?:/|$)""").find(value) ?: return false
            val host = match.groupValues[1].lowercase()
            val suffix = host.substringAfterLast('.', "")
            return (match.groupValues[2].toIntOrNull() ?: 443) <= 65535 &&
                suffix.firstOrNull()?.isLetter() == true && suffix !in setOf("local", "localhost", "lan", "internal") &&
                host.split('.').all { it.matches(Regex("[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?")) }
        }

        fun callbackKind(value: String): Kind? {
            if (value.length > 8192) return null
            if (value.startsWith("superxd-manga:")) {
                if (!callback.matches(value)) return null
                return if (value.startsWith("superxd-manga://oauth/")) Kind.MANGA_AUTH else Kind.MANGA_REPO
            }
            val repo = value.startsWith(repoPrefix)
            if (if (repo) value.length > 4096 else !value.startsWith(animePrefix)) return null
            if (value.any { it !in '!'..'~' || it == '#' || it == '\\' }) return null
            val parts = value.substringAfter('?').split('&')
            if (parts.size !in 2..3) return null
            val fields = mutableMapOf<String, String>()
            for (part in parts) {
                val key = part.substringBefore('=')
                val field = try {
                    URLDecoder.decode(part.substringAfter('=', ""), "UTF-8")
                } catch (_: IllegalArgumentException) {
                    return null
                }
                if (field.isEmpty() || field.any { it !in '!'..'~' || it == '\\' } || fields.put(key, field) != null) return null
            }
            if (repo) {
                if (!validRepo(fields["url"] ?: "") ||
                    (fields.size == 3 && fields["fingerprint"]?.matches(Regex("[a-fA-F0-9]{64}")) != true)) return null
                return when (fields["module"]) {
                    "anime" -> Kind.ANIME_REPO
                    "manga" -> Kind.MANGA_REPO
                    else -> null
                }
            }
            if ("code" !in fields || fields["state"]?.matches(Regex("[a-zA-Z0-9_-]+")) != true ||
                (fields.size == 3 && fields["iss"] != "https://bgm.tv")) return null
            return Kind.ANIME_AUTH
        }
    }
}
