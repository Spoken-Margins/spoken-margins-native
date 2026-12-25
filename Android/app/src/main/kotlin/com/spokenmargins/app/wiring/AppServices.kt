package com.spokenmargins.app.wiring

import android.app.Application
import android.content.Context
import com.spokenmargins.app.BuildConfig
import com.spokenmargins.bridge.SwiftCore
import com.spokenmargins.contracts.MarginRecorder
import com.spokenmargins.contracts.MarginsRepository
import com.spokenmargins.contracts.Services
import com.spokenmargins.contracts.Transcriber
import com.spokenmargins.core.voices.OnDeviceNarration
import com.spokenmargins.data.clubs.SwiftClubs
import com.spokenmargins.data.following.SwiftFollowingRepository
import com.spokenmargins.data.importing.SwiftImporter
import com.spokenmargins.data.library.SwiftListeningPlaces
import com.spokenmargins.data.library.libraryRepository
import com.spokenmargins.data.maps.SwiftListeningMaps
import com.spokenmargins.data.margins.SwiftMarginsRepository
import com.spokenmargins.data.notes.AndroidNotes
import com.spokenmargins.data.settings.DataStoreSettings
import com.spokenmargins.data.sharing.PlayLinkProof
import com.spokenmargins.data.sharing.SenderCheck
import com.spokenmargins.data.sharing.SwiftSharing
import com.spokenmargins.contracts.PlaceMarker
import com.spokenmargins.player.Playback
import com.spokenmargins.player.PlayerPreferences
import com.spokenmargins.recording.AndroidMarginRecorder
import com.spokenmargins.recording.OnDeviceTranscriber
import com.spokenmargins.recording.RecordingStore
import com.spokenmargins.widgets.Widgets
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.map

/** The app's real services, in the order they need each other. Tests and previews use `FakeServices`. */
class AppServices(private val context: Context) : Services {
    private val recordings = RecordingStore(context.filesDir)

    override val settings = DataStoreSettings.create(context)
    override val library by lazy {
        libraryRepository(context, settings.settings) { ids ->
            for (id in ids) narration.removePrepared(id)
        }
    }
    override val places = SwiftListeningPlaces()
    override val importer = SwiftImporter(context)
    override val following = SwiftFollowingRepository(context, importer)
    override val sharing = SwiftSharing(
        context, importer,
        senderCheck = BuildConfig.PLAY_CLOUD_PROJECT.takeIf { it != 0L }?.let { SenderCheck(context, PlayLinkProof(context, it)) },
    )
    override val maps = SwiftListeningMaps()
    override val narration = OnDeviceNarration(context)
    override val transcriber: Transcriber = OnDeviceTranscriber(context)
    override val margins: MarginsRepository by lazy {
        SwiftMarginsRepository(transcriber, recordings, transcribeEnabled = { settings.settings.first().transcribeMargins })
    }
    override val recorder: MarginRecorder by lazy {
        AndroidMarginRecorder(
            context, recordings, { margins }, { player }, endsByPhrase = { settings.settings.first().endMarginByPhrase })
    }

    /** Book clubs stay out of released builds, as on iPhone. */
    override val clubs = if (BuildConfig.DEBUG) SwiftClubs(
        context, BuildConfig.VERSION_CODE, displayName = settings.settings.map { it.displayName },
        saveDisplayName = { name -> settings.update { it.copy(displayName = name) } },
    ) else null
    override val notes = AndroidNotes(context).also { notes ->
        (context.applicationContext as? Application)?.let(notes::startWritingWhileInFront)
    }

    /** The real player, made the first time something asks, on the main thread. */
    val playback by lazy {
        Playback(
            context, library, margins, settings, narration,
            marker = PlaceMarker { itemId, place -> margins.mark(itemId, place) },
            preferences = settings.settings.map {
                PlayerPreferences(it.mixWithOtherAudio, it.skipUnit, it.headphoneDoublePressMarksPlace)
            },
            recorder = recorder,
            places = places,
        )
    }
    override val player get() = playback.engine

    /** Opens the Library once per process and brings back what was playing. Screens and services wait for it. */
    suspend fun open() {
        SwiftCore.open(context.filesDir, context.cacheDir)
        playback.engine.restore()
        Widgets.follow(context, player)
    }
}
