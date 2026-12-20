import Foundation

/// One change between a draft and the draft before it (#6006): where it sits in the later draft, what plays for it, and
/// the earlier draft's Margins that asked for it.
public struct DraftChange: Equatable, Hashable, Sendable {
    public enum Kind: String, Equatable, Hashable, Sendable {
        /// Sentences reworded, or a mix of new, moved and cut ones.
        case rewritten
        /// Sentences the earlier draft didn't have.
        case added
        /// Sentences the earlier draft had somewhere else.
        case moved
        /// Sentences the earlier draft had and this one dropped. Nothing of them is left to play: the listener hears how
        /// the text joins now.
        case cut

        /// The Now card's line: "Rewritten", "New passage", "Moved here", "Cut".
        public var title: String {
            switch self {
            case .rewritten: return "Rewritten"
            case .added: return "New passage"
            case .moved: return "Moved here"
            case .cut: return "Cut"
            }
        }

        /// The SF Symbol beside the title.
        public var symbol: String {
            switch self {
            case .rewritten: return "pencil"
            case .added: return "plus"
            case .moved: return "arrow.up.arrow.down"
            case .cut: return "scissors"
            }
        }
    }

    public var kind: Kind
    /// The changed text in the later draft, in characters. A cut's start and end are the seam.
    public var start: Int
    public var end: Int
    /// What plays: the sentence before the change through its end; for a cut, the sentence before and the one after.
    public var playStart: Int
    public var playEnd: Int
    /// The earlier draft's own Margins whose passage this change rewrote or cut, in the earlier draft's order.
    public var askingMarginIds: [String]

    public init(kind: Kind, start: Int, end: Int, playStart: Int, playEnd: Int, askingMarginIds: [String] = []) {
        self.kind = kind
        self.start = start
        self.end = end
        self.playStart = playStart
        self.playEnd = playEnd
        self.askingMarginIds = askingMarginIds
    }

    public var playLength: Int { max(0, playEnd - playStart) }
}

/// What "Hear what changed" knows about a later draft (#6006): its changes against the draft before it, and the earlier
/// draft's Margins on revised passages. Read with the item's detail, off the main thread.
public struct DraftChangesPlan: Equatable, Sendable {
    /// A run is offered only while the changes play for less than this share of the draft: above it the draft is a
    /// rewrite, and the whole draft is the better listen (Design rule 9).
    public static let maximumPlayedShare = 0.6

    public var changes: [DraftChange]
    /// The later draft's length in characters.
    public var textLength: Int
    /// The draft the changes are counted against.
    public var earlierDraftId: String
    public var earlierDraftNumber: Int
    /// How many of the listener's own Margins the earlier draft has, and which of them sit on passages this draft revised
    /// (`DraftRevision.revisedMarginIds`, the same set #5523's row counts).
    public var earlierMarginCount: Int
    public var revisedMarginIds: Set<String>
    /// The asking Margins' words and whether each has a recording, for the Now card, by id.
    public var askingMargins: [String: AskingMargin]

    public struct AskingMargin: Equatable, Sendable {
        public var words: String
        public var isSpoken: Bool
        /// The Margin itself, for its voice.
        public var margin: Interjection

        public init(margin: Interjection) {
            self.margin = margin
            self.words = DraftChanges.words(of: margin)
            self.isSpoken = margin.captureKind != .written && margin.audioPath != nil
        }
    }

    public init(
        changes: [DraftChange], textLength: Int, earlierDraftId: String, earlierDraftNumber: Int,
        earlierMarginCount: Int = 0, revisedMarginIds: Set<String> = [], askingMargins: [String: AskingMargin] = [:]
    ) {
        self.changes = changes
        self.textLength = textLength
        self.earlierDraftId = earlierDraftId
        self.earlierDraftNumber = earlierDraftNumber
        self.earlierMarginCount = earlierMarginCount
        self.revisedMarginIds = revisedMarginIds
        self.askingMargins = askingMargins
    }

    public var playedCharacterCount: Int { changes.reduce(0) { $0 + $1.playLength } }

    /// The run, the strip and the button show only for a draft with a change that isn't mostly rewritten.
    public var isOffered: Bool {
        guard !changes.isEmpty, textLength > 0 else { return false }
        return Double(playedCharacterCount) < Double(textLength) * Self.maximumPlayedShare
    }

    /// Whole minutes the run takes at `playbackSpeed`, never under one.
    public func minutes(playbackSpeed: Double = 1) -> Int {
        let seconds = ListeningTimeEstimator.estimate(
            totalCharacters: max(1, playedCharacterCount), charactersHeard: 0, playbackSpeed: playbackSpeed)?.totalSeconds ?? 60
        return max(1, Int((seconds / 60).rounded(.up)))
    }

    /// "Hear what changed · 4 min".
    public func buttonTitle(playbackSpeed: Double = 1) -> String { "Hear what changed · \(minutes(playbackSpeed: playbackSpeed)) min" }

    public func buttonAccessibilityLabel(playbackSpeed: Double = 1) -> String {
        let minutes = minutes(playbackSpeed: playbackSpeed)
        return "Hear what changed, \(Self.count(changes.count, "change")), about \(minutes) minute\(minutes == 1 ? "" : "s")"
    }

    /// The strip's legend and its VoiceOver label: "7 changes", "4 Margins on revised passages".
    public var changesLine: String { Self.count(changes.count, "change") }
    public var revisedMarginsLine: String? {
        revisedMarginIds.isEmpty ? nil : "\(Self.count(revisedMarginIds.count, "Margin")) on revised passages"
    }
    public var stripAccessibilityLabel: String { [changesLine, revisedMarginsLine].compactMap { $0 }.joined(separator: ", ") }

    /// One strip mark per change: its place and width as shares of the draft, and whether a Margin asked for it.
    public struct StripMark: Equatable, Hashable, Sendable {
        public var start: Double
        public var width: Double
        public var asked: Bool
    }

    public var stripMarks: [StripMark] {
        guard textLength > 0 else { return [] }
        let length = Double(textLength)
        return changes.map { change in
            StripMark(start: min(1, Double(change.start) / length),
                      width: min(1, Double(max(0, change.end - change.start)) / length),
                      asked: !change.askingMarginIds.isEmpty)
        }
    }

    static func count(_ n: Int, _ noun: String) -> String { "\(n) \(noun)\(n == 1 ? "" : "s")" }
}

/// Finds what changed between two drafts, sentence by sentence (#6006). Pure, and close to linear in the texts' length:
/// sentences are matched by their folded words through a table, and the order check is a longest increasing run.
///
/// 1. Sentences end at `.`, `!` or `?` before a space or the end, or at a blank line. A single line break is a space, and a
///    hyphen at a line break between letters joins the word, so a PDF's re-flowed lines are not changes.
/// 2. A later sentence whose folded words match an unused earlier sentence is kept; repeats pair in order. Kept sentences
///    off the longest increasing run of their earlier places are moved.
/// 3. An unmatched later sentence is rewritten when an unmatched earlier sentence between the same kept neighbours shares
///    at least half the words of the longer of the two; otherwise it is new.
/// 4. An unmatched earlier sentence nobody rewrote is cut. The cut sits after the later sentence that holds the kept
///    sentence before it.
/// 5. Changed sentences with at most one unchanged sentence between them are one change.
public enum DraftChanges {
    public static let rewriteWordShare = 0.5
    /// How many unmatched earlier sentences after the last kept one a new sentence is compared with.
    static let rewriteWindow = 64

    struct Sentence {
        var range: Range<Int>
        var folded: String
    }

    /// The changes in `later` against `earlier`, with the earlier draft's Margins attached to the change that rewrote or
    /// cut their passage. `revisedMarginIds` decides which Margins count (#5523's one definition).
    public static func compare(
        earlier: String, later: String, earlierMargins: [Interjection] = [], revisedMarginIds: Set<String> = []
    ) -> [DraftChange] {
        let old = sentences(in: Array(earlier))
        let new = sentences(in: Array(later))
        guard !new.isEmpty || !old.isEmpty else { return [] }

        // 2. Keep: the same folded words, repeats in order.
        var unused: [String: [Int]] = [:]
        for (index, sentence) in old.enumerated() { unused[sentence.folded, default: []].append(index) }
        var oldOfNew = [Int?](repeating: nil, count: new.count)
        var keys = [String: Int]() // cursor into each key's list
        for (index, sentence) in new.enumerated() {
            guard let list = unused[sentence.folded] else { continue }
            let cursor = keys[sentence.folded, default: 0]
            guard cursor < list.count else { continue }
            oldOfNew[index] = list[cursor]
            keys[sentence.folded] = cursor + 1
        }
        let keptPairs = oldOfNew.enumerated().compactMap { pair in pair.element.map { (new: pair.offset, old: $0) } }
        let inOrder = Set(longestIncreasingRun(keptPairs.map(\.old)).map { keptPairs[$0].new })

        enum State { case unchanged, moved, added, rewritten }
        var state = [State](repeating: .added, count: new.count)
        var matchedOld = Set<Int>()
        for pair in keptPairs {
            state[pair.new] = inOrder.contains(pair.new) ? .unchanged : .moved
            matchedOld.insert(pair.old)
        }

        // 3. Rewritten: a close unmatched earlier sentence between the same in-order neighbours.
        // The earlier place of the next unchanged sentence after each later one, found once from the end.
        var nextOldAfter = [Int](repeating: old.count, count: new.count + 1)
        if !new.isEmpty {
            for position in stride(from: new.count - 1, through: 0, by: -1) {
                nextOldAfter[position] = state[position] == .unchanged ? (oldOfNew[position] ?? old.count) : nextOldAfter[position + 1]
            }
        }
        var partnerOfNew = [Int: Int]()
        var previousOld = -1
        var index = 0
        while index < new.count {
            if state[index] == .unchanged, let old = oldOfNew[index] { previousOld = old; index += 1; continue }
            guard state[index] == .added else { index += 1; continue }
            // At most `rewriteWindow` earlier sentences are tried, so a long rewritten stretch stays linear.
            let nextOld = min(nextOldAfter[index + 1], previousOld + 1 + rewriteWindow)
            if previousOld + 1 < nextOld {
                var best: (old: Int, share: Double)?
                for candidate in (previousOld + 1)..<nextOld where !matchedOld.contains(candidate) {
                    let share = wordShare(new[index].folded, old[candidate].folded)
                    if share >= rewriteWordShare, share > (best?.share ?? 0) { best = (candidate, share) }
                }
                if let best {
                    state[index] = .rewritten
                    partnerOfNew[index] = best.old
                    matchedOld.insert(best.old)
                }
            }
            index += 1
        }

        // 4. Cut: earlier sentences matched by nothing, placed after the later sentence holding the in-order sentence
        // before them (-1: before the first).
        var newOfInOrderOld = [Int: Int]()
        for pair in keptPairs where inOrder.contains(pair.new) { newOfInOrderOld[pair.old] = pair.new }
        var cutsAfter = [Int: [Int]]()
        var lastInOrderNew = -1
        for oldIndex in old.indices {
            if let newIndex = newOfInOrderOld[oldIndex] { lastInOrderNew = newIndex; continue }
            if !matchedOld.contains(oldIndex) { cutsAfter[lastInOrderNew, default: []].append(oldIndex) }
        }

        // 5. Group, in the later draft's order: cuts before sentence 0, sentence 0, cuts after it, and so on.
        struct Group {
            var sentences: [Int] = []
            var kinds = Set<DraftChange.Kind>()
            var seams: [Int] = []
            var oldIndices: [Int] = []
        }
        var groups: [Group] = []
        var open: Group?
        var gap: [Int] = []
        func addChanged(_ apply: (inout Group) -> Void) {
            if open == nil {
                open = Group()
            } else if !gap.isEmpty {
                open?.sentences.append(contentsOf: gap)
            }
            gap = []
            apply(&open!)
        }
        func unchanged(_ sentence: Int) {
            guard open != nil else { return }
            gap.append(sentence)
            if gap.count > 1 { groups.append(open!); open = nil; gap = [] }
        }
        func cuts(after sentence: Int) {
            guard let olds = cutsAfter[sentence], !olds.isEmpty else { return }
            let seam = sentence < 0 ? 0 : new[sentence].range.upperBound
            addChanged { group in
                group.kinds.insert(.cut)
                group.seams.append(seam)
                group.oldIndices.append(contentsOf: olds)
            }
        }
        cuts(after: -1)
        for sentence in new.indices {
            switch state[sentence] {
            case .unchanged:
                unchanged(sentence)
            case .moved, .added, .rewritten:
                let kind: DraftChange.Kind = state[sentence] == .moved ? .moved : state[sentence] == .added ? .added : .rewritten
                addChanged { group in
                    group.sentences.append(sentence)
                    group.kinds.insert(kind)
                    if let partner = partnerOfNew[sentence] { group.oldIndices.append(partner) }
                }
            }
            cuts(after: sentence)
        }
        if let open { groups.append(open) }

        // Margins: each revised Margin goes to the change that holds its earlier sentence.
        let earlierChars = Array(earlier)
        var marginsByOld = [Int: [String]]()
        for margin in earlierMargins where revisedMarginIds.contains(margin.id) {
            let start = min(max(0, margin.anchor.startChar), max(0, earlierChars.count - 1))
            if let oldIndex = old.firstIndex(where: { $0.range.contains(start) || $0.range.lowerBound > start }) {
                marginsByOld[oldIndex, default: []].append(margin.id)
            }
        }

        var changes: [DraftChange] = []
        for group in groups {
            let sorted = group.sentences.sorted()
            let starts = sorted.map { new[$0].range.lowerBound } + group.seams
            let ends = sorted.map { new[$0].range.upperBound } + group.seams
            guard let start = starts.min(), let end = ends.max() else { continue }
            let kind: DraftChange.Kind = group.kinds.count == 1 ? group.kinds.first! : .rewritten
            var playStart = start
            var playEnd = end
            if let first = sorted.first ?? group.seams.first.flatMap({ seam in new.lastIndex { $0.range.upperBound <= seam } }) {
                // The sentence before the change (for a cut, the sentence the seam follows).
                let before = sorted.isEmpty ? first : first - 1
                if before >= 0 { playStart = min(playStart, new[before].range.lowerBound) }
            }
            if sorted.isEmpty, let seam = group.seams.last, let after = new.firstIndex(where: { $0.range.lowerBound >= seam }) {
                playEnd = max(playEnd, new[after].range.upperBound)
            }
            if let previous = changes.last { playStart = max(playStart, previous.playEnd) }
            let asking = group.oldIndices.sorted().flatMap { marginsByOld[$0] ?? [] }
            changes.append(DraftChange(kind: kind, start: start, end: end, playStart: playStart, playEnd: max(playStart, playEnd),
                                       askingMarginIds: asking))
        }
        return changes
    }

    /// The whole plan for a later draft.
    public static func plan(
        earlierId: String, earlierNumber: Int, earlierText: String, earlierMargins: [Interjection], laterText: String
    ) -> DraftChangesPlan {
        let own = earlierMargins.filter { $0.status == "active" }
        let revised = DraftRevision.revisedMarginIds(margins: own, earlierText: earlierText, laterText: laterText)
        // Only changes with something to play: the strip, the button and the run count the same changes.
        let changes = compare(earlier: earlierText, later: laterText, earlierMargins: own, revisedMarginIds: revised)
            .filter { $0.playLength > 0 }
        var asking: [String: DraftChangesPlan.AskingMargin] = [:]
        let askingIds = Set(changes.flatMap(\.askingMarginIds))
        for margin in own where askingIds.contains(margin.id) {
            asking[margin.id] = .init(margin: margin)
        }
        return DraftChangesPlan(
            changes: changes, textLength: laterText.count, earlierDraftId: earlierId, earlierDraftNumber: earlierNumber,
            earlierMarginCount: own.count, revisedMarginIds: revised, askingMargins: asking)
    }

    /// A Margin's words as the listener wrote or edited them, else its transcript; never the tidy text it wasn't asked for.
    static func words(of margin: Interjection) -> String {
        let text = [margin.displayText, margin.transcript].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        return text ?? ""
    }

    // MARK: Sentences

    /// The sentences of `characters`, by rule 1, with leading spaces left out of each range.
    static func sentences(in characters: [Character]) -> [Sentence] {
        var result: [Sentence] = []
        var start = 0
        var index = 0
        func close(_ end: Int) {
            var lower = start
            while lower < end, characters[lower].isWhitespace { lower += 1 }
            if lower < end {
                let folded = fold(characters[lower..<end])
                if !folded.isEmpty { result.append(Sentence(range: lower..<end, folded: folded)) }
            }
            start = end
        }
        while index < characters.count {
            let character = characters[index]
            if ".!?".contains(character) {
                let next = index + 1
                if next >= characters.count || characters[next].isWhitespace { close(next) }
            } else if character.isNewline {
                // A blank line ends a paragraph; a single line break is a space.
                var probe = index + 1
                while probe < characters.count, characters[probe].isWhitespace, !characters[probe].isNewline { probe += 1 }
                if probe < characters.count, characters[probe].isNewline { close(index) }
            }
            index += 1
        }
        close(characters.count)
        return result
    }

    /// Folded words, with a word broken across a line by a hyphen joined again ("revi-\nsion" is "revision").
    static func fold(_ slice: ArraySlice<Character>) -> String {
        var joined: [Character] = []
        joined.reserveCapacity(slice.count)
        var index = slice.startIndex
        while index < slice.endIndex {
            let character = slice[index]
            if character == "-", let last = joined.last, last.isLetter {
                var probe = index + 1
                var sawBreak = false
                while probe < slice.endIndex, slice[probe].isWhitespace {
                    if slice[probe].isNewline { sawBreak = true }
                    probe += 1
                }
                if sawBreak, probe < slice.endIndex, slice[probe].isLetter {
                    index = probe
                    continue
                }
            }
            joined.append(character)
            index += 1
        }
        return TextFolding.folded(String(joined))
    }

    /// Shared words over the longer sentence's word count, counting repeats.
    static func wordShare(_ lhs: String, _ rhs: String) -> Double {
        let left = lhs.split(separator: " ")
        let right = rhs.split(separator: " ")
        let longer = max(left.count, right.count)
        guard longer > 0 else { return 0 }
        var counts: [Substring: Int] = [:]
        for word in left { counts[word, default: 0] += 1 }
        var shared = 0
        for word in right where (counts[word] ?? 0) > 0 {
            counts[word]! -= 1
            shared += 1
        }
        return Double(shared) / Double(longer)
    }

    /// The positions in `values` of one longest strictly increasing run, the earliest on ties. O(n log n).
    static func longestIncreasingRun(_ values: [Int]) -> [Int] {
        guard !values.isEmpty else { return [] }
        var tails: [Int] = [] // index into values of the smallest tail for each run length
        var previous = [Int](repeating: -1, count: values.count)
        for (index, value) in values.enumerated() {
            var low = 0
            var high = tails.count
            while low < high {
                let mid = (low + high) / 2
                if values[tails[mid]] < value { low = mid + 1 } else { high = mid }
            }
            if low > 0 { previous[index] = tails[low - 1] }
            if low == tails.count { tails.append(index) } else { tails[low] = index }
        }
        var run: [Int] = []
        var cursor = tails.last ?? -1
        while cursor >= 0 {
            run.append(cursor)
            cursor = previous[cursor]
        }
        return run.reversed()
    }
}
