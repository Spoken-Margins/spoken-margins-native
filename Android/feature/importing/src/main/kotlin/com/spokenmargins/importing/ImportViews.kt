package com.spokenmargins.importing

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.CheckCircle
import androidx.compose.material.icons.outlined.ErrorOutline
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import com.spokenmargins.contracts.EpisodeChoice
import com.spokenmargins.contracts.Show
import com.spokenmargins.design.clock

/** Progress, what was added, what couldn't be, and the episode to pick: the same on the Add screen and the share sheet. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun ImportOutcomes(
    state: ImportState,
    onOpen: (AddedItem) -> Unit,
    /** Null where there is no way to follow, as on the share sheet. */
    onFollow: ((Show) -> Unit)?,
    onChoose: (EpisodeChoice) -> Unit,
    onCancelReview: () -> Unit,
    modifier: Modifier = Modifier,
    openLabel: String = "Open",
) {
    Column(modifier.semantics { liveRegion = LiveRegionMode.Polite }, verticalArrangement = Arrangement.spacedBy(12.dp)) {
        state.working?.let {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                CircularProgressIndicator(Modifier.size(24.dp), strokeWidth = 3.dp)
                Text(it)
            }
        }
        for (item in state.added) Card(Modifier.fillMaxWidth()) {
            Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                    Icon(Icons.Outlined.CheckCircle, contentDescription = null, tint = MaterialTheme.colorScheme.primary)
                    Text(item.headline, style = MaterialTheme.typography.labelLarge)
                }
                Text(item.title, color = MaterialTheme.colorScheme.onSurface, style = MaterialTheme.typography.titleMedium)
                FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Button({ onOpen(item) }, Modifier.heightIn(min = 48.dp)) { Text(openLabel) }
                    item.show?.takeIf { onFollow != null }?.let { show ->
                        OutlinedButton({ onFollow?.invoke(show) }, Modifier.heightIn(min = 48.dp)) { Text("Follow ${show.title}") }
                    }
                }
            }
        }
        state.note?.let { Text(it) }
        if (onFollow != null) for (show in state.follows) {
            OutlinedButton({ onFollow(show) }, Modifier.heightIn(min = 48.dp)) { Text("Follow ${show.title}") }
        }
        for (problem in state.problems) Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Icon(Icons.Outlined.ErrorOutline, contentDescription = "Problem", tint = MaterialTheme.colorScheme.error)
            Text(problem, color = MaterialTheme.colorScheme.error)
        }
        state.review?.let { review ->
            Text("Choose the matching episode", style = MaterialTheme.typography.titleLarge)
            Text("More than one public episode matches this link.", color = MaterialTheme.colorScheme.onSurfaceVariant)
            for (episode in review.episodes) Card({ onChoose(episode) }, Modifier.fillMaxWidth(), enabled = state.working == null) {
                Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Text(episode.title, color = MaterialTheme.colorScheme.onSurface, style = MaterialTheme.typography.titleMedium)
                    val detail = listOfNotNull(
                        episode.showTitle, episode.durationMs?.let(::clock), "${(episode.confidence * 100).toInt()}% match",
                    )
                    Text(detail.joinToString(" · "), color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }
            TextButton(onCancelReview, Modifier.heightIn(min = 48.dp)) { Text("Cancel") }
        }
    }
}
