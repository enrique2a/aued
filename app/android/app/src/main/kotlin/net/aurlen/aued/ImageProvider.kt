package net.aurlen.aued

import android.content.ContentProvider
import android.content.ContentValues
import android.content.Context
import android.database.Cursor
import android.database.MatrixCursor
import android.net.Uri
import android.os.ParcelFileDescriptor
import android.provider.OpenableColumns
import java.io.File
import java.io.FileNotFoundException

/** The image type of a file extension (`png`, `jpg`…), or null for none of them. */
fun imageMime(extension: String): String? = when (extension.lowercase()) {
    "png" -> "image/png"
    "jpg", "jpeg" -> "image/jpeg"
    "gif" -> "image/gif"
    "webp" -> "image/webp"
    "bmp" -> "image/bmp"
    else -> null
}

/**
 * The image Copy image put on the clipboard, for the app that pastes it:
 * a clipboard image is a content:// address, read through a provider.
 * Only the one file of [ImageProvider.folder] is served, read-only; the
 * clipboard lets the app that pastes read it.
 */
class ImageProvider : ContentProvider() {
    companion object {
        /** The folder of the copied image, in the app's cache. */
        fun folder(context: Context) = File(context.cacheDir, "clipboard")

        /** The address of `file`, a file of [folder]. */
        fun uriOf(context: Context, file: File): Uri =
            Uri.Builder().scheme("content")
                .authority("${context.packageName}.images")
                .appendPath(file.name)
                .build()
    }

    override fun onCreate() = true

    /** The file at `uri`, if it is one of [folder]. */
    private fun fileOf(uri: Uri): File? {
        val context = context ?: return null
        val name = uri.lastPathSegment ?: return null
        val file = File(folder(context), name)
        return if (uri.pathSegments.size == 1 && file.isFile) file else null
    }

    override fun getType(uri: Uri): String? =
        fileOf(uri)?.let { imageMime(it.extension) }

    override fun openFile(uri: Uri, mode: String): ParcelFileDescriptor {
        if (mode != "r") throw SecurityException("read-only")
        val file = fileOf(uri) ?: throw FileNotFoundException(uri.toString())
        return ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY)
    }

    override fun query(
        uri: Uri,
        projection: Array<out String>?,
        selection: String?,
        selectionArgs: Array<out String>?,
        sortOrder: String?,
    ): Cursor? {
        val file = fileOf(uri) ?: return null
        val columns = projection ?: arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE)
        val cursor = MatrixCursor(columns)
        cursor.addRow(
            columns.map {
                when (it) {
                    OpenableColumns.DISPLAY_NAME -> file.name
                    OpenableColumns.SIZE -> file.length()
                    else -> null
                }
            }
        )
        return cursor
    }

    override fun insert(uri: Uri, values: ContentValues?): Uri? = null
    override fun delete(uri: Uri, selection: String?, selectionArgs: Array<out String>?) = 0
    override fun update(
        uri: Uri,
        values: ContentValues?,
        selection: String?,
        selectionArgs: Array<out String>?,
    ) = 0
}
