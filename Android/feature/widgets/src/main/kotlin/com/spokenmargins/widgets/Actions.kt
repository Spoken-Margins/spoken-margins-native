package com.spokenmargins.widgets

import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Bundle
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.lifecycle.lifecycleScope
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull

/**
 * Where every widget and tile tap that needs the screen lands. It shows nothing of its own. Being on screen is what
 * lets it start audio: see https://developer.android.com/about/versions/17/changes/bg-audio.
 */
class WidgetActionActivity : ComponentActivity() {
    private var work: Job? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val action = intent.action
        work = lifecycleScope.launch {
            run(action)
            finish()
        }
    }

    /** Left before the app was ready: drop the request, so nothing records or plays later by surprise. */
    override fun onStop() {
        super.onStop()
        if (isChangingConfigurations) return
        work?.cancel()
        finish()
    }

    private suspend fun run(action: String?) {
        val host = application as? WidgetHost ?: return openApp()
        // Opened in the process's scope: a rotation must not leave the player half loaded.
        val opened = MainScope().async { runCatching { host.openForWidget() } }.await()
        if (opened.isFailure) return openApp() // the app's own screen says why the Library would not open
        val player = host.widgetServices.player
        if (player.state.value.itemId == null) return openApp()
        when (action) {
            PLAY -> {
                // Nothing can play under a Margin being recorded: show it, rather than sit unseen over the screen.
                if (host.widgetServices.recorder.state.value.recording) return openApp()
                player.resume()
                val answer = withTimeoutOrNull(START_LIMIT_MS) { player.state.first { it.playing || it.error != null } }
                if (answer?.playing != true) {
                    answer?.error?.let { Toast.makeText(this, it, Toast.LENGTH_LONG).show() }
                    return openApp()
                }
                delay(SERVICE_START_MS) // stay on screen while the playback service takes over
            }
            CAPTURE -> {
                WidgetRequests.requestCapture()
                openApp()
            }
            else -> openApp()
        }
    }

    private fun openApp() {
        packageManager.getLaunchIntentForPackage(packageName)?.let(::startActivity)
    }

    companion object {
        const val PLAY = "com.spokenmargins.widgets.PLAY"
        const val CAPTURE = "com.spokenmargins.widgets.CAPTURE"
        const val OPEN = "com.spokenmargins.widgets.OPEN"
        private const val START_LIMIT_MS = 5_000L
        private const val SERVICE_START_MS = 1_000L

        internal fun intent(context: Context, action: String): Intent =
            Intent(context, WidgetActionActivity::class.java).setAction(action).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)

        internal fun pending(context: Context, action: String): PendingIntent =
            PendingIntent.getActivity(context, 0, intent(context, action),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
    }
}

/** Pause from the widget or the tile, with no screen. */
class PauseReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val app = context.applicationContext
        val host = app as? WidgetHost ?: return
        val result = goAsync()
        MainScope().launch {
            try {
                host.openForWidget()
                val player = host.widgetServices.player
                player.pause()
                // A widget left saying "Playing" after Android closed the app is put right here.
                Widgets.publish(app, Snapshot.of(player.state.value))
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (unopened: Exception) {
                Widgets.publish(app, Snapshot.load(app).copy(playing = false))
            } finally {
                result?.finish()
            }
        }
    }

    companion object {
        internal fun pending(context: Context): PendingIntent = PendingIntent.getBroadcast(
            context, 0, Intent(context, PauseReceiver::class.java),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
    }
}
