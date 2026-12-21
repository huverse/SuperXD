package com.superxd.superxd

import android.app.Activity
import android.content.ContentResolver
import android.content.Intent
import android.database.Cursor
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.DocumentsContract
import android.provider.DocumentsContract.Document
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.InputStream
import java.io.OutputStream
import java.nio.file.Files
import java.nio.file.LinkOption.NOFOLLOW_LINKS
import java.nio.file.StandardCopyOption.ATOMIC_MOVE
import java.security.MessageDigest
import java.util.UUID
import java.util.concurrent.Executors
import org.json.JSONException
import org.json.JSONObject

// 所有目录 I/O 共用串行队列。选择器占用 Activity，查询和文件流只用应用上下文。
internal class MangaExternalStorage(private val activity: Activity) : MethodChannel.MethodCallHandler {
    private companion object {
        const val REQUEST = 0x5847
        const val GRANT = Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
        const val MAX_FILES = 10_000
        const val MAX_BYTES = 2L shl 30
        const val MAX_DEPTH = 16
        val roots = setOf("local", "downloads", "autobackup")
        val columns = arrayOf(
            Document.COLUMN_DOCUMENT_ID, Document.COLUMN_DISPLAY_NAME, Document.COLUMN_MIME_TYPE,
            Document.COLUMN_FLAGS, Document.COLUMN_SIZE, Document.COLUMN_LAST_MODIFIED,
        )
        val cacheName = Regex("[a-f0-9]{64}(?:\\.[A-Za-z0-9]{1,10})?")
        val worker = Executors.newSingleThreadExecutor()
        fun safe(name: String) = name.isNotEmpty() && name != "." && name != ".." &&
            name.none { it.isISOControl() || it == '/' || it == '\\' }
    }

    private val main = Handler(Looper.getMainLooper())
    private val resolver = activity.applicationContext.contentResolver
    private val base get() = File(activity.filesDir, "toolbox/manga")
    private val config get() = File(base, "external_storage.json")
    private var pending: MethodChannel.Result? = null
    @Volatile private var closed = false

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "pickExternalDirectory" -> {
                if (pending != null || closed) return result.error("BUSY", "正在选择目录", null)
                pending = result
                try {
                    val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).addFlags(
                        GRANT or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION or Intent.FLAG_GRANT_PREFIX_URI_PERMISSION,
                    )
                    activity.startActivityForResult(intent, REQUEST)
                } catch (_: Exception) {
                    pending = null
                    result.error("PICK_FAILED", "无法打开系统目录选择器", null)
                }
            }
            "bindAppPublicDirectory" -> result.success(null)
            "currentLocation" -> dispatch(result) { currentLocation() }
            "clearExternalDirectory" -> dispatch(result) {
                previousBinding()?.let { release(it.tree) }
                Files.deleteIfExists(config.toPath())
                null
            }
            "listEntries", "statEntry", "copyToCache", "writeFile", "writeDirectory", "exists", "deleteEntry", "measureBytes" ->
                dispatch(result) { operate(call) }
            else -> result.notImplemented()
        }
    }

    private fun dispatch(result: MethodChannel.Result, task: () -> Any?) {
        worker.execute {
            try {
                check(!closed)
                val answer = task()
                main.post { if (!closed) result.success(answer) }
            } catch (_: Exception) {
                // 提供方异常可能带有 URI、文件名与系统路径。
                main.post { if (!closed) result.error("STORAGE_FAILED", "外部目录操作失败，请检查授权和文件", null) }
            }
        }
    }

    fun onResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQUEST) return false
        val result = pending ?: return true
        pending = null
        if (resultCode == Activity.RESULT_OK) dispatch(result) { bind(requireNotNull(data?.data)) }
        else result.success(null)
        return true
    }

    fun close() {
        closed = true
        pending?.success(null)
        pending = null
    }

    private data class Binding(val tree: Uri, val path: String)

    // /data/user/0 可能是系统别名。应用目录之下的每一段都必须保持原样。
    private fun privatePath(file: File): Boolean {
        val root = activity.dataDir
        if (!file.path.startsWith(root.path + "/")) return false
        val relative = file.path.substring(root.path.length + 1)
        return file.canonicalFile == File(root.canonicalFile, relative) && !Files.isSymbolicLink(file.toPath())
    }

    private fun readBinding(): Binding? {
        if (Files.notExists(config.toPath(), NOFOLLOW_LINKS)) return null
        check(privatePath(config))
        if (config.length() !in 1..65536L) throw JSONException("配置长度无效")
        val json = JSONObject(config.readText())
        return Binding(Uri.parse(json.getString("treeUri")), json.getString("displayPath"))
    }

    // 配置损坏时仍允许重选或还原。正常读写不降级，不猜测目录或释放其他功能持有的授权。
    private fun previousBinding() = try {
        readBinding()
    } catch (_: JSONException) {
        null
    }

    private fun location(binding: Binding?, available: Boolean = true) = mapOf(
        "mode" to if (binding == null && available) "private" else "external",
        "displayPath" to (binding?.path ?: if (available) "" else "外部目录"),
        "bindingId" to binding?.tree?.toString(),
        "available" to available,
        "supportsCustomPicker" to true,
        "supportsAppDocumentsShortcut" to false,
        "error" to if (available) null else "目录授权已失效，请重新选择",
    )

    private fun currentLocation(): Map<String, Any?> {
        var binding: Binding? = null
        return try {
            binding = readBinding()
            binding?.let { Tree(it.tree) }
            location(binding)
        } catch (_: Exception) {
            location(binding, false)
        }
    }

    private fun release(uri: Uri) {
        val permission = resolver.persistedUriPermissions.firstOrNull { it.uri == uri } ?: return
        var flags = 0
        if (permission.isReadPermission) flags = flags or Intent.FLAG_GRANT_READ_URI_PERMISSION
        if (permission.isWritePermission) flags = flags or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
        if (flags == 0) return
        try {
            resolver.releasePersistableUriPermission(uri, flags)
        } catch (failure: SecurityException) {
            // 系统可在查询和释放之间撤销授权。确认已撤销才视为成功。
            if (resolver.persistedUriPermissions.any { it.uri == uri }) throw failure
        }
    }

    private fun bind(uri: Uri): Map<String, Any?> {
        require(uri.scheme == ContentResolver.SCHEME_CONTENT && DocumentsContract.isTreeUri(uri))
        val old = previousBinding()
        resolver.takePersistableUriPermission(uri, GRANT)
        val binding = try {
            val tree = Tree(uri)
            val id = tree.root.id
            val path = if (id.startsWith("primary:")) "内部存储/" + id.removePrefix("primary:") else tree.root.name
            tree.initialize()
            check(!closed && privatePath(base) && (base.isDirectory || base.mkdirs()))
            val json = JSONObject()
                .put("treeUri", uri.toString())
                .put("bindingId", uri.toString())
                .put("displayPath", path)
            val temp = File.createTempFile("external_storage", ".tmp", base)
            try {
                temp.outputStream().use {
                    it.write(json.toString().toByteArray())
                    it.fd.sync()
                }
                Files.move(temp.toPath(), config.toPath(), ATOMIC_MOVE)
            } finally {
                temp.delete()
            }
            Binding(uri, path)
        } catch (error: Exception) {
            if (old?.tree != uri) release(uri)
            throw error
        }
        if (old != null && old.tree != uri) release(old.tree)
        return location(binding)
    }

    private fun operate(call: MethodCall): Any? {
        val path = requireNotNull(call.argument<List<*>>("relativePath")).map { it as String }
        require(path.size in 1..MAX_DEPTH && path.first() in roots && path.all(::safe))
        val tree = Tree(checkNotNull(readBinding()).tree)
        return when (call.method) {
            "exists" -> tree.lookup(path) != null
            "statEntry" -> tree.lookup(path)?.toMap(path)
            "listEntries" -> {
                val depth = call.argument<Int>("maxDepth") ?: 3
                require(depth in 1..MAX_DEPTH)
                val rows = mutableListOf<Map<String, Any>>()
                tree.visit(path, depth) { parts, entry -> rows.add(entry.toMap(parts)) }
                rows
            }
            "measureBytes" -> {
                var size = 0L
                tree.visit(path, MAX_DEPTH) { _, entry -> if (!entry.directory) size = Math.addExact(size, entry.size) }
                size
            }
            "copyToCache" -> tree.copyToCache(path, call)
            "writeFile", "writeDirectory" -> {
                val source = File(requireNotNull(call.argument<String>("sourcePath")))
                tree.publish(path, source, call.method == "writeDirectory", call.argument<Boolean>("replace") == true)
                null
            }
            "deleteEntry" -> {
                tree.deleteEntry(path)
                null
            }
            else -> error("操作无效")
        }
    }

    private class Entry(cursor: Cursor) {
        val id: String = cursor.getString(0)
        val name: String = cursor.getString(1)
        val mime: String = cursor.getString(2)
        val flags = cursor.getInt(3)
        val size = cursor.getLong(4).coerceAtLeast(0)
        val modified = cursor.getLong(5).coerceAtLeast(0)
        val directory = mime == Document.MIME_TYPE_DIR
        val usable = !mime.endsWith("symlink", true) && !mime.endsWith("symbolic-link", true) &&
            flags and (Document.FLAG_VIRTUAL_DOCUMENT or Document.FLAG_PARTIAL) == 0

        fun toMap(path: List<String>) = mapOf(
            "relativePath" to path,
            "name" to name,
            "isDirectory" to directory,
            "size" to if (directory) 0L else size,
            "modifiedMs" to modified,
        )
    }

    // 不拼接文档 ID。按父目录逐段找到唯一同名节点，再以授权树构建 URI。
    private inner class Tree(private val tree: Uri) {
        val root: Entry
        private val buffer by lazy { ByteArray(64 * 1024) }

        init {
            check(resolver.persistedUriPermissions.any { it.uri == tree && it.isReadPermission && it.isWritePermission })
            root = stat(document(DocumentsContract.getTreeDocumentId(tree)))
            check(root.directory && root.flags and Document.FLAG_DIR_SUPPORTS_CREATE != 0)
        }

        private fun document(id: String) = DocumentsContract.buildDocumentUriUsingTree(tree, id)

        private fun query(uri: Uri, name: String? = null, read: (Entry) -> Unit) {
            checkNotNull(resolver.query(uri, columns, null, null, null)).use { cursor ->
                val extras = cursor.extras
                check(!extras.getBoolean(DocumentsContract.EXTRA_LOADING) && extras.getString(DocumentsContract.EXTRA_ERROR) == null)
                var count = 0
                while (cursor.moveToNext()) {
                    check(!closed && ++count <= MAX_FILES)
                    if (name != null && cursor.getString(1) != name) continue
                    read(Entry(cursor))
                }
            }
        }

        private fun stat(uri: Uri): Entry {
            val id = DocumentsContract.getDocumentId(uri)
            var result: Entry? = null
            query(document(id)) {
                check(result == null && it.id == id && it.usable)
                result = it
            }
            return checkNotNull(result)
        }

        private fun children(parent: Entry, name: String? = null, read: (Entry) -> Unit) {
            check(parent.directory)
            query(DocumentsContract.buildChildDocumentsUriUsingTree(tree, parent.id), name) {
                check(it.id != parent.id && it.id != root.id)
                read(it)
            }
        }

        private fun child(parent: Entry, name: String): Entry? {
            var match: Entry? = null
            children(parent, name) {
                check(match == null && it.usable)
                match = it
            }
            return match
        }

        private fun create(parent: Entry, name: String, directory: Boolean): Entry {
            require(safe(name))
            val mime = if (directory) Document.MIME_TYPE_DIR else "application/octet-stream"
            val uri = checkNotNull(DocumentsContract.createDocument(resolver, document(parent.id), mime, name))
            val entry = stat(uri)
            check(entry.directory == directory && entry.id != parent.id && entry.id != root.id && entry.name == name)
            return entry
        }

        fun initialize() {
            val marker = child(root, ".nomedia") ?: create(root, ".nomedia", false)
            check(!marker.directory)
            for (name in roots) {
                val dir = child(root, name) ?: create(root, name, true)
                check(dir.directory && dir.flags and Document.FLAG_DIR_SUPPORTS_CREATE != 0)
            }
        }

        fun lookup(path: List<String>, mkdir: Boolean = false): Entry? {
            var current = root
            for (name in path) {
                current = child(current, name) ?: if (mkdir) create(current, name, true) else return null
            }
            return current
        }

        fun visit(path: List<String>, depth: Int, read: (List<String>, Entry) -> Unit) {
            val start = lookup(path) ?: return
            val visited = mutableSetOf<String>()
            var count = 0
            fun walk(entry: Entry, prefix: List<String>, remaining: Int) {
                check(visited.add(entry.id))
                val folders = mutableListOf<Entry>()
                children(entry) { item ->
                    check(++count <= MAX_FILES)
                    if (item.usable && safe(item.name)) {
                        read(prefix + item.name, item)
                        if (item.directory && remaining > 1) folders.add(item)
                    }
                }
                for (folder in folders) walk(folder, prefix + folder.name, remaining - 1)
            }
            walk(start, path, depth)
        }

        private fun copy(input: InputStream, output: OutputStream, expected: Long) {
            var total = 0L
            while (true) {
                check(!closed)
                val size = input.read(buffer)
                if (size < 0) break
                total += size
                check(size > 0 && total <= expected && total <= MAX_BYTES)
                output.write(buffer, 0, size)
            }
            check(total == expected)
        }

        fun copyToCache(path: List<String>, call: MethodCall): String {
            val cache = File(activity.cacheDir, "manga_ext_cache")
            val target = File(requireNotNull(call.argument<String>("cachePath")))
            require(path.size > 1 && privatePath(cache) && target.parentFile == cache &&
                target.name.matches(cacheName) && !Files.isSymbolicLink(target.toPath()))
            check(cache.isDirectory || cache.mkdir())
            val entry = checkNotNull(lookup(path))
            check(!entry.directory && entry.size <= MAX_BYTES)
            call.argument<Number>("expectedSize")?.let { check(it.toLong() == entry.size) }
            call.argument<Number>("expectedModifiedMs")?.let { check(it.toLong() == entry.modified) }
            // 换目录后不能复用同名文件。备份要按当前原件校验，提供方缺修改时间也不复用。
            val key = listOf(tree.toString(), entry.id, path.joinToString("/"), entry.size, entry.modified).joinToString("\u0000")
            val digest = MessageDigest.getInstance("SHA-256").digest(key.toByteArray()).joinToString("") { "%02x".format(it) }
            val file = File(cache, digest + target.name.drop(64))
            check(!Files.isSymbolicLink(file.toPath()))
            if (path.first() != "autobackup" && entry.modified > 0 && file.isFile && file.length() == entry.size) {
                return file.absolutePath
            }
            val temp = File.createTempFile("page", ".tmp", cache)
            try {
                checkNotNull(resolver.openInputStream(document(entry.id))).use { input ->
                    temp.outputStream().use { copy(input, it, entry.size) }
                }
                Files.move(temp.toPath(), file.toPath(), ATOMIC_MOVE)
                return file.absolutePath
            } finally {
                temp.delete()
            }
        }

        // 只发布本次导入、已封装离线章和标准备份，不允许用通道导出数据库、凭据或配置。
        private fun checkSource(area: String, source: File, directory: Boolean) {
            require(privatePath(source))
            fun inside(dir: String) = source.path.startsWith(File(base, dir).path + "/")
            when (area) {
                "local" -> require(inside("local_import"))
                "downloads" -> require(inside("offline") || inside("staging"))
                "autobackup" -> {
                    val parent = source.parentFile!!
                    val temp = parent.parentFile in setOf(activity.cacheDir, base) && parent.name.startsWith("manga_temp_")
                    require(!directory && source.extension == "tachibk" && (inside("autobackup") || temp))
                }
            }
            if (directory) require(source.isDirectory) else require(source.isFile)
        }

        private fun write(source: File, entry: Entry) {
            val size = source.length()
            check(size <= MAX_BYTES)
            Files.newInputStream(source.toPath(), NOFOLLOW_LINKS).use { input ->
                checkNotNull(resolver.openOutputStream(document(entry.id), "wt")).use { output ->
                    copy(input, output, size)
                }
            }
        }

        fun publish(path: List<String>, source: File, directory: Boolean, replace: Boolean) {
            require(path.size > 1)
            checkSource(path.first(), source, directory)
            val parent = checkNotNull(lookup(path.dropLast(1), mkdir = true))
            val name = path.last()
            val existing = child(parent, name)
            if (existing != null) {
                // 上层发布前已完成消歧，默认拒绝覆盖。仅显式替换普通文件时使用 SAF 截断模式。
                require(replace && !directory && !existing.directory && path.first() != "local")
                check(DocumentsContract.isChildDocument(resolver, document(parent.id), document(existing.id)))
                write(source, existing)
                return
            }
            val temp = create(parent, ".superxd-${UUID.randomUUID()}.tmp", directory)
            var count = 0
            fun fill(folder: File, destination: Entry, depth: Int) {
                check(depth <= MAX_DEPTH)
                Files.newDirectoryStream(folder.toPath()).use { stream ->
                    for (item in stream) {
                        check(!closed && ++count <= MAX_FILES && !Files.isSymbolicLink(item))
                        val sub = Files.isDirectory(item, NOFOLLOW_LINKS)
                        check(sub || Files.isRegularFile(item, NOFOLLOW_LINKS))
                        val child = create(destination, item.fileName.toString(), sub)
                        if (sub) fill(item.toFile(), child, depth + 1) else write(item.toFile(), child)
                    }
                }
            }
            val uri = document(temp.id)
            try {
                if (directory) fill(source, temp, 1) else write(source, temp)
                check(!closed && child(parent, name) == null)
                val renamed = checkNotNull(DocumentsContract.renameDocument(resolver, uri, name))
                check(stat(renamed).name == name)
            } catch (error: Exception) {
                // 只回收本次新建、仍使用随机暂存名的条目；提供方可能已完成改名。
                runCatching {
                    if (stat(uri).name == temp.name) DocumentsContract.deleteDocument(resolver, uri)
                }
                throw error
            }
        }

        fun deleteEntry(path: List<String>) {
            require(path.size > 1 && path.first() in setOf("downloads", "autobackup"))
            val parents = mutableListOf<Entry>()
            var current = root
            for (segment in path) {
                val next = child(current, segment) ?: return
                check(DocumentsContract.isChildDocument(resolver, document(current.id), document(next.id)))
                parents.add(current)
                current = next
            }
            if (current.directory) {
                require(path.first() == "downloads")
                // 下载目录章是扁平布局。若外部加了子目录、链接或扫描时被跳过的文件，不递归删除。
                children(current) { check(!it.directory && it.usable && safe(it.name)) }
            }
            check(DocumentsContract.deleteDocument(resolver, document(current.id)))
            if (path.first() != "downloads") return
            // 仅回收空书和空图源，downloads 本身与用户随手加入的内容保留。
            for (index in parents.lastIndex downTo 2) {
                val parent = parents[index]
                var empty = true
                children(parent) { empty = false }
                if (!empty) break
                check(DocumentsContract.deleteDocument(resolver, document(parent.id)))
            }
        }
    }
}
