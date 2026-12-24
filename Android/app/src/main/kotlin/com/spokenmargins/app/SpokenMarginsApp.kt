package com.spokenmargins.app

import android.app.Application
import com.spokenmargins.app.wiring.AppServices
import com.spokenmargins.contracts.ImportHost

class SpokenMarginsApp : Application(), ImportHost {
    val services by lazy { AppServices(this) }
    override val importer get() = services.importer
}
