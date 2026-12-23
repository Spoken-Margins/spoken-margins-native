@testable import SessionKit
@testable import SessionKitPersistence
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// #5782: at AX5 the book club screen lost its club-name heading (Design 15 had moved it to the inline navigation title),
/// the item title, squeezed between the art and ▶, broke as "The / Overstory / , chapter / 3", and the posters' faces
/// stayed at 26 pt while the text around them grew.
@MainActor
final class ClubScreenLargeTextTests: XCTestCase {
    private static let clubName = "Thursday Readers"
    private static let episodeTitle = "The Overstory, chapter 3"
    private static let ax5 = ContentSizeCategory.accessibilityExtraExtraExtraLarge

    func testAtAX5TheClubNameStaysAndTheTitleHasARowWideEnoughForEachWord() async throws {
        let was = AccessibilityAutomation.enable()
        defer { if let was { AccessibilityAutomation.set(was) } }
        let (model, clubId) = try await makeModel()
        let mounted = try mount(NavigationStack { ClubScreen(model: model, clubId: clubId) }.environmentObject(model), size: Self.ax5)
        defer { mounted.close() }
        let width = mounted.window.bounds.width

        let header = try await mounted.waitForNode("the club's heading") { $0.identifier == "club.header" }
        XCTAssertTrue(header.label?.contains(Self.clubName) == true, "the heading names the club, got \(header.label ?? "nil")")
        XCTAssertGreaterThanOrEqual(header.frame.minX, 0, "the heading starts on the screen")
        XCTAssertLessThanOrEqual(header.frame.maxX, width + 0.5, "the heading ends on the screen")

        // The title has the row to itself (16 pt margins either side), and every word with its punctuation fits in it,
        // so the text breaks only between words and no line starts with a comma.
        let title = try await mounted.waitForNode("the item's title") { $0.identifier == "club.item.open" }
        XCTAssertGreaterThanOrEqual(title.frame.width, width - 32 - 1,
                                    "the title shares its row with the art or ▶: \(title.frame) in a \(width) pt window")
        XCTAssertLessThanOrEqual(title.frame.maxX, width - 16 + 0.5, "the title ends before the trailing margin")
        let font = Self.titleFont(at: .accessibilityExtraExtraExtraLarge)
        for word in Self.episodeTitle.split(separator: " ") {
            let wordWidth = (String(word) as NSString).size(withAttributes: [.font: font]).width
            XCTAssertLessThan(wordWidth, title.frame.width, "\"\(word)\" (\(wordWidth) pt) doesn't fit the title's \(title.frame.width) pt")
        }
    }

    /// The faces lines (club header, Post sheet) and the club avatar grow with the text, up to their caps.
    func testFacesAndAvatarGrowWithTheTextUpToACap() {
        let faces = [ClubFeed.Face.you, ClubFeed.face(senderId: nil, label: "Ana"), ClubFeed.face(senderId: nil, label: "Ben")]
        let line = { (size: DynamicTypeSize) in Self.fittingSize(ClubFacesLine(faces: faces), size) }
        let avatar = { (size: DynamicTypeSize) in Self.fittingSize(ClubAvatarView(faces: faces), size) }

        XCTAssertEqual(line(.large).height, 26, accuracy: 0.5, "a face is 26 pt at the default size")
        XCTAssertEqual(avatar(.large).height, 56, accuracy: 0.5, "the avatar is 56 pt at the default size")
        XCTAssertGreaterThan(line(.accessibility1).height, 26 * 1.2, "a face grows at AX1")
        XCTAssertEqual(line(.accessibility5).height, 26 * ClubFaceScale.lineCap, accuracy: 0.5, "a face stops at its cap at AX5")
        XCTAssertGreaterThan(avatar(.accessibility1).height, 56 * 1.2, "the avatar grows at AX1")
        XCTAssertEqual(avatar(.accessibility5).height, 56 * ClubFaceScale.avatarCap, accuracy: 0.5, "the avatar stops at its cap at AX5")
        XCTAssertLessThanOrEqual(line(.accessibility5).width, 320 - 32, "three capped faces fit across an iPhone SE")
    }

    // MARK: Helpers

    /// The item title's font: `.system(.title3, design: .serif).weight(.bold)` at the given size.
    private static func titleFont(at size: UIContentSizeCategory) -> UIFont {
        let base = UIFont.preferredFont(forTextStyle: .title3, compatibleWith: UITraitCollection(preferredContentSizeCategory: size))
        let serif = base.fontDescriptor.withDesign(.serif)
        let bold = serif?.withSymbolicTraits(.traitBold)
        XCTAssertNotNil(bold, "no bold serif title3 font")
        let font = UIFont(descriptor: bold ?? base.fontDescriptor, size: base.pointSize)
        XCTAssertTrue(font.fontDescriptor.symbolicTraits.contains(.traitBold), "\(font.fontName) is not bold")
        XCTAssertNotEqual(font.familyName, base.familyName, "\(font.fontName) is the system font, not the serif")
        return font
    }

    private static func fittingSize(_ view: some View, _ size: DynamicTypeSize) -> CGSize {
        let host = UIHostingController(rootView: view.fixedSize().environment(\.dynamicTypeSize, size))
        return host.sizeThatFits(in: CGSize(width: 1_000, height: 1_000))
    }

    /// A podcast episode in the Library and a joined club with Ana's written post on it.
    private func makeModel() async throws -> (Gate1AppModel, String) {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient(), databaseURLOverride: root.appending(path: "library.sqlite"))
        model.resetAndSeed()
        let store = try XCTUnwrap(model.store)
        let now = Date()
        let joined = now.addingTimeInterval(-3 * 86_400)
        let url = "https://example.com/overstory-3.mp3"
        let identity = SharedItemIdentity(itemType: .podcast, canonicalURL: url, title: Self.episodeTitle, durationMs: 2_280_000)
        try store.saveItem(Item(
            id: "club-ep", title: Self.episodeTitle, mediaType: "podcast", text: nil, externalReference: url, status: "ready",
            media: ItemMedia(sourceType: .remoteStream, url: url, durationMs: 2_280_000)))
        try store.saveSession(Session(
            id: "club-session", itemId: "club-ep", createdAt: joined, updatedAt: joined, status: "in_progress", phase: .itemPlayback,
            currentTargetType: .transcriptBackedMedia, currentTargetId: "club-ep", position: Position(), completionPercent: 0, playbackRate: 1))
        let digest = String(repeating: "a", count: 64)
        let made = now.addingTimeInterval(-2 * 3_600)
        try store.saveImportedCommentaryLayer(ImportedCommentaryLayer(
            id: "layer-ana", itemId: "club-ep", packageDigest: digest, packageId: "package-ana", itemIdentity: identity,
            displayLabel: "Ana", importedAt: made, sourceResolutionStatus: .resolved, isEnabled: true, isMuted: false))
        try store.saveImportedCommentaryInterjection(ImportedCommentaryInterjection(
            id: "layer-ana-margin", layerId: "layer-ana", packageScopedId: "margin-0001", createdAt: made,
            anchorEvidence: PortableAnchorEvidence(anchorType: .media, mediaTimeMs: 768_000),
            approvedTranscript: "The trees are the main characters here, and I love that.", audioDurationMs: nil,
            resolution: ImportedAnchorResolution(evidenceClass: .exactEdition, localMediaTimeMs: 768_000, confidence: 1)))
        let record = ClubRecord(
            invite: .random(), name: Self.clubName, creatorLabel: "Ana", role: .joined, joinedAt: joined, cursor: 1,
            lastChecked: now.addingTimeInterval(-600))
            .adding(ClubRecord.Post(
                seq: 1, packageDigest: digest, layerId: "layer-ana", senderId: nil, senderLabel: "Ana", itemId: "club-ep", receivedAt: made))
        try store.saveClub(record)
        try model.refreshLibraryRows(store: store)
        model.refreshMarginRows()
        await model.clubs.reloadRecords()
        try await pollUntil(timeout: .seconds(10)) { !model.sharedMarginRows.isEmpty && model.clubs.record(record.clubId) != nil }
        return (model, record.clubId)
    }

    private func mount(_ view: some View, size: ContentSizeCategory) throws -> MountedTree {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        var frame = scene.screen.bounds
        frame.size.height = 2_400
        window.frame = frame
        window.traitOverrides.preferredContentSizeCategory = UIContentSizeCategory(size)
        window.rootViewController = UIHostingController(rootView: view.environment(\.sizeCategory, size))
        window.makeKeyAndVisible()
        return MountedTree(window: window, previousKeyWindow: previousKeyWindow)
    }
}

/// Temporary (#6886): prints the real sheet at AX5 into the run's log. Removed before the PR is reviewed.
@MainActor
final class KeepTogetherSnapshotTests: XCTestCase {
    func testPrintSheetAtAX5() async throws {
        let model = Gate1AppModel(
            audioPlaybackClient: NoopAudioPlaybackClient(),
            databaseURLOverride: FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).sqlite"))
        let request = AssignmentKeepTogetherState.Request(
            files: [.init(id: "a", title: "Essay 2 prompt", kind: "Word"), .init(id: "b", title: "Sunday opening", kind: "Word"),
                    .init(id: "c", title: "Library hours study", kind: "PDF")],
            firstPicked: "a", assignmentID: "a", name: "Essay 2 prompt", play: { _ in })
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        for (name, size) in [("ax5", UIContentSizeCategory.accessibilityExtraExtraExtraLarge), ("large", .large)] {
            let window = UIWindow(windowScene: scene)
            var frame = scene.screen.bounds
            frame.size.height = name == "ax5" ? 2_200 : frame.height
            window.frame = frame
            window.overrideUserInterfaceStyle = .light
            window.traitOverrides.preferredContentSizeCategory = size
            window.rootViewController = UIHostingController(
                rootView: AssignmentKeepTogetherSheet(request: request).environmentObject(model))
            window.makeKeyAndVisible()
            try await Task.sleep(nanoseconds: 2_000_000_000)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
                _ = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            let base64 = try XCTUnwrap(image.jpegData(compressionQuality: 0.6)).base64EncodedString()
            var index = base64.startIndex
            while index < base64.endIndex {
                let end = base64.index(index, offsetBy: 2_000, limitedBy: base64.endIndex) ?? base64.endIndex
                print("SNAP-\(name) \(base64[index..<end])")
                index = end
            }
            window.isHidden = true
        }
    }
}
