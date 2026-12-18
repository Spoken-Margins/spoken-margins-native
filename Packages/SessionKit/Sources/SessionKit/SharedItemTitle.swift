import Foundation

/// The item title a `.spokenmargins` packet carries, and how the receiving side compares a packet's title with its own.
///
/// The packet reader, in this build and in every shipped build, accepts a title of 1 to 500 Characters that is not blank
/// (`validateItem`), so a Library title past that (a web page whose `<title>` holds a whole post, a PDF with a long
/// metadata title) made the whole export fail. A title the reader already accepted is sent exactly as Build 29 sends it,
/// so older receivers keep every match they had; only a title no build could send before is cut.
///
/// A packet's title also takes part in matching on the receiving side: two editions of one podcast episode, a private
/// feed's episode, the feed and search lookups, and feed recovery compare titles. Each of them compares with
/// `agree(_:_:by:)`, so two titles that matched whole still match, and a cut title matches the listener's full one.
public enum SharedItemTitle {
    /// The most Characters a packet title may have, by every shipped reader's count.
    public static let maximumCharacters = 500
    /// The most Unicode scalars a cut title may have. A cut title of at most 500 scalars is also at most 500 by the
    /// schema's code points and by any browser's grapheme clusters (`Intl.Segmenter`, whose Unicode version varies).
    public static let maximumScalars = 500
    /// What a packet calls an item whose title is blank.
    public static let untitled = "Untitled"

    /// A title as a packet carries it, blank aside:
    /// 1. 500 or fewer Characters: unchanged, as every earlier build sends it, however many scalars it holds.
    /// 2. Longer: composed (NFC), each run of whitespace made one space, outer whitespace removed, then the longest run
    ///    of whole Characters from the start that is at most 500 scalars (an accent, conjunct or emoji is never split),
    ///    trimmed again. Composing and folding spaces first makes two copies of one title, one in NFD from a file name
    ///    and one in NFC from a feed, or one with doubled spaces, cut at the same word.
    ///
    /// It is idempotent: a cut title is at most 500 Characters, so it comes back unchanged.
    public static func bounded(_ title: String) -> String {
        guard title.count > maximumCharacters else { return title }
        let normal = title.precomposedStringWithCanonicalMapping
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        var scalars = 0
        var end = normal.startIndex
        for character in normal {
            let next = scalars + character.unicodeScalars.count
            guard next <= maximumScalars else { break }
            scalars = next
            end = normal.index(after: end)
        }
        return String(normal[..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The title a packet carries: `bounded(_:)`, or `untitled` when that is blank, so every packet passes the reader.
    public static func packetTitle(_ title: String) -> String {
        let value = bounded(title)
        return value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? untitled : value
    }

    /// Whether two titles name one item by `same`, the comparing site's own rule (its case, accent, punctuation and
    /// space folding): they agree whole, as before any title was cut, or after both are put through `bounded(_:)`.
    /// Whole keeps every earlier match, including long titles that differ only in punctuation or spacing; bounded lets
    /// a packet's cut title match the listener's full copy. Neither side's title is cut on its own.
    public static func agree(_ first: String, _ second: String, by same: (String, String) -> Bool) -> Bool {
        if same(first, second) { return true }
        let firstBounded = bounded(first)
        let secondBounded = bounded(second)
        guard firstBounded != first || secondBounded != second else { return false }
        return same(firstBounded, secondBounded)
    }
}
