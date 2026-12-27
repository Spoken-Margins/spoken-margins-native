package com.spokenmargins.following

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.unit.dp
import com.spokenmargins.contracts.*
import kotlinx.coroutines.launch
import kotlinx.coroutines.plus

@Composable
internal fun SheetRow(title: String, detail: String? = null, icon: @Composable () -> Unit = {}, onClick: () -> Unit) {
    ListItem(
        headlineContent = { Text(title) },
        supportingContent = detail?.let { { Text(it) } },
        leadingContent = icon,
        colors = ListItemDefaults.colors(containerColor = MaterialTheme.colorScheme.surfaceContainerLow),
        modifier = Modifier.clickable(onClick = onClick),
    )
}

/** Follow a show: paste a link (a book club invite too, where clubs are built), or go and find one. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun FollowSheet(services: Services, work: FollowingWork, close: () -> Unit, browse: () -> Unit, import: () -> Unit) {
    ModalBottomSheet(close, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)) {
        FollowForm(services, work, close, browse, import)
    }
}

@Composable
internal fun FollowForm(services: Services, work: FollowingWork, close: () -> Unit, browse: () -> Unit, import: () -> Unit) {
    var link by rememberSaveable { mutableStateOf("") }
    var choices by remember { mutableStateOf(emptyList<SourceCandidate>()) }
    var problem by remember { mutableStateOf<String?>(null) }
    var working by remember { mutableStateOf(false) }
    val clipboard = LocalContext.current.getSystemService(android.content.ClipboardManager::class.java)
    // Where clubs are built, the form also says it takes an invite, in the iPhone's words.
    val club = services.clubs?.words

    fun follow(address: String) {
        if (address.isBlank() || working) return
        working = true
        problem = null
        work.run {
            try {
                when (val result = services.following.followLink(address)) {
                    // No choices: the link was handled elsewhere (a book club invite).
                    is FollowResult.Choose -> if (result.choices.isEmpty()) close() else choices = result.choices
                    is FollowResult.Followed -> {
                        work.say(followed(services.following, result))
                        close()
                    }
                }
            } catch (error: Exception) {
                problem = error.message
            } finally {
                working = false
            }
        }
    }

    Column(Modifier.verticalScroll(rememberScrollState()).padding(bottom = 24.dp)) {
        SectionTitle("Follow a show")
        Column(Modifier.padding(horizontal = 16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(club?.followPasteLabel ?: "Paste a link to a show or a collection")
            OutlinedTextField(
                link, { link = it; choices = emptyList() }, Modifier.fillMaxWidth(),
                label = { Text(club?.followFieldPlaceholder ?: "Paste an RSS feed link") }, singleLine = true,
                trailingIcon = {
                    IconButton({
                        val text = clipboard?.primaryClip?.getItemAt(0)?.text?.toString().orEmpty()
                        if (text.isBlank()) {
                            problem = "The clipboard doesn’t hold a link. Copy a show’s link, then tap Paste."
                        } else {
                            link = text
                            follow(text)
                        }
                    }) { Icon(Icons.Outlined.ContentPaste, "Paste and follow") }
                },
            )
            Button({ follow(link) }, enabled = link.isNotBlank() && !working) { Text(if (working) "Following…" else "Follow") }
            problem?.let { Text(it, color = MaterialTheme.colorScheme.error) }
            if (choices.isNotEmpty()) Text("Choose which feed to follow.")
            Quiet(
                "Or type a show’s feed link. For a paid show, such as one on Patreon, copy your private RSS link from the " +
                    "creator’s page. A public Zotero library or a PubMed RSS link follows a reading list.",
            )
        }
        for (choice in choices) SheetRow(choice.title, choice.feedURL) { follow(choice.feedURL) }
        HorizontalDivider(Modifier.padding(vertical = 8.dp))
        SheetRow("Browse podcasts and writers", icon = { Icon(Icons.Outlined.Search, null) }, onClick = browse)
        SheetRow("Import from another app", "An OPML file of your subscriptions", { Icon(Icons.Outlined.FileOpen, null) }, import)
    }
}

/** "Following X." with Undo, or that it was already followed. */
internal fun followed(following: FollowingRepository, result: FollowResult.Followed): Undoable {
    val name = result.title.ifBlank { "this show" }
    return if (result.alreadyFollowed) Undoable("You already follow $name.")
    else Undoable("Following $name.") { following.unfollow(result.sourceId) }
}

/** A new collection, or renaming and deleting one. [save] returns why a name was refused. */
@Composable
internal fun CollectionDialog(
    title: String, initial: String, save: suspend (String) -> String?, delete: (() -> Unit)?, close: () -> Unit,
) {
    var name by rememberSaveable { mutableStateOf(initial) }
    var problem by remember { mutableStateOf<String?>(null) }
    val scope = rememberCoroutineScope()
    AlertDialog(
        onDismissRequest = close,
        title = { Text(title) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedTextField(name, { name = it; problem = null }, label = { Text("Name") }, singleLine = true)
                problem?.let { Text(it, color = MaterialTheme.colorScheme.error) }
                if (delete != null) {
                    TextButton({ delete(); close() }) { Text("Delete collection", color = MaterialTheme.colorScheme.error) }
                    Quiet("Its shows stay followed.")
                }
            }
        },
        confirmButton = {
            TextButton({
                scope.launchSafely({ problem = it }) {
                    val refused = save(name)
                    if (refused == null) close() else problem = refused
                }
            }) { Text("Save") }
        },
        dismissButton = { TextButton(close) { Text("Cancel") } },
    )
}

private fun kotlinx.coroutines.CoroutineScope.launchSafely(failed: (String?) -> Unit, work: suspend () -> Unit) {
    val handler = kotlinx.coroutines.CoroutineExceptionHandler { _, error -> failed(error.message) }
    (this + handler + kotlinx.coroutines.SupervisorJob()).launch { work() }
}

/** Which collections a show is in. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun CollectionsSheet(
    following: FollowingRepository, work: FollowingWork, sourceId: String, collections: List<SourceCollection>, close: () -> Unit,
) {
    var creating by remember { mutableStateOf(false) }
    ModalBottomSheet(close) {
        Column(Modifier.verticalScroll(rememberScrollState()).padding(bottom = 24.dp)) {
            SectionTitle("Collections")
            if (collections.isEmpty()) Text("No collections yet", Modifier.padding(16.dp))
            for (list in collections) {
                val member = sourceId in list.sourceIds
                Row(
                    Modifier.fillMaxWidth().heightIn(min = 56.dp)
                        .toggleable(member, role = Role.Checkbox) { work.run { following.setInCollection(list.id, sourceId, it) } }
                        .padding(horizontal = 16.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(16.dp),
                ) {
                    Checkbox(member, null)
                    Text(list.name)
                }
            }
            SheetRow("New collection", icon = { Icon(Icons.Outlined.Add, null) }) { creating = true }
        }
    }
    if (creating) CollectionDialog("New collection", "", { following.createCollection(it, sourceId) }, null) { creating = false }
}

/** Fewer of one show's episodes: pass on this one, skip a word, make the show Quiet, or drop it. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun HearLessSheet(
    following: FollowingRepository, work: FollowingWork, sourceId: String, episodeId: String?, close: () -> Unit, gone: () -> Unit,
) {
    ModalBottomSheet(close, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)) {
        HearLessForm(following, work, sourceId, episodeId, close, gone)
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun HearLessForm(
    following: FollowingRepository, work: FollowingWork, sourceId: String, episodeId: String?, close: () -> Unit, gone: () -> Unit,
) {
    var choices by remember { mutableStateOf<HearLessChoices?>(null) }
    var confirmingNoMore by remember { mutableStateOf(false) }
    LaunchedEffect(sourceId, episodeId) {
        choices = runCatching { following.hearLessChoices(sourceId, episodeId) }.getOrNull()
    }
    val found = choices ?: return

    fun act(action: suspend () -> Undoable) {
        close()
        work.run { work.say(action()) }
    }
    fun noMore() {
        close()
        work.run {
            work.say(following.noMore(sourceId))
            gone()
        }
    }

    Column(Modifier.verticalScroll(rememberScrollState()).padding(bottom = 24.dp)) {
        SectionTitle("Hear less")
        if (found.offersEpisode && episodeId != null) SheetRow("Not this episode") { act { following.dismiss(episodeId) } }
        if (found.words.isNotEmpty()) {
            Text("Skip episodes about", Modifier.padding(horizontal = 16.dp))
            FlowRow(Modifier.padding(horizontal = 16.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                for (word in found.words) FilterChip(
                    word.isSkipped, { act { following.toggleSkipWord(sourceId, word.word) } }, { Text(word.word) },
                    leadingIcon = if (word.isSkipped) ({ Icon(Icons.Outlined.Check, "Skipping") }) else null,
                )
            }
        }
        SheetRow("Quiet ${found.showTitle}", if (found.isQuiet) "Tap to hear it as usual." else "Sinks to the bottom, still followed.") {
            act { following.setQuiet(sourceId, !found.isQuiet) }
        }
        SheetRow("No more ${found.showTitle}", "Unfollows and hides it.") {
            if (found.noMoreMessage.isEmpty()) noMore() else confirmingNoMore = true
        }
    }
    if (confirmingNoMore) AlertDialog(
        onDismissRequest = { confirmingNoMore = false },
        title = { Text("No more ${found.showTitle}?") },
        text = { Text(found.noMoreMessage) },
        confirmButton = { TextButton({ confirmingNoMore = false; noMore() }) { Text("No more") } },
        dismissButton = { TextButton({ confirmingNoMore = false }) { Text("Cancel") } },
    )
}
