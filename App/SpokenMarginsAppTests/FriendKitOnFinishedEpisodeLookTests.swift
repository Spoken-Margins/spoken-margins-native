import SessionKit
import SessionKitAudio
import SessionKitPersistence
import SessionKitSharing
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// Throwaway, never merged (#5701): the sharing test kit's real packet for episode A, imported onto that real public
/// episode after it was heard to its end and marked complete. Prints `SMPROOF` lines, `SMNODE` labels and `SMSHOT`
/// pictures into the test log.
@MainActor
final class FriendKitOnFinishedEpisodeLookTests: XCTestCase {
    private let itemID = "item-kit-episode-a"
    private let otherID = "item-kit-episode-b"
    private let durationMs = 487_824

    private struct Setup {
        let model: Gate1AppModel
        let player: AVPlayerStreamPlaybackClient
        let root: URL
    }

    func testSkipToTheFriendsMarginsWithAnotherEpisodeLoaded() async throws {
        let setup = try await finishedEpisode()
        let (model, player) = (setup.model, setup.player)
        defer { model.returnToSourceFromImportedCommentary(); model.pause() }

        model.startItem(id: otherID)
        try await pollUntil(timeout: .seconds(30)) { model.snapshot.itemId == self.otherID && (player.currentMediaTimeMs() ?? 0) >= 500 }
        model.pause()
        say("other episode loaded and paused at \(player.currentMediaTimeMs() ?? -1) ms")

        try await importKit(into: setup)
        let margin = try XCTUnwrap(model.newSharedMargins(itemId: itemID).first).interjection
        let jumped = model.handleGate2CompactApplicationCommand(Gate2CompactApplicationCommand.jumpToSharedMargin, targetID: margin.id)
        try await Task.sleep(for: .seconds(7))
        say("lock screen Next Margin handled=\(jumped) voicePlaying=\(model.playingImportedCommentary != nil) new=\(model.newSharedMargins(itemId: itemID).count) loaded=\(model.snapshot.itemId ?? "nil")")
        XCTAssertFalse(jumped)
        XCTAssertEqual(model.newSharedMargins(itemId: itemID).count, 4)

        model.openItem(id: itemID)
        await model.settleLibraryReload()
        let mounted = try await itemScreen("item-skip", model: model)
        defer { mounted.close() }
        XCTAssertTrue(mounted.activate { $0.identifier == "item.reviewNewMargins.button" }, "Skip to was activated")

        var last = ""
        var shotTaken = false
        let deadline = ContinuousClock.now + .seconds(110)
        while ContinuousClock.now < deadline {
            let voice = model.playingImportedCommentary?.interjection.approvedTranscript ?? ""
            let now = "loaded=\(model.snapshot.itemId ?? "nil") voice=\"\(voice)\" new=\(model.newSharedMargins(itemId: itemID).count)"
            if now != last {
                say("t=\(player.currentMediaTimeMs() ?? -1) \(now)")
                last = now
            }
            if !voice.isEmpty, !shotTaken {
                shotTaken = true
                shot("playing-margin", mounted.window)
            }
            if voice.isEmpty, model.newSharedMargins(itemId: itemID).isEmpty { break }
            try await Task.sleep(for: .milliseconds(250))
        }
        say("end t=\(player.currentMediaTimeMs() ?? -1) new=\(model.newSharedMargins(itemId: itemID).count)")
        XCTAssertTrue(shotTaken, "a friend's voice played")
        XCTAssertTrue(model.newSharedMargins(itemId: itemID).isEmpty, "every Margin was reached")
    }

    func testPlayOnTheFinishedEpisode() async throws {
        let setup = try await finishedEpisode()
        let (model, player) = (setup.model, setup.player)
        defer { model.returnToSourceFromImportedCommentary(); model.pause() }
        try await importKit(into: setup)

        model.openItem(id: itemID)
        await model.settleLibraryReload()
        let mounted = try await itemScreen("item-play", model: model)
        defer { mounted.close() }
        XCTAssertTrue(mounted.activate { $0.identifier == "item.start.button" }, "Play was activated")
        try await pollUntil(timeout: .seconds(30)) { model.snapshot.itemId == self.itemID && (500..<20_000).contains(player.currentMediaTimeMs() ?? -1) }
        say("Play started from t=\(player.currentMediaTimeMs() ?? -1)")
        try await pollUntil(timeout: .seconds(60)) { model.playingImportedCommentary != nil }
        say("first voice at t=\(player.currentMediaTimeMs() ?? -1) \"\(model.playingImportedCommentary?.interjection.approvedTranscript ?? "")\"")
        shot("play-first-margin", mounted.window)
        try await pollUntil(timeout: .seconds(30)) { model.newSharedMargins(itemId: self.itemID).count == 3 }
        say("after the first voice new=\(model.newSharedMargins(itemId: itemID).count)")
    }

    // MARK: - Steps

    /// Both episodes in the Library; A heard to its end by playing its last six seconds, then marked complete.
    private func finishedEpisode() async throws -> Setup {
        continueAfterFailure = false
        preserveVoiceDefaults()
        let root = FileManager.default.temporaryDirectory.appending(path: "kit-5701-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let player = AVPlayerStreamPlaybackClient()
        let model = Gate1AppModel(audioPlaybackClient: RoutedAudioPlaybackClient(speech: NoopAudioPlaybackClient(), media: player),
                                  databaseURLOverride: root.appending(path: "library.sqlite"))
        model.resetAndSeed()
        model.declineCurrentTerms()
        let store = try model.libraryStoreForTesting()
        try store.saveItem(episode(id: itemID, number: 4737, title: "HPR4737: Keep spare parts for Ethernet run",
                                   published: "Tue, 29 Sep 2026 00:00:00 +0000", duration: durationMs))
        try store.saveItem(episode(id: otherID, number: 4736, title: "HPR4736: How to replace the battery in a car key fob",
                                   published: "Mon, 28 Sep 2026 00:00:00 +0000", duration: 314_184))
        model.refreshLibraryRowsInBackground(mustPublish: true)
        await model.settleLibraryReload()
        try await pollUntil { model.libraryItems.contains { $0.id == self.itemID } }

        model.startItem(id: itemID)
        try await pollUntil(timeout: .seconds(40)) { (player.currentMediaTimeMs() ?? 0) >= 500 }
        model.seekMedia(toMediaTimeMs: durationMs - 6_000)
        try await Task.sleep(for: .seconds(11))
        model.pause()
        model.markItemCompleted(id: itemID)
        await model.settleLibraryReload()
        let session = try XCTUnwrap(try store.loadSessions(itemId: itemID).first)
        say("finished: saved place \(session.position.mediaTimeMs ?? -1) ms, \(session.completionPercent)%, marked complete=\(try store.loadItem(id: itemID).sourceCompletedAt != nil)")
        return Setup(model: model, player: player, root: root)
    }

    private func episode(id: String, number: Int, title: String, published: String, duration: Int) -> Item {
        let url = "https://hpr.nyc3.cdn.digitaloceanspaces.com/eps/hpr\(number)/hpr\(number).mp3"
        var item = Item(
            id: id, title: title, mediaType: "transcript_backed_media", text: nil, externalReference: url,
            status: "ready", externalReferenceType: "url",
            media: ItemMedia(sourceType: .remoteStream, url: url, durationMs: duration))
        item.episodeGUID = "https://hub.hackerpublicradio.org/ccdn.php?filename=/eps/hpr\(number)/hpr\(number).mp3"
        item.showTitle = "Hacker Public Radio"
        item.publishedAt = published
        return item
    }

    private func importKit(into setup: Setup) async throws {
        let model = setup.model
        let source = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "docs/sharing-test-kit/packets/kit-1-episode-a.spokenmargins")
        let packet = setup.root.appending(path: "kit-1-episode-a.spokenmargins")
        try FileManager.default.copyItem(at: source, to: packet)
        model.handleIncomingURL(packet)
        await model.waitForPackageStaging()
        let review = try XCTUnwrap(model.spokenMarginsPackageImportReview, "the packet was staged")
        XCTAssertEqual(review.matchingItemId, itemID, "the packet matches the finished episode")
        if review.opensDirectly {
            let opening = try XCTUnwrap(model.openSharedPacketDirectlyIfReady())
            await opening.value
        } else {
            model.confirmSpokenMarginsPackageImport()
        }
        try await pollUntil(timeout: .seconds(20)) { !model.isImportingSpokenMarginsPackage && model.spokenMarginsPackageImportReview == nil }
        XCTAssertNil(model.spokenMarginsPackageImportError)
        try await pollUntil(timeout: .seconds(30)) { model.newSharedMargins(itemId: self.itemID).count == 4 }
        await model.settleLibraryReload()
        say("imported kit-1-episode-a.spokenmargins: new=\(model.newSharedMargins(itemId: itemID).count) row new=\(model.libraryItems.first { $0.id == self.itemID }?.sharedMargins.new ?? -1)")
    }

    // MARK: - Looking

    private func itemScreen(_ name: String, model: Gate1AppModel) async throws -> MountedTree {
        _ = AccessibilityAutomation.enable()
        let coordinator = Build23SharingCoordinator(model: model)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        window.frame = scene.screen.bounds
        window.rootViewController = UIHostingController(rootView: LookHost(model: model, coordinator: coordinator))
        window.makeKeyAndVisible()
        let mounted = MountedTree(window: window, previousKeyWindow: previousKeyWindow)
        _ = try await mounted.waitForNode("the big button") { $0.identifier == "item.start.button" }
        try await Task.sleep(for: .milliseconds(1500))
        window.layoutIfNeeded()
        for node in mounted.nodes() where !(node.label ?? "").isEmpty {
            print("SMNODE \(name) \(node.identifier ?? "-") \"\(node.label ?? "")\" \(node.frame)")
        }
        shot(name, window)
        return mounted
    }

    private func shot(_ name: String, _ window: UIWindow) {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            _ = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        guard let data = image.pngData()?.base64EncodedString() else { return XCTFail("\(name): no PNG") }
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

    private func say(_ words: String) {
        print("SMPROOF \(words)")
        fflush(stdout)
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
