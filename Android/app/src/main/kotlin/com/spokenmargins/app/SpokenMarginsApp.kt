package com.spokenmargins.app

import android.app.Application
import com.spokenmargins.app.wiring.AppServices

class SpokenMarginsApp : Application() {
    val services by lazy { AppServices(this) }
}
