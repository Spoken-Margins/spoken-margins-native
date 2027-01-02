import Foundation

/// Everything the item screen shows for one item, prepared off the store so rendering never reads it.
/// Lives in SessionKit so `ItemDetailLoader` can be host-tested (moved from the app target, #318).
public struct ItemDetailState: Equatable, Sendable {
    public var id = ""
    public var title = ""
    public var status = ""
    public var text = ""
    public var externalReference = ""
    /// The feed's publication date as a readable date, and the opening of its description (#1322). Nil when unknown.
    public var publishedDateText: String?
    /// The day the item was added, as a readable date (#3212). Nil when the item has no usable `createdAt`.
    public var addedDateText: String?
    /// The header's date lines, each with its label so VoiceOver reads which date it is (#3212):
    /// "Published <date>" when the feed gave one, then "Added <date>".
    public var dateLines: [String] {
        [publishedDateText.map { "Published \($0)" }, addedDateText.map { "Added \($0)" }].compactMap { $0 }
    }
    public var descriptionText: String?
    public var externalReferenceType = ""
    public var overview = ""
    public var navigation: [CanonicalNavigationNode] = []
    public var chapters: [Chapter] = []
    public var mediaChapters: [MediaTimelineChapter] = []
    public var listeningMapScenes: [MediaTimelineChapter] = []
    /// The same scenes with their end times and summaries, for the podcast Now view (#1629).
    public var listeningMapSummarySpans: [SceneSummarySpan] = []
    /// The item's own map has one scene per publisher chapter (#2060, `ChapterFollowingMap.follows`): its sentences show
    /// on the chapter rows, and no separate Listening Map list, pill or scene rows are drawn.
    public var listeningMapFollowsChapters = false
    /// Each publisher chapter's on-device sentence, by chapter id, matched by title and order (#2060).
    public var chapterSummaries: [String: String] = [:]
    /// What the saved chapter map says about missing sentences (#2060, `ChapterFollowingMap.savedStop`).
    public var chapterSummariesSavedStop: EpisodeMapProgress.StopReason?
    /// The item's media address is one a chapter run can fetch (#2060, `ChapterSummaryDownload.canDownload`).
    public var chapterSummariesMediaCanDownload = true
    /// The publisher's own chapters, in time order, without transcript-made sections (#2060).
    public var publisherMediaChapters: [MediaTimelineChapter] { ChapterFollowingMap.publisherChapters(mediaChapters) }
    /// What a chapter row shows under its title: the publisher's description, then the on-device sentence (#2060).
    public func chapterDetailLine(_ chapter: MediaTimelineChapter) -> String? {
        ChapterFollowingMap.detailLine(for: chapter, summaries: chapterSummaries)
    }
    public var mediaDurationMs: Int?
    /// The recorded audio's own length for the item's length pill and the Library's words (#4186): the media's
    /// `durationMs`, never the transcript timeline's (that stays in `mediaDurationMs` for the rail). Nil when unknown.
    public var lengthMs: Int?
    /// A text item's character count for its "about N min" estimate; nil for recorded audio (#4186).
    public var lengthTextCharacterCount: Int?
    /// The scenes came from the server's community map (#553), not this phone or the publisher.
    public var listeningMapIsCommunity: Bool { listeningMapScenes.first.map { CommunityMapConverter.isCommunitySceneId($0.id) } ?? false }
    public var listeningMapAvailabilityDescription: String {
        let scenes = "\(listeningMapScenes.count) scene\(listeningMapScenes.count == 1 ? "" : "s")"
        return listeningMapIsCommunity ? "It has a community map with \(scenes)." : "It has a private Listening Map with \(scenes)."
    }
    /// `originalSourceURL` is an episode's audio or feed link that must not leave the phone, whatever it looks like
    /// (`AutomaticSourceAccess.sendableLink`).
    public var originalLinkIsRestricted = false
    /// `originalSourceURL` as a brief or an answer to an AI may carry it.
    public var sendableSourceURL: URL? { originalLinkIsRestricted ? nil : originalSourceURL }
    /// The page this item was added from, when it has a public one (#1167).
    public var originalSourceURL: URL? {
        OriginalSourceLink.url(externalReference: externalReference, externalReferenceType: externalReferenceType)
    }

    /// The item's text when this is the detail of `itemId`, so a caller that holds the screen's detail doesn't read
    /// the whole item from the store for it (#2506). Nil for another item's detail: its text is not this item's.
    public func text(forItem itemId: String) -> String? {
        id == itemId ? text : nil
    }
    public var isNativeAudio = false
    /// What a podcast's stored transcript is, for its words on Now (#6800). `.none` for anything that isn't recorded audio.
    public var transcriptKind = PodcastTranscriptFollow.Kind.none
    /// A new session on this item starts on media, not on live speech (#5409): a media type, media with a file or stream
    /// (finished prepared narration among them), or the publisher's recording, which the engine adopts only at the
    /// start. Read with the detail, off the screen's render, so the shared-Margin offer knows which clock its review
    /// will count on without a store read (audit on #5422).
    public var startsOnMedia = false
    /// The listener's own spoken note (#4782): its Export offers the whole transcript, which other native audio doesn't.
    public var isSpokenNote = false
    public var timelineSource = TimelineSourceContent(text: "")
    public var documentStructure: PDFDocumentStructure?
    /// What the Now tab needs to place a PDF's table and figure cards (#4588): the document's floats and where its
    /// segments are, with no copy of the text. Set with `includingTimelineSource`; nil for anything that is not a PDF
    /// with located floats, and for a document whose text is not the item's, so Now draws no cards. Kept out of the
    /// memberwise init: only `includingTimelineSource` sets it.
    public internal(set) var pdfClipSource: PDFClipSource?
    public var sessions: [Session] = []
    /// When the listener last added the item again (`Item.addedAgainAt`, #4178), read with the item when the detail loads.
    public var addedAgainAt: Date?
    /// The item is marked as someone else's paper (`Item.feedbackPaper`, #5603), read with the item when the detail loads.
    public var feedbackPaper = false
    /// When this paper was last sent back (`Item.paperSentBackAt`, #5603).
    public var paperSentBackAt: Date?
    /// The sessions that still decide the primary button and where Play starts (#4183): all of them, except those
    /// finished before the item was added again. `sessions` stays the whole history, listed on the screen with its Margins.
    public var continuationSessions: [Session] {
        ItemFinishedRule.continuationSessions(addedAgainAt: addedAgainAt, sessions: sessions)
    }
    public var sessionRows: [SessionPresentation] = []
    public var interjections: [Interjection] = []
    /// Every session's active own Margins for the item (#4910), for the rule that leaves the listener's own copies out
    /// of a friend's Margins. `interjections` is the active session's only.
    public var itemOwnMargins: [Interjection] = []
    public var importedCommentaryLayers: [ImportedCommentaryLayer] = []
    public var importedCommentaryInterjections: [String: [ImportedCommentaryInterjection]] = [:]
    public var sharedMarginPlacement: SharedMarginPlacementPasses.Pass?
    /// Why a friend's shared map couldn't be placed on this copy, as stored on its packets (#481). Worked out when the
    /// detail is loaded, so the Item screen's `body` reads this instead of the store on every render (#2506).
    public var sharedMapRefusalReason: String?
    /// Where the on-device scene summaries stand, for a text item (#3461). Worked out from the saved proposals when the
    /// detail loads, so the Item screen doesn't read the store to decide whether to offer a run.
    public var textSceneSummaries: TextSceneSummaryProgress.State = .notApplicable
    public var turns: [ConversationTurn] = []
    /// What the listener calls this source: "Episode", "Article", "PDF" (#3599). Worked out when the detail loads, from
    /// the same stored facts the Library row reads, so the screen's title and sentences never say "item" and `body`
    /// never scans the Library for it.
    public var sourceNoun: SourceNoun = .text
    /// For a meeting transcript: "Meeting on Thu 12 Nov, 15:00 · 48 min · Priya Patel and Sam Lee" (#2997). Worked out when
    /// the detail loads, from the item's times record. Nil for every other item.
    public var meetingLine: String?
    /// The item's drafts and what the item screen says about them (#5523). Empty for an item with one draft that was
    /// never written over, which is nearly every item.
    public var drafts = DraftDetail()

    public init(
        id: String = "",
        title: String = "",
        status: String = "",
        text: String = "",
        externalReference: String = "",
        publishedDateText: String? = nil,
        addedDateText: String? = nil,
        descriptionText: String? = nil,
        externalReferenceType: String = "",
        overview: String = "",
        navigation: [CanonicalNavigationNode] = [],
        chapters: [Chapter] = [],
        mediaChapters: [MediaTimelineChapter] = [],
        listeningMapScenes: [MediaTimelineChapter] = [],
        listeningMapSummarySpans: [SceneSummarySpan] = [],
        mediaDurationMs: Int? = nil,
        isNativeAudio: Bool = false,
        isSpokenNote: Bool = false,
        lengthMs: Int? = nil,
        lengthTextCharacterCount: Int? = nil,
        timelineSource: TimelineSourceContent = TimelineSourceContent(text: ""),
        documentStructure: PDFDocumentStructure? = nil,
        sessions: [Session] = [],
        addedAgainAt: Date? = nil,
        sessionRows: [SessionPresentation] = [],
        interjections: [Interjection] = [],
        itemOwnMargins: [Interjection] = [],
        importedCommentaryLayers: [ImportedCommentaryLayer] = [],
        importedCommentaryInterjections: [String: [ImportedCommentaryInterjection]] = [:],
        sharedMarginPlacement: SharedMarginPlacementPasses.Pass? = nil,
        sharedMapRefusalReason: String? = nil,
        textSceneSummaries: TextSceneSummaryProgress.State = .notApplicable,
        turns: [ConversationTurn] = [],
        sourceNoun: SourceNoun = .text,
        meetingLine: String? = nil
    ) {
        self.id = id
        self.title = title
        self.status = status
        self.text = text
        self.externalReference = externalReference
        self.publishedDateText = publishedDateText
        self.addedDateText = addedDateText
        self.descriptionText = descriptionText
        self.externalReferenceType = externalReferenceType
        self.overview = overview
        self.navigation = navigation
        self.chapters = chapters
        self.mediaChapters = mediaChapters
        self.listeningMapScenes = listeningMapScenes
        self.listeningMapSummarySpans = listeningMapSummarySpans
        self.mediaDurationMs = mediaDurationMs
        self.isNativeAudio = isNativeAudio
        self.isSpokenNote = isSpokenNote
        self.lengthMs = lengthMs
        self.lengthTextCharacterCount = lengthTextCharacterCount
        self.timelineSource = timelineSource
        self.documentStructure = documentStructure
        self.sessions = sessions
        self.addedAgainAt = addedAgainAt
        self.sessionRows = sessionRows
        self.interjections = interjections
        self.itemOwnMargins = itemOwnMargins
        self.importedCommentaryLayers = importedCommentaryLayers
        self.importedCommentaryInterjections = importedCommentaryInterjections
        self.sharedMarginPlacement = sharedMarginPlacement
        self.sharedMapRefusalReason = sharedMapRefusalReason
        self.textSceneSummaries = textSceneSummaries
        self.turns = turns
        self.sourceNoun = sourceNoun
        self.meetingLine = meetingLine
    }
}

public struct SessionPresentation: Identifiable, Equatable, Sendable {
    public let session: Session
    public let interjectionCount: Int
    public let interjectionPreview: String?

    public init(session: Session, interjectionCount: Int, interjectionPreview: String?) {
        self.session = session
        self.interjectionCount = interjectionCount
        self.interjectionPreview = interjectionPreview
    }

    public var id: String { session.id }
}
