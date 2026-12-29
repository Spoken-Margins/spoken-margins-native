import Foundation

/// The playback screen's Margins tab, worded for the listener who has been sent Margins on this item (#3059). It counts
/// a friend's Margins as `FriendMargins` does, the same rows the pane's "4 from Ada" counts (#5706).
/// Received Margins already sit in place on that tab, but nothing told a friend that was where to look. A count
/// in the label does, in words and a number, so it never rests on colour alone and adds no new control.
public enum PlaybackMarginsTabLabel {
    /// Above this the tab says "99+": the exact count is the tab's job, not the label's.
    public static let displayCap = 99

    /// The number alone, for the icon-only tab at accessibility text sizes. Nil when nothing was received.
    public static func countText(receivedCount: Int) -> String? {
        guard receivedCount > 0 else { return nil }
        return receivedCount > displayCap ? "\(displayCap)+" : String(receivedCount)
    }

    /// What the tab shows. Plain "Margins" when nothing was received.
    public static func title(receivedCount: Int) -> String {
        guard let count = countText(receivedCount: receivedCount) else { return "Margins" }
        return "Margins \(count)"
    }

    /// What VoiceOver reads: the tab name, then how many a friend sent and whose, spelled out and uncapped, with whole
    /// names: "Margins, 4 from Ada" (#5706). The tab draws only a friends glyph, so the words say whose.
    /// A due link note is said after them: the "1 note" tag on the tab is hidden from VoiceOver (#7057).
    public static func accessibilityLabel(friends: FriendMargins, linkNoteDue: Bool = false) -> String {
        let label = friends.count > 0 ? "Margins, \(friends.count) from \(friends.whoSpoken)" : "Margins"
        return linkNoteDue ? label + ", link note due" : label
    }

    /// What a long press shows at accessibility sizes, where the tab is icons only: "Margins · 4 from Ada".
    public static func largeContentTitle(friends: FriendMargins, linkNoteDue: Bool = false) -> String {
        let title = countText(receivedCount: friends.count).map { "Margins · \($0) from \(friends.who)" } ?? "Margins"
        return linkNoteDue ? title + " · link note due" : title
    }
}
