package com.spokenmargins.data.library

import android.content.Context
import com.spokenmargins.bridge.SwiftCore
import com.spokenmargins.contracts.AppSettings
import com.spokenmargins.contracts.LibraryRepository
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.launch
import kotlinx.serialization.json.JsonObject

/**
 * Builds the real Library, and once per launch finishes what the last run left half done. [onDeletedForever] hears
 * which items are gone for good, so whoever keeps files of its own for them (prepared narration) can remove them.
 */
fun libraryRepository(
    context: Context,
    settings: Flow<AppSettings>,
    onDeletedForever: suspend (List<String>) -> Unit = {},
): LibraryRepository {
    val app = context.applicationContext
    val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    val downloads = WorkManagerEpisodeDownloads(app, settings)
    scope.launch {
        runCatching {
            SwiftCore.open(app.filesDir, app.cacheDir)
            SwiftCore.call<JsonObject>("library.finishDeletes")
            downloads.resume()
        }.onFailure { android.util.Log.w("Library", "Launch clean-up failed", it) }
        followDownloadSettings(settings, downloads)
    }
    return SwiftLibraryRepository(downloads, scope, onDeletedForever)
}

/** Keeps downloads to the listener's storage budget and network choice, now and whenever either changes. */
internal suspend fun followDownloadSettings(settings: Flow<AppSettings>, downloads: EpisodeDownloads) {
    var wifiOnly: Boolean? = null
    settings.map { it.downloadOnWifiOnly to it.storageLimitGB }.distinctUntilChanged().collect { (wifi, gigabytes) ->
        try {
            downloads.limit(gigabytes * 1_000_000_000L)
            if (wifiOnly != null && wifiOnly != wifi) downloads.reschedule()
        } catch (cancel: CancellationException) {
            throw cancel
        } catch (failure: Exception) {
            android.util.Log.w("Library", "Couldn't apply the download settings", failure)
        }
        wifiOnly = wifi
    }
}
