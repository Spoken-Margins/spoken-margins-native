package com.spokenmargins.contracts

import kotlinx.coroutines.flow.Flow
import kotlinx.serialization.Serializable

/** What a headphone double-press does, as on iPhone. */
enum class DoublePress { SkipForward, AddMargin, MarkPlace }

data class AppSettings(
    val displayName: String? = null,
    val defaultSpeed: Float = 1f,
    val skipBackSeconds: Int = 15,
    val skipForwardSeconds: Int = 15,
    val downloadOnWifiOnly: Boolean = true,
    val transcribeMargins: Boolean = true,
    /** Off by default, as on iPhone. */
    val headphoneDoublePressAddsMargin: Boolean = false,
    val firstRunDone: Boolean = false,
    /** Read with [headphoneDoublePressAddsMargin] through [doublePress]. */
    val headphoneDoublePressMarksPlace: Boolean = false,
    /** A hands-free Margin ends when the listener says "stop margin". Silence never ends one. */
    val endMarginByPhrase: Boolean = true,
    /** "whereCited", "chime" or "atEnd": where an article's footnotes are heard. */
    val footnoteMode: String = "whereCited",
    /** "sentence", "paragraph" or "section": what one skip in text moves by. */
    val skipUnit: String = "sentence",
    /** Lets other audio keep playing while listening. */
    val mixWithOtherAudio: Boolean = false,
    val storageLimitGB: Int = 5,
    /** Tells friends when a link was opened, and shows the listener the same. */
    val showOpenedReceipts: Boolean = true,
    /** The Terms of Use version agreed to, and when. Needed before James or Lily speak. */
    val termsAcceptedVersion: String? = null,
    val termsAcceptedAtMs: Long? = null,
    /** The guided start: "pick", "listen", "margin", "done", or null when there is no guide. */
    val guideStep: String? = null,
) {
    val doublePress: DoublePress
        get() = when {
            headphoneDoublePressAddsMargin -> DoublePress.AddMargin
            headphoneDoublePressMarksPlace -> DoublePress.MarkPlace
            else -> DoublePress.SkipForward
        }

    fun with(press: DoublePress) = copy(
        headphoneDoublePressAddsMargin = press == DoublePress.AddMargin,
        headphoneDoublePressMarksPlace = press == DoublePress.MarkPlace,
    )
}

@Serializable
data class SettingChoice(val id: String, val title: String)

@Serializable
data class HelpTopic(val question: String, val answer: String)

/** The choices and words SessionKit decides, so both phones offer the same ones. */
@Serializable
data class SettingsRules(
    val termsVersion: String,
    val termsDate: String,
    val skipSeconds: List<Int>,
    val storageBudgetsGB: List<Int>,
    val footnoteModes: List<SettingChoice>,
    val footnoteCaption: String,
    /** A download larger than this asks first on a metered network. */
    val askBeforeMeteredDownloadBytes: Long,
    val friendHelp: List<HelpTopic>,
)

/** Where the guided start is, and the line that says so. */
@Serializable
data class GuideState(val step: String? = null, val eyebrow: String? = null, val spoken: String? = null)

/** Bytes on this phone. [protectedBytes] can't be made again; [reproducibleBytes] can. */
data class StorageReport(val protectedBytes: Long = 0, val reproducibleBytes: Long = 0, val categories: List<StorageCategory> = emptyList()) {
    val usedBytes get() = protectedBytes + reproducibleBytes
}

data class StorageCategory(val title: String, val bytes: Long)

interface SettingsRepository {
    val settings: Flow<AppSettings>
    suspend fun update(change: (AppSettings) -> AppSettings)

    suspend fun rules(): SettingsRules = SettingsRules(
        "1.0", "July 23, 2026", listOf(10, 15, 30, 45, 60), listOf(1, 2, 5, 10, 20),
        listOf(SettingChoice("whereCited", "Read where cited"), SettingChoice("chime", "Chime where cited"), SettingChoice("atEnd", "Read at the end")),
        "", 50_000_000, emptyList(),
    )

    /**
     * Moves the guided start on: "started", "soundStarted", "promptShown", "finish", or "read" to only look. An event
     * that doesn't apply at the current step changes nothing.
     */
    suspend fun advanceGuide(event: String): GuideState = GuideState()

    suspend fun storage(): StorageReport = StorageReport()

    /** Removes what Android could delete anyway. Never recordings, originals or the Library. */
    suspend fun clearCache() {}

    /** Writes the redacted diagnostics file and returns its path. */
    suspend fun diagnostics(extra: Map<String, String> = emptyMap(), playbackStatus: String = "idle"): String =
        error("diagnostics are not available")
}
