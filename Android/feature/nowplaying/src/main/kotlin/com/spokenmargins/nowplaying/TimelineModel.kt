package com.spokenmargins.nowplaying

import com.spokenmargins.contracts.ItemKind
import com.spokenmargins.contracts.ItemOutline
import com.spokenmargins.contracts.ItemText
import com.spokenmargins.contracts.MapChapter
import com.spokenmargins.contracts.Margin
import com.spokenmargins.contracts.MarginPlace
import com.spokenmargins.contracts.PlayerState
import com.spokenmargins.contracts.SourceElement

/**
 * One row of the Timeline rail. [at] is milliseconds in a recording and a UTF-16 offset in text, so chapters, scenes,
 * pictures and Margins sort on one scale.
 */
sealed interface TimelineRow {
    val id: String
    val at: Long

    /** At one place, what the source holds comes before what was said about it. */
    val rank: Int get() = 0

    data class Beginning(val overview: String?) : TimelineRow {
        override val id get() = "beginning"
        override val at get() = 0L
    }

    data class ChapterRow(val chapter: MapChapter, override val at: Long) : TimelineRow {
        override val id get() = "chapter.${chapter.id}"
    }

    data class Element(val element: SourceElement) : TimelineRow {
        override val id get() = "element.${element.id}"
        override val at get() = element.charStart.toLong()
    }

    data class Note(val margin: Margin, override val at: Long, val depth: Int = 0) : TimelineRow {
        override val id get() = "margin.${margin.id}"
        override val rank get() = 1
    }
}

/** Where a Margin sits on an item's rail; one with no place goes after everything placed. */
fun Margin.railPosition(kind: ItemKind): Long =
    (if (kind == ItemKind.Audio) place.mediaTimeMs else place.charStart?.toLong()) ?: Long.MAX_VALUE

fun timelineRows(kind: ItemKind, outline: ItemOutline, margins: List<Margin>): List<TimelineRow> {
    val chapters = outline.chapters.mapNotNull { chapter ->
        val at = if (kind == ItemKind.Audio) chapter.startMs else chapter.charStart?.toLong()
        at?.let { TimelineRow.ChapterRow(chapter, it) }
    }
    val source = buildList {
        if (chapters.none { it.at == 0L }) add(TimelineRow.Beginning(outline.overview))
        addAll(chapters)
        if (kind == ItemKind.Text) outline.elements.forEach { add(TimelineRow.Element(it)) }
    }
    val notes = threaded(margins).map { (margin, depth, rootPosition) -> TimelineRow.Note(margin, rootPosition.of(kind), depth) }
    // A stable sort keeps a conversation together, parent first.
    return (source + notes).sortedWith(compareBy<TimelineRow> { it.at }.thenBy { it.rank })
}

private data class Threaded(val margin: Margin, val depth: Int, val root: Margin)

private fun Margin.of(kind: ItemKind) = railPosition(kind)

/** Replies sit directly under the Margin they answer, at that Margin's place; one whose parent is gone stands alone. */
private fun threaded(margins: List<Margin>): List<Threaded> {
    val ids = margins.map { it.id }.toSet()
    val children = margins.filter { it.replyToId in ids }.groupBy { it.replyToId }
    val seen = mutableSetOf<String>()
    val result = mutableListOf<Threaded>()
    fun add(margin: Margin, depth: Int, root: Margin) {
        if (!seen.add(margin.id)) return
        result += Threaded(margin, depth, root)
        children[margin.id].orEmpty().sortedBy { it.createdAt }.forEach { add(it, depth + 1, root) }
    }
    margins.filter { it.replyToId !in ids }.sortedWith(compareBy({ it.createdAt }, { it.id })).forEach { add(it, 0, it) }
    // A loop of replies has no root; keep those rows rather than lose a note.
    margins.filter { it.id !in seen }.forEach { add(it, 0, it) }
    return result
}

/** The listener's place on the rail's scale. */
fun PlayerState.place(kind: ItemKind): Long = if (kind == ItemKind.Audio) positionMs else (spokenStart ?: 0).toLong()

/** The last source row at or before the listener, and every Margin at that same stretch is not "current". */
fun currentRowId(rows: List<TimelineRow>, position: Long): String? =
    rows.lastOrNull { it !is TimelineRow.Note && it.at <= position }?.id

fun currentChapter(chapters: List<MapChapter>, kind: ItemKind, position: Long): MapChapter? =
    chapters.lastOrNull { ((if (kind == ItemKind.Audio) it.startMs else it.charStart?.toLong()) ?: Long.MAX_VALUE) <= position }

/**
 * Which chapters are folded, the port of SessionKit's `TimelineChapterFolding` (#3895, #4586): all but the playing one
 * when the Timeline opens, then following playback, except for chapters the listener opened or folded by hand.
 */
data class ChapterFolding(
    val folded: Set<String> = emptySet(),
    private val handManaged: Set<String> = emptySet(),
    private val playing: String? = null,
    private val seeded: Boolean = false,
) {
    fun toggle(chapterId: String, rows: List<TimelineRow>): ChapterFolding = when {
        chapterId in folded -> copy(folded = folded - chapterId, handManaged = handManaged + chapterId)
        chapterId in members(rows) -> copy(folded = folded + chapterId, handManaged = handManaged + chapterId)
        else -> this
    }

    fun sync(rows: List<TimelineRow>, currentId: String?): ChapterFolding {
        val sections = members(rows)
        val kept = folded intersect sections.keys
        val hands = handManaged intersect sections.keys
        val now = chapterHolding(currentId, rows)
        if (!seeded) {
            if (sections.isEmpty()) return this
            return ChapterFolding(sections.keys - listOfNotNull(now).toSet(), hands, now, true)
        }
        if (currentId == null || now == playing) return copy(folded = kept, handManaged = hands)
        var next = kept
        if (playing != null && playing in sections && playing !in hands) next = next + playing
        if (now != null && now !in hands) next = next - now
        return ChapterFolding(next, hands, now, true)
    }

    fun visible(rows: List<TimelineRow>): List<TimelineRow> {
        var hiding = false
        return rows.filter { row ->
            if (row is TimelineRow.ChapterRow) {
                hiding = row.id in folded
                true
            } else !hiding
        }
    }

    companion object {
        /** The rows under each chapter row. A chapter with none has no entry, so it can't fold. */
        fun members(rows: List<TimelineRow>): Map<String, List<TimelineRow>> {
            val result = mutableMapOf<String, MutableList<TimelineRow>>()
            var header: String? = null
            for (row in rows) {
                if (row is TimelineRow.ChapterRow) header = row.id
                else header?.let { result.getOrPut(it) { mutableListOf() } += row }
            }
            return result
        }

        private fun chapterHolding(rowId: String?, rows: List<TimelineRow>): String? {
            var header: String? = null
            for (row in rows) {
                if (row is TimelineRow.ChapterRow) header = row.id
                if (row.id == rowId) return header
            }
            return null
        }
    }
}

/** "5 rows hidden", "1 row hidden, new inside". */
fun hiddenText(hidden: List<TimelineRow>): String {
    val rows = if (hidden.size == 1) "1 row hidden" else "${hidden.size} rows hidden"
    return if (hidden.any { it is TimelineRow.Note && !it.margin.heard }) "$rows, new inside" else rows
}

/** Margins worth showing beside the listener: just made at this point of a recording, or in the passage being read. */
fun nearbyMargins(margins: List<Margin>, kind: ItemKind, state: PlayerState, text: ItemText?): List<Margin> {
    if (kind == ItemKind.Audio) {
        return margins.filter { m -> m.place.mediaTimeMs?.let { state.positionMs - it in -5_000..30_000 } == true }
    }
    val spoken = state.spokenStart ?: return emptyList()
    val block = text?.blocks?.lastOrNull { it.start <= spoken } ?: return emptyList()
    return margins.filter { m -> m.place.charStart?.let { it < block.end && (m.place.charEnd ?: (it + 1)) > block.start } == true }
}

fun MarginPlace.label(kind: ItemKind, textLength: Int): String = when {
    kind == ItemKind.Audio && mediaTimeMs != null -> com.spokenmargins.design.clock(mediaTimeMs!!)
    kind == ItemKind.Text && charStart != null && textLength > 0 -> "${(charStart!!.toLong() * 100 / textLength).coerceIn(0, 100)}%"
    else -> "No place"
}

/** The next speed up or down from iPhone's list. */
val Speeds = listOf(0.5f, 0.75f, 1f, 1.25f, 1.5f, 1.75f, 2f)

fun speedLabel(speed: Float): String = (if (speed % 1f == 0f) speed.toInt().toString() else speed.toString()) + "×"

/** "23 min" or "<1 min", rounding up, as iPhone's sleep readout does. */
fun minutesLeft(ms: Long): String = if (ms < 60_000) "<1 min" else "${(ms + 59_999) / 60_000} min"

/** Every place [query] appears, ignoring case. Too short a query finds nothing, so typing doesn't light up the page. */
fun matches(text: String, query: String): List<Int> {
    if (query.trim().length < 2) return emptyList()
    return generateSequence(text.indexOf(query, ignoreCase = true).takeIf { it >= 0 }) { at ->
        text.indexOf(query, at + query.length, ignoreCase = true).takeIf { it >= 0 }
    }.toList()
}

enum class MarginFilter(val label: String) {
    All("All"), Yours("Yours"), Friends("Friends'"), Starred("Starred");

    fun keeps(margin: Margin) = when (this) {
        All -> true
        Yours -> margin.senderName == null
        Friends -> margin.senderName != null
        Starred -> margin.starred
    }
}
