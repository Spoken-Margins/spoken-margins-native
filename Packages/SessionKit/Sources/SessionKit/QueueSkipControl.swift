import Foundation

/// The playback dock's "Next in queue" control (#5357). The chapter row offers the queue only in its forward slot on an
/// item's last stretch (#3914), so on a long post the queue was out of reach until its last section, and on an item
/// with no Skim row it was never offered. The dock's bottom controls row carries this control instead, on every chapter
/// and on every item kind: it doesn't depend on chapters, Skim or a Listening Map.
public enum QueueSkipControl {
    public enum State: Equatable, Sendable {
        /// Nothing is queued that could start (an empty queue, only deleted items, a Skim summary playing, or the item
        /// has finished and the queue is advancing by itself). The row is then exactly as it was before the control.
        case hidden
        /// A queued item is waiting: a tap starts it through the queue's own path.
        case enabled
        /// A queued item is waiting but navigation is locked by a recording or imported commentary: drawn dimmed.
        case disabled
    }

    /// - Parameters:
    ///   - hasQueuedNext: the queue has an item the chapter row's "Next in queue" would start
    ///     (`chapterRowQueuedNextId != nil`), which already carries the Skim-summary and finished guards.
    ///   - navigationLocked: a recording or imported commentary locks navigation, as for the chapter row.
    public static func state(hasQueuedNext: Bool, navigationLocked: Bool) -> State {
        guard hasQueuedNext else { return .hidden }
        return navigationLocked ? .disabled : .enabled
    }
}
