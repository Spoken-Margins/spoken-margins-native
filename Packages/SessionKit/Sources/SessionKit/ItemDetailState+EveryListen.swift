import Foundation

extension ItemDetailState {
    /// The listener's active Margins on this item from every listen (#5533): the open listen's fresh copies first, then
    /// every earlier listen's stored rows, keyed by `sessionScopedId` (#5133). The item screen's Margins pill, Review
    /// Margins and the heading list's loading fallback count this, as the Library row, Share and the Margins tab do.
    /// A Margin saved, starred, deleted or restored in place is read from `interjections` before the next reload, and a
    /// hand-built state that sets only `interjections` still counts (#4910).
    public var everyListenOwnMargins: [Interjection] {
        SharedMarginReview.ownMargins(itemId: id, openItem: interjections, rows: itemOwnMargins)
            .filter { $0.status == "active" }
    }
}
