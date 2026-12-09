import Foundation

/// What the player's Margins pane draws above its rows (#5623 Design, #5775).
///
/// On its side the pane repeated the item's title, which the controls column already shows; "Margins: 0" sat beside an
/// empty pane that told the listener to use "the controls below" while they were to the left; and at accessibility5 the
/// Autoplay menu and the count's line pushed the first Margin out of a landscape pane. This only decides; the app draws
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
    /// "2 Margins", counting what the filter shows; nil when the item has no Margins at all.
    public var count: String?
    /// The count at the end of the list, beside Autoplay, instead of under the filter. At accessibility sizes its own
    /// line left the first Margin's row past a landscape pane and an iPhone SE's list (branch-t3 on e2e7ea8).
    public var countAtListEnd: Bool
    public var autoplay: Autoplay
    /// The outline of a Margin in place of the list: the item has no Margins yet.
    public var showsEmptyOutline: Bool
    /// "No Margins in this filter.": the item has Margins, but the filter shows none.
    public var showsFilterEmptyLine: Bool

    public static let filterEmptyLine = "No Margins in this filter."
    /// The empty outline's one line. It points nowhere, so it is true upright and on its side.
    public static let emptyOutlineLine = "Your Margins land here, at their moment."
    /// What VoiceOver reads for the empty outline, as one element.
    public static let emptyOutlineSpoken = "No Margins yet. Use Add a Margin or Write a Margin as you listen."

    public static func decide(
        totalCount: Int, shownCount: Int, hasFriendsMargins: Bool, columnNamesItem: Bool, isAccessibilitySize: Bool
    ) -> MarginsPaneHeader {
        let hasMargins = totalCount > 0
        let autoplay: Autoplay = !hasFriendsMargins ? .hidden : (isAccessibilitySize ? .listEnd : .countLine)
        return MarginsPaneHeader(
            showsTitle: !columnNamesItem && !isAccessibilitySize,
            count: hasMargins ? countWords(max(shownCount, 0)) : nil,
            countAtListEnd: hasMargins && isAccessibilitySize,
            autoplay: autoplay,
            showsEmptyOutline: !hasMargins,
            showsFilterEmptyLine: hasMargins && shownCount <= 0)
    }

    /// "1 Margin", "2 Margins", "0 Margins".
    public static func countWords(_ count: Int) -> String {
        count == 1 ? "1 Margin" : "\(count) Margins"
    }
}
