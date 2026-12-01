import Foundation
import SessionKit
import SessionKitPersistence
import SessionKitSharing
import XCTest

/// #5410, found beside the #5337 proof on main c7020f7: on install A, the Marginalia article picked up a copy of A's own
/// packet (A's sender id), most likely from a stray tap on Spoken Margins in the system share sheet. The Library count
/// and the review dropped it as A's own words (#4697), but the item screen listed it under "From a friend", because the
/// item's layers were built from every imported Margin.
///
/// Real packets, as on the phone: A's written Margin on the article goes out through the builder and the archive, the
/// export is recorded on the Margin as the app records it, and the same file comes back through the importer into A's
/// real SQLite Library. The item screen's friend list and its heading read the loaded layers (`ItemDetailLoader.load`,
/// then `FriendArrivalWords.sectionTitle` over their labels, as `Build23ImportedMarginPresentation` does).
final class OwnPacketBackOnTheItemScreenTests: XCTestCase {
    private var root: URL!
    private var store: SQLiteSessionStore!
    private let when = Date(timeIntervalSince1970: 1_777_000_000)
    private let article = SharedItemIdentity(
        itemType: .text, canonicalURL: "https://en.wikipedia.org/wiki/Marginalia", title: "Marginalia")
    private let text = "Marginalia are marks made in the margins of a book or other document."
    private var imports = 0

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("OwnPacketBack-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = try SQLiteSessionStore(path: root.appendingPathComponent("listener.sqlite").path)
        try store.saveItem(Item(id: "a", title: "Marginalia", mediaType: "text", text: text, externalReference: article.canonicalURL, status: "ready"))
        try store.saveSession(Session(
            id: "s1", itemId: "a", createdAt: when, updatedAt: when, status: "in_progress", phase: .itemPlayback,
            currentTargetType: .itemTextTTS, currentTargetId: "a", position: Position(), completionPercent: 0, playbackRate: 1))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    // Done when 1: A's own packet, back on A's article, is not a friend's: no layer, so no "From a friend" section.
    func testTheListenersOwnPacketBackOnTheArticleListsNoFriend() throws {
        try saveOwnMargin()
        try importPacket(try send(margin: try ownMargin(), packageId: "package-mine", senderLabel: nil, senderID: "a-phone", recordAsOwn: true))

        let detail = try load()
        XCTAssertEqual(detail.importedCommentaryLayers, [], "the copy of A's own Margin is listed as from a friend")
        XCTAssertEqual(detail.importedCommentaryInterjections, [:])
        XCTAssertEqual(detail.itemOwnMargins.map(\.id), ["mine"], "the Margin is still A's own")

        // Must not break: the copy stays stored exactly as imported, so the previous build reads it unchanged.
        let stored = try store.loadImportedCommentaryLayers(itemId: "a")
        XCTAssertEqual(stored.count, 1)
        XCTAssertEqual(try store.loadImportedCommentaryInterjections(layerId: try XCTUnwrap(stored.first).id).map(\.approvedTranscript),
                       ["Desk margin one"])
    }

    // Done when 1, beside a real friend: the heading names Ben alone, not "From friends".
    func testTheHeadingNamesOnlyTheRealFriendBesideTheListenersOwnPacket() throws {
        try saveOwnMargin()
        try importPacket(try send(margin: try ownMargin(), packageId: "package-mine", senderLabel: nil, senderID: "a-phone", recordAsOwn: true))
        try importPacket(try send(margin: benMargin(words: "Ben's own thought"), packageId: "package-ben", senderLabel: "Ben", senderID: "ben-phone"))

        let detail = try load()
        XCTAssertEqual(detail.importedCommentaryLayers.map(\.displayLabel), ["Ben"])
        XCTAssertEqual(heading(detail), "From Ben")
        XCTAssertEqual(detail.importedCommentaryInterjections.values.flatMap { $0 }.map(\.approvedTranscript), ["Ben's own thought"])
    }

    // Must not break (#4697): a friend who says A's exact words at A's place is still a friend. Only the packet identity
    // decides, never the words, the place or the name.
    func testAFriendWhoSaysTheSameWordsStillShows() throws {
        try saveOwnMargin()
        try importPacket(try send(margin: try ownMargin(), packageId: "package-mine", senderLabel: nil, senderID: "a-phone", recordAsOwn: true))
        try importPacket(try send(margin: benMargin(words: "Desk margin one"), packageId: "package-ben", senderLabel: nil, senderID: "ben-phone"))

        let detail = try load()
        XCTAssertEqual(detail.importedCommentaryLayers.count, 1)
        XCTAssertEqual(detail.importedCommentaryInterjections.values.flatMap { $0 }.map(\.approvedTranscript), ["Desk margin one"])
        XCTAssertEqual(heading(detail), "From a friend")
    }

    // Done when 1, a mixed layer: Ben's packet carries a copy of A's Margin again (#858) beside his own. Only his shows.
    func testAMixedLayerListsOnlyTheFriendsMargin() throws {
        try saveOwnMargin()
        let (_, mine) = try send(margin: try ownMargin(), packageId: "package-mine", senderLabel: nil, senderID: "a-phone", recordAsOwn: true)
        let identity = try XCTUnwrap(try ownMargin().sharedAs?.first)
        XCTAssertEqual(identity.packageDigest, mine.contentDigest)
        let ben = ImportedCommentaryLayer(
            id: "ben", itemId: "a", packageDigest: String(repeating: "b", count: 64), packageId: "package-ben", itemIdentity: article,
            displayLabel: "Ben", importedAt: when, sourceResolutionStatus: .resolved, isEnabled: true)
        func record(_ id: String, _ words: String, also: [MarginPacketIdentity]? = nil) -> ImportedCommentaryInterjection {
            ImportedCommentaryInterjection(
                id: id, layerId: "ben", packageScopedId: id, createdAt: when, anchorEvidence: PortableAnchorEvidence(anchorType: .text, startChar: 20),
                approvedTranscript: words, alsoSharedAs: also)
        }
        _ = try store.importCommentaryLayer(ben, interjections: [record("copy", "Desk margin one", also: [identity]), record("his", "Ben's own thought")])

        let detail = try load()
        XCTAssertEqual(detail.importedCommentaryLayers.map(\.displayLabel), ["Ben"])
        XCTAssertEqual(detail.importedCommentaryInterjections["ben"]?.map(\.id), ["his"])
    }

    // MARK: Helpers

    private func saveOwnMargin() throws {
        try store.saveInterjection(Interjection(
            id: "mine", itemId: "a", sessionId: "s1", targetType: .item, targetId: "a", createdAt: when, roughPercent: 2,
            anchor: Anchor(anchorType: .text, startChar: 20, endChar: 27, anchorBefore: "Marginalia are marks ", anchorAfter: " in the margins"),
            audioPath: nil, audioStatus: "none", transcriptionStatus: "complete", transcript: "Desk margin one", cleanedTranscript: nil,
            displayText: "Desk margin one", status: "active", captureKind: .written))
    }

    private func ownMargin() throws -> Interjection {
        try XCTUnwrap(try store.loadInterjections(sessionId: "s1").first { $0.id == "mine" })
    }

    /// A written Margin from Ben's phone, at A's place on the article.
    private func benMargin(words: String) -> Interjection {
        Interjection(
            id: "ben-1", itemId: "ben-item", sessionId: "ben-session", targetType: .item, targetId: "ben-item", createdAt: when,
            roughPercent: 2, anchor: Anchor(anchorType: .text, startChar: 20, endChar: 27, anchorBefore: "", anchorAfter: ""),
            audioPath: nil, audioStatus: "none", transcriptionStatus: "complete", transcript: words, cleanedTranscript: nil,
            displayText: words, status: "active", captureKind: .written)
    }

    /// Writes a one-Margin packet of the article; `recordAsOwn` records the export on A's Margin, as the app does once
    /// the packet is written (`SpokenMarginsPackageExportRecord.recordExport`).
    @discardableResult
    private func send(
        margin: Interjection, packageId: String, senderLabel: String?, senderID: String, recordAsOwn: Bool = false
    ) throws -> (URL, SpokenMarginsPackageManifest) {
        let selection = ReviewedInterjectionSelection(
            packageScopedId: "margin-0001",
            revision: InterjectionShareRevision(
                id: "revision-\(packageId)", interjectionId: margin.id, itemId: margin.itemId, sessionId: margin.sessionId,
                createdAt: when, approvedTranscript: margin.displayText ?? "", anchorBefore: margin.anchor.anchorBefore,
                anchorAfter: margin.anchor.anchorAfter, status: .senderApproved),
            anchor: PortableAnchorEvidence(anchorType: .text, startChar: margin.anchor.startChar, endChar: margin.anchor.endChar),
            representation: .textOnly)
        let prepared = try SpokenMarginsPackageBuilder.prepare(
            packageId: packageId, createdAt: when, item: article, itemTransportSelection: .reference, selections: [selection],
            senderDisplayLabel: senderLabel, senderID: senderID)
        let url = root.appendingPathComponent("\(packageId).spokenmargins")
        let manifest = try SpokenMarginsPackageArchive.write(prepared, to: url)
        if recordAsOwn {
            try SpokenMarginsPackageExportRecord.recordExport(manifest: manifest, selections: [selection], repository: store)
        }
        return (url, manifest)
    }

    private func importPacket(_ sent: (URL, SpokenMarginsPackageManifest)) throws {
        imports += 1
        let contents = try SpokenMarginsPackageArchive.read(
            from: sent.0, extractingAssetsTo: root.appendingPathComponent("import-\(imports)", isDirectory: true))
        _ = try SpokenMarginsPackageImporter.importPackage(contents, itemId: "a", importedAt: when, repository: store)
    }

    /// The item screen's heading over its friend list, built as `Build23SharingSeams` and
    /// `Build23ImportedMarginPresentation` build it from the loaded layers.
    private func heading(_ detail: ItemDetailState) -> String {
        FriendArrivalWords.sectionTitle(
            senderLabels: detail.importedCommentaryLayers.map { SharedPacketArrival.snapshotSenderLabel($0.displayLabel) })
    }

    private func load() throws -> ItemDetailState {
        try ItemDetailLoader.load(
            id: "a", store: store, snapshotItemId: "a", snapshotSessionId: "s1", placementPasses: SharedMarginPlacementPasses())
    }
}
