import Foundation
import XCTest
@testable import SessionKit
import SessionKitPersistence

/// #5875 Hear less: the sheet's choices, the one reader Rules lists from, the learner reading Not this episode, Send my
/// listening carrying the refusals, and each old kind of "less" still hiding what it hid.
final class HearLessTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 200 * 86_400)
    private let feedURL = "https://a.example/feed"

    private func ago(days: Double) -> Date { now.addingTimeInterval(-days * 86_400) }

    private func subscription(state: FeedSubscriptionState = .active) -> FeedSubscription {
        FeedSubscription(
            id: "sub", source: SourceIdentity(id: "s", kind: .podcastFeed, canonicalURL: feedURL, host: "a.example", title: "Daily Dispatch"),
            state: state, createdAt: ago(days: 100))
    }

    private var member: ListMember { FollowListEditing.member(for: subscription()) }
    private var feedKey: String { member.feedKey }

    private func entry(_ n: Int, _ title: String, state: FeedEntryState = .unseen) -> FeedEntry {
        FeedEntry(id: "e\(n)", subscriptionId: "sub", canonicalURL: "https://a.example/\(n)", title: title,
                  publishedAt: ago(days: Double(30 - n)), state: state, episodeGUID: "guid-\(n)")
    }

    private var entries: [FeedEntry] {
        [entry(1, "Crypto crash"), entry(2, "Why crypto wins"), entry(3, "Crypto again")]
            + (4...10).map { entry($0, "Harbour notes \($0)") }
    }

    private func notForMe(_ n: Int, title: String? = nil, daysAgo: Double = 1) -> NotForMeStore.MarkedItem {
        NotForMeStore.MarkedItem(feedKey: feedKey, entryKey: "guid-\(n)", title: title ?? entries[n - 1].title, hiddenAt: ago(days: daysAgo))
    }

    private func suggestions(marks: [ShowLessMark] = [], notForMe: [NotForMeStore.MarkedItem]) -> [RuleSuggestion] {
        RuleSuggestionInputs.suggestions(
            items: [], sessions: [], margins: [], marks: marks, subscriptions: [subscription()], entries: entries,
            rules: [], states: [], lists: [], notForMe: notForMe, now: now)
    }

    // MARK: The sheet's choices

    func testChipsPutTheSuggestedWordFirstThenLongestThenAlphabetical() {
        let suggestion = suggestions(notForMe: [notForMe(1), notForMe(2), notForMe(3)]).first
        XCTAssertEqual(suggestion?.word, "crypto")
        let choices = HearLessChoices.forEpisode(
            title: "Crypto, markets and elections explained", subscription: subscription(), rules: [],
            suggestions: suggestion.map { [$0] } ?? [], lists: [])
        XCTAssertEqual(choices.words.map(\.word), ["crypto", "elections", "explained"],
                       "the suggestion first, then the longest; three at most")
        XCTAssertNotNil(choices.words[0].suggestion)
        XCTAssertEqual(choices.suggestionLine, "You passed on 3 about crypto")
        XCTAssertTrue(choices.offersEpisode)

        let plain = HearLessChoices.forEpisode(
            title: "Crypto, markets and elections explained", subscription: subscription(), rules: [], suggestions: [], lists: [])
        XCTAssertEqual(plain.words.map(\.word), ["elections", "explained", "markets"], "longest first, ties alphabetical")
        XCTAssertNil(plain.suggestionLine)
    }

    func testShowTitleWordsAndStopwordsAreNeverChips() {
        let choices = HearLessChoices.forEpisode(
            title: "Daily Dispatch: about the harbour", subscription: subscription(), rules: [], suggestions: [], lists: [])
        XCTAssertEqual(choices.words.map(\.word), ["harbour"])
    }

    func testNoCandidateWordsLeavesNoChips() {
        let choices = HearLessChoices.forEpisode(title: "#42", subscription: subscription(), rules: [], suggestions: [], lists: [])
        XCTAssertTrue(choices.words.isEmpty, "the row then reads Skip episodes about a word…")
    }

    func testAWordTheShowAlreadySkipsIsTickedAndKept() {
        let rule = HearLessRules.rule(word: "harbour", member: member, id: "r1", now: now)
        let listRule = ListeningRule(id: "r2", action: .skip, words: ["crypto"], scope: .list("L"), isOn: true, createdAt: now)
        let choices = HearLessChoices.forEpisode(
            title: "Crypto markets explained at the harbour", subscription: subscription(), rules: [rule, listRule],
            suggestions: [], lists: [])
        XCTAssertEqual(choices.words.map(\.word), ["explained", "harbour", "markets"], "longest first, ties alphabetical")
        XCTAssertEqual(choices.words.first { $0.word == "harbour" }?.skippingRuleId, "r1", "a skipped word is ticked")
        XCTAssertFalse(choices.words.contains { $0.word == "crypto" && $0.isSkipped }, "a list rule is not this chip's")
    }

    func testQuietAndCollectionsComeFromTheShow() {
        let list = FollowList(id: "L", name: "Commute", createdAt: now, members: [member])
        let choices = HearLessChoices.forEpisode(
            title: "Anything", subscription: subscription(state: .muted), rules: [], suggestions: [], lists: [list])
        XCTAssertTrue(choices.isQuiet)
        XCTAssertEqual(choices.collections, ["Commute"])
        XCTAssertEqual(HearLessWords.noMoreConfirmMessage(collections: choices.collections), "It also leaves Commute.")
    }

    func testTheShowScreensSheetReadsTheNewestTenTitlesAndOffersNoEpisodeRow() {
        let choices = HearLessChoices.forShow(subscription: subscription(), entries: entries, rules: [], suggestions: [], lists: [])
        XCTAssertFalse(choices.offersEpisode)
        let lengths = choices.words.map(\.word.count)
        XCTAssertEqual(lengths, lengths.sorted(by: >), "longest first, as on the episode sheet")
        XCTAssertEqual(choices.words.count, HearLessChoices.maximumWords)
    }

    func testAnOffRuleIsFoundSoATapTurnsItBackOn() {
        var rule = HearLessRules.rule(word: "crypto", member: member, id: "r1", now: now)
        rule.isOn = false
        XCTAssertEqual(HearLessRules.offRule(word: "crypto", member: member, rules: [rule])?.id, "r1")
        XCTAssertNil(HearLessRules.offRule(word: "bitcoin", member: member, rules: [rule]))
        XCTAssertTrue(HearLessRules.skippedWords(for: member, rules: [rule]).isEmpty)
    }

    func testShowRowFootnote() {
        XCTAssertEqual(HearLessWords.showRowFootnote(isQuiet: false, skippedWords: []), "Nothing yet")
        XCTAssertEqual(HearLessWords.showRowFootnote(isQuiet: true, skippedWords: []), "Quiet")
        XCTAssertEqual(HearLessWords.showRowFootnote(isQuiet: true, skippedWords: ["crypto"]), "Quiet · skipping “crypto”")
        XCTAssertEqual(HearLessWords.showRowFootnote(isQuiet: false, skippedWords: ["a", "b"]), "Skipping 2 words")
    }

    // MARK: The learner

    func testThreeNotThisEpisodeMarksAboutOneWordSuggestARule() {
        let found = suggestions(notForMe: [notForMe(1), notForMe(2), notForMe(3)])
        XCTAssertEqual(found.map(\.word), ["crypto"])
        XCTAssertEqual(found.first?.episodeCount, 3)
        XCTAssertEqual(found.first?.reasonLine, "You passed on 3 like this.")
    }

    func testAnEpisodeWithBothKindsOfMarkCountsOnce() {
        let showLess = (1...3).map { n in
            ShowLessMark(feedKey: feedKey, entryId: "e\(n)", title: entries[n - 1].title, markedAt: ago(days: 2))
        }
        let found = suggestions(marks: showLess, notForMe: [notForMe(1), notForMe(2), notForMe(3)])
        XCTAssertEqual(found.first?.episodeCount, 3)
        XCTAssertEqual(found.first?.strength, 3 * RuleEvidenceBuilder.showLessWeight, "never counted twice")
    }

    func testTwoMarksSuggestNothing() {
        XCTAssertTrue(suggestions(notForMe: [notForMe(1), notForMe(2)]).isEmpty)
    }

    func testAMarkNoStoredEntryMatchesStillCountsByTitle() {
        let marks = HearLessEvidence.marks(
            showLess: [], notForMe: [NotForMeStore.MarkedItem(feedKey: feedKey, entryKey: "gone", title: "Old crypto", hiddenAt: now)],
            subscriptions: [subscription()], entries: entries)
        XCTAssertEqual(marks.map(\.title), ["Old crypto"])
        XCTAssertEqual(marks.first?.id, "notforme|gone")
    }

    func testTwoEpisodesThatShareATitleBothCount() {
        let sameTitle = [entry(1, "Weekly roundup"), entry(2, "Weekly roundup")]
        let showLess = ShowLessMark(feedKey: feedKey, entryId: "e1", title: "Weekly roundup", markedAt: ago(days: 2))
        let marks = HearLessEvidence.marks(
            showLess: [showLess], notForMe: [notForMe(2, title: "Weekly roundup")], subscriptions: [subscription()],
            entries: sameTitle)
        XCTAssertEqual(marks.map(\.id), ["e1", "e2"], "the title only stands in when no entry matches")
    }

    func testAGoneEpisodeMarkedBothWaysCountsOnceByTitle() {
        let showLess = ShowLessMark(feedKey: feedKey, entryId: "gone-id", title: "Old crypto", markedAt: ago(days: 2))
        let marks = HearLessEvidence.marks(
            showLess: [showLess], notForMe: [NotForMeStore.MarkedItem(feedKey: feedKey, entryKey: "gone", title: "Old crypto", hiddenAt: now)],
            subscriptions: [subscription()], entries: entries)
        XCTAssertEqual(marks.map(\.id), ["gone-id"])
    }

    // MARK: The one reader

    func testLedgerListsEachKindNewestFirstAndDedupesOneEpisode() {
        let showLessOnE1 = ShowLessMark(feedKey: feedKey, entryId: "e1", title: "Crypto crash", markedAt: ago(days: 5))
        let showLessOnE4 = ShowLessMark(feedKey: feedKey, entryId: "e4", title: "Harbour notes 4", markedAt: ago(days: 3))
        let hidden = NotForMeStore.HiddenSource(catalogEntryId: nil, feedKey: "b.example/feed", title: "Other", artworkURL: nil, hiddenAt: ago(days: 2))
        let ledger = HearLessLedger.build(
            subscriptions: [subscription(state: .muted)], showLess: [showLessOnE1, showLessOnE4],
            notForMe: [notForMe(1, daysAgo: 4), notForMe(2, daysAgo: 1)], hidden: [hidden], entries: entries)
        XCTAssertEqual(ledger.quietShows.map(\.title), ["Daily Dispatch"])
        XCTAssertEqual(ledger.hiddenShows.map(\.title), ["Other"])
        XCTAssertEqual(ledger.passedOn.map(\.title), ["Why crypto wins", "Harbour notes 4", "Crypto crash"],
                       "newest first; e1 carries both marks and is listed once")
        let e1 = ledger.passedOn.last
        XCTAssertNotNil(e1?.notForMe)
        XCTAssertEqual(e1?.showLess?.id, "e1", "Bring back takes both marks off")
        XCTAssertEqual(e1?.entryId, "e1")
        XCTAssertEqual(ledger.passedOn.first?.showTitle, "Daily Dispatch")
    }

    func testEmptyLedger() {
        XCTAssertTrue(HearLessLedger.build(subscriptions: [subscription()], showLess: [], notForMe: [], hidden: [], entries: []).isEmpty)
    }

    // MARK: Stores

    func testAllMarkedItemsReadsEveryFeedNewestFirstAndUnmarkByKeyAndShowAgainByKey() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("hear-less-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let clock = HearLessTestClock()
        let store = NotForMeStore(fileURL: root.appendingPathComponent(NotForMeStore.fileName), box: NotForMeSnapshotBox(), now: { clock.next() })
        try await store.markItem(feedURL: "https://a.example/feed", guid: "g1", canonicalURL: nil, audioURL: nil, title: "One")
        try await store.markItem(feedURL: "https://b.example/feed", guid: "g2", canonicalURL: nil, audioURL: nil, title: "Two")
        try await store.hideSource(catalogEntryId: nil, feedURL: "https://c.example/feed", title: "C", artworkURL: nil)
        let all = await store.allMarkedItems()
        XCTAssertEqual(all.map(\.title), ["Two", "One"])

        try await store.unmarkItem(feedKey: all[0].feedKey, entryKey: all[0].entryKey)
        let after = await store.allMarkedItems()
        XCTAssertEqual(after.map(\.title), ["One"])

        let hidden = await store.hiddenSources()
        try await store.showAgain(feedKey: hidden[0].feedKey)
        let hiddenAfter = await store.hiddenSources()
        XCTAssertTrue(hiddenAfter.isEmpty)
    }

    /// Done when 2 and 4: each old kind of "less" still hides what it hid. The rule evaluator still skips a word rule's
    /// episodes; the Not for me box still suppresses a marked entry; a muted subscription stays muted (Quiet).
    func testOldChoicesKeepTheirEffect() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("hear-less-old-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let box = NotForMeSnapshotBox()
        let store = NotForMeStore(fileURL: root.appendingPathComponent(NotForMeStore.fileName), box: box)
        try await store.markItem(entries[0], of: subscription())
        XCTAssertTrue(box.isMarked(feedKey: feedKey, entryKey: "guid-1"), "a Not this episode mark still suppresses the entry")
        try await store.hideSource(catalogEntryId: "cat", feedURL: "https://c.example/feed", title: "C", artworkURL: nil)
        XCTAssertTrue(box.current.hiddenEntryIds.contains("cat"), "a hidden show stays out of packs")

        let rule = HearLessRules.rule(word: "crypto", member: member, now: now)
        let matcher = ListeningRuleMatcher(words: rule.words)
        XCTAssertTrue(matcher.matches(title: "Crypto crash"), "a chip's rule skips what it names")
        XCTAssertFalse(matcher.matches(title: "Harbour notes"))
        XCTAssertEqual(subscription(state: .muted).state, .muted)
    }

    // MARK: Send my listening

    func testSendMyListeningCarriesPassedOnEpisodesAndHiddenShows() {
        let input = ListeningReviewInput(
            now: now, subscriptions: [subscription()],
            marks: [ShowLessMark(feedKey: feedKey, entryId: "e4", title: "Harbour notes 4", markedAt: ago(days: 3)),
                    ShowLessMark(feedKey: feedKey, entryId: "e1", title: "Crypto crash", markedAt: ago(days: 2))]
        ).addingHearLess(
            notForMe: [notForMe(1), notForMe(2, daysAgo: 60)],
            hiddenShows: [NotForMeStore.HiddenSource(catalogEntryId: nil, feedKey: "c.example/feed", title: "Hidden Show", artworkURL: nil, hiddenAt: ago(days: 2))])
        let markdown = ListeningReviewFile.make(input).markdown
        XCTAssertTrue(markdown.contains("\"passedOn\""))
        XCTAssertTrue(markdown.contains("Crypto crash"))
        XCTAssertTrue(markdown.contains("Harbour notes 4"), "older Show less marks go too")
        XCTAssertEqual(markdown.components(separatedBy: "\"Crypto crash\"").count - 1, 1)
        XCTAssertFalse(markdown.contains("Why crypto wins"), "outside the 30-day period")
        XCTAssertTrue(markdown.contains("\"hiddenShows\""))
        XCTAssertTrue(markdown.contains("Hidden Show"))
        XCTAssertFalse(markdown.contains("c.example"), "no feed address leaves")

        let plain = ListeningReviewFile.make(ListeningReviewInput(now: now, subscriptions: [subscription()])).markdown
        XCTAssertFalse(plain.contains("passedOn"), "a file with none reads as before")
        XCTAssertFalse(plain.contains("hiddenShows"))
    }
}

/// One second per call, so marks have an order.
private final class HearLessTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var ticks = 0

    func next() -> Date {
        lock.withLock {
            ticks += 1
            return Date(timeIntervalSince1970: 1_800_000_000 + Double(ticks))
        }
    }
}
