package com.spokenmargins.following

import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.unit.Density
import com.github.takahirom.roborazzi.captureRoboImage
import com.github.takahirom.roborazzi.captureScreenRoboImage
import com.spokenmargins.contracts.FollowedSource
import com.spokenmargins.contracts.fakes.FakeNavigator
import com.spokenmargins.contracts.fakes.FakeServices
import com.spokenmargins.design.SpokenMarginsTheme
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** Every Following screen in light, dark and at 200% font size, into build/outputs/roborazzi. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [36], qualifiers = "w400dp-h880dp-xhdpi")
class FollowingScreenshots {
    @get:Rule val compose = createComposeRule()

    private fun services() = FakeServices().apply {
        following.sources.value = following.sources.value + listOf(
            FollowedSource("source-2", "The Tide Table: letters from a working harbour", "https://example.com/tide.xml",
                newCount = 120, newestTitle = "What the pilots knew about the second high water, and why nobody wrote it down",
                newestAt = "2025-12-18T09:00:00Z", pickCount = 1, playEpisodeId = "episode-9", isPodcast = false),
            FollowedSource("source-3", "Acoustics reading", "https://zotero.org/groups/1", newestAt = "2026-12-01T09:00:00Z",
                isPaperList = true, detail = "Zotero · 4 new papers", newCount = 4),
            FollowedSource("source-4", "Loud Takes", "https://example.com/loud.xml", quiet = true),
        )
    }

    private fun shoot(name: String, whole: Boolean = false, content: @Composable (FakeServices) -> Unit) {
        val services = services()
        var dark = false
        var scale = 1f
        val variant = androidx.compose.runtime.mutableStateOf(0)
        compose.setContent {
            dark = variant.value == 1
            scale = if (variant.value == 2) 2f else 1f
            val density = LocalDensity.current
            CompositionLocalProvider(LocalDensity provides Density(density.density, scale)) {
                SpokenMarginsTheme(dark) { androidx.compose.material3.Surface { content(services) } }
            }
        }
        listOf("light", "dark", "large").forEachIndexed { index, label ->
            variant.value = index
            compose.waitForIdle()
            val path = "build/outputs/roborazzi/$name-$label.png"
            if (whole) captureScreenRoboImage(path) else compose.onRoot().captureRoboImage(path)
        }
    }

    private val navigator = FakeNavigator()

    @Test fun tab() = shoot("tab") { FollowingScreen(it, navigator) }

    @Test fun empty() = shoot("empty") {
        it.following.sources.value = emptyList()
        FollowingScreen(it, navigator)
    }

    @Test fun show() = shoot("show") { SourceScreen(it, navigator, "source-1") }

    @Test fun papers() = shoot("papers") { SourceScreen(it, navigator, "source-3") }

    @Test fun follow() = shoot("follow") { FollowForm(it, FollowingWork.of(it.following), {}, {}, {}) }

    @Test fun browse() = shoot("browse") { BrowsePage(it, navigator, FollowingWork.of(it.following)) {} }

    @Test fun rules() = shoot("rules") { RulesPage(it.following, FollowingWork.of(it.following)) {} }

    @Test fun hearLess() = shoot("hear-less") {
        HearLessForm(it.following, FollowingWork.of(it.following), "source-1", "episode-1", {}, {})
    }

    @Test fun import() = shoot("import") { OpmlPage(it.following, FollowingWork.of(it.following)) {} }
}
