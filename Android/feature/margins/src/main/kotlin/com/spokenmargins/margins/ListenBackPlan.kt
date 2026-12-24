package com.spokenmargins.margins

import com.spokenmargins.contracts.Margin
import java.time.Instant
import java.time.ZoneId
import kotlin.math.abs

/** The week's Listen Back: which Margins, in what order. Follows SessionKit's `ListenBackPlanner` (#5630). */
data class ListenBackPlan(val margins: List<Margin>, val weekTotal: Int, val estimatedMs: Long) {
    val ids: List<String> get() = margins.map { it.id }
    val sourceCount: Int get() = margins.map { it.itemId }.distinct().size
    val minutes: Int get() = ((estimatedMs + 59_999) / 60_000).toInt()
}

object ListenBackPlanner {
    private const val WINDOW_DAYS = 7L
    private const val MINIMUM_MARGINS = 3
    private const val MINIMUM_DAYS = 2
    private const val BUDGET_MS = 15 * 60_000L
    private const val MS_PER_WORD = 400L
    private const val CLUSTER_MS = 120_000L
    /** The source before each Margin, the tone and the gap. */
    private const val AROUND_EACH_MS = 8_000L + 300 + 500

    fun plan(
        margins: List<Margin>, heard: Set<String>, sorted: Set<String>, now: Instant, zone: ZoneId = ZoneId.systemDefault(),
    ): ListenBackPlan? {
        val start = now.atZone(zone).toLocalDate().minusDays(WINDOW_DAYS - 1).atStartOfDay(zone).toInstant()
        val wholeWeek = margins.filter { !it.isFriends && !it.isBareMark && createdAt(it) >= start && createdAt(it) <= now }
        if (wholeWeek.size < MINIMUM_MARGINS) return null
        if (wholeWeek.map { createdAt(it).atZone(zone).toLocalDate() }.distinct().size < MINIMUM_DAYS) return null
        // Margins already sorted don't come round again while the week holds others (#6353).
        val week = wholeWeek.filter { it.id !in sorted }.ifEmpty { wholeWeek }
        val replied = margins.filter { it.isFriends }.mapNotNullTo(mutableSetOf()) { it.replyToId }

        val chosen = if (week.sumOf(::cost) <= BUDGET_MS) week else {
            var used = 0L
            week.sortedWith(compareByDescending<Margin> { score(it, week, heard, it.id in replied) }
                .thenByDescending { createdAt(it) }.thenBy { it.id })
                .filter { margin -> (used + cost(margin) <= BUDGET_MS).also { if (it) used += cost(margin) } }
        }
        if (chosen.isEmpty()) return null
        // Sources in the order they were first marked that week; within a source, the order of the source.
        val firstSeen = week.groupBy { it.itemId }.mapValues { (_, all) -> all.minOf(::createdAt) }
        val ordered = chosen.sortedWith(compareBy<Margin> { firstSeen[it.itemId] }.thenBy { it.itemId }.then(sourceOrder))
        return ListenBackPlan(ordered, week.size, ordered.sumOf(::cost))
    }

    fun score(margin: Margin, all: List<Margin>, heard: Set<String>, hasReply: Boolean): Int {
        var score = 0
        if (margin.starred) score += 3
        if (hasReply) score += 2
        val clustered = all.any { other ->
            if (other.id == margin.id || other.itemId != margin.itemId) return@any false
            val a = margin.place.mediaTimeMs
            val b = other.place.mediaTimeMs
            if (a != null && b != null) abs(a - b) <= CLUSTER_MS
            else abs(createdAt(other).toEpochMilli() - createdAt(margin).toEpochMilli()) <= CLUSTER_MS
        }
        if (clustered) score += 1
        if (if (margin.isSpoken) (margin.audioDurationMs ?: 0) >= 20_000 else wordCount(margin) >= 25) score += 1
        if (margin.id in heard) score -= 5
        return score
    }

    private fun wordCount(margin: Margin) = margin.text.orEmpty().split(Regex("\\s+")).count { it.isNotEmpty() }

    private fun cost(margin: Margin): Long =
        AROUND_EACH_MS + if (margin.isSpoken) margin.audioDurationMs ?: 0 else (wordCount(margin) + 2) * MS_PER_WORD
}
