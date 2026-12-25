package com.spokenmargins.widgets

import com.spokenmargins.feature.widgets.R
import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.os.Build
import android.os.Bundle
import android.util.SizeF
import android.view.View
import android.widget.RemoteViews

/** The home screen widget: what is playing, play or pause, and record a Margin. */
class ListeningWidget : AppWidgetProvider() {
    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        val snapshot = Snapshot.load(context)
        for (id in ids) manager.updateAppWidget(id, views(context, snapshot, manager.getAppWidgetOptions(id)))
    }

    override fun onAppWidgetOptionsChanged(context: Context, manager: AppWidgetManager, id: Int, options: Bundle) {
        manager.updateAppWidget(id, views(context, Snapshot.load(context), options))
    }

    companion object {
        /** Narrower than this, the Margin button keeps its microphone and drops its word. */
        private const val WIDE_DP = 250

        internal fun updateAll(context: Context, snapshot: Snapshot) {
            val manager = AppWidgetManager.getInstance(context) ?: return
            for (id in manager.getAppWidgetIds(ComponentName(context, ListeningWidget::class.java)))
                manager.updateAppWidget(id, views(context, snapshot, manager.getAppWidgetOptions(id)))
        }

        private fun views(context: Context, snapshot: Snapshot, options: Bundle): RemoteViews =
            if (Build.VERSION.SDK_INT >= 31) RemoteViews(mapOf(
                SizeF(110f, 40f) to build(context, snapshot, wide = false),
                SizeF(WIDE_DP.toFloat(), 40f) to build(context, snapshot, wide = true),
            )) else build(context, snapshot, options.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH) >= WIDE_DP)

        internal fun build(context: Context, snapshot: Snapshot, wide: Boolean): RemoteViews {
            val views = RemoteViews(context.packageName, R.layout.widget_listening)
            views.setTextViewText(R.id.widget_title,
                if (snapshot.loaded) snapshot.title else context.getString(R.string.widget_nothing))
            val status = context.getString(if (snapshot.playing) R.string.widget_playing else R.string.widget_paused)
            views.setTextViewText(R.id.widget_subtitle, when {
                !snapshot.loaded -> context.getString(R.string.widget_open)
                snapshot.subtitle.isBlank() -> status
                else -> "$status · ${snapshot.subtitle}"
            })
            views.setOnClickPendingIntent(R.id.widget_root, WidgetActionActivity.pending(context, WidgetActionActivity.OPEN))

            val controls = if (snapshot.loaded) View.VISIBLE else View.GONE
            views.setViewVisibility(R.id.widget_play, controls)
            views.setViewVisibility(R.id.widget_margin, controls)
            // At very large text the word would leave no room for the title; the microphone and its spoken label stay.
            val word = wide && context.resources.configuration.fontScale < 1.5f
            views.setViewVisibility(R.id.widget_margin_label, if (word) View.VISIBLE else View.GONE)
            views.setImageViewResource(R.id.widget_play, if (snapshot.playing) R.drawable.widget_pause else R.drawable.widget_play)
            views.setContentDescription(R.id.widget_play,
                context.getString(if (snapshot.playing) R.string.widget_pause else R.string.widget_continue))
            views.setOnClickPendingIntent(R.id.widget_play, playOrPause(context, snapshot))
            views.setOnClickPendingIntent(R.id.widget_margin,
                WidgetActionActivity.pending(context, WidgetActionActivity.CAPTURE))
            return views
        }

        /** Pausing needs no screen. Starting audio does, or Android 17 drops it without a word. */
        internal fun playOrPause(context: Context, snapshot: Snapshot): PendingIntent =
            if (snapshot.playing) PauseReceiver.pending(context)
            else WidgetActionActivity.pending(context, WidgetActionActivity.PLAY)
    }
}
