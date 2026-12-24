package com.spokenmargins.importing

import android.content.ContentResolver
import android.content.Context
import android.net.Uri
import android.provider.OpenableColumns
import com.spokenmargins.contracts.ImportRequest
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.File
import java.util.UUID

/** Turns what the Files picker or another app handed over into a private copy the importer can read. */
object IncomingFiles {
    const val FOLDER_PREFIX = "incoming-"

    /** Null when the provider can't be read. Only `content:` addresses are taken: a `file:` one could name our own data. */
    suspend fun copy(context: Context, uri: Uri): ImportRequest.File? = withContext(Dispatchers.IO) {
        if (uri.scheme != ContentResolver.SCHEME_CONTENT) return@withContext null
        val folder = File(context.cacheDir, FOLDER_PREFIX + UUID.randomUUID())
        runCatching {
            val resolver = context.contentResolver
            val mimeType = resolver.getType(uri)
            val shown = resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { cursor ->
                if (cursor.moveToFirst()) cursor.getString(0) else null
            }
            val name = safeName(shown ?: uri.lastPathSegment)
            folder.mkdirs()
            val target = File(folder, name)
            resolver.openInputStream(uri)!!.use { input -> target.outputStream().use(input::copyTo) }
            ImportRequest.File(target.path, name, mimeType)
        }.getOrElse {
            folder.deleteRecursively()
            null
        }
    }

    /** Another app chooses the name, so it can't be allowed to name a folder, and it must fit the file system. */
    fun safeName(name: String?): String {
        val clean = name.orEmpty().substringAfterLast('/').substringAfterLast('\\')
            .filterNot { it.isISOControl() }.trim().trimStart('.')
        if (clean.isEmpty()) return "Shared file"
        if (clean.toByteArray().size <= 200) return clean
        val extension = clean.substringAfterLast('.', "").take(16)
        var stem = clean.substringBeforeLast('.')
        while (stem.toByteArray().size > 180) stem = stem.dropLast(1)
        return if (extension.isEmpty()) stem else "$stem.$extension"
    }
}
