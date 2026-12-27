package com.spokenmargins.app

import android.app.Application
import com.spokenmargins.app.wiring.AppServices
import com.spokenmargins.contracts.ClubsHost
import com.spokenmargins.contracts.ImportHost
import com.spokenmargins.player.PlayerHost
import com.spokenmargins.widgets.WidgetHost
import com.spokenmargins.widgets.Widgets

class SpokenMarginsApp : Application(), ImportHost, PlayerHost, WidgetHost, ClubsHost {
    override val services by lazy { AppServices(this) }

    override fun onCreate() {
        super.onCreate()
        Widgets.startedAfresh(this)
    }

    override val importer get() = services.importer
    override val playback get() = services.playback
    override suspend fun openPlayback() = services.open()
    override val widgetServices get() = services
    override suspend fun openForWidget() = services.open()
    override suspend fun open() = services.open()
}
