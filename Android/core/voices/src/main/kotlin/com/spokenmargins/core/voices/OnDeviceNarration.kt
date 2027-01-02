package com.spokenmargins.core.voices

import android.app.ActivityManager
import android.content.ComponentCallbacks2
import android.content.Context
import android.content.res.Configuration
import android.os.Build
import android.os.PowerManager
import com.spokenmargins.contracts.Footnote
import com.spokenmargins.contracts.FootnoteMode
import com.spokenmargins.contracts.NarrationChunk
import com.spokenmargins.contracts.NarrationEngine
import com.spokenmargins.contracts.Voice
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.buffer
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.flow
import kotlinx.coroutines.flow.flowOn
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import java.io.File
import java.security.MessageDigest
import java.util.concurrent.ConcurrentHashMap
import kotlin.coroutines.cancellation.CancellationException
import kotlin.time.Duration
import kotlin.time.TimeSource
import kotlin.time.measureTimedValue

/** What the engine needs from the phone. */
internal class VoicePhone(
    /** The bundled voice's files, unpacked. */
    val kittenFolder: suspend () -> File,
    /** Reads a packed asset. */
    val asset: (String) -> String,
    val selection: Selection,
    val store: VoiceStore,
    val downloads: Downloads,
    val system: SystemSpeech,
    val cache: ChunkCache?,
    /** Where whole items prepared ahead of time stay until they are removed. */
    val preparedFolder: File,
    /** Too hot to run a large model. */
    val tooWarm: () -> Boolean = { false },
    /** Enough memory for a downloaded voice. */
    val roomForModels: () -> Boolean = { true },
    val load: (voiceId: String, folder: File, kitten: File) -> SpeechModel = ::loadModel,
    val clock: TimeSource = TimeSource.Monotonic,
) {
    interface Selection {
        var voiceId: String
        var footnotes: String?
    }
}

internal fun loadModel(voiceId: String, folder: File, kitten: File): SpeechModel = when (voiceId) {
    VoiceIds.KITTEN -> KittenModel(kitten)
    VoiceIds.JAMES -> SupertonicModel(folder, "M2")
    VoiceIds.LILY -> SupertonicModel(folder, "F2")
    VoiceIds.KOKORO -> KokoroModel(folder, kitten)
    else -> error("No model for $voiceId")
}

/** The iPhone app's names for the same voices. */
internal object VoiceIds {
    const val KITTEN = "kitten:jasper"
    const val JAMES = "supertonic:M2"
    const val LILY = "supertonic:F2"
    const val KOKORO = "kokoro:af_heart"
    const val SYSTEM = "system"

    fun model(voiceId: String): String? = when (voiceId) {
        JAMES, LILY -> VoiceStore.SUPERTONIC
        KOKORO -> VoiceStore.KOKORO
        else -> null
    }

    fun isSystem(voiceId: String) = voiceId == SYSTEM || voiceId.startsWith("$SYSTEM:")

    /**
     * Each voice is brought to about the same loudness, -20 LUFS: as loud as the quietest of them can be made without
     * clipping. One gain per voice, so a voice never pumps from chunk to chunk. VoiceModelTest holds the gains to it.
     */
    fun gain(voiceId: String): Float = when (voiceId) {
        JAMES -> 1.55f
        LILY -> 1.72f
        KOKORO -> 1.3f
        else -> 1f
    }
}

/** The voices that read on this phone: the bundled one, the downloaded ones, and the phone's own. */
class OnDeviceNarration internal constructor(
    private val phone: VoicePhone,
    private val scope: CoroutineScope = CoroutineScope(SupervisorJob() + Dispatchers.Default),
) : NarrationEngine {
    constructor(context: Context) : this(androidPhone(context.applicationContext)) {
        context.applicationContext.registerComponentCallbacks(object : ComponentCallbacks2 {
            override fun onTrimMemory(level: Int) = trimMemory(level)

            @Deprecated("Deprecated in Java")
            override fun onLowMemory() = runningLow()
            override fun onConfigurationChanged(newConfig: Configuration) = Unit
        })
    }

    private val list = MutableStateFlow(rows(emptyList(), emptyList()))
    override val voices: StateFlow<List<Voice>> = list.asStateFlow()
    private val chosen = MutableStateFlow(list.value.firstOrNull { it.id == phone.selection.voiceId } ?: list.value.first())
    override val selected: StateFlow<Voice?> = chosen.asStateFlow()

    private val explanation = MutableStateFlow<String?>(null)
    override val notice: StateFlow<String?> = explanation.asStateFlow()

    private val footnotes = MutableStateFlow(
        FootnoteMode.entries.firstOrNull { it.stored == phone.selection.footnotes } ?: FootnoteMode.WhereCited,
    )
    override val footnoteMode: StateFlow<FootnoteMode> = footnotes.asStateFlow()

    /** Notes heard where they were cited, for as long as the app is open: the text they are in, and their labels. */
    private val heard = ConcurrentHashMap<String, Set<String>>()

    private val catalog = MutableStateFlow<List<VoiceModel>?>(null)

    /** One inference at a time, and nothing is closed while it runs. */
    private val rendering = Mutex()
    private var kitten: SpeechModel? = null
    private var other: Pair<String, SpeechModel>? = null

    private var warming: Job? = null

    @Volatile
    private var lowOnMemory = false

    init {
        scope.launch {
            val models = VoiceStore.catalog(phone.asset)
            catalog.value = models
            combine(phone.store.downloads, phone.store.installs, phone.system.voices, phone.system.canRead) { _, _, system, canRead -> system to canRead }
                .collectLatest { (system, canRead) ->
                list.value = rows(models, system, canRead)
                val wanted = phone.selection.voiceId
                chosen.value = list.value.firstOrNull { it.id == wanted } ?: list.value.first()
            }
        }
    }

    private fun rows(models: List<VoiceModel>, system: List<Pair<String, String>>, canRead: Boolean? = null): List<Voice> {
        fun downloaded(id: String, name: String, engine: Voice.Engine): Voice {
            val model = models.firstOrNull { it.id == VoiceIds.model(id) }
            val download = model?.let { phone.store.downloads.value[it.id] }
            val state = when {
                model != null && phone.store.installed(model) != null -> Voice.State.Ready
                download is Download.Running -> Voice.State.Downloading
                download is Download.Failed -> Voice.State.Failed
                else -> Voice.State.NotDownloaded
            }
            return Voice(id, name, engine, state, model?.downloadBytes ?: 0, (download as? Download.Running)?.fraction)
        }
        return listOf(
            Voice(VoiceIds.KITTEN, "Kitten (Jasper)", Voice.Engine.Kitten),
            downloaded(VoiceIds.JAMES, "James", Voice.Engine.Supertonic),
            downloaded(VoiceIds.LILY, "Lily", Voice.Engine.Supertonic),
            downloaded(VoiceIds.KOKORO, "Kokoro", Voice.Engine.Kokoro),
            Voice(VoiceIds.SYSTEM, "Phone voice", Voice.Engine.System, if (canRead == false) Voice.State.Unavailable else Voice.State.Ready),
        ) + system.map { (name, shown) -> Voice("${VoiceIds.SYSTEM}:$name", "Phone voice, $shown", Voice.Engine.System) }
    }

    private suspend fun models(): List<VoiceModel> = catalog.first { it != null }!!

    override suspend fun select(voiceId: String) {
        val voice = list.value.firstOrNull { it.id == voiceId } ?: return
        phone.selection.voiceId = voiceId
        chosen.value = voice
        explanation.value = null
        // Loaded now, so the first Play doesn't wait for it.
        scope.launch {
            runCatching { rendering.withLock { if (!VoiceIds.isSystem(voiceId) && folder(voiceId) != null) model(voiceId) } }
        }
    }

    override fun warmUp() {
        if (warming?.isActive == true) return
        warming = scope.launch {
            try {
                val chosen = phone.selection.voiceId
                if (VoiceIds.isSystem(chosen)) return@launch
                // The voice that would read: a downloaded one stands aside for Kitten when it isn't here or the phone is hot.
                val voice = if (chosen == VoiceIds.KITTEN || folder(chosen) == null || phone.tooWarm()) VoiceIds.KITTEN else chosen
                if (rendering.withLock { if (voice == VoiceIds.KITTEN) kitten != null else other?.first == voice }) return@launch
                // Said and thrown away: the text rules, the word lists and the first run of the model are most of the wait.
                SpeechRules.plan(WARM_UP, 0, 0)
                rendering.withLock { model(voice).speak(WARM_UP) }
            } catch (error: CancellationException) {
                throw error
            } catch (error: Exception) {
                // Play tries again, and says what is wrong.
            }
        }
    }

    override suspend fun download(voiceId: String) {
        val id = VoiceIds.model(voiceId) ?: return
        models()
        if (!phone.roomForModels()) {
            explanation.value = "This phone doesn't have the memory for a downloaded voice. Kitten and the phone's own voices still read."
            return
        }
        explanation.value = null
        phone.downloads.run(id)
    }

    override suspend fun remove(voiceId: String) {
        val id = VoiceIds.model(voiceId) ?: return
        val model = models().firstOrNull { it.id == id } ?: return
        phone.downloads.cancel(id)
        rendering.withLock {
            if (other?.let { VoiceIds.model(it.first) } == id) unloadOther()
            phone.store.installed(model)?.let { SpeechRules.forget(it.path) }
            phone.store.remove(model)
        }
        // James and Lily are one download, so removing either takes both.
        if (VoiceIds.model(phone.selection.voiceId) == id) select(VoiceIds.KITTEN)
    }

    override fun setFootnoteMode(mode: FootnoteMode) {
        phone.selection.footnotes = mode.stored
        footnotes.value = mode
    }

    override fun noteHeard(text: String, note: String) {
        heard.merge(text, setOf(note), Set<String>::plus)
    }

    override fun narrate(text: String, charStart: Int, voiceId: String?, itemId: String?): Flow<NarrationChunk> {
        // Fixed for this narration, so a page of the plan never shifts under the one before it.
        val mode = footnotes.value.stored
        val passed = heard[text].orEmpty().toList()
        // What the phone was short of last time says nothing about now.
        lowOnMemory = false
        return read(voiceId, itemId) { skip -> SpeechRules.plan(text, charStart, skip, footnotes = mode, heard = passed, itemId = itemId) }
    }

    override fun prepare(itemId: String, text: String, voiceId: String?): Flow<Float> = flow {
        models()
        val voice = voiceId ?: phone.selection.voiceId
        check(VoiceIds.isSystem(voice) || voice == VoiceIds.KITTEN || folder(voice) != null) { "That voice isn't on this phone yet." }
        val store = prepared(itemId)
        // Every note is rendered, whatever the choice is when it is played.
        var skip = 0
        emit(0f)
        while (true) {
            val plan = SpeechRules.plan(text, 0, skip, footnotes = FootnoteMode.WhereCited.stored, itemId = itemId)
            for (chunk in plan.chunks) {
                currentCoroutineContext().ensureActive()
                if (chunk.text.any(Char::isLetterOrDigit) && !store.has(voice, chunk.text, chunk.pauseMs)) {
                    // Prepared audio is in the voice asked for, or not made: no standing in with another.
                    val rendered = render(voice, chunk, null)
                    check(store.save(voice, chunk.text, chunk.pauseMs, ChunkCache.Entry(rendered.sampleRate, rendered.pcm))) {
                        "There isn't room on this phone for the prepared audio."
                    }
                }
                emit((chunk.charEnd.toFloat() / text.length).coerceIn(0f, 0.99f))
            }
            skip = plan.next ?: break
        }
        emit(1f)
    }.flowOn(Dispatchers.Default)

    override suspend fun removePrepared(itemId: String) {
        withContext(Dispatchers.IO) { preparedFolder(itemId).deleteRecursively() }
    }

    override suspend fun preparedBytes(itemId: String): Long =
        withContext(Dispatchers.IO) { preparedFolder(itemId).listFiles().orEmpty().sumOf { it.length() } }

    /** Named by a digest: an item's id is the core's to choose, and need not be a safe file name. */
    private fun preparedFolder(itemId: String): File =
        File(phone.preparedFolder, MessageDigest.getInstance("SHA-256").digest(itemId.toByteArray()).joinToString("") { "%02x".format(it) })

    private fun prepared(itemId: String) = ChunkCache(preparedFolder(itemId), Long.MAX_VALUE)

    override fun narrateNote(text: String, note: String, voiceId: String?): Flow<NarrationChunk> =
        read(voiceId, null) { skip -> SpeechRules.plan(text, 0, skip, note = note) }

    private fun read(voiceId: String?, itemId: String?, page: suspend (skip: Int) -> SpeechRules.Plan): Flow<NarrationChunk> = flow {
        val store = itemId?.let(::prepared)
        models()
        var voice = voiceId ?: phone.selection.voiceId
        // Why Kitten is standing in. It goes with each chunk it made, so it is said when that chunk is heard.
        var standIn: String? = null
        if (!VoiceIds.isSystem(voice) && voice != VoiceIds.KITTEN && folder(voice) == null) {
            standIn = "That voice isn't on this phone yet, so Kitten is reading."
            voice = VoiceIds.KITTEN
        }
        explanation.value = standIn
        var slow = 0
        var skip = 0
        var rate = 24_000
        while (true) {
            val plan = page(skip)
            for (chunk in plan.chunks) {
                currentCoroutineContext().ensureActive()
                val footnote = chunk.note?.let { Footnote(it, chunk.cue, chunk.noteEnds) }
                if (chunk.cue) {
                    emit(NarrationChunk(chunk.charStart, chunk.charEnd, rate, tone(rate), footnote, standIn))
                    continue
                }
                // A fallback lasts for the rest of this narration, so the voice doesn't keep changing.
                if (voice != VoiceIds.KITTEN && !VoiceIds.isSystem(voice)) {
                    val reason = when {
                        phone.tooWarm() -> "Kitten is reading while this phone is too warm."
                        lowOnMemory -> "Kitten is reading because the phone ran low on memory."
                        slow >= SLOW_LIMIT -> "Kitten is reading because the chosen voice couldn't keep up."
                        else -> null
                    }
                    if (reason != null) {
                        standIn = reason
                        explanation.value = reason
                        voice = VoiceIds.KITTEN
                    }
                }
                val rendered = try {
                    render(voice, chunk, store)
                } catch (e: CancellationException) {
                    throw e
                } catch (e: Exception) {
                    if (voice == VoiceIds.KITTEN) throw e
                    standIn = if (VoiceIds.isSystem(voice)) "Kitten is reading because the phone's voice couldn't."
                    else "Kitten is reading because the chosen voice hit a problem."
                    explanation.value = standIn
                    voice = VoiceIds.KITTEN
                    render(voice, chunk, store)
                }
                slow = if (rendered.slowerThanSpeech) slow + 1 else 0
                rate = rendered.sampleRate
                emit(NarrationChunk(chunk.charStart, chunk.charEnd, rate, rendered.pcm, footnote, standIn))
            }
            skip = plan.next ?: break
        }
        lowOnMemory = false
    }.flowOn(Dispatchers.Default)
        // One chunk ready ahead of the one playing; the rest waits for the listener.
        .buffer(1)

    /** The footnote tone at the rate of the voice around it, with the short wait that follows it. */
    private suspend fun tone(rate: Int): ShortArray {
        val chime = SpeechRules.chime()
        val length = (chime.samples.size.toLong() * rate / chime.sampleRate).toInt()
        val pcm = ShortArray(maxOf(length, rate * chime.leadInMs / 1000))
        for (index in 0 until length) pcm[index] = chime.samples[(index.toLong() * chime.sampleRate / rate).toInt()]
        return pcm
    }

    private class Rendered(val sampleRate: Int, val pcm: ShortArray, val slowerThanSpeech: Boolean = false)

    private suspend fun render(voice: String, chunk: SpeechRules.Chunk, prepared: ChunkCache?): Rendered {
        // A row of asterisks has nothing to say; it still covers its place in the text.
        if (chunk.text.none(Char::isLetterOrDigit)) return Rendered(24_000, ShortArray(24_000 * chunk.pauseMs / 1000))
        (prepared?.load(voice, chunk.text, chunk.pauseMs) ?: phone.cache?.load(voice, chunk.text, chunk.pauseMs))?.let { return Rendered(it.sampleRate, it.pcm) }
        var took = Duration.ZERO
        val speech = if (VoiceIds.isSystem(voice)) {
            phone.system.speak(chunk.text, voice.substringAfter(':', "").ifEmpty { null })
        } else {
            rendering.withLock {
                val model = model(voice)
                val timed = phone.clock.measureTimedValue { model.speak(chunk.text) }
                took = timed.duration
                timed.value
            }
        }
        val pcm = Audio.level(speech.samples, speech.sampleRate, VoiceIds.gain(voice), chunk.pauseMs)
        phone.cache?.save(voice, chunk.text, chunk.pauseMs, ChunkCache.Entry(speech.sampleRate, pcm))
        // Short chunks are mostly overhead, so only a longer one says how fast the voice is.
        val seconds = speech.samples.size.toDouble() / speech.sampleRate
        return Rendered(speech.sampleRate, pcm, seconds > 3 && took.inWholeMilliseconds > seconds * 1000)
    }

    private suspend fun folder(voiceId: String): File? {
        val id = VoiceIds.model(voiceId) ?: return null
        return models().firstOrNull { it.id == id }?.let(phone.store::installed)
    }

    /** The loaded model for a voice. Call with [rendering] held. */
    private suspend fun model(voiceId: String): SpeechModel {
        val kittenFolder = phone.kittenFolder()
        if (voiceId == VoiceIds.KITTEN) {
            return kitten ?: phone.load(voiceId, kittenFolder, kittenFolder).also { kitten = it }
        }
        val folder = folder(voiceId) ?: error("That voice isn't on this phone.")
        other?.let { (loaded, model) -> if (loaded == voiceId) return model }
        unloadOther()
        return phone.load(voiceId, folder, kittenFolder).also { other = voiceId to it }
    }

    private fun unloadOther() {
        other?.second?.close()
        other = null
    }

    /**
     * The model is let go whenever Android asks for memory, and loaded again when next needed. Only the two signals
     * that the phone is short while the app is in use stop the chosen voice from reading: leaving the app is not one.
     */
    @Suppress("DEPRECATION")
    internal fun trimMemory(level: Int) {
        if (level == ComponentCallbacks2.TRIM_MEMORY_RUNNING_LOW || level == ComponentCallbacks2.TRIM_MEMORY_RUNNING_CRITICAL) {
            runningLow()
        } else if (level >= ComponentCallbacks2.TRIM_MEMORY_RUNNING_LOW && level != ComponentCallbacks2.TRIM_MEMORY_UI_HIDDEN) {
            release()
        }
    }

    /** The rest of this narration is read with Kitten. */
    private fun runningLow() {
        lowOnMemory = true
        release()
    }

    private fun release() {
        scope.launch {
            rendering.withLock {
                unloadOther()
            }
        }
    }

    private companion object {
        const val SLOW_LIMIT = 2
        const val WARM_UP = "Hello there."
    }
}

private val KITTEN_FILES = listOf("kitten_tts_nano_v0_8.onnx", "lexicon.tsv", "g2p_weights.bin", "g2p_weights.json", "voice.f32")

/** The bundled voice is read by path, from Swift too, so it is unpacked once for each version of the app. */
private fun unpackKitten(context: Context): File {
    val info = context.packageManager.getPackageInfo(context.packageName, 0)
    val version = "${info.lastUpdateTime}"
    val folder = File(context.noBackupFilesDir, "kitten")
    val marker = File(folder, ".version")
    if (marker.isFile && marker.readText() == version) return folder
    folder.deleteRecursively()
    folder.mkdirs()
    for (name in KITTEN_FILES) {
        context.assets.open(name).use { input -> File(folder, name).outputStream().use(input::copyTo) }
    }
    marker.writeText(version)
    return folder
}

private fun androidPhone(context: Context): VoicePhone {
    val preferences = context.getSharedPreferences("voices", Context.MODE_PRIVATE)
    val system = AndroidSystemSpeech(context)
    CoroutineScope(Dispatchers.Main).launch { runCatching { system.load() } }
    val unpacking = Mutex()
    var unpacked: File? = null
    return VoicePhone(
        kittenFolder = {
            unpacking.withLock {
                unpacked ?: kotlinx.coroutines.withContext(Dispatchers.IO) { unpackKitten(context) }.also { unpacked = it }
            }
        },
        asset = { name -> context.assets.open(name).bufferedReader().use { it.readText() } },
        selection = object : VoicePhone.Selection {
            override var voiceId: String
                get() = preferences.getString("selected", null) ?: VoiceIds.KITTEN
                set(value) = preferences.edit().putString("selected", value).apply()
            override var footnotes: String?
                get() = preferences.getString("footnoteMode", null)
                set(value) = preferences.edit().putString("footnoteMode", value).apply()
        },
        store = VoiceStore.shared(context.filesDir),
        downloads = WorkDownloads(context),
        system = system,
        cache = ChunkCache(File(context.cacheDir, "narration")),
        preparedFolder = File(context.noBackupFilesDir, "prepared-narration"),
        tooWarm = {
            Build.VERSION.SDK_INT >= 29 &&
                context.getSystemService(PowerManager::class.java).currentThermalStatus >= PowerManager.THERMAL_STATUS_SEVERE
        },
        roomForModels = {
            val memory = ActivityManager.MemoryInfo()
            context.getSystemService(ActivityManager::class.java).getMemoryInfo(memory)
            // A "4 GB" phone reports a little under.
            memory.totalMem >= 3_300_000_000L
        },
    )
}
