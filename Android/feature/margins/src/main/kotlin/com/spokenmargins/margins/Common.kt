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
import androidx.compose.runtime.MutableState
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch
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

/** A store, recorder or player call that must not crash the app: null when it fails. */
internal suspend fun <T> attempt(call: suspend () -> T): T? = try {
    call()
} catch (error: kotlinx.coroutines.CancellationException) {
    throw error
} catch (_: Exception) {
    null
}

internal const val STORE_PROBLEM = "That didn't work. Nothing was changed."

/** Runs a screen's actions and says when one fails. */
internal class Actions(private val scope: CoroutineScope, private val failed: MutableState<Boolean>) {
    val problem: String? get() = STORE_PROBLEM.takeIf { failed.value }

    fun run(action: suspend () -> Unit) {
        failed.value = false
        scope.launch { if (attempt(action) == null) failed.value = true }
    }
}

@Composable
internal fun rememberActions(): Actions {
    val scope = rememberCoroutineScope()
    val failed = remember { mutableStateOf(false) }
    return remember(scope) { Actions(scope, failed) }
}

internal fun copyToClipboard(context: Context, text: String) {
    context.getSystemService(ClipboardManager::class.java).setPrimaryClip(ClipData.newPlainText("Margin", text))
}
