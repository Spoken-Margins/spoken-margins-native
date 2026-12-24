package com.spokenmargins.data.importing

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runInterruptible
import okhttp3.OkHttpClient
import okhttp3.Request
import java.io.File
import java.io.IOException
import java.util.concurrent.TimeUnit

/** iPhone's `importRemotePDFInBackground` download: at most 50 MB, and only bytes that are a PDF. */
internal class PdfDownload(private val client: OkHttpClient = OkHttpClient.Builder().callTimeout(120, TimeUnit.SECONDS).build()) {
    suspend fun fetch(url: String, into: File): File = runInterruptible(Dispatchers.IO) {
        client.newCall(Request.Builder().url(url).build()).execute().use { response ->
            if (!response.isSuccessful) throw UnreadablePdf(NOT_A_PDF)
            val source = response.body.source()
            var total = 0L
            into.outputStream().use { out ->
                val buffer = ByteArray(64 * 1024)
                while (true) {
                    val read = source.read(buffer)
                    if (read < 0) break
                    total += read
                    if (total > MAXIMUM_BYTES) throw UnreadablePdf("This PDF is larger than the 50 MB import limit.")
                    out.write(buffer, 0, read)
                }
            }
        }
        if (!isPdf(into)) throw UnreadablePdf(NOT_A_PDF)
        into
    }

    companion object {
        const val MAXIMUM_BYTES = 50L * 1024 * 1024
        private const val NOT_A_PDF = "The shared link did not return a readable PDF."

        fun isPdf(file: File): Boolean {
            val head = ByteArray(1024)
            val read = try { file.inputStream().use { it.read(head) } } catch (_: IOException) { 0 }
            return read > 0 && String(head, 0, read, Charsets.ISO_8859_1).contains("%PDF-")
        }
    }
}
