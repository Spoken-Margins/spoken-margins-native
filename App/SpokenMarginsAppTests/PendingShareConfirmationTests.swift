import XCTest
import SessionKit
@testable import SpokenMarginsApp

/// #828: Safari shares imported at launch or foreground end with the same "Added <title> to Library."
/// confirmation as other adds. One share offers Play now when nothing is in Now Playing; several share one
/// message with no button. Nothing plays by itself.
@MainActor
final class PendingShareConfirmationTests: XCTestCase {
    private var temporaryDirectories: [URL] = []

    override func tearDownWithError() throws {
        for directory in temporaryDirectories {
            try? FileManager.default.removeItem(at: directory)
        }
        temporaryDirectories.removeAll()
        try super.tearDownWithError()
    }

    func testOneShareWithNothingPlayingOffersPlayNowAndOnlyTheTapPlays() async throws {
        let model = try makeModel(sharing: ["One Shared Page"])

        model.importPendingSourceLinkHandoffs()
        try await waitFor("the confirmation") { model.feedbackEvent != nil }

        let event = try XCTUnwrap(model.feedbackEvent)
        XCTAssertEqual(event.message, "Added One Shared Page to Library.")
        let action = try XCTUnwrap(event.action, "Play now must be offered when Now Playing is empty")
        XCTAssertEqual(action.title, "Play now")
        XCTAssertNil(model.snapshot.sessionId, "A share never autoplays")

        action.perform()
        let added = try XCTUnwrap(model.libraryItems.first { $0.title == "One Shared Page" })
        XCTAssertEqual(model.snapshot.itemId, added.id)
        XCTAssertEqual(model.screen, .playback)
    }

    func testSeveralSharesGetOneMessageWithNoPlayNow() async throws {
        let model = try makeModel(sharing: ["Share A", "Share B", "Share C"])

        model.importPendingSourceLinkHandoffs()
        try await waitFor("the confirmation") { model.feedbackEvent != nil }

        let event = try XCTUnwrap(model.feedbackEvent)
        XCTAssertEqual(event.message, "Added 3 to Library.")
        XCTAssertNil(event.action)
        XCTAssertNil(model.snapshot.sessionId, "Shares never autoplay")
        for title in ["Share A", "Share B", "Share C"] {
            XCTAssertTrue(model.libraryItems.contains { $0.title == title }, title)
        }
    }

    func testSharesDuringPlaybackLeaveNowPlayingAloneAndOfferNoPlayNow() async throws {
        let model = try makeModel(sharing: ["During One"])
        let activeItemID = try XCTUnwrap(model.libraryItems.first?.id)
        model.startItem(id: activeItemID)
        let before = model.snapshot

        model.importPendingSourceLinkHandoffs()
        try await waitFor("the confirmation") { model.feedbackEvent != nil }

        XCTAssertEqual(model.feedbackEvent?.message, "Added During One to Library.")
        XCTAssertEqual(model.feedbackEvent?.action?.identifier, "app.feedback.playNext") // never Play now (#5876)
        assertNowPlayingUnchanged(model.snapshot, from: before)
    }

    func testSeveralSharesDuringPlaybackSayNowPlayingIsUnchanged() async throws {
        let model = try makeModel(sharing: ["During A", "During B"])
        let activeItemID = try XCTUnwrap(model.libraryItems.first?.id)
        model.startItem(id: activeItemID)
        let before = model.snapshot

        model.importPendingSourceLinkHandoffs()
        try await waitFor("the confirmation") { model.feedbackEvent != nil }

        XCTAssertEqual(model.feedbackEvent?.message, "Added 2 to Library.")
        XCTAssertNil(model.feedbackEvent?.action)
        assertNowPlayingUnchanged(model.snapshot, from: before)
    }

    func testTheSamePageSharedTwiceIsOneItem() async throws {
        let model = try makeModel(sharing: ["Twice Shared", "Twice Shared"], sharingOneItem: true)

        model.importPendingSourceLinkHandoffs()
        try await waitFor("the confirmation") { model.feedbackEvent != nil }

        XCTAssertEqual(model.feedbackEvent?.message, "Added Twice Shared to Library.")
        XCTAssertEqual(model.feedbackEvent?.action?.title, "Play now")
    }

    func testNoPendingSharesSaysNothing() async throws {
        let model = try makeModel(sharing: [])

        model.importPendingSourceLinkHandoffs()
        // The drain records each stage's count as it goes: the browser-text stage, then the transcript stage, which
        // is the last one before it reports what it added. Wait for the end of the drain, then check it said nothing.
        try await pollUntil {
            model.diagnostics["pendingTranscriptHandoffs"] != nil || model.diagnostics["pendingTranscriptHandoffsKept"] != nil
        }
        try await pollUntil { !model.isImportingPendingSourceLinkHandoffs }

        XCTAssertNil(model.feedbackEvent)
    }

    /// #5892: after "couldn't read this page", the listener opens Safari and shares the page back. The share that adds it
    /// settles the offer, so the Add sheet closes on "success" and the Added banner is seen, not the old error.
    func testAShareBackFromSafariSettlesTheOfferSoTheAddSheetCloses() async throws {
        let model = try makeModel(sharing: ["Shared Back From Safari"])
        let offerURL = try XCTUnwrap(URL(string: "https://t.co/e24c2fljuj"))
        showSafariOffer(on: model, for: offerURL)

        model.importPendingSourceLinkHandoffs()
        try await waitFor("the confirmation") { model.feedbackEvent != nil }

        XCTAssertEqual(model.feedbackEvent?.message, "Added Shared Back From Safari to Library.")
        XCTAssertEqual(model.sourceLinkImportState, "success", "The Add sheet closes on success")
        XCTAssertNil(model.sourceLinkSafariOffer, "The old Open in Safari offer must not stay up")
        XCTAssertEqual(model.sourceLinkURL, "", "The link the offer named leaves the field")
    }

    /// #5892: back from Safari with nothing shared, the sheet keeps its message and Open in Safari.
    func testAReturnWithNothingSharedKeepsTheOffer() async throws {
        let model = try makeModel(sharing: [])
        let offerURL = try XCTUnwrap(URL(string: "https://t.co/e24c2fljuj"))
        showSafariOffer(on: model, for: offerURL)

        model.importPendingSourceLinkHandoffs()
        try await pollUntil {
            model.diagnostics["pendingTranscriptHandoffs"] != nil || model.diagnostics["pendingTranscriptHandoffsKept"] != nil
        }
        try await pollUntil { !model.isImportingPendingSourceLinkHandoffs }

        XCTAssertEqual(model.sourceLinkImportState, "failure")
        XCTAssertEqual(model.sourceLinkSafariOffer?.url, offerURL)
        XCTAssertEqual(model.sourceLinkURL, offerURL.absoluteString, "What the listener typed stays")
    }

    /// The state the link import leaves when the page couldn't be read: failure, its message and the Safari offer.
    private func showSafariOffer(on model: Gate1AppModel, for url: URL) {
        let offer = OpenInSafariOffer(url: url, reason: "no article text was found. It may need JavaScript or a sign-in.")
        model.sourceLinkURL = url.absoluteString
        model.sourceLinkSafariOffer = offer
        model.sourceLinkImportState = "failure"
        model.sourceLinkImportMessage = offer.message
    }

    private func makeModel(sharing titles: [String], sharingOneItem: Bool = false) throws -> Gate1AppModel {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("spoken-margins-pending-share-\(UUID().uuidString)", isDirectory: true)
        temporaryDirectories.append(directory)
        let browserStore = Gate5BrowserTextHandoffStore(baseDirectory: directory)
        for (index, title) in titles.enumerated() {
            try browserStore.save(BrowserTextHandoff(
                itemId: "item-pending-share-\(sharingOneItem ? 0 : index)",
                captureMode: .readablePage,
                source: BrowserTextSource(url: "https://example.com/pending-share-\(index)", title: title),
                text: "# \(title)\n\nThe first paragraph of \(title), long enough to import as an article.",
                contentFormat: .markdown,
                requestedContinuation: BrowserTextContinuation(startSession: false, preferredPlaybackOwner: "app")
            ), payloadID: "payload-pending-share-\(index)")
        }
        let model = Gate1AppModel(
            sourceLinkHandoffStore: SourceLinkHandoffStore(baseDirectory: directory),
            browserTextHandoffStore: browserStore,
            audioPlaybackClient: NoopAudioPlaybackClient()
        )
        model.resetAndSeed()
        model.declineCurrentTerms() // a fresh simulator otherwise parks playback on the voice choice
        model.dismissFeedback()
        return model
    }

    private func waitFor(
        _ description: String,
        timeoutNanoseconds: UInt64 = 10_000_000_000,
        condition: @escaping () -> Bool
    ) async throws {
        let interval: UInt64 = 10_000_000
        var elapsed: UInt64 = 0
        while elapsed < timeoutNanoseconds {
            if condition() { return }
            try await Task.sleep(nanoseconds: interval)
            elapsed += interval
        }
        XCTFail("Timed out waiting for \(description).")
    }
}

extension XCTestCase {
    /// #4080: Now Playing is the same session on the same item, still playing. The rest of the snapshot is
    /// live playback progress: while the voice reads, the chapter label moves from "Summary" to the first
    /// chapter, the status settles from starting to playing and the percent and offsets advance, so a whole-snapshot comparison fails on timing alone.
    func assertNowPlayingUnchanged(
        _ after: SessionSnapshot,
        from before: SessionSnapshot,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertEqual(after.sessionId, before.sessionId, "A share must not replace the session", file: file, line: line)
        XCTAssertEqual(after.itemId, before.itemId, "A share must not change the item", file: file, line: line)
        XCTAssertEqual(after.title, before.title, file: file, line: line)
        // `.starting` settles to `.playing` on its own; a pause or stop is what a share must not cause.
        XCTAssertEqual(after.status.isPlaybackActive, before.status.isPlaybackActive, "A share must not pause or stop playback", file: file, line: line)
        XCTAssertEqual(after.phase, before.phase, file: file, line: line)
    }
}
