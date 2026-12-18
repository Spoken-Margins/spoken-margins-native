import AVFoundation
import Foundation
@testable import SessionKitSupertonic
import XCTest

/// A chunk rendered ahead whose cache file is deleted before it plays: by Clear Audio, a lowered cache limit, or the
/// cache's own trim while a long article renders ahead in front. The player renders it again in the chosen voice; it
/// never plays the missing file and hands the rest of the article to the iOS voice (audit 2026-12-18, speech finding 1).
@MainActor
final class SupertonicVanishedChunkTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appending(path: "vanished-chunk-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private var cacheDirectory: URL { root.appending(path: "RenderedSpeechCache", directoryHint: .isDirectory) }

    private func cacheFiles() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: cacheDirectory.path)) ?? []).filter { $0.hasSuffix(".wav") }
    }

    /// A harness whose every chunk renders ahead (the app in front, cool, on power) into a real disk cache.
    private func harnessRenderingEverything(_ cache: RenderedSpeechDiskCache) async throws -> SupertonicClientHarness {
        let harness = try SupertonicClientHarness(diskCache: cache, renderAheadWindow: { nil })
        let chunks = harness.chunkStarts.count
        XCTAssertGreaterThanOrEqual(chunks, 3, "the text must plan several chunks")
        try await harness.start(waitingForRenders: chunks)
        await harness.waitForRendersHandled(chunks)
        return harness
    }

    private func playingFileURL(_ harness: SupertonicClientHarness) -> URL? {
        (harness.newestPlayer?.currentItem?.asset as? AVURLAsset)?.url
    }

    /// Clear Audio mid-play deletes every cache file while the next chunks wait to play. The next chunk renders again
    /// and plays in the chosen voice from a file that exists.
    func testClearingTheCacheMidPlayRendersTheNextChunkAgainInsteadOfHandingToTheIOSVoice() async throws {
        let cache = try RenderedSpeechDiskCache(directory: cacheDirectory, limitBytes: 500_000_000)
        let harness = try await harnessRenderingEverything(cache)
        defer { harness.tearDown() }
        let rendersBefore = harness.renderer.startedCount

        cache.removeAll()
        XCTAssertTrue(cacheFiles().isEmpty)
        await harness.finishPlayingChunkAndWaitUntilHandled()
        let started = await harness.waitForPlayerStarts(2)

        XCTAssertTrue(started, "the next chunk plays")
        let onNext = await harness.waitForPlayingChunk(harness.chunkStarts[1])
        XCTAssertTrue(onNext)
        let url = try XCTUnwrap(playingFileURL(harness))
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "the player never opens a file Clear Audio deleted")
        XCTAssertGreaterThan(harness.renderer.startedCount, rendersBefore, "the chunk renders again in the chosen voice")
        XCTAssertEqual(harness.fallbackReasons.values, [], "a deleted cache file is no reason for the iOS voice")
        XCTAssertTrue(harness.systemVoice.playedOffsets.isEmpty)
    }

    /// Lowering the cache limit, or the next store's trim, never deletes a chunk the player still plans to play. Once
    /// the player stops, the same trim removes them.
    func testALoweredCacheLimitKeepsTheChunksThePlayerStillPlansToPlay() async throws {
        let cache = try RenderedSpeechDiskCache(directory: cacheDirectory, limitBytes: 500_000_000)
        let harness = try await harnessRenderingEverything(cache)
        defer { harness.tearDown() }
        let planned = cacheFiles().count
        XCTAssertEqual(planned, harness.chunkStarts.count, "each chunk is one cache file")

        cache.setLimitBytes(1)

        XCTAssertEqual(cacheFiles().count, planned, "the playing chunk and every chunk rendered ahead are pinned")
        await harness.finishPlayingChunkAndWaitUntilHandled()
        let onNext = await harness.waitForPlayingChunk(harness.chunkStarts[1])
        XCTAssertTrue(onNext)
        XCTAssertEqual(harness.fallbackReasons.values, [])

        try harness.client.stop()
        cache.setLimitBytes(1)
        XCTAssertEqual(cacheFiles().count, 0, "a stopped player pins nothing")
    }
}
