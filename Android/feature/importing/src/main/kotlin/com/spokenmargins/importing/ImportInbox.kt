package com.spokenmargins.importing

import android.content.Context
import androidx.core.content.edit
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import org.json.JSONArray
import org.json.JSONObject

/** A shared or pasted link that didn't import, kept so the listener can try it again, as iPhone's Import Inbox does. */
data class FailedLink(val url: String, val reason: String)

/** The newest failures first. Kept in the app's own preferences; nothing else reads it. */
class ImportInbox(context: Context) {
    private val preferences = context.applicationContext.getSharedPreferences("import-inbox", Context.MODE_PRIVATE)
    private val mutable = MutableStateFlow(read())
    val links = mutable.asStateFlow()

    fun failed(url: String, reason: String) = write(listOf(FailedLink(url, reason)) + read().filterNot { it.url == url })

    fun remove(url: String) = write(read().filterNot { it.url == url })

    /** Re-reads what the share sheet may have added. */
    fun refresh() {
        mutable.value = read()
    }

    private fun read(): List<FailedLink> = runCatching {
        val stored = JSONArray(preferences.getString("links", "[]"))
        (0 until stored.length()).map { stored.getJSONObject(it) }.map { FailedLink(it.getString("url"), it.getString("reason")) }
    }.getOrDefault(emptyList())

    private fun write(links: List<FailedLink>) {
        val kept = links.take(50)
        preferences.edit {
            putString("links", JSONArray(kept.map { JSONObject().put("url", it.url).put("reason", it.reason) }).toString())
        }
        mutable.value = kept
    }
}
