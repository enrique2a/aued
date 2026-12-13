package com.aurlen.aued

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.provider.Settings
import android.system.Os
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * The Flutter activity, plus what only Android can tell: where the app's
 * folders are, and access to the shared storage (Documents, Download…),
 * so the file browser can work with paths as on the desktop.
 */
class MainActivity : FlutterActivity() {
    private var pendingAccess: MethodChannel.Result? = null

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
                    else -> result.notImplemented()
                }
            }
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
        if (requestCode == ACCESS_REQUEST) answerAccess()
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
    }
}
