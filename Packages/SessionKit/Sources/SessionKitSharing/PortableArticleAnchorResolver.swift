#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation
import SessionKit

public enum PortableArticleAnchorResolver {
    private static let normalizationLocale = Locale(identifier: "en_US_POSIX")

    public static func normalizedContentSHA256(_ text: String) -> String {
        SHA256.hash(data: Data(normalizedText(text).utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }

    /// Exact-edition hashes are over the unmodified UTF-8 source string whose
    /// character offsets were captured. Normalized hashes identify similar
    /// editions but are never sufficient evidence for reusing raw offsets.
    public static func exactEditionSHA256(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }

    /// Both digests of a text, for the store to keep beside an item (#2506).
    public static func itemTextDigests(_ text: String) -> ItemTextDigests {
        ItemTextDigests(normalizedContentSHA256: normalizedContentSHA256(text), exactEditionSHA256: exactEditionSHA256(text))
    }

    /// Names how `itemTextDigests` hashes, for the store to tell a digest it kept from one this build would make.
    /// Change the number whenever `normalizedText` or either hash changes. The system's major version is part of it
    /// because the folding and the letter classes come from the system's text libraries, which an update can change.
    public static var itemTextDigestFormat: String {
        "1-\(ProcessInfo.processInfo.operatingSystemVersion.majorVersion)"
    }

    public static func resolve(
        anchor: PortableAnchorEvidence,
        in sourceText: String,
        expectedExactEditionSHA256: String?
    ) -> ImportedAnchorResolution {
        resolve(
            anchor: anchor, in: sourceText, expectedExactEditionSHA256: expectedExactEditionSHA256,
            compactIndex: CompactLetterIndex(sourceText)
        )
    }

    /// For callers that place many anchors in one text: they share one `CompactLetterIndex`, which is built only when
    /// an anchor falls through to the separator-free search.
    ///
    /// `quoteStandsAlone` is for a stop's quote, which has no sender's words to check: an assistant copied it as the
    /// passage's name, and `StopLayerReply` has its own length floor. A friend's Margin never sets it (#7234).
    static func resolve(
        anchor: PortableAnchorEvidence,
        in sourceText: String,
        expectedExactEditionSHA256: String?,
        compactIndex: CompactLetterIndex,
        quoteStandsAlone: Bool = false
    ) -> ImportedAnchorResolution {
        if let expectedExactEditionSHA256,
           expectedExactEditionSHA256 == exactEditionSHA256(sourceText),
           let start = anchor.startChar,
           let end = anchor.endChar,
           start >= 0,
           end > start,
           end <= sourceText.count,
           exactTextMatchesOffsets(anchor: anchor, in: sourceText, start: start, end: end) {
            return ImportedAnchorResolution(
                evidenceClass: .articleTextVerified,
                localStartChar: start,
                localEndChar: end,
                confidence: 1
            )
        }

        guard let exact = anchor.exactText?.trimmingCharacters(in: .whitespacesAndNewlines),
              !exact.isEmpty else {
            return resolvePoint(anchor: anchor, in: sourceText, expectedExactEditionSHA256: expectedExactEditionSHA256)
        }
        // A hit is not proof by itself (#7234): a Margin added late in a sentence quotes only its last words, which
        // other sentences hold too. A hit places the Margin only when `isCorroborated`.
        let corroboration = SenderCorroboration(
            anchor: anchor, quote: exact, text: sourceText, quoteStandsAlone: quoteStandsAlone)
        // A short quote's hit inside a word ("the" in "other") is the sender's only where their words before it say
        // so, as when the quote itself starts inside a word. A long quote cut mid-word is still that passage.
        let exactMatches = allRanges(of: exact, in: sourceText).filter {
            isOnWordBoundaries($0, in: sourceText) || corroboration.isCorroborated($0)
        }
        if let range = acceptedMatch(exactMatches, anchor: anchor, in: sourceText, corroboration: corroboration) {
            return resolution(for: range, in: sourceText, confidence: exactMatches.count == 1 ? 0.98 : 0.92)
        }

        let normalizedMatches = normalizedTokenMatches(of: exact, in: sourceText)
        if let match = acceptedMatch(normalizedMatches, anchor: anchor, in: sourceText, corroboration: corroboration) {
            return resolution(for: match, in: sourceText, confidence: normalizedMatches.count == 1 ? 0.88 : 0.84)
        }
        if normalizedMatches.isEmpty {
            // Last resort (#2402): a PDF whose text layer lost its word spaces, on either side, so the quote and the
            // copy hold the same letters but split them into different words.
            let compactMatches = compactLetterMatches(of: exact, in: compactIndex)
            if compactMatches.count == 1, let match = compactMatches.first, corroboration.isCorroborated(match) {
                return resolution(for: match, in: sourceText, confidence: compactMatchConfidence)
            }
            return ImportedAnchorResolution(evidenceClass: .unresolved)
        }
        // Ambiguous holds the whole packet back, so it takes two places the Margin could really be.
        guard normalizedMatches.filter(corroboration.isCorroborated).count > 1 else {
            return ImportedAnchorResolution(evidenceClass: .unresolved)
        }
        return ImportedAnchorResolution(evidenceClass: .ambiguous, isAmbiguous: true)
    }

    /// The hit the Margin goes on: the only one, or the one the sender's surrounding words pick out of several, and in
    /// both cases only when it is corroborated.
    private static func acceptedMatch(
        _ matches: [Range<String.Index>],
        anchor: PortableAnchorEvidence,
        in sourceText: String,
        corroboration: SenderCorroboration
    ) -> Range<String.Index>? {
        let match = matches.count > 1
            ? uniqueContextWinner(ranges: matches, in: sourceText, prefix: anchor.prefix, suffix: anchor.suffix)
            : matches.first
        guard let match, corroboration.isCorroborated(match) else { return nil }
        return match
    }

    /// Whether a hit of the sender's quote is really their passage (#7234): the quote is long enough to identify it by
    /// itself, or the sender's words before it are the words before the hit. A packet with no words before the quote
    /// has only the length to go on, except at the very start of both texts.
    private struct SenderCorroboration {
        /// The floor the app already asks of a quote that has no words around it (`StopLayerReply`).
        private static let longQuoteCharacters = StopLayerReply.minQuoteCharacters
        /// Letters and digits right before the quote that have to agree, three or four words.
        private static let agreeingLetters = 16
        /// A single word with fewer letters than this before the quote agrees by chance too easily, so it must be all
        /// there is since a line starts. Two words count however short ("I am."): a Listening Map sends only two.
        private static let minimumAgreeingLetters = 4
        private static let windowCharacters = 200

        private let text: String
        private let isLong: Bool
        private let prefix: [Character]
        private let prefixIsEnough: Bool
        private let senderStart: Int?

        init(anchor: PortableAnchorEvidence, quote: String, text: String, quoteStandsAlone: Bool) {
            self.text = text
            isLong = quoteStandsAlone || quote.count >= Self.longQuoteCharacters
            prefix = CompactLetterIndex.letters(in: String((anchor.prefix ?? "").suffix(Self.windowCharacters))).map(\.letter)
            prefixIsEnough = prefix.count >= Self.minimumAgreeingLetters
                || (anchor.prefix ?? "").split(whereSeparator: \.isWhitespace).count > 1
            senderStart = anchor.startChar
        }

        func isCorroborated(_ range: Range<String.Index>) -> Bool {
            isLong || precedingWordsAgree(at: range)
        }

        /// The sender's prefix ends where the quote starts, or, for a quote that starts inside a word, at the end of
        /// that word (`SessionEngine.textAnchor`), so both ends are tried.
        func precedingWordsAgree(at range: Range<String.Index>) -> Bool {
            var wordEnd = range.lowerBound
            if wordEnd > text.startIndex, !text[text.index(before: wordEnd)].isWhitespace {
                while wordEnd < text.endIndex, !text[wordEnd].isWhitespace { text.formIndex(after: &wordEnd) }
            }
            return agrees(endingAt: range.lowerBound) || (wordEnd != range.lowerBound && agrees(endingAt: wordEnd))
        }

        private func agrees(endingAt end: String.Index) -> Bool {
            let start = text.index(end, offsetBy: -Self.windowCharacters, limitedBy: text.startIndex) ?? text.startIndex
            func letters(from lower: String.Index) -> [Character] {
                CompactLetterIndex.letters(in: String(text[lower..<end])).map(\.letter)
            }
            if prefixIsEnough {
                let compared = min(Self.agreeingLetters, prefix.count)
                return letters(from: start).suffix(compared) == prefix.suffix(compared)
            }
            if prefix.isEmpty {
                // No words on either side: only the same opening of both texts, at the same offset.
                return start == text.startIndex && letters(from: start).isEmpty
                    && senderStart == text.distance(from: text.startIndex, to: end)
            }
            // One short word: it must be all there is since a line starts, which is where the sender's words were cut
            // under a heading (`SessionEngine.textAnchorShoulder`).
            var lineStarts = text[start..<end].indices.filter { text[$0].isNewline }.map { text.index(after: $0) }
            if start == text.startIndex { lineStarts.append(start) }
            return lineStarts.contains { letters(from: $0) == prefix }
        }
    }

    /// Whether a hit starts and ends between words. Scripts written without spaces (Chinese, Japanese, Thai) have no
    /// such boundary to check.
    private static func isOnWordBoundaries(_ range: Range<String.Index>, in text: String) -> Bool {
        func splitsAWord(_ left: Character, _ right: Character) -> Bool {
            isLetterOrNumber(left) && isLetterOrNumber(right) && !isUnspaced(left) && !isUnspaced(right)
        }
        if range.lowerBound > text.startIndex,
           splitsAWord(text[text.index(before: range.lowerBound)], text[range.lowerBound]) { return false }
        if range.upperBound < text.endIndex,
           splitsAWord(text[text.index(before: range.upperBound)], text[range.upperBound]) { return false }
        return true
    }

    private static func isUnspaced(_ character: Character) -> Bool {
        guard let value = character.unicodeScalars.first?.value else { return false }
        switch value {
        case 0x0E00...0x0EFF, 0x1000...0x109F, 0x1780...0x17FF, 0x3040...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF,
             0xF900...0xFAFF, 0x20000...0x3FFFF:
            return true
        default:
            return false
        }
    }

    /// A zero-width anchor with no quote, as a build before #5558 sent a voice Margin made after the voice read to the end
    /// or during a narration aside or overview. On the sender's exact edition its offset is the point; elsewhere the
    /// point is where the text before it ends (or the text after it starts), when that text occurs once. Either way it
    /// is placed on the sentence starting there (the last sentence at the very end), as the sender's build now sends it
    /// (`PointAnchorSpan`). Only a point on the item's own text: a turn's offsets are into the generated reply, so the
    /// exporter never widens one and neither does this.
    private static func resolvePoint(
        anchor: PortableAnchorEvidence,
        in sourceText: String,
        expectedExactEditionSHA256: String?
    ) -> ImportedAnchorResolution {
        guard [.text, .transcript].contains(anchor.anchorType),
              let start = anchor.startChar, anchor.endChar == start, start >= 0 else {
            return ImportedAnchorResolution(evidenceClass: .unresolved)
        }
        let placed: (point: Int, confidence: Double)?
        if let expectedExactEditionSHA256, start <= sourceText.count,
           expectedExactEditionSHA256 == exactEditionSHA256(sourceText) {
            placed = (start, 1)
        } else if let end = uniqueContextMatch(anchor.prefix, in: sourceText)?.upperBound {
            placed = (sourceText.distance(from: sourceText.startIndex, to: end), pointContextConfidence)
        } else if let begin = uniqueContextMatch(anchor.suffix, in: sourceText)?.lowerBound {
            placed = (sourceText.distance(from: sourceText.startIndex, to: begin), pointContextConfidence)
        } else {
            placed = nil
        }
        guard let placed,
              let span = PointAnchorSpan.span(in: sourceText, at: placed.point) else {
            return ImportedAnchorResolution(evidenceClass: .unresolved)
        }
        return ImportedAnchorResolution(
            evidenceClass: .articleTextVerified,
            localStartChar: span.lowerBound,
            localEndChar: span.upperBound,
            confidence: placed.confidence
        )
    }

    /// The context words of a point anchor occur once in the copy, word for word or by their normalized words.
    private static let pointContextConfidence = 0.84
    /// Words the context needs before its one hit counts: fewer can occur once by chance.
    private static let pointContextMinimumWords = 4

    private static func uniqueContextMatch(_ context: String?, in sourceText: String) -> Range<String.Index>? {
        guard let context = context?.trimmingCharacters(in: .whitespacesAndNewlines),
              normalizedTokens(in: context).count >= pointContextMinimumWords else { return nil }
        let exact = allRanges(of: context, in: sourceText)
        if exact.count == 1 { return exact[0] }
        guard exact.isEmpty else { return nil }
        let normalized = normalizedTokenMatches(of: context, in: sourceText)
        return normalized.count == 1 ? normalized[0] : nil
    }

    /// Below the token match (0.88): it ignores where the words break, and it takes only a unique hit.
    private static let compactMatchConfidence = 0.8
    /// Letters and digits a quote needs before the separator-free search is trusted. A shorter run lands inside
    /// unrelated words too easily once the spaces are gone.
    private static let compactMatchMinimumLength = 12

    private static func resolution(
        for range: Range<String.Index>,
        in text: String,
        confidence: Double
    ) -> ImportedAnchorResolution {
        ImportedAnchorResolution(
            evidenceClass: .articleTextVerified,
            localStartChar: text.distance(from: text.startIndex, to: range.lowerBound),
            localEndChar: text.distance(from: text.startIndex, to: range.upperBound),
            confidence: confidence
        )
    }

    private static func exactTextMatchesOffsets(
        anchor: PortableAnchorEvidence,
        in sourceText: String,
        start: Int,
        end: Int
    ) -> Bool {
        guard let exactText = anchor.exactText else { return true }
        let lower = sourceText.index(sourceText.startIndex, offsetBy: start)
        let upper = sourceText.index(sourceText.startIndex, offsetBy: end)
        return sourceText[lower..<upper] == exactText
    }

    private static func uniqueContextWinner(
        ranges: [Range<String.Index>],
        in text: String,
        prefix: String?,
        suffix: String?
    ) -> Range<String.Index>? {
        let scored = ranges.map { range in
            (range, contextScore(range: range, in: text, prefix: prefix, suffix: suffix))
        }.sorted { lhs, rhs in lhs.1 > rhs.1 }
        guard let first = scored.first, first.1 > 0 else { return nil }
        let runnerUp = scored.dropFirst().first?.1 ?? -1
        return first.1 - runnerUp >= 0.25 ? first.0 : nil
    }

    private static func contextScore(
        range: Range<String.Index>,
        in text: String,
        prefix: String?,
        suffix: String?
    ) -> Double {
        var scores: [Double] = []
        if let prefix, !prefix.isEmpty {
            let length = min(prefix.count, text.distance(from: text.startIndex, to: range.lowerBound))
            let start = text.index(range.lowerBound, offsetBy: -length)
            scores.append(similarity(normalizedText(String(text[start..<range.lowerBound])), normalizedText(prefix)))
        }
        if let suffix, !suffix.isEmpty {
            let length = min(suffix.count, text.distance(from: range.upperBound, to: text.endIndex))
            let end = text.index(range.upperBound, offsetBy: length)
            scores.append(similarity(normalizedText(String(text[range.upperBound..<end])), normalizedText(suffix)))
        }
        return scores.isEmpty ? 0 : scores.reduce(0, +) / Double(scores.count)
    }

    private static func similarity(_ lhs: String, _ rhs: String) -> Double {
        guard !lhs.isEmpty || !rhs.isEmpty else { return 1 }
        let lhsWords = Set(lhs.split(separator: " ").map(String.init))
        let rhsWords = Set(rhs.split(separator: " ").map(String.init))
        let union = lhsWords.union(rhsWords)
        guard !union.isEmpty else { return 0 }
        return Double(lhsWords.intersection(rhsWords).count) / Double(union.count)
    }

    private static func allRanges(of needle: String, in haystack: String) -> [Range<String.Index>] {
        guard !needle.isEmpty else { return [] }
        var ranges: [Range<String.Index>] = []
        var cursor = haystack.startIndex
        while cursor < haystack.endIndex,
              let range = haystack.range(of: needle, range: cursor..<haystack.endIndex) {
            ranges.append(range)
            cursor = range.upperBound
        }
        return ranges
    }

    private static func normalizedTokenMatches(
        of quote: String,
        in source: String
    ) -> [Range<String.Index>] {
        let quoteTokens = normalizedTokens(in: quote).map(\.value)
        let sourceTokens = normalizedTokens(in: source)
        guard !quoteTokens.isEmpty, sourceTokens.count >= quoteTokens.count else { return [] }
        return (0...(sourceTokens.count - quoteTokens.count)).compactMap { start in
            let candidate = sourceTokens[start..<(start + quoteTokens.count)].map(\.value)
            guard candidate == quoteTokens else { return nil }
            return sourceTokens[start].range.lowerBound..<sourceTokens[start + quoteTokens.count - 1].range.upperBound
        }
    }

    /// Matches the quote's letters and digits, with every space and punctuation mark dropped from both sides, and maps
    /// the hit back to the copy's own characters. It is the only tier that can bridge `standardtoolfordescribing`
    /// and `standard tool for describing`. Only a unique hit counts: where the words break is no longer evidence.
    private static func compactLetterMatches(
        of quote: String,
        in index: CompactLetterIndex
    ) -> [Range<String.Index>] {
        let needle = CompactLetterIndex.letters(in: quote).map(\.letter)
        guard needle.count >= compactMatchMinimumLength else { return [] }
        let source = index.text
        let haystack = index.letters
        guard haystack.count >= needle.count else { return [] }
        let quoteRuns = letterRuns(in: quote)
        var matches: [Range<String.Index>] = []
        var start = 0
        let lastStart = haystack.count - needle.count
        while start <= lastStart {
            if haystack[start].letter == needle[0],
               (1..<needle.count).allSatisfy({ haystack[start + $0].letter == needle[$0] }) {
                let lastCharacter = haystack[start + needle.count - 1].at
                let range = haystack[start].at..<source.index(after: lastCharacter)
                // Where the copy breaks its words the way the quote does, the word search should have found the hit, so
                // one that starts or ends inside a word ("data" for "a") is letters lining up by chance.
                let startsInsideWord = range.lowerBound > source.startIndex
                    && isLetterOrNumber(source[source.index(before: range.lowerBound)])
                let endsInsideWord = range.upperBound < source.endIndex && isLetterOrNumber(source[range.upperBound])
                if !(startsInsideWord || endsInsideWord) || letterRuns(in: source[range]) != quoteRuns {
                    matches.append(range)
                    // Two hits are already not unique; there is no need to find a third.
                    if matches.count > 1 { break }
                }
            }
            start += 1
        }
        return matches
    }

    private static func isLetterOrNumber(_ character: Character) -> Bool { character.isLetter || character.isNumber }

    private static func letterRuns<S: StringProtocol>(in text: S) -> Int {
        var runs = 0
        var inRun = false
        for character in text {
            let isLetter = isLetterOrNumber(character)
            if isLetter && !inRun { runs += 1 }
            inRun = isLetter
        }
        return runs
    }

    private static func normalizedTokens(in text: String) -> [(value: String, range: Range<String.Index>)] {
        guard let expression = try? NSRegularExpression(pattern: #"[\p{L}\p{N}]+"#) else { return [] }
        let fullRange = NSRange(text.startIndex..<text.endIndex, in: text)
        return expression.matches(in: text, range: fullRange).compactMap { match in
            guard let range = Range(match.range, in: text) else { return nil }
            let value = text[range]
                .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: normalizationLocale)
                .lowercased(with: normalizationLocale)
            return (value, range)
        }
    }

    /// One folding for packets and drafts (#5523): `TextFolding` is the rule, unchanged from what this held before.
    private static func normalizedText(_ text: String) -> String {
        TextFolding.folded(text)
    }
}

/// The folded letters and digits of a text, each with the character it came from. Built once, on first use, for a text
/// that several anchors are placed in (#2402).
final class CompactLetterIndex {
    let text: String
    private var built: [(letter: Character, at: String.Index)]?

    init(_ text: String) { self.text = text }

    var letters: [(letter: Character, at: String.Index)] {
        if let built { return built }
        let letters = Self.letters(in: text)
        built = letters
        return letters
    }

    private static let normalizationLocale = Locale(identifier: "en_US_POSIX")

    /// A letter that folds to two, like a sharp s, keeps one source character for both.
    static func letters(in text: String) -> [(letter: Character, at: String.Index)] {
        var result: [(letter: Character, at: String.Index)] = []
        result.reserveCapacity(text.utf8.count)
        // Folding goes through Foundation, so each distinct non-ASCII character is folded once (a CJK page repeats few).
        var folded: [Character: [Character]] = [:]
        var index = text.startIndex
        while index < text.endIndex {
            let next = text.index(after: index)
            let character = text[index]
            if let ascii = character.asciiValue {
                switch ascii {
                case 0x30...0x39, 0x61...0x7A: result.append((character, index))
                case 0x41...0x5A: result.append((Character(UnicodeScalar(ascii + 0x20)), index))
                default: break
                }
            } else if character.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) }) {
                let letters: [Character]
                if let known = folded[character] {
                    letters = known
                } else {
                    letters = Array(String(character)
                        .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: normalizationLocale)
                        .lowercased(with: normalizationLocale))
                        .filter { $0.isLetter || $0.isNumber }
                    folded[character] = letters
                }
                for letter in letters { result.append((letter, index)) }
            }
            index = next
        }
        return result
    }
}

public enum ImportedItemResolver {
    public static func pending(
        interjections: [SharedInterjectionPackageRecord]
    ) -> ImportedPackageSourceResolution {
        result(
            status: .pending,
            interjections: interjections,
            evidenceClass: .unresolved
        )
    }

    public static func resolve(
        item: SharedItemIdentity,
        interjections: [SharedInterjectionPackageRecord],
        against localItem: SharedItemIdentity,
        itemText: String?
    ) -> ImportedPackageSourceResolution {
        // A packet that names no work is placed by what it answers (`ReplyParentItemMatch`) or by the listener's pick,
        // never by matching, so the item it was put on is its item (#6969).
        guard mayHold(item, on: localItem) else {
            return result(status: .wrongSource, interjections: interjections, evidenceClass: .unresolved)
        }
        if item.itemType == .other, item.durationMs != nil {
            let resolutions = Dictionary(uniqueKeysWithValues: interjections.map { record in
                (record.packageScopedId, ExactLocalAudioImport.resolution(
                    anchor: record.anchor, source: item, recipient: localItem
                ))
            })
            return ImportedPackageSourceResolution(
                status: resolutions.values.allSatisfy { $0.evidenceClass == .exactEdition } ? .resolved : .contextOnly,
                anchorsByPackageScopedId: resolutions
            )
        }
        guard item.itemType != .podcast, let itemText else {
            return result(status: .contextOnly, interjections: interjections, evidenceClass: .unresolved)
        }
        let compactIndex = CompactLetterIndex(itemText)
        let resolutions = Dictionary(uniqueKeysWithValues: interjections.map { record in
            (record.packageScopedId, PortableArticleAnchorResolver.resolve(
                anchor: record.anchor,
                in: itemText,
                expectedExactEditionSHA256: item.exactEditionSHA256,
                compactIndex: compactIndex
            ))
        })
        if resolutions.values.contains(where: \.isAmbiguous) {
            return ImportedPackageSourceResolution(status: .ambiguous, anchorsByPackageScopedId: resolutions)
        }
        let status: ImportedSourceResolutionStatus = resolutions.values.allSatisfy {
            $0.evidenceClass == .articleTextVerified
        } ? .resolved : .contextOnly
        return ImportedPackageSourceResolution(status: status, anchorsByPackageScopedId: resolutions)
    }

    private static func result(
        status: ImportedSourceResolutionStatus,
        interjections: [SharedInterjectionPackageRecord],
        evidenceClass: AnchorResolutionEvidenceClass
    ) -> ImportedPackageSourceResolution {
        ImportedPackageSourceResolution(
            status: status,
            anchorsByPackageScopedId: Dictionary(uniqueKeysWithValues: interjections.map {
                ($0.packageScopedId, ImportedAnchorResolution(evidenceClass: evidenceClass))
            })
        )
    }

    /// A packet item with nothing that names a work: no address, no file, no GUID, no text digest, no source. The web
    /// listener writes its answers as `podcast` items (`Web/src/packet/write.ts`), so an answer to a Margin on an item
    /// with no web address (pasted text, a file, the built-in welcome) carries only a title, and no row could stand
    /// for it: the reply box dropped it as `item_missing` (#6969). Such a packet can't name another work, so the
    /// parents it answers decide; one that names anything still has to be the same work as the row.
    public static func namesNoWork(_ item: SharedItemIdentity) -> Bool {
        [item.canonicalURL, item.originalURL, item.enclosureURL, item.episodeGUID, item.normalizedContentSHA256,
         item.exactEditionSHA256].allSatisfy { ($0 ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            && item.source == nil
    }

    /// Whether a packet's Margins may sit on `localItem`, once it has been chosen (by a match, the Margins it answers,
    /// or the listener's pick): a packet that names no work goes where it was put, and one that names a work must be
    /// that work. Every check made after the item is chosen reads this, never `canRepresentSameWork` alone, so the
    /// preview, Accept, a club post and the duplicate check agree with the import (#6969 audit on 1e28300: Android's
    /// Accept refused the item its preview offered).
    public static func mayHold(_ packageItem: SharedItemIdentity, on localItem: SharedItemIdentity) -> Bool {
        namesNoWork(packageItem) || canRepresentSameWork(packageItem, localItem)
    }

    public static func canRepresentSameWork(
        _ packageItem: SharedItemIdentity,
        _ localItem: SharedItemIdentity
    ) -> Bool {
        if let packageEdition = packageItem.exactEditionSHA256,
           let localEdition = localItem.exactEditionSHA256,
           packageEdition == localEdition {
            return true
        }
        if let packageContent = packageItem.normalizedContentSHA256,
           let localContent = localItem.normalizedContentSHA256,
           packageContent == localContent {
            return true
        }
        // A listener's own audio file counts as the episode when they linked it to that episode (#755):
        // it keeps the file's `.other` type, and only a linked file also carries a GUID.
        if packageItem.itemType == .podcast,
           localItem.itemType == .podcast || (localItem.itemType == .other && localItem.episodeGUID != nil),
           let packageGUID = packageItem.episodeGUID,
           let localGUID = localItem.episodeGUID {
            // Feeds reuse short GUIDs (#177), so another show's title rules the pair out unless the packet is
            // linkless (a private feed, whose show each subscriber's feed can title for them) and the same title
            // and the same publish day, both present, back the GUID.
            return (packageGUID == localGUID
                && (guidShowsAreCompatible(packageItem.showTitle, localItem.showTitle)
                    || (privateFeedTitlesAgree(packageItem, localItem) && publishDaysMatch(packageItem, localItem)))
                && guidDurationsAreCompatible(packageItem.durationMs, localItem.durationMs))
                || sameEpisodeInAnotherEdition(packageItem, localItem)
        }
        if sameEpisodeFile(packageItem, localItem) { return true }
        // A page link names an episode's audio only for a podcast packet; an article, PDF or EPUB that shares
        // the page is another work, so it never lands on the listener's audio file (#755).
        if localItem.itemType == .other, [.text, .pdf, .epub].contains(packageItem.itemType) { return false }
        guard let packageURL = packageItem.canonicalURL,
              let localURL = localItem.canonicalURL else {
            return privateFeedEpisodesAgree(packageItem, localItem)
        }
        return normalizedURL(packageURL) == normalizedURL(localURL)
    }

    /// A friend's packet for a feed episode names it by its page (`canonicalURL`), with the audio in `enclosureURL`;
    /// a listener who adds that episode by its audio link has no GUID and the audio as its address, so neither the
    /// GUID nor the page could match them (#6291). The same audio file (after redirect prefixes and tracking queries
    /// come off, `PodcastEnclosureIdentity`, and only a link that names one file) of a podcast packet, with lengths that agree, is the same episode. Only
    /// when the two GUIDs can't be compared: two GUIDs that disagree keep the episodes apart, as before. A packet that
    /// is not a podcast never matches this way, so an article, PDF or EPUB never lands on audio (#755). When the Library
    /// holds the episode twice (from its feed and by its audio link), both match, and `SharedPacketItemMatcher` picks
    /// the one at the packet's own address.
    static func sameEpisodeFile(_ packageItem: SharedItemIdentity, _ localItem: SharedItemIdentity) -> Bool {
        guard packageItem.itemType == .podcast,
              localItem.itemType == .podcast || localItem.itemType == .other,
              isBlank(packageItem.episodeGUID) || isBlank(localItem.episodeGUID),
              PodcastEnclosureIdentity.namesOneFile(packageItem.enclosureURL),
              PodcastEnclosureIdentity.sameFile(packageItem.enclosureURL, localItem.enclosureURL) else { return false }
        // A show that points every episode at one file (a live stream's `live.mp3`) would make all of them one file:
        // two publish days that are both known and differ are two episodes.
        if publishDay(packageItem.publishedAt) != nil, publishDay(localItem.publishedAt) != nil,
           !publishDaysMatch(packageItem, localItem) { return false }
        return guidDurationsAreCompatible(packageItem.durationMs, localItem.durationMs)
    }

    /// One episode published in several feed editions (MP3, Opus, Ogg), each with its own GUID: Hacker Public Radio
    /// uses the enclosure address as the GUID, so the MP3 and Opus copies of HPR4777 never share one (#5286). The
    /// episode's page names the episode for every edition, but a show may give every episode its homepage as the
    /// page, so the page alone is not enough: the same page, the same non-blank title and the same publish day (both
    /// present), with no show title or length that disagrees, are one episode. Any of them missing or different keeps
    /// the editions apart, as before.
    static func sameEpisodeInAnotherEdition(_ packageItem: SharedItemIdentity, _ localItem: SharedItemIdentity) -> Bool {
        guard packageItem.itemType == .podcast, localItem.itemType == .podcast,
              let packagePage = packageItem.canonicalURL, let localPage = localItem.canonicalURL,
              !isBlank(packagePage), normalizedURL(packagePage) == normalizedURL(localPage),
              // A page that is itself the audio file names one edition only.
              !PodcastEnclosureIdentity.sameFile(packagePage, packageItem.enclosureURL),
              !PodcastEnclosureIdentity.sameFile(localPage, localItem.enclosureURL) else { return false }
        return SharedItemTitle.agree(packageItem.title, localItem.title, by: titlesMatch)
            && publishDaysMatch(packageItem, localItem)
            && guidShowsAreCompatible(packageItem.showTitle, localItem.showTitle)
            && guidDurationsAreCompatible(packageItem.durationMs, localItem.durationMs)
    }

    /// A podcast packet from a private feed names its episode by nothing but words: #168 drops every
    /// link, and a GUID that is itself a link. The listener who pastes their own feed adds that
    /// episode (#454), so with no link or GUID on the packet, the same title backed by the same show
    /// or the same publish day is the same episode. A day or a length that disagrees rules it out.
    /// A show title that differs does not: subscribers' feeds can title the show for each of them.
    static func privateFeedEpisodesAgree(_ packageItem: SharedItemIdentity, _ localItem: SharedItemIdentity) -> Bool {
        guard hasNoLinks(packageItem), isBlank(packageItem.episodeGUID),
              privateFeedTitlesAgree(packageItem, localItem) else { return false }
        guard LinkedEpisode.lengthsAgree(packageItem.durationMs, localItem.durationMs) else { return false }
        var corroborated = false
        if let packageDay = publishDay(packageItem.publishedAt), let localDay = publishDay(localItem.publishedAt) {
            guard packageDay == localDay else { return false }
            corroborated = true
        }
        if let packageShow = foldedShowTitle(packageItem.showTitle), let localShow = foldedShowTitle(localItem.showTitle),
           packageShow == localShow {
            corroborated = true
        }
        return corroborated
    }

    /// A packet whose podcast had no link the recipient could open, and the same non-blank title on both sides.
    private static func privateFeedTitlesAgree(_ packageItem: SharedItemIdentity, _ localItem: SharedItemIdentity) -> Bool {
        guard packageItem.itemType == .podcast, localItem.itemType == .podcast, hasNoLinks(packageItem) else { return false }
        return SharedItemTitle.agree(packageItem.title, localItem.title, by: titlesMatch)
    }

    /// The same non-blank title once case, accents, width and punctuation are folded away.
    private static func titlesMatch(_ first: String, _ second: String) -> Bool {
        let title = comparableTitle(first)
        return !title.isEmpty && title == comparableTitle(second)
    }

    /// Both sides name a publish day, and it is the same day.
    private static func publishDaysMatch(_ packageItem: SharedItemIdentity, _ localItem: SharedItemIdentity) -> Bool {
        guard let packageDay = publishDay(packageItem.publishedAt), let localDay = publishDay(localItem.publishedAt) else { return false }
        return packageDay == localDay
    }

    private static func hasNoLinks(_ item: SharedItemIdentity) -> Bool {
        [item.canonicalURL, item.originalURL, item.enclosureURL, item.source?.canonicalURL].allSatisfy(isBlank)
    }

    private static func isBlank(_ value: String?) -> Bool {
        (value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "").isEmpty
    }

    private static func comparableTitle(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .unicodeScalars
            .map { CharacterSet.alphanumerics.contains($0) ? String($0) : " " }
            .joined()
            .split(separator: " ")
            .joined(separator: " ")
    }

    /// The UTC calendar day an ISO 8601 or RSS timestamp names; nil when it is neither, which neither agrees nor disagrees.
    private static func publishDay(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        let plain = ISO8601DateFormatter()
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let rss = DateFormatter()
        rss.locale = Locale(identifier: "en_US_POSIX")
        rss.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        if let date = plain.date(from: trimmed) ?? fractional.date(from: trimmed) ?? rss.date(from: trimmed) {
            return String(plain.string(from: date).prefix(10))
        }
        let parts = trimmed.split(separator: "-")
        guard trimmed.count == 10, parts.count == 3, parts.allSatisfy({ Int($0) != nil }) else { return nil }
        return trimmed
    }

    /// A GUID names an episode, but some feeds reuse one for a trailer or a different cut (#177).
    /// Dynamically inserted ads change an episode's length by minutes, so only a length more than
    /// 20% apart rejects the match; placement inside the episode is the audio evidence's job.
    /// An unknown length on either side keeps the GUID match.
    /// GUIDs are unique only within a feed; some feeds use short ones like "42". When both sides
    /// know the show, a different show rules the match out. Import paths clean a feed's title
    /// differently (Following drops tags and decodes `&amp;`; a direct RSS add keeps CDATA text as
    /// written), so both titles get the same cleanup before they're compared.
    /// The web app files an episode it knows only from a friend's packet under a holder titled "Shared by <sender>"
    /// or "Shared with you", and its replies wrote that holder's title as the packet's show (#4689). It names no show,
    /// so it never rules a GUID match out; files already sent carry it too.
    static func guidShowsAreCompatible(_ lhs: String?, _ rhs: String?) -> Bool {
        guard let lhs = foldedShowTitle(lhs), let rhs = foldedShowTitle(rhs),
              !isWebSharedHolderTitle(lhs), !isWebSharedHolderTitle(rhs) else { return true }
        return lhs == rhs
    }

    /// A folded show title that is the web app's holder for friends' episodes, not a show's own (#4689).
    static func isWebSharedHolderTitle(_ folded: String) -> Bool {
        let prefix = "shared by "
        return folded == "shared with you" || (folded.hasPrefix(prefix) && folded.count > prefix.count)
    }

    /// A show title with entities decoded, tags and extra spaces dropped, and case and accents folded;
    /// nil when nothing is left.
    static func foldedShowTitle(_ value: String?) -> String? {
        // Entities first, then tags, so `&lt;b&gt;` and an already decoded `<b>` end up alike.
        let cleaned = value?
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        return cleaned?.isEmpty == false ? cleaned : nil
    }

    static func guidDurationsAreCompatible(_ lhs: Int?, _ rhs: Int?) -> Bool {
        LinkedEpisode.lengthsAgree(lhs, rhs)
    }

    private static func normalizedURL(_ value: String) -> String {
        guard var components = URLComponents(string: value) else { return value }
        components.fragment = nil
        components.scheme = components.scheme?.lowercased()
        components.host = components.host?.lowercased()
        var result = components.string ?? value
        while result.hasSuffix("/") { result.removeLast() }
        return result
    }
}
