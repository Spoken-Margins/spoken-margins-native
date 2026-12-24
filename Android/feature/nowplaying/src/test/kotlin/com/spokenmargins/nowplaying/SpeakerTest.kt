package com.spokenmargins.nowplaying

import android.os.Looper
import android.speech.tts.TextToSpeech
import android.speech.tts.Voice
import androidx.test.core.app.ApplicationProvider
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.GlobalScope
import kotlinx.coroutines.async
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.shadows.ShadowTextToSpeech
import java.util.Locale

/** A scene's summary is the item's own words, so only a voice that stays on the phone may say it. */
@RunWith(RobolectricTestRunner::class)
class SpeakerTest {
    private fun voice(name: String, network: Boolean) =
        Voice(name, Locale.US, Voice.QUALITY_NORMAL, Voice.LATENCY_NORMAL, network, emptySet())

    private fun speak(): Pair<ShadowTextToSpeech, () -> Boolean?> {
        val speaker = PhoneSpeaker(ApplicationProvider.getApplicationContext())
        val shadow = shadowOf(ShadowTextToSpeech.getLastTextToSpeechInstance())
        shadow.onInitListener.onInit(TextToSpeech.SUCCESS)
        val spoken = GlobalScope.async(Dispatchers.Unconfined, CoroutineStart.UNDISPATCHED) { speaker.speak("What happens.") }
        shadowOf(Looper.getMainLooper()).idle()
        @OptIn(kotlinx.coroutines.ExperimentalCoroutinesApi::class)
        return shadow to { if (spoken.isCompleted) spoken.getCompleted() else null }
    }

    @Test fun anOnlineVoiceIsPassedOverForOneOnThePhone() {
        ShadowTextToSpeech.addVoice(voice("online", network = true))
        ShadowTextToSpeech.addVoice(voice("local", network = false))
        val (shadow, _) = speak()
        assertEquals("local", shadow.currentVoice?.name)
    }

    @Test fun withOnlyOnlineVoicesNothingIsSpoken() {
        ShadowTextToSpeech.addVoice(voice("online", network = true))
        val (shadow, result) = speak()
        assertEquals(false, result())
        assertNull(shadow.lastSpokenText)
    }
}
