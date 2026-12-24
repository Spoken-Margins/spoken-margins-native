package com.spokenmargins.player

import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.media.AudioManager
import android.os.Looper
import androidx.core.content.ContextCompat
import androidx.media3.session.MediaController
import androidx.media3.session.SessionToken
import com.spokenmargins.contracts.*
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import java.io.File

/** The real player and what it needs from Android. Make one, on the main thread, and keep it for the process's life. */
class Playback(
    context: Context,
    val library: LibraryRepository,
    margins: MarginsRepository,
    settings: SettingsRepository,
    narration: NarrationEngine,
    rules: PlaybackRules = CoreRules,
    /** Saves a mark from the car or the lock screen. Without one, that button isn't shown. */
    val marker: PlaceMarker? = null,
) {
    private val app = context.applicationContext
    private val scope = MainScope()
    val downloads = Downloads(app, scope, settings)
    val store: PlaceStore = FilePlaceStore(File(app.filesDir, "player.json"))
    private val focus = SystemAudioFocus(app)

    val engine = PlaybackEngine(
        scope, library, margins, settings, ExoTransport(app, scope, narration), SystemMarginVoice(app, rules), focus, store,
        rules, downloads::path,
    )
    val sessionPlayer = SessionPlayer(Looper.getMainLooper(), engine, scope, library.items)
    private var connected = false

    init {
        focus.engine = engine
        ContextCompat.registerReceiver(app, object : BroadcastReceiver() {
            override fun onReceive(context: Context, intent: Intent) = engine.onBecomingNoisy()
        }, IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY), ContextCompat.RECEIVER_NOT_EXPORTED)
        scope.launch {
            // Connecting starts the service, which must happen while the app is on screen (Android 17's audio rules).
            engine.state.first { it.itemId != null }
            connect()
        }
    }

    private fun connect() {
        if (connected) return
        connected = true
        MediaController.Builder(app, SessionToken(app, ComponentName(app, PlaybackService::class.java))).buildAsync()
    }
}

/** The application implements this, so the system can start playback with no screen open. */
interface PlayerHost {
    val playback: Playback

    /** Opens the Library, for a caller that arrived before any screen did. */
    suspend fun openPlayback()
}
