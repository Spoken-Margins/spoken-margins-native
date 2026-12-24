package com.spokenmargins.data.following

import android.content.Context
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.NetworkType
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import com.spokenmargins.bridge.SwiftCore
import com.spokenmargins.bridge.SwiftCoreException
import com.spokenmargins.contracts.StoreChanges
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import java.util.concurrent.TimeUnit

/** The background look at followed feeds: every six hours at the earliest, only while something is followed. */
class FollowingRefresh(context: Context, parameters: WorkerParameters) : CoroutineWorker(context, parameters) {
    override suspend fun doWork(): Result = try {
        SwiftCore.open(applicationContext.filesDir, applicationContext.cacheDir)
        val input = JsonObject(mapOf("force" to JsonPrimitive(false), "firstScreenOnly" to JsonPrimitive(false)))
        val refreshed = SwiftCore.call<JsonObject, Refreshed>("following.refresh", input)
        StoreChanges.changed()
        // Waited for, not launched: the process can end once this work returns.
        refreshed.transcripts.forEach { PublisherTranscripts.fetch(it) }
        Result.success()
    } catch (error: SwiftCoreException) {
        Result.retry()
    }

    companion object {
        private const val NAME = "following-refresh"

        internal fun schedule(context: Context, following: Boolean) {
            // Unit tests run without WorkManager; on a phone it is always there.
            val manager = runCatching { WorkManager.getInstance(context) }.getOrNull() ?: return
            if (!following) {
                manager.cancelUniqueWork(NAME)
                return
            }
            val request = PeriodicWorkRequestBuilder<FollowingRefresh>(6, TimeUnit.HOURS)
                .setConstraints(Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).setRequiresBatteryNotLow(true).build())
                .setInitialDelay(6, TimeUnit.HOURS)
                .build()
            manager.enqueueUniquePeriodicWork(NAME, ExistingPeriodicWorkPolicy.KEEP, request)
        }
    }
}
