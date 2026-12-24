package com.spokenmargins.contracts

import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update

/**
 * The Library database is shared: following, importing and sharing all add items. Whoever writes to it calls [changed];
 * every repository re-reads when [version] moves.
 */
object StoreChanges {
    private val counter = MutableStateFlow(0L)
    val version: StateFlow<Long> = counter.asStateFlow()

    fun changed() = counter.update { it + 1 }
}
