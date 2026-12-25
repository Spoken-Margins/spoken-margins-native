import AVFoundation
import SessionKit
import SessionKitAudio
import SessionKitPersistence
import SessionKitSharing
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// #5701, the app half, on the owner's numbers: a friend's web packet (one voice Margin at the episode's length, media
/// time only) imported onto a podcast episode marked complete, saved place at 821 638 ms (98%). Her Margin was counted as
/// heard while the owner was on an audiobook, and the episode's screen then offered only "Continue".
@MainActor
final class FriendMarginOnFinishedItemAppTests: XCTestCase {
    private let itemID = "item-5701-episode"
    private let audiobookID = "item-5701-audiobook"
    private let durationMs = 829_640
    private let when = Date(timeIntervalSince1970: 1_780_000_000)
    private lazy var episode = SharedItemIdentity(
        itemType: .podcast, canonicalURL: "https://example.com/podcast/episodes/end-margin", title: "End Margin Episode",
        showTitle: "Example Show", episodeGUID: "end-margin-guid", enclosureURL: "https://example.com/podcast/end-margin.mp3",
        publishedAt: "2026-11-30T17:40:42Z", durationMs: durationMs)

    func testAFriendsMarginAtTheEpisodesEndStaysNewOnAFinishedEpisode() async throws {
        preserveVoiceDefaults()
        let root = FileManager.default.temporaryDirectory.appending(path: "friend-5701-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }

        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient(),
                                  databaseURLOverride: root.appending(path: "library.sqlite"))
        model.resetAndSeed()
        model.declineCurrentTerms()
        let store = try model.libraryStoreForTesting()
        try seedFinishedEpisode(in: store)
        model.refreshLibraryRowsInBackground(mustPublish: true)
        await model.settleLibraryReload()
        try await pollUntil { model.libraryItems.contains { $0.id == self.itemID } }

        // The listener has the episode open, as on the phone, before the friend's file arrives.
        model.openItem(id: itemID)
        XCTAssertEqual(model.selectedItem.id, itemID)

        try await importPacket(try writeWebPacket(in: root, voiceSeconds: 4), into: model)
        try await pollUntil(timeout: .seconds(5)) { self.row(model)?.sharedMargins.new == 1 }
        assertNew("after import", model)

        // The listener goes back and opens the episode again.
        model.openItem(id: itemID)
        await model.settleLibraryReload()
        assertNew("after reopening", model)
        try await look("finished-item", model: model)
    }

    /// The path that still counted her Margin heard: an audiobook is loaded, the friend's episode page is only open, and
    /// the Lock Screen's "Next Margin" is tapped. It played her voice over the audiobook, and 5 s later the episode's
    /// screen had nothing new to offer.
    func testTheLockScreenNeverPlaysTheOpenEpisodesMarginOverTheLoadedAudiobook() async throws {
        preserveVoiceDefaults()
        let root = FileManager.default.temporaryDirectory.appending(path: "friend-5701-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let book = root.appending(path: "book.wav")
        try writeSilentBook(to: book, seconds: 900) // longer than the episode, so a seek to her place lands

        let player = AVPlayerStreamPlaybackClient()
        let model = Gate1AppModel(audioPlaybackClient: RoutedAudioPlaybackClient(speech: NoopAudioPlaybackClient(), media: player),
                                  databaseURLOverride: root.appending(path: "library.sqlite"))
        model.resetAndSeed()
        model.declineCurrentTerms()
        let store = try model.libraryStoreForTesting()
        try seedFinishedEpisode(in: store)
        try store.saveItem(Item(
            id: audiobookID, title: "A Long Book", mediaType: "audiobook", text: nil, externalReference: book.absoluteString,
            status: "ready", externalReferenceType: "audiobook",
            media: ItemMedia(sourceType: .nativeMediaFile, url: book.absoluteString, durationMs: 900_000, nativeMediaId: "book-audio")))
        model.startItem(id: audiobookID)
        defer { model.returnToSourceFromImportedCommentary(); model.pause() }
        try await pollUntil { (player.currentMediaTimeMs() ?? 0) >= 200 }
        model.pause()

        try await importPacket(try writeWebPacket(in: root, voiceSeconds: 8), into: model)
        XCTAssertEqual(model.snapshot.itemId, audiobookID, "the import opens the episode's page and leaves the book loaded")
        let margin = try XCTUnwrap(model.selectedItem.importedCommentaryInterjections.values.joined().first)
        assertNew("after import", model)

        let jumped = model.handleGate2CompactApplicationCommand(Gate2CompactApplicationCommand.jumpToSharedMargin, targetID: margin.id)
        // Before the fix the voice started over the book, and counted as heard after 5 s of it.
        if jumped { try? await pollUntil(timeout: .seconds(15)) { model.newSharedMargins(itemId: self.itemID).isEmpty } }
        XCTAssertEqual(model.newSharedMargins(itemId: itemID).count, 1, "the episode still offers the friend's Margin")
        XCTAssertFalse(jumped, "the open page's Margin is not one the loaded book can jump to")
        XCTAssertNil(model.playingImportedCommentary)
        XCTAssertEqual(model.snapshot.itemId, audiobookID)
        try await look("after-lock-screen-tap", model: model)
        XCTAssertLessThan(player.currentMediaTimeMs() ?? 0, 60_000, "the listener's place in the book did not move")
    }

    private func look(_ name: String, model: Gate1AppModel) async throws {
        let was = AccessibilityAutomation.enable()
        defer { if let was { AccessibilityAutomation.set(was) } }
        let coordinator = Build23SharingCoordinator(model: model)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        window.frame = scene.screen.bounds
        window.rootViewController = UIHostingController(rootView: LookHost(model: model, coordinator: coordinator))
        window.makeKeyAndVisible()
        let mounted = MountedTree(window: window, previousKeyWindow: previousKeyWindow)
        defer { mounted.close() }
        _ = try await mounted.waitForNode("the item title") { ($0.label ?? "").contains("End Margin") }
        try await Task.sleep(for: .milliseconds(2000))
        window.layoutIfNeeded()
        for node in mounted.nodes() where !(node.label ?? "").isEmpty {
            print("SMNODE \(name) \(node.identifier ?? "-") \"\(node.label ?? "")\" \(node.frame)")
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            _ = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let data = try XCTUnwrap(image.pngData()).base64EncodedString()
        let chunk = 8000
        let count = (data.count + chunk - 1) / chunk
        var start = data.startIndex
        for index in 1...count {
            let end = data.index(start, offsetBy: chunk, limitedBy: data.endIndex) ?? data.endIndex
            print("SMSHOT \(name) \(index)/\(count) \(data[start..<end])")
            start = end
        }
        fflush(stdout)
    }

    private func importPacket(_ packetURL: URL, into model: Gate1AppModel) async throws {
        model.handleIncomingURL(packetURL)
        await model.waitForPackageStaging()
        let review = try XCTUnwrap(model.spokenMarginsPackageImportReview, "the packet was staged")
        XCTAssertEqual(review.matchingItemId, itemID, "the packet matches the listener's episode")
        if review.opensDirectly {
            let opening = try XCTUnwrap(model.openSharedPacketDirectlyIfReady(), "a file with nothing to decide opens directly")
            await opening.value
        } else {
            model.confirmSpokenMarginsPackageImport()
        }
        try await pollUntil { !model.isImportingSpokenMarginsPackage && model.spokenMarginsPackageImportReview == nil }
        XCTAssertNil(model.spokenMarginsPackageImportError)
        try await pollUntil { model.selectedItem.id == self.itemID && !model.selectedItem.importedCommentaryLayers.isEmpty }
        await model.settleLibraryReload()
    }

    // MARK: Assertions

    private func row(_ model: Gate1AppModel) -> LibraryItemRow? {
        model.libraryItems.first { $0.id == itemID }
    }

    private func assertNew(_ stage: String, _ model: Gate1AppModel, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(model.newSharedMargins(itemId: itemID).count, 1, "\(stage): newSharedMargins offers the friend's Margin", file: file, line: line)
        XCTAssertEqual(row(model)?.sharedMargins.new, 1, "\(stage): the Library row counts it new", file: file, line: line)
        XCTAssertEqual(row(model).flatMap(ItemQuickAction.completionAction(for:)), .markMarginsHeard,
                       "\(stage): the completion control offers Mark Margins Heard", file: file, line: line)
    }

    // MARK: Seeding

    private func seedFinishedEpisode(in store: SQLiteSessionStore) throws {
        var item = Item(
            id: itemID, title: episode.title, mediaType: "transcript_backed_media", text: nil,
            externalReference: episode.canonicalURL ?? "", status: "ready", externalReferenceType: "url",
            media: ItemMedia(sourceType: .remoteStream, url: episode.enclosureURL ?? "", durationMs: durationMs))
        item.episodeGUID = episode.episodeGUID
        item.showTitle = episode.showTitle
        item.publishedAt = episode.publishedAt
        item.sourceCompletedAt = when // marked complete by hand
        try store.saveItem(item)
        try store.saveSession(Session(
            id: "session-5701", itemId: itemID, createdAt: when, updatedAt: when, status: "in_progress", phase: .itemPlayback,
            currentTargetType: .transcriptBackedMedia, currentTargetId: itemID,
            position: Position(charOffset: 0, mediaTimeMs: 821_638), completionPercent: 98, playbackRate: 1))
        for index in 1...5 {
            let ms = index * 120_000
            try store.saveInterjection(Interjection(
                id: "ij-00\(index)", itemId: itemID, sessionId: "session-5701", targetType: .item, targetId: itemID,
                createdAt: when.addingTimeInterval(Double(index)), roughPercent: ms * 100 / durationMs,
                anchor: Anchor(anchorType: .media, startChar: 0, endChar: 0, anchorBefore: "", anchorAfter: "", mediaTimeMs: ms),
                audioPath: nil, audioStatus: "none", transcriptionStatus: "complete",
                transcript: "My own Margin \(index).", cleanedTranscript: nil, displayText: "My own Margin \(index).",
                status: "active", captureKind: .written))
        }
    }

    /// A web packet as the web writes it: the episode by reference, one voice Margin at the episode's length, media only.
    private func writeWebPacket(in root: URL, voiceSeconds: Int) throws -> URL {
        let voice = root.appending(path: "sam-voice.m4a")
        try writeSilentVoice(to: voice, seconds: voiceSeconds)
        let selection = ReviewedInterjectionSelection(
            packageScopedId: "margin-0001",
            revision: InterjectionShareRevision(
                id: "revision-end", interjectionId: "friend-margin", itemId: "friend-item", sessionId: "friend-session",
                createdAt: when, approvedTranscript: "Voice Margin at 13:49 in the episode", anchorBefore: "", anchorAfter: "",
                status: .senderApproved),
            anchor: PortableAnchorEvidence(anchorType: .media, mediaTimeMs: durationMs, roughPercent: 100),
            representation: .originalAudio(sourceURL: voice, durationMs: voiceSeconds * 1_000))
        let prepared = try SpokenMarginsPackageBuilder.prepare(
            packageId: "package-end-margin-\(UUID().uuidString)", createdAt: when, item: episode, itemTransportSelection: .reference,
            selections: [selection], senderDisplayLabel: "Sam")
        let url = root.appending(path: "end-margin.spokenmargins")
        _ = try SpokenMarginsPackageArchive.write(prepared, to: url)
        return url
    }

    private func writeSilentBook(to url: URL, seconds: Int) throws {
        let sampleRate = 8_000.0
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(sampleRate)))
        buffer.frameLength = buffer.frameCapacity
        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16
        ])
        for _ in 0..<seconds { try file.write(from: buffer) }
    }

    private func writeSilentVoice(to url: URL, seconds: Int) throws {
        let sampleRate = 24_000.0
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(sampleRate) * AVAudioFrameCount(seconds)))
        buffer.frameLength = buffer.frameCapacity // zero-filled: silent
        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64_000
        ])
        try file.write(from: buffer)
    }

    private func preserveVoiceDefaults() {
        let keys = [SpokenMarginsTerms.acceptanceVersionKey, SpokenMarginsTerms.acceptanceDateKey,
                    "supertonicVoicePendingTermsV1", "supertonicTTSMigrationV1", "ttsVoiceSelection", "ttsMode"]
        let saved = keys.map { ($0, UserDefaults.standard.object(forKey: $0)) }
        addTeardownBlock {
            for (key, value) in saved {
                if let value { UserDefaults.standard.set(value, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
            }
        }
    }
}

private struct LookHost: View {
    @ObservedObject var model: Gate1AppModel
    let coordinator: Build23SharingCoordinator

    var body: some View {
        NavigationStack { ExperienceItemDetailScreen() }
            .environmentObject(model)
            .environmentObject(coordinator)
    }
}
