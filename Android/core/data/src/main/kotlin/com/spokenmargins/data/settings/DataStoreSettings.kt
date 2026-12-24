package com.spokenmargins.data.settings

import android.content.Context
import android.os.Build
import androidx.datastore.core.DataStore
import androidx.datastore.core.handlers.ReplaceFileCorruptionHandler
import androidx.datastore.preferences.core.PreferenceDataStoreFactory
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.core.booleanPreferencesKey
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.emptyPreferences
import androidx.datastore.preferences.core.floatPreferencesKey
import androidx.datastore.preferences.core.intPreferencesKey
import androidx.datastore.preferences.core.longPreferencesKey
import androidx.datastore.preferences.core.stringPreferencesKey
import com.spokenmargins.bridge.SwiftCore
import com.spokenmargins.contracts.AppSettings
import com.spokenmargins.contracts.GuideState
import com.spokenmargins.contracts.SettingsRepository
import com.spokenmargins.contracts.SettingsRules
import com.spokenmargins.contracts.StorageReport
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.catch
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonObject
import java.io.File
import java.io.IOException

/** Settings in a DataStore file, and the few things about this phone that Settings shows. */
class DataStoreSettings(
    private val store: DataStore<Preferences>,
    private val files: File,
    private val cache: File,
    private val build: String,
) : SettingsRepository {
    override val settings: Flow<AppSettings> = store.data
        // A file that can't be read shows the defaults rather than crashing the app.
        .catch { if (it is IOException) emit(emptyPreferences()) else throw it }
        .map(::read)
        .distinctUntilChanged()

    override suspend fun update(change: (AppSettings) -> AppSettings) {
        store.edit { write(it, change(read(it))) }
    }

    override suspend fun rules(): SettingsRules = SwiftCore.call("settings.rules")

    @Serializable
    private data class GuideInput(val step: String?, val event: String)

    override suspend fun advanceGuide(event: String): GuideState {
        val before = settings.first().guideStep
        val after = SwiftCore.call<GuideInput, GuideState>("settings.guide", GuideInput(before, event))
        if (after.step != before) update { it.copy(guideStep = after.step) }
        return after
    }

    override suspend fun storage(): StorageReport = withContext(Dispatchers.IO) { measureStorage(files, cache) }

    override suspend fun clearCache() = withContext(Dispatchers.IO) { clearReproducibleCache(cache) }

    @Serializable
    private data class DiagnosticsInput(val live: Map<String, String>, val build: String, val playbackStatus: String)

    @Serializable
    private data class DiagnosticsOutput(val path: String)

    override suspend fun diagnostics(extra: Map<String, String>, playbackStatus: String): String {
        val now = settings.first()
        val storage = storage()
        // Counts and switches only. The listener's name and anything they typed stay out.
        val live = extra + mapOf(
            "android.release" to Build.VERSION.RELEASE.orEmpty(),
            "android.sdk" to Build.VERSION.SDK_INT.toString(),
            "android.device" to "${Build.MANUFACTURER} ${Build.MODEL}",
            "android.abi" to Build.SUPPORTED_ABIS?.firstOrNull().orEmpty(),
            "storage.protectedBytes" to storage.protectedBytes.toString(),
            "storage.reproducibleBytes" to storage.reproducibleBytes.toString(),
            "settings.speed" to now.defaultSpeed.toString(),
            "settings.skip" to "${now.skipBackSeconds}/${now.skipForwardSeconds}",
            "settings.doublePress" to now.doublePress.name,
            "settings.wifiOnly" to now.downloadOnWifiOnly.toString(),
            "settings.transcribeMargins" to now.transcribeMargins.toString(),
            "settings.endByPhrase" to now.endMarginByPhrase.toString(),
        )
        return SwiftCore.call<DiagnosticsInput, DiagnosticsOutput>(
            "settings.diagnostics", DiagnosticsInput(live, build, playbackStatus)).path
    }

    private object Keys {
        val displayName = stringPreferencesKey("displayName")
        val defaultSpeed = floatPreferencesKey("defaultSpeed")
        val skipBack = intPreferencesKey("mediaSkipBackSeconds")
        val skipForward = intPreferencesKey("mediaSkipForwardSeconds")
        val wifiOnly = booleanPreferencesKey("downloadOnWifiOnly")
        val transcribe = booleanPreferencesKey("transcribeMargins")
        val pressAdds = booleanPreferencesKey("headphoneDoublePressAddsMargin")
        val pressMarks = booleanPreferencesKey("headphoneDoublePressMarksPlace")
        val firstRunDone = booleanPreferencesKey("firstRun.pickSeen")
        val endByPhrase = booleanPreferencesKey("endMarginByPhrase")
        val footnotes = stringPreferencesKey("footnoteMode")
        val skipUnit = stringPreferencesKey("skipUnit")
        val mixAudio = booleanPreferencesKey("mixWithOtherAudio")
        val storageLimit = intPreferencesKey("offlineStorageLimitGB")
        val openedReceipts = booleanPreferencesKey("showOpenedReceipts")
        val termsVersion = stringPreferencesKey("spokenMarginsTermsAcceptedVersion")
        val termsAt = longPreferencesKey("spokenMarginsTermsAcceptedAt")
        val guideStep = stringPreferencesKey("firstRun.guideStep")
    }

    private fun read(stored: Preferences): AppSettings {
        val d = AppSettings()
        return AppSettings(
            displayName = stored[Keys.displayName],
            defaultSpeed = stored[Keys.defaultSpeed] ?: d.defaultSpeed,
            skipBackSeconds = stored[Keys.skipBack] ?: d.skipBackSeconds,
            skipForwardSeconds = stored[Keys.skipForward] ?: d.skipForwardSeconds,
            downloadOnWifiOnly = stored[Keys.wifiOnly] ?: d.downloadOnWifiOnly,
            transcribeMargins = stored[Keys.transcribe] ?: d.transcribeMargins,
            headphoneDoublePressAddsMargin = stored[Keys.pressAdds] ?: d.headphoneDoublePressAddsMargin,
            firstRunDone = stored[Keys.firstRunDone] ?: d.firstRunDone,
            headphoneDoublePressMarksPlace = stored[Keys.pressMarks] ?: d.headphoneDoublePressMarksPlace,
            endMarginByPhrase = stored[Keys.endByPhrase] ?: d.endMarginByPhrase,
            footnoteMode = stored[Keys.footnotes] ?: d.footnoteMode,
            skipUnit = stored[Keys.skipUnit] ?: d.skipUnit,
            mixWithOtherAudio = stored[Keys.mixAudio] ?: d.mixWithOtherAudio,
            storageLimitGB = stored[Keys.storageLimit] ?: d.storageLimitGB,
            showOpenedReceipts = stored[Keys.openedReceipts] ?: d.showOpenedReceipts,
            termsAcceptedVersion = stored[Keys.termsVersion],
            termsAcceptedAtMs = stored[Keys.termsAt],
            guideStep = stored[Keys.guideStep],
        )
    }

    private fun write(into: androidx.datastore.preferences.core.MutablePreferences, value: AppSettings) {
        fun <T> set(key: Preferences.Key<T>, v: T?) = if (v == null) into.remove(key).let {} else into[key] = v
        set(Keys.displayName, value.displayName?.trim()?.ifEmpty { null })
        set(Keys.defaultSpeed, value.defaultSpeed)
        set(Keys.skipBack, value.skipBackSeconds)
        set(Keys.skipForward, value.skipForwardSeconds)
        set(Keys.wifiOnly, value.downloadOnWifiOnly)
        set(Keys.transcribe, value.transcribeMargins)
        set(Keys.pressAdds, value.headphoneDoublePressAddsMargin)
        set(Keys.pressMarks, value.headphoneDoublePressMarksPlace)
        set(Keys.firstRunDone, value.firstRunDone)
        set(Keys.endByPhrase, value.endMarginByPhrase)
        set(Keys.footnotes, value.footnoteMode)
        set(Keys.skipUnit, value.skipUnit)
        set(Keys.mixAudio, value.mixWithOtherAudio)
        set(Keys.storageLimit, value.storageLimitGB)
        set(Keys.openedReceipts, value.showOpenedReceipts)
        set(Keys.termsVersion, value.termsAcceptedVersion)
        set(Keys.termsAt, value.termsAcceptedAtMs)
        set(Keys.guideStep, value.guideStep)
    }

    companion object {
        @Volatile private var shared: DataStore<Preferences>? = null

        /** DataStore allows one owner of a file per process, so every caller shares this one. */
        fun create(context: Context): DataStoreSettings {
            val app = context.applicationContext
            val store = shared ?: synchronized(this) {
                shared ?: PreferenceDataStoreFactory.create(
                    corruptionHandler = ReplaceFileCorruptionHandler { emptyPreferences() },
                    produceFile = { File(app.filesDir, "datastore/settings.preferences_pb") },
                ).also { shared = it }
            }
            val info = app.packageManager.getPackageInfo(app.packageName, 0)
            @Suppress("DEPRECATION")
            val build = "${info.versionName} (${info.versionCode})"
            return DataStoreSettings(store, app.filesDir, app.cacheDir, build)
        }
    }
}
