import Foundation
@testable import SessionKit
import SessionKitPersistence
import SessionKitSupertonic
import XCTest
@testable import SpokenMarginsApp

/// The ledger's tests that need the app: its model, importers and the real rendered-speech cache. The ledger's own
/// tests are in SessionKitCoreTests/OfflineStorageLedgerTests, and its races with the download coordinator in
/// SessionKitTests/PodcastPlaybackProtectionRaceTests (#318).
final class OfflineStorageLedgerAppTests: XCTestCase {
    @MainActor
    func testModelKeepsFallbackLedgerAndUsesItsStoreAndRoot() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "lazy-ledger-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try SQLiteSessionStore(path: root.appending(path: "library.sqlite").path)
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        XCTAssertNil(model.offlineStorageLedger)

        let ledger = model.requireOfflineLedger(store: store, rootDirectory: root)
        XCTAssertTrue(model.offlineStorageLedger === ledger)
        XCTAssertTrue(model.requireOfflineLedger(store: store, rootDirectory: root) === ledger)
        let reservation = try await ledger.reserve(ownerId: "lazy-ledger", byteCount: 3)
        XCTAssertEqual(try store.loadOfflineStorageReservations().map(\.id), [reservation.id])
        let audio = root.appending(path: "PodcastAudio/episode.m4a")
        try FileManager.default.createDirectory(at: audio.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([1, 2, 3]).write(to: audio)
        try await ledger.adoptExistingAssets()
        XCTAssertEqual(try store.loadOwnedOfflineAssets().map(\.relativePath), ["PodcastAudio/episode.m4a"])
    }

    @MainActor
    func testModelReusesConfiguredLedgerWithoutEvaluatingFallbackDirectory() throws {
        enum DirectoryError: Error { case unavailable }
        let store = try SQLiteSessionStore(path: ":memory:")
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        let configured = OfflineStorageLedger(repository: store, rootDirectory: FileManager.default.temporaryDirectory)
        model.offlineStorageLedger = configured
        func unavailableDirectory() throws -> URL { throw DirectoryError.unavailable }

        let reused = try model.requireOfflineLedger(store: store, rootDirectory: try unavailableDirectory())
        XCTAssertTrue(reused === configured)
        model.offlineStorageLedger = nil
        XCTAssertThrowsError(try model.requireOfflineLedger(store: store, rootDirectory: try unavailableDirectory()))
        XCTAssertNil(model.offlineStorageLedger)
    }

    func testLocalSourceImporterCoordinatesFileSizeAndCopy() async throws {
        let fixture = try makeFixture(limit: 1_000_000)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let source = fixture.root.appending(path: "provider-source.epub")
        let destination = fixture.root.appending(path: "provider-copy.epub")
        let contents = Data("provider-backed bytes".utf8)
        try contents.write(to: source)
        let importer = LocalSourceImporter(
            repository: fixture.repository,
            ledger: fixture.ledger,
            applicationSupportDirectory: fixture.root
        )

        let size = try await importer.fileSize(source)
        try await importer.copySecurityScoped(source, to: destination)

        XCTAssertEqual(size, Int64(contents.count))
        XCTAssertEqual(try Data(contentsOf: destination), contents)
    }

    func testEPUBImporterRejectsNonFileURLBeforeLoading() async throws {
        let fixture = try makeFixture(limit: 1_000_000)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let importer = LocalSourceImporter(
            repository: fixture.repository,
            ledger: fixture.ledger,
            applicationSupportDirectory: fixture.root
        )

        do {
            _ = try await importer.importEPUB(from: XCTUnwrap(URL(string: "https://example.com/book.epub")))
            XCTFail("Expected non-file URL rejection")
        } catch let error as LocalSourceImportError {
            XCTAssertEqual(error, .unsupportedURL)
        }
    }

    // #313: the rendered speech cache deletes files by its own LRU without telling the ledger, so
    // rows adopted for it named deleted files until the next reconciliation. It manages its own
    // size, so the ledger leaves it alone: rows an earlier build adopted are dropped at launch
    // (the files stay), adoption skips it, and an LRU pass leaves the ledger matching the disk.
    func testARenderedSpeechCacheLRUPassLeavesTheLedgerMatchingTheDisk() async throws {
        let fixture = try makeFixture(limit: 1_000_000)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let episode = try writeAsset(fixture, relativePath: "PodcastAudio/episode.m4a", category: .podcast)
        let rendered = fixture.root.appending(path: "rendered.wav")
        try Data(repeating: 2, count: 100).write(to: rendered)
        let result = SupertonicNarrationResult(
            audioURL: rendered, duration: 1, sampleRate: 44_100, renderDuration: 0, sessionLoadCount: 0,
            engine: SupertonicNarrationResult.supertonicEngine
        )
        let cache = try RenderedSpeechDiskCache(
            directory: fixture.root.appending(path: "RenderedSpeechCache", directoryHint: .isDirectory),
            limitBytes: 1_000
        )
        let first = try cache.store(result, text: "one", voice: .m2, language: "en", speed: 1, synthesisSteps: 8)
        _ = try cache.store(result, text: "two", voice: .m2, language: "en", speed: 1, synthesisSteps: 8)
        // Build 29 adopted a cache file at its last launch.
        try fixture.repository.saveOwnedOfflineAsset(OwnedOfflineAsset(
            id: "adopted-build-29", category: .preparedChunk,
            relativePath: "RenderedSpeechCache/\(first.audioURL.lastPathComponent)", byteCount: 100, isReproducible: true
        ))

        // The startup sequence: adopt, then enforce.
        try await fixture.ledger.adoptExistingAssets()
        _ = try await fixture.ledger.enforceBudget()
        let summary = await fixture.ledger.lastReconciliation?.summary
        XCTAssertEqual(summary, "missing=0 resized=0 merged=0 selfManaged=1 bytes=100", "Build 29's row is dropped")
        // An LRU pass: the cache now fits one file, so the next store evicts the other two.
        cache.setLimitBytes(100)
        let third = try cache.store(result, text: "three", voice: .m2, language: "en", speed: 1, synthesisSteps: 8)
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.audioURL.path), "the LRU pass ran")

        let assets = try fixture.repository.loadOwnedOfflineAssets()
        let missing = assets.filter { !FileManager.default.fileExists(atPath: fixture.root.appending(path: $0.relativePath).path) }
        XCTAssertEqual(missing.map(\.relativePath), [], "no row names a missing file")
        let inventory = try await fixture.ledger.inventoryBytes()
        let tracked = try await fixture.ledger.trackedFilesystemBytes()
        XCTAssertEqual(inventory, tracked, "the ledger total matches the disk")
        XCTAssertEqual(assets.map(\.relativePath), ["PodcastAudio/episode.m4a"], "the ledger doesn't track the rendered cache")
        XCTAssertTrue(FileManager.default.fileExists(atPath: episode.path), "a real download is never deleted")
        XCTAssertTrue(FileManager.default.fileExists(atPath: third.audioURL.path), "the ledger leaves the cache's files alone")
    }

    // #313: Clear Audio still clears the rendered speech cache now that the ledger doesn't track it,
    // whether or not this launch has opened the cache.
    func testClearAudioAlsoClearsTheRenderedSpeechCache() async throws {
        let fixture = try makeFixture(limit: 1_000_000)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let episode = try writeAsset(fixture, relativePath: "PodcastAudio/episode.m4a", category: .podcast)
        let directory = fixture.root.appending(path: "RenderedSpeechCache", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 5).write(to: directory.appending(path: "a.wav"))
        try Data(repeating: 1, count: 5).write(to: directory.appending(path: "b.wav"))

        let clearedUnopened = try await fixture.ledger.clearReproducibleAudio(renderedSpeechCache: nil)

        XCTAssertEqual(clearedUnopened, 17)
        XCTAssertFalse(FileManager.default.fileExists(atPath: episode.path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [])

        let rendered = fixture.root.appending(path: "rendered.wav")
        try Data(repeating: 2, count: 100).write(to: rendered)
        let cache = try RenderedSpeechDiskCache(directory: directory, limitBytes: 1_000)
        let stored = try cache.store(
            SupertonicNarrationResult(audioURL: rendered, duration: 1, sampleRate: 44_100, renderDuration: 0, sessionLoadCount: 0, engine: SupertonicNarrationResult.supertonicEngine),
            text: "one", voice: .m2, language: "en", speed: 1, synthesisSteps: 8
        )

        let clearedOpen = try await fixture.ledger.clearReproducibleAudio(renderedSpeechCache: cache)

        XCTAssertEqual(clearedOpen, 100)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stored.audioURL.path))
        XCTAssertEqual(cache.sizeBytes, 0)
    }

    // #1291 APO-04: Settings > Offline Storage > Clear Audio promises that "imported audiobooks,
    // recordings, Margins, and protected active playback will remain". The UI test that checked the
    // alert never ran (its seed had nothing to clear, and Gate1FlowUITests runs nowhere), so this
    // drives the model's real Clear Audio action over files laid out and enrolled the way the app does.
    @MainActor
    func testClearAudioKeepsMarginsAudiobooksAndTheEpisodeThatIsPlaying() async throws {
        let fixture = try makeFixture(limit: 1_000_000)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        func write(_ relativePath: String) throws -> URL {
            let file = fixture.root.appending(path: relativePath)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: 1, count: 7).write(to: file)
            return file
        }
        let episode = try write("PodcastAudio/episode.m4a")
        let playing = try write("PodcastAudio/playing.m4a")
        let margin = try write("Interjections/margin-1.m4a")
        let audiobook = try write("Audiobooks/book.m4b")
        try await fixture.ledger.adoptExistingAssets()
        let playingId = try XCTUnwrap(try fixture.repository.loadOwnedOfflineAssets()
            .first { $0.relativePath == "PodcastAudio/playing.m4a" }?.id)
        try await fixture.ledger.protect(assetId: playingId, reason: .activePlayback, enabled: true)
        let before = try await fixture.ledger.presentationSnapshot()
        XCTAssertEqual(before.clearableBytes, 7, "Clear is enabled, and offers only the episode nobody is playing")

        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        model.offlineStorageLedger = fixture.ledger
        model.clearReproducibleOfflineAudio()
        let deadline = Date().addingTimeInterval(10)
        while !model.statusMessage.hasPrefix("Cleared "), model.lastError == nil, Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }

        XCTAssertNil(model.lastError)
        XCTAssertTrue(model.statusMessage.hasPrefix("Cleared "), model.statusMessage)
        XCTAssertFalse(FileManager.default.fileExists(atPath: episode.path), "the reproducible episode is cleared")
        XCTAssertTrue(FileManager.default.fileExists(atPath: playing.path), "the episode that is playing stays")
        XCTAssertTrue(FileManager.default.fileExists(atPath: margin.path), "a recorded Margin stays")
        XCTAssertTrue(FileManager.default.fileExists(atPath: audiobook.path), "an imported audiobook stays")
        XCTAssertEqual(
            Set(try fixture.repository.loadOwnedOfflineAssets().map(\.relativePath)),
            ["PodcastAudio/playing.m4a", "Interjections/margin-1.m4a", "Audiobooks/book.m4b"]
        )
    }

    private func writeAsset(_ fixture: Fixture, relativePath: String, category: OfflineAssetCategory) throws -> URL {
        let file = fixture.root.appending(path: relativePath)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 1, count: 7).write(to: file)
        try fixture.repository.saveOwnedOfflineAsset(OwnedOfflineAsset(
            id: relativePath, category: category, relativePath: relativePath, byteCount: 7, isReproducible: true
        ))
        return file
    }

    private struct Fixture {
        let root: URL
        let repository: InMemorySessionRepository
        let ledger: OfflineStorageLedger
    }

    private func makeFixture(limit: Int64) throws -> Fixture {
        let root = FileManager.default.temporaryDirectory.appending(path: "offline-ledger-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let repository = InMemorySessionRepository()
        try repository.saveOfflineStorageBudget(OfflineStorageBudget(limitBytes: limit))
        return Fixture(
            root: root,
            repository: repository,
            ledger: OfflineStorageLedger(repository: repository, rootDirectory: root)
        )
    }
}
