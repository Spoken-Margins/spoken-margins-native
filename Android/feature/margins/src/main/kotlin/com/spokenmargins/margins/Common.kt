package com.spokenmargins.margins

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.heightIn
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import com.spokenmargins.design.MarginTheme

val Modifier.touchTarget: Modifier get() = defaultMinSize(minWidth = 48.dp, minHeight = 48.dp).heightIn(min = 48.dp)

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun ScreenBar(title: String, onBack: (() -> Unit)? = null, actions: @Composable () -> Unit = {}) {
    TopAppBar(
        title = { Text(title, Modifier.semantics { heading() }) },
        navigationIcon = {
            if (onBack != null) IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Outlined.ArrowBack, "Back") }
        },
        actions = { actions() },
        // `AppRoot`'s Scaffold already keeps screens clear of the system bars.
        windowInsets = androidx.compose.foundation.layout.WindowInsets(0.dp),
        colors = TopAppBarDefaults.topAppBarColors(containerColor = MarginTheme.colors.bone),
    )
}

internal fun copyToClipboard(context: Context, text: String) {
    context.getSystemService(ClipboardManager::class.java).setPrimaryClip(ClipData.newPlainText("Margin", text))
}
