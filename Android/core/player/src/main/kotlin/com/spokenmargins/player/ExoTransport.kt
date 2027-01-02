package com.spokenmargins.player

import android.content.Context
import android.net.Uri
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.exoplayer.ExoPlayer
import com.spokenmargins.contracts.Footnote
import com.spokenmargins.contracts.NarrationEngine
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.drop
import kotlinx.coroutines.flow.merge
import java.io.File

/**
 * The source's sound, through ExoPlayer. A recording is one item. Narration is a playlist of short WAV files that grows
 * as [NarrationEngine] renders ahead of the listener.
 */
class ExoTransport(
    context: Context,
    private val scope: CoroutineScope,
    private val narration: NarrationEngine,
    /** The player's own: the voices keep their audio cache in "narration". */
    private val cache: File = File(context.cacheDir, "player-narration"),
) : SourceTransport {
    private val player = ExoPlayer.Builder(context)
        // The engine owns audio focus, so the player must not ask for it too.
        .setAudioAttributes(speechAttributes, false)
        .setWakeMode(C.WAKE_MODE_NETWORK)
        .build()

    override var listener: SourceTransport.Listener? = null
    private var source: Source? = null
    private var timeline: NarrationTimeline? = null
    private var rendering: Job? = null
    private var generation = 0

    /** Names this process's folders, so clearing an old one can never take a new one's files. */
    private val run = System.nanoTime()
    private var directory: File? = null

    init {
        delete(cache.listFiles().orEmpty().toList()) // left by a process that was killed
        player.addListener(object : Player.Listener {
            override fun onPlaybackStateChanged(playbackState: Int) {
                // An emptied playlist also reads as ended, and nothing was heard to the end then.
                val heard = playbackState == Player.STATE_ENDED && player.mediaItemCount > 0 && timeline?.complete != false
                if (heard) noteHeard(player.currentMediaItem) // the last chunk has no transition after it
                if (heard) listener?.onEnded() else listener?.onChanged()
            }

            override fun onPositionDiscontinuity(old: Player.PositionInfo, new: Player.PositionInfo, reason: Int) {
                if (reason == Player.DISCONTINUITY_REASON_AUTO_TRANSITION) noteHeard(old.mediaItem)
            }

            override fun onMediaItemTransition(mediaItem: MediaItem?, reason: Int) {
                (mediaItem?.localConfiguration?.tag as? Chunk)?.footnote?.takeIf { it.cue }?.let { listener?.onCue(it.label) }
            }

            override fun onPlayerError(error: PlaybackException) {
                listener?.onError(if (source is Source.Recording) "This episode couldn't be played. Check the connection and try again."
                else "This text couldn't be read aloud.")
            }
        })
        scope.launch {
            // A new voice, or a new place for footnotes, reads on from the chunk being heard.
            merge(narration.selected.drop(1), narration.footnoteMode.drop(1)).collect {
                val narrated = source as? Source.Narrated ?: return@collect
                narrate(narrated.copy(charStart = spoken?.first ?: narrated.charStart))
            }
        }
    }

    override val positionMs: Long
        get() {
            val timeline = timeline ?: return player.currentPosition
            val chunk = timeline.chunks.getOrNull(player.currentMediaItemIndex) ?: return timeline.renderedEndMs
            return chunk.startMs + player.currentPosition.coerceAtMost(chunk.durationMs)
        }
    override val durationMs: Long
        get() = timeline?.durationMs
            ?: player.duration.takeIf { it != C.TIME_UNSET } ?: (source as? Source.Recording)?.durationMs ?: 0
    override val buffering: Boolean
        get() = player.playbackState == Player.STATE_BUFFERING || timeline?.let { !it.complete && player.playbackState != Player.STATE_READY } == true
    override val spoken: IntRange?
        get() {
            val narrated = source as? Source.Narrated ?: return null
            val chunk = timeline?.chunks?.getOrNull(player.currentMediaItemIndex) ?: return narrated.charStart..narrated.charStart
            return chunk.charStart until chunk.charEnd
        }

    override val voiceNow: VoiceNow?
        get() = (player.currentMediaItem?.localConfiguration?.tag as? Chunk)?.let { VoiceNow(it.standIn, narration.selected.value?.id) }

    override fun load(source: Source, positionMs: Long) {
        when (source) {
            is Source.Recording -> {
                stopRendering()
                this.source = source
                val uri = if (source.uri.startsWith("/")) Uri.fromFile(File(source.uri)) else Uri.parse(source.uri)
                player.setMediaItem(MediaItem.fromUri(uri), positionMs)
                player.prepare()
            }
            is Source.Narrated -> narrate(source)
        }
    }

    override fun stop() {
        stopRendering()
        source = null
        player.stop()
    }

    private fun stopRendering() {
        rendering?.cancel()
        timeline = null
        generation++
        directory?.let { delete(listOf(it)) }
        directory = null
        player.clearMediaItems()
    }

    private fun narrate(source: Source.Narrated) {
        stopRendering()
        this.source = source
        val timeline = NarrationTimeline(source.text.length, source.charStart)
        this.timeline = timeline
        val directory = File(cache, "$run-$generation").also { this.directory = it }
        player.prepare()
        rendering = scope.launch {
            try {
                narration.narrate(source.text, source.charStart, itemId = source.itemId).collect { chunk ->
                    if (chunk.pcm.isEmpty()) return@collect
                    val file = File(directory, "${timeline.chunks.size}.wav")
                    withContext(Dispatchers.IO) { writeWav(file, chunk.sampleRate, chunk.pcm) }
                    val starved = player.playbackState == Player.STATE_ENDED
                    timeline.add(chunk.charStart, chunk.charEnd, chunk.pcm.size * 1_000L / chunk.sampleRate)
                    player.addMediaItem(MediaItem.Builder().setUri(Uri.fromFile(file)).setTag(Chunk(chunk.footnote, chunk.standIn)).build())
                    if (starved) player.seekTo(player.mediaItemCount - 1, 0)
                    listener?.onChanged()
                    // Collecting slowly is what stops the engine from rendering a whole book at once.
                    while (timeline.renderedEndMs - positionMs > RENDER_AHEAD_MS) delay(500)
                }
                timeline.complete = true
                if (player.playbackState == Player.STATE_ENDED || timeline.chunks.isEmpty()) listener?.onEnded()
                else listener?.onChanged()
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (failed: Exception) {
                listener?.onError(failed.message ?: "This text couldn't be read aloud.")
            }
        }
    }

    /** A footnote heard to its end where it was cited isn't read again among the notes. */
    private fun noteHeard(item: MediaItem?) {
        val narrated = source as? Source.Narrated ?: return
        (item?.localConfiguration?.tag as? Chunk)?.footnote?.takeIf { it.ends && !it.cue }?.let { narration.noteHeard(narrated.text, it.label) }
    }

    /** Off the main thread: a long article leaves thousands of files. */
    private fun delete(files: List<File>) {
        if (files.isNotEmpty()) scope.launch(Dispatchers.IO) { files.forEach { it.deleteRecursively() } }
    }

    override fun play() = player.play()
    override fun pause() = player.pause()

    override fun seekTo(positionMs: Long) {
        val timeline = timeline ?: return player.seekTo(positionMs)
        val narrated = source as? Source.Narrated ?: return
        val here = timeline.locate(positionMs)
        if (here != null) player.seekTo(here.first, here.second)
        else narrate(narrated.copy(charStart = wordStart(narrated.text, timeline.charOfMs(positionMs))))
    }

    override fun seekToChar(charStart: Int) {
        val timeline = timeline ?: return
        val narrated = source as? Source.Narrated ?: return
        val target = charStart.coerceIn(0, narrated.text.length)
        if (timeline.rendered(target)) seekTo(timeline.msOfChar(target))
        else narrate(narrated.copy(charStart = target))
    }

    private fun wordStart(text: String, offset: Int): Int {
        if (offset >= text.length) return text.length
        return text.lastIndexOfAny(charArrayOf(' ', '\n'), offset) + 1
    }

    override fun msOfChar(charStart: Int) = timeline?.msOfChar(charStart) ?: 0
    override fun setSpeed(speed: Float) = player.setPlaybackSpeed(speed) // ExoPlayer keeps the pitch
    override fun setVolume(volume: Float) { player.volume = volume }

    override fun release() {
        stopRendering()
        player.release()
    }

    /** What a narrated media item carries with its audio. */
    private class Chunk(val footnote: Footnote?, val standIn: String?)

    companion object {
        private const val RENDER_AHEAD_MS = 120_000L
        val speechAttributes: AudioAttributes =
            AudioAttributes.Builder().setUsage(C.USAGE_MEDIA).setContentType(C.AUDIO_CONTENT_TYPE_SPEECH).build()
    }
}
