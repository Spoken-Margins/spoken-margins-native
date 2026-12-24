package com.spokenmargins.library

import com.spokenmargins.contracts.ItemCollection
import com.spokenmargins.contracts.LibraryItem
import com.spokenmargins.contracts.Margin
import com.spokenmargins.contracts.MarginPlace
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class LibraryRulesTest {
    private fun item(id: String, title: String = id, created: String = "2026-01-01T00:00:00Z", finished: Boolean = false,
        progress: Float? = null, type: String = "text", url: String? = null, author: String? = null, source: String? = null) =
        LibraryItem(id, title, type, createdAt = created, finished = finished, progress = progress, sourceURL = url, author = author, sourceTitle = source)

    private fun friend(item: String, heard: Boolean = false, at: String = "2026-03-01T00:00:00Z", name: String? = "Sam") =
        Margin("m-$item-$at", item, place = MarginPlace(), createdAt = at, senderName = name, layerId = "l", heard = heard)

    private fun ids(rows: List<LibraryRow>) = rows.map { it.id }

    @Test fun aSenderOnlyMatchSaysWhoSentIt() {
        val row = rows(listOf(item("d", "Tides")), listOf(friend("d", name = "Renée"))).single()
        assertEquals("From Renée", matchedSenderLine(row, "renee"))
        assertNull(matchedSenderLine(row, "tides"))
        assertNull(matchedSenderLine(row, "   "))
    }

    @Test fun marginsCountTheListenersOwnAndFriends() {
        val row = rows(listOf(item("a").copy(marginCount = 2, friendMarginCount = 3, newFriendMarginCount = 1)), emptyList()).single()
        assertEquals("5 Margins, 1 new from a friend", marginsSpoken(row))
    }

    @Test fun contentTypes() {
        val table = listOf(
            item("x", type = "pdf") to ContentType.Pdf, item("x", type = "EPUB") to ContentType.Epub,
            item("x", type = "text", url = "https://arxiv.org/a.PDF") to ContentType.Pdf,
            item("x", type = "text", url = "https://example.com/post") to ContentType.Article,
            item("x", type = "text", url = "note://12") to ContentType.Text,
            item("x", type = "transcript_backed_media") to ContentType.Podcast, item("x", type = "audiobook") to ContentType.Audiobook,
        )
        for ((value, type) in table) assertEquals("${value.mediaType} ${value.sourceURL}", type, contentType(value))
    }

    @Test fun bylineNeverShowsAnInternalAddressOrTheTitleAgain() {
        assertEquals("arxiv.org", byline(item("x", source = "https://www.arxiv.org/abs/1")))
        assertNull(byline(item("x", source = "note://abc")))
        assertEquals("Ann", byline(item("x", "Salt", source = "salt", author = "Ann")))
    }

    @Test fun lengthsSayWhatIsLeft() {
        val episode = LibraryRow(LibraryItem("e", "E", "podcast", durationMs = 2_520_000, progress = 0.5f))
        assertEquals("21 min", progressWords(episode).visible)
        assertEquals("50 percent listened, 21 minutes left", progressWords(episode).spoken)
        val text = LibraryRow(LibraryItem("t", "T", "text", textCharacterCount = 50_400))
        assertEquals("1 h", progressWords(text).visible)
        assertEquals("30 min", progressWords(text, speed = 2f).visible)
        assertEquals("under 1 min", shortTime(59.0))
    }

    @Test fun aCollectionContinuesAtItsFirstUnfinishedItem() {
        val all = rows(listOf(item("a", finished = true), item("b"), item("c", finished = true), item("d")), emptyList())
        val group = collectionRows(listOf(ItemCollection("k", "K", listOf("a", "b", "c", "gone", "d"))), all).single()
        assertEquals("b", group.next?.id)
        assertEquals(listOf("d"), group.queue)
        assertEquals("Continue", group.playTitle)
        assertEquals("4 items · 2 finished", group.detail)
    }

    private val episode = LibraryItem("e", "E", "podcast", mediaURL = "u", durationMs = 1_000_000)
    private val own = Margin("o", "e", place = MarginPlace(mediaTimeMs = 5), createdAt = "2026-01-01T00:00:00Z", audioDurationMs = 70_000)
    private val theirs = Margin("f", "e", place = MarginPlace(mediaTimeMs = 600_000), createdAt = "2026-01-02T00:00:00Z", senderName = "Sam", heard = false)

    @Test fun pinnedChoicesFollowUnheardThenOwnMargins() {
        assertEquals("Skip to Sam's Margins · 1 min", listeningChoices(episode, listOf(own, theirs)).secondary?.title)
        assertEquals("Hear your Margins · 1 min", listeningChoices(episode, listOf(own, theirs.copy(heard = true))).secondary?.title)
        assertNull(listeningChoices(episode, emptyList()).secondary)
        assertEquals("Replay", listeningChoices(episode.copy(finished = true), emptyList()).primary.title)
        assertEquals("Continue", listeningChoices(episode.copy(progress = 0.2f), emptyList()).primary.title)
    }

    @Test fun marginsAlreadyPassedAreOfferedFirstOrLeftOut() {
        val past = listeningChoices(episode.copy(progress = 0.8f), listOf(theirs))
        assertEquals(Choice("Hear Sam's Margins first · 1 min", Start.Review(listOf("f"), true)), past.primary)
        assertEquals(Choice("Listen without them", Start.Without(listOf("f"))), past.secondary)
        assertEquals("Play from the start", listeningChoices(episode.copy(progress = 1f, finished = true), listOf(theirs)).secondary?.title)
        assertEquals("Continue", listeningChoices(episode.copy(progress = 0.5f), listOf(theirs)).primary.title)
    }

    @Test fun theAssignmentLeadsItsCollection() {
        val all = rows(listOf(item("a"), item("b"), item("c")), emptyList())
        val group = collectionRows(listOf(ItemCollection("k", "K", listOf("a", "b", "c"), assignmentItemId = "c")), all).single()
        assertEquals(listOf("c", "a", "b"), group.members.map { it.id })
        assertEquals(listOf("Assignment", "Readings", null), group.members.indices.map(group::caption))
        val gone = collectionRows(listOf(ItemCollection("k", "K", listOf("a"), assignmentItemId = "zz")), all).single()
        assertNull(gone.caption(0))
    }

    @Test fun movingInTheQueue() {
        val ids = listOf("a", "b", "c")
        assertEquals(listOf("b", "c", "a"), moved(ids, 0, 9))
        assertEquals(listOf("c", "a", "b"), moved(ids, 2, -3))
        assertEquals(ids, moved(ids, 5, 0))
    }
}
