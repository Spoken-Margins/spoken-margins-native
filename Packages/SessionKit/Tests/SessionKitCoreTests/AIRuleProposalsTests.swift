import Foundation
import XCTest
import SessionKit
import SessionKitPersistence

/// #4050: the rules from the listener's AI waiting on the Rules screen. Which can be turned on and why the rest are left
/// out, what each would really change, the waiting file across a relaunch, and Turn on saving through the guard.
final class AIRuleProposalsTests: XCTestCase {
    private var directory: URL!
    private let received = Date(timeIntervalSince1970: 1_796_300_000)

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("ai-rules-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private let subscription = FeedSubscription(
        id: "a", source: SourceIdentity(id: "s", kind: .podcastFeed, canonicalURL: "https://example.com/a.xml", host: "example.com", title: "Alpha"))

    private func entry(_ id: String, _ title: String, day: Int = 0, state: FeedEntryState = .unseen) -> FeedEntry {
        FeedEntry(id: id, subscriptionId: "a", canonicalURL: "https://example.com/\(id)", title: title,
                  publishedAt: Date(timeIntervalSince1970: 1_700_000_000 + Double(day) * 86_400), state: state)
    }

    /// Five crypto episodes and one about gardens.
    private var entries: [FeedEntry] { (0..<5).map { entry("c\($0)", "Crypto \($0)", day: $0) } + [entry("g", "Gardens", day: 9)] }
    private var shows: [ListeningRuleShow] { ListeningRuleScreens.shows(subscriptions: [subscription], entries: entries) }
    private var member: ListMember { FollowListEditing.member(for: subscription) }
    private var commute: FollowList { FollowList(id: "L", name: "Commute", members: [member]) }

    private func group(_ drafts: [AIRuleDraft]) -> AIRuleProposalGroup {
        AIRuleProposalGroup(receivedAt: received, proposals: drafts.enumerated().map { AIRuleProposal(id: "p\($0.offset)", draft: $0.element) }, worthSending: [])
    }

    /// The audit on 661554f: a group pasted from another route after a relaunch, then answered, left the top of Rules blank,
    /// because the summary was only built when Rules opened with no group. Every empty group must land on a section.
    func testTheTopOfRulesNeverGoesBlankWhileTheSummaryIsUnknown() {
        func top(group: Bool = false, draws: Bool? = nil, waiting: Bool = false, summaryEmpty: Bool?, read: Bool = true) -> AIRulesTopSection {
            AIRulesTopSection.choose(hasGroup: group, groupDrawsSomething: draws, isWaiting: waiting, summaryIsEmpty: summaryEmpty, hasReadReply: read)
        }
        // Everything answered, dismissed or done after a relaunch: no summary yet, so it is built, then Talk it over again.
        XCTAssertEqual(top(summaryEmpty: nil), .summaryNeeded)
        XCTAssertEqual(top(summaryEmpty: false), .again)
        // A group whose only picks no longer resolve draws nothing: the same.
        XCTAssertEqual(top(group: true, draws: false, summaryEmpty: nil), .summaryNeeded)
        XCTAssertEqual(top(group: true, draws: false, summaryEmpty: false), .again)
        // The rest of the table.
        XCTAssertEqual(top(group: true, draws: nil, summaryEmpty: nil), .group)
        XCTAssertEqual(top(group: true, draws: true, summaryEmpty: false), .group)
        XCTAssertEqual(top(waiting: true, summaryEmpty: nil), .waiting)
        XCTAssertEqual(top(summaryEmpty: false, read: false), .talk)
        XCTAssertEqual(top(summaryEmpty: true), .none)
    }

    private func check(_ drafts: [AIRuleDraft], rules: [ListeningRule] = []) -> AIRuleProposalCheck.Result {
        AIRuleProposalCheck.check(group(drafts), subscriptions: [subscription], lists: [commute], rules: rules, shows: shows)
    }

    func testUsableRulesAndEveryLeftOutReason() {
        let existing = ListeningRule(id: "old", action: .skip, words: ["Gardens", "golf"], scope: .any)
        let result = check([
            AIRuleDraft(action: "skip", words: ["gardens"], show: "a", why: "Never finished"),
            AIRuleDraft(action: "more", words: ["interview"], collection: " commüte "),
            AIRuleDraft(action: "louder", words: ["x"]),
            AIRuleDraft(action: "skip", words: ["  ", "*"]),
            AIRuleDraft(action: "skip", words: ["x"], show: "gone"),
            AIRuleDraft(action: "skip", words: ["x"], collection: "Gym"),
            AIRuleDraft(action: "skip", words: ["golf", "gardens"]),
            AIRuleDraft(action: "skip", words: ["crypto", "gardens"], show: "a"),
            AIRuleDraft(action: "skip", words: ["x"], show: "a", collection: "Commute"),
            AIRuleDraft(action: "skip", words: ["a,b"]),
            AIRuleDraft(action: "skip", words: ["gardens"], show: "a"),
        ], rules: [existing])
        XCTAssertEqual(result.usable.map(\.sentence), [
            "Skip Alpha episodes about “gardens”",
            "Mark episodes about “interview” in Commute as picks",
        ])
        XCTAssertEqual(result.usable.first?.rule.origin, .ai(received))
        XCTAssertEqual(result.usable.first?.rule.id, "p0")
        XCTAssertEqual(result.leftOut.map(\.reason), [
            .unknownAction, .noWords, .showNotFollowed, .noSuchCollection("Gym"), .alreadyHave, .tooBroad,
            .bothShowAndCollection, .badWords(.wordHasComma("a,b")), .alreadyHave,
        ])
        XCTAssertEqual(result.leftOut[0].text, "louder: “x”")
        XCTAssertEqual(result.leftOut[3].reason.message, "There’s no collection called “Gym”.")
        XCTAssertEqual(result.leftOut[5].reason.message, "It would skip almost every episode. Set the show to Quiet instead.")
    }

    func testTheCapLeavesOutRulesPastTwoHundred() {
        let kept = (0..<199).map { ListeningRule(id: "r\($0)", action: .more, words: ["w\($0)"]) }
        let result = check([
            AIRuleDraft(action: "more", words: ["one"]), AIRuleDraft(action: "more", words: ["two"]), AIRuleDraft(action: "more", words: ["three"]),
        ], rules: kept)
        XCTAssertEqual(result.usable.count, 1)
        XCTAssertEqual(result.leftOut.map(\.reason), [.full, .full])
        XCTAssertEqual(AIRulesWords.LeftOutReason.full.message, "You can keep at most 200 rules.")
    }

    func testThePreviewLeavesOutLibraryEpisodes() {
        let rule = ListeningRule(action: .skip, words: ["crypto"], scope: .show(member))
        let preview = AIRulePreview.make(for: rule, shows: shows, lists: [], protected: ["c4"])
        XCTAssertEqual(preview.matched, 4)
        XCTAssertEqual(preview.window, 6)
        XCTAssertEqual(preview.headline, "Would skip 4 of the last 6")
        XCTAssertEqual(preview.titleLines, ["Crypto 3", "Crypto 2 · +2 more"])
        let pick = AIRulePreview.make(for: ListeningRule(action: .more, words: ["zebra"]), shows: shows, lists: [], protected: [])
        XCTAssertEqual(pick.headline, "Matches nothing in the last 6 yet")
        XCTAssertEqual(pick.titleLines, [])
        XCTAssertEqual(AIRulePreview.make(for: rule, shows: [], lists: [], protected: []).headline, "No episodes to check yet")
        let mark = AIRulePreview.make(for: ListeningRule(action: .more, words: ["gardens"]), shows: shows, lists: [], protected: [])
        XCTAssertEqual(mark.headline, "Would mark 1 of the last 6")
    }

    func testTheWaitingFileSurvivesARelaunchAndAnswersStick() throws {
        let file = AIRuleProposalsFile(directory: directory)
        XCTAssertNil(file.load())
        var waiting = group([AIRuleDraft(action: "skip", words: ["gardens"]), AIRuleDraft(action: "louder", words: ["x"])])
        waiting.worthSending = [AIWorthSendingPick(sessionId: "s", marginId: "m", why: "Funny")]
        try file.save(waiting)
        XCTAssertEqual(AIRuleProposalsFile(directory: directory).load(), waiting)

        // No thanks on the only usable card: the left-out one goes with it, and Worth sending stays.
        var answered = try XCTUnwrap(file.load())
        answered.answer("p0") { group in
            AIRuleProposalCheck.check(group, subscriptions: [self.subscription], lists: [], rules: [], shows: self.shows).usable.count
        }
        XCTAssertEqual(answered.proposals, [])
        XCTAssertFalse(answered.isEmpty)
        try file.save(answered)
        XCTAssertEqual(AIRuleProposalsFile(directory: directory).load()?.proposals, [])

        answered.worthSending = []
        try file.save(answered)
        XCTAssertNil(AIRuleProposalsFile(directory: directory).load(), "an empty group removes the file")
    }

    func testANewReplyReplacesTheWholeGroup() throws {
        let file = AIRuleProposalsFile(directory: directory)
        try file.save(group([AIRuleDraft(action: "skip", words: ["gardens"])]))
        let reply = AIRulesReply.Content(rules: [AIRuleDraft(action: "more", words: ["golf"])], worthSending: [])
        try file.save(AIRuleProposalGroup(reply: reply, receivedAt: received.addingTimeInterval(60)))
        let loaded = try XCTUnwrap(file.load())
        XCTAssertEqual(loaded.proposals.map(\.draft.words), [["golf"]])
        XCTAssertEqual(loaded.receivedAt, received.addingTimeInterval(60))
    }

    // MARK: Turn on

    private func store() throws -> SQLiteSessionStore {
        let store = try SQLiteSessionStore(path: directory.appendingPathComponent("library.sqlite").path)
        try store.saveFeedSubscription(subscription)
        for feedEntry in entries { try store.saveFeedEntry(feedEntry) }
        return store
    }

    func testTurnOnSavesTheAIRuleOnceAndOn() async throws {
        let rules = ListeningRulesStore(store: try store())
        let usable = try XCTUnwrap(check([AIRuleDraft(action: "skip", words: ["gardens"], show: "a")]).usable.first)
        let rule = usable.rule, id = usable.id, at = received
        async let first = rules.addAIRule(rule, proposalID: id, receivedAt: at)
        async let second = rules.addAIRule(rule, proposalID: id, receivedAt: at)
        let (one, two) = try await (first, second)
        XCTAssertEqual(one.rules.count, 1)
        XCTAssertEqual(two.rules.count, 1)
        let saved = try XCTUnwrap(one.rules.first)
        XCTAssertEqual(saved.id, "p0")
        XCTAssertEqual(saved.origin, .ai(received))
        XCTAssertTrue(saved.isOn)
        XCTAssertEqual(ListeningRuleScreens.originLine(for: saved, now: received).hasPrefix("From your AI · "), true)
    }

    func testTurnOnSavesNothingWhenTheGuardRefuses() async throws {
        let rules = ListeningRulesStore(store: try store())
        let tooBroad = ListeningRule(action: .skip, words: ["crypto", "gardens"], scope: .show(member))
        let change = try await rules.addAIRule(tooBroad, proposalID: "p9", receivedAt: received)
        XCTAssertNotNil(change.refusal)
        XCTAssertEqual(change.rules, [])
        let stored = try await rules.rules()
        XCTAssertEqual(stored, [])
    }
}
