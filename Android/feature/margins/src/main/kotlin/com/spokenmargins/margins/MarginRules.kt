package com.spokenmargins.margins

import com.spokenmargins.contracts.ItemCollection
import com.spokenmargins.contracts.LibraryItem
import com.spokenmargins.contracts.Margin
import com.spokenmargins.contracts.MarginPlace
import com.spokenmargins.design.clock
import java.text.Normalizer
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale

/*
 * The Margins tab's ordering and wording. The screens see only the contract's `Margin`, not SessionKit's records, so
 * these follow SessionKit's `MarginGroupOrdering`, `MarginSourceOrder`, `MarginCountText`, `MarginRowWording`,
 * `MarginThreadPresentation` and `SharedMarginGroups`. Change one there, change it here.
 */

const val MISSING_PARENT_NOTE = "Reply to a Margin that isn't on this phone"

/** iPhone's `MarginMoment.defaultLeadInMs`: "Play this moment" starts this far before the Margin. */
const val LEAD_IN_MS = 30_000L

val Margin.isFriends: Boolean get() = senderName != null || layerId != null
val Margin.isSpoken: Boolean get() = audioPath != null
/** A silent mark nobody has written on yet: a place, with nothing to hear, read or share (#6854). */
val Margin.isBareMark: Boolean get() = mark && !isSpoken && text.isNullOrBlank()
val Margin.hasPlace: Boolean get() = place.mediaTimeMs != null || place.charStart != null

fun createdAt(margin: Margin): Instant = runCatching { Instant.parse(margin.createdAt) }.getOrDefault(Instant.EPOCH)

fun countText(count: Int): String = if (count == 1) "1 Margin" else "${count.coerceAtLeast(0)} Margins"

fun itemLine(count: Int, newCount: Int, newest: Boolean): String {
    val line = (if (newest) "Newest · " else "") + countText(count)
    return if (newCount > 0) "$line · $newCount new" else line
}

/** "A friend" for a sender with no name, whatever stand-in was stored. */
fun friendName(label: String?): String {
    val name = label?.trim().orEmpty()
    val standIns = setOf("", "someone", "unsigned sender", "imported collection")
    return if (fold(name) in standIns) "A friend" else name
}

fun fold(text: String): String = Normalizer.normalize(text.trim(), Normalizer.Form.NFD)
    .replace(Regex("\\p{Mn}+"), "").lowercase(Locale.ROOT)

/** Every word of the query, in any of the fields, ignoring case and accents. */
fun matches(query: String, vararg fields: String?): Boolean {
    val wanted = fold(query)
    return wanted.isEmpty() || fold(fields.filterNotNull().joinToString(" ")).contains(wanted)
}

fun day(instant: Instant, now: Instant, zone: ZoneId = ZoneId.systemDefault(), locale: Locale = Locale.getDefault()): String {
    val recent = now.epochSecond - instant.epochSecond < 7 * 86_400
    return DateTimeFormatter.ofPattern(if (recent) "EEE" else "EEE d MMM", locale).format(instant.atZone(zone))
}

/** "1:03", "42%" or "No place": where the Margin sits, without the day. [textLength] is the item's, for text. */
fun placeWords(place: MarginPlace, textLength: Int? = null): String = when {
    place.mediaTimeMs != null -> clock(place.mediaTimeMs!!)
    place.charStart != null ->
        if (textLength != null && textLength > 0) "${(place.charStart!! * 100L / textLength).coerceIn(0, 100)}%" else "In the text"
    else -> "No place"
}

fun placeLine(margin: Margin, textLength: Int?, chapter: String?, now: Instant, zone: ZoneId = ZoneId.systemDefault()): String =
    listOfNotNull(chapter?.takeIf { it.isNotBlank() && margin.hasPlace }, placeWords(margin.place, textLength),
        day(createdAt(margin), now, zone)).joinToString(" · ")

/** Words to show for a Margin, and never a blank row. */
fun words(margin: Margin): String = margin.text?.takeIf { it.isNotBlank() }
    ?: if (margin.isBareMark) "Marked spot" else if (margin.transcribing) "Transcribing…" else if (margin.transcriptFailed) "No words were recognised. The recording is saved."
    else if (margin.isSpoken) "No words yet. The recording is saved." else "Empty Margin"

/**
 * Within an item, Margins read in the order they sit in the source; those with no place come last (#777). Ties are left
 * as given: the bridge hands a packet's same-second Margins over in record order, and a friend's ids are random (#7242).
 */
val sourceOrder: Comparator<Margin> = compareBy<Margin>(
    { if (!it.hasPlace) 2 else if (it.place.mediaTimeMs != null) 0 else 1 },
    { it.place.mediaTimeMs ?: it.place.charStart?.toLong() ?: 0L },
    { createdAt(it) },
)

data class ThreadRow(val margin: Margin, val depth: Int, val note: String? = null)

/** Conversations: threads by where their first Margin sits, replies under what they answer, oldest first (#473). */
fun threads(margins: List<Margin>, order: Comparator<Margin> = sourceOrder): List<ThreadRow> {
    val byId = margins.associateBy { it.id }
    val children = margins.filter { it.replyToId in byId && it.replyToId != it.id }.groupBy { it.replyToId!! }
    val roots = margins.filter { it.replyToId == null || it.replyToId !in byId || it.replyToId == it.id }.sortedWith(order)
    val rows = mutableListOf<ThreadRow>()
    val seen = mutableSetOf<String>()
    val oldestFirst = compareBy<Margin> { createdAt(it) }
    fun walk(margin: Margin, depth: Int) {
        if (!seen.add(margin.id)) return
        val orphan = margin.replyToId != null && margin.replyToId !in byId
        rows += ThreadRow(margin, depth, MISSING_PARENT_NOTE.takeIf { orphan })
        children[margin.id].orEmpty().sortedWith(oldestFirst).forEach { walk(it, depth + 1) }
    }
    roots.forEach { walk(it, 0) }
    // Two packets naming each other as parent leave no root.
    margins.sortedWith(order).forEach { walk(it, 0) }
    return rows
}

/** The whole conversation [id] belongs to. */
fun threadOf(id: String, margins: List<Margin>): List<ThreadRow> {
    val rows = threads(margins)
    val at = rows.indexOfFirst { it.margin.id == id }
    if (at < 0) return emptyList()
    val from = (at downTo 0).first { rows[it].depth == 0 }
    val to = (at + 1 until rows.size).firstOrNull { rows[it].depth == 0 } ?: rows.size
    return rows.subList(from, to)
}

enum class MarginFilter(val title: String) { Mine("Mine"), Starred("Starred"), Shared("Shared") }

sealed interface MarginScope {
    data object Everything : MarginScope
    data class Item(val itemId: String) : MarginScope
    data class Collection(val collectionId: String) : MarginScope
}

fun MarginScope.includes(itemId: String, collections: List<ItemCollection>): Boolean = when (this) {
    MarginScope.Everything -> true
    is MarginScope.Item -> this.itemId == itemId
    is MarginScope.Collection -> collections.find { it.id == collectionId }?.itemIds?.contains(itemId) == true
}

data class MarginGroup(
    val itemId: String,
    val title: String,
    val rows: List<ThreadRow>,
    /** How many of the rows are in this view; the others are kept so a conversation reads whole. */
    val count: Int,
    val newCount: Int,
    val newest: Boolean,
)

/**
 * The tab's list: grouped by item, the item with the newest Margin first (#1866). Mine and Starred hold only the
 * listener's own, in source order. Shared keeps each matching conversation whole, the listener's replies included.
 */
fun groups(
    margins: List<Margin>, items: List<LibraryItem>, collections: List<ItemCollection>,
    filter: MarginFilter, scope: MarginScope, query: String,
): List<MarginGroup> {
    val titles = items.associate { it.id to it.title }
    fun title(margin: Margin) = titles[margin.itemId] ?: margin.itemTitle.ifBlank { "Untitled" }
    fun shown(m: Margin) = scope.includes(m.itemId, collections) && matches(query, title(m), m.text, m.place.quote, m.senderName) &&
        when (filter) {
            MarginFilter.Mine -> !m.isFriends
            MarginFilter.Starred -> !m.isFriends && m.starred
            MarginFilter.Shared -> m.isFriends
        }
    val matching = margins.filter(::shown)
    val newestAt = matching.groupBy { it.itemId }.mapValues { (_, all) -> all.maxOf(::createdAt) }
    return newestAt.entries.sortedWith(compareByDescending<Map.Entry<String, Instant>> { it.value }.thenBy { it.key })
        .mapIndexed { index, (itemId, _) ->
            val inView = matching.filter { it.itemId == itemId }
            val ids = inView.mapTo(mutableSetOf()) { it.id }
            val rows = if (filter == MarginFilter.Shared) {
                val all = threads(margins.filter { it.itemId == itemId })
                val rootOf = mutableMapOf<String, String>()
                var root = ""
                for (row in all) { if (row.depth == 0) root = row.margin.id; rootOf[row.margin.id] = root }
                val kept = ids.mapTo(mutableSetOf()) { rootOf[it] }
                all.filter { rootOf[it.margin.id] in kept }
            } else {
                inView.sortedWith(sourceOrder).map { ThreadRow(it, 0) }
            }
            MarginGroup(itemId, title(inView.first()), rows, inView.size, inView.count { !it.heard && it.isFriends }, index == 0)
        }
}

data class NewFromFriends(val count: Int, val itemId: String?, val text: String)

/** The one-row shortcut to friends' unheard Margins (#4105). Search never changes it. */
fun newFromFriends(margins: List<Margin>, items: List<LibraryItem>, collections: List<ItemCollection>, scope: MarginScope): NewFromFriends? {
    val fresh = margins.filter { it.isFriends && !it.heard && scope.includes(it.itemId, collections) }
    if (fresh.isEmpty()) return null
    val noun = if (fresh.size == 1) "Margin" else "Margins"
    val itemIds = fresh.map { it.itemId }.distinct()
    val item = items.find { it.id == itemIds.singleOrNull() }
    if (item != null) {
        val names = fresh.map { friendName(it.senderName) }.distinct()
        val from = names.singleOrNull()?.takeIf { it != "A friend" }
        val line = if (from != null) "${fresh.size} new $noun from $from" else "${fresh.size} new shared $noun"
        return NewFromFriends(fresh.size, item.id, "$line · ${item.title}")
    }
    val places = if (itemIds.size == 1) "episode or article" else "episodes or articles"
    return NewFromFriends(fresh.size, null, "${fresh.size} new $noun from friends on ${itemIds.size} $places")
}

/** Where a tap on a Margin starts the source; null when it has no place to go to (#4233). */
fun momentOf(margin: Margin): MarginPlace? {
    val time = margin.place.mediaTimeMs
    return when {
        time != null -> {
            // Your own written Margin goes to its place and plays on: there is no voice to lead in to (#4938).
            val lead = if (!margin.isFriends && !margin.isSpoken) 0 else LEAD_IN_MS
            margin.place.copy(mediaTimeMs = (time - lead).coerceAtLeast(0))
        }
        margin.place.charStart != null -> margin.place
        else -> null
    }
}

/** What "Copy with context" puts on the clipboard. */
fun copyText(margin: Margin, title: String, textLength: Int?): String = buildString {
    appendLine("# $title")
    appendLine(placeWords(margin.place, textLength))
    margin.place.quote?.takeIf { it.isNotBlank() }?.let { appendLine(); appendLine("> " + it.trim().replace("\n", "\n> ")) }
    appendLine()
    if (margin.isFriends) append("${friendName(margin.senderName)}: ")
    appendLine(words(margin))
}
