import Foundation

/// Finds where a quoted passage starts in words heard from audio (#6376, `docs/quote-links.md`, "Finding the quote in
/// audio"). The server's matcher (`research/B4/server/internal/quote`) is the same rule, and both read
/// `Contracts/fixtures/quote-link/match-cases.json`. Pure.
public enum QuoteHeardMatch {
    /// One heard word with its time in the listener's copy.
    public struct Word: Equatable, Sendable {
        public var text: String
        public var startMs: Int

        public init(_ text: String, startMs: Int) {
            self.text = text
            self.startMs = startMs
        }
    }

    public enum Outcome: Equatable, Sendable {
        case found(startMs: Int, score: Double)
        /// More than one place fits about as well (a line said twice): open at the guess, "about here".
        case ambiguous(startsMs: [Int])
        case notHeard
        /// The quote has too few words to look for.
        case tooShort
    }

    public static let minQuoteTokens = 6
    public static let minScore = 2.0 / 3.0
    public static let samePlaceMs = 10_000
    public static let rivalMargin = 0.1
    public static let backOffPerMissedTokenMs = 300
    /// Extra heard words allowed between the first two matched words before the first is dropped as a loose head.
    public static let maxHeadGap = 1
    public static let minHeadRun = 3

    static let dropped: Set<String> = ["and", "uh", "um", "er", "ah"]
    /// Short, common words that never count as a quote's content words even at 4 letters or more.
    static let stopWords: Set<String> = [
        "that", "this", "with", "from", "have", "were", "they", "them", "then", "than", "there", "their", "what", "when",
        "which", "will", "would", "could", "should", "about", "into", "just", "like", "your", "youre", "know", "some",
        "been", "more", "very", "also", "really", "thing", "things", "kind", "sort", "dont", "thats", "because", "where",
        "these", "those", "only", "even", "much", "well", "here", "over",
    ]

    /// The words of `segments` with times spread across each segment by character position.
    public static func words(of timeline: TranscriptTimeline) -> [Word] {
        var result: [Word] = []
        for segment in timeline.segments.sorted(by: { $0.startMs < $1.startMs }) {
            let pieces = segment.text.split(whereSeparator: \.isWhitespace)
            guard !pieces.isEmpty else { continue }
            let total = max(1, pieces.reduce(0) { $0 + $1.count + 1 })
            let span = max(0, segment.endMs - segment.startMs)
            var offset = 0
            for piece in pieces {
                result.append(Word(String(piece), startMs: segment.startMs + span * offset / total))
                offset += piece.count + 1
            }
        }
        return result
    }

    /// Heard words already split into tokens, so one transcript serves many quotes (a link list's stops) without
    /// tokenizing it again for each.
    public struct HeardTokens: Sendable {
        let tokens: [(token: String, startMs: Int)]

        public init(_ heard: [Word]) {
            var result: [(token: String, startMs: Int)] = []
            for word in heard {
                for token in QuoteHeardMatch.tokens(word.text) { result.append((token, word.startMs)) }
            }
            tokens = result
        }
    }

    public static func find(quote: String, in heard: [Word]) -> Outcome {
        guard tokens(quote).count >= minQuoteTokens else { return .tooShort }
        return find(quote: quote, in: HeardTokens(heard))
    }

    public static func find(quote: String, in heard: HeardTokens) -> Outcome {
        let quoteTokens = tokens(quote)
        guard quoteTokens.count >= minQuoteTokens else { return .tooShort }
        let heardTokens = heard.tokens
        guard !heardTokens.isEmpty else { return .notHeard }
        let firstMs = heardTokens[0].startMs
        let n = quoteTokens.count
        let span = n + max(3, n / 4)
        let content = Set(quoteTokens.indices.filter { isContent(quoteTokens[$0]) })
        let contentNeeded = content.isEmpty ? 0 : Int((Double(content.count) * minScore).rounded(.up))
        let needed = Int((Double(n) * minScore).rounded(.up))

        var candidates: [(startMs: Int, score: Double)] = []
        for start in heardTokens.indices {
            // A place starts on a heard token that matches one of the quote's first tokens.
            guard quoteTokens.prefix(3).contains(where: { same($0, heardTokens[start].token) }) else { continue }
            let window = heardTokens[start..<min(heardTokens.count, start + span)].map(\.token)
            var pairs = alignment(quoteTokens, window)
            pairs = droppingLooseHead(pairs)
            guard pairs.count >= needed, pairs.filter({ content.contains($0.q) }).count >= contentNeeded,
                  let first = pairs.first
            else { continue }
            let at = heardTokens[start + first.h].startMs - first.q * backOffPerMissedTokenMs
            candidates.append((max(firstMs, at), Double(pairs.count) / Double(n)))
        }
        guard !candidates.isEmpty else { return .notHeard }

        // Candidates within `samePlaceMs` of each other are one place; keep each place's best.
        var places: [(startMs: Int, score: Double)] = []
        for candidate in candidates.sorted(by: { $0.startMs < $1.startMs }) {
            if let last = places.last, candidate.startMs - last.startMs < samePlaceMs {
                if candidate.score > last.score { places[places.count - 1] = candidate }
            } else {
                places.append(candidate)
            }
        }
        let ranked = places.sorted { $0.score > $1.score || ($0.score == $1.score && $0.startMs < $1.startMs) }
        let best = ranked[0]
        if ranked.count > 1, ranked[1].score >= best.score - rivalMargin {
            return .ambiguous(startsMs: ranked.filter { $0.score >= best.score - rivalMargin }.map(\.startMs).sorted())
        }
        return .found(startMs: best.startMs, score: best.score)
    }

    // MARK: - Tokens

    public static func tokens(_ text: String) -> [String] {
        let joined = text.replacingOccurrences(of: #"(?<=[\p{L}\p{N}])['’‘ʼ](?=[\p{L}\p{N}])"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "%", with: " percent ")
            .replacingOccurrences(of: "&", with: " and ")
        let folded = TextFolding.folded(spellingGroupedAndDecimalNumbers(joined.precomposedStringWithCompatibilityMapping))
        var result: [String] = []
        for piece in folded.split(separator: " ") {
            let token = String(piece)
            if token.allSatisfy({ $0.isASCII && $0.isNumber }) {
                result.append(contentsOf: numberWords(token))
            } else if !dropped.contains(token) {
                result.append(token)
            }
        }
        return result
    }

    static func isContent(_ token: String) -> Bool {
        token.count >= 4 && !stopWords.contains(token)
    }

    /// Equal; one edit apart at 4 letters or more (two at 8 or more); or one starts the other and the shorter has 5 letters.
    static func same(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        let shorter = min(a.count, b.count)
        if shorter >= 5, a.hasPrefix(b) || b.hasPrefix(a) { return true }
        guard shorter >= 4 else { return false }
        let allowed = shorter >= 8 ? 2 : 1
        guard abs(a.count - b.count) <= allowed else { return false }
        return editDistance(Array(a), Array(b), limit: allowed) <= allowed
    }

    /// A loose head (a word or two matched well before the rest, such as an earlier "for a") is not where the quote starts:
    /// leading runs of fewer than `minHeadRun` matches, cut off from the next match by more than `maxHeadGap` extra heard
    /// words, are dropped.
    static func droppingLooseHead(_ pairs: [(q: Int, h: Int)]) -> [(q: Int, h: Int)] {
        var rest = pairs[...]
        while true {
            var runEnd = rest.startIndex
            while runEnd + 1 < rest.endIndex,
                  rest[runEnd + 1].h - rest[runEnd].h <= rest[runEnd + 1].q - rest[runEnd].q + maxHeadGap { runEnd += 1 }
            let runLength = runEnd - rest.startIndex + 1
            guard runLength < minHeadRun, runEnd + 1 < rest.endIndex else { return Array(rest) }
            rest = rest[(runEnd + 1)...]
        }
    }

    /// The longest in-order matching of quote tokens to heard tokens, as (quote index, heard index) pairs. Of equally long
    /// matchings it takes each word's latest heard place, so a stray earlier copy of a short word isn't the start.
    static func alignment(_ quote: [String], _ heard: [String]) -> [(q: Int, h: Int)] {
        let n = quote.count, m = heard.count
        guard n > 0, m > 0 else { return [] }
        var table = Array(repeating: Array(repeating: 0, count: m + 1), count: n + 1)
        for i in 1...n {
            for j in 1...m {
                table[i][j] = same(quote[i - 1], heard[j - 1]) ? table[i - 1][j - 1] + 1 : max(table[i - 1][j], table[i][j - 1])
            }
        }
        var pairs: [(q: Int, h: Int)] = []
        var i = n, j = m
        while i > 0, j > 0 {
            if same(quote[i - 1], heard[j - 1]), table[i][j] == table[i - 1][j - 1] + 1 {
                pairs.append((i - 1, j - 1))
                i -= 1
                j -= 1
            } else if table[i - 1][j] >= table[i][j - 1] {
                i -= 1
            } else {
                j -= 1
            }
        }
        return pairs.reversed()
    }

    static func editDistance(_ a: [Character], _ b: [Character], limit: Int) -> Int {
        var previous = Array(0...b.count)
        for i in 1...max(1, a.count) where !a.isEmpty {
            var current = [i] + Array(repeating: 0, count: b.count)
            var rowBest = current[0]
            for j in stride(from: 1, through: b.count, by: 1) {
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
                rowBest = min(rowBest, current[j])
            }
            if rowBest > limit { return limit + 1 }
            previous = current
        }
        return a.isEmpty ? b.count : previous[b.count]
    }

    // MARK: - Numbers

    static let ones = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven",
                       "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen"]
    static let tens = ["", "", "twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety"]

    /// A number written with thousands commas or a decimal point, as said: `1,000` → "one thousand" (never read as a
    /// year), `3.5` → "three point five", the digits after the point one by one. The folding split would otherwise
    /// cut it at the comma or point into two numbers ("one zero"). Only a number standing alone (no letter or digit
    /// touching it) changes; every other character is kept. The server's `spellGroupedAndDecimalNumbers` is the same.
    static func spellingGroupedAndDecimalNumbers(_ text: String) -> String {
        let chars = Array(text)
        let n = chars.count
        func isDigit(_ index: Int) -> Bool { index < n && chars[index].isASCII && chars[index].isWholeNumber }
        func isWordCharacter(_ index: Int) -> Bool { index >= 0 && index < n && (chars[index].isLetter || chars[index].isNumber) }
        var out = ""
        var i = 0
        while i < n {
            guard isDigit(i), !isWordCharacter(i - 1) else {
                out.append(chars[i])
                i += 1
                continue
            }
            var j = i
            while isDigit(j) { j += 1 }
            var whole = String(chars[i..<j])
            var grouped = false
            if whole.count <= 3 {
                while j < n, chars[j] == ",", isDigit(j + 1), isDigit(j + 2), isDigit(j + 3), !isDigit(j + 4) {
                    whole += String(chars[(j + 1)...(j + 3)])
                    j += 4
                    grouped = true
                }
            }
            var fraction: String?
            var end = j
            if j < n, chars[j] == ".", isDigit(j + 1) {
                end = j + 1
                while isDigit(end) { end += 1 }
                fraction = String(chars[(j + 1)..<end])
            }
            guard grouped || fraction != nil, !isWordCharacter(end) else {
                out += String(chars[i..<j])
                i = j
                continue
            }
            var words = grouped ? (whole.count <= 6 ? spoken(Int(whole)!) : whole.map { ones[Int(String($0))!] }) : numberWords(whole)
            if let fraction { words += ["point"] + fraction.map { ones[Int(String($0))!] } }
            out += " " + words.joined(separator: " ") + " "
            i = end
        }
        return out
    }

    /// A run of digits as the words a speaker says (`docs/quote-links.md`, "Tokens").
    static func numberWords(_ digits: String) -> [String] {
        guard digits.count <= 6, let value = Int(digits) else { return digits.map { ones[Int(String($0))!] } }
        if digits.count == 4, digits.first != "0" {
            if (1100...1999).contains(value) || (2010...2099).contains(value) {
                let low = value % 100
                return under100(value / 100) + (low == 0 ? ["hundred"] : (low < 10 ? ["oh"] + under100(low) : under100(low)))
            }
        }
        return spoken(value)
    }

    static func spoken(_ value: Int) -> [String] {
        if value < 1_000 { return under1000(value) }
        let rest = value % 1_000
        return under1000(value / 1_000) + ["thousand"] + (rest == 0 ? [] : under1000(rest))
    }

    static func under1000(_ value: Int) -> [String] {
        if value < 100 { return under100(value) }
        let rest = value % 100
        return [ones[value / 100], "hundred"] + (rest == 0 ? [] : under100(rest))
    }

    static func under100(_ value: Int) -> [String] {
        if value < 20 { return [ones[value]] }
        return value % 10 == 0 ? [tens[value / 10]] : [tens[value / 10], ones[value % 10]]
    }
}
