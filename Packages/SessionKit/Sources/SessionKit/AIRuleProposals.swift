import Foundation

/// One rule from the listener's AI waiting for **Turn on** or **No thanks** (#4050). Its id becomes the rule's id, so a
/// double tap on Turn on saves one rule.
public struct AIRuleProposal: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public var draft: AIRuleDraft

    public init(id: String = UUID().uuidString, draft: AIRuleDraft) {
        self.id = id
        self.draft = draft
    }
}

/// What the latest reply from the listener's AI left on the Rules screen (#4050): its rules still waiting for an
/// answer, and the Margins it thinks are worth sending. A new reply replaces the whole group.
public struct AIRuleProposalGroup: Codable, Equatable, Sendable {
    public var receivedAt: Date
    public var proposals: [AIRuleProposal]
    public var worthSending: [AIWorthSendingPick]

    public init(receivedAt: Date, proposals: [AIRuleProposal], worthSending: [AIWorthSendingPick]) {
        self.receivedAt = receivedAt
        self.proposals = proposals
        self.worthSending = worthSending
    }

    public init(reply: AIRulesReply.Content, receivedAt: Date) {
        self.init(receivedAt: receivedAt, proposals: reply.rules.map { AIRuleProposal(draft: $0) }, worthSending: reply.worthSending)
    }

    public var isEmpty: Bool { proposals.isEmpty && worthSending.isEmpty }

    /// Turn on or No thanks: the card leaves. When no usable card is left, the left-out rules go with it, since there is
    /// nothing more to answer.
    public mutating func answer(_ id: String, usableAfter: (AIRuleProposalGroup) -> Int) {
        proposals.removeAll { $0.id == id }
        if usableAfter(self) == 0 { proposals.removeAll() }
    }
}

/// The waiting group as a JSON file in Application Support (#4050). Not the SQLite store, so an older build never sees
/// it. Reads and writes are small and synchronous; call them off the main actor.
public struct AIRuleProposalsFile: Sendable {
    public static let fileName = "AIRuleProposals.json"
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    public init(directory: URL) {
        self.init(url: directory.appendingPathComponent(Self.fileName, isDirectory: false))
    }

    public func load() -> AIRuleProposalGroup? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(AIRuleProposalGroup.self, from: data)
    }

    /// An empty group removes the file.
    public func save(_ group: AIRuleProposalGroup?) throws {
        guard let group, !group.isEmpty else {
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            return
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(group).write(to: url, options: .atomic)
    }
}

/// Sorts the waiting rules into the cards that can be turned on and the ones left out, each with its reason (#4050).
/// Worked out when the Rules screen draws, against what the listener follows and keeps now. Pure.
public enum AIRuleProposalCheck {
    public struct Usable: Equatable, Identifiable, Sendable {
        public var proposal: AIRuleProposal
        /// The rule Turn on would save: the proposal's id, the AI origin, switched on.
        public var rule: ListeningRule
        public var sentence: String
        public var id: String { proposal.id }
    }

    public struct LeftOut: Equatable, Identifiable, Sendable {
        public var proposal: AIRuleProposal
        /// The rule's sentence, or the AI's own words when there is no sentence to make.
        public var text: String
        public var reason: AIRulesWords.LeftOutReason
        public var id: String { proposal.id }
    }

    public struct Result: Equatable, Sendable {
        public var usable: [Usable]
        public var leftOut: [LeftOut]
    }

    public static func check(
        _ group: AIRuleProposalGroup,
        subscriptions: [FeedSubscription],
        lists: [FollowList],
        rules: [ListeningRule],
        shows: [ListeningRuleShow]
    ) -> Result {
        var usable: [Usable] = []
        var leftOut: [LeftOut] = []
        var kept = rules.count
        var signatures = Set(rules.map(signature))
        for proposal in group.proposals {
            let draft = proposal.draft
            func leave(_ reason: AIRulesWords.LeftOutReason, sentence: String? = nil) {
                leftOut.append(LeftOut(proposal: proposal, text: sentence ?? aiText(draft), reason: reason))
            }
            guard let action = ListeningRuleAction(rawValue: draft.action.trimmingCharacters(in: .whitespaces).lowercased()) else {
                leave(.unknownAction); continue
            }
            let words: [String]
            switch ListeningRuleWords.validate(draft.words) {
            case .invalid(.noWords): leave(.noWords); continue
            case .invalid(let problem): leave(.badWords(problem)); continue
            case .valid(let valid): words = valid
            }
            let scope: ListeningRuleScope
            switch (draft.show, draft.collection) {
            case (.some, .some):
                leave(.bothShowAndCollection); continue
            case (.some(let showID), nil):
                guard let subscription = subscriptions.first(where: { $0.id == showID }) else { leave(.showNotFollowed); continue }
                scope = .show(FollowListEditing.member(for: subscription))
            case (nil, .some(let name)):
                guard let list = list(named: name, in: lists) else { leave(.noSuchCollection(name)); continue }
                scope = .list(list.id)
            case (nil, nil):
                scope = .any
            }
            let rule = ListeningRule(
                id: proposal.id, action: action, words: words, scope: scope, origin: .ai(group.receivedAt), isOn: true,
                createdAt: group.receivedAt)
            let sentence = ListeningRuleScreens.sentence(for: rule, subscriptions: subscriptions, lists: lists)
            guard !signatures.contains(signature(rule)) else { leave(.alreadyHave, sentence: sentence); continue }
            if action == .skip, !ListeningRuleEvaluator.tooBroadShows(for: rule, shows: shows, lists: lists).isEmpty {
                leave(.tooBroad, sentence: sentence); continue
            }
            guard ListeningRuleWords.hasRoom(forRulesAlreadyKept: kept) else { leave(.full, sentence: sentence); continue }
            kept += 1
            signatures.insert(signature(rule))
            usable.append(Usable(proposal: proposal, rule: rule, sentence: sentence))
        }
        return Result(usable: usable, leftOut: leftOut)
    }

    /// The same action, the same scope and the same folded words in any order.
    static func signature(_ rule: ListeningRule) -> String {
        let words = rule.words.compactMap { ListeningRuleMatcher.Pattern(word: $0)?.signature }.sorted()
        let scope: String
        switch rule.scope {
        case .any: scope = "any"
        case .list(let id): scope = "list:\(id)"
        case .show(let member): scope = "show:\(member.feedKey)"
        }
        return "\(rule.action.rawValue)|\(scope)|\(words.joined(separator: "\u{1}"))"
    }

    /// A collection by name: trimmed, ignoring case and diacritics.
    static func list(named name: String, in lists: [FollowList]) -> FollowList? {
        let key = fold(name)
        return lists.first { fold($0.name) == key }
    }

    private static func fold(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    /// The AI's rule in its own words, for one that can't be made a sentence: "crypto: “a” or “b”", or its `why`.
    static func aiText(_ draft: AIRuleDraft) -> String {
        let words = draft.words.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let action = draft.action.trimmingCharacters(in: .whitespaces)
        if words.isEmpty { return draft.why ?? (action.isEmpty ? "A rule with no words" : action) }
        let list = ListeningRuleScreens.wordList(words)
        return action.isEmpty ? list : "\(action): \(list)"
    }
}

/// What a waiting rule would really change (#4050): the episodes it would skip or mark among the last 30 in its scope.
/// Episodes in the Library are never set aside, so a skip rule's count leaves them out and the card never names an
/// episode the rule won't skip.
public struct AIRulePreview: Equatable, Sendable {
    public var action: ListeningRuleAction
    public var titles: [String]
    public var matched: Int
    public var window: Int

    public static func make(
        for rule: ListeningRule, shows: [ListeningRuleShow], lists: [FollowList], protected: Set<String>
    ) -> AIRulePreview {
        let matches = ListeningRuleScreens.matches(for: rule, shows: shows, lists: lists)
        let changed = matches.matched.filter { !protected.contains($0.id) }
        return AIRulePreview(action: rule.action, titles: changed.map(\.title), matched: changed.count, window: matches.window)
    }

    /// "Would skip 2 of the last 30", "Matches nothing in the last 30 yet" or "No episodes to check yet".
    public var headline: String {
        if window == 0 { return AIRulesWords.noEpisodesYet }
        if matched == 0 { return AIRulesWords.matchesNothing(window: window) }
        return AIRulesWords.previewLine(action: action, matched: matched, window: window)
    }

    /// Up to two titles; the last ends "· +<k> more" when there are more.
    public var titleLines: [String] {
        guard matched > 0 else { return [] }
        var lines = Array(titles.prefix(2))
        let rest = titles.count - lines.count
        if rest > 0, let last = lines.indices.last { lines[last] += " \(AIRulesWords.more(rest))" }
        return lines
    }
}
