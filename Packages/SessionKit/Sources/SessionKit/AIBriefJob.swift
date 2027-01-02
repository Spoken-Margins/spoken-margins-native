import Foundation

/// Your AI's four jobs (#5474 built "New shows"; #5604 adds Crash course, For a friend and Tidy my shows; Design
/// 2026-12-03): a tile per job, two or three tap questions, then a brief the listener copies into their own AI. The words,
/// the choices and the rules for moving on live here so the screens and the host tests can't drift apart; `AIBriefFlow`
/// and `YourAISettingsScreen` in the app draw them.
public enum AIBriefJob {
    // MARK: Your AI's tiles (#5604)

    /// The line under Your AI's title.
    public static let screenQuestion = "What should your AI help with?"
    /// Tidy's example line while nothing is followed: the tile is dimmed and isn't a button.
    public static let tidyNeedsFollows = "Follow a few shows first"

    /// One job on Your AI. The order is the tiles' order.
    public enum Tile: String, Codable, CaseIterable, Equatable, Sendable {
        case newShows
        case crashCourse
        case friend
        case tidy

        public var title: String {
            switch self {
            case .newShows: "New shows"
            case .crashCourse: "Crash course"
            case .friend: "For a friend"
            case .tidy: "Tidy my shows"
            }
        }

        /// The example under the name, in curly quotes.
        public var example: String {
            switch self {
            case .newShows: "\u{201C}Space news to follow\u{201D}"
            case .crashCourse: "\u{201C}Soil, from zero\u{201D}"
            case .friend: "\u{201C}An hour for Sam's drive\u{201D}"
            case .tidy: "\u{201C}Group my science shows\u{201D}"
            }
        }

        public var symbol: String {
            switch self {
            case .newShows: "dot.radiowaves.left.and.right"
            case .crashCourse: "book"
            case .friend: "gift"
            case .tidy: "square.stack"
            }
        }

        /// Friends are plum in the app; every other tile is soft green.
        public var isFriendTinted: Bool { self == .friend }

        /// The reply lands in the Library (a collection with Play All), not on Following.
        public var landsInLibrary: Bool { self == .crashCourse || self == .friend }

        public var identifier: String {
            switch self {
            case .newShows: "yourAI.job.newShows"
            case .crashCourse: "yourAI.job.crashCourse"
            case .friend: "yourAI.job.friend"
            case .tidy: "yourAI.job.tidy"
            }
        }
    }

    /// Whether a tile can be tapped: Tidy needs at least one followed show.
    public static func isAvailable(_ tile: Tile, followCount: Int) -> Bool {
        tile != .tidy || followCount > 0
    }

    /// The example line a tile shows: its own, or Tidy's "Follow a few shows first" while nothing is followed.
    public static func tileExample(_ tile: Tile, followCount: Int) -> String {
        isAvailable(tile, followCount: followCount) ? tile.example : tidyNeedsFollows
    }

    /// "New shows. Space news to follow." (VoiceOver adds "Button"); "Tidy my shows, dimmed. Follow a few shows first."
    public static func tileAccessibilityLabel(_ tile: Tile, followCount: Int) -> String {
        guard isAvailable(tile, followCount: followCount) else { return "\(tile.title), dimmed. \(tidyNeedsFollows)." }
        let example = tile.example.trimmingCharacters(in: CharacterSet(charactersIn: "\u{201C}\u{201D}"))
        return "\(tile.title). \(example)."
    }

    // MARK: New shows (#5474)

    public static let rowTitle = Tile.newShows.title
    public static let rowSymbol = Tile.newShows.symbol

    // MARK: Questions

    public static let topicQuestion = "What should the collection be about?"
    public static let topicPlaceholder = "Space news"
    /// The most characters of a topic; a collection's name holds `FollowListName.maxLength`.
    public static let maxTopicCharacters = FollowListName.maxLength
    /// The most characters of a Crash course question or a friend's interests, which are sentences in the prompt and
    /// not a collection's name (#7207).
    public static let maxQuestionCharacters = 300
    public static let topicExamples = ["Space news", "Climate science", "Basketball", "Food history", "Startups", "Birds"]

    public static let kindsQuestion = "What kind of shows?"
    public static let countQuestion = "How many shows?"
    public static let next = "Next"
    public static let back = "Back"
    public static let cancel = "Cancel"

    /// "Question 1 of 3", "Question 2 of 2".
    public static func progressLabel(_ step: Int, of total: Int = 3) -> String { "Question \(step) of \(total)" }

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

    // MARK: Crash course (#5604)

    public static let courseTopicQuestion = "What do you want to learn?"
    public static let courseTopicPlaceholder = "Soil"
    public static let courseTopicExamples = ["Soil", "The French Revolution", "How chips are made", "Bird song", "Jazz harmony", "Tax basics"]
    public static let levelQuestion = "Where are you starting?"
    public static let paceQuestion = "How much time do you have?"
    /// Under the topic field: a syllabus or reading list is a starting point too (Cole, 2026-12-07, #5872).
    public static let courseTopicSyllabusHint = "Or attach a syllabus in your AI's chat."

    /// Where the listener starts. Nothing is picked at first: a wrong guess changes the whole course (Default taken 7).
    public enum Level: String, Codable, CaseIterable, Equatable, Sendable {
        case newToIt
        case basics
        case deepEnd

        public var title: String {
            switch self {
            case .newToIt: "New to it"
            case .basics: "Know the basics"
            case .deepEnd: "Deep end"
            }
        }

        public var detail: String {
            switch self {
            case .newToIt: "Start from the very beginning"
            case .basics: "Skip the intro, keep it plain"
            case .deepEnd: "Experts talking to experts"
            }
        }
    }

    /// How much time the course fills. "About an hour" is picked at first; "Every morning" is the daily brief (Default
    /// taken 2). "A long day" is the 4 to 6 hour research queue skimmed at its stops (#5872). Raw values are stored.
    public enum Pace: String, Codable, CaseIterable, Equatable, Sendable {
        case allAtOnce
        case longWeekend
        case longDay
        case everyMorning

        public var title: String {
            switch self {
            case .allAtOnce: "About an hour"
            case .longWeekend: "An afternoon"
            case .longDay: "A long day"
            case .everyMorning: "Every morning"
            }
        }

        public var detail: String {
            switch self {
            case .allAtOnce: "The best few sources, in order"
            case .longWeekend: "About three hours"
            case .longDay: "Four to six hours, skimmed at the stops"
            case .everyMorning: "A fresh 20 minutes each day"
            }
        }

        /// How much, on the brief's footnote.
        public var footnote: String {
            switch self {
            case .allAtOnce: "About an hour, in order"
            case .longWeekend: "About three hours, in order"
            case .longDay: "Four to six hours, with stops"
            case .everyMorning: "About 20 minutes"
            }
        }

        /// The time the prompt gives the AI.
        public var budget: String {
            switch self {
            case .allAtOnce: "about an hour"
            case .longWeekend: "about three hours"
            case .longDay: "four to six hours of sources, which I'll skim at your stops"
            case .everyMorning: "a fresh 20 minutes each day"
            }
        }
    }

    // MARK: For a friend (#5604)

    public static let friendNameQuestion = "Who's it for?"
    public static let friendNamePlaceholder = "Sam"
    /// The most characters of a friend's name.
    public static let maxFriendNameCharacters = 30
    public static let interestsQuestion = "What are they into?"
    public static let interestsPlaceholder = "Cycling"
    public static let interestsExamples = ["Cycling", "True crime", "Jazz", "Startups", "Cooking", "Football"]
    public static let friendTimeQuestion = "How much time do they have?"

    /// How long the friend has. "A long drive" is picked at first.
    public enum FriendTime: String, Codable, CaseIterable, Equatable, Sendable {
        case commute
        case longDrive
        case weekend

        public var title: String {
            switch self {
            case .commute: "A commute"
            case .longDrive: "A long drive"
            case .weekend: "A weekend"
            }
        }

        public var detail: String {
            switch self {
            case .commute: "About 20 minutes"
            case .longDrive: "About an hour"
            case .weekend: "A few hours"
            }
        }
    }

    // MARK: Tidy my shows (#5604)

    public static let themeQuestion = "Which of your shows go together?"
    public static let themePlaceholder = "Science"
    public static let themeExamples = ["Science", "News", "Comedy", "Tech", "History"]
    public static let tidyCountQuestion = "How many at most?"
    /// The most followed shows a Tidy brief lists; the most recently followed come first (device conditions, long-source).
    public static let maxTidyShows = 200

    /// The shows a Tidy brief lists: every followed show (a Quiet one too), the most recently followed first, at most
    /// `maxTidyShows`. Each link is the feed exactly as the app follows it, so the AI's reply names shows the listener
    /// already follows.
    public static func tidyShows(from subscriptions: [FeedSubscription]) -> [AssistantSetupPrompt.Show] {
        subscriptions
            .sorted { $0.createdAt > $1.createdAt }
            .prefix(maxTidyShows)
            .map { AssistantSetupPrompt.Show(title: FollowingShowRows.displayTitle(of: $0), url: $0.source.canonicalURL) }
    }

    /// The one brief that carries the listener's own data says so: "The brief lists the 23 shows you follow.", or
    /// "The brief lists the names and links of 200 of the 400 shows you follow." past the cap.
    public static func tidyPrivacyLine(followCount: Int) -> String {
        if followCount > maxTidyShows {
            return "The brief lists the names and links of \(maxTidyShows) of the \(followCount) shows you follow."
        }
        return followCount == 1 ? "The brief lists the 1 show you follow." : "The brief lists the \(followCount) shows you follow."
    }

    // MARK: Brief

    public static let briefEyebrow = "You'll get back"
    /// "Up to 5 shows · a collection on Following".
    public static func briefFootnote(_ size: Size) -> String { "Up to \(size.count) shows · a collection on Following" }
    /// The brief's title: what comes back, named before it exists. "Crash course: Soil", "Soil · Dec 3" (Every morning),
    /// "For Sam", the Tidy theme, or the New shows topic.
    public static func briefTitle(_ answers: AIBriefAnswers, date: Date, locale: Locale = .current, timeZone: TimeZone = .current) -> String {
        switch answers.tile {
        case .newShows: answers.trimmedTopic
        case .crashCourse:
            answers.pace == .everyMorning
                ? "\(AssistantSetupPrompt.courseName(answers.courseTopic)) · \(shortDay(date, locale: locale, timeZone: timeZone))"
                : "Crash course: \(AssistantSetupPrompt.courseName(answers.courseTopic))"
        case .friend: "For \(answers.friendDisplayName)"
        case .tidy: answers.trimmedTheme
        }
    }

    /// The brief's footnote: how much, and where it lands.
    public static func briefFootnote(_ answers: AIBriefAnswers) -> String {
        switch answers.tile {
        case .newShows: briefFootnote(answers.size)
        case .crashCourse:
            answers.pace == .everyMorning
                ? "About 20 minutes · today's brief in your Library"
                : "\(answers.pace.footnote) · a collection in your Library"
        case .friend: "\(answers.friendTime.detail) · a collection in your Library"
        case .tidy: "Shows you already follow · a collection on Following"
        }
    }

    /// After Copy on "Every morning" with a Quick Folder chosen: the AI saves the file there, so no Paste is expected.
    public static let quickFolderSaves = "Your AI saves it to your Quick Folder"

    private static func shortDay(_ date: Date, locale: Locale, timeZone: TimeZone) -> String {
        var calendar = locale.calendar
        calendar.timeZone = timeZone
        let style = Date.FormatStyle(date: .omitted, time: .omitted, locale: locale, calendar: calendar, timeZone: timeZone)
            .month(.abbreviated)
            .day()
        return date.formatted(style)
    }

    public static let copyBrief = "Copy brief to my AI"
    public static let shareBrief = "Share, with my listening history"
    /// The Crash course's one send (#5872): the brief and the what-I've-heard file in one share sheet.
    public static let sendToMyAI = "Send to My AI"
    public static let copyBriefOnly = "Copy Brief Only"
    /// The Crash course brief's title and its first row's detail: "Know the basics · a long day" (#5872 Design, mockup 4).
    public static let crashCourseBriefTitle = "Your crash course brief"
    public static func crashCourseTopicDetail(_ answers: AIBriefAnswers) -> String {
        [answers.level?.title, answers.pace.title.lowercased()].compactMap { $0 }.joined(separator: " \u{B7} ")
    }
    /// The brief's ⋯ menu, which holds Copy Brief Only.
    public static let moreActions = "More"
    public static let heardTitle = "What you've heard"
    public static let marginWordsTitle = "My Margins' words"

    /// The brief's heard row: "14 in 6 months · titles, how far", or "Nothing heard yet" (the file isn't attached then).
    public static func heardLine(items: Int) -> String {
        items == 0 ? "Nothing heard yet" : "\(items) in 6 months \u{B7} titles, how far"
    }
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

    // MARK: In your Library (#5604)

    /// After a paste that made a Library collection.
    public static let arrivedTitle = "In your Library"
    public static let playAll = "Play All"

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

/// The listener's answers to one Your AI job, kept as one string in the sheet's scene storage so the flow comes back on
/// its step after the listener visits their AI app and the system suspends this one (Design 2026-12-03, device
/// conditions). One value holds every job's answers; `tile` says which job's questions are asked.
public struct AIBriefAnswers: Codable, Equatable, Sendable {
    /// The screen the flow is on.
    public enum Step: String, Codable, Equatable, Sendable {
        // New shows
        case topic
        case kinds
        case count
        // Crash course
        case courseTopic
        case level
        case pace
        // For a friend
        case friendName
        case interests
        case friendTime
        // Tidy my shows
        case theme
        case tidyCount
        case brief
        /// After Copy or Share: the brief's screen with Paste.
        case paste
    }

    public var tile: AIBriefJob.Tile
    public var step: Step
    /// New shows: the collection's name.
    public var topic: String
    public var kinds: [AIBriefJob.Kind]
    public var size: AIBriefJob.Size
    /// Crash course.
    public var courseTopic: String
    public var level: AIBriefJob.Level?
    public var pace: AIBriefJob.Pace
    /// For a friend. A blank name reads as "a friend".
    public var friendName: String
    public var interests: String
    public var friendTime: AIBriefJob.FriendTime
    /// Tidy my shows.
    public var theme: String
    public var tidySize: AIBriefJob.Size
    /// Whether the brief went by Share rather than Copy, for the "Shared" step label.
    public var shared: Bool

    public init(
        tile: AIBriefJob.Tile = .newShows,
        step: Step? = nil,
        topic: String = "",
        kinds: [AIBriefJob.Kind] = [],
        size: AIBriefJob.Size = .handful,
        courseTopic: String = "",
        level: AIBriefJob.Level? = nil,
        pace: AIBriefJob.Pace = .allAtOnce,
        friendName: String = "",
        interests: String = "",
        friendTime: AIBriefJob.FriendTime = .longDrive,
        theme: String = "",
        tidySize: AIBriefJob.Size = .fullShelf,
        shared: Bool = false
    ) {
        self.tile = tile
        self.step = step ?? Self.questions(for: tile)[0]
        self.topic = topic
        self.kinds = kinds
        self.size = size
        self.courseTopic = courseTopic
        self.level = level
        self.pace = pace
        self.friendName = friendName
        self.interests = interests
        self.friendTime = friendTime
        self.theme = theme
        self.tidySize = tidySize
        self.shared = shared
    }

    /// A stored string from the build before #5604 holds only New shows' fields: each field this build added reads as
    /// its first value, so that flow still comes back on its step.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let fresh = AIBriefAnswers()
        tile = try c.decodeIfPresent(AIBriefJob.Tile.self, forKey: .tile) ?? .newShows
        step = try c.decode(Step.self, forKey: .step)
        topic = try c.decodeIfPresent(String.self, forKey: .topic) ?? fresh.topic
        kinds = try c.decodeIfPresent([AIBriefJob.Kind].self, forKey: .kinds) ?? fresh.kinds
        size = try c.decodeIfPresent(AIBriefJob.Size.self, forKey: .size) ?? fresh.size
        courseTopic = try c.decodeIfPresent(String.self, forKey: .courseTopic) ?? fresh.courseTopic
        level = try c.decodeIfPresent(AIBriefJob.Level.self, forKey: .level)
        pace = try c.decodeIfPresent(AIBriefJob.Pace.self, forKey: .pace) ?? fresh.pace
        friendName = try c.decodeIfPresent(String.self, forKey: .friendName) ?? fresh.friendName
        interests = try c.decodeIfPresent(String.self, forKey: .interests) ?? fresh.interests
        friendTime = try c.decodeIfPresent(AIBriefJob.FriendTime.self, forKey: .friendTime) ?? fresh.friendTime
        theme = try c.decodeIfPresent(String.self, forKey: .theme) ?? fresh.theme
        tidySize = try c.decodeIfPresent(AIBriefJob.Size.self, forKey: .tidySize) ?? fresh.tidySize
        shared = try c.decodeIfPresent(Bool.self, forKey: .shared) ?? fresh.shared
        // A step that isn't one of this job's screens starts the job again.
        if step != .brief, step != .paste, !Self.questions(for: tile).contains(step) {
            step = Self.questions(for: tile)[0]
        }
    }

    /// The job's questions, in order: three for New shows, Crash course and For a friend; two for Tidy.
    public static func questions(for tile: AIBriefJob.Tile) -> [Step] {
        switch tile {
        case .newShows: [.topic, .kinds, .count]
        case .crashCourse: [.courseTopic, .level, .pace]
        case .friend: [.friendName, .interests, .friendTime]
        case .tidy: [.theme, .tidyCount]
        }
    }

    public var questions: [Step] { Self.questions(for: tile) }

    /// A topic that names a collection, as the field may hold it (New shows, Tidy): at most `maxTopicCharacters`.
    public static func limitedTopic(_ text: String) -> String {
        String(text.prefix(AIBriefJob.maxTopicCharacters))
    }

    /// A Crash course question or a friend's interests, as the field may hold it: at most `maxQuestionCharacters`.
    public static func limitedQuestion(_ text: String) -> String {
        String(text.prefix(AIBriefJob.maxQuestionCharacters))
    }

    /// A friend's name as the field may hold it: at most `AIBriefJob.maxFriendNameCharacters`.
    public static func limitedFriendName(_ text: String) -> String {
        String(text.prefix(AIBriefJob.maxFriendNameCharacters))
    }

    /// The topic trimmed, as it names the collection.
    public var trimmedTopic: String { topic.trimmingCharacters(in: .whitespacesAndNewlines) }
    public var trimmedCourseTopic: String { courseTopic.trimmingCharacters(in: .whitespacesAndNewlines) }
    public var trimmedInterests: String { interests.trimmingCharacters(in: .whitespacesAndNewlines) }
    public var trimmedTheme: String { theme.trimmingCharacters(in: .whitespacesAndNewlines) }
    /// The friend's name, or "a friend" when the field was left blank.
    public var friendDisplayName: String {
        let name = friendName.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "a friend" : name
    }

    /// Next is on: a typed answer is not blank, and "Where are you starting?" has a pick. A friend's name is optional;
    /// every other question always has an answer.
    public var canAdvance: Bool {
        switch step {
        case .topic: !trimmedTopic.isEmpty
        case .courseTopic: !trimmedCourseTopic.isEmpty
        case .level: level != nil
        case .interests: !trimmedInterests.isEmpty
        case .theme: !trimmedTheme.isEmpty
        case .kinds, .count, .pace, .friendName, .friendTime, .tidyCount, .brief, .paste: true
        }
    }

    /// The question number for the progress dots, from 1; nil on the brief.
    public var questionNumber: Int? {
        questions.firstIndex(of: step).map { $0 + 1 }
    }

    /// The step after Next.
    public mutating func advance() {
        guard canAdvance, let index = questions.firstIndex(of: step) else { return }
        step = index + 1 < questions.count ? questions[index + 1] : .brief
    }

    /// The step after Back: every screen but the first has one, so an answer can change from the brief without losing
    /// the others. From the brief (before or after Copy) it goes to the last question.
    public mutating func goBack() {
        if step == .brief || step == .paste {
            step = questions[questions.count - 1]
        } else if let index = questions.firstIndex(of: step), index > 0 {
            step = questions[index - 1]
        }
    }

    /// Whether the screen shows Back (all but the first question).
    public var hasBack: Bool { step != questions[0] }

    public mutating func toggle(_ kind: AIBriefJob.Kind) {
        if let index = kinds.firstIndex(of: kind) { kinds.remove(at: index) } else { kinds.append(kind) }
    }

    /// The New shows prompt job these answers ask for (#5474). Other jobs need the Quick Folder and the followed shows:
    /// `job(quickFolderName:shows:)`.
    public var job: AssistantSetupPrompt.Job { job(quickFolderName: nil, shows: []) }

    /// The prompt job these answers ask for.
    /// - Parameters:
    ///   - quickFolderName: the chosen Quick Folder's name, for Crash course › Every morning.
    ///   - shows: the shows Tidy lists (`AIBriefJob.tidyShows(from:)`).
    public func job(quickFolderName: String?, shows: [AssistantSetupPrompt.Show]) -> AssistantSetupPrompt.Job {
        switch tile {
        case .newShows:
            .newShows(topic: trimmedTopic, kinds: AIBriefJob.Kind.allCases.filter(kinds.contains), count: size.count)
        case .crashCourse:
            .crashCourse(topic: trimmedCourseTopic, level: level ?? .newToIt, pace: pace, quickFolderName: quickFolderName)
        case .friend:
            .friend(name: friendName.trimmingCharacters(in: .whitespacesAndNewlines), interests: trimmedInterests, time: friendTime)
        case .tidy:
            .tidy(theme: trimmedTheme, count: tidySize.count, shows: shows)
        }
    }

    /// After Copy on Crash course › Every morning with a Quick Folder chosen, the AI saves the day's file there, so the
    /// brief shows "Your AI saves it to your Quick Folder" and Done instead of Paste.
    public func expectsQuickFolder(hasQuickFolder: Bool) -> Bool {
        hasQuickFolder && tile == .crashCourse && pace == .everyMorning
    }

    /// The Crash course topic's starting text from the notes a listener wrote on the Your AI screen before #5604
    /// (`AssistantSetupPrompt.notesDefaultsKey`), once (Default taken 10): nil when the field already holds text, the
    /// notes were used before, or there are none. Newlines become spaces; the field's limit applies.
    public static func courseTopicFromOldNotes(_ notes: String?, alreadyUsed: Bool, currentTopic: String) -> String? {
        guard !alreadyUsed, currentTopic.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let notes = AssistantSetupPrompt.cleanedNotes(notes) else { return nil }
        return limitedQuestion(notes)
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
