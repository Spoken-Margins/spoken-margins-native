package com.spokenmargins.data.clubs

import android.content.Context
import android.media.MediaMetadataRetriever
import com.spokenmargins.bridge.SwiftCore
import com.spokenmargins.contracts.*
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonObject

/**
 * Book clubs over the Swift core. [appBuild] is compared with the server's minimum build for clubs.
 * [duration] reads a recording's length in milliseconds; tests replace it.
 */
class SwiftClubs(
    context: Context,
    private val appBuild: Int,
    private val duration: suspend (String) -> Int? = ::recordingLength,
) : ClubsRepository {
    private val preferences = context.getSharedPreferences("clubs", Context.MODE_PRIVATE)
    private val state = MutableStateFlow<ClubsOverview?>(null)
    override val overview: StateFlow<ClubsOverview?> = state

    override var yourName: String
        get() = preferences.getString("yourName", "").orEmpty()
        set(value) { preferences.edit().putString("yourName", value.trim()).apply() }

    override val words: ClubWords by lazy { runBlocking { SwiftCore.call<ClubWords>("clubs.words") } }

    @Serializable private data class Device(val appBuild: Int)
    @Serializable private data class ClubId(val clubId: String)
    @Serializable private data class Text(val text: String)
    @Serializable private data class Start(val appBuild: Int, val name: String, val yourName: String?)
    @Serializable private data class Join(val appBuild: Int, val link: String)
    @Serializable private data class Check(val appBuild: Int, val clubId: String?, val pull: Boolean)
    @Serializable private data class Checked(val checked: Boolean, val newMargins: Int)
    @Serializable private data class Screen(val appBuild: Int, val clubId: String)
    @Serializable private data class Progress(val words: String? = null)
    @Serializable private data class Mute(val clubId: String, val muted: Boolean)
    @Serializable private data class Post(
        val appBuild: Int, val clubId: String, val yourName: String?, val items: List<ClubPostItem>, val durations: Map<String, Int>,
    )
    @Serializable private data class Report(val clubId: String, val marginId: String?, val category: String, val reason: String?, val reference: String?)
    @Serializable private data class Hide(val layerId: String, val marginId: String?)

    override suspend fun refresh() {
        state.value = SwiftCore.call<Device, ClubsOverview>("clubs.overview", Device(appBuild))
    }

    override suspend fun check(clubId: String?, pull: Boolean) {
        val checked = SwiftCore.call<Check, Checked>("clubs.check", Check(appBuild, clubId, pull))
        if (checked.newMargins > 0) StoreChanges.changed()
        refresh()
    }

    override suspend fun progress(clubId: String) = SwiftCore.call<ClubId, Progress>("clubs.progress", ClubId(clubId)).words

    override suspend fun screen(clubId: String) = SwiftCore.call<Screen, ClubScreenState>("clubs.screen", Screen(appBuild, clubId))

    override suspend fun readLink(text: String) = SwiftCore.call<Text, ClubLink>("clubs.link", Text(text))

    override suspend fun start(name: String, yourName: String?): JoinedClub {
        this.yourName = yourName.orEmpty()
        return SwiftCore.call<Start, JoinedClub>("clubs.start", Start(appBuild, name, yourName)).also { refresh() }
    }

    override suspend fun join(link: String, yourName: String?): JoinedClub {
        this.yourName = yourName.orEmpty()
        return SwiftCore.call<Join, JoinedClub>("clubs.join", Join(appBuild, link)).also { refresh() }
    }

    override suspend fun agree() {
        SwiftCore.call<JsonObject>("clubs.agree")
        refresh()
    }

    override suspend fun postSheet(clubId: String) = SwiftCore.call<ClubId, ClubPostSheetState>("clubs.postSheet", ClubId(clubId))

    override suspend fun post(clubId: String, yourName: String?, items: List<ClubPostItem>): ClubPostOutcome {
        val wanted = items.flatMap { it.marginIds }.toSet()
        val durations = buildMap {
            for (margin in postSheet(clubId).groups.flatMap { it.margins }) {
                val path = margin.audioPath ?: continue
                if (margin.id in wanted) duration(path)?.let { put(margin.id, it) }
            }
        }
        val outcome = SwiftCore.call<Post, ClubPostOutcome>("clubs.post", Post(appBuild, clubId, yourName, items, durations))
        if (outcome.postedItemIds.isNotEmpty()) StoreChanges.changed()
        refresh()
        return outcome
    }

    override suspend fun leave(clubId: String) {
        SwiftCore.call<ClubId, JsonObject>("clubs.leave", ClubId(clubId))
        StoreChanges.changed()
        refresh()
    }

    override suspend fun setMuted(clubId: String, muted: Boolean) {
        SwiftCore.call<Mute, JsonObject>("clubs.mute", Mute(clubId, muted))
    }

    override suspend fun report(clubId: String, marginId: String?, category: String, reason: String?, reference: String?): ClubReportOutcome {
        val outcome = SwiftCore.call<Report, ClubReportOutcome>("clubs.report", Report(clubId, marginId, category, reason, reference))
        if (outcome.banner != null) StoreChanges.changed()
        return outcome
    }

    override suspend fun hideMargin(layerId: String, marginId: String) {
        SwiftCore.call<Hide, JsonObject>("clubs.hideMargin", Hide(layerId, marginId))
        StoreChanges.changed()
    }

    override suspend fun hideSender(layerId: String) {
        SwiftCore.call<Hide, JsonObject>("clubs.hideSender", Hide(layerId, null))
        StoreChanges.changed()
    }
}

private suspend fun recordingLength(path: String): Int? = withContext(Dispatchers.IO) {
    val reader = MediaMetadataRetriever()
    try {
        reader.setDataSource(path)
        reader.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toIntOrNull()
    } catch (_: RuntimeException) {
        null
    } finally {
        reader.release()
    }
}
