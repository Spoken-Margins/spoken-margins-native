import Foundation

/// The items a listener lined up to play one after another (#1990). It holds item ids only, in order, and lives in its
/// own small file, not the database, so an older build still opens the database as it was.
public struct PlayQueue: Codable, Equatable, Sendable {
    public private(set) var itemIds: [String]

    public init(itemIds: [String] = []) {
        var seen = Set<String>()
        self.itemIds = itemIds.filter { seen.insert($0).inserted }
    }

    public var isEmpty: Bool { itemIds.isEmpty }
    public var count: Int { itemIds.count }
    public func contains(_ itemId: String) -> Bool { itemIds.contains(itemId) }

    /// Puts `itemId` first. An item already queued moves; it never appears twice.
    public mutating func playNext(_ itemId: String) {
        itemIds.removeAll { $0 == itemId }
        itemIds.insert(itemId, at: 0)
    }

    /// Puts `itemIds` first, in the order given (#3769, Play all). An item already queued moves forward to its place among
    /// them, one that appears twice in `itemIds` counts once, and everything else keeps its order behind them. Called twice
    /// with the same ids, it leaves the queue as it was.
    public mutating func playNext(contentsOf itemIds: some Sequence<String>) {
        var seen = Set<String>()
        let front = itemIds.filter { seen.insert($0).inserted }
        guard !front.isEmpty else { return }
        self.itemIds.removeAll { seen.contains($0) }
        self.itemIds.insert(contentsOf: front, at: 0)
    }

    /// Puts each of `itemIds` last, in the order given (#4720, Add to Queue). An item already queued keeps its place.
    /// Returns how many were added, for the banner's count.
    @discardableResult
    public mutating func append(contentsOf itemIds: some Sequence<String>) -> Int {
        let before = self.itemIds.count
        for itemId in itemIds { append(itemId) }
        return self.itemIds.count - before
    }

    /// Puts `itemId` last. An item already queued keeps its place.
    public mutating func append(_ itemId: String) {
        guard !itemIds.contains(itemId) else { return }
        itemIds.append(itemId)
    }

    public mutating func remove(_ itemId: String) {
        itemIds.removeAll { $0 == itemId }
    }

    /// Takes every one of `itemIds` out, as a permanent delete does for the items it removes (#4227). Order of the rest
    /// is kept.
    public mutating func removeAll(in itemIds: some Collection<String>) {
        let gone = Set(itemIds)
        guard !gone.isEmpty else { return }
        self.itemIds.removeAll { gone.contains($0) }
    }

    public mutating func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        let moving = source.compactMap { itemIds.indices.contains($0) ? itemIds[$0] : nil }
        let before = source.filter { $0 < destination }.count
        var rest = itemIds
        for index in source.sorted(by: >) where rest.indices.contains(index) { rest.remove(at: index) }
        rest.insert(contentsOf: moving, at: min(max(destination - before, 0), rest.count))
        itemIds = rest
    }

    public mutating func clear() {
        itemIds.removeAll()
    }

    /// Drops queued items that no longer exist. The queue screen does this before it reorders, so the rows it shows
    /// and the queue it edits are the same list.
    public mutating func prune(isAvailable: (String) -> Bool) {
        itemIds.removeAll { !isAvailable($0) }
    }

    /// The item `popNext(isAvailable:)` would take, without taking it (#3914).
    public func peekNext(isAvailable: (String) -> Bool) -> String? {
        itemIds.first(where: isAvailable)
    }

    /// The queued item the playback screen's "Next in queue" would start (#3914): the next one that still exists, unless it
    /// is the item already playing or being started. It is drawn only while this is non-nil and it is the answer the tap is
    /// checked against, so a second tap after the item started (it left the queue, so the peek is now the one after it)
    /// and a tap in the moment the queue advanced by itself both find a different answer and do nothing.
    public func nextToStart(playing: String?, starting: String?, isAvailable: (String) -> Bool) -> String? {
        guard let next = peekNext(isAvailable: isAvailable), next != playing, next != starting else { return nil }
        return next
    }

    /// Takes the next item that still exists. Items that were deleted since they were queued are dropped on the way,
    /// so one of them never jams the queue.
    public mutating func popNext(isAvailable: (String) -> Bool) -> String? {
        while !itemIds.isEmpty {
            let next = itemIds.removeFirst()
            if isAvailable(next) { return next }
        }
        return nil
    }
}

/// Which queued ids belong to no item at all, so a delete that was interrupted (the app quit after the rows went and
/// before the queue was written) is made good at the next launch (#4227). An id stays unless it is missing from both
/// the stored ids and what the app knows right now: an item added or imported after the stored ids were read has no
/// stored id in this answer but is on the app's lists, and is never dropped.
public enum PlayQueueOrphans {
    /// `storedIds` is every item id in the Library, trashed and quarantined ones included (an item in Recently Deleted
    /// can still be restored, so its place stays). `knownNow` is the ids the app's lists hold at the moment of the check.
    public static func orphans(in queue: PlayQueue, storedIds: Set<String>, knownNow: Set<String>) -> [String] {
        queue.itemIds.filter { !storedIds.contains($0) && !knownNow.contains($0) }
    }
}

/// When the queue moves on: the moment a session reaches its end, once (#1990).
public enum PlayQueueAdvance {
    /// True on the edge into `.finished` for the same session. A finished session that was only restored (a
    /// different or missing previous session) and a snapshot that stays finished never advance, so the queue cannot
    /// repeat for one finish (the #2626 class).
    public static func shouldAdvance(from previous: SessionSnapshot, to current: SessionSnapshot) -> Bool {
        guard current.phase == .finished, previous.phase != .finished,
              let itemId = current.itemId, previous.itemId == itemId,
              let sessionId = current.sessionId, previous.sessionId == sessionId else { return false }
        return true
    }

    /// What the queue does at a snapshot change, for the advance and for Diagnostics (#5358). `nil` for the ordinary
    /// change that is no end at all, so Diagnostics gets one line per end, never one per tick.
    ///
    /// - `advance`: the finish edge with a queued item ready, and no sleep timer running.
    /// - `advanceCarryingSleepTimer`: the same, while a minutes timer still has time left (#5736); the timer keeps its
    ///   deadline in the next item.
    /// - `skipped(<sleep timer reason>)`: the finish edge while the sleep timer says stop here: End of Item, End of
    ///   Chapter, a deferred expiry, or minutes whose time is up (#5736). Checked before the queue, so End of Item
    ///   stops the same way with nothing queued.
    /// - `skipped(.queueEmpty)`: the finish edge with nothing available in the queue.
    /// - `skipped(.noFinishEdge)`: the same session stopped at its end (paused, at the end percent) without moving
    ///   into `.finished`, so the queue could not see a finish. This was the #5358 skip to the end of an article.
    public static func decision(
        from previous: SessionSnapshot, to current: SessionSnapshot, gate: SleepTimerQueueGate, queueHasNext: Bool
    ) -> Decision? {
        if shouldAdvance(from: previous, to: current) {
            if case .stopHere(let reason) = gate { return .skipped(SkipReason(reason)) }
            guard queueHasNext else { return .skipped(.queueEmpty) }
            return gate == .carryOn ? .advanceCarryingSleepTimer : .advance
        }
        guard previous.status.isPlaybackActive, current.status == .paused, current.phase != .finished,
              !current.stoppedByWaitOrFailure,
              current.currentPlaybackProgressPercent >= ItemFinishedRule.atEndPercent,
              let sessionId = current.sessionId, previous.sessionId == sessionId,
              let itemId = current.itemId, previous.itemId == itemId,
              current.targetId == previous.targetId else { return nil }
        return .skipped(.noFinishEdge)
    }

    public enum Decision: Equatable, Sendable {
        case advance
        /// An advance while a minutes sleep timer still has time left: it keeps running in the next item (#5736).
        case advanceCarryingSleepTimer
        case skipped(SkipReason)

        /// True when the next queued item starts.
        public var advances: Bool {
            switch self {
            case .advance, .advanceCarryingSleepTimer: return true
            case .skipped: return false
            }
        }

        /// The Diagnostics fields: the outcome and, for a skip, its reason. No ids or titles.
        public var diagnosticFields: [String: String] {
            switch self {
            case .advance: return ["outcome": "advanced"]
            case .advanceCarryingSleepTimer: return ["outcome": "advanced", "timer": "carried"]
            case .skipped(let reason): return ["outcome": "skipped", "reason": reason.rawValue]
            }
        }
    }

    public enum SkipReason: String, Equatable, Sendable {
        /// End of Item: the item ended where the listener asked to stop (#5736).
        case sleepTimerEndOfItem = "sleep_timer_end_of_item"
        /// A minutes timer whose time was up at the end (#5736).
        case sleepTimerExpired = "sleep_timer_expired"
        /// A timer whose time was up during a recording, waiting for it to finish.
        case sleepTimerDeferred = "sleep_timer_deferred"
        /// End of Chapter, with the item ending first.
        case sleepTimerChapter = "sleep_timer_chapter"
        case queueEmpty = "queue_empty"
        case noFinishEdge = "no_finish_edge"
        /// The queued item did not start (recording a Margin, an episode that can't play offline); it keeps its place
        /// in the queue (`PlayQueuePendingStart`). Recorded by the app after its start, not by `decision`.
        case startRefused = "start_refused"

        init(_ reason: SleepTimerQueueGate.StopReason) {
            switch reason {
            case .endOfItem: self = .sleepTimerEndOfItem
            case .expired: self = .sleepTimerExpired
            case .deferred: self = .sleepTimerDeferred
            case .chapter: self = .sleepTimerChapter
            }
        }
    }
}

/// The queued item the queue's own advance is starting, kept in the queue until its start reaches a session. The advance
/// used to take the item off the queue and write the file before starting it, so a refused start (an episode streamed
/// only while offline, a Margin being recorded) or the app quitting in between lost the item for good, against the
/// queue's rule that a refused start keeps its place. Memory only: the queue file's format is unchanged, and after a
/// relaunch nothing is pending, so the item is simply still queued.
public struct PlayQueuePendingStart: Equatable, Sendable {
    /// How the advance's start of the pending item ended.
    public enum Outcome: Equatable, Sendable {
        /// It reached a session: the item leaves the queue.
        case started
        /// It was refused: the item keeps its place, and nothing is pending any more.
        case refused
        /// It was handed to a later step (a Spoken Note started through its chosen version) that hasn't arrived by the
        /// advance's ceiling. The item keeps its place, and the start is still watched for, so one that lands late
        /// leaves the queue instead of playing again from the top of it.
        case awaitingRoutedStart
    }

    /// The item being started, until its session is seen or its start is refused.
    public private(set) var itemId: String?
    /// The session playing when the advance began (the one that finished). A snapshot of it is never the new start,
    /// even when the queued item is the same item.
    private var replacedSessionId: String?

    public init() {}

    /// Chooses the item the advance starts: the first queued item that still exists and is not in `skipping` (items
    /// whose start this advance already tried and was refused; they keep their places). Deleted ids ahead of it leave
    /// the queue on the way, as `popNext` does, so one never jams it; the chosen item itself stays queued.
    public mutating func beginAdvance(
        in queue: inout PlayQueue, isAvailable: (String) -> Bool, skipping: Set<String> = [], replacing sessionId: String?
    ) -> String? {
        var deleted: [String] = []
        var chosen: String?
        for id in queue.itemIds {
            guard isAvailable(id) else { deleted.append(id); continue }
            guard !skipping.contains(id) else { continue }
            chosen = id
            break
        }
        queue.removeAll(in: deleted)
        itemId = chosen
        replacedSessionId = chosen == nil ? nil : sessionId
        return chosen
    }

    /// Called on each snapshot change. When the snapshot shows the pending item in a session other than the one it
    /// replaced, its start has succeeded: it leaves the queue. Returns true when the queue changed.
    public mutating func snapshotChanged(_ queue: inout PlayQueue, itemId snapshotItemId: String?, sessionId: String?) -> Bool {
        guard let pending = itemId, snapshotItemId == pending,
              let sessionId, sessionId != replacedSessionId else { return false }
        return settle(pending, in: &queue)
    }

    /// The advance's start has run, or its ceiling passed for a routed start. A started item leaves the queue if a
    /// snapshot hasn't already taken it out; a refused one keeps its place; a routed one keeps its place and stays
    /// watched. An end for another item changes nothing. Returns true when the queue changed.
    public mutating func startEnded(_ endedItemId: String, outcome: Outcome, in queue: inout PlayQueue) -> Bool {
        guard itemId == endedItemId else { return false }
        switch outcome {
        case .started:
            return settle(endedItemId, in: &queue)
        case .refused:
            itemId = nil
            replacedSessionId = nil
            return false
        case .awaitingRoutedStart:
            return false
        }
    }

    private mutating func settle(_ started: String, in queue: inout PlayQueue) -> Bool {
        itemId = nil
        replacedSessionId = nil
        guard queue.contains(started) else { return false }
        queue.remove(started)
        return true
    }
}

/// One advance of the queue, as a bounded pass: it tries the queued items in order until one starts. An item that can't
/// start now (an episode streamed only, offline) keeps its place and the next one is tried, so one such item never
/// blocks the queue behind it. A refusal that holds for every item (a Margin being recorded) stops the pass, and so does
/// a start handed to a later step. Each item is tried at most once, so the pass ends within one pass over the queue.
public enum PlayQueueAdvanceRun {
    public enum Attempt: Equatable, Sendable {
        case started
        /// This item can't start now; the next one is tried.
        case refused
        /// Nothing can start now; the pass stops.
        case refusedAll
        /// The start was handed to a later step (a Spoken Note's chosen version); the pass stops.
        case routed
    }

    /// - Parameters:
    ///   - choose: the next item to try, given the ids already refused in this pass (the app's
    ///     `PlayQueuePendingStart.beginAdvance(skipping:)`), or nil when none is left.
    ///   - tryStart: starts it and says how that went.
    /// - Returns: the last item tried and how its start went, or nil when nothing was tried.
    public static func run(
        choose: (_ refused: Set<String>) -> String?, tryStart: (String) -> Attempt
    ) -> (itemId: String, attempt: Attempt)? {
        var refused = Set<String>()
        var last: (itemId: String, attempt: Attempt)?
        while let next = choose(refused), !refused.contains(next) {
            let attempt = tryStart(next)
            last = (next, attempt)
            guard attempt == .refused else { break }
            refused.insert(next)
        }
        return last
    }
}

/// The queue's file. A missing or unreadable file is an empty queue, never an error the listener sees.
public struct PlayQueueStore: Sendable {
    public let fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    public func load() -> PlayQueue {
        guard let data = try? Data(contentsOf: fileURL),
              let queue = try? JSONDecoder().decode(PlayQueue.self, from: data) else { return PlayQueue() }
        return PlayQueue(itemIds: queue.itemIds)
    }

    public func save(_ queue: PlayQueue) throws {
        if queue.isEmpty {
            try? FileManager.default.removeItem(at: fileURL)
            return
        }
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(queue).write(to: fileURL, options: .atomic)
    }
}
