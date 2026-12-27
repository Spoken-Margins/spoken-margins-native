package com.spokenmargins.clubs

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.ChevronRight
import androidx.compose.material.icons.outlined.Groups
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.LifecycleResumeEffect
import com.spokenmargins.contracts.ClubRow
import com.spokenmargins.contracts.ClubsRepository
import com.spokenmargins.design.MarginTheme
import kotlinx.coroutines.launch

/** The Following tab's clubs: one row each, and the way to start one. Draws nothing in a build where clubs are off. */
@Composable
fun ClubFollowingSection(clubs: ClubsRepository, onOpen: (String) -> Unit, modifier: Modifier = Modifier) {
    val overview by clubs.overview.collectAsState()
    var starting by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    val context = LocalContext.current
    LifecycleResumeEffect(clubs) {
        val job = scope.launch {
            clubs.quietly { refresh() }
            clubs.quietly { check() }
        }
        onPauseOrDispose { job.cancel() }
    }
    val state = overview ?: return
    Column(modifier.fillMaxWidth().padding(horizontal = 16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        for (row in state.clubs) Row(row) { onOpen(row.clubId) }
        if (state.offered) Card(onClick = { starting = true }, Modifier.fillMaxWidth(), colors = panelCard()) {
            ListItem(
                headlineContent = { Text(clubs.words.followRowTitle) },
                supportingContent = { Text(clubs.words.followRowNote) },
                leadingContent = { Icon(Icons.Outlined.Groups, contentDescription = null) },
                colors = ListItemDefaults.colors(containerColor = MarginTheme.colors.panel),
            )
        }
    }
    if (starting) StartClubSheet(
        clubs, onDismiss = { starting = false },
        onStarted = { club ->
            starting = false
            context.shareInvite(club.inviteMessage, club.link)
            onOpen(club.clubId)
        },
    )
}

@Composable
private fun Row(row: ClubRow, open: () -> Unit) {
    val spoken = row.spoken.ifEmpty { row.name }
    Card(onClick = open, Modifier.fillMaxWidth().clearAndSetSemantics {
        contentDescription = spoken
        onClick { open(); true }
    }, colors = panelCard()) {
        Row(
            Modifier.padding(14.dp).fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Faces(row.faces)
            Column(Modifier.weight(1f)) {
                Text(row.name, style = MaterialTheme.typography.titleMedium)
                Text(row.subtitle, style = MaterialTheme.typography.bodyMedium, color = MarginTheme.colors.secondaryText)
                if (row.newCount > 0) Surface(shape = RoundedCornerShape(8.dp), color = MarginTheme.colors.softGreen) {
                    Text("${row.newCount} new", Modifier.padding(horizontal = 8.dp, vertical = 2.dp), style = MaterialTheme.typography.labelMedium)
                }
            }
            Icon(Icons.Outlined.ChevronRight, contentDescription = null)
        }
    }
}

@Composable
private fun panelCard() = CardDefaults.cardColors(containerColor = MarginTheme.colors.panel, contentColor = MarginTheme.colors.text)

/** A background read that fails leaves the screen as it was; a listener's action reports its own error. */
internal suspend fun ClubsRepository.quietly(block: suspend ClubsRepository.() -> Unit) {
    try {
        block()
    } catch (error: kotlinx.coroutines.CancellationException) {
        throw error
    } catch (error: Exception) {
        android.util.Log.w("Clubs", error)
    }
}
