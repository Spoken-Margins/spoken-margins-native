import Foundation
import SessionKitPersistence
import XCTest
@testable import SessionKit

/// #5704: ▶ on a Library row opens a friend's item to ask the page's own arrival condition only when the row might
/// arrive. Each row is built by the real `LibraryRowBuilder` from a real SQLite store, and checked against the
/// preview's own rule on the same stored sessions and Margins: wherever the preview would show, the row must let the
/// item through, or the row skips the preview the page shows (the bug).
final class FriendArrivalRowStartTests: XCTestCase {
    private let threeHours = 10_800_000
    private let early = Date(timeIntervalSince1970: 1)

    private struct Built {
        let row: LibraryItemRow
        let previewShows: Bool
    }

    private func session(
        _ id: String, status: String = "in_progress", phase: SessionPhase = .itemPlayback, percent: Int,
        mediaTimeMs: Int? = nil, charOffset: Int = 0, updated: TimeInterval
    ) -> Session {
        Session(
            id: id, itemId: "item", updatedAt: Date(timeIntervalSince1970: updated), status: status, phase: phase,
            currentTargetType: .itemTextTTS, currentTargetId: "item",
            position: Position(charOffset: charOffset, mediaTimeMs: mediaTimeMs), completionPercent: percent, playbackRate: 1)
    }

    private var layer: ImportedCommentaryLayer {
        ImportedCommentaryLayer(
            id: "ada", itemId: "item", packageDigest: "d", packageId: "p",
            itemIdentity: SharedItemIdentity(itemType: .podcast, title: "Ethernet at Home", durationMs: threeHours),
            displayLabel: "Ada", importedAt: early, sourceResolutionStatus: .resolved, isEnabled: true, isMuted: false)
    }

    private func margin(_ id: String, at ms: Int) -> ImportedCommentaryInterjection {
        ImportedCommentaryInterjection(
            id: id, layerId: "ada", packageScopedId: id, createdAt: early,
            anchorEvidence: PortableAnchorEvidence(anchorType: .media), approvedTranscript: "Words",
            audioPath: "ImportedCommentary/\(id).m4a", audioDurationMs: 4_000,
            resolution: ImportedAnchorResolution(evidenceClass: .acousticVerified, localMediaTimeMs: ms, confidence: 1))
    }

    /// Saves the item, its sessions and (unless `friendMargins` is false) Ada's four Margins in a fresh store, reads
    /// them back, and builds both the Library row and the preview's answer from what was read.
    private func build(
        _ sessions: [Session], friendMargins: Bool = true, completedByHand: Bool = false, addedAgainAt: Date? = nil
    ) throws -> Built {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("FriendArrivalRowStart-\(UUID().uuidString).sqlite").path
        defer { try? FileManager.default.removeItem(atPath: path) }
        let store = try SQLiteSessionStore(path: path)
        var item = Item(id: "item", title: "Ethernet at Home", mediaType: "podcast", text: nil, externalReference: nil, status: "ready")
        if completedByHand { item.sourceCompletedAt = early }
        item.addedAgainAt = addedAgainAt
        try store.saveItem(item)
        for session in sessions { try store.saveSession(session) }
        let margins = [margin("m0", at: 30_000), margin("m1", at: 120_000), margin("m2", at: 270_000), margin("m3", at: 420_000)]
        if friendMargins {
            try store.saveImportedCommentaryLayer(layer)
            for margin in margins { try store.saveImportedCommentaryInterjection(margin) }
        }

        let storedItem = try XCTUnwrap(store.loadItem(id: "item"))
        let storedSessions = try store.loadSessions(itemId: "item")
        let snapshot = LibraryReadSnapshot(
            items: [storedItem], sessions: storedSessions, manifests: [], jobs: [], downloads: [],
            sharedMarginsByItemId: try store.loadSharedMarginTallies())
        let context = StartupAudioContext(
            hasAcceptedCurrentTerms: true, hasSupertonicVoice: true, suppressedItemIds: [], liveSpeechFallbackItemIds: [],
            failedItemIds: [], preparingItemId: nil, playingItemId: nil, renderSignature: nil, allowsRendering: true)
        let row = try XCTUnwrap(LibraryRowBuilder.rows(from: snapshot, context: context).first)

        // The page's side, as `MarginsTabSource` and `arrivalPreviewDue` build it on the open item.
        let layers = friendMargins ? [layer] : []
        let imported = friendMargins ? margins : []
        let rows = MarginsControlCenter.rows(itemId: "item", localMargins: [], layers: layers, importedMargins: imported)
        let counted = MarginsControlCenter.countedRows(rows, layers: layers, importedMargins: imported)
        let continuation = SessionContinuation.preferredContinuationSession(
            in: ItemFinishedRule.continuationSessions(storedItem, sessions: storedSessions))
        let previewShows = MarginsArrivalPreview.shows(
            counted, resumePlace: continuation?.position,
            hasFinishedSession: continuation.map { !SessionContinuation.continueResumes($0) } ?? false)
        return Built(row: row, previewShows: previewShows)
    }

    private func check(
        _ built: Built, mightArrive: Bool, previewShows: Bool, _ name: String, file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertEqual(FriendArrivalRowStart.mightArrive(row: built.row), mightArrive, "\(name): the row's gate", file: file, line: line)
        XCTAssertEqual(built.previewShows, previewShows, "\(name): the page's own condition", file: file, line: line)
        if built.previewShows {
            XCTAssertTrue(FriendArrivalRowStart.mightArrive(row: built.row), "\(name): the preview is due, so the row must ask", file: file, line: line)
        }
    }

    func testNeverStartedWithAFriendsMarginsOpensToAsk() throws {
        check(try build([]), mightArrive: true, previewShows: true, "never started")
    }

    func testASessionAtZeroOpensToAsk() throws {
        check(try build([session("s", percent: 0, mediaTimeMs: 0, updated: 2)]), mightArrive: true, previewShows: true, "a session at 0:00")
    }

    func testAMinuteIntoALongEpisodeHasAPlace() throws {
        let built = try build([session("s", percent: 0, mediaTimeMs: 60_000, updated: 2)])
        check(built, mightArrive: false, previewShows: false, "a minute into three hours, 0%")
    }

    func testACharacterPlaceIsAPlace() throws {
        check(try build([session("s", percent: 12, charOffset: 4_000, updated: 2)]), mightArrive: false, previewShows: false, "a character place")
    }

    func testNinetyNinePercentIsStarted() throws {
        let built = try build([session("s", percent: 99, mediaTimeMs: threeHours - 60_000, updated: 2)])
        check(built, mightArrive: false, previewShows: false, "at 99%")
    }

    func testFinishedIsNotAnArrival() throws {
        let built = try build([session("done", status: "finished", phase: .finished, percent: 100, mediaTimeMs: threeHours, updated: 2)])
        check(built, mightArrive: false, previewShows: false, "finished")
    }

    func testAnOlderFinishedListenUnderANewerOneInProgressIsStarted() throws {
        let built = try build([
            session("done", status: "finished", phase: .finished, percent: 100, mediaTimeMs: threeHours, updated: 2),
            session("now", percent: 20, mediaTimeMs: 2_000_000, updated: 3),
        ])
        check(built, mightArrive: false, previewShows: false, "older finished, newer in progress")
    }

    func testReAddedAfterAFinishedListenOpensToAsk() throws {
        let built = try build(
            [session("done", status: "finished", phase: .finished, percent: 100, mediaTimeMs: threeHours, updated: 2)],
            addedAgainAt: Date(timeIntervalSince1970: 5))
        check(built, mightArrive: true, previewShows: true, "added again, no session since")
    }

    func testMarkedCompleteWithNoSessionOpensToAsk() throws {
        let built = try build([], completedByHand: true)
        XCTAssertTrue(built.row.isCompleted)
        // The row opens to ask; the page's own condition (and its catch-up line, app side) answers.
        check(built, mightArrive: true, previewShows: true, "marked complete, no session")
    }

    func testNoFriendsMarginsPlaysAsToday() throws {
        check(try build([], friendMargins: false), mightArrive: false, previewShows: false, "no friend's Margins")
    }
}

/// #5704: the row's ▶ hint is the blue dot in words, for every sender list the tally can hold.
final class FriendArrivalRowStartHintTests: XCTestCase {
    private func tally(new: Int, _ names: [String?]) -> SharedMarginTally {
        let senders = names.enumerated().map { SharedMarginTally.Sender(key: "s\($0.offset)", name: $0.element, count: 1) }
        return SharedMarginTally(total: max(names.count, 1), new: new, senders: senders)
    }

    func testTheHintNamesWhoseNewMarginsWait() {
        XCTAssertNil(FriendArrivalRowStart.playHint(tally(new: 0, ["Ada"])), "no dot, no hint")
        XCTAssertEqual(FriendArrivalRowStart.playHint(tally(new: 1, ["Ada"])), "Ada's new Margins are waiting.")
        XCTAssertEqual(FriendArrivalRowStart.playHint(tally(new: 1, [nil])), "A friend's new Margins are waiting.")
        XCTAssertEqual(FriendArrivalRowStart.playHint(SharedMarginTally(total: 3, new: 2)), "A friend's new Margins are waiting.")
        XCTAssertEqual(FriendArrivalRowStart.playHint(tally(new: 2, ["Ada", "Sam"])), "Friends' new Margins are waiting.",
                       "the senders are everyone's, so two names could credit the wrong friend")
        XCTAssertEqual(FriendArrivalRowStart.playHint(tally(new: 2, ["Ada", nil])), "Friends' new Margins are waiting.")
        XCTAssertEqual(FriendArrivalRowStart.playHint(tally(new: 3, ["Ada", "Sam", "Priya"])), "Friends' new Margins are waiting.")
    }
}
