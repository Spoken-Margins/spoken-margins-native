#if os(macOS) && canImport(AVFoundation)
import AVFoundation
import Foundation
import SessionKit
import XCTest
@testable import SessionKitAudio

/// #5630: the week renders from local files only, with one chapter per Margin in plan order, the 8 s lead-in cut from the
/// source just before the Margin, and a missing recording that doesn't stop the week.
final class ListenBackRendererTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("listen-back-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    /// A mono 44.1 kHz sine file of `seconds`.
    private func sine(_ name: String, seconds: Double, frequency: Double = 440) throws -> URL {
        let url = root.appendingPathComponent(name)
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let frames = AVAudioFrameCount(seconds * 44_100)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        for index in 0..<Int(frames) {
            buffer.floatChannelData![0][index] = Float(sin(2 * .pi * frequency * Double(index) / 44_100) * 0.2)
        }
        try file.write(from: buffer)
        return url
    }

    private func candidate(_ id: String, daysAgo: Double, position: Int) -> ListenBackCandidate {
        ListenBackCandidate(
            marginId: id, itemId: "pod", sourceTitle: "Planet Money", placeLine: "\(position)", position: position,
            createdAt: Date().addingTimeInterval(-daysAgo * 86_400), voice: .recorded(durationMs: 2_000, words: "words of \(id)"),
            leadIn: .sourceAudio)
    }

    func testChaptersFollowThePlanAndLeadInsAreEightSeconds() async throws {
        let source = try sine("source.caf", seconds: 30, frequency: 220)
        let voiceA = try sine("a.caf", seconds: 2)
        let voiceB = try sine("b.caf", seconds: 2)
        let candidates = [candidate("a", daysAgo: 1, position: 10_000), candidate("b", daysAgo: 2, position: 20_000),
                          candidate("c", daysAgo: 3, position: 25_000)]
        let plan = try XCTUnwrap(ListenBackPlanner.plan(candidates: candidates, now: Date()))
        let sources = ListenBackRenderer.Sources(
            leadIn: { id in
                switch id {
                case "a": (source, 10_000)
                case "b": (source, 20_000)
                default: (source, 25_000)
                }
            },
            ownVoice: { id in id == "a" ? voiceA : id == "b" ? voiceB : nil }, // "c"'s recording is gone
            friendVoice: { _ in nil },
            words: { _ in nil })
        let rendered = try await ListenBackRenderer().render(
            plan: plan, sources: sources, workFolder: root.appendingPathComponent("work"),
            outputURL: root.appendingPathComponent("ListenBack/week.m4a"))

        XCTAssertTrue(FileManager.default.fileExists(atPath: rendered.audioURL.path))
        XCTAssertEqual(rendered.timeline.chapters.map(\.id), ["lb-a", "lb-b", "lb-c"])
        let starts = rendered.timeline.chapters.map(\.startMs)
        // Between a's start and b's: 8 s of lead-in, the tone and 2 s of voice, the half-second gap, and any lines spoken.
        XCTAssertGreaterThanOrEqual(starts[1] - starts[0], 8_000 + 2_000 + 500)
        // c has no recording and no words, so its chapter holds its lead-in only, and the week still ends.
        XCTAssertGreaterThan(rendered.durationMs, starts[2])
        let exported = try await AVURLAsset(url: rendered.audioURL).load(.duration)
        XCTAssertEqual(Double(rendered.durationMs) / 1_000, CMTimeGetSeconds(exported), accuracy: 0.5)
    }

    func testANotReadableSourceStillRendersTheWeek() async throws {
        let voice = try sine("v.caf", seconds: 1)
        let candidates = [candidate("a", daysAgo: 1, position: 1), candidate("b", daysAgo: 2, position: 2),
                          candidate("c", daysAgo: 3, position: 3)]
        let plan = try XCTUnwrap(ListenBackPlanner.plan(candidates: candidates, now: Date()))
        let missing = root.appendingPathComponent("missing.m4a")
        let rendered = try await ListenBackRenderer().render(
            plan: plan,
            sources: .init(leadIn: { _ in (missing, 9_000) }, ownVoice: { _ in voice },
                           friendVoice: { _ in nil }, words: { _ in nil }),
            workFolder: root.appendingPathComponent("work"), outputURL: root.appendingPathComponent("week.m4a"))
        XCTAssertEqual(rendered.timeline.chapters.count, 3)
        XCTAssertGreaterThanOrEqual(rendered.durationMs, 3_000)
    }
}
#endif
