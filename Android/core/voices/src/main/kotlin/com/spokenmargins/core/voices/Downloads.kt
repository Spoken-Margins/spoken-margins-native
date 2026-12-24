package com.spokenmargins.core.voices

import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.Context
import android.content.pm.ServiceInfo
import android.net.ConnectivityManager
import android.os.Build
import androidx.work.BackoffPolicy
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.ExistingWorkPolicy
import androidx.work.ForegroundInfo
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.WorkInfo
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import androidx.work.workDataOf
import kotlinx.coroutines.flow.first
import java.io.IOException
import java.util.concurrent.TimeUnit
import kotlin.coroutines.cancellation.CancellationException

/** Runs a voice download so it outlives the screen that asked for it. */
internal interface Downloads {
    /** Returns when the download has finished, however it ended; the store holds the outcome. */
    suspend fun run(id: String)
    fun cancel(id: String)
}

internal class WorkDownloads(private val context: Context) : Downloads {
    private fun name(id: String) = "voice-$id"

    override suspend fun run(id: String) {
        val request = OneTimeWorkRequestBuilder<VoiceDownloadWorker>()
            .setInputData(workDataOf(VoiceDownloadWorker.ID to id))
            .setConstraints(Constraints.Builder().setRequiredNetworkType(network()).build())
            .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 10, TimeUnit.SECONDS)
            .build()
        val work = WorkManager.getInstance(context)
        // Asking again takes the answer given now: one left waiting for Wi-Fi may be allowed on mobile data this time.
        // The files part-downloaded are kept.
        work.enqueueUniqueWork(name(id), ExistingWorkPolicy.REPLACE, request)
        work.getWorkInfosForUniqueWorkFlow(name(id)).first { all -> all.isNotEmpty() && all.all { it.state.isFinished } }
    }

    /**
     * Mobile data is used only for a download asked for while on it, which the Voices screen confirms first. One that
     * starts on Wi-Fi waits for Wi-Fi if it drops.
     */
    private fun network(): NetworkType {
        val connectivity = context.getSystemService(ConnectivityManager::class.java)
        val onMobile = connectivity.activeNetwork != null && connectivity.isActiveNetworkMetered
        return if (onMobile) NetworkType.CONNECTED else NetworkType.UNMETERED
    }

    override fun cancel(id: String) {
        WorkManager.getInstance(context).cancelUniqueWork(name(id))
    }
}

class VoiceDownloadWorker(context: Context, parameters: WorkerParameters) : CoroutineWorker(context, parameters) {
    override suspend fun doWork(): Result {
        val id = inputData.getString(ID) ?: return Result.failure()
        val context = applicationContext
        val store = VoiceStore.shared(context.filesDir)
        val voice = VoiceStore.catalog { name -> context.assets.open(name).bufferedReader().use { it.readText() } }
            .firstOrNull { it.id == id } ?: return Result.failure()
        // Without this Android stops a worker after ten minutes. Refused from the background on some phones; the
        // download then carries on in ten-minute pieces, resuming where it stopped.
        runCatching { setForeground(foreground()) }
        return try {
            store.install(voice)
            Result.success()
        } catch (e: CancellationException) {
            throw e
        } catch (e: IOException) {
            if (runAttemptCount < ATTEMPTS) Result.retry() else Result.failure()
        } catch (e: Exception) {
            Result.failure()
        }
    }

    private fun foreground(): ForegroundInfo {
        val manager = applicationContext.getSystemService(NotificationManager::class.java)
        manager.createNotificationChannel(NotificationChannel(CHANNEL, "Voice downloads", NotificationManager.IMPORTANCE_LOW))
        val notification = android.app.Notification.Builder(applicationContext, CHANNEL)
            .setSmallIcon(android.R.drawable.stat_sys_download)
            .setContentTitle("Downloading a voice")
            .setOngoing(true)
            .build()
        return if (Build.VERSION.SDK_INT >= 29) {
            ForegroundInfo(NOTIFICATION, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
        } else {
            ForegroundInfo(NOTIFICATION, notification)
        }
    }

    internal companion object {
        const val ID = "voice"
        private const val CHANNEL = "voice-downloads"
        private const val NOTIFICATION = 6941
        private const val ATTEMPTS = 5
    }
}
