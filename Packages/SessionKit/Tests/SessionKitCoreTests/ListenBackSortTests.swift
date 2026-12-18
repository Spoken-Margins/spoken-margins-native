import Foundation
@testable import SessionKit
import XCTest

/// Sorting the week on a walk, threads heard together, and the note of what was kept (#6353).
final class ListenBackSortTests: XCTestCase {
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()
    /// Monday 8 December 2026, 20:00 UTC.
    private let now = Date(timeIntervalSince1970: 1_796_760_000)

    private func candidate(_ id: String, item: String, title: String, daysAgo: Double, words: String) -> ListenBackCandidate {
        ListenBackCandidate(
            marginId: id, itemId: item, sourceTitle: title, placeLine: nil, chapterTitle: nil, position: nil,
            mediaTimeMs: nil, createdAt: now.addingTimeInterval(-daysAgo * 86_400),
            voice: .written(words: words), isStarred: false, leadIn: .none, replies: [])
    }

    private var week: [ListenBackCandidate] {
        [
            candidate("n1", item: "noah", title: "Noahpinion", daysAgo: 3, words: "The middle class moved into salaried management"),
            candidate("p1", item: "pm", title: "Planet Money", daysAgo: 2.5, words: "Tariffs as a tax you pay at the checkout"),
            candidate("s1", item: "bake", title: "Bread Talk", daysAgo: 2, words: "Sourdough starter wants feeding twice daily"),
            candidate("h1", item: "hf", title: "Hard Fork", daysAgo: 1, words: "Startups sell to salaried middle managers"),
        ]
    }

    // MARK: Threads in the plan

    func testAThreadPlaysTogetherWithALineSayingWhy() throws {
        let plan = try XCTUnwrap(ListenBackPlanner.plan(candidates: week, now: now, calendar: calendar))
        // Without threads the order is by source: n1, p1, s1, h1. Hard Fork's Margin goes with Noahpinion's, so it
        // follows it.
        XCTAssertEqual(plan.marginIds, ["n1", "h1", "p1", "s1"])
        XCTAssertEqual(plan.similarGroups, [["n1", "h1"]])
        let lines = plan.parts.compactMap { part -> String? in
            if part.marginId == "h1", case .line(let text) = part.segment { text } else { nil }
        }
        XCTAssertEqual(lines.first, ListenBackPlanner.goesWithLine)
        XCTAssertEqual(lines.dropFirst().first, "Hard Fork.")
    }

    func testNoThreadLeavesTheSourceOrder() throws {
        let unrelated = week.filter { $0.marginId != "h1" } + [
            candidate("h1", item: "hf", title: "Hard Fork", daysAgo: 1, words: "Robot vacuums mapping living rooms"),
        ]
        let plan = try XCTUnwrap(ListenBackPlanner.plan(candidates: unrelated, now: now, calendar: calendar))
        XCTAssertEqual(plan.marginIds, ["n1", "p1", "s1", "h1"])
        XCTAssertEqual(plan.similarGroups, [])
        XCTAssertFalse(plan.script.contains(ListenBackPlanner.goesWithLine))
    }

    // MARK: Sorted Margins

    func testSortedMarginsDontComeRoundAgain() throws {
        let plan = try XCTUnwrap(ListenBackPlanner.plan(
            candidates: week, now: now, sortedMarginIds: ["n1", "p1"], calendar: calendar))
        XCTAssertEqual(plan.marginIds, ["s1", "h1"])
        XCTAssertEqual(plan.weekTotal, 2)
    }

    func testSortedMarginsLeftOutAreCounted() throws {
        let plan = try XCTUnwrap(ListenBackPlanner.plan(candidates: week, now: now, sortedMarginIds: ["n1"], calendar: calendar))
        XCTAssertEqual(plan.sortedLeftOut, 1)
        XCTAssertEqual(try XCTUnwrap(ListenBackPlanner.plan(candidates: week, now: now, calendar: calendar)).sortedLeftOut, 0)
    }

    func testAWeekSortedToTheEndIsTheWholeWeekAgain() throws {
        // A heard week has every Margin gone by; Play again (or a remake of a stale heard week) still plays it.
        let plan = try XCTUnwrap(ListenBackPlanner.plan(
            candidates: week, now: now, sortedMarginIds: Set(week.map(\.marginId)), calendar: calendar))
        XCTAssertEqual(Set(plan.marginIds), Set(week.map(\.marginId)))
        XCTAssertEqual(plan.sortedLeftOut, 0)
    }

    func testKeepIsOneTapAndASecondTakesItBack() {
        var sort = ListenBackSort()
        sort.toggleKeep("a", at: now)
        XCTAssertTrue(sort.isKept("a"))
        sort.toggleKeep("a", at: now)
        XCTAssertFalse(sort.isKept("a"))
        XCTAssertEqual(sort.sortedIds, [])
    }

    func testGoingByIsAnAnswer() {
        let episode = ListenBackHistory.Episode(
            itemId: "w", weekStart: now, weekEnd: now, madeAt: now, marginIds: ["a", "b", "c"], fingerprints: [:],
            weekTotal: 3, sourceCount: 3, durationMs: 90_000, chapterStartsMs: [2_000, 30_000, 60_000])
        XCTAssertEqual(episode.passedMarginIds(atMs: 10_000, ended: false), [])
        XCTAssertEqual(episode.passedMarginIds(atMs: 45_000, ended: false), ["a"])
        XCTAssertEqual(episode.passedMarginIds(atMs: 0, ended: true), ["a", "b", "c"])
        XCTAssertEqual(episode.nextChapterStartMs(afterMs: 10_000), 30_000)
        XCTAssertEqual(episode.nextChapterStartMs(afterMs: 500), 2_000, "Next in the opening lines goes to the first Margin")
        XCTAssertNil(episode.nextChapterStartMs(afterMs: 70_000))
        var sort = ListenBackSort()
        XCTAssertTrue(sort.pass(["a"], at: now))
        XCTAssertFalse(sort.pass(["a"], at: now), "nothing new, so nothing to save")
        XCTAssertEqual(sort.sortedIds, ["a"])
    }

    func testOldAnswersArePruned() {
        var sort = ListenBackSort(kept: ["old": now.addingTimeInterval(-15 * 86_400), "new": now], passed: ["old": now.addingTimeInterval(-20 * 86_400)])
        sort.prune(now: now)
        XCTAssertEqual(Set(sort.kept.keys), ["new"])
        XCTAssertEqual(sort.passed, [:])
    }

    func testAHistoryFromAnEarlierBuildStillOpens() throws {
        // Written before #6353: no sort, no threads.
        let json = """
        {"heardMarginIds":["x"],"episode":{"itemId":"w","weekStart":"2026-12-02T00:00:00Z","weekEnd":"2026-12-08T20:00:00Z",
        "madeAt":"2026-12-08T20:00:00Z","marginIds":["a"],"fingerprints":{},"weekTotal":1,"sourceCount":1,"durationMs":1000,
        "thoughtIds":[],"chapterStartsMs":[0],"voiceStartsMs":[0]}}
        """
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data(json.utf8).write(to: folder.appendingPathComponent(ListenBackHistory.fileName))
        let history = ListenBackHistory.load(from: folder)
        XCTAssertEqual(history.heardMarginIds, ["x"])
        XCTAssertNil(history.sort)
        XCTAssertNil(history.episode?.similarGroups)
        XCTAssertEqual(history.episode?.similarMates(of: "a"), [])

        var sorted = history
        sorted.sort = ListenBackSort(kept: ["a": now])
        sorted.episode?.similarGroups = [["a", "b"]]
        try sorted.save(to: folder)
        let reloaded = ListenBackHistory.load(from: folder)
        XCTAssertEqual(reloaded.sort?.isKept("a"), true)
        XCTAssertEqual(reloaded.episode?.similarMates(of: "a"), ["b"])
    }

    func testEndLine() {
        XCTAssertEqual(ListenBackSort.endLine(heard: 9, kept: 3), "9 heard · 3 kept")
        XCTAssertEqual(ListenBackSort.endLine(heard: 9, kept: 0), "9 heard · none kept")
    }

    // MARK: The note

    private func entry(_ id: String, _ title: String, _ words: String, place: String? = nil) -> WeekKeptNote.Entry {
        .init(marginId: id, sourceTitle: title, placeLine: place, words: words, createdAt: now)
    }

    func testNothingKeptMakesNoNote() {
        XCTAssertNil(WeekKeptNote.file(kept: [], similarGroups: [], weekStart: now, weekEnd: now, calendar: calendar))
    }

    func testTheNoteGroupsWhatGoesTogetherAndLinksEachSource() throws {
        let kept = [
            entry("n1", "Noahpinion", "Salaried middle management"),
            entry("h1", "Hard Fork", "Selling to salaried middle managers", place: "Ch. 4"),
            entry("p1", "Planet Money", "Tariffs as a tax\nat the checkout"),
        ]
        let file = try XCTUnwrap(WeekKeptNote.file(
            kept: kept, similarGroups: [["n1", "h1"]], weekStart: now.addingTimeInterval(-6 * 86_400), weekEnd: now,
            calendar: calendar, locale: Locale(identifier: "en_US")))
        XCTAssertTrue(file.fileName.hasPrefix("Kept from my week "))
        XCTAssertTrue(file.fileName.hasSuffix(".md"))
        XCTAssertFalse(file.fileName.contains("/"))
        XCTAssertEqual(file.fileName, "Kept from my week Dec 2 – 8.md")
        let md = file.markdown
        XCTAssertTrue(md.hasPrefix("# Kept from my week · Dec 2 – 8\n"), "the heading's date is spaced like the file name's")
        let together = try XCTUnwrap(md.range(of: "## Goes together"))
        let alone = try XCTUnwrap(md.range(of: "## Kept"))
        XCTAssertLessThan(together.lowerBound, alone.lowerBound)
        XCTAssertTrue(md.contains("> Salaried middle management\n\n— [[Noahpinion]] · Tue"))
        XCTAssertTrue(md.contains("— [[Hard Fork]] · Ch. 4 · Tue"))
        XCTAssertTrue(md.contains("> Tariffs as a tax\n> at the checkout"), "every line of a Margin stays quoted")
    }

    func testTheDayIsSaidOnce() throws {
        let file = try XCTUnwrap(WeekKeptNote.file(
            kept: [entry("m", "The Middlegarchs", "Middlegarchs", place: "paragraph 2 · Tue")], similarGroups: [],
            weekStart: now, weekEnd: now, calendar: calendar, locale: Locale(identifier: "en_US")))
        XCTAssertTrue(file.markdown.contains("— [[The Middlegarchs]] · paragraph 2 · Tue\n"))
        XCTAssertFalse(file.markdown.contains("Tue · Tue"))
    }

    func testAThreadWithOneKeptMarginIsNotATogetherGroup() {
        let groups = WeekKeptNote.groups(kept: [entry("n1", "Noahpinion", "x"), entry("p1", "Planet Money", "y")],
                                         similarGroups: [["n1", "h1"]])
        XCTAssertEqual(groups.together, [])
        XCTAssertEqual(groups.alone.map(\.marginId), ["n1", "p1"])
    }

    func testLinkTargetsAreSafe() {
        XCTAssertEqual(WeekKeptNote.linkSafe("Ep. 12 | The [Big] #One"), "Ep. 12 The Big One")
        XCTAssertEqual(WeekKeptNote.linkSafe("  "), "Untitled")
    }
}
