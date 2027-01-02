import Foundation
import SessionKit
import SessionKitPersistence
@testable import SessionKitSharing
import XCTest

/// The listener's own web backup opened on the iPhone, once they say it is theirs (#7233). The backups in
/// `Fixtures/MarginsBackup` are written by the web's own `buildBackup` and `writePacket`: `monday.zip` holds two written
/// Margins and one voice Margin, `monday-again.zip` the same three a day later, `friday.zip` those and one more, and
/// `friend-in-backup.zip` one Margin signed with a friend's name.
final class OwnMarginBackupRestoreTests: XCTestCase {
    private var support: URL!
    private var store: SQLiteSessionStore!
    private let itemId = "episode-1"

    override func setUpWithError() throws {
        support = FileManager.default.temporaryDirectory.appending(path: "OwnMarginBackupRestoreTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        store = try SQLiteSessionStore(path: support.appending(path: "library.sqlite").path)
        try store.saveItem(Item(id: itemId, title: "Episode 1: example episode", mediaType: "text", text: "", externalReference: nil, status: "ready"))
    }

    override func tearDownWithError() throws {
        store = nil
        try? FileManager.default.removeItem(at: support)
    }

    private func packets(_ zip: String) throws -> [VerifiedSpokenMarginsPackage] {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appending(path: "Fixtures/MarginsBackup/\(zip).zip")
        let out = support.appending(path: "incoming/\(UUID().uuidString)")
        return try MarginsBackupArchive.extractPackets(from: url, into: out).map {
            try SpokenMarginsPackageArchive.read(from: $0.url, extractingAssetsTo: out.appending(path: "assets"))
        }
    }

    @discardableResult
    private func restore(_ zip: String) throws -> [OwnMarginBackupRestore.Restored] {
        try packets(zip).map {
            try OwnMarginBackupRestore.restore(
                $0, itemId: itemId, localItem: nil, repository: store, supportDirectory: support)
        }
    }

    /// What an earlier build did with a backup's packet: a layer from nobody.
    private func importAsFriend(_ zip: String) throws {
        for contents in try packets(zip) {
            _ = try SpokenMarginsPackageImporter.importPackage(contents, itemId: itemId, repository: store)
        }
    }

    private func own() throws -> [Interjection] {
        try store.loadSessions(itemId: itemId).flatMap { try store.loadInterjections(sessionId: $0.id) }
            .filter { $0.status == "active" }.sorted { $0.createdAt < $1.createdAt }
    }

    private func friends() throws -> [ImportedCommentaryInterjection] {
        try store.loadImportedCommentaryLayers(itemId: itemId).filter { $0.deletedAt == nil }
            .flatMap { try store.loadImportedCommentaryInterjections(layerId: $0.id) }
    }

    func testOwnMarginsFromABackupComeBackAsOwnWithWordsVoicePlaceAndDate() throws {
        XCTAssertEqual(try restore("monday"), [.init(added: 3, kept: 0)])
        let margins = try own()
        XCTAssertEqual(margins.count, 3)
        XCTAssertEqual(try friends().count, 0)
        XCTAssertEqual(margins.compactMap(\.displayText).sorted(),
                       ["A written Margin from the web, 1:05 in.", "Another at ten minutes."])
        XCTAssertEqual(margins.compactMap(\.anchor.mediaTimeMs).sorted(), [65_000, 75_000, 600_400])
        XCTAssertEqual(margins.map(\.createdAt).sorted().first, ISO8601DateFormatter().date(from: "2026-10-30T11:00:00Z"))
        let voice = try XCTUnwrap(margins.first { $0.audioPath != nil })
        let path = try XCTUnwrap(voice.audioPath)
        XCTAssertTrue(path.hasPrefix("SpokenMargins/interjections/restored-"), path)
        XCTAssertGreaterThan(try Data(contentsOf: support.appending(path: path)).count, 0)
        XCTAssertEqual(voice.transcriptionStatus, "failed", "no words in the backup, so the Margin offers Retry")
    }

    func testANewerBackupAddsOnlyWhatIsNew() throws {
        try restore("monday")
        XCTAssertEqual(try restore("friday"), [.init(added: 1, kept: 3)])
        XCTAssertEqual(try own().count, 4)
        XCTAssertEqual(try friends().count, 0)
    }

    func testAnUnchangedBackupMadeAgainAddsNothing() throws {
        try restore("monday")
        XCTAssertEqual(try restore("monday-again"), [.init(added: 0, kept: 3)])
        XCTAssertEqual(try restore("monday"), [.init(added: 0, kept: 3)])
        XCTAssertEqual(try own().count, 3)
        let recordings = try FileManager.default.contentsOfDirectory(
            atPath: support.appending(path: "SpokenMargins/interjections").path)
        XCTAssertEqual(recordings.count, 1)
    }

    func testTheUnnamedLayerAnEarlierBuildMadeOfThisBackupBecomesOwnAndNoOtherDoes() throws {
        try importAsFriend("monday")
        try importAsFriend("monday-again") // stands for any other unnamed layer: it may be a real friend's
        XCTAssertEqual(try friends().count, 6)
        try restore("monday")
        XCTAssertEqual(try own().count, 3)
        XCTAssertEqual(try friends().count, 3)
    }

    func testAPacketWithAFriendsNameIsNeverOwn() throws {
        XCTAssertTrue(try packets("monday").allSatisfy(OwnMarginBackupRestore.mayBeOwn))
        let named = try packets("friend-in-backup")
        XCTAssertFalse(named.contains(where: OwnMarginBackupRestore.mayBeOwn))
        XCTAssertThrowsError(try restore("friend-in-backup"))
        XCTAssertEqual(try own().count, 0)
    }

    /// Opened by itself, an unnamed packet still arrives as a friend's: nothing merges it into own Margins by content.
    func testAnUnnamedFileOpenedByItselfStaysAFriends() throws {
        try restore("monday")
        try importAsFriend("monday-again")
        XCTAssertEqual(try own().count, 3)
        XCTAssertEqual(try friends().count, 3)
    }

    func testAnItemNeverPlayedGetsOneSessionDatedWithTheMargin() throws {
        try restore("monday")
        try restore("friday")
        let sessions = try store.loadSessions(itemId: itemId)
        XCTAssertEqual(sessions.count, 1)
        XCTAssertLessThan(try XCTUnwrap(sessions.first?.updatedAt), Date(timeIntervalSince1970: 1_800_000_000))
    }

    /// The case a restore on a new iPhone meets: an episode just fetched, with audio and no session.
    func testAnEpisodeNeverPlayedHoldsItsMarginsInASessionContinueNeverPicks() throws {
        try store.saveItem(Item(
            id: "episode-2", title: "Episode 2", mediaType: "transcript_backed_media", text: "", externalReference: nil,
            status: "ready", media: ItemMedia(sourceType: .remoteStream, url: "https://example.com/2.mp3", durationMs: 1_200_000)))
        _ = try packets("monday").map {
            try OwnMarginBackupRestore.restore(
                $0, itemId: "episode-2", localItem: nil, repository: store, supportDirectory: support)
        }
        let session = try XCTUnwrap(store.loadSessions(itemId: "episode-2").first)
        XCTAssertEqual(session.currentTargetType, .transcriptBackedMedia)
        // Restoring never changes what the listener comes back to.
        XCTAssertNil(SessionContinuation.preferredContinuationSession(in: [session]))
        XCTAssertEqual(try store.loadInterjections(sessionId: session.id).count, 3)
        // 1:05, 1:15 and 10:00 into this 20-minute copy.
        XCTAssertEqual(try store.loadInterjections(sessionId: session.id).map(\.roughPercent).sorted(), [5, 6, 50])
    }

    func testAFailedRestoreLeavesNoMarginAndNoRecording() throws {
        let contents = try XCTUnwrap(packets("monday").first)
        XCTAssertThrowsError(try OwnMarginBackupRestore.restore(
            contents, itemId: "no-such-item", localItem: nil, repository: store, supportDirectory: support))
        XCTAssertEqual(try own().count, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: support.appending(path: "SpokenMargins/interjections").path))
    }

    func testAMarginWhoseWordsTheListenerFixedIsNotAddedAgain() throws {
        try restore("monday")
        let written = try XCTUnwrap(own().first { $0.audioPath == nil })
        _ = try store.updateInterjection(id: written.id, sessionId: written.sessionId) { $0.displayText = "Fixed words." }
        XCTAssertEqual(try restore("friday"), [.init(added: 1, kept: 3)])
        XCTAssertEqual(try own().count, 4)
    }

    func testMarginsLeftOutAreSaidAndAreNoFailure() {
        XCTAssertEqual(MarginsBackupImportSummary.text(for: [.leftOut, .leftOut]), "Margins with no name were left out.")
    }
}
