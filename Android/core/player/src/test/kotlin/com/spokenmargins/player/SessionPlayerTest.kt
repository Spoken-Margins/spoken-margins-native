package com.spokenmargins.player

import android.os.Looper
import androidx.media3.common.MediaItem
import androidx.media3.common.Player
import com.spokenmargins.contracts.fakes.Samples
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf

/** What headphones, the lock screen and Android Auto send must reach the engine's own rules. */
@RunWith(RobolectricTestRunner::class)
class SessionPlayerTest {
    private fun idle() = shadowOf(Looper.getMainLooper()).idle()

    @Test fun aHeadsetsButtonsDoWhatTheAppsButtonsDo() = rigTest {
        val session = SessionPlayer(Looper.getMainLooper(), engine, scope, library.items)
        engine.play(Samples.episode.id)
        pass(60_000)
        idle()
        assertTrue(session.playWhenReady)
        assertEquals(Samples.episode.id, session.currentMediaItem?.mediaId)
        assertEquals(Samples.episode.title, session.mediaMetadata.title)

        session.seekToNext()
        idle()
        assertEquals("next skips forward, as on iPhone", 75_000, transport.positionMs)
        session.seekToPrevious()
        idle()
        assertEquals(60_000, transport.positionMs)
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

    @Test fun aCarSeesTheQueueAndCanJumpIntoIt() = rigTest {
        val session = SessionPlayer(Looper.getMainLooper(), engine, scope, library.items)
        engine.play(Samples.episode.id)
        engine.setQueue(listOf(Samples.paper.id, Samples.article.id))
        pass(0)
        idle()
        assertEquals(3, session.mediaItemCount)
        assertEquals(Samples.paper.title, session.getMediaItemAt(1).mediaMetadata.title)
        session.seekTo(2, 0)
        idle()
        pass(0)
        assertEquals(Samples.article.id, state.itemId)
        assertEquals(listOf(Samples.paper.id), state.queue)
    }

    @Test fun anInterruptionStillReadsAsWantingToPlay() = rigTest {
        val session = SessionPlayer(Looper.getMainLooper(), engine, scope, library.items)
        engine.play(Samples.episode.id)
        engine.onFocusLost(transient = true)
        pass(0)
        idle()
        assertTrue(session.playWhenReady)
        assertEquals(Player.PLAYBACK_SUPPRESSION_REASON_TRANSIENT_AUDIO_FOCUS_LOSS, session.playbackSuppressionReason)
    }

    @Test fun aPlayRightAfterChoosingStartsTheChosenItem() = rigTest {
        val session = SessionPlayer(Looper.getMainLooper(), engine, scope, library.items)
        engine.play(Samples.episode.id)
        engine.pause()
        library.textDelay = 1_000
        session.setMediaItem(MediaItem.Builder().setMediaId(Samples.article.id).build())
        session.play()
        idle()
        assertFalse("the old item must not start meanwhile", transport.playing)
        pass(1_500)
        assertEquals(Samples.article.id, state.itemId)
        assertTrue(transport.playing)
    }
}
