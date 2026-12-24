package com.spokenmargins.nowplaying

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.util.LruCache
import androidx.compose.foundation.Image
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.produceState
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.InputStream
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest

/** Fetches a picture when the row that shows it is drawn, never earlier. */
fun interface PictureSource {
    suspend fun load(url: String, cacheDir: File): Bitmap?
}

val LocalPictures = staticCompositionLocalOf<PictureSource> { WebPictures }

private const val Limit = 16 * 1024 * 1024
private const val MaxSide = 2048

/** The bytes, or null past [limit]: a download stops there rather than fill the phone. */
fun InputStream.readUpTo(limit: Int): ByteArray? {
    val out = ByteArrayOutputStream()
    val buffer = ByteArray(64 * 1024)
    while (true) {
        val read = read(buffer)
        if (read < 0) return out.toByteArray()
        if (out.size() + read > limit) return null
        out.write(buffer, 0, read)
    }
}

/** HTTPS only, no cookies (the platform keeps none unless an app installs a handler), kept in the cache folder. */
object WebPictures : PictureSource {
    private val memory = object : LruCache<String, Bitmap>(32 * 1024 * 1024) {
        override fun sizeOf(key: String, value: Bitmap) = value.byteCount
    }

    override suspend fun load(url: String, cacheDir: File): Bitmap? = withContext(Dispatchers.IO) {
        memory.get(url) ?: runCatching {
            val file = File(cacheDir, "pictures/${name(url)}")
            val bytes = if (file.isFile) file.readBytes() else download(url)?.also {
                file.parentFile?.mkdirs()
                file.writeBytes(it)
            }
            bytes?.let(::decode)?.also { memory.put(url, it) }
        }.getOrNull()
    }

    private fun download(url: String): ByteArray? {
        if (!url.startsWith("https://", ignoreCase = true)) return null
        val connection = URL(url).openConnection() as HttpURLConnection
        connection.connectTimeout = 15_000
        connection.readTimeout = 15_000
        return try {
            if (connection.responseCode != 200 || connection.contentLengthLong > Limit) null
            else connection.inputStream.use { it.readUpTo(Limit) }
        } finally {
            connection.disconnect()
        }
    }

    private fun decode(bytes: ByteArray): Bitmap? {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
        var sample = 1
        while (maxOf(bounds.outWidth, bounds.outHeight) / sample > MaxSide) sample *= 2
        return BitmapFactory.decodeByteArray(bytes, 0, bytes.size, BitmapFactory.Options().apply { inSampleSize = sample })
    }

    private fun name(url: String) =
        MessageDigest.getInstance("SHA-256").digest(url.toByteArray()).joinToString("") { "%02x".format(it) }
}

/** The picture at [url] once it arrives; [placeholder] until then and when it can't be read. */
@Composable
fun Picture(url: String?, description: String?, modifier: Modifier = Modifier, contentScale: ContentScale = ContentScale.Fit,
            placeholder: @Composable () -> Unit = {}) {
    val source = LocalPictures.current
    val cache = LocalContext.current.cacheDir
    val bitmap by produceState<Bitmap?>(null, url) { value = url?.let { source.load(it, cache) } }
    bitmap?.let { Image(it.asImageBitmap(), description, modifier, contentScale = contentScale) } ?: placeholder()
}
