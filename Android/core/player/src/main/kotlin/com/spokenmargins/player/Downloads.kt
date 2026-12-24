package com.spokenmargins.player

import android.content.Context
import androidx.work.*
import com.spokenmargins.contracts.EpisodeDownloads
import com.spokenmargins.contracts.SettingsRepository
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.*
import okhttp3.OkHttpClient
import okhttp3.Request
import java.io.File
import java.security.MessageDigest

/** Episodes kept on the phone. A half-arrived file has another name, so it is never played. */
class Downloads(
    private val context: Context,
    private val scope: CoroutineScope,
    private val settings: SettingsRepository,
) : EpisodeDownloads {
    private val mutableDownloaded = MutableStateFlow(files.ids(context))
    override val downloaded: StateFlow<Set<String>> = mutableDownloaded
    override val downloading: StateFlow<Map<String, Float>> = progress

    init {
        scope.launch { finished.collect { mutableDownloaded.value = files.ids(context) } }
    }

    override fun path(itemId: String) = files.file(context, itemId).takeIf { it.isFile }?.path

    override fun download(itemId: String, url: String) {
        if (path(itemId) != null) return
        scope.launch {
            val network = if (settings.settings.first().downloadOnWifiOnly) NetworkType.UNMETERED else NetworkType.CONNECTED
            val work = OneTimeWorkRequestBuilder<DownloadWorker>()
                .setInputData(workDataOf(DownloadWorker.ID to itemId, DownloadWorker.URL to url))
                .setConstraints(Constraints(requiredNetworkType = network))
                .build()
            WorkManager.getInstance(context).enqueueUniqueWork(workName(itemId), ExistingWorkPolicy.KEEP, work)
        }
    }

    override fun remove(itemId: String) {
        WorkManager.getInstance(context).cancelUniqueWork(workName(itemId))
        files.file(context, itemId).delete()
        progress.update { it - itemId }
        mutableDownloaded.value = files.ids(context)
    }

    private fun workName(itemId: String) = "download:$itemId"

    internal object files {
        private const val SUFFIX = ".audio"
        private fun directory(context: Context) = File(context.filesDir, "downloads")

        /** Ids come from the Library; hashing keeps any of them a safe file name, and the list maps them back. */
        fun file(context: Context, itemId: String) = File(directory(context), name(itemId) + SUFFIX)
        private fun name(itemId: String) =
            MessageDigest.getInstance("SHA-256").digest(itemId.toByteArray()).joinToString("") { "%02x".format(it) }
        private fun idFile(context: Context, itemId: String) = File(directory(context), name(itemId) + ".id")

        fun remember(context: Context, itemId: String) {
            directory(context).mkdirs()
            idFile(context, itemId).writeText(itemId)
        }

        fun ids(context: Context): Set<String> = directory(context).listFiles().orEmpty()
            .filter { it.name.endsWith(".id") && File(it.path.removeSuffix(".id") + SUFFIX).isFile }
            .map { it.readText() }.toSet()
    }

    companion object {
        internal val progress = MutableStateFlow(emptyMap<String, Float>())
        internal val finished = MutableStateFlow(0)
    }
}

class DownloadWorker(context: Context, parameters: WorkerParameters) : CoroutineWorker(context, parameters) {
    override suspend fun doWork(): Result = withContext(Dispatchers.IO) {
        val id = inputData.getString(ID) ?: return@withContext Result.failure()
        val url = inputData.getString(URL) ?: return@withContext Result.failure()
        val target = Downloads.files.file(applicationContext, id)
        val part = File(target.path + ".part")
        try {
            Downloads.progress.update { it + (id to 0f) }
            Downloads.files.remember(applicationContext, id)
            client.newCall(Request.Builder().url(url).build()).execute().use { response ->
                if (!response.isSuccessful) {
                    return@withContext if (response.code >= 500 && runAttemptCount < 3) Result.retry() else Result.failure()
                }
                val total = response.body.contentLength()
                part.outputStream().use { out ->
                    val input = response.body.byteStream()
                    val buffer = ByteArray(64 * 1024)
                    var received = 0L
                    while (true) {
                        ensureActive()
                        val count = input.read(buffer)
                        if (count < 0) break
                        out.write(buffer, 0, count)
                        received += count
                        if (total > 0) Downloads.progress.update { it + (id to received.toFloat() / total) }
                    }
                    check(total < 0 || received == total) { "The download was cut off." }
                }
            }
            check(part.renameTo(target))
            Downloads.finished.update { it + 1 }
            Result.success()
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (failed: Exception) {
            if (runAttemptCount < 3) Result.retry() else Result.failure()
        } finally {
            part.delete()
            Downloads.progress.update { it - id }
        }
    }

    companion object {
        const val ID = "id"
        const val URL = "url"
        private val client by lazy { OkHttpClient() }
    }
}
