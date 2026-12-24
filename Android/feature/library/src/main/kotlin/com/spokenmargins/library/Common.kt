package com.spokenmargins.library

import android.content.Context
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.automirrored.outlined.Article
import androidx.compose.material.icons.outlined.Check
import androidx.compose.material.icons.outlined.Headphones
import androidx.compose.material.icons.outlined.Mic
import androidx.compose.material.icons.outlined.PictureAsPdf
import androidx.compose.material.icons.outlined.Podcasts
import androidx.compose.material.icons.automirrored.outlined.MenuBook
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.Checkbox
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import coil3.compose.AsyncImage
import com.spokenmargins.contracts.ItemCollection
import com.spokenmargins.contracts.LibraryItem
import com.spokenmargins.contracts.LibraryQuery
import com.spokenmargins.design.MarginTheme

/** The top bar of a screen under the app's own Scaffold, which has already applied the system insets. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun Bar(title: String, back: (() -> Unit)? = null, actions: @Composable () -> Unit = {}) {
    TopAppBar(
        // The bar has a fixed height, so at large text the title shrinks and takes two lines rather than being cut.
        title = {
            val large = androidx.compose.ui.platform.LocalDensity.current.fontScale >= 1.5f
            Text(title, maxLines = if (large) 2 else 1, overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis,
                style = if (large) MaterialTheme.typography.labelLarge else MaterialTheme.typography.titleLarge)
        },
        navigationIcon = {
            if (back != null) IconButton(onClick = back) { Icon(Icons.AutoMirrored.Outlined.ArrowBack, "Back") }
        },
        actions = { actions() },
        windowInsets = WindowInsets(0),
    )
}

internal data class MenuAction(val title: String, val destructive: Boolean = false, val enabled: Boolean = true, val run: () -> Unit)

@Composable
internal fun ActionMenu(expanded: Boolean, dismiss: () -> Unit, actions: List<MenuAction>) {
    DropdownMenu(expanded, dismiss) {
        for (action in actions) DropdownMenuItem(
            text = { Text(action.title, color = if (action.destructive) MarginTheme.colors.dangerText else MarginTheme.colors.text) },
            enabled = action.enabled,
            onClick = { dismiss(); action.run() },
        )
    }
}

/** The item's picture, or a symbol for its kind. Decorative: the row's words already name the kind. */
@Composable
internal fun Artwork(item: LibraryItem, size: Dp) {
    val shape = RoundedCornerShape(size * 0.22f)
    Box(Modifier.size(size).clip(shape).background(MarginTheme.colors.softGreen), Alignment.Center) {
        val icon = if (item.mediaType.equals("spoken_note", true)) Icons.Outlined.Mic else when (contentType(item)) {
            ContentType.Podcast -> Icons.Outlined.Podcasts
            ContentType.Audiobook -> Icons.Outlined.Headphones
            ContentType.Pdf -> Icons.Outlined.PictureAsPdf
            ContentType.Epub -> Icons.AutoMirrored.Outlined.MenuBook
            else -> Icons.AutoMirrored.Outlined.Article
        }
        Icon(icon, null, tint = MarginTheme.colors.evergreen, modifier = Modifier.size(size * 0.55f))
        item.artworkURL?.let { AsyncImage(it, null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop) }
    }
}

/** A plain page-sized message with at most one way forward. */
@Composable
internal fun EmptyState(title: String, detail: String, action: String? = null, onAction: () -> Unit = {}) {
    Column(
        Modifier.fillMaxWidth().padding(32.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Text(title, style = MaterialTheme.typography.titleLarge, textAlign = TextAlign.Center, modifier = Modifier.semantics { heading() })
        Text(detail, color = MarginTheme.colors.secondaryText, textAlign = TextAlign.Center)
        if (action != null) Button(onClick = onAction) { Text(action) }
    }
}

@Composable
internal fun Confirm(title: String, body: String, action: String, confirm: () -> Unit, dismiss: () -> Unit) {
    AlertDialog(
        onDismissRequest = dismiss,
        title = { Text(title) },
        text = { Text(body) },
        confirmButton = { TextButton(onClick = { dismiss(); confirm() }) { Text(action) } },
        dismissButton = { TextButton(onClick = dismiss) { Text("Cancel") } },
    )
}

@Composable
internal fun NameDialog(title: String, initial: String, action: String, save: (String) -> Unit, dismiss: () -> Unit) {
    var name by rememberSaveable { mutableStateOf(initial) }
    AlertDialog(
        onDismissRequest = dismiss,
        title = { Text(title) },
        text = { OutlinedTextField(name, { name = it }, label = { Text("Name") }, singleLine = true) },
        confirmButton = { TextButton(enabled = name.isNotBlank(), onClick = { dismiss(); save(name.trim()) }) { Text(action) } },
        dismissButton = { TextButton(onClick = dismiss) { Text("Cancel") } },
    )
}

/** Ticks the collections that hold these items; a tick puts all of them in, clearing it takes all of them out. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun CollectionSheet(
    itemIds: List<String>,
    collections: List<ItemCollection>,
    save: (id: String?, name: String, itemIds: List<String>) -> Unit,
    dismiss: () -> Unit,
) {
    var naming by rememberSaveable { mutableStateOf(false) }
    ModalBottomSheet(onDismissRequest = dismiss) {
        Column(Modifier.verticalScroll(rememberScrollState()).padding(bottom = 16.dp)) {
            Text("Add to collection", style = MaterialTheme.typography.titleLarge,
                modifier = Modifier.padding(horizontal = 20.dp, vertical = 8.dp).semantics { heading() })
            for (collection in collections.sortedWith { a, b -> naturalCompare(a.name, b.name) }) {
                val holdsAll = collection.itemIds.containsAll(itemIds)
                Row(
                    Modifier.fillMaxWidth().heightIn(min = 52.dp).toggleable(holdsAll, role = Role.Checkbox) { add ->
                        val ids = if (add) collection.itemIds + itemIds.filterNot { it in collection.itemIds }
                        else collection.itemIds.filterNot { it in itemIds }
                        save(collection.id, collection.name, ids)
                    }.padding(horizontal = 20.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Checkbox(holdsAll, null)
                    Text(collection.name, Modifier.padding(start = 16.dp))
                }
            }
            TextButton(onClick = { naming = true }, modifier = Modifier.padding(horizontal = 12.dp).widthIn(min = 48.dp)) { Text("New collection…") }
            TextButton(onClick = dismiss, modifier = Modifier.align(Alignment.End).padding(end = 12.dp)) { Text("Done") }
        }
    }
    if (naming) NameDialog("New collection", "", "Create", { save(null, it, itemIds) }, { naming = false })
}

/** The listener's choice of filters and sort, kept between launches. The search and the shared-Margins filter are not. */
internal object QueryStore {
    private fun prefs(context: Context) = context.getSharedPreferences("library", Context.MODE_PRIVATE)

    private inline fun <reified T : Enum<T>> read(context: Context, key: String, fallback: T): T =
        enumValues<T>().find { it.name == prefs(context).getString(key, null) } ?: fallback

    fun load(context: Context) = LibraryQuery(
        content = read(context, "type", LibraryQuery.Content.All),
        listening = read(context, "listening", LibraryQuery.Listening.Unfinished),
        offline = read(context, "offline", LibraryQuery.Offline.All),
        sort = read(context, "sort", LibraryQuery.Sort.RecentlyAdded),
    )

    fun save(context: Context, query: LibraryQuery) = prefs(context).edit()
        .putString("type", query.content.name).putString("listening", query.listening.name)
        .putString("offline", query.offline.name).putString("sort", query.sort.name).apply()

    fun byCollection(context: Context) = prefs(context).getBoolean("byCollection", true)
    fun setByCollection(context: Context, value: Boolean) = prefs(context).edit().putBoolean("byCollection", value).apply()
}
