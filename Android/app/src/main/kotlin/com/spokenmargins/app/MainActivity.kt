package com.spokenmargins.app

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.runtime.getValue
import androidx.compose.runtime.produceState
import com.spokenmargins.design.SpokenMarginsTheme

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        val services = (application as SpokenMarginsApp).services
        setContent {
            SpokenMarginsTheme {
                val opened by produceState<Result<Unit>?>(null) { value = runCatching { services.open() } }
                opened?.let { AppRoot(services, openFailure = it.exceptionOrNull()?.let { error -> error.message ?: error.toString() }) }
            }
        }
    }
}
