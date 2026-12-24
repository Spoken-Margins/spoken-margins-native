package com.spokenmargins.data.library

import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import androidx.work.BackoffPolicy
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import androidx.work.workDataOf
import com.spokenmargins.bridge.SwiftCore
import com.spokenmargins.contracts.AppSettings
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.first
import kotlinx.serialization.json.JsonObject
import okhttp3.OkHttpClient
import java.io.File
import java.util.concurrent.TimeUnit

/** Episodes kept on the phone. */
interface EpisodeDownloads {
    /** [userInitiated] downloads on any connection the setting allows; otherwise it waits for Wi-Fi. */
    suspend fun start(itemId: String, userInitiated: Boolean)
    suspend fun remove(itemId: String)
    fun cancel(itemId: String)

    /** Picks up what a lost connection or a killed app left unfinished. */
    suspend fun resume()
}

/** Downloads run in WorkManager, so they finish with the app closed and wait for the right network. */
class WorkManagerEpisodeDownloads(
    private val context: Context,
    private val settings: Flow<AppSettings>,
) : EpisodeDownloads {
    private val downloader by lazy { downloader(context) }

    override suspend fun start(itemId: String, userInitiated: Boolean) {
        val wifiOnly = settings.first().downloadOnWifiOnly
        val plan = downloader.plan(itemId, userInitiated, transport(context), wifiOnly)
        if (plan.action != "none") enqueue(itemId, userInitiated, wifiOnly, ExistingWorkPolicy.REPLACE)
    }

    private fun enqueue(itemId: String, userInitiated: Boolean, wifiOnly: Boolean, policy: ExistingWorkPolicy) {
        val network = if (userInitiated || !wifiOnly) NetworkType.CONNECTED else NetworkType.UNMETERED
        val request = OneTimeWorkRequestBuilder<EpisodeDownloadWorker>()
            .setInputData(workDataOf("itemId" to itemId, "userInitiated" to userInitiated, "wifiOnly" to wifiOnly))
            .setConstraints(Constraints.Builder().setRequiredNetworkType(network).setRequiresStorageNotLow(true).build())
            .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 30, TimeUnit.SECONDS)
            .build()
        WorkManager.getInstance(context).enqueueUniqueWork(work(itemId), policy, request)
    }

    override suspend fun remove(itemId: String) {
        cancel(itemId)
        SwiftCore.call<JsonObject, JsonObject>("library.removeDownload", obj("itemId" to itemId))
    }

    override fun cancel(itemId: String) {
        WorkManager.getInstance(context).cancelUniqueWork(work(itemId))
    }

    override suspend fun resume() {
        val wifiOnly = settings.first().downloadOnWifiOnly
        SwiftCore.call<List<Waiting>>("library.downloadsWaiting")
            .forEach { enqueue(it.itemId, userInitiated = false, wifiOnly, ExistingWorkPolicy.KEEP) }
    }

    @kotlinx.serialization.Serializable private data class Waiting(val itemId: String)

    private fun work(itemId: String) = "sm-download-$itemId"
}

private fun downloader(context: Context) = EpisodeDownloader(
    EpisodeFetch(
        OkHttpClient.Builder().connectTimeout(30, TimeUnit.SECONDS).readTimeout(60, TimeUnit.SECONDS).build(),
        File(context.filesDir, "PodcastAudio/staging"),
    ),
)

internal fun transport(context: Context): Transport {
    val manager = context.getSystemService(ConnectivityManager::class.java)
    val capabilities = manager?.getNetworkCapabilities(manager.activeNetwork) ?: return Transport.unavailable
    return when {
        capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED) -> Transport.wifi
        capabilities.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> Transport.cellular
        else -> Transport.other
    }
}

class EpisodeDownloadWorker(context: Context, parameters: WorkerParameters) : CoroutineWorker(context, parameters) {
    override suspend fun doWork(): Result {
        val itemId = inputData.getString("itemId") ?: return Result.failure()
        // WorkManager can start the process without the app's screen having opened the Library.
        SwiftCore.open(applicationContext.filesDir, applicationContext.cacheDir)
        val outcome = downloader(applicationContext).run(
            itemId,
            userInitiated = inputData.getBoolean("userInitiated", false),
            transport = transport(applicationContext),
            wifiOnly = inputData.getBoolean("wifiOnly", true),
            lastAttempt = runAttemptCount >= 4,
        )
        // Waiting means this connection isn't allowed to carry it: try again when WorkManager next finds one.
        return if (outcome == EpisodeDownloader.Outcome.Done) Result.success() else Result.retry()
    }
}
