package dev.artiz.az_budget

import android.Manifest
import android.app.Activity
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import java.io.File
import androidx.core.app.NotificationCompat
import android.net.Uri
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

/**
 * Storage Access Framework bridge: the user picks a folder once (Google Drive,
 * Dropbox, iCloud/OneDrive document providers, or local storage) and the app
 * keeps a persisted read/write grant on it. Everything else is plain
 * DocumentsContract: list the folder, read a file, overwrite a file.
 *
 * I/O runs on a worker thread; results are posted back on the main thread.
 */
class MainActivity : FlutterActivity() {
    private val channelName = "dev.artiz.az_budget/files"
    private val appChannelName = "dev.artiz.az_budget/app"
    private val reqFolder = 4101
    private val reqDocument = 4102
    private val executor = Executors.newSingleThreadExecutor()
    private var pendingFolder: MethodChannel.Result? = null
    private var pendingDocument: MethodChannel.Result? = null

    private val notificationChannelName = "dev.artiz.az_budget/notifications"
    private val limitsChannelId = "limits"

    /** Files shared into the app, waiting for the Dart side to ask for them. */
    private val shareChannelName = "dev.artiz.az_budget/share"
    private val widgetChannelName = "dev.artiz.az_budget/widget"
    private var shareChannel: MethodChannel? = null
    private val pendingShares = mutableListOf<Map<String, Any?>>()

    /** The Dart side has asked for pending shares once, so it listens from now on. */
    private var dartListens = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (savedInstanceState == null) handleShareIntent(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleShareIntent(intent)
    }

    /** Copies every shared stream into the cache and hands the list to Dart (or queues it). */
    private fun handleShareIntent(intent: Intent?) {
        if (intent == null) return
        val action = intent.action ?: return
        // Launcher shortcuts and the widget's "+" arrive as actions of our own.
        val shortcut = when (action) {
            "dev.artiz.az_budget.SCAN" -> "scan"
            "dev.artiz.az_budget.NEW_ENTRY" -> "entry"
            "dev.artiz.az_budget.STATEMENT" -> "statement"
            else -> null
        }
        if (shortcut != null) {
            intent.action = Intent.ACTION_MAIN
            deliverShares(listOf(mapOf("action" to shortcut, "name" to shortcut, "mime" to "")))
            return
        }
        val uris = mutableListOf<Uri>()
        when (action) {
            Intent.ACTION_SEND -> intent.getParcelableExtraCompat(Intent.EXTRA_STREAM)?.let { uris.add(it) }
            Intent.ACTION_SEND_MULTIPLE -> intent.getParcelableArrayListExtraCompat(Intent.EXTRA_STREAM)?.let { uris.addAll(it) }
            Intent.ACTION_VIEW -> intent.data?.let { uris.add(it) }
            else -> return
        }
        val text = if (action == Intent.ACTION_SEND && uris.isEmpty()) intent.getStringExtra(Intent.EXTRA_TEXT) else null
        // Consumed: a recreated activity must not share the same files again.
        intent.action = Intent.ACTION_MAIN
        intent.removeExtra(Intent.EXTRA_STREAM)
        intent.removeExtra(Intent.EXTRA_TEXT)
        executor.execute {
            val items = mutableListOf<Map<String, Any?>>()
            for (uri in uris) {
                try {
                    val name = displayName(uri).ifEmpty { "shared" }
                    val mime = contentResolver.getType(uri) ?: guessMime(name)
                    val dir = File(cacheDir, "shared").apply { mkdirs() }
                    val target = File(dir, "${System.currentTimeMillis()}_${name.replace(Regex("[^A-Za-z0-9._-]"), "_")}")
                    contentResolver.openInputStream(uri)?.use { input -> target.outputStream().use { input.copyTo(it) } }
                    items.add(mapOf("path" to target.absolutePath, "mime" to mime, "name" to name))
                } catch (e: Exception) {
                    items.add(mapOf("error" to (e.message ?: e.toString()), "name" to uri.toString()))
                }
            }
            if (text != null && text.isNotBlank()) items.add(mapOf("text" to text, "mime" to "text/plain", "name" to "text"))
            if (items.isEmpty()) return@execute
            runOnUiThread { deliverShares(items) }
        }
    }

    private fun deliverShares(items: List<Map<String, Any?>>) {
        val channel = shareChannel
        if (dartListens && channel != null) channel.invokeMethod("shared", items) else pendingShares.addAll(items)
    }

    private fun guessMime(name: String): String = when (name.substringAfterLast('.', "").lowercase()) {
        "pdf" -> "application/pdf"
        "jpg", "jpeg" -> "image/jpeg"
        "png" -> "image/png"
        "webp" -> "image/webp"
        "txt" -> "text/plain"
        else -> "application/octet-stream"
    }

    @Suppress("DEPRECATION")
    private fun Intent.getParcelableExtraCompat(key: String): Uri? =
        if (Build.VERSION.SDK_INT >= 33) getParcelableExtra(key, Uri::class.java) else getParcelableExtra(key)

    @Suppress("DEPRECATION")
    private fun Intent.getParcelableArrayListExtraCompat(key: String): ArrayList<Uri>? =
        if (Build.VERSION.SDK_INT >= 33) getParcelableArrayListExtra(key, Uri::class.java) else getParcelableArrayListExtra(key)

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        shareChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, shareChannelName).also { channel ->
            channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "getPending" -> {
                        dartListens = true
                        result.success(pendingShares.toList())
                        pendingShares.clear()
                    }
                    "discard" -> {
                        call.argument<String>("path")?.let { File(it).delete() }
                        result.success(null)
                    }
                    "shareText" -> {
                        val send = Intent(Intent.ACTION_SEND)
                            .setType("text/plain")
                            .putExtra(Intent.EXTRA_SUBJECT, call.argument<String>("title") ?: "")
                            .putExtra(Intent.EXTRA_TEXT, call.argument<String>("text") ?: "")
                        startActivity(Intent.createChooser(send, call.argument<String>("title") ?: ""))
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, appChannelName).setMethodCallHandler { call, result ->
            when (call.method) {
                "version" -> result.success(appVersion())
                else -> result.notImplemented()
            }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, widgetChannelName).setMethodCallHandler { call, result ->
            when (call.method) {
                "update" -> {
                    MonthWidget.store(
                        this,
                        call.argument<String>("title") ?: "AZ Budget",
                        call.argument<String>("amount") ?: "",
                        (call.argument<Number>("color") ?: 0xFF3BA55DL).toInt(),
                    )
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, notificationChannelName).setMethodCallHandler { call, result ->
            when (call.method) {
                "requestPermission" -> {
                    if (Build.VERSION.SDK_INT >= 33 &&
                        checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
                    ) {
                        requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 4201)
                    }
                    result.success(null)
                }
                "show" -> {
                    showNotification(
                        call.argument<Int>("id") ?: 1,
                        call.argument<String>("title") ?: "",
                        call.argument<String>("body") ?: "",
                    )
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName).setMethodCallHandler { call, result ->
            when (call.method) {
                "pickFolder" -> pickFolder(result)
                "pickDocument" -> pickDocument(call.argument<List<String>>("mimeTypes") ?: listOf("*/*"), result)
                "hasFolderPermission" -> result.success(hasPermission(Uri.parse(call.argument<String>("uri")!!)))
                "listFiles" -> background(result) { listFiles(Uri.parse(call.argument<String>("uri")!!)) }
                "readFile" -> background(result) { readFile(Uri.parse(call.argument<String>("uri")!!)) }
                "writeFile" -> background(result) {
                    writeFile(Uri.parse(call.argument<String>("uri")!!), call.argument<ByteArray>("bytes")!!)
                    null
                }
                "createFile" -> background(result) {
                    createFile(
                        Uri.parse(call.argument<String>("treeUri")!!),
                        call.argument<String>("name")!!,
                        call.argument<String>("mimeType") ?: "application/octet-stream",
                        call.argument<ByteArray>("bytes")!!,
                    )
                }
                "fileInfo" -> background(result) { fileInfo(Uri.parse(call.argument<String>("uri")!!)) }
                "ensureFolder" -> background(result) {
                    ensureFolder(Uri.parse(call.argument<String>("uri")!!), call.argument<List<String>>("path") ?: emptyList()).toString()
                }
                "deleteFile" -> background(result) {
                    DocumentsContract.deleteDocument(contentResolver, Uri.parse(call.argument<String>("uri")!!))
                    null
                }
                else -> result.notImplemented()
            }
        }
    }

    /** versionName and versionCode as the build set them (release: tag and commit count). */
    private fun appVersion(): Map<String, String> {
        val info = if (Build.VERSION.SDK_INT >= 33) {
            packageManager.getPackageInfo(packageName, PackageManager.PackageInfoFlags.of(0))
        } else {
            @Suppress("DEPRECATION")
            packageManager.getPackageInfo(packageName, 0)
        }
        // minSdk is 26: longVersionCode came with API 28.
        val code = if (Build.VERSION.SDK_INT >= 28) info.longVersionCode else @Suppress("DEPRECATION") info.versionCode.toLong()
        return mapOf("name" to (info.versionName ?: ""), "code" to code.toString())
    }

    private fun background(result: MethodChannel.Result, work: () -> Any?) {
        executor.execute {
            try {
                val value = work()
                runOnUiThread { result.success(value) }
            } catch (e: Exception) {
                runOnUiThread { result.error("io", e.message ?: e.toString(), null) }
            }
        }
    }

    private fun pickFolder(result: MethodChannel.Result) {
        if (pendingFolder != null) {
            result.error("busy", "folder picker already open", null)
            return
        }
        pendingFolder = result
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).addFlags(
            Intent.FLAG_GRANT_READ_URI_PERMISSION or
                Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION or
                Intent.FLAG_GRANT_PREFIX_URI_PERMISSION,
        )
        startActivityForResult(intent, reqFolder)
    }

    private fun pickDocument(mimeTypes: List<String>, result: MethodChannel.Result) {
        if (pendingDocument != null) {
            result.error("busy", "document picker already open", null)
            return
        }
        pendingDocument = result
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT)
            .addCategory(Intent.CATEGORY_OPENABLE)
            .setType(if (mimeTypes.size == 1) mimeTypes[0] else "*/*")
            .putExtra(Intent.EXTRA_MIME_TYPES, mimeTypes.toTypedArray())
        startActivityForResult(intent, reqDocument)
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        when (requestCode) {
            reqFolder -> {
                val result = pendingFolder ?: return
                pendingFolder = null
                val uri = data?.data
                if (resultCode != Activity.RESULT_OK || uri == null) {
                    result.success(null)
                    return
                }
                contentResolver.takePersistableUriPermission(
                    uri,
                    Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION,
                )
                result.success(mapOf("uri" to uri.toString(), "name" to folderName(uri)))
            }
            reqDocument -> {
                val result = pendingDocument ?: return
                pendingDocument = null
                val uri = data?.data
                if (resultCode != Activity.RESULT_OK || uri == null) {
                    result.success(null)
                    return
                }
                background(result) {
                    mapOf("uri" to uri.toString(), "name" to displayName(uri), "bytes" to readFile(uri))
                }
            }
        }
    }

    private fun showNotification(id: Int, title: String, body: String) {
        val manager = getSystemService(NotificationManager::class.java)
        if (Build.VERSION.SDK_INT >= 26) {
            manager.createNotificationChannel(
                NotificationChannel(limitsChannelId, "Limits", NotificationManager.IMPORTANCE_DEFAULT),
            )
        }
        if (Build.VERSION.SDK_INT >= 33 &&
            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) {
            return
        }
        val open = PendingIntent.getActivity(
            this,
            0,
            Intent(this, MainActivity::class.java),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val notification = NotificationCompat.Builder(this, limitsChannelId)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle(title)
            .setContentText(body)
            .setStyle(NotificationCompat.BigTextStyle().bigText(body))
            .setContentIntent(open)
            .setAutoCancel(true)
            .build()
        manager.notify(id, notification)
    }

    private fun hasPermission(uri: Uri): Boolean =
        contentResolver.persistedUriPermissions.any { it.uri == uri && it.isReadPermission && it.isWritePermission }

    private fun folderName(tree: Uri): String {
        val docId = DocumentsContract.getTreeDocumentId(tree)
        val docUri = DocumentsContract.buildDocumentUriUsingTree(tree, docId)
        return displayName(docUri)
    }

    private fun displayName(uri: Uri): String {
        contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
            if (c.moveToFirst()) return c.getString(0) ?: uri.lastPathSegment ?: ""
        }
        return uri.lastPathSegment ?: ""
    }

    /** Document id of a folder: the tree root, or a sub-folder document built from the tree. */
    private fun folderDocId(uri: Uri): String =
        if (DocumentsContract.isDocumentUri(this, uri)) DocumentsContract.getDocumentId(uri) else DocumentsContract.getTreeDocumentId(uri)

    /** The sub-folder at [path] below [folder], created where missing. */
    /// Folders found or created by [ensureFolder], by tree and path: the
    /// Drive provider lists a folder's children from its own cache, so a
    /// folder created a moment ago can be missing from the list, and a
    /// second lookup would create a second "2026" next to it (Drive allows
    /// equal names). The remembered folder is used while it still exists.
    private val folderCache by lazy { getSharedPreferences("folder_cache", MODE_PRIVATE) }

    /// Rows of a folder listing. Cloud providers (Google Drive) answer at
    /// once with what they have cached and set EXTRA_LOADING while they
    /// fetch the rest: a list taken then can miss files, even be empty, and
    /// the app would create a second "Budget 2026.xlsx" or "2026" folder.
    /// So ask again until the provider is done; if it never is, fail (the
    /// sync goes offline) instead of reporting an incomplete folder.
    private fun queryChildren(children: Uri, cols: Array<String>): List<List<String?>> {
        val deadline = System.currentTimeMillis() + 15_000
        while (true) {
            val rows = ArrayList<List<String?>>()
            var loading = false
            contentResolver.query(children, cols, null, null, null)?.use { c ->
                loading = c.extras?.getBoolean(DocumentsContract.EXTRA_LOADING, false) == true
                while (c.moveToNext()) {
                    rows.add(List(cols.size) { i -> if (c.isNull(i)) null else c.getString(i) })
                }
            }
            if (!loading) return rows
            if (System.currentTimeMillis() > deadline) throw java.io.IOException("the folder is still loading, try again")
            Thread.sleep(500)
        }
    }

    private fun isFolder(uri: Uri): Boolean = try {
        contentResolver.query(uri, arrayOf(DocumentsContract.Document.COLUMN_MIME_TYPE), null, null, null)?.use { c ->
            c.moveToFirst() && c.getString(0) == DocumentsContract.Document.MIME_TYPE_DIR
        } ?: false
    } catch (e: Exception) {
        false
    }

    private fun ensureFolder(folder: Uri, path: List<String>): Uri {
        var current = DocumentsContract.buildDocumentUriUsingTree(folder, folderDocId(folder))
        val prefix = StringBuilder(folder.toString())
        for (name in path) {
            prefix.append('/').append(name)
            val key = prefix.toString()
            val cached = folderCache.getString(key, null)?.let { Uri.parse(it) }
            if (cached != null && isFolder(cached)) {
                current = cached
                continue
            }
            val children = DocumentsContract.buildChildDocumentsUriUsingTree(current, DocumentsContract.getDocumentId(current))
            val cols = arrayOf(DocumentsContract.Document.COLUMN_DOCUMENT_ID, DocumentsContract.Document.COLUMN_DISPLAY_NAME, DocumentsContract.Document.COLUMN_MIME_TYPE)
            val found: Uri? = queryChildren(children, cols)
                .firstOrNull { it[1] == name && it[2] == DocumentsContract.Document.MIME_TYPE_DIR }
                ?.let { DocumentsContract.buildDocumentUriUsingTree(current, it[0]) }
            current = found
                ?: DocumentsContract.createDocument(contentResolver, current, DocumentsContract.Document.MIME_TYPE_DIR, name)
                ?: throw IllegalStateException("cannot create folder $name")
            folderCache.edit().putString(key, current.toString()).apply()
        }
        return current
    }

    private fun listFiles(tree: Uri): List<Map<String, Any?>> {
        val parentId = folderDocId(tree)
        val children = DocumentsContract.buildChildDocumentsUriUsingTree(tree, parentId)
        val out = ArrayList<Map<String, Any?>>()
        val cols = arrayOf(
            DocumentsContract.Document.COLUMN_DOCUMENT_ID,
            DocumentsContract.Document.COLUMN_DISPLAY_NAME,
            DocumentsContract.Document.COLUMN_MIME_TYPE,
            DocumentsContract.Document.COLUMN_LAST_MODIFIED,
            DocumentsContract.Document.COLUMN_SIZE,
        )
        for (row in queryChildren(children, cols)) {
            out.add(
                mapOf(
                    "uri" to DocumentsContract.buildDocumentUriUsingTree(tree, row[0]).toString(),
                    "name" to row[1],
                    "mimeType" to row[2],
                    "lastModified" to row[3]?.toLongOrNull(),
                    "size" to row[4]?.toLongOrNull(),
                ),
            )
        }
        return out
    }

    private fun fileInfo(uri: Uri): Map<String, Any?>? {
        val cols = arrayOf(
            DocumentsContract.Document.COLUMN_DISPLAY_NAME,
            DocumentsContract.Document.COLUMN_LAST_MODIFIED,
            DocumentsContract.Document.COLUMN_SIZE,
        )
        contentResolver.query(uri, cols, null, null, null)?.use { c ->
            if (c.moveToFirst()) {
                return mapOf(
                    "name" to c.getString(0),
                    "lastModified" to (if (c.isNull(1)) null else c.getLong(1)),
                    "size" to (if (c.isNull(2)) null else c.getLong(2)),
                )
            }
        }
        return null
    }

    private fun readFile(uri: Uri): ByteArray =
        contentResolver.openInputStream(uri)?.use { it.readBytes() }
            ?: throw IllegalStateException("cannot open $uri")

    private fun writeFile(uri: Uri, bytes: ByteArray) {
        // "wt": truncate, so a shorter file never keeps stale tail bytes.
        val stream = contentResolver.openOutputStream(uri, "wt") ?: throw IllegalStateException("cannot write $uri")
        stream.use { it.write(bytes); it.flush() }
    }

    private fun createFile(tree: Uri, name: String, mimeType: String, bytes: ByteArray): String {
        val parent = DocumentsContract.buildDocumentUriUsingTree(tree, folderDocId(tree))
        val created = DocumentsContract.createDocument(contentResolver, parent, mimeType, name)
            ?: throw IllegalStateException("cannot create $name")
        writeFile(created, bytes)
        return created.toString()
    }
}
