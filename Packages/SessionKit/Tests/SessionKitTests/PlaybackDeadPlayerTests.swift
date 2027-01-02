#if os(macOS) && canImport(AVFoundation)
import AVFoundation
import Foundation
import XCTest
@testable import SessionKit
@testable import SessionKitAudio

/// #7196: a player that broke off, or that the engine gave up on, is replaced at the next Play, and the new one starts
/// where the listener was. Real `AVPlayer`, real audio, muted.
@MainActor
final class PlaybackDeadPlayerTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appending(path: "dead-player-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: directory) }

    private func client(playing url: URL, durationMs: Int = 30_000) throws -> AVPlayerStreamPlaybackClient {
        let client = AVPlayerStreamPlaybackClient()
        try client.setPlaybackVolume(0)
        try client.configureMediaContext(PlaybackMediaContext(
            itemId: "episode", targetType: .transcriptBackedMedia, targetId: "t",
            title: "Test episode", playbackURL: url.absoluteString, durationMs: durationMs,
            sourceType: .nativeMediaFile
        ))
        return client
    }

    private func tone() throws -> URL {
        let url = directory.appending(path: "episode.caf")
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44_100 * 30))
        buffer.frameLength = 44_100 * 30
        let samples = try XCTUnwrap(buffer.floatChannelData?[0])
        for frame in 0..<Int(buffer.frameLength) {
            samples[frame] = Float(0.4 * sin(2 * .pi * 220 * Double(frame) / 44_100))
        }
        try file.write(from: buffer)
        return url
    }

    private func spin(until seconds: TimeInterval, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        return condition()
    }

    func testAnOrdinaryPauseKeepsThePlayerAndAGiveUpReplacesItAtTheSamePlace() throws {
        let client = try client(playing: tone())
        defer { try? client.stop() }
        try client.play(targetId: "t", fromMediaTimeMs: 1_000)
        XCTAssertTrue(spin(until: 8) { (client.currentMediaTimeMs() ?? 0) > 1_500 })
        let first = try XCTUnwrap(client.debugPlayer)
        try client.pause()
        try client.play(targetId: "t", fromMediaTimeMs: 2_000)
        XCTAssertTrue(client.debugPlayer === first, "a rebuild would cancel podcast evidence capture")

        _ = try client.requestMediaSeek(toMediaTimeMs: 20_000)
        try client.giveUpPlayback()
        try client.play(targetId: "t", fromMediaTimeMs: 20_000)
        XCTAssertFalse(client.debugPlayer === first)
        XCTAssertTrue(spin(until: 8) { (client.debugPlayer?.currentTime().seconds ?? 0) > 20.2 },
                      "the new player seeks to the place, not 0:00")
    }

    func testAFailedToEndNotificationWithNoItemErrorReadsFailedAndPlayReplacesThePlayer() throws {
        let client = try client(playing: tone())
        defer { try? client.stop() }
        try client.play(targetId: "t", fromMediaTimeMs: 1_000)
        XCTAssertTrue(spin(until: 8) { client.playbackStartStatus(targetId: "t") == .confirmed })
        let first = try XCTUnwrap(client.debugPlayer)
        NotificationCenter.default.post(name: .AVPlayerItemFailedToPlayToEndTime, object: first.currentItem)
        first.pause() // as AVPlayer stops by itself when the item breaks off

        XCTAssertTrue(spin(until: 4) { client.playbackTransportState(targetId: "t") == .failed })
        XCTAssertEqual(client.playbackStartStatus(targetId: "t"), .failed("failed_to_play_to_end"))
        try client.play(targetId: "t", fromMediaTimeMs: 1_000)
        XCTAssertFalse(client.debugPlayer === first)
        XCTAssertNotEqual(client.playbackTransportState(targetId: "t"), .failed)
    }

    func testTheNotificationAtTheEndOfTheFileStillCountsAsFinished() throws {
        let client = try client(playing: tone(), durationMs: 31_000)
        defer { try? client.stop() }
        try client.play(targetId: "t", fromMediaTimeMs: 29_500)
        XCTAssertTrue(spin(until: 8) { client.playbackStartStatus(targetId: "t") == .confirmed })
        XCTAssertTrue(spin(until: 8) { client.isPlaybackComplete(targetId: "t") })
        NotificationCenter.default.post(name: .AVPlayerItemFailedToPlayToEndTime, object: client.debugPlayer?.currentItem)
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        XCTAssertNotEqual(client.playbackTransportState(targetId: "t"), .failed)
    }

    func testABrokenFileThenPlayGetsANewPlayer() throws {
        let url = directory.appending(path: "broken.mp3")
        try Data("not audio".utf8).write(to: url)
        let client = try client(playing: url)
        defer { try? client.stop() }
        try client.play(targetId: "t", fromMediaTimeMs: 0)
        XCTAssertTrue(spin(until: 8) { client.playbackTransportState(targetId: "t") == .failed })
        let first = try XCTUnwrap(client.debugPlayer)
        try client.play(targetId: "t", fromMediaTimeMs: 0)
        XCTAssertFalse(client.debugPlayer === first)
    }
}
#endif
