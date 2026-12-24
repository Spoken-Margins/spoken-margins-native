package com.spokenmargins.player

import android.app.Application
import com.spokenmargins.contracts.fakes.FakeServices
import com.spokenmargins.contracts.fakes.Samples
import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

class HostApplication : Application(), PlayerHost {
    private val services = FakeServices()
    override val playback by lazy { Playback(this, services.library, services.margins, services.settings, services.narration) }
    override suspend fun openPlayback() = Unit
}

/** The real service, player and session, as Android Auto meets them. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [36], application = HostApplication::class)
class PlaybackServiceTest {
    @Test fun aCarCanBrowseWhatIsUnfinished() = runBlocking {
        val service = Robolectric.buildService(PlaybackService::class.java).create()
        val host = RuntimeEnvironment.getApplication() as HostApplication
        host.playback.store.queue = listOf(Samples.article.id, "deleted")
        suspend fun ids(parent: String) = service.get().children(parent).map { it.mediaId }
        assertEquals(listOf("continue", "queue", "library"), ids(PlaybackService.ROOT))
        assertEquals(listOf(Samples.article.id), ids(PlaybackService.QUEUE))
        assertEquals("the finished paper is left out", listOf(Samples.article.id, Samples.episode.id), ids(PlaybackService.LIBRARY))
        assertEquals(listOf(Samples.episode.id), ids(PlaybackService.CONTINUE))
        service.destroy()
        Unit
    }
}
