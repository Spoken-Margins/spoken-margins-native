#if canImport(AVFoundation)
import AVFoundation
#endif
import Foundation
import SessionKit
import SessionKitPersistence
import SessionKitSharing
import XCTest

/// A packet carries every Margin or none. Real packets from the real builder and archive are read back and imported
/// into a real SQLite Library, and each Margin is checked for its own words, place, voice bytes and reply link; and a
/// packet holding one Margin the archive refuses is never written short.
///
/// The archive opens a recording with AudioToolbox where it exists, so there each is a real AAC clip, told apart by
/// its length; elsewhere it is the `ftyp` header the reader checks, then bytes only that Margin has. Either way a
/// Margin that arrives with another Margin's voice shows as other bytes.
final class PacketRoundTripTests: XCTestCase {
    private var root: URL!
    private var store: SQLiteSessionStore!
    private let created = Date(timeIntervalSince1970: 1_777_000_000)
    private let senderID = "0123456789abcdef0123456789abcdef"
    private let podcast = SharedItemIdentity(
        itemType: .podcast, canonicalURL: "https://podcasts.example.com/episodes/harbour-lights", title: "Harbour Lights")

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("packet-round-trip-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = try SQLiteSessionStore(path: root.appendingPathComponent("listener.sqlite").path)
    }

    override func tearDownWithError() throws {
        store = nil
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: Helpers

    private struct Spec {
        var capture: String
        var words: String
        var anchor: PortableAnchorEvidence
        var voice: Data?
        var voiceMs = 4_000
        var replyTo: MarginReplyLink?
        var exportedAt: Date
    }

    /// The bytes of one Margin's recording. `tenthsOfASecond` sets a real clip's length; `tag` fills a stand-in.
    private func voice(_ tag: String, tenthsOfASecond: Int) throws -> Data {
        let url = root.appendingPathComponent("clip-\(tag).m4a")
        try writeClip(to: url, tenthsOfASecond: tenthsOfASecond, tag: tag)
        return try Data(contentsOf: url)
    }

    private func writeClip(to url: URL, tenthsOfASecond: Int, tag: String) throws {
        #if canImport(AVFoundation)
        let sampleRate = 44_100.0
        let audioFile = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC), AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64_000
        ])
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1))
        let frames = AVAudioFrameCount(sampleRate / 10) * AVAudioFrameCount(tenthsOfASecond)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        try audioFile.write(from: buffer)
        #else
        let header: [UInt8] = [0, 0, 0, 0x18, 0x66, 0x74, 0x79, 0x70, 0x4D, 0x34, 0x41, 0x20, 0, 0, 0, 0]
        try (Data(header) + Data("voice of \(tag)".utf8)).write(to: url)
        #endif
    }

    private func at(_ ms: Int) -> PortableAnchorEvidence { PortableAnchorEvidence(anchorType: .media, mediaTimeMs: ms) }

    private func build(_ packageId: String, _ specs: [Spec], session: String = "session-sender") throws -> PreparedSpokenMarginsPackage {
        let voices = root.appendingPathComponent("voices-\(packageId)", isDirectory: true)
        try FileManager.default.createDirectory(at: voices, withIntermediateDirectories: true)
        let selections = try specs.enumerated().map { index, spec -> ReviewedInterjectionSelection in
            let representation: ReviewedRepresentationSelection
            if let data = spec.voice {
                let url = voices.appendingPathComponent("\(index).m4a")
                try data.write(to: url)
                representation = .originalAudio(sourceURL: url, durationMs: spec.voiceMs)
            } else {
                representation = .textOnly
            }
            return ReviewedInterjectionSelection(
                packageScopedId: String(format: "margin-%04d", index + 1),
                revision: InterjectionShareRevision(
                    id: "rev-\(packageId)-\(index)", interjectionId: spec.capture, itemId: "sender-item",
                    sessionId: session, createdAt: spec.exportedAt, approvedTranscript: spec.words,
                    anchorBefore: "", anchorAfter: "", status: .senderApproved),
                anchor: spec.anchor, representation: representation, replyTo: spec.replyTo)
        }
        return try SpokenMarginsPackageBuilder.prepare(
            packageId: packageId, createdAt: created, item: podcast, itemTransportSelection: .reference,
            selections: selections, senderDisplayLabel: "Ada", senderID: senderID)
    }

    private func write(_ prepared: PreparedSpokenMarginsPackage, name: String) throws -> URL {
        let url = root.appendingPathComponent("\(name).spokenmargins")
        _ = try SpokenMarginsPackageArchive.write(prepared, to: url)
        return url
    }

    private func savedMargins(on itemId: String) throws -> [ImportedCommentaryInterjection] {
        try store.loadImportedCommentaryLayers(itemId: itemId).filter { $0.deletedAt == nil }
            .flatMap { try store.loadImportedCommentaryInterjections(layerId: $0.id) }
    }

    // MARK: Round trip

    /// Packets of 1 to 50 Margins (the limit), drawn from a fixed seed: words in several scripts, with emoji, line
    /// breaks and JSON's special characters; Margins at the same time and at the same export instant; voice, written
    /// and reply Margins mixed. Each is written, read, imported, and read back from the Library.
    func testSeededPacketsArriveWholeWithEachMarginsOwnWordsPlaceVoiceAndReply() throws {
        let seed: UInt64 = 20_270_102
        var random = SeededRandom(seed: seed)
        let pool = [
            "Plain thought.", "Ünïcödé — “quotes” and naïve café", "e\u{301}cole de\u{301}compose\u{301}e", "مرحبا بالعالم", "日本語のメモ",
            "👩‍👩‍👧‍👦 family 🏳️‍🌈 flag", "line one\nline two\ttabbed", String(repeating: "long words ", count: 400), "a", "  padded  ",
            "zero\u{200B}width", "\"quoted\" \\ backslash / slash <tag> & amp",
        ]
        let times = [0, 0, 1, 600_000, 600_000, 600_000, 3_599_999, 86_400_000, 9_000_000_000]
        for trial in 0..<10 {
            let note = "seed \(seed) trial \(trial)"
            let count = trial < 4 ? [1, 2, 50, 49][trial] : Int.random(in: 1...50, using: &random)
            var specs: [Spec] = []
            for index in 0..<count {
                let kind = Int.random(in: 0..<3, using: &random)
                let words = pool.randomElement(using: &random)! + (Bool.random(using: &random) ? " #\(index)" : "")
                let anchor: PortableAnchorEvidence = Bool.random(using: &random)
                    ? at(times.randomElement(using: &random)!)
                    : PortableAnchorEvidence(
                        anchorType: .text, startChar: index * 10, endChar: index * 10 + 9, exactText: "sentence \(index % 5)",
                        roughPercent: index % 101)
                let reply = kind == 2 ? MarginReplyLink(
                    conversationId: "conversation-\(index % 3)", parentPackageDigest: String(repeating: "\(index % 10)", count: 64),
                    parentPackageScopedId: "margin-\(index)") : nil
                specs.append(Spec(
                    capture: String(format: "ij-%03d", index + 1), words: words, anchor: anchor,
                    voice: kind == 0 ? try voice("t\(trial)-m\(index)", tenthsOfASecond: 1 + index % 6) : nil, voiceMs: 1 + index, replyTo: reply,
                    // Every other packet has all its Margins stamped at one instant.
                    exportedAt: trial % 2 == 0 ? created : created.addingTimeInterval(Double(index) * 0.003)))
            }
            let item = "episode-\(trial)"
            let url = try write(try build("packet-\(trial)", specs, session: "session-\(trial)"), name: "packet-\(trial)")
            let contents = try SpokenMarginsPackageArchive.read(
                from: url, extractingAssetsTo: root.appendingPathComponent("assets-\(trial)", isDirectory: true))
            let disposition = try SpokenMarginsPackageImporter.importPackage(
                contents, itemId: item, importedAt: created, repository: store)
            guard case .imported(_, let ids) = disposition else { return XCTFail("\(note): not imported: \(disposition)") }
            XCTAssertEqual(ids.count, count, note)
            XCTAssertEqual(
                contents.commentaryLayers.first?.interjections.map(\.packageScopedId),
                (1...count).map { String(format: "margin-%04d", $0) }, "\(note): the packet's own order")
            let rows = try savedMargins(on: item)
            XCTAssertEqual(rows.count, count, "\(note): a Margin is missing or doubled")
            let saved = Dictionary(rows.map { ($0.packageScopedId, $0) }, uniquingKeysWith: { first, _ in first })
            XCTAssertEqual(saved.count, count, "\(note): two rows share a Margin's id")
            for (index, spec) in specs.enumerated() {
                let id = String(format: "margin-%04d", index + 1)
                guard let margin = saved[id] else { XCTFail("\(note): \(id) is missing"); continue }
                XCTAssertEqual(margin.approvedTranscript, spec.words.trimmingCharacters(in: .whitespacesAndNewlines), "\(note) \(id) words")
                XCTAssertEqual(margin.anchorEvidence.anchorType, spec.anchor.anchorType, "\(note) \(id) kind of place")
                XCTAssertEqual(margin.anchorEvidence.mediaTimeMs, spec.anchor.mediaTimeMs, "\(note) \(id) time")
                XCTAssertEqual(margin.anchorEvidence.startChar, spec.anchor.startChar, "\(note) \(id) start")
                XCTAssertEqual(margin.anchorEvidence.endChar, spec.anchor.endChar, "\(note) \(id) end")
                XCTAssertEqual(margin.replyLinks, spec.replyTo.map { [$0] }, "\(note) \(id) reply")
                if let voice = spec.voice {
                    guard let path = margin.audioPath else { XCTFail("\(note) \(id) lost its voice"); continue }
                    XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: path)), voice, "\(note) \(id) has another Margin's voice")
                    XCTAssertEqual(margin.audioDurationMs, spec.voiceMs, "\(note) \(id) length")
                } else {
                    XCTAssertNil(margin.audioPath, "\(note) \(id) is written but has a voice")
                }
            }
        }
    }

    // MARK: Refused whole

    /// One Margin the archive refuses stops the whole packet: no file is written with the rest.
    func testAPacketWithOneMarginTheArchiveRefusesIsNotWrittenShort() throws {
        let fine = Spec(capture: "ij-001", words: "fine", anchor: at(1_000), exportedAt: created)
        let destination = root.appendingPathComponent("never.spokenmargins")
        let many = (1...51).map { Spec(capture: "ij-\($0)", words: "m\($0)", anchor: at($0 * 1_000), exportedAt: created) }
        XCTAssertThrowsError(try SpokenMarginsPackageArchive.write(try build("many", many), to: destination), "51 Margins")
        let refused: [(String, Spec)] = [
            ("a time before the start", Spec(capture: "ij-002", words: "negative", anchor: at(-1), exportedAt: created)),
            ("words of only blanks", Spec(capture: "ij-002", words: " \n ", anchor: at(5), exportedAt: created)),
            ("words past 50,000 characters", Spec(capture: "ij-002", words: String(repeating: "x", count: 50_001), anchor: at(5), exportedAt: created)),
        ]
        for (what, bad) in refused {
            XCTAssertThrowsError(try SpokenMarginsPackageArchive.write(try build("bad", [fine, bad]), to: destination), what)
            XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path), "\(what): a packet was written without the refused Margin")
        }
        // The limit itself is allowed, so the refusals above are for what they name.
        _ = try SpokenMarginsPackageArchive.write(try build("fifty", Array(many.prefix(50))), to: destination)
        let contents = try SpokenMarginsPackageArchive.read(
            from: destination, extractingAssetsTo: root.appendingPathComponent("assets-fifty", isDirectory: true))
        XCTAssertEqual(contents.commentaryLayers.first?.interjections.count, 50)
    }
}
