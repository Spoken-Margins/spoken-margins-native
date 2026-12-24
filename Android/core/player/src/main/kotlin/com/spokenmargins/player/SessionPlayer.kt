package com.spokenmargins.player

import android.net.Uri
import android.os.Looper
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.PlaybackParameters
import androidx.media3.common.Player
import androidx.media3.common.SimpleBasePlayer
import com.google.common.util.concurrent.Futures
import com.google.common.util.concurrent.ListenableFuture
import com.spokenmargins.contracts.LibraryItem
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.flow.catch
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.launch

/**
 * The engine as the system sees it: the notification, lock screen, headphones, Bluetooth, watches and Android Auto.
 * It holds no state of its own, so a button there does exactly what the same button does in the app.
 */
class SessionPlayer(
    looper: Looper,
    private val engine: PlaybackEngine,
    private val scope: CoroutineScope,
    /** The Library, for the titles of what is lined up next. */
    items: Flow<List<LibraryItem>>,
) : SimpleBasePlayer(looper) {
    private var library = emptyMap<String, LibraryItem>()

    init {
        scope.launch { engine.state.collect { invalidateState() } }
        scope.launch {
            items.catch { }.collect { all ->
                library = all.associateBy { it.id }
                invalidateState()
            }
        }
    }

    override fun getState(): State {
        val now = engine.state.value
        val builder = State.Builder()
            .setAvailableCommands(COMMANDS)
            .setSeekBackIncrementMs(engine.current.skipBackSeconds * 1_000L)
            .setSeekForwardIncrementMs(engine.current.skipForwardSeconds * 1_000L)
            .setPlaybackParameters(PlaybackParameters(now.speed))
        val id = now.itemId ?: return builder.build()
        val interrupted = engine.mode is Mode.Interrupted
        val metadata = MediaMetadata.Builder().setTitle(now.title).setArtist(now.subtitle)
            .setArtworkUri(now.artworkURL?.let(Uri::parse)).build()
        return builder
            // An interruption keeps "playing" wanted, which keeps the service in the foreground until the audio returns.
            .setPlayWhenReady(now.playing || interrupted, PLAY_WHEN_READY_CHANGE_REASON_USER_REQUEST)
            .setPlaybackSuppressionReason(
                if (interrupted) Player.PLAYBACK_SUPPRESSION_REASON_TRANSIENT_AUDIO_FOCUS_LOSS else Player.PLAYBACK_SUPPRESSION_REASON_NONE)
            .setPlaybackState(if (now.buffering) Player.STATE_BUFFERING else Player.STATE_READY)
            // What is playing, then the queue, so a car can show what comes next and jump to it.
            .setPlaylist(listOf(MediaItemData.Builder(id)
                .setMediaItem(MediaItem.Builder().setMediaId(id).setMediaMetadata(metadata).build())
                .setDurationUs(if (now.durationMs > 0) now.durationMs * 1_000 else C.TIME_UNSET)
                .setIsSeekable(true)
                .build()) + upNext(now.queue, id))
            .setCurrentMediaItemIndex(0)
            .setContentPositionMs(now.positionMs)
            .build()
    }

    private fun upNext(queue: List<String>, current: String) = queue.filter { it != current }.mapNotNull(library::get).map { item ->
        MediaItemData.Builder(item.id)
            .setMediaItem(MediaItem.Builder().setMediaId(item.id).setMediaMetadata(
                MediaMetadata.Builder().setTitle(item.title).setArtist(item.sourceTitle ?: item.author)
                    .setArtworkUri(item.artworkURL?.let(Uri::parse)).build()).build())
            .build()
    }

    private fun done(): ListenableFuture<*> = Futures.immediateVoidFuture()

    override fun handleSetPlayWhenReady(playWhenReady: Boolean): ListenableFuture<*> {
        when {
            engine.recordingFromHeadphones -> engine.finishHeadsetMargin()
            playWhenReady -> engine.resume()
            else -> engine.pause()
        }
        return done()
    }

    override fun handleSeek(mediaItemIndex: Int, positionMs: Long, seekCommand: Int): ListenableFuture<*> {
        // As on iPhone, a headset's next and previous skip within what is playing, unless the listener gave the
        // double press (which arrives as next) to Margins.
        if (seekCommand == Player.COMMAND_SEEK_TO_MEDIA_ITEM && mediaItemIndex > 0) {
            val id = getState().playlist.getOrNull(mediaItemIndex)?.uid as? String
            if (id != null) choose(id)
            return done()
        }
        if (engine.recordingFromHeadphones) {
            engine.finishHeadsetMargin()
            return done()
        }
        when (seekCommand) {
            Player.COMMAND_SEEK_BACK, Player.COMMAND_SEEK_TO_PREVIOUS, Player.COMMAND_SEEK_TO_PREVIOUS_MEDIA_ITEM ->
                engine.skipBack()
            Player.COMMAND_SEEK_TO_NEXT, Player.COMMAND_SEEK_TO_NEXT_MEDIA_ITEM -> engine.onHeadphoneDoublePress()
            Player.COMMAND_SEEK_FORWARD -> engine.skipForward()
            else -> if (positionMs != C.TIME_UNSET) engine.seekTo(positionMs)
        }
        return done()
    }

    override fun handleSetMediaItems(mediaItems: List<MediaItem>, startIndex: Int, startPositionMs: Long): ListenableFuture<*> {
        val id = mediaItems.getOrNull(if (startIndex == C.INDEX_UNSET) 0 else startIndex)?.mediaId
        if (id != null) choose(id)
        return done()
    }

    /** Begun at once, so that a Play arriving right after is for the chosen item and not the one it replaces. */
    private fun choose(id: String) {
        scope.launch(start = CoroutineStart.UNDISPATCHED) { engine.play(id) }
    }

    override fun handleSetPlaybackParameters(playbackParameters: PlaybackParameters): ListenableFuture<*> {
        engine.setSpeed(playbackParameters.speed)
        return done()
    }

    override fun handlePrepare(): ListenableFuture<*> = done()

    override fun handleStop(): ListenableFuture<*> {
        engine.pause()
        return done()
    }

    private companion object {
        val COMMANDS: Player.Commands = Player.Commands.Builder().addAll(
            Player.COMMAND_PLAY_PAUSE, Player.COMMAND_PREPARE, Player.COMMAND_STOP,
            Player.COMMAND_SEEK_BACK, Player.COMMAND_SEEK_FORWARD, Player.COMMAND_SEEK_IN_CURRENT_MEDIA_ITEM,
            Player.COMMAND_SEEK_TO_NEXT, Player.COMMAND_SEEK_TO_PREVIOUS, Player.COMMAND_SEEK_TO_MEDIA_ITEM,
            Player.COMMAND_SET_SPEED_AND_PITCH, Player.COMMAND_SET_MEDIA_ITEM, Player.COMMAND_CHANGE_MEDIA_ITEMS,
            Player.COMMAND_GET_CURRENT_MEDIA_ITEM, Player.COMMAND_GET_METADATA, Player.COMMAND_GET_TIMELINE,
        ).build()
    }
}
