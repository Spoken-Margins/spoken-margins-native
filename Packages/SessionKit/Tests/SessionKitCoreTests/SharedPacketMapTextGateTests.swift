import Foundation
import SessionKit
import SessionKitSharing
import XCTest

/// The map-text rule on the packet path (#3449, #7270): model-written scene titles and summaries leave this phone only
/// for a source marked public. In SessionKitCoreTests so it runs on Linux in the required check, before every merge;
/// `test_map_text_gate.py` only reads the source text, and a gate removed inside `SharedMarginExport` passed it.
final class SharedPacketMapTextGateTests: XCTestCase {
    private let date = Date(timeIntervalSince1970: 1_777_000_000)

    // MARK: Model-written map text leaves only for a public source (#3449)

    func testAPacketFromAFileOrAPaidFeedHoldsNoModelText() throws {
        var file = Item(id: "pdf", title: "Doc", mediaType: "text", text: nil, externalReference: "file:///private/var/Doc.pdf",
                        status: "ready", externalReferenceType: "file")
        file.publicSourceMark = PublicSourceMark(url: "file:///private/var/Doc.pdf", checkedAt: date)
        let paid = Item(id: "paid", title: "Paid", mediaType: "audio", text: nil, externalReference: "https://www.patreon.com/rss/show",
                        status: "ready", externalReferenceType: "url")
        for source in [file, paid] {
            let exported = SharedMarginExport.mapProposals([modelWrittenProposal()], currentProposalID: nil, for: source, mediaChapters: [])
            let json = String(decoding: try JSONEncoder().encode(exported), as: UTF8.self)
            XCTAssertFalse(json.contains("Model "), json)
            XCTAssertTrue(json.contains("Publisher summary"), "the publisher's own words still go")
            XCTAssertEqual(exported.first?.scenes.count, 2, "both scene starts still go")
        }
    }

    func testAPacketFromAMarkedPublicSourceKeepsItsMap() throws {
        let exported = SharedMarginExport.mapProposals([modelWrittenProposal()], currentProposalID: nil, for: markedPublicItem(), mediaChapters: [])
        let json = String(decoding: try JSONEncoder().encode(exported), as: UTF8.self)
        XCTAssertTrue(json.contains("Model title") && json.contains("Model summary"), json)
    }

    func testTheReviewCountsExactlyTheScenesThePacketStrips() throws {
        let unmarked = Item(id: "pdf", title: "Doc", mediaType: "text", text: nil, externalReference: "file:///private/var/Doc.pdf",
                            status: "ready", externalReferenceType: "file")
        let proposals = [modelWrittenProposal()]
        let held = SharedMarginExport.withheldSceneCount(proposals, currentProposalID: nil, for: unmarked, mediaChapters: [])
        let sent = SharedMarginExport.mapProposals(proposals, currentProposalID: nil, for: unmarked, mediaChapters: [])
        XCTAssertEqual(held, 1, "one scene is the model's; the publisher's scene is not counted")
        XCTAssertEqual(sent.first?.scenes.filter { $0.title == nil && $0.summaryText == nil }.count, held, "the count is what the packet strips")
        XCTAssertEqual(SharedMarginExport.withheldSceneCount(proposals, currentProposalID: nil, for: markedPublicItem(), mediaChapters: []), 0, "a public source holds nothing back")
        XCTAssertEqual(SharedMarginExport.withheldSceneCount([], currentProposalID: nil, for: unmarked, mediaChapters: []), 0)
    }

    // MARK: The packet a friend opens

    /// Every byte the packet builder would put in the file, for the app's own call (`mapProposals` then `prepare`).
    func testTheBuiltPacketFileFromAnUnmarkedSourceHoldsNoModelText() throws {
        let unmarked = Item(id: "paid", title: "Paid", mediaType: "audio", text: nil,
                            externalReference: "https://www.patreon.com/rss/show", status: "ready", externalReferenceType: "url")
        let held = try packetBytes(for: unmarked)
        XCTAssertFalse(held.contains("Model title") || held.contains("Model summary"), held)
        XCTAssertTrue(held.contains("Publisher summary"), "the packet carries the map, so the check above is not vacuous")
        let sent = try packetBytes(for: markedPublicItem())
        XCTAssertTrue(sent.contains("Model title") && sent.contains("Model summary"), "a public source keeps its map")
    }

    /// Writes the real `.spokenmargins` file, reads it back, and returns the manifest's and every artifact's text.
    private func packetBytes(for source: Item) throws -> String {
        let proposals = SharedMarginExport.mapProposals([modelWrittenProposal()], currentProposalID: nil, for: source, mediaChapters: [])
        let margin = ReviewedInterjectionSelection(
            packageScopedId: "margin-0001",
            revision: InterjectionShareRevision(
                id: "revision-1", interjectionId: "margin", itemId: source.id, sessionId: "session", createdAt: date,
                approvedTranscript: "Reviewed thought.", anchorBefore: "", anchorAfter: "", status: .senderApproved),
            anchor: PortableAnchorEvidence(anchorType: .media, mediaTimeMs: 1_000), representation: .textOnly)
        let prepared = try SpokenMarginsPackageBuilder.prepare(
            packageId: "package-map-gate-1", createdAt: date,
            item: SharedItemIdentity(itemType: .podcast, canonicalURL: "https://example.com/episode", title: "Episode"),
            itemTransportSelection: .reference, selections: [margin], mapProposals: proposals, senderDisplayLabel: "Sender")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("map-gate-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("packet.spokenmargins")
        _ = try SpokenMarginsPackageArchive.write(prepared, to: file)
        let contents = try SpokenMarginsPackageArchive.read(from: file, extractingAssetsTo: root.appendingPathComponent("assets", isDirectory: true))
        let read = String(decoding: try JSONEncoder().encode(contents.listeningMapProposals), as: UTF8.self)
        // What was read back, and the raw bytes that were written: a reader that drops a field must not hide it.
        return read + prepared.artifactData.values.map { String(decoding: $0, as: UTF8.self) }.joined(separator: "\n")
    }

    private func modelWrittenProposal() -> PortableListeningMapProposalArtifact {
        PortableListeningMapProposalArtifact(id: "map", createdAt: date, generator: "on-device", scenes: [
            PortableListeningMapScene(
                id: "model", order: 0, title: "Model title", summaryText: "Model summary", summaryProvenance: .modelGenerated,
                eligibility: .eligible, startAnchor: .init(anchorType: .media, mediaTimeMs: 0, chapterTitle: "Model title"),
                endAnchor: .init(anchorType: .media, mediaTimeMs: 9_000, chapterTitle: "Model title")),
            PortableListeningMapScene(
                id: "publisher", order: 1, title: "Publisher title", summaryText: "Publisher summary", summaryProvenance: .publisherSupplied,
                eligibility: .eligible, startAnchor: .init(anchorType: .media, mediaTimeMs: 10_000), endAnchor: .init(anchorType: .media, mediaTimeMs: 19_000)),
        ])
    }

    /// A source whose address was found public, so its map text may travel (#3449).
    private func markedPublicItem() -> Item {
        var item = Item(id: "item-public", title: "Public", mediaType: "text", text: nil,
                        externalReference: "https://example.com/post", status: "ready", externalReferenceType: "url")
        item.publicSourceMark = PublicSourceMark(url: "https://example.com/post", checkedAt: Date())
        return item
    }
}
