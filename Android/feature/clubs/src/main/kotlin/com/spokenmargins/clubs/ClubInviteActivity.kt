package com.spokenmargins.clubs

import android.content.Intent
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.layout.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import com.spokenmargins.contracts.*
import com.spokenmargins.design.SpokenMarginsTheme

/**
 * Where a tapped invite link lands: the Join sheet, then the club itself. Only debug builds declare it in a manifest,
 * because only they have clubs.
 */
class ClubInviteActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        val host = application as? ClubsHost
        val link = intent?.dataString
        if (host?.services?.clubs == null || link == null) return finish()
        setContent {
            SpokenMarginsTheme {
                Surface(Modifier.fillMaxSize()) {
                    Box(Modifier.safeDrawingPadding()) { Invite(host, link, InviteNavigator(), ::finish) }
                }
            }
        }
    }

    /** Anything beyond the club opens the app, where the player the club started carries on. */
    private inner class InviteNavigator : Navigator {
        private fun app() {
            packageManager.getLaunchIntentForPackage(packageName)?.let { startActivity(it.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }
            finish()
        }
        override fun back() = finish()
        override fun openItem(itemId: String) = app()
        override fun openNowPlaying() = app()
        override fun openSource(sourceId: String) = app()
        override fun openMargin(marginId: String) = app()
        override fun openAdd() = app()
        override fun openShare(itemId: String, marginIds: List<String>) = app()
        override fun openPacket(path: String) = app()
        override fun openCapture(written: Boolean, replyToId: String?) = app()
        override fun openVoices() = app()
        override fun openExport() = app()
    }
}

@Composable
private fun Invite(host: ClubsHost, link: String, navigator: Navigator, close: () -> Unit) {
    val clubs = host.services.clubs ?: return
    var read by remember { mutableStateOf<ClubLink?>(null) }
    var problem by remember { mutableStateOf<String?>(null) }
    var joined by rememberSaveable { mutableStateOf<String?>(null) }
    LaunchedEffect(link) {
        problem = attempt {
            host.open()
            clubs.refresh()
            read = clubs.readLink(link)
        }
    }
    val found = read
    val club = joined ?: found?.takeIf { it.joined }?.clubId
    when {
        club != null -> ClubScreen(host.services, navigator, club)
        found?.kind == "invite" -> JoinClubForm(clubs, found.link ?: link, onJoined = { joined = it.clubId }, onNotNow = close)
        else -> Column(Modifier.padding(24.dp), verticalArrangement = Arrangement.spacedBy(16.dp)) {
            val words = problem ?: found?.message
            if (words != null || found != null) {
                Text(words ?: "This link doesn't open a club.")
                TextButton(onClick = close) { Text("Close") }
            }
        }
    }
}
