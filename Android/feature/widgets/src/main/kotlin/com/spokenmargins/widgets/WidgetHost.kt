package com.spokenmargins.widgets

import com.spokenmargins.contracts.Services
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

/** The application implements this, so a widget or a tile can reach the app when no screen is open. */
interface WidgetHost {
    val widgetServices: Services

    /** Opens the Library and brings back what was playing. Safe to call again. */
    suspend fun openForWidget()
}

/**
 * A widget's or tile's "record a Margin", waiting for the app's screen to take it. It lives only in this process and
 * only [WidgetActionActivity], which is not exported, sets it, so no other app can start a recording.
 */
object WidgetRequests {
    private val pending = MutableStateFlow(false)
    val capture: StateFlow<Boolean> = pending.asStateFlow()

    internal fun requestCapture() { pending.value = true }

    /** True once for each request, so a redrawn screen does not record again. */
    fun takeCapture(): Boolean = pending.compareAndSet(expect = true, update = false)
}
