package com.spokenmargins.clubs

import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.hasClickAction
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.longClick
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.test.performTouchInput
import com.github.takahirom.roborazzi.captureRoboImage
import com.spokenmargins.contracts.*
import com.spokenmargins.contracts.fakes.FakeNavigator
import com.spokenmargins.contracts.fakes.FakeServices
import com.spokenmargins.design.SpokenMarginsTheme
import kotlinx.coroutines.flow.MutableStateFlow
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

private val sheetWords = ClubWords(
    consentTitle = "Start or join a club?", consent = "What goes to our server.", serverKeepsLink = "What our server keeps",
    keyLine = "Only people with the invite link can open it. We can't.", removeLine = "To remove someone, start a new club.",
    hearAllLine = "You'll hear everything posted so far.", postWarning = "Everyone in the club hears these. A post can't be taken back.",
    followRowTitle = "Start a book club", followRowNote = "Hear friends' Margins on what you're all reading",
    startTitle = "New book club", clubNameLabel = "Club name", clubNamePlaceholder = "Thursday Readers", yourNameLabel = "Your name",
    startButton = "Start club and invite", joinEyebrow = "You're invited", joinTitle = "Join a book club", joinButton = "Join",
    notNow = "Not now", agreeButton = "Continue", hideMarginMessage = "It will disappear from this phone.",
    reportMarginTitle = "Report this Margin", reportClubTitle = "Report this club",
    reportMarginFootnote = "This Margin is removed for everyone in the club at once.",
    reportClubFootnote = "Reporting ends this club for everyone in it.", reportCategoryLabel = "What is wrong?",
    reportReasonLabel = "What happened?", reportSend = "Send Report",
    reportCategories = listOf(ClubReportCategory("harassment", "Harassment or defamation"), ClubReportCategory("other", "Other")),
)

private class FakeClubs : ClubsRepository {
    val calls = mutableListOf<String>()
    override val overview = MutableStateFlow<ClubsOverview?>(
        ClubsOverview(true, true, listOf(ClubRow("c1", "Thursday Readers", "Ana and Ben · The Salt Road", 3,
            listOf(ClubFace("Ana", "A", "plum"), ClubFace("Ben", "B", "ochre")), "Thursday Readers, book club, 3 new"))),
    )
    var screenState = ClubScreenState(
        present = true, name = "Thursday Readers", eyebrow = "Book club", peopleLine = "You, Ana and Ben", showsMenu = true,
        menuInvite = true, menuPost = true,
        faces = listOf(ClubFace("You", "Y", "you"), ClubFace("Ana", "A", "plum"), ClubFace("Ben", "B", "ochre")),
        threads = listOf(ClubThread("item-episode", "The history of salt", "42 min", listOf(
            ClubEntry("m1", "shared::l1::m1", "Ana", isNew = true, canHideSender = true, words = "Salt as wages. I didn't know that.",
                momentLine = "at 12:34 · today", mediaTimeMs = 754_000, layerId = "l1"),
            ClubEntry("m2", "s::m2", "You", isOwn = true, isSpoken = true, spokenLength = "0:09", momentLine = "at 21:50 · today",
                mediaTimeMs = 1_310_000),
        ))),
        pinned = ClubPinned("postNew", "Post 1 new Margin", true), link = "https://example.com/c/1#k", inviteMessage = "Join",
        leaveTitle = "Leave Thursday Readers?", leaveMessage = "The Margins you got stay.",
    )
    var sheet = ClubPostSheetState("Thursday Readers", listOf(ClubFace("Ana", "A", "plum")),
        "Everyone in the club hears these. A post can't be taken back.",
        listOf(ClubPostGroup("item-episode", "The history of salt", true, listOf(
            ClubPostMargin("m2", words = "A thought about wages", timeLabel = "21:50", ticked = true),
            ClubPostMargin("m3", words = "An older thought", timeLabel = "3:05"),
        ))))
    var postOutcome = ClubPostOutcome(confirmation = "Posted to Thursday Readers")
    var reportOutcomes = ArrayDeque(listOf(ClubReportOutcome(banner = "Reported. Reference 7.")))

    override suspend fun refresh() {}
    override suspend fun check(clubId: String?, pull: Boolean) { calls += "check:$pull" }
    override suspend fun progress(clubId: String): String? = null
    override suspend fun screen(clubId: String) = screenState
    override suspend fun readLink(text: String) = ClubLink("invite", "c1", text)
    override suspend fun start(name: String, yourName: String?): JoinedClub {
        calls += "start:$name:$yourName"
        return JoinedClub("c1", name, "https://example.com/c/1#k", "Join $name")
    }
    override suspend fun join(link: String, yourName: String?): JoinedClub {
        calls += "join:$yourName"
        return JoinedClub("c1", "Thursday Readers", link, "Join")
    }
    override suspend fun agree() {}
    override suspend fun postSheet(clubId: String) = sheet
    override suspend fun post(clubId: String, yourName: String?, items: List<ClubPostItem>): ClubPostOutcome {
        calls += "post:" + items.joinToString { "${it.itemId}=${it.marginIds}" }
        return postOutcome
    }
    override suspend fun leave(clubId: String) { calls += "leave" }
    override suspend fun setMuted(clubId: String, muted: Boolean) { calls += "mute:$muted" }
    override suspend fun report(clubId: String, marginId: String?, category: String, reason: String?, reference: String?): ClubReportOutcome {
        calls += "report:$marginId:$category:$reason:$reference"
        return reportOutcomes.removeFirst()
    }
    override suspend fun hideMargin(layerId: String, marginId: String) { calls += "hide:$layerId:$marginId" }
    override suspend fun hideSender(layerId: String) { calls += "hideSender:$layerId" }
    override var yourName = ""
    override val words = sheetWords
}

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [36], qualifiers = "w400dp-h860dp-xhdpi")
class ClubScreensTest {
    @get:Rule val compose = createComposeRule()
    private val fake = FakeClubs()
    private val navigator = FakeNavigator()
    private val services = object : Services by FakeServices() {
        override val clubs: ClubsRepository = fake
    }

    private fun show(dark: Boolean = false, scale: Float = 1f, content: @androidx.compose.runtime.Composable () -> Unit) {
        RuntimeEnvironment.setFontScale(scale)
        compose.setContent { SpokenMarginsTheme(dark) { androidx.compose.material3.Surface(content = content) } }
    }

    private fun club(dark: Boolean = false, scale: Float = 1f) = show(dark, scale) { ClubScreen(services, navigator, "c1") }
    private fun shoot(name: String) = compose.onRoot().captureRoboImage("build/outputs/roborazzi/$name.png")

    @Test fun clubLight() { club(); shoot("club-light") }
    @Test fun clubDark() { club(dark = true); shoot("club-dark") }
    @Test fun clubLargeText() { club(scale = 2f); shoot("club-large") }

    @Test fun emptyClub() {
        fake.screenState = fake.screenState.copy(empty = true, threads = emptyList(), peopleLine = "Just you so far",
            faces = listOf(ClubFace("You", "Y", "you")), pinned = ClubPinned("invite", "Invite friends", true),
            emptyTitle = "Just you so far", emptyNote = "A club nobody posts to in its first 7 days is deleted.")
        club()
        shoot("club-empty")
    }

    @Test fun followingSectionLight() { show { ClubFollowingSection(fake, {}) }; shoot("following-light") }
    @Test fun followingSectionLargeDark() { show(dark = true, scale = 2f) { ClubFollowingSection(fake, {}) }; shoot("following-large-dark") }

    @Test fun sheets() {
        show { PostForm(fake, "c1") {} }
        shoot("post-light")
    }

    @Test fun postLargeDark() {
        show(dark = true, scale = 2f) { PostForm(fake, "c1") {} }
        shoot("post-large-dark")
    }

    @Test fun startForm() { show { StartClubForm(fake) {} }; shoot("start-light") }
    @Test fun joinFormDarkLarge() { show(dark = true, scale = 2f) { JoinClubForm(fake, "link", {}, {}) }; shoot("join-large-dark") }
    @Test fun reportForm() { show { ReportForm(fake, "c1", fake.screenState.threads[0].entries[0]) {} }; shoot("report-light") }

    @Test fun onlyTickedMarginsArePosted() {
        var posted: String? = null
        show { PostForm(fake, "c1") { posted = it } }
        compose.onNodeWithText("Post 1 Margin").performScrollTo().performClick()
        compose.waitForIdle()
        assertEquals(listOf("post:item-episode=[m2]"), fake.calls)
        assertEquals("Posted to Thursday Readers", posted)
    }

    @Test fun aClubNeedsANameWithALetter() {
        show { StartClubForm(fake) {} }
        compose.onNodeWithText("Start club and invite").assertIsNotEnabled()
        compose.onNodeWithText("Club name").performTextInput("Thursday Readers")
        compose.onNodeWithText("Start club and invite").assertIsEnabled().performClick()
        compose.waitForIdle()
        assertEquals(listOf("start:Thursday Readers:null"), fake.calls)
    }

    @Test fun aReportThatOwesAReasonIsSentAgainWithItsReference() {
        fake.reportOutcomes = ArrayDeque(listOf(
            ClubReportOutcome(reference = "r9", footer = "Please say what happened, then send again."),
            ClubReportOutcome(banner = "Reported. Reference r9."),
        ))
        var banner: String? = null
        show { ReportForm(fake, "c1", fake.screenState.threads[0].entries[0]) { banner = it } }
        compose.onNodeWithText("Harassment or defamation").performClick()
        compose.onNodeWithText("Send Report").performScrollTo().performClick()
        compose.waitForIdle()
        compose.onNodeWithText("Send Report").assertIsNotEnabled()
        compose.onNodeWithText("What happened?").performTextInput("It names me.")
        compose.onNodeWithText("Send Report").performScrollTo().performClick()
        compose.waitForIdle()
        assertEquals(listOf("report:m1:harassment:null:null", "report:m1:harassment:It names me.:r9"), fake.calls)
        assertEquals("Reported. Reference r9.", banner)
    }

    @Test fun aFriendsMarginCanBeHiddenAfterConfirming() {
        club()
        compose.onNodeWithText("Salt as wages. I didn't know that.").performTouchInput { longClick() }
        compose.onNodeWithText("Hide this Margin").performClick()
        compose.onNodeWithText("It will disappear from this phone.").assertExists()
        assertEquals(emptyList<String>(), fake.calls.filter { it.startsWith("hide") })
        compose.onNode(hasText("Hide this Margin") and hasClickAction()).performClick()
        compose.waitForIdle()
        assertEquals(listOf("hide:l1:m1"), fake.calls.filter { it.startsWith("hide") })
    }

    @Test fun leavingAsksFirstThenGoesBack() {
        club()
        compose.onNodeWithContentDescription("Club options").performClick()
        compose.onNodeWithText("Leave club").performClick()
        compose.onNodeWithText("Leave").performClick()
        compose.waitForIdle()
        assertEquals("leave", fake.calls.last())
        assertEquals(listOf("back"), navigator.calls)
    }
}
