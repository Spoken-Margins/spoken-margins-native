package com.spokenmargins.widgets

import android.content.Context
import android.provider.Settings
import com.spokenmargins.contracts.PlayerState

/**
 * What the widget and tiles show: a picture of the player, never a second player. It is kept so they can still name
 * the item after Android closes the app.
 */
internal data class Snapshot(val title: String = "", val subtitle: String = "", val playing: Boolean = false) {
    val loaded: Boolean get() = title.isNotEmpty()

    fun save(context: Context) {
        preferences(context).edit().putString("title", title).putString("subtitle", subtitle)
            .putBoolean("playing", playing).putInt("boot", boot(context)).apply()
    }

    companion object {
        fun of(state: PlayerState): Snapshot =
            if (state.itemId == null) Snapshot()
            // A Margin being played back is sound the listener can pause, although the source is held.
            else Snapshot(state.title.ifBlank { "Untitled" }, state.subtitle, state.playing || state.playingMarginId != null)

        fun load(context: Context): Snapshot {
            val saved = preferences(context)
            return Snapshot(
                saved.getString("title", "").orEmpty(), saved.getString("subtitle", "").orEmpty(),
                // Nothing plays across a restart of the phone.
                saved.getBoolean("playing", false) && saved.getInt("boot", -1) == boot(context),
            )
        }

        private fun preferences(context: Context) = context.getSharedPreferences("widgets", Context.MODE_PRIVATE)
        private fun boot(context: Context) = Settings.Global.getInt(context.contentResolver, Settings.Global.BOOT_COUNT, 0)
    }
}
