package com.spokenmargins.notes

import androidx.activity.compose.BackHandler
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.Article
import androidx.compose.material.icons.automirrored.filled.Comment
import androidx.compose.material.icons.filled.AutoAwesome
import androidx.compose.material.icons.filled.Folder
import androidx.compose.material.icons.filled.Groups
import androidx.compose.material.icons.filled.Send
import androidx.compose.material.icons.filled.Description
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import com.spokenmargins.contracts.Navigator
import com.spokenmargins.contracts.Services

internal enum class Page(val title: String) {
    Home("Export and notes"), Export("Export an item"), Folders("Notes folders"), Apps("Readwise and Zotero"),
    Comments("Word or PDF with Margins"), Transcript("Meeting transcript"), Ai("Your AI"),
}

/** Everything that takes Margins out of the app, and brings AI replies and transcripts in. */
@Composable
fun ExportScreen(services: Services, navigator: Navigator) {
    var page by rememberSaveable { mutableStateOf(Page.Home) }
    ExportPage(page, services, navigator, open = { page = it })
}

@Composable
internal fun ExportPage(page: Page, services: Services, navigator: Navigator, open: (Page) -> Unit) {
    val back = { if (page == Page.Home) navigator.back() else open(Page.Home) }
    BackHandler(page != Page.Home) { open(Page.Home) }
    PageScaffold(page.title, back) { messages ->
        when (page) {
            Page.Home -> Home(services, messages, open)
            Page.Export -> ExportItemPage(services, messages)
            Page.Folders -> FoldersPage(services.notes, messages)
            Page.Apps -> AppsPage(services.notes, messages)
            Page.Comments -> CommentsPage(services, messages)
            Page.Transcript -> TranscriptPage(services.notes, navigator, messages)
            Page.Ai -> AiPage(services, messages)
        }
    }
}

@Composable
private fun Home(services: Services, messages: Messages, open: (Page) -> Unit) {
    val share = rememberShare(services.notes, messages)
    DoorRow(Icons.AutoMirrored.Filled.Article, "Export an item", "Markdown or JSON, to share, copy or save") { open(Page.Export) }
    DoorRow(Icons.Filled.Description, "All Margins, one file", "Every written or transcribed Margin of yours") {
        messages.run { share(services.notes.exportAll()) }
    }
    DoorRow(Icons.Filled.Folder, "Notes folders", "New Margins written into Obsidian or any folder") { open(Page.Folders) }
    DoorRow(Icons.Filled.Send, "Readwise and Zotero", "Send Margins to your library") { open(Page.Apps) }
    DoorRow(Icons.AutoMirrored.Filled.Comment, "Word or PDF with Margins", "Your Margins as comments in a copy") { open(Page.Comments) }
    DoorRow(Icons.Filled.Groups, "Meeting transcript", "Add a .vtt, .srt, .txt or .docx to your Library") { open(Page.Transcript) }
    DoorRow(Icons.Filled.AutoAwesome, "Your AI", "Copy a prompt, paste the reply") { open(Page.Ai) }
}
