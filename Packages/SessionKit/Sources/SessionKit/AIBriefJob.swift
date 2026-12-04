import Foundation

/// Your AI's "New shows" job (#5474, Design 2026-12-03): three tap questions (the topic, the kinds of shows, how many),
/// then a brief the listener copies into their own AI. The words, the choices and the rules for moving on live here so
/// the screen and the host tests can't drift apart; `AIBriefFlow` in the app draws them.
public enum AIBriefJob {
    // MARK: Your AI's row

    public static let rowTitle = "New shows"
    public static let rowDetail = "Ask your AI for a collection to follow"
    public static let rowSymbol = "dot.radiowaves.left.and.right"
    public static let rowAccessibilityLabel = "New shows. Ask your AI for a collection to follow."

    // MARK: Questions

    public static let topicQuestion = "What should the collection be about?"
    public static let topicPlaceholder = "Space news"
    /// The most characters of a topic; a collection's name holds `FollowListName.maxLength`.
    public static let maxTopicCharacters = FollowListName.maxLength
    public static let topicExamples = ["Space news", "Climate science", "Basketball", "Food history", "Startups", "Birds"]

    public static let kindsQuestion = "What kind of shows?"
    public static let countQuestion = "How many shows?"
    public static let next = "Next"
    public static let back = "Back"
    public static let cancel = "Cancel"

    /// "Question 1 of 3".
    public static func progressLabel(_ step: Int) -> String { "Question \(step) of 3" }

    /// The kinds of shows the second question offers. Picking none means "any mix".
    public enum Kind: String, Codable, CaseIterable, Equatable, Sendable {
        case news
        case analysis
        case podcasts
        case newsletters

        public var title: String {
            switch self {
            case .news: "News"
            case .analysis: "Analysis"
            case .podcasts: "Podcasts"
            case .newsletters: "Newsletters"
            }
        }

        public var detail: String {
            switch self {
            case .news: "What happened this week"
            case .analysis: "Why it matters, from people who know"
            case .podcasts: "Talk and interviews to listen to"
            case .newsletters: "Posts read aloud to you"
            }
        }
    }

    /// How many shows the third question offers.
    public enum Size: String, Codable, CaseIterable, Equatable, Sendable {
        case handful
        case fullShelf

        public var title: String {
            switch self {
            case .handful: "A handful"
            case .fullShelf: "A full shelf"
            }
        }

        public var count: Int {
            switch self {
            case .handful: 5
            case .fullShelf: LinkListFile.maxFollows
            }
        }

        public var detail: String { "\(count) shows" }
    }

    // MARK: Brief

    public static let briefEyebrow = "You'll get back"
    /// "Up to 5 shows · a collection on Following".
    public static func briefFootnote(_ size: Size) -> String { "Up to \(size.count) shows · a collection on Following" }
    public static let copyBrief = "Copy brief to my AI"
    public static let shareBrief = "Share, with my listening history"
    public static let copyAgain = "Copy brief again"
    public static let copiedAgain = "Copied"
    public static let pasteReply = "Paste your AI's reply"
    public static let readingReply = "Reading your AI's reply…"
    public static let done = "Done"
    public static let stepCopy = "Copy the brief"
    public static let stepCopied = "Copied"
    public static let stepShared = "Shared"
    public static let stepAsk = "Ask your AI"
    public static let stepPaste = "Paste the reply"
    public static let copiedAnnouncement = "Copied. Open your AI, then come back and paste its reply."
    /// The refusal for chat text that holds no block: the AI hasn't made the collection yet.
    public static let chatNotCollection = "That's the chat, not the collection yet. Ask your AI to make the collection, then copy the block it gives you."

    // MARK: Result

    /// "Following 4 new shows", "Following 1 new show", "Collection added" (nothing new, but the collection saved), or
    /// "Nothing followed".
    public static func resultTitle(followed: Int, savedCollection: Bool) -> String {
        if followed > 0 { return followed == 1 ? "Following 1 new show" : "Following \(followed) new shows" }
        return savedCollection ? "Collection added" : "Nothing followed"
    }

    /// "5 shows · on Following".
    public static func collectionDetail(showCount: Int) -> String {
        "\(showCount == 1 ? "1 show" : "\(showCount) shows") · on Following"
    }
}

/// The listener's answers to "New shows", kept as one string in the sheet's scene storage so the flow comes back on its
/// step after the listener visits their AI app and the system suspends this one (Design 2026-12-03, device conditions).
public struct AIBriefAnswers: Codable, Equatable, Sendable {
    /// The screen the flow is on.
    public enum Step: String, Codable, Equatable, Sendable {
        case topic
        case kinds
        case count
        case brief
        /// After Copy or Share: the brief's screen with Paste.
        case paste
    }

    public var step: Step
    public var topic: String
    public var kinds: [AIBriefJob.Kind]
    public var size: AIBriefJob.Size
    /// Whether the brief went by Share rather than Copy, for the "Shared" step label.
    public var shared: Bool

    public init(step: Step = .topic, topic: String = "", kinds: [AIBriefJob.Kind] = [], size: AIBriefJob.Size = .handful, shared: Bool = false) {
        self.step = step
        self.topic = topic
        self.kinds = kinds
        self.size = size
        self.shared = shared
    }

    /// The topic as the field may hold it: at most `AIBriefJob.maxTopicCharacters`.
    public static func limitedTopic(_ text: String) -> String {
        String(text.prefix(AIBriefJob.maxTopicCharacters))
    }

    /// The topic trimmed, as it names the collection.
    public var trimmedTopic: String { topic.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Next is on: the topic is not blank. The kinds and the count always have an answer.
    public var canAdvance: Bool {
        step != .topic || !trimmedTopic.isEmpty
    }

    /// The question number for the progress dots, 1 to 3; nil on the brief.
    public var questionNumber: Int? {
        switch step {
        case .topic: 1
        case .kinds: 2
        case .count: 3
        case .brief, .paste: nil
        }
    }

    /// The step after Next.
    public mutating func advance() {
        guard canAdvance else { return }
        switch step {
        case .topic: step = .kinds
        case .kinds: step = .count
        case .count: step = .brief
        case .brief, .paste: break
        }
    }

    /// The step after Back: every screen but the first has one, so an answer can change from the brief without losing
    /// the others. From the brief (before or after Copy) it goes to the last question.
    public mutating func goBack() {
        switch step {
        case .kinds: step = .topic
        case .count: step = .kinds
        case .brief, .paste: step = .count
        case .topic: break
        }
    }

    /// Whether the screen shows Back (all but the first question).
    public var hasBack: Bool { step != .topic }

    public mutating func toggle(_ kind: AIBriefJob.Kind) {
        if let index = kinds.firstIndex(of: kind) { kinds.remove(at: index) } else { kinds.append(kind) }
    }

    /// The prompt job these answers ask for.
    public var job: AssistantSetupPrompt.Job {
        .newShows(topic: trimmedTopic, kinds: AIBriefJob.Kind.allCases.filter(kinds.contains), count: size.count)
    }

    /// The answers as one string, for `@SceneStorage`.
    public var stored: String {
        guard let data = try? JSONEncoder().encode(self) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    /// The answers a stored string holds; a fresh start when it holds none this build can read.
    public init(stored: String) {
        self = (try? JSONDecoder().decode(AIBriefAnswers.self, from: Data(stored.utf8))) ?? AIBriefAnswers()
    }
}
