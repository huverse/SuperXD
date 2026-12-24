package com.superxd.superxd

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.ContentValues
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.provider.Browser
import android.provider.MediaStore
import androidx.core.content.FileProvider
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.net.URI
import java.util.concurrent.Executors

class AnimeFileProvider : FileProvider()

// 只允许 AnimeMediaGateway 发布的根资源，分片与密钥由清单内部引用。
private val leasePath = Regex(
    """/[A-Za-z0-9_-]{22}/[A-Za-z0-9_-]{22}/0\.(?i:m3u8|mp4|m4s|mp3|aac|m4a|webm|mkv|flv|ts|vtt|ac3|mov|bin)"""
)
private val taskKey = Regex("[0-9a-f]{64}")
private val exportName = Regex("""Anime_[a-f0-9]{32}\.(mp4|zip|srt|vtt|ass|xml|json)""")
private val invalidName = Regex("""[/\\:*?"<>|#%\p{Cntrl}\p{Cf}]""")
private val exportWorker = Executors.newSingleThreadExecutor()

// 只更新本次导出回执指向的媒体库记录。同名时由 MediaStore 分配唯一名称，不按路径替换。
private fun renameExport(activity: Activity, args: Map<*, *>): Boolean {
    val previous = args["filename"] as? String ?: return false
    val next = args["displayName"] as? String ?: return false
    val raw = args["uri"] as? String ?: return false
    if (!exportName.matches(previous) || !next.endsWith("." + previous.substringAfterLast('.')) ||
        !next.contains(" - ") || next.startsWith('.') || invalidName.containsMatchIn(next) ||
        next.toByteArray().size > 240 ||
        !raw.matches(Regex("content://media/(external|external_primary)/downloads/[0-9]+"))) return false
    val values = ContentValues().apply { put(MediaStore.MediaColumns.DISPLAY_NAME, next) }
    return activity.contentResolver.update(
        Uri.parse(raw), values,
        "${MediaStore.MediaColumns.DISPLAY_NAME} = ? AND ${MediaStore.MediaColumns.RELATIVE_PATH} = ? AND " +
            "${MediaStore.MediaColumns.OWNER_PACKAGE_NAME} = ? AND ${MediaStore.MediaColumns.IS_PENDING} = 0",
        arrayOf(previous, "Download/SuperXD/", activity.packageName)
    ) == 1
}

// [人工决策-2026-12-24 17:20:00] 公网媒体保留所有签名参数，回环仍只接受网关的根资源。
private fun validAnimeCastUrl(raw: String): Boolean {
    if (raw.length !in 1..8192 || raw.any { it.code !in 33..126 || it == '\\' }) return false
    val remote = animeSite(raw)
    if (remote != null) return remote.rawFragment == null
    val lease = runCatching { URI(raw) }.getOrNull() ?: return false
    return lease.scheme == "http" && lease.port in 1..65535 &&
        lease.rawAuthority == "127.0.0.1:${lease.port}" && lease.rawQuery == null &&
        lease.rawFragment == null && leasePath.matches(lease.rawPath)
}

private fun Intent.putPlaybackHeaders(args: Map<*, *>) {
    val headers = Bundle()
    val extra = mutableListOf<String>()
    (args["referer"] as? String)?.takeIf { animeSite(it) != null && '#' !in it && '?' !in it }?.let {
        headers.putString("Referer", it)
        extra.add("Referer")
        extra.add(it)
        putExtra("http-referrer", it)
    }
    (args["userAgent"] as? String)?.takeIf {
        it.length in 1..512 && it.isNotBlank() && it.all { c -> c in ' '..'~' }
    }?.let {
        headers.putString("User-Agent", it)
        extra.add("User-Agent")
        extra.add(it)
        putExtra("http-user-agent", it)
    }
    // MX Player 的键值数组、系统 EXTRA_HEADERS 与独立选项。接收端自行决定是否采用。
    if (extra.isNotEmpty()) {
        putExtra("headers", extra.toTypedArray())
        putExtra(Browser.EXTRA_HEADERS, headers)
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
        if (call.method == "renameExport") {
            val args = call.arguments as? Map<*, *> ?: return result.success(false)
            exportWorker.execute {
                val renamed = runCatching { renameExport(activity, args) }.getOrDefault(false)
                activity.runOnUiThread { result.success(renamed) }
            }
            return
        }
        if (call.method != "openExternalPlayer") return result.notImplemented()
        if (!resumed || activity.isFinishing || activity.isDestroyed) {
            return result.success("failed")
        }
        val args = call.arguments as? Map<*, *> ?: return result.success("failed")
        val raw = args["url"] as? String ?: return result.success("failed")
        if (raw.length !in 1..8192) return result.success("failed")
        try {
            val view = Intent(Intent.ACTION_VIEW)
            if (raw.startsWith('/')) {
                val file = offlineVideo(activity.filesDir, raw) ?: return result.success("failed")
                val uri = FileProvider.getUriForFile(activity, "${activity.packageName}.anime_playback", file)
                view.setDataAndType(uri, "video/mp4").addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            } else {
                if (!validAnimeCastUrl(raw)) return result.success("failed")
                val uri = Uri.parse(raw)
                view.setDataAndType(uri, "video/*")
                if (uri.host != "127.0.0.1") view.putPlaybackHeaders(args)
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
