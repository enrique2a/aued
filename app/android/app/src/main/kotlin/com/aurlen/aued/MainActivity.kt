package com.aurlen.aued

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import android.provider.Settings
import android.system.Os
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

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

    override fun onCreate(savedInstanceState: Bundle?) {
        // Before Flutter and the Rust library start: the settings file
        // goes in the app's private folder (XDG_CONFIG_HOME/aued/settings),
        // and "~/" in the file browser is the shared storage.
        Os.setenv("XDG_CONFIG_HOME", filesDir.absolutePath, true)
        Os.setenv("HOME", sharedFolder(), true)
        super.onCreate(savedInstanceState)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "aued/storage")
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
            type = if (name.endsWith(".age", ignoreCase = true)) {
                "application/octet-stream"
            } else {
                "text/plain"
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

    /** Keeps access to the document across runs, where the provider allows it. */
    private fun keep(uri: Uri) {
        try {
            contentResolver.takePersistableUriPermission(
                uri,
                Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION,
            )
        } catch (e: SecurityException) {
            // Only for this run, then.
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
