import Foundation

/// An audio item added before its pictures were recorded at import (#6025) gets one look-up when the listener opens its
/// page or plays it: the podcast link resolver runs on the item's own address (its page or Apple link, else its feed),
/// and the episode's and the show's pictures it names are recorded for the item (`ItemArtworkStore.recordItem`).
///
/// At most once per item per app launch, kept in memory: a show with no picture, or a look-up that failed (offline),
/// is not fetched again until the next launch's open or play. Never in the background and never at launch (product
/// rule, 2026-10-21): the caller asks only on the listener's own open or play.
public final class ItemArtworkRecovery: @unchecked Sendable {
    /// What the look-up reads from a Library item.
    public struct Episode: Equatable, Sendable {
        public var id: String
        public var mediaType: String
        public var title: String
        public var showTitle: String?
        public var episodeGUID: String?
        public var audioURL: String?
        /// The page or Apple link the item was added from (`Item.externalReference` when it is a web link).
        public var pageURL: String?
        /// `Item.sourceURL`: the show's feed for an episode added from one.
        public var feedURL: String?

        public init(id: String, mediaType: String, title: String, showTitle: String? = nil, episodeGUID: String? = nil,
                    audioURL: String? = nil, pageURL: String? = nil, feedURL: String? = nil) {
            self.id = id
            self.mediaType = mediaType
            self.title = title
            self.showTitle = showTitle
            self.episodeGUID = episodeGUID
            self.audioURL = audioURL
            self.pageURL = pageURL
            self.feedURL = feedURL
        }

        public init(_ item: Item) {
            self.init(id: item.id, mediaType: item.mediaType, title: item.title, showTitle: item.showTitle,
                      episodeGUID: item.episodeGUID, audioURL: item.media?.url,
                      pageURL: ItemArtworkStore.ItemKey.webPage(item.externalReference, type: item.externalReferenceType),
                      feedURL: item.sourceURL)
        }

        var isAudio: Bool { mediaType == TargetType.transcriptBackedMedia.rawValue }
    }

    private let lock = NSLock()
    private var tried: Set<String> = []

    public init() {}

    /// Whether this item should be looked up now, and if so marks it tried for this launch: an audio item with no
    /// episode or show picture recorded, not tried since launch. A site icon doesn't count as a picture.
    public func claim(_ episode: Episode, store: ItemArtworkStore) -> Bool {
        guard episode.isAudio, !Self.hasPicture(store.items[episode.id]), !Self.addresses(for: episode).isEmpty else {
            return false
        }
        lock.lock()
        defer { lock.unlock() }
        return tried.insert(episode.id).inserted
    }

    /// Whether the item is still free to look up this launch (for tests and Diagnostics).
    public func wasTried(itemId: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return tried.contains(itemId)
    }

    /// The look-up itself, after `claim`: the item's page or Apple link first, then its feed, through `resolve` (the
    /// podcast link resolver). Nil when nothing found names a picture for this episode or its show.
    public static func lookUp(
        _ episode: Episode, now: Date = Date(),
        resolve: @Sendable (LinkResolutionRequest) async throws -> LinkResolutionResult
    ) async -> ItemArtworkStore.ImportedArt? {
        for address in addresses(for: episode) {
            let request = LinkResolutionRequest(
                id: "artwork-recovery-\(episode.id)", inputURL: address, sourceSurface: "artwork_recovery", createdAt: now,
                preferredEnclosureURL: episode.audioURL.flatMap(LinkResolutionCandidate.httpsLink))
            guard let result = try? await resolve(request), let art = art(for: episode, in: result) else { continue }
            return art
        }
        return nil
    }

    /// The addresses to resolve, in order, https only and without repeats.
    static func addresses(for episode: Episode) -> [String] {
        var seen: [String] = []
        for address in [episode.pageURL, episode.feedURL].compactMap({ LinkResolutionCandidate.httpsLink($0) })
        where !seen.contains(address) && !PodcastEnclosureIdentity.sameFile(address, episode.audioURL) {
            seen.append(address)
        }
        return seen
    }

    /// The pictures a resolution names for this episode. A candidate that is this episode (same feed GUID, else the same
    /// audio file, else the same title) gives both its pictures. Otherwise a candidate of the same show gives only the
    /// show's picture: a feed address resolves to some episode of the show, never necessarily this one, and a search
    /// (a Spotify link) could land on another show entirely.
    public static func art(for episode: Episode, in result: LinkResolutionResult) -> ItemArtworkStore.ImportedArt? {
        let candidates = ([result.selectedCandidate] + result.candidates.map { Optional($0) }).compactMap { $0 }
        if let same = candidates.first(where: { isSameEpisode($0, episode) }), let art = ItemArtworkStore.ImportedArt(same) {
            return art
        }
        guard let show = folded(episode.showTitle),
              let sameShow = candidates.first(where: { folded($0.showTitle) == show && $0.showImageURL != nil }) else { return nil }
        return ItemArtworkStore.ImportedArt(itemImageURL: nil, showImageURL: sameShow.showImageURL)
    }

    static func isSameEpisode(_ candidate: LinkResolutionCandidate, _ episode: Episode) -> Bool {
        if let guid = nonEmpty(episode.episodeGUID), guid == nonEmpty(candidate.episodeGUID) {
            return true
        }
        let audio = nonEmpty(episode.audioURL), otherAudio = nonEmpty(candidate.audioURL)
        if let audio, let otherAudio, PodcastEnclosureIdentity.sameFile(audio, otherAudio) {
            return true
        }
        // Two GUIDs or two files that disagree name two episodes, whatever their titles: a show's new "Trailer" is not
        // the old one that left the feed (audit on fdbdf0c). The title decides only when neither can.
        if let guid = nonEmpty(episode.episodeGUID), let otherGUID = nonEmpty(candidate.episodeGUID), guid != otherGUID {
            return false
        }
        if audio != nil, otherAudio != nil { return false }
        guard let title = folded(episode.title) else { return false }
        return folded(candidate.title) == title
    }

    static func hasPicture(_ art: ItemArtworkStore.ItemArt?) -> Bool {
        guard let art else { return false }
        return [art.itemImageURL, art.feedItemImageURL, art.sourceImageURL, art.feedSourceImageURL].contains { $0 != nil }
    }

    private static func folded(_ value: String?) -> String? { ItemArtworkStore.foldedShowTitle(value) }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }
}
