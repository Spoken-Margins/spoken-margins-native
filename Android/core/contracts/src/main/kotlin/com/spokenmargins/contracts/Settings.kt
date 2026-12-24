package com.spokenmargins.contracts

import kotlinx.coroutines.flow.Flow

data class AppSettings(
    val displayName: String? = null,
    val defaultSpeed: Float = 1f,
    val skipBackSeconds: Int = 15,
    val skipForwardSeconds: Int = 30,
    val downloadOnWifiOnly: Boolean = true,
    val transcribeMargins: Boolean = true,
    /** Off by default, as on iPhone. */
    val headphoneDoublePressAddsMargin: Boolean = false,
    val firstRunDone: Boolean = false,
)

interface SettingsRepository {
    val settings: Flow<AppSettings>
    suspend fun update(change: (AppSettings) -> AppSettings)
}
