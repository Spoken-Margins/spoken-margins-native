package com.spokenmargins.margins

import android.content.Context
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.spokenmargins.contracts.Margin
import kotlinx.coroutines.Job
import com.spokenmargins.contracts.RecorderState
import com.spokenmargins.contracts.MicHealth
import com.spokenmargins.contracts.PlayerController
import com.spokenmargins.contracts.MarginDraft
import com.spokenmargins.contracts.EndPhraseHint
import com.spokenmargins.contracts.MarginPlace
import com.spokenmargins.contracts.RecordedAudio
import com.spokenmargins.contracts.Services
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** Keeps a written Margin's words until it is saved or thrown away, through the app being closed. */
interface DraftStore {
    fun load(key: String): String
    fun save(key: String, text: String)
}

class PreferencesDraftStore(context: Context) : DraftStore {
    private val preferences = context.getSharedPreferences("margin_drafts", Context.MODE_PRIVATE)
    override fun load(key: String) = preferences.getString(key, "").orEmpty()
    override fun save(key: String, text: String) {
        preferences.edit().apply { if (text.isEmpty()) remove(key) else putString(key, text) }.apply()
    }
}

enum class CapturePhase {
    /** Finding the listener's place. */
    Preparing,
    NothingPlaying,
    /** The line before the first microphone prompt (#783). */
    Primer,
    Denied,
    Starting,
    Recording,
    NotCapturing,
    Writing,
    Saving,
}

data class CaptureState(
    val phase: CapturePhase = CapturePhase.Preparing,
    val title: String = "",
    val place: MarginPlace = MarginPlace(),
    val answering: Margin? = null,
    /** The listener said this is not a reply to [answering] (#473). */
    val notAReply: Boolean = false,
    val resumes: Boolean = false,
    val draft: String = "",
    /** This Margin is being written, not spoken. */
    val writing: Boolean = false,
    /** "stop margin" is being listened for, or was just heard. */
    val endPhrase: EndPhraseHint = EndPhraseHint.None,
    val error: String? = null,
    /** The screen should close. */
    val done: Boolean = false,
)

/**
 * One Margin being made. The source is paused from the first frame and handed back exactly once, and a recording is
 * only thrown away when the listener says so.
 */
class CaptureModel(
    private val services: Services,
    written: Boolean,
    private var replyToId: String?,
    private val drafts: DraftStore,
    private val closing: CoroutineScope = CoroutineScope(Dispatchers.Main),
    /** The Margin the Listen Back episode is on, which a Margin made during it answers. */
    private val episodeMargin: () -> String? = { null },
) : ViewModel() {
    private val mutable = MutableStateFlow(CaptureState())
    val state: StateFlow<CaptureState> = mutable.asStateFlow()
    private var itemId: String? = null
    private var began = false
    private var ended = false
    private var recorderStarted = false
    private var unsaved: RecordedAudio? = null
    private var writing = written
    private var watch: Job? = null
    private var resumeEpisode = false

    private val draftKey get() = "$itemId|${replyToId.orEmpty()}"
    /** Whom the Margin answers when saved. */
    private val replyLink get() = replyToId.takeUnless { state.value.notAReply }
    private fun marginDraft() = MarginDraft(itemId!!, state.value.place, replyLink)

    init {
        viewModelScope.launch { prepare() }
    }

    private suspend fun prepare() {
        val player = services.player.state.value
        // During the week's episode there is no item to save at; the player holds no place for it.
        val inEpisode = player.itemId == PlayerController.EPISODE_ID
        if (inEpisode && replyToId == null) replyToId = episodeMargin()
        val parent = replyToId?.let { id -> services.margins.all.first().find { it.id == id } }
        itemId = parent?.itemId ?: player.itemId?.takeUnless { inEpisode }
        if (itemId == null) return mutable.update { it.copy(phase = CapturePhase.NothingPlaying) }
        val here = try {
            if (inEpisode) {
                services.player.pause()
                resumeEpisode = player.playing
                MarginPlace()
            } else if (player.itemId != null) services.player.beginCapture().also { began = true } else MarginPlace()
        } catch (error: Exception) {
            return mutable.update { it.copy(phase = CapturePhase.NothingPlaying, error = error.message) }
        }
        val title = services.library.item(itemId!!).first()?.title ?: parent?.itemTitle?.ifBlank { null } ?: player.title
        mutable.update {
            it.copy(
                title = title, place = parent?.place ?: here, answering = parent, resumes = player.playing,
                draft = drafts.load(draftKey), writing = writing, phase = if (writing) CapturePhase.Writing else CapturePhase.Primer,
            )
        }
    }

    /** [granted] is whether the microphone may be used; [asked] whether the listener has just answered the prompt. */
    fun microphone(granted: Boolean, asked: Boolean) {
        val phase = state.value.phase
        if (phase != CapturePhase.Primer && phase != CapturePhase.Denied) return
        if (granted) record() else if (asked) mutable.update { it.copy(phase = CapturePhase.Denied) }
    }

    fun record() {
        if (writing) return
        mutable.update { it.copy(phase = CapturePhase.Starting, error = null) }
        viewModelScope.launch {
            try {
                val started = marginDraft()
                services.recorder.start(started)
                if (writing) return@launch services.recorder.discard()
                recorderStarted = true
                // Switched while the microphone was starting.
                if (marginDraft() != started) services.recorder.updateDraft(marginDraft())
                mutable.update { it.copy(phase = CapturePhase.Recording) }
                // A recorder that stops by itself (a call, another app) is said, never shown as still recording.
                watch = launch { services.recorder.state.collect(::hear) }
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: Exception) {
                mutable.update { it.copy(phase = CapturePhase.NotCapturing, error = error.message ?: "The microphone didn't start.") }
            }
        }
    }

    private fun hear(recorder: RecorderState) {
        // "stop margin", a call or removed headphones: the recorder has saved it and resumed the source itself.
        if (recorder.savedMarginId != null) {
            recorderStarted = false
            ended = true
            watch?.cancel()
            mutable.update { it.copy(done = true) }
            return
        }
        mutable.update {
            if (it.phase !in setOf(CapturePhase.Starting, CapturePhase.Recording, CapturePhase.NotCapturing)) return@update it
            val phase = when {
                !recorder.recording || recorder.health == MicHealth.NotCapturing -> CapturePhase.NotCapturing
                recorder.health == MicHealth.Starting -> CapturePhase.Starting
                else -> CapturePhase.Recording
            }
            it.copy(phase = phase, endPhrase = recorder.endPhrase)
        }
    }

    /** Tries the microphone again after it gave no sound. */
    fun retry() {
        if (!recorderStarted) return record()
        viewModelScope.launch {
            try {
                services.recorder.retryMicrophone()
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: Exception) {
                mutable.update { it.copy(error = error.message ?: "The microphone didn't start.") }
            }
        }
    }

    fun saveRecording() {
        if (state.value.phase !in setOf(CapturePhase.Recording, CapturePhase.NotCapturing)) return
        watch?.cancel()
        mutable.update { it.copy(phase = CapturePhase.Saving, error = null) }
        viewModelScope.launch {
            try {
                val audio = unsaved ?: services.recorder.stop()
                recorderStarted = false
                if (audio == null) {
                    return@launch mutable.update { it.copy(phase = CapturePhase.NotCapturing, error = "Nothing was recorded.") }
                }
                unsaved = audio
                services.margins.addSpoken(itemId!!, state.value.place, audio.path, replyLink)
                unsaved = null
                finish()
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: Exception) {
                mutable.update {
                    it.copy(phase = CapturePhase.NotCapturing, error = "Your recording is still here. Try saving again. ${error.message.orEmpty()}".trim())
                }
            }
        }
    }

    /** Whether leaving now would lose something the listener made. */
    fun hasSomethingToLose(): Boolean = when (state.value.phase) {
        CapturePhase.Writing -> state.value.draft.isNotBlank()
        CapturePhase.Recording, CapturePhase.NotCapturing ->
            unsaved != null || services.recorder.state.value.let { it.recording && it.elapsedMs > 0 }
        CapturePhase.Saving -> true
        else -> false
    }

    /** "Stop replying", and back again. The place stays where it was. */
    fun switchReply() {
        if (state.value.answering == null || state.value.phase == CapturePhase.Saving) return
        mutable.update { it.copy(notAReply = !it.notAReply) }
        if (recorderStarted) services.recorder.updateDraft(marginDraft())
    }

    fun writeInstead() {
        writing = true
        mutable.update { it.copy(phase = CapturePhase.Writing, writing = true, error = null) }
        viewModelScope.launch { discardRecording() }
    }

    fun edit(text: String) {
        mutable.update { it.copy(draft = text) }
        drafts.save(draftKey, text)
    }

    fun saveWritten() {
        val text = state.value.draft.trim()
        if (state.value.phase != CapturePhase.Writing || text.isEmpty()) return
        mutable.update { it.copy(phase = CapturePhase.Saving, error = null) }
        viewModelScope.launch {
            try {
                services.margins.addWritten(itemId!!, state.value.place, text, replyLink)
                drafts.save(draftKey, "")
                finish()
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: Exception) {
                mutable.update {
                    it.copy(phase = CapturePhase.Writing, error = "Your draft is still here. Try saving again. ${error.message.orEmpty()}".trim())
                }
            }
        }
    }

    /** The listener threw this Margin away. */
    fun cancel() {
        if (state.value.phase == CapturePhase.Saving) return
        // Cancelling a recording leaves alone words written here earlier.
        if (writing && itemId != null) drafts.save(draftKey, "")
        viewModelScope.launch {
            discardRecording()
            finish()
        }
    }

    private suspend fun discardRecording() {
        watch?.cancel()
        unsaved = null
        if (recorderStarted) {
            recorderStarted = false
            services.recorder.discard()
        }
    }

    private suspend fun finish() {
        handBack()
        mutable.update { it.copy(done = true) }
    }

    private suspend fun handBack() {
        if (resumeEpisode) {
            resumeEpisode = false
            services.player.resume()
        }
        if (!began || ended) return
        ended = true
        withContext(NonCancellable) { services.player.endCapture() }
    }

    /** Torn down with no choice made: the words stay in the draft, and a running recording is saved. */
    override fun onCleared() {
        val place = state.value.place
        val item = itemId
        closing.launch {
            val audio = unsaved ?: if (recorderStarted) services.recorder.stop() else null
            recorderStarted = false
            unsaved = null
            if (audio != null && item != null) services.margins.addSpoken(item, place, audio.path, replyLink)
            handBack()
        }
    }
}
