package com.spokenmargins.margins

import com.spokenmargins.contracts.LibraryItem
import com.spokenmargins.contracts.Margin

/** One piece of the week's episode. */
sealed interface Segment {
    /** Words read by the listener's narration voice. */
    data class Line(val text: String) : Segment
    /** The source just before a Margin, from the copy on the phone; [fallback] is read when it can't be. */
    data class LeadIn(val itemId: String, val atMs: Long, val fallback: String?) : Segment
    data object Tone : Segment
    /** A recording; [fallback] is read when the file can't be. */
    data class Audio(val path: String, val fallback: String?) : Segment
    data class Gap(val ms: Long) : Segment
}

/** [marginId] is null for the opening and closing lines. */
data class ScriptPart(val marginId: String?, val segment: Segment, val chapterTitle: String = "")

private const val GAP_MS = 500L

/** Every piece of sound in turn, as SessionKit's `ListenBackPlanner` writes it. */
fun listenBackScript(plan: ListenBackPlan, items: List<LibraryItem>, all: List<Margin>): List<ScriptPart> {
    val byItem = items.associateBy { it.id }
    val byId = all.associateBy { it.id }
    val margins = if (plan.margins.size == 1) "1 Margin" else "${plan.margins.size} Margins"
    val sources = if (plan.sourceCount == 1) "1 episode or article" else "${plan.sourceCount} episodes and articles"
    val parts = mutableListOf(ScriptPart(null, Segment.Line("Your week. $margins from $sources.")))
    var lastItem: String? = null
    for (margin in plan.margins) {
        val item = byItem[margin.itemId]
        val source = item?.title ?: margin.itemTitle.ifBlank { "Untitled" }
        val answered = margin.replyToId?.let(byId::get)?.takeIf { it.isFriends }
        val name = answered?.let { friendName(it.senderName) }
        val title = if (name != null) "$source · Your reply to $name"
        else "$source · ${placeWords(margin.place, item?.textCharacterCount)}"
        fun add(segment: Segment) { parts += ScriptPart(margin.id, segment, title) }

        if (margin.itemId != lastItem) add(Segment.Line(sentence(source)))
        lastItem = margin.itemId
        val context = (margin.context ?: margin.place.quote)?.takeIf { it.isNotBlank() }
        if (answered != null) {
            add(Segment.Line("Your reply to $name."))
            voice(answered, "$name wrote:", null).forEach(::add)
        } else if (margin.place.mediaTimeMs != null) {
            add(Segment.LeadIn(margin.itemId, margin.place.mediaTimeMs!!, context))
        } else if (context != null) {
            add(Segment.Line(context))
        }
        add(Segment.Tone)
        voice(margin, "You wrote:", null).forEach(::add)
        for (reply in all.filter { it.isFriends && it.replyToId == margin.id }.sortedBy(::createdAt)) {
            val who = friendName(reply.senderName)
            voice(reply, "$who wrote:", "$who replied.").forEach(::add)
        }
        add(Segment.Gap(GAP_MS))
    }
    parts += ScriptPart(null, Segment.Line("That's your week."))
    return parts
}

private fun voice(margin: Margin, wrote: String, intro: String?): List<Segment> {
    val words = margin.text?.takeIf { it.isNotBlank() }
    val path = margin.audioPath
    return when {
        path != null -> listOfNotNull(intro?.let(Segment::Line), Segment.Audio(path, words))
        words != null -> listOf(Segment.Line("$wrote $words"))
        else -> emptyList()
    }
}

private fun sentence(text: String): String {
    val trimmed = text.trim()
    return if (trimmed.isEmpty() || trimmed.last() in ".!?") trimmed else "$trimmed."
}
