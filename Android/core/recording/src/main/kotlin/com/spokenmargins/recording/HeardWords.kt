package com.spokenmargins.recording

import com.spokenmargins.contracts.TranscriptWord

/**
 * Times for the words of a live recognition that gives none, from when each word first showed up. "stop margin" needs
 * to know only the order, the last words and the pauses, which arrival times keep.
 *
 * Results come as finished segments followed by the current guess for the unfinished one.
 */
class HeardWords {
    private val settled = mutableListOf<TranscriptWord>()
    private var guess = emptyList<TranscriptWord>()

    /** The time the unfinished segment starts at, so its new guess can replace the old one. */
    val guessStartMs: Long get() = guess.firstOrNull()?.startMs ?: (settled.lastOrNull()?.endMs?.plus(1) ?: 0)

    /** Takes a result and returns the words of the segment it is about. */
    fun take(heard: Heard, atMs: Long): List<TranscriptWord> {
        val said = if (heard.words.isNotEmpty()) heard.words else time(heard.text, atMs)
        guess = said
        if (heard.isFinal) {
            settled += said
            guess = emptyList()
        }
        return said
    }

    private fun time(text: String, atMs: Long): List<TranscriptWord> {
        val spoken = text.split(Regex("\\s+")).filter { it.isNotEmpty() }
        // Words already guessed keep their times; new ones share the moment they arrived.
        val kept = spoken.indices.takeWhile { it < guess.size && same(spoken[it], guess[it].text) }.size
        var start = maxOf(atMs - WORD_MS * (spoken.size - kept), (guess.getOrNull(kept - 1) ?: settled.lastOrNull())?.endMs ?: 0)
        return spoken.mapIndexed { index, word ->
            if (index < kept) return@mapIndexed guess[index].copy(text = word)
            TranscriptWord(word, start, start + WORD_MS).also { start += WORD_MS }
        }
    }

    private fun same(a: String, b: String) =
        a.trim { !it.isLetterOrDigit() }.equals(b.trim { !it.isLetterOrDigit() }, ignoreCase = true)

    private companion object {
        const val WORD_MS = 300L
    }
}
