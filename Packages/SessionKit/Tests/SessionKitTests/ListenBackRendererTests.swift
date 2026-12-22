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

    /// Cole, 2026-12-16: the week's spoken lines are read in the listener's chosen voice (Phonon) when it can read them.
    /// Every line goes to that voice first, its files are in the episode, and none is left behind once the week is written.
    func testSpokenLinesUseTheChosenVoiceAndItsFilesAreRemoved() async throws {
        let voice = try sine("v.caf", seconds: 1)
        let candidates = [candidate("a", daysAgo: 1, position: 1), candidate("b", daysAgo: 2, position: 2),
                          candidate("c", daysAgo: 3, position: 3)]
        let plan = try XCTUnwrap(ListenBackPlanner.plan(candidates: candidates, now: Date()))
        let lineCount = plan.parts.filter { if case .line = $0.segment { return true } else { return false } }.count
        XCTAssertGreaterThan(lineCount, 0, "the plan has spoken lines to read")
        let made = LockedURLs()
        let lineVoice: ListenBackRenderer.LineVoice = { _, folder in
            let file = folder.appendingPathComponent("chosen-\(UUID().uuidString).caf")
            let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
            guard let out = try? AVAudioFile(forWriting: file, settings: format.settings),
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 22_050) else { return nil }
            buffer.frameLength = 22_050 // half a second of silence stands in for a line
            try? out.write(from: buffer)
            made.append(file)
            return file
        }
        let work = root.appendingPathComponent("work")
        let rendered = try await ListenBackRenderer(lineVoice: lineVoice).render(
            plan: plan,
            sources: .init(leadIn: { _ in nil }, ownVoice: { _ in voice }, friendVoice: { _ in nil }, words: { _ in nil }),
            workFolder: work, outputURL: root.appendingPathComponent("week.m4a"))

        XCTAssertEqual(made.all.count, lineCount, "every spoken line went to the chosen voice")
        XCTAssertTrue(made.all.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) }, "its files are removed")
        XCTAssertFalse(FileManager.default.fileExists(atPath: work.appendingPathComponent("chosen-voice").path))
        XCTAssertGreaterThanOrEqual(rendered.durationMs, 3_000 + lineCount * 500 - 100)
    }

    /// A chosen voice that can't read the line now hands it to the iPhone voice, and the week still renders.
    func testALineTheChosenVoiceCannotReadStillRenders() async throws {
        let voice = try sine("v.caf", seconds: 1)
        let candidates = [candidate("a", daysAgo: 1, position: 1), candidate("b", daysAgo: 2, position: 2),
                          candidate("c", daysAgo: 3, position: 3)]
        let plan = try XCTUnwrap(ListenBackPlanner.plan(candidates: candidates, now: Date()))
        let rendered = try await ListenBackRenderer(lineVoice: { _, _ in nil }).render(
            plan: plan,
            sources: .init(leadIn: { _ in nil }, ownVoice: { _ in voice }, friendVoice: { _ in nil }, words: { _ in nil }),
            workFolder: root.appendingPathComponent("work"), outputURL: root.appendingPathComponent("week.m4a"))
        XCTAssertEqual(rendered.timeline.chapters.count, 3)
    }

    /// #6498: the opening (the first Margin) is made alone and plays while the rest is made; the whole week starts with
    /// the opening's own audio, so every time in the opening is the same time in the whole week and the player can move
    /// across in the silence that ends the first Margin.
    func testTheWholeWeekGoesOnFromItsOpeningAtTheSameTimes() async throws {
        let source = try sine("source.caf", seconds: 30, frequency: 220)
        let voice = try sine("v.caf", seconds: 2)
        let candidates = [candidate("a", daysAgo: 1, position: 10_000), candidate("b", daysAgo: 2, position: 20_000),
                          candidate("c", daysAgo: 3, position: 25_000)]
        let plan = try XCTUnwrap(ListenBackPlanner.plan(candidates: candidates, now: Date()))
        let split = try XCTUnwrap(ListenBackOpening.splitIndex(of: plan))
        let sources = ListenBackRenderer.Sources(
            leadIn: { id in (source, id == "a" ? 10_000 : id == "b" ? 20_000 : 25_000) },
            ownVoice: { _ in voice }, friendVoice: { _ in nil }, words: { _ in nil })
        let work = root.appendingPathComponent("work")
        let opening = try await ListenBackRenderer().render(
            plan: plan, sources: sources, workFolder: work, outputURL: root.appendingPathComponent("week-opening.m4a"),
            throughPart: split)
        XCTAssertEqual(opening.timeline.chapters.map(\.id), ["lb-a"])
        XCTAssertEqual(opening.continuation.partsRendered, split)
        // The opening ends in a one-second pause, then two minutes of silence the whole week leaves out (Design update
        // on #6498, 2026-12-19).
        let gap = try XCTUnwrap(opening.quietRangesMs.last)
        let openingEnd = try XCTUnwrap(opening.openingEndMs)
        XCTAssertEqual(gap.upperBound, openingEnd, "the opening's sound ends in its one-second pause")
        XCTAssertEqual(Double(gap.count), Double(ListenBackOpening.endingPauseMs), accuracy: 50)
        XCTAssertEqual(Double(opening.durationMs), Double(openingEnd + ListenBackOpening.trailingSilenceMs), accuracy: 100)
        let openingFile = try await AVURLAsset(url: opening.audioURL).load(.duration)
        XCTAssertEqual(CMTimeGetSeconds(openingFile), Double(opening.durationMs) / 1_000, accuracy: 0.5,
                       "the trailing silence is real samples, kept by the export")

        let whole = try await ListenBackRenderer().render(
            plan: plan, sources: sources, workFolder: work, outputURL: root.appendingPathComponent("week-whole.m4a"),
            continuing: opening)
        XCTAssertEqual(whole.timeline.chapters.map(\.id), ["lb-a", "lb-b", "lb-c"])
        XCTAssertEqual(whole.timeline.chapters[0].startMs, opening.timeline.chapters[0].startMs)
        XCTAssertEqual(whole.marginStartsMs["a"], opening.marginStartsMs["a"])
        XCTAssertEqual(whole.quietRangesMs.first, opening.quietRangesMs.first)
        // The second Margin starts where the opening's pause ends (to within one AAC frame of the opening's file): the
        // trailing silence is not in the whole week.
        XCTAssertEqual(Double(whole.timeline.chapters[1].startMs), Double(openingEnd), accuracy: 50)
        XCTAssertNil(whole.openingEndMs)
        XCTAssertEqual(whole.continuation.partsRendered, plan.parts.count)
        let exported = try await AVURLAsset(url: whole.audioURL).load(.duration)
        XCTAssertEqual(Double(whole.durationMs) / 1_000, CMTimeGetSeconds(exported), accuracy: 0.5)
        // The opening's file is untouched: the player may still be playing it.
        XCTAssertTrue(FileManager.default.fileExists(atPath: opening.audioURL.path))
    }
}

private final class LockedURLs: @unchecked Sendable {
    private let lock = NSLock()
    private var urls: [URL] = []
    func append(_ url: URL) { lock.withLock { urls.append(url) } }
    var all: [URL] { lock.withLock { urls } }
}
#endif
