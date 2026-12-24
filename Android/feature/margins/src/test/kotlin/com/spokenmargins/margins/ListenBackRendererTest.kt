package com.spokenmargins.margins

import com.spokenmargins.contracts.Margin
import com.spokenmargins.contracts.MarginPlace
import com.spokenmargins.contracts.fakes.FakeNarration
import com.spokenmargins.contracts.fakes.Samples
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.nio.ByteBuffer
import java.nio.ByteOrder

class ListenBackRendererTest {
    @get:Rule val folder = TemporaryFolder()

    private val items = listOf(Samples.article, Samples.episode)
    private val spoken = Samples.margins[0]
    private val written = Samples.margins[2]
    private val friend = Samples.margins[1].copy(replyToId = spoken.id)

    @Test fun theScriptNamesTheSourceLeadsInAndReadsReplies() {
        val plan = ListenBackPlan(listOf(spoken, written), 2, 0)
        val script = listenBackScript(plan, items, listOf(spoken, written, friend)).map { it.segment }
        assertEquals(Segment.Line("Your week. 2 Margins from 2 episodes and articles."), script[0])
        assertEquals(Segment.Line("The history of salt."), script[1])
        assertEquals(Segment.LeadIn(spoken.itemId, 754_000, null), script[2])
        assertEquals(Segment.Tone, script[3])
        assertEquals(Segment.Audio(spoken.audioPath!!, spoken.text), script[4])
        assertEquals(Segment.Line("Sam replied."), script[5])
        assertTrue(Segment.Line("You wrote: Lovely opening line.") in script)
        assertTrue(Segment.Line("The sea was the first clock.") in script)
        assertEquals(Segment.Line("That's your week."), script.last())
    }

    /** One second of sound for any file but "gone", at half the episode's rate. */
    private val decoder = AudioDecoder { path, from, to ->
        if (path == "gone") null else Pcm(12_000, ShortArray(((if (to == Long.MAX_VALUE) 1_000 else to - from) * 12).toInt()) { 100 })
    }

    @Test fun chaptersStartWhereEachMarginDoesAndTheFileIsAWholeWav() = runBlocking {
        val script = listOf(
            ScriptPart(null, Segment.Gap(500)),
            ScriptPart("a", Segment.LeadIn("episode", 20_000, null), "A"),
            ScriptPart("a", Segment.Audio("a.m4a", null), "A"),
            ScriptPart("b", Segment.Audio("gone", null), "B"),
            ScriptPart("b", Segment.Gap(500), "B"),
        )
        val out = folder.root.resolve("week.wav")
        val made = ListenBackRenderer(FakeNarration(), decoder, { "episode.mp3" }, Dispatchers.Unconfined).render(script, out)
        // 0.5 s, then 8 s of the source and 1 s of voice; the missing recording with no words adds nothing.
        assertEquals(listOf(500L, 9_500L), made.chapters.map { it.startMs })
        assertEquals(listOf("a", "b"), made.marginIds)
        assertEquals(10_000L, made.durationMs)
        val bytes = out.readBytes()
        assertEquals(44 + 10 * EPISODE_RATE * 2, bytes.size)
        assertEquals("RIFF", String(bytes, 0, 4))
        assertEquals(bytes.size - 44, ByteBuffer.wrap(bytes, 40, 4).order(ByteOrder.LITTLE_ENDIAN).int)
        assertEquals(listOf("week.wav"), folder.root.list()!!.toList())
    }

    @Test fun aRecordingThatCannotBeReadIsReadAloudFromItsWords() = runBlocking {
        // FakeNarration says any line in one second.
        val made = ListenBackRenderer(FakeNarration(), decoder, { null }, Dispatchers.Unconfined).render(
            listOf(ScriptPart("a", Segment.Audio("gone", "words")), ScriptPart("a", Segment.LeadIn("x", 9_000, "before"))),
            folder.root.resolve("w.wav"))
        assertEquals(2_000L, made.durationMs)
    }
}
