import Foundation
import SessionKit
import SessionKitPersistence

/// The AI round trips: **Send my listening** and paste the rules back (#4050), and the briefs whose reply is a list of
/// links (#5604). Nothing is sent from here; the listener shares a file or copies a prompt themselves.
extension NotesHandlers {
    struct ReviewRequest: Decodable { let includeMarginWords: Bool }
    struct Review: Encodable { let fileName: String; let text: String; let played: Int; let shows: Int; let margins: Int }
    struct Paste: Decodable { let text: String }
    struct RuleCard: Encodable { let id: String; let sentence: String; let why: String? }
    struct LeftOutCard: Encodable { let id: String; let text: String; let reason: String }
    struct Waiting: Encodable { let rules: [RuleCard]; let leftOut: [LeftOutCard]; let worthSending: [String] }
    struct RuleID: Decodable { let id: String }
    struct Brief: Decodable {
        /// An `AIBriefJob.Tile` raw value.
        let tile: String
        let topic: String
        /// The friend's name, for `friend`.
        let name: String
        /// Raw values of the tile's choices; empty takes the iPhone's default.
        let size: String, level: String, pace: String, friendTime: String
    }
    struct Prompt: Encodable { let text: String }
    struct TidyNote: Encodable { let text: String; let canCopy: Bool }
    struct Link: Encodable { let url: String; let title: String?; let follow: Bool }
    struct Reply: Encodable { let title: String?; let links: [Link]; let skipped: Int; let message: String? }

    static func proposalsFile() throws -> AIRuleProposalsFile {
        AIRuleProposalsFile(directory: try directory(CoreContext.current()))
    }

    static func checked(_ group: AIRuleProposalGroup, store: SQLiteSessionStore) throws -> AIRuleProposalCheck.Result {
        let subscriptions = try store.loadFeedSubscriptions()
        return AIRuleProposalCheck.check(
            group, subscriptions: subscriptions, lists: try store.loadFollowLists(), rules: try store.loadListeningRules(),
            shows: ListeningRuleScreens.shows(subscriptions: subscriptions, entries: try store.loadFeedEntries(subscriptionId: nil)))
    }

    static func waiting() throws -> Waiting {
        let store = try CoreContext.current().store
        guard let group = try proposalsFile().load() else { return Waiting(rules: [], leftOut: [], worthSending: []) }
        let result = try checked(group, store: store)
        let picks = group.worthSending.map { pick in
            let title = (try? store.loadSession(id: pick.sessionId)).flatMap { $0 }
                .flatMap { try? store.loadItem(id: $0.itemId).title } ?? "A Margin"
            return pick.why.map { "\(title): \($0)" } ?? title
        }
        return Waiting(
            rules: result.usable.map { RuleCard(id: $0.id, sentence: $0.sentence, why: $0.proposal.draft.why) },
            leftOut: result.leftOut.map { LeftOutCard(id: $0.id, text: $0.text, reason: $0.reason.message) },
            worthSending: picks)
    }

    static func drop(_ id: String) throws {
        let file = try proposalsFile()
        guard var group = file.load() else { return }
        group.proposals.removeAll { $0.id == id }
        try file.save(group.isEmpty ? nil : group)
    }

    static let aiTable: [String: CoreHandler] = [
        "notes.ai.review": method { (input: ReviewRequest) in
            let built = try ListeningReviewLoader.build(store: CoreContext.current().store, includeMarginWords: input.includeMarginWords)
            return Review(
                fileName: built.fileName, text: built.markdown, played: built.summary.played, shows: built.summary.shows,
                margins: built.summary.margins)
        },
        "notes.ai.paste": method { (input: Paste) in
            switch AIRulesReply.read(input.text) {
            case .rules(let content):
                try proposalsFile().save(AIRuleProposalGroup(reply: content, receivedAt: Date()))
                return try waiting()
            case .refused(let message):
                throw CoreFailure("not_rules", message)
            }
        },
        "notes.ai.waiting": method { (_: Nothing) in try waiting() },
        "notes.ai.turnOn": method { (input: RuleID) async throws -> Waiting in
            let store = try CoreContext.current().store
            guard let group = try proposalsFile().load(),
                  let usable = try checked(group, store: store).usable.first(where: { $0.id == input.id })
            else { return try waiting() }
            let change = try await ListeningRulesStore(store: store).addAIRule(usable.rule, proposalID: usable.id, receivedAt: group.receivedAt)
            if change.isFull { throw CoreFailure("full", AIRulesWords.LeftOutReason.full.message) }
            if change.refusal != nil { throw CoreFailure("refused", AIRulesWords.couldNotKeep) }
            try drop(input.id)
            return try waiting()
        },
        "notes.ai.dismiss": method { (input: RuleID) in
            try drop(input.id)
            return try waiting()
        },
        "notes.ai.brief": method { (input: Brief) in
            guard let tile = AIBriefJob.Tile(rawValue: input.tile) else { throw CoreFailure("unknown_tile", "Unknown AI job.") }
            let store = try CoreContext.current().store
            var answers = AIBriefAnswers(tile: tile)
            answers.topic = AIBriefAnswers.limitedTopic(input.topic)
            answers.courseTopic = AIBriefAnswers.limitedQuestion(input.topic)
            answers.interests = answers.courseTopic
            answers.theme = answers.topic
            answers.friendName = AIBriefAnswers.limitedFriendName(input.name)
            answers.level = AIBriefJob.Level(rawValue: input.level) ?? .newToIt
            if let size = AIBriefJob.Size(rawValue: input.size) { answers.size = size; answers.tidySize = size }
            if let pace = AIBriefJob.Pace(rawValue: input.pace) { answers.pace = pace }
            if let time = AIBriefJob.FriendTime(rawValue: input.friendTime) { answers.friendTime = time }
            let shows = tile == .tidy ? TidyShows(subscriptions: try store.loadFeedSubscriptions()).shows : []
            return Prompt(text: AssistantSetupPrompt.make(job: answers.job(quickFolderName: nil, shows: shows), date: Date()))
        },
        "notes.ai.tidyNote": method { (_: Nothing) in
            let note = TidyShows(subscriptions: try CoreContext.current().store.loadFeedSubscriptions()).note
            return TidyNote(text: note.text, canCopy: note.canCopy)
        },
        "notes.ai.reply": method { (input: Paste) in
            switch ClipboardLinkOffer.readReply(input.text, surface: .yourAI) {
            case .list(let list):
                return Reply(
                    title: list.title, links: list.entries.map { Link(url: $0.url, title: $0.title, follow: $0.follow) },
                    skipped: list.skipped.count, message: nil)
            case .link(let url):
                return Reply(title: nil, links: [Link(url: url.absoluteString, title: nil, follow: false)], skipped: 0, message: nil)
            case .text:
                return Reply(title: nil, links: [], skipped: 0, message: YourAIWords.notAList)
            case .refused(let message):
                return Reply(title: nil, links: [], skipped: 0, message: message)
            }
        },
    ]
}
