import Foundation

/// The words on the card Messages draws for a share link (#5625).
///
/// A link is sealed (#805), so the server's own preview is one generic card for every link (#5271). Messages can take a
/// card from the sender's phone instead (`LPLinkMetadata`, #805 default 4), and the phone knows the episode. This type
/// holds the card's words: the title line Messages shows under the picture, and the pill drawn on the picture that says
/// a friend left Margins on it. The card goes only inside the sender's message; nothing here reaches our server.
public struct ShareLinkCard: Equatable, Sendable {
    /// The item's own title, for the tile drawn when the item has no artwork.
    public var itemTitle: String
    /// "<episode> · <show>", or the item's title alone.
    public var title: String
    /// "1 Margin from Cole", "3 Margins from a friend".
    public var pill: String

    /// A name longer than this is cut, so the pill stays one line on the picture.
    public static let maximumNameCharacters = 24

    public init(itemTitle: String, title: String, pill: String) {
        self.itemTitle = itemTitle
        self.title = title
        self.pill = pill
    }

    /// The card for a link's preview. `marginCount` is every Margin in the packet (the preview may hold fewer when they
    /// don't fit 16 KB); `senderName` is the packet's sender label, nil or blank when the sender gave none.
    public static func make(preview: ShareLinkPreview, marginCount: Int, senderName: String?) -> ShareLinkCard {
        let itemTitle = collapsed(preview.source.title)
        let show = preview.source.show.map(collapsed).flatMap { $0.isEmpty ? nil : $0 }
        let shownTitle = itemTitle.isEmpty ? "Shared Margins" : itemTitle
        let title: String
        if let show, show.caseInsensitiveCompare(shownTitle) != .orderedSame {
            title = "\(shownTitle) · \(show)"
        } else {
            title = shownTitle
        }
        return ShareLinkCard(itemTitle: shownTitle, title: title, pill: pill(count: marginCount, senderName: senderName))
    }

    /// "1 Margin from Cole"; a count below one reads as one, since a link is made only with a Margin to say.
    public static func pill(count: Int, senderName: String?) -> String {
        let n = max(count, 1)
        let who = senderName.map(collapsed).flatMap { $0.isEmpty ? nil : cut($0) } ?? "a friend"
        return "\(n) \(n == 1 ? "Margin" : "Margins") from \(who)"
    }

    /// Runs of whitespace and line breaks become one space, and the ends are trimmed.
    static func collapsed(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
    }

    private static func cut(_ name: String) -> String {
        guard name.count > maximumNameCharacters else { return name }
        let kept = name.prefix(maximumNameCharacters - 1).trimmingCharacters(in: .whitespaces)
        return kept + "…"
    }
}
