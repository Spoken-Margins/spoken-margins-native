import Foundation

/// What the Library's "Continue" card offers: the item the listener was in, else the one they heard most recently.
public enum LibraryPresentation {
    public static let continuationSuggestionCutoffPercent = 99

    public static func continueItem(in rows: [LibraryItemRow], activeItemId: String?) -> LibraryItemRow? {
        if let activeItemId,
           let active = rows.first(where: {
               $0.id == activeItemId
                   && !$0.isCompleted
                   && $0.hasContinuationSession
                   && ($0.continuationProgressPercent ?? 0) < continuationSuggestionCutoffPercent
           }) {
            return active
        }

        return rows
            .filter {
                !$0.isCompleted && $0.hasContinuationSession
                    && ($0.continuationProgressPercent ?? 0) > 0
                    && ($0.continuationProgressPercent ?? 0) < continuationSuggestionCutoffPercent
            }
            .sorted {
                let lhs = $0.lastListenedAt ?? .distantPast
                let rhs = $1.lastListenedAt ?? .distantPast
                return lhs == rhs ? $0.id < $1.id : lhs > rhs
            }
            .first
    }
}

/// Which item the Library's Continue row stands for while the Library is on screen (#6129).
///
/// The Continue row sits at the top. When the item it stood for left the list (the listener deleted it), the rule in
/// `LibraryPresentation.continueItem` picks another in-progress item, and that item used to jump to the top in the same
/// update that removed the deleted row. A swipe's delete plus a move to the top in one update aborted the app inside
/// UIKit's list (`UICollectionView` "Invalid number of items in section", Build 39, 2026-12-10), and it also slid another
/// row under the listener's finger. So once the shown item leaves, the slot stays empty while the Library stays on
/// screen: only an item the listener starts takes it, and the next appearance picks again.
public struct LibraryContinueSlot: Equatable, Sendable {
    /// The item the Continue row shows, nil for none.
    public private(set) var shownID: String?
    private var heldEmpty = false

    public init() {}

    /// The Library appeared: show what the rule picks.
    public mutating func appeared(candidate: String?) {
        shownID = candidate
        heldEmpty = false
    }

    /// The rows, the rule's pick or the playing item changed while the Library is on screen.
    public mutating func update(candidate: String?, activeItemID: String?, rowIDs: Set<String>) {
        if let shown = shownID, !rowIDs.contains(shown) {
            shownID = nil
            heldEmpty = true
            return
        }
        if heldEmpty {
            guard let candidate, candidate == activeItemID else { return }
            heldEmpty = false
        }
        shownID = candidate
    }
}
