package com.spokenmargins.library

import com.spokenmargins.contracts.ItemCollection
import com.spokenmargins.contracts.LibraryItem
import com.spokenmargins.contracts.Margin
import java.text.Collator
import java.text.Normalizer
import java.time.Instant
import kotlin.math.roundToInt

// The iPhone's Library rules (SessionKit's LibraryQueryEngine, LibraryRowWording, LibraryRowLines and
// ListeningTimeEstimator) restated over `LibraryItem`. A screen module can't call the Swift core, and
// `LibraryRepository` has no query method, so they live here until it does.

enum class ContentType(val title: String) {
    All("All"), Text("Text"), Pdf("PDF"), Epub("EPUB"), Article("Article"), Podcast("Podcast"), Audiobook("Audiobook")
}

enum class Listening(val title: String) {
    All("All"), Unfinished("Unfinished"), Unplayed("Unplayed"), InProgress("In Progress"), Completed("Completed")
}

enum class Offline(val title: String) { All("All"), Downloaded("Downloaded"), OnlineOnly("Online Only") }

enum class SharedFilter(val title: String) { All("Any Margins"), FromOthers("With shared Margins"), NewToMe("New shared Margins") }

enum class Sort(val title: String) { RecentlyAdded("Recently Added"), Title("Title"), Progress("Progress"), Published("Published") }

data class LibraryQuery(
    val search: String = "",
    val type: ContentType = ContentType.All,
    val listening: Listening = Listening.Unfinished,
    val offline: Offline = Offline.All,
    val shared: SharedFilter = SharedFilter.All,
    val sort: Sort = Sort.RecentlyAdded,
)

/** A friend's Margins on one item: how many, how many unheard, who from, and when the newest arrived. */
data class Shared(val total: Int = 0, val new: Int = 0, val senders: List<String> = emptyList(), val newestAt: Instant? = null)

fun Margin.isFriends(): Boolean = senderName != null || layerId != null

fun sharedByItem(margins: List<Margin>): Map<String, Shared> = margins.filter { it.isFriends() }.groupBy { it.itemId }.mapValues { (_, all) ->
    Shared(all.size, all.count { !it.heard }, all.mapNotNull { it.senderName?.trim()?.ifEmpty { null } }.distinct(),
        all.mapNotNull { instant(it.createdAt) }.maxOrNull())
}

fun instant(iso: String?): Instant? = iso?.let { runCatching { Instant.parse(it) }.getOrNull() }

data class LibraryRow(val item: LibraryItem, val shared: Shared = Shared()) {
    val id get() = item.id
    val percent: Int get() = ((item.progress ?: 0f) * 100).roundToInt().coerceIn(0, 100)
    val inProgress: Boolean get() = !item.finished && percent > 0
    val type: ContentType get() = contentType(item)

    /** Unfinished still lists a finished item while a friend's Margins on it are new. */
    val staysInUnfinished: Boolean get() = !item.finished || shared.new > 0
}

fun rows(items: List<LibraryItem>, margins: List<Margin>): List<LibraryRow> {
    val shared = sharedByItem(margins)
    return items.map { LibraryRow(it, shared[it.id] ?: Shared()) }
}

fun contentType(item: LibraryItem): ContentType {
    if (item.sourceURL?.lowercase()?.contains(".pdf") == true) return ContentType.Pdf
    return when (item.mediaType.lowercase()) {
        "pdf" -> ContentType.Pdf
        "epub" -> ContentType.Epub
        "article", "browser_owned_media" -> ContentType.Article
        "podcast", "transcript_backed_media" -> ContentType.Podcast
        "audiobook" -> ContentType.Audiobook
        else -> if (webSite(item.sourceURL) != null) ContentType.Article else ContentType.Text
    }
}

fun kindLabel(item: LibraryItem): String = when {
    item.mediaType.equals("guided_tour", ignoreCase = true) -> "Guided tour"
    item.mediaType.equals("spoken_note", ignoreCase = true) -> "Spoken note"
    else -> contentType(item).title
}

/** The site of a web address without "www.", or null for anything else. */
fun webSite(value: String?): String? {
    val trimmed = value?.trim() ?: return null
    val address = if (trimmed.startsWith("www.", ignoreCase = true)) "https://$trimmed" else trimmed
    if (!address.startsWith("http://", true) && !address.startsWith("https://", true)) return null
    val host = runCatching { java.net.URI(address).host }.getOrNull()?.lowercase()
    return host?.removePrefix("www.")?.ifEmpty { null }
}

/** A source or author as a listener may see it: a web address shows as its site, any other address as nothing. */
fun readableName(candidate: String?): String? {
    var value = candidate?.trim()?.ifEmpty { null } ?: return null
    if (value.startsWith("[[") && value.endsWith("]]")) value = value.removePrefix("[[").removeSuffix("]]").trim()
    val isAddress = !value.contains(' ') && (value.contains("://") || value.startsWith("www.", true))
    return if (isAddress) webSite(value) else value.ifEmpty { null }
}

fun byline(item: LibraryItem): String? =
    sequenceOf(item.sourceTitle, item.author).mapNotNull(::readableName).firstOrNull { !it.equals(item.title, ignoreCase = true) }

/** Lower case with accents removed, so "cafe" finds "Café". */
fun fold(text: String): String = Normalizer.normalize(text, Normalizer.Form.NFKD).replace(Regex("\\p{Mn}+"), "").lowercase()

private fun LibraryRow.metadataMatches(folded: String): Boolean =
    listOfNotNull(item.title, item.sourceTitle, item.author).any { fold(it).contains(folded) }

private fun LibraryRow.senderMatches(folded: String): Boolean = shared.senders.any { fold(it).contains(folded) }

/** Why a search listed a row whose title, source and author don't match: "From Sam and 2 friends". */
fun matchedSenderLine(row: LibraryRow, search: String): String? {
    val folded = fold(search.trim())
    if (folded.isEmpty() || row.metadataMatches(folded)) return null
    val name = row.shared.senders.firstOrNull { fold(it).contains(folded) } ?: return null
    val others = row.shared.senders.size - 1
    return when (others) {
        0 -> "From $name"
        1 -> "From $name and 1 friend"
        else -> "From $name and $others friends"
    }
}

private fun passes(row: LibraryRow, query: LibraryQuery, listening: Listening): Boolean {
    val folded = fold(query.search.trim())
    return (folded.isEmpty() || row.metadataMatches(folded) || row.senderMatches(folded)) &&
        (query.type == ContentType.All || row.type == query.type) &&
        when (listening) {
            Listening.All -> true
            Listening.Unfinished -> row.staysInUnfinished
            Listening.Unplayed -> !row.item.finished && row.percent == 0
            Listening.InProgress -> row.inProgress
            Listening.Completed -> row.item.finished
        } &&
        when (query.offline) {
            Offline.All -> true
            Offline.Downloaded -> row.item.downloaded
            Offline.OnlineOnly -> !row.item.downloaded
        } &&
        when (query.shared) {
            SharedFilter.All -> true
            SharedFilter.FromOthers -> row.shared.total > 0
            SharedFilter.NewToMe -> row.shared.new > 0
        }
}

fun order(sort: Sort): Comparator<LibraryRow> {
    val primary: Comparator<LibraryRow> = when (sort) {
        // The later of when it was added and when a friend's Margins last arrived on it, newest first.
        Sort.RecentlyAdded -> compareByDescending { listOfNotNull(instant(it.item.createdAt), it.shared.newestAt).maxOrNull() ?: Instant.MIN }
        Sort.Published -> compareByDescending { instant(it.item.publishedAt) ?: Instant.MIN }
        Sort.Progress -> compareByDescending { it.percent }
        Sort.Title -> Comparator { a, b -> naturalCompare(a.item.title, b.item.title) }
    }
    return primary.thenBy { it.id }
}

/** "Part 2" before "Part 10", ignoring case. */
fun naturalCompare(a: String, b: String): Int {
    val collator = Collator.getInstance().apply { strength = Collator.SECONDARY }
    val parts = Regex("\\d+|\\D+")
    val left = parts.findAll(a).map { it.value }.toList()
    val right = parts.findAll(b).map { it.value }.toList()
    for (i in 0 until minOf(left.size, right.size)) {
        val l = left[i]
        val r = right[i]
        val result = if (l[0].isDigit() && r[0].isDigit()) l.toBigInteger().compareTo(r.toBigInteger()) else collator.compare(l, r)
        if (result != 0) return result
    }
    return left.size.compareTo(right.size)
}

fun visibleRows(rows: List<LibraryRow>, query: LibraryQuery): List<LibraryRow> =
    rows.filter { passes(it, query, query.listening) }.sortedWith(order(query.sort))

/** How many finished items the listening filter hides, for "N finished hidden". */
fun finishedHiddenCount(rows: List<LibraryRow>, query: LibraryQuery): Int {
    if (query.listening == Listening.All || query.listening == Listening.Completed) return 0
    return rows.count { it.item.finished && passes(it, query, Listening.Completed) && !(query.listening == Listening.Unfinished && it.staysInUnfinished) }
}

/** What "Show" on the hidden line does: with a search typed it widens the search, otherwise it opens Completed. */
fun revealingFinished(query: LibraryQuery): LibraryQuery =
    query.copy(listening = if (query.search.isBlank()) Listening.Completed else Listening.All)

fun isCaughtUp(rows: List<LibraryRow>, query: LibraryQuery): Boolean =
    rows.isNotEmpty() && rows.none { it.staysInUnfinished } && query.copy(sort = Sort.RecentlyAdded) == LibraryQuery()

fun filterSelections(query: LibraryQuery): List<String> = buildList {
    if (query.type != ContentType.All) add(query.type.title)
    if (query.listening != Listening.All) add(query.listening.title)
    if (query.offline != Offline.All) add(query.offline.title)
    if (query.shared != SharedFilter.All) add(query.shared.title)
}

fun filterChipTitle(query: LibraryQuery): String = filterSelections(query).let {
    when (it.size) {
        0 -> "Filter"
        1 -> it[0]
        else -> "${it.size} Filters"
    }
}

/** True once the listener has moved a filter off the everyday view (Unfinished, nothing else). */
fun hasChosenFilters(query: LibraryQuery): Boolean =
    query.type != ContentType.All || query.listening != Listening.Unfinished || query.offline != Offline.All || query.shared != SharedFilter.All

// ---- Lengths ----

private const val CHARACTERS_PER_SECOND = 14.0

/** Seconds of listening, or null when unknown. Text is estimated from its characters at the listener's speed. */
fun lengthSeconds(item: LibraryItem, speed: Float = 1f): Double? {
    val characters = item.textCharacterCount
    if (characters != null) return if (characters > 0) characters / (CHARACTERS_PER_SECOND * speed.coerceAtLeast(0.1f)) else null
    return item.durationMs?.takeIf { it > 0 }?.let { it / 1000.0 }
}

private fun hoursAndMinutes(seconds: Double): Pair<Int, Int> = maxOf(1, (seconds / 60).roundToInt()).let { it / 60 to it % 60 }

fun shortTime(seconds: Double): String {
    if (seconds < 60) return "under 1 min"
    val (hours, minutes) = hoursAndMinutes(seconds)
    return when {
        hours == 0 -> "$minutes min"
        minutes == 0 -> "$hours h"
        else -> "$hours h $minutes min"
    }
}

fun spokenTime(seconds: Double): String {
    if (seconds < 60) return "less than a minute"
    val (hours, minutes) = hoursAndMinutes(seconds)
    return listOfNotNull(
        if (hours == 1) "1 hour" else if (hours > 1) "$hours hours" else null,
        if (minutes == 1) "1 minute" else if (minutes > 1) "$minutes minutes" else null,
    ).joinToString(" ")
}

/** The first part of a row's info line: what's left when started, otherwise the whole length. */
data class Progress(val visible: String?, val spoken: String?)

fun progressWords(row: LibraryRow, speed: Float = 1f): Progress {
    val length = lengthSeconds(row.item, speed)
    if (row.item.finished) {
        return Progress(length?.let(::shortTime), listOfNotNull("Completed", length?.let(::spokenTime)).joinToString(", "))
    }
    if (row.inProgress) {
        val listened = "${row.percent} percent listened"
        if (length == null) return Progress("${row.percent}%", listened)
        val left = length * (100 - row.percent) / 100
        return Progress(shortTime(left), "$listened, ${spokenTime(left)} left")
    }
    return Progress(length?.let(::shortTime), length?.let(::spokenTime))
}

fun detailLine(row: LibraryRow, speed: Float = 1f, matched: String? = null, collectionNames: List<String> = emptyList()): String = listOfNotNull(
    matched, progressWords(row, speed).visible, byline(row.item), kindLabel(row.item),
    if (row.item.downloaded) "Downloaded" else null,
    collectionNames.takeIf { it.isNotEmpty() }?.let { "in ${it.joinToString(", ")}" },
).joinToString(" · ")

/** "14 Margins, 3 new from Sam": the whole count, then who the unheard ones are from. */
fun marginsSpoken(row: LibraryRow): String? {
    val total = maxOf(row.item.marginCount, row.shared.total)
    if (total == 0) return null
    val count = if (total == 1) "1 Margin" else "$total Margins"
    if (row.shared.new == 0) return count
    val from = when (row.shared.senders.size) {
        1 -> "from ${row.shared.senders[0]}"
        0 -> "from a friend"
        else -> "from friends"
    }
    return "$count, ${row.shared.new} new $from"
}

// ---- Collections ----

data class CollectionRow(val collection: ItemCollection, val members: List<LibraryRow>) {
    val finished get() = members.count { it.item.finished }

    /** The first unfinished member from the top, or the first one when all are finished. */
    val next: LibraryRow? get() = members.firstOrNull { !it.item.finished } ?: members.firstOrNull()

    /** What plays after [next], in the collection's order. */
    val queue: List<String> get() {
        val first = next ?: return emptyList()
        val after = members.drop(members.indexOf(first) + 1)
        return if (members.all { it.item.finished }) after.map { it.id } else after.filterNot { it.item.finished }.map { it.id }
    }

    val playTitle: String get() = when {
        members.isNotEmpty() && finished == members.size -> "Play again"
        members.any { it.item.finished || it.inProgress } -> "Continue"
        else -> "Play all"
    }

    val detail: String get() {
        val count = if (members.size == 1) "1 item" else "${members.size} items"
        return if (finished > 0) "$count · $finished finished" else count
    }
}

/** The collection's items in its own order; ids no longer in the Library are left out. */
fun collectionRows(collections: List<ItemCollection>, rows: List<LibraryRow>): List<CollectionRow> {
    val byId = rows.associateBy { it.id }
    return collections.map { CollectionRow(it, it.itemIds.mapNotNull(byId::get)) }.sortedWith { a, b -> naturalCompare(a.collection.name, b.collection.name) }
}
