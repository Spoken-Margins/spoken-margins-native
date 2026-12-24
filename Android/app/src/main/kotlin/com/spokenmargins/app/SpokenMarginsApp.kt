package com.spokenmargins.app

import android.app.Application
import com.spokenmargins.app.wiring.AppServices
import com.spokenmargins.player.PlayerHost

class SpokenMarginsApp : Application(), PlayerHost {
    val services by lazy { AppServices(this) }

    override val playback get() = services.playback
    override suspend fun openPlayback() = services.open()
}
