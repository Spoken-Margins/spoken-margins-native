package com.spokenmargins.player

import android.content.Context
import android.net.Uri
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import android.speech.tts.Voice
import android.util.Base64
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.exoplayer.ExoPlayer
import kotlinx.coroutines.*
import java.io.File

/** Plays a Margin on a player of its own, so the source keeps its place. Written words use the phone's voice. */
class SystemMarginVoice(private val context: Context, private val rules: PlaybackRules) : MarginVoice {
    private var player: ExoPlayer? = null
    private var speech: TextToSpeech? = null
    private val paused = kotlinx.coroutines.flow.MutableStateFlow(false)

    override suspend fun play(sound: MarginSound, speed: Float) {
        paused.value = false
        if (sound.chime) playFile(Uri.fromFile(chimeFile()), 1f)
        when {
            sound.audioPath != null -> playFile(Uri.fromFile(File(sound.audioPath)), speed)
            sound.speech != null -> speak(sound.speech, speed)
            else -> error("This Margin has neither a recording nor words.")
        }
    }

    override fun pause() {
        paused.value = true
        player?.pause()
        speech?.stop() // Android's voice can't pause, so its words start again on resume
    }

    override fun resume() {
        paused.value = false
        player?.play()
    }

    /** Quietly, over whatever is playing. */
    suspend fun warn() {
        val file = File(context.cacheDir, "sleep-warning.wav")
        if (!file.exists()) file.writeBytes(Base64.decode(rules.constants().sleepWarningWav, Base64.DEFAULT))
        val player = ExoPlayer.Builder(context).setAudioAttributes(ExoTransport.speechAttributes, false).build()
        try {
            val done = CompletableDeferred<Unit>()
            player.addListener(object : Player.Listener {
                override fun onPlaybackStateChanged(playbackState: Int) {
                    if (playbackState == Player.STATE_ENDED) done.complete(Unit)
                }

                override fun onPlayerError(error: PlaybackException) {
                    done.complete(Unit)
                }
            })
            player.setMediaItem(MediaItem.fromUri(Uri.fromFile(file)))
            player.volume = 0.35f
            player.play()
            player.prepare()
            done.await()
        } finally {
            player.release()
        }
    }

    private suspend fun chimeFile(): File {
        val file = File(context.cacheDir, "margin-chime.wav")
        if (!file.exists()) file.writeBytes(Base64.decode(rules.constants().chimeWav, Base64.DEFAULT))
        return file
    }

    private suspend fun playFile(uri: Uri, speed: Float) {
        val done = CompletableDeferred<Unit>()
        val player = ExoPlayer.Builder(context).setAudioAttributes(ExoTransport.speechAttributes, false).build()
        this.player = player
        try {
            player.addListener(object : Player.Listener {
                override fun onPlaybackStateChanged(playbackState: Int) {
                    if (playbackState == Player.STATE_ENDED) done.complete(Unit)
                }

                override fun onPlayerError(error: PlaybackException) {
                    done.completeExceptionally(error)
                }
            })
            player.setMediaItem(MediaItem.fromUri(uri))
            player.setPlaybackSpeed(speed)
            player.playWhenReady = !paused.value
            player.prepare()
            done.await()
        } finally {
            player.release()
            if (this.player === player) this.player = null
        }
    }

    private suspend fun speak(words: String, speed: Float) {
        val speech = speech ?: createSpeech()
        speech.voice = offlineVoice(speech.voice ?: speech.defaultVoice, speech.voices.orEmpty())
            ?: error("This phone has no voice that reads without the internet.")
        for (part in spokenParts(words, TextToSpeech.getMaxSpeechInputLength())) speakPart(speech, part, speed)
    }

    private suspend fun speakPart(speech: TextToSpeech, words: String, speed: Float) {
        try {
            while (true) {
                paused.first { !it }
                val done = CompletableDeferred<Boolean>()
                speech.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
                    override fun onStart(utteranceId: String?) = Unit
                    override fun onDone(utteranceId: String?) { done.complete(true) }
                    @Deprecated("Deprecated in Java")
                    override fun onError(utteranceId: String?) { done.complete(false) }
                    override fun onStop(utteranceId: String?, interrupted: Boolean) { done.complete(true) }
                })
                speech.setSpeechRate(speed)
                check(speech.speak(words, TextToSpeech.QUEUE_FLUSH, null, "margin") == TextToSpeech.SUCCESS) { "No voice" }
                check(done.await()) { "No voice could read this Margin." }
                if (!paused.value) return
            }
        } finally {
            speech.stop()
        }
    }

    private suspend fun createSpeech(): TextToSpeech {
        val ready = CompletableDeferred<Int>()
        val created = TextToSpeech(context) { ready.complete(it) }
        check(ready.await() == TextToSpeech.SUCCESS) { "This phone has no voice for written Margins." }
        speech = created
        return created
    }

    private suspend fun kotlinx.coroutines.flow.StateFlow<Boolean>.first(predicate: (Boolean) -> Boolean) {
        while (!predicate(value)) delay(100)
    }
}

/**
 * A written Margin's words stay on the phone: [chosen] if it reads them there, else another installed voice in its
 * language. Null when there is none.
 */
internal fun offlineVoice(chosen: Voice?, all: Collection<Voice>): Voice? {
    fun Voice.onPhone() = !isNetworkConnectionRequired && TextToSpeech.Engine.KEY_FEATURE_NOT_INSTALLED !in features
    if (chosen?.onPhone() == true) return chosen
    val language = (chosen?.locale ?: java.util.Locale.getDefault()).language
    return all.filter { it.onPhone() && it.locale.language == language }
        .maxWithOrNull(compareBy<Voice> { it.quality }.thenByDescending { it.name })
}

/** Android refuses more than [limit] characters at once, so longer words go in parts, cut after a sentence or a word. */
internal fun spokenParts(words: String, limit: Int): List<String> {
    val parts = mutableListOf<String>()
    var rest = words
    while (rest.length > limit) {
        val head = rest.take(limit)
        var cut = head.indexOfLast { it == '.' || it == '!' || it == '?' || it == '\n' } + 1
        if (cut < limit / 2) cut = head.lastIndexOf(' ') + 1
        if (cut <= 0) cut = if (head.last().isHighSurrogate()) limit - 1 else limit
        parts += rest.take(cut)
        rest = rest.drop(cut)
    }
    if (rest.isNotBlank()) parts += rest
    return parts
}
