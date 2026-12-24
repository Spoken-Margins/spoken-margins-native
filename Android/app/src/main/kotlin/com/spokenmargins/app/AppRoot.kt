package com.spokenmargins.app

import android.net.Uri
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.padding
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Podcasts
import androidx.compose.material.icons.outlined.Settings
import androidx.compose.material.icons.outlined.FormatQuote
import androidx.compose.material.icons.outlined.LocalLibrary
import androidx.compose.material3.Icon
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.navigation.NavBackStackEntry
import androidx.navigation.NavHostController
import androidx.navigation.compose.NavHost
import androidx.navigation.compose.composable
import androidx.navigation.compose.currentBackStackEntryAsState
import androidx.navigation.compose.rememberNavController
import com.spokenmargins.contracts.Navigator
import com.spokenmargins.contracts.Services
import com.spokenmargins.firstrun.FirstRunScreen
import com.spokenmargins.following.FollowingScreen
import com.spokenmargins.following.SourceScreen
import com.spokenmargins.friends.ArrivalScreen
import com.spokenmargins.importing.AddScreen
import com.spokenmargins.library.ItemScreen
import com.spokenmargins.library.LibraryScreen
import com.spokenmargins.margins.CaptureScreen
import com.spokenmargins.margins.MarginScreen
import com.spokenmargins.margins.MarginsScreen
import com.spokenmargins.notes.ExportScreen
import com.spokenmargins.nowplaying.MiniPlayer
import com.spokenmargins.nowplaying.NowPlayingScreen
import com.spokenmargins.settings.SettingsScreen
import com.spokenmargins.settings.VoicesScreen
import com.spokenmargins.sharing.ShareScreen

private enum class Tab(val route: String, val label: String, val icon: ImageVector) {
    Library("library", "Library", Icons.Outlined.LocalLibrary),
    Following("following", "Following", Icons.Outlined.Podcasts),
    Margins("margins", "Margins", Icons.Outlined.FormatQuote),
    Settings("settings", "Settings", Icons.Outlined.Settings),
}

/** Routes that own the whole screen, so no mini player. */
private val fullScreen = setOf("nowPlaying", "capture/{written}?replyTo={replyTo}", "firstRun")

/** The four tabs, the mini player above them, and every screen a [Navigator] can open. */
@Composable
fun AppRoot(services: Services, openFailure: String? = null) {
    if (openFailure != null) return Text("Your Library couldn't be opened. Nothing was changed. $openFailure")
    val controller = rememberNavController()
    val navigator = remember(controller) { AppNavigator(controller) }
    val route = controller.currentBackStackEntryAsState().value?.destination?.route
    Scaffold(bottomBar = {
        Column {
            if (route != null && route !in fullScreen) MiniPlayer(services, navigator)
            if (Tab.entries.any { it.route == route }) NavigationBar {
                for (tab in Tab.entries) NavigationBarItem(
                    selected = route == tab.route,
                    onClick = {
                        controller.navigate(tab.route) {
                            popUpTo(controller.graph.startDestinationId) { saveState = true }
                            launchSingleTop = true
                            restoreState = true
                        }
                    },
                    icon = { Icon(tab.icon, contentDescription = null) },
                    label = { Text(tab.label) },
                )
            }
        }
    }) { padding ->
        NavHost(controller, startDestination = Tab.Library.route, Modifier.padding(padding)) {
            composable("library") { LibraryScreen(services, navigator) }
            composable("following") { FollowingScreen(services, navigator) }
            composable("margins") { MarginsScreen(services, navigator) }
            composable("settings") { SettingsScreen(services, navigator) }
            composable("item/{id}") { ItemScreen(services, navigator, it.text("id")) }
            composable("nowPlaying") { NowPlayingScreen(services, navigator) }
            composable("source/{id}") { SourceScreen(services, navigator, it.text("id")) }
            composable("margin/{id}") { MarginScreen(services, navigator, it.text("id")) }
            composable("add") { AddScreen(services, navigator) }
            composable("share/{id}?margins={margins}") {
                ShareScreen(services, navigator, it.text("id"), it.text("margins").split(",").filter(String::isNotEmpty))
            }
            composable("packet/{path}") { ArrivalScreen(services, navigator, it.text("path")) }
            composable("capture/{written}?replyTo={replyTo}") {
                CaptureScreen(services, navigator, it.text("written") == "true", it.text("replyTo").ifEmpty { null })
            }
            composable("voices") { VoicesScreen(services, navigator) }
            composable("export") { ExportScreen(services, navigator) }
            composable("firstRun") { FirstRunScreen(services, navigator) }
        }
    }
}

private fun NavBackStackEntry.text(name: String) = arguments?.getString(name).orEmpty()

internal class AppNavigator(private val controller: NavHostController) : Navigator {
    override fun back() { controller.popBackStack() }
    override fun openItem(itemId: String) = go("item/${Uri.encode(itemId)}")
    override fun openNowPlaying() = go("nowPlaying")
    override fun openSource(sourceId: String) = go("source/${Uri.encode(sourceId)}")
    override fun openMargin(marginId: String) = go("margin/${Uri.encode(marginId)}")
    override fun openAdd() = go("add")
    override fun openShare(itemId: String, marginIds: List<String>) =
        go("share/${Uri.encode(itemId)}?margins=${Uri.encode(marginIds.joinToString(","))}")
    override fun openPacket(path: String) = go("packet/${Uri.encode(path)}")
    override fun openCapture(written: Boolean, replyToId: String?) = go("capture/$written?replyTo=${Uri.encode(replyToId.orEmpty())}")
    override fun openVoices() = go("voices")
    override fun openExport() = go("export")
    /** A second tap on the same control must not stack the same screen twice; another item of the same kind still does. */
    private fun go(route: String) {
        val current = controller.currentBackStackEntry
        if (current?.savedStateHandle?.get<String>("opened") == route) return
        controller.navigate(route)
        controller.currentBackStackEntry?.savedStateHandle?.set("opened", route)
    }
}
