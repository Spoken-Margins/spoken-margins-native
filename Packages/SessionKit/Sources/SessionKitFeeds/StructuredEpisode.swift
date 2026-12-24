import Foundation
import SessionKit

/// An episode page that says what it is in schema.org data (`"@type": "PodcastEpisode"` with its audio file), as
/// WordPress podcast pages do (80,000 Hours, #6800 desk): before this, such a page with no player metadata and only a
/// blog feed linked became an "Article" of its few visible lines.
///
/// The page's own audio file is the truth. An Apple Podcasts episode link on the page is followed only to reach the
/// show's feed (its transcript and chapters), and kept only when that feed's file is the same file.
public struct StructuredEpisode: Equatable, Sendable {
    public var title: String
    public var showTitle: String?
    public var audioURL: String
    public var publishedAt: String?
    /// Apple Podcasts episode links on the page (`?i=`), in page order, at most two.
    public var appleEpisodeURLs: [URL]
    /// The episode's own picture from its schema.org `image` (a link, an `ImageObject`, or a list of either), resolved
    /// against the page; nil when it names none (#6025).
    public var imageURL: String?

    public init?(html: String, pageURL: URL) {
        guard let episode = Self.jsonLDObjects(in: html).lazy.compactMap({ Self.podcastEpisode(in: $0) }).first,
              let rawAudio = Self.audioURL(of: episode),
              let audio = URL(string: rawAudio, relativeTo: pageURL)?.absoluteURL,
              ["http", "https"].contains(audio.scheme?.lowercased() ?? "") else { return nil }
        let name = (episode["name"] as? String ?? episode["headline"] as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        title = name.isEmpty ? (pageURL.host ?? "Episode") : name
        showTitle = (episode["partOfSeries"] as? [String: Any])?["name"] as? String
        audioURL = audio.absoluteString
        publishedAt = episode["datePublished"] as? String
        appleEpisodeURLs = Array(Self.appleEpisodeLinks(in: html).prefix(2))
        imageURL = Self.imageURL(of: episode, pageURL: pageURL)
    }

    /// Whether a resolution through another link plays this page's own file.
    func isSameFile(as result: LinkResolutionResult) -> Bool {
        result.status == .playable
            && PodcastEnclosureIdentity.sameFile(result.selectedCandidate?.audioURL, audioURL)
    }

    /// The page as the episode. Its picture is the schema.org episode's `image`, else the page's `og:image`
    /// (`pageImageURL`), as the player-metadata page takes it (#6025, audit on fdbdf0c): with no picture, an audio row
    /// draws the tile, since a site icon never stands in for audio.
    func candidate(pageURL: URL, pageImageURL: String? = nil) -> LinkResolutionCandidate {
        let pageImage = pageImageURL.flatMap { URL(string: $0, relativeTo: pageURL)?.absoluteURL.absoluteString }
        return LinkResolutionCandidate(
            sourceLink: SourceLink(url: pageURL.absoluteString, provider: "episode_page", title: title, role: "episode_page"),
            title: title,
            showTitle: showTitle,
            publishedAt: publishedAt,
            audioURL: audioURL,
            confidence: 0.9,
            itemImageURL: [imageURL, pageImage].lazy.compactMap(LinkResolutionCandidate.httpsLink).first
        )
    }

    // MARK: Reading the page

    static func jsonLDObjects(in html: String) -> [Any] {
        let pattern = #"<script\b[^>]*\btype\s*=\s*["']application/ld\+json["'][^>]*>(.*?)</script>"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else { return [] }
        let range = NSRange(html.startIndex..<html.endIndex, in: html)
        return regex.matches(in: html, range: range).compactMap { match in
            guard let body = Range(match.range(at: 1), in: html), html[body].utf8.count <= 512_000 else { return nil }
            return try? JSONSerialization.jsonObject(with: Data(html[body].utf8))
        }
    }

    /// The first object typed PodcastEpisode, searching `@graph` lists and nesting a few levels deep.
    static func podcastEpisode(in value: Any, depth: Int = 0) -> [String: Any]? {
        guard depth < 6 else { return nil }
        if let list = value as? [Any] {
            return list.lazy.compactMap { podcastEpisode(in: $0, depth: depth + 1) }.first
        }
        guard let object = value as? [String: Any] else { return nil }
        let types = (object["@type"] as? String).map { [$0] } ?? (object["@type"] as? [String]) ?? []
        if types.contains("PodcastEpisode") { return object }
        if let graph = object["@graph"] { return podcastEpisode(in: graph, depth: depth + 1) }
        return nil
    }

    static func imageURL(of episode: [String: Any], pageURL: URL) -> String? {
        let image = episode["image"]
        let values = (image as? [Any]) ?? [image as Any]
        for value in values {
            let raw = (value as? String) ?? ((value as? [String: Any]).flatMap { ($0["contentUrl"] ?? $0["url"]) as? String })
            if let raw, let link = LinkResolutionCandidate.httpsLink(URL(string: raw, relativeTo: pageURL)?.absoluteURL.absoluteString) {
                return link
            }
        }
        return nil
    }

    static func audioURL(of episode: [String: Any]) -> String? {
        for key in ["associatedMedia", "audio"] {
            let media = episode[key]
            let objects = (media as? [[String: Any]]) ?? (media as? [String: Any]).map { [$0] } ?? []
            if let url = objects.lazy.compactMap({ ($0["contentUrl"] ?? $0["url"]) as? String }).first { return url }
            if let url = media as? String { return url }
        }
        return nil
    }

    static func appleEpisodeLinks(in html: String) -> [URL] {
        let pattern = #"https://podcasts\.apple\.com/[^"'\s<>]+"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(html.startIndex..<html.endIndex, in: html)
        var found: [URL] = []
        for match in regex.matches(in: html, range: range) {
            guard let value = Range(match.range, in: html) else { continue }
            let raw = String(html[value]).replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&#038;", with: "&")
            guard let url = URL(string: raw),
                  URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains(where: { $0.name == "i" }) == true,
                  !found.contains(url) else { continue }
            found.append(url)
        }
        return found
    }
}
