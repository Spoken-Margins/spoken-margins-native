package com.spokenmargins.library

import com.spokenmargins.contracts.ItemCollection
import com.spokenmargins.contracts.LibraryItem
import com.spokenmargins.contracts.Margin
import com.spokenmargins.contracts.MarginPlace
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class LibraryRulesTest {
    private fun item(id: String, title: String = id, created: String = "2026-01-01T00:00:00Z", finished: Boolean = false,
        progress: Float? = null, type: String = "text", url: String? = null, author: String? = null, source: String? = null) =
        LibraryItem(id, title, type, createdAt = created, finished = finished, progress = progress, sourceURL = url, author = author, sourceTitle = source)

    private fun friend(item: String, heard: Boolean = false, at: String = "2026-03-01T00:00:00Z", name: String? = "Sam") =
        Margin("m-$item-$at", item, place = MarginPlace(), createdAt = at, senderName = name, layerId = "l", heard = heard)

    private fun ids(rows: List<LibraryRow>) = rows.map { it.id }

    @Test fun unfinishedKeepsAFinishedItemWhileAFriendsMarginsAreNew() {
        val all = rows(listOf(item("done", finished = true), item("replied", finished = true), item("open")),
            listOf(friend("replied"), friend("done", heard = true)))
        assertEquals(listOf("replied", "open"), ids(visibleRows(all, LibraryQuery())))
        assertEquals(1, finishedHiddenCount(all, LibraryQuery()))
        assertEquals(2, finishedHiddenCount(all, LibraryQuery(listening = Listening.Unplayed)))
        assertEquals(0, finishedHiddenCount(all, LibraryQuery(listening = Listening.All)))
    }

    @Test fun aFriendsNewArrivalBringsAnOldItemForward() {
        val all = rows(listOf(item("new", created = "2026-02-01T00:00:00Z"), item("old")), listOf(friend("old")))
        assertEquals(listOf("old", "new"), ids(visibleRows(all, LibraryQuery())))
    }

    @Test fun listeningStates() {
        val all = rows(listOf(item("fresh"), item("half", progress = 0.5f), item("done", finished = true, progress = 1f)), emptyList())
        fun shown(state: Listening) = ids(visibleRows(all, LibraryQuery(listening = state))).toSet()
        assertEquals(setOf("fresh"), shown(Listening.Unplayed))
        assertEquals(setOf("half"), shown(Listening.InProgress))
        assertEquals(setOf("done"), shown(Listening.Completed))
        assertEquals(setOf("fresh", "half", "done"), shown(Listening.All))
    }

    @Test fun searchFindsTitleSourceAuthorAndSender() {
        val all = rows(listOf(item("a", "Café society"), item("b", "Rope", author = "Zoë Brandt"), item("c", "Salt", source = "Long Now Radio"),
            item("d", "Tides")), listOf(friend("d", name = "Renée")))
        val table = mapOf("cafe" to "a", "CAFÉ " to "a", "Cafe\u0301" to "a", "zoe" to "b", "long now" to "c", "renee" to "d", "tides" to "d")
        for ((typed, id) in table) assertEquals("search '$typed'", listOf(id), ids(visibleRows(all, LibraryQuery(search = typed))))
        assertTrue(visibleRows(all, LibraryQuery(search = "harbour")).isEmpty())
        assertEquals(4, visibleRows(all, LibraryQuery(search = "   ")).size)
        assertEquals("From Renée", matchedSenderLine(all.last(), "renee"))
        assertNull(matchedSenderLine(all.last(), "tides"))
    }

    @Test fun titleSortReadsNumbersAsNumbers() {
        val all = rows(listOf(item("1", "Part 10"), item("2", "part 2"), item("3", "Alpha")), emptyList())
        assertEquals(listOf("3", "2", "1"), ids(visibleRows(all, LibraryQuery(sort = Sort.Title))))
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

    @Test fun pinnedChoicesFollowUnheardThenOwnMargins() {
        val item = LibraryItem("e", "E", "podcast", mediaURL = "u", durationMs = 1_000_000)
        val own = Margin("o", "e", place = MarginPlace(mediaTimeMs = 5), createdAt = "2026-01-01T00:00:00Z", audioDurationMs = 70_000)
        val theirs = Margin("f", "e", place = MarginPlace(mediaTimeMs = 9), createdAt = "2026-01-02T00:00:00Z", senderName = "Sam", heard = false)
        assertEquals("Skip to Sam's Margins · 1 min", listeningChoices(item, listOf(own, theirs)).secondary?.title)
        assertEquals("Hear your Margins · 1 min", listeningChoices(item, listOf(own, theirs.copy(heard = true))).secondary?.title)
        assertNull(listeningChoices(item, emptyList()).secondary)
        assertEquals("Replay", listeningChoices(item.copy(finished = true), emptyList()).primary)
        assertEquals("Continue", listeningChoices(item.copy(progress = 0.2f), emptyList()).primary)
    }
}
