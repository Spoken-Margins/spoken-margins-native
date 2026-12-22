import Foundation

/// A link to one catalog pack's taster (#6514): `https://spokenmargins.com/t/#pack=<pack id>`. A friend's web arrival
/// offers it under "A good part next" (#6490); with the app, iOS opens the app on it and the app plays the taster at its
/// passage the way the catalog drawer's ▶ does (#6005); without it, the site's `/t/` page (`Site/t/`) sends the browser
/// to the writer's page at the passage.
///
/// The link names a pack in our own catalog, never an address, so neither the app nor the site page can be sent to a
/// page the catalog doesn't list. Everything after `#` stays on the device. Pure: no network, no store.
public struct TasterLink: Equatable, Sendable {
    /// The longest pack id a link may carry.
    public static let maxPackIdLength = 64
    /// The hosts a taster link may be on: the same as share links and quote links.
    public static let hosts: Set<String> = QuoteLink.hosts
    /// A taster link as the web writes it, up to the pack id. Always with the slash, which the association path
    /// (`/t/*`) matches.
    public static let canonicalPrefix = "https://spokenmargins.com/t/#pack="

    public var packId: String

    public init?(packId: String) {
        guard Self.isPackId(packId) else { return nil }
        self.packId = packId
    }

    /// The link's pack, or nil when `url` is not a taster link: not a `/t` address, or no usable `pack` in its `#` part.
    /// The first `pack` wins; other keys are ignored.
    public init?(_ url: URL) {
        guard Self.isTasterLinkAddress(url) else { return nil }
        let fragment = url.fragment(percentEncoded: true) ?? ""
        var packId: String?
        for pair in fragment.split(separator: "&", omittingEmptySubsequences: true) {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, parts[0] == "pack" else { continue }
            packId = String(parts[1]).removingPercentEncoding ?? ""
            break
        }
        guard let packId, Self.isPackId(packId) else { return nil }
        self.packId = packId
    }

    /// The link as the web writes it.
    public var url: URL { URL(string: Self.canonicalPrefix + packId)! }

    /// Whether `url` is a taster link's address (`/t` or `/t/` on a Spoken Margins host over https), whatever its `#`
    /// part says. The app routes these before share links (`/l/`) and club invites (`/c/`), which share the hosts, so
    /// a broken taster link never lands on the share-link failure sheet.
    public static func isTasterLinkAddress(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased(), hosts.contains(host) else { return false }
        let path = url.path(percentEncoded: true)
        return path == "/t" || path == "/t/"
    }

    /// 1 to 64 of `a-z`, `0-9` and `-`: the catalog's pack ids.
    public static func isPackId(_ text: String) -> Bool {
        (1...maxPackIdLength).contains(text.utf8.count)
            && text.utf8.allSatisfy { (0x61...0x7a).contains($0) || (0x30...0x39).contains($0) || $0 == 0x2d }
    }

    /// What the app does with a link's pack in the catalog it holds.
    public enum Resolution: Equatable, Sendable {
        /// The taster to add and start, as the catalog drawer's ▶ does.
        case listing(CatalogTasterListing)
        /// The pack and its taster are in the catalog, but Not for me hid them; the app plays nothing.
        case hidden
        /// No such pack, or a pack with no taster: an older catalog, or a pack that left the list.
        case unknown
    }

    /// The pack's taster in `catalog`, by the drawer's own rules (`CatalogTasters.listings`): a pack Not for me hid
    /// wholly, or whose taster's source it hid, is `.hidden`.
    public static func resolve(packId: String, in catalog: SourceCatalog, notForMe: NotForMeSnapshot) -> Resolution {
        guard let pack = (catalog.packs ?? []).first(where: { $0.id == packId }), pack.taster != nil else { return .unknown }
        guard let listing = CatalogTasters.listings(in: catalog, notForMe: notForMe).first(where: { $0.pack.id == packId }) else {
            return .hidden
        }
        return .listing(listing)
    }

    /// The words the app shows when it can't play the link's taster.
    public static let unknownWords = "Couldn't find that taster. Update Spoken Margins to open it."
    public static let hiddenWords = "That one's hidden in your Library settings."
    public static let brokenWords = "Couldn't open this link. It doesn't name a taster."
}
