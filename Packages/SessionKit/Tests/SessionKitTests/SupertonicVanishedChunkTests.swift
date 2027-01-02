import AVFoundation
import Foundation
import SessionKit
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

        // The player renders the next chunk again at once, into the same folder. Held, so its new file can't be there
        // before the folder is read (#7326).
        harness.holdNextRender()
        cache.removeAll()
        XCTAssertTrue(cacheFiles().isEmpty)
        harness.releaseRender(rendersBefore + 1)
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

    /// #6423 audit 1: Clear Audio in front with every chunk already rendered (the chain idle), then the phone is
    /// locked before the seam. A seam with the app away can't wait for a render, so the chunks render again at Clear
    /// Audio, not at their seam, and the seam with the app away plays the next one in the chosen voice.
    func testClearAudioThenLeavingTheAppKeepsTheChosenVoiceAtTheNextSeam() async throws {
        let cache = try RenderedSpeechDiskCache(directory: cacheDirectory, limitBytes: 500_000_000)
        let appIsActive = AppActiveSwitch()
        let harness = try SupertonicClientHarness(
            applicationIsActive: { appIsActive.value }, diskCache: cache, renderAheadWindow: { nil })
        defer { harness.tearDown() }
        let chunks = harness.chunkStarts.count
        try await harness.start(waitingForRenders: chunks)
        await harness.waitForRendersHandled(chunks)
        let rendersBefore = harness.renderer.startedCount

        cache.removeAll()
        // Every chunk after the playing one renders again, with no seam to prompt it.
        await harness.waitForRendersHandled(chunks + chunks - 1)
        XCTAssertEqual(harness.renderer.startedCount, rendersBefore + chunks - 1, "the chunks ahead render again")
        appIsActive.value = false                                   // the phone is locked
        await harness.finishPlayingChunkAndWaitUntilHandled()

        let started = await harness.waitForPlayerStarts(2)
        XCTAssertTrue(started, "the next chunk's player starts")
        let onNext = await harness.waitForPlayingChunk(harness.chunkStarts[1])
        XCTAssertTrue(onNext, "the next chunk plays")
        XCTAssertEqual(harness.fallbackReasons.values, [], "no voice change at a seam with the app away")
        XCTAssertTrue(harness.systemVoice.playedOffsets.isEmpty)
        let url = try XCTUnwrap(playingFileURL(harness))
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }

    /// #6423 audit 2: in the over-limit state every unpinned file trims at the next store or limit change. The chunk a
    /// seam takes to play stays pinned until it is the playing one, so a trim in that moment (here, a lowered limit
    /// while the seam holds background time) can't delete it from under the new player.
    func testAChunkOnItsWayToThePlayerSurvivesATrimAtTheSeam() async throws {
        let cache = try RenderedSpeechDiskCache(directory: cacheDirectory, limitBytes: 500_000_000)
        let hold = HandOverBackgroundHold(
            begin: { _, _ in
                cache.setLimitBytes(1)                              // a trim between the seam and the new player
                return {}
            },
            record: { _, _ in }
        )
        let harness = try SupertonicClientHarness(diskCache: cache, renderAheadWindow: { nil }, handOverHold: hold)
        defer { harness.tearDown() }
        let chunks = harness.chunkStarts.count
        try await harness.start(waitingForRenders: chunks)
        await harness.waitForRendersHandled(chunks)

        await harness.finishPlayingChunkAndWaitUntilHandled()

        XCTAssertEqual(hold.grantedCount, 1, "the trim ran inside the seam")
        let started = await harness.waitForPlayerStarts(2)
        XCTAssertTrue(started, "the next chunk's player starts")
        let onNext = await harness.waitForPlayingChunk(harness.chunkStarts[1])
        XCTAssertTrue(onNext)
        let url = try XCTUnwrap(playingFileURL(harness))
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "the trim left the chunk on its way to the player")
        XCTAssertEqual(harness.fallbackReasons.values, [])
    }
}

private final class AppActiveSwitch: @unchecked Sendable {
    private let lock = NSLock()
    private var active = true
    var value: Bool {
        get { lock.withLock { active } }
        set { lock.withLock { active = newValue } }
    }
}
