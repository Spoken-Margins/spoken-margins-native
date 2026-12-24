package com.spokenmargins.library

import com.spokenmargins.contracts.ItemKind
import com.spokenmargins.contracts.LibraryItem
import com.spokenmargins.contracts.Margin
import kotlin.math.roundToInt

// The pinned buttons of an item's page, worded as SessionKit's ItemListeningChoices words them.

data class Choice(val title: String, val margin: Margin? = null)

data class Choices(val primary: String, val secondary: Choice?)

private fun minutes(margins: List<Margin>): Int {
    val ms = margins.sumOf { margin ->
        // A spoken Margin is as long as its recording; a written one is read at 400 ms a word.
        3_000L + (margin.audioDurationMs ?: (margin.text.orEmpty().split(Regex("\\s+")).count { it.isNotEmpty() } * 400L))
    }
    return maxOf(1, (ms / 60_000.0).roundToInt())
}

fun listeningChoices(item: LibraryItem, margins: List<Margin>): Choices {
    val started = (item.progress ?: 0f) > 0f
    val primary = if (item.finished) "Replay" else if (started) "Continue" else "Start listening"
    val audio = item.kind == ItemKind.Audio
    fun inOrder(list: List<Margin>) = threads(list, audio).map { it.root }
    val unheard = inOrder(margins.filter { it.isFriends() && !it.heard })
    if (unheard.isNotEmpty()) {
        val name = unheard.map { it.senderName?.trim() }.distinct().singleOrNull()?.ifEmpty { null }
        val whose = if (name != null) "$name's Margins" else "the Margins"
        return Choices(primary, Choice("Skip to $whose · ${minutes(unheard)} min", unheard.first()))
    }
    val own = inOrder(margins.filterNot { it.isFriends() })
    val secondary = own.firstOrNull()?.let { Choice("Hear your Margins · ${minutes(own)} min", it) }
    return Choices(primary, secondary)
}
