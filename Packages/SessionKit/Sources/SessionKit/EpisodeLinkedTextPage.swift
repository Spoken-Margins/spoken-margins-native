import Foundation

/// Which web pages might hold the words an episode says (#5712): the article a narration reads, or the post with an
/// interview's published transcript. ForeCast's narrations each link their article in the description ("This is a
/// narration of …"), and a Substack post with a voiceover is its own page.
///
/// It only proposes. Nothing here decides that a page is the episode's text: `SpotCheckAligner` does, by finding the
/// episode's words in it, so a wrong guess costs one page read and nothing else.
public enum EpisodeLinkedTextPage {
    /// The most links kept from one description, and the most pages tried for one episode.
    public static let maximumLinks = 12
    public static let maximumCandidates = 3

    /// The `href` of every link in an episode's description HTML, in order, without repeats.
    public static func links(inDescriptionHTML html: String?) -> [String] {
        guard let html, !html.isEmpty else { return [] }
        let pattern = #"<a\b[^>]*?\bhref\s*=\s*(?:"([^"]*)"|'([^']*)')"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        var result: [String] = []
        for match in regex.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
            let range = [1, 2].lazy.map { match.range(at: $0) }.first { $0.location != NSNotFound }
            guard let range, let swiftRange = Range(range, in: html) else { continue }
            let href = decodeEntities(String(html[swiftRange])).trimmingCharacters(in: .whitespacesAndNewlines)
            guard isWebLink(href), !result.contains(href) else { continue }
            result.append(href)
            if result.count == maximumLinks { break }
        }
        return result
    }

    /// What an item keeps (`Item.episodeLinks`): the episode's own page first, then its description's links. Nil when
    /// there are none, so an item without any stays as it was.
    public static func episodeLinks(pageLink: String?, descriptionHTML: String?) -> [String]? {
        var result: [String] = []
        if let pageLink = pageLink?.trimmingCharacters(in: .whitespacesAndNewlines), isWebLink(pageLink) {
            result.append(pageLink)
        }
        for link in links(inDescriptionHTML: descriptionHTML) where !result.contains(link) {
            result.append(link)
        }
        return result.isEmpty ? nil : Array(result.prefix(maximumLinks))
    }

    /// The pages to try for an item, best first: its episode links, then the address the listener added it from
    /// when that is a web page (a Substack post with a voiceover is its own text).
    public static func candidates(for item: Item) -> [URL] {
        candidates(links: (item.episodeLinks ?? []) + [item.externalReference, item.sourceURL].compactMap { $0 })
    }

    /// The links that could be an episode's text, in order, without repeats: directories, players, social sites,
    /// audio files, feeds and home pages are left out.
    public static func candidates(links: [String]) -> [URL] {
        var result: [URL] = []
        for raw in links {
            guard let url = URL(string: raw), mayHoldText(url) else { continue }
            let key = comparisonKey(url)
            guard !result.contains(where: { comparisonKey($0) == key }) else { continue }
            result.append(url)
            if result.count == maximumCandidates { break }
        }
        return result
    }

    /// Hosts whose pages are never an episode's text: podcast directories and players, social and video sites,
    /// support and shop pages. Google Docs transcripts are a later issue (#5712, "Not in scope").
    static let excludedHosts: Set<String> = [
        "x.com", "twitter.com", "facebook.com", "instagram.com", "linkedin.com", "threads.net", "bsky.app",
        "tiktok.com", "youtube.com", "youtu.be", "vimeo.com", "spotify.com", "podcasts.apple.com", "apple.co",
        "music.apple.com", "pocketcasts.com", "overcast.fm", "castbox.fm", "podcasts.google.com", "pinecast.com",
        "buzzsprout.com", "libsyn.com", "megaphone.fm", "simplecast.com", "anchor.fm", "podbean.com", "acast.com",
        "patreon.com", "buymeacoffee.com", "ko-fi.com", "paypal.com", "amazon.com", "discord.gg", "discord.com",
        "docs.google.com", "drive.google.com", "forms.gle", "goo.gl", "bit.ly", "linktr.ee",
    ]

    static let excludedExtensions: Set<String> = [
        "mp3", "m4a", "aac", "wav", "ogg", "opus", "mp4", "m4v", "mov", "jpg", "jpeg", "png", "gif", "webp", "svg",
        "pdf", "xml", "rss", "json", "zip", "srt", "vtt",
    ]

    static func mayHoldText(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased(), url.user == nil else { return false }
        let bareHost = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        if excludedHosts.contains(where: { bareHost == $0 || bareHost.hasSuffix("." + $0) }) { return false }
        let path = url.path
        let segments = path.split(separator: "/").map(String.init)
        // A home page or a section index isn't one episode's words.
        guard !segments.isEmpty else { return false }
        if excludedExtensions.contains(url.pathExtension.lowercased()) { return false }
        let lastSegment = segments.last?.lowercased() ?? ""
        if ["feed", "rss", "subscribe", "about", "donate", "support", "contact", "newsletter", "podcast"].contains(lastSegment),
           segments.count == 1 {
            return false
        }
        return true
    }

    static func isWebLink(_ raw: String) -> Bool {
        guard let scheme = URL(string: raw)?.scheme?.lowercased() else { return false }
        return scheme == "https" || scheme == "http"
    }

    private static func comparisonKey(_ url: URL) -> String {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.query = nil
        components?.fragment = nil
        var host = components?.host?.lowercased() ?? ""
        if host.hasPrefix("www.") { host.removeFirst(4) }
        var path = components?.path ?? ""
        while path.hasSuffix("/") { path.removeLast() }
        return host + path
    }

    private static func decodeEntities(_ text: String) -> String {
        text.replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&#38;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
    }
}
