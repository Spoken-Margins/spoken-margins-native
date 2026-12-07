#if canImport(AVFoundation)
import AVFoundation
#endif
import CryptoKit
import Foundation
@testable import SessionKit
import SessionKitPersistence
import SessionKitSharing
import SessionKitTestInputs
import ShippedPacketReader
import XCTest

/// The bundled welcome piece (#4712): its audio, text and chapter marks agree with one another, stay under Cole's
/// 1 MB, and a packet naming the audio lands at "Talking back" on an item seeded from the bundled file.
final class WelcomePieceBundleTests: XCTestCase {
    func testManifestNamesTheBundledAudioAndText() throws {
        let folder = try TestInputs.directory(.welcomePiece)
        let piece = try WelcomePiece.load(from: folder)
        let audio = try Data(contentsOf: folder.appending(path: piece.audioFile))
        XCTAssertEqual(sha256(audio), piece.audioSHA256, "the m4a and its manifest come from one scripts/render-welcome-piece.sh run")
        XCTAssertEqual(audio.count, piece.audioByteCount)
        XCTAssertEqual(piece.voice.catalogId, PhononVoice.catalogId)
        XCTAssertTrue(PhononVoice.isKnownVoice(piece.voice.name))

        // Four short chapters in order, about two minutes, with "Talking back" at about 0:50.
        XCTAssertEqual(piece.chapters.map(\.title), ["What this is", "Talking back", "Bringing your own", "Sharing"])
        XCTAssertEqual(piece.chapters.first?.startMs, 0)
        XCTAssertEqual(piece.chapters.map(\.startMs), piece.chapters.map(\.startMs).sorted())
        XCTAssertLessThan(try XCTUnwrap(piece.chapters.last).startMs, piece.durationMs)
        XCTAssertTrue((100_000...150_000).contains(piece.durationMs), "\(piece.durationMs) ms")
        XCTAssertTrue((40_000...60_000).contains(try XCTUnwrap(piece.talkingBackStartMs)))

        // The reader view's text is the text that was spoken, paragraph for paragraph, in its chapter.
        let markdown = try String(contentsOf: folder.appending(path: piece.textFile), encoding: .utf8)
        var chapter = -1
        var paragraphs: [(chapter: Int, text: String)] = []
        for line in markdown.components(separatedBy: .newlines).map({ $0.trimmingCharacters(in: .whitespaces) }) {
            if line.hasPrefix("## ") {
                chapter += 1
                guard chapter < piece.chapters.count else { return XCTFail("the manifest has no chapter \(line)") }
                XCTAssertEqual(piece.chapters[chapter].title, String(line.dropFirst(3)))
            } else if !line.isEmpty, !line.hasPrefix("# ") {
                paragraphs.append((chapter, line))
            }
        }
        XCTAssertEqual(piece.paragraphs.map(\.text), paragraphs.map(\.text))
        XCTAssertEqual(piece.paragraphs.map(\.chapter), paragraphs.map(\.chapter))
        for paragraph in piece.paragraphs {
            XCTAssertLessThan(paragraph.startMs, paragraph.endMs, paragraph.text)
            XCTAssertLessThanOrEqual(paragraph.endMs, piece.durationMs, paragraph.text)
        }
        // Written for a new listener's ear (the issue's step 1).
        for jargon in ["render", "chunk", "interjection"] {
            XCTAssertFalse(markdown.lowercased().contains(jargon), jargon)
        }
    }

    func testEverythingTheWelcomeBundlesStaysUnderOneMegabyte() throws {
        let folder = try TestInputs.directory(.welcomePiece)
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])
        let bytes = try files.reduce(0) { $0 + (try $1.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) }
        XCTAssertLessThan(bytes, WelcomePiece.bundledByteBudget, files.map(\.lastPathComponent).joined(separator: ", "))
    }

    func testAudioPlaysForTheManifestsDurationWithItsChapterMarks() async throws {
        #if canImport(AVFoundation)
        let folder = try TestInputs.directory(.welcomePiece)
        let piece = try WelcomePiece.load(from: folder)
        let asset = AVURLAsset(url: folder.appending(path: piece.audioFile))
        let duration = try await asset.load(.duration).seconds * 1000
        // A packet's duration must agree with the file's within ExactLocalAudioImport's 250 ms.
        XCTAssertEqual(duration, Double(piece.durationMs), accuracy: 250)
        // The app's audio-file importer reads these marks (LocalSourceImporters.embeddedChapters).
        let locales = try await asset.load(.availableChapterLocales)
        let groups = try await asset.loadChapterMetadataGroups(bestMatchingPreferredLanguages: locales.map(\.identifier))
        var marks: [WelcomePiece.WelcomeChapter] = []
        for group in groups {
            let title = try await group.items.first?.load(.stringValue)
            marks.append(.init(title: try XCTUnwrap(title), startMs: Int((group.timeRange.start.seconds * 1000).rounded())))
        }
        XCTAssertEqual(marks, piece.chapters)
        #else
        throw XCTSkip("AVFoundation is required")
        #endif
    }

    /// A packet can anchor to an item seeded from the bundled audio file (the issue's open question): the packet
    /// names the file by its SHA-256 and duration, as a phone's export of an imported audio file does, and the app's
    /// importer places its Margin at the sender's time. Build 29's frozen reader reads the same packet.
    func testPacketNamingTheBundledAudioLandsAtTalkingBackOnAnItemSeededFromIt() throws {
        let folder = try TestInputs.directory(.welcomePiece)
        let piece = try WelcomePiece.load(from: folder)
        // Cole pauses after "Here's one now." and records, so his Margin sits in the pause before "Talking back".
        let moment = try XCTUnwrap(piece.talkingBackStartMs) - 500
        let root = FileManager.default.temporaryDirectory.appending(path: "WelcomePieceBundleTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        // The listener's copy: the bundled bytes, unmodified, as an audio-file item.
        let localFile = root.appending(path: piece.audioFile)
        try FileManager.default.copyItem(at: folder.appending(path: piece.audioFile), to: localFile)
        let item = Item(
            id: "welcome-piece", title: piece.title, mediaType: "audiobook", text: nil,
            externalReference: localFile.absoluteString, status: "ready", externalReferenceType: "audiobook",
            media: ItemMedia(
                sourceType: .nativeMediaFile, url: localFile.absoluteString, durationMs: piece.durationMs,
                nativeMediaId: "audiobook-audio-welcome-piece"
            )
        )
        // Recorded audio: the welcome never meets the Terms.
        XCTAssertTrue(PlaybackTermsGate.playsRecordedAudio(item))
        let store = try SQLiteSessionStore(path: root.appending(path: "library.sqlite").path)
        try store.saveItem(item)
        try store.saveOwnedOfflineAsset(OwnedOfflineAsset(
            id: "welcome-piece-asset", itemId: item.id, category: .audiobook, relativePath: localFile.lastPathComponent,
            byteCount: Int64(piece.audioByteCount), checksumSHA256: piece.audioSHA256, isReproducible: false,
            integrity: .valid, protections: [.importedAudiobook]
        ))

        let voice = root.appending(path: "voice.m4a")
        try writeSilentM4A(to: voice)
        let prepared = try SpokenMarginsPackageBuilder.prepare(
            packageId: "package-welcome",
            createdAt: Date(timeIntervalSince1970: 1_777_000_000),
            item: SharedItemIdentity(
                itemType: .other, title: piece.title, durationMs: piece.durationMs, exactEditionSHA256: piece.audioSHA256
            ),
            itemTransportSelection: .reference,
            selections: [ReviewedInterjectionSelection(
                packageScopedId: "margin-001",
                revision: InterjectionShareRevision(
                    id: "revision-welcome", interjectionId: "note-welcome", itemId: "sender-item",
                    sessionId: "sender-session", createdAt: Date(timeIntervalSince1970: 1_777_000_000),
                    approvedTranscript: "Hi, I made this app. Your turn.",
                    anchorBefore: "", anchorAfter: "", status: .senderApproved
                ),
                anchor: PortableAnchorEvidence(anchorType: .media, mediaTimeMs: moment),
                representation: .originalAudio(sourceURL: voice, durationMs: 100)
            )],
            senderDisplayLabel: "Cole"
        )
        let packet = root.appending(path: "welcome.spokenmargins")
        // exportPacket also imports it with Build 29's frozen reader: no new manifest capability.
        let manifest = try exportPacket(prepared, to: packet)
        XCTAssertEqual(manifest.requiredCapabilities, [SharedCommentaryLayerArtifact.schemaVersion])
        let contents = try SpokenMarginsPackageArchive.read(from: packet, extractingAssetsTo: root.appending(path: "assets"))

        // The app's order (Gate1AppModel.confirmSpokenMarginsPackageImport): match by the stored file's digest, admit
        // the file's bytes, import.
        let assets = try store.loadOwnedOfflineAssets()
        let digest: (Item) -> String? = { SharedPacketItemMatcher.ownedAudiobookDigest(for: $0, assets: assets) }
        let itemId = try XCTUnwrap(SharedPacketItemMatcher.matchingItemId(
            for: contents.manifest.item, among: store.listItems(), ownedAudiobookDigest: digest
        ))
        XCTAssertEqual(itemId, item.id)
        let localIdentity = SharedPacketItemMatcher.localIdentity(for: item, ownedAudiobookDigest: digest(item))
        XCTAssertEqual(try LocalAudioPacketAdmission.admitted(
            contents, recipient: localIdentity, itemId: item.id, actualDigest: sha256(Data(contentsOf: localFile))
        ), .exactEdition)
        guard case .imported(let layerId, _) = try SpokenMarginsPackageImporter.importPackage(
            contents, itemId: itemId, localItem: localIdentity, repository: store
        ) else { return XCTFail("the packet did not import") }

        let margins = try store.loadImportedCommentaryInterjections(layerId: layerId)
        XCTAssertEqual(margins.count, 1)
        XCTAssertEqual(margins.first?.resolution.evidenceClass, .exactEdition)
        XCTAssertEqual(margins.first?.resolution.localMediaTimeMs, moment)
        XCTAssertNotNil(margins.first?.audioPath)
    }

    private func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func writeSilentM4A(to url: URL) throws {
        #if canImport(AVFoundation)
        let sampleRate = 44_100.0
        let audioFile = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC), AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64_000
        ])
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(sampleRate / 10)))
        buffer.frameLength = buffer.frameCapacity
        try audioFile.write(from: buffer)
        #else
        throw XCTSkip("AVFoundation is required")
        #endif
    }
}
