/// A ▶ on a row of a friend's unstarted item, waiting for the item page to press Play (#5704). The row opened the item
/// because its page's own condition said the arrival preview is due; the page presses Play once it has read the
/// listener's own links, so the preview's starts can send "Opened" (#5275). One-shot and keyed by the open's
/// generation: the page takes it once, and any later open, Home or a Margin's moment makes it stale, so a page shown
/// for the same item by another route (an import, a later tap) never presses anything.
struct ItemPlayIntent {
    private var pending: (itemId: String, generation: Int)?

    mutating func arm(itemId: String, generation: Int) { pending = (itemId, generation) }

    mutating func cancel() { pending = nil }

    /// Whether the page showing `itemId` should press Play now: the row's open is still the current one. Clears the
    /// intent either way.
    mutating func take(itemId: String, isCurrentOpen: (Int) -> Bool) -> Bool {
        defer { pending = nil }
        guard let pending, pending.itemId == itemId else { return false }
        return isCurrentOpen(pending.generation)
    }
}
