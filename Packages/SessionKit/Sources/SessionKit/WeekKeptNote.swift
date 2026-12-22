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
        // "Dec 12 – 18", spaced, in the heading and the file name alike (the episode title keeps "Dec 12–18").
        let plain = ListenBackItem.dateRange(weekStart: weekStart, weekEnd: weekEnd, calendar: calendar, locale: locale)
        let range = plain.contains(" – ") ? plain : plain.replacingOccurrences(of: "–", with: " – ")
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
            // The app's place line can end with the day already ("paragraph 2 · Wed"): the day is said once.
            let day = weekday.string(from: entry.createdAt)
            let place = entry.placeLine?.trimmingCharacters(in: .whitespaces)
            let endsWithDay = place.map { $0 == day || $0.hasSuffix(" \(day)") } ?? false
            let line = [source, place, endsWithDay ? nil : day]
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
        let fileName = "Kept from my week \(range).md"
            .replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        return MarginMarkdownFile(fileName: fileName, markdown: sections.joined(separator: "\n\n") + "\n")
    }

    /// A title as a `[[link]]` target: the characters a link can't hold become spaces.
    static func linkSafe(_ title: String) -> String {
        // Link syntax, any line break ("\r\n" is one Character), and path characters Obsidian reads as folders.
        let cleaned = title.map { $0.isNewline || "[]|#^/\\:".contains($0) ? " " : String($0) }.joined()
        let collapsed = cleaned.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        return collapsed.isEmpty ? "Untitled" : collapsed
    }
}
