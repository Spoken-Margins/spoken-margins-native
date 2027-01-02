package com.spokenmargins.player

import org.junit.Assert.assertNull
import com.spokenmargins.contracts.NarrationEngine
import com.spokenmargins.contracts.NarrationChunk
import android.os.Looper
import com.spokenmargins.contracts.*
import com.spokenmargins.contracts.fakes.FakeNarration
import kotlinx.coroutines.flow.flowOf
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.cancel
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import java.io.File

/** The real ExoPlayer and real files, with sample narration. */
@RunWith(RobolectricTestRunner::class)
class ExoTransportTest {
    private val text = "The sea was the first clock. Harbours kept their hours by it."

    private fun await(condition: () -> Boolean) {
        val until = System.currentTimeMillis() + 10_000
        while (!condition() && System.currentTimeMillis() < until) {
            shadowOf(Looper.getMainLooper()).idle()
            Thread.sleep(10)
        }
        assertTrue(condition())
    }

    @Test fun replacingOrUnloadingASourceNeverCountsAsHearingItToTheEnd() {
        val scope = CoroutineScope(Dispatchers.Main + Job())
        val cache = File.createTempFile("narration", "").apply { delete() }
        val transport = ExoTransport(RuntimeEnvironment.getApplication(), scope, FakeNarration(), cache)
        var ended = 0
        transport.listener = object : SourceTransport.Listener {
            override fun onEnded() { ended++ }
            override fun onError(message: String) = Unit
            override fun onChanged() = Unit
        }
        try {
            transport.load(Source.Narrated("a", text, 0), 0)
            await { transport.spoken == (0 until text.length) }
            transport.load(Source.Recording("b", "https://example.invalid/a.mp3", 9_000), 1_000)
            shadowOf(Looper.getMainLooper()).idle()
            transport.stop()
            shadowOf(Looper.getMainLooper()).idle()
            assertEquals(0, ended)
        } finally {
            transport.release()
            scope.cancel()
        }
    }

    @Test fun theReasonForAStandInVoiceIsKnownWhileItsAudioIsUp() {
        val scope = CoroutineScope(Dispatchers.Main + Job())
        val cache = File.createTempFile("narration", "").apply { delete() }
        val narration = object : NarrationEngine by FakeNarration() {
            override fun narrate(text: String, charStart: Int, voiceId: String?, itemId: String?) =
                flowOf(NarrationChunk(charStart, text.length, 24_000, ShortArray(24_000), standIn = "Kitten is reading."))
        }
        val transport = ExoTransport(RuntimeEnvironment.getApplication(), scope, narration, cache)
        try {
            assertNull(transport.voiceNow)
            transport.load(Source.Narrated("a", text, 0), 0)
            await { transport.voiceNow == VoiceNow("Kitten is reading.", "kitten") }
            transport.load(Source.Recording("b", "https://example.invalid/a.mp3", 9_000), 0)
            assertNull(transport.voiceNow)
        } finally {
            transport.release()
            scope.cancel()
        }
    }

    /** Listen Back's episode is a mono 16-bit WAV on disk. */
    @Test fun aWavFileLoadsAsARecordingWithItsLength() {
        val scope = CoroutineScope(Dispatchers.Main + Job())
        val file = File.createTempFile("episode", ".wav").apply { deleteOnExit() }
        writeWav(file, 24_000, ShortArray(48_000))
        val transport = ExoTransport(RuntimeEnvironment.getApplication(), scope, FakeNarration())
        try {
            transport.load(Source.Recording("listen-back", file.path, 0), 500)
            await { transport.durationMs == 2_000L }
            assertEquals(500, transport.positionMs)
        } finally {
            transport.release()
            scope.cancel()
        }
    }

    @Test fun narrationBecomesAFileOnTheListenersClockAndStopClearsIt() {
        val scope = CoroutineScope(Dispatchers.Main + Job())
        val cache = File.createTempFile("narration", "").apply { delete() }
        val transport = ExoTransport(RuntimeEnvironment.getApplication(), scope, FakeNarration(), cache)
        try {
            transport.load(Source.Narrated("a", text, charStart = 4), 0)
            val start = 4 * NarrationTimeline.MS_PER_CHAR
            // FakeNarration renders one second for the rest of the text.
            await { transport.durationMs == start + 1_000 }
            assertEquals(4 until text.length, transport.spoken)
            assertEquals(start, transport.positionMs)
            assertEquals(1, cache.walk().count { it.extension == "wav" })
            transport.stop()
            assertNull(transport.spoken)
            await { cache.walk().none { it.extension == "wav" } }
        } finally {
            transport.release()
            scope.cancel()
        }
    }

    @Test fun theVoicesCacheIsLeftAlone() {
        val app = RuntimeEnvironment.getApplication()
        val theirs = File(app.cacheDir, "narration/kept.pcm").apply { parentFile!!.mkdirs(); writeText("audio") }
        val scope = CoroutineScope(Dispatchers.Main + Job())
        val transport = ExoTransport(app, scope, FakeNarration())
        try {
            transport.load(Source.Narrated("a", text, 0), 0)
            await { transport.spoken == (0 until text.length) }
            transport.stop()
            shadowOf(Looper.getMainLooper()).idle()
            Thread.sleep(200)
            assertTrue(theirs.exists())
        } finally {
            transport.release()
            scope.cancel()
        }
    }

    /** A voice that stands a tone in for note 3, as "Chime where cited" does. */
    private class Chiming : NarrationEngine by FakeNarration() {
        override fun narrate(text: String, charStart: Int, voiceId: String?, itemId: String?) = flowOf(
            NarrationChunk(0, 10, 24_000, ShortArray(2_400), Footnote("3", cue = true)),
            NarrationChunk(10, text.length, 24_000, ShortArray(24_000)),
        )
    }

    @Test fun theToneForAFootnoteIsTold() {
        val scope = CoroutineScope(Dispatchers.Main + Job())
        val transport = ExoTransport(RuntimeEnvironment.getApplication(), scope, Chiming())
        val cues = mutableListOf<String>()
        transport.listener = object : SourceTransport.Listener {
            override fun onEnded() = Unit
            override fun onError(message: String) = Unit
            override fun onChanged() = Unit
            override fun onCue(label: String) { cues += label }
        }
        try {
            transport.load(Source.Narrated("a", text, 0), 0)
            await { cues == listOf("3") }
        } finally {
            transport.release()
            scope.cancel()
        }
    }
}
