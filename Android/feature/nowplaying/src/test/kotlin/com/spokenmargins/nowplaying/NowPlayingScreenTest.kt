package com.spokenmargins.nowplaying

import android.graphics.Bitmap
import kotlinx.coroutines.runBlocking
import com.spokenmargins.contracts.MarginPlace
import androidx.compose.ui.unit.dp
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.graphics.toPixelMap
import androidx.compose.ui.test.captureToImage
import com.spokenmargins.design.MarginTheme
import kotlin.math.abs
import org.junit.Assert.assertTrue
import androidx.compose.foundation.layout.Column
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.hasAnyAncestor
import androidx.compose.ui.test.hasScrollToNodeAction
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.isSelectable
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performScrollToNode
import androidx.compose.ui.test.performSemanticsAction
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.unit.Density
import com.github.takahirom.roborazzi.captureRoboImage
import com.spokenmargins.contracts.FootnoteOffer
import com.spokenmargins.contracts.ItemKind
import com.spokenmargins.contracts.ItemOutline
import com.spokenmargins.contracts.ItemText
import com.spokenmargins.contracts.LibraryRepository
import com.spokenmargins.contracts.ListeningMaps
import com.spokenmargins.contracts.MapChapter
import com.spokenmargins.contracts.PlayerController
import com.spokenmargins.contracts.PlayerState
import com.spokenmargins.contracts.Services
import com.spokenmargins.contracts.SkimPlan
import com.spokenmargins.contracts.SleepPreview
import com.spokenmargins.contracts.SleepSegment
import com.spokenmargins.contracts.SleepStrip
import com.spokenmargins.contracts.TextBlock
import com.spokenmargins.contracts.fakes.FakeNavigator
import com.spokenmargins.contracts.fakes.FakeServices
import com.spokenmargins.contracts.fakes.Samples
import com.spokenmargins.design.SpokenMarginsTheme
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w411dp-h891dp-xhdpi")
class NowPlayingScreenTest {
    @get:Rule val compose = createComposeRule()
    private val services = FakeServices()
    private val navigator = FakeNavigator()
    private val pictures = mutableListOf<String>()

    private fun show(dark: Boolean = false, fontScale: Float = 1f, content: @Composable () -> Unit) {
        compose.setContent {
            val density = LocalDensity.current
            CompositionLocalProvider(
                LocalDensity provides Density(density.density, fontScale),
                LocalPictures provides PictureSource { url, _ ->
                    pictures += url
                    Bitmap.createBitmap(320, 180, Bitmap.Config.ARGB_8888).apply { eraseColor(0xFF7A8F85.toInt()) }
                },
            ) { SpokenMarginsTheme(dark) { Surface(color = MaterialTheme.colorScheme.background) { content() } } }
        }
        compose.waitForIdle()
    }

    private fun screen(pane: Pane = Pane.Now): @Composable () -> Unit = { NowPlayingScreen(services, navigator, pane) }

    private fun reading() {
        services.player.state.value = PlayerState(Samples.article.id, Samples.article.title, "Harbour Notes", kind = ItemKind.Text,
            playing = true, positionMs = 3_000, durationMs = 41_000, spokenStart = 23, spokenEnd = 51)
    }

    private fun bounds(description: String): Rect = compose.onNodeWithContentDescription(description).fetchSemanticsNode().boundsInRoot

    private fun shoot(name: String, dark: Boolean, scale: Float, content: @Composable () -> Unit) {
        show(dark, scale, content)
        val suffix = when { scale > 1f -> "large"; dark -> "dark"; else -> "light" }
        compose.onRoot().captureRoboImage("build/outputs/roborazzi/$name-$suffix.png")
    }

    @Test fun episodeLight() = shoot("episode", false, 1f, screen())
    @Test fun episodeDark() = shoot("episode", true, 1f, screen())
    @Test fun episodeLarge() = shoot("episode", false, 2f, screen())
    @Test fun readingLight() { reading(); shoot("reading", false, 1f, screen()) }
    @Test fun readingDark() { reading(); shoot("reading", true, 1f, screen()) }
    @Test fun readingLarge() { reading(); shoot("reading", false, 2f, screen()) }
    @Test fun timelineLight() { reading(); shoot("timeline", false, 1f, screen(Pane.Timeline)) }
    @Test fun timelineDark() { reading(); shoot("timeline", true, 1f, screen(Pane.Timeline)) }
    @Test fun timelineLarge() { reading(); shoot("timeline", false, 2f, screen(Pane.Timeline)) }
    @Test fun episodeTimelineLight() = shoot("timeline-episode", false, 1f, screen(Pane.Timeline))
    @Test fun miniLight() = shoot("mini", false, 1f) { MiniPlayer(services, navigator) }
    @Test fun miniDark() = shoot("mini", true, 1f) { MiniPlayer(services, navigator) }
    @Test fun miniLarge() = shoot("mini", false, 2f) { MiniPlayer(services, navigator) }

    private fun sheets(): @Composable () -> Unit = {
        Column {
            SpeedSheet(1.25f) {}
        }
    }
    private fun sleep(): @Composable () -> Unit = { SleepSheet(12 * 60_000L, null, "episode", true) {} }
    private fun map(): @Composable () -> Unit = {
        MapSheet(services.maps.outlines.getValue(Samples.article.id), object : MapActions {
            override suspend fun build() {}
            override suspend fun prompt() = ""
            override suspend fun paste(response: String) {}
            override suspend fun repairPrompt(response: String, error: String) = ""
        })
    }
    private fun queue(): @Composable () -> Unit = {
        QueueSheet(listOf(Samples.article.id, Samples.paper.id),
            { id -> services.library.items.value.first { it.id == id }.title }, {}, {})
    }
    private fun chapters(): @Composable () -> Unit = {
        ChaptersSheet(services.maps.outlines.getValue(Samples.episode.id).chapters, ItemKind.Audio, 0, "c2") {}
    }

    @Test fun speedSheetLarge() = shoot("sheet-speed", false, 2f, sheets())
    @Test fun sleepSheetLight() = shoot("sheet-sleep", false, 1f, sleep())
    @Test fun sleepSheetDark() = shoot("sheet-sleep", true, 1f, sleep())
    @Test fun sleepSheetLarge() = shoot("sheet-sleep", false, 2f, sleep())
    @Test fun mapSheetLight() = shoot("sheet-map", false, 1f, map())
    @Test fun mapSheetDark() = shoot("sheet-map", true, 1f, map())
    @Test fun mapSheetLarge() = shoot("sheet-map", false, 2f, map())
    @Test fun queueSheetLight() = shoot("sheet-queue", false, 1f, queue())
    @Test fun queueSheetDark() = shoot("sheet-queue", true, 1f, queue())
    @Test fun queueSheetLarge() = shoot("sheet-queue", false, 2f, queue())
    @Test fun chaptersSheetLight() = shoot("sheet-chapters", false, 1f, chapters())
    @Test fun chaptersSheetDark() = shoot("sheet-chapters", true, 1f, chapters())
    @Test fun chaptersSheetLarge() = shoot("sheet-chapters", false, 2f, chapters())

    @Test fun picturesLoadOnlyWhenTheTimelineOpens() {
        reading()
        show(content = screen())
        assertEquals(emptyList<String>(), pictures)
        compose.onNodeWithText("Timeline").performClick()
        compose.waitForIdle()
        assertEquals(listOf("https://example.com/clock.jpg"), pictures)
    }

    /** A status line, a notice or a playing Margin arrives on its own; no control may move for it (#6478). */
    @Test fun controlsStayPutWhenThingsArrive() {
        show(content = screen())
        val controls = listOf("Back 15 seconds", "Forward 15 seconds", "Write a Margin", "Position")
        val before = controls.map(::bounds)
        services.player.state.value = services.player.state.value.copy(
            sleepTimerEndsAtMs = System.currentTimeMillis() + 600_000, notice = "Paused at the end of the chapter.",
            playingMarginId = "margin-1", error = "No connection.")
        compose.waitForIdle()
        compose.onNodeWithText("Stop").assertExists()
        assertEquals(before, controls.map(::bounds))
    }

    @Test fun transportDrivesThePlayer() {
        show(content = screen())
        compose.onNodeWithContentDescription("Back 15 seconds").performClick()
        assertEquals(867_000, services.player.state.value.positionMs)
        compose.onNodeWithContentDescription("Next chapter").performClick()
        assertEquals(1_500_000, services.player.state.value.positionMs)
        compose.onNodeWithContentDescription("Pause").performClick()
        assertEquals(false, services.player.state.value.playing)
        compose.mainClock.advanceTimeBy(1_000)
        compose.onNodeWithText("Record a Margin").performScrollTo().performClick()
        assertEquals(listOf("capture:false:null"), navigator.calls)
    }

    @Test fun skimReadsTheSummaryGoesOnAndCanComeBack() {
        services.maps.outlines[Samples.episode.id] = services.maps.outlines.getValue(Samples.episode.id).let { outline ->
            outline.copy(chapters = outline.chapters.map { it.copy(scene = true) })
        }
        services.maps.skimPlan = SkimPlan("Salt was taxed on the road.", "The salt roads", destinationMs = 1_500_000)
        val spoken = mutableListOf<String>()
        show {
            CompositionLocalProvider(LocalSpeaker provides object : SummarySpeaker {
                override suspend fun speak(text: String) = spoken.add(text)
                override fun stop() {}
                override fun close() {}
            }) { NowPlayingScreen(services, navigator) }
        }
        compose.onNodeWithText("Skim ahead").performScrollTo().performClick()
        compose.waitForIdle()
        assertEquals(listOf("Salt was taxed on the road."), spoken)
        assertEquals(1_500_000 to true, services.player.state.value.let { it.positionMs.toInt() to it.playing })
        compose.onNodeWithText("Go back").performClick()
        assertEquals(882_000, services.player.state.value.positionMs)
    }

    /** No speech engine: the listener stays where they were and goes on hearing the source. */
    @Test fun aSummaryThatCantBeReadSkipsNothing() {
        services.maps.outlines[Samples.episode.id] = services.maps.outlines.getValue(Samples.episode.id).let { outline ->
            outline.copy(chapters = outline.chapters.map { it.copy(scene = true) })
        }
        services.maps.skimPlan = SkimPlan("Salt was taxed on the road.", destinationMs = 1_500_000)
        show {
            CompositionLocalProvider(LocalSpeaker provides object : SummarySpeaker {
                override suspend fun speak(text: String) = false
                override fun stop() {}
                override fun close() {}
            }) { NowPlayingScreen(services, navigator) }
        }
        compose.onNodeWithText("Skim ahead").performScrollTo().performClick()
        compose.waitForIdle()
        assertEquals(882_000L to true, services.player.state.value.let { it.positionMs to it.playing })
    }

    private fun find(dark: Boolean, scale: Float) {
        reading()
        shoot("find", dark, scale, screen())
        compose.onNodeWithContentDescription("More").performClick()
        compose.onNodeWithText("Find in text").performClick()
        compose.onNode(hasSetTextAction()).performTextInput("pilot")
        compose.waitForIdle()
        val suffix = when { scale > 1f -> "large"; dark -> "dark"; else -> "light" }
        compose.onRoot().captureRoboImage("build/outputs/roborazzi/find-$suffix.png")
    }

    @Test fun findLight() = find(false, 1f)
    @Test fun findDark() = find(true, 1f)
    @Test fun findLarge() = find(false, 2f)

    @Test fun playFromAMatchGoesThere() {
        reading()
        show(content = screen())
        compose.onNodeWithContentDescription("More").performClick()
        compose.onNodeWithText("Find in text").performClick()
        compose.onNode(hasSetTextAction()).performTextInput("pilot")
        compose.onNodeWithText("1 of 1").assertExists()
        compose.onNodeWithText("Play from here").performClick()
        assertEquals(Samples.articleText.indexOf("pilot"), services.player.state.value.spokenStart)
    }

    @Test fun closingTheMiniPlayerEndsTheSession() {
        show { MiniPlayer(services, navigator) }
        compose.onNodeWithContentDescription("Close player").performClick()
        compose.waitForIdle()
        assertEquals(null, services.player.state.value.itemId)
    }
    private fun running(): @Composable () -> Unit = {
        SleepSheet(12 * 60_000L, null, "episode", true, SleepPreview(
            "Stops 5 min into Harbour lights",
            SleepStrip(listOf(SleepSegment(420.0, 1.0), SleepSegment(900.0, 0.35), SleepSegment(60.0, 0.0)), 1, 0.35),
        )) {}
    }

    @Test fun sleepQueueLight() = shoot("sheet-sleep-queue", false, 1f, running())
    @Test fun sleepQueueDark() = shoot("sheet-sleep-queue", true, 1f, running())
    @Test fun sleepQueueLarge() = shoot("sheet-sleep-queue", false, 2f, running())

    @Test fun aRunningTimerAsksWhereItStops() {
        reading()
        services.player.state.value = services.player.state.value.copy(
            queue = listOf(Samples.episode.id), speed = 2f, sleepTimerEndsAtMs = System.currentTimeMillis() + 600_000)
        services.maps.sleep = SleepPreview("Stops 4 min into Salt")
        show(content = screen())
        compose.onNodeWithContentDescription("Sleep timer, on").performClick()
        compose.waitForIdle()
        compose.onNodeWithText("Stops 4 min into Salt").assertExists()
        val query = services.maps.sleepQueries.last()
        assertEquals("minutes", query.mode)
        assertEquals(listOf(Samples.episode.id), query.queue)
        assertEquals(19.0, query.currentRemainingSeconds!!, 0.01)
    }

    @Test fun aFootnoteRowPlaysTheSentenceThatCitesIt() {
        reading()
        services.player.state.value = services.player.state.value.copy(playing = false, spokenStart = null, spokenEnd = null)
        show(content = screen(Pane.Timeline))
        // Chapters the listener isn't in are folded.
        compose.onNodeWithContentDescription("Show The sea was the first clock").performClick()
        compose.onNode(hasScrollToNodeAction()).performScrollToNode(hasText("Pilots kept their own tide tables."))
        compose.onNodeWithText("Pilots kept their own tide tables.").performClick()
        compose.waitForIdle()
        assertEquals(true, services.player.state.value.playing)
        assertEquals(23, services.player.state.value.spokenStart)
    }

    @Test fun theStripKeepsAShortItemVisible() {
        val widths = stripWidths(listOf(600.0, 1.0), 100f, 4f, 16f)
        assertEquals(listOf(80f, 16f), widths)
    }

    @Test @Config(qualifiers = "w891dp-h411dp-land-xhdpi") fun landscapeLight() { reading(); shoot("landscape", false, 1f, screen()) }
    @Test @Config(qualifiers = "w891dp-h411dp-land-xhdpi") fun landscapeTimelineDark() { reading(); shoot("landscape-timeline", true, 1f, screen(Pane.Timeline)) }
    @Test @Config(qualifiers = "w891dp-h411dp-land-xhdpi") fun landscapeLarge() { reading(); shoot("landscape", false, 2f, screen()) }
    @Test @Config(qualifiers = "w1280dp-h800dp-land-mdpi") fun tabletLight() { reading(); shoot("tablet", false, 1f, screen()) }
    @Test @Config(qualifiers = "w1280dp-h800dp-land-mdpi") fun tabletDark() = shoot("tablet", true, 1f, screen())
    @Test @Config(qualifiers = "w1280dp-h800dp-land-mdpi") fun tabletLarge() { reading(); shoot("tablet", false, 2f, screen()) }
    @Test @Config(qualifiers = "w800dp-h1280dp-mdpi") fun tabletUprightLight() { reading(); shoot("tablet-upright", false, 1f, screen(Pane.Timeline)) }

    @Test fun eachWindowGetsItsLayout() {
        assertEquals(ScreenShape.Upright, screenShape(411f, 891f))
        assertEquals(ScreenShape.Sideways, screenShape(891f, 411f))
        assertEquals(ScreenShape.Wide, screenShape(1280f, 800f))
        assertEquals(ScreenShape.Upright, screenShape(800f, 1280f))
        // Split screen: narrow and short stays upright rather than squeezing two columns.
        assertEquals(ScreenShape.Upright, screenShape(411f, 390f))
    }

    @Test @Config(qualifiers = "w891dp-h411dp-land-xhdpi") fun everyControlIsReachableOnAPhoneOnItsSide() {
        reading()
        show(content = screen())
        for (name in listOf("Position", "Pause", "Sleep timer")) compose.onNodeWithContentDescription(name).assertIsDisplayed()
        compose.onNodeWithText("Record a Margin").assertIsDisplayed()
    }

    @Test @Config(qualifiers = "w1280dp-h800dp-land-mdpi") fun aTabletShowsTheTextAndTheTimelineTogether() {
        reading()
        show(content = screen())
        compose.onNodeWithText("Timeline").assertIsDisplayed()
        compose.onNodeWithText("Lovely opening line.").assertIsDisplayed()
        compose.onNodeWithContentDescription("Pause").assertIsDisplayed()
    }

    private fun mixing() {
        reading()
        services.player.state.value = services.player.state.value.copy(mixOffered = true, mixing = true, voiceLevel = 0.6f)
    }

    private fun mixSheet(): @Composable () -> Unit = {
        MixSheet(PlayerState(mixOffered = true, mixing = true, voiceLevel = 0.6f), {}, {}) {}
    }

    @Test fun mixLight() { mixing(); shoot("mix", false, 1f, screen()) }
    @Test fun mixLarge() { mixing(); shoot("mix", false, 2f, screen()) }
    @Test fun mixSheetDark() = shoot("sheet-mix", true, 1f, mixSheet())
    @Test fun mixSheetLarge() = shoot("sheet-mix", false, 2f, mixSheet())

    @Test fun mixIsOfferedOnlyWhenTheListenerTurnedItOn() {
        reading()
        show(content = screen())
        compose.onNodeWithText("Mix with other audio").assertDoesNotExist()
    }

    @Test fun turningMixOnMovesNoControlBelowIt() {
        reading()
        services.player.state.value = services.player.state.value.copy(mixOffered = true)
        show(content = screen())
        val before = bounds("Pause")
        compose.onNodeWithText("Mix with other audio").performClick()
        compose.waitForIdle()
        assertEquals(true, services.player.state.value.mixing)
        compose.onNodeWithContentDescription("Spoken Margins level").assertExists()
        assertEquals(before, bounds("Pause"))
        compose.onNodeWithText("Lower other audio").performClick()
        assertEquals(true, services.player.state.value.loweringOtherAudio)
    }

    private fun withLibrary(read: suspend () -> ItemText?): Services = object : Services by services {
        override val library = object : LibraryRepository by services.library {
            override suspend fun text(itemId: String) = read()
        }
    }

    /** The Swift core places a picture at the start of the passage after it, so two blocks share a start. */
    @Test fun aPictureSharingItsPassagesStartDoesNotCrashTheText() {
        reading()
        val words = "The sea was the first clock."
        val both = ItemText(Samples.article.id, words, listOf(
            TextBlock(0, 0, TextBlock.Kind.Figure, imageURL = "https://example.com/a.jpg"),
            TextBlock(0, 0, TextBlock.Kind.Figure, imageURL = "https://example.com/b.jpg"),
            TextBlock(0, words.length),
        ))
        val with = withLibrary { both }
        show { NowPlayingScreen(with, navigator, Pane.Now) }
        compose.onNodeWithText(words).assertExists()
        assertEquals(emptyList<String>(), pictures)
    }

    @Test fun aTextTheCoreCannotReadLeavesTheScreenUp() {
        reading()
        val with = withLibrary { throw IllegalStateException("The core said no.") }
        show { NowPlayingScreen(with, navigator, Pane.Now) }
        compose.onNodeWithContentDescription("Pause").assertExists()
    }

    @Test fun aSkimTheCoreCannotPlanSaysSoAndKeepsPlaying() {
        reading()
        val with: Services = object : Services by services {
            override val maps = object : ListeningMaps by services.maps {
                override suspend fun outline(itemId: String) =
                    ItemOutline(chapters = listOf(MapChapter("s", "Scene", "What happens.", charStart = 0, scene = true)))
                override suspend fun skim(itemId: String, backward: Boolean, positionMs: Long?, charStart: Int?): SkimPlan? =
                    throw IllegalStateException("The core said no.")
            }
        }
        show { NowPlayingScreen(with, navigator, Pane.Now) }
        compose.onNodeWithText("Skim ahead").performScrollTo().performClick()
        compose.waitForIdle()
        compose.onNodeWithText("No summary to skim here.").assertExists()
        assertEquals(true, services.player.state.value.playing)
    }

    private var heard = 0
    private var stopped = 0

    private fun hearing(): Services = object : Services by services {
        override val player = object : PlayerController by services.player {
            override fun hearNote() { heard++ }
            override fun stopNote() { stopped++ }
        }
    }

    @Test fun hearNoteAndStopNoteMoveNoControl() {
        reading()
        val with = hearing()
        show { NowPlayingScreen(with, navigator, Pane.Now) }
        compose.onNodeWithText("Hear note", substring = true).assertDoesNotExist()
        val before = listOf("Position", "Pause", "Sleep timer").map(::bounds)
        services.player.state.value = services.player.state.value.copy(footnote = FootnoteOffer("3"))
        compose.waitForIdle()
        assertEquals(before, listOf("Position", "Pause", "Sleep timer").map(::bounds))
        compose.onNodeWithText("Hear note 3").performClick()
        services.player.state.value = services.player.state.value.copy(footnote = FootnoteOffer("3", reading = true))
        compose.waitForIdle()
        compose.onNodeWithText("Stop note 3").performClick()
        assertEquals(listOf(1, 1), listOf(heard, stopped))
        assertEquals(before, listOf("Position", "Pause", "Sleep timer").map(::bounds))
    }

    @Test fun hearNoteKeepsItsRoomAtTheLargestText() {
        reading()
        show(fontScale = 2f, content = screen())
        val before = bounds("Position")
        services.player.state.value = services.player.state.value.copy(footnote = FootnoteOffer("12"))
        compose.waitForIdle()
        assertEquals(before, bounds("Position"))
    }

    private fun offered() {
        reading()
        services.player.state.value = services.player.state.value.copy(footnote = FootnoteOffer("3"))
    }

    @Test fun hearNoteLight() { offered(); shoot("hear-note", false, 1f, screen()) }
    @Test fun hearNoteLarge() { offered(); shoot("hear-note", false, 2f, screen()) }

    @Test fun aLongStartSaysTheVoiceIsGettingReadyAndMovesNoButton() {
        val words = "Getting the voice ready. The first time can take a few seconds."
        reading()
        services.player.state.value = services.player.state.value.copy(buffering = true)
        compose.mainClock.autoAdvance = false
        show(content = screen())
        compose.mainClock.advanceTimeBy(500)
        compose.onNodeWithText(words).assertDoesNotExist()
        val before = bounds("Starting")
        compose.mainClock.advanceTimeBy(1_000)
        compose.onNodeWithText(words).assertIsDisplayed()
        assertEquals(before, bounds("Starting"))
        services.player.state.value = services.player.state.value.copy(buffering = false)
        compose.mainClock.advanceTimeBy(500)
        compose.onNodeWithText(words).assertDoesNotExist()
    }

    @Test fun openingTextGetsTheVoiceReadyAndOpeningAnEpisodeDoesNot() {
        show(content = screen())
        assertEquals(0, services.narration.warmUps)
        reading()
        compose.waitForIdle()
        assertEquals(1, services.narration.warmUps)
    }

    @Test fun aSecondTapFromTheScreenBeforeDoesNotStartARecording() {
        compose.mainClock.autoAdvance = false
        show(content = screen())
        compose.mainClock.advanceTimeBy(300)
        compose.onNodeWithText("Record a Margin").performClick()
        compose.onNodeWithContentDescription("Write a Margin").performClick()
        compose.mainClock.advanceTimeBy(100)
        assertEquals(emptyList<String>(), navigator.calls)
        compose.mainClock.advanceTimeBy(1_000)
        compose.onNodeWithText("Record a Margin").performClick()
        compose.mainClock.advanceTimeBy(100)
        assertEquals(listOf("capture:false:null"), navigator.calls)
    }

    @Test @Config(qualifiers = "w320dp-h640dp-xhdpi") @GraphicsMode(GraphicsMode.Mode.NATIVE)
    fun thePlayersTabNamesStayWholeAtTheLargestText() {
        reading()
        show(fontScale = 2f, content = screen())
        for (name in listOf("Now", "Timeline")) assertWhole(name)
        val layouts = mutableListOf<TextLayoutResult>()
        compose.onNode(hasText("Margins", substring = true) and hasAnyAncestor(isSelectable()), useUnmergedTree = true)
            .performSemanticsAction(SemanticsActions.GetTextLayoutResult) { it(layouts) }
        val margins = layouts.single()
        assertEquals("Margins is cut", margins.layoutInput.text.length, margins.getLineEnd(0, visibleEnd = true))
    }

    /** The button's circle used to cut the corners off its word, so count the word's ink against the same word drawn alone. */
    @Test @Config(qualifiers = "w411dp-h891dp-xhdpi") @GraphicsMode(GraphicsMode.Mode.NATIVE)
    fun theJumpButtonsWordsStayWholeAtTheLargestText() {
        reading()
        var alone by mutableStateOf<String?>(null)
        show(fontScale = 2f) {
            val word = alone
            if (word == null) NowPlayingScreen(services, navigator, Pane.Now)
            else Surface(color = MarginTheme.colors.panel, contentColor = MarginTheme.colors.text) {
                Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) { Text(word, style = MaterialTheme.typography.labelSmall) }
            }
        }
        val drawn = listOf("Back", "Next").associateWith { ink(it) }
        for ((word, inPlayer) in drawn) {
            alone = word
            compose.waitForIdle()
            val whole = ink(word)
            assertTrue("$word draws $inPlayer of $whole pixels", whole > 0 && inPlayer >= whole * 0.99)
        }
    }

    /** A two-figure count and its chevron are wider than an icon button's 40 dp circle, which squeezed the chevron. */
    @Test @GraphicsMode(GraphicsMode.Mode.NATIVE)
    fun aFoldedChaptersCountAndChevronHaveRoomAtTheLargestText() {
        runBlocking { repeat(12) { services.margins.addWritten(Samples.episode.id, MarginPlace(mediaTimeMs = 700_000L + it), "Note $it") } }
        show(fontScale = 2f, content = screen(Pane.Timeline))
        compose.onNodeWithContentDescription("Fold The salt roads").performScrollTo().performClick()
        compose.waitForIdle()
        val button = compose.onNodeWithContentDescription("Show The salt roads").fetchSemanticsNode()
        val hidden = button.config[SemanticsProperties.Text].single().text
        val count = compose.onNodeWithText(hidden, useUnmergedTree = true).fetchSemanticsNode()
        val chevron = with(compose.density) { 24.dp.toPx() }
        assertTrue("$hidden and its chevron need ${count.size.width + chevron} px of ${button.size.width}",
            hidden.length == 2 && button.size.width >= count.size.width + chevron - 1)
    }

    /** The pixels the word's letters cover, as far as anything lets them show. */
    private fun ink(word: String): Int {
        val map = compose.onNodeWithText(word, useUnmergedTree = true).captureToImage().toPixelMap()
        val back = map[0, 0]
        return (0 until map.width).sumOf { x ->
            (0 until map.height).count { y -> abs(map[x, y].luminance() - back.luminance()) > 0.25f }
        }
    }

    /** A name too long for its one line loses its end without saying so, so ask where the line stops. */
    private fun assertWhole(name: String) {
        val layouts = mutableListOf<TextLayoutResult>()
        compose.onNode(hasText(name) and hasAnyAncestor(isSelectable()), useUnmergedTree = true)
            .performSemanticsAction(SemanticsActions.GetTextLayoutResult) { it(layouts) }
        assertEquals("$name breaks", 1, layouts.single().lineCount)
        assertEquals("$name is cut", name.length, layouts.single().getLineEnd(0, visibleEnd = true))
    }
}
