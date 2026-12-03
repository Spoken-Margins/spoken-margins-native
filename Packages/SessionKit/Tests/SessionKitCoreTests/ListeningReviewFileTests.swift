import Foundation
import XCTest
@testable import SessionKit
@testable import SessionKitPersistence

/// #4050: the file the listener sends to their own AI. What it holds for each item, what it never holds, and that the
/// store-backed build gives the same file.
final class ListeningReviewFileTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_796_300_000) // 2026-12-03
    private let feedURL = "https://a.example/feed"

    private func ago(days: Double) -> Date { now.addingTimeInterval(-days * 86_400) }

    private var subscription: FeedSubscription {
        FeedSubscription(
            id: "sub-1", source: SourceIdentity(id: "s", kind: .podcastFeed, canonicalURL: feedURL, host: "a.example", title: "Daily Dispatch"),
            state: .active, createdAt: ago(days: 100))
    }

    private func item(_ id: String, added: Date, mediaType: String = "podcast", sourceURL: String? = nil) -> Item {
        Item(id: id, title: "Title \(id)", mediaType: mediaType, text: nil, externalReference: nil, status: "ready",
             sourceURL: sourceURL, createdAt: added)
    }

    private func session(_ itemId: String, percent: Int, updated: Date?, completed: Date? = nil) -> Session {
        Session(id: "s-\(itemId)", itemId: itemId, updatedAt: updated, completedAt: completed, status: "in_progress",
                phase: .itemPlayback, currentTargetType: .itemTextTTS, currentTargetId: itemId, position: Position(),
                completionPercent: percent, playbackRate: 1)
    }

    private func margin(_ id: String, itemId: String, written: Bool, words: String, sessionId: String? = nil, shared: Bool = false) -> Interjection {
        var margin = Interjection(
            id: id, itemId: itemId, sessionId: sessionId ?? "s-\(itemId)", targetType: .item, targetId: itemId, createdAt: ago(days: 1),
            roughPercent: 40, anchor: Anchor(anchorType: written ? .text : .media, startChar: 0, endChar: 0, anchorBefore: "",
                                             anchorAfter: "", mediaTimeMs: written ? nil : 725_000),
            audioPath: written ? nil : "m.m4a", audioStatus: written ? "discarded" : "saved", transcriptionStatus: "complete",
            transcript: words, cleanedTranscript: nil, displayText: written ? words : nil, status: "active",
            captureKind: written ? .written : nil)
        margin.isStarredForSharing = true
        margin.privateSharingNote = "PRIVATE-NOTE"
        if shared { margin.sharedAs = [MarginPacketIdentity(packageDigest: "d", packageScopedId: "p")] }
        return margin
    }

    private func json(_ markdown: String) throws -> [String: Any] {
        let block = try XCTUnwrap(markdown.components(separatedBy: "## My listening\n\n```json\n").last?.components(separatedBy: "\n```").first)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(block.utf8)) as? [String: Any])
    }

    private func items(_ markdown: String) throws -> [[String: Any]] {
        try XCTUnwrap(try json(markdown)["items"] as? [[String: Any]])
    }

    func testThePeriodHoldsItemsAddedOrPlayedInTheLast30Days() throws {
        var episode = item("in-added", added: ago(days: 3), sourceURL: feedURL + "/")
        episode.showTitle = nil
        let input = ListeningReviewInput(
            now: now,
            items: [episode, item("in-played", added: ago(days: 90)), item("neither", added: ago(days: 90))],
            sessions: [session("in-played", percent: 30, updated: ago(days: 2)), session("neither", percent: 30, updated: ago(days: 40))],
            subscriptions: [subscription])
        let built = ListeningReviewFile.make(input)
        let titles = try items(built.markdown).compactMap { $0["title"] as? String }
        XCTAssertEqual(Set(titles), ["Title in-added", "Title in-played"])
        XCTAssertEqual(built.summary.items, 2)
        XCTAssertEqual(built.summary.played, 1)
        XCTAssertTrue(built.markdown.contains("In this file: 2 items, 1 shows followed, 0 of my Margins, 0 rules."))
        let added = try XCTUnwrap(try items(built.markdown).first { $0["title"] as? String == "Title in-added" })
        XCTAssertEqual(added["follow"] as? String, "sub-1")
        XCTAssertEqual(added["show"] as? String, "Daily Dispatch")
        XCTAssertEqual(added["neverPlayed"] as? Bool, true)
        XCTAssertEqual(built.fileName.hasPrefix("Spoken Margins listening 2026-12-0"), true)
        XCTAssertEqual(ListeningReviewFile.make(ListeningReviewInput(now: now)).summary.isEmpty, true)
    }

    func testFinishedFactsAndStoppedEarly() throws {
        var marked = item("marked", added: ago(days: 5))
        marked.sourceCompletedAt = ago(days: 4)
        let input = ListeningReviewInput(
            now: now,
            items: [item("at99", added: ago(days: 5)), item("completed", added: ago(days: 5)), marked,
                    item("stopped", added: ago(days: 20)), item("recent", added: ago(days: 20))],
            sessions: [
                session("at99", percent: 99, updated: ago(days: 4)),
                session("completed", percent: 60, updated: ago(days: 4), completed: ago(days: 4)),
                session("stopped", percent: 50, updated: ago(days: 8)),
                session("recent", percent: 50, updated: ago(days: 2)),
            ])
        let byTitle = Dictionary(try items(ListeningReviewFile.make(input).markdown).map { ($0["title"] as! String, $0) }, uniquingKeysWith: { a, _ in a })
        XCTAssertEqual(byTitle["Title at99"]?["finished"] as? Bool, true)
        XCTAssertEqual(byTitle["Title completed"]?["finished"] as? Bool, true)
        XCTAssertEqual(byTitle["Title marked"]?["finished"] as? Bool, true)
        XCTAssertEqual(byTitle["Title marked"]?["neverPlayed"] as? Bool, false, "marked complete is finished, not never played")
        XCTAssertEqual(byTitle["Title stopped"]?["stoppedEarly"] as? Bool, true)
        XCTAssertEqual(byTitle["Title stopped"]?["percentHeard"] as? Int, 50)
        XCTAssertEqual(byTitle["Title recent"]?["stoppedEarly"] as? Bool, false)
    }

    func testMarginWordsAreLeftOutByDefaultAndOnlyOwnWhenOn() throws {
        let margins = [
            margin("w", itemId: "a", written: true, words: "WRITTEN-WORDS"),
            margin("v", itemId: "a", written: false, words: "SPOKEN-WORDS", shared: true),
            margin("live", itemId: "a", written: true, words: "LIVE-WORDS", sessionId: "session-a-live-session"),
        ]
        func input(words: Bool) -> ListeningReviewInput {
            ListeningReviewInput(
                now: now, items: [item("a", added: ago(days: 2), sourceURL: "https://www.example.com/story")],
                sessions: [session("a", percent: 10, updated: ago(days: 1))], margins: margins,
                friendMarginCounts: ["a": 4], subscriptions: [subscription], includeMarginWords: words)
        }
        let off = ListeningReviewFile.make(input(words: false)).markdown
        for secret in ["WRITTEN-WORDS", "SPOKEN-WORDS", "LIVE-WORDS", "PRIVATE-NOTE", feedURL, "isStarredForSharing"] {
            XCTAssertFalse(off.contains(secret), secret)
        }
        let on = ListeningReviewFile.make(input(words: true))
        XCTAssertTrue(on.markdown.contains("WRITTEN-WORDS"))
        XCTAssertTrue(on.markdown.contains("SPOKEN-WORDS"))
        for secret in ["LIVE-WORDS", "PRIVATE-NOTE", feedURL] { XCTAssertFalse(on.markdown.contains(secret), secret) }
        let entry = try XCTUnwrap(try items(on.markdown).first)
        XCTAssertEqual(entry["site"] as? String, "example.com")
        XCTAssertEqual(entry["shared"] as? Int, 1)
        let counts = try XCTUnwrap(entry["margins"] as? [String: Int])
        XCTAssertEqual(counts, ["spoken": 1, "written": 2, "fromFriends": 4])
        let mine = try XCTUnwrap(entry["myMargins"] as? [[String: Any]])
        XCTAssertEqual(mine.count, 3)
        for row in mine {
            let link = try XCTUnwrap(URL(string: try XCTUnwrap(row["link"] as? String)))
            XCTAssertNotNil(MarginDeepLink(url: link))
        }
        XCTAssertTrue(mine.contains { $0["at"] as? String == "0:12:05" })
        XCTAssertTrue(mine.contains { $0["at"] as? String == "40%" })
        XCTAssertEqual(on.summary.margins, 3)
        XCTAssertFalse(on.summary.newestMarginWords.contains("LIVE-WORDS"))
    }

    func testKindForEveryMediaType() {
        for (mediaType, kind) in [("podcast", "episode"), ("pdf", "pdf"), ("text", "note"), ("article", "article"), ("epub", "other"), ("audiobook", "other")] {
            let built = ListeningReviewFile.make(ListeningReviewInput(now: now, items: [item("x", added: ago(days: 1), mediaType: mediaType)]))
            XCTAssertTrue(built.markdown.contains("\"kind\" : \"\(kind)\""), mediaType)
        }
    }

    func testFollowsCollectionsAndRulesCarryIdsNotFeedAddresses() throws {
        let member = FollowListEditing.member(for: subscription)
        let list = FollowList(id: "L", name: "Commute", createdAt: ago(days: 9), members: [member])
        let rules = [
            ListeningRule(id: "r1", action: .skip, words: ["crypto"], scope: .show(member), origin: .ai(ago(days: 1)), isOn: true),
            ListeningRule(id: "r2", action: .more, words: ["interview"], scope: .list("L")),
        ]
        let built = ListeningReviewFile.make(ListeningReviewInput(now: now, subscriptions: [subscription], lists: [list], rules: rules))
        let object = try json(built.markdown)
        XCTAssertFalse(built.markdown.contains(feedURL))
        XCTAssertEqual((object["follows"] as? [[String: Any]])?.first?["collections"] as? [String], ["Commute"])
        XCTAssertEqual((object["collections"] as? [[String: Any]])?.first?["shows"] as? [String], ["Daily Dispatch"])
        let written = try XCTUnwrap(object["rules"] as? [[String: Any]])
        XCTAssertEqual(written.first?["show"] as? String, "sub-1")
        XCTAssertEqual(written.first?["origin"] as? String, "ai")
        XCTAssertEqual(written.last?["collection"] as? String, "Commute")
        XCTAssertEqual(object["format"] as? String, ListeningReviewFile.format)
        XCTAssertEqual(object["includesMarginWords"] as? Bool, false)
    }

    /// The audit on 661554f: Worth sending drew an untranscribed spoken Margin as "Spoken Margin", where the Design says
    /// "Spoken Margin · <duration>". The duration is read from the Margin's audio; when that fails the line stays short.
    func testASpokenMarginWithNoWordsNamesItsLength() {
        XCTAssertEqual(AIRulesWords.spokenMarginNoWords(durationMs: 42_400), "Spoken Margin · 0:42")
        XCTAssertEqual(AIRulesWords.spokenMarginNoWords(durationMs: 3_725_000), "Spoken Margin · 1:02:05")
        XCTAssertEqual(AIRulesWords.spokenMarginNoWords(durationMs: 300), "Spoken Margin · 0:01")
        XCTAssertEqual(AIRulesWords.spokenMarginNoWords(durationMs: nil), "Spoken Margin")
        XCTAssertEqual(AIRulesWords.spokenMarginNoWords(durationMs: 0), "Spoken Margin")
    }

    func testTheInstructionsTemplateIsNeverReadAsRules() {
        let built = ListeningReviewFile.make(ListeningReviewInput(now: now))
        XCTAssertTrue(built.markdown.contains("## For your AI"))
        XCTAssertEqual(AIRulesReply.read(built.markdown), .refused(AIRulesWords.reviewFile))
    }

    /// `long-source`: 5,000 items in 30 days are capped at 1,000, newest first, well under the paste limit.
    func testFiveThousandItemsAreCapped() throws {
        let many = (0..<5_000).map { item("i\($0)", added: ago(days: Double($0 % 29))) }
        let built = ListeningReviewFile.make(ListeningReviewInput(now: now, items: many))
        XCTAssertEqual(try items(built.markdown).count, ListeningReviewFile.maxItems)
        XCTAssertLessThan(built.markdown.utf8.count, 1_000_000)
    }

    /// The fixture `scripts/validate-contracts.py` checks against `listening-review.schema.json` is this builder's
    /// output, so the schema checks what the app really writes. `SM_WRITE_REVIEW_FIXTURE=1` rewrites it.
    func testTheSchemaFixtureIsTheBuildersOutput() throws {
        let member = FollowListEditing.member(for: subscription)
        var episode = item("ep", added: ago(days: 3), sourceURL: feedURL + "/")
        episode.showTitle = "Daily Dispatch"
        let input = ListeningReviewInput(
            now: now, items: [episode, item("story", added: ago(days: 5), mediaType: "article", sourceURL: "https://example.com/s")],
            sessions: [session("ep", percent: 99, updated: ago(days: 2))],
            margins: [margin("m1", itemId: "ep", written: true, words: "A thought worth keeping", shared: true)],
            friendMarginCounts: ["ep": 2], subscriptions: [subscription],
            lists: [FollowList(id: "L", name: "Commute", createdAt: ago(days: 9), members: [member])],
            rules: [ListeningRule(id: "r", action: .skip, words: ["crypto"], scope: .show(member), origin: .ai(ago(days: 1)), isOn: true)],
            marks: [], includeMarginWords: true)
        let built = try json(ListeningReviewFile.make(input).markdown)
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Contracts/fixtures/ai-rules/listening-review-sample.json")
        if ProcessInfo.processInfo.environment["SM_WRITE_REVIEW_FIXTURE"] == "1" {
            try JSONSerialization.data(withJSONObject: built, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]).write(to: fixture)
        }
        let stored = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: fixture)) as? NSDictionary)
        XCTAssertEqual(stored, built as NSDictionary)
    }

    /// The store-backed build (`returning`): items with no sessions, Margins and a follow, from a real SQLite file.
    func testTheLoaderBuildsFromARealStore() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("review-\(UUID().uuidString).sqlite").path
        defer { try? FileManager.default.removeItem(atPath: path) }
        let store = try SQLiteSessionStore(path: path)
        try store.saveFeedSubscription(subscription)
        try store.saveItem(item("old", added: ago(days: 2)))
        try store.saveItem(item("played", added: ago(days: 60)))
        try store.saveSession(session("played", percent: 40, updated: ago(days: 1)))
        try store.saveInterjection(margin("m1", itemId: "played", written: true, words: "MY-WORDS"))
        let built = try ListeningReviewLoader.build(store: store, includeMarginWords: true, now: now)
        XCTAssertEqual(built.summary.items, 2)
        XCTAssertEqual(built.summary.margins, 1)
        XCTAssertTrue(built.markdown.contains("MY-WORDS"))
        XCTAssertEqual(built.summary.newestMarginWords, ["MY-WORDS"])
        let off = try ListeningReviewLoader.build(store: store, includeMarginWords: false, now: now)
        XCTAssertFalse(off.markdown.contains("MY-WORDS"))
    }
}
