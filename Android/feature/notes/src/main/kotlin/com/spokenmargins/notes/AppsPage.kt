package com.spokenmargins.notes

import androidx.compose.foundation.layout.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.text.input.PasswordVisualTransformation
import com.spokenmargins.contracts.NotesRepository
import com.spokenmargins.contracts.ZoteroStatus

@Composable
internal fun AppsPage(notes: NotesRepository, messages: Messages) {
    val connections by notes.connections.collectAsState(com.spokenmargins.contracts.Connections())
    val links = LocalUriHandler.current
    var zotero by remember { mutableStateOf(ZoteroStatus()) }
    var refresh by remember { mutableIntStateOf(0) }
    LaunchedEffect(connections.zotero, refresh) {
        zotero = if (connections.zotero == null) ZoteroStatus() else runCatching { notes.zoteroStatus() }.getOrDefault(ZoteroStatus())
    }

    Panel {
        SectionTitle("Readwise")
        if (!connections.readwise) {
            Note("Paste your access token. It stays on this phone, encrypted.")
            KeyField("Readwise access token", "Connect Readwise") { messages.run { messages.say(notes.connectReadwise(it).message) } }
            TextButton({ links.openUri("https://readwise.io/access_token") }) { Text("Get a token") }
        } else {
            Text("Connected")
            Note("Sends your Margins' words and the passage they sit on. After the first send, new ones go by themselves.")
            PrimaryButton("Send Margins to Readwise") { messages.run { messages.say(notes.sendReadwise().message) } }
            TextButton({ messages.run { notes.disconnectReadwise() } }) { Text("Disconnect Readwise") }
        }
    }
    Panel {
        SectionTitle("Zotero")
        val account = connections.zotero
        if (account == null) {
            Note("Margins become notes on the matching paper in My Library, found by its DOI or arXiv id. The key stays on this phone, encrypted.")
            KeyField("Zotero API key", "Connect Zotero") { messages.run { messages.say(notes.connectZotero(it).message) } }
            TextButton({ links.openUri("https://www.zotero.org/settings/keys/new") }) { Text("Make a key") }
        } else {
            Text("Connected: $account")
            if (zotero.notes > 0) Note("${zotero.notes} ${if (zotero.notes == 1) "note" else "notes"} in Zotero")
            PrimaryButton("Send Margins to Zotero") { messages.run { messages.say(notes.sendZotero().message); refresh++ } }
            TextButton({ messages.run { notes.disconnectZotero() } }) { Text("Disconnect Zotero") }
        }
    }
    if (zotero.skipped.isNotEmpty()) {
        SectionTitle("Skipped by Zotero")
        for (paper in zotero.skipped) {
            Panel {
                Text(paper.title, style = MaterialTheme.typography.titleMedium)
                Note(paper.reason)
                if (paper.canAddDOI) KeyField("DOI", "Add DOI", secret = false) { doi ->
                    messages.run {
                        if (notes.addZoteroDOI(paper.itemId, doi)) refresh++ else messages.say("That isn't a DOI.")
                    }
                }
            }
        }
    }
}

@Composable
private fun KeyField(label: String, action: String, secret: Boolean = true, onSubmit: (String) -> Unit) {
    // Not saved across process death: a key never goes into the saved instance state.
    var value by remember { mutableStateOf("") }
    OutlinedTextField(
        value, { value = it }, Modifier.fillMaxWidth(), label = { Text(label) }, singleLine = true,
        visualTransformation = if (secret) PasswordVisualTransformation() else androidx.compose.ui.text.input.VisualTransformation.None,
    )
    SecondaryButton(action, value.isNotBlank()) { onSubmit(value) }
}
