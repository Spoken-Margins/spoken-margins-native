import Foundation

/// Which of an episode's access links may leave the device on their own: in a packet (sent as a file or by link),
/// the share sheet's link, a Markdown export or a community map upload (#5340).
///
/// `ShareableLinkPolicy` (#168) already drops a link that itself holds a secret. This adds what is known about where
/// the episode came from, so an ordinary-looking audio link is withheld too when:
/// - its feed asked directories not to list it: Apple's `<itunes:block>Yes</itunes:block>` on the episode or the whole
///   show (https://podcasters.apple.com/support/823-podcast-requirements). A restriction signal, not proof of privacy;
/// - it came from a feed whose own address holds an access secret (a paid or credentialed feed), recorded as the item's
///   `sourceURL` or, where the feed address is not kept, as `fromPrivateFeed`.
///
/// Only the item's audio link and feed link are withheld, and anything that is one of them (an episode with no page
/// stands in its audio link for its page). A separate episode web page still goes, through `ShareableLinkPolicy`: it is
/// not an access detail. A friend still finds the episode in their own copy by GUID, show, title, date and length
/// (#177, #454). No tag, a manual add, no catalog match or a self-hosted feed is no evidence of anything, so such an
/// episode shares as before. Nothing here makes a request.
///
/// One audio address needs the opposite proof (#6555): Substack names a public and a paid episode's file the same way
/// (`ShareableLinkPolicy.needsFeedVerdict`), so that link goes only when the episode's feed is known and public.
public enum AutomaticSourceAccess {
    public enum Restriction: String, Equatable, Sendable {
        case publisherBlocked = "publisher_blocked"
        case privateFeed = "private_feed"
    }

    /// Why the item's access links stay on the device, or nil when they may go.
    public static func restriction<Fields: LibraryItemFields>(of item: Fields) -> Restriction? {
        guard isWebLink(item.media?.url) else { return nil }
        if item.publisherBlocked == true { return .publisherBlocked }
        if item.fromPrivateFeed == true { return .privateFeed }
        if let feed = item.sourceURL?.trimmingCharacters(in: .whitespacesAndNewlines), isWebLink(feed),
           ShareableLinkPolicy.shareableLink(feed) == nil {
            return .privateFeed
        }
        return nil
    }

    /// `link` as it may leave the device with `item`: nil when `ShareableLinkPolicy` refuses it, or when the item is
    /// restricted and the link is the item's audio or feed link. Otherwise the link unchanged.
    public static func sendableLink<Fields: LibraryItemFields>(_ link: String?, of item: Fields) -> String? {
        guard let shareable = ShareableLinkPolicy.shareableLink(link) else { return nil }
        if ShareableLinkPolicy.needsFeedVerdict(shareable), !feedIsKnownPublic(item) { return nil }
        guard restriction(of: item) != nil else { return shareable }
        return isAccessLink(shareable, audio: item.media?.url, feed: item.sourceURL) ? nil : shareable
    }

    /// Whether `link` is the episode's audio link or its feed link, in any spelling.
    public static func isAccessLink(_ link: String, audio: String?, feed: String?) -> Bool {
        [audio, feed].compactMap { $0 }.map(comparisonKey).contains(comparisonKey(link))
    }

    /// The item with what is known about a private feed written on it, for a caller about to name another feed as its
    /// source: the audio it plays still came from the private one (#6555). The mark is stored for good, so it is written
    /// only when the feed's address names private access (`ShareableLinkPolicy.namesPrivateAccess`). A feed judged
    /// private by the shape of a code in it alone is a guess, and a later fix to the guess could not reach a stored mark.
    public static func keepingPrivateFeedMark(_ item: Item) -> Item {
        guard restriction(of: item) == .privateFeed, item.fromPrivateFeed != true,
              ShareableLinkPolicy.namesPrivateAccess(item.sourceURL?.trimmingCharacters(in: .whitespacesAndNewlines)) else { return item }
        var marked = item
        marked.fromPrivateFeed = true
        return marked
    }

    private static func feedIsKnownPublic<Fields: LibraryItemFields>(_ item: Fields) -> Bool {
        guard item.publisherBlocked != true, item.fromPrivateFeed != true,
              let feed = item.sourceURL?.trimmingCharacters(in: .whitespacesAndNewlines), isWebLink(feed) else { return false }
        return ShareableLinkPolicy.shareableLink(feed) != nil
    }

    /// The episode's GUID as it may leave the device: as `ShareableLinkPolicy` says, and for a restricted item not when
    /// the GUID is its audio or feed link (many hosts use the audio link as the GUID).
    public static func sendableEpisodeGUID<Fields: LibraryItemFields>(_ guid: String?, of item: Fields) -> String? {
        guard let shared = ShareableLinkPolicy.shareableEpisodeGUID(guid) else { return nil }
        guard isWebLink(shared) else { return shared }
        return sendableLink(shared, of: item)
    }

    /// The item's audio link as it may leave the device: nil for a restricted item, else as `ShareableLinkPolicy` says.
    public static func sendableAudioLink<Fields: LibraryItemFields>(of item: Fields) -> String? {
        restriction(of: item) == nil ? sendableLink(item.media?.url, of: item) : nil
    }

    private static func isWebLink(_ value: String?) -> Bool {
        guard let value, let scheme = URLComponents(string: value.trimmingCharacters(in: .whitespacesAndNewlines))?.scheme?.lowercased() else {
            return false
        }
        return scheme == "http" || scheme == "https"
    }

    /// Two spellings of one address compare equal: scheme and host in any case, http or https, the path's escapes
    /// written either way, with or without a fragment or a trailing slash.
    private static func comparisonKey(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: trimmed) else { return trimmed }
        components.scheme = "https"
        components.host = components.host?.lowercased()
        components.fragment = nil
        // One spelling of each escape: `%7E` and `~`, `%2d` and `-` name the same address.
        components.path = components.path
        while components.path.hasSuffix("/") && components.path.count > 1 { components.path.removeLast() }
        return components.string ?? trimmed
    }
}
