package com.spokenmargins.widgets

import android.content.ComponentName
import android.content.Context
import android.service.quicksettings.TileService
import com.spokenmargins.contracts.PlayerController
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.launch

/** Keeps the widget and tiles in step with the player for as long as the process lives. */
object Widgets {
    private var following: Job? = null

    /** Call once the player has restored what was playing; later calls do nothing. Main thread. */
    fun follow(context: Context, player: PlayerController, scope: CoroutineScope = MainScope()) {
        if (following?.isActive == true) return
        val app = context.applicationContext
        following = scope.launch {
            // The position is left out on purpose: redrawing the home screen every second costs battery.
            player.state.map(Snapshot::of).distinctUntilChanged().collect { publish(app, it) }
        }
    }

    internal fun publish(context: Context, snapshot: Snapshot) {
        snapshot.save(context)
        ListeningWidget.updateAll(context, snapshot)
        for (tile in listOf(ContinueTileService::class.java, MarginTileService::class.java))
            TileService.requestListeningState(context, ComponentName(context, tile))
    }

    internal fun stop() {
        following?.cancel()
        following = null
    }
}
