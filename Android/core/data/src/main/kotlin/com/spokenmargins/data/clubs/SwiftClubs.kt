package com.spokenmargins.data.clubs

import android.app.Activity
import android.app.Application
import android.content.Context
import android.media.MediaMetadataRetriever
import android.os.Bundle
import com.spokenmargins.bridge.SwiftCore
import com.spokenmargins.contracts.*
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonObject

/**
 * Book clubs over the Swift core. [appBuild] is compared with the server's minimum build for clubs. The sharing name is
 * Settings' own. [leftFront] runs when the app's last screen stops; [duration] reads a recording's length in
 * milliseconds. Tests replace both.
 */
class SwiftClubs(
    context: Context,
    private val appBuild: Int,
    private val displayName: Flow<String?>,
    private val saveDisplayName: suspend (String?) -> Unit,
    private val leftFront: () -> Unit = ::stopChecks,
    private val duration: suspend (String) -> Int? = ::recordingLength,
) : ClubsRepository {
    private val state = MutableStateFlow<ClubsOverview?>(null)
    override val overview: StateFlow<ClubsOverview?> = state

    init {
        (context.applicationContext as Application).registerActivityLifecycleCallbacks(object : Application.ActivityLifecycleCallbacks {
            private var started = 0
            override fun onActivityStarted(activity: Activity) { started++ }
            override fun onActivityStopped(activity: Activity) {
                // A turned phone stops the screen only to draw it again.
                if (--started <= 0 && !activity.isChangingConfigurations) leftFront()
            }
            override fun onActivityCreated(activity: Activity, savedInstanceState: Bundle?) {}
            override fun onActivityResumed(activity: Activity) {}
            override fun onActivityPaused(activity: Activity) {}
            override fun onActivitySaveInstanceState(activity: Activity, outState: Bundle) {}
            override fun onActivityDestroyed(activity: Activity) {}
        })
    }

    override var yourName: String
        get() = runBlocking { displayName.first() }.orEmpty()
        set(value) { runBlocking { keepName(value) } }

    private suspend fun keepName(value: String?) = saveDisplayName(value?.trim()?.ifEmpty { null })

    /**
     * A call that changes something finishes, and is announced, even if the screen that asked for it has gone: the core
     * can't be interrupted, so what it did is there either way.
     */
    private suspend fun <T> writing(block: suspend () -> T): T = withContext(NonCancellable) { block() }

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

    override suspend fun check(clubId: String?, pull: Boolean) = writing {
        val checked = SwiftCore.call<Check, Checked>("clubs.check", Check(appBuild, clubId, pull))
        if (checked.newMargins > 0) StoreChanges.changed()
        refresh()
    }

    override suspend fun progress(clubId: String) = SwiftCore.call<ClubId, Progress>("clubs.progress", ClubId(clubId)).words

    override suspend fun screen(clubId: String) = SwiftCore.call<Screen, ClubScreenState>("clubs.screen", Screen(appBuild, clubId))

    override suspend fun readLink(text: String) = SwiftCore.call<Text, ClubLink>("clubs.link", Text(text))

    override suspend fun start(name: String, yourName: String?): JoinedClub = writing {
        keepName(yourName)
        SwiftCore.call<Start, JoinedClub>("clubs.start", Start(appBuild, name, yourName)).also { refresh() }
    }

    override suspend fun join(link: String, yourName: String?): JoinedClub = writing {
        keepName(yourName)
        SwiftCore.call<Join, JoinedClub>("clubs.join", Join(appBuild, link)).also { refresh() }
    }

    override suspend fun agree() = writing {
        SwiftCore.call<JsonObject>("clubs.agree")
        refresh()
    }

    override suspend fun postSheet(clubId: String) = SwiftCore.call<ClubId, ClubPostSheetState>("clubs.postSheet", ClubId(clubId))

    override suspend fun post(clubId: String, yourName: String?, items: List<ClubPostItem>): ClubPostOutcome = writing {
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
        outcome
    }

    override suspend fun leave(clubId: String) = writing {
        SwiftCore.call<ClubId, JsonObject>("clubs.leave", ClubId(clubId))
        StoreChanges.changed()
        refresh()
    }

    override suspend fun setMuted(clubId: String, muted: Boolean) = writing<Unit> {
        SwiftCore.call<Mute, JsonObject>("clubs.mute", Mute(clubId, muted))
    }

    override suspend fun report(clubId: String, marginId: String?, category: String, reason: String?, reference: String?): ClubReportOutcome = writing {
        val outcome = SwiftCore.call<Report, ClubReportOutcome>("clubs.report", Report(clubId, marginId, category, reason, reference))
        if (outcome.banner != null) StoreChanges.changed()
        outcome
    }

    override suspend fun hideMargin(layerId: String, marginId: String) = writing {
        SwiftCore.call<Hide, JsonObject>("clubs.hideMargin", Hide(layerId, marginId))
        StoreChanges.changed()
    }

    override suspend fun hideSender(layerId: String) = writing {
        SwiftCore.call<Hide, JsonObject>("clubs.hideSender", Hide(layerId, null))
        StoreChanges.changed()
    }
}

private val background = CoroutineScope(SupervisorJob() + Dispatchers.IO)

private fun stopChecks() {
    background.launch { SwiftCore.call<JsonObject>("clubs.stopChecks") }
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
