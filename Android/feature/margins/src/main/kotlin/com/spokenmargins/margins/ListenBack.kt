package com.spokenmargins.margins

import android.content.Context
import com.spokenmargins.contracts.Margin
import com.spokenmargins.contracts.PlayerState
import com.spokenmargins.contracts.Chapter
import com.spokenmargins.contracts.PlayerController
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import java.io.File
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
    /** The episode's file, where each Margin starts in it, and what it was made from. */
    val path: String? = null,
    val startsMs: List<Long> = emptyList(),
    val positionMs: Long = 0,
    val stamp: String = "",
    val madeAt: String? = null,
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

const val EPISODE_TITLE = "Listen back · Your week"
/** Playing moves the clock a little at a time; a bigger jump is a drag or a skip and lets nothing go. */
private const val PLAYED_STEP_MS = 10_000L

/** Changes when a Margin of the episode is edited, so the episode is made again. */
fun episodeStamp(margins: List<Margin>): String =
    margins.joinToString("\u0001") { "${it.id}|${it.text.orEmpty()}|${it.audioPath.orEmpty()}" }.hashCode().toString()

data class ListenBackState(
    val history: ListenBackHistory = ListenBackHistory(),
    /** The week's screen is open. */
    val open: Boolean = false,
    val preparing: Boolean = false,
    val playing: Boolean = false,
    val ended: Boolean = false,
    val failed: Boolean = false,
)

/**
 * The week's episode in the player. A Margin heard to its end, or passed with Next, without Keep is let go; one never
 * reached comes round again. Leaving the screen leaves it playing, as any episode does.
 */
class ListenBackSession(
    private val player: PlayerController,
    private val store: ListenBackStore,
    private val scope: CoroutineScope,
    private val render: suspend (List<String>) -> RenderedEpisode,
    private val now: () -> Instant = Instant::now,
) {
    private val mutable = MutableStateFlow(ListenBackState(store.load().pruned(now())))
    val state: StateFlow<ListenBackState> = mutable.asStateFlow()
    private var watch: Job? = null
    private var making: Job? = null

    private val history get() = mutable.value.history
    val currentId: String? get() = history.episode.getOrNull(history.position)
    private val loaded get() = player.state.value.itemId == PlayerController.EPISODE_ID

    private fun remember(history: ListenBackHistory) {
        mutable.value = mutable.value.copy(history = history)
        store.save(history)
    }

    private fun usable(ids: List<String>, stamp: String): Boolean {
        val madeAt = history.madeAt?.let { runCatching { Instant.parse(it) }.getOrNull() } ?: return false
        return history.episode == ids && history.stamp == stamp && history.path?.let { File(it).exists() } == true &&
            madeAt.isAfter(now().minusSeconds(7 * 86_400))
    }

    /** Opens [ids], carrying on where this same episode stopped, or making it first. */
    fun open(ids: List<String>, stamp: String) {
        if (ids.isEmpty()) return
        mutable.value = mutable.value.copy(open = true, ended = false, failed = false)
        if (usable(ids, stamp)) {
            if (history.heardAt != null) remember(history.copy(heardAt = null, position = 0, positionMs = 0))
            return play()
        }
        making?.cancel()
        mutable.value = mutable.value.copy(preparing = true)
        making = scope.launch {
            try {
                val made = render(ids)
                val old = history.path
                remember(history.copy(
                    episode = made.marginIds, position = 0, positionMs = 0, heardAt = null, path = made.path,
                    startsMs = made.chapters.map { it.startMs ?: 0 }, stamp = stamp, madeAt = now().toString(),
                ))
                if (old != null && old != made.path) File(old).delete()
                mutable.value = mutable.value.copy(preparing = false)
                play()
            } catch (error: CancellationException) {
                throw error
            } catch (error: Exception) {
                mutable.value = mutable.value.copy(preparing = false, failed = true)
            }
        }
    }

    fun play() {
        val path = history.path ?: return
        mutable.value = mutable.value.copy(ended = false)
        if (loaded && watch != null) return player.resume()
        stopWatching()
        val chapters = history.episode.zip(history.startsMs).map { (id, start) -> Chapter("lb-$id", "", startMs = start) }
        watch = scope.launch {
            // Nothing is read off the player until the episode is the thing loaded.
            // Already loaded (the screen was rebuilt): carry on where the player is, not where this last saw it.
            if (loaded) player.resume() else player.playEpisode(path, EPISODE_TITLE, chapters, history.positionMs)
            var seen = false
            player.state.collect { playerState ->
                if (playerState.itemId == PlayerController.EPISODE_ID) {
                    seen = true
                    heard(playerState)
                } else if (seen) {
                    mutable.value = mutable.value.copy(playing = false)
                    stopWatching()
                }
            }
        }
    }

    private fun chapterAt(positionMs: Long) = history.startsMs.indexOfLast { it <= positionMs }.coerceAtLeast(0)

    private fun heard(playerState: PlayerState) {
        if (mutable.value.ended) return
        mutable.value = mutable.value.copy(playing = playerState.playing)
        val at = playerState.positionMs
        val index = chapterAt(at)
        val played = at - history.positionMs in 0..(PLAYED_STEP_MS * playerState.speed).toLong()
        if (playerState.durationMs > 0 && at >= playerState.durationMs - 1_000 && played) {
            return finish(history.episode.drop(history.position))
        }
        var passed = history.passed
        if (played && index == history.position + 1) passed = passed + (history.episode[history.position] to now().toString())
        remember(history.copy(position = index, positionMs = at, passed = passed))
    }

    private fun finish(last: List<String>) {
        val time = now().toString()
        remember(history.copy(passed = history.passed + last.associateWith { time }, heardAt = time, positionMs = 0))
        mutable.value = mutable.value.copy(ended = true, playing = false)
        stopWatching()
        if (loaded) player.pause()
    }

    fun pause() {
        if (loaded) player.pause()
        mutable.value = mutable.value.copy(playing = false)
    }

    private fun goTo(position: Int, passed: Map<String, String>) {
        val at = history.startsMs.getOrElse(position) { 0 }
        // The new place is remembered first, so the jump is not read as having heard what was skipped.
        remember(history.copy(position = position, positionMs = at, passed = passed))
        if (loaded && watch != null) player.seekTo(at) else play()
    }

    fun next() {
        val id = currentId ?: return
        if (history.position + 1 < history.episode.size) goTo(history.position + 1, history.passed + (id to now().toString()))
        else finish(listOf(id))
    }

    fun previous() {
        if (history.position > 0) goTo(history.position - 1, history.passed)
    }

    fun toggleKeep() {
        val id = currentId ?: return
        remember(history.copy(kept = if (id in history.kept) history.kept - id else history.kept + (id to now().toString())))
    }

    fun close() {
        making?.cancel()
        mutable.value = mutable.value.copy(open = false, preparing = false)
    }

    private fun stopWatching() {
        val job = watch
        watch = null
        job?.cancel()
    }

    /** The kept Margins of this week, oldest first. */
    fun kept(margins: List<Margin>): List<Margin> =
        margins.filter { it.id in history.kept && it.id in history.episode }.sortedBy(::createdAt)
}
