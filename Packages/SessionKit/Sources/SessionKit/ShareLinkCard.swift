import Foundation

/// The words on the card Messages draws for a share link (#5625).
///
/// A link is sealed (#805), so the server's own preview is one generic card for every link (#5271). Messages can take a
/// card from the sender's phone instead (`LPLinkMetadata`, #805 default 4), and the phone knows the episode. This type
/// holds the card's words: the title line Messages shows under the picture, and the words drawn on the picture. The
/// card goes only inside the sender's message; nothing here reaches our server.
///
/// What the picture must do (owner, 2026-12-04, "make a friend want to tap"): say what the item is in full (title
/// wrapped, never cut to a few words, and the show), say who left something on it and how much, and say what tapping
/// gets: "Cole said: “" and a line that promises their words and, when there is one, their voice. It quotes no
/// Margin: the hook is the sender's name and an opening quote, and the picture draws dots after it that run off the
/// card's edge (#5809), so the card adds nothing the old card didn't carry.
public struct ShareLinkCard: Equatable, Sendable {
    /// The item's own title, wrapped in full on the picture.
    public var itemTitle: String
    /// The show or publication, when it has one that differs from the title.
    public var show: String?
    /// "<episode> · <show>", or the item's title alone: the line Messages shows under the picture.
    public var title: String
    /// "1 Margin from Cole", "3 Margins from a friend".
    public var pill: String
    /// "Cole said:", or "Your friend said:" when the packet has no sender name. The picture follows it with "“" and dots.
    public var hook: String
    /// What tapping gets: "Tap to read it and hear Cole's voice." or "Tap to read what Cole wrote."
    public var promise: String

    /// A name longer than this is cut, so the pill stays one line on the picture.
    public static let maximumNameCharacters = 24

    public init(itemTitle: String, show: String? = nil, title: String, pill: String, hook: String = "Your friend said:",
                promise: String = "Tap to read what your friend wrote.") {
        self.itemTitle = itemTitle
        self.show = show
        self.title = title
        self.pill = pill
        self.hook = hook
        self.promise = promise
    }

    /// The card for a link's preview. `marginCount` is every Margin in the packet (the preview may hold fewer when they
    /// don't fit 16 KB); `voiceCount` is how many of them are the sender's own voice; `senderName` is the packet's
    /// sender label, nil or blank when the sender gave none.
    public static func make(preview: ShareLinkPreview, marginCount: Int, voiceCount: Int = 0, senderName: String?) -> ShareLinkCard {
        let itemTitle = collapsed(preview.source.title)
        let shownTitle = itemTitle.isEmpty ? "Shared Margins" : itemTitle
        let show = preview.source.show.map(collapsed).flatMap {
            $0.isEmpty || $0.caseInsensitiveCompare(shownTitle) == .orderedSame ? nil : $0
        }
        let title = show.map { "\(shownTitle) · \($0)" } ?? shownTitle
        let name = shownName(senderName)
        return ShareLinkCard(
            itemTitle: shownTitle,
            show: show,
            title: title,
            pill: pill(count: marginCount, senderName: senderName),
            hook: "\(name ?? "Your friend") said:",
            promise: promise(count: marginCount, voiceCount: voiceCount, senderName: senderName)
        )
    }

    /// "1 Margin from Cole"; a count below one reads as one, since a link is made only with a Margin to say.
    public static func pill(count: Int, senderName: String?) -> String {
        let n = max(count, 1)
        return "\(n) \(n == 1 ? "Margin" : "Margins") from \(shownName(senderName) ?? "a friend")"
    }

    /// What tapping the link gets. Every Margin has words (a voice note carries its transcript), so reading is always
    /// promised; the voice only when at least one Margin is the sender's own voice.
    public static func promise(count: Int, voiceCount: Int, senderName: String?) -> String {
        let name = shownName(senderName)
        guard voiceCount > 0 else { return "Tap to read what \(name ?? "your friend") wrote." }
        let them = max(count, 1) == 1 ? "it" : "them"
        let voice = name.map { "\($0)’s voice" } ?? "their voice"
        return "Tap to read \(them) and hear \(voice)."
    }

    /// The sender's name as the card shows it: collapsed, cut to one line, nil when blank.
    static func shownName(_ senderName: String?) -> String? {
        senderName.map(collapsed).flatMap { $0.isEmpty ? nil : cut($0) }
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
