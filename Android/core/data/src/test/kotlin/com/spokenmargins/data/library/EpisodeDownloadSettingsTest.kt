package com.spokenmargins.data.library

import org.robolectric.RuntimeEnvironment
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequest
import com.spokenmargins.bridge.SwiftCore
import com.spokenmargins.contracts.AppSettings
import kotlinx.coroutines.flow.flowOf
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import java.io.File

@RunWith(RobolectricTestRunner::class)
class EpisodeDownloadSettingsTest {
    @get:Rule val folder = TemporaryFolder()

    @Test fun theBudgetAndTheWifiChoiceFollowTheSettings() = runBlocking {
        val heard = mutableListOf<String>()
        val downloads = object : EpisodeDownloads {
            override suspend fun start(itemId: String, userInitiated: Boolean) {}
            override suspend fun remove(itemId: String) {}
            override fun cancel(itemId: String) {}
            override suspend fun resume() {}
            override suspend fun reschedule() { heard += "reschedule" }
            override suspend fun limit(bytes: Long) { heard += "limit $bytes" }
        }
        val start = AppSettings(storageLimitGB = 20, downloadOnWifiOnly = false)
        followDownloadSettings(flowOf(start, start.copy(downloadOnWifiOnly = true), start.copy(storageLimitGB = 1, downloadOnWifiOnly = true)), downloads)
        assertEquals(listOf("limit 20000000000", "limit 20000000000", "reschedule", "limit 1000000000"), heard)
    }

    @Test fun turningWifiOnlyOnReplacesAQueuedRequest() = runBlocking {
        assumeTrue("run scripts/build-core.sh host", File(System.getProperty("smcore.path")!!).exists())
        SwiftCore.open(folder.newFolder("files"), folder.newFolder("cache"))
        val id = SwiftCore.call<JsonObject, JsonObject>("import.link", obj("url" to "https://example.com/tides.mp3"))
            .getValue("itemId").jsonPrimitive.content
        var settings = AppSettings(downloadOnWifiOnly = false)
        val submitted = mutableListOf<Pair<ExistingWorkPolicy, OneTimeWorkRequest>>()
        val downloads = WorkManagerEpisodeDownloads(
            RuntimeEnvironment.getApplication(),
            kotlinx.coroutines.flow.flow { emit(settings) },
            connection = { Transport.cellular },
        ) { _, policy, request -> submitted += policy to request }
        downloads.start(id, userInitiated = false)
        assertEquals(NetworkType.CONNECTED, submitted.single().second.workSpec.constraints.requiredNetworkType)

        settings = settings.copy(downloadOnWifiOnly = true)
        downloads.reschedule()
        val (policy, request) = submitted.last()
        assertEquals(ExistingWorkPolicy.REPLACE, policy)
        assertEquals(NetworkType.UNMETERED, request.workSpec.constraints.requiredNetworkType)
        assertFalse(request.workSpec.input.getBoolean("userInitiated", true))
        assertTrue(request.workSpec.input.getBoolean("wifiOnly", false))
    }

    @Test fun progressIsSaidOnceASecondAndOnlyWhenThePercentageMoves() {
        var time = 0L
        val throttle = ProgressThrottle { time }
        time = 0
        assertTrue(throttle.worthSaying(10, 1_000))
        time = 500
        assertFalse(throttle.worthSaying(200, 1_000))
        time = 1_500
        assertTrue(throttle.worthSaying(300, 1_000))
        time = 3_000
        assertFalse(throttle.worthSaying(305, 1_000))
        assertTrue(throttle.worthSaying(310, 1_000))
        time = 5_000
        assertTrue(throttle.worthSaying(311, null))
    }
}
