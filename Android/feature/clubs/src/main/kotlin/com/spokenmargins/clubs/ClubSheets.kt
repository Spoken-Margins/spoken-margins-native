package com.spokenmargins.clubs

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.triStateToggleable
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.state.ToggleableState
import androidx.compose.ui.unit.dp
import com.spokenmargins.contracts.*
import com.spokenmargins.design.MarginTheme
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun Sheet(onDismiss: () -> Unit, content: @Composable ColumnScope.() -> Unit) {
    ModalBottomSheet(onDismiss, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)) { content() }
}

@Composable
private fun SheetBody(content: @Composable ColumnScope.() -> Unit) = Column(
    Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(horizontal = 20.dp).padding(bottom = 24.dp),
    verticalArrangement = Arrangement.spacedBy(12.dp), content = content,
)

@Composable
private fun Title(text: String) = Text(text, Modifier.semantics { heading() }, style = MaterialTheme.typography.headlineSmall)

@Composable
private fun Note(text: String) = Text(text, style = MaterialTheme.typography.bodyMedium, color = MarginTheme.colors.secondaryText)

@Composable
private fun Problem(text: String?) {
    if (text != null) Text(text, color = MaterialTheme.colorScheme.error)
}

/** "What our server keeps": shown closed, so the button that records consent sits under the offer to read it. */
@Composable
private fun ServerKeeps(words: ClubWords) {
    var open by rememberSaveable { mutableStateOf(false) }
    TextButton(onClick = { open = !open }) { Text(words.serverKeepsLink) }
    if (open) Note(words.consent)
}

@Composable
internal fun StartClubSheet(clubs: ClubsRepository, onDismiss: () -> Unit, onStarted: (JoinedClub) -> Unit) =
    Sheet(onDismiss) { StartClubForm(clubs, onStarted) }

@Composable
internal fun StartClubForm(clubs: ClubsRepository, onStarted: (JoinedClub) -> Unit) = SheetBody {
    val words = clubs.words
    var name by rememberSaveable { mutableStateOf("") }
    var yours by rememberSaveable { mutableStateOf(clubs.yourName) }
    var busy by remember { mutableStateOf(false) }
    var problem by remember { mutableStateOf<String?>(null) }
    val scope = rememberCoroutineScope()
    Title(words.startTitle)
    OutlinedTextField(name, { name = it.take(100) }, Modifier.fillMaxWidth(), label = { Text(words.clubNameLabel) },
        placeholder = { Text(words.clubNamePlaceholder) }, singleLine = true)
    OutlinedTextField(yours, { yours = it.take(40) }, Modifier.fillMaxWidth(), label = { Text(words.yourNameLabel) }, singleLine = true)
    Note(words.keyLine)
    Note(words.removeLine)
    ServerKeeps(words)
    Problem(problem)
    PrimaryButton(words.startButton, enabled = !busy && name.any(Char::isLetter)) {
        busy = true
        problem = null
        scope.launch {
            problem = attempt { onStarted(clubs.start(name.trim(), yours.trim().ifEmpty { null })) }
            busy = false
        }
    }
}

@Composable
internal fun JoinClubForm(clubs: ClubsRepository, link: String, onJoined: (JoinedClub) -> Unit, onNotNow: () -> Unit) = SheetBody {
    val words = clubs.words
    var yours by rememberSaveable { mutableStateOf(clubs.yourName) }
    var busy by remember { mutableStateOf(false) }
    var problem by remember { mutableStateOf<String?>(null) }
    val scope = rememberCoroutineScope()
    Note(words.joinEyebrow)
    Title(words.joinTitle)
    OutlinedTextField(yours, { yours = it.take(40) }, Modifier.fillMaxWidth(), label = { Text(words.yourNameLabel) }, singleLine = true)
    Note(words.hearAllLine)
    Note(words.keyLine)
    ServerKeeps(words)
    Problem(problem)
    PrimaryButton(words.joinButton, enabled = !busy) {
        busy = true
        problem = null
        scope.launch {
            problem = attempt { onJoined(clubs.join(link, yours.trim().ifEmpty { null })) }
            busy = false
        }
    }
    TextButton(onNotNow, Modifier.fillMaxWidth()) { Text(words.notNow) }
}

/** The club words changed, or were never agreed on this phone. */
@Composable
internal fun AgreeSheet(clubs: ClubsRepository, onDismiss: () -> Unit, onAgreed: () -> Unit) =
    Sheet(onDismiss) { AgreeForm(clubs, onDismiss, onAgreed) }

@Composable
internal fun AgreeForm(clubs: ClubsRepository, onDismiss: () -> Unit = {}, onAgreed: () -> Unit) = SheetBody {
    val words = clubs.words
    val scope = rememberCoroutineScope()
    var problem by remember { mutableStateOf<String?>(null) }
    Title(words.consentTitle)
    Note(words.consent)
    Problem(problem)
    PrimaryButton(words.agreeButton) { scope.launch { problem = attempt { clubs.agree(); onAgreed() } } }
    TextButton(onDismiss, Modifier.fillMaxWidth()) { Text(words.notNow) }
}

@Composable
internal fun PostSheet(clubs: ClubsRepository, clubId: String, onDismiss: () -> Unit, onPosted: (String?) -> Unit) =
    Sheet(onDismiss) { PostForm(clubs, clubId, onPosted) }

@Composable
internal fun PostForm(clubs: ClubsRepository, clubId: String, onPosted: (String?) -> Unit) = SheetBody {
    var sheet by remember { mutableStateOf<ClubPostSheetState?>(null) }
    var ticked by remember { mutableStateOf(emptySet<String>()) }
    var yours by rememberSaveable { mutableStateOf(clubs.yourName) }
    var busy by remember { mutableStateOf(false) }
    var problem by remember { mutableStateOf<String?>(null) }
    val scope = rememberCoroutineScope()
    LaunchedEffect(clubId) {
        problem = attempt {
            val read = clubs.postSheet(clubId)
            sheet = read
            ticked = read.groups.flatMap { it.margins }.filter { it.ticked }.map { it.id }.toSet()
        }
    }
    Title("Post Margins")
    Problem(problem)
    val read = sheet ?: return@SheetBody
    for (group in read.groups) {
        val ids = group.margins.map { it.id }.toSet()
        val selected = ids.count { it in ticked }
        val count = if (group.inClub) "$selected of ${ids.size} ${plural(ids.size)}" else "${ids.size} ${plural(ids.size)} · not in the club yet"
        val state = when (selected) { 0 -> ToggleableState.Off; ids.size -> ToggleableState.On; else -> ToggleableState.Indeterminate }
        Tick(group.title, count, state) { ticked = if (state == ToggleableState.On) ticked - ids else ticked + ids }
        for (margin in group.margins) Tick(
            margin.words ?: margin.preview.ifEmpty { "Voice Margin" }, margin.timeLabel?.let { "at $it" },
            if (margin.id in ticked) ToggleableState.On else ToggleableState.Off, indent = true,
        ) { ticked = if (margin.id in ticked) ticked - margin.id else ticked + margin.id }
    }
    OutlinedTextField(yours, { yours = it.take(40) }, Modifier.fillMaxWidth(), label = { Text(clubs.words.yourNameLabel) }, singleLine = true)
    Faces(read.faces)
    Note(read.warning)
    val total = ticked.size
    PrimaryButton(if (busy) "Posting…" else "Post $total ${plural(total)}", enabled = !busy && total > 0) {
        busy = true
        problem = null
        scope.launch {
            problem = attempt {
                clubs.yourName = yours
                val items = read.groups.mapNotNull { group ->
                    val chosen = group.margins.map { it.id }.filter { it in ticked }
                    if (chosen.isEmpty()) null else ClubPostItem(group.itemId, chosen)
                }
                val outcome = clubs.post(clubId, yours.trim().ifEmpty { null }, items)
                if (outcome.message == null) onPosted(outcome.confirmation)
                else {
                    // What went stays posted; only the rest is still offered.
                    val left = clubs.postSheet(clubId)
                    sheet = left
                    ticked = ticked intersect left.groups.flatMap { it.margins }.map { it.id }.toSet()
                    error(outcome.message!!)
                }
            }
            busy = false
        }
    }
}

private fun plural(count: Int) = if (count == 1) "Margin" else "Margins"

@Composable
private fun Tick(title: String, note: String?, state: ToggleableState, indent: Boolean = false, onClick: () -> Unit) = Row(
    Modifier.fillMaxWidth().triStateToggleable(state, role = Role.Checkbox, onClick = onClick)
        .heightIn(min = 48.dp).padding(start = if (indent) 24.dp else 0.dp),
    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp),
) {
    TriStateCheckbox(state, onClick = null)
    Column(Modifier.weight(1f)) {
        Text(title, style = if (indent) MaterialTheme.typography.bodyLarge else MaterialTheme.typography.titleMedium)
        if (note != null) Note(note)
    }
}

@Composable
internal fun ReportSheet(
    clubs: ClubsRepository, clubId: String, entry: ClubEntry?, onDismiss: () -> Unit, onReported: (String) -> Unit,
) = Sheet(onDismiss) { ReportForm(clubs, clubId, entry, onReported) }

/** [entry] is the friend's Margin being reported; null reports the whole club. */
@Composable
internal fun ReportForm(clubs: ClubsRepository, clubId: String, entry: ClubEntry?, onReported: (String) -> Unit) = SheetBody {
    val words = clubs.words
    var category by rememberSaveable { mutableStateOf<String?>(null) }
    var reason by rememberSaveable { mutableStateOf("") }
    // Set once the report is filed and the server still wants the reason.
    var reference by rememberSaveable { mutableStateOf<String?>(null) }
    var footer by remember { mutableStateOf<String?>(null) }
    var busy by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    Title(if (entry == null) words.reportClubTitle else words.reportMarginTitle)
    if (entry != null) {
        Note("${entry.name} · ${entry.momentLine}")
        entry.words?.let { Text(it, maxLines = 4) }
    }
    Text(words.reportCategoryLabel, style = MaterialTheme.typography.titleMedium)
    for (choice in words.reportCategories) Row(
        Modifier.fillMaxWidth().selectable(category == choice.id, role = Role.RadioButton) { category = choice.id }.heightIn(min = 48.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        RadioButton(category == choice.id, onClick = null)
        Text(choice.title)
    }
    OutlinedTextField(reason, { reason = it }, Modifier.fillMaxWidth(), label = { Text(words.reportReasonLabel) }, minLines = 2)
    Note(if (entry == null) words.reportClubFootnote else words.reportMarginFootnote)
    Problem(footer)
    PrimaryButton(words.reportSend, enabled = !busy && category != null && (reference == null || reason.isNotBlank())) {
        busy = true
        scope.launch {
            val failure = attempt {
                val outcome = clubs.report(clubId, entry?.id, category!!, reason.trim().ifEmpty { null }, reference)
                reference = outcome.reference
                footer = outcome.footer
                outcome.banner?.let(onReported)
            }
            if (failure != null) footer = failure
            busy = false
        }
    }
}

/** Runs [block] and returns the words to show if it failed. */
internal suspend fun attempt(block: suspend () -> Unit): String? = try {
    block()
    null
} catch (error: CancellationException) {
    throw error
} catch (error: Exception) {
    error.message ?: "Something went wrong. Try again."
}
