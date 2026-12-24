package com.spokenmargins.margins

import android.content.Context
import com.spokenmargins.contracts.Margin
import com.spokenmargins.contracts.PlayerController
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import java.time.Instant

/** What Listen Back remembers between visits. It changes nothing on a Margin. */
@Serializable
data class ListenBackHistory(
    val episode: List<String> = emptyList(),
    val position: Int = 0,
    val heardAt: String? = null,
    /** Margin id to when it was kept, or went by. Both drop out of later weeks (#6353). */
    val kept: Map<String, String> = emptyMap(),
    val passed: Map<String, String> = emptyMap(),
) {
    val sorted: Set<String> get() = kept.keys + passed.keys

    fun pruned(now: Instant): ListenBackHistory {
        val cutoff = now.minusSeconds(14 * 86_400)
        fun recent(all: Map<String, String>) = all.filterValues { runCatching { Instant.parse(it) >= cutoff }.getOrDefault(false) }
        return copy(kept = recent(kept), passed = recent(passed))
    }
}

interface ListenBackStore {
    fun load(): ListenBackHistory
    fun save(history: ListenBackHistory)
}

class PreferencesListenBackStore(context: Context) : ListenBackStore {
    private val preferences = context.getSharedPreferences("listen_back", Context.MODE_PRIVATE)
    private val json = Json { ignoreUnknownKeys = true }
    override fun load() = preferences.getString("history", null)
        ?.let { runCatching { json.decodeFromString<ListenBackHistory>(it) }.getOrNull() } ?: ListenBackHistory()

    override fun save(history: ListenBackHistory) {
        preferences.edit().putString("history", json.encodeToString(ListenBackHistory.serializer(), history)).apply()
    }
}

data class ListenBackState(
    val history: ListenBackHistory = ListenBackHistory(),
    /** The week's screen is open. */
    val open: Boolean = false,
    val playing: Boolean = false,
    val ended: Boolean = false,
)

/**
 * Plays the week's Margins one after another over a paused source. A Margin heard to its end, or passed with Next,
 * without Keep is let go; one never reached comes round again.
 */
class ListenBackSession(
    private val player: PlayerController,
    private val store: ListenBackStore,
    private val scope: CoroutineScope,
    private val now: () -> Instant = Instant::now,
) {
    private val mutable = MutableStateFlow(ListenBackState(store.load().pruned(now())))
    val state: StateFlow<ListenBackState> = mutable.asStateFlow()
    private var watch: Job? = null

    private val history get() = mutable.value.history
    val currentId: String? get() = history.episode.getOrNull(history.position)

    private fun remember(history: ListenBackHistory) {
        mutable.value = mutable.value.copy(history = history)
        store.save(history)
    }

    /** Starts [ids] from the top, or carries on the same week where it stopped. */
    fun open(ids: List<String>) {
        if (ids.isEmpty()) return
        val carryOn = history.heardAt == null && history.position > 0 && currentId in ids && history.episode == ids
        remember(history.copy(episode = ids, position = if (carryOn) history.position else 0, heardAt = null))
        mutable.value = mutable.value.copy(open = true, ended = false)
        play()
    }

    fun play() {
        val id = currentId ?: return
        stopWatching()
        mutable.value = mutable.value.copy(playing = true, ended = false)
        player.pause()
        watch = scope.launch {
            var started = false
            player.state.collect { state ->
                if (state.playingMarginId == id) started = true
                else if (started) {
                    started = false
                    // Another Margin took over: the listener chose something else.
                    if (state.playingMarginId != null) pause(stopPlayer = false) else next()
                }
            }
        }
        player.playMargin(id)
    }

    fun pause(stopPlayer: Boolean = true) {
        val wasPlaying = mutable.value.playing
        stopWatching()
        mutable.value = mutable.value.copy(playing = false)
        if (stopPlayer && wasPlaying) player.stopMargin()
    }

    fun next() {
        val id = currentId ?: return
        val wasOpen = mutable.value.open
        pause()
        val passed = history.passed + (id to now().toString())
        if (history.position + 1 < history.episode.size) {
            remember(history.copy(passed = passed, position = history.position + 1))
            if (wasOpen) play()
        } else {
            remember(history.copy(passed = passed, heardAt = now().toString()))
            mutable.value = mutable.value.copy(ended = true)
        }
    }

    fun previous() {
        if (history.position == 0) return
        pause()
        remember(history.copy(position = history.position - 1))
        play()
    }

    fun toggleKeep() {
        val id = currentId ?: return
        remember(history.copy(kept = if (id in history.kept) history.kept - id else history.kept + (id to now().toString())))
    }

    /** Leaving the week's screen keeps the place. */
    fun close() {
        pause()
        mutable.value = mutable.value.copy(open = false)
    }

    private fun stopWatching() {
        watch?.cancel()
        watch = null
    }

    /** The kept Margins of this week, oldest first. */
    fun kept(margins: List<Margin>): List<Margin> =
        margins.filter { it.id in history.kept && it.id in history.episode }.sortedBy(::createdAt)
}
