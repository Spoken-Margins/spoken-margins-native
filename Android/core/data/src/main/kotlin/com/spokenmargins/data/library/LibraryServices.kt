package com.spokenmargins.data.library

import android.content.Context
import com.spokenmargins.bridge.SwiftCore
import com.spokenmargins.contracts.AppSettings
import com.spokenmargins.contracts.LibraryRepository
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.launch
import kotlinx.serialization.json.JsonObject

/** Builds the real Library, and once per launch finishes what the last run left half done. */
fun libraryRepository(context: Context, settings: Flow<AppSettings>): LibraryRepository {
    val app = context.applicationContext
    val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    val downloads = WorkManagerEpisodeDownloads(app, settings)
    scope.launch {
        runCatching {
            SwiftCore.open(app.filesDir, app.cacheDir)
            SwiftCore.call<JsonObject>("library.finishDeletes")
            downloads.resume()
        }.onFailure { android.util.Log.w("Library", "Launch clean-up failed", it) }
    }
    return SwiftLibraryRepository(app.filesDir, downloads, scope)
}
