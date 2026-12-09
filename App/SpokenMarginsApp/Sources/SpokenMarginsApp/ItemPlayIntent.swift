/// A ▶ on a row of a friend's unstarted item, waiting for the item page to press Play (#5704). The row opened the item
/// because its page's own condition said the arrival preview is due; the page presses Play once it has read the
/// listener's own links, so the preview's starts can send "Opened" (#5275). One-shot: the page takes it once, and any
/// other open of an item drops it, so a later plain tap on the same item never presses anything.
struct ItemPlayIntent {
    private var itemId: String?

    mutating func arm(itemId: String) { self.itemId = itemId }

    mutating func cancel() { itemId = nil }

    /// Whether the page showing `itemId` should press Play now. Clears the intent either way.
    mutating func take(itemId: String) -> Bool {
        defer { self.itemId = nil }
        return self.itemId == itemId
    }
}
