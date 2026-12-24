import Foundation
import XCTest
@testable import SessionKit
import SessionKitPersistence

/// #5630: the week's item on a real SQLite file. It is replaced by a delete that refuses anything but the week, and
/// anything holding a Margin, and it never shows in the Export Sessions list or a Shortcut's choices.
final class ListenBackStoreTests: XCTestCase {
    private var path = ""

    override func setUpWithError() throws {
        path = FileManager.default.temporaryDirectory.appending(path: "listen-back-\(UUID().uuidString).sqlite").path
    }

    override func tearDown() {
        for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + suffix) }
    }

    private func week(_ id: String = "listen-back-2026-12-02") -> Item {
        Item(id: id, title: "Your week · Dec 2–8", mediaType: ListenBackItem.mediaType, text: "Your week.", externalReference: id,
             status: "ready", externalReferenceType: ListenBackItem.referenceType,
             media: ItemMedia(sourceType: .nativeMediaFile, url: "file:///tmp/ListenBack/week.m4a", durationMs: 60_000))
    }

    private func margin(on itemId: String, session: String) -> Interjection {
        Interjection(
            id: "ij-1", itemId: itemId, sessionId: session, targetType: .item, targetId: itemId, createdAt: Date(), roughPercent: 0,
            anchor: Anchor(anchorType: .media, startChar: 0, endChar: 0, anchorBefore: "", anchorAfter: "", mediaTimeMs: 1_000),
            audioPath: nil, audioStatus: "discarded", transcriptionStatus: "transcribed", transcript: "x", cleanedTranscript: nil,
            displayText: "x", status: "active")
    }

    func testPurgeDeletesTheWeekAndItsSessions() throws {
        let store = try SQLiteSessionStore(path: path)
        let item = week()
        try store.saveItem(item)
        try store.saveTranscriptTimeline(SourceTranscriptTimeline(
            id: ListenBackItem.transcriptId(itemId: item.id), itemId: item.id, createdAt: Date(),
            timeline: MediaTimeline(segments: [], chapters: [], durationMs: 60_000)))
        XCTAssertNotNil(try store.loadTranscriptTimeline(itemId: item.id))
        XCTAssertTrue(try store.purgeGeneratedItem(id: item.id))
        XCTAssertNil(try store.loadItemSummary(id: item.id))
        XCTAssertNil(try store.loadTranscriptTimeline(itemId: item.id))
    }

    func testPurgeRefusesAListenersItem() throws {
        let store = try SQLiteSessionStore(path: path)
        let podcast = Item(id: "pod", title: "Planet Money", mediaType: "podcast", text: nil, externalReference: "https://e/x.mp3", status: "ready")
        try store.saveItem(podcast)
        XCTAssertFalse(try store.purgeGeneratedItem(id: "pod"))
        XCTAssertNotNil(try store.loadItemSummary(id: "pod"))
    }

    func testPurgeRefusesAWeekHoldingAMargin() throws {
        let store = try SQLiteSessionStore(path: path)
        let item = week()
        try store.saveItem(item)
        try store.saveInterjection(margin(on: item.id, session: "s"))
        XCTAssertFalse(try store.purgeGeneratedItem(id: item.id))
        XCTAssertEqual(try store.loadInterjections(itemId: item.id).count, 1)
    }

    func testTheWeekIsNeverOfferedToExportOrShortcuts() async throws {
        let store = try SQLiteSessionStore(path: path)
        try store.saveItem(week())
        XCTAssertTrue(try store.loadBatchExportRows().isEmpty)
        let reader = StoreReader(store)
        let choices = try await reader.shortcutItemChoices(startedOnly: false)
        XCTAssertFalse(choices.contains { $0.id.hasPrefix(ListenBackItem.idPrefix) })
    }

    /// The notebook opened from the Margins tab reads under an item's own chapters, not 10-minute spans (#5630).
    func testNotebookHeadingsForAnItemThatIsNotOpen() throws {
        let store = try SQLiteSessionStore(path: path)
        let podcast = Item(id: "pod", title: "Planet Money", mediaType: "podcast", text: nil, externalReference: "https://e/x.mp3",
                           status: "ready", media: ItemMedia(sourceType: .remoteStream, url: "https://e/x.mp3", durationMs: 1_800_000))
        try store.saveItem(podcast)
        try store.saveTranscriptTimeline(SourceTranscriptTimeline(
            id: "transcript-pod", itemId: "pod", createdAt: Date(),
            timeline: MediaTimeline(segments: [MediaTimelineSegment(id: "s0", startMs: 0, endMs: 1_000, text: "Hi")],
                                    chapters: [MediaTimelineChapter(id: "c1", title: "Cold open", startMs: 0, transcriptSegmentId: "s0"),
                                               MediaTimelineChapter(id: "c2", title: "The Middlegarchs", startMs: 900_000, transcriptSegmentId: "s0")],
                                    durationMs: 1_800_000)))
        let headings = try XCTUnwrap(try store.notebookHeadings(itemId: "pod"))
        XCTAssertEqual(headings.unit, .media)
        XCTAssertEqual(headings.chapters.map(\.title), ["Cold open", "The Middlegarchs"])
        let notebook = ItemNotebook.build(unit: .media, chapters: headings.chapters, end: headings.end,
                                          ownMargins: [margin(on: "pod", session: "s")].map { var m = $0; m.anchor.mediaTimeMs = 1_000_000; return m })
        XCTAssertEqual(notebook.sections.first { !$0.entries.isEmpty }?.title, "The Middlegarchs")

        let article = Item(id: "art", title: "An article", mediaType: "text", text: "One.\nTwo.\nThree.", externalReference: nil, status: "ready")
        try store.saveItem(article)
        let text = try XCTUnwrap(try store.notebookHeadings(itemId: "art"))
        XCTAssertEqual(text.unit, .text)
        XCTAssertEqual(text.paragraphStarts.count, 3)
        XCTAssertNil(try store.notebookHeadings(itemId: "gone"))
    }

    /// A text item reads under its own chapters (its stored map's), not 10-paragraph spans (audit on 2e6bc4c, finding 6).
    func testNotebookHeadingsReadATextItemsChapters() throws {
        let store = try SQLiteSessionStore(path: path)
        let text = "Intro.\nOne.\nTwo.\nThree."
        try store.saveItem(Item(id: "art", title: "An article", mediaType: "text", text: text, externalReference: nil, status: "ready"))
        try store.saveListeningMap(ListeningMap(id: "map-art", itemId: "art", overview: "", chapters: [
            Chapter(id: "c1", title: "Opening", startChar: 0, endChar: 7, percent: 0),
            Chapter(id: "c2", title: "The middle", startChar: 7, endChar: text.count, percent: 30),
        ]))
        let headings = try XCTUnwrap(try store.notebookHeadings(itemId: "art"))
        XCTAssertEqual(headings.unit, .text)
        XCTAssertEqual(headings.chapters.map(\.title), ["Opening", "The middle"])
        XCTAssertEqual(headings.chapters.map(\.start), [0, 7])
        XCTAssertEqual(headings.paragraphStarts.count, 4)
    }

    /// A podcast with no chapters reads under its listening map's scenes, the same scenes its own notebook reads when it
    /// is open (`ItemDetailLoader`), not 10-minute spans (audit on 2e6bc4c, finding 6).
    func testNotebookHeadingsReadAPodcastsStoredScenesAsTheItemScreenDoes() throws {
        let fixture = try LibraryFixture.build(.small)
        defer { fixture.remove() }
        let store = try fixture.openStore()
        let id = LibraryFixture.mappedItemId
        let headings = try XCTUnwrap(try store.notebookHeadings(itemId: id))
        let detail = try ItemDetailLoader.load(
            id: id, store: store, snapshotItemId: nil, snapshotSessionId: nil, placementPasses: SharedMarginPlacementPasses())
        XCTAssertEqual(headings.unit, .media)
        XCTAssertFalse(detail.listeningMapScenes.isEmpty, "the fixture's mapped podcast has scenes")
        XCTAssertEqual(headings.scenes, detail.listeningMapScenes.map(ItemNotebook.Heading.init))
        XCTAssertEqual(headings.chapters, detail.mediaChapters.map(ItemNotebook.Heading.init))
    }

    /// The Margin the player's Margins, Export and Share act on while the week is open (#5630 Design): the one being
    /// heard, the first during the opening, and the last at the end (audit on 2e6bc4c, finding 4).
    func testTheWeeksActingMarginFollowsThePlayheadAndIsTheLastAtTheEnd() {
        let episode = ListenBackHistory.Episode(
            itemId: "listen-back-2026-12-02", weekStart: Date(), weekEnd: Date(), madeAt: Date(), marginIds: ["s/a", "s/b", "t/c"],
            fingerprints: [:], weekTotal: 3, sourceCount: 2, durationMs: 300_000, chapterStartsMs: [5_000, 100_000, 200_000])
        XCTAssertEqual(episode.actingMarginId(atMs: 0, ended: false), "s/a", "the opening line acts on the first Margin")
        XCTAssertEqual(episode.actingMarginId(atMs: 120_000, ended: false), "s/b")
        XCTAssertEqual(episode.actingMarginId(atMs: 250_000, ended: false), "t/c")
        XCTAssertEqual(episode.actingMarginId(atMs: 299_500, ended: false), "t/c")
        XCTAssertEqual(episode.actingMarginId(atMs: 120_000, ended: true), "t/c", "at the end: the last Margin's source")
        var empty = episode
        empty.marginIds = []
        XCTAssertNil(empty.actingMarginId(atMs: 0, ended: false))
    }

    /// The audit on 453135c, finding 4: a stale paused week was remade from the top. It is remade from its next Margin on.
    func testAPausedWeekIsRemadeFromItsNextMarginOn() {
        let old = ListenBackHistory.Episode(
            itemId: "listen-back-2026-12-02", weekStart: Date(), weekEnd: Date(), madeAt: Date(),
            marginIds: ["s/a", "s/b", "t/c", "t/d"], fingerprints: [:], weekTotal: 4, sourceCount: 2, durationMs: 400_000,
            chapterStartsMs: [5_000, 100_000, 200_000, 300_000], voiceStartsMs: [10_000, 110_000, 210_000, 310_000])
        XCTAssertEqual(old.remainingMarginIds(pausedAtMs: 105_000), ["s/b", "t/c", "t/d"], "paused in b's lead-in: b is still to hear")
        XCTAssertEqual(old.remainingMarginIds(pausedAtMs: 150_000), ["t/c", "t/d"], "b's own voice had started: on from c")
        XCTAssertEqual(old.remainingMarginIds(pausedAtMs: 350_000), [])
        var noVoices = old
        noVoices.voiceStartsMs = []
        XCTAssertEqual(noVoices.remainingMarginIds(pausedAtMs: 105_000), ["t/c", "t/d"])

        // c was deleted: the remade week has a, b, d, and picks up at d's chapter.
        let remade = ListenBackHistory.Episode(
            itemId: "listen-back-2026-12-02", weekStart: Date(), weekEnd: Date(), madeAt: Date(),
            marginIds: ["s/a", "s/b", "t/d"], fingerprints: [:], weekTotal: 3, sourceCount: 2, durationMs: 300_000,
            chapterStartsMs: [5_000, 100_000, 200_000])
        XCTAssertEqual(remade.resumeStartMs(remaining: ["t/c", "t/d"]), 200_000)
        XCTAssertEqual(remade.marginNumber(atMs: 200_000), 3, "the card reads Paused · Margin 3 of 3")
        XCTAssertNil(remade.resumeStartMs(remaining: ["t/c"]), "nothing left to hear: it starts as a new week")
        XCTAssertNil(remade.resumeStartMs(remaining: []))
    }

    /// The audits on c9a17c7 and ee9e97a: the card said "Paused · Margin k of n" while ▶ remade the week from its top.
    /// Card and make now ask one question; it answers nil whenever the remake starts from the top.
    func testARemakePicksUpOnlyInTheSameWeekWithAMarginStillToHear() {
        let monday = Date(timeIntervalSince1970: 1_800_000_000)
        var old = ListenBackHistory.Episode(
            itemId: "listen-back-2026-12-02", weekStart: monday, weekEnd: monday, madeAt: monday,
            marginIds: ["s/a", "s/b", "t/c", "t/d"], fingerprints: [:], weekTotal: 4, sourceCount: 2, durationMs: 400_000,
            chapterStartsMs: [5_000, 100_000, 200_000, 300_000], voiceStartsMs: [10_000, 110_000, 210_000, 310_000])
        XCTAssertNil(old.resumeIndex(inRemakeFor: monday, marginIds: ["s/a", "s/b", "t/d"]), "not paused: from the top")
        old.pausedAtMs = 150_000 // b's voice had started: c and d still to hear
        XCTAssertEqual(old.resumeIndex(inRemakeFor: monday, marginIds: ["s/a", "s/b", "t/d"]), 2, "c deleted: picks up at d, Margin 3")
        XCTAssertEqual(old.resumeIndex(inRemakeFor: monday, marginIds: ["s/a", "s/b", "t/c", "t/d"]), 2)
        XCTAssertNil(old.resumeIndex(inRemakeFor: monday.addingTimeInterval(86_400), marginIds: ["s/a", "s/b", "t/d"]),
                     "remade on a later day: another week, from the top")
        XCTAssertNil(old.resumeIndex(inRemakeFor: monday, marginIds: ["s/a", "s/b"]), "everything still to hear is gone")
        old.pausedAtMs = 350_000 // in d's voice: nothing left to hear
        XCTAssertNil(old.resumeIndex(inRemakeFor: monday, marginIds: ["s/a", "t/c", "t/d"]))
        old.pausedAtMs = 150_000
        old.heardAt = monday
        XCTAssertNil(old.resumeIndex(inRemakeFor: monday, marginIds: ["t/c", "t/d"]), "a heard week plays again from the top")
    }

    /// The audit on bf1e0e2: the Now pane named a lead-in for a Margin that has none. The week keeps which Margins
    /// play bare, and a history saved before it did still reads.
    func testTheWeekKeepsWhichMarginsHaveNoLeadInAndAnOlderHistoryStillReads() throws {
        var episode = ListenBackHistory.Episode(
            itemId: "listen-back-2026-12-02", weekStart: Date(timeIntervalSince1970: 0), weekEnd: Date(timeIntervalSince1970: 0),
            madeAt: Date(timeIntervalSince1970: 0), marginIds: ["s/a", "s/b"], fingerprints: [:], weekTotal: 2, sourceCount: 1,
            durationMs: 60_000, noLeadInMarginIds: ["s/b"])
        XCTAssertFalse(episode.hasNoLeadIn("s/a"))
        XCTAssertTrue(episode.hasNoLeadIn("s/b"))

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        episode.noLeadInMarginIds = nil
        try ListenBackHistory(episode: episode).save(to: folder)
        let file = folder.appendingPathComponent(ListenBackHistory.fileName)
        let text = try String(contentsOf: file, encoding: .utf8)
        XCTAssertFalse(text.contains("noLeadInMarginIds"), "an older history has no such key")
        let read = ListenBackHistory.load(from: folder).episode
        XCTAssertEqual(read?.marginIds, ["s/a", "s/b"], "it still reads")
        XCTAssertEqual(read?.hasNoLeadIn("s/b"), false)
    }
}
