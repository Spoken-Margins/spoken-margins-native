package com.spokenmargins.margins

import android.Manifest
import android.app.Application
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.unit.Density
import androidx.test.core.app.ApplicationProvider
import com.github.takahirom.roborazzi.captureRoboImage
import com.spokenmargins.contracts.Margin
import com.spokenmargins.contracts.MarginPlace
import com.spokenmargins.contracts.fakes.FakeNavigator
import com.spokenmargins.contracts.fakes.FakeServices
import com.spokenmargins.design.SpokenMarginsTheme
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.ParameterizedRobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import java.time.Instant

@RunWith(ParameterizedRobolectricTestRunner::class)
@Config(qualifiers = "w411dp-h891dp-xhdpi")
class ScreenshotTest(private val variant: String) {
    companion object {
        @JvmStatic
        @ParameterizedRobolectricTestRunner.Parameters(name = "{0}")
        fun variants() = listOf("light", "dark", "large")
    }

    @get:Rule val compose = createComposeRule()
    private val services = FakeServices()
    private val navigator = FakeNavigator()

    private fun shoot(name: String, content: @Composable () -> Unit) {
        compose.setContent {
            val density = LocalDensity.current
            CompositionLocalProvider(LocalDensity provides Density(density.density, if (variant == "large") 2f else 1f)) {
                SpokenMarginsTheme(dark = variant == "dark", content = content)
            }
        }
        compose.waitForIdle()
        compose.onRoot().captureRoboImage("build/outputs/roborazzi/$name-$variant.png")
    }

    private val now = Instant.parse("2026-12-24T12:00:00Z")

    private fun session() = ListenBackSession(EpisodePlayer(), MemoryHistory(), CoroutineScope(Dispatchers.Unconfined), { ids ->
        RenderedEpisode("unused", ids.mapIndexed { i, id -> com.spokenmargins.contracts.Chapter(id, "", startMs = i * 20_000L) }, ids, 40_000)
    }) { now }

    @Test fun margins() {
        // A third Margin this week, so the Listen Back card shows.
        services.margins.all.value += Margin("margin-4", "item-episode", place = MarginPlace(mediaTimeMs = 1_900_000),
            createdAt = "2026-12-21T08:00:00Z", text = "Ask Dad about the salt cellar.", starred = true)
        val session = session()
        shoot("margins") { androidx.compose.material3.Surface { MarginsContent(services, navigator, session, now) } }
    }

    @Test fun listenBack() {
        val session = session()
        session.open(listOf("margin-1", "margin-3"), "s")
        shoot("listen-back") { MarginsContent(services, navigator, session, now) }
    }

    @Test fun detail() = shoot("detail") { androidx.compose.material3.Surface { MarginScreen(services, navigator, "margin-2") } }

    private fun capture(written: Boolean, name: String) {
        shadowOf(ApplicationProvider.getApplicationContext<Application>()).grantPermissions(Manifest.permission.RECORD_AUDIO)
        val model = CaptureModel(services, written, null, MemoryDrafts(), CoroutineScope(Dispatchers.Unconfined))
        if (written) model.edit("Salt as wages. Worth checking.")
        shoot(name) { CaptureContent(services, navigator, model) }
    }

    @Test fun recording() = capture(false, "recording")
    @Test fun writing() = capture(true, "writing")
}
