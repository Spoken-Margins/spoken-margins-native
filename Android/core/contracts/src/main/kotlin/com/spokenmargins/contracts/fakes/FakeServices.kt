package com.spokenmargins.contracts.fakes

import com.spokenmargins.contracts.*
import kotlinx.coroutines.flow.*

/** In-memory services with sample content, so a screen can be built, previewed and tested before the real ones exist. */
class FakeServices : Services {
    override val library = FakeLibrary()
    override val importer = object : Importer {
        override suspend fun import(request: ImportRequest): ImportResult = ImportResult.Added(Samples.article.id)
    }
    override val following = FakeFollowing()
    override val margins = FakeMargins()
    override val player = FakePlayer()
    override val narration = FakeNarration()
    override val recorder = FakeRecorder()
    override val transcriber = object : Transcriber {
        override suspend fun available() = true
        override suspend fun transcribe(audioPath: String) = Transcript("This is the part I keep coming back to.")
    }
    override val sharing = FakeSharing()
    override val settings = FakeSettings()
    override val maps = FakeMaps()
}

object Samples {
    const val articleText = "Tides and timekeeping\n\nThe sea was the first clock. Harbours kept their hours by it.\n\nA pilot who read it well was never late."
    val episode = LibraryItem("item-episode", "The history of salt", "transcript_backed_media", sourceTitle = "Long Now Radio",
        createdAt = "2026-12-20T09:00:00Z", mediaURL = "https://example.com/salt.mp3", durationMs = 2_520_000, progress = 0.35f, marginCount = 3)
    val article = LibraryItem("item-article", "Tides and timekeeping", "text", author = "Mara Ellison", sourceTitle = "Harbour Notes",
        createdAt = "2026-12-22T09:00:00Z", textCharacterCount = articleText.length, marginCount = 1)
    val paper = LibraryItem("item-paper", "Attention in noisy rooms", "text", author = "J. Okafor and others",
        createdAt = "2026-12-18T09:00:00Z", textCharacterCount = 48_000, finished = true)
    val margins = listOf(
        Margin("margin-1", episode.id, episode.title, MarginPlace(mediaTimeMs = 754_000), "2026-12-23T18:00:00Z",
            audioPath = "/fake/margin-1.m4a", audioDurationMs = 14_000, text = "Salt as wages. That's where salary comes from, maybe."),
        Margin("margin-2", episode.id, episode.title, MarginPlace(mediaTimeMs = 1_310_000), "2026-12-23T19:00:00Z",
            audioPath = "/fake/margin-2.m4a", audioDurationMs = 9_000, text = "I don't buy this part.", senderName = "Sam", layerId = "layer-1", heard = false),
        Margin("margin-3", article.id, article.title, MarginPlace(charStart = 23, charEnd = 51, quote = "The sea was the first clock."),
            "2026-12-22T10:00:00Z", text = "Lovely opening line."),
    )
    val source = FollowedSource("source-1", "Long Now Radio", "https://example.com/feed.xml", newCount = 2,
        newestTitle = "The history of salt", newestAt = "2026-12-20T09:00:00Z")
}

class FakeLibrary : LibraryRepository {
    override val items = MutableStateFlow(listOf(Samples.article, Samples.episode, Samples.paper))
    override val collections = MutableStateFlow(listOf(ItemCollection("collection-1", "Sea things", listOf(Samples.article.id, Samples.episode.id))))
    override val trash = MutableStateFlow(emptyList<LibraryItem>())
    override fun item(id: String) = items.map { all -> all.find { it.id == id } }
    override suspend fun text(itemId: String) = ItemText(itemId, Samples.articleText,
        listOf(TextBlock(0, 21, TextBlock.Kind.Heading, 1), TextBlock(23, 84), TextBlock(86, Samples.articleText.length)))
        .takeIf { itemId == Samples.article.id }
    override suspend fun transcript(itemId: String) = listOf(TranscriptLine(0, 6_000, "Before there was money, there was salt."),
        TranscriptLine(6_000, 12_500, "Soldiers marched for it.")).takeIf { itemId == Samples.episode.id }.orEmpty()
    override suspend fun chapters(itemId: String) = listOf(
        Chapter("c1", "Before money", startMs = 0), Chapter("c2", "The salt roads", "How salt moved, and who taxed it.", startMs = 640_000),
        Chapter("c3", "Salt and empire", startMs = 1_500_000)).takeIf { itemId == Samples.episode.id }.orEmpty()
    override suspend fun search(query: String) = items.value.filter { it.title.contains(query, ignoreCase = true) }
    override suspend fun setFinished(itemId: String, finished: Boolean) =
        items.update { all -> all.map { if (it.id == itemId) it.copy(finished = finished) else it } }
    override suspend fun moveToTrash(itemIds: List<String>) {
        trash.update { it + items.value.filter { item -> item.id in itemIds } }
        items.update { all -> all.filterNot { it.id in itemIds } }
    }
    override suspend fun restore(itemIds: List<String>) {
        items.update { it + trash.value.filter { item -> item.id in itemIds } }
        trash.update { all -> all.filterNot { it.id in itemIds } }
    }
    override suspend fun deleteForever(itemIds: List<String>) = trash.update { all -> all.filterNot { it.id in itemIds } }
    override suspend fun saveCollection(id: String?, name: String, itemIds: List<String>): ItemCollection {
        val saved = ItemCollection(id ?: "collection-${collections.value.size + 1}", name, itemIds)
        collections.update { all -> all.filterNot { it.id == saved.id } + saved }
        return saved
    }
    override suspend fun deleteCollection(id: String) = collections.update { all -> all.filterNot { it.id == id } }
    override suspend fun download(itemId: String) = setDownloaded(itemId, true)
    override suspend fun removeDownload(itemId: String) = setDownloaded(itemId, false)
    private fun setDownloaded(itemId: String, value: Boolean) =
        items.update { all -> all.map { if (it.id == itemId) it.copy(downloaded = value) else it } }
}

class FakeFollowing : FollowingRepository {
    override val sources = MutableStateFlow(listOf(Samples.source))
    override val collections = MutableStateFlow(listOf(SourceCollection("collection-1", "Sea things", listOf(Samples.source.id))))
    private val items = listOf(
        FeedEpisode("episode-1", Samples.source.id, "The history of salt", audioURL = "https://example.com/salt.mp3", durationMs = 2_520_000,
            publishedAt = "2026-12-20T09:00:00Z", isNew = true, summary = "Where salary comes from, and where it doesn't."),
        FeedEpisode("episode-2", Samples.source.id, "Rope", audioURL = "https://example.com/rope.mp3", durationMs = 1_900_000,
            publishedAt = "2026-12-13T09:00:00Z", itemId = Samples.episode.id))
    /** What the screens asked for, for tests. */
    val calls = mutableListOf<String>()

    override fun episodes(sourceId: String) = flowOf(items)
    override fun show(sourceId: String) = sources.map { all ->
        all.find { it.id == sourceId }?.let { ShowDetail(it, "2026-11-02T09:00:00Z", upNextId = "episode-1", episodes = items) }
    }
    override suspend fun search(query: String) = listOf(SourceCandidate("Long Now Radio", "https://example.com/feed.xml", "Long Now"))
    override suspend fun searchPodcasts(query: String) = PodcastResults(
        shows = listOf(FoundShow("Long Now Radio", "https://example.com/feed.xml", "Long Now")),
        episodes = listOf(FoundEpisode("The history of salt", "Long Now Radio", "https://example.com/salt", publishedAt = "2026-12-20T09:00:00Z", durationMs = 2_520_000)))
    override suspend fun follow(feedURL: String) = Samples.source.copy(id = feedURL, feedURL = feedURL).also { new -> sources.update { it + new } }
    override suspend fun followLink(link: String): FollowResult {
        calls += "follow:$link"
        return FollowResult.Followed(follow(link).id, "Long Now Radio", false)
    }
    override suspend fun unfollow(sourceId: String): Undoable {
        val before = sources.value
        sources.update { all -> all.filterNot { it.id == sourceId } }
        return Undoable("Unfollowed Long Now Radio.") { sources.value = before }
    }
    override suspend fun setQuiet(sourceId: String, quiet: Boolean): Undoable {
        sources.update { all -> all.map { if (it.id == sourceId) it.copy(quiet = quiet) else it } }
        return Undoable(if (quiet) "Long Now Radio is Quiet." else "Long Now Radio plays as usual.") { setQuiet(sourceId, !quiet) }
    }
    override suspend fun setAutoAdd(sourceId: String, everything: Boolean) { calls += "autoAdd:$everything" }
    override suspend fun markSeen(sourceId: String) = sources.update { all -> all.map { if (it.id == sourceId) it.copy(newCount = 0) else it } }
    override suspend fun leave(sourceId: String) {}
    override suspend fun refresh(force: Boolean) { calls += "refresh:$force" }
    override suspend fun addToLibrary(episodeId: String) = Samples.episode.id.also { calls += "add:$episodeId" }
    override suspend fun addFoundEpisode(url: String) = Samples.episode.id
    override suspend fun dismiss(episodeId: String) = Undoable("Not this episode: Rope.") {}.also { calls += "dismiss:$episodeId" }
    override suspend fun catalog(refresh: Boolean) = StarterCatalog(
        subjects = listOf(CatalogSubject("history", "History"), CatalogSubject("science", "Science")),
        entries = listOf(
            CatalogEntry("a", "Long Now Radio", "Long Now", "https://example.com/feed.xml", summary = "Talks about deep time.", subjects = listOf("history"), followed = true),
            CatalogEntry("b", "The Tide Table", "Mara Ellison", "https://example.com/tide.xml", summary = "A weekly letter from the harbour.", subjects = listOf("science"))),
        packs = listOf(CatalogPack("p", "Slow mornings", "Unhurried shows for a long walk.", listOf("a", "b"))))
    override suspend fun createCollection(name: String, sourceId: String?): String? {
        collections.update { it + SourceCollection("collection-${it.size + 1}", name, listOfNotNull(sourceId)) }
        return null
    }
    override suspend fun renameCollection(id: String, name: String): String? {
        collections.update { all -> all.map { if (it.id == id) it.copy(name = name) else it } }
        return null
    }
    override suspend fun deleteCollection(id: String) = collections.update { all -> all.filterNot { it.id == id } }
    override suspend fun setInCollection(collectionId: String, sourceId: String, member: Boolean) = collections.update { all ->
        all.map { if (it.id != collectionId) it else it.copy(sourceIds = if (member) it.sourceIds + sourceId else it.sourceIds - sourceId) }
    }
    override suspend fun hearLessChoices(sourceId: String, episodeId: String?) = HearLessChoices(
        "Long Now Radio", offersEpisode = episodeId != null, words = listOf(HearLessWord("history", false), HearLessWord("salt", true)))
    override suspend fun toggleSkipWord(sourceId: String, word: String) = Undoable("Skipping Long Now Radio episodes about “$word”.") {}
    override suspend fun noMore(sourceId: String) = unfollow(sourceId)
    override suspend fun hearLessRules() = HearLessRuleList(
        quiet = listOf(QuietShow(Samples.source.id, "Long Now Radio")), hidden = listOf(HiddenShow("example.com/x", "Loud Takes")),
        passed = listOf(PassedEpisode("example.com/feed.xml", "guid-1", "Crypto and salt")),
        rules = listOf(SkipRule("r1", "crypto", "Long Now Radio", true)))
    override suspend fun showAgain(show: HiddenShow) {}
    override suspend fun bringBack(episode: PassedEpisode) {}
    override suspend fun setRuleOn(ruleId: String, on: Boolean) {}
    override suspend fun deleteRule(ruleId: String) {}
    override suspend fun previewOpml(path: String) = OpmlPreview(
        listOf(OpmlShow("The Tide Table", "https://example.com/tide.xml"), OpmlShow("Rope and Knot", "https://example.com/rope.xml")),
        alreadyFollowed = 1)
    override suspend fun importOpml(path: String, chosen: List<OpmlShow>, progress: (Int, Int) -> Unit) = OpmlImportResult(chosen.size)
    override suspend fun importOpml(path: String) = 0
    override suspend fun exportOpml() = OpmlExport("/fake/following.opml")
    override suspend fun paperList(sourceId: String) = PaperList(sourceId, "Acoustics reading", papers = listOf(
        Paper("p1", "Attention in noisy rooms", "J. Okafor and others", "Journal of Hearing, 2026", pageURL = "https://example.com/p1", hasAbstract = true),
        Paper("p2", "Echoes of the harbour", "M. Ellison", "2025", itemId = Samples.paper.id)))
    override suspend fun addPaper(sourceId: String, paperId: String) = PaperAdded(Samples.paper.id)
}

class FakeMargins : MarginsRepository {
    override val all = MutableStateFlow(Samples.margins)
    private var deleted: Margin? = null
    override fun forItem(itemId: String) = all.map { margins -> margins.filter { it.itemId == itemId } }
    override suspend fun addWritten(itemId: String, place: MarginPlace, text: String, replyToId: String?) =
        add(Margin("margin-${all.value.size + 1}", itemId, place = place, createdAt = "2026-12-24T12:00:00Z", text = text, replyToId = replyToId))
    override suspend fun addSpoken(itemId: String, place: MarginPlace, audioPath: String, replyToId: String?) =
        add(Margin("margin-${all.value.size + 1}", itemId, place = place, createdAt = "2026-12-24T12:00:00Z", audioPath = audioPath, replyToId = replyToId))
    private fun add(margin: Margin) = margin.also { new -> all.update { listOf(new) + it } }
    override suspend fun editText(id: String, text: String) = change(id) { it.copy(text = text) }
    override suspend fun setStarred(id: String, starred: Boolean) = change(id) { it.copy(starred = starred) }
    override suspend fun markHeard(id: String) = change(id) { it.copy(heard = true) }
    override suspend fun retryTranscription(id: String) = change(id) { it.copy(transcribing = true, transcriptFailed = false) }
    override suspend fun setReadAloud(id: String, on: Boolean) = change(id) { it.copy(readAloud = on) }
    override suspend fun delete(id: String) { deleted = all.value.find { it.id == id }; all.update { m -> m.filterNot { it.id == id } } }
    override suspend fun undoDelete(id: String) { deleted?.takeIf { it.id == id }?.let(::add) }
    private fun change(id: String, edit: (Margin) -> Margin) = all.update { m -> m.map { if (it.id == id) edit(it) else it } }
}

class FakePlayer : PlayerController {
    override val state = MutableStateFlow(PlayerState(Samples.episode.id, Samples.episode.title, "Long Now Radio", playing = true,
        positionMs = 882_000, durationMs = 2_520_000))
    override suspend fun play(itemId: String, at: MarginPlace?) =
        state.update { it.copy(itemId = itemId, playing = true, positionMs = at?.mediaTimeMs ?: it.positionMs) }
    override fun resume() = state.update { it.copy(playing = true) }
    override fun pause() = state.update { it.copy(playing = false) }
    override fun seekTo(positionMs: Long) = state.update { it.copy(positionMs = positionMs.coerceIn(0, it.durationMs)) }
    override fun seekToChar(charStart: Int) = state.update { it.copy(spokenStart = charStart) }
    override fun skip(deltaMs: Long) = seekTo(state.value.positionMs + deltaMs)
    override fun setMix(on: Boolean) = state.update { it.copy(mixing = on) }
    override fun setLowerOtherAudio(on: Boolean) = state.update { it.copy(loweringOtherAudio = on) }
    override fun setVoiceLevel(level: Float) = state.update { it.copy(voiceLevel = level) }
    override fun nextChapter() {}
    override fun previousChapter() {}
    override fun setSpeed(speed: Float) = state.update { it.copy(speed = speed) }
    override fun playMargin(marginId: String) = state.update { it.copy(playingMarginId = marginId) }
    override fun stopMargin() = state.update { it.copy(playingMarginId = null) }
    private var resumeAfterCapture = false
    override suspend fun beginCapture(): MarginPlace {
        resumeAfterCapture = state.value.playing
        pause()
        return MarginPlace(mediaTimeMs = state.value.positionMs)
    }
    override suspend fun endCapture() { if (resumeAfterCapture) resume() }
    override fun setQueue(itemIds: List<String>) = state.update { it.copy(queue = itemIds) }
    override fun setSleepTimer(minutes: Int?) = state.update {
        it.copy(sleepTimerEndsAtMs = minutes?.let { m -> System.currentTimeMillis() + m * 60_000L }, sleepsAtEndOfChapter = false, sleepsAtEndOfItem = false)
    }
    override fun sleepAtEndOfChapter() = state.update { it.copy(sleepTimerEndsAtMs = null, sleepsAtEndOfChapter = true, sleepsAtEndOfItem = false) }
    override fun sleepAtEndOfItem() = state.update { it.copy(sleepTimerEndsAtMs = null, sleepsAtEndOfChapter = false, sleepsAtEndOfItem = true) }
    override fun dismissNotice() = state.update { it.copy(notice = null) }
    override suspend fun cancelCapture() = endCapture()
    override fun close() { state.value = PlayerState() }
}

class FakeNarration : NarrationEngine {
    override val voices = MutableStateFlow(listOf(
        Voice("kitten", "Kitten", Voice.Engine.Kitten),
        Voice("james", "James", Voice.Engine.Supertonic, Voice.State.NotDownloaded, 260_000_000),
        Voice("lily", "Lily", Voice.Engine.Supertonic, Voice.State.Downloading, 260_000_000, 0.4f)))
    override val selected = MutableStateFlow<Voice?>(voices.value.first())
    var warmUps = 0
    override fun warmUp() { warmUps++ }
    override suspend fun select(voiceId: String) { selected.value = voices.value.find { it.id == voiceId } }
    override suspend fun download(voiceId: String) = set(voiceId, Voice.State.Ready)
    override suspend fun remove(voiceId: String) = set(voiceId, Voice.State.NotDownloaded)
    private fun set(id: String, state: Voice.State) = voices.update { all -> all.map { if (it.id == id) it.copy(state = state, progress = null) else it } }
    override fun narrate(text: String, charStart: Int, voiceId: String?, itemId: String?) =
        flowOf(NarrationChunk(charStart, text.length, 24_000, ShortArray(24_000)))
}

class FakeRecorder : MarginRecorder {
    override val state = MutableStateFlow(RecorderState())
    override suspend fun start() { state.value = RecorderState(recording = true, elapsedMs = 4_000, level = 0.5f) }
    override suspend fun stop(): RecordedAudio { state.value = RecorderState(); return RecordedAudio("/fake/new.m4a", 4_000) }
    override suspend fun discard() { state.value = RecorderState() }
}

class FakeSharing : SharingRepository {
    override val layers = MutableStateFlow(listOf(FriendLayer("layer-1", Samples.episode.id, "Sam", "2026-12-23T19:00:00Z", 1, 1,
        itemTitle = Samples.episode.title, canHide = true, reportURL = "https://spokenmargins.com/l/0123456789abcdef0123456789abcdef")))
    override val hiddenSenders = MutableStateFlow(listOf(HiddenSender("sender-1", "Jordan")))
    override suspend fun preview(path: String) = PacketPreview(path, "Sam", Samples.episode.title, "Long Now Radio", 2, 1,
        playableURL = Samples.episode.mediaURL, needs = "podcast",
        margins = listOf(PreviewMargin("I don't buy this part.", "/fake/margin-2.m4a", 9_000, 1_310_000),
            PreviewMargin("Ask Dana about the tax records.", mediaTimeMs = 1_500_000)))
    override suspend fun openLink(url: String) = "/fake/from-link.spokenmargins"
    override suspend fun accept(path: String, itemId: String?) = layers.value.first()
    override suspend fun acceptMap(path: String, itemId: String?) =
        AddedMap(itemId ?: Samples.article.id, "Added the Listening Map: 3 chapters. Playback has not started.")
    override suspend fun removeLayer(id: String) = layers.update { all -> all.filterNot { it.id == id } }
    override suspend fun layerMargins(layerId: String) = listOf(
        FriendMargin("margin-2", "I don't buy this part.", "/fake/margin-2.m4a", 9_000, 1_310_000, placement = "Placed roughly here"),
        FriendMargin("margin-4", "Ask Dana about the tax records.", mediaTimeMs = 1_500_000, placement = "Placed roughly here", heard = true))
    override suspend fun hideSender(layerId: String) = removeLayer(layerId)
    override suspend fun unhideSender(senderId: String) = hiddenSenders.update { all -> all.filterNot { it.senderId == senderId } }
    override suspend fun shareInfo(itemId: String) = ShareInfo(Samples.episode.title, listOf(
        ShareableMargin("margin-1", "Salt as wages. That's where salary comes from, maybe.", "/fake/margin-1.m4a", 754_000),
        ShareableMargin("margin-5", "Look this up later.", mediaTimeMs = 1_900_000, included = false)))
    var lastRequest: ShareRequest? = null
    override suspend fun export(itemId: String, marginIds: List<String>, senderName: String?) = "/fake/shared.spokenmargins"
    override suspend fun export(request: ShareRequest) = SharedFile("/fake/shared.spokenmargins", request.margins.size).also { lastRequest = request }
    override suspend fun backup(): String? = "/fake/backup.zip"
    override suspend fun restore(path: String) = "Added Margins to 2 items."
    override var canCreateLinks = false
    var agreedToLinks = false
    var sent = emptyList<SentLink>()
    override suspend fun linkConsent() = LinkConsent(agreedToLinks, "Share as a link?", "A link puts your Margins on our server.", "Share as Link", "Not Now")
    override suspend fun agreeToLinks() { agreedToLinks = true }
    override suspend fun createLink(request: ShareRequest) = MadeLink("https://example.com/l/1#key").also { lastRequest = request }
    override suspend fun sentLinks(itemId: String, ask: Boolean) = sent
    override suspend fun stopLink(id: String): String { sent = sent.filterNot { it.id == id }; return "The link is stopped." }
    override suspend fun collectAnswers() = LinkArrival()
}

class FakeSettings : SettingsRepository {
    override val settings = MutableStateFlow(AppSettings(firstRunDone = true))
    override suspend fun update(change: (AppSettings) -> AppSettings) = settings.update(change)
}

/** Records where a screen asked to go. */
class FakeNavigator : Navigator {
    val calls = mutableListOf<String>()
    override fun back() { calls += "back" }
    override fun openItem(itemId: String) { calls += "item:$itemId" }
    override fun openNowPlaying() { calls += "nowPlaying" }
    override fun openSource(sourceId: String) { calls += "source:$sourceId" }
    override fun openMargin(marginId: String) { calls += "margin:$marginId" }
    override fun openAdd() { calls += "add" }
    override fun openShare(itemId: String, marginIds: List<String>) { calls += "share:$itemId:${marginIds.joinToString(",")}" }
    override fun openPacket(path: String) { calls += "packet:$path" }
    override fun openCapture(written: Boolean, replyToId: String?) { calls += "capture:$written:$replyToId" }
    override fun openVoices() { calls += "voices" }
    override fun openExport() { calls += "export" }
}
