package com.spokenmargins.recording

import android.content.Context
import com.spokenmargins.contracts.MarginDraft
import com.spokenmargins.contracts.MarginPlace
import com.spokenmargins.contracts.fakes.FakeMargins
import com.spokenmargins.contracts.fakes.FakePlayer
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assume.assumeTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import java.io.File

/** A recording the listener cancelled is gone for good: the next launch must not save it as a Margin (audit 2027-01-02). */
@RunWith(RobolectricTestRunner::class)
class CancelledRecordingTest {
    @get:Rule val folder = TemporaryFolder()
    private val frames = M4a.framesFromAdts(File(javaClass.getResource("/tone.aac")!!.toURI()))

    @Before fun hasHostBuild() = assumeTrue("run scripts/build-core.sh host", File(System.getProperty("smcore.path")!!).exists())

    @Test fun aRecordingCancelledWhileRecordingIsNotSavedAtTheNextLaunch() = runBlocking {
        val context: Context = RuntimeEnvironment.getApplication()
        var onFrame: (ByteArray) -> Unit = {}
        val recorder = AndroidMarginRecorder(
            context, RecordingStore(folder.root), { FakeMargins() }, { FakePlayer() },
            microphone = { _, frame ->
                onFrame = frame
                object : AudioInput {
                    override var running = true
                    override fun stop() { running = false }
                }
            },
            phrases = { _, _, _ -> null },
            interruptions = { {} },
            cues = {},
            clock = { 0L },
            pollMs = 60_000,
            main = Dispatchers.Unconfined,
            onScreen = { true },
        )
        recorder.start(MarginDraft("item-episode", MarginPlace(mediaTimeMs = 882_000)))
        frames.forEach(onFrame)
        recorder.discard()
        // The next launch reads the same folder.
        assertEquals(emptyList<Any>(), RecordingStore(folder.root).unsaved())
    }
}
