import Foundation

/// Links the writer put side by side in one sentence ("a long history of implementing", four links to four pages),
/// drawn by the Timeline as one card with the phrase and one row per destination (#5537). Before, each was a card of
/// its own, which read as one link split into four.
///
/// A run groups rows, never addresses: every element keeps its own URL, id and row. Built from the elements the store
/// already keeps, so items imported by earlier builds get runs at once and nothing is saved.
public struct TimelineLinkRun: Equatable, Sendable, Identifiable {
    /// The links in source order: two or more.
    public let elements: [SourceElement]
    /// The words around the links, from up to three words before the first to up to three after the last, in one
    /// sentence: "…has built a long history of implementing safeguards before any…".
    public let phrase: String
    /// Where each element's words sit in `phrase`, in Characters, one per element and in the same order.
    public let phraseRanges: [Range<Int>]
    /// The host every link shares ("anthropic.com"), or nil when they differ or one has none.
    public let sharedHost: String?
    /// What each row shows after the words: the path when the header names the host, otherwise host and path.
    public let destinations: [String]
    /// Each link's host and path, for VoiceOver and the accessibility-size rows.
    public let fullDestinations: [String]

    public var id: String { elements[0].id }

    /// A run of more than `foldThreshold` links shows `foldedRowCount` rows and an "N more links" row.
    public static let foldThreshold = 5
    public static let foldedRowCount = 4

    /// How many rows are drawn: all of them up to the threshold, or the first four of a folded run.
    public func visibleRowCount(expanded: Bool) -> Int {
        expanded || elements.count <= Self.foldThreshold ? elements.count : Self.foldedRowCount
    }

    /// How many rows the "N more links" row stands for; 0 when there is no such row.
    public func hiddenRowCount(expanded: Bool) -> Int {
        elements.count - visibleRowCount(expanded: expanded)
    }

    /// The phrase as VoiceOver reads it: no ellipses.
    public var spokenPhrase: String {
        var value = Substring(phrase)
        if value.hasPrefix("…") { value = value.dropFirst() }
        if value.hasSuffix("…") { value = value.dropLast() }
        return String(value)
    }
}

/// One Timeline row's worth of page elements: an element on its own, or a run of adjacent links.
public enum TimelineElementGroup: Equatable, Sendable {
    case single(SourceElement)
    case run(TimelineLinkRun)
}

/// Finds the runs (#5537). A link joins the one before it only when all of these hold: both links' words are really at
/// their start in the text, neither label was shortened, both sit in the same entry with no chapter start, picture,
/// embed or table between them, and the words between them are at most three, with no line break, table "|" or
/// sentence end. Everything else stays a row of its own, as before.
public enum TimelineLinkRuns {
    /// The most words between two links of one run, and of context on each side of the phrase.
    public static let maximumWordsBetween = 3
    public static let contextWords = 3

    /// The source's elements as Timeline rows, in text order. `chapterStarts` are the item's chapter starts in
    /// Characters: a chapter starting between two links splits them.
    public static func groups(in source: TimelineSourceContent, chapterStarts: [Int] = []) -> [TimelineElementGroup] {
        let starts = chapterStarts.sorted()
        var characters: [String: [Character]] = [:]
        var result: [TimelineElementGroup] = []
        var pending: [Anchored] = []

        func flush() {
            defer { pending.removeAll(keepingCapacity: true) }
            guard let first = pending.first else { return }
            if pending.count == 1 {
                result.append(.single(first.element))
            } else {
                result.append(.run(makeRun(pending)))
            }
        }

        let ordered = source.elements.enumerated().sorted {
            $0.element.start == $1.element.start ? $0.offset < $1.offset : $0.element.start < $1.element.start
        }.map(\.element)
        for element in ordered {
            guard element.kind == .link else {
                flush()
                result.append(.single(element))
                continue
            }
            guard let anchored = anchor(element, in: source, cache: &characters) else {
                flush()
                result.append(.single(element))
                continue
            }
            if let previous = pending.last, joins(previous, anchored, chapterStarts: starts) {
                pending.append(anchored)
            } else {
                flush()
                pending.append(anchored)
            }
        }
        flush()
        return result
    }

    // MARK: Destinations

    /// What a row shows for `url`: the path (with query and fragment) when the header names its host, else host and path.
    /// Percent-escapes are decoded for display only; the address that opens is the element's own.
    public static func destination(url: String, sharedHost: String?) -> String {
        guard let parts = parts(of: url) else { return fullDestination(url: url) }
        if let sharedHost, parts.host == sharedHost {
            let tail = trimmingSlash(parts.tail)
            return tail.isEmpty ? parts.host : tail
        }
        return trimmingSlash(parts.host + parts.tail)
    }

    /// Host and path, with no scheme, one leading "www." dropped and no trailing "/". A URL with no host shows without its
    /// scheme.
    public static func fullDestination(url: String) -> String {
        if let parts = parts(of: url) { return trimmingSlash(parts.host + parts.tail) }
        var value = url.replacingOccurrences(of: #"^[A-Za-z][A-Za-z0-9+.\-]*:(?://)?"#, with: "", options: .regularExpression)
        value = value.removingPercentEncoding ?? value
        return trimmingSlash(value)
    }

    private static func parts(of url: String) -> (host: String, tail: String)? {
        guard let components = URLComponents(string: url), let rawHost = components.host, !rawHost.isEmpty else { return nil }
        let lowered = rawHost.lowercased()
        let host = lowered.hasPrefix("www.") && lowered.count > 4 ? String(lowered.dropFirst(4)) : lowered
        func decoded(_ value: String) -> String { value.removingPercentEncoding ?? value }
        var tail = decoded(components.percentEncodedPath)
        if let query = components.percentEncodedQuery { tail += "?" + decoded(query) }
        if let fragment = components.percentEncodedFragment { tail += "#" + decoded(fragment) }
        return (host, tail)
    }

    private static func trimmingSlash(_ value: String) -> String {
        value.hasSuffix("/") ? String(value.dropLast()) : value
    }

    // MARK: Grouping

    /// A link whose words were found at its start, with its entry's text.
    private struct Anchored {
        let element: SourceElement
        let entryId: String
        let characters: [Character]
        /// The words' start and end in `characters`.
        let lower: Int
        let upper: Int
    }

    /// The link with its words located, or nil when its words aren't at its start (the parser's fall-back to the line
    /// start) or its label was shortened: such a link stays a row of its own.
    private static func anchor(_ element: SourceElement, in source: TimelineSourceContent,
                               cache: inout [String: [Character]]) -> Anchored? {
        let label = Array(element.label)
        guard !label.isEmpty, element.label.last != "…", let entry = source.entry(atCharacter: element.start) else { return nil }
        let characters: [Character]
        if let cached = cache[entry.id] {
            characters = cached
        } else {
            characters = Array(entry.text)
            cache[entry.id] = characters
        }
        let lower = element.start - entry.start
        let upper = lower + label.count
        guard lower >= 0, upper <= characters.count, Array(characters[lower..<upper]) == label else { return nil }
        return Anchored(element: element, entryId: entry.id, characters: characters, lower: lower, upper: upper)
    }

    private static func joins(_ previous: Anchored, _ next: Anchored, chapterStarts: [Int]) -> Bool {
        guard previous.entryId == next.entryId, next.lower >= previous.upper else { return false }
        // A chapter that starts after the first link and at or before the second splits them.
        if let chapter = firstIndex(in: chapterStarts, greaterThan: previous.element.start),
           chapterStarts[chapter] <= next.element.start { return false }
        let gap = previous.characters[previous.upper..<next.lower]
        if gap.contains(where: { $0.isNewline || $0 == "|" }) { return false }
        let words = String(gap).split(whereSeparator: \.isWhitespace).filter(isWord)
        if words.count > maximumWordsBetween { return false }
        // A sentence end is ".", "!" or "?", maybe closed by a quote or bracket, then whitespace. The previous label's
        // last character counts, so "[long]. [history]" and "[U.S.] [history]" don't join.
        let around = String(previous.characters[(previous.upper - 1)..<min(next.lower + 1, previous.characters.count)])
        return around.range(of: sentenceEndInside, options: .regularExpression) == nil
    }

    private static let sentenceEndInside = #"[.!?]["”’)\]]*\s"#
    private static let sentenceEndAtEnd = #"[.!?]["”’)\]]*$"#

    private static func isWord<S: StringProtocol>(_ token: S) -> Bool {
        token.contains { $0.isLetter || $0.isNumber }
    }

    private static func endsSentence(_ token: ArraySlice<Character>) -> Bool {
        String(token).range(of: sentenceEndAtEnd, options: .regularExpression) != nil
    }

    /// The first index of `sorted` whose value is greater than `value`, or nil.
    private static func firstIndex(in sorted: [Int], greaterThan value: Int) -> Int? {
        var lower = 0
        var upper = sorted.count
        while lower < upper {
            let middle = (lower + upper) / 2
            if sorted[middle] <= value { lower = middle + 1 } else { upper = middle }
        }
        return lower < sorted.count ? lower : nil
    }

    private static func makeRun(_ links: [Anchored]) -> TimelineLinkRun {
        let characters = links[0].characters
        let elements = links.map(\.element)
        let (lower, cutsStart) = phraseStart(characters, from: links[0].lower)
        let (upper, cutsEnd) = phraseEnd(characters, from: links[links.count - 1].upper)

        // Collapse whitespace, keeping where each link's words land.
        var phrase: [Character] = []
        var map = [Int](repeating: 0, count: upper - lower + 1)
        if cutsStart { phrase.append("…") }
        for index in lower..<upper {
            map[index - lower] = phrase.count
            let character = characters[index]
            if character.isWhitespace {
                if phrase.last != " " { phrase.append(" ") }
            } else {
                phrase.append(character)
            }
        }
        map[upper - lower] = phrase.count
        if cutsEnd { phrase.append("…") }
        let ranges = links.map { map[$0.lower - lower]..<map[$0.upper - lower] }

        let hosts = elements.map(\.timelineLinkHost)
        let sharedHost: String? = hosts.first.flatMap { first in
            first.flatMap { host in hosts.allSatisfy { $0 == host } ? host : nil }
        }
        return TimelineLinkRun(
            elements: elements, phrase: String(phrase), phraseRanges: ranges, sharedHost: sharedHost,
            destinations: elements.map { destination(url: $0.url, sharedHost: sharedHost) },
            fullDestinations: elements.map { fullDestination(url: $0.url) })
    }

    /// Where the phrase starts: up to three words before `start`, stopping at the entry's start, a line break or a
    /// sentence end. True when it stops inside a sentence, so the phrase opens with "…".
    private static func phraseStart(_ characters: [Character], from start: Int) -> (Int, Bool) {
        var index = start
        // The rest of the first link's word ("“" before "one") comes along and is not counted.
        while index > 0, !characters[index - 1].isWhitespace { index -= 1 }
        var words = 0
        while true {
            var gapStart = index
            while gapStart > 0, characters[gapStart - 1].isWhitespace { gapStart -= 1 }
            if gapStart == 0 || characters[gapStart..<index].contains(where: \.isNewline) { return (index, false) }
            var tokenStart = gapStart
            while tokenStart > 0, !characters[tokenStart - 1].isWhitespace { tokenStart -= 1 }
            let token = characters[tokenStart..<gapStart]
            if endsSentence(token) { return (index, false) }
            if words == contextWords { return (index, true) }
            if isWord(String(token)) { words += 1 }
            index = tokenStart
        }
    }

    /// Where the phrase ends: up to three words after `end`, stopping at the entry's end, a line break or a sentence
    /// end (kept). True when it stops before its sentence ends, so the phrase closes with "…".
    private static func phraseEnd(_ characters: [Character], from end: Int) -> (Int, Bool) {
        var index = end
        while index < characters.count, !characters[index].isWhitespace { index += 1 }
        if endsSentence(characters[end..<index]) && index > end { return (index, false) }
        var words = 0
        while true {
            var gapEnd = index
            while gapEnd < characters.count, characters[gapEnd].isWhitespace { gapEnd += 1 }
            if gapEnd == characters.count || characters[index..<gapEnd].contains(where: \.isNewline) { return (index, false) }
            if words == contextWords { return (index, true) }
            var tokenEnd = gapEnd
            while tokenEnd < characters.count, !characters[tokenEnd].isWhitespace { tokenEnd += 1 }
            let token = characters[gapEnd..<tokenEnd]
            if isWord(String(token)) { words += 1 }
            index = tokenEnd
            if endsSentence(token) { return (index, false) }
        }
    }
}
