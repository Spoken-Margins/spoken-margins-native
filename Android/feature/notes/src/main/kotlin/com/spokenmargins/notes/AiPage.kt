package com.spokenmargins.notes

import androidx.compose.foundation.layout.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import com.spokenmargins.contracts.*

@Composable
internal fun AiPage(services: Services, messages: Messages) {
    var tab by rememberSaveable { mutableStateOf("listening") }
    Choices(listOf("listening" to "Talk about my listening", "brief" to "Ask for things to hear"), tab) { tab = it }
    if (tab == "listening") ListeningRoundTrip(services.notes, messages) else BriefRoundTrip(services, messages)
}

@Composable
private fun ListeningRoundTrip(notes: NotesRepository, messages: Messages) {
    var words by rememberSaveable { mutableStateOf(false) }
    var rules by remember { mutableStateOf(AIRules()) }
    val context = LocalContext.current
    val share = rememberShare(notes, messages)
    LaunchedEffect(Unit) { rules = runCatching { notes.waitingRules() }.getOrDefault(AIRules()) }
    Panel {
        SectionTitle("1. Send my listening")
        SwitchRow("Include what my Margins say", words) { words = it }
        Note("It goes only where you send it. Friends' Margins never go.")
        PrimaryButton("Send to my AI") {
            messages.run {
                val file = notes.listeningFile(words)
                share(ExportedText(file.fileName, file.text))
            }
        }
    }
    Panel {
        SectionTitle("2. Paste its rules")
        Note("Talk it over, then copy the rules block your AI writes.")
        SecondaryButton("Paste reply") {
            val text = pasteText(context)
            if (text.isBlank()) messages.say("Nothing was copied. Copy your AI's reply, then paste it here.")
            else messages.run { rules = notes.pasteRules(text) }
        }
    }
    for (rule in rules.rules) {
        Panel {
            Text(rule.sentence, style = MaterialTheme.typography.titleMedium)
            rule.why?.let { Note(it) }
            PrimaryButton("Turn on") { messages.run { rules = notes.turnOnRule(rule.id); messages.say("Rule on.") } }
            SecondaryButton("No thanks") { messages.run { rules = notes.dismissRule(rule.id) } }
        }
    }
    for (rule in rules.leftOut) {
        Panel {
            Text(rule.text)
            Note("Can't be used: ${rule.reason}")
            TextButton({ messages.run { rules = notes.dismissRule(rule.id) } }) { Text("Dismiss") }
        }
    }
    if (rules.worthSending.isNotEmpty()) {
        Panel {
            SectionTitle("Worth sending to a friend")
            for (pick in rules.worthSending) Text(pick)
        }
    }
}

private val tiles = listOf("newShows" to "New shows", "crashCourse" to "Crash course", "friend" to "For a friend", "tidy" to "Tidy my shows")

@Composable
private fun BriefRoundTrip(services: Services, messages: Messages) {
    val notes = services.notes
    var tile by rememberSaveable { mutableStateOf("newShows") }
    var topic by rememberSaveable { mutableStateOf("") }
    var name by rememberSaveable { mutableStateOf("") }
    var level by rememberSaveable { mutableStateOf("newToIt") }
    var pace by rememberSaveable { mutableStateOf("allAtOnce") }
    var size by rememberSaveable { mutableStateOf("handful") }
    var reply by remember { mutableStateOf<AIReply?>(null) }
    var added by remember { mutableStateOf(emptySet<String>()) }
    val context = LocalContext.current
    // Read when the page opens, so the words are there when Tidy is tapped and nothing under them moves.
    var tidy by remember { mutableStateOf<TidyNote?>(null) }
    LaunchedEffect(added) { tidy = runCatching { notes.tidyNote() }.getOrElse { TidyNote("", canCopy = true) } }

    Choices(tiles, tile) { tile = it; reply = null }
    Panel {
        if (tile == "friend") OutlinedTextField(name, { name = it }, Modifier.fillMaxWidth(), label = { Text("Who's it for?") }, singleLine = true)
        OutlinedTextField(
            topic, { topic = it }, Modifier.fillMaxWidth(), singleLine = true,
            label = {
                Text(
                    when (tile) {
                        "crashCourse" -> "What do you want to learn?"
                        "friend" -> "What are they into?"
                        "tidy" -> "Which of your shows go together?"
                        else -> "What should the collection be about?"
                    },
                )
            },
        )
        if (tile == "crashCourse") {
            Note("Where are you starting?")
            Choices(listOf("newToIt" to "New to it", "basics" to "Know the basics", "deepEnd" to "Deep end"), level) { level = it }
            Note("How much time do you have?")
            Choices(listOf("allAtOnce" to "All at once", "longWeekend" to "A long weekend", "longDay" to "A long day", "everyMorning" to "Every morning"), pace) { pace = it }
        }
        if (tile == "newShows" || tile == "tidy") {
            Note("How many shows?")
            Choices(listOf("handful" to "A handful", "fullShelf" to "A full shelf"), size) { size = it }
        }
        // Tidy's buttons wait for its note, so the note never pushes them.
        if (tile == "tidy") {
            val note = tidy ?: return@Panel
            Note(note.text)
        }
        PrimaryButton("1. Copy brief to my AI", topic.isNotBlank() && (tile != "tidy" || tidy?.canCopy == true)) {
            messages.run {
                copyText(context, notes.brief(AIBrief(tile, topic, name, size = size, level = level, pace = pace)))
                messages.say("Copied. Open your AI, then come back and paste its reply.")
            }
        }
        SecondaryButton("2. Paste your AI's reply") {
            val text = pasteText(context)
            if (text.isBlank()) messages.say("Nothing was copied yet.")
            else messages.run { reply = notes.readReply(text); added = emptySet() }
        }
    }
    val read = reply ?: return
    read.message?.let { Panel { Text(it) } }
    if (read.links.isEmpty()) return
    read.title?.let { SectionTitle(it) }
    suspend fun add(link: AIReplyLink): Boolean {
        if (link.follow) {
            services.following.follow(link.url)
        } else {
            val result = services.importer.import(ImportRequest.Link(link.url))
            if (result !is ImportResult.Added) return false
        }
        added = added + link.url
        return true
    }
    PrimaryButton("Add all ${read.links.size}", read.links.any { it.url !in added }) {
        messages.run {
            val failed = read.links.filter { it.url !in added }.count { !runCatching { add(it) }.getOrDefault(false) }
            messages.say(if (failed == 0) "All added." else "$failed couldn't be added. Try them one at a time.")
        }
    }
    Panel {
        for (link in read.links) {
            Text(link.title ?: link.url, style = MaterialTheme.typography.titleMedium)
            Note(link.url)
            val done = link.url in added
            TextButton(
                { messages.run { if (!add(link)) messages.say("That link couldn't be added.") } }, enabled = !done,
            ) { Text(if (done) "Added" else if (link.follow) "Follow" else "Add") }
        }
    }
    if (read.skipped > 0) Note("${read.skipped} entries in the reply couldn't be used.")
}
