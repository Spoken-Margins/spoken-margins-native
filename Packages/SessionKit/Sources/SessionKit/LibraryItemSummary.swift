import Foundation

/// The fields of an item that the Library rows and audio preparation read. `Item` has them, and so does
/// `LibraryItemSummary`, which has them without the document text (#2102).
public protocol LibraryItemFields {
    var id: String { get }
    var title: String { get }
    var mediaType: String { get }
    var status: String { get }
    var externalReference: String? { get }
    var externalReferenceType: String? { get }
    var media: ItemMedia? { get }
    var deletedAt: Date? { get }
    var author: String? { get }
    var sourceTitle: String? { get }
    var sourceURL: String? { get }
    var createdAt: Date? { get }
    /// The feed's publication date as written (`Item.publishedAt`), for the Library's Published sort (#1867).
    var publishedAt: String? { get }
    var sourceCompletedAt: Date? { get }
    /// When the listener last added the item again while it was already here (`Item.addedAgainAt`, #4178).
    var addedAgainAt: Date? { get }
    /// `Item.publisherBlocked` and `Item.fromPrivateFeed` (#5340), so the share sheet withholds the links the packet will.
    var publisherBlocked: Bool? { get }
    var fromPrivateFeed: Bool? { get }
    /// `Item.openingOnly` (#7148).
    var openingOnly: Bool? { get }
    /// Whether the item has text with something in it besides whitespace.
    var hasListenableText: Bool { get }
    /// How many characters the listening-time estimate counts. nil when the item has no text.
    var textCharacterCount: Int? { get }
}

extension Item: LibraryItemFields {
    public var hasListenableText: Bool {
        text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
    }

    public var textCharacterCount: Int? {
        ListeningTimeEstimator.characterCount(of: text)
    }
}

/// A repository that can find the items made from one web address without reading the rest of the Library. A re-import
/// uses it, so finding "have I imported this before" does not parse every document's text.
public protocol ItemAddressLookup {
    func listItems(withExternalReference address: String) throws -> [Item]
}

/// A repository that can find the podcast items that may be one episode without reading the whole Library (#5449). Both
/// reads include trashed items; the caller compares the field again after decoding.
public protocol ItemEpisodeLookup {
    /// The items whose `media.url` is exactly `address`.
    func listItems(withMediaURL address: String) throws -> [Item]
    /// The items whose `episodeGUID` is exactly `guid`.
    func listItems(withEpisodeGUID guid: String) throws -> [Item]
}

/// An item as the Library list needs it: every field of `Item` the rows read, and no `text` or `documentStructure`.
/// Those two are most of an article's or book's bytes, and decoding them for every item made each tap that rebuilds the
/// Library wait for the whole store (#2102). It is a type of its own, not an `Item` with the text left out, so a
/// summary can never be saved back over the real item.
public struct LibraryItemSummary: LibraryItemFields, Equatable, Sendable {
    public var id: String
    public var title: String
    public var mediaType: String
    public var status: String
    public var externalReference: String?
    public var externalReferenceType: String?
    public var media: ItemMedia?
    public var deletedAt: Date?
    public var author: String?
    public var sourceTitle: String?
    public var sourceURL: String?
    public var createdAt: Date?
    public var publishedAt: String?
    public var sourceCompletedAt: Date?
    public var hasListenableText: Bool
    public var textCharacterCount: Int?
    /// The source transcript the item carries (`Item.transcriptId`): the yes or no a caller asks before it looks for one (#2506).
    public var transcriptId: String?
    /// `Item.addedAgainAt` (#4178).
    public var addedAgainAt: Date?
    /// `Item.publisherBlocked` and `Item.fromPrivateFeed` (#5340).
    public var publisherBlocked: Bool?
    public var fromPrivateFeed: Bool?
    /// `Item.openingOnly` (#7148).
    public var openingOnly: Bool?

    public init(
        id: String,
        title: String,
        mediaType: String,
        status: String,
        externalReference: String? = nil,
        externalReferenceType: String? = nil,
        media: ItemMedia? = nil,
        deletedAt: Date? = nil,
        author: String? = nil,
        sourceTitle: String? = nil,
        sourceURL: String? = nil,
        createdAt: Date? = nil,
        publishedAt: String? = nil,
        sourceCompletedAt: Date? = nil,
        hasListenableText: Bool,
        textCharacterCount: Int?,
        transcriptId: String? = nil,
        addedAgainAt: Date? = nil,
        publisherBlocked: Bool? = nil,
        fromPrivateFeed: Bool? = nil,
        openingOnly: Bool? = nil
    ) {
        self.id = id
        self.title = title
        self.mediaType = mediaType
        self.status = status
        self.externalReference = externalReference
        self.externalReferenceType = externalReferenceType
        self.media = media
        self.deletedAt = deletedAt
        self.author = author
        self.sourceTitle = sourceTitle
        self.sourceURL = sourceURL
        self.createdAt = createdAt
        self.publishedAt = publishedAt
        self.sourceCompletedAt = sourceCompletedAt
        self.hasListenableText = hasListenableText
        self.textCharacterCount = textCharacterCount
        self.transcriptId = transcriptId
        self.addedAgainAt = addedAgainAt
        self.publisherBlocked = publisherBlocked
        self.fromPrivateFeed = fromPrivateFeed
        self.openingOnly = openingOnly
    }

    /// The summary of a whole item. A summary read from the store answers the same.
    public init(_ item: Item) {
        self.init(
            id: item.id, title: item.title, mediaType: item.mediaType, status: item.status,
            externalReference: item.externalReference, externalReferenceType: item.externalReferenceType,
            media: item.media, deletedAt: item.deletedAt, author: item.author, sourceTitle: item.sourceTitle,
            sourceURL: item.sourceURL, createdAt: item.createdAt, publishedAt: item.publishedAt,
            sourceCompletedAt: item.sourceCompletedAt, hasListenableText: item.hasListenableText, textCharacterCount: item.textCharacterCount,
            transcriptId: item.transcriptId, addedAgainAt: item.addedAgainAt,
            publisherBlocked: item.publisherBlocked, fromPrivateFeed: item.fromPrivateFeed,
            openingOnly: item.openingOnly)
    }
}
