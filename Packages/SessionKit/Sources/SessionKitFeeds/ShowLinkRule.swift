import Foundation
import SessionKit

/// Whether a copied link was a show's, not one episode's (#5876). A show's link adds its newest episode, and the banner
/// after the add offers Follow; an episode's link adds that episode and offers no Follow.
///
/// The rule is on the copied URL: it is a show's link when it is itself the feed the resolver read (an RSS, Atom or
/// JSON feed URL, even one with a single item), or an Apple Podcasts show page with no `?i=` episode id. An Apple
/// `?i=` link, an episode page, an audio file, or a web page that names a feed is an episode.
public enum ShowLinkRule {
    /// The show to offer, or nil when the link was an episode's or nothing playable was found.
    public static func offer(copiedURL: String, result: LinkResolutionResult) -> ShowOffer? {
        guard result.status == .playable, let selected = result.selectedCandidate else { return nil }
        let copied = copiedURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: copied) else { return nil }
        let candidates = [selected] + result.candidates
        let feed = candidates.first { $0.sourceLink.role == "canonical_feed" }
        let title = selected.showTitle ?? feed?.showTitle ?? feed?.sourceLink.title
        if let feed, let feedURL = URL(string: feed.sourceLink.url), sameAddress(url, feedURL) {
            return ShowOffer(feedURL: feedURL, title: title ?? selected.title)
        }
        guard isAppleShowPage(url) else { return nil }
        // The follow path resolves an Apple show page to its feed itself, so the page stands in when no feed was read.
        let feedURL = feed.flatMap { URL(string: $0.sourceLink.url) } ?? url
        return ShowOffer(feedURL: feedURL, title: title ?? selected.title)
    }

    public static func isShowLink(copiedURL: String, result: LinkResolutionResult) -> Bool {
        offer(copiedURL: copiedURL, result: result) != nil
    }

    /// `podcasts.apple.com/…/podcast/<name>/id<digits>` with no `i` query item.
    static func isAppleShowPage(_ url: URL) -> Bool {
        guard (url.host ?? "").lowercased().contains("podcasts.apple.com"),
              url.pathComponents.contains(where: { $0.lowercased() == "podcast" }),
              url.pathComponents.contains(where: { $0.hasPrefix("id") && $0.dropFirst(2).allSatisfy(\.isNumber) && $0.count > 2 })
        else { return false }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return !items.contains { $0.name == "i" && !($0.value ?? "").isEmpty }
    }

    /// The same address, ignoring the scheme's and host's case and a trailing slash.
    static func sameAddress(_ lhs: URL, _ rhs: URL) -> Bool {
        func key(_ url: URL) -> String {
            guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url.absoluteString }
            components.scheme = components.scheme.map { $0.lowercased() }
            components.host = components.host.map { $0.lowercased() }
            components.fragment = nil
            var string = components.string ?? url.absoluteString
            while string.hasSuffix("/") { string.removeLast() }
            return string
        }
        return key(lhs) == key(rhs)
    }
}
