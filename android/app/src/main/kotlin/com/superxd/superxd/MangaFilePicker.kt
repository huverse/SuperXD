package com.superxd.superxd

import android.app.Activity
import android.content.ContentResolver
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.DocumentsContract
import android.provider.DocumentsContract.Document
import android.provider.OpenableColumns
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException
import java.nio.file.Files
import java.util.UUID
import java.util.concurrent.Executors
import kotlin.io.path.ExperimentalPathApi
import kotlin.io.path.deleteRecursively

// SAF 只在选择会话内持有读权限。Dart 收到路径后负责清理该次缓存。
internal class MangaFilePicker(private val activity: Activity) : MethodChannel.MethodCallHandler {
    private companion object {
        const val REQUEST = 0x5846
        const val MAX_BYTES = 2L shl 30
        const val MAX_FILES = 5000
        const val MAX_DEPTH = 3
        val sessionId = Regex("[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}")
        val extensions = setOf(
            "cbz", "zip", "cbr", "rar", "cb7", "7z", "cbt", "tar", "epub",
            "jpg", "jpeg", "png", "webp", "avif", "jp2", "j2k", "jxl",
        )
        val columns = arrayOf(
            Document.COLUMN_DOCUMENT_ID, Document.COLUMN_DISPLAY_NAME,
            Document.COLUMN_MIME_TYPE, Document.COLUMN_FLAGS,
        )

        fun safeName(raw: String): String? = raw
            .filterNot { it.isISOControl() || it in "/\\:*?\"<>|" }
            .trim().takeIf { it.isNotEmpty() && !it.startsWith('.') }

        fun supported(name: String): Boolean {
            val lower = name.lowercase()
            return lower == "comicinfo.xml" || lower == "details.json" ||
                (lower.startsWith("cover.") && lower.length > 6) || lower.substringAfterLast('.', "") in extensions
        }
    }

    private class Pick(val directory: Boolean, val multiple: Boolean, val result: MethodChannel.Result) {
        val id = UUID.randomUUID().toString()
        var copying = false

        fun cancel() = result.success(if (directory) null else emptyList<Any>())
        fun fail() = result.error("PICK_FAILED", "文件读取失败", null)
    }

    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private val resolver = activity.contentResolver
    private val cache get() = File(activity.cacheDir, "manga_pick")
    private var pending: Pick? = null
    @Volatile private var closed = false

    init {
        worker.execute { clearStale() }
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (call.method != "pickFiles" && call.method != "pickDirectory") {
            result.notImplemented()
            return
        }
        if (pending != null || closed) {
            result.error("BUSY", "正在选择文件", null)
            return
        }
        val pick = Pick(call.method == "pickDirectory", call.argument<Boolean>("multiple") == true, result)
        pending = pick
        val intent = if (pick.directory) {
            Intent(Intent.ACTION_OPEN_DOCUMENT_TREE)
        } else {
            Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                type = "*/*"
                putExtra(Intent.EXTRA_ALLOW_MULTIPLE, pick.multiple)
            }
        }
        try {
            activity.startActivityForResult(intent, REQUEST)
        } catch (_: Exception) {
            pending = null
            pick.fail()
        }
    }

    fun onResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQUEST) return false
        val pick = pending ?: return true
        if (pick.copying) return true
        if (resultCode != Activity.RESULT_OK) {
            pending = null
            pick.cancel()
            return true
        }
        pick.copying = true
        worker.execute {
            val parent = cache
            val session = File(parent, pick.id)
            var created = false
            val reply = try {
                check(!closed && !Files.isSymbolicLink(parent.toPath()) && (parent.isDirectory || parent.mkdirs()))
                check(session.mkdir())
                created = true
                val copy = Session(session)
                if (pick.directory) copy.directory(requireNotNull(data?.data))
                else copy.files(requireNotNull(data), pick.multiple)
            } catch (_: Exception) {
                if (created) discard(session)
                null
            }
            main.post {
                if (pending === pick) {
                    pending = null
                    if (reply == null) pick.fail() else pick.result.success(reply)
                }
            }
        }
        return true
    }

    private inner class Session(private val session: File) {
        private val buffer = ByteArray(64 * 1024)
        private var total = 0L
        private var count = 0
        private val visited = mutableSetOf<String>()
        private var remainingEntries = (MAX_DEPTH + 1) * MAX_FILES

        fun files(data: Intent, multiple: Boolean): List<Map<String, String>> {
            val clip = data.clipData
            val size = clip?.itemCount ?: 1
            require(size in 1..MAX_FILES && (multiple || size == 1))
            val target = Destination(session)
            return List(size) { index ->
                val uri = requireNotNull(if (clip == null) data.data else clip.getItemAt(index).uri)
                val file = target.next(displayName(uri))
                copy(uri, file)
                mapOf("path" to file.absolutePath, "name" to file.name, "root" to session.absolutePath)
            }
        }

        fun directory(tree: Uri): Map<String, Any> {
            require(tree.scheme == ContentResolver.SCHEME_CONTENT)
            val id = DocumentsContract.getTreeDocumentId(tree)
            val root = File(session, displayName(DocumentsContract.buildDocumentUriUsingTree(tree, id)))
            check(root.mkdir())
            walk(tree, id, root, 0)
            return mapOf(
                "path" to root.absolutePath, "name" to root.name,
                "root" to session.absolutePath, "fileCount" to count,
            )
        }

        private fun displayName(uri: Uri): String {
            require(uri.scheme == ContentResolver.SCHEME_CONTENT)
            val projection = arrayOf(OpenableColumns.DISPLAY_NAME)
            return requireNotNull(resolver.query(uri, projection, null, null, null)).use { cursor ->
                check(cursor.moveToFirst())
                requireNotNull(safeName(cursor.getString(0)))
            }
        }

        private fun walk(tree: Uri, id: String, parent: File, depth: Int) {
            check(!closed && visited.add(id))
            val children = DocumentsContract.buildChildDocumentsUriUsingTree(tree, id)
            val target = Destination(parent)
            requireNotNull(resolver.query(children, columns, null, null, null)).use { cursor ->
                // 云盘仍在加载时不能把部分目录当成全部交给导入器。
                val extras = cursor.extras
                check(!extras.getBoolean(DocumentsContract.EXTRA_LOADING) && extras.getString(DocumentsContract.EXTRA_ERROR) == null)
                while (cursor.moveToNext()) {
                    check(!closed && --remainingEntries >= 0)
                    val name = safeName(cursor.getString(1)) ?: continue
                    val mime = cursor.getString(2)
                    // SAF 不暴露文件系统路径，按提供方声明的链接类型及目录 ID 去重。
                    if (mime.endsWith("symlink", true) || mime.endsWith("symbolic-link", true)) continue
                    if (cursor.getInt(3) and (Document.FLAG_VIRTUAL_DOCUMENT or Document.FLAG_PARTIAL) != 0) continue
                    val child = cursor.getString(0)
                    if (mime == Document.MIME_TYPE_DIR) {
                        if (depth >= MAX_DEPTH || child in visited) continue
                        val sub = target.next(name)
                        check(sub.mkdir())
                        walk(tree, child, sub, depth + 1)
                    } else if (supported(name)) {
                        copy(DocumentsContract.buildDocumentUriUsingTree(tree, child), target.next(name))
                    }
                }
            }
        }

        private fun copy(uri: Uri, destination: File) {
            check(!closed && count < MAX_FILES)
            requireNotNull(resolver.openInputStream(uri)).use { input ->
                destination.outputStream().use { output ->
                    while (true) {
                        check(!closed)
                        val n = input.read(buffer)
                        if (n < 0) break
                        total += n
                        check(n > 0 && total <= MAX_BYTES)
                        output.write(buffer, 0, n)
                    }
                }
            }
            count++
        }
    }

    // 同名文件和去除非法字符后重名的目录都不能互相覆盖。
    private class Destination(private val parent: File) {
        private val suffixes = mutableMapOf<String, Int>()

        fun next(name: String): File {
            var index = suffixes[name] ?: 1
            val base = name.substringBeforeLast('.')
            val extension = name.substring(base.length)
            while (true) {
                val file = File(parent, if (index == 1) name else "$base ($index)$extension")
                index++
                if (!file.exists()) {
                    suffixes[name] = index
                    return file
                }
            }
        }
    }

    // Path 的递归删除不跟随目录内部的符号链接，避免旧会话误删其他目录。
    @OptIn(ExperimentalPathApi::class)
    private fun discard(session: File) {
        if (Files.isSymbolicLink(session.parentFile!!.toPath())) return
        try {
            session.toPath().deleteRecursively()
        } catch (_: IOException) {
            // 缓存可能已被系统回收，仍有残留时下次启动再清理。
        }
    }

    private fun clearStale() {
        val cutoff = System.currentTimeMillis() - 24L * 60 * 60 * 1000
        val parent = cache
        if (Files.isSymbolicLink(parent.toPath())) return
        parent.listFiles()?.forEach { dir ->
            if (sessionId.matches(dir.name) && !Files.isSymbolicLink(dir.toPath()) && dir.isDirectory && dir.lastModified() < cutoff) {
                discard(dir)
            }
        }
    }

    fun close() {
        closed = true
        val abandoned = pending
        pending = null
        abandoned?.cancel()
        // 排在复制之后，连同刚复制完成、主线程还没交给 Dart 的目录一起收回。
        worker.execute {
            if (abandoned?.copying == true) discard(File(cache, abandoned.id))
            clearStale()
        }
        worker.shutdown()
    }
}
