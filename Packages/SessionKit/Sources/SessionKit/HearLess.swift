import Foundation

// Hear less (#5875): one control instead of Show less, Not for me, Mute and the rule card. Nothing new is stored: the
// sheet's choices write the stores that already exist (Not for me marks and hides, the subscription's muted state, skip
// rules), and one reader lists what they hold for Rules' Hear less group. Pure; the clock is an input.

/// The words of Hear less (#5875 Design, "Screens").
public enum HearLessWords {
    public static let menuTitle = "Hear less…"
    public static let menuSymbol = "arrow.down.circle"
    public static let menuHint = "Choose to skip this episode, a topic, or the show."
    public static let sheetTitle = "Hear less"
    public static let close = "Close"

    public static let notThisEpisode = "Not this episode"
    public static let notThisEpisodeSymbol = "minus"
    public static let swipeSymbol = "xmark"
    public static let skipAbout = "Skip episodes about"
    public static let skipAboutWord = "Skip episodes about a word…"
    public static let skipAboutSymbol = "number"
    public static let quietSymbol = "moon"
    public static let noMoreSymbol = "nosign"
    public static let quietLine = "Sinks to the bottom, still followed."
    public static let quietOnLine = "Tap to hear it as usual."
    public static let noMoreLine = "Unfollows and hides it."
    public static let noMoreConfirm = "No more"
    public static let cancel = "Cancel"
    public static let seeAllInRules = "See all in Rules"
    public static let undo = "Undo"
    public static let failed = "Couldn't save that. Nothing changed."
    public static let on = "On"

    public static func quiet(_ show: String) -> String { "Quiet \(show)" }
    public static func noMore(_ show: String) -> String { "No more \(show)" }

    /// A chip's VoiceOver label.
    public static func chipLabel(word: String, isSkipped: Bool) -> String {
        isSkipped ? "Stop skipping episodes about \(word)" : "Skip episodes about \(word)"
    }

    /// The ochre line under the chips: "You passed on 3 about crypto".
    public static func passedOnLine(count: Int, word: String) -> String { "You passed on \(count) about \(word)" }

    // Banners: each names what the tap did, with Undo.
    public static func notThisEpisodeBanner(title: String) -> String { "Not this episode: \(title)." }
    public static func skippingBanner(show: String, word: String) -> String { "Skipping \(show) episodes about “\(word)”." }
    public static func stoppedSkippingBanner(word: String) -> String { "Stopped skipping “\(word)”." }
    public static func quietBanner(show: String) -> String { "\(show) is Quiet." }
    public static func unquietBanner(show: String) -> String { "\(show) plays as usual." }
    public static func noMoreBanner(show: String) -> String { "No more \(show)." }
    public static func undoLabel(_ banner: String) -> String { "Undo: \(banner)" }

    /// The confirm before No more on a show in a collection, today's Unfollow message.
    public static func noMoreConfirmMessage(collections: [String]) -> String {
        switch collections.count {
        case 0: return ""
        case 1: return "It also leaves \(collections[0])."
        default: return "It also leaves \(collections.dropLast().joined(separator: ", ")) and \(collections.last!)."
        }
    }

    // The show screen's Hear less row.
    public static let showRowTitle = "Hear less"
    public static let showRowNothing = "Nothing yet"

    /// "Nothing yet", "Quiet", "Quiet · skipping “crypto”", "Skipping 2 words".
    public static func showRowFootnote(isQuiet: Bool, skippedWords: [String]) -> String {
        var parts: [String] = []
        if isQuiet { parts.append("Quiet") }
        switch skippedWords.count {
        case 0: break
        case 1: parts.append(isQuiet ? "skipping “\(skippedWords[0])”" : "Skipping “\(skippedWords[0])”")
        default: parts.append(isQuiet ? "skipping \(skippedWords.count) words" : "Skipping \(skippedWords.count) words")
        }
        return parts.isEmpty ? showRowNothing : parts.joined(separator: " · ")
    }

    // Rules' Hear less group.
    public static let group = "Hear less"
    public static let quietShows = "Quiet shows"
    public static let hiddenShows = "Hidden shows"
    public static let hiddenShowsLine = "Not followed, not suggested"
    public static let passedOn = "Episodes passed on"
    public static let hearAsUsual = "Hear as usual"
    public static let showAgain = "Show again"
    public static let bringBack = "Bring back"
    /// The episode tag an older Show less mark wears.
    public static let passedOnTag = "Passed on"

    public static func quietShowsLine(_ names: [String]) -> String {
        names.prefix(2).joined(separator: ", ") + (names.count > 2 ? "…" : "")
    }

    public static func newestLine(_ title: String) -> String { "Newest: \(title)" }

    public static func hiddenOn(_ date: Date) -> String { CatalogPackWords.hiddenOn(date) }
}

/// One word the sheet offers as a chip.
public struct HearLessWord: Equatable, Sendable, Identifiable {
    /// Folded: lowercase, without diacritics, as the learner and a skip rule read it.
    public let word: String
    /// An on skip rule scoped to this show already holds exactly this word: the chip shows ✓ and turns it off.
    public let skippingRuleId: String?
    /// The learner's live suggestion for this show and word, when there is one: the chip wears the ochre dot.
    public let suggestion: RuleSuggestion?

    public var id: String { word }
    public var isSkipped: Bool { skippingRuleId != nil }
}

/// What the Hear less sheet offers for one episode, or for a show (#5875 Design, "The Hear less sheet").
public struct HearLessChoices: Equatable, Sendable {
    public static let maximumWords = 3
    /// The show screen's sheet takes its words from this many newest episodes.
    public static let showTitlesConsidered = 10

    /// Row 1 (Not this episode) is offered only for an episode.
    public let offersEpisode: Bool
    public let showTitle: String
    public let member: ListMember
    /// Up to three chips. Empty: row 2 reads "Skip episodes about a word…" and opens the rule form.
    public let words: [HearLessWord]
    public let isQuiet: Bool
    /// The collections that hold the show, by name: No more asks first when there are any.
    public let collections: [String]

    /// "You passed on N about <word>", from the suggestion a chip carries.
    public var suggestionLine: String? {
        guard let suggestion = words.lazy.compactMap(\.suggestion).first else { return nil }
        return HearLessWords.passedOnLine(count: suggestion.episodeCount, word: suggestion.word)
    }

    /// For an episode of a followed show.
    public static func forEpisode(
        title: String, subscription: FeedSubscription, rules: [ListeningRule], suggestions: [RuleSuggestion],
        lists: [FollowList]
    ) -> HearLessChoices {
        make(titles: [title], offersEpisode: true, subscription: subscription, rules: rules, suggestions: suggestions, lists: lists)
    }

    /// For the show screen's Hear less row: words from the show's newest ten episode titles, no Not this episode.
    public static func forShow(
        subscription: FeedSubscription, entries: [FeedEntry], rules: [ListeningRule], suggestions: [RuleSuggestion],
        lists: [FollowList]
    ) -> HearLessChoices {
        let titles = entries
            .filter { $0.subscriptionId == subscription.id }
            .sorted { ($0.publishedAt ?? .distantPast) > ($1.publishedAt ?? .distantPast) }
            .prefix(showTitlesConsidered)
            .map(\.title)
        return make(titles: Array(titles), offersEpisode: false, subscription: subscription, rules: rules, suggestions: suggestions, lists: lists)
    }

    /// The chip order, as the Design sets it: a word with a live suggestion for this show first, then the longest, ties
    /// alphabetical. A skipped word that falls past three is still listed, and turned off, in Rules.
    static func make(
        titles: [String], offersEpisode: Bool, subscription: FeedSubscription, rules: [ListeningRule],
        suggestions: [RuleSuggestion], lists: [FollowList]
    ) -> HearLessChoices {
        let member = FollowListEditing.member(for: subscription)
        let showTitle = FollowingShowRows.displayTitle(of: subscription)
        let showWords = Set(ListeningRuleMatcher.Pattern.tokens(of: showTitle))
        var found = Set<String>()
        for title in titles {
            for word in RuleSuggester.candidateWords(in: title) where !showWords.contains(word) { found.insert(word) }
        }
        let ofShow = suggestions.filter { $0.member.matches(feedKey: member.feedKey, podcastGUID: member.podcastGUID) }
        let skipping = HearLessRules.skippedWords(for: member, rules: rules)
        func rank(_ word: String) -> (Int, Int) {
            (ofShow.contains { $0.word == word } ? 0 : 1, -word.count)
        }
        let ordered = found.sorted { lhs, rhs in
            let l = rank(lhs), r = rank(rhs)
            return l == r ? lhs < rhs : l < r
        }
        let words = ordered.prefix(maximumWords).map { word in
            HearLessWord(word: word, skippingRuleId: skipping[word], suggestion: ofShow.first { $0.word == word })
        }
        return HearLessChoices(
            offersEpisode: offersEpisode, showTitle: showTitle, member: member, words: Array(words),
            isQuiet: subscription.state == .muted,
            collections: lists.filter { $0.contains(feedKey: member.feedKey, podcastGUID: member.podcastGUID) }.map(\.name))
    }
}

/// The skip rules a chip writes and reads (#5875).
public enum HearLessRules {
    /// The on skip rules of exactly one word scoped to this show, by word → rule id. A rule on a list, on every show or on
    /// several words is not this chip's to turn off.
    public static func skippedWords(for member: ListMember, rules: [ListeningRule]) -> [String: String] {
        var result: [String: String] = [:]
        for rule in rules where rule.action == .skip && rule.isOn && rule.words.count == 1 {
            guard case .show(let scoped) = rule.scope, scoped.matches(feedKey: member.feedKey, podcastGUID: member.podcastGUID)
            else { continue }
            let word = ListeningRuleMatcher.Pattern.tokens(of: rule.words[0]).joined(separator: " ")
            if !word.isEmpty, result[word] == nil { result[word] = rule.id }
        }
        return result
    }

    /// A rule that once held this word for this show and was turned off: a tap turns it back on instead of adding a twin.
    public static func offRule(word: String, member: ListMember, rules: [ListeningRule]) -> ListeningRule? {
        rules.first { rule in
            guard rule.action == .skip, !rule.isOn, rule.words.count == 1, case .show(let scoped) = rule.scope,
                  scoped.matches(feedKey: member.feedKey, podcastGUID: member.podcastGUID) else { return false }
            return ListeningRuleMatcher.Pattern.tokens(of: rule.words[0]).joined(separator: " ") == word
        }
    }

    /// The rule a word chip saves when no suggestion is behind it: skip this show's episodes about the word, the listener's own.
    public static func rule(word: String, member: ListMember, id: String = UUID().uuidString, now: Date = Date()) -> ListeningRule {
        ListeningRule(id: id, action: .skip, words: [word], scope: .show(member), origin: .listener, isOn: true, createdAt: now)
    }
}

/// Not for me episode marks as learner evidence (#5875): a *Not this episode* counts as a Show less mark did, matched to
/// the stored feed entry by entry key, and never twice for an episode that also carries a Show less mark.
public enum HearLessEvidence {
    public static func marks(
        showLess: [ShowLessMark], notForMe: [NotForMeStore.MarkedItem], subscriptions: [FeedSubscription], entries: [FeedEntry]
    ) -> [ShowLessMark] {
        guard !notForMe.isEmpty else { return showLess }
        let subscriptionByKey = Dictionary(
            subscriptions.compactMap { subscription in NotForMeStore.feedKey(for: subscription.source.canonicalURL).map { ($0, subscription) } },
            uniquingKeysWith: { first, _ in first })
        let entriesBySubscription = Dictionary(grouping: entries, by: \.subscriptionId)
        var ids = Set(showLess.map(\.id))
        // Titles only stand in for an episode the feed no longer lists (no entry to match by id), and only against
        // Show less marks: two different episodes that share a title, both still in the feed, both count.
        let showLessTitles = Set(showLess.map { titleKey(feedKey: $0.feedKey, title: $0.title) })
        var result = showLess
        for item in notForMe {
            let entry = subscriptionByKey[item.feedKey].flatMap { subscription in
                entriesBySubscription[subscription.id]?.first { entry in
                    NotForMeStore.entryKeys(guid: entry.episodeGUID, canonicalURL: entry.canonicalURL, audioURL: entry.audioURL)
                        .contains(item.entryKey)
                }
            }
            let mark = ShowLessMark(
                feedKey: item.feedKey, entryId: entry?.id ?? "\(notForMePrefix)\(item.entryKey)", itemId: nil,
                title: entry?.title ?? item.title, markedAt: item.hiddenAt)
            guard !ids.contains(mark.id) else { continue }
            if entry == nil, showLessTitles.contains(titleKey(feedKey: item.feedKey, title: mark.title)) { continue }
            ids.insert(mark.id)
            result.append(mark)
        }
        return result
    }

    static let notForMePrefix = "notforme|"

    static func titleKey(feedKey: String, title: String) -> String {
        feedKey + "\u{1F}" + ListeningRuleMatcher.Pattern.tokens(of: title).joined(separator: " ")
    }
}

/// What Rules' Hear less group lists (#5875): Quiet shows, Hidden shows and Episodes passed on, read once from the stores
/// that hold them. Newest first, every entry kept.
public struct HearLessLedger: Equatable, Sendable {
    public struct QuietShow: Equatable, Sendable, Identifiable {
        public let subscriptionId: String
        public let title: String
        public var id: String { subscriptionId }
    }

    public struct HiddenShow: Equatable, Sendable, Identifiable {
        public let feedKey: String
        public let title: String
        public let artworkURL: String?
        public let hiddenAt: Date
        public var id: String { feedKey }
    }

    /// One passed-on episode: a Not for me mark, an older Show less mark, or both on the same episode (listed once).
    public struct PassedOn: Equatable, Sendable, Identifiable {
        public let id: String
        public let title: String
        public let showTitle: String?
        public let at: Date
        public let notForMe: NotForMeStore.MarkedItem?
        public let showLess: ShowLessMark?
        /// The stored feed entry, when one matched: Bring back puts it in New again.
        public let entryId: String?
    }

    public var quietShows: [QuietShow]
    public var hiddenShows: [HiddenShow]
    public var passedOn: [PassedOn]

    public var isEmpty: Bool { quietShows.isEmpty && hiddenShows.isEmpty && passedOn.isEmpty }

    public static let empty = HearLessLedger(quietShows: [], hiddenShows: [], passedOn: [])

    public static func build(
        subscriptions: [FeedSubscription], showLess: [ShowLessMark], notForMe: [NotForMeStore.MarkedItem],
        hidden: [NotForMeStore.HiddenSource], entries: [FeedEntry]
    ) -> HearLessLedger {
        let quiet = subscriptions
            .filter { $0.state == .muted }
            .map { QuietShow(subscriptionId: $0.id, title: FollowingShowRows.displayTitle(of: $0)) }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        let hiddenShows = hidden
            .map { HiddenShow(feedKey: $0.feedKey, title: $0.title, artworkURL: $0.artworkURL, hiddenAt: $0.hiddenAt) }
            .sorted { ($0.hiddenAt, $1.feedKey) > ($1.hiddenAt, $0.feedKey) }

        var subscriptionByFeedKey: [String: FeedSubscription] = [:]
        for subscription in subscriptions {
            let key = FollowListEditing.member(for: subscription).feedKey
            if subscriptionByFeedKey[key] == nil { subscriptionByFeedKey[key] = subscription }
        }
        let entryById = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let entriesBySubscription = Dictionary(grouping: entries, by: \.subscriptionId)
        func showTitle(_ feedKey: String) -> String? { subscriptionByFeedKey[feedKey].map(FollowingShowRows.displayTitle(of:)) }

        var rows: [PassedOn] = []
        var claimedShowLess = Set<String>()
        for item in notForMe {
            let entry = subscriptionByFeedKey[item.feedKey].flatMap { subscription in
                entriesBySubscription[subscription.id]?.first { entry in
                    NotForMeStore.entryKeys(guid: entry.episodeGUID, canonicalURL: entry.canonicalURL, audioURL: entry.audioURL)
                        .contains(item.entryKey)
                }
            }
            let twin = showLess.first { mark in
                guard !claimedShowLess.contains(mark.id), mark.feedKey == item.feedKey else { return false }
                if let entry, mark.entryId == entry.id { return true }
                if let stored = mark.entryId.flatMap({ entryById[$0] }) {
                    return NotForMeStore.entryKeys(guid: stored.episodeGUID, canonicalURL: stored.canonicalURL, audioURL: stored.audioURL)
                        .contains(item.entryKey)
                }
                // No stored entry to compare keys with (Send my listening reads none): the same title in the same feed.
                return HearLessEvidence.titleKey(feedKey: mark.feedKey, title: mark.title)
                    == HearLessEvidence.titleKey(feedKey: item.feedKey, title: item.title)
            }
            if let twin { claimedShowLess.insert(twin.id) }
            rows.append(PassedOn(
                id: "notforme|\(item.feedKey)|\(item.entryKey)", title: item.title, showTitle: showTitle(item.feedKey),
                at: max(item.hiddenAt, twin?.markedAt ?? .distantPast), notForMe: item, showLess: twin, entryId: entry?.id))
        }
        for mark in showLess where !claimedShowLess.contains(mark.id) {
            rows.append(PassedOn(
                id: "showless|\(mark.id)", title: mark.title, showTitle: showTitle(mark.feedKey), at: mark.markedAt,
                notForMe: nil, showLess: mark, entryId: mark.entryId.flatMap { entryById[$0]?.id }))
        }
        rows.sort { $0.at == $1.at ? $0.id < $1.id : $0.at > $1.at }
        return HearLessLedger(quietShows: quiet, hiddenShows: hiddenShows, passedOn: rows)
    }
}
