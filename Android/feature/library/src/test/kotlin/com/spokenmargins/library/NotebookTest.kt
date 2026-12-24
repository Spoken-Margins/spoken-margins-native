package com.spokenmargins.library

import com.spokenmargins.contracts.Chapter
import com.spokenmargins.contracts.LibraryItem
import com.spokenmargins.contracts.Margin
import com.spokenmargins.contracts.MarginPlace
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class NotebookTest {
    private val item = LibraryItem("e", "Salt", "podcast", mediaURL = "u", durationMs = 1_500_000)
    private fun margin(id: String, ms: Long?, replyTo: String? = null) =
        Margin(id, "e", place = MarginPlace(mediaTimeMs = ms), createdAt = "2026-01-01T00:00:0${id.length}Z", text = id, replyToId = replyTo)

    private fun shape(sections: List<NotebookSection>) = sections.map { s -> s.title to s.threads.map { it.root.id to it.replies.map(Margin::id) } }

    @Test fun chaptersHeadTheMarginsAndRepliesStayUnderTheirParent() {
        val chapters = listOf(Chapter("2", "Roads", startMs = 600_000), Chapter("1", "Money", startMs = 100_000))
        val margins = listOf(margin("late", 700_000), margin("early", 5_000), margin("reply", 1_400_000, "late"), margin("after", 1_500_000))
        assertEquals(
            listOf("Before Money" to listOf("early" to emptyList()), "Roads" to listOf("late" to listOf("reply")),
                "At the end" to listOf("after" to emptyList<String>())),
            shape(notebook(item, margins, chapters, null)),
        )
    }

    @Test fun withoutChaptersEveryTenMinutes() {
        assertEquals(listOf("0:00 to 10:00", "20:00 to 25:00", "Not placed"),
            notebook(item, listOf(margin("a", 1), margin("b", 1_300_000), margin("c", null)), emptyList(), null).map { it.title })
    }

    @Test fun aReplyChainThatLoopsStillEnds() {
        val sections = notebook(item, listOf(margin("a", 1, "bb"), margin("bb", 2, "a")), emptyList(), null)
        assertEquals(2, sections.sumOf { s -> s.threads.sumOf { 1 + it.replies.size } })
    }

    @Test fun sharedTextCarriesPlaceSenderAndWords() {
        val margins = listOf(margin("mine", 754_000).copy(senderName = "Sam"))
        assertTrue(notebookText(item, notebook(item, margins, emptyList(), null)).contains("12:34 · Sam: mine"))
    }
}
