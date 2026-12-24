package com.spokenmargins.widgets

import com.spokenmargins.feature.widgets.R
import android.annotation.SuppressLint
import android.content.SharedPreferences
import android.os.Build
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService

/** A tile that shows the player and, on a tap, unlocks the phone before doing anything that opens a screen. */
abstract class ListeningTileService : TileService() {
    internal abstract fun render(tile: Tile, snapshot: Snapshot)

    // Held in a field: SharedPreferences keeps only a weak reference to its listeners.
    private val changed = SharedPreferences.OnSharedPreferenceChangeListener { _, _ -> redraw() }

    override fun onStartListening() {
        Snapshot.preferences(this).registerOnSharedPreferenceChangeListener(changed)
        redraw()
    }

    override fun onStopListening() {
        Snapshot.preferences(this).unregisterOnSharedPreferenceChangeListener(changed)
    }

    private fun redraw() {
        val tile = qsTile ?: return
        render(tile, Snapshot.load(this))
        tile.updateTile()
    }

    protected fun subtitle(tile: Tile, text: String?) {
        // A title is the listener's own business, so a locked phone shows none.
        if (Build.VERSION.SDK_INT >= 29) tile.subtitle = if (isLocked) null else text
    }

    protected fun open(action: String) {
        if (isLocked) unlockAndRun { start(action) } else start(action)
    }

    @SuppressLint("StartActivityAndCollapseDeprecated")
    private fun start(action: String) {
        if (Build.VERSION.SDK_INT >= 34) startActivityAndCollapse(WidgetActionActivity.pending(this, action))
        else @Suppress("DEPRECATION") startActivityAndCollapse(WidgetActionActivity.intent(this, action))
    }
}

class ContinueTileService : ListeningTileService() {
    override fun render(tile: Tile, snapshot: Snapshot) {
        tile.state = if (snapshot.playing) Tile.STATE_ACTIVE else Tile.STATE_INACTIVE
        tile.label = getString(if (snapshot.playing) R.string.widget_pause else R.string.widget_continue)
        subtitle(tile, snapshot.title.ifEmpty { null })
    }

    override fun onClick() {
        if (Snapshot.load(this).playing) PauseReceiver.pending(this).send()
        else open(WidgetActionActivity.PLAY)
    }
}

class MarginTileService : ListeningTileService() {
    override fun render(tile: Tile, snapshot: Snapshot) {
        tile.state = Tile.STATE_INACTIVE
        tile.label = getString(R.string.widget_record)
        subtitle(tile, snapshot.title.ifEmpty { null })
    }

    override fun onClick() = open(WidgetActionActivity.CAPTURE)
}
