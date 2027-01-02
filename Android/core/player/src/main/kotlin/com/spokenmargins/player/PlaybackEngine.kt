package com.spokenmargins.player

import com.spokenmargins.contracts.*
import kotlinx.coroutines.*
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.*
import java.net.URI
import kotlin.math.roundToInt

/** What the engine is doing. It is in exactly one of these, and each says by itself what happens next. */
sealed interface Mode {
    data object Paused : Mode
    data object Playing : Mode

    /** A call or another app took the audio for a while; the source carries on when it is given back. */
    data class Interrupted(val sinceMs: Long) : Mode

    /** A Margin is being heard. [then] is [Playing] or [Paused]. [automatic] when playback reached it by itself. */
    data class InMargin(
        val id: String, val then: Mode, val automatic: Boolean, val voicePaused: Boolean = false,
        /** The system paused the voice, so it carries on when the audio is given back. */
        val interrupted: Boolean = false,
        /** Set when what is heard is a footnote the listener asked for, and not a Margin. */
        val note: String? = null,
    ) : Mode

    /** The listener is making a Margin at [positionMs] / [charStart]. */
    data class Capturing(val then: Mode, val positionMs: Long, val charStart: Int?) : Mode
}

private sealed interface SleepTimer {
    data class Until(val atMs: Long) : SleepTimer
    data class EndOfChapter(val chapter: Int) : SleepTimer
    data object EndOfItem : SleepTimer
}

/**
 * "Hear them first": the Margins still to come, the one playback is running up to, and the listener's own place, which
 * stays the saved one until the review is over.
 */
private data class Review(val queue: List<Margin>, val back: MarginPlace, val thenContinue: Boolean, val target: Margin? = null)

private class Loaded(
    val item: LibraryItem, val text: ItemText?, var chapters: List<Chapter>,
    /** A file made to be heard once: not in the Library, and nothing about it is remembered. */
    val episode: Boolean = false,
) {
    var margins: List<Margin> = emptyList()

    /** Margins at or before this place (milliseconds, or UTF-16 offset for text) have had their turn. */
    var passed: Long = -1
    var markedFinished = item.finished

    /** The Library's session being listened to, and the place in it last told or read. */
    var sessionId: String? = null
    var kept: Long? = null

    fun placeOf(margin: Margin): Long? = if (text == null) margin.place.mediaTimeMs else margin.place.charStart?.toLong()
}

/**
 * The one playback state machine. Screens, the notification, headphones and Android Auto all come through here.
 * Everything runs on [scope]'s single thread.
 */
class PlaybackEngine(
    private val scope: CoroutineScope,
    private val library: LibraryRepository,
    private val margins: MarginsRepository,
    private val settings: SettingsRepository,
    private val transport: SourceTransport,
    private val voice: MarginVoice,
    private val focus: AudioFocus,
    private val store: PlaceStore,
    private val rules: PlaybackRules,
    /** The Library's own record of where the listener is. Without it, or when it can't be read, [store] answers. */
    private val places: ListeningPlaces? = null,
    private val now: () -> Long = System::currentTimeMillis,
    preferences: Flow<PlayerPreferences> = flowOf(PlayerPreferences()),
    private val sleepWarning: SleepWarning = SleepWarning {},
    /** For a Margin started from the headphones. Without them a double press only skips. */
    private val recorder: MarginRecorder? = null,
    private val marker: PlaceMarker? = null,
    /** Android opens the microphone only for an app that is on screen. */
    private val inFront: () -> Boolean = { true },
    private val notes: NoteReader? = null,
) : PlayerController {
    private val mutableState = MutableStateFlow(PlayerState(queue = store.queue, speed = store.speed ?: 1f))
    override val state: StateFlow<PlayerState> = mutableState

    var mode: Mode = Mode.Paused
        private set
    var current = AppSettings()
        private set

    private var loaded: Loaded? = null

    /** Places on their way to the Library, written one at a time in the order they were reached. */
    private val saves = Channel<suspend () -> Unit>(Channel.UNLIMITED)

    /** Set while an item is being read, saying whether it should play once it is. */
    private var pending: Boolean? = null
    private var sleep: SleepTimer? = null
    private var warned = false
    private var preferred = PlayerPreferences()
    private var mixing = false
    private var lowering = false
    private var voiceLevel = 1f
    private var fade = 1f

    /** While a Margin started from the headphones is being recorded. */
    private var headsetRecording = false
    private var headsetJob: Job? = null
    private var speed = store.speed ?: 1f
    private var loadGeneration = 0
    private var loading: Job? = null
    private var review: Review? = null

    /** The item was heard to its end and Margins left there are having their turn. */
    private var finishing = false

    /** The source gave up, and is loaded again before it next plays. */
    private var broken = false

    /** The footnote offered, and the narration's clock when it was. */
    private var offered: Pair<String, Long>? = null

    /** Margins "Listen without them" goes past, for as long as the item stays loaded. */
    private var skipped = emptySet<String>()
    private var marginsJob: Job? = null
    private var voiceJob: Job? = null

    /** Margins reached at the same spot, still to be heard after the one playing. */
    private var waiting = emptyList<Margin>()
    private var ticker: Job? = null
    private var savedAtMs = 0L
    private var arrived: Pair<String, Long>? = null
    private var notice: String? = null

    /** The stand-in the listener has said OK to, until the chosen voice reads again or they choose another. */
    private var standInSeen: VoiceNow? = null
    private var error: String? = null

    init {
        scope.launch {
            for (save in saves) try {
                save()
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (unsaved: Exception) {
                // [store] has the place; the next save tries the Library again.
            }
        }
        transport.listener = object : SourceTransport.Listener {
            override fun onEnded() { scope.launch { reachedEnd() } }
            override fun onError(message: String) {
                error = message
                broken = true
                transport.pause() // what was already rendered must not go on sounding
                if (mode == Mode.Playing) become(Mode.Paused) else publish()
                savePlace()
            }
            override fun onCue(label: String) {
                if (notes == null) return
                offered = label to transport.positionMs
                publish()
            }
            override fun onChanged() = publish()
        }
        scope.launch {
            var default: Float? = null
            settings.settings.collect {
                current = it
                // Choosing a new default in Settings replaces the speed last picked in the player.
                if (default != null && default != it.defaultSpeed) store.speed = null
                default = it.defaultSpeed
                if (store.speed == null) applySpeed(it.defaultSpeed) else publish()
            }
        }
        scope.launch {
            preferences.collect {
                preferred = it
                if (!it.offerMix && mixing) setMix(false) else publish()
            }
        }
    }

    /** Brings back what was loaded when the app was last open, paused, taking no audio focus. */
    suspend fun restore() {
        // A second caller must not go on before the item is there.
        while (loading?.isActive == true) loading?.join()
        val id = store.lastItemId ?: return
        if (loaded != null) return
        attempt("Where you were couldn't be brought back.") {
            if (library.item(id).first() == null) store.lastItemId = null
            else load(id, at = null, startPlaying = false)
        }
    }

    override fun close() {
        if (mode is Mode.Capturing) return
        loadGeneration++ // a load still reading must not bring the item back
        pending = null
        stopVoice()
        savePlace()
        review = null
        finishing = false
        broken = false
        offered = null
        skipped = emptySet()
        transport.stop()
        focus.abandon()
        marginsJob?.cancel()
        loaded = null
        arrived = null
        error = null
        setTimer(null)
        endMix()
        store.lastItemId = null
        become(Mode.Paused)
    }

    override suspend fun play(itemId: String, at: MarginPlace?) {
        if (mode is Mode.Capturing) return
        val there = loaded
        if (there?.item?.id != itemId) return load(itemId, at, startPlaying = true)
        pending = null
        endMargin()
        abandonReview()
        if (at != null) jump(there, at.mediaTimeMs, at.charStart)
        else if (atEnd()) jump(there, 0, 0)
        start()
    }

    override suspend fun playEpisode(path: String, title: String, chapters: List<Chapter>, at: Long) {
        if (mode is Mode.Capturing) return
        loadGeneration++ // a load still reading must not take over from this
        pending = null
        savePlace()
        review = null
        endMargin()
        become(Mode.Paused)
        marginsJob?.cancel()
        val item = LibraryItem(PlayerController.EPISODE_ID, title, "audio", mediaURL = path)
        loaded = Loaded(item, null, chapters.sortedBy { it.startMs }, episode = true)
        finishing = false
        broken = false
        offered = null
        error = null
        arrived = null
        if (sleep is SleepTimer.EndOfChapter) setTimer(null)
        transport.load(Source.Recording(item.id, path, 0), at)
        endMix()
        transport.setSpeed(speed)
        setFade(1f)
        start()
    }

    override suspend fun localAudio(itemId: String): String? =
        library.item(itemId).first()?.let { it.downloadPath ?: it.mediaURL?.let(::filePath) }

    /** An audiobook's address is a file: URL; other files are plain paths. */
    private fun filePath(url: String) = when {
        url.startsWith("/") -> url
        url.startsWith("file:") -> runCatching { URI(url).path }.getOrNull()
        else -> null
    }

    /** Read in the player's own scope: a screen that goes away must not leave the load half done. */
    private suspend fun load(itemId: String, at: MarginPlace?, startPlaying: Boolean) {
        val read = scope.async(start = CoroutineStart.UNDISPATCHED) { read(itemId, at, startPlaying) }
        loading = read
        read.await()
    }

    private suspend fun read(itemId: String, at: MarginPlace?, startPlaying: Boolean) {
        val generation = ++loadGeneration
        pending = startPlaying
        var item: LibraryItem? = null
        var text: ItemText? = null
        var chapters = emptyList<Chapter>()
        var kept: ListeningPlace? = null
        try {
            item = library.item(itemId).first()
            if (item?.kind == ItemKind.Text) text = library.text(itemId)
            if (item != null) {
                chapters = library.chapters(itemId)
                kept = places?.let { places -> runCatching { places.place(itemId) }.getOrNull() }
            }
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (unreadable: Exception) {
            item = null
        }
        val constants = rules.constants()
        if (generation != loadGeneration) return // a newer play() took over while this one was reading
        val start = pending == true
        pending = null
        if (item == null || (item.kind == ItemKind.Text && text == null) ||
            (item.kind != ItemKind.Text && item.downloadPath == null && item.mediaURL == null)
        ) {
            error = "This item can't be played."
            return publish()
        }
        savePlace()
        review = null
        endMargin()
        become(Mode.Paused)
        if (itemId != loaded?.item?.id) {
            endMix()
            skipped = emptySet()
            standInSeen = null
        }
        finishing = false
        broken = false
        offered = null
        val next = Loaded(item, text, chapters)
        val saved = kept?.let { SavedPlace(it.mediaTimeMs ?: 0, it.charStart, finished = it.finished) }
            ?: store.place(itemId)?.takeUnless { it.atEnd(constants.atEndPercent) }
        next.sessionId = kept?.sessionId
        loaded = next
        error = null
        arrived = null
        if (sleep is SleepTimer.EndOfChapter) setTimer(null)
        store.lastItemId = itemId
        setStoredQueue(store.queue - itemId)
        if (text == null) {
            val position = at?.mediaTimeMs ?: saved?.positionMs ?: 0
            transport.load(Source.Recording(itemId, item.downloadPath ?: item.mediaURL!!, item.durationMs ?: 0), position)
            next.passed = position - 1
            next.kept = position
        } else {
            val char = (at?.charStart ?: saved?.charStart ?: 0).coerceIn(0, text.text.length)
            transport.load(Source.Narrated(itemId, text.text, char), 0)
            next.passed = char - 1L
            next.kept = char.toLong()
        }
        transport.setSpeed(speed)
        setFade(1f)
        marginsJob?.cancel()
        marginsJob = scope.launch {
            margins.forItem(itemId).catch { notice = "This item's Margins couldn't be read." }.collect { next.margins = it }
        }
        if (start) start() else publish()
    }

    override fun resume() {
        // A headset sends Play right after choosing an item: that item starts, not the one it replaces.
        if (pending != null) {
            pending = true
            return
        }
        when (val at = mode) {
            is Mode.InMargin -> if (at.voicePaused && focus.request()) {
                voice.resume()
                become(at.copy(voicePaused = false, interrupted = false))
            }
            is Mode.Capturing, Mode.Playing -> Unit
            else -> {
                val there = loaded ?: return
                if (atEnd()) jump(there, 0, 0)
                start()
            }
        }
    }

    private fun start() {
        if (loaded == null) return
        if (!focus.request()) {
            error = "Android didn't allow playback. Open Spoken Margins and press Play."
            return become(Mode.Paused)
        }
        error = null
        if (broken) reload()
        transport.play()
        become(Mode.Playing)
    }

    /** Loads a source that failed again, where it stands now. */
    private fun reload() {
        val there = loaded ?: return
        broken = false
        val id = there.item.id
        val text = there.text?.text
        if (text == null) {
            val uri = if (there.episode) there.item.mediaURL!! else there.item.downloadPath ?: there.item.mediaURL!!
            transport.load(Source.Recording(id, uri, there.item.durationMs ?: 0), transport.positionMs)
        } else transport.load(Source.Narrated(id, text, transport.spoken?.first ?: there.kept?.toInt() ?: 0), 0)
        transport.setSpeed(speed)
        setFade(fade)
    }

    override fun pause() {
        if (pending != null) pending = false
        when (val at = mode) {
            is Mode.InMargin -> {
                voice.pause()
                become(at.copy(voicePaused = true, interrupted = false))
            }
            is Mode.Capturing -> Unit
            else -> {
                transport.pause()
                become(Mode.Paused)
                savePlace()
            }
        }
    }

    override fun seekTo(positionMs: Long) {
        val there = loaded ?: return
        if (mode is Mode.Capturing) return
        moved()
        leaveMargin()
        val end = transport.durationMs.takeIf { it > 0 } ?: Long.MAX_VALUE
        val target = positionMs.coerceIn(0, end)
        transport.seekTo(target)
        there.passed = if (there.text == null) target - 1 else (transport.spoken?.first?.toLong() ?: 0) - 1
        arrived = null
        publish()
        savePlace()
    }

    override fun seekToChar(charStart: Int) {
        val there = loaded?.takeIf { it.text != null } ?: return
        if (mode is Mode.Capturing) return
        moved()
        leaveMargin()
        jump(there, null, charStart)
        publish()
        savePlace()
    }

    /** The listener moved: here is the place now, and what waited on the old one is dropped. */
    private fun moved() {
        review = null
        finishing = false
        offered = null
    }

    private fun jump(there: Loaded, timeMs: Long?, charStart: Int?) {
        if (there.text == null) {
            val target = (timeMs ?: return).coerceAtLeast(0)
            transport.seekTo(target)
            there.passed = target - 1
        } else {
            val target = charStart ?: return
            transport.seekToChar(target)
            there.passed = target - 1L
        }
        arrived = null
    }

    override fun skip(deltaMs: Long) = seekTo(transport.positionMs + deltaMs)

    override fun skipForward() = skipByChoice(forward = true)
    override fun skipBack() = skipByChoice(forward = false)

    private fun skipByChoice(forward: Boolean) {
        val there = loaded ?: return
        val text = there.text?.text
        if (text == null) {
            val seconds = if (forward) current.skipForwardSeconds else -current.skipBackSeconds
            return skip(seconds * 1_000L)
        }
        scope.launch {
            val target = rules.textSkip(text, transport.spoken?.first ?: 0, preferred.skipUnit, forward)
            if (loaded !== there) return@launch
            // Skipping past the last sentence finishes the item, as hearing it does.
            if (target >= text.length) ended() else seekToChar(target)
        }
    }

    // Mixing with other audio

    override fun setMix(on: Boolean) {
        if (on && !preferred.offerMix) return
        mixing = on
        if (!on) lowering = false
        applyShare()
    }

    override fun setLowerOtherAudio(on: Boolean) {
        if (!mixing) return
        lowering = on
        applyShare()
    }

    override fun setVoiceLevel(level: Float) {
        voiceLevel = level.coerceIn(0f, 1f)
        setFade(fade)
        publish()
    }

    private fun applyShare() {
        focus.share(if (!mixing) Share.Alone else if (lowering) Share.MixAndLower else Share.Mix)
        setFade(fade)
        if (mode == Mode.Playing && !focus.request()) pause()
        publish()
    }

    private fun endMix() {
        if (!mixing) return
        mixing = false
        lowering = false
        focus.share(Share.Alone)
    }

    /** The voice's volume: the level chosen while mixing, lowered further as a sleep timer runs out. */
    private fun setFade(value: Float) {
        fade = value
        transport.setVolume(value * if (mixing) voiceLevel else 1f)
    }

    // The headphones

    val recordingFromHeadphones: Boolean get() = headsetRecording

    /** A double press, which reaches Android as "next". What it does is the listener's choice in Settings. */
    fun onHeadphoneDoublePress() {
        val there = loaded
        when {
            headsetRecording -> finishHeadsetMargin()
            current.headphoneDoublePressAddsMargin && recorder != null && there != null && !there.episode -> startHeadsetMargin()
            preferred.doublePressMarks && marker != null && there != null -> placeNow()?.let { (itemId, place) ->
                scope.launch {
                    attempt("That spot couldn't be marked.") { marker.mark(itemId, place) }
                }
            }
            else -> skipForward()
        }
    }

    /**
     * The recorder is given the place with the start, so that it saves the Margin and carries playback on however the
     * recording ends: a press, "stop margin", a call or unplugged headphones. Here only the flag is kept.
     */
    private fun startHeadsetMargin() {
        val recorder = recorder ?: return
        if (headsetJob?.isActive == true || mode is Mode.Capturing) return
        if (!inFront()) {
            notice = OPEN_TO_RECORD
            return publish()
        }
        headsetJob = scope.launch {
            val itemId = loaded?.item?.id ?: return@launch
            val place = beginCapture()
            headsetRecording = true
            try {
                recorder.start(MarginDraft(itemId, place))
                recorder.state.first { !it.recording }
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (refused: Exception) {
                notice = OPEN_TO_RECORD
                cancelCapture()
            } finally {
                headsetRecording = false
            }
        }
    }

    /** Any headphone press while recording asks the recorder to end the Margin and save it. */
    fun finishHeadsetMargin() {
        val recorder = recorder ?: return
        if (!headsetRecording) return
        scope.launch { attempt("That Margin couldn't be saved yet. It is kept for the next launch.") { recorder.finish() } }
    }

    override fun nextChapter() = withChapters { starts -> starts.firstOrNull { it > transport.positionMs + 500 }?.let(::seekTo) }

    // As a music player does: back to this chapter's start, or to the one before when already near it.
    override fun previousChapter() = withChapters { starts ->
        if (starts.isNotEmpty()) seekTo(starts.lastOrNull { it < transport.positionMs - 3_000 } ?: 0)
    }

    /** Reads the chapters again first: a Listening Map can be built or pasted while the item is playing. */
    private fun withChapters(act: (List<Long>) -> Unit) {
        val there = loaded ?: return
        scope.launch {
            var chapters = there.chapters
            if (!there.episode) attempt("The chapters couldn't be read.") { chapters = library.chapters(there.item.id) }
            if (loaded !== there) return@launch
            there.chapters = chapters
            act(chapterStarts())
        }
    }

    private fun chapterStarts(): List<Long> {
        val there = loaded ?: return emptyList()
        return there.chapters.mapNotNull { chapter ->
            if (there.text == null) chapter.startMs else chapter.charStart?.let(transport::msOfChar)
        }.sorted()
    }

    override fun setSpeed(speed: Float) {
        val stepped = stepped(speed)
        store.speed = stepped
        applySpeed(stepped)
    }

    private fun stepped(value: Float) = ((value * 4).roundToInt() / 4f).coerceIn(MIN_SPEED, MAX_SPEED)

    private fun applySpeed(value: Float) {
        speed = stepped(value)
        transport.setSpeed(speed)
        publish()
    }

    // Margins

    override fun playMargin(marginId: String) {
        if (mode is Mode.Capturing) return
        scope.launch {
            var margin: Margin? = null
            attempt("That Margin couldn't be played.") { margin = margins.all.first().find { it.id == marginId } }
            val found = margin ?: return@launch
            if (mode is Mode.Capturing) return@launch
            val then = after(mode)
            stopVoice()
            transport.pause()
            abandonReview()
            finishing = false
            waiting = emptyList()
            hear(listOf(found), then, automatic = false)
        }
    }

    override suspend fun reviewMargins(itemId: String, marginIds: List<String>, thenContinue: Boolean) {
        if (mode is Mode.Capturing) return
        if (loaded?.item?.id != itemId) load(itemId, at = null, startPlaying = false)
        val there = loaded?.takeIf { it.item.id == itemId } ?: return
        var all = emptyList<Margin>()
        attempt("This item's Margins couldn't be read.") { all = margins.forItem(itemId).first() }
        if (loaded !== there || mode is Mode.Capturing) return
        there.margins = all
        endMargin()
        savePlace()
        transport.pause()
        become(Mode.Paused)
        finishing = false
        val chosen = marginIds.mapNotNull { id -> all.find { it.id == id && there.placeOf(it) != null } }
        if (chosen.isEmpty()) return if (thenContinue) start() else publish()
        val back = review?.back ?: if (there.text == null) MarginPlace(mediaTimeMs = transport.positionMs)
        else MarginPlace(charStart = transport.spoken?.first ?: store.place(itemId)?.charStart ?: 0)
        review = Review(chosen, back, thenContinue)
        nextInReview(there)
    }

    override suspend fun playWithout(itemId: String, marginIds: List<String>) {
        if (mode is Mode.Capturing) return
        play(itemId)
        if (loaded?.item?.id == itemId) skipped = marginIds.toSet()
    }

    /** Goes to the run-up of the next Margin, or back to the listener's place when there are no more. */
    private suspend fun nextInReview(there: Loaded) {
        val now = review ?: return
        val margin = now.queue.firstOrNull()
        if (margin == null) {
            abandonReview()
            return if (now.thenContinue) start() else publish()
        }
        val leadInMs = rules.constants().reviewLeadInMs
        val text = there.text?.text
        // In text the run-up is as many characters as are read in that time, from the start of their sentence.
        val start = text?.let {
            rules.sentenceStart(it, (there.placeOf(margin)!!.toInt() - (leadInMs / NarrationTimeline.MS_PER_CHAR).toInt()).coerceAtLeast(0))
        }
        if (loaded !== there || review !== now || mode is Mode.Capturing) return
        jump(there, there.placeOf(margin)!! - leadInMs, start)
        review = now.copy(queue = now.queue.drop(1), target = margin)
        start()
    }

    /** Ends a review, putting playback back at the listener's own place. */
    private fun abandonReview() {
        val over = review ?: return
        review = null
        loaded?.let { jump(it, over.back.mediaTimeMs, over.back.charStart) }
    }

    private fun reachedInReview(margin: Margin) {
        transport.pause()
        review = review?.copy(target = null)
        become(Mode.InMargin(margin.id, Mode.Playing, automatic = true))
        hear(listOf(margin), Mode.Playing, automatic = true)
    }

    override fun stopMargin() {
        val at = mode as? Mode.InMargin ?: return
        stopVoice()
        if (at.note != null) return finishMargin(at.then)
        // Skipping one that started by itself goes on to the next one there, or plays on; stopping one the listener
        // asked for leaves the source paused.
        val rest = waiting
        waiting = emptyList()
        if (at.automatic && rest.isNotEmpty()) hear(rest, at.then, automatic = true)
        else finishMargin(if (at.automatic) at.then else Mode.Paused)
    }

    /** Ends a Margin in progress without starting the source. */
    private fun endMargin() {
        if (mode !is Mode.InMargin) return
        stopVoice()
        become(Mode.Paused)
    }

    /** Ends a Margin in progress because the listener moved: the source does what it was going to. */
    private fun leaveMargin() {
        val at = mode as? Mode.InMargin ?: return
        stopVoice()
        waiting = emptyList()
        // A Margin the listener paused leaves the source paused too.
        finishMargin(if (at.voicePaused && !at.interrupted) Mode.Paused else at.then)
    }

    private fun stopVoice() {
        voiceJob?.cancel()
        voiceJob = null
    }

    private fun hear(queue: List<Margin>, then: Mode, automatic: Boolean) {
        if (!focus.request()) return finishMargin(Mode.Paused)
        voiceJob = scope.launch {
            val constants = rules.constants()
            for ((index, margin) in queue.withIndex()) {
                waiting = queue.drop(index + 1)
                become(Mode.InMargin(margin.id, then, automatic))
                try {
                    voice.play(sound(margin), speed)
                    if (margin.senderName != null && !margin.heard) margins.markHeard(margin.id)
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (failed: Exception) {
                    notice = "That Margin couldn't be played."
                }
            }
            voiceJob = null
            finishMargin(then)
        }
    }

    private fun sound(margin: Margin): MarginSound {
        val written = margin.audioPath == null
        val speech = margin.text?.takeIf { written }?.let { words -> margin.senderName?.let { "$it wrote: $words" } ?: words }
        return MarginSound(chime = margin.senderName != null, audioPath = margin.audioPath, speech = speech)
    }

    private fun finishMargin(then: Mode) {
        val there = loaded
        if (finishing) {
            finishing = false
            if (then == Mode.Playing) {
                become(Mode.Paused)
                scope.launch { ended() }
                return
            }
        }
        // In a review each Margin leads on to the next one.
        if (review != null && review?.target == null && there != null && then == Mode.Playing) {
            become(Mode.Paused)
            scope.launch { nextInReview(there) }
        } else if (then == Mode.Playing) start() else become(Mode.Paused)
    }

    private fun after(mode: Mode): Mode = when (mode) {
        Mode.Playing, is Mode.Interrupted -> Mode.Playing
        is Mode.InMargin -> mode.then
        is Mode.Capturing -> mode.then
        Mode.Paused -> Mode.Paused
    }

    /** Gives a turn to the Margins playback has just reached. */
    private fun cross(there: Loaded) {
        val place = if (there.text == null) transport.positionMs else transport.spoken?.first?.toLong() ?: return
        if (place <= there.passed) return
        review?.let { going ->
            there.passed = place
            val target = going.target ?: return
            if (there.placeOf(target)?.let { it <= place } == true) reachedInReview(target)
            return
        }
        val reached = there.margins
            .filter { it.id !in skipped }
            .filter { there.placeOf(it)?.let { at -> at > there.passed && at <= place } == true }
            .sortedWith(compareBy({ there.placeOf(it) }, { it.createdAt }))
        there.passed = place
        val spoken = reached.filter { it.senderName != null || it.audioPath != null }
        // The listener's own written words are shown, not read out to them.
        reached.lastOrNull { it.senderName == null && it.audioPath == null }?.let { arrived = it.id to transport.positionMs }
        if (spoken.isNotEmpty()) {
            transport.pause()
            become(Mode.InMargin(spoken.first().id, Mode.Playing, automatic = true))
            hear(spoken, Mode.Playing, automatic = true)
        }
    }

    /** The last thing was said: Margins not reached on the way get their turn before the item is finished. */
    private suspend fun reachedEnd() {
        val there = loaded ?: return
        if (finishing || mode is Mode.InMargin) return // the end was already told
        if (review == null && mode == Mode.Playing) {
            val left = there.margins
                .filter { it.id !in skipped && (there.placeOf(it) ?: return@filter false) > there.passed }
                .sortedWith(compareBy({ there.placeOf(it) }, { it.createdAt }))
            there.passed = Long.MAX_VALUE
            val spoken = left.filter { it.senderName != null || it.audioPath != null }
            left.lastOrNull { it.senderName == null && it.audioPath == null }?.let { arrived = it.id to transport.positionMs }
            if (spoken.isNotEmpty()) {
                finishing = true
                transport.pause()
                become(Mode.InMargin(spoken.first().id, Mode.Playing, automatic = true))
                return hear(spoken, Mode.Playing, automatic = true)
            }
        }
        ended()
    }

    // Footnotes

    override fun hearNote() {
        val reader = notes ?: return
        val label = offered?.first ?: return
        val text = loaded?.text?.text ?: return
        if (mode != Mode.Playing && mode != Mode.Paused) return
        if (!focus.request()) return
        val then = mode
        transport.pause()
        become(Mode.InMargin("", then, automatic = false, note = label))
        voiceJob = scope.launch {
            attempt("That note couldn't be read.") {
                val files = reader.render(text, label)
                check(files.isNotEmpty())
                for (file in files) voice.play(MarginSound(chime = false, audioPath = file, speech = null), speed)
                reader.heard(text, label)
            }
            voiceJob = null
            finishMargin((mode as? Mode.InMargin)?.then ?: then)
        }
    }

    override fun stopNote() {
        if ((mode as? Mode.InMargin)?.note != null) stopMargin()
    }

    /** Something outside the player failed. The listener is told, and nothing crashes. */
    private suspend fun attempt(sorry: String, work: suspend () -> Unit) {
        try {
            work()
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (failed: Exception) {
            notice = sorry
            publish()
        }
    }

    /** What is playing and where, without pausing it. Null when nothing is loaded. */
    fun placeNow(): Pair<String, MarginPlace>? {
        val there = loaded?.takeUnless { it.episode } ?: return null
        val at = mode as? Mode.Capturing
        val positionMs = at?.positionMs ?: transport.positionMs
        val charStart = if (there.text == null) null else at?.charStart ?: transport.spoken?.first ?: 0
        return there.item.id to placeAt(there, positionMs, charStart)
    }

    // Making a Margin

    override suspend fun beginCapture(): MarginPlace {
        val there = loaded?.takeUnless { it.episode } ?: return MarginPlace()
        (mode as? Mode.Capturing)?.let { return placeAt(there, it.positionMs, it.charStart) }
        val then = after(mode)
        stopVoice()
        finishing = false
        transport.pause()
        val at = Mode.Capturing(then, transport.positionMs, if (there.text == null) null else transport.spoken?.first ?: 0)
        val place = placeAt(there, at.positionMs, at.charStart)
        become(at)
        savePlace()
        return place
    }

    private fun placeAt(there: Loaded, positionMs: Long, charStart: Int?): MarginPlace {
        val text = there.text?.text ?: return MarginPlace(mediaTimeMs = positionMs)
        val start = (charStart ?: 0).coerceIn(0, text.length)
        val end = (transport.spoken?.takeIf { it.first == start }?.last?.plus(1) ?: (start + 1)).coerceIn(start, text.length)
        return MarginPlace(charStart = start, charEnd = end, quote = text.substring(start, end).trim().ifEmpty { null })
    }

    override suspend fun endCapture() {
        val at = mode as? Mode.Capturing ?: return
        val there = loaded ?: return become(Mode.Paused)
        // Step back so the end of the thought is heard again. The Margin keeps the place it was made at.
        if (there.text == null) {
            transport.seekTo((at.positionMs - rules.constants().mediaStepBackMs).coerceAtLeast(0))
            there.passed = at.positionMs
        } else if (at.charStart != null) {
            transport.seekToChar(rules.sentenceStart(there.text.text, at.charStart))
            there.passed = at.charStart.toLong()
        }
        if (mode !== at) return
        finishCapture(at.then)
    }

    override suspend fun cancelCapture() {
        val at = mode as? Mode.Capturing ?: return
        finishCapture(at.then)
    }

    private fun finishCapture(then: Mode) {
        if (sleep.let { it is SleepTimer.Until && it.atMs <= now() }) {
            expire() // the timer ran out while the listener was speaking
            become(Mode.Paused)
        } else if (then == Mode.Playing) start() else become(Mode.Paused)
    }

    // The system

    /** Another app or a call has the audio. [transient] when it will be given back. */
    fun onFocusLost(transient: Boolean) {
        when (val at = mode) {
            Mode.Playing -> {
                transport.pause()
                become(if (transient) Mode.Interrupted(now()) else Mode.Paused)
                savePlace()
            }
            is Mode.Interrupted -> if (!transient) become(Mode.Paused)
            is Mode.InMargin -> if (!at.voicePaused) {
                voice.pause()
                become(at.copy(voicePaused = true, interrupted = transient))
            } else if (!transient) become(at.copy(interrupted = false))
            else -> Unit
        }
    }

    fun onFocusGained() {
        (mode as? Mode.InMargin)?.takeIf { it.interrupted }?.let { return resume() }
        val at = mode as? Mode.Interrupted ?: return
        scope.launch {
            val there = loaded ?: return@launch
            val back = rules.interruptionStepBackMs(now() - at.sinceMs)
            if (mode !== at) return@launch // the listener pressed something while the rule was being read
            if (back > 0) {
                if (there.text == null) transport.seekTo((transport.positionMs - back).coerceAtLeast(0))
                else transport.spoken?.first?.let { transport.seekToChar(rules.sentenceStart(there.text.text, it)) }
            }
            if (mode === at) start()
        }
    }

    /** Headphones were unplugged or a Bluetooth device left. Nothing resumes by itself after this. */
    fun onBecomingNoisy() {
        pause()
        (mode as? Mode.InMargin)?.let { become(it.copy(interrupted = false)) }
    }

    // The queue

    override fun setQueue(itemIds: List<String>) {
        setStoredQueue(itemIds.distinct() - listOfNotNull(loaded?.item?.id).toSet())
        publish()
    }

    private fun setStoredQueue(ids: List<String>) {
        store.queue = ids
    }

    private suspend fun ended() {
        val there = loaded ?: return
        // A Margin past the last thing said still gets its turn.
        review?.target?.let { return reachedInReview(it) }
        val timer = sleep
        transport.pause()
        become(Mode.Paused)
        savePlace(ended = true)
        if (!there.episode) attempt("The Library couldn't be updated.") { library.setFinished(there.item.id, true) }
        val timedOut = timer is SleepTimer.Until && timer.atMs <= now()
        if (timer is SleepTimer.EndOfItem || timer is SleepTimer.EndOfChapter || timedOut) {
            setTimer(null)
            val noun = if (there.item.kind == ItemKind.Audio) "episode" else "article"
            notice = if (timedOut) "Sleep timer paused playback." else "Stopped at the end of the $noun."
            return publish()
        }
        if (there.episode) return publish() // the queue waits for the listener's own items
        // Items deleted since they were queued are dropped on the way, so one never jams the queue.
        var rest = store.queue
        while (rest.isNotEmpty()) {
            val next = rest.first()
            rest = rest.drop(1)
            setStoredQueue(rest)
            if (library.item(next).first() != null) return load(next, null, startPlaying = true)
        }
        publish()
    }

    // The sleep timer

    override fun setSleepTimer(minutes: Int?) {
        setTimer(minutes?.let { SleepTimer.Until(now() + it * 60_000L) })
        publish()
        tick()
    }

    override fun sleepAtEndOfChapter() = withChapters { sleepAtEnd(ofChapter = true) }
    override fun sleepAtEndOfItem() = sleepAtEnd(ofChapter = false)

    private fun sleepAtEnd(ofChapter: Boolean) {
        val chapter = chapterStarts().indexOfLast { it <= transport.positionMs }.coerceAtLeast(0)
        // The last chapter ends with the item.
        setTimer(if (ofChapter && chapter + 1 < chapterStarts().size) SleepTimer.EndOfChapter(chapter) else SleepTimer.EndOfItem)
        publish()
        tick()
    }

    override fun extendSleepTimer() {
        val running = (sleep as? SleepTimer.Until)?.atMs ?: now()
        setTimer(SleepTimer.Until(maxOf(running, now()) + 15 * 60_000L))
        publish()
        tick()
    }

    private fun setTimer(timer: SleepTimer?) {
        sleep = timer
        warned = false
        setFade(1f)
    }

    private fun expire() {
        setTimer(null)
        notice = "Sleep timer paused playback."
    }

    private suspend fun checkSleep() {
        val timer = sleep ?: return
        if (mode is Mode.Capturing || timer is SleepTimer.EndOfItem) return
        val phase = rules.sleepPhase(
            (timer as? SleepTimer.Until)?.let { (it.atMs - now()).coerceAtLeast(0) },
            (timer as? SleepTimer.EndOfChapter)?.chapter, chapterStarts(), transport.positionMs,
        )
        if (sleep !== timer || mode is Mode.Capturing) return
        when (phase.phase) {
            "warning" -> if (!warned && mode == Mode.Playing) {
                warned = true
                scope.launch { runCatching { sleepWarning.play() } }
            }
            "fading" -> if (mode == Mode.Playing) {
                warned = true // a look that first sees the fade skips the sound, which would land on top of it
                setFade(phase.volume)
            }
            "ended" -> {
                val chapter = timer is SleepTimer.EndOfChapter
                stopVoice()
                finishing = false
                transport.pause()
                expire()
                if (chapter) notice = "Paused at the end of the chapter."
                become(Mode.Paused)
                savePlace()
            }
            else -> Unit
        }
    }

    override fun dismissNotice() {
        if (notice != null) notice = null else standInSeen = transport.voiceNow
        publish()
    }

    // Time passing

    private fun become(next: Mode) {
        mode = next
        publish()
        tick()
    }

    /** Looks around four times a second while something is moving; asleep otherwise. */
    private fun tick() {
        if (ticker?.isActive == true || !ticking()) return
        ticker = scope.launch {
            while (ticking()) {
                delay(TICK_MS)
                checkSleep()
                val there = loaded
                if (there != null && mode == Mode.Playing) {
                    cross(there)
                    if (now() - savedAtMs >= SAVE_EVERY_MS) savePlace()
                    markHeardThrough(there)
                }
                if (arrived?.let { transport.positionMs - it.second > ARRIVED_CARD_MS } == true) arrived = null
                if (offered?.let { transport.positionMs - it.second > NOTE_OFFER_MS } == true) offered = null
                publish()
            }
        }
    }

    /** Heard almost to the end counts as finished, by the iPhone's percentage. */
    private suspend fun markHeardThrough(there: Loaded) {
        val duration = transport.durationMs
        if (there.episode || there.markedFinished || duration <= 0 || transport.positionMs * 100 < duration * rules.constants().finishedPercent) return
        there.markedFinished = true
        attempt("The Library couldn't be updated.") { library.setFinished(there.item.id, true) }
    }

    private fun ticking() = mode == Mode.Playing || sleep != null

    private fun atEnd() = transport.durationMs > 0 && transport.positionMs >= transport.durationMs - 250

    private fun savePlace(ended: Boolean = false) {
        val there = loaded?.takeUnless { it.episode } ?: return
        if (review != null) return // the review is a visit: the listener's place is where they left
        val duration = transport.durationMs
        val position = if (ended) duration else transport.positionMs
        val char = if (there.text == null) null else if (ended) there.text.text.length else transport.spoken?.first
        if (there.text != null && char == null) return // nothing has been spoken yet: keep the place already saved
        val finished = ended || store.place(there.item.id)?.finished == true
        store.savePlace(there.item.id, SavedPlace(position, char, duration, finished))
        savedAtMs = now()
        keep(there, position, char, duration, ended)
    }

    /** Tells the Library, unless nothing moved: opening an item and closing it again is not listening to it. */
    private fun keep(there: Loaded, position: Long, char: Int?, duration: Long, ended: Boolean) {
        val places = places ?: return
        val here = char?.toLong() ?: position
        if (there.kept == here && !ended) return
        there.kept = here
        val rate = speed
        saves.trySend {
            there.sessionId = places.save(
                there.item.id, there.sessionId, position.takeIf { char == null }, char,
                // The clock of text read aloud is only an estimate, so its place is the character.
                duration.takeIf { char == null && it > 0 }, rate, ended,
            ).sessionId.takeUnless { ended } // hearing it again is a new listen
        }
    }

    private fun SavedPlace.atEnd(percent: Int) = durationMs > 0 && positionMs * 100 >= durationMs * percent

    private fun publish() {
        val there = loaded
        val item = there?.item
        val at = mode
        val voiceNow = transport.voiceNow
        if (voiceNow != null && voiceNow.standIn == null) standInSeen = null
        mutableState.value = PlayerState(
            itemId = item?.id,
            title = item?.title.orEmpty(),
            subtitle = item?.sourceTitle ?: item?.author.orEmpty(),
            artworkURL = item?.artworkURL,
            kind = item?.kind ?: ItemKind.Audio,
            playing = at == Mode.Playing || (at is Mode.InMargin && !at.voicePaused),
            buffering = at == Mode.Playing && transport.buffering,
            positionMs = if (item == null) 0 else transport.positionMs,
            durationMs = if (item == null) 0 else transport.durationMs,
            spokenStart = transport.spoken?.first?.takeIf { there?.text != null },
            spokenEnd = transport.spoken?.last?.plus(1)?.takeIf { there?.text != null },
            speed = speed,
            playingMarginId = (at as? Mode.InMargin)?.takeIf { it.note == null }?.id,
            footnote = (at as? Mode.InMargin)?.note?.let { FootnoteOffer(it, reading = true) } ?: offered?.let { FootnoteOffer(it.first) },
            sleepTimerEndsAtMs = (sleep as? SleepTimer.Until)?.atMs,
            sleepsAtEndOfChapter = sleep is SleepTimer.EndOfChapter,
            sleepsAtEndOfItem = sleep == SleepTimer.EndOfItem,
            mixOffered = preferred.offerMix,
            mixing = mixing,
            loweringOtherAudio = lowering,
            voiceLevel = voiceLevel,
            queue = store.queue,
            arrivedMarginId = arrived?.first,
            notice = notice ?: voiceNow?.takeIf { it != standInSeen }?.standIn,
            error = error,
        )
    }

    companion object {
        const val MIN_SPEED = 0.5f
        const val MAX_SPEED = 2f
        private const val TICK_MS = 250L
        private const val SAVE_EVERY_MS = 5_000L
        private const val ARRIVED_CARD_MS = 30_000L
        private const val NOTE_OFFER_MS = 15_000L
        private const val OPEN_TO_RECORD = "Open Spoken Margins to record a Margin."
    }
}
