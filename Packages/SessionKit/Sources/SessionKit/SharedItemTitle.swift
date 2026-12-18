import Foundation

/// The item title a `.spokenmargins` packet carries. The packet reader, in this build and in every shipped build,
/// accepts a title of 1 to 500 Characters that is not blank (`validateItem`), so a Library title past that (a web page
/// whose `<title>` holds a whole post, a PDF with a long metadata title) made the whole export fail.
///
/// A packet's title also takes part in matching on the receiving side: two editions of one podcast episode, a private
/// feed's episode, and the feed and search lookups compare titles. So the receiver puts its own titles through
/// `bounded(_:)` before comparing them with a packet's, and a cut title still matches the listener's own full copy.
public enum SharedItemTitle {
    /// The longest title the packet reader accepts, in Characters.
    public static let maximumCharacters = 500
    /// What a packet calls an item whose title is blank.
    public static let untitled = "Untitled"

    /// A title as it is compared with a packet's: unchanged when it fits; past the limit, its first 500 Characters
    /// (whole Characters, so an accent, a combining mark or an emoji is never split), with outer whitespace removed
    /// before and after the cut. Blank stays blank, so two untitled items never match by title.
    public static func bounded(_ title: String) -> String {
        guard title.count > maximumCharacters else { return title }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > maximumCharacters else { return trimmed }
        return String(trimmed.prefix(maximumCharacters)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The title a packet carries: `bounded(_:)`, or `untitled` when that is blank, so every packet passes the reader.
    public static func packetTitle(_ title: String) -> String {
        let value = bounded(title)
        return value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? untitled : value
    }
}
