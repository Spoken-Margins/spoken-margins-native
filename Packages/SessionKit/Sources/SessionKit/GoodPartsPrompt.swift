import Foundation

/// The prompt "Find the good parts" shares with the listener's own AI for one long item (#5475, Design "The prompts"):
/// ask the listener what they want from it, pick 3 to 6 passages, and reply with one link list block whose entry carries
/// `stops`. Built here so a host test can feed its own example block to `LinkListText.find` and prove the prompt never
/// teaches a format the app refuses.
///
/// It opens with the Your AI prompt's recognition sentence, so Paste & go and the sheet's Paste know it when the listener
/// pastes the prompt itself back (`AssistantSetupPrompt.isPrompt`).
public enum GoodPartsPrompt {
    /// How the AI gets the item: its link (a web article), or the app's text of it as an attached file (something the
    /// listener brought in as a file or as pasted text).
    public enum Source: Equatable, Sendable {
        case link(String)
        /// The noun the listener knows it by ("PDF", "book", "text").
        case attachedText(noun: String)
    }

    /// The fewest and most stops the prompt asks for, and the fewest words of each quote.
    public static let askedStops = 3...6
    public static let askedQuoteWords = 8

    public static func make(title: String, source: Source) -> String {
        let cleanTitle = AIBriefLink.name(title).replacingOccurrences(of: "\"", with: "'")
            .split(whereSeparator: \.isNewline).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let noun: String
        let where_: String
        switch source {
        case .link(let url):
            noun = "article"
            where_ = url
        case .attachedText(let given):
            noun = given
            where_ = "the attached text file is the app's copy of it"
        }
        var lines: [String] = []
        lines.append("\(AssistantSetupPrompt.firstSentence) I'm listening to a long \(noun) in it: \"\(cleanTitle)\" (\(where_)).")
        lines.append("")
        lines.append("Before you choose, ask me what I want from it, at most three short questions, then wait. \(readAloudQuestion) Then pick the \(askedStops.lowerBound) to \(askedStops.upperBound) passages most worth my time, appendices included if they matter. For each, copy its opening words exactly as written (at least \(askedQuoteWords) words) and write one line, under 20 words, on why it's worth hearing. Quote only words you have read in it. Put your own name in \"by\".")
        lines.append("")
        lines.append(quoteCheckLine)
        lines.append("")
        lines.append("Reply with one JSON code block in this format:")
        lines.append("")
        lines.append("```json")
        lines.append(exampleBlock(title: cleanTitle, url: { if case .link(let url) = source { return url } else { return nil } }()))
        lines.append("```")
        lines.append("")
        lines.append("Right after the block, add this line: \"\(AssistantSetupPrompt.handBackLine)\"")
        return lines.joined(separator: "\n")
    }

    /// The example list in the prompt: this item's link (when it has one) and title, one example stop.
    static func exampleBlock(title: String, url: String?) -> String {
        let escapedTitle = jsonEscaped(title)
        var entry = "    {\n"
        if let url { entry += "      \"url\": \"\(jsonEscaped(url))\",\n" }
        entry += "      \"title\": \"\(escapedTitle)\",\n"
        entry += "      \"stops\": [\n"
        entry += "        { \"quote\": \"The opening words of the passage, copied exactly\", \"note\": \"One line on why it's worth hearing\" }\n"
        entry += "      ]\n"
        entry += "    }"
        return """
        {
          "schemaVersion": "\(LinkListFile.schemaVersion)",
          "by": "Claude",
          "entries": [
        \(entry)
          ]
        }
        """
    }

    /// The listener's choice of how the stops sound when reached (#6476, owner 2026-12-18: "it could ask me if I wanted to
    /// hear its margins in line or just to be able to read them"). One of the AI's questions, so the set starts with the
    /// Autoplay the listener asked for; the tone marks a stop either way.
    public static let readAloudQuestion = "One of your questions: when I reach a stop, should your note be read aloud, or only shown with a tone? Put my answer in \"readAloud\": true to read aloud, false to only show. If I don't say, leave \"readAloud\" out."

    /// The same choice where the AI doesn't stop to ask (the daily brief): only when the listener already said.
    public static let readAloudLine = "If I've told you whether I want your stop notes read aloud when I reach them, add \"readAloud\": true (read aloud) or false (only shown, with a tone) next to \"by\"; otherwise leave it out."

    /// The quote checker in the public repository (#6472): `Contracts/tools/quote_check.py`, standard-library Python
    /// that places a quote the way `StopLayerPlan` does. Its raw address, so an AI that can run code fetches the file
    /// itself.
    public static let quoteCheckerURL = "https://raw.githubusercontent.com/Spoken-Margins/spoken-margins-native/main/Contracts/tools/quote_check.py"

    /// One sentence for an AI that can run code (#6472). An AI that can't skips it; the prompt's rule in words stays.
    public static let quoteCheckLine = "If you can run code, check your quotes before you send them: run \(quoteCheckerURL) on the text you have open with each quote (python3 quote_check.py text.txt \"quote\" ...), and send only quotes it says are found."

    /// The paragraph the daily brief's prompt gains while the Labs switch is on (Design "The prompts").
    public static let briefParagraph = "If something on the list takes more than about 30 minutes to hear and you have read its text, you may add up to \(askedStops.upperBound) \"stops\" to its entry, as \"stops\": [{ \"quote\": \"its opening words, copied exactly\", \"note\": \"one line on why\" }]. Leave stops out for anything you haven't read. If a stop is a choice you need from me, make its note the question, in at most 80 characters, and add \"decision\": { \"id\": \"short-id\", \"options\": [\"two to four short choices\"], \"default\": \"what stands if I say nothing\" }. Put your own name in \"by\". If I ask you to pick the points I should check, give each such stop a decision whose options are exactly [\"Agree\", \"Disagree\", \"Question\"], with no default. \(readAloudLine)"

    private static func jsonEscaped(_ text: String) -> String {
        var out = ""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if scalar.value < 0x20 { out += String(format: "\\u%04x", scalar.value) } else { out.unicodeScalars.append(scalar) }
            }
        }
        return out
    }
}

/// When the listener last asked their AI for one item's stops (#5475, Design "Paste"). Reopening "Find the good parts"
/// within `window` of an ask opens in the Paste state. Kept in `UserDefaults` under its own key, apart from
/// `AIReplyExpectation`, so the Library card and the brief's paste are unaffected. It survives a relaunch.
public struct GoodPartsAsk: Codable, Equatable, Sendable {
    public static let defaultsKey = "goodPartsAsksV1"
    public static let window: TimeInterval = 24 * 60 * 60

    public var itemId: String
    public var askedAt: Date

    public init(itemId: String, askedAt: Date) {
        self.itemId = itemId
        self.askedAt = askedAt
    }

    /// The ask for `itemId` still inside the window at `now`, or nil.
    public static func recent(itemId: String, now: Date = Date(), defaults: UserDefaults = .standard) -> GoodPartsAsk? {
        load(defaults).first { $0.itemId == itemId && now.timeIntervalSince($0.askedAt) < window && $0.askedAt <= now.addingTimeInterval(60) }
    }

    /// Records an ask, replacing this item's earlier one and dropping asks past the window.
    public static func record(itemId: String, at date: Date = Date(), defaults: UserDefaults = .standard) {
        var asks = load(defaults).filter { $0.itemId != itemId && date.timeIntervalSince($0.askedAt) < window }
        asks.append(GoodPartsAsk(itemId: itemId, askedAt: date))
        save(asks, defaults)
    }

    /// Forgets this item's ask (stops were added, or the listener declined them).
    public static func clear(itemId: String, defaults: UserDefaults = .standard) {
        save(load(defaults).filter { $0.itemId != itemId }, defaults)
    }

    private static func load(_ defaults: UserDefaults) -> [GoodPartsAsk] {
        guard let data = defaults.data(forKey: defaultsKey) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([GoodPartsAsk].self, from: data)) ?? []
    }

    private static func save(_ asks: [GoodPartsAsk], _ defaults: UserDefaults) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(asks) { defaults.set(data, forKey: defaultsKey) }
    }
}

/// The Labs switch "Find the good parts with your AI" (#5475, Design Default 2): off by default, for the owner while
/// copy and paste with an AI is a prototype (his words on #5604). It shows the ⋯ rows and adds the brief prompt's
/// paragraph. Stop replies that arrive through the paste routes work either way.
public enum GoodPartsLabs {
    public static let defaultsKey = "labsFindGoodPartsV1"
    public static let toggleTitle = "Find the good parts with your AI"
    public static let toggleFooter = "Adds Find the good parts to the ⋯ menu of long articles. Your AI marks a few stops, and Skim goes stop to stop."
    /// The row shows only for text that takes at least this long to hear.
    public static let minimumSeconds: Double = 20 * 60

    public static func isOn(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: defaultsKey)
    }

    /// Whether "Find the good parts" is offered for an item: Labs on, not native audio (the AI can't quote an episode
    /// the app holds no transcript for), its text on the phone, and at least `minimumSeconds` long at 1×.
    public static func offers(labsOn: Bool, isNativeAudio: Bool, textCharacterCount: Int) -> Bool {
        guard labsOn, !isNativeAudio, textCharacterCount > 0 else { return false }
        return Double(textCharacterCount) / ListeningTimeEstimator.defaultCharactersPerSecond >= minimumSeconds
    }

    /// The same for a loaded item: its text length comes from the stored count, so a redraw never counts a long text.
    public static func offers(labsOn: Bool, item: ItemDetailState) -> Bool {
        offers(labsOn: labsOn, isNativeAudio: item.isNativeAudio, textCharacterCount: item.lengthTextCharacterCount ?? item.text.utf16.count)
    }
}

/// The words on the "Find the good parts" sheet that come from the item (#5475, Design "Screens"), and the menu row's.
public enum GoodPartsSheetWords {
    public static let menuTitle = "Find the good parts"
    public static let menuSymbol = "text.magnifyingglass"
    public static let sheetTitle = "Find the good parts"
    public static let askTitle = "Ask your AI"
    public static let pasteTitle = "Paste your AI's reply"
    public static let askAgainTitle = "Ask again"
    public static let notNowTitle = "Not now"
    public static let doneTitle = "Done"
    public static let removeTitle = "Remove these stops"
    /// A set that asks: "Remove these decisions" (#6345 Design, "Sheet").
    public static func removeTitle(hasDecisions: Bool) -> String { hasDecisions ? "Remove these decisions" : removeTitle }
    public static let notFoundHeader = "Not found in this copy"
    public static let stripAccessibilityLabel = "Your AI marks a few stops along the article"
    public static let readingLine = "Reading your AI's reply…"
    public static let removedConfirmation = "Stops removed."

    /// How the AI gets the item: its public page's link, or the app's text of it as a file for something the listener
    /// brought in (a PDF, a book, a text file, pasted words).
    public static func source(originalSourceURL: URL?, externalReference: String) -> GoodPartsPrompt.Source {
        if let link = AIBriefLink.sendable(originalSourceURL?.absoluteString) { return .link(link) }
        return .attachedText(noun: textNoun(externalReference: externalReference))
    }

    /// The same, for an item found by its addresses after a reply (the page it came from first).
    public static func source(itemLinks: [String]) -> GoodPartsPrompt.Source {
        if let link = AIBriefLink.sendable(itemLinks.first) { return .link(link) }
        return .attachedText(noun: "text")
    }

    /// "PDF", "book" or "text", from the file the item was brought in from.
    public static func textNoun(externalReference: String) -> String {
        let ext = (externalReference.split(separator: "?").first.map(String.init) ?? externalReference)
            .split(separator: ".").last.map { $0.lowercased() } ?? ""
        switch ext {
        case "pdf": return "PDF"
        case "epub": return "book"
        default: return "text"
        }
    }

    /// "Article · 1 h 32 min", "PDF · 25 min", at 1×.
    public static func kindLine(source: GoodPartsPrompt.Source, textCharacterCount: Int) -> String {
        let kind: String
        switch source {
        case .link: kind = "Article"
        case .attachedText(let noun): kind = noun == "PDF" ? "PDF" : noun.prefix(1).uppercased() + noun.dropFirst()
        }
        let seconds = Double(max(0, textCharacterCount)) / ListeningTimeEstimator.defaultCharactersPerSecond
        return "\(kind) · \(ListeningTimeEstimate.shortDuration(seconds))"
    }

    /// "Your AI gets this article's link", "Your AI gets this PDF's text", "… this book's text", "… this text".
    public static func sourceLine(source: GoodPartsPrompt.Source) -> String {
        switch source {
        case .link: return "Your AI gets this article's link"
        case .attachedText(let noun) where noun == "text": return "Your AI gets this text"
        case .attachedText(let noun): return "Your AI gets this \(noun)'s text"
        }
    }

    /// "Asked your AI at 9:41", in the phone's own time format.
    public static func askedLine(at date: Date, locale: Locale = .current, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return "Asked your AI at \(formatter.string(from: date))"
    }

    /// The file name of the app's text of a brought-in item: "<title> (text).txt", safe for a file name. Never the
    /// title alone, which for a .txt item is its own file's name, so saving it would offer to replace that file (#6885).
    public static func textFileName(title: String) -> String {
        let cleaned = AIBriefLink.name(title).trimmingCharacters(in: .whitespacesAndNewlines).map { "/\\:?*\"<>|\n\r\t".contains($0) ? "-" : $0 }
        let trimmed = String(cleaned)
        let base = trimmed.isEmpty ? "Article" : String(trimmed.prefix(80))
        return base + " (text).txt"
    }
}
