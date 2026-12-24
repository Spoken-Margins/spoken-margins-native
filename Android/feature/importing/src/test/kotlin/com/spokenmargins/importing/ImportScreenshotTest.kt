package com.spokenmargins.importing

import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.material3.Surface
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.unit.Density
import com.github.takahirom.roborazzi.captureRoboImage
import com.spokenmargins.contracts.EpisodeChoice
import com.spokenmargins.contracts.Show
import com.spokenmargins.design.SpokenMarginsTheme
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [36], qualifiers = "w411dp-h891dp-xhdpi")
class ImportScreenshotTest {
    @get:Rule val compose = createComposeRule()

    private val results = ImportState(
        added = listOf(AddedItem("1", "The Tide Tables, a long essay about harbours", false, Show("f", "Harbour Hour"))),
        problems = listOf("This PDF is larger than the 50 MB import limit."),
    )
    private val review = ImportState(
        review = EpisodeReview(
            "u",
            listOf(
                EpisodeChoice("a", "Part one: the flood", "Harbour Hour", durationMs = 3_725_000, confidence = 0.82),
                EpisodeChoice("b", "Part two: the ebb", "Harbour Hour", durationMs = 2_410_000, confidence = 0.64),
            ),
        ),
    )

    private fun capture(name: String, content: @Composable () -> Unit) {
        var dark = false
        var scale = 1f
        val look = androidx.compose.runtime.mutableStateOf(0)
        compose.setContent {
            look.value
            val density = LocalDensity.current
            CompositionLocalProvider(LocalDensity provides Density(density.density, scale)) {
                SpokenMarginsTheme(dark) { Surface { content() } }
            }
        }
        for ((suffix, isDark, fontScale) in listOf(Triple("light", false, 1f), Triple("dark", true, 1f), Triple("large", false, 2f))) {
            dark = isDark
            scale = fontScale
            look.value++
            compose.waitForIdle()
            compose.onRoot().captureRoboImage("build/outputs/roborazzi/${name}_$suffix.png")
        }
    }

    @Composable private fun Outcomes(state: ImportState) = ImportOutcomes(state, {}, {}, {}, {})
    @Composable private fun Shared(state: ImportState) = ImportOutcomes(state, {}, null, {}, {}, openLabel = "Open Spoken Margins")
    @Composable private fun Screen(state: ImportState) = AddContent(state, {}, {}, {}, { _, _ -> }, {}) { Outcomes(state) }

    @Test fun add() = capture("add") { Screen(ImportState()) }
    @Test fun addWorking() = capture("add_working") { Screen(ImportState(working = "Adding 2 of 3 minutes.pdf…")) }
    @Test fun addResults() = capture("add_results") { Screen(results) }
    @Test fun addReview() = capture("add_review") { Screen(review) }
    @Test fun addInbox() = capture("add_inbox") {
        AddContent(
            ImportState(), {}, {}, {}, { _, _ -> }, {},
            inbox = listOf(FailedLink("https://example.com/a/very/long/address/that/wraps/onto/another/line", "This page is no longer there.")),
        ) {}
    }
    @Test fun share() = capture("share_results") { ShareContent(results, {}) { Shared(results) } }
}
