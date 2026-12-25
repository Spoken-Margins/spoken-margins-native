package com.spokenmargins.library

import com.spokenmargins.contracts.Chapter
import com.spokenmargins.contracts.ItemKind
import com.spokenmargins.contracts.ItemText
import com.spokenmargins.contracts.LibraryItem
import com.spokenmargins.contracts.Margin
import com.spokenmargins.contracts.TextBlock
import com.spokenmargins.design.clock

// The item's Margins read in order under headings, as SessionKit's ItemNotebook sorts them: chapters, else every
// ten minutes or ten paragraphs, then "At the end".

data class MarginThread(val root: Margin, val replies: List<Margin>)

data class NotebookSection(val title: String?, val threads: List<MarginThread>)

private fun Margin.position(audio: Boolean): Long? = if (audio) place.mediaTimeMs else place.charStart?.toLong()

/** Margins in the order the source reaches them, each with its replies under it. */
fun threads(margins: List<Margin>, audio: Boolean): List<MarginThread> {
    val byId = margins.associateBy { it.id }
    fun rootOf(margin: Margin): Margin {
        var current = margin
        val seen = mutableListOf(current.id)
        while (true) {
            val parent = current.replyToId?.let(byId::get) ?: return current
            // Replies that answer each other in a loop (a damaged packet) share one root, so none is listed twice.
            val loop = seen.indexOf(parent.id)
            if (loop >= 0) return byId.getValue(seen.drop(loop).min())
            seen.add(parent.id)
            current = parent
        }
    }
    val grouped = margins.groupBy { rootOf(it).id }
    return grouped.map { (rootId, all) ->
        MarginThread(byId.getValue(rootId), all.filter { it.id != rootId }.sortedBy { it.createdAt })
    }.sortedWith(compareBy<MarginThread> { it.root.position(audio) ?: Long.MAX_VALUE }.thenBy { it.root.createdAt }.thenBy { it.root.id })
}

private const val SPAN_MS = 10 * 60_000L
private const val SPAN_PARAGRAPHS = 10

fun notebook(item: LibraryItem, margins: List<Margin>, chapters: List<Chapter>, text: ItemText?): List<NotebookSection> {
    val audio = item.kind == ItemKind.Audio
    val all = threads(margins, audio)
    if (all.isEmpty()) return emptyList()
    val starts: List<Pair<Long, String>> = chapters
        .mapNotNull { chapter -> (if (audio) chapter.startMs else chapter.charStart?.toLong())?.let { it to chapter.title } }
        .sortedBy { it.first }
    val end: Long? = if (audio) item.durationMs else text?.text?.length?.toLong()
    val paragraphs = text?.blocks.orEmpty().filter { it.kind != TextBlock.Kind.Heading }.map { it.start }

    fun heading(position: Long?): String? {
        if (position == null) return "Not placed"
        if (end != null && position >= end) return "At the end"
        if (starts.isNotEmpty()) return starts.lastOrNull { it.first <= position }?.second ?: "Before ${starts.first().second}"
        if (audio) {
            val from = position / SPAN_MS * SPAN_MS
            return "${clock(from)} to ${clock(minOf(from + SPAN_MS, end ?: (from + SPAN_MS)))}"
        }
        if (paragraphs.size <= SPAN_PARAGRAPHS) return null
        val index = maxOf(0, paragraphs.indexOfLast { it <= position })
        val from = index / SPAN_PARAGRAPHS * SPAN_PARAGRAPHS
        return "Paragraphs ${from + 1} to ${minOf(from + SPAN_PARAGRAPHS, paragraphs.size)}"
    }
    return all.groupBy { heading(it.root.position(audio)) }.map { NotebookSection(it.key, it.value) }
}

fun placeLabel(margin: Margin): String? = margin.place.mediaTimeMs?.let(::clock)

fun words(margin: Margin): String = margin.text?.takeIf { it.isNotBlank() }
    ?: if (margin.transcribing) "Writing out your recording…" else "Recording" + (margin.audioDurationMs?.let { ", ${clock(it)}" } ?: "")

/** The notebook as plain text, for the share sheet. */
fun notebookText(item: LibraryItem, sections: List<NotebookSection>): String = buildString {
    appendLine(item.title)
    byline(item)?.let { appendLine(it) }
    for (section in sections) {
        appendLine()
        section.title?.let { appendLine(it) }
        for (thread in section.threads) {
            for ((depth, margin) in listOf(0 to thread.root) + thread.replies.map { 1 to it }) {
                val indent = "  ".repeat(depth)
                margin.place.quote?.let { appendLine("$indent> ${it.trim()}") }
                val lead = listOfNotNull(placeLabel(margin), margin.senderName).joinToString(" · ")
                appendLine(indent + (if (lead.isEmpty()) "" else "$lead: ") + words(margin))
            }
        }
    }
}.trimEnd() + "\n"
