import Foundation

/// What the player's Margins pane draws above its rows (#5623 Design, #5775).
///
/// On its side the pane repeated the item's title, which the controls column already shows; "Margins: 0" sat beside an
/// empty pane that told the listener to use "the controls below" while they were to the left; and at accessibility5 the
/// Autoplay menu under the count pushed the first Margin out of a landscape pane. This only decides; the app draws
/// (`PlaybackMarginsView`).
public struct MarginsPaneHeader: Equatable, Sendable {
    /// Where the Autoplay menu goes. It shows only when a friend's Margin is on the item, as the Now tab's switch does.
    public enum Autoplay: Equatable, Sendable {
        case hidden
        /// Beside the count, at its end.
        case countLine
        /// At the end of the list, above All Margins and export, so the first Margin stays in a short pane.
        case listEnd
    }

    /// The item's title over the filter: not when the split's column already names the item, and not at accessibility
    /// sizes, where it took three lines (#5803, #5775).
    public var showsTitle: Bool
    /// "2 Margins", counting what the filter shows; nil when the item has no Margins at all. Always under the filter, at
    /// every size, so "0 Margins" reads above "No Margins in this filter." (audit on 12a86c7). At accessibility sizes the
    /// app caps its words as it caps the filter's, so it no longer pushes the first Margin out of a short pane.
    public var count: String?
    /// Beside the count, whose of the shown Margins a friend sent: "4 from Ada" (#5706). Nil with no friend's Margin shown.
    public var from: From?
    public var autoplay: Autoplay
    /// The outline of a Margin in place of the list: the item has no Margins yet.
    public var showsEmptyOutline: Bool
    /// "No Margins in this filter.": the item has Margins, but the filter shows none.
    public var showsFilterEmptyLine: Bool

    /// The friends part of the count line (#5706 Design): the friend rows among the rows the filter shows, so the pane's
    /// "6 Margins" says what the tab's 4 is. "from Ada" when every shown Margin is a friend's.
    public struct From: Equatable, Sendable {
        /// "4 from Ada", "4 from Ada and Sam", "from Ada".
        public var words: String
        /// The same for a line too narrow for two names: "4 from 2 friends".
        public var shortWords: String
        /// The last resort beside Autoplay on a small phone, where even "6 from 2 friends" was cut (hosted look on an
        /// iPhone SE width): the number alone after the friends glyph, as the tab draws it. Only for two or more friends;
        /// one friend's long name is cut instead, and the rows below name everyone. When every shown Margin is a friend's
        /// (Shared), the number would repeat the count beside it, so it reads "2 friends" (audit on f7f8619).
        public var tightWords: String
        /// What VoiceOver reads, with whole names: "4 from Ada and Sam".
        public var spoken: String

        public init?(friends: FriendMargins, shownCount: Int) {
            guard friends.count > 0 else { return nil }
            let allShown = friends.count >= shownCount
            let lead = allShown ? "from" : "\(friends.count) from"
            words = "\(lead) \(friends.who)"
            shortWords = "\(lead) \(friends.whoShort)"
            tightWords = friends.senders.count < 2
                ? shortWords : (allShown ? "\(friends.senders.count) friends" : String(friends.count))
            spoken = "\(lead) \(friends.whoSpoken)"
        }
    }

    public var fromWords: String? { from?.words }

    public static let filterEmptyLine = "No Margins in this filter."
    /// The empty outline's one line. It points nowhere, so it is true upright and on its side.
    public static let emptyOutlineLine = "Your Margins land here, at their moment."
    /// What VoiceOver reads for the empty outline, as one element.
    public static let emptyOutlineSpoken = "No Margins yet. Use Add a Margin or Write a Margin as you listen."

    public static func decide(
        totalCount: Int, shownCount: Int, shownFriends: FriendMargins, hasFriendsMargins: Bool, columnNamesItem: Bool,
        isAccessibilitySize: Bool
    ) -> MarginsPaneHeader {
        let hasMargins = totalCount > 0
        let autoplay: Autoplay = !hasFriendsMargins ? .hidden : (isAccessibilitySize ? .listEnd : .countLine)
        return MarginsPaneHeader(
            showsTitle: !columnNamesItem && !isAccessibilitySize,
            count: hasMargins ? countWords(max(shownCount, 0)) : nil,
            from: hasMargins ? From(friends: shownFriends, shownCount: shownCount) : nil,
            autoplay: autoplay,
            showsEmptyOutline: !hasMargins,
            showsFilterEmptyLine: hasMargins && shownCount <= 0)
    }

    /// The header for the pane's threads and the ones its filter shows: what `PlaybackMarginsView` draws, so the host tests
    /// read the same numbers (#5706).
    public static func decide(
        threads: [MarginsTabList.Thread], shown: [MarginsTabList.Thread], columnNamesItem: Bool, isAccessibilitySize: Bool
    ) -> MarginsPaneHeader {
        let shownRows = shown.flatMap { $0.entries.map(\.row) }
        return decide(
            totalCount: threads.reduce(0) { $0 + $1.entries.count }, shownCount: shownRows.count,
            shownFriends: MarginsTabList.friendMargins(shownRows),
            hasFriendsMargins: threads.contains { $0.entries.contains { !$0.row.isYours } },
            columnNamesItem: columnNamesItem, isAccessibilitySize: isAccessibilitySize)
    }

    /// "1 Margin", "2 Margins", "0 Margins".
    public static func countWords(_ count: Int) -> String {
        count == 1 ? "1 Margin" : "\(count) Margins"
    }
}
