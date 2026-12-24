package com.spokenmargins.player

/**
 * The narration's clock. Text has no length in time until it is spoken, so the time before [startChar] and after the
 * last rendered chunk is estimated from the number of characters.
 */
class NarrationTimeline(private val length: Int, val startChar: Int) {
    data class Chunk(val charStart: Int, val charEnd: Int, val startMs: Long, val durationMs: Long)

    private val mutableChunks = mutableListOf<Chunk>()
    val chunks: List<Chunk> get() = mutableChunks

    /** True once the last chunk has been added. */
    var complete = false

    private val baseMs = startChar * MS_PER_CHAR
    val renderedEndMs: Long get() = chunks.lastOrNull()?.let { it.startMs + it.durationMs } ?: baseMs
    private val renderedEndChar get() = chunks.lastOrNull()?.charEnd ?: startChar
    val durationMs: Long get() = renderedEndMs + if (complete) 0 else (length - renderedEndChar).coerceAtLeast(0) * MS_PER_CHAR

    fun add(charStart: Int, charEnd: Int, durationMs: Long) {
        mutableChunks += Chunk(charStart, charEnd, renderedEndMs, durationMs)
    }

    /** The chunk and the time into it for [positionMs], or null when that has not been rendered. */
    fun locate(positionMs: Long): Pair<Int, Long>? {
        val index = chunks.indexOfLast { it.startMs <= positionMs }
        if (index < 0 || positionMs >= renderedEndMs) return null
        return index to positionMs - chunks[index].startMs
    }

    fun rendered(charStart: Int) = chunks.isNotEmpty() && charStart >= startChar && charStart < renderedEndChar

    /** Within a chunk the time is shared out evenly over its characters. */
    fun msOfChar(charStart: Int): Long {
        if (charStart < startChar) return charStart * MS_PER_CHAR
        val chunk = chunks.lastOrNull { it.charStart <= charStart } ?: return renderedEndMs
        if (charStart >= renderedEndChar) return renderedEndMs + (charStart - renderedEndChar) * MS_PER_CHAR
        val span = (chunk.charEnd - chunk.charStart).coerceAtLeast(1)
        return chunk.startMs + chunk.durationMs * (charStart - chunk.charStart).coerceIn(0, span) / span
    }

    /** An estimate of the character read at [positionMs], for a jump past what is rendered. */
    fun charOfMs(positionMs: Long): Int {
        val estimate = if (positionMs >= renderedEndMs) renderedEndChar + (positionMs - renderedEndMs) / MS_PER_CHAR
        else positionMs / MS_PER_CHAR
        return estimate.coerceIn(0, length.toLong()).toInt()
    }

    companion object {
        /** About 16 characters a second, a narrator's pace at 1x. */
        const val MS_PER_CHAR = 62L
    }
}
