import Foundation

/// Every line the Settings › Your AI screen, its Paste row and its file picker show, and the Library card's words while a
/// reply from the listener's AI is expected (#5472, Design 2a, 2c and 2d). Written once here so the screen, the card and
/// the host tests can't drift apart.
public enum YourAIWords {
    // MARK: Screen (#5604: four job tiles, then one group to bring the reply back)

    /// Said when Share found no listening signals to send, so only the brief went.
    public static let noSignalsYet = "No listening signals yet, so only the prompt was shared."

    public static let bringBackHeader = "Bring it back"
    public static let pasteReply = "Paste your AI's reply"
    public static let readingList = "Reading your AI's list…"
    public static let readingListSpoken = "Reading your AI's list"
    public static let chooseFile = "Choose a file"
    public static let quickFolder = "Quick Folder"
    /// The one line under the Quick Folder row. The other routes in (Paste & go, Shortcuts) are no longer spelled out
    /// here (#5608): the Paste row above is the way back, and fewer text blocks was the owner's call (2026-12-01).
    public static let quickFolderCaption = "If your AI can save files, it can save the list here."
    /// The screen's one privacy line, above the mini-player. Spoken Margins runs no AI and sends nothing to one.
    public static let privacyFootnote = "Nothing goes to an AI unless you copy or share it."

    /// The Paste row's detail once a list has arrived (the old "Last list" row merged into it): "Last: Space news · today".
    /// - Parameters:
    ///   - title: the last list's title; an untitled list reads "your list".
    ///   - when: the day, already written for the phone ("today", "yesterday", "Dec 3").
    public static func lastDetail(title: String?, when: String) -> String {
        let name = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return "Last: \(name.isEmpty ? "your list" : name) · \(when)"
    }

    // MARK: Refusals (Design 2d)

    /// A JSON object with an `entries` array but no `schemaVersion` marker: the AI dropped the format line.
    public static let missingFormatLine = "Your AI's list is missing its format line. Ask it for the JSON block again, in the format from the prompt."
    /// Text on the Your AI row that holds no list (also a single link: that row takes only lists).
    public static let notAList = "That copy isn't a list from your AI. In the chat, copy the list's code block, then tap Paste again."
    /// Nothing readable reached the Your AI row's Paste.
    public static let nothingCopied = "Nothing was copied. Copy your AI's list, then tap Paste again."

    public static let fileNotAList = "That file isn't a list from your AI. To import other files, use + then Files in the Library."
    public static let fileUnreadable = "That file couldn't be read as a list from your AI."

    // MARK: The Library card while a reply is expected (Design 2c)

    public static let cardReplyTitle = "Your AI's reply"
    public static let cardReplySymbol = "text.bubble"
    public static let cardReplyAccessibilityLabel = "Paste your AI's reply"

    // MARK: Choose a File… (Design 2a)

    /// What a chosen file holds: a list for the arrival, or the message for why nothing is imported.
    public enum FileReading: Equatable, Sendable {
        case list(LinkListFile)
        /// A saved reply holding the rules block from the listener's AI (#4050); it goes to the Rules screen.
        case aiRules(AIRulesReply.Content)
        case refused(String)
    }

    /// Reads a chosen `.json` file's bytes. Pure and synchronous: call it off the main actor. Nothing is imported on any
    /// refusal.
    public static func readFile(_ data: Data?) -> FileReading {
        guard let data else { return .refused(fileUnreadable) }
        if data.count > LinkListFile.maxFileBytes { return .refused(LinkListFile.tooLargeMessage) }
        if let text = String(data: data, encoding: .utf8), AIRulesReply.mightContain(text) {
            switch AIRulesReply.read(text) {
            case .rules(let content): return .aiRules(content)
            case .refused(let message): return .refused(message)
            }
        }
        switch LinkListFile.recognize(data) {
        case .linkList(let list): return .list(list)
        case .rejected(let message): return .refused(message)
        case .notALinkList: break
        }
        guard let text = String(data: data, encoding: .utf8) else { return .refused(fileUnreadable) }
        if LinkListText.looksLikeUnmarkedList(text) { return .refused(missingFormatLine) }
        let body = text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
        guard (try? JSONSerialization.jsonObject(with: Data(body.utf8), options: [.fragmentsAllowed])) != nil else {
            return .refused(fileUnreadable)
        }
        return .refused(fileNotAList)
    }
}
