package com.spokenmargins.clubs

import androidx.compose.material3.Surface
import androidx.compose.runtime.Composable
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onRoot
import com.github.takahirom.roborazzi.captureRoboImage
import com.spokenmargins.contracts.*
import com.spokenmargins.contracts.fakes.FakeNavigator
import com.spokenmargins.contracts.fakes.FakeServices
import com.spokenmargins.design.SpokenMarginsTheme
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.ParameterizedRobolectricTestRunner
import org.robolectric.ParameterizedRobolectricTestRunner.Parameters
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/** Every club screen and sheet in light, dark, and at 200% font size. */
@RunWith(ParameterizedRobolectricTestRunner::class)
@Config(sdk = [36], qualifiers = "w400dp-h860dp-xhdpi")
class ClubScreenshotsTest(private val look: String, private val dark: Boolean, private val scale: Float) {
    @get:Rule val compose = createComposeRule()
    private val fake = FakeClubs()
    private val services = object : Services by FakeServices() {
        override val clubs: ClubsRepository = fake
    }

    private fun shoot(name: String, content: @Composable () -> Unit) {
        RuntimeEnvironment.setFontScale(scale)
        compose.setContent { SpokenMarginsTheme(dark) { Surface(content = content) } }
        compose.onRoot().captureRoboImage("build/outputs/roborazzi/$name-$look.png")
    }

    @Test fun following() = shoot("following") { ClubFollowingSection(fake, {}) }

    @Test fun club() = shoot("club") { ClubScreen(services, FakeNavigator(), "c1") }

    @Test fun emptyClub() {
        fake.screenState = fake.screenState.copy(empty = true, threads = emptyList(), peopleLine = "Just you so far",
            faces = listOf(ClubFace("You", "Y", "you")), pinned = ClubPinned("invite", "Invite friends", true),
            emptyTitle = "Just you so far", emptyNote = "A club nobody posts to in its first 7 days is deleted.")
        shoot("club-empty") { ClubScreen(services, FakeNavigator(), "c1") }
    }

    @Test fun start() = shoot("start") { StartClubForm(fake) {} }

    @Test fun join() = shoot("join") { JoinClubForm(fake, "link", {}, {}) }

    @Test fun post() = shoot("post") { PostForm(fake, "c1") {} }

    @Test fun report() = shoot("report") { ReportForm(fake, "c1", fake.screenState.threads[0].entries[0]) {} }

    @Test fun agree() = shoot("agree") { AgreeForm(fake) {} }

    companion object {
        @JvmStatic
        @Parameters(name = "{0}")
        fun looks() = listOf(arrayOf<Any>("light", false, 1f), arrayOf<Any>("dark", true, 1f), arrayOf<Any>("large", false, 2f))
    }
}
