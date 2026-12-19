import Foundation

/// What the item screen, the Drafts sheet and the Margins rows know about an item's drafts (#5523), read with the item's
/// detail so no view reads the store.
public struct DraftDetail: Equatable, Sendable {
    /// One draft in the Drafts sheet: newest first there.
    public struct Row: Equatable, Hashable, Sendable, Identifiable {
        public var id: String
        public var number: Int
        public var addedAt: Date?
        public var textCharacterCount: Int?
        public var ownMarginCount: Int

        public init(id: String, number: Int, addedAt: Date?, textCharacterCount: Int?, ownMarginCount: Int) {
            self.id = id
            self.number = number
            self.addedAt = addedAt
            self.textCharacterCount = textCharacterCount
            self.ownMarginCount = ownMarginCount
        }
    }

    /// An earlier draft with Margins, for the row under this draft's Margins: "48 Margins on draft 1 · 7 on passages
    /// this draft revised".
    public struct EarlierMargins: Equatable, Hashable, Sendable, Identifiable {
        public var id: String
        public var number: Int
        public var marginCount: Int
        public var revisedCount: Int

        public init(id: String, number: Int, marginCount: Int, revisedCount: Int) {
            self.id = id
            self.number = number
            self.marginCount = marginCount
            self.revisedCount = revisedCount
        }

        public var title: String { marginCount == 1 ? "1 Margin on draft \(number)" : "\(marginCount) Margins on draft \(number)" }
        public var revisedLine: String? { revisedCount > 0 ? "\(revisedCount) on passages this draft revised" : nil }
        public var spoken: String { [title, revisedLine].compactMap { $0 }.joined(separator: ", ") }
    }

    /// The question an asked item's screen shows: "Same title" as another document.
    public struct Question: Equatable, Hashable, Sendable {
        public var otherId: String
        public var otherTitle: String
        public var otherAddedAt: Date?
        public var otherTextCharacterCount: Int?
        public var otherMarginCount: Int
        /// "Add as draft 3": the number this item would take.
        public var wouldBeNumber: Int
        /// Why it was asked: the same title, or most of the same words under another name (#6006).
        public var reason: DraftLink.AskReason
        /// For `similarWords`: the share of the other document's words this one keeps, 0...1.
        public var sameWordsShare: Double?

        public init(
            otherId: String, otherTitle: String, otherAddedAt: Date?, otherTextCharacterCount: Int?, otherMarginCount: Int,
            wouldBeNumber: Int, reason: DraftLink.AskReason = .sameTitle, sameWordsShare: Double? = nil
        ) {
            self.otherId = otherId
            self.otherTitle = otherTitle
            self.otherAddedAt = otherAddedAt
            self.otherTextCharacterCount = otherTextCharacterCount
            self.otherMarginCount = otherMarginCount
            self.wouldBeNumber = wouldBeNumber
            self.reason = reason
            self.sameWordsShare = sameWordsShare
        }

        /// The panel's eyebrow: "Same title", or "Looks like a new draft".
        public var eyebrow: String { reason == .similarWords ? "Looks like a new draft" : "Same title" }
        /// The end of "This one"'s footnote: "82% the same words", or "mostly new words" when under the share that would
        /// have linked it (`DraftMatch.linkThreshold`). A PDF is asked about at any share (#6006), so the words must say
        /// what is true.
        public var sameWordsLine: String {
            guard let share = sameWordsShare, share >= DraftMatch.linkThreshold else { return "mostly new words" }
            return "\(Int((min(1, max(0, share)) * 100).rounded()))% the same words"
        }
    }

    /// Every draft of the document that is in the Library (not Recently Deleted), newest first.
    public var rows: [Row] = []
    /// This item's number, or nil when its document has one draft.
    public var number: Int?
    /// How many drafts the document has, Recently Deleted ones counted, for "Draft 2 of 3".
    public var total = 0
    public var earlierMargins: [EarlierMargins] = []
    /// For this item's own Margins whose passage the newest live draft changed: the newest draft's number.
    public var revisedInByMarginId: [String: Int] = [:]
    /// For a written-over item's Margins that are not simply in place (`MarginPlacementCheck`).
    public var placements: [String: MarginPlacement] = [:]
    /// The item's text length, for a moved Margin's percent.
    public var textCharacterCount: Int?
    public var question: Question?
    /// "Hear what changed" (#6006): this draft's changes against the draft before it. Nil for a first draft, an item with
    /// no draft before it, or when the earlier text can't be read.
    public var changes: DraftChangesPlan?

    public init() {}

    /// The plan when the run is offered: a change, and not mostly rewritten.
    public var offeredChanges: DraftChangesPlan? { changes?.isOffered == true ? changes : nil }

    /// The draft line shows only when the document has more than one draft.
    public var showsDraftLine: Bool { number != nil && total > 1 }
    public var draftLine: String? { number.map { "Draft \($0) of \(total)" } }
    public var draftLineSpoken: String? { draftLine.map { "\($0). Shows all drafts." } }
    public var hasMissingPassages: Bool { placements.values.contains(.missing) }

    public func placement(of marginId: String) -> MarginPlacement { placements[marginId] ?? .placed }

    /// The character offset to show or play a Margin at: a moved passage's new place, or the stored one.
    public func startChar(of margin: Interjection) -> Int {
        if case .moved(let offset)? = placements[margin.id] { return offset }
        return margin.anchor.startChar
    }

    /// Margins as the Timeline, Skim and the playback screen place them (#5523): a missing passage is left out, and a
    /// moved one's copy carries its new place. Copies for showing only; the stored anchor is never rewritten. Margins of
    /// any other item pass through unchanged.
    public func placedForPositions(_ margins: [Interjection]) -> [Interjection] {
        guard !placements.isEmpty else { return margins }
        return margins.compactMap { margin in
            switch placements[margin.id] {
            case .missing?: return nil
            case .moved?, .placed?, nil: return placed(margin)
            }
        }
    }

    /// A Margin as it is shown: a moved passage's copy at its new place and percent, any other Margin as it is.
    public func placed(_ margin: Interjection) -> Interjection {
        guard case .moved(let offset)? = placements[margin.id] else { return margin }
        return MarginPlacementCheck.moved(margin, to: offset, textLength: textCharacterCount)
    }

    /// The item's list with every Margin whose passage is missing moved to the end, the rest in their order (#5523).
    /// `marginId` names a row's own Margin, or nil for a row that isn't one (a friend's).
    public func missingLast<Row>(_ rows: [Row], marginId: (Row) -> String?) -> [Row] {
        guard hasMissingPassages else { return rows }
        var kept: [Row] = []
        var missing: [Row] = []
        for row in rows {
            if let id = marginId(row), placements[id] == .missing { missing.append(row) } else { kept.append(row) }
        }
        return kept + missing
    }

    /// The mini-player's subtitle starts with "Draft 2 ·" and the Margins tab's group line ends with " · Draft 2" when the
    /// item's document has more than one draft (#5523); VoiceOver adds ", draft 2".
    public static func playingPrefix(_ number: Int) -> String { "Draft \(number) ·" }
    public static func groupLineSuffix(_ number: Int?) -> String { number.map { " · Draft \($0)" } ?? "" }
    public static func spokenSuffix(_ number: Int?) -> String { number.map { ", draft \($0)" } ?? "" }

    /// "Added 28 Nov · 19 min · 48 Margins" for a Drafts sheet row.
    public static func rowFootnote(_ row: Row, now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current, playbackSpeed: Double = 1) -> String {
        var parts: [String] = []
        if let addedAt = row.addedAt {
            parts.append("Added \(AddedToLibraryConfirmation.dayWords(addedAt, now: now, calendar: calendar, locale: locale))")
        }
        if let characters = row.textCharacterCount,
           let estimate = ListeningTimeEstimator.estimate(totalCharacters: characters, charactersHeard: 0, playbackSpeed: playbackSpeed) {
            parts.append(LibraryRowLines.shortTime(estimate.totalSeconds))
        }
        if row.ownMarginCount > 0 { parts.append(row.ownMarginCount == 1 ? "1 Margin" : "\(row.ownMarginCount) Margins") }
        return parts.joined(separator: " · ")
    }
}
