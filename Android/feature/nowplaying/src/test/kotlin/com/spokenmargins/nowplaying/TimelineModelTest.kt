package com.spokenmargins.nowplaying

import com.spokenmargins.contracts.ItemKind
import com.spokenmargins.contracts.ItemOutline
import com.spokenmargins.contracts.MapChapter
import com.spokenmargins.contracts.Margin
import com.spokenmargins.contracts.MarginPlace
import com.spokenmargins.contracts.PlayerState
import com.spokenmargins.contracts.SourceElement
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class TimelineModelTest {
    private val chapters = ItemOutline(chapters = listOf(
        MapChapter("a", "A", startMs = 0), MapChapter("b", "B", startMs = 100), MapChapter("c", "C", startMs = 200)))

    private fun note(id: String, at: Long?, reply: String? = null, created: String = "2026-01-01T00:00:00Z", heard: Boolean = true) =
        Margin(id, "item", place = MarginPlace(mediaTimeMs = at), createdAt = created, replyToId = reply, heard = heard)

    private fun rows(vararg margins: Margin) = timelineRows(ItemKind.Audio, chapters, margins.toList())

    @Test fun marginsSitInTheirChapterAndAfterAHeadingAtTheSameTime() {
        assertEquals(
            listOf("chapter.a", "margin.early", "chapter.b", "margin.on", "chapter.c", "margin.lost"),
            rows(note("lost", null), note("on", 100), note("early", 99)).map { it.id })
    }

    @Test fun aReplyStaysUnderItsParentEvenWhenMadeElsewhere() {
        val result = rows(note("parent", 50), note("reply", 250, reply = "parent"), note("next", 60), note("orphan", 210, reply = "gone"))
        assertEquals(listOf("chapter.a", "margin.parent", "margin.reply", "margin.next", "chapter.b", "chapter.c", "margin.orphan"),
            result.map { it.id })
        assertEquals(listOf(0, 1, 0, 0), result.filterIsInstance<TimelineRow.Note>().map { it.depth })
    }

    @Test fun repliesThatAnswerEachOtherAreNotLost() {
        val ids = rows(note("x", 1, reply = "y"), note("y", 2, reply = "x")).map { it.id }
        assertEquals(setOf("margin.x", "margin.y"), ids.filter { it.startsWith("margin") }.toSet())
    }

    @Test fun textGetsABeginningAndItsPicturesOnlyWhenNoChapterStartsThere() {
        val outline = ItemOutline(overview = "About", chapters = listOf(MapChapter("a", "A", charStart = 10)),
            elements = listOf(SourceElement("p", "picture", 5, "Pic")))
        assertEquals(listOf("beginning", "element.p", "chapter.a"), timelineRows(ItemKind.Text, outline, emptyList()).map { it.id })
    }

    @Test fun foldingOpensOnlyThePlayingChapterThenFollowsPlayback() {
        val rows = rows(note("m1", 10), note("m2", 110), note("m3", 210))
        var folding = ChapterFolding().sync(rows, "chapter.a")
        assertEquals(setOf("chapter.b", "chapter.c"), folding.folded)
        folding = folding.sync(rows, "chapter.b")
        assertEquals(setOf("chapter.a", "chapter.c"), folding.folded)
        assertEquals(listOf("chapter.a", "chapter.b", "margin.m2", "chapter.c"), folding.visible(rows).map { it.id })
    }

    @Test fun aChapterTheListenerHandledIsLeftAsTheyPutIt() {
        val rows = rows(note("m1", 10), note("m2", 110), note("m3", 210))
        var folding = ChapterFolding().sync(rows, "chapter.a").toggle("chapter.c", rows)
        folding = folding.sync(rows, "chapter.b").sync(rows, "chapter.c").sync(rows, "chapter.a")
        assertEquals(setOf("chapter.b"), folding.folded)
    }

    @Test fun anUnknownPlaceChangesNothingAndAnEmptyChapterNeverFolds() {
        val rows = rows(note("m1", 10))
        val folding = ChapterFolding().sync(rows, "chapter.a")
        assertEquals(folding, folding.sync(rows, null))
        assertEquals(folding, folding.toggle("chapter.b", rows))
    }

    @Test fun aFoldedChapterSaysWhatIsNew() {
        assertEquals("2 rows hidden, new inside", hiddenText(rows(note("m", 1), note("n", 2, heard = false)).drop(1).take(2)))
    }

    @Test fun nearbyIsJustAfterTheMarginNotLongAfter() {
        val margins = listOf(note("m", 100_000))
        fun near(at: Long) = nearbyMargins(margins, ItemKind.Audio, PlayerState(positionMs = at), null).isNotEmpty()
        assertEquals(listOf(false, true, true, true, false), listOf(94_000L, 95_000L, 100_000L, 130_000L, 130_001L).map(::near))
    }

    @Test fun theCurrentChapterIsTheLastOneReached() {
        assertNull(currentChapter(listOf(MapChapter("a", "A", startMs = 10)), ItemKind.Audio, 9))
        assertEquals("B", currentChapter(chapters.chapters, ItemKind.Audio, 199)?.title)
    }

    @Test fun aTapStartsAtItsSentence() {
        val words = "First one. “Second,” she said. Third?\nFourth 3.5 miles."
        fun at(word: String) = words.substring(sentenceStart(words, words.indexOf(word) + 1))
        assertEquals(words, at("First"))
        assertEquals(words.substring(words.indexOf('“')), at("said"))
        assertEquals("Third?\nFourth 3.5 miles.", at("Third"))
        assertEquals("Fourth 3.5 miles.", at("miles"))
    }

    @Test fun findIgnoresCaseAndNeverOverlaps() {
        assertEquals(listOf(0, 5), matches("Tide tide", "tide"))
        assertEquals(listOf(0, 2), matches("aaaaa", "aa"))
        assertEquals(emptyList<Int>(), matches("aaaaa", "a"))
        assertEquals(emptyList<Int>(), matches("aaaaa", "  "))
    }

    @Test fun queueRowsMoveWithinBounds() {
        assertEquals(listOf("b", "a", "c"), listOf("a", "b", "c").moved(1, 0))
        assertEquals(listOf("a", "b"), listOf("a", "b").moved(0, -1))
    }
}
