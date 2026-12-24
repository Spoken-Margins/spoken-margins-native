package com.spokenmargins.library

import com.spokenmargins.contracts.DownloadState
import com.spokenmargins.contracts.ItemCollection
import com.spokenmargins.contracts.LibraryItem
import com.spokenmargins.contracts.LibraryQuery
import com.spokenmargins.contracts.Margin
import java.text.Collator
import java.text.Normalizer
import java.time.Instant
import kotlin.math.roundToInt

// The iPhone's row and collection wording (LibraryRowWording, LibraryRowLines, ListeningTimeEstimator) over
// `LibraryItem`. Filtering, search and order are Swift's LibraryQueryEngine, through `LibraryRepository.query`.

enum class ContentType(val title: String) {
    Text("Text"), Pdf("PDF"), Epub("EPUB"), Article("Article"), Podcast("Podcast"), Audiobook("Audiobook")
}

val LibraryQuery.Content.title: String get() = when (this) {
    LibraryQuery.Content.All -> "All"
    LibraryQuery.Content.Text -> "Text"
    LibraryQuery.Content.Pdf -> "PDF"
    LibraryQuery.Content.Epub -> "EPUB"
    LibraryQuery.Content.Article -> "Article"
    LibraryQuery.Content.Podcast -> "Podcast"
    LibraryQuery.Content.Audiobook -> "Audiobook"
}
val LibraryQuery.Listening.title: String get() = when (this) {
    LibraryQuery.Listening.Everything -> "All"
    LibraryQuery.Listening.Unfinished -> "Unfinished"
    LibraryQuery.Listening.Unplayed -> "Unplayed"
    LibraryQuery.Listening.InProgress -> "In Progress"
    LibraryQuery.Listening.Completed -> "Completed"
}
val LibraryQuery.Offline.title: String get() = when (this) {
    LibraryQuery.Offline.All -> "All"
    LibraryQuery.Offline.Preparing -> "Preparing"
    LibraryQuery.Offline.ReadyOffline -> "Ready Offline"
    LibraryQuery.Offline.NeedsRepreparation -> "Needs Repreparation"
    LibraryQuery.Offline.OnlineOnly -> "Online Only"
}
val LibraryQuery.Shared.title: String get() = when (this) {
    LibraryQuery.Shared.All -> "Any Margins"
    LibraryQuery.Shared.FromOthers -> "With shared Margins"
    LibraryQuery.Shared.NewToMe -> "New shared Margins"
}
val LibraryQuery.Sort.title: String get() = when (this) {
    LibraryQuery.Sort.RecentlyAdded -> "Recently Added"
    LibraryQuery.Sort.RecentlyListened -> "Recently Listened"
    LibraryQuery.Sort.Published -> "Published"
    LibraryQuery.Sort.Title -> "Title"
    LibraryQuery.Sort.Progress -> "Progress"
}

/** A friend's Margins on one item: how many, how many unheard, and who from. */
data class Shared(val total: Int = 0, val new: Int = 0, val senders: List<String> = emptyList())

fun Margin.isFriends(): Boolean = senderName != null || layerId != null

fun sharedByItem(margins: List<Margin>): Map<String, Shared> = margins.filter { it.isFriends() }.groupBy { it.itemId }.mapValues { (_, all) ->
    Shared(all.size, all.count { !it.heard }, all.mapNotNull { it.senderName?.trim()?.ifEmpty { null } }.distinct())
}

fun instant(iso: String?): Instant? = iso?.let { runCatching { Instant.parse(it) }.getOrNull() }

data class LibraryRow(val item: LibraryItem, val shared: Shared = Shared()) {
    val id get() = item.id
    val percent: Int get() = ((item.progress ?: 0f) * 100).roundToInt().coerceIn(0, 100)
    val inProgress: Boolean get() = !item.finished && percent > 0

    /** Every Margin on the item, the listener's own and friends'. The Library counts the two apart. */
    val marginTotal: Int get() =
        if (item.friendMarginCount > 0) item.marginCount + item.friendMarginCount else maxOf(item.marginCount, shared.total)
}

fun rows(items: List<LibraryItem>, margins: List<Margin>): List<LibraryRow> {
    val shared = sharedByItem(margins)
    return items.map { item ->
        val friends = shared[item.id] ?: Shared()
        LibraryRow(item, friends.copy(total = maxOf(friends.total, item.friendMarginCount), new = maxOf(friends.new, item.newFriendMarginCount)))
    }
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

/** What "Show" on the hidden line does: with a search typed it widens the search, otherwise it opens Completed. */
fun revealingFinished(query: LibraryQuery): LibraryQuery =
    query.copy(listening = if (query.query.isBlank()) LibraryQuery.Listening.Completed else LibraryQuery.Listening.Everything)

fun filterSelections(query: LibraryQuery): List<String> = buildList {
    if (query.content != LibraryQuery.Content.All) add(query.content.title)
    if (query.listening != LibraryQuery.Listening.Everything) add(query.listening.title)
    if (query.offline != LibraryQuery.Offline.All) add(query.offline.title)
    if (query.shared != LibraryQuery.Shared.All) add(query.shared.title)
}

/** True once the listener has moved a filter off the everyday view (Unfinished, nothing else). */
fun hasChosenFilters(query: LibraryQuery): Boolean = query.copy(query = "", sort = LibraryQuery.Sort.RecentlyAdded) != LibraryQuery()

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
    downloadWords(row.item),
    collectionNames.takeIf { it.isNotEmpty() }?.let { "in ${it.joinToString(", ")}" },
).joinToString(" · ")

/** Where an episode's download stands, in words. */
fun downloadWords(item: LibraryItem): String? = when (item.downloadState) {
    DownloadState.Downloading -> item.downloadProgress?.let { "Downloading ${(it * 100).roundToInt()}%" } ?: "Downloading"
    DownloadState.WaitingForWiFi -> "Waiting for Wi-Fi"
    DownloadState.Failed -> "Download failed"
    else -> if (item.downloaded) "Downloaded" else null
}

/** "14 Margins, 3 new from Sam": the whole count, then who the unheard ones are from. */
fun marginsSpoken(row: LibraryRow): String? {
    val total = row.marginTotal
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
    /** Set when the assignment is still in the Library; it is then the first member. */
    val assignment: LibraryRow? get() = members.firstOrNull { it.id == collection.assignmentItemId }

    /** The words over a row when the assignment leads. */
    fun caption(index: Int): String? = when {
        assignment == null -> null
        index == 0 -> "Assignment"
        index == 1 -> if (members.size == 2) "Reading" else "Readings"
        else -> null
    }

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
    return collections.map { collection ->
        CollectionRow(collection, collection.itemIds.mapNotNull(byId::get).sortedByDescending { it.id == collection.assignmentItemId })
    }.sortedWith { a, b -> naturalCompare(a.collection.name, b.collection.name) }
}
