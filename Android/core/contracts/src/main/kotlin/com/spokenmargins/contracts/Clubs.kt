package com.spokenmargins.contracts

import kotlinx.coroutines.flow.StateFlow
import kotlinx.serialization.Serializable

/** Book clubs. The rules and most words come from the Swift core, so screens draw what these hold. */
interface ClubsRepository {
    /** The last overview read, or null before the first. */
    val overview: StateFlow<ClubsOverview?>

    /** Reads the server's switch and the clubs on this phone. */
    suspend fun refresh()

    /** Fetches what's new: every club, or one. [pull] is a listener's pull, which skips the two-minute wait. */
    suspend fun check(clubId: String? = null, pull: Boolean = false)

    /** "Getting the club's Margins · 4 of 9" while a check runs, else null. */
    suspend fun progress(clubId: String): String?
    suspend fun screen(clubId: String): ClubScreenState

    /** What a tapped or pasted text holds. */
    suspend fun readLink(text: String): ClubLink
    suspend fun start(name: String, yourName: String?): JoinedClub
    suspend fun join(link: String, yourName: String?): JoinedClub

    /** Agrees again to the club words after they change. */
    suspend fun agree()
    suspend fun postSheet(clubId: String): ClubPostSheetState
    suspend fun post(clubId: String, yourName: String?, items: List<ClubPostItem>): ClubPostOutcome
    suspend fun leave(clubId: String)
    suspend fun setMuted(clubId: String, muted: Boolean)

    /** Reports one friend's Margin, or the whole club when [marginId] is null. [reference] sends a reason the server asked for. */
    suspend fun report(clubId: String, marginId: String?, category: String, reason: String?, reference: String? = null): ClubReportOutcome
    suspend fun hideMargin(layerId: String, marginId: String)
    suspend fun hideSender(layerId: String)

    /** The sharing name, kept between clubs. */
    var yourName: String

    val words: ClubWords
}

/** The fixed sentences of the club sheets, from the core. */
@Serializable
data class ClubWords(
    val consentTitle: String, val consent: String, val serverKeepsLink: String, val keyLine: String, val removeLine: String,
    val hearAllLine: String, val postWarning: String, val followRowTitle: String, val followRowNote: String,
    val followPasteLabel: String, val followFieldPlaceholder: String,
    val startTitle: String, val clubNameLabel: String, val clubNamePlaceholder: String, val yourNameLabel: String,
    val startButton: String, val joinEyebrow: String, val joinTitle: String, val joinButton: String, val notNow: String,
    val agreeButton: String, val hideMarginMessage: String, val reportMarginTitle: String, val reportClubTitle: String,
    val reportMarginFootnote: String, val reportClubFootnote: String, val reportCategoryLabel: String,
    val reportReasonLabel: String, val reportSend: String, val reportCategories: List<ClubReportCategory>,
)

@Serializable
data class ClubReportCategory(val id: String, val title: String)

@Serializable
data class ClubFace(val name: String, val initial: String, val tone: String)

@Serializable
data class ClubRow(
    val clubId: String, val name: String, val subtitle: String, val newCount: Int = 0,
    val faces: List<ClubFace> = emptyList(), val spoken: String = "",
)

@Serializable
data class ClubsOverview(val offered: Boolean, val consented: Boolean, val clubs: List<ClubRow> = emptyList())

@Serializable
data class ClubEntry(
    val id: String, val key: String, val name: String, val isOwn: Boolean = false, val isNew: Boolean = false,
    val isSpoken: Boolean = false, val canHideSender: Boolean = false, val words: String? = null,
    val audioPath: String? = null, val spokenLength: String? = null, val momentLine: String = "",
    val mediaTimeMs: Long? = null, val charStart: Int? = null, val layerId: String? = null, val spoken: String = "",
)

@Serializable
data class ClubThread(val itemId: String, val title: String, val line: String = "", val entries: List<ClubEntry> = emptyList())

@Serializable
data class ClubBanner(val kind: String, val text: String, val action: String? = null)

@Serializable
data class ClubPinned(val kind: String = "none", val title: String = "", val enabled: Boolean = false)

@Serializable
data class ClubScreenState(
    val present: Boolean, val name: String = "", val eyebrow: String = "", val peopleLine: String = "",
    val ended: Boolean = false, val empty: Boolean = false, val muted: Boolean = false, val showsMenu: Boolean = false,
    val menuInvite: Boolean = false, val menuPost: Boolean = false, val faces: List<ClubFace> = emptyList(),
    val banner: ClubBanner? = null, val threads: List<ClubThread> = emptyList(), val pinned: ClubPinned = ClubPinned(),
    val link: String? = null, val inviteMessage: String = "", val emptyTitle: String = "", val emptyNote: String = "",
    val leaveTitle: String = "", val leaveMessage: String = "", val hideSenderMessage: String = "",
)

/** [kind] is "none", "damaged" or "invite". */
@Serializable
data class ClubLink(val kind: String, val clubId: String? = null, val link: String? = null, val joined: Boolean = false, val message: String? = null)

@Serializable
data class JoinedClub(val clubId: String, val name: String, val link: String, val inviteMessage: String)

@Serializable
data class ClubPostMargin(
    val id: String, val words: String? = null, val preview: String = "", val audioPath: String? = null,
    val timeLabel: String? = null, val ticked: Boolean = false,
)

@Serializable
data class ClubPostGroup(val itemId: String, val title: String, val inClub: Boolean, val margins: List<ClubPostMargin>)

@Serializable
data class ClubPostSheetState(
    val clubName: String, val faces: List<ClubFace> = emptyList(), val warning: String = "",
    val groups: List<ClubPostGroup> = emptyList(),
)

@Serializable
data class ClubPostItem(val itemId: String, val marginIds: List<String>)

/** [message] says what stopped the post; [confirmation] is set when everything went. */
@Serializable
data class ClubPostOutcome(val message: String? = null, val confirmation: String? = null, val postedItemIds: List<String> = emptyList())

/** A [banner] closes the sheet; a [reference] means the server wants a written reason. */
@Serializable
data class ClubReportOutcome(val banner: String? = null, val reference: String? = null, val footer: String? = null)

/** What the invite link's own screen needs from the app. The Application implements it. */
interface ClubsHost {
    val services: Services
    suspend fun open()
}
