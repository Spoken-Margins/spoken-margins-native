package com.spokenmargins.app

import android.content.Intent
import android.os.Bundle
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.lifecycle.lifecycleScope
import com.spokenmargins.design.SpokenMarginsTheme
import com.spokenmargins.importing.ShareActivity
import kotlinx.coroutines.launch

/** What another part of the app, such as the share sheet, asked the main screen to open. */
data class OpenRequest(val itemId: String? = null, val packet: String? = null)

class MainActivity : ComponentActivity() {
    private var request by mutableStateOf<OpenRequest?>(null)

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        // After a rotation the navigation state already holds the screen this intent opened, if it had opened by then.
        if (savedInstanceState?.getBoolean(WAITING) != false) request = intent.openRequest()
        val services = (application as SpokenMarginsApp).services
        setContent {
            SpokenMarginsTheme {
                val opened by produceState<Result<Unit>?>(null) { value = runCatching { services.open() } }
                // The paper colour stands in while the Library opens, instead of a white flash.
                Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
                    val result = opened ?: return@Surface
                    AppRoot(
                        services,
                        openFailure = result.exceptionOrNull()?.let { error -> error.message ?: error.toString() },
                        request = request,
                        onRequestOpened = { request = null },
                    )
                }
            }
        }
    }

    override fun onResume() {
        super.onResume()
        // Answers friends sent through links, fetched only while the app is in front.
        val services = (application as SpokenMarginsApp).services
        lifecycleScope.launch {
            val arrival = runCatching { services.open(); services.sharing.collectAnswers() }.getOrNull()
            arrival?.message?.let { Toast.makeText(this@MainActivity, it, Toast.LENGTH_LONG).show() }
        }
    }

    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        outState.putBoolean(WAITING, request != null)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        intent.openRequest()?.let { request = it }
    }

    private fun Intent.openRequest(): OpenRequest? {
        val item = getStringExtra(ShareActivity.EXTRA_OPEN_ITEM)
        val packet = getStringExtra(ShareActivity.EXTRA_OPEN_PACKET) ?: data?.toString()?.takeIf { action == Intent.ACTION_VIEW }
        return if (item == null && packet == null) null else OpenRequest(item, packet)
    }

    private companion object {
        const val WAITING = "requestWaiting"
    }
}
