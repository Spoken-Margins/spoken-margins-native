import Foundation
import SessionKit

/// Finds a Substack episode's transcript when the item didn't come from the show's podcast feed.
///
/// A Substack publication has two feeds. Its podcast feed (`api.substack.com/feed/podcast/<publication>.rss`) names a
/// `podcast:transcript` for each episode; its post feed (`/feed`), which a post page links and Following reads, carries
/// the same audio with no transcript. So an episode added from its post link had chapters and no transcript. Both
/// feeds' audio addresses name the post (`/feed/podcast/<post>/…`), which is how one is matched to the other.
public enum SubstackPodcastTranscript {
    /// The post a Substack episode's audio address names, nil for any other address. A show may put a download counter
    /// in front (`pscrb.fm/rss/p/api.substack.com/feed/podcast/…`, as Lenny's Podcast does).
    public static func postId(audioURL: String?) -> String? {
        guard let audioURL, let url = URL(string: audioURL), url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased() else { return nil }
        // "<host>", …, "api.substack.com", "feed", "podcast", "<post>", "<hash>.mp3"
        let parts = [host] + url.pathComponents.filter { $0 != "/" }
        let tail = Array(parts.suffix(5))
        guard tail.count == 5, tail[0].lowercased() == "api.substack.com", tail[1] == "feed", tail[2] == "podcast",
              isNumber(tail[3]) else { return nil }
        return tail[3]
    }

    /// The page to read and the post to look for, when a Substack episode in the Library has no transcript. The page
    /// rules are the episode page's own (`EpisodePageReader.pageToRead`): never a private feed's episode, never a link
    /// holding a secret.
    public static func lookup(for item: LibraryItemSummary) -> (page: URL, postId: String)? {
        guard let postId = postId(audioURL: item.media?.url),
              let page = EpisodePageReader.pageToRead(for: item, hasChapters: true) else { return nil }
        return (page, postId)
    }

    /// The podcast feeds that may hold the post a Substack page is about, the likeliest first: a publication with
    /// several shows gives each section its own feed (How I AI inside Lenny's Newsletter), and the main feed has the
    /// rest. Empty for a page that names no publication. A wrong guess costs one read and matches no post.
    public static func feedURLs(pageHTML: String, postId: String) -> [URL] {
        guard isNumber(postId), let publication = number(after: "publication_id", in: pageHTML[...]) else { return [] }
        let main = "https://api.substack.com/feed/podcast/\(publication)"
        var feeds: [String] = []
        // The post's own data: the section it names, within the same stretch as its id.
        var rest = pageHTML[...]
        while let found = rest.range(of: #"\\*"id\\*"\s*:\s*"# + postId + #"(?![0-9])"#, options: .regularExpression) {
            rest = rest[found.upperBound...]
            if let section = number(after: "section_id", in: rest.prefix(3_000)) {
                feeds.append("\(main)/s/\(section).rss")
                break
            }
        }
        feeds.append("\(main).rss")
        return feeds.compactMap(URL.init(string:))
    }

    /// The first number the page's data gives `key`. It writes JSON, often inside a JavaScript string
    /// (`\\"publication_id\\":69345`).
    private static func number(after key: String, in text: Substring) -> String? {
        let pattern = key + #"\\*"\s*:\s*[0-9]{1,12}"#
        guard let match = text.range(of: pattern, options: .regularExpression) else { return nil }
        return String(text[match].reversed().prefix { $0.isNumber }.reversed())
    }

    /// The transcript links the podcast feed gives the episode that plays `postId`'s audio.
    public static func transcriptLinks(feedData: Data, postId: String) -> [SourceTranscriptLink] {
        // A long-running show holds more episodes than a followed feed keeps.
        let parser = FeedParser(limits: FeedParserLimits(maximumEntries: 2_000))
        guard let feed = try? parser.parse(data: feedData) else { return [] }
        return feed.items.first { Self.postId(audioURL: $0.enclosureURL) == postId }?.transcriptLinks ?? []
    }

    private static func isNumber(_ value: String) -> Bool {
        !value.isEmpty && value.allSatisfy { $0.isASCII && $0.isNumber }
    }
}
