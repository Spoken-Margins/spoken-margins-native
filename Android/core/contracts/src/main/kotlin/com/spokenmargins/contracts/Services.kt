package com.spokenmargins.contracts

/** Everything a screen can reach. `:app` builds the real one; tests and previews use [com.spokenmargins.contracts.fakes.FakeServices]. */
interface Services {
    val library: LibraryRepository
    val importer: Importer
    val following: FollowingRepository
    val margins: MarginsRepository
    val player: PlayerController
    val narration: NarrationEngine
    val recorder: MarginRecorder
    val transcriber: Transcriber
    val sharing: SharingRepository
    val settings: SettingsRepository

    /** Listening Maps, the source's pictures and links, and Skim. */
    /** Sample maps until the app wires the real ones. */
    val maps: ListeningMaps get() = SampleMaps
}

/** Where a screen can send the listener. `:app` implements it, so features never depend on each other. */
interface Navigator {
    fun back()
    fun openItem(itemId: String)
    fun openNowPlaying()
    fun openSource(sourceId: String)
    fun openMargin(marginId: String)
    fun openAdd()
    fun openShare(itemId: String, marginIds: List<String> = emptyList())
    fun openPacket(path: String)

    /** Speaks or writes a Margin at the current place, or as an answer to [replyToId]. */
    fun openCapture(written: Boolean = false, replyToId: String? = null)
    fun openVoices()
    fun openExport()
}

private val SampleMaps = com.spokenmargins.contracts.fakes.FakeMaps()
