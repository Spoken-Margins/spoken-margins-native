import Foundation

public enum NativeTextStartupAudioState: String, Hashable, Sendable {
    case notRequired = "not_required"
    case waiting // queued behind the one Library item being prepared now (#281)
    case preparing
    case ready
    case paused
    case failed
}

public struct LibraryItemRow: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let status: String
    public let canDelete: Bool
    public var hasContinuationSession: Bool
    public var continuationProgressPercent: Int?
    public let isCompleted: Bool
    public let mediaType: String
    public let hasNativeAudio: Bool
    public let sourceTitle: String?
    public let sourceURL: String?
    public let author: String?
    public let sourceReference: String?
    public let sourceReferenceType: String?
    public var offlineState: LibraryOfflineStateFilter
    public var startupAudioState: NativeTextStartupAudioState
    public var startupAudioCompletedChunkCount: Int
    public var startupAudioTargetChunkCount: Int
    public let addedAt: Date?
    /// When the publisher released it, for the Published sort (#1867); nil when the feed gave no usable date.
    public var publishedAt: Date?
    public let lastListenedAt: Date?
    public let storageRecencyRank: Int
    /// When the listener last added the item again (`Item.addedAgainAt`, #4178); nil for an item never added again.
    /// `PlayRule` filters an item's sessions with it, so Play from the row starts where the row says it does (#4183).
    public var addedAgainAt: Date?
    /// A PDF read through the structured-document reader (#359).
    public var usesNewReader = false
    /// Marked complete by hand, not finished by listening, so Mark Unfinished can clear it (#273).
    public var canMarkUnfinished = false
    /// `Item.openingOnly` (#7148): true is only the free opening, false checked whole, nil not checked.
    public var openingMark: Bool?
    /// The text length that tells an opening from its whole article; kept for rows with a recording too (#7148).
    public var openingLength: Int?
    /// The row says "Opening only" in place of the kind. An item that plays a recording may be whole (#7148).
    public var openingOnly: Bool { openingMark == true && !hasNativeAudio }
    public var textCharacterCount: Int?  // a text item's length for its time estimate (#305); nil for recorded audio
    /// Margins other people shared on this item, and how many of them the listener hasn't heard (#1792).
    public var sharedMargins = SharedMarginTally.none
    /// When a friend's Margins that count last arrived on this item (#4101); Recently Added reads it. Nil when none.
    public var friendMarginsArrivedAt: Date?
    /// How many Margins the listener has made on this item (#2394), so a row can be cleared without opening it to look.
    public var marginCount = 0
    /// The audio's own length in milliseconds (`item.media.durationMs`), for "41 min" and "24 min left" on a Library
    /// row (#4062). Nil when the item has no recorded length (a text item, or a feed that gave none).
    public var mediaDurationMs: Int?
    /// Where the continuation session left off, in media milliseconds (`position.mediaTimeMs`); nil when there is no
    /// such session or it holds no media time. A text row never reads it. `continuePlaceMs` can't say this: it is nil
    /// for any in-progress row (#4062).
    public var continuationMediaTimeMs: Int?
    /// The collections this item is in (#3769), set only where the Collections view lists it on its own while it is in
    /// some collection (a search or a filter), so its detail line can end "· in Daily Brief". Empty otherwise.
    public var collectionNames: [String] = []
    /// "Draft 2" (#5523): the item's number among its document's drafts, or nil when the document has one draft.
    public var draftNumber: Int?
    /// A later draft of the same document is in the Library, so the lists show that one instead (a search still finds
    /// this one).
    public var isOlderDraft = false
    /// For an older draft, the document's newest draft still in the Library: a collection that holds this one lists that
    /// one in its place. Nil for every other row.
    public var newestDraftId: String?
    /// The item has the title of another document and mostly new words, and the listener hasn't said yet whether it is a
    /// draft of it: "New draft?".
    public var draftAsked = false

    public init(
        id: String,
        title: String,
        status: String,
        canDelete: Bool,
        hasContinuationSession: Bool = false,
        continuationProgressPercent: Int? = nil,
        isCompleted: Bool = false,
        mediaType: String = "text",
        hasNativeAudio: Bool = false,
        sourceTitle: String? = nil,
        sourceURL: String? = nil,
        author: String? = nil,
        sourceReference: String? = nil,
        sourceReferenceType: String? = nil,
        offlineState: LibraryOfflineStateFilter = .onlineOnly,
        startupAudioState: NativeTextStartupAudioState = .notRequired,
        startupAudioCompletedChunkCount: Int = 0,
        startupAudioTargetChunkCount: Int = 0,
        addedAt: Date? = nil,
        lastListenedAt: Date? = nil,
        storageRecencyRank: Int = .max
    ) {
        self.id = id
        self.title = title
        self.status = status
        self.canDelete = canDelete
        self.hasContinuationSession = hasContinuationSession
        self.continuationProgressPercent = continuationProgressPercent
        self.isCompleted = isCompleted
        self.hasNativeAudio = hasNativeAudio
        self.mediaType = mediaType
        self.sourceTitle = sourceTitle
        self.sourceURL = sourceURL
        self.author = author
        self.sourceReference = sourceReference
        self.sourceReferenceType = sourceReferenceType
        self.offlineState = offlineState
        self.startupAudioState = startupAudioState
        self.startupAudioCompletedChunkCount = max(0, startupAudioCompletedChunkCount)
        self.startupAudioTargetChunkCount = max(0, startupAudioTargetChunkCount)
        self.addedAt = addedAt
        self.lastListenedAt = lastListenedAt
        self.storageRecencyRank = storageRecencyRank
    }

    /// The SF Symbol the Library row shows for this kind of item.
    public var mediaSymbol: String {
        if draftNumber != nil { return "doc.on.doc" } // one document with several drafts (#5523)
        if SpokenNoteItem.isSpokenNote(mediaType: mediaType) { return "mic" }
        if sourceReferenceType == TranscriptItemText.referenceType { return "text.bubble" }
        if hasNativeAudio { return "headphones" }
        return switch mediaType.lowercased() {
        case "podcast", "audio", "audiobook", "m4a", "m4b", "mp3":
            "headphones"
        case "pdf":
            "doc.richtext"
        case "epub":
            "book.closed"
        default:
            "doc.text"
        }
    }
}
