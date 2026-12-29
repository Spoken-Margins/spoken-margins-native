import Foundation

/// The page a student writes an essay from (#6007): one assignment's Margins, from every item kept together, each
/// under the passage it answers, quoted and cited, in the student's own words. `EssayPageDocx` (SessionKitEPUB) writes
/// it as a Word file. Pure, so the order, the words rule and the citations are host-tested.
///
/// Words are the Margin's own: a written Margin's text, a spoken Margin's transcript as spoken, or a text the listener
/// edited themselves. Never the tidy version (#4339): the page is theirs, not a rewrite. A Margin with no words yet is
/// left off and counted in `unwritten`, never written into the file as a placeholder.
public struct EssayPage: Equatable, Sendable {
    /// Where a passage is in its source.
    public enum Locator: Equatable, Sendable {
        /// A PDF page, counted from 1.
        case page(Int)
        /// A paragraph of a Word or text item, counted from 1.
        case paragraph(Int)
        /// A time in an audio item, in whole seconds.
        case time(Int)
        case none
    }

    public struct Entry: Equatable, Sendable {
        public var marginId: String
        /// The sentence the Margin sits on, white space collapsed; empty when it has none (audio without a transcript).
        public var passage: String
        public var locator: Locator
        public var words: String
    }

    public struct Section: Equatable, Sendable {
        public var itemId: String
        public var title: String
        public var isAssignment: Bool
        /// "Klein (2015)" when the item knows its author, else the title. Leads each citation line.
        public var citeName: String
        /// "Klein, S. (2015). Memory and the self." or the title alone: the Sources line.
        public var reference: String
        public var entries: [Entry]
    }

    /// One item of the collection, with what the page needs from it.
    public struct Source: Sendable {
        public var item: Item
        public var isAssignment: Bool
        public var margins: [Interjection]
        /// A PDF's structure, which gives page numbers; nil for Word, text and audio items.
        public var structured: StructuredDocument?

        public init(item: Item, isAssignment: Bool, margins: [Interjection], structured: StructuredDocument? = nil) {
            self.item = item
            self.isAssignment = isAssignment
            self.margins = margins
            self.structured = structured
        }
    }

    public var title: String
    public var madeOn: Date
    public var sections: [Section]
    /// Spoken Margins left off because they have no words yet, in collection order.
    public var unwritten: [String]
    /// Every item kept together, with or without Margins on it: the names the made file must not take (#6885).
    public var sourceTitles: [String]

    public var marginCount: Int { sections.reduce(0) { $0 + $1.entries.count } }
    public var sourceCount: Int { sections.count }
    public var isEmpty: Bool { sections.isEmpty }

    /// The page for the collection `title`, its sources in the collection's order. The assignment goes first.
    public static func make(title: String, sources: [Source], madeOn: Date) -> EssayPage {
        let ordered = sources.filter(\.isAssignment) + sources.filter { !$0.isAssignment }
        var sections: [Section] = []
        var unwritten: [String] = []
        for source in ordered {
            let own = source.margins
                .filter { $0.itemId == source.item.id && $0.targetType == .item && $0.status == "active" }
                .sorted(by: readingOrder)
            guard !own.isEmpty else { continue }
            let passages = passages(for: source, margins: own)
            var entries: [Entry] = []
            for margin in own {
                guard let words = words(of: margin) else {
                    unwritten.append(margin.id)
                    continue
                }
                let found = passages[margin.id]
                entries.append(Entry(
                    marginId: margin.id,
                    passage: found?.text ?? "",
                    locator: found?.locator ?? timeLocator(margin),
                    words: words))
            }
            guard !entries.isEmpty else { continue }
            let title = displayTitle(source.item)
            sections.append(Section(
                itemId: source.item.id, title: title, isAssignment: source.isAssignment,
                citeName: citeName(source.item, title: title), reference: reference(source.item, title: title),
                entries: entries))
        }
        return EssayPage(title: title, madeOn: madeOn, sections: sections, unwritten: unwritten,
                         sourceTitles: sources.map { displayTitle($0.item) })
    }

    // MARK: - Words

    /// The Margin's own words, or nil when it has none yet.
    public static func words(of margin: Interjection) -> String? {
        let candidates: [String?]
        if margin.captureKind == .written {
            candidates = [margin.displayText, margin.transcript]
        } else if let shown = margin.displayText, !isTidy(shown, of: margin) {
            // Shown words that are neither the cleanup nor the tidy text are the listener's own edit.
            candidates = [shown, margin.transcript]
        } else {
            candidates = [margin.transcript]
        }
        for candidate in candidates {
            let trimmed = collapse(candidate ?? "")
            if !trimmed.isEmpty { return trimmed }
        }
        return nil
    }

    private static func isTidy(_ shown: String, of margin: Interjection) -> Bool {
        // "Fix the words" (#5603) stores the listener's own correction as a used tidy version with no source, and as the
        // cleanup: those are their words, so they win.
        if let decision = margin.tidyDecision, decision.choice == .usedTidy, decision.source == nil { return false }
        if let cleaned = margin.cleanedTranscript, shown == cleaned, cleaned != margin.transcript { return true }
        if margin.tidyDecision?.choice == .usedTidy, shown != margin.transcript { return true }
        return false
    }

    // MARK: - Passages and places

    /// The sentence one Margin sits on, whether or not it has words yet; empty when it has none.
    public static func passage(of margin: Interjection, in source: Source) -> String {
        passages(for: source, margins: [margin])[margin.id]?.text ?? ""
    }

    /// What stands where the words would be when there will be none (#6008).
    public static func hearLabel(mediaTimeMs: Int?) -> String {
        guard let ms = mediaTimeMs, ms >= 0 else { return "Hear this Margin" }
        return "Hear this Margin, \(clock(ms / 1000))"
    }

    private static func passages(for source: Source, margins: [Interjection]) -> [String: (text: String, locator: Locator)] {
        var found: [String: (String, Locator)] = [:]
        if let structured = source.structured {
            for entry in MarginCommentPlan.make(itemId: source.item.id, document: structured, margins: margins).entries {
                let locator: Locator = entry.pageIndex.map { .page($0 + 1) } ?? .none
                found[entry.marginId] = (collapse(entry.sentenceText), locator)
            }
        } else if let text = source.item.text, !text.isEmpty {
            let characters = Array(text)
            for entry in MarginCommentPlan.make(itemId: source.item.id, text: text, margins: margins).entries {
                guard let margin = margins.first(where: { $0.id == entry.marginId }) else { continue }
                let paragraph = paragraphNumber(at: margin.anchor.startChar, in: characters)
                found[entry.marginId] = (collapse(entry.sentenceText), paragraph.map { .paragraph($0) } ?? .none)
            }
        }
        return found
    }

    private static func timeLocator(_ margin: Interjection) -> Locator {
        guard let ms = margin.anchor.mediaTimeMs, ms >= 0 else { return .none }
        return .time(ms / 1000)
    }

    /// The 1-based paragraph holding `position`: paragraphs are lines with text, so a blank line is not one.
    static func paragraphNumber(at position: Int, in characters: [Character]) -> Int? {
        guard position >= 0, position <= characters.count else { return nil }
        var count = 0
        var lineHasText = false
        for index in 0..<min(position + 1, characters.count) {
            let character = characters[index]
            if character.isNewline {
                if lineHasText { count += 1 }
                lineHasText = false
            } else if !character.isWhitespace {
                lineHasText = true
            }
        }
        return lineHasText ? count + 1 : max(count, 1)
    }

    private static func readingOrder(_ lhs: Interjection, _ rhs: Interjection) -> Bool {
        let (left, right) = (lhs.anchor.mediaTimeMs ?? lhs.anchor.startChar, rhs.anchor.mediaTimeMs ?? rhs.anchor.startChar)
        if left != right { return left < right }
        if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
        return lhs.id < rhs.id
    }

    // MARK: - Names

    static func displayTitle(_ item: Item) -> String {
        let title = collapse(item.title)
        return title.isEmpty ? "Untitled" : title
    }

    private static func authors(_ item: Item) -> [String] {
        let listed = item.documentStructure?.bibliography?.authors.map(collapse).filter { !$0.isEmpty } ?? []
        if !listed.isEmpty { return listed }
        let author = collapse(item.author ?? "")
        return author.isEmpty ? [] : [author]
    }

    private static func year(_ item: Item) -> Int? { item.documentStructure?.bibliography?.year }

    /// The family name of an author written "First Last" or "Last, First".
    static func familyName(_ author: String) -> String {
        if let comma = author.firstIndex(of: ",") { return collapse(String(author[..<comma])) }
        return author.split(separator: " ").last.map(String.init) ?? author
    }

    static func citeName(_ item: Item, title: String) -> String {
        let names = authors(item)
        guard let first = names.first else { return title }
        let family = names.count > 2 ? "\(familyName(first)) et al." :
            names.count == 2 ? "\(familyName(first)) and \(familyName(names[1]))" : familyName(first)
        return year(item).map { "\(family) (\($0))" } ?? family
    }

    static func reference(_ item: Item, title: String) -> String {
        let names = authors(item)
        let ended = title.hasSuffix(".") || title.hasSuffix("?") || title.hasSuffix("!") ? title : title + "."
        guard !names.isEmpty else { return ended }
        let who = names.joined(separator: ", ")
        return year(item).map { "\(who) (\($0)). \(ended)" } ?? "\(who). \(ended)"
    }

    /// The citation line under a passage: "Klein (2015), p. 12", "Essay 2 prompt, para. 3", "Hard Fork, 12:40".
    public static func citation(_ section: Section, _ entry: Entry) -> String {
        switch entry.locator {
        case .page(let page): return "\(section.citeName), p. \(page)"
        case .paragraph(let paragraph): return "\(section.citeName), para. \(paragraph)"
        case .time(let seconds): return "\(section.citeName), \(clock(seconds))"
        case .none: return section.citeName
        }
    }

    static func clock(_ seconds: Int) -> String {
        let (hours, minutes, rest) = (seconds / 3600, (seconds % 3600) / 60, seconds % 60)
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, rest) : String(format: "%d:%02d", minutes, rest)
    }

    /// The heading of a section: "The assignment: Essay 2 prompt" or the title.
    public static func heading(_ section: Section) -> String {
        section.isAssignment ? "The assignment: \(section.title)" : section.title
    }

    /// The made file's name without ".docx": the collection's name, with characters Files refuses replaced, and
    /// "(my Margins)". A collection is often named from the assignment's file, so the name alone would offer to replace
    /// that file when saved beside it (#6885). Where an item kept together already has this name (an earlier page brought
    /// back in), it counts up instead.
    public var fileStem: String {
        let cleaned = Self.fileSafe(title)
        // Trimmed after the cut, which can end on a space that a source's cleaned title would not have.
        let base = cleaned.isEmpty ? "My page" : Self.collapse(String(cleaned.prefix(120)))
        // A title is its file's name without the extension, or with it: neither may be the made file's.
        let taken = Set(sourceTitles.map { Self.fileSafe($0).lowercased() })
        var stem = "\(base) (my Margins)"
        var number = 2
        while taken.contains(stem.lowercased()) || taken.contains("\(stem).docx".lowercased()) {
            stem = "\(base) (my Margins \(number))"
            number += 1
        }
        return stem
    }

    public var fileName: String { fileStem + ".docx" }

    private static func fileSafe(_ name: String) -> String {
        collapse(name.map { "/:\\".contains($0) ? "-" : String($0) }.joined())
    }

    static func collapse(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
    }
}
