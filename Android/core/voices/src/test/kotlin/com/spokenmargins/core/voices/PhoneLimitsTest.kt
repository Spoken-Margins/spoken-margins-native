package com.spokenmargins.core.voices

import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkInfo
import android.os.Looper
import android.speech.tts.TextToSpeech
import android.speech.tts.Voice
import androidx.work.NetworkType
import androidx.work.WorkInfo
import androidx.work.WorkManager
import androidx.work.testing.WorkManagerTestInitHelper
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.shadows.ShadowNetworkInfo
import org.robolectric.shadows.ShadowTextToSpeech
import java.util.Locale

/** What the phone allows: which of its voices may be given text, and which network a download may use. */
@RunWith(RobolectricTestRunner::class)
class PhoneLimitsTest {
    private val context = RuntimeEnvironment.getApplication() as Context

    private fun voice(name: String, language: Locale, network: Boolean) =
        Voice(name, language, Voice.QUALITY_NORMAL, Voice.LATENCY_NORMAL, network, emptySet())

    /** Asks the phone's voice to say something, and returns how that ended. */
    private fun say(wanted: String?): Pair<ShadowTextToSpeech, Throwable?> = runBlocking {
        val speech = AndroidSystemSpeech(context)
        val saying = async(Dispatchers.Unconfined, CoroutineStart.UNDISPATCHED) { runCatching { speech.speak("Private words.", wanted) } }
        val phone = shadowOf(ShadowTextToSpeech.getLastTextToSpeechInstance())
        phone.onInitListener.onInit(TextToSpeech.SUCCESS)
        repeat(20) { shadowOf(Looper.getMainLooper()).idle() }
        val error = if (saying.isCompleted) saying.await().exceptionOrNull() else null.also { saying.cancelAndJoin() }
        phone to error
    }

    @Test fun textGoesOnlyToAVoiceThatIsOnThePhone() {
        ShadowTextToSpeech.addVoice(voice("cloud", Locale.US, network = true))
        ShadowTextToSpeech.addVoice(voice("local", Locale.UK, network = false))
        for (wanted in listOf(null, "cloud", "gone")) {
            val (phone, _) = say(wanted)
            assertEquals("asked for $wanted", "local", phone.currentVoice?.name)
        }
    }

    @Test fun withOnlyNetworkVoicesNothingIsSpoken() {
        ShadowTextToSpeech.addVoice(voice("cloud", Locale.US, network = true))
        val (phone, error) = say(null)
        assertNull(phone.lastSynthesizeToFileText)
        assertTrue("$error", error?.message.orEmpty().contains("internet"))
    }

    private fun connectTo(metered: Boolean) {
        val connectivity = context.getSystemService(ConnectivityManager::class.java)
        val type = if (metered) ConnectivityManager.TYPE_MOBILE else ConnectivityManager.TYPE_WIFI
        @Suppress("DEPRECATION")
        shadowOf(connectivity).setActiveNetworkInfo(
            ShadowNetworkInfo.newInstance(NetworkInfo.DetailedState.CONNECTED, type, 0, true, NetworkInfo.State.CONNECTED),
        )
        assertEquals(metered, connectivity.isActiveNetworkMetered)
    }

    /** Asks for a download on this kind of connection, and returns the network it is then queued for. */
    private fun askOn(metered: Boolean): NetworkType = runBlocking {
        connectTo(metered)
        val running = launch(Dispatchers.Default) { WorkDownloads(context).run("some-voice") }
        val work = WorkManager.getInstance(context)
        val wanted = if (metered) NetworkType.CONNECTED else NetworkType.UNMETERED
        var queued: List<WorkInfo> = emptyList()
        var tries = 0
        while (queued.singleOrNull { !it.state.isFinished }?.constraints?.requiredNetworkType != wanted && tries++ < 300) {
            Thread.sleep(10)
            shadowOf(Looper.getMainLooper()).idle()
            queued = work.getWorkInfosForUniqueWork("voice-some-voice").get()
        }
        running.cancelAndJoin()
        queued.single { !it.state.isFinished }.constraints.requiredNetworkType
    }

    @Test fun aDownloadStartedOnWifiNeverMovesToMobileData() {
        WorkManagerTestInitHelper.initializeTestWorkManager(context)
        assertEquals(NetworkType.UNMETERED, askOn(metered = false))
    }

    @Test fun aDownloadWaitingForWifiRunsOnMobileDataOnceAskedForThere() {
        WorkManagerTestInitHelper.initializeTestWorkManager(context)
        assertEquals(NetworkType.UNMETERED, askOn(metered = false))
        assertEquals(NetworkType.CONNECTED, askOn(metered = true))
    }
}
