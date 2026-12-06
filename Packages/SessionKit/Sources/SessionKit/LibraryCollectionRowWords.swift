import Foundation

/// The words of a collection's Library row (#5584, Design 2026-12-04): the collection's name, then the entry its ▶ will
/// start ("Up next"), then its count. The view only styles what this returns, so the picture, the title and ▶ read one
/// value, `LibraryCollectionRow.nextEntry`, which is always the play plan's start item.
///
/// | State | Line 2 | Line 3 |
/// | --- | --- | --- |
/// | unfinished entries, several | next title | "4 of 5 unfinished" |
/// | one item, unfinished | next title | "1 item" |
/// | all finished, no new Margins | ✓ "All 6 finished" (one item: "Finished") | none |
/// | all finished, a friend's new Margins | ❝ that entry's title | "All 4 finished · " + **new Margins** |
/// | importing (wins over all other line-3 text) | next title, or "No items" before anything arrives | "Adding 3 of 12…" |
/// | some files failed | as above | its line 3 + " · 2 not added" |
/// | every file failed | "No items" | "3 not added" |
/// | empty | "No items" | none |
public enum LibraryCollectionRowWords {
    /// One line under the name. `highlight` is drawn after `text`, in plum and semibold; `symbol` before it.
    public struct RowLine: Equatable, Sendable {
        public var symbol: String?
        public var text: String
        public var highlight: String?

        public init(symbol: String? = nil, text: String, highlight: String? = nil) {
            self.symbol = symbol
            self.text = text
            self.highlight = highlight
        }

        /// The whole line as one string.
        public var plain: String { text + (highlight ?? "") }
    }

    public static let checkSymbol = "checkmark.circle"
    public static let newMarginsSymbol = "quote.opening"

    /// Which row of the table a collection is in. Importing wins over the finished cases: totals aren't final yet.
    private enum Case {
        case empty
        case importing(next: LibraryCollectionProgress.Entry?)
        case allFinished
        case newMargins(LibraryCollectionProgress.Entry)
        case unfinished(LibraryCollectionProgress.Entry)
    }

    private static func state(of row: LibraryCollectionRow) -> Case {
        if row.progress.isImporting { return .importing(next: row.nextEntry) }
        guard let next = row.nextEntry else { return .empty }
        if row.playPlan?.label == .playAgain { return .allFinished }
        if next.state == .finished { return .newMargins(next) } // plan case 3
        return .unfinished(next)
    }

    private static func finishedWords(_ progress: LibraryCollectionProgress) -> String {
        progress.itemCount == 1 ? "Finished" : "All \(progress.itemCount) finished"
    }

    private static func unfinishedWords(_ progress: LibraryCollectionProgress) -> String {
        progress.itemCount == 1
            ? LibraryCollectionProgress.itemsWords(1)
            : "\(progress.unfinishedCount) of \(progress.itemCount) unfinished"
    }

    private static func addingWords(_ progress: LibraryCollectionProgress) -> String {
        "Adding \(progress.processedCount) of \(progress.processedCount + progress.addingCount)…"
    }

    /// Line 2: what ▶ starts.
    public static func nextLine(_ row: LibraryCollectionRow) -> RowLine {
        let progress = row.progress
        switch state(of: row) {
        case .empty, .importing(next: nil):
            return RowLine(text: LibraryCollectionProgress.noItemsWords)
        case .importing(let next?), .unfinished(let next):
            return RowLine(text: next.row.title)
        case .allFinished:
            let failed = progress.notAddedCount > 0 ? " · " + LibraryCollectionProgress.notAddedWords(progress.notAddedCount) : ""
            return RowLine(symbol: checkSymbol, text: finishedWords(progress) + failed)
        case .newMargins(let next):
            return RowLine(symbol: newMarginsSymbol, text: next.row.title)
        }
    }

    /// Line 3: the count, or the import's progress. Nil when line 2 already says it all.
    public static func countLine(_ row: LibraryCollectionRow) -> RowLine? {
        let progress = row.progress
        let failed = progress.notAddedCount > 0 ? LibraryCollectionProgress.notAddedWords(progress.notAddedCount) : nil
        switch state(of: row) {
        case .importing:
            return RowLine(text: addingWords(progress))
        case .empty:
            return failed.map { RowLine(text: $0) }
        case .allFinished:
            return nil // line 2 says "All 6 finished"
        case .newMargins:
            return RowLine(text: "All \(progress.itemCount) finished · " + (failed.map { $0 + " · " } ?? ""), highlight: "new Margins")
        case .unfinished:
            return RowLine(text: unfinishedWords(progress) + (failed.map { " · " + $0 } ?? ""))
        }
    }

    /// What VoiceOver reads for the row's open button: "From Sam, collection. Up next: The Long Way Round the Cape. 4 of 5
    /// unfinished." While that entry is sounding, "Now playing:" stands for "Up next:".
    public static func accessibilityLabel(_ row: LibraryCollectionRow, isPlayingNow: Bool) -> String {
        let progress = row.progress
        var sentences = ["\(row.name), collection"]
        let upNext = isPlayingNow ? "Now playing" : "Up next"
        switch state(of: row) {
        case .empty, .importing(next: nil):
            sentences.append(LibraryCollectionProgress.noItemsWords)
        case .importing(let next?):
            sentences.append("\(upNext): \(next.row.title)")
        case .unfinished(let next):
            sentences.append("\(upNext): \(next.row.title)")
            sentences.append(unfinishedWords(progress))
        case .allFinished:
            sentences.append(finishedWords(progress))
        case .newMargins(let next):
            sentences.append("All \(progress.itemCount) finished")
            sentences.append("New Margins on \(next.row.title)")
        }
        if progress.isImporting {
            sentences.append(String(addingWords(progress).dropLast())) // no "…" spoken
        } else if progress.notAddedCount > 0 {
            sentences.append(LibraryCollectionProgress.notAddedWords(progress.notAddedCount))
        }
        return sentences.map { endingSentence($0) }.joined(separator: " ")
    }

    /// What VoiceOver reads for the row's ▶: "Continue From Sam: The Long Way Round the Cape", "Play all of Morning brief:
    /// …", "Play Thesis readings again: …", or "Pause …" while that entry is sounding. Nil when there is no ▶.
    public static func playAccessibilityLabel(_ row: LibraryCollectionRow, isPlayingNow: Bool) -> String? {
        guard let plan = row.playPlan, let next = row.nextEntry else { return nil }
        if isPlayingNow { return "Pause \(next.row.title)" }
        return plan.label.accessibilityLabel(name: row.name, title: next.row.title)
    }

    /// The ▶'s symbol: play, play again, or pause while the next entry is sounding. Nil when there is no ▶.
    public static func playSymbol(_ row: LibraryCollectionRow, isPlayingNow: Bool) -> String? {
        guard let plan = row.playPlan else { return nil }
        if isPlayingNow { return "pause.circle.fill" }
        return plan.label == .playAgain ? "arrow.counterclockwise.circle.fill" : "play.circle.fill"
    }

    private static func endingSentence(_ text: String) -> String {
        guard let last = text.last, !".!?".contains(last) else { return text }
        return text + "."
    }
}

extension LibraryCollectionPlayPlan.Label {
    /// The row's ▶ with the entry it starts (#5584): "Continue Daily Brief: Field Notes", "Play all of Daily Brief: Field
    /// Notes", "Play Daily Brief again: Field Notes".
    public func accessibilityLabel(name: String, title: String) -> String {
        "\(accessibilityLabel(name: name)): \(title)"
    }
}
