package com.spokenmargins.player

import com.spokenmargins.contracts.*
import com.spokenmargins.contracts.fakes.*
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.test.*

/** The Swift core's real rules, answered on the calling thread so virtual time stays in charge. */
object RealRules : PlaybackRules {
    override suspend fun constants() = runBlocking { CoreRules.constants() }
    override suspend fun sentenceStart(text: String, offset: Int) = runBlocking { CoreRules.sentenceStart(text, offset) }
    override suspend fun interruptionStepBackMs(pausedMs: Long) = runBlocking { CoreRules.interruptionStepBackMs(pausedMs) }
    override suspend fun textSkip(text: String, offset: Int, unit: String, forward: Boolean) =
        runBlocking { CoreRules.textSkip(text, offset, unit, forward) }
    override suspend fun sleepPhase(remainingMs: Long?, chapter: Int?, chapterStartsMs: List<Long>, positionMs: Long) =
        runBlocking { CoreRules.sleepPhase(remainingMs, chapter, chapterStartsMs, positionMs) }
}

/** A transport whose clock moves only while it is playing. Narration reads one character every 100 ms. */
class FakeTransport(private val clock: () -> Long) : SourceTransport {
    override var listener: SourceTransport.Listener? = null
    var source: Source? = null
    var playing = false
    var rate = 1f
    var loudness = 1f
    private var base = 0L
    private var since = 0L

    override val positionMs: Long
        get() = (base + if (playing) clock() - since else 0).coerceAtMost(durationMs.takeIf { it > 0 } ?: Long.MAX_VALUE)
    override val durationMs: Long
        get() = when (val s = source) {
            is Source.Recording -> s.durationMs
            is Source.Narrated -> s.text.length * 100L
            null -> 0
        }
    override val buffering = false
    override val spoken: IntRange?
        get() = (source as? Source.Narrated)?.let { val at = (positionMs / 100).toInt(); at until (at + 1).coerceAtMost(it.text.length) }

    override fun load(source: Source, positionMs: Long) {
        this.source = source
        playing = false
        base = if (source is Source.Narrated) source.charStart * 100L else positionMs
    }
    override fun stop() { source = null; playing = false; base = 0 }
    override fun play() { if (!playing) { since = clock(); playing = true } }
    override fun pause() { base = positionMs; playing = false }
    override fun seekTo(positionMs: Long) { base = positionMs; since = clock() }
    override fun seekToChar(charStart: Int) = seekTo(charStart * 100L)
    override fun msOfChar(charStart: Int) = charStart * 100L
    override fun setSpeed(speed: Float) { rate = speed }
    override fun setVolume(volume: Float) { loudness = volume }
    override fun release() = Unit
}

/** Each sound lasts two seconds. */
class FakeVoice : MarginVoice {
    val heard = mutableListOf<MarginSound>()
    var paused = false
    override suspend fun play(sound: MarginSound, speed: Float) {
        heard += sound
        paused = false
        var left = 2_000L
        while (left > 0) {
            delay(100)
            if (!paused) left -= 100
        }
    }
    override fun pause() { paused = true }
    override fun resume() { paused = false }
}

class FakeFocus : AudioFocus {
    var allow = true
    var requests = 0
    override fun request(): Boolean { requests++; return allow }
    override fun abandon() = Unit
    var share = Share.Alone
    override fun share(share: Share) { this.share = share }
}

class MemoryStore : PlaceStore {
    val places = mutableMapOf<String, SavedPlace>()
    override fun place(itemId: String) = places[itemId]
    override fun savePlace(itemId: String, place: SavedPlace) { places[itemId] = place }
    override var lastItemId: String? = null
    override var queue: List<String> = emptyList()
    override var speed: Float? = null
}

/** The sample Library, with text that can be slow to read. */
class SlowLibrary(private val inner: FakeLibrary = FakeLibrary()) : LibraryRepository by inner {
    var textDelay = 0L
    override val items = inner.items
    override suspend fun text(itemId: String): ItemText? {
        delay(textDelay)
        return inner.text(itemId)
    }
}

class Rig(private val test: TestScope, val store: MemoryStore = MemoryStore()) {
    val library = SlowLibrary()
    val margins = FakeMargins().apply { all.value = emptyList() }
    val settings = FakeSettings()
    val transport = FakeTransport { test.testScheduler.currentTime }
    val voice = FakeVoice()
    val focus = FakeFocus()
    val scope = CoroutineScope(StandardTestDispatcher(test.testScheduler) + Job())
    var downloaded: String? = null
    val preferences = MutableStateFlow(PlayerPreferences())
    var warnings = 0
    val recorder = FakeRecorder()
    val marks = mutableListOf<String>()
    val engine = PlaybackEngine(scope, library, margins, settings, transport, voice, focus, store, RealRules,
        { downloaded }, { test.testScheduler.currentTime }, preferences, { warnings++ }, recorder,
        { id, _ -> marks += id })

    val state get() = engine.state.value
    fun pass(ms: Long) {
        test.testScheduler.advanceTimeBy(ms)
        test.testScheduler.runCurrent()
    }
}

/** A recording margin of the listener's own at [ms]. */
fun own(ms: Long, id: String = "own", item: String = Samples.episode.id) =
    Margin(id, item, place = MarginPlace(mediaTimeMs = ms), createdAt = "2026-12-24T10:00:00Z", audioPath = "/m/$id.m4a", heard = true)

fun rigTest(store: MemoryStore = MemoryStore(), body: suspend Rig.() -> Unit) = runTest {
    val rig = Rig(this, store)
    try {
        rig.body()
    } finally {
        rig.scope.cancel()
    }
}
