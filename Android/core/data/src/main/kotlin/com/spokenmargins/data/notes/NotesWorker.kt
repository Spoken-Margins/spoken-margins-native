package com.spokenmargins.data.notes

import android.content.Context
import androidx.work.CoroutineWorker
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import com.spokenmargins.bridge.SwiftCore
import java.util.concurrent.TimeUnit

/** Writes notes while the app isn't open. Android decides when; the app never depends on it. */
class NotesWorker(context: Context, parameters: WorkerParameters) : CoroutineWorker(context, parameters) {
    override suspend fun doWork(): Result {
        SwiftCore.open(applicationContext.filesDir, applicationContext.cacheDir)
        AndroidNotes(applicationContext).automaticPass()
        return Result.success()
    }

    companion object {
        fun schedule(context: Context) {
            // Tests and previews have no WorkManager; the minute pass still writes.
            runCatching {
                WorkManager.getInstance(context).enqueueUniquePeriodicWork(
                    "notes", ExistingPeriodicWorkPolicy.KEEP, PeriodicWorkRequestBuilder<NotesWorker>(30, TimeUnit.MINUTES).build())
            }
        }
    }
}
