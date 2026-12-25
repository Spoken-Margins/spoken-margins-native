package com.spokenmargins.data.sharing

import okhttp3.OkHttpClient
import okhttp3.Request
import java.io.File
import java.io.IOException
import java.util.concurrent.TimeUnit

/** Gets a sealed link's bytes into [into] and returns the HTTP status, or 0 when the phone can't reach the server. */
fun interface SealedFetch {
    fun get(url: String, maximumBytes: Int, into: File): Int
}

/** As the iPhone fetches it: no cookies, no redirects, a size cap, and time for a slow line. */
class OkHttpSealedFetch : SealedFetch {
    private val client = OkHttpClient.Builder()
        .followRedirects(false).followSslRedirects(false)
        .callTimeout(300, TimeUnit.SECONDS)
        .build()

    override fun get(url: String, maximumBytes: Int, into: File): Int = try {
        client.newCall(Request.Builder().url(url).build()).execute().use { response ->
            var total = 0L
            var tooBig = false
            into.outputStream().use { out ->
                val buffer = ByteArray(64 * 1024)
                val body = response.body.byteStream()
                while (!tooBig) {
                    val read = body.read(buffer)
                    if (read < 0) break
                    total += read
                    tooBig = total > maximumBytes
                    if (!tooBig) out.write(buffer, 0, read)
                }
            }
            if (tooBig) 413 else response.code
        }
    } catch (error: IOException) {
        0
    }
}
