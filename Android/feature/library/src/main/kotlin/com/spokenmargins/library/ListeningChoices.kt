package com.spokenmargins.library

import com.spokenmargins.contracts.ItemKind
import com.spokenmargins.contracts.LibraryItem
import com.spokenmargins.contracts.Margin
import kotlin.math.roundToInt

// The pinned buttons of an item's page, worded as SessionKit's ItemListeningChoices words them.

/** What a pinned button does. */
sealed interface Start {
    data object Play : Start
    data object FromTheStart : Start
    data class Review(val marginIds: List<String>, val thenContinue: Boolean) : Start
    data class Without(val marginIds: List<String>) : Start
}

data class Choice(val title: String, val start: Start)

data class Choices(val primary: Choice, val secondary: Choice?)

private fun minutes(margins: List<Margin>): Int {
    val ms = margins.sumOf { margin ->
        // A spoken Margin is as long as its recording; a written one is read at 400 ms a word.
        3_000L + (margin.audioDurationMs ?: (margin.text.orEmpty().split(Regex("\\s+")).count { it.isNotEmpty() } * 400L))
    }
    return maxOf(1, (ms / 60_000.0).roundToInt())
}

/** A friend's unheard Margins the listener has already gone past, so Play would not reach them. */
private fun isBehind(item: LibraryItem, margin: Margin): Boolean {
    val fraction = item.progress ?: return false
    if (item.kind == ItemKind.Audio) {
        val duration = item.durationMs ?: return false
        return (margin.place.mediaTimeMs ?: return false) < fraction * duration
    }
    val characters = item.textCharacterCount ?: return false
    return (margin.place.charStart ?: return false) < fraction * characters
}

fun listeningChoices(item: LibraryItem, margins: List<Margin>): Choices {
    val started = (item.progress ?: 0f) > 0f
    val play = if (item.finished) Choice("Replay", Start.FromTheStart)
    else Choice(if (started) "Continue" else "Start listening", Start.Play)
    val audio = item.kind == ItemKind.Audio
    fun inOrder(list: List<Margin>) = threads(list, audio).map { it.root }
    fun whose(list: List<Margin>): String {
        val name = list.map { it.senderName?.trim() }.distinct().singleOrNull()?.ifEmpty { null }
        return if (name != null) "$name's Margins" else "the Margins"
    }
    val unheard = inOrder(margins.filter { it.isFriends() && !it.heard })
    val behind = unheard.filter { isBehind(item, it) }
    if (behind.isNotEmpty()) {
        val ids = behind.map { it.id }
        val first = Choice("Hear ${whose(behind)} first · ${minutes(behind)} min", Start.Review(ids, thenContinue = true))
        val atEnd = item.finished || (item.progress ?: 0f) >= 0.99f
        val other = if (atEnd) Choice("Play from the start", Start.FromTheStart) else Choice("Listen without them", Start.Without(ids))
        return Choices(first, other)
    }
    if (unheard.isNotEmpty()) {
        return Choices(play, Choice("Skip to ${whose(unheard)} · ${minutes(unheard)} min", Start.Review(unheard.map { it.id }, thenContinue = false)))
    }
    val own = inOrder(margins.filterNot { it.isFriends() })
    val secondary = if (own.isEmpty()) null
    else Choice("Hear your Margins · ${minutes(own)} min", Start.Review(own.map { it.id }, thenContinue = false))
    return Choices(play, secondary)
}
