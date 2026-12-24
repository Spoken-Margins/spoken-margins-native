import Foundation
@testable import SessionKit
import XCTest

final class ListenBackPlannerTests: XCTestCase {
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()
    /// Monday 8 December 2026, 20:00 UTC.
    private let now = Date(timeIntervalSince1970: 1_796_760_000)

    private func daysAgo(_ days: Double, hour: Double = 0) -> Date {
        now.addingTimeInterval(-days * 86_400 + hour * 3_600)
    }

    private func candidate(
        _ id: String, item: String = "pod", title: String = "Planet Money", made: Date, voiceMs: Int = 10_000,
        written: String? = nil, starred: Bool = false, position: Int? = nil, mediaMs: Int? = nil,
        leadIn: ListenBackCandidate.LeadIn = .sourceAudio, replies: [ListenBackCandidate.Reply] = [], chapter: String? = nil
    ) -> ListenBackCandidate {
        ListenBackCandidate(
            marginId: id, itemId: item, sourceTitle: title, placeLine: "21:03", chapterTitle: chapter, position: position,
            mediaTimeMs: mediaMs, createdAt: made,
            voice: written.map { .written(words: $0) } ?? .recorded(durationMs: voiceMs, words: "words"),
            isStarred: starred, leadIn: leadIn, replies: replies)
    }

    // MARK: Gate

    func testFewerThanThreeMarginsMakeNoWeek() {
        let candidates = [candidate("a", made: daysAgo(1)), candidate("b", made: daysAgo(2))]
        XCTAssertNil(ListenBackPlanner.plan(candidates: candidates, now: now, calendar: calendar))
    }

    func testThreeMarginsOnOneDayMakeNoWeek() {
        // A first session: three Margins, all today.
        let candidates = (0..<3).map { candidate("m\($0)", made: now.addingTimeInterval(-Double($0) * 60)) }
        XCTAssertNil(ListenBackPlanner.plan(candidates: candidates, now: now, calendar: calendar))
    }

    func testThreeMarginsOnTwoDaysMakeAWeek() {
        let candidates = [candidate("a", made: daysAgo(1)), candidate("b", made: daysAgo(1, hour: 1)), candidate("c", made: daysAgo(0.1))]
        let plan = ListenBackPlanner.plan(candidates: candidates, now: now, calendar: calendar)
        XCTAssertEqual(plan?.stops.count, 3)
        XCTAssertEqual(plan?.weekTotal, 3)
        XCTAssertEqual(plan?.holdsWholeWeek, true)
    }

    func testOlderMarginsDoNotCount() {
        let candidates = [candidate("a", made: daysAgo(9)), candidate("b", made: daysAgo(8)), candidate("c", made: daysAgo(1))]
        XCTAssertNil(ListenBackPlanner.plan(candidates: candidates, now: now, calendar: calendar))
    }

    // MARK: Fill and score

    func testEverythingThatFitsIsTaken() {
        let candidates = (0..<9).map { candidate("m\($0)", made: daysAgo(Double($0 % 3) + 0.1)) }
        let plan = ListenBackPlanner.plan(candidates: candidates, now: now, calendar: calendar)
        XCTAssertEqual(plan?.stops.count, 9)
        XCTAssertLessThanOrEqual(plan?.estimatedMs ?? .max, ListenBackPlanner.budgetMs)
    }

    func testOverBudgetTakesTheHighestScoresThenTheNewest() {
        // Twelve two-minute Margins can't fit in 15 minutes; the starred and replied ones must.
        var candidates = (0..<12).map { candidate("m\($0)", item: "i\($0)", made: daysAgo(Double($0 % 4) + 0.2), voiceMs: 110_000) }
        candidates[10].isStarred = true
        candidates[11].replies = [.init(marginId: "sam-1", senderName: "Sam", voice: .written(words: "Same here"))]
        let plan = ListenBackPlanner.plan(candidates: candidates, now: now, calendar: calendar)!
        XCTAssertLessThan(plan.stops.count, 12)
        XCTAssertEqual(plan.weekTotal, 12)
        XCTAssertFalse(plan.holdsWholeWeek)
        XCTAssertTrue(plan.marginIds.contains("m10"))
        XCTAssertTrue(plan.marginIds.contains("m11"))
        XCTAssertLessThanOrEqual(plan.estimatedMs, ListenBackPlanner.budgetMs + 60_000)
    }

    func testScores() {
        let base = candidate("a", made: daysAgo(1), voiceMs: 5_000, mediaMs: 600_000)
        let all = [base, candidate("b", made: daysAgo(3), mediaMs: 690_000)]
        // Clustered: another own Margin 90 s away on the same item.
        XCTAssertEqual(ListenBackPlanner.score(base, among: all, heardMarginIds: []), 1)
        var starred = base
        starred.isStarred = true
        XCTAssertEqual(ListenBackPlanner.score(starred, among: [starred], heardMarginIds: []), 3)
        var replied = base
        replied.replies = [.init(marginId: "r", senderName: "Sam", voice: .written(words: "yes"))]
        XCTAssertEqual(ListenBackPlanner.score(replied, among: [replied], heardMarginIds: []), 2)
        let long = candidate("l", made: daysAgo(1), voiceMs: 20_000)
        XCTAssertEqual(ListenBackPlanner.score(long, among: [long], heardMarginIds: []), 1)
        let longWritten = candidate("w", made: daysAgo(1), written: Array(repeating: "word", count: 25).joined(separator: " "))
        XCTAssertEqual(ListenBackPlanner.score(longWritten, among: [longWritten], heardMarginIds: []), 1)
        XCTAssertEqual(ListenBackPlanner.score(starred, among: [starred], heardMarginIds: ["a"]), -2)
    }

    // MARK: Order and script

    func testSourcesInFirstMarginOrderAndNotebookOrderWithin() {
        let candidates = [
            candidate("pod-late", item: "pod", made: daysAgo(1), position: 900_000),
            candidate("art", item: "art", title: "The Middlegarchs", made: daysAgo(4), position: 40),
            candidate("pod-early", item: "pod", made: daysAgo(3), position: 100_000),
        ]
        let plan = ListenBackPlanner.plan(candidates: candidates, now: now, calendar: calendar)!
        XCTAssertEqual(plan.marginIds, ["art", "pod-early", "pod-late"])
        XCTAssertEqual(plan.sourceCount, 2)
    }

    func testScriptNamesEachSourceOnceAndFramesTheWeek() {
        let candidates = [
            candidate("a", made: daysAgo(1), position: 1, chapter: "Chapter 1"),
            candidate("b", made: daysAgo(2), position: 2, chapter: "Chapter 1"),
            candidate("c", made: daysAgo(3), written: "Keep this one", position: 3, chapter: "Chapter 2"),
        ]
        let plan = ListenBackPlanner.plan(candidates: candidates, now: now, calendar: calendar)!
        let lines = plan.script.components(separatedBy: "\n")
        XCTAssertEqual(lines.first, "Your week. 3 Margins from 1 episode or article.")
        XCTAssertEqual(lines.last, "That's your week.")
        XCTAssertEqual(lines.filter { $0 == "Planet Money." }.count, 1)
        XCTAssertEqual(lines.filter { $0 == "Chapter 1." }.count, 1)
        XCTAssertTrue(lines.contains("You wrote: Keep this one"))
        // Every Margin is preceded by the tone, and a recorded one plays its own audio.
        let aParts: [ListenBackPlan.Segment] = plan.parts.filter { $0.marginId == "a" }.map(\.segment)
        XCTAssertEqual(aParts, [.line("Planet Money."), .line("Chapter 1."), .leadInAudio(marginId: "a"), .tone, .marginAudio(marginId: "a"), .gap(ms: 500)])
    }

    func testRepliesFollowAndAnAnswerToAFriendLeadsWithTheirs() {
        let reply = ListenBackCandidate.Reply(marginId: "sam-2", senderName: "Sam", voice: .recorded(durationMs: 4_000, words: nil))
        let candidates = [
            candidate("a", made: daysAgo(1), position: 1, replies: [reply]),
            candidate("b", made: daysAgo(2), position: 2,
                      leadIn: .friendMargin(senderName: "Ana", marginId: "ana-1", voice: .written(words: "Listen to this"))),
            candidate("c", made: daysAgo(3), position: 3, leadIn: .read("The sentence before.")),
        ]
        let plan = ListenBackPlanner.plan(candidates: candidates, now: now, calendar: calendar)!
        let a = plan.parts.filter { $0.marginId == "a" }.map(\.segment)
        XCTAssertEqual(Array(a.suffix(3)), [.line("Sam replied."), .friendAudio(marginId: "sam-2"), .gap(ms: 500)])
        let b = plan.parts.filter { $0.marginId == "b" }.map(\.segment)
        XCTAssertTrue(b.contains(.line("Your reply to Ana.")))
        XCTAssertTrue(b.contains(.line("Ana wrote: Listen to this")))
        XCTAssertEqual(plan.stops.first { $0.candidate.marginId == "b" }?.chapterTitle, "Planet Money · Your reply to Ana")
        let c = plan.parts.filter { $0.marginId == "c" }.map(\.segment)
        XCTAssertTrue(c.contains(.line("The sentence before.")))
    }

    // MARK: Item

    func testItemIdsTitleAndChapters() {
        let start = calendar.date(from: DateComponents(year: 2026, month: 12, day: 2))!
        let end = calendar.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 20))!
        XCTAssertEqual(ListenBackItem.itemId(weekStart: start, calendar: calendar), "listen-back-2026-12-02")
        XCTAssertEqual(ListenBackItem.title(weekStart: start, weekEnd: end, calendar: calendar, locale: Locale(identifier: "en_US")),
                       "Your week · Dec 2–8")
        let across = calendar.date(from: DateComponents(year: 2026, month: 11, day: 28))!
        XCTAssertEqual(ListenBackItem.dateRange(weekStart: across, weekEnd: start, calendar: calendar, locale: Locale(identifier: "en_US")),
                       "Nov 28 – Dec 2")
        XCTAssertEqual(ListenBackItem.marginId(fromChapterId: ListenBackItem.chapterId(marginId: "ij-1")), "ij-1")
        XCTAssertNil(ListenBackItem.marginId(fromChapterId: "intro"))
        XCTAssertTrue(ListenBackItem.isNativeGeneratedAudio(mediaType: "listen_back"))
        XCTAssertTrue(ListenBackItem.isNativeGeneratedAudio(mediaType: "spoken_note"))
        XCTAssertFalse(ListenBackItem.isNativeGeneratedAudio(mediaType: "podcast"))
        XCTAssertTrue(ListenBackItem.isHiddenFromListener(mediaType: "LISTEN_BACK"))
    }

    func testItemIsATextItemToAPreviousBuild() throws {
        let candidates = [candidate("a", made: daysAgo(1)), candidate("b", made: daysAgo(2)), candidate("c", made: daysAgo(3))]
        let plan = ListenBackPlanner.plan(candidates: candidates, now: now, calendar: calendar)!
        let item = ListenBackItem.makeItem(plan: plan, audioURL: URL(fileURLWithPath: "/tmp/week.m4a"), durationMs: 60_000,
                                           createdAt: now, calendar: calendar)
        XCTAssertEqual(item.mediaType, "listen_back")
        XCTAssertEqual(item.text, plan.script)
        XCTAssertEqual(item.media?.sourceType, .nativeMediaFile)
        // It round-trips through the stored JSON as any item does.
        let decoded = try JSONDecoder().decode(Item.self, from: JSONEncoder().encode(item))
        XCTAssertEqual(decoded, item)
    }

    func testHistoryRoundTripsAndMarksHeard() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("lb-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        XCTAssertEqual(ListenBackHistory.load(from: folder), ListenBackHistory())
        var history = ListenBackHistory(episode: .init(
            itemId: "listen-back-2026-12-02", weekStart: daysAgo(6), weekEnd: now, madeAt: now, marginIds: ["a", "b"],
            fingerprints: [:], weekTotal: 4, sourceCount: 1, durationMs: 60_000))
        history.markHeard(at: now)
        try history.save(to: folder)
        let loaded = ListenBackHistory.load(from: folder)
        XCTAssertEqual(loaded.heardMarginIds, ["a", "b"])
        XCTAssertNotNil(loaded.episode?.heardAt)
    }

    // MARK: Staleness

    private func margin(_ id: String, made: Date, text: String = "words", status: String = "active", audio: String? = "a.m4a",
                        session: String = "s") -> Interjection {
        Interjection(
            id: id, itemId: "pod", sessionId: session, targetType: .item, targetId: "pod", createdAt: made, roughPercent: 10,
            anchor: Anchor(anchorType: .media, startChar: 0, endChar: 0, anchorBefore: "", anchorAfter: "", mediaTimeMs: 1_000),
            audioPath: audio, audioStatus: "saved", transcriptionStatus: "transcribed", transcript: text, cleanedTranscript: nil,
            displayText: text, status: status, captureKind: audio == nil ? .written : .audio)
    }

    private func episode(_ margins: [Interjection], madeAt: Date, thoughts: [String] = [], replies: [String] = []) -> ListenBackHistory.Episode {
        var fingerprints = Dictionary(uniqueKeysWithValues: margins.map { (ListenBackItem.marginKey($0), ListenBackStaleness.fingerprint($0)) })
        for reply in replies { fingerprints["reply:\(reply)"] = "reply" }
        return .init(itemId: "w", weekStart: daysAgo(6), weekEnd: madeAt, madeAt: madeAt, marginIds: margins.map { ListenBackItem.marginKey($0) },
                     fingerprints: fingerprints, weekTotal: margins.count, sourceCount: 1, durationMs: 1, thoughtIds: thoughts)
    }

    func testAThoughtDoesNotStaleTheWeekButAnotherMarginDoes() {
        let made = daysAgo(1)
        let margins = [margin("a", made: daysAgo(2)), margin("b", made: daysAgo(3))]
        let week = episode(margins, madeAt: made, thoughts: ["ij-thought-1"])
        let thought = margin("ij-thought-1", made: daysAgo(0.5))
        XCTAssertEqual(ListenBackStaleness.verdict(episode: week, ownMargins: margins + [thought], visibleSharedIds: [], now: now), .fresh)
        let other = margin("c", made: daysAgo(0.5))
        XCTAssertEqual(ListenBackStaleness.verdict(episode: week, ownMargins: margins + [other], visibleSharedIds: [], now: now), .newerWeek)
    }

    func testDeletedEditedOrHiddenRemakesBeforePlaying() {
        let margins = [margin("a", made: daysAgo(2)), margin("b", made: daysAgo(3))]
        let week = episode(margins, madeAt: daysAgo(1), replies: ["sam-1"])
        XCTAssertEqual(ListenBackStaleness.verdict(episode: week, ownMargins: margins, visibleSharedIds: ["sam-1"], now: now), .fresh)
        XCTAssertEqual(ListenBackStaleness.verdict(episode: week, ownMargins: [margins[0]], visibleSharedIds: ["sam-1"], now: now),
                       .remakeBeforePlaying)
        let rerecorded = [margins[0], margin("b", made: daysAgo(3), audio: "b2.m4a")]
        XCTAssertEqual(ListenBackStaleness.verdict(episode: week, ownMargins: rerecorded, visibleSharedIds: ["sam-1"], now: now),
                       .remakeBeforePlaying)
        // A voice Margin's words arriving or being tidied changes nothing heard.
        let transcribed = [margins[0], margin("b", made: daysAgo(3), text: "changed")]
        XCTAssertEqual(ListenBackStaleness.verdict(episode: week, ownMargins: transcribed, visibleSharedIds: ["sam-1"], now: now), .fresh)
        // A written Margin's words are what the week reads, so an edit remakes it.
        let written = [margin("w", made: daysAgo(2), audio: nil)]
        XCTAssertEqual(ListenBackStaleness.verdict(episode: episode(written, madeAt: daysAgo(1)),
                                                   ownMargins: [margin("w", made: daysAgo(2), text: "edited", audio: nil)],
                                                   visibleSharedIds: [], now: now), .remakeBeforePlaying)
        // The same id in another session is another Margin: it never stands in for a deleted one.
        XCTAssertEqual(ListenBackStaleness.verdict(episode: week, ownMargins: [margins[0], margin("b", made: daysAgo(3), session: "other")],
                                                   visibleSharedIds: ["sam-1"], now: now), .remakeBeforePlaying)
        let trashed = [margins[0], margin("b", made: daysAgo(3), status: "deleted")]
        XCTAssertEqual(ListenBackStaleness.verdict(episode: week, ownMargins: trashed, visibleSharedIds: ["sam-1"], now: now),
                       .remakeBeforePlaying)
        XCTAssertEqual(ListenBackStaleness.verdict(episode: week, ownMargins: margins, visibleSharedIds: [], now: now), .remakeBeforePlaying)
    }

    func testAWeekOlderThanSevenDaysWantsANewOne() {
        let margins = [margin("a", made: daysAgo(9))]
        let week = episode(margins, madeAt: daysAgo(8))
        XCTAssertEqual(ListenBackStaleness.verdict(episode: week, ownMargins: margins, visibleSharedIds: [], now: now), .newerWeek)
    }

    // MARK: Thoughts

    func testAnsweredMarginFollowsTheChapterUnderThePlayhead() {
        let chapters = [
            MediaTimelineChapter(id: "lb-intro-none", title: "x", startMs: 0, transcriptSegmentId: "s0"),
            MediaTimelineChapter(id: "lb-a", title: "A", startMs: 4_000, transcriptSegmentId: "s1"),
            MediaTimelineChapter(id: "lb-b", title: "B", startMs: 40_000, transcriptSegmentId: "s2"),
        ].filter { $0.id != "lb-intro-none" }
        XCTAssertEqual(ListenBackThought.answeredMarginId(chapters: chapters, playheadMs: 1_000), "a", "the opening answers the first")
        XCTAssertEqual(ListenBackThought.answeredMarginId(chapters: chapters, playheadMs: 39_999), "a", "a reply's time answers its Margin")
        XCTAssertEqual(ListenBackThought.answeredMarginId(chapters: chapters, playheadMs: 90_000), "b", "the end answers the last")
        XCTAssertNil(ListenBackThought.answeredMarginId(chapters: [], playheadMs: 0))
    }

    func testAThoughtTakesTheAnsweredPlaceAndSortsAfterIt() {
        var answered = margin("a", made: daysAgo(2))
        answered.isStarredForSharing = true
        let thought = ListenBackThought.make(answering: answered, captureId: "c1", kind: .written, audioPath: nil, text: "Still true",
                                             now: now)
        XCTAssertEqual(thought.id, "ij-thought-c1")
        XCTAssertEqual(thought.itemId, answered.itemId)
        XCTAssertEqual(thought.sessionId, answered.sessionId)
        XCTAssertEqual(thought.anchor, answered.anchor)
        XCTAssertEqual(thought.targetType, answered.targetType)
        XCTAssertEqual(thought.roughPercent, answered.roughPercent)
        XCTAssertEqual(thought.displayText, "Still true")
        XCTAssertNil(thought.isStarredForSharing)
        XCTAssertNil(thought.audioPath)
        XCTAssertTrue(ListenBackItem.isThought(marginId: thought.id))
        // The notebook puts it right after the Margin it answers, also when another own Margin shares that place.
        let neighbour = margin("n", made: daysAgo(1))
        let notebook = ItemNotebook.build(unit: .media, ownMargins: [thought, answered, neighbour])
        XCTAssertEqual(notebook.sections.flatMap(\.entries).map(\.marginID), ["a", "n", "ij-thought-c1"])
        let voice = ListenBackThought.make(answering: answered, captureId: "c2", kind: .audio, audioPath: "Margins/c2.m4a", text: nil, now: now)
        XCTAssertEqual(voice.audioPath, "Margins/c2.m4a")
        XCTAssertEqual(voice.transcriptionStatus, "pending")
    }
}
