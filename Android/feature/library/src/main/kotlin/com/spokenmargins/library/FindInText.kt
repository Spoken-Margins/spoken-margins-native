package com.spokenmargins.library

import com.spokenmargins.contracts.Chapter
import java.text.Normalizer

// SessionKit's ItemTextSearch ("Find in text"), restated with UTF-16 offsets, the unit that crosses to Kotlin.

const val MAX_MATCHES = 100
private const val CONTEXT = 40

/** [start] until [end] of the item's text; [excerpt] is one line around it, with the match at [boldStart] until [boldEnd]. */
data class TextMatch(val start: Int, val end: Int, val excerpt: String, val boldStart: Int, val boldEnd: Int, val chapter: String?)

data class FindResult(val matches: List<TextMatch> = emptyList(), val hasMore: Boolean = false)

private class Folded(val chars: String, val origins: IntArray, val ends: IntArray)

private fun isSpace(c: Char) = c.isWhitespace() || c == ' ' || c == ' ' || c == ' '

private fun foldPoint(text: String, start: Int, end: Int): String = when (text[start]) {
    '‘', '’', '‚', '‛', '′', 'ʼ' -> "'"
    '“', '”', '„', '‟', '″' -> "\""
    else -> Normalizer.normalize(text.substring(start, end), Normalizer.Form.NFKC).lowercase()
}

/** The end of one letter with its combining marks, so "é" matches however it was typed. */
private fun clusterEnd(text: String, start: Int): Int {
    var i = start + Character.charCount(text.codePointAt(start))
    while (i < text.length) {
        val type = Character.getType(text.codePointAt(i))
        if (type != Character.NON_SPACING_MARK.toInt() && type != Character.COMBINING_SPACING_MARK.toInt()) break
        i += Character.charCount(text.codePointAt(i))
    }
    return i
}

/** For a hyphen that ends a line inside a word, where the word carries on. */
private fun afterLineEndHyphen(text: String, hyphen: Int): Int? {
    var j = hyphen + 1
    var broke = false
    while (j < text.length && isSpace(text[j])) {
        if (text[j] == '\n' || text[j] == '\r' || text[j] == ' ') broke = true
        j++
    }
    return if (broke && j < text.length && text[j].isLetter()) j else null
}

private fun foldText(text: String, dropBreakHyphens: Boolean): Folded {
    val chars = StringBuilder(text.length)
    val origins = ArrayList<Int>(text.length)
    val ends = ArrayList<Int>(text.length)
    var lastSpace = false
    var i = 0
    while (i < text.length) {
        val c = text[i]
        if (c == '­') { i++; continue }
        if (isSpace(c)) {
            if (!lastSpace) { chars.append(' '); origins.add(i); ends.add(i + 1) }
            lastSpace = true
            i++
            continue
        }
        lastSpace = false
        if ((c == '-' || c == '‐') && i > 0 && text[i - 1].isLetter()) {
            val next = afterLineEndHyphen(text, i)
            if (next != null) {
                if (!dropBreakHyphens) { chars.append('-'); origins.add(i); ends.add(i + 1) }
                i = next
                continue
            }
        }
        val end = clusterEnd(text, i)
        for (folded in foldPoint(text, i, end)) { chars.append(folded); origins.add(i); ends.add(end) }
        i = end
    }
    return Folded(chars.toString(), origins.toIntArray(), ends.toIntArray())
}

private fun scan(pattern: String, folded: Folded): List<Pair<Int, Int>> {
    val found = mutableListOf<Pair<Int, Int>>()
    var i = folded.chars.indexOf(pattern)
    while (i >= 0 && found.size <= MAX_MATCHES) {
        val start = folded.origins[i]
        val end = folded.ends[i + pattern.length - 1]
        found.add(start to end)
        var next = i + pattern.length
        while (next < folded.chars.length && folded.origins[next] < end) next++
        i = folded.chars.indexOf(pattern, next)
    }
    return found
}

fun findInText(query: String, text: String, chapters: List<Chapter> = emptyList()): FindResult {
    val pattern = foldText(query, true).chars.trim()
    if (pattern.isEmpty()) return FindResult()
    var spans = scan(pattern, foldText(text, true))
    if ('-' in pattern) {
        // A compound that wrapped ("well-\nknown") is found with the hyphen typed.
        val starts = spans.map { it.first }.toSet()
        val both = (spans + scan(pattern, foldText(text, false)).filter { it.first !in starts }).sortedBy { it.first }
        // No two results may overlap.
        spans = both.fold(emptyList()) { kept, span -> if (kept.isEmpty() || span.first >= kept.last().second) kept + span else kept }
    }
    val matches = spans.take(MAX_MATCHES).map { (start, end) ->
        var from = maxOf(0, start - CONTEXT)
        var to = minOf(text.length, end + CONTEXT)
        if (from > 0 && text[from].isLowSurrogate()) from--
        if (to < text.length && text[to].isLowSurrogate()) to++
        val line = StringBuilder(if (from > 0) "…" else "")
        var boldStart = 0
        var boldEnd = 0
        for (i in from until to) {
            if (i == start) boldStart = line.length
            if (i == end) boldEnd = line.length
            if (!isSpace(text[i])) line.append(text[i]) else if (!line.endsWith(" ")) line.append(' ')
        }
        if (end >= to) boldEnd = line.length
        if (to < text.length) line.append('…')
        TextMatch(start, end, line.toString(), boldStart, maxOf(boldEnd, boldStart),
            chapters.filter { (it.charStart ?: Int.MAX_VALUE) <= start }.maxByOrNull { it.charStart ?: 0 }?.title)
    }
    return FindResult(matches, spans.size > MAX_MATCHES)
}
