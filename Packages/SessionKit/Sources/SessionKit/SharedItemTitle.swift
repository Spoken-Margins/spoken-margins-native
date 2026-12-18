import Foundation

/// The item title a `.spokenmargins` packet carries. The packet reader, in this build and in every shipped build,
/// accepts a title of 1 to 500 Characters that is not blank (`validateItem`), so a Library title past that (a web page
/// whose `<title>` holds a whole post, a PDF with a long metadata title) made the whole export fail.
///
/// A packet's title also takes part in matching on the receiving side: two editions of one podcast episode, a private
/// feed's episode, and the feed and search lookups compare titles. So the receiver puts its own titles through
/// `bounded(_:)` before comparing them with a packet's, and a cut title still matches the listener's own full copy.
public enum SharedItemTitle {
    /// The longest title a packet may carry. Readers count it four ways: Swift (this build and every shipped build) and
    /// the Python tools count Characters, the web reader counts the browser's grapheme clusters (`Intl.Segmenter`, whose
    /// Unicode version varies), and the JSON schema counts code points. A title of at most 500 Unicode scalars is at most
    /// 500 of every one of them, so the cut is measured in scalars.
    public static let maximumScalars = 500
    /// What a packet calls an item whose title is blank.
    public static let untitled = "Untitled"

    /// A title as it is compared with a packet's: unchanged when it is at most 500 Unicode scalars; otherwise, with outer
    /// whitespace removed, the longest run of whole Characters from its start that is at most 500 scalars (so an accent,
    /// a combining mark, a conjunct or an emoji is never split), trimmed again. Blank stays blank, so two untitled items
    /// never match by title.
    public static func bounded(_ title: String) -> String {
        guard title.unicodeScalars.count > maximumScalars else { return title }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.unicodeScalars.count > maximumScalars else { return trimmed }
        var scalars = 0
        var end = trimmed.startIndex
        for character in trimmed {
            let next = scalars + character.unicodeScalars.count
            guard next <= maximumScalars else { break }
            scalars = next
            end = trimmed.index(after: end)
        }
        return String(trimmed[..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The title a packet carries: `bounded(_:)`, or `untitled` when that is blank, so every packet passes the reader.
    public static func packetTitle(_ title: String) -> String {
        let value = bounded(title)
        return value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? untitled : value
    }
}
