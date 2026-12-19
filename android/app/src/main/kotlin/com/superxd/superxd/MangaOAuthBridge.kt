package com.superxd.superxd

import android.app.Activity
import android.app.ActivityManager
import android.content.Intent
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.lang.ref.WeakReference

// 只留一条冷启动回调。Dart 先安装监听再取走待处理项，之后的回调直接推送。
internal class MangaOAuthBridge(private val activity: Activity) {
    private val handler = Handler(Looper.getMainLooper())
    private var pending: String? = null
    private val expire = Runnable { pending = null }
    private var channel: MethodChannel? = null
    private var ready = false

    // singleTop 只复用栈顶。浏览器从其他任务创建新宿主时，仍只交给原有引擎。
    fun receiveLaunch(intent: Intent): Boolean {
        if (intent.data?.scheme != "superxd-manga") return false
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
                    val value = pending
                    pending = null
                    handler.removeCallbacks(expire)
                    ready = true
                    result.success(value)
                } else {
                    result.notImplemented()
                }
            }
        }
        markActive()
    }

    fun consume(intent: Intent, onAccepted: () -> Unit = {}): Boolean {
        val uri = intent.data ?: return false
        if (uri.scheme != "superxd-manga") return false
        // 也截住同协议的非法回调，不交给其它插件或快捷入口。
        intent.data = null
        intent.clipData = null
        intent.replaceExtras(Bundle.EMPTY)
        if (intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0) return true
        if (intent.action != Intent.ACTION_VIEW || uri.encodedAuthority != "oauth") return true
        val value = uri.toString()
        if (value.length > 8192 || !callback.matches(value)) return true
        if (ready) {
            channel?.invokeMethod("callback", value)
        } else {
            pending = value
            handler.removeCallbacks(expire)
            handler.postDelayed(expire, 600_000L)
        }
        onAccepted()
        return true
    }

    fun close() {
        if (active?.get() === this) active = null
        handler.removeCallbacks(expire)
        pending = null
        ready = false
        channel?.setMethodCallHandler(null)
        channel = null
    }

    private companion object {
        var active: WeakReference<MangaOAuthBridge>? = null
        val callback = Regex("""superxd-manga://oauth/(bangumi|mangabaka|anilist|myanimelist|shikimori)[?#][^\x00-\x20\x7f]+""")
    }
}
