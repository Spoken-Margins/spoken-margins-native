import Foundation

/// ▶ on a row of a friend's item the listener hasn't started (#5704). The arrival preview is decided on the open item,
/// by the item page's own condition (`MarginsArrivalPreview.shows`, asked by the app's `arrivalPreviewDue`), so a row
/// can't decide it. This only picks the rows worth opening to ask: a friend's Margin is there and the row shows no
/// place. It is loose on purpose. An item it lets through that then isn't due costs one open before the row's own
/// action runs; one it stopped wrongly would skip the preview, so it must say yes wherever the preview could show.
public enum FriendArrivalRowStart {
    public static func mightArrive(row: LibraryItemRow) -> Bool {
        guard row.sharedMargins.total > 0 else { return false }
        guard row.hasContinuationSession else { return true }
        return (row.continuationMediaTimeMs ?? 0) == 0 && (row.continuationProgressPercent ?? 0) == 0
    }

    /// The row's ▶ hint while its blue dot shows (`new > 0`): the dot in words, "Ada's new Margins are waiting.". It
    /// promises nothing about what ▶ does, so it holds whether or not the preview then shows. The tally's senders are
    /// everyone with a Margin on the item, not only those with new ones, so a name is given only when one friend sent
    /// them all; two names could credit the new Margins to the wrong friend.
    public static func playHint(_ tally: SharedMarginTally) -> String? {
        guard tally.new > 0 else { return nil }
        switch tally.senders.count {
        case 0, 1:
            let name = tally.senders.first?.name ?? ""
            return name.isEmpty ? "A friend's new Margins are waiting." : "\(name)'s new Margins are waiting."
        default: return "Friends' new Margins are waiting."
        }
    }
}
