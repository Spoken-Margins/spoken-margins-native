import Foundation

/// A word the live recogniser heard, with its time in the recogniser's own audio clock (zero is the first buffer it
/// was fed). Plain values, so the phrase rule below is pure and the host can test it.
public struct MarginEndPhraseWord: Sendable, Equatable {
    public var text: String
    public var startMs: Int
    public var endMs: Int

    public init(text: String, startMs: Int, endMs: Int) {
        self.text = text
        self.startMs = startMs
        self.endMs = endMs
    }
}

/// The spoken end of a Margin (#3940, #3650, PR 1 of the Design): which words, said how, end it.
///
/// The listener ends a Margin by saying "stop margin" or "end margin" and then nothing for a second. Nothing else ends
/// a hands-free Margin: not silence, not a press. There is no quiet timer in this file and there must never be one; a
/// pause of any length with no phrase gives `.none` (`MarginEndPhraseTests`, `NoQuietEndTests`).
///
/// The rule, in order:
/// 1. **Words.** Case, Unicode form (NFC), punctuation and quotes don't matter: "Stop, margin.", "STOP MARGIN" and
///    "\u{201C}stop margin\u{201D}" are the same words. Only whole words count.
/// 2. **Phrases.** "stop margin" and "end margin", and "stop the margin" and "end the margin" (people add "the"),
///    plus the ways Apple's on-device recogniser writes them, listed with their evidence in `openersByCloser`: it
///    writes "end" as "and" (or "in", "en") and "stop" as "stock", and "margin" as "martian", "merchant", "martin",
///    "marching" or "imagine". A phrase made of everyday words ("and", "in", "en" or "stock" first, or "martin",
///    "marching" or "imagine" last) also needs a pause of 0.4 s before it: spoken straight on, "revenue and margin",
///    "the stock margin" and "told them to stop marching" stay sentences. In 1.7 million words of
///    earnings calls and 1 million words of meeting speech, none of the accepted phrases ends after a pause (#5729).
///    "in the margin", "and merchant" and plurals ("stop margins") are not phrases.
/// 3. **Close together.** Each word of the phrase starts within 0.8 s of the end of the one before it.
/// 4. **Last words.** The phrase must be the last thing heard, and the recogniser's audio clock must have moved 1.0 s
///    past its end with no further word. That second confirms a spoken command; it is not a silence rule. A word in
///    that second ("stop margin notes") cancels it.
/// 5. **Not too early.** A phrase that starts in the first second of capture is ignored: nothing has been said yet.
public enum MarginEndPhrase {
    /// What the rule says now. `phraseStartMs` and `cutAtMs` are in the recogniser's clock; the cut of the saved
    /// audio is taken from the saved file's own transcript (`trailingPhrase(in:)` on its words), not from these.
    public enum Outcome: Sendable, Equatable {
        case none
        /// The phrase was heard as the last words; waiting out the confirming second.
        case confirming(phraseStartMs: Int)
        /// Confirmed: end and save. `cutAtMs` is 150 ms before the phrase's first word.
        case end(cutAtMs: Int)
    }

    /// Where the phrase sits in the words it was found in.
    public struct Match: Sendable, Equatable {
        public var firstWordIndex: Int
        public var startMs: Int
        public var endMs: Int
        /// Where the last phrase of the run starts. It is `startMs` unless the phrase was said again straight away.
        public var finalPhraseStartMs: Int
        /// The index, among the words' tokens, of the phrase's first token.
        var firstTokenIndex: Int
        /// Where to cut the audio so the phrase is gone: a little before its first word.
        public var cutAtMs: Int { max(0, startMs - MarginEndPhrase.cutLeadMs) }
    }

    /// A phrase that starts earlier than this after capture began is ignored.
    public static let earliestStartMs = 1_000
    /// The most one word of the phrase may start after the end of the one before.
    public static let maxWordGapMs = 800
    /// How far the audio clock must move past the phrase's end, with nothing more heard, to confirm it.
    public static let confirmMs = 1_000
    /// The pause "and martian" and "and margin" need before them, because "and" starts so many ordinary sentences.
    public static let andLeadPauseMs = 400
    /// The audio kept before the phrase when it is cut.
    public static let cutLeadMs = 150

    /// The rule on the words heard so far (oldest first) and `audioNowMs`, the time through which the recogniser has
    /// **delivered results**. Not the microphone's clock: results lag the audio, and a word spoken in the confirming
    /// second may not be delivered yet, so a clock ahead of the results could end a Margin on "stop margin notes".
    public static func evaluate(words: [MarginEndPhraseWord], audioNowMs: Int) -> Outcome {
        // The early-start rule looks at the last phrase said, not at an earlier try the cut also takes.
        guard let match = trailingPhrase(in: words), match.finalPhraseStartMs >= earliestStartMs else { return .none }
        if audioNowMs - match.endMs >= confirmMs { return .end(cutAtMs: match.cutAtMs) }
        return .confirming(phraseStartMs: match.startMs)
    }

    /// The phrase at the very end of `words`, if there is one: rules 1 to 3 and "last words", with no confirming
    /// second and no early-start rule. This is what cuts a saved Margin, whose file ends a second after the phrase,
    /// and what the live rule is built on. A phrase said again straight away (within the confirming second of the
    /// one before) counts as one, so the cut takes both.
    public static func trailingPhrase(in words: [MarginEndPhraseWord]) -> Match? {
        let tokens = tokenize(words)
        guard let last = tokens.last, var start = phraseStart(endingAt: tokens.count - 1, in: tokens) else { return nil }
        let finalStartMs = tokens[start].startMs
        while start > 0, let earlier = phraseStart(endingAt: start - 1, in: tokens),
              tokens[start].startMs - tokens[start - 1].endMs <= confirmMs {
            start = earlier
        }
        return Match(firstWordIndex: tokens[start].wordIndex, startMs: tokens[start].startMs, endMs: last.endMs,
                     finalPhraseStartMs: finalStartMs, firstTokenIndex: start)
    }

    // MARK: Words

    struct Token: Equatable {
        var text: String
        var wordIndex: Int
        var startMs: Int
        var endMs: Int
    }

    /// Lowercase NFC tokens of letters, digits and apostrophes (a curly one counts as a straight one). A word the
    /// recogniser wrote as several tokens ("stop-margin") shares its time between them by length.
    static func tokenize(_ words: [MarginEndPhraseWord]) -> [Token] {
        var tokens: [Token] = []
        for (index, word) in words.enumerated() {
            let normalised = word.text.precomposedStringWithCanonicalMapping.lowercased()
                .replacingOccurrences(of: "\u{2019}", with: "'")
            let pieces = normalised
                .split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "'" })
                .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "'")) }
                .filter { !$0.isEmpty }
            guard !pieces.isEmpty else { continue }
            let total = max(1, pieces.reduce(0) { $0 + $1.count })
            let span = max(0, word.endMs - word.startMs)
            var offset = 0
            for piece in pieces {
                let from = word.startMs + span * offset / total
                offset += piece.count
                let to = word.startMs + span * offset / total
                tokens.append(Token(text: piece, wordIndex: index, startMs: from, endMs: to))
            }
        }
        return tokens
    }

    // MARK: Phrases

    /// Which first words may come before each last word, as the on-device recogniser writes the phrase. "margin" and
    /// "the" + "margin" are the phrase itself; the rest are how it has written "margin" (`misheardMargin`). Words in
    /// `pausedOpeners` start ordinary sentences, so they also need `andLeadPauseMs` of quiet before them.
    ///
    /// Evidence: "martian" (the owner's phone, 2026-11-17), "merchant" (2026-11-30, #5536), "And margin?" (2026-12-01,
    /// #5593), and 516 spoken test files through Apple's on-device recogniser on the Mac (#5729, 2026-12-03, 43 voices,
    /// two speeds): across the 192 files where the 24 natural voices said "end (the) margin", "end" came back as "and"
    /// in more than 140 and as "end" once; "end the margin" as "and the margin" 16 of 48; "stop margin" as "stock margin" 7 and "stop
    /// marching" 6 of 96; "margin" as "imagine" 10 times and "martin" 6. "in the margin" is left out on purpose: it is
    /// what a listener says about margins, and a Margin must not end on it.
    static let openersByCloser: [String: Set<String>] = [
        "margin": ["stop", "end", "and", "in", "en", "stock"],
        "martian": ["stop", "end", "and"],
        "merchant": ["stop", "end"],
        "martin": ["stop", "end", "and"],
        "marching": ["stop", "end"],
        "imagine": ["stop", "end", "and"],
    ]

    /// The first words that may come before "the" + "margin".
    static let openersBeforeTheMargin: Set<String> = ["stop", "end", "and"]

    /// First words that start ordinary sentences, so they count only after a pause.
    static let pausedOpeners: Set<String> = ["and", "in", "en", "stock"]

    /// Last words that are ordinary English after "stop" ("stop marching", "stop Martin", "stop imagine"), so a phrase
    /// ending in one counts only after a pause too. "margin", "martian" and "merchant" need none: no one says "stop
    /// margin" or "end martian" in passing.
    static let pausedClosers: Set<String> = ["martin", "marching", "imagine"]

    /// The spellings of "margin" the recogniser has written in the phrase, for the diagnostics and the docs.
    static var misheardMargin: Set<String> { Set(openersByCloser.keys).subtracting(["margin"]) }

    /// The index of the first token of a phrase that ends at `end`, if one does.
    static func phraseStart(endingAt end: Int, in tokens: [Token]) -> Int? {
        guard end >= 1, let openers = openersByCloser[tokens[end].text] else { return nil }
        var start = end - 1
        let allowed: Set<String>
        if tokens[end].text == "margin", tokens[start].text == "the", start >= 1 {
            start -= 1
            allowed = openersBeforeTheMargin
        } else {
            allowed = openers
        }
        let opener = tokens[start].text
        guard allowed.contains(opener) else { return nil }
        if pausedOpeners.contains(opener) || pausedClosers.contains(tokens[end].text), start > 0,
           tokens[start].startMs - tokens[start - 1].endMs < andLeadPauseMs {
            return nil
        }
        for index in start..<end where tokens[index + 1].startMs - tokens[index].endMs > maxWordGapMs { return nil }
        return start
    }
}

/// A saved Margin's transcript with the trailing end phrase taken off (#3940, the cut, PR 2).
public struct MarginEndPhraseCut: Sendable, Equatable {
    /// Where to cut the audio: 150 ms before the phrase's first word, in the saved file's time.
    public var cutAtMs: Int
    /// The transcript text without the phrase, with the punctuation before it kept.
    public var text: String
    /// How many leading words (segments) are kept. The rest are the phrase.
    public var keptWordCount: Int
}

extension MarginEndPhrase {
    /// The cut for a saved Margin whose final words are `words` (one per transcript segment) and whose full text is
    /// `text`: where to cut, the text without the phrase, and how many words stay. `nil` means keep everything: no
    /// phrase at the end, a phrase that shares a word with the speech before it, text that doesn't end with the
    /// words the phrase was found in (the recogniser's two readings disagree, and losing the listener's words is
    /// worse than keeping "stop margin"), or nothing left once the phrase is gone.
    ///
    /// The cut takes the whole run of tries at the end (`trailingTries`, #5593): every repeat of the phrase said up to
    /// `triesWindowMs` apart, and a clipped last "and", "end" or "stop" after one. A near-miss ("and margins") is never
    /// cut by itself; the Margin sheet asks about those (`MarginEndAttemptTail`).
    public static func cut(text: String, words: [MarginEndPhraseWord]) -> MarginEndPhraseCut? {
        let tokens = tokenize(words)
        guard let run = trailingTries(in: tokens, includeNearMisses: false) else { return nil }
        return cut(text: text, tokens: tokens, firstTokenIndex: run.firstTokenIndex, startMs: run.startMs)
    }

    /// The cut that drops every token from `firstTokenIndex` on, which start at `startMs`, with the guards of `cut`.
    static func cut(text: String, tokens: [Token], firstTokenIndex first: Int, startMs: Int) -> MarginEndPhraseCut? {
        guard first > 0, first < tokens.count else { return nil }
        let firstWordIndex = tokens[first].wordIndex
        guard firstWordIndex > 0 else { return nil }
        // The phrase must start its own recognised word: one word holding "okay stop" can't be split, and a phrase
        // with no token before it leaves nothing to keep.
        guard tokens[first - 1].wordIndex != tokens[first].wordIndex else { return nil }
        // Cut before the phrase, but never into the last kept word: recogniser times often touch, and 150 ms back
        // from a phrase that starts the moment the word ends would clip it. Overlapping words keep everything.
        let lastKeptEndMs = tokens[first - 1].endMs
        guard lastKeptEndMs <= startMs else { return nil }
        let cutAtMs = max(max(0, startMs - cutLeadMs), lastKeptEndMs)
        guard cutAtMs > 0 else { return nil }
        let droppedTokens = tokens[first...].map(\.text)
        guard let trimmed = textDroppingTrailingTokens(text, expecting: droppedTokens) else { return nil }
        return MarginEndPhraseCut(cutAtMs: cutAtMs, text: trimmed, keptWordCount: firstWordIndex)
    }

    // MARK: Tries (#5593)

    /// How far apart two tries of the run may be: from the end of one to the start of the next. Long enough for the
    /// confirming second, a pause for the checkmark and a retry.
    public static let triesWindowMs = 8_000

    /// The first words a clipped last try may be: the recogniser wrote the opener and the file ended before the closer.
    static let clippedOpeners: Set<String> = ["and", "end", "stop"]

    /// Near misses of the closer that the recogniser has written in a missed try (#5593). Never cut on their own; only
    /// asked about on the Margin sheet. Grows only with recogniser evidence, never by fuzzy matching.
    static let nearClosers: Set<String> = ["margins", "martians", "merchants", "marjorie", "modern"]

    /// Every first word of an accepted phrase.
    static var allOpeners: Set<String> { openersByCloser.values.reduce(into: Set<String>()) { $0.formUnion($1) } }

    /// The kinds of try in a run at the end of a Margin.
    public enum TryKind: Sendable, Equatable {
        /// A phrase the live rule accepts ("stop margin", "And margin?").
        case phrase
        /// A last "and", "end" or "stop" on its own, after a phrase: the file ended before the rest was written.
        case clippedOpener
        /// An opener and a near closer ("and margins"): asked about, never cut on its own.
        case nearMiss
    }

    /// The run of tries at the very end of the words.
    struct TriesRun: Equatable {
        var kinds: [TryKind]
        var firstTokenIndex: Int
        var startMs: Int
        var phraseCount: Int { kinds.filter { $0 == .phrase }.count }
    }

    /// The run of tries that reaches the last token, walking back while each try starts no more than
    /// `triesWindowMs` after the end of the one before it. Any other token ends the run. Nil when the last token
    /// starts no try.
    static func trailingTries(in tokens: [Token], includeNearMisses: Bool) -> TriesRun? {
        guard !tokens.isEmpty else { return nil }
        var kinds: [TryKind] = []
        var end = tokens.count - 1
        var first: Int?
        // A clipped opener is only ever the very last token, its own word, and must follow a phrase.
        if clippedOpeners.contains(tokens[end].text), end >= 1, tokens[end - 1].wordIndex != tokens[end].wordIndex,
           phraseStart(endingAt: end - 1, in: tokens) != nil {
            kinds.append(.clippedOpener)
            first = end
            end -= 1
        }
        while end >= 0 {
            let start: Int
            let kind: TryKind
            if let phrase = phraseStart(endingAt: end, in: tokens) {
                start = phrase
                kind = .phrase
            } else if includeNearMisses, let near = nearMissStart(endingAt: end, in: tokens) {
                start = near
                kind = .nearMiss
            } else {
                break
            }
            if let later = first, tokens[later].startMs - tokens[end].endMs > triesWindowMs { break }
            kinds.append(kind)
            first = start
            end = start - 1
        }
        guard let first, kinds.contains(where: { $0 != .clippedOpener }) else { return nil }
        return TriesRun(kinds: kinds.reversed(), firstTokenIndex: first, startMs: tokens[first].startMs)
    }

    /// The first token of a near-miss try ending at `end`: an opener, then a near closer within `maxWordGapMs`, with
    /// the same pause before an everyday opener as a phrase needs.
    static func nearMissStart(endingAt end: Int, in tokens: [Token]) -> Int? {
        guard end >= 1, nearClosers.contains(tokens[end].text) else { return nil }
        let start = end - 1
        let opener = tokens[start].text
        guard allOpeners.contains(opener), tokens[end].startMs - tokens[start].endMs <= maxWordGapMs else { return nil }
        if pausedOpeners.contains(opener), start > 0, tokens[start].startMs - tokens[start - 1].endMs < andLeadPauseMs {
            return nil
        }
        return start
    }

    /// `text` without its last `expecting.count` word tokens, only when those are exactly `expecting`; the text
    /// before them keeps its own punctuation and loses trailing space. `nil` when they differ or nothing is left.
    static func textDroppingTrailingTokens(_ text: String, expecting: [String]) -> String? {
        let normalised = text.precomposedStringWithCanonicalMapping
        var runs: [(token: String, start: String.Index)] = []
        var current: String.Index?
        var index = normalised.startIndex
        func close(at end: String.Index) {
            guard let start = current else { return }
            current = nil
            let token = normalised[start..<end].lowercased()
                .replacingOccurrences(of: "\u{2019}", with: "'")
                .trimmingCharacters(in: CharacterSet(charactersIn: "'"))
            if !token.isEmpty { runs.append((token, start)) }
        }
        while index < normalised.endIndex {
            let character = normalised[index]
            if character.isLetter || character.isNumber || character == "'" || character == "\u{2019}" {
                if current == nil { current = index }
            } else {
                close(at: index)
            }
            index = normalised.index(after: index)
        }
        close(at: normalised.endIndex)
        guard runs.count > expecting.count, runs.suffix(expecting.count).map(\.token) == expecting else { return nil }
        let cutIndex = runs[runs.count - expecting.count].start
        // Only the end of the kept text is touched, and only what led into the phrase: an opening quote or bracket
        // that touches it ("He said \"stop margin\"") goes with it, then trailing space, then one dash that stood
        // alone ("He said \u{2014} stop margin"). A quote or apostrophe that closes a word, and anything at the start
        // of the text, is the listener's own and stays.
        let touching = Set("\"\u{201C}\u{2018}'([{\u{00AB}")
        var end = cutIndex
        while end > normalised.startIndex {
            let before = normalised.index(before: end)
            guard touching.contains(normalised[before]) else { break }
            end = before
        }
        var kept = String(normalised[..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
        let dashes = Set("\u{2014}\u{2013}-")
        if let last = kept.last, dashes.contains(last) {
            let beforeDash = kept.dropLast()
            if beforeDash.last?.isWhitespace == true {
                kept = String(beforeDash).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return kept.isEmpty ? nil : kept
    }
}

/// The recogniser's results as they arrive, kept short, with the phrase rule run on them (#3940). The window holds
/// the recogniser's current reading of the last few seconds and nothing older, so memory stays flat for a Margin of
/// any length.
///
/// How a result changes it:
/// - A **volatile** result is the recogniser's current guess for the whole unfinished tail. It replaces every word
///   from its start onward, even when it carries no words (a guess revised to nothing retracts the old one, so a stale
///   "stop margin" can't be confirmed). Its start is `resultStartMs`, or its first word's start.
/// - A **final** result replaces only the words inside its own range, so a late final for earlier audio can't delete
///   the newer tail.
public struct MarginEndPhraseWindow: Sendable {
    /// How much of the audio's recent past is kept, plus the one word before it. The rule needs only the phrase and
    /// the word before it (the pause "and martian" needs).
    public static let retainMs = 10_000

    public private(set) var words: [MarginEndPhraseWord] = []

    public init() {}

    /// Takes the next result (none for no new result) and `audioNowMs`, the time through which the recogniser has
    /// delivered results (see `MarginEndPhrase.evaluate`). Gives what the rule says now.
    public mutating func advance(
        audioNowMs: Int,
        hearing batch: [MarginEndPhraseWord] = [],
        isFinal: Bool = false,
        resultStartMs: Int? = nil,
        resultEndMs: Int? = nil
    ) -> MarginEndPhrase.Outcome {
        if let start = resultStartMs ?? batch.first?.startMs {
            if isFinal {
                // A final settles the whole stretch it covers: its range (when the recogniser says it), or at least its
                // words. A guess for that stretch that the final no longer holds is gone, even when the final is empty
                // or shorter than the guess.
                let end = max(resultEndMs ?? 0, batch.map(\.endMs).max() ?? 0)
                words.removeAll { $0.startMs >= start && $0.startMs < end }
            } else {
                words.removeAll { $0.startMs >= start }
            }
            words.append(contentsOf: batch)
            words.sort { $0.startMs < $1.startMs }
        }
        // Forget what is older than the window, but keep the last word before it: with it gone, a phrase's pause
        // check would read "nothing came before" for a word that was said right before.
        let cutoff = audioNowMs - Self.retainMs
        if let lastOld = words.lastIndex(where: { $0.endMs < cutoff }), lastOld > 0 {
            words.removeFirst(lastOld)
        }
        return MarginEndPhrase.evaluate(words: words, audioNowMs: audioNowMs)
    }
}
