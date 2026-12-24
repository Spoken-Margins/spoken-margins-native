package com.spokenmargins.player

import android.app.Application
import android.os.Looper
import androidx.media3.common.MediaItem
import androidx.media3.session.CommandButton
import androidx.media3.session.MediaBrowser
import androidx.media3.session.MediaConstants
import androidx.media3.session.MediaSession
import androidx.media3.session.SessionResult
import com.google.common.util.concurrent.ListenableFuture
import com.spokenmargins.contracts.MarginPlace
import com.spokenmargins.contracts.PlaceMarker
import com.spokenmargins.contracts.fakes.FakeServices
import com.spokenmargins.contracts.fakes.Samples
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

class HostApplication : Application(), PlayerHost {
    private val services = FakeServices()
    val marks = mutableListOf<Pair<String, MarginPlace>>()
    var canMark = true
    override val playback by lazy {
        Playback(this, services.library, services.margins, services.settings, services.narration,
            marker = PlaceMarker { id, place -> marks += id to place }.takeIf { canMark })
    }
    override suspend fun openPlayback() = Unit
}

/** The real service, player and session, as Android Auto meets them. */
@RunWith(RobolectricTestRunner::class)
@Config(application = HostApplication::class)
class PlaybackServiceTest {
    private val host get() = RuntimeEnvironment.getApplication() as HostApplication
    private fun service() = Robolectric.buildService(PlaybackService::class.java).create()

    private fun <T> await(future: ListenableFuture<T>): T {
        val until = System.currentTimeMillis() + 10_000
        while (!future.isDone && System.currentTimeMillis() < until) shadowOf(Looper.getMainLooper()).idle()
        return future.get()
    }

    @Test fun aCarCanBrowseWhatIsUnfinished() = runBlocking {
        val service = service()
        host.playback.store.queue = listOf(Samples.article.id, "deleted")
        suspend fun ids(parent: String) = service.get().children(parent).map { it.mediaId }
        assertEquals(listOf("continue", "queue", "library"), ids(PlaybackService.ROOT))
        assertEquals(listOf(Samples.article.id), ids(PlaybackService.QUEUE))
        assertEquals("the finished paper is left out", listOf(Samples.article.id, Samples.episode.id), ids(PlaybackService.LIBRARY))
        assertEquals(listOf(Samples.episode.id), ids(PlaybackService.CONTINUE))
        val row = service.get().children(PlaybackService.CONTINUE).single().mediaMetadata.extras!!
        assertEquals(0.35, row.getDouble(MediaConstants.EXTRAS_KEY_COMPLETION_PERCENTAGE), 0.001)
        service.destroy()
        Unit
    }

    @Test fun aSpokenRequestIsFoundByItsWords() = runBlocking {
        val service = service()
        fun said(words: String) = MediaItem.Builder()
            .setRequestMetadata(MediaItem.RequestMetadata.Builder().setSearchQuery(words).build()).build()
        assertEquals(Samples.episode.id, service.get().resolve(said("salt")).mediaId)
        assertEquals("nothing named carries on", Samples.episode.id, service.get().resolve(said("")).mediaId)
        assertTrue(runCatching { service.get().resolve(said("no such thing")) }.isFailure)
        service.destroy()
        Unit
    }

    // Media3 1.11.2's MediaLibraryServiceLegacyStub.onGetRoot blocks the main thread until this future completes,
    // so it must be complete on return: System UI, Bluetooth and cars all ask.
    @Test fun theRootIsAnsweredWithoutWaitingForTheMainThread() {
        val service = service()
        val session = service.get().session!!
        val caller = MediaSession.ControllerInfo.createTestOnlyControllerInfo(
            "com.android.systemui", 0, 0, 0, 0, false, android.os.Bundle.EMPTY, false)
        val root = service.get().car.onGetLibraryRoot(session, caller, null)
        assertTrue(root.isDone)
        assertEquals(PlaybackService.ROOT, root.get().value!!.mediaId)
        service.destroy()
    }

    @Test fun aStrangersAppMayNotListTheLibraryOrPressPlay() {
        val service = service()
        val session = service.get().session!!
        fun caller(trusted: Boolean) = MediaSession.ControllerInfo.createTestOnlyControllerInfo(
            "com.example.stranger", 0, 12_345, 0, 0, trusted, android.os.Bundle.EMPTY, false)
        assertFalse(service.get().car.onConnect(session, caller(trusted = false)).isAccepted)
        assertTrue(service.get().car.onConnect(session, caller(trusted = true)).isAccepted)
        service.destroy()
    }

    @Test fun aWrittenMarginIsNeverReadOverTheNetwork() {
        fun voice(name: String, network: Boolean, language: String = "en") = android.speech.tts.Voice(
            name, java.util.Locale(language), android.speech.tts.Voice.QUALITY_NORMAL,
            android.speech.tts.Voice.LATENCY_NORMAL, network, emptySet())
        val cloud = voice("cloud", network = true)
        val local = voice("local", network = false)
        assertEquals(local, offlineVoice(cloud, listOf(cloud, voice("fr", false, "fr"), local)))
        assertEquals(local, offlineVoice(local, listOf(cloud)))
        assertNull(offlineVoice(cloud, listOf(cloud, voice("fr", false, "fr"))))
    }

    @Test fun theCarsMarkButtonSavesTheSpot() {
        // Robolectric can't bind the app's own controller to the service; the car below talks to the session itself.
        val app = RuntimeEnvironment.getApplication()
        shadowOf(app).declareComponentUnbindable(android.content.ComponentName(app, PlaybackService::class.java))
        val service = service()
        val session = service.get().session!!
        val browser = await(MediaBrowser.Builder(RuntimeEnvironment.getApplication(), session.token).buildAsync())
        assertTrue(browser.availableSessionCommands.contains(PlaybackService.MARK))
        // The player reads the item on the main thread, so this must not block it.
        val playing = MainScope().launch { host.playback.engine.play(Samples.episode.id) }
        while (!playing.isCompleted) shadowOf(Looper.getMainLooper()).idle()
        shadowOf(Looper.getMainLooper()).idle()
        val result = await(browser.sendCustomCommand(PlaybackService.MARK, android.os.Bundle.EMPTY))
        assertEquals(SessionResult.RESULT_SUCCESS, result.resultCode)
        assertEquals(Samples.episode.id, host.marks.single().first)
        assertNotNull(host.marks.single().second.mediaTimeMs)
        browser.release()
        service.destroy()
    }

    @Test fun withNothingToSaveAMarkThereIsNoButton() {
        host.canMark = false
        val service = service()
        assertEquals(2, service.get().buttons(marked = false).size)
        service.destroy()
    }

    @Test @Config(application = Application::class) fun anAppWithNoPlayerYetOffersNoSession() {
        val service = service()
        assertNull(service.get().session)
        service.destroy()
    }

    @Test fun theMarkButtonChangesShapeOnceItHasSaved() {
        val service = service()
        assertEquals(CommandButton.ICON_BOOKMARK_UNFILLED, service.get().buttons(marked = false).last().icon)
        assertEquals(CommandButton.ICON_BOOKMARK_FILLED, service.get().buttons(marked = true).last().icon)
        service.destroy()
    }
}
