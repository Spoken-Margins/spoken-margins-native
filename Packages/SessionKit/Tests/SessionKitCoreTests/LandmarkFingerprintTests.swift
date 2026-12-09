import Foundation
import SessionKit
import XCTest

/// The open landmark fingerprint (#6017) must give the same hashes as the web's
/// (`Web/src/shared/landmark/fingerprint.ts`), so a Margin fingerprinted on one side is found on the other. Both regenerate
/// the clips in `Contracts/fixtures/landmark-fingerprint/cases.json` from the same formula and compare.
final class LandmarkFingerprintTests: XCTestCase {
    private struct Fixture: Decodable {
        struct Clip: Decodable { let name: String; let seed: UInt32; let seconds: Int; let hashCount: Int; let hashes: String }
        struct Piece: Decodable { let seed: UInt32; let seconds: Int }
        struct MatchCase: Decodable {
            let name: String
            let clip: Piece
            let haystack: [Piece]
            let expectedFrame: Int?
            let expectConfident: Bool
        }
        let algorithm: String
        let clips: [Clip]
        let matches: [MatchCase]
    }

    private func fixture() throws -> Fixture {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Contracts/fixtures/landmark-fingerprint/cases.json")
        return try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url))
    }

    func testTheSharedClipsGiveTheWebsHashes() throws {
        let fixture = try fixture()
        XCTAssertEqual(fixture.algorithm, LandmarkFingerprint.algorithm)
        XCTAssertGreaterThanOrEqual(fixture.clips.count, 3)
        for clip in fixture.clips {
            let expected = Set(try XCTUnwrap(LandmarkFingerprint.decode(clip.hashes)))
            let mine = LandmarkFingerprint.hashes(samples: LandmarkTestAudio.tones(seed: clip.seed, seconds: clip.seconds))
            let common = mine.filter(expected.contains).count
            XCTAssertGreaterThanOrEqual(Double(common), 0.97 * Double(expected.count), "\(clip.name): \(common) of \(expected.count)")
            XCTAssertLessThanOrEqual(abs(mine.count - clip.hashCount), clip.hashCount * 3 / 100, clip.name)
        }
    }

    func testTheSharedMatchCasesLandWhereTheTableSays() throws {
        for row in try fixture().matches {
            let clip = LandmarkFingerprint.hashes(samples: LandmarkTestAudio.tones(seed: row.clip.seed, seconds: row.clip.seconds))
            let haystack = row.haystack.flatMap { LandmarkTestAudio.tones(seed: $0.seed, seconds: $0.seconds) }
            let match = LandmarkFingerprint.match(clip: clip, in: .init(samples: haystack))
            XCTAssertEqual(match?.isConfident ?? false, row.expectConfident, row.name)
            if let expected = row.expectedFrame {
                XCTAssertLessThanOrEqual(abs(try XCTUnwrap(match).frame - expected), 2, row.name)
            }
        }
    }

    func testHashesSurviveThePacketFormAndABrokenFormIsRefused() {
        let hashes = LandmarkFingerprint.hashes(samples: LandmarkTestAudio.tones(seed: 3, seconds: 8))
        XCTAssertEqual(LandmarkFingerprint.decode(LandmarkFingerprint.encode(hashes)), hashes)
        XCTAssertNil(LandmarkFingerprint.decode("AAAA"), "three bytes is not a whole hash")
        XCTAssertNil(LandmarkFingerprint.decode("%%%"))
    }

    func testAQuieterNoisierCopyIsStillFoundAndForeignAudioNeverPlaces() throws {
        let episode = LandmarkTestAudio.tones(seed: 21, seconds: 60)
        let ad = LandmarkTestAudio.tones(seed: 99, seconds: 30)
        var state: UInt32 = 7
        let listener = ad + episode.map { sample -> Float in
            state = 1_664_525 &* state &+ 1_013_904_223
            return sample * 0.4 + Float(Int(state % 2_001) - 1_000) / 1_000 * 0.02
        }
        let index = LandmarkFingerprint.Index(samples: listener)
        for at in [5, 20, 41] {
            let clip = LandmarkFingerprint.hashes(samples: Array(episode[at * 8_000..<(at + 8) * 8_000]))
            let match = try XCTUnwrap(LandmarkFingerprint.match(clip: clip, in: index))
            XCTAssertTrue(match.isConfident, "clip at \(at) s")
            XCTAssertEqual(match.seconds, Double(30 + at), accuracy: 0.1)
        }
        let episodeIndex = LandmarkFingerprint.Index(samples: episode)
        for seed: UInt32 in 500...504 {
            let match = LandmarkFingerprint.match(clip: LandmarkFingerprint.hashes(samples: LandmarkTestAudio.tones(seed: seed, seconds: 8)), in: episodeIndex)
            XCTAssertFalse(match?.isConfident ?? false, "foreign clip \(seed)")
        }
    }

    func testHeardAudioAtSpeechRateMakesAClipThatPlacesInTheEightKilohertzCopy() throws {
        // The app fingerprints the heard minute, kept at about 16-24 kHz; the web decodes straight to 8 kHz.
        let episode = LandmarkTestAudio.tones(seed: 31, seconds: 40)
        let heard = LandmarkTestAudio.upsampled(Array(episode[0..<30 * 8_000]), factor: 3) // 24 kHz, 0-30 s
        let pair = try XCTUnwrap(LandmarkClip.make(endingAt: 25_000, samples: heard, sampleRate: 24_000, startMs: 0))
        XCTAssertEqual(pair.clipStartMs, 17_000)
        XCTAssertEqual(pair.clipEndMs, 25_000)
        let match = try XCTUnwrap(LandmarkFingerprint.match(clip: try XCTUnwrap(pair.decodedHashes), in: .init(samples: episode)))
        XCTAssertTrue(match.isConfident)
        XCTAssertEqual(match.seconds, 17, accuracy: 0.07)
        XCTAssertNil(LandmarkClip.make(samples: Array(episode[0..<16_000]), startMs: 0), "two seconds is too short")
    }
}

/// The deterministic audio of the shared cases ("lcg-tones-v1", `Web/src/shared/landmark/synthetic.ts`).
enum LandmarkTestAudio {
    static func tones(seed: UInt32, seconds: Int) -> [Float] {
        var state = seed
        func next() -> UInt32 {
            state = 1_664_525 &* state &+ 1_013_904_223
            return state
        }
        var out = [Float](repeating: 0, count: seconds * 8_000)
        for step in 0..<(seconds * 10) {
            var tones: [(Double, Double)] = []
            for _ in 0..<3 { tones.append((150 + Double(next() % 3_000), 0.1 + Double(next() % 1_000) / 2_000)) }
            for n in 0..<800 {
                let g = step * 800 + n
                var s = 0.0
                for (f, a) in tones { s += a * sin(2 * Double.pi * f * Double(g) / 8_000) }
                let noise = Double(Int(next() % 2_001) - 1_000) / 1_000 * 0.01
                out[g] = Float(s * 0.3 + noise)
            }
        }
        return out
    }

    /// Linear interpolation up by a whole factor: a stand-in for audio that was always at the higher rate.
    static func upsampled(_ samples: [Float], factor: Int) -> [Float] {
        var out = [Float](repeating: 0, count: samples.count * factor)
        for i in 0..<samples.count {
            let next = i + 1 < samples.count ? samples[i + 1] : samples[i]
            for k in 0..<factor { out[i * factor + k] = samples[i] + (next - samples[i]) * Float(k) / Float(factor) }
        }
        return out
    }
}
