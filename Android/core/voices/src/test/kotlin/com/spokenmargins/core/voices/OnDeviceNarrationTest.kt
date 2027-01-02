package com.spokenmargins.core.voices

import android.content.ComponentCallbacks2
import com.spokenmargins.contracts.FootnoteMode
import com.spokenmargins.contracts.NarrationChunk
import com.spokenmargins.contracts.Voice
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.take
import kotlinx.coroutines.flow.toList
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.withTimeout
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import kotlin.time.Duration.Companion.seconds
import kotlin.time.TestTimeSource

class OnDeviceNarrationTest {
    @get:Rule val folder = TemporaryFolder()

    private val text = (1..12).joinToString(" ") { "This is sentence number $it of an article that is long enough to need several chunks." }
    private val spoken = java.util.Collections.synchronizedList(mutableListOf<String>())
    private val loaded = java.util.Collections.synchronizedList(mutableListOf<Pair<String, ScriptedModel>>())
    private var warm = false
    private var room = true
    private var failing: (String, String) -> Boolean = { _, _ -> false }
    private var onSpeak: (String) -> Unit = {}
    private val clock = TestTimeSource()

    private class Chosen(override var voiceId: String) : VoicePhone.Selection {
        override var footnotes: String? = null
    }

    private val selection = Chosen(VoiceIds.KITTEN)
    private val system = object : SystemSpeech {
        override val voices = MutableStateFlow(listOf("en-us-x-abc" to "United States 1"))
        override val canRead = MutableStateFlow<Boolean?>(null)
        override suspend fun speak(text: String, voice: String?): Speech {
            if (canRead.value == false) throw java.io.IOException("This phone has no speech engine.")
            spoken += "system(${voice ?: "default"}):$text"
            return Speech(FloatArray(2_400) { 0.1f }, 16_000)
        }
    }

    private val store by lazy { VoiceStore(File(folder.root, "voices"), prepare = { _, _ -> }) }

    /** Puts a voice on the phone as a finished download leaves it. */
    private fun install(id: String) = runBlocking {
        val model = VoiceStore.catalog(::asset).first { it.id == id }
        File(folder.root, "voices/$id/${model.version}").apply { mkdirs() }.resolve(".complete").writeText(model.version)
    }

    private val downloaded = mutableListOf<String>()

    private fun engine(cache: ChunkCache? = null): OnDeviceNarration {
        store
        return OnDeviceNarration(
            VoicePhone(
                kittenFolder = { kittenFolder },
                asset = ::asset,
                selection = selection,
                store = store,
                downloads = object : Downloads {
                    override suspend fun run(id: String) { downloaded += id }
                    override fun cancel(id: String) = Unit
                },
                system = system,
                cache = cache,
                preparedFolder = File(folder.root, "prepared"),
                tooWarm = { warm },
                roomForModels = { room },
                load = { id, _, _ ->
                    ScriptedModel(spoken, id) { text ->
                        onSpeak(id)
                        failing(id, text)
                    }.also { loaded += id to it }
                },
                clock = clock,
            )
        )
    }

    private fun read(engine: OnDeviceNarration, voice: String? = null, from: Int = 0): List<NarrationChunk> =
        runBlocking { engine.narrate(text, from, voice).toList() }

    /** The voice ids that spoke, in order: each entry is "<voice id>:<text>", and an id holds one colon. */
    private fun voicesUsed() = spoken.map { it.split(":").take(2).joinToString(":") }.distinct()

    @Test fun readsTheWholeTextInOrderWithKittenByDefault() {
        val chunks = read(engine())
        assertEquals(0, chunks.first().charStart)
        assertEquals(text.length, chunks.last().charEnd)
        chunks.zipWithNext { a, b -> assertEquals(a.charEnd, b.charStart) }
        assertEquals(listOf(VoiceIds.KITTEN), voicesUsed())
        assertTrue(chunks.all { it.sampleRate == 24_000 && it.pcm.isNotEmpty() })
    }

    @Test fun startsFromThePlaceAskedFor() {
        val at = text.indexOf("sentence number 9")
        assertEquals(at, read(engine(), from = at).first().charStart)
        assertTrue(spoken.first(), spoken.first().contains("sentence number 9"))
    }

    @Test fun listsEveryVoiceWithWhatItNeeds() = runBlocking {
        val engine = engine()
        val voices = withTimeout(10.seconds) { engine.voices.first { list -> list.any { it.id == "system:en-us-x-abc" } && list[1].downloadBytes > 0 } }
        assertEquals(listOf("kitten:jasper", "supertonic:M2", "supertonic:F2", "kokoro:af_heart", "system", "system:en-us-x-abc"), voices.map { it.id })
        assertEquals(Voice.State.Ready, voices[0].state)
        assertEquals(Voice.State.NotDownloaded, voices[1].state)
        assertTrue(voices[1].downloadBytes > 100_000_000)
        assertEquals(voices[1].downloadBytes, voices[2].downloadBytes)
    }

    @Test fun aVoiceThatIsNotHereIsReadByKittenAndSaysWhy() {
        val engine = engine()
        read(engine, VoiceIds.JAMES)
        assertEquals(listOf(VoiceIds.KITTEN), voicesUsed())
        assertTrue(engine.notice.value!!.contains("Kitten"))
        assertTrue(read(engine, VoiceIds.JAMES).all { it.standIn == engine.notice.value })
        assertTrue(read(engine, VoiceIds.KITTEN).all { it.standIn == null })
    }

    @Test fun aDownloadedVoiceReadsOnceItIsHere() {
        install(VoiceStore.SUPERTONIC)
        val engine = engine()
        read(engine, VoiceIds.LILY)
        assertEquals(listOf(VoiceIds.LILY), voicesUsed())
        assertEquals(null, engine.notice.value)
    }

    @Test fun aVoiceThatFailsHandsOverToKittenWithoutLosingAWord() {
        install(VoiceStore.SUPERTONIC)
        failing = { id, text -> id == VoiceIds.JAMES && "number 4 " in text }
        val engine = engine()
        val chunks = read(engine, VoiceIds.JAMES)
        chunks.zipWithNext { a, b -> assertEquals(a.charEnd, b.charStart) }
        assertEquals(text.length, chunks.last().charEnd)
        assertEquals(listOf(VoiceIds.JAMES, VoiceIds.KITTEN), voicesUsed())
        // It stays with Kitten: the voice doesn't keep changing.
        assertTrue(spoken.dropWhile { it.startsWith("supertonic:M2") }.all { it.startsWith("kitten") })
        assertTrue(engine.notice.value!!.contains("problem"))
        // Said from the first chunk Kitten made, not while the chosen voice is still the one heard.
        assertEquals(null, chunks.first().standIn)
        assertEquals(engine.notice.value, chunks.last().standIn)
    }

    @Test fun aWarmPhoneReadsWithKitten() {
        install(VoiceStore.SUPERTONIC)
        warm = true
        val engine = engine()
        val chunks = read(engine, VoiceIds.JAMES)
        assertEquals(listOf(VoiceIds.KITTEN), voicesUsed())
        assertTrue(engine.notice.value!!.contains("warm"))
        assertEquals(engine.notice.value, chunks.last().standIn)
    }

    @Test fun aVoiceThatCannotKeepUpHandsOver() {
        install(VoiceStore.SUPERTONIC)
        onSpeak = { id -> if (id == VoiceIds.JAMES) clock += 600.seconds }
        val engine = engine()
        val chunks = read(engine, VoiceIds.JAMES)
        assertEquals(listOf(VoiceIds.JAMES, VoiceIds.KITTEN), voicesUsed())
        assertTrue(engine.notice.value!!.contains("keep up"))
        assertEquals(engine.notice.value, chunks.last().standIn)
    }

    @Test fun thePhoneVoiceReadsWithTheOneChosen() {
        val engine = engine()
        val chunks = read(engine, "system:en-us-x-abc")
        assertTrue(spoken.all { it.startsWith("system(en-us-x-abc):") })
        assertTrue(chunks.all { it.sampleRate == 16_000 })
    }

    @Test fun aPhoneVoiceThatCannotReadHandsOverToKittenAndSaysSo() {
        system.canRead.value = false
        val chunks = read(engine(), VoiceIds.SYSTEM)
        assertEquals(text.length, chunks.last().charEnd)
        assertEquals(listOf(VoiceIds.KITTEN), voicesUsed())
        assertTrue(chunks.all { it.standIn == "Kitten is reading because the phone's voice couldn't." })
    }

    @Test fun aPhoneWithNothingToReadOfflineDoesNotCallItsVoiceReady() = runBlocking {
        val engine = engine()
        fun List<Voice>.phone() = single { it.id == VoiceIds.SYSTEM }.state
        assertEquals(Voice.State.Ready, engine.voices.value.phone())
        system.canRead.value = false
        withTimeout(10.seconds) { engine.voices.first { it.phone() == Voice.State.Unavailable } }
        Unit
    }

    @Test fun hearingItAgainDoesNotRenderItAgain() {
        val cache = ChunkCache(folder.newFolder("cache"))
        val engine = engine(cache)
        val first = read(engine)
        val renders = spoken.size
        val again = read(engine)
        assertEquals(renders, spoken.size)
        assertEquals(first.map { it.pcm.toList() }, again.map { it.pcm.toList() })
    }

    @Test fun theListenerSetsThePace() = runBlocking {
        val engine = engine()
        val rendered = Semaphore(1_000, 1_000)
        onSpeak = { rendered.release() }
        var heard = 0
        engine.narrate(text).collect {
            if (heard++ == 0) {
                // The chunk playing, one waiting and one being made: never the whole text.
                withTimeout(10.seconds) { repeat(3) { rendered.acquire() } }
                Thread.sleep(200)
                assertTrue("${spoken.size} rendered", spoken.size <= 3)
            }
        }
        assertTrue(spoken.size > 4)
    }

    @Test fun choosingAndRemovingAVoice() = runBlocking {
        install(VoiceStore.SUPERTONIC)
        val engine = engine()
        withTimeout(10.seconds) { engine.voices.first { it[1].state == Voice.State.Ready } }
        engine.select(VoiceIds.LILY)
        assertEquals(VoiceIds.LILY, selection.voiceId)
        read(engine)
        engine.remove(VoiceIds.JAMES)
        // One download, so Lily goes too, and Kitten is chosen again.
        assertEquals(VoiceIds.KITTEN, selection.voiceId)
        withTimeout(10.seconds) { engine.voices.first { it[2].state == Voice.State.NotDownloaded } }
        assertTrue(loaded.filter { it.first == VoiceIds.LILY }.all { it.second.closed })
    }

    @Test fun aPhoneWithoutTheMemoryIsNotGivenADownload() = runBlocking {
        room = false
        val engine = engine()
        engine.download(VoiceIds.KOKORO)
        assertTrue(downloaded.isEmpty())
        assertTrue(engine.notice.value!!.contains("memory"))
        room = true
        engine.download(VoiceIds.KOKORO)
        assertEquals(listOf(VoiceStore.KOKORO), downloaded)
    }

    private val cited = "The tower is very old.[^1] It still stands above the river and the market square today.\n\n" +
        "Another paragraph follows with more words in it.\n\n[^1]: It was built by the guild of masons."

    @Test fun inChimeModeATonePlaysAfterTheSentenceAndTheNoteWaitsToBeAskedFor() = runBlocking {
        val engine = engine()
        engine.setFootnoteMode(FootnoteMode.Chime)
        val chunks = engine.narrate(cited).toList()

        val cue = chunks.single { it.footnote?.cue == true }
        assertEquals("1", cue.footnote?.label)
        assertEquals(cue.charStart, cue.charEnd)
        assertTrue("an audible tone", cue.pcm.any { it > 5_000 })
        assertEquals("with the wait after it", cue.sampleRate * 4 / 10, cue.pcm.size)
        // The note itself is read once, in its chapter at the end.
        assertEquals(1, spoken.count { "guild of masons" in it })
        assertTrue(spoken.last(), "guild of masons" in spoken.last())

        spoken.clear()
        val note = engine.narrateNote(cited, "1").toList()
        assertEquals(1, spoken.size)
        assertTrue(spoken[0], "guild of masons" in spoken[0])
        assertTrue(note.single().footnote!!.ends)
    }

    @Test fun aNoteHeardWhereItWasCitedIsNotReadAgainAtTheEnd() = runBlocking {
        val engine = engine()
        val first = engine.narrate(cited).toList()
        assertEquals(2, spoken.count { "guild of masons" in it })
        val aside = first.single { it.footnote != null }
        assertTrue(aside.footnote!!.ends)
        engine.noteHeard(cited, aside.footnote!!.label)

        spoken.clear()
        engine.narrate(cited).toList()
        assertEquals(1, spoken.count { "guild of masons" in it })

        // In chime mode there is no tone for it either.
        engine.setFootnoteMode(FootnoteMode.Chime)
        assertTrue(engine.narrate(cited).toList().none { it.footnote != null })
    }

    @Test fun readAtTheEndSpeaksTheMarkerAndNothingAfterTheSentence() = runBlocking {
        engine().setFootnoteMode(FootnoteMode.AtEnd)
        val chunks = engine().narrate(cited).toList()
        assertTrue("remembered by the next engine", engine().footnoteMode.value == FootnoteMode.AtEnd)
        assertTrue(chunks.none { it.footnote != null })
        assertEquals(1, spoken.count { "guild of masons" in it })
        assertTrue(spoken[0], "footnote 1" in spoken[0])
    }

    @Test fun aPreparedItemIsReadWithoutTheModelRunningAgain() = runBlocking {
        val progress = engine().prepare("item-1", cited).toList()
        assertEquals(0f, progress.first())
        assertEquals(1f, progress.last())
        assertTrue(progress.zipWithNext().all { (a, b) -> b >= a })
        assertTrue(engine().preparedBytes("item-1") > 0)
        val made = spoken.size

        engine().narrate(cited, itemId = "item-1").toList()
        assertEquals(made, spoken.size)

        engine().removePrepared("item-1")
        assertEquals(0L, engine().preparedBytes("item-1"))
        engine().narrate(cited, itemId = "item-1").toList()
        assertEquals(made * 2, spoken.size)
    }

    @Test fun leavingTheAppDoesNotTakeTheChosenVoiceAway() {
        install(VoiceStore.SUPERTONIC)
        val engine = engine()
        engine.trimMemory(ComponentCallbacks2.TRIM_MEMORY_BACKGROUND)
        engine.trimMemory(ComponentCallbacks2.TRIM_MEMORY_COMPLETE)
        read(engine, VoiceIds.JAMES)
        assertEquals(listOf(VoiceIds.JAMES), voicesUsed())
    }

    @Test fun runningShortDuringOneNarrationDoesNotCarryIntoTheNext() {
        install(VoiceStore.SUPERTONIC)
        val engine = engine()
        onSpeak = { if (spoken.size == 1) engine.trimMemory(ComponentCallbacks2.TRIM_MEMORY_RUNNING_CRITICAL) }
        runBlocking { engine.narrate(text, 0, VoiceIds.JAMES).take(3).toList() }
        assertTrue(voicesUsed().toString(), VoiceIds.KITTEN in voicesUsed())
        onSpeak = {}
        spoken.clear()
        read(engine, VoiceIds.JAMES)
        assertEquals(listOf(VoiceIds.JAMES), voicesUsed())
    }

    @Test fun anyIdTheCoreGivesAnItemCanBePrepared() = runBlocking {
        for (id in listOf("item-shared-0a1b", "urn:episode:https://example.com/a b?c=1", "../../up")) {
            assertEquals(1f, engine().prepare(id, cited).toList().last())
            assertTrue(id, engine().preparedBytes(id) > 0)
            engine().narrate(cited, itemId = id).toList()
        }
        assertEquals(3, File(folder.root, "prepared").listFiles()!!.size)
    }

    private suspend fun until(condition: () -> Boolean) = withTimeout(30.seconds) { while (!condition()) delay(5) }

    @Test fun aWarmedVoiceIsReadyBeforePlayAndIsLoadedOnce() = runBlocking {
        val engine = engine()
        engine.warmUp()
        engine.warmUp()
        until { spoken.size == 1 }
        assertEquals(listOf(VoiceIds.KITTEN), voicesUsed())
        read(engine)
        engine.warmUp()
        read(engine)
        assertEquals(1, loaded.size)
        assertEquals(1, spoken.count { it.endsWith(":Hello there.") })
    }

    @Test fun warmingUpGetsTheVoiceThatWouldRead() = runBlocking {
        install(VoiceStore.SUPERTONIC)
        selection.voiceId = VoiceIds.JAMES
        engine().warmUp()
        until { spoken.size == 1 }
        assertEquals(listOf(VoiceIds.JAMES), voicesUsed())
        spoken.clear()
        warm = true
        engine().warmUp()
        until { spoken.size == 1 }
        assertEquals(listOf(VoiceIds.KITTEN), voicesUsed())
    }

    @Test fun aFailedWarmUpLeavesPlayToTryAgain() = runBlocking {
        val engine = engine()
        var tries = 0
        failing = { _, said -> (said == "Hello there.").also { if (it) tries++ } }
        engine.warmUp()
        until { tries == 1 }
        assertTrue(read(engine).isNotEmpty())
    }
}
