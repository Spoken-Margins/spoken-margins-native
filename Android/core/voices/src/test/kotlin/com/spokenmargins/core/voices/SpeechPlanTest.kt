package com.spokenmargins.core.voices

import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The Swift plan as Kotlin sees it: what is read, and which UTF-16 stretch of the text each chunk covers. */
class SpeechPlanTest {
    private val sentences = (1..60).joinToString(" ") { "This is sentence number $it of a long article about reading aloud." }

    private suspend fun all(text: String, from: Int, limit: Int): List<SpeechRules.Chunk> {
        val out = mutableListOf<SpeechRules.Chunk>()
        var skip = 0
        // A page that did not move on would go round for ever.
        repeat(2_000) {
            val plan = SpeechRules.plan(text, from, skip, limit)
            out += plan.chunks
            val next = plan.next ?: return out
            assertTrue("the page after $skip is $next", next > skip)
            skip = next
        }
        error("the plan never ended")
    }

    @Test fun nothingToRead() = runBlocking {
        assertEquals(0, SpeechRules.plan("", 0).chunks.size)
        assertEquals(0, SpeechRules.plan("  \n ", 0).chunks.size)
        assertEquals(0, SpeechRules.plan(sentences, sentences.length + 50).chunks.size)
    }

    @Test fun chunksCoverTheTextInOrderAndTheFirstIsShort() = runBlocking {
        val chunks = all(sentences, 0, 100)
        assertEquals(0, chunks.first().charStart)
        assertEquals(sentences.length, chunks.last().charEnd)
        chunks.zipWithNext { a, b -> assertEquals(a.charEnd, b.charStart) }
        assertTrue("first is ${chunks.first().text}", chunks.first().text.length <= 90)
        assertTrue(chunks.drop(1).all { it.text.length <= 180 })
        assertEquals(sentences, chunks.joinToString(" ") { it.text })
    }

    @Test fun pagesMakeTheSamePlanAsOnePage() = runBlocking {
        val whole = all(sentences, 0, 1_000)
        for (limit in listOf(1, 2, 7)) {
            val paged = all(sentences, 0, limit)
            assertEquals("limit $limit", whole, paged)
        }
    }

    @Test fun startsAtTheWordThatHoldsThePlace() = runBlocking {
        val at = sentences.indexOf("sentence number 30") + 3
        val first = SpeechRules.plan(sentences, at).chunks.first()
        assertTrue(first.text, first.text.startsWith("sentence number 30 "))
        assertEquals(at, first.charStart)
    }

    @Test fun offsetsAreUtf16() = runBlocking {
        val text = "Rockets 🚀🚀 flew all afternoon over the harbour and the old town. The café’s naïve owner waved at them."
        val chunks = all(text, 0, 100)
        assertEquals(text.length, chunks.last().charEnd)
        val from = text.indexOf("café")
        val later = SpeechRules.plan(text, from).chunks.first()
        assertEquals(from, later.charStart)
        assertTrue(later.text, later.text.startsWith("café"))
    }

    @Test fun addressesAreNotSpelledOut() = runBlocking {
        val text = "Read **this** now. It is at https://example.com/a/very/long/path?q=1 for later."
        val said = all(text, 0, 100).joinToString(" ") { it.text }
        assertTrue(said, "https" !in said && "example" !in said)
    }

    @Test fun aFootnoteIsReadWhereItIsCitedAndCoversNoText() = runBlocking {
        val text = "The tower is very old.[^1] It still stands above the river and the market square today.\n\n" +
            "Another paragraph follows with more words in it.\n\n[^1]: It was built by the guild of masons."
        val chunks = all(text, 0, 100)
        val note = chunks.first { "guild of masons" in it.text }
        assertEquals(note.charStart, note.charEnd)
        assertTrue(chunks.indexOf(note) < chunks.indexOfFirst { "Another paragraph" in it.text })
        for (limit in 1..3) {
            assertEquals("limit $limit", chunks, all(text, 0, limit))
        }
    }

    @Test fun theLastPageSaysSo() = runBlocking {
        assertNull(SpeechRules.plan("Short enough.", 0).next)
    }
}
