import Foundation
import SessionKit
import XCTest

/// The app's stream placer (#6017) against a fake constant-bitrate MP3 whose frames name the audio they stand for, the
/// same rig as `Web/src/shared/landmark/test-mp3.ts`: MPEG-1 layer III, 32 kHz, 128 kbit/s, 576 bytes and 36 ms a frame.
final class LandmarkStreamPlacerTests: XCTestCase {
    private static let frameBytes = 576
    private static let samplesPerFrame = 288 // at 8 kHz
    let episode = LandmarkTestAudio.tones(seed: 1_234, seconds: 600)
    lazy var sources: [UInt8: [Float]] = [1: episode, 2: LandmarkTestAudio.tones(seed: 777, seconds: 120), 3: LandmarkTestAudio.tones(seed: 888, seconds: 120)]

    private func frames(_ seconds: Double) -> Int { Int((seconds * 8_000 / Double(Self.samplesPerFrame)).rounded()) }
    private var episodeFrames: Int { episode.count / Self.samplesPerFrame }

    func fakeMP3(_ pieces: [(source: UInt8, first: Int, count: Int)], id3: Int = 0, info: Bool = false, bitrateIndex: (Int) -> UInt8 = { _ in 9 }) -> [UInt8] {
        var out: [UInt8] = []
        if id3 > 0 {
            out += [0x49, 0x44, 0x33, 4, 0, 0, UInt8((id3 >> 21) & 0x7F), UInt8((id3 >> 14) & 0x7F), UInt8((id3 >> 7) & 0x7F), UInt8(id3 & 0x7F)]
            out += [UInt8](repeating: 0, count: id3)
        }
        var index = 0
        func frame(source: UInt8, number: Int, info: Bool = false) {
            var f = [UInt8](repeating: 0, count: Self.frameBytes)
            f[0] = 0xFF; f[1] = 0xFB; f[2] = bitrateIndex(index) << 4 | 2 << 2; f[3] = 0x40
            if info { f[36] = 0x49; f[37] = 0x6E; f[38] = 0x66; f[39] = 0x6F }
            f[8] = source; f[9] = UInt8((number >> 16) & 0x7F); f[10] = UInt8((number >> 8) & 0xFF); f[11] = UInt8(number & 0xFF)
            out += f
            index += 1
        }
        if info { frame(source: 0, number: 0, info: true) }
        for piece in pieces { for n in 0..<piece.count { frame(source: piece.source, number: piece.first + n) } }
        return out
    }

    func placer(_ file: [UInt8], budget: Int = LandmarkStreamPlacer.defaultByteBudget) -> LandmarkStreamPlacer {
        let sources = self.sources
        return LandmarkStreamPlacer(
            totalBytes: file.count, byteBudget: budget,
            fetch: { range in Array(file[range]) },
            decode: { bytes in
                var out: [Float] = []
                for f in 0..<(bytes.count / Self.frameBytes) {
                    let at = f * Self.frameBytes
                    guard bytes[at] == 0xFF else { throw CocoaError(.fileReadCorruptFile) }
                    let number = Int(bytes[at + 9]) << 16 | Int(bytes[at + 10]) << 8 | Int(bytes[at + 11])
                    if let signal = sources[bytes[at + 8]] {
                        out += signal[number * Self.samplesPerFrame..<(number + 1) * Self.samplesPerFrame]
                    } else {
                        out += [Float](repeating: 0, count: Self.samplesPerFrame)
                    }
                }
                return out
            }
        )
    }

    private func request(_ id: String, at seconds: Int, before: [Float]? = nil) -> LandmarkPlacementRequest {
        let end = seconds * 8_000
        let clip = LandmarkClip.make(samples: before ?? Array(episode[(end - 64_000)..<end]), startMs: (seconds - 8) * 1_000)!
        let after = LandmarkClip.make(samples: Array(episode[end..<min(episode.count, end + 64_000)]), startMs: seconds * 1_000)
        return LandmarkFingerprintArtifact.request(
            marginId: id, senderMediaTimeMs: seconds * 1_000,
            entry: .init(packageScopedId: id, clip: clip, after: after)
        )!
    }

    func testMarginsAfterAPreRollAndAMidRollLandInTheListenersCopy() async {
        let midroll = frames(300)
        let file = fakeMP3([(2, 0, frames(45)), (1, 0, midroll), (3, 0, frames(75)), (1, midroll, episodeFrames - midroll)], id3: 2_000, info: true)
        let pre = Double(frames(45) * Self.samplesPerFrame) / 8_000
        let mid = Double(frames(75) * Self.samplesPerFrame) / 8_000
        let midSeconds = Double(midroll * Self.samplesPerFrame) / 8_000
        let report = await placer(file).place([30, 200, 299, 420, 590].map { request("m\($0)", at: $0) })
        XCTAssertNil(report.stopReason)
        for seconds in [30, 200, 299, 420, 590] {
            let want = (Double(seconds) + pre + (Double(seconds) >= midSeconds ? mid : 0)) * 1_000
            let got = report.outcomes["m\(seconds)"]?.listenerMediaTimeMs
            XCTAssertNotNil(got, "m\(seconds)")
            XCTAssertEqual(Double(got ?? 0), want, accuracy: 80, "m\(seconds)")
        }
        XCTAssertLessThan(report.bytesFetched, file.count)
    }

    func testEachMarginIsHandedOverAsSoonAsItIsPlacedFirstToLast() async {
        let file = fakeMP3([(2, 0, frames(45)), (1, 0, episodeFrames)], id3: 2_000, info: true)
        let seen = SeenOrder()
        let report = await placer(file).place([420, 30, 200].map { request("m\($0)", at: $0) }) { id, _ in
            await seen.add(id)
        }
        let order = await seen.ids
        XCTAssertEqual(order, ["m30", "m200", "m420"])
        XCTAssertEqual(report.outcomes.values.filter { $0.listenerMediaTimeMs != nil }.count, 3)
    }

    func testAMarginJustAfterAnAdIsNotPlacedOnTheSameAdElsewhere() async {
        let midroll = frames(300)
        let file = fakeMP3([(2, 0, frames(45)), (1, 0, midroll), (3, 0, frames(75)), (1, midroll, episodeFrames - midroll)])
        let ad = Array(sources[3]![0..<64_000])
        let report = await placer(file).place([request("a", at: 60), request("ad", at: 100, before: ad), request("b", at: 400)])
        XCTAssertNotNil(report.outcomes["a"]?.listenerMediaTimeMs)
        XCTAssertEqual(report.outcomes["ad"], .notPlaced(reason: "clips_disagree"))
        XCTAssertNotNil(report.outcomes["b"]?.listenerMediaTimeMs)
    }

    func testAShiftTheFirstWindowHalfCoversIsPlacedFromTheWiderWindow() async {
        let file = fakeMP3([(2, 0, frames(30)), (1, 0, episodeFrames)])
        let report = await placer(file).place([request("a", at: 150)])
        let want = (150 + Double(frames(30) * Self.samplesPerFrame) / 8_000) * 1_000
        XCTAssertEqual(Double(report.outcomes["a"]?.listenerMediaTimeMs ?? 0), want, accuracy: 80)
    }

    func testAChangingBitrateANonMP3FileAndTheBudgetLeaveMarginsAtTheSendersTime() async {
        let changing = fakeMP3([(1, 0, episodeFrames)], bitrateIndex: { $0 > 8_000 ? 10 : 9 })
        let a = await placer(changing).place([request("a", at: 30)])
        XCTAssertEqual(a.outcomes["a"], .notPlaced(reason: "bitrate_not_constant"))

        let notMP3 = [UInt8](repeating: 7, count: 200_000)
        let b = await placer(notMP3).place([request("a", at: 30)])
        XCTAssertEqual(b.outcomes["a"], .notPlaced(reason: "no_mpeg_layer3_frame"))

        let file = fakeMP3([(2, 0, frames(45)), (1, 0, episodeFrames)])
        let c = await placer(file, budget: 4_000_000).place([request("a", at: 30), request("b", at: 500)])
        XCTAssertNotNil(c.outcomes["a"]?.listenerMediaTimeMs)
        XCTAssertEqual(c.outcomes["b"], .notPlaced(reason: "byte_budget"))
        XCTAssertLessThanOrEqual(c.bytesFetched, 4_000_000)
    }
}

/// The app's clip recording (#6017) cuts the before and after clips from small ranges of the copy, and they place the
/// Margin in a friend's copy with ads the sender never heard.
extension LandmarkStreamPlacerTests {
    func testRecordedClipsPlaceTheMarginInAFriendsCopyWithAPreRoll() async throws {
        let sender = fakeMP3([(1, 0, episode.count / 288)], info: true)
        let decode = placer([]).decode
        let recorded = await LandmarkClipRecorder.record(atMs: 150_000, totalBytes: sender.count, fetch: { Array(sender[$0]) }, decode: decode)
        let pair = try XCTUnwrap(recorded)
        XCTAssertEqual(Double(pair.clip.clipEndMs), 150_000, accuracy: 40)
        XCTAssertNotNil(pair.after)
        let counter = ByteCounter()
        _ = await LandmarkClipRecorder.record(atMs: 150_000, totalBytes: sender.count, fetch: { counter.add($0.count); return Array(sender[$0]) }, decode: decode)
        XCTAssertLessThanOrEqual(counter.total, LandmarkClipRecorder.byteBudget)

        let listener = fakeMP3([(2, 0, 834), (1, 0, episode.count / 288)]) // a 30 s pre-roll
        let request = try XCTUnwrap(LandmarkFingerprintArtifact.request(
            marginId: "a", senderMediaTimeMs: 150_000, entry: .init(packageScopedId: "a", clip: pair.clip, after: pair.after)))
        let report = await placer(listener).place([request])
        XCTAssertEqual(Double(report.outcomes["a"]?.listenerMediaTimeMs ?? 0), 150_000 + 834 * 36, accuracy: 80)
    }

    func testNoClipsNearTheStartOrFromAFileThatIsNotMP3() async {
        let notMP3 = [UInt8](repeating: 7, count: 200_000)
        let none = await LandmarkClipRecorder.record(atMs: 60_000, totalBytes: notMP3.count, fetch: { Array(notMP3[$0]) }, decode: { _ in [] })
        XCTAssertNil(none)
        let early = await LandmarkClipRecorder.record(atMs: 2_000, totalBytes: 10_000_000, fetch: { _ in [] }, decode: { _ in [] })
        XCTAssertNil(early)
    }

    /// The 12-09 desk run: "Play now" streamed while the download finished within seconds, so the session never pinned,
    /// and the Margin saved on the stream went out with no clips. A finished download no longer stops the pin while the
    /// session still streams; a session on the downloaded file, or one nobody can read, keeps the file path.
    func testAStreamingSessionPinsEvenOnceItsDownloadHasFinished() {
        XCTAssertTrue(StreamedCopyPinRule.pins(hasDownloadedFile: false, sessionStreamsOriginal: false))
        XCTAssertTrue(StreamedCopyPinRule.pins(hasDownloadedFile: false, sessionStreamsOriginal: true))
        XCTAssertTrue(StreamedCopyPinRule.pins(hasDownloadedFile: true, sessionStreamsOriginal: true))
        XCTAssertFalse(StreamedCopyPinRule.pins(hasDownloadedFile: true, sessionStreamsOriginal: false))
    }
}

private final class ByteCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var total: Int { lock.withLock { count } }
    func add(_ n: Int) { lock.withLock { count += n } }
}

private actor SeenOrder {
    private(set) var ids: [String] = []
    func add(_ id: String) { ids.append(id) }
}
