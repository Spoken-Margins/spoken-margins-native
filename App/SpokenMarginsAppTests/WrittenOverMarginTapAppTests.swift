import XCTest
import SessionKit
import SessionKitAudio
import SessionKitPersistence
@testable import SpokenMarginsApp

/// #5523, audit on 873e4b0: on a text written over before the fix, a Margin whose passage is gone has no moment. The item
/// screen's "Skip to your Margins", the Next Margin pill and the Margins tab must never start on one, and a Margins tab row
/// or details for it open its details rather than the engine's refusal.
@MainActor
final class WrittenOverMarginTapAppTests: XCTestCase {
    private var priorTermsVersion: Any?
    private var priorTermsDate: Any?
    private var root: URL!

    private static let text = "A new opening paragraph was put in front of everything else here, and it runs on for a good while longer."
        + "\n\nThe coast road climbs past the old lighthouse and the shuttered hotel. From the top you can see the whole bay."

    override func setUpWithError() throws {
        try super.setUpWithError()
        priorTermsVersion = UserDefaults.standard.object(forKey: SpokenMarginsTerms.acceptanceVersionKey)
        priorTermsDate = UserDefaults.standard.object(forKey: SpokenMarginsTerms.acceptanceDateKey)
        SpokenMarginsTerms.recordAcceptance()
        root = FileManager.default.temporaryDirectory.appending(path: "written-over-tap-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
        for (value, key) in [(priorTermsVersion, SpokenMarginsTerms.acceptanceVersionKey), (priorTermsDate, SpokenMarginsTerms.acceptanceDateKey)] {
            if let value { UserDefaults.standard.set(value, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
        }
        try super.tearDownWithError()
    }

    private final class StubRecorder: RecordingClient {
        func beginRecording() throws {}
        func finishRecording(audioRef: String?) throws -> String { "" }
        func cancelRecording() throws {}
    }

    private struct Fixture {
        let model: Gate1AppModel
        let missing: MarginRow
        let placed: MarginRow
    }

    /// The owner's shape: a share-sheet text written over, one written Margin whose passage is gone (first in the text's
    /// order) and one whose passage is still at its place. A second text to have open instead.
    private func fixture() throws -> Fixture {
        let databaseURL = root.appending(path: "library.sqlite")
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient(), recordingClient: StubRecorder(), databaseURLOverride: databaseURL)
        model.resetAndSeed()
        let store = try SQLiteSessionStore(path: databaseURL.path)
        let item = Item(
            id: "written-over", title: "The Long Way Round", mediaType: "text", text: Self.text,
            externalReference: "shared-file://share-sheet/the-long-way-round.md", status: "ready",
            externalReferenceType: "file", createdAt: Date(timeIntervalSince1970: 100))
        try store.saveItem(item)
        try store.saveItem(Item(
            id: "other-text", title: "Another text", mediaType: "text", text: "Something else entirely, to have open instead.",
            externalReference: "local", status: "ready"))
        let session = Session(
            id: "written-over-session", itemId: item.id, status: "in_progress", phase: .itemPlayback,
            currentTargetType: .itemTextTTS, currentTargetId: item.id, position: Position(), completionPercent: 0, playbackRate: 1)
        try store.saveSession(session)
        func margin(_ id: String, at start: Int, percent: Int, after: String) -> Interjection {
            Interjection(
                id: id, itemId: item.id, sessionId: session.id, targetType: .item, targetId: item.id,
                createdAt: Date(timeIntervalSince1970: 1), roughPercent: percent,
                anchor: Anchor(anchorType: .text, startChar: start, endChar: start + 12, anchorBefore: "", anchorAfter: after),
                audioPath: nil, audioStatus: "none", transcriptionStatus: "transcribed", transcript: "Note \(id)",
                cleanedTranscript: nil, displayText: "Note \(id)", status: "active")
        }
        let placeNow = Self.text.distance(from: Self.text.startIndex, to: Self.text.range(of: "The coast road")!.lowerBound)
        let missing = margin("missing", at: 30, percent: 10, after: "Nobody spoke for the first hour, and then everybody spoke at once.")
        let placed = margin("placed", at: placeNow, percent: 60, after: "The coast road climbs past the old lighthouse and the shuttered hotel. From the top")
        try store.saveInterjection(missing)
        try store.saveInterjection(placed)
        model.refreshMarginRows()
        return Fixture(
            model: model,
            missing: MarginRow(interjection: missing, itemTitle: item.title, sessionDate: nil),
            placed: MarginRow(interjection: placed, itemTitle: item.title, sessionDate: nil))
    }

    private func tapLines(_ model: Gate1AppModel) -> [String] {
        model.playbackEventRecording.events.filter { $0.kind == "margin.tap" }.map {
            [$0.fields["origin"], $0.fields["outcome"], $0.fields["reason"]].compactMap { $0 }.joined(separator: "/")
        }
    }

    private func open(_ model: Gate1AppModel, _ itemId: String) async throws {
        model.openItem(id: itemId)
        await model.settleItemOpen()
        try await pollUntil { model.selectedItem.id == itemId }
    }

    /// Finding 1: the item screen's own Margins source read no placements, so "Skip to your Margins" counted the missing
    /// Margin and started on it, and the engine refused it.
    func testTheOpenItemsMarginsLeaveAMissingPassageOutOfSkipAndNextMargin() async throws {
        let fixture = try fixture()
        let model = fixture.model
        defer { model.endMarginMoment(); model.pause() }
        try await open(model, "written-over")
        try await pollUntil { model.marginRows.filter { $0.interjection.itemId == "written-over" }.count == 2 }
        XCTAssertEqual(model.selectedItem.drafts.placement(of: "missing"), .missing, "the item's detail found the passage gone")

        let source = MarginsTabSource(model: model)
        XCTAssertEqual(source.ownVoicedRows.map(\.interjection.id), ["placed"], "Skip to your Margins counts only the placed one")
        XCTAssertFalse(source.countedRows.contains { source.ownRow($0)?.interjection.id == "missing" },
                       "Next Margin never goes to a missing passage")
        source.start(.own, model: model)
        await model.settleItemOpen()
        XCTAssertFalse(tapLines(model).contains { $0.hasSuffix("passage_missing") || $0.hasSuffix("play_failed") },
                       "the listen starts on the placed Margin: \(tapLines(model))")
        XCTAssertEqual(tapLines(model), ["own/started"])
    }

    /// Finding 2: a Margins tab row of an item that isn't open played the missing Margin and showed the engine's refusal.
    /// The tap reads the item, and the row opens the Margin's details instead.
    func testAMissingPassagesRowOfAnotherItemOpensItsDetails() async throws {
        let fixture = try fixture()
        let model = fixture.model
        defer { model.endMarginMoment(); model.pause() }
        try await open(model, "other-text")
        var opened = 0
        MarginMomentTap.start(fixture.missing, model: model) { opened += 1 }
        await model.settleItemOpen()
        XCTAssertEqual(opened, 1, "the row opens the Margin's details")
        XCTAssertNil(model.lastError, "no refusal banner")
        XCTAssertNil(model.marginMoment)
        XCTAssertEqual(model.selectedItem.id, "other-text", "the open item stays")
        XCTAssertEqual(tapLines(model), ["own/refused/passage_missing"])
    }

    /// A caller with no details to open says why, rather than starting the engine.
    func testAMissingPassageWithNoDetailsToOpenSaysWhy() async throws {
        let fixture = try fixture()
        let model = fixture.model
        defer { model.endMarginMoment(); model.pause() }
        try await open(model, "other-text")
        MarginMomentTap.start(fixture.missing, model: model)
        await model.settleItemOpen()
        XCTAssertNotNil(model.lastError)
        XCTAssertEqual(tapLines(model), ["own/refused/passage_missing"])
    }

    /// Finding 2: Margin details opened on an item that isn't open read the same placement, so they hide "Go to this
    /// moment" for a missing passage and keep it for a placed one.
    func testMarginDetailsReadAnotherItemsPlacement() async throws {
        let fixture = try fixture()
        let model = fixture.model
        try await open(model, "other-text")
        let missing = await model.marginPlacement(of: fixture.missing.interjection)
        let placed = await model.marginPlacement(of: fixture.placed.interjection)
        XCTAssertEqual(missing, .missing)
        XCTAssertEqual(placed, .placed)
        XCTAssertFalse(MarginPlacePresentation.offersGoToMoment(fixture.missing.interjection, placement: missing))
        XCTAssertTrue(MarginPlacePresentation.offersGoToMoment(fixture.placed.interjection, placement: placed))
    }
}
