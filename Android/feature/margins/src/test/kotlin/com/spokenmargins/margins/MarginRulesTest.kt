package com.spokenmargins.margins

import com.spokenmargins.contracts.ItemCollection
import com.spokenmargins.contracts.Margin
import com.spokenmargins.contracts.MarginPlace
import com.spokenmargins.contracts.fakes.Samples
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import java.time.Instant
import java.time.ZoneOffset

private fun margin(
    id: String, item: String = "i", at: Long? = null, char: Int? = null, created: String = "2026-12-23T10:00:00Z",
    sender: String? = null, reply: String? = null, starred: Boolean = false, heard: Boolean = true, text: String = id,
) = Margin(id, item, place = MarginPlace(at, char), createdAt = created, senderName = sender, replyToId = reply,
    starred = starred, heard = heard, text = text)

class MarginRulesTest {
    private val now = Instant.parse("2026-12-24T12:00:00Z")

    @Test fun marginsReadInSourceOrderWithUnplacedLast() {
        val all = listOf(margin("none"), margin("late", at = 9_000), margin("early", at = 1_000))
        assertEquals(listOf("early", "late", "none"), all.sortedWith(sourceOrder).map { it.id })
    }

    /** A friend's ids are made at import, so a tie on place and time keeps the order the bridge gave, the packet's. */
    @Test fun marginsAndRepliesTiedOnPlaceAndTimeKeepTheOrderGiven() {
        val roots = listOf("d", "a", "c").map { margin(it, at = 5_000, sender = "Sam") }
        val replies = listOf("z", "b", "y").map { margin(it, at = 5_000, sender = "Sam", reply = "d") }
        assertEquals(listOf("d", "z", "b", "y", "a", "c"), threads(roots + replies).map { it.margin.id })
    }

    @Test fun repliesSitUnderWhatTheyAnswerAndOrphansSaySo() {
        val rows = threads(listOf(margin("theirs", at = 5_000, sender = "Sam"), margin("mine", at = 1_000, reply = "theirs"),
            margin("lost", at = 2_000, reply = "gone")))
        assertEquals(listOf("lost" to 0, "theirs" to 0, "mine" to 1), rows.map { it.margin.id to it.depth })
        assertEquals(MISSING_PARENT_NOTE, rows.first().note)
    }

    @Test fun twoMarginsAnsweringEachOtherAreBothShown() {
        val rows = threads(listOf(margin("a", reply = "b"), margin("b", reply = "a")))
        assertEquals(setOf("a", "b"), rows.map { it.margin.id }.toSet())
        assertEquals(2, rows.size)
    }

    @Test fun mineGroupsByItemNewestFirstAndSharedKeepsTheConversationWhole() {
        val all = listOf(margin("old", "a", created = "2026-12-20T10:00:00Z"), margin("new", "b"),
            margin("theirs", "a", sender = "Sam", heard = false), margin("mine", "a", reply = "theirs", created = "2026-12-21T10:00:00Z"))
        val mine = groups(all, emptyList(), emptyList(), MarginFilter.Mine, MarginScope.Everything, "")
        assertEquals(listOf("b", "a"), mine.map { it.itemId })
        assertEquals(listOf(true, false), mine.map { it.newest })
        val shared = groups(all, emptyList(), emptyList(), MarginFilter.Shared, MarginScope.Everything, "").single()
        assertEquals(listOf("theirs", "mine"), shared.rows.map { it.margin.id })
        assertEquals(1, shared.count)
        assertEquals(1, shared.newCount)
    }

    @Test fun searchIgnoresCaseAndAccentsAndScopeNarrows() {
        val all = listOf(margin("1", "a", text = "Café by the sea"), margin("2", "b", text = "Salt"))
        fun ids(query: String, scope: MarginScope = MarginScope.Everything) =
            groups(all, emptyList(), listOf(ItemCollection("c", "C", listOf("b"))), MarginFilter.Mine, scope, query).map { it.itemId }
        assertEquals(listOf("a"), ids("  CAFE "))
        assertEquals(listOf("b"), ids("", MarginScope.Collection("c")))
        assertEquals(emptyList<String>(), ids("cafe", MarginScope.Item("b")))
    }

    @Test fun momentLeadsInExceptForYourOwnWrittenMargin() {
        assertEquals(60_000L, momentOf(margin("own", at = 60_000))!!.mediaTimeMs)
        assertEquals(30_000L, momentOf(margin("sam", at = 60_000, sender = "Sam"))!!.mediaTimeMs)
        assertEquals(0L, momentOf(margin("sam", at = 5_000, sender = "Sam"))!!.mediaTimeMs)
        assertNull(momentOf(margin("none")))
    }

    @Test fun wordingForCountsPlacesAndUnnamedFriends() {
        assertEquals("1 Margin", countText(1))
        assertEquals("Newest · 2 Margins · 1 new", itemLine(2, 1, newest = true))
        for (label in listOf(null, "", "  ", "Someone", "UNSIGNED SENDER", "Imported collection")) assertEquals("A friend", friendName(label))
        assertEquals("Ana", friendName(" Ana "))
        assertEquals("25%", placeWords(MarginPlace(charStart = 25), 100))
        assertEquals("In the text", placeWords(MarginPlace(charStart = 25)))
        assertEquals("No place", placeWords(MarginPlace()))
        assertEquals("Ch 1 · 1:00 · Wed", placeLine(margin("m", at = 60_000), null, "Ch 1", now, ZoneOffset.UTC))
    }

    @Test fun newFromFriendsNamesTheFriendAndTheItemOnlyWhenThereIsOne() {
        val item = Samples.article
        val one = listOf(margin("a", item.id, sender = "Sam", heard = false))
        assertEquals("1 new Margin from Sam · ${item.title}", newFromFriends(one, listOf(item), emptyList(), MarginScope.Everything)!!.text)
        val two = one + margin("b", "other", sender = "Ana", heard = false)
        val news = newFromFriends(two, listOf(item), emptyList(), MarginScope.Everything)!!
        assertNull(news.itemId)
        assertEquals("2 new Margins from friends on 2 episodes or articles", news.text)
    }
}

class ListenBackPlannerTest {
    private val now = Instant.parse("2026-12-24T12:00:00Z")
    private fun plan(all: List<Margin>, heard: Set<String> = emptySet(), sorted: Set<String> = emptySet()) =
        ListenBackPlanner.plan(all, heard, sorted, now, ZoneOffset.UTC)

    private val week = listOf(margin("1", "a", at = 9_000, created = "2026-12-22T10:00:00Z"),
        margin("2", "b", created = "2026-12-23T10:00:00Z"), margin("3", "a", at = 1_000))

    @Test fun needsThreeOwnMarginsOnTwoDays() {
        assertNull(plan(week.take(2)))
        assertNull(plan(week.map { it.copy(createdAt = "2026-12-23T10:00:00Z") }))
        assertNull(plan(week.dropLast(1) + margin("f", sender = "Sam")))
        assertNull(plan(week.map { it.copy(createdAt = it.createdAt.replace("2026-12", "2026-11")) }))
    }

    @Test fun aMarkWithNothingWrittenSaysSoAndStaysOutOfTheWeek() {
        val mark = margin("m", "a", at = 5_000).copy(text = null, mark = true)
        assertEquals("Marked spot", words(mark))
        assertEquals(listOf("3", "1", "2"), plan(week + mark)!!.ids)
        assertEquals("answered", words(mark.copy(text = "answered")))
    }

    @Test fun sourcesInTheOrderFirstMarkedThenSourceOrder() = assertEquals(listOf("3", "1", "2"), plan(week)!!.ids)

    @Test fun sortedMarginsStayOutUntilTheWeekIsAllSorted() {
        assertEquals(listOf("3", "2"), plan(week, sorted = setOf("1"))!!.ids)
        assertEquals(3, plan(week, sorted = setOf("1", "2", "3"))!!.margins.size)
    }

    @Test fun aLongWeekKeepsTheStarredWithinFifteenMinutes() {
        val long = (1..20).map {
            Margin("$it", "a", place = MarginPlace(it * 600_000L), createdAt = "2026-12-2${2 + it % 2}T10:00:00Z",
                audioPath = "x", audioDurationMs = 90_000, starred = it == 20)
        }
        val chosen = plan(long)!!
        assertEquals(true, "20" in chosen.ids)
        assertEquals(true, chosen.estimatedMs <= 15 * 60_000)
        assertEquals(20, chosen.weekTotal)
    }
}
