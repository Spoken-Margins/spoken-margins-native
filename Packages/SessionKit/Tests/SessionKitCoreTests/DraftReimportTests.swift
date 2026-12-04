import Foundation
import XCTest
@testable import SessionKit
import SessionKitPersistence

/// #5523: a revised Markdown file shared through the share sheet wrote over the item it had shared before, and the old
/// draft's Margins were left pointing into the new text. Run on a real SQLite file through the engine's share import,
/// the path the share drain takes.
final class DraftReimportTests: XCTestCase {
    private var paths: [String] = []

    override func tearDown() {
        for path in paths { try? FileManager.default.removeItem(atPath: path) }
        paths = []
        super.tearDown()
    }

    static let draftA = """
    # The Long Way Round

    We left the harbour before dawn, when the water was still black and the gulls were quiet. Nobody spoke for the first hour.

    The coast road climbs past the old lighthouse and the shuttered hotel. From the top you can see the whole bay at once.

    By noon we had reached the village, where the baker remembered my mother and gave us bread for nothing.

    The way back took twice as long, because we stopped at every bend to look at the sea.
    """

    /// A light edit: one sentence reworded, one added. Most five-word runs survive.
    static let draftB = """
    # The Long Way Round

    We left the harbour before dawn, when the water was still black and the gulls were quiet. Nobody spoke for the first hour.

    The coast road winds up past the lighthouse, which has been dark for twenty years, and the shuttered hotel. From the top you can see the whole bay at once.

    By noon we had reached the village, where the baker remembered my mother and gave us bread for nothing.

    The way back took twice as long, because we stopped at every bend to look at the sea. I would go again tomorrow.
    """

    /// The same title, but a different piece altogether.
    static let unrelated = """
    # The Long Way Round

    A guide to slow cycling routes in the north: what to pack, where to sleep and which passes close in winter.

    Start with a bike that fits and tyres wide enough for gravel. Carry two spare tubes and a pump that works.
    """

    func shareHandoff(_ text: String, fileName: String = "the-long-way-round.md") -> BrowserTextHandoff {
        BrowserTextHandoff(
            captureMode: .markdownFile,
            source: BrowserTextSource(url: "shared-file://share-sheet/\(fileName)", title: (fileName as NSString).deletingPathExtension),
            text: text,
            contentFormat: .markdown
        )
    }

    // MARK: The repro

    /// The share-sheet route, three Margins (one recorded), then a revised copy. Before the fix the second share saved
    /// over the first item: its text became draft B's and its Margins pointed into it.
    func testSharingARevisedFileKeepsTheOriginalItemAndItsMargins() throws {
        let path = makePath()
        let (store, engine) = try makeEngine(path: path)
        let first = try engine.importBrowserTextInBackground(shareHandoff(Self.draftA))
        let originalText = try XCTUnwrap(store.loadItem(id: first.id).text)
        let margins = try addMargins(to: first, text: originalText, store: store)

        let second = try engine.importBrowserTextInBackground(shareHandoff(Self.draftB))

        XCTAssertNotEqual(second.id, first.id, "the revised file became the same item")
        let reopened = try SQLiteSessionStore(path: path)
        XCTAssertEqual(try reopened.loadItem(id: first.id).text, originalText, "the first draft's text was written over")
        XCTAssertEqual(try reopened.loadItem(id: second.id).text?.contains("I would go again tomorrow."), true)
        XCTAssertEqual(
            try reopened.loadInterjections(itemId: first.id).sorted { $0.id < $1.id }, margins.sorted { $0.id < $1.id },
            "the first draft's Margins changed: ids, anchors and the recording's path must stay")
        XCTAssertEqual(try reopened.loadInterjections(itemId: second.id), [], "the new draft starts with no Margins")
    }

    /// The same as above through the off-main import, which the Safari extension's own path takes.
    @MainActor
    func testTheOffMainImportKeepsTheOriginalToo() async throws {
        let path = makePath()
        let (store, engine) = try makeEngine(path: path)
        let first = try await engine.importBrowserTextInBackgroundOffMain(shareHandoff(Self.draftA))
        let originalText = try XCTUnwrap(store.loadItem(id: first.id).text)
        let second = try await engine.importBrowserTextInBackgroundOffMain(shareHandoff(Self.draftB))
        XCTAssertNotEqual(second.id, first.id)
        XCTAssertEqual(try store.loadItem(id: first.id).text, originalText)
        XCTAssertEqual(try store.loadDraftLinks().map(\.previousItemId), [first.id])
    }

    // MARK: Outcomes and links

    func testARevisedFileIsLinkedAsTheNextDraft() throws {
        let path = makePath()
        let (store, engine) = try makeEngine(path: path)
        let first = try engine.importBrowserTextInBackgroundWithOutcome(shareHandoff(Self.draftA))
        XCTAssertEqual(first.outcome, .added)

        let second = try engine.importBrowserTextInBackgroundWithOutcome(shareHandoff(Self.draftB))

        XCTAssertEqual(second.outcome, .newDraft(number: 2, previousItemId: first.item.id))
        let reopened = try SQLiteSessionStore(path: path) // the link survives a relaunch
        let links = try reopened.loadDraftLinks()
        XCTAssertEqual(links.count, 1)
        XCTAssertEqual(links.first?.itemId, second.item.id)
        XCTAssertEqual(links.first?.previousItemId, first.item.id)
        XCTAssertEqual(links.first?.state, .linked)
        XCTAssertEqual(links.first?.decidedBy, .match)

        let rows = LibraryRowBuilder.rows(from: try LibraryReadSnapshot.read(store: reopened), context: .init(hasAcceptedCurrentTerms: true, hasSupertonicVoice: false))
        let firstRow = try XCTUnwrap(rows.first { $0.id == first.item.id })
        let secondRow = try XCTUnwrap(rows.first { $0.id == second.item.id })
        XCTAssertEqual(firstRow.draftNumber, 1)
        XCTAssertEqual(secondRow.draftNumber, 2)
        XCTAssertTrue(firstRow.isOlderDraft)
        XCTAssertFalse(secondRow.isOlderDraft)
        XCTAssertEqual(secondRow.mediaSymbol, "doc.on.doc")
        let listed = LibraryQueryEngine.visibleLibraryItems(rows, query: LibraryQuery(listeningState: .all))
        XCTAssertEqual(listed.map(\.id), [second.item.id], "the Library lists one row for the document")
        var search = LibraryQuery(listeningState: .all)
        search.query = "long way"
        XCTAssertEqual(Set(LibraryQueryEngine.visibleLibraryItems(rows, query: search).map(\.id)), [first.item.id, second.item.id],
                       "a search finds both drafts")
    }

    func testTheSameFileSharedAgainIsAlreadyHereAndMakesNothing() throws {
        let (store, engine) = try makeEngine(path: makePath())
        let first = try engine.importBrowserTextInBackgroundWithOutcome(shareHandoff(Self.draftA))
        // Whitespace and quotes differ; the words don't.
        let again = try engine.importBrowserTextInBackgroundWithOutcome(
            shareHandoff(Self.draftA.replacingOccurrences(of: "  ", with: " ") + "\n\n", fileName: "copy of it.md"))
        XCTAssertEqual(again.outcome, .alreadyHere)
        XCTAssertEqual(again.item.id, first.item.id)
        XCTAssertEqual(try store.listItems(includeDeleted: true).count, 1)
        XCTAssertEqual(try store.loadDraftLinks(), [])
    }

    func testTheSameTextBringsADeletedCopyBack() throws {
        let (store, engine) = try makeEngine(path: makePath())
        var first = try engine.importBrowserTextInBackground(shareHandoff(Self.draftA))
        first.deletedAt = Date()
        try store.saveItem(first)
        let again = try engine.importBrowserTextInBackgroundWithOutcome(shareHandoff(Self.draftA))
        XCTAssertEqual(again.outcome, .alreadyHere)
        XCTAssertNil(try store.loadItem(id: first.id).deletedAt, "Recently Deleted kept it")
    }

    func testTheSameShareDrainedTwiceIsOneItem() throws {
        let (store, engine) = try makeEngine(path: makePath())
        let handoff = shareHandoff(Self.draftA)
        let one = try engine.importBrowserTextInBackground(handoff)
        let two = try engine.importBrowserTextInBackground(handoff)
        XCTAssertEqual(one.id, two.id)
        XCTAssertEqual(try store.listItems(includeDeleted: true).count, 1)
    }

    func testAnUnrelatedDocumentWithTheSameTitleIsAskedAbout() throws {
        let (store, engine) = try makeEngine(path: makePath())
        let first = try engine.importBrowserTextInBackgroundWithOutcome(shareHandoff(Self.draftA))
        let other = try engine.importBrowserTextInBackgroundWithOutcome(shareHandoff(Self.unrelated))
        guard case .asked(let about, _) = other.outcome else { return XCTFail("expected a question, got \(other.outcome)") }
        XCTAssertEqual(about, first.item.id)
        XCTAssertNotEqual(other.item.id, first.item.id)
        XCTAssertEqual(try store.loadDraftLinks().first?.state, .asked)
        let rows = LibraryRowBuilder.rows(from: try LibraryReadSnapshot.read(store: store), context: .init(hasAcceptedCurrentTerms: true, hasSupertonicVoice: false))
        XCTAssertEqual(rows.first { $0.id == other.item.id }?.draftAsked, true)
        XCTAssertEqual(rows.first { $0.id == other.item.id }?.draftNumber, nil, "an asked document is its own")
        XCTAssertEqual(rows.filter { !$0.isOlderDraft }.count, 2, "both stay in the Library")
    }

    func testAThirdDraftFollowsTheSecond() throws {
        let (store, engine) = try makeEngine(path: makePath())
        let a = try engine.importBrowserTextInBackground(shareHandoff(Self.draftA))
        let b = try engine.importBrowserTextInBackground(shareHandoff(Self.draftB))
        let c = try engine.importBrowserTextInBackgroundWithOutcome(shareHandoff(Self.draftB + "\n\nOne more line at the end."))
        XCTAssertEqual(c.outcome, .newDraft(number: 3, previousItemId: b.id))
        let chains = DraftChains(links: try store.loadDraftLinks(), items: try store.listItems(includeDeleted: true))
        XCTAssertEqual(chains.drafts(of: a.id).map(\.id), [a.id, b.id, c.item.id])
    }

    /// The owner's item: written over in place by an earlier build, so it sits under the old id with no digest. A later
    /// revision of it links to it, and the same words again find it.
    func testAnItemWrittenOverBeforeTheFixIsStillFound() throws {
        let (store, engine) = try makeEngine(path: makePath())
        let legacy = Item(
            id: "item-browser-the-long-way-round-shared-file-share-sheet-t", title: "The Long Way Round", mediaType: "text",
            text: try ObsidianMarkdownParser.parse(fileName: "x", contents: Self.draftA, fallbackTitle: "x", sourceURL: nil).text,
            externalReference: "shared-file://share-sheet/the-long-way-round.md", status: "ready",
            externalReferenceType: "file", createdAt: Date(timeIntervalSince1970: 100))
        try store.saveItem(legacy)
        XCTAssertEqual(try engine.importBrowserTextInBackgroundWithOutcome(shareHandoff(Self.draftA)).outcome, .alreadyHere)
        let revised = try engine.importBrowserTextInBackgroundWithOutcome(shareHandoff(Self.draftB))
        XCTAssertEqual(revised.outcome, .newDraft(number: 2, previousItemId: legacy.id))
        let after = try store.loadItem(id: legacy.id)
        XCTAssertEqual(after.text, legacy.text, "the old item's text is not touched")
        XCTAssertEqual(after.id, legacy.id)
    }

    func testWebPagesKeepTheirOwnPath() throws {
        let (store, engine) = try makeEngine(path: makePath())
        let page = BrowserTextHandoff(
            captureMode: .readablePage, source: BrowserTextSource(url: "https://example.com/long-way", title: "The Long Way Round"),
            text: Self.draftA, contentFormat: .markdown)
        let item = try engine.importBrowserTextInBackgroundWithOutcome(page)
        XCTAssertEqual(item.outcome, .added)
        XCTAssertFalse(item.item.id.hasSuffix("-\(DraftMatch.shortDigest(item.item.text ?? ""))"))
        XCTAssertEqual(try store.loadDraftLinks(), [])
    }

    // MARK: The item screen's detail

    func testTheItemDetailsSayWhichDraftAndWhatWasRevised() throws {
        let (store, engine) = try makeEngine(path: makePath())
        let first = try engine.importBrowserTextInBackground(shareHandoff(Self.draftA))
        _ = try addMargins(to: first, text: try XCTUnwrap(store.loadItem(id: first.id).text), store: store)
        let second = try engine.importBrowserTextInBackground(shareHandoff(Self.draftB))

        let newer = try ItemDetailLoader.load(id: second.id, store: store, snapshotItemId: nil, snapshotSessionId: nil,
                                              placementPasses: SharedMarginPlacementPasses()).drafts
        XCTAssertEqual(newer.draftLine, "Draft 2 of 2")
        XCTAssertEqual(newer.rows.map(\.id), [second.id, first.id], "newest first")
        XCTAssertEqual(newer.rows.map(\.ownMarginCount), [0, 3])
        XCTAssertEqual(newer.earlierMargins, [.init(id: first.id, number: 1, marginCount: 3, revisedCount: 1)])
        XCTAssertEqual(newer.earlierMargins.first?.spoken, "3 Margins on draft 1, 1 on passages this draft revised")
        XCTAssertEqual(newer.placements, [:], "a new draft's text was never written over")

        let older = try ItemDetailLoader.load(id: first.id, store: store, snapshotItemId: nil, snapshotSessionId: nil,
                                              placementPasses: SharedMarginPlacementPasses()).drafts
        XCTAssertEqual(older.draftLine, "Draft 1 of 2")
        XCTAssertEqual(older.revisedInByMarginId, ["m1": 2], "only the coast road sentence was reworded")
        XCTAssertEqual(older.earlierMargins, [])
    }

    func testAnAskedItemsDetailsHoldTheQuestion() throws {
        let (store, engine) = try makeEngine(path: makePath())
        let first = try engine.importBrowserTextInBackground(shareHandoff(Self.draftA))
        let other = try engine.importBrowserTextInBackground(shareHandoff(Self.unrelated))
        let detail = try ItemDetailLoader.load(id: other.id, store: store, snapshotItemId: nil, snapshotSessionId: nil,
                                               placementPasses: SharedMarginPlacementPasses()).drafts
        XCTAssertEqual(detail.question?.otherId, first.id)
        XCTAssertEqual(detail.question?.wouldBeNumber, 2)
        XCTAssertFalse(detail.showsDraftLine)
    }

    func testAnItemWithNoDraftsHasAnEmptyDraftDetail() throws {
        let (store, engine) = try makeEngine(path: makePath())
        let page = try engine.importBrowserTextInBackground(BrowserTextHandoff(
            captureMode: .readablePage, source: BrowserTextSource(url: "https://example.com/a", title: "A"),
            text: Self.draftA, contentFormat: .markdown))
        let detail = try ItemDetailLoader.load(id: page.id, store: store, snapshotItemId: nil, snapshotSessionId: nil,
                                               placementPasses: SharedMarginPlacementPasses()).drafts
        XCTAssertEqual(detail, DraftDetail())
    }

    // MARK: Keep separate

    func testKeepSeparateUnlinksTheDraftAndRenumbers() throws {
        let (store, engine) = try makeEngine(path: makePath())
        let a = try engine.importBrowserTextInBackground(shareHandoff(Self.draftA))
        let b = try engine.importBrowserTextInBackground(shareHandoff(Self.draftB))
        let c = try engine.importBrowserTextInBackground(shareHandoff(Self.draftB + "\n\nOne more line at the end."))
        for link in DraftLinkEdit.separate(b.id, links: try store.loadDraftLinks()) { try store.saveDraftLink(link) }
        let chains = DraftChains(links: try store.loadDraftLinks(), items: try store.listItems(includeDeleted: true))
        XCTAssertEqual(chains.drafts(of: a.id).map(\.id), [a.id, c.id], "the third draft now follows the first")
        XCTAssertEqual(chains.number(of: c.id), 2)
        XCTAssertNil(chains.number(of: b.id), "the separated draft is its own document")
        XCTAssertEqual(try store.listItems(includeDeleted: true).count, 3, "nothing is deleted")
    }

    func testDeletingAMiddleDraftForGoodRenumbersTheChain() throws {
        let (store, engine) = try makeEngine(path: makePath())
        let a = try engine.importBrowserTextInBackground(shareHandoff(Self.draftA))
        let b = try engine.importBrowserTextInBackground(shareHandoff(Self.draftB))
        let c = try engine.importBrowserTextInBackground(shareHandoff(Self.draftB + "\n\nOne more line at the end."))
        try store.deleteItem(id: b.id)
        let chains = DraftChains(links: try store.loadDraftLinks(), items: try store.listItems(includeDeleted: true))
        XCTAssertEqual(chains.drafts(of: c.id).map(\.id), [a.id, c.id])
        XCTAssertEqual(chains.number(of: c.id), 2)
    }

    /// The owner's item, written over before the fix: a Margin whose passage moved plays at its new place, and one whose
    /// passage is gone has no moment to go to. Before, both played at their stored offsets, inside other sentences. The
    /// engine checks as it plays, so every tap that plays a Margin (item screen, Margins tab, reading view, Skim) is held.
    func testAWrittenOverItemPlaysAMovedMarginAtItsNewPlaceAndRefusesAMissingOne() throws {
        let (store, engine) = try makeEngine(path: makePath())
        let text = "A new opening paragraph was put in front of everything else here, and it runs on for a good while longer."
            + "\n\nThe coast road climbs past the old lighthouse and the shuttered hotel. From the top you can see the whole bay."
        let item = Item(
            id: "item-written-over", title: "The Long Way Round", mediaType: "text", text: text,
            externalReference: "shared-file://share-sheet/the-long-way-round.md", status: "ready",
            externalReferenceType: "file", createdAt: Date(timeIntervalSince1970: 100))
        try store.saveItem(item)
        let session = Session(
            id: "session-written-over", itemId: item.id, status: "in_progress", phase: .itemPlayback,
            currentTargetType: .itemTextTTS, currentTargetId: item.id, position: Position(), completionPercent: 0, playbackRate: 1)
        try store.saveSession(session)
        func margin(_ id: String, at start: Int, after: String) -> Interjection {
            Interjection(
                id: id, itemId: item.id, sessionId: session.id, targetType: .item, targetId: item.id,
                createdAt: Date(timeIntervalSince1970: 1), roughPercent: 0,
                anchor: Anchor(anchorType: .text, startChar: start, endChar: start + 12, anchorBefore: "", anchorAfter: after),
                audioPath: nil, audioStatus: "none", transcriptionStatus: "transcribed", transcript: "Note", cleanedTranscript: nil,
                displayText: "Note", status: "active")
        }
        let moved = margin("moved", at: 0, after: "The coast road climbs past the old lighthouse and the shuttered hotel. From the top")
        let missing = margin("missing", at: 30, after: "Nobody spoke for the first hour, and then everybody spoke at once.")
        try store.saveInterjection(moved)
        try store.saveInterjection(missing)
        let newPlace = text.distance(from: text.startIndex, to: text.range(of: "The coast road")!.lowerBound)

        _ = try engine.playInterjectionAnchor(moved)
        XCTAssertEqual(try store.loadSession(id: session.id)?.position.charOffset, newPlace, "a moved passage plays at its new place")
        XCTAssertEqual(try store.loadInterjections(sessionId: session.id).first { $0.id == "moved" }?.anchor.startChar, 0,
                       "the stored anchor is never rewritten")

        XCTAssertThrowsError(try engine.playInterjectionAnchor(missing)) { error in
            XCTAssertEqual(error as? MarginPlaceError, .passageMissing)
        }
    }

    /// The Timeline, Skim and the playback screen place Margins through the item's draft detail: a missing one is left
    /// out and a moved one's copy is at its new place.
    func testPlacedForPositionsDropsMissingAndMovesMoved() {
        var drafts = DraftDetail()
        let anchor = Anchor(anchorType: .text, startChar: 10, endChar: 22, anchorBefore: "", anchorAfter: "x")
        func margin(_ id: String) -> Interjection {
            Interjection(
                id: id, itemId: "i", sessionId: "s", targetType: .item, targetId: "i", createdAt: Date(timeIntervalSince1970: 1),
                roughPercent: 0, anchor: anchor, audioPath: nil, audioStatus: "none", transcriptionStatus: "transcribed",
                transcript: "", cleanedTranscript: nil, displayText: "", status: "active")
        }
        let margins = [margin("placed"), margin("moved"), margin("missing")]
        XCTAssertEqual(drafts.placedForPositions(margins), margins, "no placements: unchanged")
        drafts.placements = ["moved": .moved(offset: 100), "missing": .missing]
        let placed = drafts.placedForPositions(margins)
        XCTAssertEqual(placed.map(\.id), ["placed", "moved"])
        XCTAssertEqual(placed[1].anchor.startChar, 100)
        XCTAssertEqual(placed[1].anchor.endChar, 112)
        XCTAssertEqual(placed[0].anchor.startChar, 10)
        drafts.textCharacterCount = 200
        XCTAssertEqual(drafts.placed(margins[1]).roughPercent, 50, "a moved Margin's percent is its new place's")
        XCTAssertEqual(drafts.placed(margins[0]), margins[0])
    }

    // MARK: Helpers

    private func addMargins(to item: Item, text: String, store: SQLiteSessionStore) throws -> [Interjection] {
        let session = Session(
            id: "session-\(item.id)", itemId: item.id, status: "in_progress", phase: .itemPlayback, currentTargetType: .itemTextTTS,
            currentTargetId: item.id, position: Position(), completionPercent: 0, playbackRate: 1)
        try store.saveSession(session)
        let starts = ["Nobody spoke", "The coast road", "The way back"].map { phrase in
            text.distance(from: text.startIndex, to: text.range(of: phrase)!.lowerBound)
        }
        let margins = starts.enumerated().map { index, start in
            Interjection(
                id: "m\(index)", itemId: item.id, sessionId: session.id, targetType: .item, targetId: item.id,
                createdAt: Date(timeIntervalSince1970: Double(index)), roughPercent: 10 * index,
                anchor: Anchor(anchorType: .text, startChar: start, endChar: start + 12, anchorBefore: "before",
                               anchorAfter: String(text.dropFirst(start).prefix(60))),
                audioPath: index == 0 ? "interjections/m0.m4a" : nil, audioStatus: index == 0 ? "saved" : "none",
                transcriptionStatus: "transcribed", transcript: "Note \(index)", cleanedTranscript: nil,
                displayText: "Note \(index)", status: "active")
        }
        for margin in margins { try store.saveInterjection(margin) }
        return margins
    }

    private func makePath() -> String {
        let path = FileManager.default.temporaryDirectory.appending(path: "sessionkit-drafts-\(UUID().uuidString).sqlite").path
        paths.append(path)
        return path
    }

    private func makeEngine(path: String) throws -> (SQLiteSessionStore, SessionEngine) {
        let store = try SQLiteSessionStore(path: path)
        let engine = SessionEngine(
            profile: .init(id: "import", displayName: "Import", capabilities: ["sync": ["canonical_persistence"]]),
            repository: store
        )
        return (store, engine)
    }
}
