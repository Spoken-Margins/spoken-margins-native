package com.spokenmargins.nowplaying

import android.content.Context
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import android.speech.tts.Voice
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.platform.LocalContext
import com.spokenmargins.contracts.ItemKind
import com.spokenmargins.contracts.PlayerState
import com.spokenmargins.contracts.Services
import com.spokenmargins.contracts.SkimPlan
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch

/** Reads a short line aloud over the paused source. */
interface SummarySpeaker {
    /** Returns when the line has been read; false at once if the phone can't read it. */
    suspend fun speak(text: String): Boolean
    fun stop()
    fun close()
}

class PhoneSpeaker(context: Context) : SummarySpeaker {
    private val ready = CompletableDeferred<Boolean>()
    private var done: CompletableDeferred<Boolean>? = null
    private val engine = TextToSpeech(context.applicationContext) { ready.complete(it == TextToSpeech.SUCCESS) }

    init {
        engine.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
            override fun onStart(utteranceId: String?) {}
            override fun onDone(utteranceId: String?) { done?.complete(true) }
            @Deprecated("Deprecated in Java")
            override fun onError(utteranceId: String?) { done?.complete(false) }
            override fun onStop(utteranceId: String?, interrupted: Boolean) { done?.complete(false) }
        })
    }

    override suspend fun speak(text: String): Boolean {
        if (!ready.await()) return false
        // The summary is the item's own words, so only a voice that stays on the phone may say it.
        engine.voice = localVoice() ?: return false
        val finished = CompletableDeferred<Boolean>().also { done = it }
        if (engine.speak(text, TextToSpeech.QUEUE_FLUSH, null, "skim") != TextToSpeech.SUCCESS) return false
        return finished.await()
    }

    /** The phone's own default voice when it needs no network, else another English one that doesn't. */
    private fun localVoice(): Voice? {
        fun Voice.onPhone() = !isNetworkConnectionRequired && TextToSpeech.Engine.KEY_FEATURE_NOT_INSTALLED !in features.orEmpty()
        return runCatching {
            engine.defaultVoice?.takeIf { it.onPhone() }
                ?: engine.voices.orEmpty().filter { it.onPhone() && it.locale.language == "en" }.minByOrNull { it.name }
        }.getOrNull()
    }

    override fun stop() {
        engine.stop()
        done?.complete(false)
    }

    override fun close() = engine.shutdown()
}

val LocalSpeaker = staticCompositionLocalOf<SummarySpeaker?> { null }

/** What Skim is reading, and where it left from. */
data class SkimCard(val plan: SkimPlan, val fromMs: Long, val fromChar: Int?, val reading: Boolean)

/**
 * Skim: pause, read the scene's summary, go to the next scene (or replay this one after the previous summary) and carry
 * on if the source was playing. The card stays so the listener can go back to where they were.
 */
class SkimState(private val services: Services, private val speaker: () -> SummarySpeaker, private val scope: CoroutineScope) {
    var card by mutableStateOf<SkimCard?>(null)
        private set
    var message by mutableStateOf<String?>(null)
        private set
    private var job: Job? = null
    private var wasPlaying = false

    fun start(backward: Boolean, state: PlayerState, kind: ItemKind) {
        val itemId = state.itemId ?: return
        if (job?.isActive == true) return
        job = scope.launch {
            message = null
            val plan = orNull {
                services.maps.skim(
                    itemId, backward,
                    positionMs = state.positionMs.takeIf { kind == ItemKind.Audio },
                    charStart = state.spokenStart.takeIf { kind == ItemKind.Text },
                )
            }
            if (plan == null) {
                message = "No summary to skim here."
                return@launch
            }
            wasPlaying = state.playing
            services.player.pause()
            card = SkimCard(plan, state.positionMs, state.spokenStart, reading = true)
            if (!speaker().speak(plan.summary)) {
                // Nothing was heard, so nothing is skipped.
                card = null
                message = "This phone couldn't read the summary aloud."
                if (wasPlaying) services.player.resume()
                return@launch
            }
            plan.destinationMs?.let(services.player::seekTo)
            plan.destinationChar?.let(services.player::seekToChar)
            card = card?.copy(reading = false)
            if (wasPlaying) services.player.resume()
        }
    }

    /** Back to the place Skim left, playing only if it was. */
    fun goBack(kind: ItemKind) {
        val from = card ?: return
        cancel()
        if (kind == ItemKind.Audio) services.player.seekTo(from.fromMs) else from.fromChar?.let(services.player::seekToChar)
        if (wasPlaying) services.player.resume()
    }

    /** The listener did something else: stop reading and leave the source as it was, without skipping. */
    fun abandon() {
        val reading = card?.reading == true
        cancel()
        if (reading && wasPlaying) services.player.resume()
    }

    fun cancel() {
        job?.cancel()
        speaker().stop()
        card = null
        message = null
    }
}

@Composable
fun rememberSkim(services: Services, scope: CoroutineScope): SkimState {
    val context = LocalContext.current
    val given = LocalSpeaker.current
    // The engine starts on the first Skim, not when Now Playing opens.
    val holder = remember { object { var phone: PhoneSpeaker? = null } }
    val skim = remember(services) {
        SkimState(services, { given ?: holder.phone ?: PhoneSpeaker(context).also { holder.phone = it } }, scope)
    }
    DisposableEffect(skim) {
        onDispose {
            skim.abandon()
            holder.phone?.close()
        }
    }
    return skim
}

/** Null when the core can't answer. A screen never crashes over a read. */
internal suspend fun <T> orNull(work: suspend () -> T): T? = try {
    work()
} catch (cancelled: CancellationException) {
    throw cancelled
} catch (failed: Exception) {
    null
}
