package com.spokenmargins.clubs

import android.content.Context
import android.content.Intent
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.*
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.unit.dp
import com.spokenmargins.contracts.ClubFace
import com.spokenmargins.design.MarginTheme

/** Overlapping initials. The names are read from the text beside them, so this says nothing to TalkBack. */
@Composable
internal fun Faces(faces: List<ClubFace>, modifier: Modifier = Modifier) {
    Row(modifier.clearAndSetSemantics {}, horizontalArrangement = Arrangement.spacedBy((-8).dp)) {
        for (face in faces.take(5)) {
            val colors = MarginTheme.colors
            val tone = when (face.tone) {
                "plum" -> colors.plum
                "ochre" -> colors.ochre
                "you" -> colors.evergreen
                else -> colors.secondaryText
            }
            Box(
                Modifier.size(32.dp).background(tone, CircleShape).border(2.dp, colors.panel, CircleShape),
                contentAlignment = Alignment.Center,
            ) { Text(face.initial, color = colors.bone, style = MaterialTheme.typography.labelLarge) }
        }
    }
}

@Composable
internal fun PrimaryButton(title: String, enabled: Boolean = true, modifier: Modifier = Modifier, onClick: () -> Unit) {
    Button(
        onClick, modifier.fillMaxWidth().heightIn(min = 52.dp), enabled = enabled,
        colors = ButtonDefaults.buttonColors(containerColor = MarginTheme.colors.primaryAction, contentColor = Color.White),
    ) { Text(title) }
}

internal fun Context.shareInvite(message: String, link: String) {
    val send = Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, "$message\n$link")
    startActivity(Intent.createChooser(send, null).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
}
