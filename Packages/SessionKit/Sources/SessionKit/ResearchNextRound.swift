import Foundation

/// What next? on a research collection (#5872, Design "Flow" 7): the round the listener just heard goes back to their AI
/// through the same door as the first ask, and the answer lands as the next round's collection. Pure: the app hands in
/// the collection's sources, the listener's own Margins on them (never a friend's) and the stops they passed by.
public enum ResearchNextRound {
    public struct Source: Equatable, Sendable {
        public var title: String
        public var url: String?
        public var percentHeard: Int
        public var isFinished: Bool

        public init(title: String, url: String?, percentHeard: Int, isFinished: Bool) {
            self.title = title
            self.url = url
            self.percentHeard = min(100, max(0, percentHeard))
            self.isFinished = isFinished
        }
    }

    /// One of the listener's own Margins on the collection.
    public struct Margin: Equatable, Sendable {
        public var sourceTitle: String
        /// Nil when the listener chose to leave Margin words out, or the Margin has none yet.
        public var words: String?
        public var minutesIn: Int?

        public init(sourceTitle: String, words: String?, minutesIn: Int?) {
            self.sourceTitle = sourceTitle
            self.words = words
            self.minutesIn = minutesIn
        }
    }

    /// A stop the listener passed by with Next Stop.
    public struct Skipped: Equatable, Sendable {
        public var sourceTitle: String
        public var note: String

        public init(sourceTitle: String, note: String) {
            self.sourceTitle = sourceTitle
            self.note = note
        }
    }

    /// A stop whose quote wasn't found in the listener's copy of its source (#6471): the AI hears which, so it can quote
    /// the passage with more words or drop it.
    public struct NotFound: Equatable, Sendable {
        public var sourceTitle: String
        public var quote: String

        public init(sourceTitle: String, quote: String) {
            self.sourceTitle = sourceTitle
            self.quote = quote
        }
    }

    /// The not-found stops of a trail, in collection order. `titles` maps an item id to its title.
    public static func notFound(in trail: CollectionStopTrail, titles: [String: String]) -> [NotFound] {
        trail.sources.flatMap { source in
            source.unplacedQuotes.map { NotFound(sourceTitle: titles[source.itemID] ?? "", quote: $0) }
        }
    }

    public static let sheetTitle = "The next round"
    public static let rowTitle = "What next?"
    public static let rowDetail = "Send this round to your AI"
    public static let sendTitle = "Send to My AI"
    public static let maxMarginCharacters = 300
    public static let maxMargins = 60
    public static let maxNotFound = 30
    public static let maxQuoteCharacters = 240
    public static let notFoundHeading = "These quotes weren't found in my copy, so I never reached those stops:"
    public static let notFoundAsk = "When you make the list, quote each of these passages again with more of its words, copied exactly from the piece, or leave the stop out."

    /// The next round's collection name: "Chip export controls" → "Chip export controls, round 2"; "…, round 2" →
    /// "…, round 3". "Crash course: X" keeps its prefix.
    public static func nextTitle(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let range = trimmed.range(of: #", round (\d+)$"#, options: .regularExpression) {
            let digits = trimmed[range].filter(\.isNumber)
            let round = (Int(digits) ?? 1) + 1
            return String(trimmed[..<range.lowerBound]) + ", round \(round)"
        }
        return trimmed + ", round 2"
    }

    /// "9 sources · 6 heard, 3 left".
    public static func sourcesLine(_ sources: [Source]) -> String {
        let heard = sources.filter { $0.isFinished || $0.percentHeard > 0 }.count
        let total = sources.count == 1 ? "1 source" : "\(sources.count) sources"
        return "\(total) \u{B7} \(heard) heard, \(sources.count - heard) left"
    }

    /// The prompt. It opens with `AssistantSetupPrompt.firstSentence`, so Paste & go never mistakes it for a reply.
    public static func make(
        topic: String, by: String?, sources: [Source], margins: [Margin], skipped: [Skipped], notFound: [NotFound] = [],
        includesMarginWords: Bool
    ) -> String {
        let title = nextTitle(topic)
        var lines: [String] = []
        lines.append("\(AssistantSetupPrompt.firstSentence) You gave me a research list on \"\(flat(topic))\", and I have listened to it at your stops. Please make the next round.")
        lines.append("")
        lines.append("What I heard:")
        for source in sources {
            let state = source.isFinished ? "finished" : (source.percentHeard > 0 ? "\(source.percentHeard)% heard" : "not started")
            let link = AIBriefLink.sendable(source.url).map { " (\($0))" } ?? ""
            lines.append("- \(flat(AIBriefLink.name(source.title)))\(link): \(state)")
        }
        let kept = margins.prefix(maxMargins)
        if !kept.isEmpty {
            lines.append("")
            lines.append(includesMarginWords ? "My Margins on it, my own notes as I listened:" : "Where I left Margins (I kept their words to myself):")
            for margin in kept {
                let place = margin.minutesIn.map { ", \($0) min in" } ?? ""
                let words = includesMarginWords ? margin.words.map { ": \"\(String(flat($0).prefix(maxMarginCharacters)))\"" } ?? "" : ""
                lines.append("- \(flat(AIBriefLink.name(margin.sourceTitle)))\(place)\(words)")
            }
        }
        if !skipped.isEmpty {
            lines.append("")
            lines.append("Stops I passed by:")
            for stop in skipped { lines.append("- \(flat(AIBriefLink.name(stop.sourceTitle))): \(flat(stop.note))") }
        }
        let missing = notFound.filter { !flat($0.quote).isEmpty }.prefix(maxNotFound)
        if !missing.isEmpty {
            lines.append("")
            lines.append(notFoundHeading)
            for stop in missing {
                let quote = flat(stop.quote)
                let cut = quote.count > maxQuoteCharacters ? String(quote.prefix(maxQuoteCharacters)) + "\u{2026}" : quote
                let title = flat(AIBriefLink.name(stop.sourceTitle))
                lines.append(title.isEmpty ? "- \"\(cut)\"" : "- \(title): \"\(cut)\"")
            }
            lines.append(notFoundAsk)
        }
        lines.append("")
        lines.append("How we'll work:")
        lines.append("1. Ask me at most two short questions about where to go next, then wait for my answers. While we talk, write no list or code block.")
        lines.append("2. When I say \"make the list\", give me new primary sources that follow from my Margins, not ones I have already heard. Use each one's own page; for a podcast episode, an Apple Podcasts episode link if you can.")
        lines.append(AssistantSetupPrompt.researchStopsParagraph)
        lines.append(AssistantSetupPrompt.researchWhyLine)
        lines.append(AssistantSetupPrompt.quoteMatchingLine)
        lines.append("")
        lines.append("The list is one JSON code block in the same format as before, with \"title\": \"\(flat(title))\".")
        lines.append("")
        lines.append("```json")
        lines.append("{ \"schemaVersion\": \"\(LinkListFile.schemaVersion)\", \"by\": \"Claude\", \"title\": \"\(flat(title))\",")
        lines.append("  \"entries\": [ { \"url\": \"https://example.com/next-source\", \"why\": \"What it adds to the last round\", \"stops\": [ { \"quote\": \"The opening words of the passage, copied exactly as written\", \"note\": \"One line on why\" } ] } ] }")
        lines.append("```")
        lines.append("")
        lines.append("Rules: every link starts with https://. At most \(LinkListFile.maxEntries) entries.")
        lines.append("")
        lines.append("How it gets to my phone: right after the block, add this line: \"\(AssistantSetupPrompt.handBackLine)\"")
        return lines.joined(separator: "\n")
    }

    /// One line, with `"` as `'` and no backticks, so a title can't break the prompt's JSON.
    static func flat(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).joined(separator: " ")
            .map { $0 == "\"" || $0 == "\\" || $0 == "`" ? "'" : $0 }
            .reduce(into: "") { $0.append($1) }
            .trimmingCharacters(in: .whitespaces)
    }
}
