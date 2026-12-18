import Foundation

/// A followed article's feed body keeps its web links as Markdown links (#6382), so the importer stores them for Timeline.
/// Anything that shows or counts the body (a preview, the word count that tells a full post from a teaser) reads the
/// words alone, as it did before the links were kept.
public enum FeedBodyMarkdown {
    /// `body` with each `[words](address)` link written as its words.
    public static func plainText(_ body: String) -> String {
        guard body.contains("](") else { return body }
        let whole = NSRange(body.startIndex..., in: body)
        return link.stringByReplacingMatches(in: body, range: whole, withTemplate: "$1")
    }

    /// Whether `body` holds a link the feed reader kept: the importer then reads it as Markdown, which drops the address.
    public static func hasLinks(_ body: String) -> Bool {
        body.contains("](") && link.firstMatch(in: body, range: NSRange(body.startIndex..., in: body)) != nil
    }

    /// The feed reader writes an address with no whitespace or parentheses (`FeedArticleBodyText`).
    private static let link = try! NSRegularExpression(pattern: #"(?<!!)\[([^\]\[]+)\]\(https?://[^()\s]+\)"#)
}
