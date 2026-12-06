import Foundation

/// Missed tries to end a spoken Margin, left at the end of its words, that the Margin sheet asks about (#5593).
///
/// The save cut (`MarginEndPhrase.cut`) takes only what is sure, and only from a Margin the phrase ended. Everything
/// else keeps its words: a Margin ended with Save & resume after a few tries, one saved before the cut existed, one
/// whose end flag a relaunch lost, or near misses ("and margins") said twice. For those the sheet crosses the tail
/// out where it sits and asks "Missed tries to end the Margin?", with Remove and Leave in. This is the rule for when
/// it asks and what Remove would write; it reads nothing from disk, so it is cheap enough for a view's `body`.
///
/// The tail is a run of tries (`MarginEndPhrase.trailingTries`) that reaches the last word, with phrase tries, a
/// clipped last opener and near misses all counted. The question shows when the run holds at least one phrase try or
/// at least two tries of any kind, and something is left once it is gone.
public struct MarginEndAttemptTail: Sendable, Equatable {
    /// Where to cut the recording and the words, by the same rules as the save cut.
    public var cut: MarginEndPhraseCut
    /// The tail's word tokens (lowercase), which key a "Leave in" answer.
    public var tokens: [String]
    /// The transcript's own words that would go, as written ("And margin? And margin? And").
    public var text: String
    /// What the tidy text in use would become, when the Margin shows one. Nil when no tidy text is in use, or when its
    /// end doesn't match the tail (Remove then leaves it alone: an approved tidy is never wiped).
    public var tidy: TidyTail?

    /// The tidy text in use, split where Remove would trim it.
    public struct TidyTail: Sendable, Equatable {
        /// The tidy text without the tries.
        public var kept: String
        /// Its words that would go, as written.
        public var text: String
    }

    /// The fewest tokens a tidy text's end must share with the tail before Remove trims it.
    static let tidyMatchMinimumTokens = 2

    /// The tail to ask about for `interjection`, or nil for no question. Needs an active spoken Margin with a finished
    /// transcript and word timings, its recording present (`audioFileExists`), and a tail that was not answered Leave in
    /// (`leftIn`, keys from `MarginEndTailLeaveIns.key`). It doesn't depend on the Settings toggle or on how the Margin
    /// ended.
    public static func find(interjection: Interjection, audioFileExists: Bool, leftIn: Set<String> = []) -> MarginEndAttemptTail? {
        guard interjection.captureKind != .written, interjection.status == "active", audioFileExists,
              interjection.audioPath?.isEmpty == false,
              ["transcribed", "complete"].contains(interjection.transcriptionStatus),
              let transcript = interjection.transcript, let aligned = interjection.alignedTranscript,
              var tail = find(text: transcript, segments: aligned.segments)
        else { return nil }
        let key = MarginEndTailLeaveIns.key(sessionId: interjection.sessionId, interjectionId: interjection.id, tailTokens: tail.tokens)
        guard !leftIn.contains(key) else { return nil }
        if let shown = tidyTextInUse(interjection) {
            tail.tidy = tidyTail(of: shown, matching: tail.tokens)
        }
        return tail
    }

    /// The tail of `text` whose word timings are `segments`, or nil. Pure.
    public static func find(text: String, segments: [AlignedTranscriptSegment]) -> MarginEndAttemptTail? {
        let words = segments.map { MarginEndPhraseWord(text: $0.text, startMs: $0.startMs, endMs: $0.endMs) }
        let tokens = MarginEndPhrase.tokenize(words)
        guard let run = MarginEndPhrase.trailingTries(in: tokens, includeNearMisses: true),
              run.phraseCount >= 1 || run.kinds.count >= 2,
              let cut = MarginEndPhrase.cut(text: text, tokens: tokens, firstTokenIndex: run.firstTokenIndex, startMs: run.startMs),
              cut.keptWordCount > 0, cut.keptWordCount < segments.count
        else { return nil }
        let tailTokens = tokens[run.firstTokenIndex...].map(\.text)
        return MarginEndAttemptTail(cut: cut, tokens: tailTokens, text: droppedText(from: text, kept: cut.text) ?? tailTokens.joined(separator: " "), tidy: nil)
    }

    /// The tidy text the Margin shows, when it shows one: approved on this build, or an older build's cleanup.
    static func tidyTextInUse(_ interjection: Interjection) -> String? {
        guard let cleaned = interjection.cleanedTranscript, !cleaned.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              cleaned != interjection.transcript
        else { return nil }
        let shown = [interjection.displayText, interjection.cleanedTranscript, interjection.transcript]
            .compactMap { $0 }.first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard interjection.tidyDecision?.choice == .usedTidy || shown == cleaned else { return nil }
        return cleaned
    }

    /// `tidy` without its longest trailing run of at least two tokens that equals the start of the tail's tokens (or
    /// the whole tail). Nil when no such run ends it.
    static func tidyTail(of tidy: String, matching tailTokens: [String]) -> TidyTail? {
        guard tailTokens.count >= tidyMatchMinimumTokens else { return nil }
        for count in stride(from: tailTokens.count, through: tidyMatchMinimumTokens, by: -1) {
            if let kept = MarginEndPhrase.textDroppingTrailingTokens(tidy, expecting: Array(tailTokens.prefix(count))) {
                return TidyTail(kept: kept, text: droppedText(from: tidy, kept: kept) ?? "")
            }
        }
        return nil
    }

    /// What `text` loses when only `kept` stays: the rest after it, trimmed.
    static func droppedText(from text: String, kept: String) -> String? {
        let normalised = text.precomposedStringWithCanonicalMapping.trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalised.hasPrefix(kept) else { return nil }
        let rest = normalised.dropFirst(kept.count).trimmingCharacters(in: .whitespacesAndNewlines)
        return rest.isEmpty ? nil : rest
    }

    // MARK: What Remove writes

    /// The words fields Remove changes, and Undo puts back.
    public struct Words: Sendable, Equatable {
        public var transcript: String?
        public var alignedTranscript: AlignedInterjectionTranscript?
        public var cleanedTranscript: String?
        public var displayText: String?

        public init(transcript: String?, alignedTranscript: AlignedInterjectionTranscript?, cleanedTranscript: String?, displayText: String?) {
            self.transcript = transcript
            self.alignedTranscript = alignedTranscript
            self.cleanedTranscript = cleanedTranscript
            self.displayText = displayText
        }

        public init(_ interjection: Interjection) {
            self.init(
                transcript: interjection.transcript, alignedTranscript: interjection.alignedTranscript,
                cleanedTranscript: interjection.cleanedTranscript, displayText: interjection.displayText
            )
        }

        func apply(to interjection: inout Interjection) {
            interjection.transcript = transcript
            interjection.alignedTranscript = alignedTranscript
            interjection.cleanedTranscript = cleanedTranscript
            interjection.displayText = displayText
        }
    }

    /// The words after Remove: the transcript and its timings lose the tail; the shown words follow the transcript when
    /// they were the transcript; a tidy text in use is trimmed when its end matches (`tidy`), else left as it is. The
    /// tidy answer is not touched.
    public func wordsAfterRemoving(from words: Words) -> Words? {
        guard let aligned = words.alignedTranscript, cut.keptWordCount > 0, cut.keptWordCount < aligned.segments.count else {
            return nil
        }
        var after = words
        after.transcript = cut.text
        after.alignedTranscript = AlignedInterjectionTranscript(
            schemaVersion: aligned.schemaVersion, text: cut.text, localeIdentifier: aligned.localeIdentifier,
            segments: Array(aligned.segments.prefix(cut.keptWordCount))
        )
        if let tidy, let cleaned = words.cleanedTranscript, Self.tidyTail(of: cleaned, matching: tokens) == tidy {
            after.cleanedTranscript = tidy.kept
            if words.displayText == cleaned { after.displayText = tidy.kept }
        } else if words.displayText == words.transcript
                    || (words.displayText == nil && (words.cleanedTranscript ?? "").isEmpty) {
            // Shown words that were a tidy text (even with no `displayText`) stay: an approved tidy is never swapped.
            after.displayText = cut.text
        }
        return after
    }
}
