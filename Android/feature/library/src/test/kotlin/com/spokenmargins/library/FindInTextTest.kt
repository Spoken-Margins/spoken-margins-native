package com.spokenmargins.library

import com.spokenmargins.contracts.Chapter
import org.junit.Assert.assertEquals
import org.junit.Test

class FindInTextTest {
    private fun found(query: String, text: String) = findInText(query, text).matches.map { text.substring(it.start, it.end) }

    @Test fun neighbouringSpellingsMatch() {
        val table = listOf(
            Triple("sea", "The Sea, the sea.", listOf("Sea", "sea")),
            Triple("don't", "I don’t know", listOf("don’t")),
            Triple("\"yes\"", "He said “yes” twice", listOf("“yes”")),
            Triple("cafe\u0301", "A café here", listOf("café")),
            Triple("café", "A cafe\u0301 here", listOf("cafe\u0301")),
            Triple("file", "one ﬁle", listOf("ﬁle")),
            Triple("first clock", "the first \n\t clock", listOf("first \n\t clock")),
            Triple("hyphenation", "about hyphen-\nation here", listOf("hyphen-\nation")),
            Triple("well-known", "a well-\nknown fact", listOf("well-\nknown")),
            Triple("cooperate", "we co\u00ADoperate", listOf("co\u00ADoperate")),
            Triple("tides", "no match here", emptyList()),
            Triple("   ", "anything", emptyList()),
            Triple("", "anything", emptyList()),
            Triple("a longer query than the text", "short", emptyList()),
        )
        for ((query, text, expected) in table) assertEquals("'$query' in '$text'", expected, found(query, text))
    }

    @Test fun offsetsCountUtf16SoPlaybackLandsOnTheMatch() {
        val text = "🌊🌊 the sea"
        assertEquals(text.indexOf("sea"), findInText("sea", text).matches.single().start)
    }

    @Test fun excerptBoldsTheMatchAndNamesTheChapter() {
        val text = "Intro. " + "x".repeat(60) + " The salt roads run north. " + "y".repeat(60)
        val match = findInText("salt roads", text, listOf(Chapter("a", "Intro", charStart = 0), Chapter("b", "Salt", charStart = 60))).matches.single()
        assertEquals("salt roads", match.excerpt.substring(match.boldStart, match.boldEnd))
        assertEquals("Salt", match.chapter)
        assertEquals('…', match.excerpt.first())
        assertEquals('…', match.excerpt.last())
    }

    @Test fun resultsStopAtTheCap() {
        val result = findInText("a", "a ".repeat(150))
        assertEquals(MAX_MATCHES, result.matches.size)
        assertEquals(true, result.hasMore)
        assertEquals(false, findInText("a", "a ".repeat(100)).hasMore)
    }
}
