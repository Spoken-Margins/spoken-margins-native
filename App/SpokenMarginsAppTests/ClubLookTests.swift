@testable import SessionKit
@testable import SessionKitPersistence
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// Throwaway, never merged (#1799): draws the book-club screens of PR #5747 with seeded records, so a headless session
/// can look at them. Each picture is printed into the test log as base64 lines `SMSHOT <name> <i>/<n> <data>`, with
/// `SMNODE` lines for the labels and identifiers on screen. A node that never shows is reported and the shot is still
/// taken, so one missing screen never hides the others.
@MainActor
final class ClubLookTests: XCTestCase {
    private static let clubName = "Thursday Readers"
    private static let episodeTitle = "The Overstory, chapter 3"
    private static let now = Date()

    // MARK: Shots

    func testFollowingClubRow() async throws {
        let was = AccessibilityAutomation.enable()
        defer { if let was { AccessibilityAutomation.set(was) } }
        let (model, _, _) = try await makeModel()
        await PaperSourcesState.shared.load(model: model)
        model.followingShowListLoaded = true
        let drawer = CatalogDrawerModel(store: nil, subscriptions: { [] }, follow: { _ in "" })
        for size in [ContentSizeCategory.large, .accessibilityExtraLarge] {
            let host = ExperienceSourcesScreen(model: model).environmentObject(model).environmentObject(drawer)
            let mounted = try mount(host, size: size, tall: true)
            defer { mounted.close() }
            await waitFor(mounted, "the club row") { $0.identifier == "sources.club" }
            try await settle(mounted)
            shoot("following-club-row-\(sizeName(size))", mounted)
        }
    }

    func testClubScreen() async throws {
        let was = AccessibilityAutomation.enable()
        defer { if let was { AccessibilityAutomation.set(was) } }
        let (model, store, clubId) = try await makeModel()
        for (size, tall) in [(ContentSizeCategory.large, false), (.large, true), (.accessibilityExtraLarge, true)] {
            let host = NavigationStack { ClubScreen(model: model, clubId: clubId) }.environmentObject(model)
            let mounted = try mount(host, size: size, tall: tall)
            defer { mounted.close() }
            await waitFor(mounted, "a club Margin row") { $0.identifier == "club.margin" }
            try await settle(mounted)
            shoot("club-screen-\(sizeName(size))\(tall ? "-tall" : "")", mounted)
        }

        // Ended: the threads stay, the banner says why, the pinned button is Start a new club.
        try store.updateClub(id: clubId) { $0.endedReason = .takenDown }
        await model.clubs.reloadRecords()
        do {
            let host = NavigationStack { ClubScreen(model: model, clubId: clubId) }.environmentObject(model)
            let mounted = try mount(host, size: .large, tall: false)
            defer { mounted.close() }
            await waitFor(mounted, "a club Margin row") { $0.identifier == "club.margin" }
            try await settle(mounted)
            shoot("club-screen-ended-takendown-default", mounted)
        }

        // Ended with no first post: a club nobody posted to in its first week.
        let empty = ClubRecord(
            invite: .random(), name: "Sunday Poems", creatorLabel: nil, role: .started,
            joinedAt: Self.now.addingTimeInterval(-8 * 86_400), endedReason: .noFirstPost)
        try store.saveClub(empty)
        await model.clubs.reloadRecords()
        do {
            let host = NavigationStack { ClubScreen(model: model, clubId: empty.clubId) }.environmentObject(model)
            let mounted = try mount(host, size: .large, tall: false)
            defer { mounted.close() }
            await waitFor(mounted, "the club screen") { $0.identifier == "club.screen" }
            try await settle(mounted)
            shoot("club-screen-ended-nofirstpost-default", mounted)
        }
    }

    func testClubSheets() async throws {
        let was = AccessibilityAutomation.enable()
        defer { if let was { AccessibilityAutomation.set(was) } }
        let (model, _, clubId) = try await makeModel()
        let forms: [(String, ClubStartSheet.Form, String)] = [
            ("club-start-sheet", .start, "club.start.button"),
            ("club-join-sheet", .join(.random()), "club.join.button"),
            ("club-agree-again-sheet", .agreeAgain, "club.continue.button"),
        ]
        for (name, form, identifier) in forms {
            let mounted = try mount(ClubStartSheet(model: model, form: form).environmentObject(model), size: .large, tall: false)
            defer { mounted.close() }
            await waitFor(mounted, "the sheet's button") { $0.identifier == identifier }
            try await settle(mounted)
            shoot("\(name)-default", mounted)
        }
        do {
            let mounted = try mount(ClubPostSheet(model: model, clubId: clubId).environmentObject(model), size: .large, tall: false)
            defer { mounted.close() }
            await waitFor(mounted, "the Post button") { $0.identifier == "club.post.button" }
            try await settle(mounted)
            shoot("club-post-sheet-default", mounted)
        }
    }

    func testFollowSheetClubCard() async throws {
        let was = AccessibilityAutomation.enable()
        defer { if let was { AccessibilityAutomation.set(was) } }
        let (model, _, _) = try await makeModel()
        await model.clubs.refreshSwitch()
        print("SMNODE follow-sheet switchedOn=\(String(describing: model.clubs.switchedOn)) isOffered=\(model.clubs.isOffered) built=\(ClubsFeature.built)")
        let drawer = CatalogDrawerModel(store: nil, subscriptions: { [] }, follow: { _ in "" })
        let mounted = try mount(FollowSheet(browse: {}).environmentObject(model).environmentObject(drawer), size: .large, tall: false)
        defer { mounted.close() }
        await waitFor(mounted, "the book club card") { $0.identifier == "sources.startClub" }
        try await settle(mounted)
        shoot("follow-sheet-club-card-default", mounted)
    }

    // MARK: Seeding

    /// A podcast episode in the Library, a joined club "Thursday Readers" with Ana's spoken post and Ben's written post
    /// (both unheard) and the listener's own posted Margin, plus two own Margins not posted yet (one on the club's
    /// episode, one on another item made before joining).
    private func makeModel() async throws -> (Gate1AppModel, SQLiteSessionStore, String) {
        try Self.writeClubsSwitchOn()
        ServerSendConsent.record(.clubs)
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient(), databaseURLOverride: root.appending(path: "library.sqlite"))
        model.resetAndSeed()
        let store = try XCTUnwrap(model.store)
        let joined = Self.now.addingTimeInterval(-3 * 86_400)
        let url = "https://example.com/overstory-3.mp3"
        let identity = SharedItemIdentity(itemType: .podcast, canonicalURL: url, title: Self.episodeTitle, durationMs: 2_280_000)
        try store.saveItem(Item(
            id: "club-ep", title: Self.episodeTitle, mediaType: "podcast", text: nil, externalReference: url, status: "ready",
            media: ItemMedia(sourceType: .remoteStream, url: url, durationMs: 2_280_000)))
        try store.saveItem(Item(
            id: "other-item", title: "Marginalia", mediaType: "text",
            text: "Marginalia are marks made in the margins of a book or other document. They may be scribbles, comments, or illuminations.",
            externalReference: "https://en.wikipedia.org/wiki/Marginalia", status: "ready"))
        try store.saveSession(Session(
            id: "club-session", itemId: "club-ep", createdAt: joined, updatedAt: joined, status: "in_progress", phase: .itemPlayback,
            currentTargetType: .transcriptBackedMedia, currentTargetId: "club-ep", position: Position(), completionPercent: 0, playbackRate: 1))
        try store.saveSession(Session(
            id: "other-session", itemId: "other-item", createdAt: joined, updatedAt: joined, status: "in_progress", phase: .itemPlayback,
            currentTargetType: .itemTextTTS, currentTargetId: "other-item", position: Position(), completionPercent: 0, playbackRate: 1))

        // Friends' posts: one layer each.
        let friends: [(id: String, label: String, ms: Int, words: String, spokenMs: Int?, ago: TimeInterval)] = [
            ("layer-ana", "Ana", 768_000, "The trees are the main characters here, and I love that.", 24_000, 2 * 3_600),
            ("layer-ben", "Ben", 1_502_000, "This is where the chapter turns for me. Patricia finally speaks.", nil, 26 * 3_600),
        ]
        var posts: [ClubRecord.Post] = []
        for (index, friend) in friends.enumerated() {
            let digest = String(repeating: index == 0 ? "a" : "b", count: 64)
            let made = Self.now.addingTimeInterval(-friend.ago)
            try store.saveImportedCommentaryLayer(ImportedCommentaryLayer(
                id: friend.id, itemId: "club-ep", packageDigest: digest, packageId: "package-\(friend.id)", itemIdentity: identity,
                displayLabel: friend.label, importedAt: made, sourceResolutionStatus: .resolved, isEnabled: true, isMuted: false))
            try store.saveImportedCommentaryInterjection(ImportedCommentaryInterjection(
                id: "\(friend.id)-margin", layerId: friend.id, packageScopedId: "margin-0001", createdAt: made,
                anchorEvidence: PortableAnchorEvidence(anchorType: .media, mediaTimeMs: friend.ms),
                approvedTranscript: friend.words, audioDurationMs: friend.spokenMs,
                resolution: ImportedAnchorResolution(evidenceClass: .exactEdition, localMediaTimeMs: friend.ms, confidence: 1)))
            posts.append(ClubRecord.Post(
                seq: index + 1, packageDigest: digest, layerId: friend.id, senderId: nil, senderLabel: friend.label,
                itemId: "club-ep", receivedAt: made))
        }

        // The listener's own Margins: one posted, one new on the club's episode, one older on another item.
        let own: [(id: String, item: String, session: String, ms: Int?, words: String, ago: TimeInterval)] = [
            ("own-posted", "club-ep", "club-session", 1_205_000, "I think Ana's right about the ending.", 20 * 3_600),
            ("own-new", "club-ep", "club-session", 1_810_000, "The bit about the chestnut made me stop the car.", 1_800),
            ("own-old", "other-item", "other-session", nil, "Margins as a conversation across time.", 5 * 86_400),
        ]
        for margin in own {
            let made = Self.now.addingTimeInterval(-margin.ago)
            let anchor = margin.ms.map { Anchor(anchorType: .media, startChar: 0, endChar: 0, anchorBefore: "", anchorAfter: "", mediaTimeMs: $0) }
                ?? Anchor(anchorType: .text, startChar: 20, endChar: 27, anchorBefore: "", anchorAfter: "")
            try store.saveInterjection(Interjection(
                id: margin.id, itemId: margin.item, sessionId: margin.session, targetType: .item, targetId: margin.item,
                createdAt: made, roughPercent: 40, anchor: anchor, audioPath: nil, audioStatus: "none",
                transcriptionStatus: "complete", transcript: margin.words, cleanedTranscript: nil, displayText: margin.words,
                status: "active", captureKind: .written))
        }
        var record = ClubRecord(
            invite: .random(), name: Self.clubName, creatorLabel: "Ana", role: .joined, joinedAt: joined, cursor: 3,
            lastChecked: Self.now.addingTimeInterval(-600))
        for post in posts { record = record.adding(post) }
        record = record.adding(ClubRecord.Post(
            seq: 3, packageDigest: String(repeating: "c", count: 64), layerId: nil, senderId: nil, senderLabel: nil,
            itemId: "club-ep", receivedAt: Self.now.addingTimeInterval(-20 * 3_600), isOwn: true, marginIds: ["own-posted"]))
        try store.saveClub(record)

        try model.refreshLibraryRows(store: store)
        model.refreshMarginRows()
        await model.clubs.reloadRecords()
        try await pollUntil(timeout: .seconds(10)) { model.sharedMarginRows.count >= 2 && model.clubs.record(record.clubId) != nil }
        let presentation = model.clubPresentation(record)
        print("SMNODE seed clubs=\(model.clubs.records.count) own=\(model.marginRows.map(\.interjection.id)) "
              + "shared=\(model.sharedMarginRows.map { "\($0.layer.id):\($0.interjection.showsAsNew)" }) "
              + "clubRows=\(presentation.rows.count) new=\(presentation.newCount) consent=\(model.clubs.hasConsent) "
              + "library=\(model.libraryItems.map(\.id))")
        return (model, store, record.clubId)
    }

    /// The server's switch, cached as the app would have it after reading the config: clubs on. Written where
    /// `BridgeService.makeStore()` keeps it, so `ClubCoordinator.refreshSwitch()` reads it with no network.
    private static func writeClubsSwitchOn() throws {
        let support = try XCTUnwrap(FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first)
        let directory = support.appending(path: "Bridge", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let config = ServerConfig(serial: 999_999, services: [ServerService.clubs: .init(enabled: true)])
        let data = try JSONEncoder().encode(CachedServerConfig(config: config, fetchedAt: Date()))
        try data.write(to: directory.appendingPathComponent("server-config.json"))
    }

    // MARK: Harness

    private func sizeName(_ size: ContentSizeCategory) -> String {
        size == .large ? "default" : "ax3"
    }

    private func waitFor(_ mounted: MountedTree, _ description: String, _ matches: (AccessibilityNode) -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(20)
        while ContinuousClock.now < deadline {
            if mounted.nodes().contains(where: matches) { return }
            try? await Task.sleep(for: .milliseconds(100))
        }
        print("SMNODE missing \(description)")
    }

    private func settle(_ mounted: MountedTree) async throws {
        try await Task.sleep(for: .milliseconds(1500))
        mounted.window.layoutIfNeeded()
    }

    private func mount(_ view: some View, size: ContentSizeCategory, tall: Bool) throws -> MountedTree {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        var frame = scene.screen.bounds
        if tall { frame.size.height = 2400 }
        window.frame = frame
        window.traitOverrides.preferredContentSizeCategory = UIContentSizeCategory(size)
        window.rootViewController = UIHostingController(rootView: view.environment(\.sizeCategory, size))
        window.makeKeyAndVisible()
        return MountedTree(window: window, previousKeyWindow: previousKeyWindow)
    }

    private func shoot(_ name: String, _ mounted: MountedTree) {
        for node in mounted.nodes() where !(node.label ?? "").isEmpty || !(node.identifier ?? "").isEmpty {
            print("SMNODE \(name) \(node.identifier ?? "-") \"\(node.label ?? "")\" \(node.frame)")
        }
        let window = mounted.window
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
    }
}
