import Foundation

/// The picture shown for each Library item (#3864), kept in a small side file, `item-artwork.json`,
/// beside `following-artwork.json`.
///
/// A side file, not a database column: an earlier build opens the database unchanged, and a build
/// that re-saves an item can't drop a field it doesn't know. The same reason `FollowingArtworkCache`
/// gives. Packets carry no images and never will.
///
/// Precedence, the one documented rule (`artworkURL(for:following:)`):
/// 1. the item's own image: one recorded for the item (an article page's `og:image`), else its feed entry's own image;
/// 2. the source's image: one recorded for the item, else the show image of the followed feed that lists it, else the
///    show image of the one followed feed whose site the item's page is on;
/// 3. the site's icon (`/favicon.ico` on the item's page host), never for an audio item (#6025: a podcast added by an
///    Apple Podcasts link drew the Apple Podcasts logo, the icon of podcasts.apple.com);
/// 4. nil, which draws the app's own tile.
///
/// An item finds its feed entry by its page address (`Item.externalReference`, where every import keeps it) or by
/// `Item.sourceURL`. Before #5651 only `sourceURL` was read, which holds the followed feed's own address, never a
/// post's, so no article ever matched its entry and articles kept the document icon.
///
/// What was recorded for an item directly (`recordItem`) and what `reconcile` copied from its feed are kept in
/// separate fields, so a copy from the feed can never replace a recorded link: the order is a read order, not a
/// write race. A feed GUID names an episode only within its show, so a GUID matches an entry only when the item
/// names the same show; an item that doesn't is matched by its page address alone.
///
/// Only https links are kept.
public struct ItemArtworkStore: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = "item-artwork.v1"
    public static let fileName = "item-artwork.json"

    /// What is recorded for one Library item.
    public struct ItemArt: Codable, Equatable, Sendable {
        /// Recorded for the item itself, such as an article's own image. Only `recordItem` writes these.
        public var itemImageURL: String?
        public var sourceImageURL: String?
        /// Copied from the item's followed feed by `reconcile`, and only by it: the entry's own image and the show's.
        public var feedItemImageURL: String?
        public var feedSourceImageURL: String?
        /// The icon of the site the item's page is on, the last picture before today's icon. Written by `reconcile`.
        public var siteIconURL: String?

        public init(itemImageURL: String? = nil, sourceImageURL: String? = nil,
                    feedItemImageURL: String? = nil, feedSourceImageURL: String? = nil, siteIconURL: String? = nil) {
            self.itemImageURL = itemImageURL
            self.sourceImageURL = sourceImageURL
            self.feedItemImageURL = feedItemImageURL
            self.feedSourceImageURL = feedSourceImageURL
            self.siteIconURL = siteIconURL
        }

        /// The links in read order: recorded own, feed own, recorded source, feed source, site icon.
        var orderedLinks: [String?] { [itemImageURL, feedItemImageURL, sourceImageURL, feedSourceImageURL, siteIconURL] }

        enum CodingKeys: String, CodingKey {
            case itemImageURL = "item_image_url"
            case sourceImageURL = "source_image_url"
            case feedItemImageURL = "feed_item_image_url"
            case feedSourceImageURL = "feed_source_image_url"
            case siteIconURL = "site_icon_url"
        }
    }

    /// What a followed feed's entry looked like at its last refresh: which show it belongs to and its own image.
    public struct EntryArt: Codable, Equatable, Sendable {
        public var subscriptionId: String
        public var imageURL: String?

        public init(subscriptionId: String, imageURL: String? = nil) {
            self.subscriptionId = subscriptionId
            self.imageURL = imageURL
        }

        enum CodingKeys: String, CodingKey {
            case subscriptionId = "subscription_id"
            case imageURL = "image_url"
        }
    }

    /// One parsed feed entry, as `recordEntries` takes it.
    public struct EntryImage: Equatable, Sendable {
        public var guid: String?
        public var url: String
        public var imageURL: String?

        public init(guid: String?, url: String, imageURL: String?) {
            self.guid = guid
            self.url = url
            self.imageURL = imageURL
        }
    }

    /// What matching an item to its feed entry reads: the id, the feed GUID and the page address. An `Item`
    /// without its text has them, and so does the Library row, which has no GUID and finds its picture by id.
    public struct ItemKey: Equatable, Sendable {
        public var id: String
        public var episodeGUID: String?
        /// `Item.sourceURL`. For an item added from a followed feed it is the feed's own address, not the post's.
        public var sourceURL: String?
        /// The show the item names. A GUID matches only within one show, so an item without one matches by address only.
        public var showTitle: String?
        /// The web page the item came from (`Item.externalReference` when it is a web link): an article's own address,
        /// or an episode's page. Nil for a file.
        public var pageURL: String?
        /// `Item.mediaType`. An audio item (`transcript_backed_media`: podcast episodes and other audio links) never takes
        /// its page's site icon (#6025). Nil when unknown, which keeps the site icon as before.
        public var mediaType: String?

        public init(id: String, episodeGUID: String? = nil, sourceURL: String? = nil, showTitle: String? = nil, pageURL: String? = nil,
                    mediaType: String? = nil) {
            self.id = id
            self.episodeGUID = episodeGUID
            self.sourceURL = sourceURL
            self.showTitle = showTitle
            self.pageURL = pageURL
            self.mediaType = mediaType
        }

        public init(_ item: Item) {
            self.init(id: item.id, episodeGUID: item.episodeGUID, sourceURL: item.sourceURL, showTitle: item.showTitle,
                      pageURL: Self.webPage(item.externalReference, type: item.externalReferenceType), mediaType: item.mediaType)
        }

        /// Whether the item is audio, whose last picture is never a site's icon (#6025).
        public var isAudio: Bool { mediaType == TargetType.transcriptBackedMedia.rawValue }

        /// An https or http address, unless the reference names a file the listener picked.
        static func webPage(_ reference: String?, type: String?) -> String? {
            guard type != "file", let reference = reference?.trimmingCharacters(in: .whitespacesAndNewlines),
                  let scheme = URLComponents(string: reference)?.scheme?.lowercased(),
                  scheme == "https" || scheme == "http" else { return nil }
            return reference
        }
    }

    /// An article page's own picture (`og:image`), noted when the page was read for import, waiting for its item.
    public struct PageImage: Codable, Equatable, Sendable {
        public var imageURL: String
        public var recordedAt: Date

        public init(imageURL: String, recordedAt: Date) {
            self.imageURL = imageURL
            self.recordedAt = recordedAt
        }

        enum CodingKeys: String, CodingKey {
            case imageURL = "image_url"
            case recordedAt = "recorded_at"
        }
    }

    /// How long a page's picture waits for an item with its address before it is dropped.
    public static let pageImageLifetime: TimeInterval = 7 * 24 * 60 * 60

    /// By Library item id.
    public private(set) var items: [String: ItemArt]
    /// By `guid:<show>\u{1F}<episode GUID>` or `url:<normalised page address>`, the two ways an item finds its entry.
    /// The show in a GUID key is its folded title, so two shows that reuse a GUID never share an entry.
    public private(set) var entries: [String: EntryArt]
    /// By normalised page address: pictures read from article pages that no item has taken yet.
    public private(set) var pages: [String: PageImage]

    public init(items: [String: ItemArt] = [:], entries: [String: EntryArt] = [:], pages: [String: PageImage] = [:]) {
        self.items = items
        self.entries = entries
        self.pages = pages
    }

    // MARK: Reading

    /// The link to draw for an item, or nil for today's icon.
    public func artworkURL(for item: ItemKey, following: FollowingArtworkCache) -> URL? {
        let recorded = items[item.id]
        let entry = entryArt(for: item)
        let own = [recorded?.itemImageURL, entry?.imageURL, recorded?.feedItemImageURL]
        let source = [recorded?.sourceImageURL, entry.flatMap { following.artworkURL(for: $0.subscriptionId)?.absoluteString },
                      recorded?.feedSourceImageURL]
        let icon = item.isAudio ? nil : recorded?.siteIconURL
        return (own + source + [icon]).lazy.compactMap { $0.flatMap(Self.httpsURL) }.first
    }

    /// The link recorded for an item id: its own image, else its source's. A Library row reads this at every draw, so it
    /// does only a dictionary lookup; `reconcile` is what recorded what its feed knows. Precedence is `artworkURL`'s.
    /// `includingSiteIcon: false` leaves out the site's icon, for a surface that draws the picture large (the Lock Screen).
    public func recordedArtworkURL(forItem id: String, includingSiteIcon: Bool = true) -> URL? {
        guard let art = items[id] else { return nil }
        let links = includingSiteIcon ? art.orderedLinks : art.orderedLinks.dropLast()
        return links.lazy.compactMap { $0.flatMap(Self.httpsURL) }.first
    }

    // MARK: Recording

    /// A follow or refresh parsed these entries of `subscriptionID`. An entry with no image is still recorded,
    /// so its item can take the show's image. A repeat refresh that no longer lists an entry keeps what was known.
    /// `showTitle` is the feed's own title: an entry's GUID is only recorded under its show, and none is recorded for
    /// a feed with no title (its entries are still found by address).
    public mutating func recordEntries(_ parsed: [EntryImage], subscriptionID: String, showTitle: String? = nil) {
        for entry in parsed {
            let art = EntryArt(subscriptionId: subscriptionID, imageURL: entry.imageURL.flatMap(Self.httpsURL)?.absoluteString)
            for key in Self.keys(guid: entry.guid, url: entry.url, showTitle: showTitle) {
                // A refresh that stops repeating the image must not erase it.
                var next = art
                if next.imageURL == nil, entries[key]?.subscriptionId == subscriptionID { next.imageURL = entries[key]?.imageURL }
                entries[key] = next
            }
        }
    }

    /// Records links known for one item when it is added, such as an article's own image. A nil value keeps what was known.
    public mutating func recordItem(id: String, itemImageURL: String? = nil, sourceImageURL: String? = nil) {
        var art = items[id] ?? ItemArt()
        if let url = itemImageURL.flatMap(Self.httpsURL) { art.itemImageURL = url.absoluteString }
        if let url = sourceImageURL.flatMap(Self.httpsURL) { art.sourceImageURL = url.absoluteString }
        guard art.itemImageURL != nil || art.sourceImageURL != nil else { return }
        items[id] = art
    }

    /// A podcast import's pictures for its new item (#6025): the episode's own and the show's, from the resolved
    /// candidate. Recorded with `recordItem`, so the item has them whether or not its show is followed.
    public struct ImportedArt: Equatable, Sendable {
        public var itemImageURL: String?
        public var showImageURL: String?

        public init(itemImageURL: String?, showImageURL: String?) {
            self.itemImageURL = itemImageURL
            self.showImageURL = showImageURL
        }

        /// The candidate's two links, each filled from `fallback` when the candidate has none (a feed entry's pictures
        /// read before a bare audio link was resolved), or nil when neither names any.
        public init?(_ candidate: LinkResolutionCandidate?, fallback: ImportedArt? = nil) {
            let item = candidate?.itemImageURL ?? LinkResolutionCandidate.httpsLink(fallback?.itemImageURL)
            let show = candidate?.showImageURL ?? LinkResolutionCandidate.httpsLink(fallback?.showImageURL)
            guard item != nil || show != nil else { return nil }
            self.init(itemImageURL: item, showImageURL: show)
        }
    }

    /// An article page read for import named its own picture (`og:image`, on the listener's action). The next `reconcile`
    /// gives it to the item with that address as its own image.
    public mutating func recordPageImage(pageURL: String, imageURL: String, at date: Date = Date()) {
        guard let key = FollowedSourceMatching.normalizedFollowSourceURL(pageURL),
              let image = Self.httpsURL(imageURL) else { return }
        pages[key] = PageImage(imageURL: image.absoluteString, recordedAt: date)
    }

    /// Unfollowing drops the show's entries; items that already took their image keep it (see `reconcile`).
    public mutating func removeEntries(subscriptionID: String) {
        entries = entries.filter { $0.value.subscriptionId != subscriptionID }
    }

    /// Keeps only shows still followed.
    public mutating func keepEntries(forSubscriptions subscriptionIDs: Set<String>) {
        entries = entries.filter { subscriptionIDs.contains($0.value.subscriptionId) }
    }

    /// The Library changed, or a feed refreshed. `items` is every item still stored, trashed ones included: a record
    /// is dropped only when its item is gone for good, so restoring an item from the Trash brings its picture back.
    /// Each item takes what its followed feed knows now (its entry's own image and its show's image) into its
    /// `feed…` fields, so the image survives the entry aging out of the feed or the show being unfollowed. Items
    /// from before this build get their image this way. Links recorded for an item directly are never touched
    /// and are read first. Nothing is fetched and no item changes. Run it off the main thread.
    ///
    /// `sites` maps a site's host (see `siteHost`) to the one followed show on it: an article whose page is on that site
    /// but isn't one of the feed's entries (an older post, a link pasted from the site) takes that show's image. A page
    /// picture recorded for an item's address becomes its own image, and its record is dropped; one no item took within
    /// `pageImageLifetime` is dropped too. Every item with a web page gets its site's icon as the last resort.
    public mutating func reconcile(items library: [ItemKey], following: FollowingArtworkCache,
                                   sites: [String: String] = [:], now: Date = Date()) {
        let ids = Set(library.map(\.id))
        items = items.filter { ids.contains($0.key) }
        for item in library {
            var art = items[item.id] ?? ItemArt()
            let pageKey = FollowedSourceMatching.normalizedFollowSourceURL(item.pageURL)
            if let pageKey, let page = pages.removeValue(forKey: pageKey), let url = Self.httpsURL(page.imageURL) {
                art.itemImageURL = url.absoluteString
            }
            let host = Self.siteHost(item.pageURL)
            if let entry = entryArt(for: item) {
                if let url = entry.imageURL.flatMap(Self.httpsURL) { art.feedItemImageURL = url.absoluteString }
                if let url = following.artworkURL(for: entry.subscriptionId).flatMap({ Self.httpsURL($0.absoluteString) }) {
                    art.feedSourceImageURL = url.absoluteString
                }
            } else if let host, let subscription = sites[host],
                      let url = following.artworkURL(for: subscription).flatMap({ Self.httpsURL($0.absoluteString) }) {
                art.feedSourceImageURL = url.absoluteString
            }
            if item.isAudio {
                // An audio link's page is a directory's or a host's, so its icon is never the show's picture (#6025).
                art.siteIconURL = nil
            } else if let icon = Self.siteIconURL(forPage: item.pageURL) {
                art.siteIconURL = icon.absoluteString
            }
            guard art.orderedLinks.contains(where: { $0 != nil }) else {
                // An audio item whose only record was a site icon now has none: drop it, so the row draws the tile.
                if item.isAudio { items[item.id] = nil }
                continue
            }
            if items[item.id] != art { items[item.id] = art }
        }
        pages = pages.filter { now.timeIntervalSince($0.value.recordedAt) < Self.pageImageLifetime }
    }

    /// The host a site is known by: lowercased, with a leading `www.` dropped, so `www.example.com` and
    /// `example.com` are one site. Nil for anything that isn't a web address.
    public static func siteHost(_ url: String?) -> String? {
        guard let url = url?.trimmingCharacters(in: .whitespacesAndNewlines),
              let components = URLComponents(string: url),
              let scheme = components.scheme?.lowercased(), scheme == "https" || scheme == "http",
              var host = components.host?.lowercased(), !host.isEmpty else { return nil }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        return host.isEmpty ? nil : host
    }

    /// The hosts a show's own site is on: its feed's host, and any host holding at least half of its entries' pages.
    /// A host only a few entries link to (a link blog's sources, a show's YouTube links) is not the show's site.
    public static func ownSites(feedURL: String?, entryPages: [String]) -> Set<String> {
        var own = Set([siteHost(feedURL)].compactMap { $0 })
        let hosts = entryPages.compactMap(siteHost)
        guard !hosts.isEmpty else { return own }
        let counts = Dictionary(hosts.map { ($0, 1) }, uniquingKeysWith: +)
        for (host, count) in counts where count * 2 >= hosts.count { own.insert(host) }
        return own
    }

    /// Hosts many unrelated publishers share. An article there is never given one followed show's artwork.
    static let platformHosts: Set<String> = [
        "medium.com", "substack.com", "youtube.com", "m.youtube.com", "youtu.be", "open.spotify.com", "spotify.com",
        "podcasts.apple.com", "apple.com", "soundcloud.com", "x.com", "twitter.com", "github.com", "wordpress.com",
        "blogspot.com", "tumblr.com", "buzzsprout.com", "anchor.fm", "libsyn.com", "megaphone.fm", "feeds.megaphone.fm",
        "simplecast.com", "transistor.fm", "podbean.com", "feedburner.com", "feeds.feedburner.com", "patreon.com",
    ]

    /// Which followed show each site belongs to, for `reconcile`, from `ownSites` per show. A host two shows share
    /// names neither, and a platform host (`platformHosts`) names nobody, so nothing guesses.
    public static func sites(_ hostsBySubscription: [String: Set<String>]) -> [String: String] {
        var owner: [String: String] = [:]
        var shared: Set<String> = platformHosts
        for (subscription, hosts) in hostsBySubscription {
            for host in hosts where !platformHosts.contains(host) {
                if let other = owner[host], other != subscription { shared.insert(host) } else { owner[host] = subscription }
            }
        }
        return owner.filter { !shared.contains($0.key) }
    }

    /// `https://<host>/favicon.ico` for an item's web page: the one icon address nearly every site answers. Https only.
    static func siteIconURL(forPage page: String?) -> URL? {
        guard let page, let components = URLComponents(string: page.trimmingCharacters(in: .whitespacesAndNewlines)),
              components.scheme?.lowercased() == "https", let host = components.host?.lowercased(), !host.isEmpty
        else { return nil }
        var icon = URLComponents()
        icon.scheme = "https"
        icon.host = host
        icon.port = components.port == 443 ? nil : components.port
        icon.path = "/favicon.ico"
        return icon.url
    }

    // MARK: Matching

    private func entryArt(for item: ItemKey) -> EntryArt? {
        var keys = Self.keys(guid: item.episodeGUID, url: item.pageURL, showTitle: item.showTitle)
        if let source = FollowedSourceMatching.normalizedFollowSourceURL(item.sourceURL) { keys.append("url:" + source) }
        for key in keys {
            if let entry = entries[key] { return entry }
        }
        return nil
    }

    /// The GUID first: it names the episode whatever address its audio or page has, but only within its show, so it
    /// is keyed with the show's folded title and left out when the show is unknown. A page address matches after
    /// case in the scheme and host, a trailing slash, a default port and a fragment are ignored; the query stays.
    static func keys(guid: String?, url: String?, showTitle: String?) -> [String] {
        var keys: [String] = []
        if let guid = guid?.trimmingCharacters(in: .whitespacesAndNewlines), !guid.isEmpty,
           let show = foldedShowTitle(showTitle) {
            keys.append("guid:" + show + "\u{1F}" + guid)
        }
        if let url = FollowedSourceMatching.normalizedFollowSourceURL(url) { keys.append("url:" + url) }
        return keys
    }

    /// A show title with entities decoded, tags and extra spaces dropped, and case and accents folded; nil when nothing
    /// is left. Import paths clean a feed's title differently (Following drops tags and decodes `&amp;`; a direct RSS
    /// add keeps CDATA text as written), so both sides get this cleanup. The same cleanup as
    /// `PortableArticleAnchorResolver.foldedShowTitle` (SessionKitSharing, which this module can't import).
    static func foldedShowTitle(_ value: String?) -> String? {
        let cleaned = value?
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        guard let cleaned, !cleaned.isEmpty else { return nil }
        return cleaned
    }

    private static func httpsURL(_ value: String) -> URL? {
        guard let url = URL(string: value.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme?.lowercased() == "https", !(url.host ?? "").isEmpty else { return nil }
        return url
    }

    // MARK: File

    private enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case items
        case entries
        case pages
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        items = try container.decodeIfPresent([String: ItemArt].self, forKey: .items) ?? [:]
        entries = try container.decodeIfPresent([String: EntryArt].self, forKey: .entries) ?? [:]
        pages = (try? container.decodeIfPresent([String: PageImage].self, forKey: .pages)) ?? [:]
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.currentSchemaVersion, forKey: .schemaVersion)
        try container.encode(items, forKey: .items)
        try container.encode(entries, forKey: .entries)
        if !pages.isEmpty { try container.encode(pages, forKey: .pages) }
    }

    /// A missing or unreadable file means no artwork is known yet.
    public static func load(from url: URL) -> ItemArtworkStore {
        guard let data = try? Data(contentsOf: url),
              let store = try? JSONDecoder().decode(ItemArtworkStore.self, from: data) else { return ItemArtworkStore() }
        return store
    }

    public func save(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: url, options: .atomic)
    }
}

/// The item artwork side file with its file: changes are written straight away, and only when they change
/// something. A nil file keeps the artwork in memory.
///
/// `init(file:)` reads the file there and then, so call it off the main thread. `init(file:deferringRead:)` with `true`
/// reads nothing until the first `loadIfNeeded()` or `update`, which is how an actor that is built on the main
/// thread keeps the read (a synchronous decode that grows with the followed feeds) inside its own isolation.
/// `store` is empty until the file has been read.
public struct ItemArtworkFile: Sendable {
    public let file: URL?
    public private(set) var store: ItemArtworkStore
    private var isLoaded: Bool
    /// The file as this instance last read or wrote it, so another instance's write is read before the next change.
    private var seen: Stamp?

    private struct Stamp: Equatable, Sendable { let modified: Date?; let size: Int?; let number: Int? }

    /// One change at a time across instances: each reads, changes and writes the whole file.
    private static let lock = NSLock()

    public init(file: URL?, deferringRead: Bool = false) {
        self.file = file
        if deferringRead, file != nil {
            store = ItemArtworkStore()
            isLoaded = false
        } else {
            seen = file.flatMap(Self.stamp)
            store = file.map(ItemArtworkStore.load(from:)) ?? ItemArtworkStore()
            isLoaded = true
        }
    }

    /// Reads the file if the read was deferred, or if it has changed since this instance last read or wrote it.
    public mutating func loadIfNeeded() {
        let now = file.flatMap(Self.stamp)
        guard !isLoaded || (now != nil && now != seen) else { return }
        isLoaded = true
        seen = now
        if let file { store = ItemArtworkStore.load(from: file) }
    }

    private static func stamp(_ file: URL) -> Stamp? {
        guard let found = try? FileManager.default.attributesOfItem(atPath: file.path) else { return nil }
        return Stamp(modified: found[.modificationDate] as? Date, size: (found[.size] as? NSNumber)?.intValue,
                     number: (found[.systemFileNumber] as? NSNumber)?.intValue)
    }

    public mutating func update(_ change: (inout ItemArtworkStore) -> Void) {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        loadIfNeeded()
        let before = store
        change(&store)
        guard store != before, let file else { return }
        try? store.save(to: file)
        seen = Self.stamp(file)
    }
}

/// A repository that can list every stored item's matching keys, trashed ones included, without reading the Library's text. The store
/// answers from the cut of each item it already keeps for the Library list, so a reconcile does not decode every
/// document. Another repository is read the full way.
public protocol ItemArtworkKeyListing {
    func listItemArtworkKeys() throws -> [ItemArtworkStore.ItemKey]
}
