import Foundation

/// Pure sleep-timer decisions; the caller owns ticking and playback effects.
public enum SleepTimerPolicy {
    public static func isActive(_ sleepTimerState: SleepTimerState) -> Bool {
        if case .inactive = sleepTimerState { return false }
        return true
    }

    /// What the timer is doing, for the popover's readout and the moon's VoiceOver label. Minutes read "M:SS"; End of
    /// Item and End of Chapter read their time left as "{n} min" (#5736), or "End of {Noun}" / "End of Chapter" while
    /// that isn't known.
    /// - Parameters:
    ///   - noun: what the listener calls the item playing, for End of Item.
    ///   - itemRemaining: the item's time left at the listener's speed, for End of Item.
    ///   - chapterRemaining: the chapter's time left at the listener's speed, for End of Chapter.
    public static func description(
        state sleepTimerState: SleepTimerState, remainingSeconds sleepTimerRemainingSeconds: Int?,
        noun: SourceNoun = .text, itemRemaining: ItemTimeLeft? = nil, chapterRemaining: ItemTimeLeft? = nil
    ) -> String {
        switch sleepTimerState {
        case .inactive: return "Sleep Timer"
        case .armed(let mode, _, _):
            if mode == .endOfChapter { return chapterRemaining?.text ?? "End of Chapter" }
            if mode == .endOfItem { return itemRemaining?.text ?? endOfItemTitle(noun: noun) }
            guard let seconds = sleepTimerRemainingSeconds else { return "Sleep Timer" }
            return String(format: "%d:%02d", seconds / 60, seconds % 60)
        case .expiryDeferred: return "Pauses after recording"
        }
    }

    /// The words beside the moon on the compact Sleep button, or nil for the icon alone (#4781).
    /// Nil while no timer runs, and while a timed timer's time left isn't known yet.
    public static func compactButtonText(
        state sleepTimerState: SleepTimerState, remainingSeconds sleepTimerRemainingSeconds: Int?,
        noun: SourceNoun = .text, itemRemaining: ItemTimeLeft? = nil
    ) -> String? {
        switch sleepTimerState {
        case .inactive: return nil
        // The moon chip keeps End of Chapter's own words (#5736 Design, Screens 10); only the readout shows its minutes.
        case .armed(.endOfChapter, _, _): return "End of Chapter"
        case .armed(let mode, _, _) where mode != .endOfChapter && mode != .endOfItem && sleepTimerRemainingSeconds == nil: return nil
        case .armed, .expiryDeferred:
            return description(state: sleepTimerState, remainingSeconds: sleepTimerRemainingSeconds, noun: noun, itemRemaining: itemRemaining)
        }
    }

    /// The End of Item row's title: "End of Episode", "End of PDF", "End of Note" (#5736).
    public static func endOfItemTitle(noun: SourceNoun) -> String { "End of \(noun.capitalized)" }

    /// The time left in the item playing, at the listener's speed, as the End of Item row and readout show it (#5736).
    public struct ItemTimeLeft: Equatable, Sendable {
        public var seconds: Double
        /// True when the time is worked out from the text's length, not read from audio: it reads "about {n} min".
        public var isEstimate: Bool

        public init(seconds: Double, isEstimate: Bool) {
            self.seconds = seconds
            self.isEstimate = isEstimate
        }

        /// From the media's milliseconds left, already at the listener's speed.
        public init(mediaRemainingMs: Int) {
            self.init(seconds: Double(max(0, mediaRemainingMs)) / 1_000, isEstimate: false)
        }

        /// "23 min", "about 12 min", or "<1 min" under a minute. Minutes round up, so a sleeper never gets less than the
        /// readout said.
        public var text: String {
            let seconds = seconds.isFinite ? max(0, seconds) : 0
            if seconds < 60 { return "<1 min" }
            let minutes = Int((seconds / 60).rounded(.up))
            return isEstimate ? "about \(minutes) min" : "\(minutes) min"
        }

        /// What VoiceOver reads: "23 minutes", "about 12 minutes", "under a minute".
        public var spokenText: String {
            let seconds = seconds.isFinite ? max(0, seconds) : 0
            if seconds < 60 { return "under a minute" }
            let minutes = Int((seconds / 60).rounded(.up))
            let words = minutes == 1 ? "1 minute" : "\(minutes) minutes"
            return isEstimate ? "about \(words)" : words
        }
    }

    public static func arm(_ mode: SleepTimerMode, now: Date, chapters: [MediaTimelineChapter], currentMediaTimeMs: Int?) -> SleepTimerState? {
        let deadline: Date?
        let chapterId: String?
        switch mode {
        case .minutes15: deadline = now.addingTimeInterval(15 * 60); chapterId = nil
        case .minutes30: deadline = now.addingTimeInterval(30 * 60); chapterId = nil
        case .minutes45: deadline = now.addingTimeInterval(45 * 60); chapterId = nil
        case .minutes60: deadline = now.addingTimeInterval(60 * 60); chapterId = nil
        case .endOfChapter:
            guard let target = endOfChapterTarget(chapters: chapters, currentMediaTimeMs: currentMediaTimeMs) else { return nil }
            deadline = nil
            chapterId = target.chapterId
        case .endOfItem:
            // The item's own end stops it, not the clock (#5736): `PlayQueueAdvance` sees the end.
            deadline = nil
            chapterId = nil
        }
        return .armed(mode: mode, deadline: deadline, chapterId: chapterId)
    }

    public static func extend(_ sleepTimerState: SleepTimerState, now: Date) -> SleepTimerState {
        let deadline: Date
        switch sleepTimerState {
        case .armed(_, let current?, _): deadline = max(current, now).addingTimeInterval(15 * 60)
        case .expiryDeferred: deadline = now.addingTimeInterval(15 * 60)
        case .inactive, .armed(_, nil, _): deadline = now.addingTimeInterval(15 * 60)
        }
        return .armed(mode: .minutes15, deadline: deadline, chapterId: nil)
    }

    public static func reconcile(state sleepTimerState: inout SleepTimerState, remainingSeconds sleepTimerRemainingSeconds: inout Int?, now: Date, isRecording: Bool, currentMediaTimeMs: Int?, chapters: [MediaTimelineChapter]) -> SleepTimerMode? {
        switch sleepTimerState {
        case .inactive:
            sleepTimerRemainingSeconds = nil
        case .expiryDeferred(let mode):
            sleepTimerRemainingSeconds = 0
            if !isRecording { return mode }
        case .armed(let mode, let deadline, let chapterId):
            if let deadline {
                let remaining = max(0, Int(ceil(deadline.timeIntervalSince(now))))
                sleepTimerRemainingSeconds = remaining
                if remaining == 0 { return requestSleepTimerExpiry(mode: mode, isRecording: isRecording, state: &sleepTimerState) }
            } else if mode == .endOfItem {
                // No clock to count: the item's end stops it (#5736). The readout comes from the item's time left.
                sleepTimerRemainingSeconds = nil
            } else if mode == .endOfChapter,
                      let target = endOfChapterTarget(chapters: chapters, currentMediaTimeMs: currentMediaTimeMs, chapterId: chapterId),
                      (currentMediaTimeMs ?? 0) >= target.endMs {
                return requestSleepTimerExpiry(mode: mode, isRecording: isRecording, state: &sleepTimerState)
            }
        }
        return nil
    }

    private static func requestSleepTimerExpiry(mode: SleepTimerMode, isRecording: Bool, state sleepTimerState: inout SleepTimerState) -> SleepTimerMode? {
        if isRecording {
            sleepTimerState = .expiryDeferred(mode: mode)
        } else {
            return mode
        }
        return nil
    }

    public static func expiryConfirmation(mode: SleepTimerMode, noun: SourceNoun = .text) -> String {
        switch mode {
        case .endOfChapter: return "Paused at the end of the chapter."
        case .endOfItem: return "Stopped at the end of the \(noun.inSentence)."
        case .minutes15, .minutes30, .minutes45, .minutes60: return "Sleep timer paused playback."
        }
    }

    /// Whether an item's end may start the next queued one (#5736, replacing #5358's "any timer stops the queue").
    /// A minutes timer with time left carries on into the next item with its deadline; any other running timer, or one
    /// whose time is up, stops at the end.
    public static func queueGate(state sleepTimerState: SleepTimerState, now: Date) -> SleepTimerQueueGate {
        switch sleepTimerState {
        case .inactive: return .none
        case .expiryDeferred: return .stopHere(.deferred)
        case .armed(.endOfItem, _, _): return .stopHere(.endOfItem)
        case .armed(.endOfChapter, _, _): return .stopHere(.chapter)
        case .armed(_, let deadline?, _):
            return deadline > now ? .carryOn : .stopHere(.expired)
        case .armed(_, nil, _):
            // A minutes timer always has a deadline; one without can't say when to stop, so it holds the queue.
            return .stopHere(.expired)
        }
    }

    /// The time left in the chapter End of Chapter stops at, at the listener's speed (#5736): from the playhead to the
    /// next chapter's start, divided by the rate. Nil where End of Chapter can't apply.
    /// - Parameter chapterId: the chapter a running End of Chapter timer was set for; nil for the chapter playing.
    public static func chapterTimeLeft(
        chapters: [MediaTimelineChapter], currentMediaTimeMs: Int?, chapterId: String? = nil, rate: Double
    ) -> ItemTimeLeft? {
        guard let target = endOfChapterTarget(chapters: chapters, currentMediaTimeMs: currentMediaTimeMs, chapterId: chapterId) else {
            return nil
        }
        let speed = rate.isFinite && rate > 0 ? rate : 1
        let leftMs = max(0, target.endMs - (currentMediaTimeMs ?? 0))
        return ItemTimeLeft(seconds: Double(leftMs) / 1_000 / speed, isEstimate: false)
    }

    public static func endOfChapterTarget(chapters: [MediaTimelineChapter], currentMediaTimeMs: Int?, chapterId: String? = nil) -> (chapterId: String, endMs: Int)? {
        let chapters = chapters.sorted { $0.startMs < $1.startMs }
        guard chapters.count > 1 else { return nil }
        let currentMs = currentMediaTimeMs ?? 0
        let index: Int
        if let chapterId, let exact = chapters.firstIndex(where: { $0.id == chapterId }) { index = exact }
        else { index = chapters.lastIndex(where: { $0.startMs <= currentMs }) ?? 0 }
        guard chapters.indices.contains(index + 1) else { return nil }
        return (chapters[index].id, chapters[index + 1].startMs)
    }
}

/// What a running sleep timer means for the play queue at an item's end (#5736).
public enum SleepTimerQueueGate: Equatable, Sendable {
    /// No timer: the queue moves on as usual.
    case none
    /// The listener asked to stop here: nothing else starts, and the timer is done.
    case stopHere(StopReason)
    /// A minutes timer with time left: the queue moves on and the timer keeps its deadline in the next item.
    case carryOn

    public enum StopReason: String, Equatable, Sendable {
        case endOfItem = "sleep_timer_end_of_item"
        case expired = "sleep_timer_expired"
        case deferred = "sleep_timer_deferred"
        case chapter = "sleep_timer_chapter"
    }
}
