package net.aurlen.aued

import android.Manifest
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.os.Process
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import android.provider.Settings
import android.system.Os
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

/**
 * The Flutter activity, plus what only Android can do: the system's
 * picker to open and save documents (no permission needed: the app gets
 * the picked ones only), where the app's folders are, and access to the
 * shared storage (Documents, Download…) for the app's own file browser.
 */
class MainActivity : FlutterActivity() {
    private var pendingAccess: MethodChannel.Result? = null
    private var pendingOpen: MethodChannel.Result? = null
    private var pendingCreate: MethodChannel.Result? = null
    private val main = Handler(Looper.getMainLooper())
    private var channel: MethodChannel? = null

    /** What other apps sent (Open with, Share), until Dart asks for it. */
    private val incoming = mutableListOf<Map<String, Any?>>()

    /** Whether Dart asked, so later arrivals go straight to it. */
    private var dartListening = false

    override fun onCreate(savedInstanceState: Bundle?) {
        // Before Flutter and the Rust library start: the settings file
        // goes in the app's private folder (XDG_CONFIG_HOME/aued/settings),
        // and "~/" in the file browser is the shared storage.
        Os.setenv("XDG_CONFIG_HOME", filesDir.absolutePath, true)
        Os.setenv("HOME", sharedFolder(), true)
        super.onCreate(savedInstanceState)
        // Not again when the activity comes back after being destroyed.
        if (savedInstanceState == null) receive(intent)
    }

    /** One aued (singleTask): a document sent while it runs comes here. */
    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        receive(intent)
    }

    /**
     * Reads what `intent` brings (Open with, or Share: text or documents),
     * off the main thread, and hands it to Dart.
     */
    private fun receive(intent: Intent?) {
        val action = intent?.action ?: return
        val uris = mutableListOf<Uri>()
        var text: String? = null
        when (action) {
            Intent.ACTION_VIEW, Intent.ACTION_EDIT -> intent.data?.let { uris.add(it) }
            Intent.ACTION_SEND -> {
                val stream = streamOf(intent)
                if (stream != null) {
                    uris.add(stream)
                } else {
                    text = intent.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString()
                }
            }
            Intent.ACTION_SEND_MULTIPLE -> uris.addAll(streamsOf(intent))
            else -> return
        }
        val grantsWrite = intent.flags and Intent.FLAG_GRANT_WRITE_URI_PERMISSION != 0
        Thread {
            val items = mutableListOf<Map<String, Any?>>()
            text?.let { items.add(mapOf("kind" to "text", "text" to it)) }
            for (uri in uris) {
                items.add(
                    try {
                        val writable = grantsWrite || canWrite(uri)
                        val kept = keep(uri, writable)
                        val bytes = contentResolver.openInputStream(uri)?.use { it.readBytes() }
                            ?: throw java.io.IOException("can't read $uri")
                        mapOf(
                            "kind" to "document",
                            "address" to uri.toString(),
                            "name" to nameOf(uri),
                            "bytes" to bytes,
                            "writable" to writable,
                            "kept" to kept,
                        )
                    } catch (e: Exception) {
                        mapOf("kind" to "error", "error" to (e.message ?: e.toString()))
                    },
                )
            }
            if (items.isNotEmpty()) main.post { deliver(items) }
        }.start()
    }

    private fun deliver(items: List<Map<String, Any?>>) {
        val dart = channel
        if (dartListening && dart != null) {
            dart.invokeMethod("incoming", items)
        } else {
            incoming.addAll(items)
        }
    }

    private fun canWrite(uri: Uri): Boolean =
        checkUriPermission(
            uri,
            Process.myPid(),
            Process.myUid(),
            Intent.FLAG_GRANT_WRITE_URI_PERMISSION,
        ) == PackageManager.PERMISSION_GRANTED

    @Suppress("DEPRECATION") // The typed getter is Android 13 and later only.
    private fun streamOf(intent: Intent): Uri? =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
        } else {
            intent.getParcelableExtra(Intent.EXTRA_STREAM)
        }

    @Suppress("DEPRECATION")
    private fun streamsOf(intent: Intent): List<Uri> =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri::class.java)
        } else {
            intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM)
        } ?: emptyList()

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // aued/clipboard: an image on the clipboard, which Flutter's own
        // clipboard can't read (lib/src/clipboard_image.dart).
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "aued/clipboard")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "image" -> clipboardImage(result)
                    "copyImage" -> copyImage(
                        call.argument<ByteArray>("bytes"),
                        call.argument<String>("type") ?: "",
                        result,
                    )
                    else -> result.notImplemented()
                }
            }
        val storage = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "aued/storage")
        channel = storage
        storage
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "hasAccess" -> result.success(hasAccess())
                    "requestAccess" -> requestAccess(result)
                    "sharedFolder" -> result.success(sharedFolder())
                    "appFolder" -> result.success(filesDir.absolutePath)
                    "openDocuments" -> openDocuments(result)
                    "createDocument" ->
                        createDocument(call.argument<String>("name") ?: "", result)
                    "writeDocument" -> writeDocument(
                        call.argument<String>("address")!!,
                        call.argument<ByteArray>("bytes")!!,
                        result,
                    )
                    "deleteDocument" -> deleteDocument(call.argument<String>("address")!!, result)
                    "readDocuments" ->
                        readDocuments(call.argument<List<String>>("addresses")!!, result)
                    "tidyAccess" -> {
                        tidyAccess(call.argument<List<String>>("keep")!!)
                        result.success(null)
                    }
                    "incoming" -> {
                        dartListening = true
                        result.success(incoming.toList())
                        incoming.clear()
                    }
                    else -> result.notImplemented()
                }
            }
    }

    /** The picker for documents to open, several at once. */
    private fun openDocuments(result: MethodChannel.Result) {
        pendingOpen?.success(emptyList<Any>())
        pendingOpen = result
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "*/*"
            putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
        }
        startActivityForResult(intent, OPEN_REQUEST)
    }

    /** The picker for a new document, offering `name`. */
    private fun createDocument(name: String, result: MethodChannel.Result) {
        pendingCreate?.success(null)
        pendingCreate = result
        val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = when {
                name.endsWith(".age", ignoreCase = true) -> "application/octet-stream"
                name.endsWith(".html", ignoreCase = true) -> "text/html"
                imageMime(name.substringAfterLast('.', "")) != null ->
                    imageMime(name.substringAfterLast('.', ""))!!
                else -> "text/plain"
            }
            putExtra(Intent.EXTRA_TITLE, name)
        }
        startActivityForResult(intent, CREATE_REQUEST)
    }

    /** The picked documents: kept for later runs, named and read, off the main thread. */
    private fun answerOpen(data: Intent?) {
        val result = pendingOpen ?: return
        pendingOpen = null
        val uris = buildList {
            data?.clipData?.let { clip -> for (i in 0 until clip.itemCount) add(clip.getItemAt(i).uri) }
            if (isEmpty()) data?.data?.let { add(it) }
        }
        Thread {
            try {
                val docs = uris.map { uri ->
                    keep(uri)
                    val bytes = contentResolver.openInputStream(uri)?.use { it.readBytes() }
                        ?: throw java.io.IOException("can't read $uri")
                    mapOf("address" to uri.toString(), "name" to nameOf(uri), "bytes" to bytes)
                }
                main.post { result.success(docs) }
            } catch (e: Exception) {
                main.post { result.error("read", e.message ?: e.toString(), null) }
            }
        }.start()
    }

    /**
     * The clipboard's image, as {"bytes", "type"} (read off the main
     * thread), or null: one copied from another app comes as a
     * content:// address with an image type.
     */
    private fun clipboardImage(result: MethodChannel.Result) {
        val clipboard = getSystemService(CLIPBOARD_SERVICE) as ClipboardManager
        val clip = clipboard.primaryClip
        val uri = clip?.takeIf { it.itemCount > 0 }?.getItemAt(0)?.uri
        val type = uri?.let { contentResolver.getType(it) }
        val extension = listOf("png", "jpg", "gif", "webp", "bmp")
            .firstOrNull { type != null && imageMime(it) == type }
        if (uri == null || extension == null) {
            result.success(null)
            return
        }
        Thread {
            try {
                val bytes = contentResolver.openInputStream(uri)?.use { it.readBytes() }
                main.post {
                    result.success(bytes?.let { mapOf("bytes" to it, "type" to extension) })
                }
            } catch (e: Exception) {
                main.post { result.success(null) }
            }
        }.start()
    }

    /**
     * Copy image: `bytes`, of the kind `type` (`png`, `jpg`…), on the
     * clipboard, as the address of a copy in the cache that ImageProvider
     * serves (the copy before it is removed). True once it is there.
     */
    private fun copyImage(bytes: ByteArray?, type: String, result: MethodChannel.Result) {
        val mime = imageMime(type)
        if (bytes == null || mime == null) {
            result.success(false)
            return
        }
        Thread {
            val uri = try {
                val folder = ImageProvider.folder(this)
                folder.mkdirs()
                folder.listFiles()?.forEach { it.delete() }
                // A new name each time: an app that pasted the last one
                // may keep its address.
                val file = File(folder, "image-${System.currentTimeMillis()}.$type")
                file.writeBytes(bytes)
                ImageProvider.uriOf(this, file)
            } catch (e: Exception) {
                null
            }
            main.post {
                if (uri == null) {
                    result.success(false)
                    return@post
                }
                val clipboard = getSystemService(CLIPBOARD_SERVICE) as ClipboardManager
                clipboard.setPrimaryClip(ClipData.newUri(contentResolver, "image", uri))
                result.success(true)
            }
        }.start()
    }

    private fun answerCreate(data: Intent?) {
        val result = pendingCreate ?: return
        pendingCreate = null
        val uri = data?.data
        if (uri == null) {
            result.success(null)
            return
        }
        keep(uri)
        result.success(mapOf("address" to uri.toString(), "name" to nameOf(uri)))
    }

    /** Writes over the document, off the main thread. */
    private fun writeDocument(address: String, bytes: ByteArray, result: MethodChannel.Result) {
        val uri = Uri.parse(address)
        Thread {
            try {
                // "wt" truncates; some providers only take "w".
                val out = try {
                    contentResolver.openOutputStream(uri, "wt")
                } catch (e: Exception) {
                    contentResolver.openOutputStream(uri, "w")
                } ?: throw java.io.IOException("can't write $address")
                out.use { it.write(bytes) }
                main.post { result.success(null) }
            } catch (e: Exception) {
                main.post { result.error("write", e.message ?: e.toString(), null) }
            }
        }.start()
    }

    private fun deleteDocument(address: String, result: MethodChannel.Result) {
        try {
            DocumentsContract.deleteDocument(contentResolver, Uri.parse(address))
            result.success(null)
        } catch (e: Exception) {
            result.error("delete", e.message ?: e.toString(), null)
        }
    }

    /**
     * Keeps access to the document across runs, where the sender allows it:
     * reading, and writing if `write`.
     */
    private fun keep(uri: Uri, write: Boolean = true): Boolean {
        val flags = Intent.FLAG_GRANT_READ_URI_PERMISSION or
            if (write) Intent.FLAG_GRANT_WRITE_URI_PERMISSION else 0
        return try {
            contentResolver.takePersistableUriPermission(uri, flags)
            true
        } catch (e: SecurityException) {
            false // Only for this run, then.
        }
    }

    /**
     * Reads the documents at `addresses` again (kept from an earlier run),
     * off the main thread: the name and bytes of each one that could be
     * read; one gone, or no longer allowed, is left out.
     */
    private fun readDocuments(addresses: List<String>, result: MethodChannel.Result) {
        Thread {
            val read = mutableListOf<Map<String, Any>>()
            for (address in addresses) {
                try {
                    val uri = Uri.parse(address)
                    val bytes = contentResolver.openInputStream(uri)?.use { it.readBytes() }
                        ?: continue
                    read.add(mapOf("address" to address, "name" to nameOf(uri), "bytes" to bytes))
                } catch (e: Exception) {
                    // Left out.
                }
            }
            main.post { result.success(read) }
        }.start()
    }

    /**
     * Gives back the access kept to documents not in `keep` (Android
     * keeps a limited number), so it never runs out.
     */
    private fun tidyAccess(keep: List<String>) {
        val wanted = keep.toSet()
        for (permission in contentResolver.persistedUriPermissions) {
            if (permission.uri.toString() in wanted) continue
            val flags = (if (permission.isReadPermission) Intent.FLAG_GRANT_READ_URI_PERMISSION else 0) or
                if (permission.isWritePermission) Intent.FLAG_GRANT_WRITE_URI_PERMISSION else 0
            try {
                contentResolver.releasePersistableUriPermission(permission.uri, flags)
            } catch (e: SecurityException) {
                // Already gone.
            }
        }
    }

    /** The name the system shows for the document, else the end of its address. */
    private fun nameOf(uri: Uri): String {
        try {
            contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
                ?.use { c -> if (c.moveToFirst() && !c.isNull(0)) return c.getString(0) }
        } catch (e: Exception) {
            // Below.
        }
        return uri.lastPathSegment?.substringAfterLast('/') ?: uri.toString()
    }

    @Suppress("DEPRECATION") // The path API is the one that fits files by path.
    private fun sharedFolder(): String = Environment.getExternalStorageDirectory().absolutePath

    private fun hasAccess(): Boolean =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            Environment.isExternalStorageManager()
        } else {
            checkSelfPermission(Manifest.permission.WRITE_EXTERNAL_STORAGE) ==
                PackageManager.PERMISSION_GRANTED
        }

    /** Asks for access; answers whether it was given, once the user is back. */
    private fun requestAccess(result: MethodChannel.Result) {
        if (hasAccess()) {
            result.success(true)
            return
        }
        pendingAccess?.success(false)
        pendingAccess = result
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            // "All files access" is a switch in the system settings.
            val intent = Intent(
                Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION,
                Uri.parse("package:$packageName"),
            )
            try {
                startActivityForResult(intent, ACCESS_REQUEST)
            } catch (e: Exception) {
                startActivityForResult(
                    Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION),
                    ACCESS_REQUEST,
                )
            }
        } else {
            requestPermissions(
                arrayOf(
                    Manifest.permission.READ_EXTERNAL_STORAGE,
                    Manifest.permission.WRITE_EXTERNAL_STORAGE,
                ),
                ACCESS_REQUEST,
            )
        }
    }

    private fun answerAccess() {
        pendingAccess?.success(hasAccess())
        pendingAccess = null
    }

    @Deprecated("The Activity Result API needs a dependency; this does not.")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        when (requestCode) {
            ACCESS_REQUEST -> answerAccess()
            OPEN_REQUEST -> answerOpen(if (resultCode == RESULT_OK) data else null)
            CREATE_REQUEST -> answerCreate(if (resultCode == RESULT_OK) data else null)
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == ACCESS_REQUEST) answerAccess()
    }

    private companion object {
        const val ACCESS_REQUEST = 1
        const val OPEN_REQUEST = 2
        const val CREATE_REQUEST = 3
    }
}
