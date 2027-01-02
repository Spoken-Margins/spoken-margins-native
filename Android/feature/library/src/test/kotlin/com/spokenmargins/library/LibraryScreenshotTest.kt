package com.spokenmargins.library

import androidx.compose.material3.Surface
import androidx.compose.runtime.Composable
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performClick
import com.github.takahirom.roborazzi.captureRoboImage
import com.spokenmargins.contracts.Navigator
import com.spokenmargins.contracts.Services
import com.spokenmargins.contracts.fakes.FakeNavigator
import com.spokenmargins.contracts.fakes.Samples
import com.spokenmargins.design.SpokenMarginsTheme
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/** Each page in light, dark and at 200% text, written to build/outputs/roborazzi. */
@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w400dp-h860dp-xhdpi")
class LibraryScreenshotTest {
    @get:Rule val compose = createComposeRule()

    private fun shoot(name: String, open: () -> Unit = {}, screen: @Composable (Services, Navigator) -> Unit) {
        var dark = androidx.compose.runtime.mutableStateOf(false)
        var scale = androidx.compose.runtime.mutableStateOf(1f)
        val services = QueryingServices()
        compose.setContent {
            val density = androidx.compose.ui.platform.LocalDensity.current
            androidx.compose.runtime.CompositionLocalProvider(
                androidx.compose.ui.platform.LocalDensity provides androidx.compose.ui.unit.Density(density.density, scale.value),
            ) { SpokenMarginsTheme(dark.value) { Surface { screen(services, FakeNavigator()) } } }
        }
        compose.waitForIdle()
        open()
        for ((suffix, isDark, size) in listOf(Triple("light", false, 1f), Triple("dark", true, 1f), Triple("large", false, 2f))) {
            dark.value = isDark
            scale.value = size
            compose.waitForIdle()
            compose.onRoot().captureRoboImage("build/outputs/roborazzi/$name-$suffix.png")
        }
    }

    private fun tap(text: String) = compose.onNodeWithText(text).performClick()
    private fun tapLabel(label: String) = compose.onNodeWithContentDescription(label).performClick()

    @Test fun library() = shoot("library") { s, n -> LibraryScreen(s, n) }

    @Test fun libraryAllItems() = shoot("library-items", { tap("All items") }) { s, n -> LibraryScreen(s, n) }

    @Test fun collection() = shoot("collection", { tap("Sea things") }) { s, n -> LibraryScreen(s, n) }

    @Test fun selecting() = shoot("select", { tap("All items"); tapLabel("Library options"); tap("Select items"); tap("Select all") }) { s, n -> LibraryScreen(s, n) }

    @Test fun trash() = shoot("trash", { tapLabel("Library options"); tap("Recently Deleted") }) { s, n ->
        androidx.compose.runtime.LaunchedEffect(Unit) { s.library.moveToTrash(listOf(Samples.paper.id)) }
        LibraryScreen(s, n)
    }

    @Test fun queue() = shoot("queue", { tap("Play queue · 2") }) { s, n ->
        androidx.compose.runtime.LaunchedEffect(Unit) { s.player.setQueue(listOf(Samples.article.id, Samples.episode.id)) }
        LibraryScreen(s, n)
    }

    @Test fun episode() = shoot("item-episode") { s, n -> ItemScreen(s, n, Samples.episode.id) }

    @Test fun article() = shoot("item-article") { s, n -> ItemScreen(s, n, Samples.article.id) }

    @Test fun notebookPage() = shoot("notebook", { tap("Read all Margins") }) { s, n -> ItemScreen(s, n, Samples.episode.id) }

    @Test fun findPage() = shoot("find-in-text", { tap("Find in text") }) { s, n -> ItemScreen(s, n, Samples.article.id) }

    @Test fun collectionSheet() = shoot("collection-sheet", {
        tapLabel("${kindLabel(Samples.article)} options"); tap("Add to collection…")
    }) { s, n -> ItemScreen(s, n, Samples.article.id) }
}
