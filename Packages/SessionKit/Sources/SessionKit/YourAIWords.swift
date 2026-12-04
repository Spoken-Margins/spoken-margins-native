import Foundation

/// Every line the Settings › Your AI screen, its Paste row and its file picker show, and the Library card's words while a
/// reply from the listener's AI is expected (#5472, Design 2a, 2c and 2d). Written once here so the screen, the card and
/// the host tests can't drift apart.
public enum YourAIWords {
    // MARK: Screen

    public static let intro = "Talk with your own AI, such as Claude or ChatGPT, to build a short list, then bring the list back here. Spoken Margins doesn't run an AI and sends nothing to one. Your AI sees only what you copy or share."

    public static let startHeader = "1 · Start a chat"
    public static let notesLabel = "What your brief is for"
    public static let includeSignals = "Include my listening signals"
    public static let includeSignalsCaption = "A log of your listening for shows you follow: when you listened and for how long, what you finished, shared and left Margins on, with titles. Never your Margins' words. It goes as a file with the prompt when you use Share with Your AI."
    public static let share = "Share with Your AI"
    public static let copyPrompt = "Copy Prompt"
    public static let noSignalsYet = "No listening signals yet, so only the prompt was shared."
    public static let copiedPrompt = "Copied. Paste it into a chat with your AI."
    public static let copiedPromptSignalsOn = "Copied the prompt. Your listening signals go only with Share with Your AI."
    public static let startFooter = "Your AI asks a few questions first. When it gives you the list, copy it and come back here."

    /// The Copy Prompt confirmation, which says where the signals go when the switch is on.
    public static func copiedConfirmation(signalsOn: Bool) -> String {
        signalsOn ? copiedPromptSignalsOn : copiedPrompt
    }

    public static let bringBackHeader = "2 · Bring the list back"
    public static let pasteReply = "Paste your AI's reply"
    public static let readingList = "Reading your AI's list…"
    public static let readingListSpoken = "Reading your AI's list"
    public static let chooseFile = "Choose a File…"
    /// The one line under the Quick Folder row. The other routes in (Paste & go, Shortcuts) are no longer spelled out
    /// here (#5608): the Paste row above is the way back, and fewer text blocks was the owner's call (2026-12-01).
    public static let quickFolderCaption = "If your AI can save files, it can save the list here."

    public static let marginsHeader = "Your Margins' words"
    public static let marginsWords = "To let your AI read your Margins' words, export them yourself from the Margins tab as Markdown. Nothing goes on its own."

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
