import Foundation

/// What the review file is built from (#4050), read from the store by `ListeningReviewLoader`. Plain values, so the file
/// is host-tested without a store.
public struct ListeningReviewInput: Sendable {
    public var now: Date
    /// The Library's items, not deleted.
    public var items: [Item]
    public var sessions: [Session]
    /// The listener's own Margins, for the items in the period at least.
    public var margins: [Interjection]
    /// Friends' Margins per item id: counts only, never their words or names.
    public var friendMarginCounts: [String: Int]
    public var subscriptions: [FeedSubscription]
    public var lists: [FollowList]
    public var rules: [ListeningRule]
    public var marks: [ShowLessMark]
    /// Hear less (#5875): episodes passed on (Not for me marks) and hidden shows, from `NotForMeStore`.
    public var notForMe: [NotForMeStore.MarkedItem] = []
    public var hiddenShows: [NotForMeStore.HiddenSource] = []
    public var includeMarginWords: Bool
    /// What the file is sent for: Rules' review (30 days, rule-writing instructions) or a research brief (#5872: 180 days,
    /// instructions that say only "this is what I've heard"). One file, one door out, for every AI job.
    public var purpose: ListeningReviewFile.Purpose = .rules

    public init(
        now: Date = Date(), items: [Item] = [], sessions: [Session] = [], margins: [Interjection] = [],
        friendMarginCounts: [String: Int] = [:], subscriptions: [FeedSubscription] = [], lists: [FollowList] = [],
        rules: [ListeningRule] = [], marks: [ShowLessMark] = [], includeMarginWords: Bool = false,
        purpose: ListeningReviewFile.Purpose = .rules
    ) {
        self.purpose = purpose
        self.now = now
        self.items = items
        self.sessions = sessions
        self.margins = margins
        self.friendMarginCounts = friendMarginCounts
        self.subscriptions = subscriptions
        self.lists = lists
        self.rules = rules
        self.marks = marks
        self.includeMarginWords = includeMarginWords
    }

    /// The same input with Hear less's refusals added (#5875).
    public func addingHearLess(notForMe: [NotForMeStore.MarkedItem], hiddenShows: [NotForMeStore.HiddenSource]) -> Self {
        var copy = self
        copy.notForMe = notForMe
        copy.hiddenShows = hiddenShows
        return copy
    }
}

/// The numbers the Send my listening sheet draws (#4050), from the same build as the file, so the picture and the bytes
/// agree.
public struct ListeningReviewSummary: Equatable, Sendable {
    public struct Show: Equatable, Sendable {
        public var id: String
        public var title: String
        public var finished: Int
        public var total: Int
    }

    public var from: Date
    public var to: Date
    /// Items in the file.
    public var items: Int
    /// Items played in the period.
    public var played: Int
    /// Shows followed.
    public var shows: Int
    /// The listener's own Margins on the items in the file.
    public var margins: Int
    public var rules: Int
    /// Up to three shows with the most items in the period.
    public var topShows: [Show]
    /// The first words of the listener's three newest own Margins.
    public var newestMarginWords: [String]

    /// Nothing was played or added in the period: the Rules screen shows no Talk card.
    public var isEmpty: Bool { items == 0 }
}

/// The file the listener sends to their own AI (#4050): Markdown with the instructions an AI needs, then one fenced JSON
/// block of their own listening signals for the last 30 days (`spokenmargins.review` version 1). Never in it: friends'
/// Margin words or names, audio, private sharing notes, stars, feed addresses, live-session Margin words, diagnostics.
public enum ListeningReviewFile {
    public static let format = "spokenmargins.review"
    public static let version = 1
    public static let periodDays = 30

    /// What the file is for (#5872). The JSON is the same; the period and the instructions differ.
    public enum Purpose: String, Sendable, Equatable {
        /// Rules' "Send my listening" (#4050): 30 days, and the AI writes rules.
        case rules
        /// A Your AI brief (#5872): 180 days, and the AI uses it only to know what the listener has heard.
        case research

        public var periodDays: Int {
            switch self {
            case .rules: ListeningReviewFile.periodDays
            case .research: 180
            }
        }

        public var instructions: String {
            switch self {
            case .rules: ListeningReviewFile.instructions
            case .research: ListeningReviewFile.researchInstructions
            }
        }
    }
    public static let maxItems = 1_000
    public static let maxMarginCharacters = 500
    /// Started, not finished, and not played for this many days.
    public static let stoppedEarlyDays = 7

    public struct Built: Sendable {
        public var markdown: String
        public var fileName: String
        public var summary: ListeningReviewSummary
    }

    public static func make(_ input: ListeningReviewInput) -> Built {
        let to = input.now
        let from = input.now.addingTimeInterval(-Double(input.purpose.periodDays) * 86_400)
        let sessionsByItem = Dictionary(grouping: input.sessions, by: \.itemId)
        let marginsByItem = Dictionary(grouping: input.margins.filter(isOwnActiveMargin), by: \.itemId)
        let liveItems = Set(input.items.filter { $0.externalReference == "live-session" }.map(\.id))
        let showLessItems = Set(input.marks.compactMap(\.itemId))
        let followTitles = Dictionary(input.subscriptions.map { ($0.id, AIBriefLink.name(FollowingShowRows.displayTitle(of: $0))) }, uniquingKeysWith: { a, _ in a })

        var reviewItems: [(sort: Date, item: ReviewJSON.Item, followId: String?, finished: Bool, played: Bool)] = []
        var newestMargins: [Interjection] = []
        for item in input.items where item.deletedAt == nil {
            let sessions = sessionsByItem[item.id] ?? []
            let addedAt = ItemFinishedRule.addedAt(item)
            let lastPlayed = sessions.compactMap(\.updatedAt).max()
            let addedInPeriod = addedAt.map { $0 >= from } ?? false
            let playedInPeriod = lastPlayed.map { $0 >= from } ?? false
            guard addedInPeriod || playedInPeriod else { continue }
            let percent = sessions.map(\.completionPercent).max() ?? 0
            let finished = ItemFinishedRule.isFinished(item, sessions: sessions)
            // Marked complete with no listening is finished, not "never played".
            let neverPlayed = !finished && !sessions.contains { $0.completionPercent > 0 }
            let stoppedEarly = !neverPlayed && !finished
                && (lastPlayed.map { to.timeIntervalSince($0) > Double(stoppedEarlyDays) * 86_400 } ?? false)
            let follow = FollowedShowMatch.subscription(for: item, subscriptions: input.subscriptions)
            let own = (marginsByItem[item.id] ?? []).sorted { $0.createdAt > $1.createdAt }
            let isLive = liveItems.contains(item.id)
            newestMargins += own.filter { !isLive && !isLiveSessionMargin($0) }
            let reviewItem = ReviewJSON.Item(
                title: AIBriefLink.name(item.title),
                kind: kind(of: item),
                show: item.showTitle.map(AIBriefLink.name) ?? follow.flatMap { followTitles[$0.id] },
                follow: follow?.id,
                site: site(of: item),
                addedAt: addedAt.map(stamp),
                lastPlayedAt: lastPlayed.map(stamp),
                percentHeard: min(100, max(0, percent)),
                finished: finished,
                stoppedEarly: stoppedEarly,
                neverPlayed: neverPlayed,
                showLess: showLessItems.contains(item.id),
                margins: .init(
                    spoken: own.filter { $0.captureKind != .written && $0.audioPath != nil }.count,
                    written: own.filter { $0.captureKind == .written }.count,
                    fromFriends: input.friendMarginCounts[item.id] ?? 0),
                shared: own.filter { !($0.sharedAs ?? []).isEmpty }.count,
                myMargins: own.map { margin in
                    let words = input.includeMarginWords && !isLive && !isLiveSessionMargin(margin) ? marginWords(margin) : nil
                    return .init(
                        link: MarginDeepLink(sessionId: margin.sessionId, marginId: margin.id).url.absoluteString,
                        at: place(of: margin),
                        text: words.map { String($0.prefix(maxMarginCharacters)) })
                }
            )
            reviewItems.append((max(addedAt ?? .distantPast, lastPlayed ?? .distantPast), reviewItem, follow?.id, finished, playedInPeriod && !neverPlayed))
        }
        reviewItems.sort { $0.sort > $1.sort }
        let kept = Array(reviewItems.prefix(maxItems))

        let members = input.subscriptions.map { (subscription: $0, member: FollowListEditing.member(for: $0)) }
        let review = ReviewJSON(
            format: format, version: version, exportedAt: stamp(to),
            period: .init(from: stamp(from), to: stamp(to)),
            includesMarginWords: input.includeMarginWords,
            follows: members.map { pair in
                ReviewJSON.Follow(
                    id: pair.subscription.id, title: AIBriefLink.name(FollowingShowRows.displayTitle(of: pair.subscription)),
                    collections: input.lists.filter { $0.contains(feedKey: pair.member.feedKey, podcastGUID: pair.member.podcastGUID) }.map(\.name),
                    quiet: pair.subscription.state == .muted)
            },
            collections: input.lists.map { list in
                ReviewJSON.Collection(
                    name: list.name,
                    shows: members.filter { list.contains(feedKey: $0.member.feedKey, podcastGUID: $0.member.podcastGUID) }
                        .map { AIBriefLink.name(FollowingShowRows.displayTitle(of: $0.subscription)) })
            },
            rules: input.rules.map { rule($0, subscriptions: input.subscriptions, lists: input.lists) },
            items: kept.map(\.item),
            passedOn: passedOn(input, from: from),
            hiddenShows: input.hiddenShows.isEmpty ? nil : input.hiddenShows
                .sorted { $0.hiddenAt > $1.hiddenAt }
                .map { ReviewJSON.HiddenShow(title: AIBriefLink.name($0.title), hiddenAt: stamp($0.hiddenAt)) }
        )

        var byShow: [String: (finished: Int, total: Int)] = [:]
        for entry in kept { if let id = entry.followId { byShow[id, default: (0, 0)].total += 1; if entry.finished { byShow[id]!.finished += 1 } } }
        let topShows = byShow
            .sorted { $0.value.total != $1.value.total ? $0.value.total > $1.value.total : (followTitles[$0.key] ?? "") < (followTitles[$1.key] ?? "") }
            .prefix(3)
            .map { ListeningReviewSummary.Show(id: $0.key, title: followTitles[$0.key] ?? "", finished: $0.value.finished, total: $0.value.total) }
        let marginCount = kept.reduce(0) { $0 + $1.item.myMargins.count }
        let summary = ListeningReviewSummary(
            from: from, to: to, items: kept.count, played: kept.filter(\.played).count, shows: input.subscriptions.count,
            margins: marginCount, rules: input.rules.count, topShows: Array(topShows),
            newestMarginWords: newestMargins.sorted { $0.createdAt > $1.createdAt }.prefix(3).compactMap(marginWords))

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        let json = (try? encoder.encode(review)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        let markdown = """
        # My listening in Spoken Margins, \(day(from)) to \(day(to))

        In this file: \(summary.items) items, \(summary.shows) shows followed, \(marginCount) of my Margins, \(summary.rules) rules.

        ## For your AI

        \(input.purpose.instructions)

        ## My listening

        ```json
        \(json)
        ```

        """
        return Built(markdown: markdown, fileName: fileName(now: to), summary: summary)
    }

    /// `Spoken Margins listening 2026-12-03.md`.
    public static func fileName(now: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: now)
        return String(format: "Spoken Margins listening %04d-%02d-%02d.md", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// The items the file covers: added or played in the last 30 days. The loader reads Margins only for these.
    public static func itemIDsInPeriod(items: [Item], sessions: [Session], now: Date, purpose: Purpose = .rules) -> Set<String> {
        let from = now.addingTimeInterval(-Double(purpose.periodDays) * 86_400)
        let played = Set(sessions.filter { ($0.updatedAt ?? .distantPast) >= from }.map(\.itemId))
        return Set(items.filter { item in
            item.deletedAt == nil && (played.contains(item.id) || (ItemFinishedRule.addedAt(item).map { $0 >= from } ?? false))
        }.map(\.id))
    }

    // MARK: The instructions

    /// What the AI is told, inside the file (#4050 Design, "The file").
    public static let instructions = """
    This is a summary of my last 30 days in Spoken Margins, an app where I listen to podcasts, articles and PDFs and leave spoken or written notes called Margins. The line above says how many items the file holds; if you can see fewer, tell me first. If I ask about just this week, use only items from the last 7 days.

    1. Before suggesting anything, ask me two or three short questions: what I want more of, what I want less of, and whether my listening is working for me or against me. Wait for my answers.
    2. Point out patterns, such as shows I follow but rarely finish, topics I leave Margins on, and things I add and never play. Suggest a few of my Margins worth sending to a friend, and say why.
    3. When we agree, write the changes as text in your reply (not as a file), in one JSON code block in exactly this shape:

    ```json
    {"format": "spokenmargins.rules", "version": 1,
     "rules": [
      {"action": "skip", "words": ["crypto", "bitcoin*"], "show": "SHOW ID FROM THIS FILE", "why": "One short reason"},
      {"action": "more", "words": ["interview"], "collection": "ONE OF MY COLLECTION NAMES"},
      {"action": "skip", "words": ["election"]}
     ],
     "worthSending": [{"link": "A MARGIN'S LINK FROM THIS FILE", "why": "One short reason"}]}
    ```

    - "skip" sets aside episodes whose title or summary mentions any of the words; "more" marks them as picks. Give a "show" (its "id" here) or a "collection" (one of mine), or neither for every show.
    - Words match whole words; end one with * to match its start. Use words that appear in episode titles. No commas inside a word.
    - Don't repeat a rule I already have. Never write a rule that skips almost everything a show publishes; suggest I set that show to Quiet instead.
    - "worthSending" is optional, three at most.
    4. End by telling me: "Tap Copy on the block above, then Paste reply in Spoken Margins."
    """

    /// What the AI is told when the file comes with a Your AI brief (#5872): it is context, not a task. The brief beside it
    /// says what to make and in which format.
    public static let researchInstructions = """
    This is what I have heard in Spoken Margins over the last 6 months: an app where I listen to podcasts, articles and PDFs and leave spoken or written notes called Margins. It comes with a message from me that says what I want. The line above says how many items the file holds; if you can see fewer, tell me first.

    Use it only to know what I already know: what I finished, what I stopped early, and (when it is included) what my Margins say. When a passage you suggest explains something I have already heard, mark that stop "heard": true, as my message describes, so I can choose to skip it. Don't write rules from this file, and answer in the format my message asks for.
    """

    // MARK: Pieces

    static func isOwnActiveMargin(_ margin: Interjection) -> Bool {
        margin.status == "active" && margin.targetType == .item
    }

    /// A Margin made in a live session: its words never go in the file.
    static func isLiveSessionMargin(_ margin: Interjection) -> Bool {
        margin.sessionId.hasSuffix("-live-session") || margin.movedOrigin != nil
    }

    /// A Margin's own words: the written text, or the transcript.
    public static func marginWords(_ margin: Interjection) -> String? {
        for candidate in [margin.displayText, margin.cleanedTranscript, margin.transcript] {
            if let text = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty { return text }
        }
        return nil
    }

    /// "0:12:05" for a place in a recording, "40%" for one in text.
    public static func place(of margin: Interjection) -> String {
        // A Margin moved from a live session may have no real place.
        guard margin.hasPlace else { return "no place" }
        if let ms = margin.anchor.mediaTimeMs {
            let seconds = max(0, ms) / 1000
            return String(format: "%d:%02d:%02d", seconds / 3600, (seconds % 3600) / 60, seconds % 60)
        }
        return "\(min(100, max(0, margin.roughPercent)))%"
    }

    static func kind(of item: Item) -> String {
        switch LibraryRowWording.contentType(
            mediaType: item.mediaType, sourceReference: item.externalReference, sourceReferenceType: item.externalReferenceType
        ) {
        case .podcast: "episode"
        case .article: "article"
        case .pdf: "pdf"
        case .text: "note"
        default: "other"
        }
    }

    /// The host of a web source, never a feed's address.
    static func site(of item: Item) -> String? {
        guard let raw = item.sourceURL, let url = URL(string: raw), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", let host = url.host?.lowercased(), !host.isEmpty else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    static func rule(_ rule: ListeningRule, subscriptions: [FeedSubscription], lists: [FollowList]) -> ReviewJSON.Rule {
        var show: String?
        var collection: String?
        switch rule.scope {
        case .any: break
        case .show(let member):
            show = subscriptions.first {
                let candidate = FollowListEditing.member(for: $0)
                return member.matches(feedKey: candidate.feedKey, podcastGUID: candidate.podcastGUID)
            }?.id
        case .list(let id): collection = lists.first { $0.id == id }?.name
        }
        let origin: String
        switch rule.origin {
        case .listener: origin = "you"
        case .suggested: origin = "suggested"
        case .list: origin = "collection"
        case .ai: origin = "ai"
        }
        return .init(action: rule.action.rawValue, words: rule.words, show: show, collection: collection, on: rule.isOn, origin: origin)
    }

    static func stamp(_ date: Date) -> String { date.formatted(.iso8601) }

    static func day(_ date: Date) -> String { String(stamp(date).prefix(10)) }

    // MARK: The JSON

    struct ReviewJSON: Encodable {
        struct Period: Encodable { var from: String; var to: String }
        struct Follow: Encodable { var id: String; var title: String; var collections: [String]; var quiet: Bool }
        struct Collection: Encodable { var name: String; var shows: [String] }
        struct Rule: Encodable {
            var action: String
            var words: [String]
            var show: String?
            var collection: String?
            var on: Bool
            var origin: String
        }
        struct Margins: Encodable { var spoken: Int; var written: Int; var fromFriends: Int }
        struct MyMargin: Encodable { var link: String; var at: String; var text: String? }
        struct Item: Encodable {
            var title: String
            var kind: String
            var show: String?
            var follow: String?
            var site: String?
            var addedAt: String?
            var lastPlayedAt: String?
            var percentHeard: Int
            var finished: Bool
            var stoppedEarly: Bool
            var neverPlayed: Bool
            var showLess: Bool
            var margins: Margins
            var shared: Int
            var myMargins: [MyMargin]
        }

        var format: String
        var version: Int
        var exportedAt: String
        var period: Period
        var includesMarginWords: Bool
        var follows: [Follow]
        var collections: [Collection]
        var rules: [Rule]
        var items: [Item]
        /// Hear less (#5875): episodes of followed shows the listener passed on in the period, both kinds, per show. Left
        /// out when there are none, so a file with none reads as before.
        var passedOn: [PassedOn]?
        /// Shows the listener said No more to (Not for me hides). Left out when there are none.
        var hiddenShows: [HiddenShow]?

        struct PassedOn: Encodable { var show: String; var follow: String?; var episodes: [PassedOnEpisode] }
        struct PassedOnEpisode: Encodable { var title: String; var at: String }
        struct HiddenShow: Encodable { var title: String; var hiddenAt: String }
    }

    /// Passed-on episodes in the period, grouped by show (Not for me marks and Show less marks, one row per episode,
    /// through the same reader Rules lists them with). No feed address goes in: the show by title and follow id only.
    static func passedOn(_ input: ListeningReviewInput, from: Date) -> [ReviewJSON.PassedOn]? {
        let ledger = HearLessLedger.build(
            subscriptions: input.subscriptions, showLess: input.marks, notForMe: input.notForMe, hidden: [], entries: [])
        let inPeriod = ledger.passedOn.filter { $0.at >= from }
        guard !inPeriod.isEmpty else { return nil }
        var byShow: [String: (follow: String?, title: String, episodes: [ReviewJSON.PassedOnEpisode])] = [:]
        var order: [String] = []
        for row in inPeriod {
            let feedKey = row.notForMe?.feedKey ?? row.showLess?.feedKey ?? ""
            let follow = input.subscriptions.first { FollowListEditing.member(for: $0).feedKey == feedKey }
            if byShow[feedKey] == nil {
                order.append(feedKey)
                byShow[feedKey] = (follow?.id, row.showTitle.map(AIBriefLink.name) ?? "Unknown show", [])
            }
            byShow[feedKey]!.episodes.append(.init(title: AIBriefLink.name(row.title), at: stamp(row.at)))
        }
        return order.compactMap { key in byShow[key].map { ReviewJSON.PassedOn(show: AIBriefLink.name($0.title), follow: $0.follow, episodes: $0.episodes) } }
    }
}
