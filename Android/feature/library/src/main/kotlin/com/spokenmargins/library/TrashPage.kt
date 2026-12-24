package com.spokenmargins.library

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.spokenmargins.contracts.LibraryItem
import com.spokenmargins.contracts.Services
import com.spokenmargins.design.MarginTheme

@Composable
internal fun TrashPage(services: Services, actions: Actions, back: () -> Unit) {
    val trash by services.library.trash.collectAsStateWithLifecycle(emptyList())
    var forever by remember { mutableStateOf<List<LibraryItem>>(emptyList()) }
    Column(Modifier.fillMaxSize()) {
        Bar("Recently Deleted", back) {
            if (trash.isNotEmpty()) TextButton(onClick = { forever = trash }) { Text("Empty") }
        }
        if (trash.isEmpty()) EmptyState("Nothing here", "Items you delete wait here until you delete them for good.")
        LazyColumn {
            items(trash, key = { it.id }) { item ->
                Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 10.dp)) {
                    Text(item.title, style = MaterialTheme.typography.titleMedium)
                    Text(listOfNotNull(byline(item), kindLabel(item)).joinToString(" · "), color = MarginTheme.colors.secondaryText)
                    FlowRow {
                        TextButton(
                            onClick = { actions.run { services.library.restore(listOf(item.id)) } },
                            modifier = Modifier.semantics { contentDescription = "Restore ${item.title}" },
                        ) { Text("Restore") }
                        TextButton(
                            onClick = { forever = listOf(item) },
                            modifier = Modifier.semantics { contentDescription = "Delete ${item.title} forever" },
                        ) { Text("Delete forever", color = MarginTheme.colors.dangerText) }
                    }
                }
                HorizontalDivider(color = MarginTheme.colors.border)
            }
        }
    }
    if (forever.isNotEmpty()) {
        val ids = forever.map { it.id }
        val what = forever.singleOrNull()?.let { "“${it.title}”" } ?: "${forever.size} items"
        Confirm("Delete $what forever?", "Its Margins and listening place go with it. This can’t be undone.", "Delete forever", {
            actions.run { services.library.deleteForever(ids) }
        }) { forever = emptyList() }
    }
}
