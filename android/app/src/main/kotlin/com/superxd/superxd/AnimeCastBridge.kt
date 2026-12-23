package com.superxd.superxd

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import androidx.core.content.FileProvider
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.net.URI

class AnimeFileProvider : FileProvider()

// 只允许 AnimeMediaGateway 发布的根资源，分片与密钥由清单内部引用。
private val leasePath = Regex(
    """/[A-Za-z0-9_-]{22}/[A-Za-z0-9_-]{22}/0\.(?i:m3u8|mp4|m4s|mp3|aac|m4a|webm|mkv|flv|ts|vtt|ac3|mov|bin)"""
)
private val taskKey = Regex("[0-9a-f]{64}")

private fun validAnimeCastUrl(raw: String): Boolean {
    if (raw.length !in 1..8192 || raw.any { it.code !in 33..126 || it == '\\' }) return false
    val uri = runCatching { URI(raw) }.getOrNull() ?: return false
    val host = uri.host?.lowercase() ?: return false
    if (uri.rawUserInfo != null || uri.rawQuery != null || uri.rawFragment != null ||
        (uri.port != -1 && uri.port !in 1..65535) ||
        uri.rawAuthority.lowercase() != host + (if (uri.port == -1) "" else ":${uri.port}")) return false
    return when (uri.scheme) {
        "http" -> host == "127.0.0.1" && uri.port > 0 && leasePath.matches(uri.rawPath)
        // 需要鉴权、签名参数或私密请求头的上游只能通过本机租约播放。
        "https" -> validAnimeHost(host) && uri.rawPath.startsWith("/") &&
            uri.path.none { it.isISOControl() || it in "\\%?#" } &&
            uri.path.split('/').none { it == "." || it == ".." }
        else -> false
    }
}

private fun offlineVideo(filesDir: File, raw: String): File? {
    val key = File(raw).parentFile?.name ?: return null
    if (!taskKey.matches(key)) return null
    val relative = "toolbox/anime/downloads/$key/video.mp4"
    val expected = File(filesDir.canonicalFile, relative)
    // 仅允许系统 filesDir 自身的别名。子目录和文件均须原文、实际路径一致。
    if (raw != File(filesDir, relative).path && raw != expected.path) return null
    return expected.takeIf { it.canonicalFile == it && it.isFile }
}

class AnimeCastBridge(private val activity: Activity) : MethodChannel.MethodCallHandler {
    private var resumed = false

    fun onResume() { resumed = true }
    fun onPause() { resumed = false }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (call.method != "openExternalPlayer") return result.notImplemented()
        if (!resumed || activity.isFinishing || activity.isDestroyed || !activity.hasWindowFocus()) {
            return result.success("failed")
        }
        val raw = (call.arguments as? Map<*, *>)?.get("url") as? String ?: return result.success("failed")
        if (raw.length !in 1..8192) return result.success("failed")
        try {
            val view = Intent(Intent.ACTION_VIEW)
            if (raw.startsWith('/')) {
                val file = offlineVideo(activity.filesDir, raw) ?: return result.success("failed")
                val uri = FileProvider.getUriForFile(activity, "${activity.packageName}.anime_playback", file)
                view.setDataAndType(uri, "video/mp4").addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            } else {
                if (!validAnimeCastUrl(raw)) return result.success("failed")
                view.setDataAndType(Uri.parse(raw), "video/*")
            }
            activity.startActivity(Intent.createChooser(view, "投屏 / 外播"))
            result.success("ok")
        } catch (_: ActivityNotFoundException) {
            result.success("unsupported")
        } catch (_: Exception) {
            // 系统异常可能携带租约或文件地址，禁止原样记录或回传。
            result.success("failed")
        }
    }
}
