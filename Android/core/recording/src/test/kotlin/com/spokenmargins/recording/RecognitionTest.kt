package com.spokenmargins.recording

import android.os.Looper
import android.os.ParcelFileDescriptor
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

/** How the audio is handed to Android's recognizer (#7284). */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class RecognitionTest {
    private val context = RuntimeEnvironment.getApplication()

    @Test fun theAudioPipeStaysOpenUntilTheRecognitionEnds() {
        var asked: SpeechRecognizer? = null
        val recognition = Recognition(context, "en-US", onHeard = {}, onEnd = {}, create = { context ->
            SpeechRecognizer.createOnDeviceSpeechRecognizer(context).also { asked = it }
        })
        recognition.start()
        shadowOf(Looper.getMainLooper()).idle()
        @Suppress("DEPRECATION")
        val source = shadowOf(asked!!).lastRecognizerIntent
            .getParcelableExtra<ParcelFileDescriptor>(RecognizerIntent.EXTRA_AUDIO_SOURCE)!!

        // Android sends the intent to the recognizer some time after startListening returns, and crashes the app if
        // the descriptor in it is closed by then.
        assertTrue(source.fileDescriptor.valid())

        recognition.cancel()
        shadowOf(Looper.getMainLooper()).idle()
        assertFalse(source.fileDescriptor.valid())
    }

    @Test fun aRecognizerThatCannotStartEndsWithAnError() {
        val ends = mutableListOf<Int?>()
        val recognition = Recognition(context, "en-US", onHeard = {}, onEnd = { ends += it },
            create = { throw UnsupportedOperationException("no recognizer") })
        recognition.start()
        shadowOf(Looper.getMainLooper()).idle()

        assertEquals(listOf<Int?>(SpeechRecognizer.ERROR_CLIENT), ends)
    }
}
