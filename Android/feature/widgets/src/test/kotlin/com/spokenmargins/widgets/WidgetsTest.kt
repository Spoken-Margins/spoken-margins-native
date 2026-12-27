package com.spokenmargins.widgets

import com.spokenmargins.feature.widgets.R
import android.app.Application
import android.appwidget.AppWidgetManager
import android.content.ComponentName
import android.content.Intent
import android.view.View
import android.widget.TextView
import androidx.test.core.app.ApplicationProvider
import com.spokenmargins.contracts.PlayerState
import com.spokenmargins.contracts.fakes.FakePlayer
import com.spokenmargins.contracts.fakes.FakeServices
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

class HostApp : Application(), WidgetHost {
    override val widgetServices = FakeServices()
    var opened = 0
    var openFails = false
    var gate: kotlinx.coroutines.Deferred<Unit>? = null
    override suspend fun openForWidget() {
        check(!openFails) { "no Library" }
        gate?.await()
        opened++
    }
}

@RunWith(RobolectricTestRunner::class)
@Config(application = HostApp::class)
class WidgetsTest {
    private val app: HostApp = ApplicationProvider.getApplicationContext()
    private val player get() = app.widgetServices.player as FakePlayer

    /** A launcher for openApp() to find, standing in for the app's own screen. */
    @Before fun launcher() {
        val packages = shadowOf(app.packageManager)
        val main = ComponentName(app.packageName, "com.spokenmargins.app.MainActivity")
        packages.addActivityIfNotPresent(main)
        packages.addIntentFilterForActivity(main, android.content.IntentFilter(Intent.ACTION_MAIN).apply {
            addCategory(Intent.CATEGORY_LAUNCHER)
        })
        WidgetRequests.takeCapture()
    }

    @After fun stop() = Widgets.stop()

    private fun idle() = shadowOf(android.os.Looper.getMainLooper()).idle()

    private fun widget(): View {
        val manager = shadowOf(AppWidgetManager.getInstance(app))
        val id = manager.createWidget(ListeningWidget::class.java, R.layout.widget_listening)
        return manager.getViewFor(id)
    }

    private fun tap(action: String) {
        Robolectric.buildActivity(WidgetActionActivity::class.java, WidgetActionActivity.intent(app, action)).create()
        idle()
    }

    private fun started() = shadowOf(app).nextStartedActivity?.component?.className

    @Test fun snapshotShowsWhatCanBePaused() {
        assertEquals(Snapshot(), Snapshot.of(PlayerState()))
        assertEquals(Snapshot(), Snapshot.of(PlayerState(title = "left over", playing = true)))
        assertEquals("Untitled", Snapshot.of(PlayerState(itemId = "a", title = " ")).title)
        assertFalse(Snapshot.of(PlayerState(itemId = "a", title = "A")).playing)
        assertTrue(Snapshot.of(PlayerState(itemId = "a", title = "A", playing = true)).playing)
        assertTrue(Snapshot.of(PlayerState(itemId = "a", title = "A", playing = true, playingMarginId = "m")).playing)
        // A paused Margin must offer Play, or neither surface could ever resume it.
        assertFalse(Snapshot.of(PlayerState(itemId = "a", title = "A", playingMarginId = "m")).playing)
    }

    @Test fun aRestartOfThePhoneForgetsThatItWasPlaying() {
        Snapshot("A", "B", playing = true).save(app)
        assertTrue(Snapshot.load(app).playing)
        android.provider.Settings.Global.putInt(app.contentResolver, android.provider.Settings.Global.BOOT_COUNT, 7)
        assertEquals(Snapshot("A", "B", playing = false), Snapshot.load(app))
    }

    @Test fun theWidgetFollowsThePlayer() {
        val view = widget()
        fun title() = view.findViewById<TextView>(R.id.widget_title).text.toString()
        fun subtitle() = view.findViewById<TextView>(R.id.widget_subtitle).text.toString()
        player.state.value = PlayerState()
        Widgets.follow(app, player, CoroutineScope(Dispatchers.Main.immediate))
        idle()
        assertEquals("Nothing playing yet", title())
        assertEquals(View.GONE, view.findViewById<View>(R.id.widget_play).visibility)

        player.state.value = PlayerState(itemId = "a", title = "Salt", subtitle = "A podcast", playing = true)
        idle()
        assertEquals("Salt", title())
        assertEquals("Playing · A podcast", subtitle())
        assertEquals("Pause listening", view.findViewById<View>(R.id.widget_play).contentDescription)

        player.state.value = player.state.value.copy(playing = false)
        idle()
        assertEquals("Paused · A podcast", subtitle())
        assertEquals("Continue listening", view.findViewById<View>(R.id.widget_play).contentDescription)
    }

    @Test fun aTileOnScreenFollowsThePlayer() {
        Snapshot("Salt", playing = true).save(app)
        val tile = Robolectric.buildService(ContinueTileService::class.java).create().get()
        tile.onStartListening()
        assertEquals("Pause listening", tile.qsTile.label)
        Widgets.publish(app, Snapshot("Salt", playing = false))
        idle()
        assertEquals("Continue listening", tile.qsTile.label)
    }

    @Test fun leavingBeforeTheAppIsReadyRecordsNothing() {
        player.state.value = PlayerState(itemId = "a", title = "Salt")
        val gate = kotlinx.coroutines.CompletableDeferred<Unit>()
        app.gate = gate
        val screen = Robolectric.buildActivity(WidgetActionActivity::class.java,
            WidgetActionActivity.intent(app, WidgetActionActivity.CAPTURE)).create().start().resume()
        idle()
        screen.pause().stop()
        gate.complete(Unit)
        idle()
        assertFalse(WidgetRequests.takeCapture())
    }

    @Test fun pausingNeedsNoScreenAndPlayingDoes() {
        assertTrue(shadowOf(ListeningWidget.playOrPause(app, Snapshot("A", playing = true))).isBroadcastIntent)
        val play = shadowOf(ListeningWidget.playOrPause(app, Snapshot("A", playing = false)))
        assertTrue(play.isActivityIntent)
        assertEquals(WidgetActionActivity.PLAY, play.savedIntent.action)
    }

    @Test fun playResumesTheRestoredItemWithoutOpeningTheApp() {
        player.state.value = PlayerState(itemId = "a", title = "Salt")
        tap(WidgetActionActivity.PLAY)
        assertEquals(1, app.opened)
        assertTrue(player.state.value.playing)
        assertNull(started())
    }

    @Test fun playWithNothingLoadedOpensTheApp() {
        player.state.value = PlayerState()
        tap(WidgetActionActivity.PLAY)
        assertFalse(player.state.value.playing)
        assertEquals("com.spokenmargins.app.MainActivity", started())
    }

    @Test fun recordingIsAskedForOnce() {
        player.state.value = PlayerState(itemId = "a", title = "Salt")
        tap(WidgetActionActivity.CAPTURE)
        assertEquals("com.spokenmargins.app.MainActivity", started())
        assertTrue(WidgetRequests.takeCapture())
        assertFalse(WidgetRequests.takeCapture())
    }

    @Test fun nothingIsRecordedWithNoItemOrNoLibrary() {
        player.state.value = PlayerState()
        tap(WidgetActionActivity.CAPTURE)
        assertFalse(WidgetRequests.takeCapture())
        app.openFails = true
        player.state.value = PlayerState(itemId = "a", title = "Salt")
        tap(WidgetActionActivity.CAPTURE)
        assertFalse(WidgetRequests.takeCapture())
        assertEquals("com.spokenmargins.app.MainActivity", started())
    }

    @Test fun thePauseButtonPausesAndRedraws() {
        player.state.value = PlayerState(itemId = "a", title = "Salt", playing = true)
        Snapshot.of(player.state.value).save(app)
        PauseReceiver().onReceive(app, Intent())
        idle()
        assertFalse(player.state.value.playing)
        assertFalse(Snapshot.load(app).playing)
    }

    @Test fun aWidgetLeftPlayingByAnEndedProcessOffersPlay() {
        Snapshot("Salt", playing = true).save(app)
        Widgets.startedAfresh(app)
        assertEquals(Snapshot("Salt", playing = false), Snapshot.load(app))
        assertEquals("Continue listening", widget().findViewById<View>(R.id.widget_play).contentDescription)
    }

    @Test fun playDuringARecordingShowsItAtOnce() {
        player.state.value = PlayerState(itemId = "a", title = "Salt")
        kotlinx.coroutines.runBlocking { app.widgetServices.recorder.start() }
        tap(WidgetActionActivity.PLAY)
        assertFalse(player.state.value.playing)
        assertEquals("com.spokenmargins.app.MainActivity", started())
    }

    @Test fun noOtherAppCanStartARecording() {
        val packages = app.packageManager
        fun name(cls: Class<*>) = ComponentName(app, cls)
        assertFalse(packages.getActivityInfo(name(WidgetActionActivity::class.java), 0).exported)
        assertFalse(packages.getReceiverInfo(name(PauseReceiver::class.java), 0).exported)
        for (tile in listOf(ContinueTileService::class.java, MarginTileService::class.java))
            assertEquals("android.permission.BIND_QUICK_SETTINGS_TILE", packages.getServiceInfo(name(tile), 0).permission)
    }
}
