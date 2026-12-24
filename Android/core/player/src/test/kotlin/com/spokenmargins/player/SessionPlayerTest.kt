package com.spokenmargins.player

import android.os.Looper
import androidx.media3.common.Player
import com.spokenmargins.contracts.fakes.Samples
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.Shadows.shadowOf

/** What headphones, the lock screen and Android Auto send must reach the engine's own rules. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [36])
class SessionPlayerTest {
    private fun idle() = shadowOf(Looper.getMainLooper()).idle()

    @Test fun aHeadsetsButtonsDoWhatTheAppsButtonsDo() = rigTest {
        val session = SessionPlayer(Looper.getMainLooper(), engine, scope)
        engine.play(Samples.episode.id)
        pass(60_000)
        idle()
        assertTrue(session.playWhenReady)
        assertEquals(Samples.episode.id, session.currentMediaItem?.mediaId)
        assertEquals(Samples.episode.title, session.mediaMetadata.title)

        session.seekToNext()
        idle()
        assertEquals("next skips forward, as on iPhone", 90_000, transport.positionMs)
        session.seekToPrevious()
        idle()
        assertEquals(75_000, transport.positionMs)
        session.seekTo(5_000)
        idle()
        assertEquals(5_000, transport.positionMs)

        session.pause()
        idle()
        assertFalse(transport.playing)
        session.play()
        idle()
        assertTrue(transport.playing)
        session.setPlaybackSpeed(1.25f)
        idle()
        assertEquals(1.25f, transport.rate)
    }

    @Test fun anInterruptionStillReadsAsWantingToPlay() = rigTest {
        val session = SessionPlayer(Looper.getMainLooper(), engine, scope)
        engine.play(Samples.episode.id)
        engine.onFocusLost(transient = true)
        pass(0)
        idle()
        assertTrue(session.playWhenReady)
        assertEquals(Player.PLAYBACK_SUPPRESSION_REASON_TRANSIENT_AUDIO_FOCUS_LOSS, session.playbackSuppressionReason)
    }
}
