package com.spokenmargins.app.wiring

import android.content.Context
import com.spokenmargins.bridge.SwiftCore
import com.spokenmargins.contracts.MarginRecorder
import com.spokenmargins.contracts.MarginsRepository
import com.spokenmargins.contracts.Services
import com.spokenmargins.contracts.Transcriber
import com.spokenmargins.contracts.fakes.FakeServices
import com.spokenmargins.data.margins.SwiftMarginsRepository
import com.spokenmargins.recording.AndroidMarginRecorder
import com.spokenmargins.recording.OnDeviceTranscriber
import com.spokenmargins.recording.RecordingStore
import kotlinx.coroutines.flow.first

/**
 * The app's services. A line that still says `fakes` shows sample content: the thread that builds the real service
 * replaces its own line and nothing else.
 */
class AppServices(private val context: Context) : Services {
    private val fakes = FakeServices()
    private val recordings = RecordingStore(context.filesDir)

    override val library = fakes.library
    override val importer = fakes.importer
    override val following = fakes.following
    override val margins: MarginsRepository by lazy {
        SwiftMarginsRepository(transcriber, recordings, transcribeEnabled = { settings.settings.first().transcribeMargins })
    }
    override val player = fakes.player
    override val narration = fakes.narration
    override val recorder: MarginRecorder by lazy { AndroidMarginRecorder(context, recordings, { margins }, { player }) }
    override val transcriber: Transcriber = OnDeviceTranscriber(context)
    override val sharing = fakes.sharing
    override val settings = fakes.settings

    /** Opens the Library once per process. Screens and services wait for it. */
    suspend fun open() = SwiftCore.open(context.filesDir, context.cacheDir)
}
