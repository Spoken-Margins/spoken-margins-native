import AVFoundation
import CryptoKit
import SessionKit
import SessionKitAudio
import XCTest

/// #5923 probe, temporary: is a rendered reading's file finished when `rendered` hands it over? Always fails, with one row
/// per render, so branch-t3 prints what it saw.
final class WrittenMarginFileProbeTests: XCTestCase {
    @MainActor
    func testProbeRenderedFileIsFinishedWhenHandedOver() async throws {
        executionTimeAllowance = 400
        try await SystemVoiceRuntime.requireAnsweringVoice()
        var rows: [String] = []
        for index in 0..<8 {
            let directory = FileManager.default.temporaryDirectory.appending(path: "probe-\(UUID().uuidString)", directoryHint: .isDirectory)
            defer { try? FileManager.default.removeItem(at: directory) }
            let reader = WrittenMarginReader(directory: directory)
            let reading = WrittenMarginReading(intro: WrittenMarginReading.intro(senderName: "Cole"), text: "Lovely harbour number \(index). Hear the gulls near the end.")
            let file = try await reader.rendered(reading)
            let hashNow = Self.hash(file)
            let framesNow = (try? AVAudioFile(forReading: file).length) ?? -1
            let sizeNow = Self.size(file)
            let cache = LeveledMarginCache(directory: directory.appending(path: "leveled", directoryHint: .isDirectory))
            let outcome = await cache.level(file)
            try await Task.sleep(for: .seconds(2))
            let hashLater = Self.hash(file)
            let framesLater = (try? AVAudioFile(forReading: file).length) ?? -1
            let sizeLater = Self.size(file)
            rows.append("#\(index) bytes \(sizeNow)->\(sizeLater) frames \(framesNow)->\(framesLater) hashSame \(hashNow == hashLater) level \(outcome.diagnosticValue)")
        }
        XCTFail("probe rows: " + rows.joined(separator: " | "))
    }

    private static func hash(_ url: URL) -> String {
        guard let data = try? Data(contentsOf: url) else { return "unreadable" }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func size(_ url: URL) -> Int {
        (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -1
    }
}
