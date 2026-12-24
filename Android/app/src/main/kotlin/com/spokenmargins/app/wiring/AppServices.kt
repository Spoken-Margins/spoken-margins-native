package com.spokenmargins.app.wiring

import android.content.Context
import com.spokenmargins.bridge.SwiftCore
import com.spokenmargins.contracts.Services
import com.spokenmargins.contracts.fakes.FakeServices
import com.spokenmargins.data.importing.SwiftImporter
import com.spokenmargins.data.settings.DataStoreSettings

/**
 * The app's services. A line that still says `fakes` shows sample content: the thread that builds the real service
 * replaces its own line and nothing else.
 */
class AppServices(private val context: Context) : Services {
    private val fakes = FakeServices()

    override val library = fakes.library
    override val importer = SwiftImporter(context.applicationContext)
    override val following = fakes.following
    override val margins = fakes.margins
    override val player = fakes.player
    override val narration = fakes.narration
    override val recorder = fakes.recorder
    override val transcriber = fakes.transcriber
    override val sharing = fakes.sharing
    override val settings = DataStoreSettings.create(context)

    /** Opens the Library once per process. Screens and services wait for it. */
    suspend fun open() = SwiftCore.open(context.filesDir, context.cacheDir)
}
