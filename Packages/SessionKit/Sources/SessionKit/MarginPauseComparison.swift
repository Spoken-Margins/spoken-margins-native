import Foundation

/// #7152: what a share's cleanup would take out of one recording, so a listener can hear both versions before they send
/// one. It is built from the same decisions the share renders from (`ShareCleanupDecisions`), so the picture, the counts
/// and the audio agree with what would be sent.
public struct MarginPauseComparison: Equatable, Sendable {
    /// Offered on its own only when at least this much comes out from between the words. Trimmed ends alone prove
    /// nothing to the ear.
    public static let minimumOfferMs = 1_000
    /// Below this, both versions sound the same, so the sheet says there was nothing to take out.
    public static let minimumAudibleMs = 250

    public let durationMs: Int
    /// The stretches that come out, merged and in order.
    public let cuts: [Range<Int>]
    /// Filler words the recogniser wrote and the cleanup removes. An um inside a silent stretch goes with the pause and
    /// isn't counted, because nothing says it was there.
    public let fillerCount: Int

    public init(decisions: [InterjectionCleanupDecision], durationMs: Int) {
        self.durationMs = max(0, durationMs)
        cuts = DeterministicInterjectionCleanup.acceptedRemovalRanges(decisions: decisions, durationMs: max(0, durationMs))
        fillerCount = decisions.count { $0.accepted && $0.kind == .filler }
    }

    public var savedMs: Int { cuts.reduce(0) { $0 + $1.count } }
    public var cleanedDurationMs: Int { durationMs - savedMs }

    /// What comes out between the first and the last sound kept, without the trimmed ends.
    public var innerSavedMs: Int {
        cuts.filter { $0.lowerBound > 0 && $0.upperBound < durationMs }.reduce(0) { $0 + $1.count }
    }

    public var isWorthOffering: Bool { innerSavedMs >= Self.minimumOfferMs }
    public var isAudible: Bool { innerSavedMs >= Self.minimumAudibleMs }

    /// Whole seconds saved, as the two lengths on screen show it; 0 when less than one second comes out.
    public var savedSeconds: Int {
        savedMs < 1_000 ? 0 : max(1, Self.seconds(durationMs) - Self.seconds(cleanedDurationMs))
    }

    static func seconds(_ ms: Int) -> Int { Int((Double(ms) / 1_000).rounded()) }

    /// "0:14"
    public static func clock(_ ms: Int) -> String {
        let total = seconds(max(0, ms))
        return "\(total / 60):" + (total % 60 < 10 ? "0" : "") + "\(total % 60)"
    }

    // MARK: The picture

    public struct Bar: Equatable, Sendable {
        /// 0...1, loudness against this recording's own quietest and loudest.
        public let height: Double
        public let isCut: Bool

        public init(height: Double, isCut: Bool) {
            self.height = height
            self.isCut = isCut
        }
    }

    /// `count` bars over the recording. A bar is cut when its middle is; a cut too short to hold a middle still marks the
    /// bar it falls in, so nothing that comes out is missing from the picture.
    public func bars(levelsDB: [Double], count: Int) -> [Bar] {
        guard count > 0, durationMs > 0, !levelsDB.isEmpty else { return [] }
        let width = Double(durationMs) / Double(count)
        var cut = (0..<count).map { index in
            let middle = Int((Double(index) + 0.5) * width)
            return cuts.contains { $0.contains(middle) }
        }
        for range in cuts where range.count >= Self.minimumAudibleMs {
            let first = min(count - 1, Int(Double(range.lowerBound) / width))
            let last = min(count - 1, Int(Double(range.upperBound - 1) / width))
            guard !(first...last).contains(where: { cut[$0] }) else { continue }
            cut[min(count - 1, Int(Double(range.lowerBound + range.upperBound) / 2 / width))] = true
        }
        let heights = Self.heights(levelsDB: levelsDB, count: count)
        return zip(heights, cut).map { Bar(height: $0, isCut: $1) }
    }

    /// The loudest window in each slot, scaled between this recording's floor and peak.
    static func heights(levelsDB: [Double], count: Int) -> [Double] {
        let slots = (0..<count).map { index -> Double in
            let from = index * levelsDB.count / count
            let to = max(from + 1, (index + 1) * levelsDB.count / count)
            return levelsDB[min(from, levelsDB.count - 1)..<min(to, levelsDB.count)].max() ?? levelsDB[levelsDB.count - 1]
        }
        guard let peak = slots.max() else { return [] }
        let floor = max(slots.min() ?? peak, peak - 45)
        // A recording with one level throughout (silence) draws low, not full.
        guard peak - floor > 3 else { return slots.map { _ in 0.08 } }
        return slots.map { max(0.05, min(1, ($0 - floor) / (peak - floor))) }
    }

    /// One live microphone level (about -60...0 dB) as a bar height while recording.
    public static func liveHeight(levelDB: Double) -> Double {
        max(0.05, min(1, (levelDB + 50) / 45))
    }

    /// Where the cleaned copy's play position falls in the recording, so both versions share one picture.
    public func originalMs(atCleanedMs cleaned: Int) -> Int {
        var position = max(0, cleaned)
        for range in cuts {
            guard range.lowerBound <= position else { break }
            position += range.count
        }
        return min(durationMs, position)
    }

    // MARK: Which Margin

    /// Among several Margins, the one whose words promise the most to take out. A guess from the word times alone, so the
    /// recordings needn't all be read; the caller checks the one picked. Nil when none has word times with a gap or a filler.
    public static func mostToTakeOut(_ transcripts: [AlignedInterjectionTranscript]) -> Int? {
        let saved = transcripts.map { transcript -> Int in
            let end = transcript.segments.map(\.endMs).max() ?? 0
            return MarginPauseComparison(
                decisions: DeterministicInterjectionCleanup.propose(transcript).decisions, durationMs: end).savedMs
        }
        guard let best = saved.max(), best > 0 else { return nil }
        return saved.firstIndex(of: best)
    }
}

/// The one place that joins the word-based edits with the pauses found in the sound. The share draft and the comparison
/// both use it, so what a listener hears before sharing is what a share sends (#7152).
public enum ShareCleanupDecisions {
    /// Nil when nothing comes out. Pauses found in the sound replace the word-gap guesses; `restored` puts single edits back.
    public static func combined(
        aligned: AlignedInterjectionTranscript,
        acousticPauses: [InterjectionCleanupDecision],
        restored: Set<String> = [],
        manuallyDeletedSegmentIds: Set<String> = []
    ) -> InterjectionCleanupResult? {
        let core = DeterministicInterjectionCleanup.propose(
            aligned, restoredDecisionIds: restored, manuallyDeletedSegmentIds: manuallyDeletedSegmentIds)
        let acoustic = acousticPauses.map { decision in
            InterjectionCleanupDecision(
                id: decision.id, kind: decision.kind, startMs: decision.startMs, endMs: decision.endMs,
                originalText: decision.originalText, accepted: !restored.contains(decision.id))
        }
        let visibleCore = acoustic.isEmpty ? core.decisions : core.decisions.filter { $0.kind != .longPause }
        let decisions = (visibleCore + acoustic).sorted { $0.startMs == $1.startMs ? $0.id < $1.id : $0.startMs < $1.startMs }
        guard decisions.contains(where: \.accepted) else { return nil }
        return InterjectionCleanupResult(
            policyVersion: core.policyVersion, cleanedTranscript: core.cleanedTranscript, decisions: decisions)
    }
}

/// The comparison's words (#7152). "Pauses", not "ums", leads: a pause is always found, an um only when it sits in a pause
/// or the recogniser wrote it.
public enum MarginPauseWords {
    public static let title = "Think out loud. The pauses can go."
    public static let key = "the gold part comes out"
    public static let asSaid = "As you said it"
    public static let without = "Without the pauses"
    public static let hearBoth = "Hear both"
    public static let hearAgain = "Hear both again"
    public static let pause = "Pause"
    public static let preparing = "Taking out the pauses…"
    public static let failed = "Couldn’t make the other version. Your recording is fine."
    /// The Margin's recording was removed after the offer was made.
    public static let missing = "This recording isn’t here any more."
    public static let playFailed = "Couldn’t play it just now. Try again."
    public static let tryAgain = "Try again"

    public static let choiceLabel = "When you share Margins"
    public static let takeOut = "Take out the pauses"
    public static let keep = "Keep them as I said them"
    public static let saved = "Saved. You can change this each time you share."
    public static let done = "Done"
    public static let close = "Close"

    public static let practiceTitle = "Leave a long pause. Say “um.”"
    public static let practicePrompt = "What’s the best thing you ate this week?"
    public static let practiceShape = "pause here… um…"
    public static let recordingLabel = "Recording your practice"
    public static let plainPicture = "Your recording"
    public static let practiceNote = "Just practice. Deleted when you close this."
    public static let practiceRecord = "Record"
    public static let practiceStop = "Stop"
    public static let practiceStopsAtMs = 30_000
    public static let tryAnother = "Try another"

    public static let nothingTitle = "That one was smooth"
    public static let nothing = "We didn’t find anything to take out between your words. Try a longer pause."

    public static let needsMicrophone = "This needs the microphone. Practice recordings stay on this iPhone."
    public static let needsSpeech = "This needs Speech Recognition, which turns your words into text on this iPhone."
    public static let allow = "Allow"
    public static let openSettings = "Open Settings"
    public static let recordingFailed = "Couldn’t record just now. Try again."
    public static let wordsFailed = "Couldn’t hear any words in that one. Try again, a little closer."

    public static let wordsNotRead = "Couldn’t read the words in that one just now. Try again."

    /// The other doors.
    public static let rowTitle = "Hear your pauses disappear"
    public static let shareAlertButton = "Hear the difference first"

    /// "5 seconds came out. Your own recording keeps them." An um is named only when the recogniser wrote it. A practice
    /// recording is deleted, so its line doesn't say it is kept.
    public static func result(_ comparison: MarginPauseComparison, isPractice: Bool = false) -> String {
        let seconds = comparison.savedSeconds
        let time = seconds == 0 ? "Under a second" : seconds == 1 ? "1 second" : "\(seconds) seconds"
        let ums = comparison.fillerCount
        let fillers = ums == 0 ? "" : ums == 1 ? " and 1 um" : " and \(ums) ums"
        guard !isPractice else { return "\(time)\(fillers) came out." }
        let keeps = seconds < 2 && ums == 0 ? "it" : "them"
        return "\(time)\(fillers) came out. Your own recording keeps \(keeps)."
    }

    /// The picture, for VoiceOver.
    public static func picture(_ comparison: MarginPauseComparison) -> String {
        let total = max(1, MarginPauseComparison.seconds(comparison.durationMs))
        let saved = comparison.savedSeconds
        let out = saved == 0 ? "Under a second comes out." : saved == 1 ? "1 second comes out." : "\(saved) seconds come out."
        return "Your recording, \(total) \(total == 1 ? "second" : "seconds"). \(out)"
    }

    public static func versionLabel(_ name: String, durationMs: Int) -> String {
        let total = max(1, MarginPauseComparison.seconds(durationMs))
        return "\(name), \(total) \(total == 1 ? "second" : "seconds")"
    }
}
