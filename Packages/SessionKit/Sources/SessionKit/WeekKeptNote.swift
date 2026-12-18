import Foundation

/// "Make a note of 3 kept" at the end of a sorted week (#6353): one Markdown note of the Margins the listener kept, the
/// ones that go together first under one heading each, the rest after. Each Margin names its source as a `[[link]]`, so
/// in a notes app that links (Obsidian), the week's note joins the notes of the items it came from. The words are the
/// listener's own, as said or written; nothing is rewritten.
public enum WeekKeptNote {
    public struct Entry: Equatable, Sendable {
        public var marginId: String
        public var sourceTitle: String
        /// "Ch. 4 · 21:40", or nil.
        public var placeLine: String?
        public var words: String
        public var createdAt: Date

        public init(marginId: String, sourceTitle: String, placeLine: String?, words: String, createdAt: Date) {
            self.marginId = marginId
            self.sourceTitle = sourceTitle
            self.placeLine = placeLine
            self.words = words
            self.createdAt = createdAt
        }
    }

    /// The groups the end of the week shows and the note writes: each thread with two or more kept Margins, in play order,
    /// then one group of the other kept Margins. Empty when nothing was kept.
    public static func groups(kept entries: [Entry], similarGroups: [[String]]) -> (together: [[Entry]], alone: [Entry]) {
        let byId = Dictionary(entries.map { ($0.marginId, $0) }, uniquingKeysWith: { a, _ in a })
        var together: [[Entry]] = []
        var used = Set<String>()
        for thread in similarGroups {
            let kept = thread.compactMap { byId[$0] }
            guard kept.count > 1 else { continue }
            together.append(kept)
            used.formUnion(kept.map(\.marginId))
        }
        return (together, entries.filter { !used.contains($0.marginId) })
    }

    /// The note, or nil when nothing was kept. `entries` are the kept Margins in play order.
    public static func file(
        kept entries: [Entry], similarGroups: [[String]], weekStart: Date, weekEnd: Date,
        calendar: Calendar = .current, locale: Locale = .current
    ) -> MarginMarkdownFile? {
        guard !entries.isEmpty else { return nil }
        let range = ListenBackItem.dateRange(weekStart: weekStart, weekEnd: weekEnd, calendar: calendar, locale: locale)
        let (together, alone) = groups(kept: entries, similarGroups: similarGroups)
        let weekday = DateFormatter()
        weekday.calendar = calendar
        weekday.locale = locale
        weekday.timeZone = calendar.timeZone
        weekday.setLocalizedDateFormatFromTemplate("EEE")
        func block(_ entry: Entry) -> String {
            let quoted = entry.words.trimmingCharacters(in: .whitespacesAndNewlines)
                .components(separatedBy: .newlines).map { "> \($0)" }.joined(separator: "\n")
            let source = "[[\(linkSafe(entry.sourceTitle))]]"
            let line = [source, entry.placeLine, weekday.string(from: entry.createdAt)]
                .compactMap { $0?.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " · ")
            return "\(quoted)\n\n— \(line)"
        }
        var sections = ["# Kept from my week · \(range)"]
        for group in together {
            sections.append("## Goes together\n\n" + group.map(block).joined(separator: "\n\n"))
        }
        if !alone.isEmpty {
            sections.append((together.isEmpty ? "" : "## Kept\n\n") + alone.map(block).joined(separator: "\n\n"))
        }
        // "Dec 12 – 18" in the file name, spaced as the Design has it (the episode title keeps "Dec 12–18").
        let spaced = range.contains(" – ") ? range : range.replacingOccurrences(of: "–", with: " – ")
        let fileName = "Kept from my week \(spaced).md"
            .replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        return MarginMarkdownFile(fileName: fileName, markdown: sections.joined(separator: "\n\n") + "\n")
    }

    /// A title as a `[[link]]` target: the characters a link can't hold become spaces.
    static func linkSafe(_ title: String) -> String {
        let cleaned = title.map { "[]|#^\n".contains($0) ? " " : String($0) }.joined()
        let collapsed = cleaned.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        return collapsed.isEmpty ? "Untitled" : collapsed
    }
}
